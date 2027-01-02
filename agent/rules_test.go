package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"
)

// forAgent is an Allow for this agent of each command.
func forAgent(cmds ...string) []any {
	var rules []any
	for _, c := range cmds {
		rules = append(rules, map[string]any{"toolName": "Bash", "ruleContent": c})
	}
	return []any{map[string]any{"type": "addRules", "behavior": "allow",
		"destination": "session", "rules": rules}}
}

func (a *attached) asks() (out []env) {
	for _, e := range a.snapshot() {
		if isAsk(e) {
			out = append(out, e)
		}
	}
	return out
}

// runsUnasked sends the command and wants it run with no new ask.
func (r *rig) runsUnasked(a *attached, cmd string) {
	r.t.Helper()
	ran, asked := countRan(r), len(a.asks())
	a.user("RUN " + cmd)
	waitFor(r.t, cmd+" to run unasked", 30*time.Second, func() bool {
		return countRan(r) == ran+1 || len(a.asks()) > asked
	})
	if len(a.asks()) > asked {
		r.t.Errorf("%q was asked for again", cmd)
		a.send(allowMsg(a.asks()[asked].Ev["request_id"].(string)))
		waitFor(r.t, cmd+" to run", 30*time.Second, func() bool { return countRan(r) == ran+1 })
	}
}

// isAsked sends the command, wants an ask for it, and denies it.
func isAsked(t *testing.T, a *attached, cmd string) {
	t.Helper()
	asked := len(a.asks())
	a.user("RUN " + cmd)
	waitFor(t, "an ask for "+cmd, 30*time.Second, func() bool { return len(a.asks()) > asked })
	a.send(denyMsg(a.asks()[asked].Ev["request_id"].(string)))
	a.mustWait("denied "+cmd, resultText("denied "+cmd))
}

// grant runs the first command and allows ups with it.
func grant(a *attached, cmd string, ups []any) {
	a.t.Helper()
	a.user("RUN " + cmd)
	rid := a.mustWait("ask", isAsk).Ev["request_id"].(string)
	a.send(allowWith(rid, ups))
	a.mustWait("ran "+cmd, resultText("ran "+cmd))
}

func (r *rig) sleepNow(a *attached) {
	r.t.Helper()
	// The turn's result may still be on its way to the relay.
	waitFor(r.t, "asleep", 30*time.Second, func() bool {
		_, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		return code == 0
	})
	a.mustWait("sleeping", relayIs("sleeping"))
}

func (r *rig) rulesPath() string {
	return filepath.Join(r.agentsRoot(), "w", "t", rulesFile)
}

// odd are commands whose rules read wrong if a flag or a quote is mistaken.
var odd = []string{`make a b`, `echo "a (b) c" 'd'`, `ls *.go`, `npm run:*`,
	`printf 'x\)y' \\ z`, `q) Bash y`, `cut -d, -f1`}

func TestRulesForThisAgentOutliveASleep(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	grant(a, odd[0], forAgent(odd...))
	r.sleepNow(a)
	for _, cmd := range odd {
		r.runsUnasked(a, cmd)
	}
	isAsked(t, a, "make another")
	st, err := os.Stat(r.rulesPath())
	if err != nil {
		t.Fatal(err)
	}
	if got := st.Mode().Perm(); got != 0o600 && runtime.GOOS != "windows" {
		t.Errorf("rules.json is %v", got)
	}
}

// A stop by the person forgets the rules; the app's stop for a reload, after
// which it starts the agent again, keeps them.
func TestAStopForgetsTheRulesAndAReloadDoesNot(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	grant(a, "make x", forAgent("make x"))
	again := func(args ...string) *attached {
		t.Helper()
		if out, code := r.run(nil, append([]string{"stop", "--ws", "w", "--tab", "t"}, args...)...); code != 0 {
			t.Fatalf("stop: %s", out)
		}
		r.start("w", "t", "--resume", sid)
		return r.attach("A", "--from", "999999")
	}
	b := again("--reload")
	r.runsUnasked(b, "make x")
	c := again()
	isAsked(t, c, "make x")
}

func TestOnlyWhatClaudeHoldsForItsProcessIsKept(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("RUN make x")
	rid := a.mustWait("ask", isAsk).Ev["request_id"].(string)
	// Refused by the relay: never given to claude.
	a.send(allowWith(rid, []any{addRule("userSettings", "make refused")}))
	a.mustWait("rejected", isType("relay:rejected"))
	deny := denyMsg(rid)
	deny["response"].(map[string]any)["response"].(map[string]any)["updatedPermissions"] = forAgent("make denied")
	a.send(deny)
	a.mustWait("denied", resultText("denied make x"))
	// Too late: the ask is answered.
	a.send(allowWith(rid, forAgent("make late")))
	a.mustWait("dropped", isType("relay:dropped_answer"))
	// The project's rules are claude's to save.
	a.user("RUN make project")
	waitFor(t, "second ask", 30*time.Second, func() bool { return len(a.asks()) == 2 })
	a.send(allowWith(a.asks()[1].Ev["request_id"].(string), []any{addRule("localSettings", "make project")}))
	a.mustWait("ran", resultText("ran make project"))
	r.sleepNow(a)
	for _, cmd := range []string{"make refused", "make denied", "make late", "make project"} {
		isAsked(t, a, cmd)
	}
	if b, err := os.ReadFile(r.rulesPath()); err == nil {
		t.Errorf("rules were kept: %s", b)
	}
}

func TestADamagedRulesFileGivesNoRules(t *testing.T) {
	for name, damage := range map[string]func(string) string{
		"cut short":    func(s string) string { return s[:len(s)-2] },
		"one bad rule": func(s string) string { return strings.Replace(s, `"rules":[`, `"rules":[{"toolName":"Bash(x)"},`, 1) },
		"empty content": func(s string) string {
			return strings.Replace(s, `"rules":[`, `"rules":[{"toolName":"Bash","ruleContent":""},`, 1)
		},
		"another session": func(s string) string {
			return strings.Replace(s, `"session":"`, `"session":"x`, 1)
		},
		"another folder": func(s string) string {
			return strings.Replace(s, `"cwd":"`, `"cwd":"x`, 1)
		},
		"content of a star": func(s string) string {
			return strings.Replace(s, `"rules":[`, `"rules":[{"toolName":"Bash","ruleContent":"*"},`, 1)
		},
		"a name read as a flag": func(s string) string {
			return strings.Replace(s, `"rules":[`, `"rules":[{"toolName":"--dangerously-skip-permissions","ruleContent":"/x"},`, 1)
		},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			r.start("w", "t", "--idle", "0")
			a := r.attach("A")
			grant(a, "make x", forAgent("make x"))
			r.sleepNow(a)
			b, err := os.ReadFile(r.rulesPath())
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(r.rulesPath(), []byte(damage(string(b))), 0o600); err != nil {
				t.Fatal(err)
			}
			isAsked(t, a, "make x")
		})
	}
}

// The conversation may go on under another session id than the rules were
// allowed in: they are still the agent's.
func TestRulesFollowTheAgentsSession(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	grant(a, "make x", forAgent("make x"))
	a.user("NEWSID")
	a.mustWait("the new id coming", resultText("new id next"))
	a.user("hi")
	a.mustWait("session changed", relayIs("session_changed"))
	a.mustWait("answer", resultText("echo: hi"))
	r.sleepNow(a)
	r.runsUnasked(a, "make x")
}

func TestRuleListsSayEachRuleWhereItMeansTheSame(t *testing.T) {
	rule := func(tool, content string) keptRule { return keptRule{tool, &content} }
	settings, allowed := ruleLists([]keptRule{
		{ToolName: "WebSearch"},
		rule("Bash", "/usr/bin/make (x) y"),
		rule("Edit", "//etc/a b/**"),
		rule("Edit", "src/**"),
		rule("WebFetch", "domain:example.com"),
		rule("Edit", "/app/(auth)/**"),
		rule("Read", "/my dir/**"),
		rule("Edit", "/a (b) c/**"), // cut apart at the space after `\)`
	})
	wantSettings := []string{"WebSearch", `Bash(/usr/bin/make \(x\) y)`, "Edit(//etc/a b/**)", "Edit(src/**)", "WebFetch(domain:example.com)"}
	wantAllowed := []string{`Edit(/app/\(auth\)/**)`, "Read(/my dir/**)"}
	if !slices.Equal(settings, wantSettings) || !slices.Equal(allowed, wantAllowed) {
		t.Errorf("settings %q\nallowed %q", settings, allowed)
	}
}

// Both flags reach claude, beside the hooks every agent gets.
func TestTheRulesReachClaudeAtAWake(t *testing.T) {
	r := newRig(t)
	args := filepath.Join(r.home, "args")
	r.env = append(r.env, "FAKE_CLAUDE_ARGS="+args)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	grant(a, "make x", []any{map[string]any{"type": "addRules", "behavior": "allow", "destination": "session",
		"rules": []any{map[string]any{"toolName": "Bash", "ruleContent": "make x"},
			map[string]any{"toolName": "Edit", "ruleContent": "/src/**"}}}})
	r.sleepNow(a)
	r.runsUnasked(a, "make x")
	b, err := os.ReadFile(args)
	if err != nil {
		t.Fatal(err)
	}
	given := strings.Split(string(b), "\n")
	if i := slices.Index(given, "Edit(/src/**)"); i < 1 || given[i-1] != "--allowedTools" {
		t.Errorf("the project path is not in --allowedTools: %q", given)
	}
	i := slices.Index(given, "--settings")
	if i < 0 {
		t.Fatalf("no --settings: %q", given)
	}
	s, err := os.ReadFile(given[i+1])
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`"allow":["Bash(make x)"]`, `"hooks":`, "PreToolUse"} {
		if !strings.Contains(string(s), want) {
			t.Errorf("the settings lack %q: %s", want, s)
		}
	}
}

// `Bash(*)` asks in the live claude and is the whole tool when read again from
// text: it is not kept.
func TestAContentOfStarAloneIsNotKept(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	grant(a, "make x", forAgent("*"))
	r.sleepNow(a)
	isAsked(t, a, "make anything")
}

// Claude adds no rule from these answers, or asked for none with them: the
// relay keeps none either.
func TestNoRulesFromAnAnswerClaudeDoesNotTake(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	response := func(m map[string]any) map[string]any { return m["response"].(map[string]any) }
	given := func(m map[string]any) map[string]any { return response(m)["response"].(map[string]any) }
	refused := map[string]func(map[string]any){
		"make error":   func(m map[string]any) { response(m)["subtype"] = "error"; response(m)["error"] = "no" },
		"make input":   func(m map[string]any) { given(m)["updatedInput"] = "x" },
		"make noinput": func(m map[string]any) { delete(given(m), "updatedInput") },
		"make tooluse": func(m map[string]any) { given(m)["toolUseID"] = 5 },
	}
	for cmd, bend := range refused {
		asked := len(a.asks())
		a.user("RUN " + cmd)
		waitFor(t, "an ask for "+cmd, 30*time.Second, func() bool { return len(a.asks()) > asked })
		m := allowWith(a.asks()[asked].Ev["request_id"].(string), forAgent(cmd))
		bend(m)
		a.send(m)
		a.mustWait("answered "+cmd, resultText(cmd))
	}
	// A null content refuses the whole answer, and the ask stays open.
	asked := len(a.asks())
	a.user("RUN make null")
	waitFor(t, "an ask", 30*time.Second, func() bool { return len(a.asks()) > asked })
	rid := a.asks()[asked].Ev["request_id"].(string)
	a.send(allowWith(rid, []any{map[string]any{"type": "addRules", "behavior": "allow", "destination": "session",
		"rules": []any{map[string]any{"toolName": "Bash", "ruleContent": nil}}}}))
	a.mustWait("refused", func(e env) bool {
		return e.typ() == "relay:rejected" && e.Ev["reason"] == nullContent
	})
	a.send(denyMsg(rid))
	a.mustWait("denied", resultText("denied make null"))
	// An ask that is no permission's gets no rule from its answer.
	asked = len(a.asks())
	a.user("HOOKASK")
	waitFor(t, "the hook's ask", 30*time.Second, func() bool { return len(a.asks()) > asked })
	rid = a.asks()[asked].Ev["request_id"].(string)
	a.send(allowWith(rid, forAgent("make hook")))
	a.mustWait("answered", answered(rid))
	waitFor(t, "claude has it", 30*time.Second, func() bool {
		b, _ := os.ReadFile(filepath.Join(r.state, "responses.log"))
		return strings.Contains(string(b), rid)
	})
	r.sleepNow(a)
	if b, err := os.ReadFile(r.rulesPath()); err == nil {
		t.Errorf("rules were kept: %s", b)
	}
	isAsked(t, a, "make anything")
}

// The same words mean another thing in another folder: a project moved there
// and reloaded starts with no rules, the relay that kept them gone.
func TestRulesStayInTheFolderTheyWereAllowedIn(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	grant(a, "make x", forAgent("make x"))
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--reload"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	other := filepath.Join(r.home, "other")
	if err := os.MkdirAll(other, 0o755); err != nil {
		t.Fatal(err)
	}
	r.start("w", "t", "--resume", sid, "--cwd", other)
	isAsked(t, r.attach("B", "--from", "999999"), "make x")
}

// releases makes the folders relA and relB and the link current to relA; point
// moves the link.
func (r *rig) releases() (current string, point func(rel string)) {
	r.t.Helper()
	current = filepath.Join(r.home, "current")
	point = func(rel string) {
		r.t.Helper()
		dir := filepath.Join(r.home, rel)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			r.t.Fatal(err)
		}
		os.Remove(current)
		if err := os.Symlink(dir, current); err != nil {
			r.t.Skip("no symlinks here:", err)
		}
	}
	point("relB")
	point("relA")
	return current, point
}

// A link moved while the agent slept is another folder: the same words would
// mean other files there.
func TestRulesDoNotFollowALinkMovedWhileTheAgentSlept(t *testing.T) {
	r := newRig(t)
	current, point := r.releases()
	r.start("w", "t", "--idle", "0", "--cwd", current)
	a := r.attach("A")
	grant(a, "make x", forAgent("make x"))
	r.sleepNow(a)
	point("relB")
	isAsked(t, a, "make x")
}

// The rules were allowed where claude runs, not where its link points by the
// time the answer comes.
func TestARuleIsForTheFolderClaudeRunsInNotWhereTheLinkWent(t *testing.T) {
	r := newRig(t)
	current, point := r.releases()
	r.start("w", "t", "--idle", "0", "--cwd", current)
	a := r.attach("A")
	point("relB")
	grant(a, "make x", forAgent("make x"))
	r.sleepNow(a)
	isAsked(t, a, "make x")
}

// One folder by two paths, as /tmp and /private/tmp on a Mac, is one folder.
func TestRulesOfOneFolderByTwoPathsAreKept(t *testing.T) {
	r := newRig(t)
	current, _ := r.releases()
	sid := r.start("w", "t", "--cwd", current)
	a := r.attach("A")
	grant(a, "make x", forAgent("make x"))
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--reload"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	r.start("w", "t", "--resume", sid, "--cwd", filepath.Join(r.home, "relA"))
	r.runsUnasked(r.attach("B", "--from", "999999"), "make x")
}

// A rules file holding more than the relay keeps, as a hand or another version
// may write one, gives no more than the bounds. A folder that cannot be told
// gives nothing, whatever the file says.
func TestTheBoundsHoldForAFileReadToo(t *testing.T) {
	dir := t.TempDir()
	var many, long []keptRule
	for i := range 3 * maxKeptRules {
		c := fmt.Sprint("make ", i)
		many = append(many, keptRule{"Bash", &c})
	}
	for i := range 8 {
		c := fmt.Sprint(i, strings.Repeat("x", 1500))
		long = append(long, keptRule{"Bash", &c})
	}
	saveRules(dir, "s", "/p", many)
	if got := loadRules(dir, "s", "/p"); len(got) != maxKeptRules {
		t.Errorf("%d rules read", len(got))
	}
	saveRules(dir, "s", "/p", long)
	got := loadRules(dir, "s", "/p")
	size := 0
	for _, k := range got {
		size += len(k.String())
	}
	if size > maxKeptBytes || len(got) == 0 {
		t.Errorf("%d rules of %d bytes read", len(got), size)
	}
	gone := folderOf(filepath.Join(dir, "gone"))
	saveRules(dir, "s", gone, many)
	if got := loadRules(dir, "s", gone); gone != "" || got != nil {
		t.Errorf("folder %q gives %d rules", gone, len(got))
	}
}

// A stop that never gets to its end has forgotten the rules already.
func TestAStopCutShortHasForgottenTheRules(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	grant(a, "make x", forAgent("make x"))
	// A wake writes them into the agent's settings file too.
	r.sleepNow(a)
	r.runsUnasked(a, "make x")
	settings := filepath.Join(r.agentsRoot(), "w", "t", settingsFile)
	if _, err := os.Stat(settings); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the turn's end", 30*time.Second, func() bool {
		m, err := readMetaFor(r, "w", "t")
		return err == nil && m.Turn != nil && !*m.Turn
	})
	p := filepath.Join(r.agentsRoot(), "w", "t", "meta.json")
	b, err := readFileRetry(p)
	if err != nil {
		t.Fatal(err)
	}
	// A folder in its place: the relay may still write the file, and that would
	// put a good one back.
	waitFor(t, "the file out of the way", 30*time.Second, func() bool {
		os.Remove(p)
		return os.Mkdir(p, 0o700) == nil
	})
	// The cleanup's stop needs it back.
	defer func() {
		os.Remove(p)
		os.WriteFile(p, b, 0o600)
	}()
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code == 0 {
		t.Fatalf("the stop was not cut short: %s", out)
	}
	for _, f := range []string{r.rulesPath(), settings} {
		if b, err := os.ReadFile(f); err == nil {
			t.Errorf("rules were left: %s", b)
		}
	}
}

// Many long rules could make a command line claude does not start from: past
// the bounds the newest are not kept.
func TestTheKeptRulesAreBounded(t *testing.T) {
	var many []keptRule
	for i := range 3 * maxKeptRules {
		c := fmt.Sprint("make ", i)
		many = append(many, keptRule{"Bash", &c})
	}
	kept := addKept(nil, many)
	if len(kept) != maxKeptRules || *kept[maxKeptRules-1].RuleContent != fmt.Sprint("make ", maxKeptRules-1) {
		t.Errorf("%d rules kept", len(kept))
	}

	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	var long []string
	for i := range 8 {
		long = append(long, fmt.Sprint(i, strings.Repeat("x", 1500)))
	}
	grant(a, "make x", forAgent(long...))
	var f keptRules
	waitFor(t, "the rules kept", 30*time.Second, func() bool {
		b, err := os.ReadFile(r.rulesPath())
		return err == nil && json.Unmarshal(b, &f) == nil
	})
	size := 0
	for _, k := range f.Rules {
		size += len(k.String())
	}
	if size > maxKeptBytes || len(f.Rules) == 0 || *f.Rules[0].RuleContent != long[0] {
		t.Errorf("%d rules of %d bytes kept", len(f.Rules), size)
	}
}

func TestParseKeptRuleRoundTrip(t *testing.T) {
	cases := []string{
		"Bash(git:*)",
		"Bash(git status)",
		`Bash(printf 'x\)y' \\ z)`,
		"Edit(//tmp/a.txt)",
		"Read(~/notes.md)",
		"WebFetch",
		"mcp__github__list_issues",
	}
	for _, raw := range cases {
		r, ok := parseKeptRule(raw)
		if !ok {
			t.Fatalf("parseKeptRule(%q) failed", raw)
		}
		if got := r.String(); got != raw {
			t.Errorf("parseKeptRule(%q).String() = %q", raw, got)
		}
	}
	for _, bad := range []string{"", "Bash(*)", "Bash()", "--flag(x)", "Bash(unclosed"} {
		if _, ok := parseKeptRule(bad); ok {
			t.Errorf("parseKeptRule(%q) unexpectedly succeeded", bad)
		}
	}
}

func TestACPSuggestedRulesAndMatcher(t *testing.T) {
	folder := t.TempDir()
	// Safe simple Bash command suggests prefix wildcard.
	gitRules := acpSuggestedRules("Bash", map[string]any{"command": "git status"}, folder)
	if len(gitRules) != 1 || gitRules[0].String() != "Bash(git:*)" {
		t.Fatalf("git status suggested = %v; want [Bash(git:*)]", gitRules)
	}
	// Unsafe/destructive command never widens to wildcard prefix.
	rmRules := acpSuggestedRules("Bash", map[string]any{"command": "rm -rf /tmp/foo"}, folder)
	if len(rmRules) != 1 || rmRules[0].String() != "Bash(rm -rf /tmp/foo)" {
		t.Fatalf("rm suggested = %v; want exact [Bash(rm -rf /tmp/foo)]", rmRules)
	}
	// Chained command never widens to prefix wildcard.
	chainRules := acpSuggestedRules("Bash", map[string]any{"command": "git status && rm -rf /tmp/foo"}, folder)
	if len(chainRules) != 1 || chainRules[0].String() != "Bash(git status && rm -rf /tmp/foo)" {
		t.Fatalf("chained suggested = %v; want exact command", chainRules)
	}
	// MCP tool suggests whole tool.
	mcpRules := acpSuggestedRules("mcp__github__list_issues", map[string]any{"repo": "wren"}, folder)
	if len(mcpRules) != 1 || mcpRules[0].String() != "mcp__github__list_issues" {
		t.Fatalf("mcp suggested = %v; want [mcp__github__list_issues]", mcpRules)
	}

	// Prefix rule matches related git commands, rejects non-boundary / chained / unrelated commands.
	gitRule := gitRules[0]
	if !ruleMatchesCall(gitRule, "Bash", map[string]any{"command": "git diff --stat"}, folder) {
		t.Error("Bash(git:*) should match git diff --stat")
	}
	if !ruleMatchesCall(gitRule, "Bash", map[string]any{"command": "git"}, folder) {
		t.Error("Bash(git:*) should match bare git")
	}
	for _, reject := range []string{
		"gitk",
		"rm -rf /tmp/foo",
		"git status && rm -rf /tmp/foo",
		"git status; rm -rf /tmp/foo",
		"git status | sh",
		"git $(rm -rf /tmp/foo)",
	} {
		if ruleMatchesCall(gitRule, "Bash", map[string]any{"command": reject}, folder) {
			t.Errorf("Bash(git:*) must NOT match %q", reject)
		}
	}

	// Project deny rule overrides session/project allow rule.
	denyRule, ok := parseKeptRule("Bash(git push:*)")
	if !ok {
		t.Fatal("parse deny rule failed")
	}
	if _, _, matched := matchRememberedRule([]keptRule{gitRule}, nil, []keptRule{denyRule}, "Bash", map[string]any{"command": "git push origin main"}, folder); matched {
		t.Error("deny rule should block auto-allow")
	}
	if rule, dest, matched := matchRememberedRule([]keptRule{gitRule}, nil, []keptRule{denyRule}, "Bash", map[string]any{"command": "git status"}, folder); !matched || dest != "session" || rule.String() != "Bash(git:*)" {
		t.Errorf("matchRememberedRule(git status) = (%v, %q, %v); want (Bash(git:*), session, true)", rule, dest, matched)
	}

	// File rule matches Write/Edit on the same file, not another file.
	filePath := filepath.Join(folder, "main.go")
	editRules := acpSuggestedRules("Write", map[string]any{"file_path": filePath}, folder)
	if len(editRules) != 1 || editRules[0].ToolName != "Edit" {
		t.Fatalf("Write suggested = %v; want Edit(<path>)", editRules)
	}
	if !ruleMatchesCall(editRules[0], "Edit", map[string]any{"file_path": filePath}, folder) {
		t.Error("Edit rule should match Edit on same file")
	}
	if ruleMatchesCall(editRules[0], "Edit", map[string]any{"file_path": filepath.Join(folder, "other.go")}, folder) {
		t.Error("Edit rule must not match a different file")
	}

	// Antigravity capitalized Path key matches without locations fallback.
	agyEditRules := acpSuggestedRules("Edit", map[string]any{"Path": filePath}, folder)
	if len(agyEditRules) != 1 || agyEditRules[0].String() != editRules[0].String() {
		t.Fatalf("Edit with Path suggested = %v; want %v", agyEditRules, editRules)
	}
	if !ruleMatchesCall(agyEditRules[0], "Edit", map[string]any{"TargetFile": filePath}, folder) {
		t.Error("Edit rule should match TargetFile on same file")
	}

	// Long safe Bash command (> 300 chars) still suggests prefix wildcard.
	longGitCmd := "git commit -m " + strings.Repeat("a", 340)
	longGitRules := acpSuggestedRules("Bash", map[string]any{"command": longGitCmd}, folder)
	if len(longGitRules) != 1 || longGitRules[0].String() != "Bash(git:*)" {
		t.Fatalf("long git command suggested = %v; want [Bash(git:*)]", longGitRules)
	}
	if !ruleMatchesCall(longGitRules[0], "Bash", map[string]any{"command": longGitCmd}, folder) {
		t.Error("Bash(git:*) should match long git command")
	}

	// Long chained command (301..2000 chars) still suggests exact rule.
	longChainCmd := "rm -f /tmp/x && echo " + strings.Repeat("b", 320)
	longChainRules := acpSuggestedRules("Bash", map[string]any{"command": longChainCmd}, folder)
	if len(longChainRules) != 1 || longChainRules[0].String() != "Bash("+longChainCmd+")" {
		t.Fatalf("long chained command suggested = %v; want exact command", longChainRules)
	}
	if !ruleMatchesCall(longChainRules[0], "Bash", map[string]any{"command": longChainCmd}, folder) {
		t.Error("long exact rule should match identical command")
	}

	// Real agy run_command, edit_file, and MCP (kind:"other" + args fallback) mapping.
	tool1, in1 := mapACPToolCallWithMeta(
		"execute", "run_command", "rm -f /tmp/x && echo done",
		[]byte(`{"CommandLine":"rm -f /tmp/x && echo done","Cwd":"/tmp","WaitMsBeforeAsync":5000,"toolSummary":"Run probe"}`),
		nil, "",
	)
	if tool1 != "Bash" || in1["command"] != "rm -f /tmp/x && echo done" {
		t.Fatalf("mapACPToolCallWithMeta(run_command) = (%q, %#v)", tool1, in1)
	}
	tool2, in2 := mapACPToolCallWithMeta(
		"other", "mcp__github__list_issues", "List GitHub issues",
		[]byte(`{}`), []byte(`{"repo":"wren"}`), "",
	)
	if tool2 != "mcp__github__list_issues" || in2["repo"] != "wren" {
		t.Fatalf("mapACPToolCallWithMeta(mcp) = (%q, %#v)", tool2, in2)
	}
	tool3, in3 := mapACPToolCallWithMeta(
		"edit", "edit_file", "Edit main.go",
		[]byte(`{"Path":"`+filepath.ToSlash(filePath)+`"}`), nil, "",
	)
	if tool3 != "Edit" || in3["file_path"] != filepath.ToSlash(filePath) {
		t.Fatalf("mapACPToolCallWithMeta(edit_file) = (%q, %#v)", tool3, in3)
	}
}
