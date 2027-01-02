package main

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAgySubAgentsLifecycleAndStop(t *testing.T) {
	r, acpState := newAgyRig(t)
	r.start("w", "t", "--backend", "agy", "--idle", "300ms")
	a := r.attach("dev1")

	// 1. Launch a sub-agent via invoke_subagent.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "INVOKE_SUBAGENT"},
	})
	started := a.mustWait("task_started", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "task_started" && e.Ev["task_id"] == "sub-conv-1"
	})
	if started.Ev["task_type"] != "local_agent" {
		t.Errorf("task_type = %v; want local_agent", started.Ev["task_type"])
	}
	if started.Ev["tool_use_id"] != "sub-call-1" {
		t.Errorf("tool_use_id = %v; want sub-call-1", started.Ev["tool_use_id"])
	}
	if started.Ev["subagent_type"] != "research" || started.Ev["description"] != "Codebase Researcher" {
		t.Errorf("unexpected task_started metadata: %#v", started.Ev)
	}
	if started.Ev["accepts_messages"] != true {
		t.Errorf("accepts_messages = %v; want true", started.Ev["accepts_messages"])
	}
	bgOn := a.mustWait("background_tasks_changed running", func(e env) bool {
		if e.Ev["type"] != "system" || e.Ev["subtype"] != "background_tasks_changed" {
			return false
		}
		tasks, _ := e.Ev["tasks"].([]any)
		return len(tasks) == 1
	})
	if tasks, _ := bgOn.Ev["tasks"].([]any); len(tasks) != 1 {
		t.Fatalf("expected 1 running task, got %#v", bgOn.Ev["tasks"])
	}
	a.mustWait("turn result", func(e env) bool { return e.Ev["type"] == "result" })

	// Verify invoke_subagent tool_use preserved official metadata fields and added normalized aliases.
	callEv := a.mustWait("invoke_subagent tool_use", func(e env) bool {
		if e.Ev["type"] != "assistant" {
			return false
		}
		msg, _ := e.Ev["message"].(map[string]any)
		content, _ := msg["content"].([]any)
		for _, item := range content {
			m, _ := item.(map[string]any)
			if m["type"] == "tool_use" && m["name"] == "invoke_subagent" {
				in, _ := m["input"].(map[string]any)
				return in["TypeName"] == "research" && in["Role"] == "Codebase Researcher" && in["Prompt"] == "Find all ACP handlers" && in["Model"] == "flash"
			}
		}
		return false
	})
	if callEv.Ev == nil {
		t.Fatal("missing invoke_subagent tool_use event")
	}

	// Verify s.bgRunning keeps the relay from idle-sleeping while sub-agent runs.
	time.Sleep(550 * time.Millisecond)
	if a.count(relayIs("sleeping")) != 0 || r.agentState("w", "t") != "running" {
		t.Fatalf("agent prematurely slept while agy sub-agent sub-conv-1 was running (state=%s)", r.agentState("w", "t"))
	}

	// 2. Stop the sub-agent via Wren's stop_task control request.
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "stop-1",
		"request": map[string]any{
			"subtype": "stop_task",
			"task_id": "sub-conv-1",
		},
	})
	ctrl := a.mustWait("stop_task control_response", func(e env) bool {
		resp, _ := e.Ev["response"].(map[string]any)
		return e.Ev["type"] == "control_response" && resp["request_id"] == "stop-1"
	})
	if resp, _ := ctrl.Ev["response"].(map[string]any); resp["subtype"] != "success" {
		t.Fatalf("stop_task response = %#v; want success", resp)
	}

	upd := a.mustWait("task_updated killed", func(e env) bool {
		patch, _ := e.Ev["patch"].(map[string]any)
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "task_updated" && e.Ev["task_id"] == "sub-conv-1" && patch["status"] == "killed"
	})
	if upd.Ev == nil {
		t.Fatal("missing task_updated killed event")
	}
	a.mustWait("task_notification stopped", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "task_notification" && e.Ev["task_id"] == "sub-conv-1" && e.Ev["status"] == "stopped"
	})
	a.mustWait("background_tasks_changed empty", func(e env) bool {
		if e.Ev["type"] != "system" || e.Ev["subtype"] != "background_tasks_changed" {
			return false
		}
		tasks, _ := e.Ev["tasks"].([]any)
		return len(tasks) == 0
	})
	killLogs := readJSONLines(t, filepath.Join(acpState, "sub_kill.log"))
	if len(killLogs) == 0 || !strings.Contains(killLogs[0]["prompt"].(string), `"sub-conv-1"`) {
		t.Fatalf("expected fakeacp to receive manage_subagents kill prompt, got %#v", killLogs)
	}

	// 3. send_message to the stopped sub-agent reactivates it.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "SEND_SUBAGENT_MSG"},
	})
	a.mustWait("reactivated task_started", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "task_started" && e.Ev["task_id"] == "sub-conv-1"
	})
	a.mustWait("reactivated background_tasks_changed", func(e env) bool {
		if e.Ev["type"] != "system" || e.Ev["subtype"] != "background_tasks_changed" {
			return false
		}
		tasks, _ := e.Ev["tasks"].([]any)
		return len(tasks) == 1
	})

	// 4. manage_subagents(Action: "list") reporting completed ends it with summary.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "LIST_SUBAGENTS_DONE"},
	})
	note := a.mustWait("task_notification completed", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "task_notification" && e.Ev["task_id"] == "sub-conv-1" && e.Ev["status"] == "completed"
	})
	if note.Ev["summary"] != "Found 3 ACP files" {
		t.Errorf("summary = %v; want Found 3 ACP files", note.Ev["summary"])
	}
	a.mustWait("empty background after list done", func(e env) bool {
		if e.Ev["type"] != "system" || e.Ev["subtype"] != "background_tasks_changed" {
			return false
		}
		tasks, _ := e.Ev["tasks"].([]any)
		return len(tasks) == 0
	})
}

func TestAgySubAgentsKillAllAndWorkflow(t *testing.T) {
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "INVOKE_TWO_SUBAGENTS"},
	})
	a.mustWait("two running subagents", func(e env) bool {
		if e.Ev["type"] != "system" || e.Ev["subtype"] != "background_tasks_changed" {
			return false
		}
		tasks, _ := e.Ev["tasks"].([]any)
		return len(tasks) == 2
	})

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "KILL_ALL_SUBAGENTS"},
	})
	a.mustWait("empty after kill_all", func(e env) bool {
		if e.Ev["type"] != "system" || e.Ev["subtype"] != "background_tasks_changed" {
			return false
		}
		tasks, _ := e.Ev["tasks"].([]any)
		return len(tasks) == 0
	})

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_WORKFLOW_BG"},
	})
	wf := a.mustWait("workflow task_started", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "task_started" && e.Ev["task_id"] == "wf-1"
	})
	if wf.Ev["task_type"] != "local_workflow" || wf.Ev["accepts_messages"] != false {
		t.Errorf("unexpected workflow task_started: %#v", wf.Ev)
	}
}

func TestTailStateAndHistoryIncludeInvokeSubagent(t *testing.T) {
	if !panelTools["invoke_subagent"] {
		t.Fatalf("panelTools missing invoke_subagent")
	}
	ts := newTailState()
	callLine, _ := json.Marshal(map[string]any{
		"seq": 1,
		"ts":  "2026-01-01T00:00:00Z",
		"ev": map[string]any{
			"type": "assistant",
			"message": map[string]any{
				"role": "assistant",
				"content": []map[string]any{
					{
						"type": "tool_use",
						"id":   "sub-call-42",
						"name": "invoke_subagent",
						"input": map[string]any{
							"TypeName": "research",
							"Role":     "Auditor",
							"Prompt":   "Audit auth",
						},
					},
				},
			},
		},
	})
	taskLine, _ := json.Marshal(map[string]any{
		"seq": 2,
		"ts":  "2026-01-01T00:00:01Z",
		"ev": map[string]any{
			"type":        "system",
			"subtype":     "task_started",
			"task_id":     "sub-conv-42",
			"task_type":   "local_agent",
			"tool_use_id": "sub-call-42",
			"description": "Auditor",
		},
	})
	ts.see(callLine)
	ts.see(taskLine)
	banner := ts.banner()
	calls, _ := banner["calls"].([]json.RawMessage)
	if len(calls) != 1 || !strings.Contains(string(calls[0]), "sub-call-42") {
		t.Fatalf("expected invoke_subagent call preserved in tailState banner, got %#v", calls)
	}
}
