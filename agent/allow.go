package main

// "Allow always" on a refused call's row adds its rule at the pick, not when
// Claude next asks: Auto mode may never ask (#1259).
//
// Measured on Claude Code 2.1.358 with a stub API:
//   - apply_flag_settings' permissions.allow holds at once in a running claude.
//     It replaces what an earlier apply gave, and leaves --settings' rules, the
//     deny and ask rules and the hooks.
//   - The project's .claude/settings.local.json written by another program is
//     read by a running claude within 3 s, and by the next one. In git, Claude
//     keeps it at the main checkout's root, for a subfolder and a worktree too,
//     unless that root is the home folder.
//   - In Auto mode a narrow allow rule skips the check; Claude drops wide ones
//     (the app says so on the row).
//   - As Claude Code itself creates that file in a git repository, it adds
//     `**/.claude/settings.local.json` to the person's global ignore file
//     (core.excludesfile, else git/ignore in the config folder) unless git
//     ignores it already. No file of the project is edited.

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// allowRulesSubtype is jeansh's own control request: claude never sees it.
const allowRulesSubtype = "jeansh_allow_rules"

// ruleAsk is a pick whose rules are saved and given to the running claude,
// whose answer is waited for.
type ruleAsk struct {
	rid, by, destination, project string
	rules                         []string
	timer                         *time.Timer
}

var drivePath = regexp.MustCompile(`^[A-Za-z]:[\\/]`)

// exact says the rule allows no more than one command, or one file: all a
// refused call's row may save (#1259), whatever a device sends. Never a tool
// alone, never a pattern.
func (r keptRule) exact() bool {
	if !r.sound() || r.RuleContent == nil {
		return false
	}
	c := *r.RuleContent
	if c != strings.TrimSpace(c) || c == "" {
		return false
	}
	switch r.ToolName {
	case "Bash":
		return !strings.Contains(c, "*")
	case "Edit", "Read":
		// Claude reads these as gitignore patterns.
		if strings.ContainsAny(c, "*?[") || strings.HasSuffix(c, "/") {
			return false
		}
		file := ""
		switch {
		case drivePath.MatchString(c):
			file = c
		case strings.Contains(c, `\`):
			return false
		case strings.HasPrefix(c, "//"):
			file = c[1:]
		case strings.HasPrefix(c, "~/"):
			file = expandHome(c)
		default:
			// Without a folder it would name that file in every folder.
			return false
		}
		// A folder's rule is everything in it.
		st, err := os.Stat(file)
		return err != nil || !st.IsDir()
	}
	return false
}

// allowRules takes the rules a device picked: `session` ones are kept for the
// agent, `localSettings` ones written to the project's settings, and both are
// handed to a running claude. raw is shaped as an Allow's updatedPermissions.
// What was kept is said to every device (rules_kept), a rule that was not to
// the one that asked (rejected).
func (s *server) allowRules(c *client, rid string, raw json.RawMessage) {
	reject := func(why string) {
		s.sendTo(c, map[string]any{"relay": "rejected", "request_id": rid, "reason": why})
	}
	if rid == "" {
		reject("a control request needs a request_id")
		return
	}
	checked, why := checkedPermissions(raw)
	var ups []struct {
		Destination string     `json:"destination"`
		Rules       []keptRule `json:"rules"`
	}
	if why != "" || json.Unmarshal(checked, &ups) != nil {
		reject(why)
		return
	}
	var session, project []keptRule
	for _, u := range ups {
		if slices.ContainsFunc(u.Rules, func(r keptRule) bool { return !r.exact() }) {
			reject("this rule would allow more than the call")
			return
		}
		if u.Destination == "session" {
			session = append(session, u.Rules...)
		} else {
			project = append(project, u.Rules...)
		}
	}
	if len(session)+len(project) == 0 {
		reject("no rule to add")
		return
	}

	s.mu.Lock()
	// The folder claude runs in; before its first start, the agent's.
	folder := s.folder
	if folder == "" {
		folder = folderOf(s.meta.Cwd)
	}
	s.mu.Unlock()
	if folder == "" {
		reject("the agent's folder cannot be read")
		return
	}
	ask := ruleAsk{rid: rid, by: c.label, destination: "session", project: filepath.Base(folder)}
	for _, r := range slices.Concat(session, project) {
		ask.rules = append(ask.rules, r.String())
	}
	// Outside s.mu: git may be slow, and another relay may be writing.
	if len(project) > 0 {
		root, err := settingsRoot(folder)
		if err == nil {
			err = saveProjectRules(root, project)
		}
		if err != nil {
			reject(err.Error())
			return
		}
		ask.destination, ask.project = "localSettings", filepath.Base(root)
	}

	s.mu.Lock()
	kept := loadRules(s.dir, s.meta.SessionID, folder)
	if len(session) > 0 {
		kept = addKept(kept, session)
		why := ""
		if slices.ContainsFunc(session, func(r keptRule) bool { return !holds(kept, r) }) {
			why = "this agent keeps as many rules as it can"
		} else if err := saveRules(s.dir, s.meta.SessionID, folder, kept); err != nil {
			why = "the agent's rules could not be written: " + err.Error()
		}
		if why != "" {
			s.mu.Unlock()
			reject(why)
			return
		}
	}
	// A claude asleep or gone takes them as it starts. Non-Claude backends
	// (such as agy/ACP and HTTP) check rules.json and local settings dynamically.
	if !s.childAlive || s.asOld || !isClaudeBackend(s.backendIDLocked()) {
		s.sayKeptLocked(ask, "")
		s.mu.Unlock()
		return
	}
	allow, _ := ruleLists(slices.Concat(kept, project))
	id, line := s.askLineLocked("rules", map[string]any{"subtype": "apply_flag_settings",
		"settings": map[string]any{"permissions": map[string]any{"allow": allow}}})
	if s.ruleAsks == nil {
		s.ruleAsks = map[string]ruleAsk{}
	}
	ask.timer = time.AfterFunc(ruleConfirmWait(), func() { s.ruleUnconfirmed(id) })
	s.ruleAsks[id] = ask
	s.mu.Unlock()
	if !s.writeClaude(line) {
		s.mu.Lock()
		s.ruleAnsweredLocked(id, "") // gone: the next one takes it
		s.mu.Unlock()
		return
	}
}

// ruleConfirmWait is how long the running claude gets to answer
// apply_flag_settings before the relay reports the rule saved without
// confirmation (JEANSH_AGENT_RULE_WAIT overrides).
func ruleConfirmWait() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_RULE_WAIT")); err == nil && d > 0 {
		return d
	}
	return 5 * time.Second
}

func (s *server) ruleUnconfirmed(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.ruleAnsweredLocked(id, "the running Claude did not confirm it")
}

// ruleAnsweredLocked says what became of the pick asked about as id: why is
// empty when the running claude took it, or there is none to take it.
func (s *server) ruleAnsweredLocked(id, why string) {
	ask, ok := s.ruleAsks[id]
	if !ok {
		return
	}
	if ask.timer != nil {
		ask.timer.Stop()
	}
	delete(s.ruleAsks, id)
	s.sayKeptLocked(ask, why)
}

// sayKeptLocked tells every device of a rule that is saved. why is why the
// running claude does not have it, when it does not.
func (s *server) sayKeptLocked(ask ruleAsk, why string) {
	ev := map[string]any{"relay": "rules_kept", "request_id": ask.rid, "by": ask.by,
		"destination": ask.destination, "project": ask.project, "rules": ask.rules}
	if why != "" {
		ev["live"], ev["reason"] = false, why
	}
	s.emitRelayLocked(ev)
}

func holds(rules []keptRule, r keptRule) bool {
	return slices.ContainsFunc(rules, func(have keptRule) bool { return have.String() == r.String() })
}

// gitWait bounds a git asked about a project's folder.
const gitWait = 5 * time.Second

var errGitSlow = errors.New("git did not answer in time")

// timedGit is runGit ended after gitWait.
func timedGit(dir string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), gitWait)
	defer cancel()
	cmd := gitCommandContext(ctx, dir, args...)
	cmd.WaitDelay = time.Second // a child of git's may keep the pipe open
	var out bytes.Buffer
	cmd.Stdout = &out
	err := cmd.Run()
	if ctx.Err() != nil {
		return nil, errGitSlow
	}
	return out.Bytes(), err
}

// settingsRoot is where Claude keeps a project's local settings, for an agent
// in folder. An error when git does not say in time: a guess could write where
// Claude does not look.
func settingsRoot(folder string) (string, error) {
	out, err := timedGit(folder, "rev-parse", "--git-common-dir")
	if errors.Is(err, errGitSlow) {
		return "", err
	}
	if err != nil {
		return folder, nil
	}
	common := filepath.FromSlash(strings.TrimSpace(string(out)))
	if !filepath.IsAbs(common) {
		common = filepath.Join(folder, common)
	}
	root := filepath.Dir(common)
	if filepath.Base(common) != ".git" {
		// A submodule or a bare repository's worktree: its own top folder.
		top, err := timedGit(folder, "rev-parse", "--show-toplevel")
		if errors.Is(err, errGitSlow) {
			return "", err
		}
		if err != nil {
			return folder, nil
		}
		root = filepath.FromSlash(strings.TrimSpace(string(top)))
	}
	home, err := os.UserHomeDir()
	if err != nil || root == folderOf(home) {
		return folder, nil
	}
	return root, nil
}

const localSettings = ".claude/settings.local.json"

var (
	errSettingsLink = errors.New("its settings are behind a link")
	errSettingsBusy = errors.New("rule not saved: another relay held the settings lock")
)

// settingsLockWait bounds how long saveProjectRules waits for another relay's
// settings lock (JEANSH_AGENT_SETTINGS_LOCK_WAIT overrides).
func settingsLockWait() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_SETTINGS_LOCK_WAIT")); err == nil && d > 0 {
		return d
	}
	return 5 * time.Second
}

// lockFileWithin takes an exclusive flock on path, retrying non-blocking tries
// until limit has passed.
func lockFileWithin(path string, limit time.Duration) (*os.File, error) {
	deadline := time.Now().Add(limit)
	for {
		f, ok, err := lockFile(path, true)
		if err != nil {
			return nil, fmt.Errorf("rule not saved: %w", err)
		}
		if ok {
			return f, nil
		}
		left := time.Until(deadline)
		if left <= 0 {
			return nil, errSettingsBusy
		}
		time.Sleep(min(20*time.Millisecond, left))
	}
}

// saveProjectRules adds rules to root's local settings, one relay at a time:
// two agents of a project are two processes. A file it creates is kept out of
// git as Claude Code keeps it.
func saveProjectRules(root string, rules []keptRule) error {
	locks := filepath.Join(stateRoot(), "locks")
	if err := os.MkdirAll(locks, 0o700); err != nil {
		return err
	}
	sum := sha256.Sum256([]byte(root))
	lock, err := lockFileWithin(filepath.Join(locks, fmt.Sprintf("settings-%x", sum[:16])), settingsLockWait())
	if err != nil {
		return err
	}
	defer lock.Close()
	created, err := addProjectRules(root, rules)
	if err == nil && created {
		keepOutOfGit(root)
	}
	return err
}

// beforeReplace is a test's hand: something else writing the settings.
var beforeReplace = func() {}

// addProjectRules adds rules to root's .claude/settings.local.json, everything
// else in it kept, and says whether it made the file. A file it cannot keep
// whole is left alone, and so is a link, which could lead to the person's own
// settings for every project. A change made meanwhile, as by Claude itself, is
// read and kept too.
func addProjectRules(root string, rules []keptRule) (created bool, err error) {
	dir := filepath.Join(root, ".claude")
	path := filepath.Join(root, filepath.FromSlash(localSettings))
	for range 10 {
		if st, err := os.Lstat(dir); err == nil && !st.IsDir() {
			return false, errSettingsLink
		}
		mode := fs.FileMode(0o600)
		st, serr := os.Lstat(path)
		if serr == nil {
			if !st.Mode().IsRegular() {
				return false, errSettingsLink
			}
			mode = st.Mode().Perm()
		}
		had, err := readFileRetry(path)
		if err != nil && !os.IsNotExist(err) {
			return false, err
		}
		existed := err == nil
		out, err := withRules(had, rules)
		if err != nil || out == nil {
			return false, err
		}
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return false, err
		}
		tmp := fmt.Sprintf("%s.tmp-%d-%x", path, os.Getpid(), time.Now().UnixNano())
		if err := writeFileAtomic(tmp, out); err != nil {
			return false, err
		}
		if err := os.Chmod(tmp, mode); err != nil {
			os.Remove(tmp)
			return false, err
		}
		beforeReplace()
		now, err := readFileRetry(path)
		if (err == nil) != existed || !bytes.Equal(now, had) {
			os.Remove(tmp)
			continue
		}
		if err := replaceFile(tmp, path); err != nil {
			os.Remove(tmp)
			return false, err
		}
		return !existed, nil
	}
	return false, errors.New("its settings file keeps changing")
}

// strictObject is b as one JSON object and nothing after it, each key once:
// what a rewrite keeps whole.
func strictObject(b []byte) (map[string]json.RawMessage, error) {
	bad := errors.New("its settings file is not one JSON object")
	d := json.NewDecoder(bytes.NewReader(b))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return nil, bad
	}
	out := map[string]json.RawMessage{}
	for d.More() {
		t, err := d.Token()
		key, is := t.(string)
		var v json.RawMessage
		if err != nil || !is || d.Decode(&v) != nil {
			return nil, bad
		}
		if _, twice := out[key]; twice {
			return nil, fmt.Errorf("its settings file names %q twice", key)
		}
		out[key] = v
	}
	if t, err := d.Token(); err != nil || t != json.Delim('}') {
		return nil, bad
	}
	if _, err := d.Token(); err != io.EOF {
		return nil, bad
	}
	return out, nil
}

// withRules is the settings file had with rules added to its allow list, or
// nil when it holds them all.
func withRules(had []byte, rules []keptRule) ([]byte, error) {
	all, perms := map[string]json.RawMessage{}, map[string]json.RawMessage{}
	var err error
	if len(bytes.TrimSpace(had)) > 0 {
		if all, err = strictObject(had); err != nil {
			return nil, err
		}
	}
	if p, has := all["permissions"]; has && string(p) != "null" {
		if perms, err = strictObject(p); err != nil {
			return nil, fmt.Errorf("in its permissions, %w", err)
		}
	}
	var allow []json.RawMessage
	if a, has := perms["allow"]; has && json.Unmarshal(a, &allow) != nil {
		return nil, errors.New("its allow list is not a list")
	}
	added := false
	for _, r := range rules {
		text := r.String()
		if slices.ContainsFunc(allow, func(v json.RawMessage) bool {
			var s string
			return json.Unmarshal(v, &s) == nil && s == text
		}) {
			continue
		}
		allow, added = append(allow, json.RawMessage(marshalPlain(text))), true
	}
	if !added {
		return nil, nil
	}
	perms["allow"] = json.RawMessage(marshalPlain(allow))
	all["permissions"] = json.RawMessage(marshalPlain(perms))
	var out bytes.Buffer
	e := json.NewEncoder(&out)
	e.SetEscapeHTML(false)
	e.SetIndent("", "  ")
	if err := e.Encode(all); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

// keepOutOfGit does what Claude Code 2.1.358 does as it creates the file: in a
// repository that does not ignore it yet, it is named in the person's global
// ignore file. Nothing of the project is edited, and a failure changes nothing
// of the rule.
func keepOutOfGit(root string) {
	// Exit 1 alone: a repository, and the file not ignored.
	_, err := timedGit(root, "check-ignore", "-q", localSettings)
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 1 {
		return
	}
	out, _ := timedGit(root, "config", "--path", "--get", "core.excludesfile")
	file := filepath.FromSlash(strings.TrimRight(string(out), "\r\n"))
	if file == "" {
		file = defaultIgnore(root)
	}
	// Never join a relative excludesfile to root: that would create an ignore
	// file inside the project.
	if file == "" || !filepath.IsAbs(file) {
		return
	}
	had, err := os.ReadFile(file)
	if err != nil && !os.IsNotExist(err) {
		return
	}
	want := "**/" + localSettings
	for existing := range strings.SplitSeq(string(had), "\n") {
		if strings.TrimSuffix(existing, "\r") == want {
			return
		}
	}
	line := want + "\n"
	if len(had) > 0 && had[len(had)-1] != '\n' {
		line = "\n" + line
	}
	if os.MkdirAll(filepath.Dir(file), 0o755) != nil {
		return
	}
	f, err := os.OpenFile(file, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	f.WriteString(line)
}

// defaultIgnore is the ignore file git reads when core.excludesfile names
// none, or "" when git does not say. The home folder is asked of git: on
// Windows its HOME can be another folder than the profile's.
func defaultIgnore(root string) string {
	if config := os.Getenv("XDG_CONFIG_HOME"); config != "" {
		return filepath.Join(config, "git", "ignore")
	}
	out, err := timedGit(root, "-c", "jeansh.ignore=~/.config/git/ignore",
		"config", "--path", "--get", "jeansh.ignore")
	if err != nil {
		return ""
	}
	return filepath.FromSlash(strings.TrimRight(string(out), "\r\n"))
}
