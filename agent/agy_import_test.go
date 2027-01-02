package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func (r *rig) setupAgyImport(sessions []map[string]any) string {
	r.t.Helper()
	acpState := filepath.Join(r.home, "acpstate")
	sessDir := filepath.Join(acpState, "sessions")
	if err := os.MkdirAll(sessDir, 0o700); err != nil {
		r.t.Fatal(err)
	}
	for _, s := range sessions {
		id, _ := s["id"].(string)
		b, err := json.MarshalIndent(s, "", "  ")
		if err != nil {
			r.t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(sessDir, id+".json"), b, 0o600); err != nil {
			r.t.Fatal(err)
		}
	}
	r.env = append(r.env,
		"JEANSH_AGY_BIN="+filepath.Join(fakeDir, "fakeacp"+exeExt),
		"FAKE_ACP_STATE="+acpState,
	)
	return acpState
}

func TestAgyImportListDiscoversSessionsWithBackendAndStatus(t *testing.T) {
	r := newRig(t)
	dirA, dirB := r.setupImport()
	const (
		agyIdle   = "1111aaaa-1111-4111-8111-111111111111"
		agyActive = "2222bbbb-2222-4222-8222-222222222222"
	)
	r.setupAgyImport([]map[string]any{
		{
			"id":        agyIdle,
			"cwd":       dirA,
			"title":     "agy idle work",
			"status":    "idle",
			"updatedAt": "2027-01-01T10:00:00Z",
		},
		{
			"id":        agyActive,
			"cwd":       dirB,
			"title":     "agy active work",
			"status":    "active",
			"updatedAt": "2027-01-02T10:00:00Z",
		},
	})

	out, code := r.run(nil, "import", "list")
	if code != 0 {
		t.Fatalf("import list failed (%d): %s", code, out)
	}
	var res struct {
		Groups []struct {
			Cwd      string `json:"cwd"`
			Sessions []struct {
				SessionID string `json:"sessionId"`
				Name      string `json:"name"`
				Backend   string `json:"backend"`
				StartedAt int64  `json:"startedAt"`
				UpdatedAt int64  `json:"updatedAt"`
				State     string `json:"state"`
				Status    string `json:"status"`
				Live      bool   `json:"live"`
				Busy      bool   `json:"busy"`
			} `json:"sessions"`
		} `json:"groups"`
	}
	if err := json.Unmarshal([]byte(out), &res); err != nil {
		t.Fatalf("decode import list: %v\n%s", err, out)
	}
	byID := map[string]struct {
		Backend string
		Live    bool
		Busy    bool
		Name    string
		Cwd     string
	}{}
	for _, g := range res.Groups {
		for _, s := range g.Sessions {
			byID[s.SessionID] = struct {
				Backend string
				Live    bool
				Busy    bool
				Name    string
				Cwd     string
			}{s.Backend, s.Live, s.Busy, s.Name, g.Cwd}
		}
	}
	if got := byID[sDone]; got.Backend != BackendClaude || got.Live {
		t.Errorf("claude done session = %+v; want backend=claude live=false", got)
	}
	if got := byID[agyIdle]; got.Backend != BackendAgy || got.Live || got.Busy || got.Name != "agy idle work" || got.Cwd != dirA {
		t.Errorf("agy idle session = %+v; want backend=agy live=false busy=false cwd=%s", got, dirA)
	}
	if got := byID[agyActive]; got.Backend != BackendAgy || !got.Live || !got.Busy || got.Name != "agy active work" || got.Cwd != dirB {
		t.Errorf("agy active session = %+v; want backend=agy live=true busy=true cwd=%s", got, dirB)
	}

	// --cwd narrows both claude and agy sessions.
	filtered, code := r.run(nil, "import", "list", "--cwd", dirA)
	if code != 0 {
		t.Fatalf("import list --cwd failed (%d): %s", code, filtered)
	}
	if !strings.Contains(filtered, agyIdle) || strings.Contains(filtered, agyActive) || strings.Contains(filtered, dirB) {
		t.Errorf("import list --cwd %s unexpected: %s", dirA, filtered)
	}
}

func TestAgyImportListWorksWithoutClaudeInstalled(t *testing.T) {
	r := newRig(t)
	dir := filepath.Join(r.home, "only-agy")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	const agyOnly = "3333cccc-3333-4333-8333-333333333333"
	r.setupAgyImport([]map[string]any{
		{
			"id":        agyOnly,
			"cwd":       dir,
			"title":     "agy without claude",
			"status":    "idle",
			"updatedAt": "2027-01-01T12:00:00Z",
		},
	})
	// Strip fakeDir from PATH so findClaude fails.
	for i, kv := range r.env {
		if strings.HasPrefix(kv, "PATH=") {
			r.env[i] = "PATH=/usr/bin:/bin"
		}
	}
	out, code := r.run(nil, "import", "list")
	if code != 0 {
		t.Fatalf("import list without claude failed (%d): %s", code, out)
	}
	if !strings.Contains(out, agyOnly) || !strings.Contains(out, `"backend":"agy"`) {
		t.Errorf("expected agy session without claude, got: %s", out)
	}
}

func TestAgyImportStatusReportsLiveAndIdle(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	const (
		agyIdle    = "1111aaaa-1111-4111-8111-111111111111"
		agyActive  = "2222bbbb-2222-4222-8222-222222222222"
		agyMissing = "9999eeee-9999-4999-8999-999999999999"
	)
	r.setupAgyImport([]map[string]any{
		{"id": agyIdle, "cwd": dirA, "title": "idle", "status": "idle"},
		{"id": agyActive, "cwd": dirA, "title": "active", "status": "active"},
	})

	for _, tc := range []struct {
		args        []string
		found, live bool
		busy        bool
		backend     string
	}{
		{[]string{"import", "status", "--session", agyIdle, "--backend", "agy"}, true, false, false, BackendAgy},
		{[]string{"import", "status", "--session", agyActive, "--backend", "agy"}, true, true, true, BackendAgy},
		{[]string{"import", "status", "--session", agyMissing, "--backend", "agy"}, false, false, false, BackendAgy},
		{[]string{"import", "status", "--session", agyActive}, true, true, true, BackendAgy},
		{[]string{"import", "status", "--session", sWorking, "--backend", "claude"}, true, true, true, BackendClaude},
	} {
		out, code := r.run(nil, tc.args...)
		if code != 0 {
			t.Fatalf("%v failed (%d): %s", tc.args, code, out)
		}
		var st struct {
			Found, Live, Busy bool
			Backend           string
		}
		if err := json.Unmarshal([]byte(out), &st); err != nil {
			t.Fatalf("decode %v: %v (%s)", tc.args, err, out)
		}
		if st.Found != tc.found || st.Live != tc.live || st.Busy != tc.busy || (tc.found && st.Backend != tc.backend) {
			t.Errorf("%v = %+v, want found=%v live=%v busy=%v backend=%s",
				tc.args, st, tc.found, tc.live, tc.busy, tc.backend)
		}
	}
}

func TestAgyImportAdoptResumesReplaysHistoryAndRefusesConflicts(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	const (
		agyIdle   = "4444dddd-4444-4444-8444-444444444444"
		agyActive = "5555eeee-5555-4555-8555-555555555555"
	)
	acpState := r.setupAgyImport([]map[string]any{
		{
			"id":        agyIdle,
			"cwd":       dirA,
			"title":     "prior agy chat",
			"status":    "idle",
			"updatedAt": "2027-01-01T10:00:00Z",
			"history": []map[string]any{
				{
					"user_text":  "earlier user question",
					"agent_text": "earlier agy answer",
				},
			},
		},
		{
			"id":        agyActive,
			"cwd":       dirA,
			"title":     "running elsewhere",
			"status":    "active",
			"updatedAt": "2027-01-02T10:00:00Z",
		},
	})

	// 1. Refuse actively running agy session safely even with --stop --force.
	out, code := r.run(nil, "import", "adopt", "--session", agyActive, "--ws", "w", "--tab", "active", "--backend", "agy", "--stop", "--force")
	if code != exitLive || !strings.Contains(out, `"session_live"`) || !strings.Contains(out, `"busy":true`) {
		t.Fatalf("expected exitLive refusal for active agy session, got (%d): %s", code, out)
	}
	if r.alive("w", "active") {
		t.Fatal("active agy session should not have started a relay")
	}

	// 2. Adopt idle agy session -> resumes via session/load and populates ledger.jsonl.
	out, code = r.run(nil, "import", "adopt", "--session", agyIdle, "--ws", "w", "--tab", "t1", "--backend", "agy")
	if code != 0 {
		t.Fatalf("import adopt agy failed (%d): %s", code, out)
	}
	if !strings.Contains(out, agyIdle) {
		t.Errorf("expected session id %s in adopt output: %s", agyIdle, out)
	}

	m, err := readMeta(r.agentDir("w", "t1"))
	if err != nil {
		t.Fatalf("readMeta: %v", err)
	}
	if m.Backend != BackendAgy || m.sessionForBackend(BackendAgy) != agyIdle {
		t.Errorf("meta = %+v; want backend=agy session=%s", m, agyIdle)
	}

	// Verify session/load was sent to agy.
	rpcLog, err := os.ReadFile(filepath.Join(acpState, "rpc.log"))
	if err != nil || !strings.Contains(string(rpcLog), `"method":"session/load"`) {
		t.Fatalf("expected session/load in rpc.log, err=%v log=%s", err, rpcLog)
	}

	// Verify history open & transcript both expose the replayed prior turns.
	histOut, code := r.run(nil, "history", "open", "--session", agyIdle)
	if code != 0 {
		t.Fatalf("history open failed (%d): %s", code, histOut)
	}
	for _, want := range []string{"earlier user question", "replayed.txt", "earlier agy answer"} {
		if !strings.Contains(histOut, want) {
			t.Errorf("history open missing %q: %s", want, histOut)
		}
	}
	txOut, code := r.run(nil, "transcript", "--session", agyIdle)
	if code != 0 {
		t.Fatalf("transcript failed (%d): %s", code, txOut)
	}
	if !strings.Contains(txOut, "earlier user question") || !strings.Contains(txOut, "earlier agy answer") {
		t.Errorf("transcript missing prior turns: %s", txOut)
	}

	// 3. Another tab adopting the same agy session is refused safely.
	out, code = r.run(nil, "import", "adopt", "--session", agyIdle, "--ws", "w", "--tab", "t2", "--backend", "agy")
	if code != 2 || !strings.Contains(out, "w/t1") || r.alive("w", "t2") {
		t.Errorf("second relay on agy session = (%d) %s; want code 2 citing w/t1", code, out)
	}

	// 4. Send a follow-up prompt; verify ledger.jsonl seq remains strictly monotonic
	// and no duplicate handover block wraps the follow-up message.
	c := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "t1", "--label", "c1"})
	started := c.mustWait("started", func(e env) bool {
		return e.typ() == "relay:started" && e.Ev["resumed"] == true
	})
	if started.Seq != 1 {
		t.Errorf("expected started at seq=1 for fresh import, got %d", started.Seq)
	}
	c.send(map[string]any{"type": "user", "message": map[string]any{"role": "user", "content": "follow up turn"}})
	c.mustWait("follow up result", func(e env) bool {
		return e.typ() == "result" && e.Seq > started.Seq
	})
	c.close()

	entries, err := readLedgerAfter(r.agentDir("w", "t1"), 0)
	if err != nil {
		t.Fatalf("readLedgerAfter: %v", err)
	}
	var prevSeq int64
	foundFollowUp := false
	for _, e := range entries {
		if e.Seq <= prevSeq {
			t.Errorf("non-monotonic ledger seq %d after %d", e.Seq, prevSeq)
		}
		prevSeq = e.Seq
		if e.Type == "user" && e.Message != nil && strings.Contains(string(e.Message.Content), "follow up turn") {
			foundFollowUp = true
		}
	}
	if !foundFollowUp {
		t.Errorf("follow-up turn missing from ledger.jsonl")
	}

	// Verify fakeacp prompt did NOT get a redundant <wren-earlier-record> handover wrapper.
	if b, err := os.ReadFile(filepath.Join(acpState, "sessions", agyIdle+".json")); err == nil {
		if strings.Contains(string(b), "wren-earlier-record") {
			t.Errorf("unexpected handover wrapper for already-loaded agy history: %s", b)
		}
	}
}

func TestAgyTranscriptFullFallbackReadOnly(t *testing.T) {
	r := newRig(t)
	const agySid = "6666ffff-6666-4666-8666-666666666666"
	logsDir := filepath.Join(r.home, ".gemini", "antigravity-cli", "brain", agySid, ".system_generated", "logs")
	if err := os.MkdirAll(logsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	rawLines := strings.Join([]string{
		`{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2027-01-01T00:00:00Z","content":"internal system msg"}`,
		`{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2027-01-01T00:00:01Z","content":"<USER_REQUEST>\nHello agy fallback\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nlocal time\n</ADDITIONAL_METADATA>"}`,
		`{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2027-01-01T00:00:02Z","model":"gemini-4-neon-high","content":"Checking now","tool_calls":[{"name":"run_command","args":{"CommandLine":"echo ok"}}]}`,
		`{"step_index":3,"source":"MODEL","type":"GENERIC","status":"DONE","exit_code":0,"created_at":"2027-01-01T00:00:03Z","content":"Command output:\nok\n"}`,
	}, "\n") + "\n"
	srcPath := filepath.Join(logsDir, "transcript_full.jsonl")
	if err := os.WriteFile(srcPath, []byte(rawLines), 0o600); err != nil {
		t.Fatal(err)
	}
	beforeStat, err := os.Stat(srcPath)
	if err != nil {
		t.Fatal(err)
	}

	txOut, code := r.run(nil, "transcript", "--session", agySid)
	if code != 0 {
		t.Fatalf("transcript failed (%d): %s", code, txOut)
	}
	if strings.Contains(txOut, "internal system msg") {
		t.Errorf("transcript leaked SYSTEM_MESSAGE: %s", txOut)
	}
	for _, want := range []string{"Hello agy fallback", "Checking now", `"name":"Bash"`, `"echo ok"`, "Command output:"} {
		if !strings.Contains(txOut, want) {
			t.Errorf("transcript missing %q: %s", want, txOut)
		}
	}

	histOut, code := r.run(nil, "history", "open", "--session", agySid)
	if code != 0 {
		t.Fatalf("history open failed (%d): %s", code, histOut)
	}
	if !strings.Contains(histOut, "Hello agy fallback") || !strings.Contains(histOut, "Checking now") {
		t.Errorf("history open missing converted turns: %s", histOut)
	}

	afterStat, err := os.Stat(srcPath)
	if err != nil {
		t.Fatal(err)
	}
	if afterStat.ModTime() != beforeStat.ModTime() || afterStat.Size() != beforeStat.Size() {
		t.Errorf("transcript_full.jsonl was modified! before=%v after=%v", beforeStat.ModTime(), afterStat.ModTime())
	}
	// Verify valid JSON per line and expected role sequence.
	lines := strings.Split(strings.TrimSpace(txOut), "\n")
	if len(lines) != 3 {
		t.Fatalf("expected 3 transcript lines (user, assistant, tool_result), got %d: %s", len(lines), txOut)
	}
	for i, l := range lines {
		var v map[string]any
		if err := json.Unmarshal([]byte(l), &v); err != nil {
			t.Errorf("line %d invalid JSON: %v", i, err)
		}
		if v["uuid"] == "" || v["timestamp"] == "" {
			t.Errorf("line %d missing uuid/timestamp: %s", i, l)
		}
		// Ensure valid time parse for history index.
		if _, perr := time.Parse(time.RFC3339Nano, v["timestamp"].(string)); perr != nil {
			t.Errorf("line %d invalid timestamp: %v", i, perr)
		}
	}
}
