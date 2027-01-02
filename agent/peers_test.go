package main

import (
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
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

// unsent is the answer of a send that reached nobody, as Claude Code writes it:
// success false, and no is_error.
func unsent(id string, min int) tentry {
	e := sendResult(id, false, min)
	delete(e["message"].(map[string]any)["content"].([]any)[0].(map[string]any), "is_error")
	e["toolUseResult"] = map[string]any{"success": false, "message": "No agent is reachable."}
	return e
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

func TestASendThatFailedDoesNotCount(t *testing.T) {
	p := filepath.Join(t.TempDir(), "s.jsonl")
	flagged := unsent("c4", 4)
	flagged["message"].(map[string]any)["content"].([]any)[0].(map[string]any)["is_error"] = true
	writeTranscript(t, p,
		sendCall("c1", "nobody", "lost", 1, "u1"), unsent("c1", 1),
		sendCall("c2", "worker", "arrived", 2, "u2"), sendResult("c2", false, 2),
		sendCall("c3", "worker", "lost too", 3, "u3"), unsent("c3", 3),
		sendCall("c4", "ghost", "lost and flagged", 4, "u4"), flagged,
	)
	got := scanPeers(p)
	if len(got) != 1 || got[0].Name != "worker" || got[0].Count != 1 ||
		got[0].LastPreview != "arrived" || got[0].UUID != "u2" {
		t.Errorf("only the good send counts: %+v", got)
	}
	if with, _ := readPeerMessages(p, "", "worker"); len(with) != 1 || with[0].Text != "arrived" {
		t.Errorf("its messages: %#v", with)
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

func said1(uuid, kind, text string, min int) tentry {
	var content any = text
	if kind == "assistant" {
		content = []any{map[string]any{"type": "text", "text": text}}
	}
	return tentry{"type": kind, "uuid": uuid, "timestamp": tsAt(min),
		"message": map[string]any{"role": kind, "content": content}}
}

// A message that arrived while a turn ran, as claude keeps it.
func queuedIn(from, name, body string, min int, uuid string) tentry {
	return tentry{"type": "attachment", "uuid": uuid, "timestamp": tsAt(min),
		"attachment": map[string]any{"type": "queued_command", "commandMode": "prompt",
			"prompt": crossWrap(from, body),
			"origin": map[string]any{"kind": "peer", "from": from, "name": name, "body": body}}}
}

func TestPeerMessagesAreOneSessionsWholeOldestFirst(t *testing.T) {
	const addr = "uds:/tmp/cc-socks/21.sock"
	long := "first line\n\tindented " + strings.Repeat("x", 600) + "\x1b[31m\r\nlast line"
	meta := peerIn(addr, "worker", long, crossWrap(addr, long), 3, "in1")
	meta["isMeta"] = true
	p := filepath.Join(t.TempDir(), "s.jsonl")
	writeTranscript(t, p,
		said1("typed", "user", "go", 1),
		sendCall("c1", "worker", "start please", 2, "out1"), sendResult("c1", false, 2),
		meta,
		// Nothing drawn: a tool's result, a thought.
		sendResult("other", false, 3),
		tentry{"type": "assistant", "uuid": "think", "timestamp": tsAt(3), "message": map[string]any{
			"role": "assistant", "content": []any{map[string]any{"type": "thinking", "thinking": "text"}}}},
		said1("answer", "assistant", "Noted.", 4),
		sendCall("c2", "somebody else", "not this one", 5, "out2"), sendResult("c2", false, 5),
		sendCall("c3", "worker", "refused", 6, "out3"), sendResult("c3", true, 6),
		queuedIn(addr, "worker", "mid turn", 7, "in2"),
	)
	got, more := readPeerMessages(p, "in2", "worker")
	want := []peerMessage{
		{Direction: "out", Text: "start please", Show: "out1"},
		{Direction: "in", Text: strings.ReplaceAll(strings.ReplaceAll(long, "\x1b", ""), "\r\n", "\n"), Show: "answer"},
		// Nothing drawn after it yet: the last thing drawn before it.
		{Direction: "in", Text: "mid turn", Show: "out3"},
	}
	for i := range got {
		if got[i].At == 0 {
			t.Errorf("no time: %+v", got[i])
		}
		got[i].At = 0
	}
	if more || !slices.Equal(got, want) {
		t.Fatalf("messages (more %v): %#v", more, got)
	}
	// The one that arrived mid-turn counts in the list too.
	if w := peerByName(scanPeers(p), "worker"); w == nil || w.Count != 3 || w.UUID != "in2" || w.LastPreview != "mid turn" {
		t.Errorf("the list: %+v", w)
	}
	// Found by the line alone, or by the name where the line is not there.
	for _, a := range [][2]string{{"out1", ""}, {"gone", "Worker"}, {"", "worker"}} {
		if got, _ := readPeerMessages(p, a[0], a[1]); len(got) != 3 {
			t.Errorf("of %q name %q: %#v", a[0], a[1], got)
		}
	}
	for _, a := range [][2]string{{"gone", "nobody"}, {"", peersUnnamed}} {
		if got, _ := readPeerMessages(p, a[0], a[1]); len(got) != 0 {
			t.Errorf("of %q name %q: %#v", a[0], a[1], got)
		}
	}
}

func TestPeerMessagesOfAnUnnamedSessionGoByTheLine(t *testing.T) {
	p := filepath.Join(t.TempDir(), "s.jsonl")
	writeTranscript(t, p,
		peerIn("uds:/tmp/cc-socks/22.sock", "", "", crossWrap("uds:/tmp/cc-socks/22.sock", "one"), 1, "u1"),
		peerIn("uds:/tmp/cc-socks/23.sock", "", "", crossWrap("uds:/tmp/cc-socks/23.sock", "two"), 2, "u2"),
	)
	got, _ := readPeerMessages(p, "u1", peersUnnamed)
	b, _ := json.Marshal(got)
	if len(got) != 1 || got[0].Text != "one" || strings.Contains(string(b), "uds:") {
		t.Fatalf("one of two unnamed: %s", b)
	}
}

func TestPeerMessagesKeepTheNewestWhenThereAreTooMany(t *testing.T) {
	p := filepath.Join(t.TempDir(), "s.jsonl")
	var lines []tentry
	for i := range peerMessagesCap + 2 {
		lines = append(lines, inMsg("alice", fmt.Sprint(i), i, fmt.Sprint("u", i)))
	}
	writeTranscript(t, p, lines...)
	got, more := readPeerMessages(p, "", "alice")
	if !more || len(got) != peerMessagesCap || got[0].Text != "2" {
		t.Fatalf("by number: more %v, %d, first %q", more, len(got), got[0].Text)
	}
	// By size: the newest is whole however long, the rest only while they fit.
	big := filepath.Join(t.TempDir(), "b.jsonl")
	writeTranscript(t, big,
		inMsg("alice", "small", 1, "u1"),
		inMsg("alice", strings.Repeat("y", peerTextCap+1), 2, "u2"),
	)
	got, more = readPeerMessages(big, "", "alice")
	if !more || len(got) != 1 || len(got[0].Text) != peerTextCap+1 {
		t.Fatalf("by size: more %v, %d", more, len(got))
	}
}

func TestPeerMessagesAreACommandOfTheirOwnNotPartOfTheList(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	session := r.start("w", "t")
	long := strings.Repeat("z", 1000)
	writeTranscript(t, filepath.Join(r.home, ".claude", "projects", "-p", session+".jsonl"),
		inMsg("alice", long, 1, "u1"))
	if out, code := r.run(nil, "peers", "--ws", "w", "--tab", "t"); code != 0 || strings.Contains(out, long) {
		t.Fatalf("the list carries the whole message: %d %s", code, out)
	}
	out, code := r.run(nil, "peermessages", "--ws", "w", "--tab", "t", "--of", "u1", "--name", "alice")
	var res struct {
		Messages []peerMessage
		More     bool
	}
	if err := json.Unmarshal([]byte(out), &res); err != nil || code != 0 || res.More ||
		len(res.Messages) != 1 || res.Messages[0].Text != long || res.Messages[0].Direction != "in" {
		t.Fatalf("peermessages: %d %s", code, out)
	}
	for _, args := range [][]string{{"--ws", "../x", "--tab", "t", "--of", "u1"}, {"--ws", "w", "--tab", "t"}} {
		if out, code := r.run(nil, append([]string{"peermessages"}, args...)...); code != 2 {
			t.Errorf("%v: %d %s", args, code, out)
		}
	}
	if out, code := r.run(nil, "peermessages", "--ws", "w", "--tab", "nope", "--of", "u1"); code != 1 {
		t.Errorf("no such agent: %d %s", code, out)
	}
}

func TestPeersMergesWrenBusAndLegacyClaudePeers(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	session := r.start("w", "orch", "--name", "orch")
	r.start("w", "cw", "--name", "alice")

	// Legacy Claude transcript has one inbound message from alice and one outbound to dave.
	writeTranscript(t, filepath.Join(r.home, ".claude", "projects", "-p", session+".jsonl"),
		peerIn("uds:/tmp/cc-socks/99.sock", "alice", "from claude", "from claude", 1, "u1"),
		sendCall("c1", "dave", "to dave", 2, "u2"), sendResult("c1", false, 2),
	)

	// wren-bus ledger has an outbound message to alice (w/cw, agy->claude) and an inbound from agy peer bob (w/ag).
	t1 := time.Date(2026, 12, 22, 1, 5, 0, 0, time.UTC).UnixMilli()
	t2 := time.Date(2026, 12, 22, 1, 6, 0, 0, time.UTC).UnixMilli()
	orchDir := r.agentDir("w", "orch")
	writeBus := func(seq int64, rec busMessage) {
		t.Helper()
		raw, _ := json.Marshal(rec)
		be := normalizeBackend(rec.FromBackend)
		if rec.Direction == "in" {
			be = normalizeBackend(rec.ToBackend)
		}
		if err := appendLedgerEntry(orchDir, LedgerEntry{
			Seq:           seq,
			Backend:       be,
			Timestamp:     time.UnixMilli(rec.At).UTC().Format(time.RFC3339Nano),
			UUID:          rec.MsgID,
			Type:          busLedgerType,
			Subtype:       busLedgerSub,
			FromBackend:   normalizeBackend(rec.FromBackend),
			ToBackend:     normalizeBackend(rec.ToBackend),
			Reason:        rec.Direction,
			ToolUseResult: raw,
		}); err != nil {
			t.Fatal(err)
		}
		if err := updateBusPeersFileLocked(orchDir, rec); err != nil {
			t.Fatal(err)
		}
	}
	writeBus(1, busMessage{
		MsgID:       "bm-1",
		Direction:   "out",
		At:          t1,
		FromWs:      "w",
		FromTab:     "orch",
		FromName:    "orch",
		FromBackend: BackendAgy,
		FromMode:    "default",
		ToWs:        "w",
		ToTab:       "cw",
		ToName:      "alice",
		ToBackend:   BackendClaude,
		ToMode:      "default",
		Text:        "via wren-bus",
	})
	writeBus(2, busMessage{
		MsgID:       "bm-2",
		Direction:   "in",
		At:          t2,
		FromWs:      "w",
		FromTab:     "ag",
		FromName:    "bob",
		FromBackend: BackendAgy,
		FromMode:    "default",
		ToWs:        "w",
		ToTab:       "orch",
		ToName:      "orch",
		ToBackend:   BackendAgy,
		ToMode:      "default",
		Tainted:     true,
		Text:        "agy peer report",
	})

	out, code := r.run(nil, "peers", "--ws", "w", "--tab", "orch")
	var res struct{ Peers []peerView }
	if err := json.Unmarshal([]byte(out), &res); err != nil || code != 0 {
		t.Fatalf("peers: %d %s (err=%v)", code, out, err)
	}
	if len(res.Peers) != 3 {
		t.Fatalf("expected 3 merged peers (bob, alice, dave), got %+v", res.Peers)
	}
	// Newest first: bob (t2), alice (t1), dave (min 2).
	if res.Peers[0].Name != "bob" || res.Peers[0].Source != "bus" || res.Peers[0].Backend != BackendAgy || !res.Peers[0].Tainted {
		t.Errorf("bob row: %+v", res.Peers[0])
	}
	if res.Peers[1].Name != "alice" || res.Peers[1].Direction != "both" || res.Peers[1].Count != 2 || res.Peers[1].Source != "both" || res.Peers[1].LastPreview != "via wren-bus" {
		t.Errorf("alice merged row: %+v", res.Peers[1])
	}
	if res.Peers[2].Name != "dave" || res.Peers[2].Source != "" {
		t.Errorf("dave legacy row: %+v", res.Peers[2])
	}

	// peermessages merges Claude + wren-bus messages for alice oldest-first.
	mout, mcode := r.run(nil, "peermessages", "--ws", "w", "--tab", "orch", "--name", "alice")
	var mres struct {
		Messages []peerMessage
		More     bool
	}
	if err := json.Unmarshal([]byte(mout), &mres); err != nil || mcode != 0 {
		t.Fatalf("peermessages: %d %s (err=%v)", mcode, mout, err)
	}
	if len(mres.Messages) != 2 || mres.Messages[0].Text != "from claude" || mres.Messages[1].Text != "via wren-bus" {
		t.Fatalf("expected merged oldest-first messages for alice, got %+v", mres.Messages)
	}

	// peermessages works for pure agy <-> agy peer (bob) with --of msg_id or --name.
	bout, bcode := r.run(nil, "peermessages", "--ws", "w", "--tab", "orch", "--of", "bm-2")
	var bres struct {
		Messages []peerMessage
	}
	if err := json.Unmarshal([]byte(bout), &bres); err != nil || bcode != 0 || len(bres.Messages) != 1 || bres.Messages[0].Text != "agy peer report" {
		t.Fatalf("bob peermessages by --of: %d %s", bcode, bout)
	}
}
