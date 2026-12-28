package main

import (
	"strings"
	"testing"
	"time"
)

func subtypeIs(sub string) func(env) bool {
	return func(e env) bool { return e.typ() == "system" && e.Ev["subtype"] == sub }
}

func changedTo(n int) func(env) bool {
	return func(e env) bool {
		if !subtypeIs("background_tasks_changed")(e) {
			return false
		}
		l, _ := e.Ev["tasks"].([]any)
		return len(l) == n
	}
}

// A task that runs in the background dies with claude's process, so an agent
// that has background tasks must not sleep, however long it has been quiet.
func TestBackgroundTaskPreventsSleep(t *testing.T) {
	r := newRig(t)
	// The idle time is set once the task runs: one that ran from the start
	// could put a slow host's agent to sleep before the message reached it.
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("BG 3 slow job")
	a.mustWait("started", resultText("started slow job"))
	a.mustWait("listed", changedTo(1))
	r.setIdle("w", "t", "400ms")
	time.Sleep(1500 * time.Millisecond)
	if a.count(relayIs("sleeping")) != 0 || r.agentState("w", "t") != "running" {
		t.Fatal("slept with a background task running")
	}
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 3 || !strings.Contains(out, "background tasks are running") {
		t.Errorf("manual sleep with a task running: %d %s", code, out)
	}
	a.mustWait("notification", subtypeIs("task_notification"))
	a.mustWait("list empty", changedTo(0))
	a.mustWait("sleeps once nothing runs", relayIs("sleeping"))
}

// A turn Claude starts when a task ends has no user message before it; the
// agent is busy through it all the same.
func TestTurnStartedByANotificationPreventsSleep(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	// The turn the task's end starts lasts until a Stop ends it.
	a.user("BG 1 HANG job")
	empty := a.mustWait("list empty", changedTo(0))
	a.mustWait("the notification turn", func(e env) bool { return subtypeIs("init")(e) && e.Seq > empty.Seq })
	r.setIdle("w", "t", "100ms")
	// A second agent with a longer idle time is the clock. It starts after
	// the other's idle time is set, so it cannot sleep before that has passed.
	r.start("w", "clock", "--idle", "500ms")
	waitFor(t, "the clock agent asleep", 30*time.Second, func() bool { return r.agentState("w", "clock") == "sleeping" })
	// `list` says sleeping as soon as the sleep begins; the `sleeping` event
	// comes only once claude is gone, which can be after the turn's end.
	if st := r.agentState("w", "t"); st != "running" {
		t.Fatalf("slept in the middle of the turn a notification started: %s", st)
	}
	a.send(stopMsg("stop-1"))
	a.mustWait("the turn ends", func(e env) bool {
		o, _ := e.Ev["origin"].(map[string]any)
		return e.typ() == "result" && o["kind"] == "task-notification"
	})
	a.mustWait("sleeps afterwards", relayIs("sleeping"))
}

func TestStopTaskIsForwardedAndALateStopIsHarmless(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("BG 60 long job")
	a.mustWait("started", resultText("started long job"))
	a.mustWait("listed", changedTo(1))
	a.send(map[string]any{"type": "control_request", "request_id": "stop-1",
		"request": map[string]any{"subtype": "stop_task", "task_id": "t1"}})
	note := a.mustWait("stopped", func(e env) bool {
		return subtypeIs("task_notification")(e) && e.Ev["status"] == "stopped"
	})
	if note.Ev["task_id"] != "t1" {
		t.Errorf("notification for %v", note.Ev["task_id"])
	}
	a.mustWait("answered", func(e env) bool {
		resp, _ := e.Ev["response"].(map[string]any)
		return e.typ() == "control_response" && resp["request_id"] == "stop-1" && resp["subtype"] == "success"
	})
	a.mustWait("list empty", changedTo(0))

	// Again, for a task that has ended: Claude answers an error, nothing breaks.
	a.send(map[string]any{"type": "control_request", "request_id": "stop-2",
		"request": map[string]any{"subtype": "stop_task", "task_id": "t1"}})
	a.mustWait("late stop answered by claude", func(e env) bool {
		resp, _ := e.Ev["response"].(map[string]any)
		return e.typ() == "control_response" && resp["request_id"] == "stop-2" && resp["subtype"] == "error"
	})
	if a.count(relayIs("rejected")) != 0 || a.count(relayIs("exited")) != 0 {
		t.Error("a late stop was rejected or ended the agent")
	}
	a.user("still there?")
	a.mustWait("agent still answers", resultText("echo: still there?"))
}

func TestStopTaskNeedsAPlainTaskId(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	for i, id := range []string{"", "a b", "x;rm -rf", strings.Repeat("a", 65), "../x"} {
		rid := "bad-" + string(rune('a'+i))
		a.send(map[string]any{"type": "control_request", "request_id": rid,
			"request": map[string]any{"subtype": "stop_task", "task_id": id}})
		a.mustWait("rejected "+id, func(e env) bool { return e.typ() == "relay:rejected" && e.Ev["request_id"] == rid })
	}
	if got := r.controls(); strings.Contains(strings.Join(got, "\n"), "stop_task") {
		t.Errorf("a bad stop reached claude: %v", got)
	}
}

// A device that attaches after the task began, whose replay starts past it,
// is told what runs now, once the replay is over.
func TestAttachAfterTaskStartedIsToldWhatRuns(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("BG 60 long job")
	a.mustWait("listed", changedTo(1))
	last := a.mustWait("result", resultText("started long job"))

	b := r.attach("B", "--from", "999999")
	b.mustWait("live", relayIs("live"))
	snap := b.mustWait("background snapshot", relayIs("background"))
	tasks, _ := snap.Ev["tasks"].([]any)
	if len(tasks) != 1 || tasks[0].(map[string]any)["description"] != "long job" {
		t.Errorf("snapshot %v", snap.Ev["tasks"])
	}
	if snap.Seq != 0 || last.Seq == 0 {
		t.Errorf("snapshot is a banner (seq 0), got %d", snap.Seq)
	}

	// Nothing runs any more: no snapshot.
	a.send(map[string]any{"type": "control_request", "request_id": "s",
		"request": map[string]any{"subtype": "stop_task", "task_id": "t1"}})
	a.mustWait("list empty", changedTo(0))
	c := r.attach("C", "--from", "999999")
	c.mustWait("live", relayIs("live"))
	time.Sleep(300 * time.Millisecond)
	if c.count(relayIs("background")) != 0 {
		t.Error("a snapshot of nothing was sent")
	}
}
