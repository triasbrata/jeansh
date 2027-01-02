package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// mockSwitchBackend is a thread-safe mock Backend supporting Start, Close,
// Done, SendUser, and controllable lifecycle events for switch/reseed tests.
type mockSwitchBackend struct {
	id         string
	s          *server
	caps       BackendCapabilities
	onEvent    BackendEventHandler
	startErr   error
	failOnRes  bool
	onStart    func(b *mockSwitchBackend, resume bool) error
	onSendUser func(b *mockSwitchBackend, line []byte)

	mu         sync.Mutex
	startCalls int
	lastResume bool
	closed     bool
	killed     bool
	done       chan struct{}
	doneClosed bool
	sent       [][]byte
	pid        int
}

func newMockSwitchBackend(id string, s *server, onEvent BackendEventHandler) *mockSwitchBackend {
	caps := BackendCapabilities{
		Backend:           id,
		Modes:             []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"},
		SupportsBypass:    true,
		SupportsUltracode: true,
		SupportsEffort:    true,
	}
	if id == BackendAgy {
		caps = BackendCapabilities{
			Backend:           BackendAgy,
			Modes:             []string{"default", "accept-edits", "auto", "plan"},
			SupportsBypass:    false,
			SupportsUltracode: false,
			SupportsEffort:    true,
		}
	}
	return &mockSwitchBackend{
		id:      id,
		s:       s,
		caps:    caps,
		onEvent: onEvent,
		done:    make(chan struct{}),
		pid:     42000,
	}
}

func (m *mockSwitchBackend) ID() string                        { return m.id }
func (m *mockSwitchBackend) Capabilities() BackendCapabilities { return m.caps }

func (m *mockSwitchBackend) Start(resume bool) error {
	m.mu.Lock()
	m.startCalls++
	m.lastResume = resume
	if m.doneClosed {
		m.done = make(chan struct{})
		m.doneClosed = false
	}
	m.closed = false
	startErr := m.startErr
	if startErr == nil && m.failOnRes && resume {
		startErr = errors.New("mock resume failed")
	}
	hook := m.onStart
	pid := m.pid + m.startCalls
	onEv := m.onEvent
	m.mu.Unlock()

	if startErr != nil {
		return startErr
	}
	if m.s != nil {
		m.s.mu.Lock()
		m.s.childPerm = m.s.meta.PermMode
		m.s.mu.Unlock()
	}
	if hook != nil {
		if err := hook(m, resume); err != nil {
			return err
		}
	}
	if onEv != nil {
		onEv(BackendEvent{
			Kind: BackendEventStarted,
			Started: BackendStarted{
				PID:     pid,
				Resumed: resume,
				Version: "mock-1.0",
				Path:    "/mock/" + m.id,
			},
		})
	}
	return nil
}

func (m *mockSwitchBackend) SendUser(line []byte) bool {
	m.mu.Lock()
	m.sent = append(m.sent, append([]byte(nil), line...))
	hook := m.onSendUser
	m.mu.Unlock()
	if hook != nil {
		hook(m, line)
	}
	return true
}

func (m *mockSwitchBackend) AnswerPermission([]byte) bool          { return true }
func (m *mockSwitchBackend) SetModel(string, string) bool          { return true }
func (m *mockSwitchBackend) SetPermissionMode(string, string) bool { return true }
func (m *mockSwitchBackend) SetEffort(string, any) bool            { return true }
func (m *mockSwitchBackend) Interrupt(string, bool, string) bool   { return true }
func (m *mockSwitchBackend) WriteRaw([]byte) bool                  { return true }

func (m *mockSwitchBackend) Close() error {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return nil
	}
	m.closed = true
	onEv := m.onEvent
	done := m.done
	alreadyDone := m.doneClosed
	m.doneClosed = true
	m.mu.Unlock()

	if !alreadyDone {
		go func() {
			if onEv != nil {
				onEv(BackendEvent{Kind: BackendEventExit, Exit: BackendExit{Code: 0}})
			}
			close(done)
		}()
	}
	return nil
}

func (m *mockSwitchBackend) simulateCrash(code int, stderr string) {
	m.mu.Lock()
	onEv := m.onEvent
	done := m.done
	alreadyDone := m.doneClosed
	m.doneClosed = true
	m.mu.Unlock()
	if !alreadyDone {
		go func() {
			if onEv != nil {
				onEv(BackendEvent{Kind: BackendEventExit, Exit: BackendExit{Code: code, Stderr: stderr}})
			}
			close(done)
		}()
	}
}

func (m *mockSwitchBackend) Kill(bool) {
	m.mu.Lock()
	m.killed = true
	m.mu.Unlock()
}

func (m *mockSwitchBackend) Done() <-chan struct{} {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.done
}

func (m *mockSwitchBackend) stats() (starts int, lastResume bool, closed bool, sent [][]byte) {
	m.mu.Lock()
	defer m.mu.Unlock()
	cp := make([][]byte, len(m.sent))
	copy(cp, m.sent)
	return m.startCalls, m.lastResume, m.closed, cp
}

// attachFakeClient registers an in-memory client whose q receives every emitted
// event and seq-0 sendTo event without needing a network socket.
func attachFakeClient(s *server, label string) *client {
	c := &client{
		label: label,
		q:     make(chan []byte, 256),
		done:  make(chan struct{}),
		leave: make(chan struct{}),
	}
	s.mu.Lock()
	s.clients[c] = struct{}{}
	s.mu.Unlock()
	return c
}

type parsedRelayEnvelope struct {
	Seq uint64         `json:"seq"`
	Ev  map[string]any `json:"ev"`
	Raw []byte         `json:"-"`
}

func waitRelayEvent(t *testing.T, c *client, wantRelay string, timeout time.Duration) (parsedRelayEnvelope, []parsedRelayEnvelope) {
	t.Helper()
	deadline := time.After(timeout)
	var seen []parsedRelayEnvelope
	for {
		select {
		case raw := <-c.q:
			var env parsedRelayEnvelope
			if err := json.Unmarshal(raw, &env); err == nil {
				env.Raw = raw
				seen = append(seen, env)
				if r, _ := env.Ev["relay"].(string); r == wantRelay {
					return env, seen
				}
			}
		case <-deadline:
			t.Fatalf("timed out waiting for relay=%q; seen=%d events", wantRelay, len(seen))
		}
	}
}

func drainClientEvents(c *client) []parsedRelayEnvelope {
	var out []parsedRelayEnvelope
	for {
		select {
		case raw := <-c.q:
			var env parsedRelayEnvelope
			if json.Unmarshal(raw, &env) == nil {
				env.Raw = raw
				out = append(out, env)
			}
		default:
			return out
		}
	}
}

func newSwitchTestServer(t *testing.T, initBackend, initSession, initPerm string) (*server, *mockSwitchBackend) {
	t.Helper()
	dir := t.TempDir()
	m := &meta{
		Ws:        "ws1",
		Tab:       "tab1",
		Backend:   initBackend,
		SessionID: initSession,
		PermMode:  initPerm,
		Model:     "claude-sonnet-4",
		Effort:    "high",
		Cwd:       dir,
		State:     "running",
	}
	m.setBackendSession(initBackend, initSession)
	m.syncActiveBackendState()
	s := &server{
		dir:        dir,
		meta:       m,
		maxLog:     defaultLogMax,
		state:      "running",
		childAlive: true,
		clients:    map[*client]struct{}{},
		pending:    map[string]bool{},
		dbAsks:     map[string]bool{},
		reqs:       map[string]settingReq{},
		readBacks:  map[string]string{},
		picks:      map[string]pickAsk{},
		pickSent:   map[string]string{},
		ruleAsks:   map[string]ruleAsk{},
		preflightBackendFn: func(target string) error {
			return nil
		},
	}
	initBe := newMockSwitchBackend(initBackend, s, s.onBackendEvent)
	s.backend = initBe
	s.childPerm = initPerm
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	if err := writeMeta(dir, m); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if s.logF != nil {
			s.logF.Close()
		}
	})
	return s, initBe
}

func TestSwitchRunningRoundTrip(t *testing.T) {
	s, claudeBe := newSwitchTestServer(t, BackendClaude, "11111111-1111-4111-8111-111111111111", "bypassPermissions")

	var mu sync.Mutex
	created := map[string]*mockSwitchBackend{}
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		mb := newMockSwitchBackend(backendID, srv, onEvent)
		if backendID == BackendAgy {
			mb.onStart = func(b *mockSwitchBackend, resume bool) error {
				srv.mu.Lock()
				if srv.meta.sessionForBackend(BackendAgy) == "" {
					srv.meta.setBackendSession(BackendAgy, "agy-sess-001")
				}
				srv.mu.Unlock()
				return nil
			}
		}
		mu.Lock()
		created[backendID] = mb
		mu.Unlock()
		return mb, nil
	}

	// Save Claude info to verify per-backend info isolation.
	s.setBackendInfo([]claudeModel{{Value: "claude-sonnet-4", DisplayName: "Sonnet 4"}}, &claudeApplied{Model: "claude-sonnet-4"}, "")
	if _, err := os.Stat(filepath.Join(s.dir, "claude_info.json")); err != nil {
		t.Fatalf("expected claude_info.json to exist: %v", err)
	}

	c1 := attachFakeClient(s, "macbook")
	c2 := attachFakeClient(s, "iphone")
	drainClientEvents(c1)
	drainClientEvents(c2)

	// Switch 1: claude -> agy
	s.handleInput(c1, []byte(`{"type":"jeansh_switch_backend","request_id":"req-1","backend":"agy","force":false}`))

	ev1, seen1 := waitRelayEvent(t, c1, "backend_switched", 3*time.Second)
	ev2, _ := waitRelayEvent(t, c2, "backend_switched", 3*time.Second)

	if ev1.Seq == 0 || ev2.Seq != ev1.Seq {
		t.Fatalf("expected matching non-zero seq on both clients, got c1=%d c2=%d", ev1.Seq, ev2.Seq)
	}
	if ev1.Ev["from"] != BackendClaude || ev1.Ev["to"] != BackendAgy {
		t.Fatalf("unexpected from/to: %v -> %v", ev1.Ev["from"], ev1.Ev["to"])
	}
	if ev1.Ev["permission_mode"] != "auto" {
		t.Fatalf("expected bypassPermissions downgrade to auto, got %v", ev1.Ev["permission_mode"])
	}
	notice, _ := ev1.Ev["notice"].(string)
	if !strings.Contains(notice, "bypassPermissions") || !strings.Contains(notice, "auto") {
		t.Fatalf("expected bypassPermissions->auto downgrade notice, got %q", notice)
	}

	// Verify NO spurious exited or sleeping relay events were emitted during switch.
	for _, env := range seen1 {
		if r, _ := env.Ev["relay"].(string); r == "exited" || r == "sleeping" {
			t.Fatalf("spurious %q event emitted during backend switch", r)
		}
	}

	// Verify outgoing claude backend was closed.
	_, _, closed, _ := claudeBe.stats()
	if !closed {
		t.Fatal("expected outgoing claude backend to be closed")
	}

	// Save agy info and confirm it writes to backend_info_agy.json without overwriting claude_info.json.
	s.setBackendInfo([]claudeModel{{Value: "gemini-2.5-pro", DisplayName: "Gemini 2.5 Pro"}}, &claudeApplied{Model: "gemini-2.5-pro"}, "")
	if _, err := os.Stat(filepath.Join(s.dir, "backend_info_agy.json")); err != nil {
		t.Fatalf("expected backend_info_agy.json to exist: %v", err)
	}
	claudeInfoRaw, _ := os.ReadFile(filepath.Join(s.dir, "claude_info.json"))
	if !strings.Contains(string(claudeInfoRaw), "claude-sonnet-4") {
		t.Fatalf("claude_info.json was overwritten: %s", string(claudeInfoRaw))
	}

	// Verify keepPast did NOT push the parked Claude session into m.Past.
	mAfterAgy, err := readMeta(s.dir)
	if err != nil {
		t.Fatal(err)
	}
	if slices.Contains(mAfterAgy.Past, "11111111-1111-4111-8111-111111111111") {
		t.Fatalf("parked claude session should not be appended to meta.Past: %v", mAfterAgy.Past)
	}

	// Verify tailState resets stale pre-switch state on backend_switched.
	ts := newTailState()
	ts.see([]byte(`{"seq":1,"ev":{"type":"system","subtype":"init","model":"claude-sonnet-4","permissionMode":"bypassPermissions"}}`))
	ts.see([]byte(`{"seq":2,"ev":{"type":"rate_limit_event","rate_limit_info":{"status":"rejected"}}}`))
	ts.see([]byte(`{"seq":3,"ev":{"type":"assistant","message":{"model":"claude-sonnet-4","usage":{"input_tokens":500}}}}`))
	ts.see(bytes.TrimSpace(ev1.Raw))
	banner := ts.banner()
	for _, staleKey := range []string{"init", "status", "rate", "context"} {
		if _, exists := banner[staleKey]; exists {
			t.Fatalf("tailState banner still has stale %q after backend_switched", staleKey)
		}
	}
	if banner["backend"] != BackendAgy {
		t.Fatalf("expected tailState banner backend=agy, got %v", banner["backend"])
	}
	if banner["capabilities"] == nil {
		t.Fatal("expected tailState banner capabilities to be populated")
	}

	// Switch 2: agy -> claude (round-trip back to parked Claude session).
	drainClientEvents(c1)
	s.handleInput(c1, []byte(`{"type":"jeansh_switch_backend","request_id":"req-2","backend":"claude","force":false}`))
	evBack, _ := waitRelayEvent(t, c1, "backend_switched", 3*time.Second)
	if evBack.Ev["from"] != BackendAgy || evBack.Ev["to"] != BackendClaude {
		t.Fatalf("expected agy -> claude, got %v -> %v", evBack.Ev["from"], evBack.Ev["to"])
	}
	if evBack.Ev["permission_mode"] != "bypassPermissions" {
		t.Fatalf("expected Claude's stored bypassPermissions restored, got %v", evBack.Ev["permission_mode"])
	}
	mu.Lock()
	resumedClaude := created[BackendClaude]
	mu.Unlock()
	if resumedClaude == nil {
		t.Fatal("expected new Claude backend instance on round-trip")
	}
	starts, lastRes, _, _ := resumedClaude.stats()
	if starts != 1 || !lastRes {
		t.Fatalf("expected Claude Start(resume=true) on round-trip, got starts=%d resume=%v", starts, lastRes)
	}

	// Verify ledger.jsonl recorded both backend_switched boundary entries.
	entries, err := readLedgerSinceLastReset(s.dir, 0)
	if err != nil {
		t.Fatal(err)
	}
	var switches []LedgerEntry
	for _, e := range entries {
		if e.Type == "system" && e.Subtype == LedgerSubtypeBackendSwitched {
			switches = append(switches, e)
		}
	}
	if len(switches) != 2 {
		t.Fatalf("expected 2 ledger backend_switched entries, got %d", len(switches))
	}
	if switches[0].FromBackend != BackendClaude || switches[0].ToBackend != BackendAgy {
		t.Fatalf("unexpected first ledger switch: %+v", switches[0])
	}
	if switches[1].FromBackend != BackendAgy || switches[1].ToBackend != BackendClaude {
		t.Fatalf("unexpected second ledger switch: %+v", switches[1])
	}
}

func TestSwitchWhileSleeping(t *testing.T) {
	s, _ := newSwitchTestServer(t, BackendClaude, "22222222-2222-4222-8222-222222222222", "auto")
	s.mu.Lock()
	s.state = "sleeping"
	s.childAlive = false
	s.meta.State = "sleeping"
	s.mu.Unlock()

	var agyBe *mockSwitchBackend
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		mb := newMockSwitchBackend(backendID, srv, onEvent)
		agyBe = mb
		return mb, nil
	}

	c := attachFakeClient(s, "desktop")
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"sleep-1","backend":"agy"}`))
	ev, _ := waitRelayEvent(t, c, "backend_switched", 3*time.Second)
	if ev.Ev["to"] != BackendAgy {
		t.Fatalf("expected to=agy, got %v", ev.Ev["to"])
	}

	// Must remain sleeping and NOT spawn child yet.
	s.mu.Lock()
	st, alive := s.state, s.childAlive
	s.mu.Unlock()
	if st != "sleeping" || alive {
		t.Fatalf("expected state=sleeping childAlive=false after sleeping switch, got state=%s alive=%v", st, alive)
	}
	starts, _, _, _ := agyBe.stats()
	if starts != 0 {
		t.Fatalf("expected 0 Start calls while sleeping, got %d", starts)
	}

	// Next user message wakes the new agy backend and delivers the message.
	s.userInput(c, []byte(`{"type":"user","message":{"role":"user","content":"wake up agy"}}`))
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		starts, _, _, sent := agyBe.stats()
		if starts == 1 && len(sent) == 1 {
			if !strings.Contains(string(sent[0]), "wake up agy") {
				t.Fatalf("unexpected sent payload: %s", string(sent[0]))
			}
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("timed out waiting for agy backend to wake and receive user message")
}

func TestSwitchGateRejections(t *testing.T) {
	s, _ := newSwitchTestServer(t, BackendClaude, "33333333-3333-4333-8333-333333333333", "auto")
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		return newMockSwitchBackend(backendID, srv, onEvent), nil
	}
	c := attachFakeClient(s, "tester")

	expectReject := func(name, payload, wantSubstr string) {
		t.Helper()
		drainClientEvents(c)
		s.handleInput(c, []byte(payload))
		ev, _ := waitRelayEvent(t, c, "rejected", 2*time.Second)
		reason, _ := ev.Ev["reason"].(string)
		if !strings.Contains(strings.ToLower(reason), strings.ToLower(wantSubstr)) {
			t.Fatalf("%s: expected rejection containing %q, got %q", name, wantSubstr, reason)
		}
	}

	expectReject("empty backend", `{"type":"jeansh_switch_backend","request_id":"r0","backend":""}`, "required")
	expectReject("unknown backend", `{"type":"jeansh_switch_backend","request_id":"r1","backend":"codex"}`, "unknown backend")
	expectReject("same backend", `{"type":"jeansh_switch_backend","request_id":"r2","backend":"claude"}`, "already using")

	// Active turn
	s.mu.Lock()
	s.turnActive = true
	s.mu.Unlock()
	expectReject("turnActive", `{"type":"jeansh_switch_backend","request_id":"r3","backend":"agy"}`, "turn is in progress")
	s.mu.Lock()
	s.turnActive = false
	s.mu.Unlock()

	// Pending permission ask
	s.mu.Lock()
	s.pending["ask-1"] = true
	s.mu.Unlock()
	expectReject("pending ask", `{"type":"jeansh_switch_backend","request_id":"r4","backend":"agy"}`, "permission ask")
	s.mu.Lock()
	delete(s.pending, "ask-1")
	s.mu.Unlock()

	// Background running without force -> rejected
	s.mu.Lock()
	s.bgRunning = 2
	s.restartPend = &pendingRestart{perm: "plan", by: "tester"}
	s.mu.Unlock()
	expectReject("bgRunning no force", `{"type":"jeansh_switch_backend","request_id":"r5","backend":"agy","force":false}`, "background jobs")

	// Background running WITH force:true -> allowed, and clears restartPend!
	drainClientEvents(c)
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"r6","backend":"agy","force":true}`))
	ev, _ := waitRelayEvent(t, c, "backend_switched", 3*time.Second)
	if ev.Ev["to"] != BackendAgy {
		t.Fatalf("expected force switch to succeed, got %+v", ev.Ev)
	}
	s.mu.Lock()
	rp := s.restartPend
	s.mu.Unlock()
	if rp != nil {
		t.Fatal("expected s.restartPend to be cleared on switch")
	}
}

func TestSwitchRollbackPhase0AndPhase2(t *testing.T) {
	// Phase 0: missing target binary leaves active backend 100% untouched.
	s, origBe := newSwitchTestServer(t, BackendClaude, "44444444-4444-4444-8444-444444444444", "auto")
	s.preflightBackendFn = func(target string) error {
		return errors.New("agy is not installed on this host")
	}
	c := attachFakeClient(s, "tester")
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"p0","backend":"agy"}`))
	ev, _ := waitRelayEvent(t, c, "switch_failed", 3*time.Second)
	if ev.Ev["target"] != BackendAgy {
		t.Fatalf("expected target=agy, got %v", ev.Ev["target"])
	}
	_, _, closed, _ := origBe.stats()
	if closed {
		t.Fatal("Phase 0 preflight failure must NOT close active backend")
	}
	s.mu.Lock()
	if s.backend != origBe || s.switching || s.state != "running" || !s.childAlive {
		t.Fatalf("unexpected state after Phase 0 failure: switching=%v state=%s alive=%v", s.switching, s.state, s.childAlive)
	}
	s.mu.Unlock()

	// Phase 2: target Start() fails -> roll back meta to prevBackend, state=sleeping, emit switch_failed.
	s.preflightBackendFn = func(target string) error { return nil }
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		mb := newMockSwitchBackend(backendID, srv, onEvent)
		mb.startErr = errors.New("agy auth failed")
		return mb, nil
	}
	drainClientEvents(c)
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"p2","backend":"agy"}`))
	ev2, _ := waitRelayEvent(t, c, "switch_failed", 3*time.Second)
	if !strings.Contains(ev2.Ev["reason"].(string), "agy auth failed") {
		t.Fatalf("unexpected switch_failed reason: %v", ev2.Ev["reason"])
	}
	s.mu.Lock()
	if s.backend != origBe || s.meta.Backend != BackendClaude || s.state != "sleeping" || s.switching {
		t.Fatalf("rollback failed: backend=%v meta.Backend=%s state=%s switching=%v", s.backend.ID(), s.meta.Backend, s.state, s.switching)
	}
	s.mu.Unlock()
	persisted, err := readMeta(s.dir)
	if err != nil {
		t.Fatal(err)
	}
	if persisted.Backend != BackendClaude || persisted.State != "sleeping" {
		t.Fatalf("persisted meta mismatch after rollback: backend=%s state=%s", persisted.Backend, persisted.State)
	}

	// Next user message transparently wakes the rolled-back Claude backend!
	s.userInput(c, []byte(`{"type":"user","message":{"role":"user","content":"still on claude"}}`))
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		starts, _, _, sent := origBe.stats()
		if starts >= 1 && len(sent) == 1 {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("expected rolled-back prevBackend to wake on next user message")
}

func TestAutoReseedOnMissingSession(t *testing.T) {
	oldSid := "55555555-5555-4555-8555-555555555555"
	s, be := newSwitchTestServer(t, BackendClaude, oldSid, "auto")

	// Seed prior ledger turn so reseed handover has real history to inject.
	var lseq int64
	appendSyntheticTurn(t, s.dir, &lseq, BackendClaude, "earlier design question", "earlier design answer", "", "", "")
	s.mu.Lock()
	s.seq = uint64(lseq)
	st := s.meta.backendState(BackendClaude)
	st.DeliveredSeq = lseq
	st.CompletedSeq = lseq
	s.resumedBeforeInit = true
	s.mu.Unlock()

	c := attachFakeClient(s, "tester")

	// User sends message on a resumed session that hasn't emitted system/init yet.
	s.userInput(c, []byte(`{"type":"user","message":{"role":"user","content":"continue the work"}}`))

	// Child crashes before system/init with missing-session stderr.
	be.simulateCrash(1, "Error: No conversation found with session ID: "+oldSid)

	// Expect notice relay event.
	noticeEv, _ := waitRelayEvent(t, c, "notice", 3*time.Second)
	if msg, _ := noticeEv.Ev["message"].(string); !strings.Contains(msg, "fresh session") {
		t.Fatalf("unexpected reseed notice: %q", msg)
	}

	// Wait for fresh Start(resume=false) and automatic re-send of inFlightUser with handover delta!
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		starts, lastRes, _, sent := be.stats()
		if starts == 1 && !lastRes && len(sent) == 2 {
			replayed := string(sent[1])
			if !strings.Contains(replayed, "continue the work") {
				t.Fatalf("replayed user message lost original text: %s", replayed)
			}
			if !strings.Contains(replayed, "<wren-earlier-record") || !strings.Contains(replayed, "earlier design question") {
				t.Fatalf("replayed user message missing ledger handover delta: %s", replayed)
			}
			s.mu.Lock()
			newSid := s.meta.SessionID
			s.mu.Unlock()
			if newSid == "" || newSid == oldSid {
				t.Fatalf("expected new session ID after reseed, got %q", newSid)
			}
			break
		}
		time.Sleep(10 * time.Millisecond)
	}

	// Verify max-1-retry guard: if it crashes AGAIN before init, it exits cleanly without looping.
	s.mu.Lock()
	s.resumedBeforeInit = true
	// s.reseedAttempted is still true because no system/init arrived yet.
	s.mu.Unlock()
	be.simulateCrash(1, "Error: No conversation found with session ID: second-crash")
	waitRelayEvent(t, c, "exited", 3*time.Second)
}

func TestNeedsFreshSessionRotation(t *testing.T) {
	oldSid := "66666666-6666-4666-8666-666666666666"
	s, be := newSwitchTestServer(t, BackendClaude, oldSid, "auto")

	// Seed an unseen turn from agy while Claude's warm context window is nearly full.
	var lseq int64
	appendSyntheticTurn(t, s.dir, &lseq, BackendAgy, "work done on agy", "agy finished step 1", "", "", "")
	s.mu.Lock()
	s.seq = uint64(lseq)
	st := s.meta.backendState(BackendClaude)
	st.SessionID = oldSid
	st.DeliveredSeq = 0
	st.ContextWindow = 10000
	st.ContextUsed = 9500 // freeTokens < minSafeFloor -> NeedsFreshSession = true
	s.mu.Unlock()

	c := attachFakeClient(s, "tester")
	s.userInput(c, []byte(`{"type":"user","message":{"role":"user","content":"next step on claude"}}`))

	noticeEv, _ := waitRelayEvent(t, c, "notice", 3*time.Second)
	if msg, _ := noticeEv.Ev["message"].(string); !strings.Contains(msg, "Session context is full") {
		t.Fatalf("unexpected rotation notice: %q", msg)
	}

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		starts, lastRes, _, sent := be.stats()
		if starts == 1 && !lastRes && len(sent) == 1 {
			wire := string(sent[0])
			if !strings.Contains(wire, "next step on claude") || !strings.Contains(wire, "work done on agy") {
				t.Fatalf("expected rotated fresh session to receive user message + handover delta, got: %s", wire)
			}
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("timed out waiting for NeedsFreshSession rotation and message delivery")
}

func TestBackendsCommandAndOwnershipFixes(t *testing.T) {
	// 1. features includes switch_backend
	if !slices.Contains(features, "switch_backend") {
		t.Fatalf("expected features to include switch_backend: %v", features)
	}

	// 2. probeBackends returns well-formed claude + agy entries
	list := probeBackends()
	if len(list) != 2 || list[0].ID != BackendClaude || list[1].ID != BackendAgy {
		t.Fatalf("unexpected probeBackends output: %+v", list)
	}
	if list[0].Name != "Claude" || list[1].Name != "Antigravity" {
		t.Fatalf("unexpected backend names: %+v", list)
	}

	// 3. Multi-backend ownership: import.go relaysOn + hook.go sleepingAgents
	tmpHome := t.TempDir()
	t.Setenv("HOME", tmpHome)
	t.Setenv("USERPROFILE", tmpHome)
	t.Setenv("XDG_STATE_HOME", filepath.Join(tmpHome, "state"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(tmpHome, "data"))

	// Create a sleeping agy tab that owns a parked Claude session in BackendSessions.
	parkedClaudeSid := "77777777-7777-4777-8777-777777777777"
	agyDir := agentDir("ws-own", "tab-agy")
	if err := os.MkdirAll(agyDir, 0o700); err != nil {
		t.Fatal(err)
	}
	agyMeta := &meta{
		Ws:              "ws-own",
		Tab:             "tab-agy",
		Backend:         BackendAgy,
		SessionID:       "agy-active-sid",
		BackendSessions: map[string]string{BackendClaude: parkedClaudeSid, BackendAgy: "agy-active-sid"},
		State:           "sleeping",
		Name:            "AgyTab",
	}
	if err := writeMeta(agyDir, agyMeta); err != nil {
		t.Fatal(err)
	}
	agyLock, ok, err := lockFile(filepath.Join(agyDir, "lock"), true)
	if err != nil || !ok {
		t.Fatalf("lock agy tab: ok=%v err=%v", ok, err)
	}
	defer agyLock.Close()

	// Create a sleeping claude tab.
	claudeDir := agentDir("ws-own", "tab-claude")
	if err := os.MkdirAll(claudeDir, 0o700); err != nil {
		t.Fatal(err)
	}
	claudeMeta := &meta{
		Ws:        "ws-own",
		Tab:       "tab-claude",
		Backend:   BackendClaude,
		SessionID: "88888888-8888-4888-8888-888888888888",
		State:     "sleeping",
		Name:      "ClaudeTab",
	}
	if err := writeMeta(claudeDir, claudeMeta); err != nil {
		t.Fatal(err)
	}
	claudeLock, ok, err := lockFile(filepath.Join(claudeDir, "lock"), true)
	if err != nil || !ok {
		t.Fatalf("lock claude tab: ok=%v err=%v", ok, err)
	}
	defer claudeLock.Close()

	// relaysOn must detect parkedClaudeSid on tab-agy!
	owners := relaysOn(parkedClaudeSid, "ws-other", "tab-other")
	if len(owners) != 1 || owners[0].tab != "tab-agy" {
		t.Fatalf("expected relaysOn to find parked Claude session on tab-agy, got %+v", owners)
	}

	// hook.go sleepingAgents must skip tab-agy and only include tab-claude!
	sleepers := sleepingAgents()
	if len(sleepers) != 1 || sleepers[0].tab != "tab-claude" {
		t.Fatalf("expected sleepingAgents to only include claude tab, got %+v", sleepers)
	}

	// 4. jobs_relay.go: wakeup tagged with claude must NOT fire into agy.
	s, _ := newSwitchTestServer(t, BackendAgy, "agy-sid", "auto")
	s.mu.Lock()
	s.held = &heldWakeup{
		Due:     time.Now().Add(-time.Second).UnixMilli(),
		Created: time.Now().Add(-time.Minute).UnixMilli(),
		Prompt:  "/loop check",
		Backend: BackendClaude,
	}
	write := s.wakeupSyncLocked()
	owes := s.owesLocked()
	s.mu.Unlock()
	if write != nil {
		t.Fatalf("Claude-tagged wakeup must NOT fire into agy backend, got: %s", string(write))
	}
	if owes {
		t.Fatal("Claude-tagged wakeup should not make agy tab owe work")
	}

	// And meta.allSessionIDs includes parked Claude session for job ownership matching.
	s.mu.Lock()
	s.meta.BackendSessions = map[string]string{BackendClaude: parkedClaudeSid, BackendAgy: "agy-sid"}
	allIDs := s.meta.allSessionIDs()
	s.mu.Unlock()
	if !slices.Contains(allIDs, parkedClaudeSid) || !slices.Contains(allIDs, "agy-sid") {
		t.Fatalf("expected allSessionIDs to contain both parked and active sessions, got %v", allIDs)
	}
}

func setMockRunningSubAgents(s *server, tasks []map[string]any) {
	raw, _ := json.Marshal(tasks)
	s.mu.Lock()
	s.setBackgroundLocked(raw)
	s.mu.Unlock()
}

func TestSwitchDrainGracefulHandBack(t *testing.T) {
	// Default bounded timeout must be 45s.
	t.Setenv("JEANSH_AGENT_SWITCH_DRAIN_TIMEOUT", "")
	if got := switchDrainTimeout(); got != 45*time.Second {
		t.Fatalf("default switchDrainTimeout() = %v, want 45s", got)
	}

	s, initBe := newSwitchTestServer(t, BackendClaude, "aaaa1111-1111-4111-8111-111111111111", "auto")
	s.preflightBackendFn = func(target string) error { return nil }
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		return newMockSwitchBackend(backendID, srv, onEvent), nil
	}

	setMockRunningSubAgents(s, []map[string]any{
		{"task_id": "sub-1", "task_type": "local_agent", "subagent_type": "research", "description": "Audit auth"},
		{"task_id": "sub-2", "task_type": "local_agent", "subagent_type": "code", "description": "Refactor parser"},
		{"task_id": "sh-1", "task_type": "local_bash", "description": "go test"},
	})

	// When outgoing backend receives wrap-up request, simulate a subagent hand-back
	// followed by background_tasks_changed clearing all local_agent tasks.
	initBe.onSendUser = func(b *mockSwitchBackend, line []byte) {
		go func() {
			time.Sleep(15 * time.Millisecond)
			s.onClaudeLine([]byte(`{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Hand-back summary: auth audited, parser tests green."}]}}`))
			s.onClaudeLine([]byte(`{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"sh-1","task_type":"local_bash","description":"go test"}]}`))
		}()
	}

	c := attachFakeClient(s, "tester")
	start := time.Now()
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"drain-1","backend":"agy","mode":"drain"}`))

	drainEv, _ := waitRelayEvent(t, c, "draining_for_switch", 2*time.Second)
	if drainEv.Ev["timeout_seconds"] != float64(45) {
		t.Fatalf("expected timeout_seconds=45, got %v", drainEv.Ev["timeout_seconds"])
	}
	if drainEv.Ev["count"] != float64(2) {
		t.Fatalf("expected count=2 running subagents, got %v", drainEv.Ev["count"])
	}

	swEv, _ := waitRelayEvent(t, c, "backend_switched", 3*time.Second)
	elapsed := time.Since(start)
	if elapsed > 5*time.Second {
		t.Fatalf("expected graceful drain to complete quickly, took %v", elapsed)
	}
	if swEv.Ev["to"] != BackendAgy || swEv.Ev["handover_mode"] != "drained" {
		t.Fatalf("unexpected backend_switched payload: %+v", swEv.Ev)
	}

	_, _, _, sent := initBe.stats()
	if len(sent) != 1 || !strings.Contains(string(sent[0]), "wrap up") {
		t.Fatalf("expected wrap-up prompt sent to outgoing backend, got %q", sent)
	}

	entries, err := readLedgerAfter(s.dir, 0)
	if err != nil {
		t.Fatalf("readLedgerAfter: %v", err)
	}
	var sawReq, sawHandBack, sawDone, sawSwitched bool
	for _, e := range entries {
		switch {
		case e.Subtype == LedgerSubtypeDrainRequested:
			sawReq = true
		case e.Type == "assistant" && e.Message != nil && strings.Contains(string(e.Message.Content), "Hand-back summary"):
			sawHandBack = true
		case e.Subtype == LedgerSubtypeDrainCompleted:
			sawDone = true
		case e.Subtype == LedgerSubtypeBackendSwitched && e.Reason == "drained":
			sawSwitched = true
		}
	}
	if !sawReq || !sawHandBack || !sawDone || !sawSwitched {
		t.Fatalf("missing expected ledger entries: req=%v handBack=%v done=%v switched=%v", sawReq, sawHandBack, sawDone, sawSwitched)
	}
}

func TestSwitchDrainTimeoutFallbackToHarvest(t *testing.T) {
	t.Setenv("JEANSH_AGENT_SWITCH_DRAIN_TIMEOUT", "80ms")

	s, initBe := newSwitchTestServer(t, BackendClaude, "bbbb2222-2222-4222-8222-222222222222", "auto")
	s.preflightBackendFn = func(target string) error { return nil }
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		return newMockSwitchBackend(backendID, srv, onEvent), nil
	}

	setMockRunningSubAgents(s, []map[string]any{
		{"task_id": "sub-stuck", "task_type": "local_agent", "description": "Stuck subagent"},
	})

	c := attachFakeClient(s, "tester")
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"drain-to-1","backend":"agy","mode":"drain"}`))

	_, _ = waitRelayEvent(t, c, "draining_for_switch", 2*time.Second)
	swEv, _ := waitRelayEvent(t, c, "backend_switched", 3*time.Second)

	if swEv.Ev["handover_mode"] != "harvested_timeout" {
		t.Fatalf("expected handover_mode=harvested_timeout, got %+v", swEv.Ev)
	}
	if swEv.Ev["handover_tokens"] != float64(0) {
		t.Fatalf("expected handover_tokens=0, got %+v", swEv.Ev)
	}
	mdPath, _ := swEv.Ev["handover_path"].(string)
	if mdPath == "" {
		t.Fatalf("expected handover_path to be populated on timeout harvest, got %+v", swEv.Ev)
	}
	if _, err := os.Stat(mdPath); err != nil {
		t.Fatalf("expected harvested markdown file at %s: %v", mdPath, err)
	}

	_, _, _, sent := initBe.stats()
	if len(sent) != 1 {
		t.Fatalf("expected 1 wrap-up prompt before timeout, got %d", len(sent))
	}

	entries, err := readLedgerAfter(s.dir, 0)
	if err != nil {
		t.Fatalf("readLedgerAfter: %v", err)
	}
	var sawHarvest bool
	for _, e := range entries {
		if e.Subtype == LedgerSubtypeHandoverHarvest && e.Reason == "switch_timeout" {
			sawHarvest = true
			if !strings.Contains(string(e.ToolUseResult), `"tokens_used":0`) {
				t.Fatalf("expected tokens_used:0 in harvest marker, got %s", string(e.ToolUseResult))
			}
		}
	}
	if !sawHarvest {
		t.Fatal("expected handover_harvest ledger entry with reason=switch_timeout")
	}
}

func TestSwitchDrainRateLimitedImmediateHarvest(t *testing.T) {
	t.Setenv("JEANSH_AGENT_SWITCH_DRAIN_TIMEOUT", "5s")

	s, initBe := newSwitchTestServer(t, BackendClaude, "cccc3333-3333-4333-8333-333333333333", "auto")
	s.preflightBackendFn = func(target string) error { return nil }
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		return newMockSwitchBackend(backendID, srv, onEvent), nil
	}

	setMockRunningSubAgents(s, []map[string]any{
		{"task_id": "sub-rl", "task_type": "local_agent", "description": "Paused on limit"},
	})
	s.mu.Lock()
	s.limit = heldLimit{
		Session: s.meta.SessionID,
		Backend: BackendClaude,
		Waiting: true,
		Window:  "five_hour",
		Due:     time.Now().Add(time.Hour).UnixMilli(),
	}
	s.mu.Unlock()

	c := attachFakeClient(s, "tester")
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"drain-rl-1","backend":"agy","mode":"drain"}`))

	swEv, seen := waitRelayEvent(t, c, "backend_switched", 3*time.Second)
	for _, ev := range seen {
		if ev.Ev["relay"] == "draining_for_switch" {
			t.Fatalf("rate-limited backend must skip draining_for_switch, got %+v", ev.Ev)
		}
	}
	if swEv.Ev["handover_mode"] != "harvested_rate_limited" {
		t.Fatalf("expected handover_mode=harvested_rate_limited, got %+v", swEv.Ev)
	}
	if swEv.Ev["handover_tokens"] != float64(0) {
		t.Fatalf("expected handover_tokens=0, got %+v", swEv.Ev)
	}

	_, _, _, sent := initBe.stats()
	if len(sent) != 0 {
		t.Fatalf("rate-limited backend must NOT receive LLM wrap-up prompt, got %d sent", len(sent))
	}

	entries, err := readLedgerAfter(s.dir, 0)
	if err != nil {
		t.Fatalf("readLedgerAfter: %v", err)
	}
	var sawHarvest bool
	for _, e := range entries {
		if e.Subtype == LedgerSubtypeHandoverHarvest && e.Reason == "rate_limited" {
			sawHarvest = true
		}
	}
	if !sawHarvest {
		t.Fatal("expected handover_harvest ledger entry with reason=rate_limited")
	}
}

func TestSwitchDrainCancelToHarvest(t *testing.T) {
	t.Setenv("JEANSH_AGENT_SWITCH_DRAIN_TIMEOUT", "10s")

	s, _ := newSwitchTestServer(t, BackendClaude, "dddd4444-4444-4444-8444-444444444444", "auto")
	s.preflightBackendFn = func(target string) error { return nil }
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		return newMockSwitchBackend(backendID, srv, onEvent), nil
	}

	setMockRunningSubAgents(s, []map[string]any{
		{"task_id": "sub-cancel", "task_type": "local_agent", "description": "Long task"},
	})

	c := attachFakeClient(s, "tester")
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"drain-c1","backend":"agy","mode":"drain"}`))
	_, _ = waitRelayEvent(t, c, "draining_for_switch", 2*time.Second)

	// User chooses immediate zero-token harvest mid-countdown.
	s.handleInput(c, []byte(`{"type":"jeansh_switch_backend","request_id":"drain-c2","backend":"agy","mode":"harvest"}`))
	swEv, _ := waitRelayEvent(t, c, "backend_switched", 2*time.Second)
	if swEv.Ev["handover_mode"] != "harvested" {
		t.Fatalf("expected handover_mode=harvested after cancelling drain, got %+v", swEv.Ev)
	}
}
