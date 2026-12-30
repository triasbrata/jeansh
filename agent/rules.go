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
func sessionRules(line []byte) (out []keptRule) {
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
		if u.Destination != "session" {
			continue // the project's are claude's to save
		}
		for _, r := range u.Rules {
			if r.sound() {
				out = append(out, r)
			}
		}
	}
	return out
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
