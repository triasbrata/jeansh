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

import (
	"bytes"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// allowRulesSubtype is jeansh's own control request: claude never sees it.
const allowRulesSubtype = "jeansh_allow_rules"

// allowRules takes the rules a device picked: `session` ones are kept for the
// agent, `localSettings` ones written to the project's settings, and both are
// handed to a running claude. raw is shaped as an Allow's updatedPermissions.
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
		// Read back from a file, a `*` alone would be the whole tool.
		if slices.ContainsFunc(u.Rules, func(r keptRule) bool { return !r.sound() }) {
			reject("this rule would allow more than it says")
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
	if folder == "" {
		s.mu.Unlock()
		reject("the agent's folder cannot be read")
		return
	}
	if len(project) > 0 {
		if err := addProjectRules(settingsRoot(folder), project); err != nil {
			s.mu.Unlock()
			reject("the rule was not saved for the project: " + err.Error())
			return
		}
	}
	kept := loadRules(s.dir, s.meta.SessionID, folder)
	if len(session) > 0 {
		kept = addKept(kept, session)
		saveRules(s.dir, s.meta.SessionID, folder, kept)
	}
	var line []byte
	// A claude asleep or gone takes them as it starts.
	if s.childAlive && !s.asOld {
		allow, _ := ruleLists(addKept(kept, project))
		_, line = s.askLineLocked("rules", map[string]any{"subtype": "apply_flag_settings",
			"settings": map[string]any{"permissions": map[string]any{"allow": allow}}})
	}
	s.mu.Unlock()
	if line != nil {
		s.writeClaude(line)
	}
}

// settingsRoot is where Claude keeps a project's local settings, for an agent
// in folder.
func settingsRoot(folder string) string {
	out, err := runGit(folder, "rev-parse", "--git-common-dir")
	if err != nil {
		return folder
	}
	common := filepath.FromSlash(strings.TrimSpace(string(out)))
	if !filepath.IsAbs(common) {
		common = filepath.Join(folder, common)
	}
	root := filepath.Dir(common)
	if filepath.Base(common) != ".git" {
		// A submodule or a bare repository's worktree: its own top folder.
		top, err := runGit(folder, "rev-parse", "--show-toplevel")
		if err != nil {
			return folder
		}
		root = filepath.FromSlash(strings.TrimSpace(string(top)))
	}
	home, err := os.UserHomeDir()
	if err != nil || root == folderOf(home) {
		return folder
	}
	return root
}

var errSettingsLink = errors.New("its settings are behind a link")

// addProjectRules adds rules to root's .claude/settings.local.json, everything
// else in it kept. A file it cannot read whole is left alone, and so is a
// link, which could lead to the person's own settings for every project.
func addProjectRules(root string, rules []keptRule) error {
	dir := filepath.Join(root, ".claude")
	path := filepath.Join(dir, "settings.local.json")
	for _, p := range []string{dir, path} {
		if st, err := os.Lstat(p); err == nil && st.Mode()&fs.ModeSymlink != 0 {
			return errSettingsLink
		}
	}
	all := map[string]any{}
	mode := fs.FileMode(0o600)
	b, err := readFileRetry(path)
	switch {
	case err == nil:
		d := json.NewDecoder(bytes.NewReader(b))
		d.UseNumber()
		if len(bytes.TrimSpace(b)) > 0 && (d.Decode(&all) != nil || all == nil) {
			return errors.New("its settings file is not JSON")
		}
		if st, err := os.Stat(path); err == nil {
			mode = st.Mode().Perm()
		}
	case !os.IsNotExist(err):
		return err
	}
	perms, ok := all["permissions"].(map[string]any)
	if !ok {
		if all["permissions"] != nil {
			return errors.New("its permissions are not an object")
		}
		perms = map[string]any{}
	}
	allow, ok := perms["allow"].([]any)
	if !ok && perms["allow"] != nil {
		return errors.New("its allow list is not a list")
	}
	added := false
	for _, r := range rules {
		if text := r.String(); !slices.Contains(allow, any(text)) {
			allow, added = append(allow, text), true
		}
	}
	if !added {
		return nil
	}
	perms["allow"] = allow
	all["permissions"] = perms
	var out bytes.Buffer
	e := json.NewEncoder(&out)
	e.SetEscapeHTML(false)
	e.SetIndent("", "  ")
	if err := e.Encode(all); err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	if err := writeFileAtomic(path, out.Bytes()); err != nil {
		return err
	}
	return os.Chmod(path, mode)
}
