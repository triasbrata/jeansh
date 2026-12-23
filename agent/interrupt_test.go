package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func stopMsg(rid string) map[string]any {
	return map[string]any{"type": "control_request", "request_id": rid,
		"request": map[string]any{"subtype": "interrupt"}}
}

func toolUse(e env) bool {
	b, _ := json.Marshal(e.Ev["message"])
	return e.typ() == "assistant" && strings.Contains(string(b), `"tool_use"`)
}

// stopsSent counts the interrupt requests claude got.
func (r *rig) stopsSent() int {
	b, _ := os.ReadFile(filepath.Join(r.state, "controls.log"))
	return strings.Count(string(b), `"interrupt"`)
}

func (r *rig) twoDevices() (a, b *attached) {
	r.t.Helper()
	r.start("w", "t")
	a, b = r.attach("A"), r.attach("B")
	a.mustWait("live", isType("relay:live"))
	b.mustWait("live", isType("relay:live"))
	return a, b
}

func TestStopEndsTheTurnOnEveryDevice(t *testing.T) {
	r := newRig(t)
	a, b := r.twoDevices()
	a.user("HANG")
	b.mustWait("the running tool", toolUse)
	b.send(stopMsg("stop-1"))
	for _, d := range []*attached{a, b} {
		ev := d.mustWait("interrupted", isType("relay:interrupted"))
		if ev.Ev["by"] != "B" {
			t.Errorf("by %v, want B", ev.Ev["by"])
		}
		d.mustWait("the turn's end", func(e env) bool {
			return e.typ() == "result" && e.Ev["subtype"] == "error_during_execution"
		})
	}
	a.user("still there?")
	b.mustWait("the next answer", resultText("echo: still there?"))
}

func TestStopWithdrawsAWaitingAsk(t *testing.T) {
	r := newRig(t)
	a, b := r.twoDevices()
	a.user("please ASK")
	ask := a.mustWait("ask", isType("control_request"))
	rid := ask.Ev["request_id"].(string)
	b.mustWait("ask on B", isType("control_request"))
	a.send(stopMsg("stop-1"))
	b.mustWait("the ask withdrawn", func(e env) bool {
		return e.typ() == "relay:answered" && e.Ev["request_id"] == rid && e.Ev["cancelled"] == true
	})
	b.mustWait("interrupted", isType("relay:interrupted"))
	b.send(allowMsg(rid))
	b.mustWait("the late answer dropped", isType("relay:dropped_answer"))
	// Nothing is left waiting: the agent is idle and can sleep.
	out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
	if code != 0 {
		t.Fatalf("not idle after a stop: %d %s", code, out)
	}
}

func TestStopWithNothingRunning(t *testing.T) {
	r := newRig(t)
	a, b := r.twoDevices()
	a.send(stopMsg("stop-1"))
	a.mustWait("told so", isType("relay:interrupt_idle"))
	a.user("hi")
	a.mustWait("result", resultText("echo: hi"))
	a.send(stopMsg("stop-2"))
	a.mustWait("told so again", func(e env) bool {
		return e.typ() == "relay:interrupt_idle" && e.Ev["request_id"] == "stop-2"
	})
	if n := r.stopsSent(); n != 0 {
		t.Errorf("claude was interrupted %d times while idle", n)
	}
	if _, ok := b.wait(isType("relay:interrupt_idle"), 200*time.Millisecond); ok {
		t.Error("another device was told of a stop that stopped nothing")
	}
}

func TestStopThatDoesNotStopIsSaid(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_INTERRUPT_WAIT=300ms")
	a, b := r.twoDevices()
	a.user("HANG deaf")
	a.mustWait("the running tool", toolUse)
	a.send(stopMsg("stop-1"))
	ev := b.mustWait("the report", isType("relay:interrupt_failed"))
	if s, _ := ev.Ev["reason"].(string); !strings.Contains(s, "did not stop") {
		t.Errorf("reason %q", s)
	}
	// Claude is left running, and another Stop asks again.
	if out, _ := r.run(nil, "list"); !strings.Contains(out, `"state":"running"`) {
		t.Fatalf("claude was not left running: %s", out)
	}
	a.send(stopMsg("stop-2"))
	a.mustWait("the second report", func(e env) bool {
		return e.typ() == "relay:interrupt_failed" && e.Ev["request_id"] == "stop-2"
	})
	if n := r.stopsSent(); n != 2 {
		t.Errorf("claude got %d stops, want 2", n)
	}
}

func TestStopClaudeRefusesIsSaid(t *testing.T) {
	r := newRig(t)
	a, b := r.twoDevices()
	a.user("HANG refuse")
	a.mustWait("the running tool", toolUse)
	a.send(stopMsg("stop-1"))
	ev := b.mustWait("the refusal", isType("relay:interrupt_failed"))
	if s, _ := ev.Ev["reason"].(string); !strings.Contains(s, "cannot interrupt now") {
		t.Errorf("reason %q", s)
	}
}

func TestStopThatArrivesAsTheTurnEndsSaysNothing(t *testing.T) {
	r := newRig(t)
	a, b := r.twoDevices()
	a.user("HANG finishes")
	a.mustWait("the running tool", toolUse)
	a.send(stopMsg("stop-1"))
	b.mustWait("result", resultText("done anyway"))
	if _, ok := b.wait(isType("relay:interrupted"), 300*time.Millisecond); ok {
		t.Error("a turn that ended well was said to be interrupted")
	}
}
