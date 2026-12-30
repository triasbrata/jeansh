//go:build !windows

package main

import (
	"strings"
	"testing"
	"time"
)

// `stop --if-idle` is the relay's one step: it stops an agent with nothing under
// way and refuses one that works.
func TestStopIfIdleRefusesAWorkingAgent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	refused := func(why string) {
		t.Helper()
		out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle")
		if code != exitBusy || !strings.Contains(out, `"code":"agent_busy"`) || !strings.Contains(out, why) {
			t.Fatalf("stop --if-idle: %d %s", code, out)
		}
		if st := r.agentState("w", "t"); st != "running" {
			t.Fatalf("refused, and %s", st)
		}
	}

	a.user("HANG")
	a.mustWait("the running tool", toolUse)
	refused("a turn is in progress")
	a.send(stopMsg("stop-1"))
	a.mustWait("the turn's end", func(e env) bool { return e.typ() == "result" })

	a.user("ASK")
	ask := a.mustWait("the ask", func(e env) bool { return e.typ() == "control_request" })
	refused("a permission ask is pending")
	rid := ask.Ev["request_id"].(string)
	a.send(allowMsg(rid))
	a.mustWait("the answer", answered(rid))
	a.mustWait("the answered turn's end", resultText("allowed"))

	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != 0 || !strings.Contains(out, `"was_alive":true`) {
		t.Fatalf("stop --if-idle on an idle agent: %d %s", code, out)
	}
	waitFor(t, "stopped", 30*time.Second, func() bool { return r.agentState("w", "t") == "exited" })
}

// A sleeping agent has nothing to cut off.
func TestStopIfIdleStopsASleepingAgent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("sleep: %d %s", code, out)
	}
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "stopped", 30*time.Second, func() bool { return r.agentState("w", "t") == "exited" })
}

// A relay older than the question is stopped as before.
func TestStopIfIdleStopsAnOldRelay(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	r.start("w", "t")
	a := r.attach("A")
	a.user("HANG")
	a.mustWait("the running tool", toolUse)
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "stopped", 30*time.Second, func() bool { return r.agentState("w", "t") == "exited" })
}
