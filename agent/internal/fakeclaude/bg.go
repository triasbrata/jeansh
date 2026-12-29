package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Background work, as Claude Code 2.1.353 reports it in stream-json (measured
// against the real CLI): `system` events task_started, task_progress,
// task_updated, task_notification and background_tasks_changed (the whole list
// of what still runs), and, when a task ends, a turn Claude starts itself —
// `system`/init, an answer, and a result whose origin is task-notification —
// with no user message before it. A sub-agent's own events carry
// parent_tool_use_id, the Agent call that started it.
//
//	BG secs name   a Bash call with run_in_background: a task that ends by
//	               itself after secs seconds (or on stop_task); a name that
//	               starts with HANG keeps the turn that follows its end open
//	               until a Stop
//	SUB secs desc  an Agent call that starts a sub-agent, which does a tool
//	               call of its own and ends after secs seconds
//	SUBSUB secs d  like SUB, and the sub-agent starts a sub-agent of its own
//
// The app's message for a sub-agent (<jeansh-to-sub-agent …>) is passed on with
// a SendMessage call to its task, in the shapes Claude Code 2.1.358 was
// measured to use. The result is JSON with "success", never is_error. The
// sub-agent answers "sub echo: …" under its Agent call; what it was told is in
// its transcript only. One that has ended is started again: task_started and
// its end carry the SendMessage call, its own events the Agent call still.
//
// A shell task also has an output file, where Claude Code keeps it:
// <CLAUDE_CODE_TMPDIR or /tmp>/claude-<uid>/<project>/<session>/tasks/<id>.output,
// with 30 lines `<name> line N` when it starts and `<name> finished` (or
// `<name> stopped`) when it ends, so the tail of a running task and of a
// finished one differ.
//
// A control request stop_task ends a task as killed, as Claude Code does, and
// answers an error for a task that is not running.

type bgTask struct {
	id, runID, tool, desc, kind, subtype string
	start                                time.Time
	stop                                 chan struct{}
	out                                  string // its output file, shells only
}

func bgOutPath(id string) string {
	root := os.Getenv("CLAUDE_CODE_TMPDIR")
	if root == "" {
		root = "/tmp"
	}
	return filepath.Join(root, fmt.Sprintf("claude-%d", os.Getuid()), "-fake-project", sid, "tasks", id+".output")
}

func bgWrite(t *bgTask, text string, appendTo bool) {
	if t.out == "" {
		return
	}
	flag := os.O_CREATE | os.O_WRONLY | os.O_TRUNC
	if appendTo {
		flag = os.O_CREATE | os.O_WRONLY | os.O_APPEND
	}
	os.MkdirAll(filepath.Dir(t.out), 0o700)
	if f, err := os.OpenFile(t.out, flag, 0o600); err == nil {
		f.WriteString(text)
		f.Close()
	}
}

var (
	bgMu    sync.Mutex
	bgTasks []*bgTask
	bgCount int
	// Every sub-agent started, ended ones too, by task id: SendMessage reaches
	// those as well.
	bgSubs = map[string]*bgTask{}
)

var toSubRe = regexp.MustCompile(`(?s)^<jeansh-to-sub-agent task="([0-9A-Za-z_-]+)" [^\n]*\n[^\n]*\n<words[-0-9]*>\n(.*)\n</words[-0-9]*>\n</jeansh-to-sub-agent>$`)

// handleToSub serves the app's message for a sub-agent; false for any other.
func handleToSub(text string, result func(string)) bool {
	m := toSubRe.FindStringSubmatch(text)
	if m == nil {
		return false
	}
	id, words := m[1], m[2]
	bgMu.Lock()
	t := bgSubs[id]
	running := false
	for _, x := range bgTasks {
		running = running || x.id == id
	}
	bgMu.Unlock()
	send := uniqueID("toolu_send")
	useCall(send, "SendMessage", map[string]any{"to": id, "message": words, "summary": "Pass the words on",
		"type": "message", "recipient": id, "recipient_kind": "agent", "content": words}, nil)
	if t == nil {
		sendResult(send, map[string]any{"success": false,
			"message": "No agent named '" + id + "' is reachable.\nUse ListAgents to see everyone you can message."})
		result("not passed on")
		return true
	}
	out := map[string]any{"success": true, "queuedForAgent": true,
		"message": "Message queued for delivery to " + id + " at its next tool round."}
	var again *bgTask
	if !running {
		out = map[string]any{"success": true, "message": "Resuming agent " + id,
			"resumedAgentId": id, "revivedAgentId": id}
		bgMu.Lock()
		again = &bgTask{id: t.id, runID: t.runID + "-again", tool: send, desc: t.desc,
			kind: t.kind, subtype: t.subtype, start: time.Now(), stop: make(chan struct{})}
		bgTasks = append(bgTasks, again)
		bgChanged()
		bgMu.Unlock()
		bgSystem("task_started", map[string]any{"task_id": t.id, "run_id": again.runID, "tool_use_id": send,
			"description": t.desc, "is_backgrounded": true, "task_type": t.kind, "subagent_type": t.subtype,
			"prompt": words, "accepts_messages": true, "wakes_on_message": true})
	}
	sendResult(send, out)
	subTranscript(t, words, !running)
	emit(map[string]any{"type": "assistant", "session_id": sid, "parent_tool_use_id": t.tool, "message": map[string]any{
		"role": "assistant", "content": []any{map[string]any{"type": "text", "text": "sub echo: " + words}}}})
	result("passed it on")
	if again != nil {
		go func() {
			time.Sleep(time.Second)
			bgEnd(again, "completed", "sub-agent report: "+words)
		}()
	}
	return true
}

// sendResult answers a SendMessage call as Claude Code does.
func sendResult(id string, out map[string]any) {
	b, _ := json.Marshal(out)
	emit(map[string]any{"type": "user", "session_id": sid, "parent_tool_use_id": nil, "tool_use_result": out,
		"message": map[string]any{"role": "user", "content": []any{map[string]any{"type": "tool_result",
			"tool_use_id": id, "content": []any{map[string]any{"type": "text", "text": string(b)}}}}}})
}

// subTranscript writes what the sub-agent t was told beside the session's
// transcript: an attachment where it was running, a meta line in Claude Code's
// words where it was started again.
func subTranscript(t *bgTask, words string, ended bool) {
	dir := transcriptDir()
	appendLines(filepath.Join(dir, sid+".jsonl"))
	base := filepath.Join(dir, sid, "subagents", "agent-"+t.id)
	said := func(role, text string) map[string]any {
		return map[string]any{"type": role, "isSidechain": true,
			"message": map[string]any{"role": role, "content": []any{map[string]any{"type": "text", "text": text}}}}
	}
	if _, err := os.Stat(base + ".meta.json"); err != nil {
		appendLines(base+".meta.json", map[string]any{"agentType": t.subtype, "description": t.desc, "toolUseId": t.tool})
		appendLines(base+".jsonl", said("user", "do "+t.desc), said("assistant", "inner says hi"))
	}
	from := map[string]any{"kind": "coordinator"}
	told := map[string]any{"type": "attachment", "isSidechain": true, "attachment": map[string]any{
		"type": "queued_command", "prompt": words, "origin": from, "isMeta": true}}
	if ended {
		told = map[string]any{"type": "user", "isSidechain": true, "isMeta": true, "origin": from,
			"message": map[string]any{"role": "user", "content": "The coordinator sent a message while you were working:\n" +
				words + "\n\nAddress this before completing your current task."}}
	}
	appendLines(base+".jsonl", told, said("assistant", "sub echo: "+words))
}

func bgList() []any {
	out := []any{}
	for _, t := range bgTasks {
		m := map[string]any{"task_id": t.id, "run_id": t.runID, "task_type": t.kind,
			"description": t.desc, "start_time": t.start.UnixMilli()}
		if t.subtype != "" {
			m["subagent_type"] = t.subtype
		}
		out = append(out, m)
	}
	return out
}

func bgSystem(sub string, f map[string]any) {
	f["type"], f["subtype"], f["session_id"] = "system", sub, sid
	emit(f)
}

func bgChanged() { bgSystem("background_tasks_changed", map[string]any{"tasks": bgList()}) }

// bgBegin registers a running task and announces it.
func bgBegin(kind, desc, subtype, tool string) *bgTask {
	bgMu.Lock()
	bgCount++
	t := &bgTask{id: fmt.Sprintf("t%d", bgCount), runID: fmt.Sprintf("run-%d", bgCount), tool: tool,
		desc: desc, kind: kind, subtype: subtype, start: time.Now(), stop: make(chan struct{})}
	if kind == "local_bash" {
		t.out = bgOutPath(t.id)
		var b string
		for i := 1; i <= 30; i++ {
			b += fmt.Sprintf("%s line %d\n", desc, i)
		}
		bgWrite(t, b, false)
	}
	bgTasks = append(bgTasks, t)
	if kind == "local_agent" {
		bgSubs[t.id] = t
	}
	bgChanged()
	bgMu.Unlock()
	started := map[string]any{"task_id": t.id, "run_id": t.runID, "tool_use_id": tool,
		"description": desc, "is_backgrounded": true, "task_type": kind}
	if subtype != "" {
		started["subagent_type"] = subtype
		started["spawn_depth"] = 1
		started["accepts_messages"], started["wakes_on_message"] = true, true
	}
	bgSystem("task_started", started)
	return t
}

// bgEnd ends a running task: status is completed or killed. False when it is
// not running (already ended).
func bgEnd(t *bgTask, status, summary string) bool {
	bgMu.Lock()
	found := false
	for i, x := range bgTasks {
		if x == t {
			bgTasks = append(bgTasks[:i], bgTasks[i+1:]...)
			found = true
			break
		}
	}
	if !found {
		bgMu.Unlock()
		return false
	}
	close(t.stop)
	note := "completed"
	if status == "killed" {
		note = "stopped"
	}
	bgWrite(t, t.desc+" "+map[bool]string{true: "stopped", false: "finished"}[status == "killed"]+"\n", true)
	ms := time.Since(t.start).Milliseconds()
	bgSystem("task_updated", map[string]any{"task_id": t.id, "run_id": t.runID,
		"patch": map[string]any{"status": status, "end_time": time.Now().UnixMilli()}})
	n := map[string]any{"task_id": t.id, "run_id": t.runID, "tool_use_id": t.tool, "status": note,
		"output_file": bgOutFile(t), "summary": summary, "duration_ms": ms}
	if t.kind == "local_agent" {
		n["usage"] = map[string]any{"total_tokens": 1234, "tool_uses": 1, "duration_ms": ms}
	}
	bgSystem("task_notification", n)
	bgChanged()
	bgMu.Unlock()
	if status != "killed" {
		// The turn Claude starts when a notification arrives.
		bgSystem("init", map[string]any{"model": "fake"})
		if strings.HasPrefix(t.desc, "HANG") {
			// Only the init is out, so only it says that a turn runs.
			<-interruptible("").abort
		} else {
			time.Sleep(300 * time.Millisecond)
		}
		text := "task done: " + t.desc
		emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
			"role": "assistant", "content": []any{map[string]any{"type": "text", "text": text}}}})
		emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid, "result": text,
			"origin": map[string]any{"kind": "task-notification", "producer": "session-task", "runId": t.runID}})
	}
	return true
}

func bgStop(id string) bool {
	bgMu.Lock()
	var hit *bgTask
	for _, t := range bgTasks {
		if t.id == id {
			hit = t
		}
	}
	bgMu.Unlock()
	if hit == nil {
		return false
	}
	return bgEnd(hit, "killed", hit.desc)
}

// bgStopAgents ends every background sub-agent, as a Stop does.
func bgStopAgents() {
	bgMu.Lock()
	var hit []*bgTask
	for _, t := range bgTasks {
		if t.kind == "local_agent" {
			hit = append(hit, t)
		}
	}
	bgMu.Unlock()
	for _, t := range hit {
		bgEnd(t, "killed", t.desc)
	}
}

func secs(f []string) (time.Duration, string) {
	if len(f) < 3 {
		return time.Second, "task"
	}
	n, _ := strconv.Atoi(f[1])
	d := ""
	for i, w := range f[2:] {
		if i > 0 {
			d += " "
		}
		d += w
	}
	return time.Duration(n) * time.Second, d
}

func useCall(id, name string, input map[string]any, parent any) {
	emit(map[string]any{"type": "assistant", "session_id": sid, "parent_tool_use_id": parent, "message": map[string]any{
		"role": "assistant", "content": []any{map[string]any{"type": "tool_use", "id": id, "name": name, "input": input}}}})
}

func useResult(id, out string, parent any) {
	emit(map[string]any{"type": "user", "session_id": sid, "parent_tool_use_id": parent, "message": map[string]any{
		"role": "user", "content": []any{map[string]any{"type": "tool_result", "tool_use_id": id, "content": out, "is_error": false}}}})
}

// handleBG serves BG, SUB and SUBSUB; false for any other message.
func handleBG(f []string, result func(string)) bool {
	if len(f) < 1 {
		return false
	}
	switch f[0] {
	case "BG":
		d, name := secs(f)
		call := uniqueID("toolu_bg")
		useCall(call, "Bash", map[string]any{"command": "sleep; echo " + name, "description": name, "run_in_background": true}, nil)
		t := bgBegin("local_bash", name, "", call)
		useResult(call, "Command running in background with ID: "+t.id, nil)
		result("started " + name)
		go func() {
			select {
			case <-time.After(d):
				bgEnd(t, "completed", "Background command \""+name+"\" completed (exit code 0)")
			case <-t.stop:
			}
		}()
		return true
	case "SUB", "SUBSUB":
		d, desc := secs(f)
		call := uniqueID("toolu_sub")
		useCall(call, "Agent", map[string]any{"description": desc, "subagent_type": "general-purpose", "prompt": "do " + desc}, nil)
		t := bgBegin("local_agent", desc, "general-purpose", call)
		useResult(call, "Async agent launched successfully.\nagentId: "+t.id, nil)
		result("launched " + desc)
		go func() {
			time.Sleep(150 * time.Millisecond)
			inner := call + "-bash"
			useCall(inner, "Bash", map[string]any{"command": "echo inner", "description": "inner"}, call)
			bgSystem("task_progress", map[string]any{"task_id": t.id, "run_id": t.runID, "tool_use_id": call,
				"description": "Running inner", "subagent_type": "general-purpose", "last_tool_name": "Bash",
				"usage": map[string]any{"total_tokens": 500, "tool_uses": 1, "duration_ms": 150}})
			useResult(inner, "inner out", call)
			if f[0] == "SUBSUB" {
				nested := call + "-agent"
				useCall(nested, "Agent", map[string]any{"description": "nested " + desc, "subagent_type": "general-purpose", "prompt": "nested"}, call)
				nt := bgBegin("local_agent", "nested "+desc, "general-purpose", nested)
				_ = nt
				emit(map[string]any{"type": "assistant", "session_id": sid, "parent_tool_use_id": nested, "message": map[string]any{
					"role": "assistant", "content": []any{map[string]any{"type": "text", "text": "nested says hi"}}}})
			}
			emit(map[string]any{"type": "assistant", "session_id": sid, "parent_tool_use_id": call, "message": map[string]any{
				"role": "assistant", "content": []any{map[string]any{"type": "text", "text": "inner says hi"}}}})
			select {
			case <-time.After(d):
				bgEnd(t, "completed", "sub-agent report: "+desc)
			case <-t.stop:
			}
		}()
		return true
	}
	return false
}

// bgOutFile is the path a notification names: the real file for a shell, a
// made-up one for a sub-agent, which keeps its record elsewhere.
func bgOutFile(t *bgTask) string {
	if t.out != "" {
		return t.out
	}
	return "/tmp/fake/" + t.id + ".output"
}
