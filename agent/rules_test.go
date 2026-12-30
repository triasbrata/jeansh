package main

import (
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
