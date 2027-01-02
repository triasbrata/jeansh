package main

// The rules a person allowed "for this agent" (an Allow's updatedPermissions
// with the destination `session`). Claude keeps them in its process alone, and
// the relay ends that process and resumes it (sleep, a reload, a new mode), so
// the relay keeps them for the session and hands them over at each start. A
// stop by the person forgets them.
//
// Never a wider rule after a wake than the live process held: they are kept
// only from an answer claude takes, and only for the folder claude ran in,
// links followed as it started, where their words mean what they meant.
//
// Measured on Claude Code 2.1.358 (#1205): `--settings`' permissions.allow
// means what the session rule did, deny rules and the permission mode over it
// as before, except for a path from the project's root (one leading slash),
// which it reads from the settings file's folder. `--allowedTools` reads that
// one as the session rule did, but cuts a text apart at a space or a comma
// after a bracket, into wider rules; so it gets those paths only.

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

const (
	rulesFile    = "rules.json"
	settingsFile = "claude-settings.json"
)

type keptRule struct {
	ToolName    string  `json:"toolName"`
	RuleContent *string `json:"ruleContent,omitempty"`
}

type keptRules struct {
	Session string     `json:"session"`
	Cwd     string     `json:"cwd"` // the folderOf claude's, as it started
	Rules   []keptRule `json:"rules"`
}

// folderOf is the folder a claude started in cwd runs in, links followed; ""
// when that cannot be told, and then no rules are kept or given.
func folderOf(cwd string) string {
	real, err := filepath.EvalSymlinks(cwd)
	if err != nil {
		return ""
	}
	// Go does not follow a Windows junction. One left at the end could point
	// anywhere by the next start.
	if st, err := os.Lstat(real); err != nil || !st.IsDir() {
		return ""
	}
	return real
}

// The rules kept are bounded: some go on claude's command line, and cmd.exe
// takes 8191 characters. Past either bound the newest are not kept, and Claude
// asks for them again.
const (
	maxKeptRules = 100
	maxKeptBytes = 6 << 10 // the rules' texts together
)

// A letter first: a name that begins with a dash reads as a flag.
var toolNameRe = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_.:*-]{0,199}$`)

// sound says the rule's text can mean no more than the rule: no name that
// reads as a name with a content, and no content that is empty or `*`, which
// Claude reads from text as the whole tool (`*` allows nothing as a rule of
// the process).
func (r keptRule) sound() bool {
	return toolNameRe.MatchString(r.ToolName) &&
		(r.RuleContent == nil || *r.RuleContent != "" && *r.RuleContent != "*" && plain(*r.RuleContent, 2000))
}

// String is the rule as Claude writes one: Tool, or Tool(content) with the
// content's backslashes and brackets escaped.
func (r keptRule) String() string {
	if r.RuleContent == nil {
		return r.ToolName
	}
	return r.ToolName + "(" + strings.NewReplacer(`\`, `\\`, "(", `\(`, ")", `\)`).Replace(*r.RuleContent) + ")"
}

// loadRules are the rules kept for session in folder, as far as the bounds go.
// A file that cannot be read whole gives none.
func loadRules(dir, session, folder string) []keptRule {
	var f keptRules
	b, err := readFileRetry(filepath.Join(dir, rulesFile))
	if folder == "" || err != nil || json.Unmarshal(b, &f) != nil || f.Session != session || f.Cwd != folder ||
		slices.ContainsFunc(f.Rules, func(r keptRule) bool { return !r.sound() }) {
		return nil
	}
	return addKept(nil, f.Rules)
}

func saveRules(dir, session, folder string, rules []keptRule) error {
	b, _ := json.Marshal(keptRules{Session: session, Cwd: folder, Rules: rules})
	err := writeFileAtomic(filepath.Join(dir, rulesFile), b)
	if err != nil {
		// The rule holds until claude next starts, and is then asked again.
		os.Stderr.WriteString("jeansh-agent: cannot keep the allowed rules: " + err.Error() + "\n")
	}
	return err
}

// sessionRules are what a checked answer to a can_use_tool gives claude for its
// process alone: none from one claude refuses whole (an error, an updatedInput
// that is not an object, a toolUseID that is not a text).
func sessionRules(line []byte) []keptRule {
	return answerRules(line, "session")
}

// projectRules are the localSettings allow rules carried by a checked answer
// to a can_use_tool request.
func projectRules(line []byte) []keptRule {
	return answerRules(line, "localSettings")
}

func answerRules(line []byte, destination string) (out []keptRule) {
	var a struct {
		Response struct {
			Subtype  string `json:"subtype"`
			Response struct {
				Behavior  string          `json:"behavior"`
				Input     json.RawMessage `json:"updatedInput"`
				ToolUseID json.RawMessage `json:"toolUseID"`
				Updates   []struct {
					Destination string     `json:"destination"`
					Rules       []keptRule `json:"rules"`
				} `json:"updatedPermissions"`
			} `json:"response"`
		} `json:"response"`
	}
	if json.Unmarshal(line, &a) != nil || a.Response.Subtype != "success" {
		return nil
	}
	given := a.Response.Response
	if given.Behavior != "allow" || !bytes.HasPrefix(given.Input, []byte("{")) ||
		given.ToolUseID != nil && !bytes.HasPrefix(given.ToolUseID, []byte(`"`)) {
		return nil
	}
	for _, u := range given.Updates {
		if u.Destination != destination {
			continue
		}
		for _, r := range u.Rules {
			if r.sound() {
				out = append(out, r)
			}
		}
	}
	return out
}

// parseKeptRule parses a rule formatted by keptRule.String() (e.g.
// "Bash(git:*)", "Edit(//tmp/x.txt)", "WebFetch") back into a sound keptRule.
func parseKeptRule(s string) (keptRule, bool) {
	if s == "" {
		return keptRule{}, false
	}
	idx := strings.IndexByte(s, '(')
	if idx < 0 {
		r := keptRule{ToolName: s}
		return r, r.sound()
	}
	if !strings.HasSuffix(s, ")") {
		return keptRule{}, false
	}
	tool := s[:idx]
	raw := s[idx+1 : len(s)-1]
	var b strings.Builder
	b.Grow(len(raw))
	for i := 0; i < len(raw); i++ {
		if raw[i] == '\\' && i+1 < len(raw) {
			next := raw[i+1]
			if next == '\\' || next == '(' || next == ')' {
				b.WriteByte(next)
				i++
				continue
			}
		}
		b.WriteByte(raw[i])
	}
	content := b.String()
	r := keptRule{ToolName: tool, RuleContent: &content}
	return r, r.sound()
}

// loadProjectRules reads root/.claude/settings.local.json and returns its sound
// allow and deny rules. Symlinks or malformed files return no rules.
func loadProjectRules(root string) (allow, deny []keptRule) {
	if root == "" {
		return nil, nil
	}
	dir := filepath.Join(root, ".claude")
	if st, err := os.Lstat(dir); err != nil || !st.IsDir() {
		return nil, nil
	}
	path := filepath.Join(root, filepath.FromSlash(localSettings))
	if st, err := os.Lstat(path); err != nil || !st.Mode().IsRegular() {
		return nil, nil
	}
	b, err := readFileRetry(path)
	if err != nil {
		return nil, nil
	}
	var doc struct {
		Permissions struct {
			Allow []string `json:"allow"`
			Deny  []string `json:"deny"`
		} `json:"permissions"`
	}
	if json.Unmarshal(b, &doc) != nil {
		return nil, nil
	}
	for _, s := range doc.Permissions.Allow {
		if r, ok := parseKeptRule(s); ok {
			allow = append(allow, r)
		}
	}
	for _, s := range doc.Permissions.Deny {
		if r, ok := parseKeptRule(s); ok {
			deny = append(deny, r)
		}
	}
	return allow, deny
}

// bashUnsafePrefix lists commands that must never be widened to a `cmd:*`
// wildcard suggestion (shells, interpreters, privilege escalators, and
// destructive file/system commands).
var bashUnsafePrefix = map[string]bool{
	"sudo": true, "su": true, "doas": true,
	"rm": true, "rmdir": true, "mv": true, "dd": true, "mkfs": true, "fdisk": true,
	"chmod": true, "chown": true, "kill": true, "killall": true, "pkill": true,
	"shutdown": true, "reboot": true, "halt": true,
	"sh": true, "bash": true, "zsh": true, "fish": true, "dash": true,
	"csh": true, "tcsh": true, "ksh": true, "cmd": true, "powershell": true, "pwsh": true,
	"python": true, "python3": true, "node": true, "ruby": true, "perl": true,
	"php": true, "deno": true, "bun": true, "lua": true, "tsx": true, "ts-node": true,
	"ssh": true, "scp": true, "rsync": true, "curl": true, "wget": true,
	"nc": true, "ncat": true, "socat": true,
	"env": true, "xargs": true, "eval": true, "exec": true, "nohup": true,
	"time": true, "timeout": true, "nice": true, "watch": true, "osascript": true,
	"open": true, "npx": true, "bunx": true, "docker": true, "kubectl": true,
	"terraform": true,
}

var bashPrefixTokenRe = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)

// hasShellMeta reports whether cmd contains shell chaining, subshell,
// redirection, or multi-line operators that could run additional commands.
func hasShellMeta(cmd string) bool {
	return strings.ContainsAny(cmd, "\n\r;|&`><") || strings.Contains(cmd, "$(")
}

func normalizeRuleTool(toolName string) string {
	switch toolName {
	case "Edit", "Write", "MultiEdit", "NotebookEdit":
		return "Edit"
	default:
		return toolName
	}
}

func ruleFileInput(input map[string]any) string {
	for _, k := range []string{"file_path", "notebook_path", "path", "Path", "TargetFile", "AbsolutePath", "filePath"} {
		if v, ok := input[k].(string); ok && strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

// normalizeFileRulePath formats a file path into Claude's file rule syntax
// (`//abs/path`, `~/rel`, or Windows drive path) when it names a single file.
func normalizeFileRulePath(path, folder string) string {
	if path == "" || !plain(path, 2000) || path != strings.TrimSpace(path) {
		return ""
	}
	if strings.ContainsAny(path, "*?[") || strings.HasSuffix(path, "/") {
		return ""
	}
	if drivePath.MatchString(path) {
		return path
	}
	if strings.Contains(path, `\`) {
		return ""
	}
	if strings.HasPrefix(path, "~/") {
		return path
	}
	if strings.HasPrefix(path, "/") {
		return "/" + path
	}
	if folder != "" {
		joined := filepath.Clean(filepath.Join(folder, path))
		if drivePath.MatchString(joined) {
			return joined
		}
		if strings.HasPrefix(joined, "/") {
			return "/" + joined
		}
	}
	return ""
}

// resolveRuleFilePath resolves a Claude file rule pattern or raw call path to
// a cleaned absolute path for narrow exact comparison.
func resolveRuleFilePath(raw, folder string) string {
	if raw == "" || !plain(raw, 2000) || raw != strings.TrimSpace(raw) {
		return ""
	}
	if strings.ContainsAny(raw, "*?[") || strings.HasSuffix(raw, "/") {
		return ""
	}
	switch {
	case drivePath.MatchString(raw):
		return filepath.Clean(raw)
	case strings.Contains(raw, `\`):
		return ""
	case strings.HasPrefix(raw, "//"):
		return filepath.Clean(raw[1:])
	case strings.HasPrefix(raw, "~/"):
		exp := expandHome(raw)
		if exp == raw {
			return ""
		}
		return filepath.Clean(exp)
	case strings.HasPrefix(raw, "/"):
		if folder == "" {
			return ""
		}
		return filepath.Clean(filepath.Join(folder, strings.TrimPrefix(raw, "/")))
	default:
		if folder == "" {
			return ""
		}
		return filepath.Clean(filepath.Join(folder, raw))
	}
}

// acpSuggestedRules returns narrow, safe allow-rule suggestions for an
// incoming ACP `session/request_permission` call so Wren's Allow dropdown
// offers "For this agent" and "Always for this project" alongside "Allow once".
func acpSuggestedRules(toolName string, input map[string]any, folder string) []keptRule {
	normTool := normalizeRuleTool(toolName)
	switch normTool {
	case "Bash":
		cmd, _ := input["command"].(string)
		cmd = strings.TrimSpace(cmd)
		if cmd == "" || !plain(cmd, 2000) {
			return nil
		}
		if !hasShellMeta(cmd) {
			fields := strings.Fields(cmd)
			if len(fields) > 0 {
				first := fields[0]
				if !strings.HasPrefix(first, "-") && bashPrefixTokenRe.MatchString(first) &&
					!bashUnsafePrefix[strings.ToLower(first)] {
					pat := first + ":*"
					r := keptRule{ToolName: "Bash", RuleContent: &pat}
					if r.sound() {
						return []keptRule{r}
					}
				}
			}
		}
		if !strings.Contains(cmd, "*") {
			r := keptRule{ToolName: "Bash", RuleContent: &cmd}
			if r.sound() {
				return []keptRule{r}
			}
		}
		return nil
	case "Edit", "Read":
		p := normalizeFileRulePath(ruleFileInput(input), folder)
		if p == "" {
			return nil
		}
		r := keptRule{ToolName: normTool, RuleContent: &p}
		if r.sound() {
			return []keptRule{r}
		}
		return nil
	default:
		if toolNameRe.MatchString(normTool) {
			r := keptRule{ToolName: normTool}
			if r.sound() {
				return []keptRule{r}
			}
		}
		return nil
	}
}

// ruleMatchesCall reports whether a remembered allow/deny rule matches an
// incoming tool call narrowly and explicitly.
func ruleMatchesCall(rule keptRule, toolName string, input map[string]any, folder string) bool {
	if !rule.sound() {
		return false
	}
	normTool := normalizeRuleTool(toolName)
	if normalizeRuleTool(rule.ToolName) != normTool {
		return false
	}
	switch normTool {
	case "Bash":
		if rule.RuleContent == nil {
			return false
		}
		cmd, _ := input["command"].(string)
		cmd = strings.TrimSpace(cmd)
		if cmd == "" || !plain(cmd, 2000) {
			return false
		}
		pat := strings.TrimSpace(*rule.RuleContent)
		if pat == "" || pat == "*" {
			return false
		}
		if strings.HasSuffix(pat, ":*") || strings.HasSuffix(pat, " *") {
			prefix := strings.TrimSpace(strings.TrimSuffix(strings.TrimSuffix(pat, ":*"), " *"))
			if prefix == "" || strings.Contains(prefix, "*") || hasShellMeta(cmd) {
				return false
			}
			return cmd == prefix ||
				strings.HasPrefix(cmd, prefix+" ") ||
				strings.HasPrefix(cmd, prefix+"\t")
		}
		if strings.Contains(pat, "*") {
			return false
		}
		return cmd == pat
	case "Edit", "Read":
		if rule.RuleContent == nil {
			return false
		}
		rulePath := resolveRuleFilePath(*rule.RuleContent, folder)
		if rulePath == "" {
			return false
		}
		callRaw := ruleFileInput(input)
		var callPath string
		if strings.HasPrefix(callRaw, "/") {
			callPath = filepath.Clean(callRaw)
		} else {
			callPath = resolveRuleFilePath(callRaw, folder)
		}
		return callPath != "" && callPath == rulePath
	default:
		if rule.RuleContent == nil {
			return true
		}
		want := strings.TrimSpace(*rule.RuleContent)
		if want == "" || strings.Contains(want, "*") {
			return false
		}
		for _, k := range []string{"url", "pattern", "path", "query", "command"} {
			if v, ok := input[k].(string); ok && strings.TrimSpace(v) == want {
				return true
			}
		}
		return false
	}
}

// matchRememberedRule checks whether toolName+input is allowed by any session
// or project allow rule, unless blocked by a project deny rule.
func matchRememberedRule(sessionAllow, projAllow, projDeny []keptRule, toolName string, input map[string]any, folder string) (keptRule, string, bool) {
	for _, r := range projDeny {
		if ruleMatchesCall(r, toolName, input, folder) {
			return keptRule{}, "", false
		}
	}
	for _, r := range sessionAllow {
		if ruleMatchesCall(r, toolName, input, folder) {
			return r, "session", true
		}
	}
	for _, r := range projAllow {
		if ruleMatchesCall(r, toolName, input, folder) {
			return r, "localSettings", true
		}
	}
	return keptRule{}, "", false
}

// addKept is rules with those of add it does not hold, as far as the bounds go.
func addKept(rules, add []keptRule) []keptRule {
	size := 0
	for _, r := range rules {
		size += len(r.String())
	}
	for _, r := range add {
		text := r.String()
		if len(rules) >= maxKeptRules || size+len(text) > maxKeptBytes ||
			slices.ContainsFunc(rules, func(have keptRule) bool { return have.String() == text }) {
			continue
		}
		rules = append(rules, r)
		size += len(text)
	}
	return rules
}

// keepRules adds what an answer gave claude, once it has been written to it.
func (s *server) keepRules(line []byte) {
	add := sessionRules(line)
	if len(add) == 0 {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	// The folder is the one claude started in: a link moved under it since must
	// not be saved for a rule that meant the old place.
	if s.folder == "" {
		return
	}
	rules := loadRules(s.dir, s.meta.SessionID, s.folder)
	saveRules(s.dir, s.meta.SessionID, s.folder, addKept(rules, add))
}

// forgetRules is the person's stop: the rules go with the agent.
func forgetRules(dir string) {
	os.Remove(filepath.Join(dir, rulesFile))
	os.Remove(filepath.Join(dir, settingsFile))
}

// cutApart says whether --allowedTools would read the rule's text as more than
// one: it splits at a space or a comma outside brackets, escaped ones counted
// like the others.
func cutApart(rule string) bool {
	in := false
	for _, c := range rule {
		switch c {
		case '(':
			in = true
		case ')':
			in = false
		case ' ', ',':
			if !in {
				return true
			}
		}
	}
	return false
}

// ruleLists splits the kept rules by the flag that means them exactly. A path
// from the project's root that --allowedTools would cut apart is in neither:
// Claude asks for it again.
func ruleLists(rules []keptRule) (settings, allowed []string) {
	for _, r := range rules {
		c := r.RuleContent
		if r.ToolName != "Bash" && c != nil && strings.HasPrefix(*c, "/") && !strings.HasPrefix(*c, "//") {
			if !cutApart(r.String()) {
				allowed = append(allowed, r.String())
			}
			continue
		}
		settings = append(settings, r.String())
	}
	return settings, allowed
}

// settingsArgs are claude's flags for the settings of an agent: the hooks, and
// the rules kept for its session and folder.
func (s *server) settingsArgs(session, folder string) (args []string) {
	settings, allowed := ruleLists(loadRules(s.dir, session, folder))
	if len(allowed) > 0 {
		args = append([]string{"--allowedTools"}, allowed...)
	}
	if hasFlag(s.extra, "--settings") {
		return args
	}
	// The hooks that wake a sleeping agent for another session's message.
	f, err := agentHooksFile()
	if len(settings) > 0 {
		if own, oerr := s.writeSettings(settings); oerr == nil {
			f, err = own, nil
		}
	}
	if err == nil {
		args = append(args, "--settings", f)
	}
	return args
}

// writeSettings writes the agent's own settings file: the hooks every agent
// gets and its allowed rules.
func (s *server) writeSettings(allow []string) (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	all := map[string]any{}
	if err := json.Unmarshal(hooksSettings(exe), &all); err != nil {
		return "", err
	}
	all["permissions"] = map[string]any{"allow": allow}
	p := filepath.Join(s.dir, settingsFile)
	return p, writeFileAtomic(p, marshalPlain(all))
}
