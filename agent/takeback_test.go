package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func cancelMsg(rid, uuid string) map[string]any {
	return map[string]any{"type": "control_request", "request_id": rid,
		"request": map[string]any{"subtype": "cancel_async_message", "message_uuid": uuid}}
}

func answerTo(rid string) func(env) bool {
	return func(e env) bool {
		res, _ := e.Ev["response"].(map[string]any)
		return e.typ() == "control_response" && res["request_id"] == rid
	}
}

func cancelled(e env) any {
	res, _ := e.Ev["response"].(map[string]any)
	body, _ := res["response"].(map[string]any)
	return body["cancelled"]
}

// #1294: a queued message is taken back through claude, whose answer every
// device hears, and a device attaching later reads that it was.
func TestTakeBackDropsAQueuedMessage(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t")
	a, b := r.attach("A"), r.attach("B")
	if a.mustWait("attached", isType("relay:attached")).Ev["take_back"] != true {
		t.Error("the relay does not say it takes a message back")
	}
	a.user("HANG")
	a.mustWait("the running tool", hung)
	a.userNamed("first", "u-1")
	a.userNamed("second", "u-2")
	state := func(uuid, state string) func(env) bool {
		return func(e env) bool { return e.Ev["command_uuid"] == uuid && e.Ev["state"] == state }
	}
	a.mustWait("both queued", state("u-2", "queued"))
	a.send(cancelMsg("take-1", "u-2"))
	for _, d := range []*attached{a, b} {
		d.mustWait("cancelled", state("u-2", "cancelled"))
		if ev := d.mustWait("the answer", answerTo("take-1")); cancelled(ev) != true {
			t.Errorf("answer %v", ev.Ev)
		}
	}
	a.send(cancelMsg("take-2", "u-2"))
	if ev := a.mustWait("a second answer", answerTo("take-2")); cancelled(ev) != false {
		t.Errorf("taken back twice: %v", ev.Ev)
	}
	a.send(stopMsg("stop-1"))
	a.mustWait("the first runs", resultText("echo: first"))
	for _, e := range a.snapshot() {
		if resultText("echo: second")(e) {
			t.Error("the message taken back still ran")
		}
	}
	// Claude takes it up as the ask arrives: it says no, and it runs.
	a.user("HANG again")
	a.mustWait("the second running tool", func(e env) bool {
		b, _ := json.Marshal(e.Ev["message"])
		return toolUse(e) && strings.Contains(string(b), "sleep 600 again")
	})
	a.userNamed("TAKEN third", "u-3")
	a.mustWait("queued", state("u-3", "queued"))
	a.send(cancelMsg("take-race", "u-3"))
	if ev := a.mustWait("the race's answer", answerTo("take-race")); cancelled(ev) != false {
		t.Errorf("taken back and run: %v", ev.Ev)
	}
	a.mustWait("it runs", resultText("echo: TAKEN third"))

	// The relay started again reads it from its log.
	r.run(nil, "stop", "--ws", "w", "--tab", "t")
	r.start("w", "t", "--resume", sid)
	later := r.attach("C")
	later.mustWait("the replay says so", state("u-2", "cancelled"))
	later.mustWait("and Claude's answer", func(e env) bool {
		return answerTo("take-1")(e) && cancelled(e) == true
	})

	for _, bad := range []map[string]any{cancelMsg("take-3", ""), cancelMsg("", "u-1")} {
		later.send(bad)
		later.mustWait("refused", func(e env) bool {
			return e.typ() == "relay:rejected" && e.Ev["request_id"] == bad["request_id"]
		})
	}
}
