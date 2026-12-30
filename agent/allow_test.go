package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// pick is a device's "Allow always" on a refused call's row: the rule of each
// command, added to destination.
func pick(a *attached, id, destination string, cmds ...string) {
	var rules []any
	for _, c := range cmds {
		rules = append(rules, map[string]any{"toolName": "Bash", "ruleContent": c})
	}
	pickUpdates(a, id, []any{map[string]any{"type": "addRules", "behavior": "allow",
		"destination": destination, "rules": rules}})
}

func pickUpdates(a *attached, id string, ups []any) {
	a.send(map[string]any{"type": "control_request", "request_id": id,
		"request": map[string]any{"subtype": allowRulesSubtype, "updatedPermissions": ups}})
}

func rejectedRequest(id string) func(env) bool {
	return func(e env) bool { return e.Ev["relay"] == "rejected" && e.Ev["request_id"] == id }
}

func (r *rig) settingsLocal(folder string) string {
	b, _ := os.ReadFile(filepath.Join(folder, ".claude", "settings.local.json"))
	return string(b)
}

// claudeGot is every control request claude was given by a device.
func (r *rig) claudeGot() string {
	b, _ := os.ReadFile(filepath.Join(r.state, "controls.log"))
	return string(b)
}

func TestAPickedRuleHoldsAtOnceAndAfterASleep(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answered", resultText("echo: hello"))
	pick(a, "p1", "session", "make one")
	r.runsUnasked(a, "make one")
	// A second pick replaces what was applied: the first stays.
	pick(a, "p2", "session", "make two")
	r.runsUnasked(a, "make two")
	r.runsUnasked(a, "make one")
	if got := r.claudeGot(); strings.Contains(got, allowRulesSubtype) {
		t.Errorf("claude was given the app's own request: %s", got)
	}
	r.sleepNow(a)
	r.runsUnasked(a, "make one")
	if r.settingsLocal(filepath.Join(r.home, "proj")) != "" {
		t.Error("a rule for this agent reached the project's settings")
	}
}

func TestARulePickedWhileAsleepGoesWithTheWake(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answered", resultText("echo: hello"))
	r.sleepNow(a)
	pick(a, "p1", "session", "make one")
	r.runsUnasked(a, "make one")
}

func TestAProjectPickIsSavedForTheNextAgents(t *testing.T) {
	r := newRig(t)
	proj := filepath.Join(r.home, "proj")
	path := filepath.Join(proj, ".claude", "settings.local.json")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(path, []byte(`{"env":{"BIG":12345678901234567890},`+
		`"permissions":{"allow":["Read"],"deny":["Bash(rm:*)"]}}`), 0o640)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answered", resultText("echo: hello"))
	pick(a, "p1", "localSettings", "make (one)")
	r.runsUnasked(a, "make (one)")
	pick(a, "p2", "localSettings", "make (one)")
	r.runsUnasked(a, "make (one)")
	var f struct {
		Env         map[string]json.Number `json:"env"`
		Permissions struct {
			Allow []string `json:"allow"`
			Deny  []string `json:"deny"`
		} `json:"permissions"`
	}
	b := r.settingsLocal(proj)
	if err := json.Unmarshal([]byte(b), &f); err != nil {
		t.Fatalf("%v: %s", err, b)
	}
	want := `Read|Bash(make \(one\))`
	if got := strings.Join(f.Permissions.Allow, "|"); got != want {
		t.Errorf("allow %q, want %q", got, want)
	}
	if len(f.Permissions.Deny) != 1 || f.Env["BIG"] != "12345678901234567890" {
		t.Errorf("what else it held was lost: %s", b)
	}
	// Not kept by the relay: the project's file is where it is.
	if _, err := os.Stat(r.rulesPath()); !os.IsNotExist(err) {
		t.Error("a project's rule was kept for the session")
	}
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	r.start("w", "u")
	next := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "u", "--label", "B"})
	r.runsUnasked(next, "make (one)")
}

func TestAProjectPickIsSavedAtTheMainCheckout(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	r := newRig(t)
	top := filepath.Join(r.home, "repo")
	if err := os.MkdirAll(top, 0o755); err != nil {
		t.Fatal(err)
	}
	git := func(dir string, args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@t"}, args...)...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %s", args, out)
		}
	}
	git(top, "init", "-q")
	git(top, "commit", "-q", "--allow-empty", "-m", "x")
	sub := filepath.Join(top, "sub")
	if err := os.MkdirAll(sub, 0o755); err != nil {
		t.Fatal(err)
	}
	tree := filepath.Join(r.home, "tree")
	git(top, "worktree", "add", "-q", tree)
	for i, folder := range []string{sub, tree} {
		if got, want := settingsRoot(folderOf(folder)), folderOf(top); !sameFolder(got, want) {
			t.Errorf("%d: settings of %s kept at %s, want %s", i, folder, got, want)
		}
	}
	// A home that is a repository is not every project's root.
	t.Setenv("HOME", top)
	t.Setenv("USERPROFILE", top)
	if got := settingsRoot(folderOf(sub)); got != folderOf(sub) {
		t.Errorf("a repository at home: kept at %s", got)
	}
	if got := settingsRoot(folderOf(r.home)); got != folderOf(r.home) {
		t.Errorf("outside git: kept at %s", got)
	}
}

// sameFolder allows for git's own spelling of a path, as on Windows.
func sameFolder(a, b string) bool {
	x, errX := os.Stat(a)
	y, errY := os.Stat(b)
	return errX == nil && errY == nil && os.SameFile(x, y)
}

func TestPickedRulesAreVetted(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	proj := filepath.Join(r.home, "proj")
	rule := func(content any) []any {
		return []any{map[string]any{"toolName": "Bash", "ruleContent": content}}
	}
	add := func(dest, behavior string, rules []any) []any {
		return []any{map[string]any{"type": "addRules", "behavior": behavior,
			"destination": dest, "rules": rules}}
	}
	for id, ups := range map[string][]any{
		"star":  add("localSettings", "allow", rule("*")),
		"empty": add("session", "allow", rule("")),
		"deny":  add("localSettings", "deny", rule("make")),
		"user":  add("userSettings", "allow", rule("make")),
		"none":  {},
		"mode":  {map[string]any{"type": "setMode", "mode": "bypassPermissions", "destination": "session"}},
	} {
		pickUpdates(a, id, ups)
		a.mustWait("refused "+id, rejectedRequest(id))
	}
	if b := r.settingsLocal(proj); b != "" {
		t.Errorf("a refused pick wrote %s", b)
	}
	if _, err := os.Stat(r.rulesPath()); !os.IsNotExist(err) {
		t.Error("a refused pick kept a rule")
	}
}

func TestAProjectPickLeavesWhatItCannotReadAlone(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	dir := filepath.Join(r.home, "proj", ".claude")
	path := filepath.Join(dir, "settings.local.json")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for i, content := range []string{`{"permissions":`, `[]`, `{"permissions":[]}`, `{"permissions":{"allow":"x"}}`} {
		os.WriteFile(path, []byte(content), 0o600)
		id := "bad" + string(rune('0'+i))
		pick(a, id, "localSettings", "make")
		a.mustWait("refused "+content, rejectedRequest(id))
		if b := r.settingsLocal(filepath.Dir(dir)); b != content {
			t.Errorf("%s became %s", content, b)
		}
	}
	// A link could lead to the person's settings for every project.
	users := filepath.Join(r.home, "users.json")
	os.WriteFile(users, []byte(`{}`), 0o600)
	os.Remove(path)
	if err := os.Symlink(users, path); err != nil {
		t.Skip("no symlinks here:", err)
	}
	pick(a, "link", "localSettings", "make")
	a.mustWait("refused the link", rejectedRequest("link"))
	if b, _ := os.ReadFile(users); string(b) != `{}` {
		t.Errorf("written through the link: %s", b)
	}
}

func TestAnOldRelayDoesNotTakeAPick(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	r.start("w", "t")
	a := r.attach("A")
	pick(a, "p1", "session", "make")
	e := a.mustWait("refused", rejectedRequest("p1"))
	if why, _ := e.Ev["reason"].(string); !strings.Contains(why, "not forwarded") {
		t.Errorf("reason %q", why)
	}
	if _, err := os.Stat(r.rulesPath()); !os.IsNotExist(err) {
		t.Error("an old relay kept a rule")
	}
}
