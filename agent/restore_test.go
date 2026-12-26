package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func restoreRig(t *testing.T, extra ...string) (*rig, func(string)) {
	t.Helper()
	return reloadRig(t, append([]string{"JEANSH_AGENT_RESTORE_WAIT=1s"}, extra...)...)
}

func card(phase string) func(env) bool {
	return func(e env) bool { return e.typ() == "relay:restore" && e.Ev["phase"] == phase }
}

// states is a card's items as "kind=state", in order.
func states(e env) string {
	var out []string
	items, _ := e.Ev["items"].([]any)
	for _, i := range items {
		m := i.(map[string]any)
		out = append(out, m["kind"].(string)+"="+m["state"].(string))
	}
	return strings.Join(out, " ")
}

func item(e env, n int) map[string]any {
	items, _ := e.Ev["items"].([]any)
	m, _ := items[n].(map[string]any)
	return m
}

// running starts a monitor, a background shell and a cron job.
func running(a *attached) {
	a.user("MON 3600 logs")
	a.mustWait("monitor", resultText("monitoring logs"))
	a.user("BG 3600 build")
	a.mustWait("shell", resultText("started build"))
	a.user("CRON tick")
	a.mustWait("cron", resultText("scheduled tick"))
}

func cancel(a *attached, item string) {
	a.send(map[string]any{"type": "jeansh_restore_cancel", "item": item})
}

// A new claude takes what the old one ran: written down, said, given ten
// seconds (one here), asked for in one message and ticked off as claude makes
// the same calls again.
func TestAReloadStartsAgainWhatItStopped(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	running(a)
	cpid := r.claudePid("w", "t")
	install("2.0.0 (fake)")
	a.mustWait("reloaded", reloadedFor("2.0.0 (fake)"))
	c := a.mustWait("counting", card("counting"))
	if got := states(c); got != "monitor=pending shell=pending cron=pending" {
		t.Fatal(got)
	}
	if item(c, 0)["label"] != "tail -f logs" || item(c, 2)["label"] != "* * * * * tick" {
		t.Errorf("labels: %v", c.Ev["items"])
	}
	if item(c, 0)["input"] != nil || item(c, 0)["tool"] != nil {
		t.Errorf("a device needs no tool input: %v", item(c, 0))
	}
	if left, _ := c.Ev["left_ms"].(float64); left <= 0 || left > 1000 {
		t.Errorf("left %v", c.Ev["left_ms"])
	}
	asked := a.mustWait("asked", card("asking"))
	text, _ := asked.Ev["asked"].(string)
	for _, want := range []string{restoreMarker, `1. Monitor {"command":"tail -f logs","description":"logs"}`,
		`2. Bash {"command":"sleep; echo build","description":"build","run_in_background":true}`,
		`3. CronCreate {"cron":"* * * * *","prompt":"tick","recurring":true}`, "CronList"} {
		if !strings.Contains(text, want) {
			t.Errorf("the message has no %q: %s", want, text)
		}
	}
	done := a.mustWait("done", card("done"))
	if got := states(done); got != "monitor=restarted shell=restarted cron=restarted" {
		t.Fatal(got)
	}
	next := r.claudePid("w", "t")
	if next == cpid {
		t.Fatal("not restarted")
	}
	time.Sleep(reloadHeld)
	if a.count(relayIs("claude_reloaded")) != 1 || r.claudePid("w", "t") != next {
		t.Error("restarted twice")
	}
	if !strings.Contains(r.memory(sid), restoreMarker) {
		t.Error("claude was not told")
	}
	// What is over is in the log for whoever comes later, not said again.
	b := r.attach("B")
	b.mustWait("replay", card("done"))
}

// The first word not to restart something counts, from any device; with all
// said no, claude is asked for nothing.
func TestARestoreCanBeCalledOff(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t, "JEANSH_AGENT_RESTORE_WAIT=30s")
	sid := r.start("w", "t")
	a := r.attach("A")
	running(a)
	install("2.0.0 (fake)")
	a.mustWait("counting", card("counting"))
	b := r.attach("B")
	banner := b.mustWait("the count on attach", card("counting"))
	if left, _ := banner.Ev["left_ms"].(float64); left <= 0 || left > 30000 {
		t.Errorf("left %v", banner.Ev["left_ms"])
	}
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code == 0 && r.agentState("w", "t") == "sleeping" {
		t.Fatal("slept with a restore to finish: ", out)
	}
	cancel(a, "r2")
	skipped := func(e env) bool {
		return card("counting")(e) && states(e) == "monitor=pending shell=skipped cron=pending"
	}
	a.mustWait("one skipped", skipped)
	b.mustWait("one skipped, on the other device", skipped)
	n := a.count(relayIs("restore"))
	cancel(b, "r2") // again: nothing changes
	time.Sleep(500 * time.Millisecond)
	if a.count(relayIs("restore")) != n {
		t.Error("a second word changed the card")
	}
	cancel(b, "")
	done := a.mustWait("done", card("done"))
	if got := states(done); got != "monitor=skipped shell=skipped cron=skipped" || item(done, 0)["reason"] != "you skipped it" {
		t.Fatal(got)
	}
	time.Sleep(reloadHeld)
	if a.count(card("asking")) != 0 || strings.Contains(r.memory(sid), restoreMarker) {
		t.Error("claude was asked")
	}
}

// A message sent during the count goes first; the count starts over once its
// turn is done.
func TestAMessageGoesBeforeTheRestore(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t, "JEANSH_AGENT_RESTORE_WAIT=4s")
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("BG 3600 build")
	a.mustWait("shell", resultText("started build"))
	install("2.0.0 (fake)")
	a.mustWait("counting", card("counting"))
	a.user("hello first")
	a.mustWait("waiting", card("waiting"))
	a.mustWait("done", card("done"))
	mem := r.memory(sid)
	if strings.Index(mem, "hello first") > strings.Index(mem, restoreMarker) {
		t.Error("the restore went before the message:", mem)
	}
	if n := a.count(card("counting")); n != 2 {
		t.Errorf("counted %d times", n)
	}
}

// The count stops as the message arrives, not at the next tick: a short turn
// can start and end between two, and the count would go on over it.
func TestAMessageStopsTheCountAtOnce(t *testing.T) {
	s := &server{dir: t.TempDir(), state: "waking", maxLog: defaultLogMax,
		clients: map[*client]struct{}{}, pending: map[string]struct{}{}}
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	defer s.logF.Close()
	s.restore = &restoreRun{ID: "r", Phase: "counting"}
	s.userInput(&client{label: "A"}, []byte(`{"type":"user"}`))
	if s.restore.Phase != "waiting" {
		t.Error(s.restore.Phase)
	}
}

// The relay allows nothing: the call claude makes again meets claude's own
// permission ask, which waits for a device, and what was asked for is exactly
// what ran before.
func TestARestoredCommandIsAskedForAgain(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t, "FAKE_CLAUDE_RESTORE=ask")
	r.start("w", "t")
	a := r.attach("A")
	a.user("BG 3600 build")
	a.mustWait("shell", resultText("started build"))
	install("2.0.0 (fake)")
	ask := a.mustWait("permission ask", isType("control_request"))
	req, _ := ask.Ev["request"].(map[string]any)
	got, _ := json.Marshal(req["input"])
	if string(got) != `{"command":"sleep; echo build","description":"build","run_in_background":true}` {
		t.Errorf("asked to run something else: %s", got)
	}
	time.Sleep(reloadHeld)
	if a.count(relayIs("answered")) != 0 || a.count(card("done")) != 0 {
		t.Fatal("answered without a device")
	}
	a.send(map[string]any{"type": "control_response", "response": map[string]any{"subtype": "success",
		"request_id": ask.Ev["request_id"], "response": map[string]any{"behavior": "deny", "message": "no"}}})
	done := a.mustWait("done", card("done"))
	if states(done) != "shell=failed" || item(done, 0)["reason"] != "The user denied this." {
		t.Error(states(done), item(done, 0)["reason"])
	}
}

// What claude's turn leaves out is said to be not restarted, and what claude
// brought back by itself counts as restarted.
func TestARestoreSaysWhatClaudeDid(t *testing.T) {
	for mode, want := range map[string]string{
		"lazy": "monitor=restarted shell=not_restarted cron=not_restarted",
		"list": "monitor=restarted shell=restarted cron=restarted",
	} {
		t.Run(mode, func(t *testing.T) {
			sideBySide(t)
			r, install := restoreRig(t, "FAKE_CLAUDE_RESTORE="+mode)
			r.start("w", "t")
			a := r.attach("A")
			running(a)
			install("2.0.0 (fake)")
			done := a.mustWait("done", card("done"))
			if got := states(done); got != want {
				t.Fatal(got)
			}
			if mode == "lazy" && item(done, 1)["reason"] != "Claude didn't start it" {
				t.Error(item(done, 1)["reason"])
			}
		})
	}
}

// A reload a device asks for: stop --reload, then start --resume. A relay
// that was only stopped restores nothing.
func TestAReloadByHandRestores(t *testing.T) {
	sideBySide(t)
	r, _ := restoreRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	running(a)
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--reload"); code != 0 {
		t.Fatal(out)
	}
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	said := b.mustWait("reloaded", relayIs("claude_reloaded"))
	if said.Ev["version"] != "1.0.0 (fake)" || said.Ev["from"] != "1.0.0 (fake)" {
		t.Errorf("%v", said.Ev)
	}
	done := b.mustWait("done", card("done"))
	if got := states(done); got != "monitor=restarted shell=restarted cron=restarted" {
		t.Fatal(got)
	}

	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatal(out)
	}
	if _, err := os.Stat(filepath.Join(r.agentDir("w", "t"), restoreFile)); err == nil {
		t.Error("a plain stop left the restore to be done")
	}
}

// A claude that goes away while it is being asked leaves nothing "starting"
// for ever.
func TestAnAskCutShortIsSaid(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t, "FAKE_CLAUDE_RESTORE=slow")
	r.start("w", "t")
	a := r.attach("A")
	a.user("BG 3600 build")
	a.mustWait("shell", resultText("started build"))
	install("2.0.0 (fake)")
	a.mustWait("asking", card("asking"))
	killPid(r.claudePid("w", "t"))
	done := a.mustWait("done", card("done"))
	if states(done) != "shell=not_restarted" || item(done, 0)["reason"] != "Claude exited" {
		t.Error(states(done), item(done, 0)["reason"])
	}
}

// Stop during the turn that asks leaves the rest, and says it was stopped.
func TestStopEndsTheAsk(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t, "FAKE_CLAUDE_RESTORE=ask")
	r.start("w", "t")
	a := r.attach("A")
	a.user("BG 3600 build")
	a.mustWait("shell", resultText("started build"))
	install("2.0.0 (fake)")
	a.mustWait("permission ask", isType("control_request"))
	a.send(ctl("s1", "interrupt", nil))
	done := a.mustWait("done", card("done"))
	if states(done) != "shell=not_restarted" || item(done, 0)["reason"] != "Stopped" {
		t.Error(states(done), item(done, 0)["reason"])
	}
}

// What the log and the schedules say a restart would stop.
func TestWhatARestartStops(t *testing.T) {
	dir := t.TempDir()
	line := func(ev string) string { return `{"seq":1,"ev":` + ev + "}\n" }
	use := func(id, name, input string) string {
		return line(`{"type":"assistant","message":{"content":[{"type":"tool_use","id":"` + id + `","name":"` + name + `","input":` + input + `}]}}`)
	}
	began := func(task, call string) string {
		return line(`{"type":"system","subtype":"task_started","task_id":"` + task + `","tool_use_id":"` + call + `"}`)
	}
	os.WriteFile(filepath.Join(dir, "log.1"), []byte(
		use("c0", "Bash", `{"command":"old","run_in_background":true}`)+began("t0", "c0")+
			line(`{"relay":"started"}`)+
			use("c1", "Monitor", `{"command":"watch"}`)+began("t1", "c1")), 0o600)
	os.WriteFile(filepath.Join(dir, "log"), []byte(
		use("c2", "Bash", `{"command":"quick"}`)+began("t2", "c2")+
			line(`{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"t1","task_type":"local_bash"},{"task_id":"t2","task_type":"local_bash","description":"gone"},{"task_id":"t3","task_type":"local_agent","description":"look"}]}`)), 0o600)
	items := restoreItemsOf(dir, "none", []schedJobView{
		{Kind: "cron", State: "active", Pattern: "*/5 * * * *", Prompt: "/loop /babysit", Recurring: true},
		{Kind: "cron", State: "active", Pattern: "0 * * * *", Prompt: strings.Repeat("x", schedPromptCap)},
		{Kind: "cron", State: "cancelled", Pattern: "1 * * * *", Prompt: "old"},
		{Kind: "wakeup", State: "active", Prompt: "wake"},
	})
	var got []string
	for _, it := range items {
		got = append(got, it.ID+":"+it.Kind+"="+it.State+" "+clip(it.Label, 20))
	}
	want := []string{"r1:monitor=pending watch", "r2:shell=cant gone", "r3:agent=cant look",
		"r4:loop=pending */5 * * * * /loop /b…", "r5:cron=cant 0 * * * * xxxxxxxxxx…"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Errorf("%q", got)
	}
}

// A restore read again: a turn that was asking is over, a count starts again,
// another session's is not taken up.
func TestARestoreOutlivesTheRelay(t *testing.T) {
	dir := t.TempDir()
	put := func(phase, state string) {
		saveRestore(dir, &restoreRun{Session: "s", Phase: phase, Items: []*restoreItem{{ID: "r1", State: state}}})
	}
	put("asking", "starting")
	if r := loadRestore(dir, "s"); r.Phase != "done" || r.Items[0].State != "not_restarted" {
		t.Errorf("%+v", r)
	}
	put("counting", "pending")
	if r := loadRestore(dir, "s"); r.Phase != "waiting" || !r.pending() {
		t.Errorf("%+v", r)
	}
	if loadRestore(dir, "other") != nil {
		t.Error("took another session's")
	}
}

// A relay that dies while claude is asked says so to whoever looks next, or
// the card in the log asks for ever.
func TestARelayThatDiesMidAskSaysSo(t *testing.T) {
	sideBySide(t)
	r, install := restoreRig(t, "FAKE_CLAUDE_RESTORE=ask")
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("BG 3600 build")
	a.mustWait("shell", resultText("started build"))
	install("2.0.0 (fake)")
	a.mustWait("permission ask", isType("control_request"))
	m, err := readMetaFor(r, "w", "t")
	if err != nil {
		t.Fatal(err)
	}
	killPid(m.Pid) // the relay, one this test started
	// A kill returns before the process is gone, and until then its lock makes
	// `start` take it for a running agent and start nothing.
	waitFor(t, "the killed relay to be gone", 30*time.Second, func() bool { return !r.alive("w", "t") })
	r.start("w", "t", "--resume", sid)
	done := r.attach("B").mustWait("done", card("done"))
	if states(done) != "shell=not_restarted" || item(done, 0)["reason"] != "the agent was restarted" {
		t.Error(states(done), item(done, 0)["reason"])
	}
}
