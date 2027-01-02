package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestACPTaskHelpers(t *testing.T) {
	// Valid IDs pass through untouched.
	if got := normalizeACPTaskID("bg-build-42"); got != "bg-build-42" {
		t.Fatalf("normalizeACPTaskID(valid) = %q", got)
	}
	// IDs with slashes or spaces are deterministically sanitized to taskIDRe.
	san := normalizeACPTaskID("sess-1/task-2")
	if !taskIDRe.MatchString(san) {
		t.Fatalf("sanitized ID %q does not match taskIDRe", san)
	}
	if san2 := normalizeACPTaskID("sess-1/task-2"); san2 != san {
		t.Fatalf("normalizeACPTaskID not deterministic: %q vs %q", san, san2)
	}
	if other := normalizeACPTaskID("sess-1_task-2"); other == san {
		t.Fatalf("expected distinct sanitized ID for slash vs underscore: %q", san)
	}
	// Overlong IDs are truncated to <= 64 chars.
	long := normalizeACPTaskID(strings.Repeat("x", 90))
	if !taskIDRe.MatchString(long) {
		t.Fatalf("long ID %q (len=%d) does not match taskIDRe", long, len(long))
	}

	// Text extraction avoids false positives on prose and catches real IDs.
	if id, _ := extractTaskIDFromText("Started a background task to watch files"); id != "" {
		t.Fatalf("false positive task ID %q from prose", id)
	}
	if id, hint := extractTaskIDFromText("Command running in background task bg-build-42"); id != "bg-build-42" || !hint {
		t.Fatalf("got id=%q hint=%v; want bg-build-42, true", id, hint)
	}
	if id, hint := extractTaskIDFromText("Running in the background (taskId: sess/task-9)"); id != "sess/task-9" || !hint {
		t.Fatalf("got id=%q hint=%v; want sess/task-9, true", id, hint)
	}

	// Exit code extraction.
	if ec := parseACPExitCode("Process exited with exit code 2"); ec == nil || *ec != 2 {
		t.Fatalf("parseACPExitCode = %v; want 2", ec)
	}

	// JSON parsing.
	infos, ok := parseACPTaskOutputJSON(json.RawMessage(`{"taskId":"t-1","status":"running","command":"npm run dev"}`), "")
	if !ok || len(infos) != 1 || infos[0].taskID != "t-1" || infos[0].status != "running" {
		t.Fatalf("parseACPTaskOutputJSON single = (%#v, %v)", infos, ok)
	}
}

func TestAgyDaemonRunCommandPopulatesDockPreventsSleepAndManageTaskKill(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_IDLE=300ms")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. Start a daemon run_command (IsDaemon: true) whose rawOutput carries a
	//    slash-containing taskId (`<sid>/task-1`).
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_BG_DAEMON"},
	})

	started := a.mustWait("task_started emitted for daemon", func(e env) bool {
		return subtypeIs("task_started")(e) && e.Ev["task_type"] == "local_bash"
	})
	if started.Ev["tool_use_id"] != "call_bg_daemon_1" {
		t.Fatalf("task_started tool_use_id = %v; want call_bg_daemon_1", started.Ev["tool_use_id"])
	}
	if started.Ev["description"] != "Start dev server" {
		t.Fatalf("task_started description = %v; want Start dev server", started.Ev["description"])
	}
	taskID, _ := started.Ev["task_id"].(string)
	if !taskIDRe.MatchString(taskID) {
		t.Fatalf("task_started task_id %q does not match taskIDRe", taskID)
	}

	a.mustWait("background_tasks_changed lists 1 daemon", changedTo(1))
	a.mustWait("turn 1 done", func(e env) bool {
		return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 2. While the daemon runs after turn 1, the agent MUST NOT idle-sleep.
	time.Sleep(450 * time.Millisecond)
	listed := r.listed()
	if listed["state"] != "running" {
		t.Fatalf("agent slept while agy daemon task was running: %#v", listed)
	}
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 3 || !strings.Contains(out, "background tasks are running") {
		t.Fatalf("manual sleep with agy daemon running: code=%d out=%q", code, out)
	}

	// 3. manage_task(Action: "kill", TaskId: "<sid>/task-1") resolves the aliased
	//    rawID to the tracked task and emits task_updated, task_notification,
	//    and an empty background_tasks_changed list.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "MANAGE_TASK_KILL DAEMON"},
	})

	upd := a.mustWait("task_updated killed", func(e env) bool {
		patch, _ := e.Ev["patch"].(map[string]any)
		return subtypeIs("task_updated")(e) && e.Ev["task_id"] == taskID && patch["status"] == "killed"
	})
	note := a.mustWait("task_notification stopped", func(e env) bool {
		return subtypeIs("task_notification")(e) && e.Ev["task_id"] == taskID && e.Ev["status"] == "stopped"
	})
	if note.Seq <= upd.Seq {
		t.Fatalf("expected task_notification after task_updated (%d <= %d)", note.Seq, upd.Seq)
	}
	a.mustWait("background_tasks_changed cleared", func(e env) bool {
		return e.Seq > note.Seq && changedTo(0)(e)
	})

	// 4. Once no background task remains, idle-sleep succeeds.
	a.mustWait("agent sleeps after manage_task kill", func(e env) bool {
		return e.Seq > note.Seq && e.Ev["relay"] == "sleeping"
	})
}

func TestAgyAsyncRunCommandStatusCompletionAndListEmpty(t *testing.T) {
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. Non-daemon run_command that reports background task bg-build-42 in result text.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_BG_ASYNC"},
	})
	started := a.mustWait("task_started for async run_command", func(e env) bool {
		return subtypeIs("task_started")(e) && e.Ev["task_id"] == "bg-build-42"
	})
	if started.Ev["task_type"] != "local_bash" || started.Ev["tool_use_id"] != "call_bg_async_1" {
		t.Fatalf("unexpected task_started event: %#v", started.Ev)
	}
	a.mustWait("listed 1 task", changedTo(1))

	// 2. manage_task(Action: "status") reports failed with exitCode 2.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "MANAGE_TASK_STATUS bg-build-42 completed 2"},
	})
	note := a.mustWait("task_notification failed with exit code 2", func(e env) bool {
		return subtypeIs("task_notification")(e) && e.Ev["task_id"] == "bg-build-42" && e.Ev["status"] == "failed"
	})
	if sum, _ := note.Ev["summary"].(string); !strings.Contains(sum, "exit code 2") {
		t.Fatalf("expected exit code 2 in summary, got %q", sum)
	}
	a.mustWait("list empty after completion", func(e env) bool {
		return e.Seq > note.Seq && changedTo(0)(e)
	})

	// 3. Another async task followed by manage_task(Action: "list") returning [].
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_BG_ASYNC"},
	})
	restarted := a.mustWait("turn 3 done", func(e env) bool {
		return e.Seq > note.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	// bg-build-42 was already finished with same rawID; verify manage_task(list) empty is safe.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "MANAGE_TASK_LIST_EMPTY"},
	})
	a.mustWait("list empty turn done", func(e env) bool {
		return e.Seq > restarted.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
}

func TestAgyStopTaskHandledCleanly(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_IDLE=300ms")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_BG_ASYNC"},
	})
	a.mustWait("task_started", func(e env) bool {
		return subtypeIs("task_started")(e) && e.Ev["task_id"] == "bg-build-42"
	})
	a.mustWait("listed", changedTo(1))

	// stop_task stops the tracked task cleanly instead of failing with
	// "control request stop_task is not supported by agy".
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "stop-agy-1",
		"request":    map[string]any{"subtype": "stop_task", "task_id": "bg-build-42"},
	})
	note := a.mustWait("task_notification stopped", func(e env) bool {
		return subtypeIs("task_notification")(e) && e.Ev["task_id"] == "bg-build-42" && e.Ev["status"] == "stopped"
	})
	resp := a.mustWait("stop_task control_response success", func(e env) bool {
		r, _ := e.Ev["response"].(map[string]any)
		return e.Ev["type"] == "control_response" && r["request_id"] == "stop-agy-1"
	})
	if inner, _ := resp.Ev["response"].(map[string]any); inner["subtype"] != "success" {
		t.Fatalf("expected stop_task success, got %#v", resp.Ev)
	}
	a.mustWait("list empty after stop_task", func(e env) bool {
		return e.Seq > note.Seq && changedTo(0)(e)
	})

	// Repeating stop_task on an already-ended task returns a clean error
	// (not "not supported by agy").
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "stop-agy-2",
		"request":    map[string]any{"subtype": "stop_task", "task_id": "bg-build-42"},
	})
	resp2 := a.mustWait("late stop_task control_response", func(e env) bool {
		r, _ := e.Ev["response"].(map[string]any)
		return e.Ev["type"] == "control_response" && r["request_id"] == "stop-agy-2"
	})
	inner2, _ := resp2.Ev["response"].(map[string]any)
	errStr, _ := inner2["error"].(string)
	if inner2["subtype"] != "error" || !strings.Contains(errStr, "already ended") {
		t.Fatalf("expected clean already-ended error, got %#v", resp2.Ev)
	}
	if strings.Contains(errStr, "not supported") {
		t.Fatalf("stop_task must not report 'not supported by agy': %q", errStr)
	}

	// Agent can now idle-sleep cleanly.
	a.mustWait("agent sleeps after stop_task", func(e env) bool {
		return e.Seq > note.Seq && e.Ev["relay"] == "sleeping"
	})
}
