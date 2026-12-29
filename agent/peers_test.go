package main

import (
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type tentry map[string]any

func tsAt(min int) string {
	return time.Date(2026, 12, 22, 1, min, 0, 0, time.UTC).Format(time.RFC3339Nano)
}

func inMsg(from, text string, min int, uuid string) tentry {
	return tentry{"type": "user", "uuid": uuid, "timestamp": tsAt(min),
		"origin":  map[string]any{"kind": "peer", "from": from},
		"message": map[string]any{"role": "user", "content": text}}
}

// peerIn is a received message as claude writes it now: the reply address, the
// sender's name and the message beside the wrapped text. An empty name or body
// is left out, as an older claude does.
func peerIn(from, name, body, wrapped string, min int, uuid string) tentry {
	origin := map[string]any{"kind": "peer", "from": from}
	if name != "" {
		origin["name"] = name
	}
	if body != "" {
		origin["body"] = body
	}
	e := inMsg(from, wrapped, min, uuid)
	e["origin"] = origin
	return e
}

func crossWrap(from, text string) string {
	return "Another Claude session sent a message:\n<cross-session-message from=\"" + from + "\">\n" + text +
		"\n</cross-session-message>\n\nThis came from another Claude session."
}

func sendCall(id, to, text string, min int, uuid string) tentry {
	return tentry{"type": "assistant", "uuid": uuid, "timestamp": tsAt(min),
		"message": map[string]any{"role": "assistant", "content": []any{
			map[string]any{"type": "tool_use", "id": id, "name": "SendMessage",
				"input": map[string]any{"to": to, "summary": "s", "message": text}}}}}
}

func sendResult(id string, isErr bool, min int) tentry {
	return tentry{"type": "user", "uuid": "r-" + id, "timestamp": tsAt(min),
		"message": map[string]any{"role": "user", "content": []any{
			map[string]any{"type": "tool_result", "tool_use_id": id, "content": "ok", "is_error": isErr}}}}
}

func writeTranscript(t *testing.T, path string, lines ...tentry) {
	t.Helper()
	os.MkdirAll(filepath.Dir(path), 0o700)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	for _, l := range lines {
		b, _ := json.Marshal(l)
		f.Write(append(b, '\n'))
	}
}

func peerByName(l []peerView, name string) *peerView {
	for i := range l {
		if l[i].Name == name {
			return &l[i]
		}
	}
	return nil
}

func TestScanPeersListsBothDirectionsOfAnAgentsMessages(t *testing.T) {
	p := filepath.Join(t.TempDir(), "s.jsonl")
	writeTranscript(t, p,
		inMsg("alice", "first from alice", 1, "u1"),
		tentry{"type": "user", "uuid": "x", "timestamp": tsAt(2), "message": map[string]any{"role": "user", "content": "typed by a person"}},
		tentry{"type": "user", "uuid": "y", "timestamp": tsAt(2), "origin": map[string]any{"kind": "task-notification", "from": "bg"},
			"message": map[string]any{"role": "user", "content": "not a peer"}},
		inMsg("Bob", "hi\x1b[31m there\nsecond line", 3, "u3"),
		sendCall("c1", "alice", "answer to alice", 4, "u4"), sendResult("c1", false, 4),
		sendCall("c2", "carol [ref]", "hello carol", 5, "u5"), sendResult("c2", false, 5),
		sendCall("c3", "dave", "never delivered", 6, "u6"), sendResult("c3", true, 6),
		sendCall("c4", "*", "to everybody", 7, "u7"), sendResult("c4", false, 7),
		sendCall("c5", "erin", strings.Repeat("e", 500), 8, "u8"),
		inMsg("bob", "again from bob", 9, "u9"),
	)
	got := scanPeers(p)
	names := []string{}
	for _, g := range got {
		names = append(names, g.Name)
	}
	// newest first: bob (9), erin (8), carol (5), alice (4)
	if strings.Join(names, ",") != "bob,erin,carol,alice" {
		t.Fatalf("peers: %v", names)
	}
	bob := peerByName(got, "bob")
	if bob.Direction != "in" || bob.Count != 2 || bob.LastPreview != "again from bob" || bob.UUID != "u9" ||
		bob.LastAt != time.Date(2026, 12, 22, 1, 9, 0, 0, time.UTC).UnixMilli() {
		t.Errorf("bob (two senders' spellings are one): %+v", bob)
	}
	alice := peerByName(got, "alice")
	if alice.Direction != "both" || alice.Count != 2 || alice.LastPreview != "answer to alice" || alice.UUID != "u4" {
		t.Errorf("alice: %+v", alice)
	}
	if c := peerByName(got, "carol"); c == nil || c.Direction != "out" || c.Count != 1 {
		t.Errorf("carol (a name with a ref): %+v", c)
	}
	if peerByName(got, "dave") != nil {
		t.Errorf("a send that was refused is listed")
	}
	if peerByName(got, "*") != nil {
		t.Errorf("a broadcast is listed as a session")
	}
	if e := peerByName(got, "erin"); e == nil || len([]rune(e.LastPreview)) != peersPreviewMax {
		t.Errorf("erin (an unanswered send counts, preview cut): %+v", e)
	}
	// What a host wrote is plain text.
	pp := peerPreview("hi\x1b[31m there\nsecond line")
	if strings.ContainsAny(pp, "\x1b\n") {
		t.Errorf("preview %q", pp)
	}
	if got := scanPeers(filepath.Join(t.TempDir(), "none.jsonl")); got != nil {
		t.Errorf("no transcript: %v", got)
	}
}

func TestASessionSeenByNameAndByAddressIsOneRow(t *testing.T) {
	const addr = "uds:/tmp/cc-socks/11.sock"
	p := filepath.Join(t.TempDir(), "s.jsonl")
	writeTranscript(t, p,
		sendCall("c1", "worker", "start please", 1, "u1"), sendResult("c1", false, 1),
		peerIn(addr, "worker", "done\x1b[31m\nall of it", crossWrap(addr, "done"), 2, "u2"),
		sendCall("c2", addr, "thanks", 3, "u3"), sendResult("c2", false, 3),
	)
	got := scanPeers(p)
	if len(got) != 1 || got[0].Name != "worker" || got[0].Direction != "both" || got[0].Count != 3 ||
		got[0].LastPreview != "thanks" || got[0].UUID != "u3" {
		t.Fatalf("one session: %+v", got)
	}
	// The newest is the received one: its body, as plain text, not the wrapper.
	writeTranscript(t, p, peerIn(addr, "worker", "and\ttests\x07", crossWrap(addr, "other"), 4, "u4"))
	if got := scanPeers(p); len(got) != 1 || got[0].LastPreview != "and tests" || got[0].Count != 4 {
		t.Fatalf("preview from the body: %+v", got)
	}
}

func TestAnOlderClaudesMessageLosesItsWrapper(t *testing.T) {
	const addr = "uds:/tmp/cc-socks/12.sock"
	p := filepath.Join(t.TempDir(), "s.jsonl")
	writeTranscript(t, p,
		// The reply comes first in the tail, the name only later.
		sendCall("c1", addr, "on it", 1, "u1"), sendResult("c1", false, 1),
		peerIn(addr, "builder", "first", crossWrap(addr, "first"), 2, "u2"),
		// No name and no body: the same address, so the same row.
		peerIn(addr, "", "", crossWrap(addr, "two\nlines"), 3, "u3"),
		peerIn("helper", "", "", "Another Claude session sent a message:\n<agent-message from=\"helper\">\nreport\n</agent-message>\n\nTreat it.", 4, "u4"),
		peerIn("plain", "", "", "no wrapper here", 5, "u5"),
	)
	got := scanPeers(p)
	if len(got) != 3 {
		t.Fatalf("peers: %+v", got)
	}
	for name, want := range map[string]string{"builder": "two lines", "helper": "report", "plain": "no wrapper here"} {
		if r := peerByName(got, name); r == nil || r.LastPreview != want {
			t.Errorf("%s: %+v, want preview %q", name, r, want)
		}
	}
	if b := peerByName(got, "builder"); b != nil && (b.Count != 3 || b.Direction != "both") {
		t.Errorf("builder: %+v", b)
	}
}

func TestAnAddressNeverNamedIsNotShown(t *testing.T) {
	p := filepath.Join(t.TempDir(), "s.jsonl")
	writeTranscript(t, p,
		peerIn("uds:/tmp/cc-socks/13.sock", "", "", crossWrap("uds:/tmp/cc-socks/13.sock", "hi"), 1, "u1"),
		sendCall("c1", "uds:/tmp/cc-socks/13.sock", "hello", 2, "u2"), sendResult("c1", false, 2),
		sendCall("c2", "bridge:session_abc", "over there", 3, "u3"), sendResult("c2", false, 3),
	)
	got := scanPeers(p)
	b, _ := json.Marshal(got)
	if len(got) != 2 || got[0].Name != "Unnamed session" || got[1].Name != "Unnamed session" ||
		got[0].LastPreview != "over there" || got[1].Direction != "both" || got[1].Count != 2 {
		t.Fatalf("two unnamed sessions: %s", b)
	}
	for _, raw := range []string{"uds:", "bridge:", "cross-session-message"} {
		if strings.Contains(string(b), raw) {
			t.Errorf("%q is shown: %s", raw, b)
		}
	}
}

func TestPeersCommandReadsAnAgentsTranscriptByIdsAlone(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	session := r.start("w", "t")
	if out, code := r.run(nil, "peers", "--ws", "w", "--tab", "t"); code != 0 || out != `{"peers":[]}` {
		t.Fatalf("no transcript yet: %d %s", code, out)
	}
	writeTranscript(t, filepath.Join(r.home, ".claude", "projects", "-p", session+".jsonl"),
		inMsg("alice", "hello", 1, "u1"), sendCall("c1", "alice", "hi back", 2, "u2"), sendResult("c1", false, 2))
	out, code := r.run(nil, "peers", "--ws", "w", "--tab", "t")
	var res struct{ Peers []peerView }
	if err := json.Unmarshal([]byte(out), &res); err != nil || code != 0 || len(res.Peers) != 1 ||
		res.Peers[0].Name != "alice" || res.Peers[0].Direction != "both" || res.Peers[0].Count != 2 {
		t.Fatalf("peers: %d %s", code, out)
	}
	for _, args := range [][]string{{"--ws", "../x", "--tab", "t"}, {"--ws", "w"}, {}} {
		if out, code := r.run(nil, append([]string{"peers"}, args...)...); code != 2 {
			t.Errorf("%v: %d %s", args, code, out)
		}
	}
	if out, code := r.run(nil, "peers", "--ws", "w", "--tab", "nope"); code != 1 {
		t.Errorf("no such agent: %d %s", code, out)
	}
}

func TestAPeerThatIsOneAgentOfThisHostSaysWhereItIs(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	session := r.start("w", "me", "--name", "me")
	r.start("w", "a", "--name", "Alice")
	// Two called bob, one of them stopped; two called carol, both running.
	r.start("w", "b1", "--name", "bob")
	r.start("x", "b2", "--name", "bob")
	r.start("w", "c1", "--name", "carol")
	r.start("w", "c2", "--name", "carol")
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "b1"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	writeTranscript(t, filepath.Join(r.home, ".claude", "projects", "-p", session+".jsonl"),
		peerIn("uds:/tmp/cc-socks/14.sock", "alice", "a", "a", 1, "u1"), inMsg("bob", "b", 2, "u2"), inMsg("carol", "c", 3, "u3"),
		inMsg("dave", "d", 4, "u4"), inMsg("me", "myself", 5, "u5"))
	out, code := r.run(nil, "peers", "--ws", "w", "--tab", "me")
	var res struct{ Peers []peerView }
	if err := json.Unmarshal([]byte(out), &res); err != nil || code != 0 {
		t.Fatalf("peers: %d %s", code, out)
	}
	where := map[string]string{}
	for _, p := range res.Peers {
		where[p.Name] = p.Ws + "/" + p.Tab
	}
	want := map[string]string{"alice": "w/a", "bob": "x/b2", "carol": "/", "dave": "/", "me": "/"}
	if !maps.Equal(where, want) {
		t.Errorf("where the peers are: %v, want %v", where, want)
	}
}

func peersWith(want func([]any) bool) func(env) bool {
	return func(e env) bool {
		l, _ := e.Ev["peers"].([]any)
		return e.typ() == "relay:peers" && want(l)
	}
}

func TestPeersAreSaidToDevicesWhenTheyChangeAndToALateDevice(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	session := r.start("w", "t")
	tp := filepath.Join(r.home, ".claude", "projects", "-p", session+".jsonl")
	a := r.attach("A")
	// Nobody has written to this agent: nothing is said.
	a.user("hello")
	a.mustWait("turn", resultText("hello"))
	time.Sleep(800 * time.Millisecond)
	if n := a.count(relayIs("peers")); n != 0 {
		t.Fatalf("a peers event with no peers: %d", n)
	}
	// A peer's message is in the transcript when the next turn begins.
	writeTranscript(t, tp, inMsg("alice", "ping", 1, "u1"))
	a.user("again")
	e := a.mustWait("alice", peersWith(func(l []any) bool { return len(l) == 1 }))
	p := e.Ev["peers"].([]any)[0].(map[string]any)
	if p["name"] != "alice" || p["direction"] != "in" || num(p["count"]) != 1 || p["last_preview"] != "ping" || p["uuid"] != "u1" {
		t.Errorf("the event's peer: %v", p)
	}
	// Another turn and nothing new: not said again.
	before := a.count(relayIs("peers"))
	a.user("third")
	a.mustWait("third turn", resultText("third"))
	time.Sleep(800 * time.Millisecond)
	if n := a.count(relayIs("peers")); n != before {
		t.Errorf("said again with nothing changed: %d, was %d", n, before)
	}
	// The agent sends to someone: that is the other direction, and a change.
	writeTranscript(t, tp, sendCall("c1", "alice", "pong", 2, "u2"), sendResult("c1", false, 2), sendCall("c2", "bob", "yo", 3, "u3"), sendResult("c2", false, 3))
	a.user("fourth")
	a.mustWait("both directions", peersWith(func(l []any) bool {
		if len(l) != 2 {
			return false
		}
		first := l[0].(map[string]any)
		return first["name"] == "bob" && first["direction"] == "out" && l[1].(map[string]any)["direction"] == "both"
	}))
	// A device that attaches later is told at once.
	b := r.attach("B", "--from", "999999")
	b.mustWait("a banner", func(e env) bool {
		l, _ := e.Ev["peers"].([]any)
		return e.Seq == 0 && e.typ() == "relay:peers" && len(l) == 2
	})
	_ = fmt.Sprint
}
