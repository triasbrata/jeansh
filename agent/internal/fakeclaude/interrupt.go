package main

import (
	"strings"
	"sync"
)

// Stop, as Claude Code 2.1.357 takes the `interrupt` control request (measured
// against the real CLI): a waiting permission ask is withdrawn
// (control_cancel_request), then the request is answered, background
// sub-agents are killed (background shells go on), and the turn ends with the
// refused tool call, "[Request interrupted by user …]" and a result of
// subtype error_during_execution.
//
//	HANG          a Bash call that never returns: only a Stop ends the turn
//	HANG deaf     the same, but a Stop is neither answered nor obeyed
//	HANG refuse   the same, but a Stop is answered with an error
//	HANG finishes the same, but the turn ends well as the Stop arrives

type waitingTurn struct {
	askID string
	abort chan struct{}
}

var (
	stopMu     sync.Mutex
	waiting    []*waitingTurn
	stopDeaf   bool
	stopRefuse bool
)

// interruptible registers a turn that a Stop ends, with the ask it waits on.
func interruptible(askID string) *waitingTurn {
	t := &waitingTurn{askID: askID, abort: make(chan struct{})}
	stopMu.Lock()
	waiting = append(waiting, t)
	stopMu.Unlock()
	return t
}

// answered: the turn went on by itself, so a Stop has nothing to end.
func answered(t *waitingTurn) {
	stopMu.Lock()
	defer stopMu.Unlock()
	for i, x := range waiting {
		if x == t {
			waiting = append(waiting[:i], waiting[i+1:]...)
			return
		}
	}
}

func interrupt(requestID string) {
	stopMu.Lock()
	if stopDeaf {
		stopMu.Unlock()
		return
	}
	if stopRefuse {
		stopMu.Unlock()
		emit(map[string]any{"type": "control_response", "response": map[string]any{
			"subtype": "error", "request_id": requestID, "error": "cannot interrupt now"}})
		return
	}
	turns := waiting
	waiting = nil
	stopMu.Unlock()
	for _, t := range turns {
		if t.askID != "" {
			emit(map[string]any{"type": "control_cancel_request", "request_id": t.askID})
		}
	}
	emit(map[string]any{"type": "control_response", "response": map[string]any{
		"subtype": "success", "request_id": requestID, "response": map[string]any{"still_queued": []any{}}}})
	bgStopAgents()
	for _, t := range turns {
		close(t.abort)
	}
}

// interrupted ends a turn a Stop cut short, with the tool call it was in.
func interrupted(callID, how string) {
	if callID != "" {
		emit(map[string]any{"type": "user", "session_id": sid, "message": map[string]any{
			"role": "user", "content": []any{map[string]any{"type": "tool_result", "tool_use_id": callID, "is_error": true,
				"content": "The user doesn't want to proceed with this tool use. The tool use was rejected."}}}})
	}
	emit(map[string]any{"type": "user", "session_id": sid, "message": map[string]any{
		"role": "user", "content": []any{map[string]any{"type": "text", "text": "[Request interrupted by user" + how + "]"}}}})
	emit(map[string]any{"type": "result", "subtype": "error_during_execution", "is_error": true,
		"terminal_reason": "aborted_tools", "session_id": sid})
}

// hang is the HANG trigger: a tool call that only a Stop ends.
func hang(text string) {
	stopMu.Lock()
	stopDeaf = strings.Contains(text, "deaf")
	stopRefuse = strings.Contains(text, "refuse")
	stopMu.Unlock()
	id := uniqueID("toolu_")
	t := interruptible("")
	// What follows HANG names the command, so a test can tell one from the next.
	useCall(id, "Bash", map[string]any{"command": "sleep 600" + strings.TrimPrefix(text, "HANG")}, nil)
	<-t.abort
	if strings.Contains(text, "finishes") {
		emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid, "result": "done anyway"})
		return
	}
	interrupted(id, " for tool use")
}
