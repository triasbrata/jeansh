package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

// listRow is one agent's row of `list`, as JSON.
func (r *rig) listRow(ws, tab string) map[string]any {
	r.t.Helper()
	out, _ := r.run(nil, "list")
	var l struct{ Agents []map[string]any }
	json.Unmarshal([]byte(out), &l)
	for _, a := range l.Agents {
		if a["ws"] == ws && a["tab"] == tab {
			return a
		}
	}
	r.t.Fatalf("no agent %s/%s in %s", ws, tab, out)
	return nil
}

func num(v any) int64 { f, _ := v.(float64); return int64(f) }

func (r *rig) setIdle(ws, tab, v string) {
	r.t.Helper()
	if out, code := r.run(nil, "idle", "--ws", ws, "--tab", tab, "--set", v); code != 0 {
		r.t.Fatalf("idle --set %s: %d %s", v, code, out)
	}
}

func (r *rig) noSleepCommand() {
	r.t.Helper()
	var env []string
	for _, e := range r.env {
		if !strings.HasPrefix(e, "JEANSH_AGENT_TEST_SLEEP=") {
			env = append(env, e)
		}
	}
	r.env = env
}

// Sleeping is not something a person can ask for: only the idle time the user
// set puts an agent to sleep.
func TestNobodyCanPutAnAgentToSleepOnRequest(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	r.noSleepCommand()
	r.start("w", "t")
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 2 || !strings.Contains(out, "not put to sleep on request") {
		t.Errorf("the command: %d %s", code, out)
	}
	// Past the command's own refusal, the relay refuses a client that asks it directly.
	r.env = append(r.env, "JEANSH_AGENT_TEST_SLEEP=1")
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 3 || !strings.Contains(out, "cannot be put to sleep on request") {
		t.Errorf("the relay: %d %s", code, out)
	}
	time.Sleep(300 * time.Millisecond)
	if st := r.agentState("w", "t"); st != "running" {
		t.Fatalf("the agent is %s after a request to sleep", st)
	}
}

// The user sets the time, for the host and for one agent, and a running agent
// takes it at once.
func TestIdleTimeIsSetPerHostAndPerAgentAndAppliedLive(t *testing.T) {
	r := newRig(t)
	if out, code := r.run(nil, "idle", "--default", "5m"); code != 0 {
		t.Fatalf("idle --default: %d %s", code, out)
	}
	r.start("w", "t")
	a := r.attach("A")
	row := r.listRow("w", "t")
	if num(row["idle_secs"]) != 300 || row["idle_set"] != nil {
		t.Errorf("the host's 5 minutes: %v", row)
	}
	// The host's value, changed, reaches the running agent with no restart.
	r.run(nil, "idle", "--default", "400ms")
	a.mustWait("sleeps after the host's new time", relayIs("sleeping"))

	// The agent's own value wins over the host's, and says so to every device.
	a.user("wake up")
	a.mustWait("answer", resultText("echo: wake up"))
	r.setIdle("w", "t", "never")
	got := a.mustWait("told", func(e env) bool { return e.typ() == "relay:settings_changed" && e.Ev["idle_set"] == "0s" })
	if num(got.Ev["idle_secs"]) != 0 {
		t.Errorf("never is %v", got.Ev["idle_secs"])
	}
	row = r.listRow("w", "t")
	if row["idle_set"] != "0s" || num(row["idle_secs"]) != 0 {
		t.Errorf("never in list: %v", row)
	}
	// A bad value is refused and changes nothing.
	if out, code := r.run(nil, "idle", "--ws", "w", "--tab", "t", "--set", "soon"); code != 2 {
		t.Errorf("a bad value: %d %s", code, out)
	}
	if r.listRow("w", "t")["idle_set"] != "0s" {
		t.Error("a bad value changed the setting")
	}
	// "default" follows the host again.
	r.setIdle("w", "t", "default")
	row = r.listRow("w", "t")
	if row["idle_set"] != nil || num(row["idle_secs"]) != 1 {
		t.Errorf("back on the host's 400ms: %v", row)
	}
}

func TestNeverNeverSleeps(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	r.setIdle("w", "t", "never")
	// The host's time comes after: set first, it could put a slow host's agent
	// to sleep before "never" reached it.
	r.run(nil, "idle", "--default", "300ms")
	time.Sleep(1500 * time.Millisecond)
	if a.count(relayIs("sleeping")) != 0 || r.agentState("w", "t") != "running" {
		t.Fatal("an agent set to never sleep slept")
	}
	if row := r.listRow("w", "t"); row["sleep_at"] != nil {
		t.Errorf("a time to sleep for an agent that never does: %v", row["sleep_at"])
	}
	// And the same, the other way round, is what the setting is for: the same
	// agent with a time does sleep.
	r.setIdle("w", "t", "300ms")
	a.mustWait("sleeps with a time set", relayIs("sleeping"))
}

// An agent set before it ever ran keeps its own setting over a restart of its
// relay, and an agent that is not running takes it into its meta.
func TestAgentSettingSurvivesAndIsTakenWhileNotRunning(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_SLEEP_LINGER=300ms")
	r.run(nil, "idle", "--default", "30m")
	r.start("w", "t", "--idle", "300ms")
	a := r.attach("A")
	a.mustWait("sleeps", relayIs("sleeping"))
	a.close()
	waitFor(t, "the relay to leave", 6*time.Second, func() bool { return !r.alive("w", "t") })
	r.setIdle("w", "t", "never") // no relay: written to meta
	if m, _ := readMetaFor(r, "w", "t"); m.IdleOverride != "0s" {
		t.Fatalf("meta %q", m.IdleOverride)
	}
	r.start("w", "t") // no --idle: the agent's own setting stays
	row := r.listRow("w", "t")
	if row["idle_set"] != "0s" || num(row["idle_secs"]) != 0 {
		t.Errorf("after the restart: %v", row)
	}
}

// A scheduled job lives in claude's memory: closing claude would end it.
func TestScheduledJobPreventsSleepUntilItIsCancelled(t *testing.T) {
	r := newRig(t)
	// The idle time is set once the job is there, so no sleep can come before it.
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("CRON every minute")
	a.mustWait("scheduled", resultText("scheduled every minute"))
	r.setIdle("w", "t", "300ms")
	time.Sleep(1500 * time.Millisecond)
	if a.count(relayIs("sleeping")) != 0 || r.agentState("w", "t") != "running" {
		t.Fatal("slept with a scheduled job active")
	}
	row := r.listRow("w", "t")
	if num(row["cron"]) != 1 || row["sleep_at"] != nil {
		t.Errorf("list with a job: cron %v sleep_at %v", row["cron"], row["sleep_at"])
	}
	a.user("CRONDEL c001")
	a.mustWait("cancelled", resultText("deleted c001"))
	a.mustWait("sleeps once nothing is scheduled", relayIs("sleeping"))
}

// Two jobs hold the agent until both are cancelled, however many are made.
func TestEveryScheduledJobHoldsTheAgent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("CRON one")
	a.mustWait("first", resultText("scheduled one"))
	a.user("CRON two")
	a.mustWait("second", resultText("scheduled two"))
	a.user("CRONDEL c001")
	a.mustWait("one cancelled", resultText("deleted c001"))
	r.setIdle("w", "t", "300ms")
	time.Sleep(1200 * time.Millisecond)
	if a.count(relayIs("sleeping")) != 0 || num(r.listRow("w", "t")["cron"]) != 1 {
		t.Fatal("slept with a job left, or counted wrongly")
	}
	a.user("CRONDEL c002")
	a.mustWait("sleeps with none left", relayIs("sleeping"))
}

// A wakeup counts until its time has passed, and the idle clock starts then:
// the agent does not sleep the instant the last thing holding it lets go.
func TestIdleClockStartsOnlyWhenTheLastJobIsOver(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_CRON_GRACE=200ms")
	r.start("w", "t", "--idle", "1s")
	a := r.attach("A")
	t0 := time.Now()
	a.user("WAKE 1")
	a.mustWait("scheduled", resultText("wakeup in 1"))
	a.mustWait("sleeps in the end", relayIs("sleeping"))
	// The job is over at about 1.2 s, and one idle second follows.
	if d := time.Since(t0); d < 2*time.Second {
		t.Errorf("slept after %v: the clock ran while the wakeup was waiting", d)
	}
}

// A turn claude began by itself (a job fired) holds the agent as a turn does,
// and background tasks as before; nothing is held once they are over.
func TestStatusInListShowsWhatHoldsAndWhenItSleeps(t *testing.T) {
	r := newRig(t)
	// An idle time no test run reaches: only what `list` says is checked here.
	r.start("w", "t", "--idle", "1h")
	a := r.attach("A")
	waitFor(t, "a time to sleep", 3*time.Second, func() bool { return num(r.listRow("w", "t")["sleep_at"]) > 0 })
	at := num(r.listRow("w", "t")["sleep_at"])
	if d := time.Until(time.UnixMilli(at)); d <= 59*time.Minute || d > time.Hour {
		t.Errorf("sleep_at is %v from now", d)
	}
	a.user("BG 2 job")
	a.mustWait("started", resultText("started job"))
	waitFor(t, "the task listed", 3*time.Second, func() bool { return num(r.listRow("w", "t")["bg"]) == 1 })
	if r.listRow("w", "t")["sleep_at"] != nil {
		t.Error("a time to sleep while a task runs")
	}
	a.mustWait("the task ends", subtypeIs("task_notification"))
	waitFor(t, "nothing running", 3*time.Second, func() bool { return r.listRow("w", "t")["bg"] == nil })
}

// A restart for a new mode is not refused while tasks or jobs hold the agent:
// it waits and then applies by itself.
func TestRestartWaitsForBackgroundTasksThenApplies(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t", "--idle", "0", "--permission-mode", "acceptEdits")
	a := r.attach("A")
	a.user("BG 2 job")
	a.mustWait("started", resultText("started job"))
	a.mustWait("listed", changedTo(1))

	a.send(map[string]any{"type": "jeansh_restart", "permission_mode": "plan"})
	def := a.mustWait("deferred", relayIs("restart_deferred"))
	if def.Ev["permission_mode"] != "plan" || num(def.Ev["tasks"]) != 1 || !strings.Contains(def.Ev["waiting_for"].(string), "background") {
		t.Errorf("deferred: %v", def.Ev)
	}
	if a.count(relayIs("rejected")) != 0 {
		t.Error("the restart was refused")
	}
	if m, _ := readMetaFor(r, "w", "t"); m.PermMode != "acceptEdits" || m.RestartPending != "plan" {
		t.Errorf("meta before: mode %q pending %q", m.PermMode, m.RestartPending)
	}
	if a.count(relayIs("restarted")) != 0 {
		t.Fatal("restarted while the task ran")
	}
	// A device that attaches meanwhile is told it waits.
	b := r.attach("B")
	b.mustWait("told at attach", relayIs("restart_deferred"))

	a.mustWait("the task ends", subtypeIs("task_notification"))
	a.mustWait("restarted by itself", relayIs("restarted"))
	a.mustWait("started again, resumed", func(e env) bool { return e.typ() == "relay:started" && e.Ev["resumed"] == true })
	if m, _ := readMetaFor(r, "w", "t"); m.PermMode != "plan" || m.RestartPending != "" {
		t.Errorf("meta after: mode %q pending %q", m.PermMode, m.RestartPending)
	}
	a.user("RECALL")
	if res := a.mustWait("same session", resultText("memory:")); res.Ev["session_id"] != sid {
		t.Errorf("session %v", res.Ev["session_id"])
	}
}

func TestRestartWaitsForScheduledJobsAndIsStillRefusedMidTurn(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("CRON tick")
	a.mustWait("scheduled", resultText("scheduled tick"))
	a.send(map[string]any{"type": "jeansh_restart", "permission_mode": "plan"})
	def := a.mustWait("deferred", relayIs("restart_deferred"))
	if num(def.Ev["scheduled"]) != 1 {
		t.Errorf("deferred: %v", def.Ev)
	}
	time.Sleep(600 * time.Millisecond)
	if a.count(relayIs("restarted")) != 0 {
		t.Fatal("restarted with a job still scheduled")
	}
	a.user("CRONDEL c001")
	a.mustWait("restarted once the job is cancelled", relayIs("restarted"))
	// `restarted` is said before the new claude is up, and until it is a
	// restart asked for is kept for it, not refused.
	waitFor(t, "the new claude", 30*time.Second, func() bool { return r.agentState("w", "t") == "running" })

	// A turn in progress is still a refusal: it is over in moments. The relay
	// reads one device's lines in order, so the turn is on when it reads the
	// second.
	b := r.attach("B")
	b.user("SLOW one")
	b.send(map[string]any{"type": "jeansh_restart", "permission_mode": "acceptEdits"})
	rej := b.mustWait("refused", relayIs("rejected"))
	if !strings.Contains(rej.Ev["reason"].(string), "turn") {
		t.Errorf("reason %v", rej.Ev["reason"])
	}
}
