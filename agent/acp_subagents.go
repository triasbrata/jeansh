package main

import (
	"encoding/json"
	"fmt"
	"regexp"
	"strings"
)

// acpSubAgent tracks an official Antigravity (`agy`) sub-agent or workflow
// discovered solely from ACP tool-call payloads (never internal `.db` or
// protobuf files).
type acpSubAgent struct {
	conversationID string
	toolCallID     string
	taskType       string // "local_agent" or "local_workflow"
	typeName       string
	role           string
	prompt         string
	model          string
	workspace      string
	status         string // "running", "completed", "failed", "killed"
	startedAt      int64  // unix ms
	endedAt        int64  // unix ms
	summary        string
}

type acpSubAgentTracker struct {
	byID       map[string]*acpSubAgent
	byToolCall map[string]string
	defined    map[string]string
}

func newACPSubAgentTracker() acpSubAgentTracker {
	return acpSubAgentTracker{
		byID:       map[string]*acpSubAgent{},
		byToolCall: map[string]string{},
		defined:    map[string]string{},
	}
}

func (b *ACPBackend) resetSubAgentsLocked() {
	b.subAgents = newACPSubAgentTracker()
}

// acpSubAgentDescription picks the short display name for a sub-agent task.
func (sa *acpSubAgent) description() string {
	for _, s := range []string{sa.role, sa.typeName, sa.prompt} {
		if t := strings.TrimSpace(s); t != "" {
			if len(t) > 120 {
				return t[:120]
			}
			return t
		}
	}
	return sa.conversationID
}

func (sa *acpSubAgent) taskSnapshot() map[string]any {
	m := map[string]any{
		"task_id":          sa.conversationID,
		"task_type":        sa.taskType,
		"tool_use_id":      sa.toolCallID,
		"description":      sa.description(),
		"accepts_messages": sa.taskType == "local_agent",
	}
	if sa.typeName != "" {
		m["subagent_type"] = sa.typeName
	}
	if sa.startedAt > 0 {
		m["start_time"] = sa.startedAt
	}
	return m
}

func (b *ACPBackend) runningSubAgentTasksLocked() []map[string]any {
	out := make([]map[string]any, 0, len(b.subAgents.byID))
	for _, sa := range b.subAgents.byID {
		if sa.status == "running" {
			out = append(out, sa.taskSnapshot())
		}
	}
	return out
}

func (b *ACPBackend) subAgentStartedEventLocked(sid string, sa *acpSubAgent) map[string]any {
	ev := sa.taskSnapshot()
	ev["type"] = "system"
	ev["subtype"] = "task_started"
	ev["session_id"] = sid
	return ev
}

func (b *ACPBackend) subAgentEndedEventsLocked(sid string, sa *acpSubAgent, patchStatus, notifyStatus string, nowMs int64) []map[string]any {
	sa.status = patchStatus
	sa.endedAt = nowMs
	upd := map[string]any{
		"type":       "system",
		"subtype":    "task_updated",
		"session_id": sid,
		"task_id":    sa.conversationID,
		"patch": map[string]any{
			"status":   patchStatus,
			"end_time": nowMs,
		},
	}
	note := map[string]any{
		"type":        "system",
		"subtype":     "task_notification",
		"session_id":  sid,
		"task_id":     sa.conversationID,
		"task_type":   sa.taskType,
		"tool_use_id": sa.toolCallID,
		"status":      notifyStatus,
		"description": sa.description(),
	}
	if sa.summary != "" {
		note["summary"] = sa.summary
	}
	if sa.startedAt > 0 && nowMs >= sa.startedAt {
		note["duration_ms"] = nowMs - sa.startedAt
	}
	return []map[string]any{upd, note}
}

func (b *ACPBackend) backgroundChangedEventLocked(sid string) map[string]any {
	return map[string]any{
		"type":       "system",
		"subtype":    "background_tasks_changed",
		"session_id": sid,
		"tasks":      b.runningSubAgentTasksLocked(),
	}
}

// isACPSubAgentToolName reports whether name is one of the official `agy`
// sub-agent / workflow tools.
func isACPSubAgentToolName(name string) string {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "invoke_subagent":
		return "invoke_subagent"
	case "define_subagent":
		return "define_subagent"
	case "manage_subagents":
		return "manage_subagents"
	case "send_message":
		return "send_message"
	case "run_workflow":
		return "run_workflow"
	default:
		return ""
	}
}

// normalizeACPSubAgentInput enriches official `agy` sub-agent tool inputs
// without dropping any original field (TypeName, Role, Prompt, Model,
// Workspace, Recipient, Message, Action, ConversationIds).
func normalizeACPSubAgentInput(toolName string, input map[string]any) {
	switch toolName {
	case "invoke_subagent":
		if _, ok := input["subagent_type"]; !ok {
			if tn := firstNonEmptyString(input, "TypeName", "typeName", "type_name"); tn != "" {
				input["subagent_type"] = tn
			}
		}
		if _, ok := input["description"]; !ok {
			if role := firstNonEmptyString(input, "Role", "role"); role != "" {
				input["description"] = role
			} else if tn := firstNonEmptyString(input, "TypeName", "typeName", "type_name"); tn != "" {
				input["description"] = tn
			}
		}
		if _, ok := input["prompt"]; !ok {
			if p := firstNonEmptyString(input, "Prompt", "prompt"); p != "" {
				input["prompt"] = p
			}
		}
	case "manage_subagents":
		if _, ok := input["description"]; !ok {
			act := strings.ToLower(strings.TrimSpace(firstNonEmptyString(input, "Action", "action")))
			ids := stringSliceFromInput(input, "ConversationIds", "conversationIds", "conversation_ids")
			switch {
			case act == "kill" && len(ids) > 0:
				input["description"] = "kill " + strings.Join(ids, ", ")
			case act == "kill_all":
				input["description"] = "kill all sub-agents"
			case act == "list":
				input["description"] = "list sub-agents"
			}
		}
	case "run_workflow":
		if _, ok := input["description"]; !ok {
			if d := firstNonEmptyString(input, "Description", "description"); d != "" {
				input["description"] = d
			}
		}
	}
}

func firstNonEmptyString(m map[string]any, keys ...string) string {
	for _, k := range keys {
		if s, ok := m[k].(string); ok {
			if t := strings.TrimSpace(s); t != "" {
				return t
			}
		}
	}
	return ""
}

func stringSliceFromInput(m map[string]any, keys ...string) []string {
	for _, k := range keys {
		v, ok := m[k]
		if !ok || v == nil {
			continue
		}
		switch x := v.(type) {
		case []string:
			var out []string
			for _, s := range x {
				if t := strings.TrimSpace(s); t != "" {
					out = append(out, t)
				}
			}
			return out
		case []any:
			var out []string
			for _, item := range x {
				if s, ok := item.(string); ok {
					if t := strings.TrimSpace(s); t != "" {
						out = append(out, t)
					}
				}
			}
			return out
		case string:
			if t := strings.TrimSpace(x); t != "" {
				return []string{t}
			}
		}
	}
	return nil
}

var (
	reACPConversationID = regexp.MustCompile(`(?i)\bconversation_?id["']?\s*[:=]\s*["']?([A-Za-z0-9_-]{1,64})`)
	reACPNoSubAgents    = regexp.MustCompile(`(?i)\bno\s+(?:active\s+|running\s+)?sub-?agents?\b`)
)

func extractACPConversationID(resultText string, rawOutput json.RawMessage) string {
	if id := extractJSONFieldString(rawOutput, "conversationId", "conversation_id"); id != "" && taskIDRe.MatchString(id) {
		return id
	}
	trimmed := strings.TrimSpace(resultText)
	if strings.HasPrefix(trimmed, "{") {
		if id := extractJSONFieldString([]byte(trimmed), "conversationId", "conversation_id"); id != "" && taskIDRe.MatchString(id) {
			return id
		}
	}
	if m := reACPConversationID.FindStringSubmatch(resultText); len(m) == 2 && taskIDRe.MatchString(m[1]) {
		return m[1]
	}
	return ""
}

func extractJSONFieldString(raw []byte, keys ...string) string {
	if len(raw) == 0 {
		return ""
	}
	var v any
	if json.Unmarshal(raw, &v) != nil {
		return ""
	}
	var walk func(x any, depth int) string
	walk = func(x any, depth int) string {
		if depth > 3 || x == nil {
			return ""
		}
		m, ok := x.(map[string]any)
		if !ok {
			return ""
		}
		for _, k := range keys {
			if s, ok := m[k].(string); ok && strings.TrimSpace(s) != "" {
				return strings.TrimSpace(s)
			}
		}
		for _, subKey := range []string{"data", "result", "subagent"} {
			if sub, ok := m[subKey]; ok {
				if s := walk(sub, depth+1); s != "" {
					return s
				}
			}
		}
		return ""
	}
	return walk(v, 0)
}

func extractACPResultStatus(resultText string, rawOutput json.RawMessage) string {
	if s := extractJSONFieldString(rawOutput, "status", "state"); s != "" {
		return strings.ToLower(s)
	}
	trimmed := strings.TrimSpace(resultText)
	if strings.HasPrefix(trimmed, "{") {
		if s := extractJSONFieldString([]byte(trimmed), "status", "state"); s != "" {
			return strings.ToLower(s)
		}
	}
	return ""
}

func extractACPResultSuccess(resultText string, rawOutput json.RawMessage) (known bool, ok bool) {
	check := func(raw []byte) (bool, bool) {
		if len(raw) == 0 {
			return false, false
		}
		var m map[string]any
		if json.Unmarshal(raw, &m) != nil {
			return false, false
		}
		if b, exists := m["success"].(bool); exists {
			return true, b
		}
		return false, false
	}
	if k, v := check(rawOutput); k {
		return k, v
	}
	trimmed := strings.TrimSpace(resultText)
	if strings.HasPrefix(trimmed, "{") {
		return check([]byte(trimmed))
	}
	return false, false
}

func classifyACPSubAgentStatus(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "running", "working", "active", "in_progress", "started", "launched":
		return "running"
	case "completed", "complete", "done", "finished", "idle", "succeeded", "success":
		return "completed"
	case "failed", "error":
		return "failed"
	case "killed", "stopped", "cancelled", "canceled":
		return "killed"
	default:
		return ""
	}
}

type acpListedSubAgent struct {
	id      string
	status  string
	summary string
}

// parseACPManageSubAgentsList extracts official sub-agent statuses from a
// `manage_subagents(Action: "list")` tool result. authoritative is true when
// the output is a complete structured list (or explicit "no sub-agents" text),
// allowing absent running agents to be marked completed.
func parseACPManageSubAgentsList(resultText string, rawOutput json.RawMessage, knownIDs map[string]*acpSubAgent) (items []acpListedSubAgent, authoritative bool) {
	parseJSON := func(raw []byte) ([]acpListedSubAgent, bool) {
		if len(raw) == 0 {
			return nil, false
		}
		var arr []map[string]any
		if json.Unmarshal(raw, &arr) == nil {
			return extractListedFromMaps(arr), true
		}
		var obj map[string]any
		if json.Unmarshal(raw, &obj) != nil {
			return nil, false
		}
		for _, k := range []string{"subagents", "agents", "tasks", "conversations"} {
			if rawList, exists := obj[k]; exists {
				b, _ := json.Marshal(rawList)
				var list []map[string]any
				if json.Unmarshal(b, &list) == nil {
					return extractListedFromMaps(list), true
				}
			}
		}
		return nil, false
	}

	if parsed, ok := parseJSON(rawOutput); ok {
		return parsed, true
	}
	trimmed := strings.TrimSpace(resultText)
	if strings.HasPrefix(trimmed, "[") || strings.HasPrefix(trimmed, "{") {
		if parsed, ok := parseJSON([]byte(trimmed)); ok {
			return parsed, true
		}
	}
	if reACPNoSubAgents.MatchString(resultText) {
		return nil, true
	}

	// Best-effort line-oriented match against already-tracked conversationIds.
	for _, line := range strings.Split(resultText, "\n") {
		low := strings.ToLower(line)
		for id := range knownIDs {
			if !strings.Contains(line, id) {
				continue
			}
			var st string
			for _, tok := range []struct {
				word, state string
			}{
				{"killed", "killed"},
				{"stopped", "killed"},
				{"cancelled", "killed"},
				{"canceled", "killed"},
				{"failed", "failed"},
				{"error", "failed"},
				{"completed", "completed"},
				{"complete", "completed"},
				{"finished", "completed"},
				{"done", "completed"},
				{"idle", "completed"},
				{"running", "running"},
				{"working", "running"},
				{"active", "running"},
			} {
				if strings.Contains(low, tok.word) {
					st = tok.state
					break
				}
			}
			if st != "" {
				items = append(items, acpListedSubAgent{id: id, status: st})
			}
		}
	}
	return items, false
}

func extractListedFromMaps(rows []map[string]any) []acpListedSubAgent {
	out := make([]acpListedSubAgent, 0, len(rows))
	for _, m := range rows {
		id := firstNonEmptyString(m, "conversationId", "conversation_id", "task_id", "id")
		if id == "" || !taskIDRe.MatchString(id) {
			continue
		}
		st := classifyACPSubAgentStatus(firstNonEmptyString(m, "status", "state"))
		summary := firstNonEmptyString(m, "summary", "result", "output", "message")
		if len(summary) > 1000 {
			summary = summary[:1000]
		}
		out = append(out, acpListedSubAgent{id: id, status: st, summary: summary})
	}
	return out
}

func (b *ACPBackend) observeSubAgentToolStart(toolName string, input map[string]any) {
	if isACPSubAgentToolName(toolName) != "define_subagent" {
		return
	}
	name := firstNonEmptyString(input, "Name", "name")
	if name == "" {
		return
	}
	desc := firstNonEmptyString(input, "Description", "description")
	b.mu.Lock()
	if b.subAgents.defined == nil {
		b.subAgents.defined = map[string]string{}
	}
	b.subAgents.defined[name] = desc
	b.mu.Unlock()
}

func (b *ACPBackend) observeSubAgentToolResult(sid, toolCallID, toolName string, input map[string]any, resultText string, rawOutput json.RawMessage, isErr bool) {
	canonical := isACPSubAgentToolName(toolName)
	if canonical == "" || isErr {
		return
	}
	nowMs := b.timeNow().UnixMilli()
	var events []map[string]any

	b.mu.Lock()
	if b.subAgents.byID == nil {
		b.resetSubAgentsLocked()
	}
	switch canonical {
	case "define_subagent":
		if name := firstNonEmptyString(input, "Name", "name"); name != "" {
			b.subAgents.defined[name] = firstNonEmptyString(input, "Description", "description")
		}

	case "invoke_subagent":
		cid := extractACPConversationID(resultText, rawOutput)
		if cid == "" {
			break
		}
		sa := &acpSubAgent{
			conversationID: cid,
			toolCallID:     toolCallID,
			taskType:       "local_agent",
			typeName:       firstNonEmptyString(input, "TypeName", "typeName", "subagent_type"),
			role:           firstNonEmptyString(input, "Role", "role", "description"),
			prompt:         firstNonEmptyString(input, "Prompt", "prompt"),
			model:          firstNonEmptyString(input, "Model", "model"),
			workspace:      firstNonEmptyString(input, "Workspace", "workspace"),
			status:         "running",
			startedAt:      nowMs,
		}
		b.subAgents.byID[cid] = sa
		b.subAgents.byToolCall[toolCallID] = cid
		events = append(events, b.subAgentStartedEventLocked(sid, sa))
		if terminal := classifyACPSubAgentStatus(extractACPResultStatus(resultText, rawOutput)); terminal != "" && terminal != "running" {
			notifyStatus := terminal
			if terminal == "killed" {
				notifyStatus = "stopped"
			}
			sa.summary = extractJSONFieldString(rawOutput, "summary", "result", "output")
			events = append(events, b.subAgentEndedEventsLocked(sid, sa, terminal, notifyStatus, nowMs)...)
		}
		events = append(events, b.backgroundChangedEventLocked(sid))

	case "send_message":
		if known, ok := extractACPResultSuccess(resultText, rawOutput); known && !ok {
			break
		}
		recipient := firstNonEmptyString(input, "Recipient", "recipient", "to")
		sa := b.subAgents.byID[recipient]
		if sa == nil {
			break
		}
		if sa.status != "running" {
			sa.status = "running"
			sa.startedAt = nowMs
			sa.endedAt = 0
			sa.summary = ""
			events = append(events, b.subAgentStartedEventLocked(sid, sa))
			events = append(events, b.backgroundChangedEventLocked(sid))
		}

	case "manage_subagents":
		action := strings.ToLower(strings.TrimSpace(firstNonEmptyString(input, "Action", "action")))
		changed := false
		switch action {
		case "kill":
			ids := stringSliceFromInput(input, "ConversationIds", "conversationIds", "conversation_ids")
			for _, id := range ids {
				sa := b.subAgents.byID[id]
				if sa == nil {
					if mapped := b.subAgents.byToolCall[id]; mapped != "" {
						sa = b.subAgents.byID[mapped]
					}
				}
				if sa == nil || sa.status == "killed" {
					continue
				}
				sa.summary = "Stopped"
				events = append(events, b.subAgentEndedEventsLocked(sid, sa, "killed", "stopped", nowMs)...)
				changed = true
			}
		case "kill_all":
			for _, sa := range b.subAgents.byID {
				if sa.status != "running" {
					continue
				}
				sa.summary = "Stopped"
				events = append(events, b.subAgentEndedEventsLocked(sid, sa, "killed", "stopped", nowMs)...)
				changed = true
			}
		case "list":
			listed, authoritative := parseACPManageSubAgentsList(resultText, rawOutput, b.subAgents.byID)
			seen := map[string]bool{}
			for _, item := range listed {
				sa := b.subAgents.byID[item.id]
				if sa == nil {
					continue
				}
				seen[item.id] = true
				switch item.status {
				case "running":
					if sa.status != "running" {
						sa.status = "running"
						sa.startedAt = nowMs
						sa.endedAt = 0
						sa.summary = ""
						events = append(events, b.subAgentStartedEventLocked(sid, sa))
						changed = true
					}
				case "completed", "failed", "killed":
					if sa.status == "running" {
						if item.summary != "" {
							sa.summary = item.summary
						}
						notifyStatus := item.status
						if item.status == "killed" {
							notifyStatus = "stopped"
						}
						events = append(events, b.subAgentEndedEventsLocked(sid, sa, item.status, notifyStatus, nowMs)...)
						changed = true
					}
				}
			}
			if authoritative {
				for id, sa := range b.subAgents.byID {
					if sa.taskType == "local_agent" && sa.status == "running" && !seen[id] {
						events = append(events, b.subAgentEndedEventsLocked(sid, sa, "completed", "completed", nowMs)...)
						changed = true
					}
				}
			}
		}
		if changed {
			events = append(events, b.backgroundChangedEventLocked(sid))
		}

	case "run_workflow":
		wfID := extractJSONFieldString(rawOutput, "workflow_id", "workflowId", "task_id", "taskId", "conversationId")
		if wfID == "" {
			if trimmed := strings.TrimSpace(resultText); strings.HasPrefix(trimmed, "{") {
				wfID = extractJSONFieldString([]byte(trimmed), "workflow_id", "workflowId", "task_id", "taskId", "conversationId")
			}
		}
		if wfID == "" || !taskIDRe.MatchString(wfID) {
			break
		}
		status := classifyACPSubAgentStatus(extractACPResultStatus(resultText, rawOutput))
		if status == "" {
			status = "running"
		}
		sa := &acpSubAgent{
			conversationID: wfID,
			toolCallID:     toolCallID,
			taskType:       "local_workflow",
			typeName:       "workflow",
			role:           firstNonEmptyString(input, "Description", "description"),
			status:         "running",
			startedAt:      nowMs,
		}
		b.subAgents.byID[wfID] = sa
		b.subAgents.byToolCall[toolCallID] = wfID
		events = append(events, b.subAgentStartedEventLocked(sid, sa))
		if status != "running" {
			notifyStatus := status
			if status == "killed" {
				notifyStatus = "stopped"
			}
			events = append(events, b.subAgentEndedEventsLocked(sid, sa, status, notifyStatus, nowMs)...)
		}
		events = append(events, b.backgroundChangedEventLocked(sid))
	}
	b.mu.Unlock()

	for _, ev := range events {
		b.emitJSON(ev)
	}
}

// stopSubAgentTask translates Wren's `stop_task` control request for a tracked
// `agy` sub-agent into an official `session/prompt` asking `agy` to call
// `manage_subagents(Action: "kill", ConversationIds: [...])`.
func (b *ACPBackend) stopSubAgentTask(rid, taskID string) bool {
	if taskID == "" {
		if rid != "" {
			go b.emitControlResponse(rid, "error", "stop_task requires a task_id", nil)
		}
		return true
	}
	b.mu.Lock()
	sa := b.subAgents.byID[taskID]
	if sa == nil {
		if mapped := b.subAgents.byToolCall[taskID]; mapped != "" {
			sa = b.subAgents.byID[mapped]
		}
	}
	closed := b.promptClosed || b.promptCh == nil || b.closing
	var cid string
	running := false
	if sa != nil {
		cid = sa.conversationID
		running = sa.status == "running"
	}
	b.mu.Unlock()

	if sa == nil || !running {
		if rid != "" {
			go b.emitControlResponse(rid, "error", "no running agy sub-agent with id "+taskID, nil)
		}
		return true
	}
	if closed {
		if rid != "" {
			go b.emitControlResponse(rid, "error", "agy session is closing", nil)
		}
		return true
	}

	prompt := fmt.Sprintf(
		"Stop the sub-agent %q: call manage_subagents once with `Action` set to \"kill\" and `ConversationIds` set to [\"%s\"]. Do nothing else.",
		cid, cid,
	)
	line := marshalPlain(map[string]any{
		"type": "user",
		"message": map[string]any{
			"role":    "user",
			"content": prompt,
		},
	})
	if !b.SendUser(line) {
		if rid != "" {
			go b.emitControlResponse(rid, "error", "could not enqueue stop request for "+cid, nil)
		}
		return true
	}
	if rid != "" {
		go b.emitControlResponse(rid, "success", "", map[string]any{})
	}
	return true
}
