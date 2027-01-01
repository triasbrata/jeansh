package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
)

// setupDaemonTestEnv configures an isolated HOME/state dir and puts fakeclaude
// and fakeacp in place for in-process Daemon tests without touching the host's
// real claude/agy installations.
func setupDaemonTestEnv(t *testing.T) (workDir string, sockPath string) {
	t.Helper()

	// Save and reset cached login-shell probe state so findClaudeSource()
	// resolves fakeDir/claude from PATH instead of any cached host binary.
	savedEnv, savedBin := loginEnv, loginBin
	loginOnce = sync.Once{}
	loginEnv, loginBin = nil, ""
	t.Cleanup(func() {
		loginOnce = sync.Once{}
		loginEnv, loginBin = savedEnv, savedBin
	})

	root, err := os.MkdirTemp("", "wren-d-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(root) })

	homeDir := filepath.Join(root, "home")
	workDir = filepath.Join(root, "work")
	fakeState := filepath.Join(root, "fakestate")
	for _, d := range []string{homeDir, workDir, fakeState} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatalf("MkdirAll %s: %v", d, err)
		}
	}

	t.Setenv("HOME", homeDir)
	if runtime.GOOS == "windows" {
		t.Setenv("USERPROFILE", homeDir)
		t.Setenv("LOCALAPPDATA", filepath.Join(homeDir, "AppData", "Local"))
	}
	t.Setenv("SHELL", "")
	t.Setenv("JEANSH_AGENT_LOGIN_ENV", "off")
	t.Setenv("JEANSH_AGENT_INDEXER", "off")
	t.Setenv("JEANSH_AGENT_LINGER", "300ms")
	t.Setenv("JEANSH_AGENT_TEST_SLEEP", "1")
	t.Setenv("FAKE_CLAUDE_STATE", fakeState)
	t.Setenv("JEANSH_AGY_BIN", filepath.Join(fakeDir, "fakeacp"+exeExt))
	t.Setenv("PATH", fakeDir+string(os.PathListSeparator)+os.Getenv("PATH"))

	sockPath = filepath.Join(root, "state", "daemon.sock")
	return workDir, sockPath
}

func startTestDaemon(t *testing.T, sockPath string) (*Daemon, agentpb.AgentDaemonClient) {
	t.Helper()
	d, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("StartDaemon: %v", err)
	}
	conn, err := DialUnixGRPC(d.SocketPath())
	if err != nil {
		_ = d.Close()
		t.Fatalf("DialUnixGRPC: %v", err)
	}
	t.Cleanup(func() {
		_ = conn.Close()
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		_ = d.Shutdown(ctx)
	})
	return d, agentpb.NewAgentDaemonClient(conn)
}

func userMessageJSON(text string) []byte {
	b, _ := json.Marshal(map[string]any{
		"type": "user",
		"message": map[string]any{
			"role":    "user",
			"content": text,
		},
	})
	return b
}

func recvUntil(
	t *testing.T,
	stream agentpb.AgentDaemon_AttachClient,
	timeout time.Duration,
	desc string,
	pred func(*agentpb.AttachServerMessage) bool,
) ([]*agentpb.AttachServerMessage, *agentpb.AttachServerMessage) {
	t.Helper()
	type item struct {
		msg *agentpb.AttachServerMessage
		err error
	}
	var seen []*agentpb.AttachServerMessage
	deadline := time.Now().Add(timeout)
	for {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			t.Fatalf("timed out waiting for %s (saw %d messages)", desc, len(seen))
		}
		ch := make(chan item, 1)
		go func() {
			m, err := stream.Recv()
			ch <- item{msg: m, err: err}
		}()
		select {
		case it := <-ch:
			if it.err != nil {
				t.Fatalf("stream.Recv while waiting for %s: %v (saw %d messages)", desc, it.err, len(seen))
			}
			seen = append(seen, it.msg)
			if pred(it.msg) {
				return seen, it.msg
			}
		case <-time.After(remaining):
			t.Fatalf("timed out waiting for %s (saw %d messages)", desc, len(seen))
		}
	}
}

func isRelayType(msg *agentpb.AttachServerMessage, typ string) bool {
	re := msg.GetRelayEvent()
	return re != nil && re.GetRelayType() == typ
}

func rawJSONType(msg *agentpb.AttachServerMessage) string {
	raw := msg.GetRawJson()
	if len(raw) == 0 {
		return ""
	}
	var p struct {
		Type string `json:"type"`
	}
	_ = json.Unmarshal(raw, &p)
	return p.Type
}

func processPPID(t *testing.T, pid int) int {
	t.Helper()
	out, err := exec.Command("ps", "-o", "ppid=", "-p", strconv.Itoa(pid)).Output()
	if err != nil {
		t.Fatalf("ps ppid for pid %d: %v", pid, err)
	}
	ppid, err := strconv.Atoi(strings.TrimSpace(string(out)))
	if err != nil {
		t.Fatalf("parse ppid %q for pid %d: %v", string(out), pid, err)
	}
	return ppid
}

func TestDaemonSingleInstanceLockfile(t *testing.T) {
	_, sockPath := setupDaemonTestEnv(t)

	// 1. Stale socket file with no lock holder must be cleaned up on startup.
	if err := os.MkdirAll(filepath.Dir(sockPath), 0o700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	if ln, err := net.Listen("unix", sockPath); err == nil {
		if uln, ok := ln.(*net.UnixListener); ok {
			uln.SetUnlinkOnClose(false)
		}
		_ = ln.Close()
	} else {
		// Fallback on platforms where stale file creation is simpler.
		if werr := os.WriteFile(sockPath, []byte("stale"), 0o600); werr != nil {
			t.Fatalf("WriteFile stale sock: %v", werr)
		}
	}

	d1, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("first StartDaemon over stale socket: %v", err)
	}

	if runtime.GOOS != "windows" {
		st, err := os.Stat(d1.SocketPath())
		if err != nil {
			_ = d1.Close()
			t.Fatalf("stat daemon.sock: %v", err)
		}
		if perm := st.Mode().Perm(); perm != 0o600 {
			_ = d1.Close()
			t.Fatalf("daemon.sock perm = %04o, want 0600", perm)
		}
	}

	if runtime.GOOS != "windows" {
		lockBytes, err := os.ReadFile(d1.LockPath())
		if err != nil {
			_ = d1.Close()
			t.Fatalf("read daemon.lock: %v", err)
		}
		if strings.TrimSpace(string(lockBytes)) != strconv.Itoa(os.Getpid()) {
			_ = d1.Close()
			t.Fatalf("daemon.lock contents = %q, want %d", string(lockBytes), os.Getpid())
		}
	} else if _, err := os.Stat(d1.LockPath()); err != nil {
		_ = d1.Close()
		t.Fatalf("stat daemon.lock: %v", err)
	}

	// 2. Starting a second daemon against the same state dir/socket must fail
	// cleanly with ErrDaemonAlreadyRunning without clobbering the first daemon.
	d2, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err == nil {
		_ = d2.Close()
		_ = d1.Close()
		t.Fatalf("expected second StartDaemon to fail, got nil")
	}
	if !errors.Is(err, ErrDaemonAlreadyRunning) {
		_ = d1.Close()
		t.Fatalf("second StartDaemon error = %v, want ErrDaemonAlreadyRunning", err)
	}

	// 3. First daemon must still be alive and serving RPCs.
	conn, err := DialUnixGRPC(d1.SocketPath())
	if err != nil {
		_ = d1.Close()
		t.Fatalf("DialUnixGRPC first daemon: %v", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	resp, err := agentpb.NewAgentDaemonClient(conn).Version(ctx, &agentpb.VersionRequest{})
	cancel()
	_ = conn.Close()
	if err != nil {
		_ = d1.Close()
		t.Fatalf("first daemon Version RPC failed after rejected second daemon: %v", err)
	}
	if resp.GetProtocol() != Protocol {
		_ = d1.Close()
		t.Fatalf("Protocol = %d, want %d", resp.GetProtocol(), Protocol)
	}

	// 4. Shut down first daemon; a new daemon must now start cleanly.
	shutCtx, shutCancel := context.WithTimeout(context.Background(), 10*time.Second)
	_ = d1.Shutdown(shutCtx)
	shutCancel()

	if _, err := os.Lstat(sockPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("daemon.sock still exists after Shutdown: %v", err)
	}
	// Once d1 releases its lockfile handle, reading daemon.lock succeeds on
	// Windows as well and confirms the daemon PID was recorded.
	if lockBytes, err := os.ReadFile(d1.LockPath()); err != nil {
		t.Fatalf("read daemon.lock after shutdown: %v", err)
	} else if strings.TrimSpace(string(lockBytes)) != strconv.Itoa(os.Getpid()) {
		t.Fatalf("daemon.lock contents after shutdown = %q, want %d", string(lockBytes), os.Getpid())
	}

	d3, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("third StartDaemon after shutdown: %v", err)
	}
	_ = d3.Close()
}

func TestDaemonMultiTabPPIDAndAttachSurvivesDisconnect(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	_, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	// Start simultaneous claude (fakeclaude) and agy (fakeacp) tabs in one daemon.
	claudeResp, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws1",
		Tab:     "tab-claude",
		Cwd:     workDir,
		Backend: BackendClaude,
		Name:    "Claude Tab",
	})
	if err != nil {
		t.Fatalf("StartTab claude: %v", err)
	}
	if claudeResp.GetWasRunning() || claudeResp.GetBackend() != BackendClaude {
		t.Fatalf("unexpected claude StartTabResponse: %+v", claudeResp)
	}

	agyResp, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws1",
		Tab:     "tab-agy",
		Cwd:     workDir,
		Backend: BackendAgy,
		Name:    "Agy Tab",
	})
	if err != nil {
		t.Fatalf("StartTab agy: %v", err)
	}
	if agyResp.GetWasRunning() || agyResp.GetBackend() != BackendAgy {
		t.Fatalf("unexpected agy StartTabResponse: %+v", agyResp)
	}

	// Verify both tabs appear in ListTabs with daemon PID and live child PIDs.
	listResp, err := client.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: "ws1"})
	if err != nil {
		t.Fatalf("ListTabs: %v", err)
	}
	if len(listResp.GetTabs()) != 2 {
		t.Fatalf("ListTabs len = %d, want 2", len(listResp.GetTabs()))
	}
	byTab := map[string]*agentpb.TabInfo{}
	for _, ti := range listResp.GetTabs() {
		byTab[ti.GetTab()] = ti
	}
	tiClaude := byTab["tab-claude"]
	tiAgy := byTab["tab-agy"]
	if tiClaude == nil || tiAgy == nil {
		t.Fatalf("missing expected tabs in ListTabs: %+v", listResp.GetTabs())
	}
	daemonPID := os.Getpid()
	for _, ti := range []*agentpb.TabInfo{tiClaude, tiAgy} {
		if !ti.GetAlive() {
			t.Fatalf("tab %s not alive", ti.GetTab())
		}
		if int(ti.GetPid()) != daemonPID {
			t.Fatalf("tab %s Pid = %d, want daemon PID %d", ti.GetTab(), ti.GetPid(), daemonPID)
		}
		if ti.GetClaudePid() <= 0 {
			t.Fatalf("tab %s ClaudePid = %d, want > 0", ti.GetTab(), ti.GetClaudePid())
		}
		if runtime.GOOS != "windows" {
			gotPPID := processPPID(t, int(ti.GetClaudePid()))
			if gotPPID != daemonPID {
				t.Fatalf("tab %s child PID %d has PPID %d, want daemon PID %d", ti.GetTab(), ti.GetClaudePid(), gotPPID, daemonPID)
			}
		}
	}
	if tiClaude.GetClaudePid() == tiAgy.GetClaudePid() {
		t.Fatalf("expected distinct child PIDs, both got %d", tiClaude.GetClaudePid())
	}
	origClaudeChildPID := tiClaude.GetClaudePid()

	// Exchange messages concurrently on both tabs over gRPC Attach streams.
	attachAndExchange := func(tab, prompt string) (uint64, context.CancelFunc) {
		streamCtx, streamCancel := context.WithCancel(ctx)
		stream, err := client.Attach(streamCtx)
		if err != nil {
			streamCancel()
			t.Fatalf("Attach %s: %v", tab, err)
		}
		if err := stream.Send(&agentpb.AttachClientMessage{
			Payload: &agentpb.AttachClientMessage_Hello{
				Hello: &agentpb.AttachHello{
					Ws:          "ws1",
					Tab:         tab,
					FromSeq:     0,
					DeviceLabel: "test-client",
					Protocol:    Protocol,
				},
			},
		}); err != nil {
			streamCancel()
			t.Fatalf("Attach hello %s: %v", tab, err)
		}
		recvUntil(t, stream, 10*time.Second, tab+" live", func(m *agentpb.AttachServerMessage) bool {
			return isRelayType(m, "live")
		})
		if err := stream.Send(&agentpb.AttachClientMessage{
			Payload: &agentpb.AttachClientMessage_RawJson{
				RawJson: userMessageJSON(prompt),
			},
		}); err != nil {
			streamCancel()
			t.Fatalf("Attach send user %s: %v", tab, err)
		}
		seen, resMsg := recvUntil(t, stream, 15*time.Second, tab+" result", func(m *agentpb.AttachServerMessage) bool {
			return rawJSONType(m) == "result"
		})
		sawAssistant := false
		for _, m := range seen {
			if rawJSONType(m) == "assistant" {
				sawAssistant = true
				break
			}
		}
		if !sawAssistant {
			streamCancel()
			t.Fatalf("tab %s did not emit assistant message before result", tab)
		}
		return resMsg.GetSeq(), streamCancel
	}

	var wg sync.WaitGroup
	var claudeSeq, agySeq uint64
	var cancelClaude, cancelAgy context.CancelFunc
	wg.Add(2)
	go func() {
		defer wg.Done()
		claudeSeq, cancelClaude = attachAndExchange("tab-claude", "hello claude concurrent")
	}()
	go func() {
		defer wg.Done()
		agySeq, cancelAgy = attachAndExchange("tab-agy", "hello agy concurrent")
	}()
	wg.Wait()
	defer cancelAgy()

	if claudeSeq == 0 || agySeq == 0 {
		t.Fatalf("expected non-zero result seqs, got claude=%d agy=%d", claudeSeq, agySeq)
	}

	// Disconnect the Attach client on tab-claude and verify the child agent
	// survives and keeps the exact same child PID!
	cancelClaude()
	time.Sleep(150 * time.Millisecond)

	listAfter, err := client.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: "ws1"})
	if err != nil {
		t.Fatalf("ListTabs after disconnect: %v", err)
	}
	var foundClaude *agentpb.TabInfo
	for _, ti := range listAfter.GetTabs() {
		if ti.GetTab() == "tab-claude" {
			foundClaude = ti
		}
	}
	if foundClaude == nil || !foundClaude.GetAlive() {
		t.Fatalf("tab-claude should still be alive after Attach disconnect: %+v", foundClaude)
	}
	if foundClaude.GetClaudePid() != origClaudeChildPID {
		t.Fatalf("tab-claude child PID changed after disconnect: got %d, want %d", foundClaude.GetClaudePid(), origClaudeChildPID)
	}

	// Re-attach from seq 1, verify replay includes the previous turn, and
	// exchange a second message on the surviving child process.
	reCtx, reCancel := context.WithCancel(ctx)
	defer reCancel()
	reStream, err := client.Attach(reCtx)
	if err != nil {
		t.Fatalf("re-Attach tab-claude: %v", err)
	}
	if err := reStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Hello{
			Hello: &agentpb.AttachHello{
				Ws:          "ws1",
				Tab:         "tab-claude",
				FromSeq:     1,
				DeviceLabel: "reattach-client",
				Protocol:    Protocol,
			},
		},
	}); err != nil {
		t.Fatalf("re-Attach hello: %v", err)
	}
	replayed, _ := recvUntil(t, reStream, 10*time.Second, "re-attach live", func(m *agentpb.AttachServerMessage) bool {
		return isRelayType(m, "live")
	})
	sawReplayedResult := false
	for _, m := range replayed {
		if m.GetSeq() == claudeSeq && rawJSONType(m) == "result" {
			sawReplayedResult = true
			break
		}
	}
	if !sawReplayedResult {
		t.Fatalf("re-attach did not replay prior result seq %d (replayed %d msgs)", claudeSeq, len(replayed))
	}

	if err := reStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_RawJson{
			RawJson: userMessageJSON("second turn after reattach"),
		},
	}); err != nil {
		t.Fatalf("re-Attach send turn 2: %v", err)
	}
	_, turn2Res := recvUntil(t, reStream, 15*time.Second, "turn 2 result", func(m *agentpb.AttachServerMessage) bool {
		return m.GetSeq() > claudeSeq && rawJSONType(m) == "result"
	})
	if turn2Res.GetSeq() <= claudeSeq {
		t.Fatalf("expected turn 2 seq > %d, got %d", claudeSeq, turn2Res.GetSeq())
	}

	// Cleanly stop both tabs via StopTab RPC.
	for _, tab := range []string{"tab-claude", "tab-agy"} {
		stopResp, err := client.StopTab(ctx, &agentpb.StopTabRequest{Ws: "ws1", Tab: tab})
		if err != nil {
			t.Fatalf("StopTab %s: %v", tab, err)
		}
		if !stopResp.GetStopped() || !stopResp.GetWasAlive() {
			t.Fatalf("unexpected StopTabResponse for %s: %+v", tab, stopResp)
		}
	}
}

func TestDaemonPerTabPanicIsolation(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	d, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	// Start two sibling tabs in the same daemon process.
	if _, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws1",
		Tab:     "tab-panic",
		Cwd:     workDir,
		Backend: BackendClaude,
	}); err != nil {
		t.Fatalf("StartTab tab-panic: %v", err)
	}
	if _, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws1",
		Tab:     "tab-sibling",
		Cwd:     workDir,
		Backend: BackendAgy,
	}); err != nil {
		t.Fatalf("StartTab tab-sibling: %v", err)
	}

	// Attach to both tabs.
	panicStream, err := client.Attach(ctx)
	if err != nil {
		t.Fatalf("Attach tab-panic: %v", err)
	}
	if err := panicStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Hello{
			Hello: &agentpb.AttachHello{Ws: "ws1", Tab: "tab-panic", DeviceLabel: "panic-observer"},
		},
	}); err != nil {
		t.Fatalf("Attach hello tab-panic: %v", err)
	}
	recvUntil(t, panicStream, 10*time.Second, "tab-panic live", func(m *agentpb.AttachServerMessage) bool {
		return isRelayType(m, "live")
	})

	siblingStream, err := client.Attach(ctx)
	if err != nil {
		t.Fatalf("Attach tab-sibling: %v", err)
	}
	if err := siblingStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Hello{
			Hello: &agentpb.AttachHello{Ws: "ws1", Tab: "tab-sibling", DeviceLabel: "sibling-observer"},
		},
	}); err != nil {
		t.Fatalf("Attach hello tab-sibling: %v", err)
	}
	recvUntil(t, siblingStream, 10*time.Second, "tab-sibling live", func(m *agentpb.AttachServerMessage) bool {
		return isRelayType(m, "live")
	})

	// 1. Inject a panic into tab-panic's backend event pump (fires once on the
	// next BackendEventLine).
	var panickedOnce atomic.Bool
	d.setTabEventHook("ws1", "tab-panic", func(ev BackendEvent) {
		if ev.Kind == BackendEventLine && panickedOnce.CompareAndSwap(false, true) {
			panic("simulated tab crash in backend pump")
		}
	})

	if err := panicStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_RawJson{
			RawJson: userMessageJSON("trigger backend event panic"),
		},
	}); err != nil {
		t.Fatalf("send to tab-panic: %v", err)
	}

	// Verify tab-panic surfaces a structured relay error event cleanly.
	_, errMsg := recvUntil(t, panicStream, 10*time.Second, "tab-panic error event", func(m *agentpb.AttachServerMessage) bool {
		re := m.GetRelayEvent()
		return re != nil && re.GetRelayType() == "error" && strings.Contains(re.GetReason(), "simulated tab crash in backend pump")
	})
	if errMsg.GetRelayEvent().GetReason() == "" {
		t.Fatalf("expected non-empty panic reason in error relay event")
	}

	// 2. Also inject a panic in tab-panic's Attach input boundary.
	var inputPanickedOnce atomic.Bool
	d.setTabAttachHook("ws1", "tab-panic", func(_ []byte) {
		if inputPanickedOnce.CompareAndSwap(false, true) {
			panic("simulated attach input panic")
		}
	})
	if err := panicStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_RawJson{
			RawJson: userMessageJSON("trigger attach input panic"),
		},
	}); err != nil {
		t.Fatalf("send input-panic to tab-panic: %v", err)
	}
	recvUntil(t, panicStream, 10*time.Second, "tab-panic input error event", func(m *agentpb.AttachServerMessage) bool {
		re := m.GetRelayEvent()
		return re != nil && re.GetRelayType() == "error" && strings.Contains(re.GetReason(), "simulated attach input panic")
	})

	tabPanicRec := d.getTab("ws1", "tab-panic")
	if tabPanicRec == nil || len(tabPanicRec.panicHistory()) < 2 {
		t.Fatalf("expected >=2 recorded panics on tab-panic, got %+v", tabPanicRec.panicHistory())
	}

	// 3. Prove sibling tab-sibling is completely unaffected and responsive!
	if err := siblingStream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_RawJson{
			RawJson: userMessageJSON("sibling still healthy"),
		},
	}); err != nil {
		t.Fatalf("send to tab-sibling: %v", err)
	}
	_, sibRes := recvUntil(t, siblingStream, 15*time.Second, "tab-sibling result", func(m *agentpb.AttachServerMessage) bool {
		return rawJSONType(m) == "result"
	})
	if sibRes.GetSeq() == 0 {
		t.Fatalf("expected non-zero seq from healthy sibling tab")
	}

	// 4. Prove daemon-level RPCs remain healthy.
	verResp, err := client.Version(ctx, &agentpb.VersionRequest{})
	if err != nil {
		t.Fatalf("Version RPC after tab panic: %v", err)
	}
	if verResp.GetProtocol() != Protocol {
		t.Fatalf("Protocol = %d, want %d", verResp.GetProtocol(), Protocol)
	}
	listResp, err := client.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: "ws1"})
	if err != nil {
		t.Fatalf("ListTabs after tab panic: %v", err)
	}
	if len(listResp.GetTabs()) != 2 {
		t.Fatalf("expected 2 tabs still listed, got %d", len(listResp.GetTabs()))
	}
}
