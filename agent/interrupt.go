package main

// Stop: a device ends the turn that is running, as Esc does in Claude Code's
// own terminal. The relay sends Claude the `interrupt` control request and
// tells every device how it went. Claude is never killed for it: one that does
// not stop is reported and left running.
//
// Measured on Claude Code 2.1.357: the foreground command and the background
// sub-agents end, background shells, scheduled jobs and wakeups go on, a
// waiting permission ask is withdrawn (control_cancel_request), the turn ends
// with a `result` that is no success, and a message sent during the turn runs
// next.

import (
	"encoding/json"
	"os"
	"time"
)

// Send now is the same request with `send_now` and the queued message's uuid
// (`message_uuid`), as the terminal's send-now key asks: Claude makes the turn
// give way to what waits, in queue order, and ends no background task. Its
// answer says what it did, and only "stopped" ends the turn as a Stop does.

// interruption is a Stop that Claude has not answered with the turn's end.
type interruption struct {
	id, by  string
	sendNow bool
	late    bool // reported as not stopping: another Stop asks again
	timer   *time.Timer
}

// messageUUIDLimit bounds the `message_uuid` a Send now passes on.
const messageUUIDLimit = 64

// interruptWait is how long Claude gets to end the turn before the devices
// are told it did not (JEANSH_AGENT_INTERRUPT_WAIT overrides).
func interruptWait() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_INTERRUPT_WAIT")); err == nil && d > 0 {
		return d
	}
	return 5 * time.Second
}

// interrupt is a device's Stop, or its Send now of the message uuid. Refusals
// are never `rejected`: that is what a helper from before Stop answers, and how
// a device tells it apart.
func (s *server) interrupt(c *client, rid string, sendNow bool, uuid string) {
	if rid == "" || len(rid) > 128 {
		s.sendTo(c, map[string]any{"relay": "interrupt_failed", "reason": "a stop needs a request_id"})
		return
	}
	s.mu.Lock()
	if !sendNow {
		s.dropLimitLocked("stopped") // a Stop: nothing goes on by itself
		s.outboxDraining = false
	}
	switch {
	case s.state == "waking" && !sendNow && len(s.queue) > 0 && !s.handed:
		s.queue, s.queueSeq = nil, nil
		s.wakeStopped = true
		if s.pickStop != nil {
			close(s.pickStop)
			s.pickStop = nil
		}
		s.emitRelayLocked(map[string]any{"relay": "interrupted", "by": c.label})
	case s.state == "waking":
		s.sendToLocked(c, map[string]any{"relay": "interrupt_failed", "request_id": rid,
			"reason": "Claude is still waking up: stop it once it is running."})
	case s.state != "running" || !s.turnActive && len(s.pending) == 0:
		s.sendToLocked(c, map[string]any{"relay": "interrupt_idle", "request_id": rid})
	case s.intr != nil && !s.intr.late && (sendNow || !s.intr.sendNow):
		// Another device asked first; its answer goes to everyone. A Stop is
		// not held back by a Send now, which may leave the turn running.
	default:
		s.endInterruptLocked()
		in := &interruption{id: rid, by: c.label, sendNow: sendNow}
		s.intr = in
		in.timer = time.AfterFunc(interruptWait(), func() { s.interruptLate(in) })
		b := s.backend
		s.mu.Unlock()
		if b != nil {
			b.Interrupt(rid, sendNow, uuid)
		}
		return
	}
	s.mu.Unlock()
}

func (s *server) interruptLate(in *interruption) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.intr != in {
		return
	}
	in.late = true
	s.emitRelayLocked(map[string]any{"relay": "interrupt_failed", "request_id": in.id,
		"reason": "Claude did not stop within " + interruptWait().String() + "; it is still running."})
}

func (s *server) endInterruptLocked() {
	if s.intr != nil {
		s.intr.timer.Stop()
		s.intr = nil
	}
}

// sendNowSparedLocked: Claude answered a Send now without stopping the turn
// ("nothing_waiting", or "delivering": the turn takes the message in, or it
// runs when its place comes), so there is no end of a turn to wait for. A
// Claude from before Send now says neither: it took a plain Stop.
func (s *server) sendNowSparedLocked(answer json.RawMessage) {
	var a struct {
		SendNow string `json:"send_now"`
	}
	json.Unmarshal(answer, &a)
	if a.SendNow == "nothing_waiting" || a.SendNow == "delivering" {
		s.endInterruptLocked()
	}
}

// interruptRefusedLocked: Claude answered the Stop with an error.
func (s *server) interruptRefusedLocked(why string) {
	id := s.intr.id
	s.endInterruptLocked()
	s.emitRelayLocked(map[string]any{"relay": "interrupt_failed", "request_id": id,
		"reason": "Claude would not stop: " + why})
}

// interruptedLocked: the turn a Stop was asked for has ended. One that ended
// well had finished before the Stop reached it, so nothing is said.
func (s *server) interruptedLocked(subtype string) {
	by := s.intr.by
	s.endInterruptLocked()
	if subtype == "success" {
		return
	}
	// Claude withdraws the asks it was waiting on; any it did not, nobody can
	// answer any more.
	for id := range s.pending {
		delete(s.pending, id)
		s.emitRelayLocked(map[string]any{"relay": "answered", "request_id": id, "by": "claude", "cancelled": true})
	}
	s.emitRelayLocked(map[string]any{"relay": "interrupted", "by": by})
}
