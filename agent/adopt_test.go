package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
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

// setName renames the fake claude's rows of session.
func (r *rig) setName(session, name string) {
	b, _ := os.ReadFile(r.agentsFile())
	var rows []map[string]any
	json.Unmarshal(b, &rows)
	for _, row := range rows {
		if row["sessionId"] == session {
			row["name"] = name
		}
	}
	b, _ = json.Marshal(rows)
	os.WriteFile(r.agentsFile(), b, 0o600)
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

// oldRow puts an ended row of session before its others, as claude lists a
// session it ran before.
func (r *rig) oldRow(session, cwd string) {
	b, _ := os.ReadFile(r.agentsFile())
	var rows []map[string]any
	json.Unmarshal(b, &rows)
	old := map[string]any{"id": "old", "sessionId": session, "cwd": cwd, "kind": "background",
		"startedAt": 100, "name": "earlier", "state": "done"}
	b, _ = json.Marshal(append([]map[string]any{old}, rows...))
	os.WriteFile(r.agentsFile(), b, 0o600)
}

func TestImportAdoptReadsEveryRowOfASession(t *testing.T) {
	r := newRig(t)
	_, dirB := r.setupImport()
	r.oldRow(sIdle, dirB)
	if out, _ := r.run(nil, "import", "status", "--session", sIdle); !strings.Contains(out, `"live":true`) ||
		!strings.Contains(out, `"id":"i3"`) {
		t.Errorf("status behind an old row: %s", out)
	}
	out, _ := r.run(nil, "import", "list")
	if n := strings.Count(out, sIdle); n != 1 {
		t.Errorf("listed %d times: %s", n, out)
	}
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t")
	if code != 4 || r.alive("w", "t") || r.stops() != "" {
		t.Fatalf("a second copy behind an old row: %d %s stops=%q", code, out, r.stops())
	}
	// Alive twice in the background: both are stopped.
	r.addRow(map[string]any{"id": "i3b", "sessionId": sIdle, "cwd": dirB, "kind": "background",
		"startedAt": 3500, "name": "waiting at prompt", "state": "working", "status": "busy"})
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 4 || !strings.Contains(out, `"busy":true`) || r.stops() != "" {
		t.Fatalf("one of its rows is mid-turn: %d %s stops=%q", code, out, r.stops())
	}
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop", "--force")
	if code != 0 || r.stops() != "i3\ni3b" || !r.alive("w", "t") {
		t.Errorf("adopt of a session alive twice: %d %s stops=%q", code, out, r.stops())
	}
}

func TestImportAdoptTakesNoIdForASessionAlsoInATerminal(t *testing.T) {
	r := newRig(t)
	_, dirB := r.setupImport()
	r.addRow(map[string]any{"sessionId": sIdle, "cwd": dirB, "kind": "interactive",
		"startedAt": 9000, "name": "waiting at prompt", "status": "idle"})
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop", "--force")
	if code != 4 || r.alive("w", "t") || r.stops() != "" || !strings.Contains(out, "terminal") {
		t.Errorf("adopt of one also in a terminal: %d %s stops=%q", code, out, r.stops())
	}
}

func TestImportAdoptLooksBehindASleepingAgent(t *testing.T) {
	r := newRig(t)
	_, dirB := r.setupImport()
	r.setState(sIdle, "done", "") // nobody runs it while the agent is made
	r.start("w", "t", "--cwd", dirB, "--resume", sIdle, "--idle", "200ms")
	waitFor(t, "asleep", 10*time.Second, func() bool { return r.agentState("w", "t") == "sleeping" })
	// The session went on in the background meanwhile.
	r.setState(sIdle, "done", "idle")
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t")
	if code != 4 || r.stops() != "" {
		t.Fatalf("joined though it runs elsewhere: %d %s", code, out)
	}
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 0 || r.stops() != "i3" || !strings.Contains(out, `"was_running":true`) {
		t.Errorf("taken over into the sleeping agent: %d %s stops=%q", code, out, r.stops())
	}
}

func TestImportAdoptNeverWritesOverASleepingAgent(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	// Its relay left while it slept.
	os.MkdirAll(r.agentDir("w", "t"), 0o700)
	if err := writeMeta(r.agentDir("w", "t"), &meta{Ws: "w", Tab: "t", SessionID: sStopped, State: "sleeping"}); err != nil {
		t.Fatal(err)
	}
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 2 || !strings.Contains(out, "already runs another session") || r.alive("w", "t") {
		t.Errorf("over a sleeping agent: %d %s", code, out)
	}
	if m, err := readMeta(r.agentDir("w", "t")); err != nil || m.SessionID != sStopped {
		t.Errorf("its record: %+v %v", m, err)
	}
}

func TestImportAdoptTakesFromAWorkspaceThatIsGone(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	r.start("gone", "t", "--resume", sDone)
	// A young one may be another device's import, its workspace not written yet.
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 2 || !strings.Contains(out, "gone/t") || !r.alive("gone", "t") ||
		!strings.Contains(out, "is gone; try again in two minutes") {
		t.Fatalf("a young one: %d %s", code, out)
	}
	r.env = append(r.env, "JEANSH_AGENT_ORPHAN_AGE=0s")
	out, code = r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 0 || r.alive("gone", "t") || !r.alive("w", "t") {
		t.Errorf("from a workspace that is gone: %d %s", code, out)
	}
	// A workspace that is there keeps its agent.
	doc := []byte(`{"v":2,"id":"w","name":"w","projects":[]}`)
	if out, code := r.run(doc, "ws", "put", "w"); code != 0 {
		t.Fatalf("ws put: %d %s", code, out)
	}
	out, code = r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w2", "--tab", "t")
	if code != 2 || !strings.Contains(out, "w/t already runs this session") || !r.alive("w", "t") {
		t.Errorf("from a workspace that is there: %d %s", code, out)
	}
}

func TestImportAdoptNeverCutsATurnOfAnOrphan(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	r.env = append(r.env, "JEANSH_AGENT_ORPHAN_AGE=0s")
	r.start("gone", "t", "--resume", sDone)
	a := r.attachArgs([]string{"attach", "--ws", "gone", "--tab", "t", "--label", "A"})
	a.user("OPENASK please")
	a.mustWait("ask", isType("control_request"))
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 3 || !strings.Contains(out, "agent_busy") || !r.alive("gone", "t") || r.alive("w", "t") {
		t.Errorf("an orphan that works: %d %s", code, out)
	}
}

func TestImportAdoptStopsAnOrphanOnlyOnceNothingRefuses(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	r.env = append(r.env, "JEANSH_AGENT_ORPHAN_AGE=0s")
	r.start("gone", "t", "--resume", sDone)
	m, err := readMeta(r.agentDir("gone", "t"))
	if err != nil || m.ClaudePid <= 0 {
		t.Fatalf("its claude: %+v %v", m, err)
	}
	// Claude Code 2.1.358 lists an agent's own claude as one in a terminal: a
	// row for each process, with a status and no id.
	r.addRow(map[string]any{"pid": m.ClaudePid, "sessionId": sDone, "cwd": dirA,
		"kind": "interactive", "startedAt": 9000, "name": "own", "status": "idle"})
	adopt := func() (string, int) {
		return r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	}
	if err := os.Rename(dirA, dirA+".away"); err != nil {
		t.Fatal(err)
	}
	if out, code := adopt(); code != 2 || !strings.Contains(out, "nothing was stopped") || !r.alive("gone", "t") {
		t.Fatalf("its folder gone: %d %s", code, out)
	}
	os.Rename(dirA+".away", dirA)
	const terminal = `{"cwd":"/","kind":"interactive","name":"mine","sessionId":"` + sDone + `","status":"idle"}`
	before, _ := os.ReadFile(r.agentsFile())
	var row map[string]any
	json.Unmarshal([]byte(terminal), &row)
	r.addRow(row)
	if out, code := adopt(); code != 4 || !strings.Contains(out, "terminal") || !r.alive("gone", "t") {
		t.Fatalf("a terminal runs it too: %d %s", code, out)
	}
	os.WriteFile(r.agentsFile(), before, 0o600)
	if out, code := adopt(); code != 0 || r.alive("gone", "t") || !r.alive("w", "t") || r.stops() != "" {
		t.Errorf("nothing in the way: %d %s", code, out)
	}
}

func TestImportAdoptKeepsTheFirstAgentsOfALongImport(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	const none = "66666666-6666-4666-8666-666666666666"
	r.env = append(r.env, "JEANSH_AGENT_ORPHAN_AGE=4s")
	adopt := func(session, ws, tab string) (string, int) {
		return r.run(nil, "import", "adopt", "--session", session, "--ws", ws, "--tab", tab)
	}
	// Neither workspace has a file: "new" is being imported into, "re" is left
	// from before and is being made again.
	if out, code := adopt(sDone, "new", "a"); code != 0 {
		t.Fatalf("adopt: %d %s", code, out)
	}
	r.start("re", "old", "--resume", sStopped)
	time.Sleep(5 * time.Second)
	adopt(none, "new", "b") // the import goes on, this one refused
	out, code := adopt(sDone, "other", "c")
	if code != 2 || !strings.Contains(out, "try again in two minutes") || !r.alive("new", "a") {
		t.Errorf("taken from an import still going on: %d %s", code, out)
	}
	// What is imported into does not keep its own old agents.
	adopt(none, "re", "x")
	if out, code := adopt(sStopped, "re", "y"); code != 0 || r.alive("re", "old") {
		t.Errorf("an old agent of the same workspace: %d %s", code, out)
	}
}

func TestImportListLeavesAStrangersSocketOut(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	const me = "88888888-8888-4888-8888-888888888888"
	os.MkdirAll(r.agentDir("w", "t"), 0o700)
	if err := writeMeta(r.agentDir("w", "t"), &meta{Ws: "w", Tab: "t", SessionID: me}); err != nil {
		t.Fatal(err)
	}
	r.transcript("p", me, got("uds:/tmp/cc-socks/1.sock", "reviewer", "m-in"),
		got("uds:/tmp/cc-socks/2.sock", "reviewer", "m-two"))
	// Two sessions with no name sit at those addresses now; one of them sent
	// the message.
	r.transcript("p", sStopped, `{"type":"user","message":{"content":"a stranger"}}`)
	r.transcript("p", sDone, sent("x", "me", "m-two")...)
	reg := filepath.Join(r.home, ".claude", "sessions")
	os.MkdirAll(reg, 0o700)
	for f, v := range map[string][2]string{"1.json": {sStopped, "1"}, "2.json": {sDone, "2"}} {
		os.WriteFile(filepath.Join(reg, f),
			[]byte(`{"sessionId":"`+v[0]+`","messagingSocketPath":"/tmp/cc-socks/`+v[1]+`.sock"}`), 0o600)
	}
	out, code := r.run(nil, "import", "list", "--ws", "w", "--tab", "t", "--peer", "reviewer")
	var l struct{ Peer []string }
	if err := json.Unmarshal([]byte(out), &l); code != 0 || err != nil || strings.Join(l.Peer, " ") != sDone {
		t.Errorf("proven by a socket used again: %d %s", code, out)
	}
}

func TestImportListTellsAForkFromItsOriginal(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	const me = "88888888-8888-4888-8888-888888888888"
	os.MkdirAll(r.agentDir("w", "t"), 0o700)
	if err := writeMeta(r.agentDir("w", "t"), &meta{Ws: "w", Tab: "t", SessionID: me}); err != nil {
		t.Fatal(err)
	}
	r.transcript("p", me, got("uds:/tmp/cc-socks/1.sock", "reviewer", "m-in"),
		got("uds:/tmp/cc-socks/1.sock", "reviewer", "m-later"))
	for _, s := range []string{sStopped, sDone} {
		r.addRow(map[string]any{"sessionId": s, "cwd": r.home, "kind": "background",
			"startedAt": 8000, "name": "reviewer", "state": "done"})
	}
	head := func(at string) string { return `{"type":"queue-operation","timestamp":"` + at + `"}` }
	msg := func(extra string) string {
		return `{"type":"user","timestamp":"2026-01-02T10:00:05.000Z"` + extra +
			`,"toolUseResult":{"success":true,"msg_id":"m-in"}}`
	}
	ask := func() (peer string, copies bool) {
		out, code := r.run(nil, "import", "list", "--ws", "w", "--tab", "t", "--peer", "reviewer")
		var l struct {
			Peer       []string
			PeerCopies bool
		}
		if err := json.Unmarshal([]byte(out), &l); code != 0 || err != nil {
			t.Fatalf("import list: %d %s", code, out)
		}
		return strings.Join(l.Peer, " "), l.PeerCopies
	}
	// As claude writes a fork: its own first lines, then the copied ones as
	// they were.
	r.transcript("p", sDone, head("2026-01-02T10:00:00.000Z"), msg(""))
	r.transcript("p", sStopped, head("2026-01-02T11:00:00.000Z"), msg(""))
	if p, copies := ask(); p != sDone || copies {
		t.Errorf("the fork is taken for the original: %s %v", p, copies)
	}
	// A line that says it was copied.
	r.transcript("p", sStopped, head("2026-01-02T09:00:00.000Z"), msg(`,"forkedFrom":{"sessionId":"`+sDone+`"}`))
	if p, copies := ask(); p != sDone || copies {
		t.Errorf("a marked copy: %s %v", p, copies)
	}
	// The original no longer under the name: the copy is not taken for it.
	r.setName(sDone, "renamed")
	for _, copied := range [][]string{
		{head("2026-01-02T11:00:00.000Z"), msg("")},
		{head("2026-01-02T09:00:00.000Z"), msg(`,"forkedFrom":{"sessionId":"` + sDone + `"}`)},
	} {
		r.transcript("p", sStopped, copied...)
		if p, copies := ask(); p != "" || copies {
			t.Errorf("a copy alone under the name: %s %v", p, copies)
		}
	}
	// A fork that was written to afterwards is one the agent talked with.
	r.transcript("p", sStopped, head("2026-01-02T11:00:00.000Z"), msg(""),
		`{"type":"user","timestamp":"2026-01-02T12:00:00.000Z","origin":{"msg_id":"m-later"}}`)
	if p, _ := ask(); p != sStopped {
		t.Errorf("a fork with a message of its own: %s", p)
	}
	r.setName(sDone, "reviewer")
	// Nothing tells them apart.
	r.transcript("p", sStopped, msg(""))
	r.transcript("p", sDone, msg(""))
	r.transcript("p", sStopped, msg(""))
	if p, copies := ask(); p != sStopped+" "+sDone || !copies {
		t.Errorf("two that cannot be told apart: %s %v", p, copies)
	}
}
