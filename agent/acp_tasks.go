package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const acpMaxKeptTasks = 300

var (
	acpValidTaskIDRe   = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)
	acpBadTaskIDCharRe = regexp.MustCompile(`[^A-Za-z0-9_-]+`)

	// Explicit key=value task id patterns in tool output text.
	acpKVTaskIDRe = regexp.MustCompile(`(?i)\b(?:task[_\s-]?id)\s*[:=]\s*["'` + "`" + `]?([A-Za-z0-9_./:-]{1,128})["'` + "`" + `]?`)
	// Prose patterns like "background task task-1" or "background task: sess/task-2".
	acpBgTaskIDRe = regexp.MustCompile(`(?i)\bbackground\s+task\s*(?:id\s*)?(?:[:=#]|\s+as|\s+is)?\s*["'` + "`" + `]?([A-Za-z0-9_./:-]{2,128})["'` + "`" + `]?`)
	// "running in (the) background ... (as|with id) <id>"
	acpBgRunningIDRe = regexp.MustCompile(`(?i)\brunning\s+in\s+(?:the\s+)?background\b[^\n]{0,40}\b(?:as|id\s*[:=]?|task\s*[:=]?)\s*["'` + "`" + `]?([A-Za-z0-9_./:-]{2,128})["'` + "`" + `]?`)
	// Matches "exit code 1", "exited with status: 0", "exit_code=2", etc.
	acpExitCodeRe = regexp.MustCompile(`(?i)\bexit(?:ed)?(?:\s+with)?(?:\s+(?:code|status)|[_\s]code)?\s*[:=]\s*(\d{1,3})\b|\bexit(?:ed)?(?:\s+with)?\s+(?:code|status)\s+(\d{1,3})\b`)
	// "No active/running/background tasks" response from manage_task(list).
	acpNoActiveTasksRe = regexp.MustCompile(`(?i)\bno\s+(?:active|running|background|open)\s+tasks?\b`)
)

// acpBgTask tracks one Antigravity (`agy`) background shell task so Wren can
// emit normalized Claude stream-json events (`task_started`, `task_updated`,
// `task_notification`, `background_tasks_changed`) for the Processes dock and
// idle-sleep gating (`s.bgRunning`).
type acpBgTask struct {
	wrenID      string
	rawID       string
	toolUseID   string
	command     string
	description string
	startedAt   time.Time
	endedAt     time.Time
	status      string // "running", "completed", "failed", "stopped"
}

func (t acpBgTask) toListEntry() map[string]any {
	entry := map[string]any{
		"task_id":     t.wrenID,
		"task_type":   "local_bash",
		"description": t.description,
		"start_time":  t.startedAt.UnixMilli(),
	}
	if t.toolUseID != "" {
		entry["tool_use_id"] = t.toolUseID
	}
	return entry
}

// acpTaskTracker tracks active and recently completed agy background tasks
// across turns of a single ACP session. Callers must hold ACPBackend.mu.
type acpTaskTracker struct {
	order    []string
	byWrenID map[string]*acpBgTask
	byRawID  map[string]string
	byToolID map[string]string
}

func newACPTaskTracker() *acpTaskTracker {
	return &acpTaskTracker{
		byWrenID: map[string]*acpBgTask{},
		byRawID:  map[string]string{},
		byToolID: map[string]string{},
	}
}

// normalizeACPTaskID converts an agy taskId (which may contain `/` or exceed
// 64 chars) into a deterministic ID matching `^[A-Za-z0-9_-]{1,64}$`.
func normalizeACPTaskID(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if acpValidTaskIDRe.MatchString(raw) {
		return raw
	}
	cleaned := strings.Trim(acpBadTaskIDCharRe.ReplaceAllString(raw, "_"), "_-")
	sum := sha256.Sum256([]byte(raw))
	suffix := hex.EncodeToString(sum[:4])
	if cleaned == "" {
		return "agy_" + suffix
	}
	maxPrefix := 64 - 1 - len(suffix)
	if len(cleaned) > maxPrefix {
		cleaned = strings.TrimRight(cleaned[:maxPrefix], "_-")
	}
	if cleaned == "" {
		return "agy_" + suffix
	}
	return cleaned + "_" + suffix
}

func clipTaskDesc(s string, maxLen int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		s = strings.TrimSpace(s[:i])
	}
	if len(s) > maxLen {
		return s[:maxLen]
	}
	return s
}

func (tr *acpTaskTracker) resolve(id string) *acpBgTask {
	if id == "" {
		return nil
	}
	if t, ok := tr.byWrenID[id]; ok {
		return t
	}
	if wrenID, ok := tr.byRawID[id]; ok {
		return tr.byWrenID[wrenID]
	}
	if wrenID, ok := tr.byToolID[id]; ok {
		return tr.byWrenID[wrenID]
	}
	wrenID := normalizeACPTaskID(id)
	if t, ok := tr.byWrenID[wrenID]; ok {
		return t
	}
	return nil
}

func (tr *acpTaskTracker) bindRawID(existingID, rawID string) {
	rawID = strings.TrimSpace(rawID)
	if rawID == "" {
		return
	}
	t := tr.resolve(existingID)
	if t == nil {
		return
	}
	if t.rawID == "" {
		t.rawID = rawID
	}
	tr.byRawID[rawID] = t.wrenID
}

func (tr *acpTaskTracker) register(rawID, toolUseID, command, summary string, now time.Time) (acpBgTask, bool, []map[string]any) {
	rawID = strings.TrimSpace(rawID)
	toolUseID = strings.TrimSpace(toolUseID)

	var existing *acpBgTask
	if rawID != "" {
		existing = tr.resolve(rawID)
	}
	if existing == nil && toolUseID != "" {
		existing = tr.resolve(toolUseID)
	}
	if existing != nil {
		if rawID != "" {
			if existing.rawID == "" {
				existing.rawID = rawID
			}
			tr.byRawID[rawID] = existing.wrenID
		}
		if toolUseID != "" && existing.toolUseID == "" {
			existing.toolUseID = toolUseID
			tr.byToolID[toolUseID] = existing.wrenID
		}
		if command != "" && existing.command == "" {
			existing.command = command
		}
		if existing.description == "" {
			existing.description = clipTaskDesc(firstNonEmpty(summary, command, existing.wrenID), 300)
		}
		return *existing, false, nil
	}

	key := rawID
	if key == "" {
		key = toolUseID
	}
	wrenID := normalizeACPTaskID(key)
	if wrenID == "" {
		return acpBgTask{}, false, nil
	}
	// Avoid rare hash collision with an unrelated task.
	if prev, taken := tr.byWrenID[wrenID]; taken && prev.rawID != rawID {
		wrenID = normalizeACPTaskID(key + "_" + toolUseID)
	}

	desc := clipTaskDesc(firstNonEmpty(summary, command, rawID, toolUseID), 300)
	t := &acpBgTask{
		wrenID:      wrenID,
		rawID:       rawID,
		toolUseID:   toolUseID,
		command:     strings.TrimSpace(command),
		description: desc,
		startedAt:   now,
		status:      "running",
	}
	tr.order = append(tr.order, wrenID)
	tr.byWrenID[wrenID] = t
	if rawID != "" {
		tr.byRawID[rawID] = wrenID
	}
	if toolUseID != "" {
		tr.byToolID[toolUseID] = wrenID
	}
	tr.trim()
	return *t, true, tr.runningList()
}

func (tr *acpTaskTracker) finish(id, status string, now time.Time) (acpBgTask, bool, []map[string]any) {
	t := tr.resolve(strings.TrimSpace(id))
	if t == nil || t.status != "running" {
		return acpBgTask{}, false, nil
	}
	t.status = status
	t.endedAt = now
	return *t, true, tr.runningList()
}

func (tr *acpTaskTracker) finishAllRunning(status string, now time.Time) ([]acpBgTask, []map[string]any) {
	var finished []acpBgTask
	for _, id := range tr.order {
		t := tr.byWrenID[id]
		if t != nil && t.status == "running" {
			t.status = status
			t.endedAt = now
			finished = append(finished, *t)
		}
	}
	if len(finished) == 0 {
		return nil, nil
	}
	return finished, tr.runningList()
}

func (tr *acpTaskTracker) lookupStatus(id string) (string, bool) {
	t := tr.resolve(strings.TrimSpace(id))
	if t == nil {
		return "", false
	}
	return t.status, true
}

func (tr *acpTaskTracker) runningList() []map[string]any {
	out := make([]map[string]any, 0)
	for _, id := range tr.order {
		t := tr.byWrenID[id]
		if t != nil && t.status == "running" {
			out = append(out, t.toListEntry())
		}
	}
	return out
}

func (tr *acpTaskTracker) trim() {
	if len(tr.order) <= acpMaxKeptTasks {
		return
	}
	excess := len(tr.order) - acpMaxKeptTasks
	kept := make([]string, 0, len(tr.order))
	for _, id := range tr.order {
		t := tr.byWrenID[id]
		if excess > 0 && t != nil && t.status != "running" {
			delete(tr.byWrenID, id)
			if t.rawID != "" && tr.byRawID[t.rawID] == id {
				delete(tr.byRawID, t.rawID)
			}
			if t.toolUseID != "" && tr.byToolID[t.toolUseID] == id {
				delete(tr.byToolID, t.toolUseID)
			}
			excess--
			continue
		}
		kept = append(kept, id)
	}
	tr.order = kept
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if s := strings.TrimSpace(v); s != "" {
			return s
		}
	}
	return ""
}

// ---- Tool call inspection --------------------------------------------------

type acpRunCmdMeta struct {
	isRunCmd bool
	isDaemon bool
	command  string
	summary  string
}

func extractACPRunCmdMeta(kind, nameHint, title string, rawInput, args json.RawMessage) acpRunCmdMeta {
	raw := rawInput
	if !hasNonEmptyJSONObject(raw) && hasNonEmptyJSONObject(args) {
		raw = args
	}
	var obj map[string]any
	if len(raw) > 0 && string(raw) != "null" {
		_ = json.Unmarshal(raw, &obj)
	}
	lowName := strings.ToLower(strings.TrimSpace(nameHint))
	lowKind := strings.ToLower(strings.TrimSpace(kind))
	lowTitle := strings.ToLower(strings.TrimSpace(title))

	var cmd string
	for _, k := range []string{"CommandLine", "command", "cmd", "Command", "command_line"} {
		if s, ok := obj[k].(string); ok && strings.TrimSpace(s) != "" {
			cmd = strings.TrimSpace(s)
			break
		}
	}
	isRun := lowName == "run_command" || lowName == "bash" || lowKind == "execute" ||
		strings.Contains(lowTitle, "run_command") || (obj != nil && obj["CommandLine"] != nil)
	if !isRun {
		return acpRunCmdMeta{}
	}
	isDaemon, _ := obj["IsDaemon"].(bool)
	summary, _ := obj["toolSummary"].(string)
	if strings.TrimSpace(summary) == "" {
		summary, _ = obj["description"].(string)
	}
	return acpRunCmdMeta{
		isRunCmd: true,
		isDaemon: isDaemon,
		command:  cmd,
		summary:  strings.TrimSpace(summary),
	}
}

type acpManageTaskMeta struct {
	isManage bool
	action   string // "list", "status", "send_input", "kill"
	taskID   string
	input    string
}

func extractACPManageTaskMeta(nameHint, title string, rawInput, args json.RawMessage) acpManageTaskMeta {
	lowName := strings.ToLower(nameHint)
	lowTitle := strings.ToLower(title)
	if !strings.Contains(lowName, "manage_task") && !strings.Contains(lowTitle, "manage_task") {
		return acpManageTaskMeta{}
	}
	raw := rawInput
	if !hasNonEmptyJSONObject(raw) && hasNonEmptyJSONObject(args) {
		raw = args
	}
	var obj map[string]any
	if len(raw) > 0 && string(raw) != "null" {
		_ = json.Unmarshal(raw, &obj)
	}
	act, _ := obj["Action"].(string)
	if act == "" {
		act, _ = obj["action"].(string)
	}
	tid, _ := obj["TaskId"].(string)
	if tid == "" {
		tid, _ = obj["taskId"].(string)
	}
	if tid == "" {
		tid, _ = obj["task_id"].(string)
	}
	inp, _ := obj["Input"].(string)
	return acpManageTaskMeta{
		isManage: true,
		action:   strings.ToLower(strings.TrimSpace(act)),
		taskID:   strings.TrimSpace(tid),
		input:    inp,
	}
}

// ---- Output parsing --------------------------------------------------------

type acpParsedTaskInfo struct {
	taskID      string
	status      string // "", "running", "completed", "failed", "stopped"
	command     string
	description string
	exitCode    *int
	isBgHint    bool
}

func normalizeACPStatus(s string) string {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "running", "active", "in_progress", "in-progress", "pending", "started", "background":
		return "running"
	case "completed", "complete", "done", "finished", "exited", "success", "succeeded":
		return "completed"
	case "failed", "failure", "error", "errored", "crashed", "timeout", "timed_out", "timed-out":
		return "failed"
	case "killed", "stopped", "cancelled", "canceled", "terminated":
		return "stopped"
	default:
		return ""
	}
}

func parseACPExitCode(text string) *int {
	m := acpExitCodeRe.FindStringSubmatch(text)
	if len(m) < 3 {
		return nil
	}
	raw := m[1]
	if raw == "" {
		raw = m[2]
	}
	if raw == "" {
		return nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 0 || n > 999 {
		return nil
	}
	return &n
}

func extractTaskIDFromText(text string) (taskID string, hasBgHint bool) {
	low := strings.ToLower(text)
	hasBgHint = strings.Contains(low, "background task") ||
		strings.Contains(low, "in the background") ||
		strings.Contains(low, "in background") ||
		strings.Contains(low, "background process") ||
		strings.Contains(low, "daemon")

	if m := acpKVTaskIDRe.FindStringSubmatch(text); len(m) >= 2 {
		if id := cleanCandidateTaskID(m[1]); id != "" {
			return id, hasBgHint
		}
	}
	if m := acpBgTaskIDRe.FindStringSubmatch(text); len(m) >= 2 {
		if id := cleanCandidateTaskID(m[1]); id != "" {
			return id, true
		}
	}
	if m := acpBgRunningIDRe.FindStringSubmatch(text); len(m) >= 2 {
		if id := cleanCandidateTaskID(m[1]); id != "" {
			return id, true
		}
	}
	return "", hasBgHint
}

func cleanCandidateTaskID(s string) string {
	s = strings.TrimSpace(s)
	s = strings.Trim(s, ".,;:!?()[]{}<>\"'`")
	if len(s) < 2 || len(s) > 128 {
		return ""
	}
	switch strings.ToLower(s) {
	case "as", "is", "id", "in", "on", "to", "of", "at", "by", "for", "and",
		"the", "with", "from", "that", "this", "running", "started", "finished",
		"completed", "failed", "killed", "stopped", "status", "error", "none", "null":
		return ""
	}
	// Must contain at least one digit, hyphen, underscore, or slash to avoid
	// matching ordinary prose words like "background task watcher".
	if !strings.ContainsAny(s, "0123456789-_/") {
		return ""
	}
	return s
}

func parseACPTaskInfoFromMap(m map[string]any) (acpParsedTaskInfo, bool) {
	if m == nil {
		return acpParsedTaskInfo{}, false
	}
	var info acpParsedTaskInfo
	for _, k := range []string{"taskId", "task_id", "TaskId", "id"} {
		if s, ok := m[k].(string); ok && strings.TrimSpace(s) != "" {
			info.taskID = strings.TrimSpace(s)
			break
		}
	}
	for _, k := range []string{"status", "Status", "state", "State"} {
		if s, ok := m[k].(string); ok && strings.TrimSpace(s) != "" {
			info.status = normalizeACPStatus(s)
			break
		}
	}
	for _, k := range []string{"command", "CommandLine", "Command", "cmd"} {
		if s, ok := m[k].(string); ok && strings.TrimSpace(s) != "" {
			info.command = strings.TrimSpace(s)
			break
		}
	}
	for _, k := range []string{"description", "toolSummary", "summary", "title"} {
		if s, ok := m[k].(string); ok && strings.TrimSpace(s) != "" {
			info.description = strings.TrimSpace(s)
			break
		}
	}
	for _, k := range []string{"exitCode", "exit_code", "ExitCode"} {
		if f, ok := m[k].(float64); ok && f >= 0 && f <= 999 {
			code := int(f)
			info.exitCode = &code
			break
		}
	}
	if b, ok := m["isDaemon"].(bool); ok && b {
		info.isBgHint = true
	}
	if b, ok := m["IsDaemon"].(bool); ok && b {
		info.isBgHint = true
	}
	if b, ok := m["background"].(bool); ok && b {
		info.isBgHint = true
	}
	if info.taskID == "" && info.status == "" {
		return acpParsedTaskInfo{}, false
	}
	return info, true
}

func parseACPTaskOutputJSON(raw json.RawMessage, text string) ([]acpParsedTaskInfo, bool) {
	candidates := []string{}
	if trimmed := bytes.TrimSpace(raw); len(trimmed) > 0 && !bytes.Equal(trimmed, []byte("null")) {
		candidates = append(candidates, string(trimmed))
	}
	if trimmed := strings.TrimSpace(text); strings.HasPrefix(trimmed, "{") || strings.HasPrefix(trimmed, "[") {
		candidates = append(candidates, trimmed)
	}
	for _, c := range candidates {
		if strings.HasPrefix(c, "[") {
			var arr []map[string]any
			if json.Unmarshal([]byte(c), &arr) == nil {
				out := make([]acpParsedTaskInfo, 0, len(arr))
				for _, item := range arr {
					if info, ok := parseACPTaskInfoFromMap(item); ok {
						out = append(out, info)
					}
				}
				return out, true
			}
			continue
		}
		var obj map[string]any
		if json.Unmarshal([]byte(c), &obj) != nil || obj == nil {
			continue
		}
		for _, k := range []string{"tasks", "background_tasks", "backgroundTasks", "items"} {
			if rawArr, ok := obj[k].([]any); ok {
				out := make([]acpParsedTaskInfo, 0, len(rawArr))
				for _, item := range rawArr {
					if m, ok := item.(map[string]any); ok {
						if info, ok := parseACPTaskInfoFromMap(m); ok {
							out = append(out, info)
						}
					}
				}
				return out, true
			}
		}
		if info, ok := parseACPTaskInfoFromMap(obj); ok {
			return []acpParsedTaskInfo{info}, true
		}
	}
	return nil, false
}

func parseACPStatusFromText(text string) string {
	low := strings.ToLower(text)
	switch {
	case strings.Contains(low, "killed") || strings.Contains(low, "stopped") ||
		strings.Contains(low, "cancelled") || strings.Contains(low, "canceled") ||
		strings.Contains(low, "terminated"):
		return "stopped"
	case strings.Contains(low, "failed") || strings.Contains(low, "crashed") ||
		strings.Contains(low, "timed out") || strings.Contains(low, "timeout"):
		return "failed"
	case strings.Contains(low, "completed") || strings.Contains(low, "finished") ||
		strings.Contains(low, "exited") || strings.Contains(low, "done"):
		return "completed"
	case strings.Contains(low, "running") || strings.Contains(low, "in progress") ||
		strings.Contains(low, "still active"):
		return "running"
	default:
		return ""
	}
}

func formatACPFinishSummary(status string, exitCode *int) string {
	if exitCode != nil {
		return fmt.Sprintf("Exited with exit code %d", *exitCode)
	}
	switch status {
	case "stopped":
		return "Stopped background task"
	case "failed":
		return "Background command failed"
	default:
		return "Background command finished"
	}
}

// ---- Normalized event emission ---------------------------------------------

type acpTaskEvent struct {
	subtype string
	body    map[string]any
}

func makeTaskStartedEvent(t acpBgTask) acpTaskEvent {
	body := map[string]any{
		"type":        "system",
		"subtype":     "task_started",
		"task_id":     t.wrenID,
		"task_type":   "local_bash",
		"description": t.description,
		"start_time":  t.startedAt.UnixMilli(),
	}
	if t.toolUseID != "" {
		body["tool_use_id"] = t.toolUseID
	}
	return acpTaskEvent{subtype: "task_started", body: body}
}

func makeTaskFinishEvents(t acpBgTask, summary string) []acpTaskEvent {
	patchStatus := t.status
	if patchStatus == "stopped" {
		patchStatus = "killed"
	}
	upd := map[string]any{
		"type":    "system",
		"subtype": "task_updated",
		"task_id": t.wrenID,
		"patch": map[string]any{
			"status":   patchStatus,
			"end_time": t.endedAt.UnixMilli(),
		},
	}
	durMs := max(t.endedAt.Sub(t.startedAt).Milliseconds(), int64(0))
	note := map[string]any{
		"type":        "system",
		"subtype":     "task_notification",
		"task_id":     t.wrenID,
		"status":      t.status,
		"summary":     summary,
		"duration_ms": durMs,
	}
	if t.toolUseID != "" {
		note["tool_use_id"] = t.toolUseID
	}
	return []acpTaskEvent{
		{subtype: "task_updated", body: upd},
		{subtype: "task_notification", body: note},
	}
}

func makeBgTasksChangedEvent(tasks []map[string]any) acpTaskEvent {
	if tasks == nil {
		tasks = []map[string]any{}
	}
	return acpTaskEvent{
		subtype: "background_tasks_changed",
		body: map[string]any{
			"type":    "system",
			"subtype": "background_tasks_changed",
			"tasks":   tasks,
		},
	}
}

func (b *ACPBackend) emitTaskEvents(events []acpTaskEvent) {
	for _, ev := range events {
		b.emitJSON(ev.body)
	}
}

// collectRunCmdEventsLocked updates b.tasks for a run_command state transition
// and returns normalized events to emit after releasing b.mu.
func (b *ACPBackend) collectRunCmdEventsLocked(st *acpToolState, toolCallID string, isFinal, isErr bool, resultText string, now time.Time) []acpTaskEvent {
	if !st.runCmd.isRunCmd {
		return nil
	}
	var events []acpTaskEvent

	// 1. Daemon commands begin tracking immediately once their tool_use starts.
	if st.runCmd.isDaemon && !isFinal && st.bgTaskID == "" {
		t, started, snap := b.tasks.register("", toolCallID, st.runCmd.command, st.runCmd.summary, now)
		st.bgTaskID = t.wrenID
		if started {
			events = append(events, makeTaskStartedEvent(t), makeBgTasksChangedEvent(snap))
		}
		return events
	}

	if !isFinal {
		return nil
	}

	// 2. Final run_command result: check for structured JSON or text reporting a background taskId.
	var rawTaskID string
	var isBgReport bool
	var exitCode *int
	if infos, ok := parseACPTaskOutputJSON(st.rawOutput, resultText); ok && len(infos) == 1 {
		info := infos[0]
		if info.taskID != "" && (st.runCmd.isDaemon || info.isBgHint || info.status == "running") {
			rawTaskID = info.taskID
			isBgReport = true
		}
		exitCode = info.exitCode
	} else if id, hint := extractTaskIDFromText(resultText); id != "" && (st.runCmd.isDaemon || hint) {
		rawTaskID = id
		isBgReport = true
	}
	if exitCode == nil {
		exitCode = parseACPExitCode(resultText)
	}

	if isErr {
		if st.bgTaskID != "" {
			if t, ok, snap := b.tasks.finish(st.bgTaskID, "failed", now); ok {
				events = append(events, makeTaskFinishEvents(t, formatACPFinishSummary("failed", exitCode))...)
				events = append(events, makeBgTasksChangedEvent(snap))
			}
		}
		return events
	}

	if st.runCmd.isDaemon || isBgReport {
		if st.bgTaskID != "" {
			if rawTaskID != "" {
				b.tasks.bindRawID(st.bgTaskID, rawTaskID)
			}
			return events
		}
		t, started, snap := b.tasks.register(rawTaskID, toolCallID, st.runCmd.command, st.runCmd.summary, now)
		st.bgTaskID = t.wrenID
		if started {
			events = append(events, makeTaskStartedEvent(t), makeBgTasksChangedEvent(snap))
		}
	}
	return events
}

// collectManageTaskEventsLocked updates b.tasks when a manage_task tool call
// completes and returns normalized events to emit after releasing b.mu.
func (b *ACPBackend) collectManageTaskEventsLocked(st *acpToolState, isErr bool, resultText string, now time.Time) []acpTaskEvent {
	if !st.manageTask.isManage || isErr {
		return nil
	}
	var events []acpTaskEvent
	var dirty bool

	switch st.manageTask.action {
	case "kill":
		if st.manageTask.taskID == "" {
			return nil
		}
		if t, ok, _ := b.tasks.finish(st.manageTask.taskID, "stopped", now); ok {
			events = append(events, makeTaskFinishEvents(t, "Stopped via manage_task")...)
			dirty = true
		}

	case "status":
		infos, isJSON := parseACPTaskOutputJSON(st.rawOutput, resultText)
		if isJSON && len(infos) == 1 {
			info := infos[0]
			tid := firstNonEmpty(info.taskID, st.manageTask.taskID)
			if tid == "" {
				return nil
			}
			status := info.status
			if info.exitCode != nil && (status == "" || status == "completed") && *info.exitCode != 0 {
				status = "failed"
			}
			switch status {
			case "running":
				if t, started, _ := b.tasks.register(tid, "", info.command, info.description, now); started {
					events = append(events, makeTaskStartedEvent(t))
					dirty = true
				}
			case "completed", "failed", "stopped":
				if t, ok, _ := b.tasks.finish(tid, status, now); ok {
					events = append(events, makeTaskFinishEvents(t, formatACPFinishSummary(status, info.exitCode))...)
					dirty = true
				}
			}
		} else if st.manageTask.taskID != "" {
			status := parseACPStatusFromText(resultText)
			exitCode := parseACPExitCode(resultText)
			if exitCode != nil && (status == "" || status == "completed") && *exitCode != 0 {
				status = "failed"
			}
			switch status {
			case "running":
				if t, started, _ := b.tasks.register(st.manageTask.taskID, "", "", "", now); started {
					events = append(events, makeTaskStartedEvent(t))
					dirty = true
				}
			case "completed", "failed", "stopped":
				if t, ok, _ := b.tasks.finish(st.manageTask.taskID, status, now); ok {
					events = append(events, makeTaskFinishEvents(t, formatACPFinishSummary(status, exitCode))...)
					dirty = true
				}
			}
		}

	case "list":
		if infos, isJSON := parseACPTaskOutputJSON(st.rawOutput, resultText); isJSON {
			if len(infos) == 0 {
				if finished, _ := b.tasks.finishAllRunning("completed", now); len(finished) > 0 {
					for _, t := range finished {
						events = append(events, makeTaskFinishEvents(t, "Background task ended")...)
					}
					dirty = true
				}
				break
			}
			for _, info := range infos {
				if info.taskID == "" {
					continue
				}
				status := info.status
				if info.exitCode != nil && (status == "" || status == "completed") && *info.exitCode != 0 {
					status = "failed"
				}
				switch status {
				case "running":
					if t, started, _ := b.tasks.register(info.taskID, "", info.command, info.description, now); started {
						events = append(events, makeTaskStartedEvent(t))
						dirty = true
					}
				case "completed", "failed", "stopped":
					if t, ok, _ := b.tasks.finish(info.taskID, status, now); ok {
						events = append(events, makeTaskFinishEvents(t, formatACPFinishSummary(status, info.exitCode))...)
						dirty = true
					}
				}
			}
		} else if acpNoActiveTasksRe.MatchString(resultText) {
			if finished, _ := b.tasks.finishAllRunning("completed", now); len(finished) > 0 {
				for _, t := range finished {
					events = append(events, makeTaskFinishEvents(t, "Background task ended")...)
				}
				dirty = true
			}
		}
	}

	if dirty {
		events = append(events, makeBgTasksChangedEvent(b.tasks.runningList()))
	}
	return events
}

// StopTask handles Wren's `stop_task` control request for tracked agy
// background shell tasks cleanly (instead of rejecting with "not supported by
// agy"). ACP does not expose a direct out-of-band kill RPC for arbitrary
// background processes, so stopping a running tracked task marks it stopped
// in the Processes dock, clears s.bgRunning, and responds success with a note.
func (b *ACPBackend) StopTask(rid, taskID string) bool {
	if taskID == "" {
		if rid != "" {
			go b.emitControlResponse(rid, "error", "missing task_id", nil)
		}
		return true
	}
	b.mu.Lock()
	if b.closing || b.tasks == nil {
		b.mu.Unlock()
		if rid != "" {
			go b.emitControlResponse(rid, "error", "agy is not running", nil)
		}
		return false
	}
	status, found := b.tasks.lookupStatus(taskID)
	if !found {
		b.mu.Unlock()
		if rid != "" {
			go b.emitControlResponse(rid, "error", "unknown agy background task "+taskID, nil)
		}
		return true
	}
	if status != "running" {
		b.mu.Unlock()
		if rid != "" {
			go b.emitControlResponse(rid, "error", "task "+taskID+" has already ended", nil)
		}
		return true
	}
	t, ok, snap := b.tasks.finish(taskID, "stopped", b.timeNow())
	b.mu.Unlock()
	if !ok {
		if rid != "" {
			go b.emitControlResponse(rid, "error", "task "+taskID+" has already ended", nil)
		}
		return true
	}

	events := append(
		makeTaskFinishEvents(t, "Stopped (agy ACP cannot kill directly; ask agy to run manage_task kill if still running)"),
		makeBgTasksChangedEvent(snap),
	)
	go func() {
		b.emitTaskEvents(events)
		if rid != "" {
			b.emitControlResponse(rid, "success", "", map[string]any{
				"task_id": t.wrenID,
				"status":  "stopped",
			})
		}
	}()
	return true
}
