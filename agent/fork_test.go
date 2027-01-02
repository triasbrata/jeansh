package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestForkKeepsForkOfBeforeInitAndNeverOwnsSource(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "claude-args.txt")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
	r.setupImport()

	cwd := filepath.Join(r.home, "proj")
	os.MkdirAll(cwd, 0o755)
	out, code := r.run(nil, "start", "--ws", "w", "--tab", "fork1", "--cwd", cwd,
		"--resume", sIdle, "--effort", "high", "--", "--fork-session")
	if code != 0 {
		t.Fatalf("start fork: %d %s", code, out)
	}
	var started map[string]any
	if err := json.Unmarshal([]byte(out), &started); err != nil {
		t.Fatalf("unmarshal start output: %v (%s)", err, out)
	}
	if started["session_id"] != "" {
		t.Fatalf("expected empty session_id before init, got %v", started["session_id"])
	}
	if started["fork_of"] != sIdle {
		t.Fatalf("expected fork_of=%s before init, got %v", sIdle, started["fork_of"])
	}

	m, err := readMetaFor(r, "w", "fork1")
	if err != nil {
		t.Fatalf("readMeta: %v", err)
	}
	if m.SessionID != "" {
		t.Fatalf("expected empty meta.SessionID before init, got %q", m.SessionID)
	}
	if m.ForkOf != sIdle {
		t.Fatalf("expected meta.ForkOf=%q before init, got %q", sIdle, m.ForkOf)
	}
	if m.Effort != "high" {
		t.Fatalf("expected meta.Effort=high, got %q", m.Effort)
	}
	if m.ownsSession(sIdle) {
		t.Fatalf("fork must NOT own source session %q before init", sIdle)
	}

	// Verify list exposes fork_of and empty session.
	listOut, code := r.run(nil, "list", "--ws", "w")
	if code != 0 {
		t.Fatalf("list: %d %s", code, listOut)
	}
	var listResp struct {
		Agents []struct {
			Tab     string `json:"tab"`
			Session string `json:"session"`
			ForkOf  string `json:"fork_of"`
		} `json:"agents"`
	}
	if err := json.Unmarshal([]byte(listOut), &listResp); err != nil {
		t.Fatalf("unmarshal list: %v", err)
	}
	found := false
	for _, a := range listResp.Agents {
		if a.Tab == "fork1" {
			found = true
			if a.Session != "" || a.ForkOf != sIdle {
				t.Fatalf("list row for fork1: session=%q fork_of=%q", a.Session, a.ForkOf)
			}
		}
	}
	if !found {
		t.Fatalf("fork1 missing from list: %s", listOut)
	}
	// Verify fakeclaude received --resume sIdle, --fork-session, and --effort high (only once).
	rawArgs, _ := os.ReadFile(argsFile)
	argsText := string(rawArgs)
	if !strings.Contains(argsText, "--resume\n"+sIdle) {
		t.Fatalf("expected --resume %s in claude args, got:\n%s", sIdle, argsText)
	}
	if !strings.Contains(argsText, "--fork-session") {
		t.Fatalf("expected --fork-session in claude args, got:\n%s", argsText)
	}
	if strings.Count(argsText, "--effort") != 1 || !strings.Contains(argsText, "--effort\nhigh") {
		t.Fatalf("expected single --effort high in claude args, got:\n%s", argsText)
	}
}

func TestForkRelayRestartBeforeInitAndNoReforkOnWake(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "claude-args.txt")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile, "JEANSH_AGENT_TEST_SLEEP=1")
	r.setupImport()

	cwd := filepath.Join(r.home, "proj")
	os.MkdirAll(cwd, 0o755)
	// Start source agent with sIdle so we can verify two agents never hold it.
	r.start("w", "src", "--resume", sIdle)
	// Start fork with --fork-session.
	if out, code := r.run(nil, "start", "--ws", "w", "--tab", "fork1", "--cwd", cwd,
		"--resume", sIdle, "--", "--fork-session"); code != 0 {
		t.Fatalf("start fork: %d %s", code, out)
	}

	// Verify source holds sIdle and fork does NOT.
	srcMeta, _ := readMetaFor(r, "w", "src")
	forkMeta, _ := readMetaFor(r, "w", "fork1")
	if !srcMeta.ownsSession(sIdle) || forkMeta.ownsSession(sIdle) {
		t.Fatalf("source owns=%v fork owns=%v (want true, false)", srcMeta.ownsSession(sIdle), forkMeta.ownsSession(sIdle))
	}

	// Simulate relay restart BEFORE init: stop the fork relay and start it again without --resume.
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "fork1"); code != 0 {
		t.Fatalf("stop fork: %d %s", code, out)
	}
	os.Remove(argsFile)
	if out, code := r.run(nil, "start", "--ws", "w", "--tab", "fork1", "--cwd", cwd); code != 0 {
		t.Fatalf("restart fork: %d %s", code, out)
	}
	forkMeta, _ = readMetaFor(r, "w", "fork1")
	if forkMeta.SessionID != "" || forkMeta.ForkOf != sIdle {
		t.Fatalf("after restart before init: session=%q fork_of=%q", forkMeta.SessionID, forkMeta.ForkOf)
	}
	if forkMeta.ownsSession(sIdle) {
		t.Fatalf("fork must NOT own source session after restart before init")
	}
	rawArgs, _ := os.ReadFile(argsFile)
	if !strings.Contains(string(rawArgs), "--resume\n"+sIdle) || !strings.Contains(string(rawArgs), "--fork-session") {
		t.Fatalf("expected restarted fork before init to pass --resume %s and --fork-session, got:\n%s", sIdle, rawArgs)
	}

	// Now send a message so fakeclaude emits init with the fork's own session id.
	a := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "fork1", "--label", "A"})
	a.user("hello fork")
	sc := a.mustWait("session_changed", isType("relay:session_changed"))
	forkSID, _ := sc.Ev["actual"].(string)
	if forkSID == "" || forkSID == sIdle || !strings.HasPrefix(forkSID, "f0f0f0f0") {
		t.Fatalf("unexpected forked session id: %q (event=%v)", forkSID, sc.Ev)
	}

	// Verify meta cleared fork_of and saved its own session id.
	forkMeta, _ = readMetaFor(r, "w", "fork1")
	if forkMeta.SessionID != forkSID || forkMeta.ForkOf != "" {
		t.Fatalf("after init: session=%q fork_of=%q (want %q, \"\")", forkMeta.SessionID, forkMeta.ForkOf, forkSID)
	}
	if forkMeta.ownsSession(sIdle) {
		t.Fatalf("fork must never own source session %q", sIdle)
	}
	a.mustWait("result", isType("result"))

	// Sleep and wake the fork: must resume forkSID WITHOUT --fork-session!
	os.Remove(argsFile)
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "fork1"); code != 0 || !strings.Contains(out, `"ok":true`) {
		t.Fatalf("sleep failed: %d %s", code, out)
	}
	slp := a.mustWait("sleeping", isType("relay:sleeping"))
	a.user("after wake")
	a.mustWait("waking", func(e env) bool { return e.Seq > slp.Seq && isType("relay:waking")(e) })
	a.mustWait("started after wake", func(e env) bool { return e.Seq > slp.Seq && isType("relay:started")(e) })
	a.mustWait("result after wake", func(e env) bool { return e.Seq > slp.Seq && isType("result")(e) })

	wakeArgs, _ := os.ReadFile(argsFile)
	if !strings.Contains(string(wakeArgs), "--resume\n"+forkSID) {
		t.Fatalf("expected wake to resume fork's own id %s, got:\n%s", forkSID, wakeArgs)
	}
	if strings.Contains(string(wakeArgs), "--fork-session") {
		t.Fatalf("wake after fork MUST NOT pass --fork-session again, got:\n%s", wakeArgs)
	}
	forkMeta, _ = readMetaFor(r, "w", "fork1")
	if forkMeta.SessionID != forkSID || forkMeta.ForkOf != "" {
		t.Fatalf("after wake: session=%q fork_of=%q", forkMeta.SessionID, forkMeta.ForkOf)
	}
}

func TestForkInitEchoingSourceIsIgnoredAndStripsFlagOnOwnID(t *testing.T) {
	dir := t.TempDir()
	cb := &ClaudeBackend{extra: []string{"--fork-session", "--verbose"}}
	s := &server{
		dir: dir,
		meta: &meta{
			Ws:      "w",
			Tab:     "f",
			Backend: BackendClaude,
			ForkOf:  sIdle,
		},
		backend:   cb,
		extra:     []string{"--fork-session", "--verbose"},
		maxLog:    defaultLogMax,
		clients:   map[*client]struct{}{},
		pending:   map[string]bool{},
		dbAsks:    map[string]bool{},
		readBacks: map[string]string{},
	}
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if s.logF != nil {
			s.logF.Close()
		}
	}()

	// Init echoing the source id must NOT be adopted as the fork's session id.
	s.onClaudeLine([]byte(`{"type":"system","subtype":"init","session_id":"` + sIdle + `"}`))
	if s.meta.SessionID != "" || s.meta.ForkOf != sIdle {
		t.Fatalf("source session id must not be adopted: session=%q fork_of=%q", s.meta.SessionID, s.meta.ForkOf)
	}
	if !hasFlag(s.extra, "--fork-session") || !hasFlag(cb.extra, "--fork-session") {
		t.Fatalf("--fork-session must remain until own id arrives")
	}

	// Init with a new session id clears fork_of and strips --fork-session everywhere.
	own := "f0f0f0f0-1111-4222-8333-444444444444"
	s.onClaudeLine([]byte(`{"type":"system","subtype":"init","session_id":"` + own + `"}`))
	if s.meta.SessionID != own || s.meta.ForkOf != "" {
		t.Fatalf("after own init: session=%q fork_of=%q", s.meta.SessionID, s.meta.ForkOf)
	}
	if hasFlag(s.extra, "--fork-session") || hasFlag(cb.extra, "--fork-session") {
		t.Fatalf("--fork-session must be stripped after own id: s.extra=%v cb.extra=%v", s.extra, cb.extra)
	}
	if !hasFlag(s.extra, "--verbose") || !hasFlag(cb.extra, "--verbose") {
		t.Fatalf("unrelated extra flags must be preserved: s.extra=%v cb.extra=%v", s.extra, cb.extra)
	}
}

func TestValidateWSAcceptsForkAndEffortFields(t *testing.T) {
	body := `{"v":2,"id":"w1","name":"W","projects":[{"id":"p1","name":"P","path":"/tmp","tabs":[{"id":"t1","name":"Agent 1 (fork)","session":null,"effort":"high","fork_of":"` + sIdle + `","fork_notice":"Forked while source was mid-turn."}]}]}`
	doc, err := validateWS("w1", []byte(body))
	if err != nil {
		t.Fatalf("validateWS rejected valid fork fields: %v", err)
	}
	tab := doc.Projects[0].Tabs[0]
	if tab.Effort == nil || *tab.Effort != "high" {
		t.Fatalf("effort = %v", tab.Effort)
	}
	if tab.ForkOf == nil || *tab.ForkOf != sIdle {
		t.Fatalf("fork_of = %v", tab.ForkOf)
	}
	if tab.ForkNotice == nil || *tab.ForkNotice == "" {
		t.Fatalf("fork_notice = %v", tab.ForkNotice)
	}

	bad := `{"v":2,"id":"w1","name":"W","projects":[{"id":"p1","name":"P","path":"/tmp","tabs":[{"id":"t1","name":"A","session":null,"effort":"turbo"}]}]}`
	if _, err := validateWS("w1", []byte(bad)); err == nil {
		t.Fatalf("expected invalid effort to fail validation")
	}
}

func TestDaemonHandoffPreservesPendingForkOf(t *testing.T) {
	path := filepath.Join(t.TempDir(), daemonHandoffFile)
	key := tabKey{ws: "w", tab: "fork1"}
	saveDaemonHandoff(path, map[tabKey]daemonTabSnapshot{
		key: {
			Ws:        "w",
			Tab:       "fork1",
			Backend:   BackendClaude,
			SessionID: "",
			ForkOf:    sIdle,
			Cwd:       "/tmp",
			ExtraArgs: []string{"--fork-session"},
		},
	})
	loaded := loadDaemonHandoff(path)
	snap, ok := loaded[key]
	if !ok {
		t.Fatalf("pending fork snapshot was dropped on load")
	}
	if snap.SessionID != "" || snap.ForkOf != sIdle {
		t.Fatalf("unexpected snapshot: %+v", snap)
	}
}
