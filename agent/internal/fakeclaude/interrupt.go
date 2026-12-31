package main

import (
	"slices"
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
//
// A message with a uuid sent while a HANG waits is queued, as the real CLI
// does: `command_lifecycle` says `queued`, then `started` once the turn ends.
//
// `cancel_async_message` drops a queued message, as 2.1.358 does: its
// `command_lifecycle` says `cancelled`, then the answer says `cancelled` true.
// One that says TAKEN is taken up as the request arrives: it starts, and the
// answer says false, as for a message that is not queued.
//
// An interrupt with `send_now` (2.1.358, capability interrupt_send_now_v1) does
// the same only when a message waits (the one `message_uuid` names, else any):
// the queue runs in its order, background sub-agents are left alone, and the
// answer says "stopped"; with none waiting it does nothing and says
// "nothing_waiting".

type waitingTurn struct {
	askID string
	abort chan struct{}
}

var (
	stopMu     sync.Mutex
	waiting    []*waitingTurn
	stopDeaf   bool
	stopRefuse bool
	queuedMsgs []queuedMsg
)

type queuedMsg struct {
	uuid  string
	taken bool // TAKEN: it starts as a cancel of it arrives
	run   func()
}

func lifecycle(uuid, state string) {
	emit(map[string]any{"type": "command_lifecycle", "command_uuid": uuid, "state": state, "session_id": sid})
}

// queueBehind holds run while a turn hangs; false when nothing does.
func queueBehind(uuid, text string, run func()) bool {
	stopMu.Lock()
	defer stopMu.Unlock()
	if uuid == "" || len(waiting) == 0 {
		return false
	}
	lifecycle(uuid, "queued")
	queuedMsgs = append(queuedMsgs, queuedMsg{uuid, strings.Contains(text, "TAKEN"), func() {
		lifecycle(uuid, "started")
		run()
	}})
	return true
}

func startQueued() {
	stopMu.Lock()
	next := queuedMsgs
	queuedMsgs = nil
	stopMu.Unlock()
	for _, m := range next {
		m.run()
	}
}

func cancelQueued(requestID, uuid string) {
	stopMu.Lock()
	var found *queuedMsg
	if i := slices.IndexFunc(queuedMsgs, func(m queuedMsg) bool { return m.uuid == uuid }); i >= 0 {
		m := queuedMsgs[i]
		found = &m
		queuedMsgs = slices.Delete(queuedMsgs, i, i+1)
	}
	stopMu.Unlock()
	answer := map[string]any{"cancelled": false}
	switch {
	case found != nil && found.taken:
		defer found.run()
	case found != nil:
		lifecycle(uuid, "cancelled")
		answer = map[string]any{"cancelled": true, "message_uuid": uuid}
	}
	emit(map[string]any{"type": "control_response", "response": map[string]any{
		"subtype": "success", "request_id": requestID, "response": answer}})
}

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

func interrupt(requestID string, sendNow bool, messageUUID string) {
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
	named := func(m queuedMsg) bool { return messageUUID == "" || m.uuid == messageUUID }
	if sendNow && !slices.ContainsFunc(queuedMsgs, named) {
		stopMu.Unlock()
		emit(map[string]any{"type": "control_response", "response": map[string]any{
			"subtype": "success", "request_id": requestID,
			"response": map[string]any{"still_queued": []any{}, "send_now": "nothing_waiting"}}})
		return
	}
	turns := waiting
	waiting = nil
	still := []any{}
	for _, m := range queuedMsgs {
		still = append(still, m.uuid)
	}
	stopMu.Unlock()
	answer := map[string]any{"still_queued": still}
	if sendNow {
		answer["send_now"] = "stopped"
	}
	for _, t := range turns {
		if t.askID != "" {
			emit(map[string]any{"type": "control_cancel_request", "request_id": t.askID})
		}
	}
	emit(map[string]any{"type": "control_response", "response": map[string]any{
		"subtype": "success", "request_id": requestID, "response": answer}})
	if !sendNow {
		bgStopAgents()
	}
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
	defer startQueued()
	if strings.Contains(text, "finishes") {
		emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid, "result": "done anyway"})
		return
	}
	interrupted(id, " for tool use")
}
