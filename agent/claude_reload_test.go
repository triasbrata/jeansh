package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// reloadRig is a rig whose claude's version is what the test writes into the
// returned func, looked at often, and restarted for after a short quiet.
func reloadRig(t *testing.T, extra ...string) (*rig, func(string)) {
	t.Helper()
	v := filepath.Join(t.TempDir(), "version")
	install := func(version string) {
		t.Helper()
		// The relay asks twice about the claude it starts (at its own start and
		// after claude's): a version installed before both would be taken for
		// the one running, which a real claude's binary cannot be.
		if _, err := os.Stat(v); err == nil {
			waitFor(t, "the relay to ask the version", 30*time.Second, func() bool {
				b, _ := os.ReadFile(v + ".reads")
				return strings.Count(string(b), "\n") >= 2
			})
		}
		if err := writeFileAtomic(v, []byte(version)); err != nil {
			t.Fatal(err)
		}
	}
	install("1.0.0 (fake)")
	r := newRig(t, append([]string{"FAKE_CLAUDE_VERSION_FILE=" + v,
		"JEANSH_AGENT_VERSION_CHECK=200ms", "JEANSH_AGENT_CLAUDE_SETTLE=400ms"}, extra...)...)
	t.Cleanup(func() {
		if !t.Failed() {
			return
		}
		// What the relay believed, for a failure seen only on a CI host.
		dir := r.agentDir("w", "t")
		for _, name := range []string{"meta.json", "diag.log", "log", "hook.log", "stderr.log"} {
			b, _ := os.ReadFile(filepath.Join(dir, name))
			for _, l := range strings.Split(string(b), "\n") {
				if name == "meta.json" || strings.Contains(l, "claude") && len(l) < 600 {
					t.Log(name+": ", l)
				}
			}
		}
	})
	return r, install
}

// sideBySide runs a test with the others, but not on Windows: there a loaded
// host takes longer to say claude's version than the relay waits.
func sideBySide(t *testing.T) {
	if runtime.GOOS != "windows" {
		t.Parallel()
	}
}

const reloadHeld = 1500 * time.Millisecond // well past the check and the quiet

func reloadedFor(v string) func(env) bool {
	return func(e env) bool { return e.typ() == "relay:claude_reloaded" && e.Ev["version"] == v }
}

// held fails when the agent restarts while something is in the way.
func (r *rig) held(why string, pid int) {
	r.t.Helper()
	time.Sleep(reloadHeld)
	if now := r.claudePid("w", "t"); now != pid {
		r.t.Fatalf("restarted %s", why)
	}
}

// An idle agent takes a newly installed claude: restarted on the same
// conversation, said once, and not again.
func TestIdleAgentTakesANewClaude(t *testing.T) {
	sideBySide(t)
	r, install := reloadRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	cpid := r.claudePid("w", "t")
	r.held("with no new version", cpid)

	install("2.0.0 (fake)")
	e := a.mustWait("reloaded", reloadedFor("2.0.0 (fake)"))
	if e.Ev["from"] != "1.0.0 (fake)" {
		t.Errorf("from %v", e.Ev["from"])
	}
	next := r.claudePid("w", "t")
	if next == 0 || next == cpid {
		t.Fatalf("claude %d, was %d", next, cpid)
	}
	a.user("again")
	a.mustWait("answer after", resultText("echo: again"))
	time.Sleep(reloadHeld)
	if a.count(relayIs("claude_reloaded")) != 1 || r.claudePid("w", "t") != next {
		t.Error("restarted twice")
	}
	if !strings.Contains(r.memory(sid), "hello") {
		t.Error("not the same conversation")
	}
	if out, _ := r.run(nil, "list"); strings.Contains(out, "claude_installed") {
		t.Errorf("still says a newer one waits: %s", out)
	}
}

// A turn that runs, or an ask that waits, is not interrupted.
func TestNewClaudeWaitsForTheTurnAndTheAsk(t *testing.T) {
	sideBySide(t)
	r, install := reloadRig(t)
	r.start("w", "t")
	a := r.attach("A")

	a.user("RUN ls")
	ask := a.mustWait("ask", isType("control_request"))
	cpid := r.claudePid("w", "t")
	install("2.0.0 (fake)")
	r.held("with an ask pending", cpid)
	a.send(map[string]any{"type": "control_response", "response": map[string]any{"subtype": "success",
		"request_id": ask.Ev["request_id"], "response": map[string]any{"behavior": "allow", "updatedInput": map[string]any{}}}})
	a.mustWait("reloaded after the turn", reloadedFor("2.0.0 (fake)"))

	a.user("HANG x")
	a.mustWait("hanging", func(e env) bool {
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "sleep 600 x")
	})
	cpid = r.claudePid("w", "t")
	install("3.0.0 (fake)")
	time.Sleep(reloadHeld)
	if r.claudePid("w", "t") != cpid {
		t.Fatal("restarted in the middle of a turn")
	}
	a.send(map[string]any{"type": "control_request", "request_id": "stop-1", "request": map[string]any{"subtype": "interrupt"}})
	a.mustWait("reloaded after the stop", reloadedFor("3.0.0 (fake)"))
}

// What could not be started again holds the restart: a sub-agent until it is
// done. A scheduled job does not (restore.go starts it again), nor does a
// wakeup: the relay holds it.
func TestNewClaudeWaitsForWhatItWouldKill(t *testing.T) {
	sideBySide(t)
	r, install := reloadRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("SUB 3 look")
	a.mustWait("sub-agent", resultText("launched look"))
	cpid := r.claudePid("w", "t")
	install("2.0.0 (fake)")
	r.held("with a sub-agent running", cpid)
	a.mustWait("reloaded once it is done", reloadedFor("2.0.0 (fake)"))

	a.user("WAKE 60")
	a.mustWait("wakeup", resultText("wakeup in 60"))
	cpid = r.claudePid("w", "t")
	install("3.0.0 (fake)")
	a.mustWait("reloaded with a wakeup", reloadedFor("3.0.0 (fake)"))
	if _, err := os.Stat(filepath.Join(r.agentDir("w", "t"), wakeupFile)); err != nil {
		t.Error("the wakeup was lost:", err)
	}
}

// A sleeping agent is not woken for a new claude: the next message starts it,
// and says so.
func TestSleepingAgentTakesANewClaudeWhenItWakes(t *testing.T) {
	sideBySide(t)
	r, install := reloadRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatal(out)
	}
	a.mustWait("sleeping", relayIs("sleeping"))
	install("2.0.0 (fake)")
	time.Sleep(reloadHeld)
	if a.count(relayIs("waking")) != 0 || r.agentState("w", "t") != "sleeping" {
		t.Fatal("woken for a new version")
	}
	a.user("back")
	a.mustWait("said", reloadedFor("2.0.0 (fake)"))
	a.mustWait("answer", resultText("echo: back"))
}

// The restart leaves the sleep setting as it was: the idle time goes on from
// the last thing said, not from the restart.
func TestNewClaudeKeepsTheIdleClock(t *testing.T) {
	sideBySide(t)
	r, install := reloadRig(t, "JEANSH_AGENT_CLAUDE_SETTLE=3s")
	r.start("w", "t", "--idle", "6s")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	install("2.0.0 (fake)")
	// The new claude, not `claude_reloaded`: that waits for `claude --version`,
	// and a relay asleep again by the time it answers does not say it yet.
	back := a.mustWait("restarted", func(e env) bool { return e.typ() == "relay:started" && e.Ev["resumed"] == true })
	slept := a.mustWait("sleeping again", func(e env) bool { return e.typ() == "relay:sleeping" && e.Seq > back.Seq })
	// The answer was a settle (3 s) old at the restart, so at most 3 s of the
	// 6 were left; a clock the restart set back would have all 6 to run.
	at := func(e env) time.Time {
		ts, err := time.Parse(time.RFC3339, fmt.Sprint(e.Ev["ts"]))
		if err != nil {
			t.Fatal(err)
		}
		return ts
	}
	if d := at(slept).Sub(at(back)); d > 5*time.Second {
		t.Errorf("slept %v after the restart: it set the idle clock back", d)
	}
}

// An agent nobody has spoken to has no conversation to come back to, so it is
// left alone until it has one.
func TestNewClaudeWaitsForAConversation(t *testing.T) {
	sideBySide(t)
	r, install := reloadRig(t)
	r.start("w", "t")
	cpid := r.claudePid("w", "t")
	install("2.0.0 (fake)")
	r.held("before the first message", cpid)
	a := r.attach("A")
	a.user("hello")
	a.mustWait("reloaded", reloadedFor("2.0.0 (fake)"))
}

// One try for each version: one that does not take cannot restart claude for
// ever.
func TestNewClaudeIsTriedOnce(t *testing.T) {
	s := &server{state: "running", childAlive: true, spoken: true,
		meta: &meta{ClaudeInstalled: "2.0.0 (fake)", ClaudeReloadFor: "1.0.0 (fake)"}}
	if !s.claudeReloadDueLocked() {
		t.Fatal("not due for a version not tried")
	}
	s.meta.ClaudeReloadFor = s.meta.ClaudeInstalled
	if s.claudeReloadDueLocked() {
		t.Fatal("tried again")
	}
}
