package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Bringing a session into Wren (#1147): what `import adopt` does around the
// stop.

// setState rewrites the fake claude's row of session.
func (r *rig) setState(session, state, status string) {
	b, _ := os.ReadFile(r.agentsFile())
	var rows []map[string]any
	json.Unmarshal(b, &rows)
	for _, row := range rows {
		if row["sessionId"] == session {
			row["state"], row["status"] = state, status
		}
	}
	b, _ = json.Marshal(rows)
	os.WriteFile(r.agentsFile(), b, 0o600)
}

func TestImportAdoptRefusesATurnBegunSinceTheQuestion(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	// The app asked while it was idle, so it passes --stop alone.
	r.setState(sIdle, "working", "busy")
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 4 || !strings.Contains(out, `"busy":true`) {
		t.Fatalf("adopt of a session that began a turn: %d %s", code, out)
	}
	if r.stops() != "" || r.alive("w", "t") {
		t.Errorf("stopped %q, started %v", r.stops(), r.alive("w", "t"))
	}
}

func TestImportAdoptFailedStartAfterTheStopCanBeRepeated(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	// The agent's folder cannot be made: the start fails once the session has
	// been stopped.
	os.MkdirAll(filepath.Join(r.agentsRoot(), "w"), 0o700)
	os.WriteFile(filepath.Join(r.agentsRoot(), "w", "t"), nil, 0o600)
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code == 0 || r.stops() != "i3" {
		t.Fatalf("failed start: %d %s stops=%q", code, out, r.stops())
	}
	out, _ = r.run(nil, "import", "status", "--session", sIdle)
	if !strings.Contains(out, `"live":false`) || !strings.Contains(out, `"found":true`) {
		t.Errorf("after the failed start: %s", out)
	}
	// Going on needs no --stop.
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "again")
	if code != 0 || !r.alive("w", "again") {
		t.Fatalf("adopt again: %d %s", code, out)
	}
}

func TestImportAdoptStopsNothingForAGoneFolder(t *testing.T) {
	r := newRig(t)
	_, dirB := r.setupImport()
	if err := os.RemoveAll(dirB); err != nil {
		t.Fatal(err)
	}
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 2 || r.stops() != "" || !strings.Contains(out, "nothing was stopped") {
		t.Errorf("adopt into a gone folder: %d %s stops=%q", code, out, r.stops())
	}
}

func TestImportAdoptNeverRunsASecondCopy(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "a")
	if code != 0 {
		t.Fatalf("adopt: %d %s", code, out)
	}
	out, code = r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "b")
	if code != 2 || !strings.Contains(out, "w/a") || r.alive("w", "b") {
		t.Errorf("a second agent on one session: %d %s", code, out)
	}
	// The same agent again is the same copy.
	if out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "a"); code != 0 {
		t.Errorf("the same agent again: %d %s", code, out)
	}
	if out, _ := r.run(nil, "import", "list"); !strings.Contains(out, `"home":`) {
		t.Errorf("no home in the list: %s", out)
	}
}

// addRow puts one more row in the fake claude's list.
func (r *rig) addRow(row map[string]any) {
	b, _ := os.ReadFile(r.agentsFile())
	var rows []map[string]any
	json.Unmarshal(b, &rows)
	b, _ = json.Marshal(append(rows, row))
	os.WriteFile(r.agentsFile(), b, 0o600)
}

func TestImportAdoptTakesAWaitingSessionForLive(t *testing.T) {
	r := newRig(t)
	_, dirB := r.setupImport()
	// A terminal session at a permission: a status, no id and no state.
	const sAsking = "77777777-7777-4777-8777-777777777777"
	r.addRow(map[string]any{"sessionId": sAsking, "cwd": dirB, "kind": "interactive",
		"startedAt": 7000, "name": "asking", "status": "waiting"})
	out, code := r.run(nil, "import", "adopt", "--session", sAsking, "--ws", "w", "--tab", "t", "--stop", "--force")
	if code != 4 || r.alive("w", "t") || r.stops() != "" {
		t.Errorf("a second copy of a waiting terminal session: %d %s stops=%q", code, out, r.stops())
	}
	if out, _ := r.run(nil, "import", "status", "--session", sAsking); !strings.Contains(out, `"live":true`) {
		t.Errorf("status of a waiting one: %s", out)
	}
	// A background one that waits: stopping it loses the question.
	r.setState(sIdle, "", "waiting")
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t")
	if code != 4 || !strings.Contains(out, `"pending_ask_lost":true`) {
		t.Errorf("adopt of a waiting one without --stop: %d %s", code, out)
	}
}

func TestImportAdoptStopsNothingForAnAgentThatRunsAnotherSession(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 0 || !strings.Contains(out, `"was_running":false`) {
		t.Fatalf("adopt: %d %s", code, out)
	}
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 2 || r.stops() != "" || !strings.Contains(out, "already runs another session") {
		t.Errorf("adopt into an agent of another session: %d %s stops=%q", code, out, r.stops())
	}
	// Another device taking the same one over joins it, and hears that it did
	// not make it: the agent's own claude, listed live, stops nothing.
	r.setState(sDone, "", "busy")
	out, code = r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t", "--stop", "--force")
	if code != 0 || r.stops() != "" || !strings.Contains(out, `"was_running":true`) ||
		!strings.Contains(out, sDone) {
		t.Errorf("the same session again: %d %s stops=%q", code, out, r.stops())
	}
}

func TestImportListGivesRealPaths(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	link := filepath.Join(r.home, "linkA")
	if err := os.Symlink(dirA, link); err != nil {
		t.Skip("no symlinks here: ", err)
	}
	out, code := r.run(nil, "import", "list", "--folder", link, "--folder", "~/projA", "--folder", "/no/such/folder")
	var l struct{ Real map[string]string }
	if err := json.Unmarshal([]byte(out), &l); code != 0 || err != nil {
		t.Fatalf("import list: %d %s", code, out)
	}
	want, _ := filepath.EvalSymlinks(dirA)
	for _, p := range []string{link, "~/projA", dirA} {
		if l.Real[p] != want {
			t.Errorf("real of %s: %q, want %q (%s)", p, l.Real[p], want, out)
		}
	}
	if _, ok := l.Real["/no/such/folder"]; ok {
		t.Errorf("a folder that is not there: %s", out)
	}
}

// sent is a SendMessage and its answer as Claude Code 2.1.358 writes them: an
// id for one that went to a session, none for one to a sub-agent.
func sent(call, to, msgID string) []string {
	result := map[string]any{"success": true}
	if msgID != "" {
		result["msg_id"] = msgID
	}
	a, _ := json.Marshal(sendCall(call, to, "hello", 1, "u-"+call))
	answer := sendResult(call, false, 1)
	answer["toolUseResult"] = result
	b, _ := json.Marshal(answer)
	return []string{string(a), string(b)}
}

// got is a message as the receiving session writes it.
func got(from, name, msgID string) string {
	e := peerIn(from, name, "hi", "hi", 2, "u-"+msgID)
	e["origin"].(map[string]any)["msg_id"] = msgID
	b, _ := json.Marshal(e)
	return string(b)
}

func TestImportListProvesWhichSessionAPeerIs(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	const me, ended, two = "88888888-8888-4888-8888-888888888888",
		"99999999-9999-4999-8999-999999999999", "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	// Four sessions called "reviewer": the one this agent wrote to, the one
	// that wrote to it, the one whose socket it was answered at, and one that
	// never heard from it. A fifth is a sub-agent's name only.
	for _, s := range []string{sStopped, sDone, ended, two} {
		r.addRow(map[string]any{"sessionId": s, "cwd": r.home, "kind": "background",
			"startedAt": 8000, "name": "reviewer", "state": "done"})
	}
	r.addRow(map[string]any{"sessionId": sBlocked, "cwd": r.home, "kind": "background",
		"startedAt": 8000, "name": "helper", "state": "done"})
	os.MkdirAll(r.agentDir("w", "t"), 0o700)
	if err := writeMeta(r.agentDir("w", "t"), &meta{Ws: "w", Tab: "t", SessionID: me}); err != nil {
		t.Fatal(err)
	}

	mine := append(sent("c1", "reviewer", "m-out"), sent("c2", "helper", "")...)
	mine = append(mine, got("uds:/tmp/cc-socks/1.sock", "reviewer", "m-in"))
	mine = append(mine, got("uds:/tmp/cc-socks/2.sock", "reviewer", "m-live"))
	r.transcript("p", me, mine...)
	r.transcript("p", sStopped, got("uds:/tmp/cc-socks/9.sock", "me", "m-out"))
	r.transcript("p", sDone, sent("x", "me", "m-in")...)
	r.transcript("p", ended, got("uds:/tmp/cc-socks/9.sock", "me", "m-other"))
	r.transcript("p", sBlocked, `{"type":"user","message":{"content":"m-out msg_id"}}`)
	reg := filepath.Join(r.home, ".claude", "sessions")
	os.MkdirAll(reg, 0o700)
	os.WriteFile(filepath.Join(reg, "2.json"),
		[]byte(`{"sessionId":"`+two+`","name":"reviewer","messagingSocketPath":"/tmp/cc-socks/2.sock"}`), 0o600)

	peer := func(name string) []string {
		out, code := r.run(nil, "import", "list", "--ws", "w", "--tab", "t", "--peer", name)
		var l struct{ Peer []string }
		if err := json.Unmarshal([]byte(out), &l); code != 0 || err != nil || l.Peer == nil {
			t.Fatalf("import list --peer %s: %d %s", name, code, out)
		}
		return l.Peer
	}
	if p := peer("Reviewer"); strings.Join(p, " ") != strings.Join([]string{sStopped, sDone, two}, " ") {
		t.Errorf("reviewer is %v", p)
	}
	if p := peer("helper"); len(p) != 0 {
		t.Errorf("a sub-agent's name proves %v", p)
	}
}
