package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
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
		if got, want := rootOf(t, folder), folderOf(top); !sameFolder(got, want) {
			t.Errorf("%d: settings of %s kept at %s, want %s", i, folder, got, want)
		}
	}
	// A home that is a repository is not every project's root.
	t.Setenv("HOME", top)
	t.Setenv("USERPROFILE", top)
	if got := rootOf(t, sub); got != folderOf(sub) {
		t.Errorf("a repository at home: kept at %s", got)
	}
	if got := rootOf(t, r.home); got != folderOf(r.home) {
		t.Errorf("outside git: kept at %s", got)
	}
}

func rootOf(t *testing.T, folder string) string {
	t.Helper()
	root, err := settingsRoot(folderOf(folder))
	if err != nil {
		t.Fatal(err)
	}
	return root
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
	one := func(tool string, content any) []any {
		m := map[string]any{"toolName": tool}
		if content != nil {
			m["ruleContent"] = content
		}
		return []any{m}
	}
	os.MkdirAll(filepath.Join(proj, "lib"), 0o755)
	inProj := "/" + filepath.ToSlash(folderOf(proj))
	wider := map[string][]any{
		"a pattern":         one("Bash", "rm -rf build/*"),
		"a prefix":          one("Bash", "bash -c:*"),
		"all of Bash":       one("Bash", nil),
		"a tool alone":      one("WebSearch", nil),
		"a server's tool":   one("mcp__s__t", nil),
		"a whole site":      one("WebFetch", "domain:example.com"),
		"all edits":         one("Edit", nil),
		"a name anywhere":   one("Edit", "config.json"),
		"from the project":  one("Edit", "/config.json"),
		"a path pattern":    one("Read", inProj+"/app/[id].ts"),
		"a path with a ?":   one("Read", inProj+"/a?.ts"),
		"a folder by slash": one("Read", inProj+"/gone/"),
		"a folder":          one("Read", inProj+"/lib"),
	}
	for name, rules := range wider {
		for _, dest := range []string{"session", "localSettings"} {
			id := name + " for " + dest
			pickUpdates(a, id, add(dest, "allow", rules))
			e := a.mustWait("refused "+id, rejectedRequest(id))
			if why, _ := e.Ev["reason"].(string); !strings.Contains(why, "more than the call") {
				t.Errorf("%s: %q", id, why)
			}
		}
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
	for i, content := range []string{`{"permissions":`, `[]`, `{"permissions":[]}`, `{"permissions":{"allow":"x"}}`,
		`{"env":{}} {"hooks":{}}`, `{"env":{}},`, `{"permissions":{"allow":[]}}}`,
		`{"permissions":{"deny":["Bash(rm:*)"]},"permissions":{}}`,
		`{"env":{},"env":{"A":"1"}}`, `{"permissions":{"allow":["Read"],"allow":[]}}`} {
		os.WriteFile(path, []byte(content), 0o600)
		id := "bad" + strconv.Itoa(i)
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

// kept is the rules_kept that answers the pick id.
func kept(id string) func(env) bool {
	return func(e env) bool { return e.Ev["relay"] == "rules_kept" && e.Ev["request_id"] == id }
}

func TestAKeptRuleIsSaidToEveryDeviceAndGivenToTheRunningClaude(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	b := r.attach("B")
	a.user("hello")
	a.mustWait("answered", resultText("echo: hello"))
	for i, c := range []struct{ id, destination, cmd string }{
		{"p1", "localSettings", "make project"}, {"p2", "session", "make agent"}} {
		pick(a, c.id, c.destination, c.cmd)
		for _, who := range []*attached{a, b} {
			e := who.mustWait("kept "+c.id, kept(c.id))
			rules, _ := e.Ev["rules"].([]any)
			if e.Ev["by"] != "A" || e.Ev["destination"] != c.destination || e.Ev["live"] != nil ||
				len(rules) != 1 || rules[0] != "Bash("+c.cmd+")" {
				t.Errorf("%d: %v", i, e.Ev)
			}
		}
		// Claude reads the project's file by itself, and only in a while.
		// The relay's own requests to claude, one a line.
		asked, _ := os.ReadFile(filepath.Join(r.state, "relay.log"))
		if !slices.ContainsFunc(strings.Split(string(asked), "\n"), func(line string) bool {
			return strings.Contains(line, "apply_flag_settings") && strings.Contains(line, "Bash("+c.cmd+")")
		}) {
			t.Errorf("the running claude was not given %s: %s", c.cmd, asked)
		}
	}
	// Asleep: there is no claude to wait for.
	r.sleepNow(a)
	pick(a, "p3", "session", "make later")
	a.mustWait("kept while asleep", kept("p3"))
}

func TestARuleTheRunningClaudeDoesNotTakeIsSaid(t *testing.T) {
	for mode, why := range map[string]string{"norules": "it refused the rule", "dierules": ""} {
		r := newRig(t, "FAKE_CLAUDE_MODELS="+mode)
		r.start("w", "t", "--idle", "0")
		a := r.attach("A")
		a.user("hello")
		a.mustWait("answered", resultText("echo: hello"))
		pick(a, "p1", "session", "make")
		e := a.mustWait("kept all the same, "+mode, kept("p1"))
		got, _ := e.Ev["reason"].(string)
		if got != why || why != "" && e.Ev["live"] != false {
			t.Errorf("%s: %v", mode, e.Ev)
		}
	}
}

func TestARuleThatCannotBeKeptIsSaid(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answered", resultText("echo: hello"))
	refused := func(id, want string) {
		t.Helper()
		pick(a, id, "session", "make "+id)
		e := a.mustWait("refused "+id, rejectedRequest(id))
		if why, _ := e.Ev["reason"].(string); !strings.Contains(why, want) {
			t.Errorf("%s: %q", id, why)
		}
	}
	var full []keptRule
	for i := range maxKeptRules {
		c := "c" + strconv.Itoa(i)
		full = append(full, keptRule{"Bash", &c})
	}
	folder := folderOf(filepath.Join(r.home, "proj"))
	if err := saveRules(r.agentDir("w", "t"), sid, folder, full); err != nil {
		t.Fatal(err)
	}
	refused("full", "as many rules as it can")
	os.Remove(r.rulesPath())
	// A folder where the file goes: it cannot be written.
	if err := os.MkdirAll(filepath.Join(r.rulesPath(), "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	refused("unwritten", "could not be written")
}

func TestAProjectPickKeepsTheFilesMode(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("no modes here")
	}
	dir := t.TempDir()
	path := filepath.Join(dir, ".claude", "settings.local.json")
	c := "make"
	rules := []keptRule{{"Bash", &c}}
	mode := func() os.FileMode {
		st, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		return st.Mode().Perm()
	}
	if created, err := addProjectRules(dir, rules); err != nil || !created || mode() != 0o600 {
		t.Fatalf("a new file: created %v, %v, mode %o", created, err, mode())
	}
	os.Chmod(path, 0o640)
	d := "make two"
	if created, err := addProjectRules(dir, []keptRule{{"Bash", &d}}); err != nil || created || mode() != 0o640 {
		t.Errorf("created %v, %v, mode %o", created, err, mode())
	}
}

func TestAProjectPickDoesNotFollowALinkedFolder(t *testing.T) {
	dir, users := t.TempDir(), t.TempDir()
	if err := os.Symlink(users, filepath.Join(dir, ".claude")); err != nil {
		t.Skip("no symlinks here:", err)
	}
	c := "make"
	if _, err := addProjectRules(dir, []keptRule{{"Bash", &c}}); err != errSettingsLink {
		t.Errorf("got %v", err)
	}
	if left, _ := os.ReadDir(users); len(left) != 0 {
		t.Errorf("written through the link: %v", left)
	}
}

func TestAWriteMadeMeanwhileIsKept(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, ".claude", "settings.local.json")
	os.MkdirAll(filepath.Dir(path), 0o755)
	// What a level that is not changed holds stays as written.
	os.WriteFile(path, []byte(`{"hooks":{"a":1,"a":2},"permissions":{}}`), 0o600)
	wrote := false
	beforeReplace = func() {
		if !wrote {
			wrote = true
			os.WriteFile(path, []byte(`{"hooks":{"a":1,"a":2},"permissions":{"allow":["Bash(claude's own)"]}}`), 0o600)
		}
	}
	t.Cleanup(func() { beforeReplace = func() {} })
	c := "make"
	if _, err := addProjectRules(dir, []keptRule{{"Bash", &c}}); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(path)
	for _, want := range []string{"claude's own", "Bash(make)", `"a": 1`, `"a": 2`} {
		if !strings.Contains(string(b), want) {
			t.Errorf("%s was lost: %s", want, b)
		}
	}
	if left, _ := os.ReadDir(filepath.Dir(path)); len(left) != 1 {
		t.Errorf("left behind: %v", left)
	}
}

func TestTwoAgentsOfAProjectKeepEachOthersRules(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	r.start("w", "u", "--idle", "0")
	a := r.attach("A")
	b := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "u", "--label", "B"})
	var want []string
	for i := range 30 {
		var wg sync.WaitGroup
		for who, dev := range map[string]*attached{"a": a, "b": b} {
			cmd := who + strconv.Itoa(i)
			want = append(want, "Bash("+cmd+")")
			wg.Add(1)
			go func() {
				defer wg.Done()
				pick(dev, cmd, "localSettings", cmd)
			}()
		}
		wg.Wait()
		a.mustWait("kept a", kept("a"+strconv.Itoa(i)))
		b.mustWait("kept b", kept("b"+strconv.Itoa(i)))
	}
	var f struct{ Permissions struct{ Allow []string } }
	json.Unmarshal([]byte(r.settingsLocal(filepath.Join(r.home, "proj"))), &f)
	for _, w := range want {
		if !slices.Contains(f.Permissions.Allow, w) {
			t.Errorf("lost %s", w)
		}
	}
}

func TestANewSettingsFileIsKeptOutOfGit(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	for name, named := range map[string]string{"by default": "", "core.excludesfile": "my ignore",
		"ignored already": "", "HOME elsewhere": ""} {
		t.Run(name, func(t *testing.T) {
			if name == "HOME elsewhere" && runtime.GOOS != "windows" {
				t.Skip("on Windows alone the profile folder is not HOME")
			}
			// The rig's own git config and nothing of this machine's.
			r := newRig(t, "GIT_CONFIG_NOSYSTEM=1")
			gitHome := r.home
			if name == "HOME elsewhere" {
				gitHome = filepath.Join(r.home, "elsewhere")
				r.env = append(r.env, "HOME="+gitHome)
			}
			proj := filepath.Join(r.home, "proj")
			os.MkdirAll(proj, 0o755)
			git := func(args ...string) string {
				c := exec.Command("git", args...)
				c.Dir = proj
				// The relay's environment and nothing of the runner's.
				c.Env = r.env
				out, err := c.CombinedOutput()
				if err != nil {
					t.Fatalf("git %v: %s", args, out)
				}
				return string(out)
			}
			git("init", "-q")
			ignore := filepath.Join(gitHome, ".config", "git", "ignore")
			if named != "" {
				ignore = filepath.Join(r.home, named)
				git("config", "core.excludesfile", ignore)
				os.WriteFile(ignore, []byte("*.tmp"), 0o644) // no newline at its end
			}
			if name == "ignored already" {
				os.WriteFile(filepath.Join(proj, ".gitignore"), []byte(".claude/\n"), 0o644)
			}
			r.start("w", "t", "--idle", "0")
			a := r.attach("A")
			pick(a, "p1", "localSettings", "make")
			a.mustWait("kept", kept("p1"))
			b, _ := os.ReadFile(ignore)
			want := "**/.claude/settings.local.json\n"
			switch {
			case name == "ignored already":
				want = ""
			case named != "":
				want = "*.tmp\n" + want
			}
			if string(b) != want {
				t.Errorf("%s holds %q, want %q", ignore, b, want)
			}
			if s := git("status", "--porcelain", "-uall"); strings.Contains(s, "settings.local.json") {
				t.Errorf("git shows it: %s", s)
			}
			if _, err := os.Stat(filepath.Join(proj, ".gitignore")); name != "ignored already" && err == nil {
				t.Error("a .gitignore was made")
			}
		})
	}
}

func TestASlowGitHoldsNobodyElseUp(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a shell stands in for git")
	}
	real, err := exec.LookPath("git")
	if err != nil {
		t.Skip("no git")
	}
	slow := t.TempDir()
	os.WriteFile(filepath.Join(slow, "git"), []byte("#!/bin/sh\ncase \"$*\" in *git-common-dir*) sleep 40;; esac\nexec "+real+" \"$@\"\n"), 0o755)
	r := newRig(t, "PATH="+slow+":"+fakeDir+":/usr/bin:/bin")
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	b := r.attach("B")
	a.user("hello")
	b.mustWait("answered", resultText("echo: hello"))
	at := time.Now()
	pick(a, "p1", "localSettings", "make")
	time.Sleep(500 * time.Millisecond) // git is being asked
	b.user("still here")
	b.mustWait("another device's message", resultText("echo: still here"))
	if took := time.Since(at); took > 4*time.Second {
		t.Errorf("the other device waited %v", took)
	}
	e := a.mustWait("given up", rejectedRequest("p1"))
	if why, _ := e.Ev["reason"].(string); !strings.Contains(why, "did not answer in time") {
		t.Errorf("reason %q", why)
	}
	if took := time.Since(at); took > 15*time.Second {
		t.Errorf("git was waited for %v", took)
	}
}
