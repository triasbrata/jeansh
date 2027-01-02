package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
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
	t.Setenv("FAKE_ACP_STATE", filepath.Join(root, "fakeacpstate"))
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

func TestDaemonGRPCVersionAndWorkspaces(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	_, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	// 1. Version advertises daemon_grpc and probes backends.
	ver, err := client.Version(ctx, &agentpb.VersionRequest{})
	if err != nil {
		t.Fatalf("Version: %v", err)
	}
	if ver.GetProtocol() != Protocol {
		t.Fatalf("Protocol = %d, want %d", ver.GetProtocol(), Protocol)
	}
	if !slices.Contains(ver.GetFeatures(), "daemon_grpc") {
		t.Fatalf("Features = %v, want \"daemon_grpc\" included", ver.GetFeatures())
	}
	if len(ver.GetBackends()) == 0 {
		t.Fatalf("expected non-empty Backends in VersionResponse")
	}

	beResp, err := client.ListBackends(ctx, &agentpb.ListBackendsRequest{})
	if err != nil {
		t.Fatalf("ListBackends: %v", err)
	}
	if len(beResp.GetBackends()) == 0 {
		t.Fatalf("expected non-empty ListBackendsResponse")
	}

	// 2. GetWorkspaces on missing id returns NotFound.
	if _, err := client.GetWorkspaces(ctx, &agentpb.GetWorkspacesRequest{WorkspaceId: "missing-ws"}); status.Code(err) != codes.NotFound {
		t.Fatalf("GetWorkspaces(missing) err = %v, want NotFound", err)
	}

	// 3. PutWorkspaces creates a v2 workspace with optimistic lock "new".
	wsPayload, _ := json.Marshal(wsDoc{
		V:    2,
		ID:   "ws-alpha",
		Name: "Alpha Workspace",
		Projects: []wsProject{
			{
				ID:   "proj1",
				Name: "Project One",
				Path: workDir,
				Tabs: []wsTab{
					{ID: "tab1", Name: "Tab 1"},
				},
			},
		},
		By: "test-device",
	})
	prefsPayload, _ := json.Marshal(wsPrefs{
		DefaultWorkspace: "ws-alpha",
		Default:          map[string]string{"ws-alpha": "proj1"},
	})
	putResp, err := client.PutWorkspaces(ctx, &agentpb.WorkspacesPayload{
		Workspaces: []*agentpb.WorkspaceDocument{
			{
				Id:          "ws-alpha",
				IfUpdated:   "new",
				JsonPayload: wsPayload,
			},
		},
		PrefsJson: prefsPayload,
	})
	if err != nil {
		t.Fatalf("PutWorkspaces create: %v", err)
	}
	if putResp.GetConflict() || len(putResp.GetWorkspaces()) != 1 {
		t.Fatalf("unexpected PutWorkspaces create resp: %+v", putResp)
	}
	firstUpdated := putResp.GetWorkspaces()[0].GetUpdated()
	if firstUpdated == "" {
		t.Fatalf("expected non-empty stamped updated timestamp")
	}

	// 4. Optimistic lock conflict on stale precondition.
	conflictResp, err := client.PutWorkspaces(ctx, &agentpb.WorkspacesPayload{
		Workspaces: []*agentpb.WorkspaceDocument{
			{
				Id:          "ws-alpha",
				IfUpdated:   "new",
				JsonPayload: wsPayload,
			},
		},
	})
	if err != nil {
		t.Fatalf("PutWorkspaces conflict: %v", err)
	}
	if !conflictResp.GetConflict() || conflictResp.GetConflictUpdated() != firstUpdated {
		t.Fatalf("expected conflict with %q, got %+v", firstUpdated, conflictResp)
	}

	// 5. GetWorkspaces single & list.
	one, err := client.GetWorkspaces(ctx, &agentpb.GetWorkspacesRequest{WorkspaceId: "ws-alpha"})
	if err != nil {
		t.Fatalf("GetWorkspaces(ws-alpha): %v", err)
	}
	if len(one.GetWorkspaces()) != 1 || one.GetWorkspaces()[0].GetUpdated() != firstUpdated {
		t.Fatalf("unexpected single GetWorkspaces: %+v", one)
	}
	var gotPrefs wsPrefs
	if err := json.Unmarshal(one.GetPrefsJson(), &gotPrefs); err != nil {
		t.Fatalf("unmarshal prefs_json: %v", err)
	}
	if gotPrefs.DefaultWorkspace != "ws-alpha" || gotPrefs.Default["ws-alpha"] != "proj1" {
		t.Fatalf("unexpected prefs: %+v", gotPrefs)
	}

	all, err := client.GetWorkspaces(ctx, &agentpb.GetWorkspacesRequest{})
	if err != nil {
		t.Fatalf("GetWorkspaces(all): %v", err)
	}
	if len(all.GetWorkspaces()) != 1 || all.GetWorkspaces()[0].GetId() != "ws-alpha" {
		t.Fatalf("unexpected list GetWorkspaces: %+v", all)
	}
}

func TestDaemonGRPCSwitchBackend(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	_, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	if _, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws-sw",
		Tab:     "tab-sw",
		Cwd:     workDir,
		Backend: BackendClaude,
	}); err != nil {
		t.Fatalf("StartTab: %v", err)
	}

	swResp, err := client.SwitchBackend(ctx, &agentpb.SwitchBackendRequest{
		Ws:            "ws-sw",
		Tab:           "tab-sw",
		TargetBackend: BackendAgy,
		RequestId:     "sw-req-1",
		DeviceLabel:   "test-client",
	})
	if err != nil {
		t.Fatalf("SwitchBackend: %v", err)
	}
	if !swResp.GetSwitched() || swResp.GetFromBackend() != BackendClaude || swResp.GetToBackend() != BackendAgy {
		t.Fatalf("unexpected SwitchBackendResponse: %+v", swResp)
	}
	if swResp.GetCapabilities() == nil || swResp.GetCapabilities().GetBackend() != BackendAgy {
		t.Fatalf("expected agy capabilities, got %+v", swResp.GetCapabilities())
	}

	listResp, err := client.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: "ws-sw"})
	if err != nil {
		t.Fatalf("ListTabs: %v", err)
	}
	if len(listResp.GetTabs()) != 1 || listResp.GetTabs()[0].GetBackend() != BackendAgy {
		t.Fatalf("expected tab backend=%s after switch, got %+v", BackendAgy, listResp.GetTabs())
	}
}

func TestDaemonGRPCHistorySearchPrompts(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	_, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	// Start a tab and run one turn so ledger.jsonl is populated.
	startResp, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws-hist",
		Tab:     "tab-hist",
		Cwd:     workDir,
		Backend: BackendClaude,
		Name:    "History Tab",
	})
	if err != nil {
		t.Fatalf("StartTab: %v", err)
	}
	sid := startResp.GetSession()

	streamCtx, streamCancel := context.WithCancel(ctx)
	stream, err := client.Attach(streamCtx)
	if err != nil {
		streamCancel()
		t.Fatalf("Attach: %v", err)
	}
	if err := stream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Hello{
			Hello: &agentpb.AttachHello{Ws: "ws-hist", Tab: "tab-hist", DeviceLabel: "hist-client"},
		},
	}); err != nil {
		streamCancel()
		t.Fatalf("Attach hello: %v", err)
	}
	recvUntil(t, stream, 10*time.Second, "live", func(m *agentpb.AttachServerMessage) bool {
		return isRelayType(m, "live")
	})
	needle := "unique_daemon_history_needle_7731"
	if err := stream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_RawJson{
			RawJson: userMessageJSON("SAY " + needle),
		},
	}); err != nil {
		streamCancel()
		t.Fatalf("Attach send: %v", err)
	}
	recvUntil(t, stream, 15*time.Second, "result", func(m *agentpb.AttachServerMessage) bool {
		return rawJSONType(m) == "result"
	})
	streamCancel()

	// 1. GetHistory (open + prompts).
	histResp, err := client.GetHistory(ctx, &agentpb.GetHistoryRequest{
		Ws:   "ws-hist",
		Tab:  "tab-hist",
		Verb: "open",
		Tail: 20,
	})
	if err != nil {
		t.Fatalf("GetHistory(open): %v", err)
	}
	if histResp.GetSession() != sid {
		t.Fatalf("GetHistory session = %q, want %q", histResp.GetSession(), sid)
	}
	if len(histResp.GetEntriesJson()) == 0 {
		t.Fatalf("expected non-empty history entries")
	}
	foundNeedle := false
	for _, entry := range histResp.GetEntriesJson() {
		if strings.Contains(string(entry), needle) {
			foundNeedle = true
			break
		}
	}
	if !foundNeedle {
		t.Fatalf("GetHistory(open) entries did not contain %q", needle)
	}

	histPrompts, err := client.GetHistory(ctx, &agentpb.GetHistoryRequest{
		Ws:   "ws-hist",
		Tab:  "tab-hist",
		Verb: "prompts",
	})
	if err != nil {
		t.Fatalf("GetHistory(prompts): %v", err)
	}
	if !strings.Contains(string(histPrompts.GetMetaJson()), needle) {
		t.Fatalf("GetHistory(prompts) meta did not contain %q: %s", needle, string(histPrompts.GetMetaJson()))
	}

	// 2. Put workspace referencing this tab+session, then test Search RPC.
	wsBody, _ := json.Marshal(wsDoc{
		V:    2,
		ID:   "ws-hist",
		Name: "History Workspace",
		Projects: []wsProject{
			{
				ID:   "p1",
				Name: "HistProj",
				Path: workDir,
				Tabs: []wsTab{
					{ID: "tab-hist", Name: "History Tab", Session: &sid},
				},
			},
		},
	})
	if _, err := client.PutWorkspaces(ctx, &agentpb.WorkspacesPayload{
		Workspaces: []*agentpb.WorkspaceDocument{{Id: "ws-hist", JsonPayload: wsBody}},
	}); err != nil {
		t.Fatalf("PutWorkspaces: %v", err)
	}

	searchResp, err := client.Search(ctx, &agentpb.SearchRequest{
		Ws:    "ws-hist",
		Query: "History Tab",
		Limit: 10,
	})
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(searchResp.GetHits()) == 0 {
		t.Fatalf("expected at least 1 search hit for tab metadata")
	}

	// 3. ListPrompts RPC: seed a past session into meta.json + ledger.jsonl and verify.
	pastSID := "11111111-1111-4111-8111-111111111111"
	dir := agentDir("ws-hist", "tab-hist")
	if _, err := client.StopTab(ctx, &agentpb.StopTabRequest{Ws: "ws-hist", Tab: "tab-hist"}); err != nil {
		t.Fatalf("StopTab: %v", err)
	}
	m, err := readMeta(dir)
	if err != nil {
		t.Fatalf("readMeta: %v", err)
	}
	m.Past = append(m.Past, pastSID)
	mb, _ := json.Marshal(m)
	if err := writeFileAtomic(filepath.Join(dir, "meta.json"), mb); err != nil {
		t.Fatalf("write meta.json: %v", err)
	}
	pastLine, _ := json.Marshal(map[string]any{
		"session_id": pastSID,
		"type":       "user",
		"uuid":       "22222222-2222-4222-8222-222222222222",
		"message": map[string]any{
			"role":    "user",
			"content": "prior session prompt text",
		},
	})
	f, err := os.OpenFile(ledgerPath(dir), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		t.Fatalf("open ledger.jsonl: %v", err)
	}
	_, _ = f.Write(append(pastLine, '\n'))
	_ = f.Close()

	promptsResp, err := client.ListPrompts(ctx, &agentpb.ListPromptsRequest{
		Ws:  "ws-hist",
		Tab: "tab-hist",
	})
	if err != nil {
		t.Fatalf("ListPrompts: %v", err)
	}
	if !slices.Contains(promptsResp.GetPrompts(), "prior session prompt text") {
		t.Fatalf("ListPrompts = %v, want \"prior session prompt text\"", promptsResp.GetPrompts())
	}
}

func TestDaemonGRPCOutbox(t *testing.T) {
	_, sockPath := setupDaemonTestEnv(t)
	_, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	// Empty initially.
	list0, err := client.OutboxList(ctx, &agentpb.OutboxListRequest{Ws: "ws-ob", Tab: "tab-ob"})
	if err != nil {
		t.Fatalf("OutboxList(empty): %v", err)
	}
	if len(list0.GetItems()) != 0 {
		t.Fatalf("expected 0 outbox items, got %d", len(list0.GetItems()))
	}

	// Add two items.
	add1, err := client.OutboxAdd(ctx, &agentpb.OutboxAddRequest{
		Ws:              "ws-ob",
		Tab:             "tab-ob",
		Text:            "first queued message",
		DeviceLabel:     "macbook",
		AttachmentsJson: []byte(`[{"name":"note.txt"}]`),
	})
	if err != nil {
		t.Fatalf("OutboxAdd 1: %v", err)
	}
	if add1.GetItem().GetId() == "" || add1.GetItem().GetText() != "first queued message" {
		t.Fatalf("unexpected add1: %+v", add1)
	}
	add2, err := client.OutboxAdd(ctx, &agentpb.OutboxAddRequest{
		Ws:          "ws-ob",
		Tab:         "tab-ob",
		Text:        "second queued message",
		DeviceLabel: "iphone",
	})
	if err != nil {
		t.Fatalf("OutboxAdd 2: %v", err)
	}

	// Verify on-disk outbox.json structure.
	raw, err := os.ReadFile(daemonOutboxPath("ws-ob", "tab-ob"))
	if err != nil {
		t.Fatalf("read outbox.json: %v", err)
	}
	if !strings.Contains(string(raw), `"created_at"`) || !strings.Contains(string(raw), `"by":"macbook"`) {
		t.Fatalf("unexpected outbox.json contents: %s", string(raw))
	}

	// Edit first item.
	edit1, err := client.OutboxEdit(ctx, &agentpb.OutboxEditRequest{
		Ws:   "ws-ob",
		Tab:  "tab-ob",
		Id:   add1.GetItem().GetId(),
		Text: "edited first message",
	})
	if err != nil {
		t.Fatalf("OutboxEdit: %v", err)
	}
	if edit1.GetItem().GetText() != "edited first message" {
		t.Fatalf("unexpected edit1: %+v", edit1)
	}

	// Edit non-existent returns NotFound.
	if _, err := client.OutboxEdit(ctx, &agentpb.OutboxEditRequest{
		Ws:   "ws-ob",
		Tab:  "tab-ob",
		Id:   "does-not-exist",
		Text: "nope",
	}); status.Code(err) != codes.NotFound {
		t.Fatalf("OutboxEdit(missing) err = %v, want NotFound", err)
	}

	// Remove first item.
	rm1, err := client.OutboxRemove(ctx, &agentpb.OutboxRemoveRequest{
		Ws:  "ws-ob",
		Tab: "tab-ob",
		Id:  add1.GetItem().GetId(),
	})
	if err != nil || !rm1.GetRemoved() {
		t.Fatalf("OutboxRemove 1: resp=%+v err=%v", rm1, err)
	}
	rmAgain, err := client.OutboxRemove(ctx, &agentpb.OutboxRemoveRequest{
		Ws:  "ws-ob",
		Tab: "tab-ob",
		Id:  add1.GetItem().GetId(),
	})
	if err != nil || rmAgain.GetRemoved() {
		t.Fatalf("OutboxRemove(again): resp=%+v err=%v", rmAgain, err)
	}

	// List should contain only item 2.
	list1, err := client.OutboxList(ctx, &agentpb.OutboxListRequest{Ws: "ws-ob", Tab: "tab-ob"})
	if err != nil {
		t.Fatalf("OutboxList(after): %v", err)
	}
	if len(list1.GetItems()) != 1 || list1.GetItems()[0].GetId() != add2.GetItem().GetId() {
		t.Fatalf("unexpected OutboxList after remove: %+v", list1.GetItems())
	}
}

func TestDaemonGRPCDbBridge(t *testing.T) {
	_, sockPath := setupDaemonTestEnv(t)
	_, client := startTestDaemon(t, sockPath)

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	streamCtx, streamCancel := context.WithCancel(ctx)
	stream, err := client.DbBridge(streamCtx)
	if err != nil {
		streamCancel()
		t.Fatalf("DbBridge: %v", err)
	}

	helloPayload, _ := json.Marshal(map[string]any{
		"t":      "hello",
		"v":      dbProtocol,
		"device": "test-laptop",
		"connections": []map[string]any{
			{"fp": "fp-1234", "name": "local-pg", "engine": "postgres"},
		},
	})
	if err := stream.Send(&agentpb.DbBridgeFrame{
		Type:        "hello",
		Device:      "test-laptop",
		JsonPayload: helloPayload,
	}); err != nil {
		streamCancel()
		t.Fatalf("DbBridge send hello: %v", err)
	}

	welcome, err := stream.Recv()
	if err != nil {
		streamCancel()
		t.Fatalf("DbBridge recv welcome: %v", err)
	}
	if welcome.GetType() != "welcome" {
		streamCancel()
		t.Fatalf("welcome type = %q, want \"welcome\" (payload=%s)", welcome.GetType(), string(welcome.GetJsonPayload()))
	}

	// Find the bridge socket created under dbBridgeDir() and connect as mcp-db.
	// dialBridge chdirs into dbBridgeDir() to stay under the 104-byte Unix
	// socket path limit, so restore the test process working directory right after.
	socks := bridgeSockets()
	if len(socks) != 1 {
		streamCancel()
		t.Fatalf("expected 1 db bridge socket, got %v", socks)
	}
	origWD, _ := os.Getwd()
	mcpConn, err := dialBridge(socks[0])
	if origWD != "" {
		_ = os.Chdir(origWD)
	}
	if err != nil {
		streamCancel()
		t.Fatalf("dialBridge: %v", err)
	}
	defer mcpConn.Close()
	mcpReader := bufio.NewReader(mcpConn)

	// First line on mcp-db connection is bridgeState.
	stateLine, err := mcpReader.ReadBytes('\n')
	if err != nil {
		streamCancel()
		t.Fatalf("read bridge state: %v", err)
	}
	if !strings.Contains(string(stateLine), `"device":"test-laptop"`) {
		streamCancel()
		t.Fatalf("unexpected bridge state: %s", string(stateLine))
	}

	// mcp-db sends a check request -> gRPC client receives it and replies.
	if _, err := mcpConn.Write([]byte(`{"t":"check","id":"chk-1","fp":"fp-1234"}` + "\n")); err != nil {
		streamCancel()
		t.Fatalf("mcp write check: %v", err)
	}
	reqFrame, err := stream.Recv()
	if err != nil {
		streamCancel()
		t.Fatalf("DbBridge recv check: %v", err)
	}
	if reqFrame.GetType() != "check" || reqFrame.GetId() != "chk-1" {
		streamCancel()
		t.Fatalf("unexpected check frame: %+v", reqFrame)
	}

	replyPayload := []byte(`{"t":"checked","id":"chk-1","ok":true}`)
	if err := stream.Send(&agentpb.DbBridgeFrame{
		Id:          "chk-1",
		Type:        "checked",
		JsonPayload: replyPayload,
	}); err != nil {
		streamCancel()
		t.Fatalf("DbBridge send checked: %v", err)
	}

	replyLine, err := mcpReader.ReadBytes('\n')
	if err != nil {
		streamCancel()
		t.Fatalf("mcp read reply: %v", err)
	}
	if !strings.Contains(string(replyLine), `"t":"checked"`) || !strings.Contains(string(replyLine), `"id":"chk-1"`) {
		streamCancel()
		t.Fatalf("unexpected mcp reply: %s", string(replyLine))
	}

	// Close stream and verify bridge socket is cleaned up.
	_ = mcpConn.Close()
	_ = stream.CloseSend()
	streamCancel()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if len(bridgeSockets()) == 0 {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatalf("bridge socket was not cleaned up after stream close: %v", bridgeSockets())
}

func TestDaemonCLIShims(t *testing.T) {
	workDir, _ := setupDaemonTestEnv(t)
	// Start the daemon on the default socket path for this isolated HOME so CLI
	// commands auto-detect daemon.sock without any extra flags.
	sockPath := defaultDaemonSocketPath()
	_, client := startTestDaemon(t, sockPath)

	runCLI := func(stdin []byte, args ...string) (string, int) {
		t.Helper()
		cmd := exec.Command(agentBin, args...)
		cmd.Env = os.Environ()
		if stdin != nil {
			cmd.Stdin = bytes.NewReader(stdin)
		}
		var out bytes.Buffer
		cmd.Stdout = &out
		cmd.Stderr = &out
		err := cmd.Run()
		code := 0
		if err != nil {
			var ee *exec.ExitError
			if errors.As(err, &ee) {
				code = ee.ExitCode()
			} else {
				t.Fatalf("exec %v: %v", args, err)
			}
		}
		return out.String(), code
	}

	// 1. ws put / get / list route through daemon.sock.
	wsBody, _ := json.Marshal(wsDoc{
		V:    2,
		ID:   "ws-cli",
		Name: "CLI Workspace",
		Projects: []wsProject{
			{ID: "p1", Name: "P1", Path: workDir, Tabs: []wsTab{}},
		},
	})
	putOut, code := runCLI(wsBody, "ws", "put", "ws-cli", "--if-updated", "new")
	if code != 0 {
		t.Fatalf("ws put exit %d: %s", code, putOut)
	}
	getOut, code := runCLI(nil, "ws", "get", "ws-cli")
	if code != 0 || !strings.Contains(getOut, `"CLI Workspace"`) {
		t.Fatalf("ws get exit %d: %s", code, getOut)
	}
	listWSOut, code := runCLI(nil, "ws", "list")
	if code != 0 || !strings.Contains(listWSOut, `"ws-cli"`) {
		t.Fatalf("ws list exit %d: %s", code, listWSOut)
	}

	// 2. start routes through daemon.sock (tab is supervised inside our daemon PID!).
	startOut, code := runCLI(nil, "start", "--ws", "ws-cli", "--tab", "tab-cli", "--cwd", workDir, "--backend", BackendClaude)
	if code != 0 {
		t.Fatalf("start exit %d: %s", code, startOut)
	}
	var startJSON struct {
		SessionID  string `json:"session_id"`
		Agent      string `json:"agent"`
		WasRunning bool   `json:"was_running"`
	}
	if err := json.Unmarshal([]byte(startOut), &startJSON); err != nil {
		t.Fatalf("parse start output %q: %v", startOut, err)
	}
	if startJSON.Agent != "ws-cli/tab-cli" || startJSON.SessionID == "" || startJSON.WasRunning {
		t.Fatalf("unexpected start JSON: %+v", startJSON)
	}

	// Confirm the daemon owns the tab directly via gRPC ListTabs!
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	tabsResp, err := client.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: "ws-cli"})
	if err != nil {
		t.Fatalf("gRPC ListTabs: %v", err)
	}
	if len(tabsResp.GetTabs()) != 1 || int(tabsResp.GetTabs()[0].GetPid()) != os.Getpid() {
		t.Fatalf("expected tab supervised by daemon PID %d, got %+v", os.Getpid(), tabsResp.GetTabs())
	}

	// 3. list routes through daemon.sock and returns backwards-compatible JSON.
	listOut, code := runCLI(nil, "list", "--ws", "ws-cli")
	if code != 0 {
		t.Fatalf("list exit %d: %s", code, listOut)
	}
	var listJSON struct {
		Agents []struct {
			Ws    string `json:"ws"`
			Tab   string `json:"tab"`
			Pid   int    `json:"pid"`
			Alive bool   `json:"alive"`
		} `json:"agents"`
	}
	if err := json.Unmarshal([]byte(listOut), &listJSON); err != nil {
		t.Fatalf("parse list output %q: %v", listOut, err)
	}
	if len(listJSON.Agents) != 1 || !listJSON.Agents[0].Alive || listJSON.Agents[0].Pid != os.Getpid() {
		t.Fatalf("unexpected list JSON: %+v", listJSON)
	}

	// 4. attach routes through daemon.sock, exchanges a turn, and detaches cleanly on stdin EOF.
	attachCmd := exec.Command(agentBin, "attach", "--ws", "ws-cli", "--tab", "tab-cli", "--label", "cli-shim")
	attachCmd.Env = os.Environ()
	inPipe, err := attachCmd.StdinPipe()
	if err != nil {
		t.Fatalf("StdinPipe: %v", err)
	}
	outPipe, err := attachCmd.StdoutPipe()
	if err != nil {
		t.Fatalf("StdoutPipe: %v", err)
	}
	if err := attachCmd.Start(); err != nil {
		t.Fatalf("attach Start: %v", err)
	}

	br := bufio.NewReader(outPipe)
	waitLine := func(substr string) string {
		t.Helper()
		ch := make(chan string, 1)
		go func() {
			for {
				line, err := br.ReadString('\n')
				if strings.Contains(line, substr) {
					ch <- line
					return
				}
				if err != nil {
					ch <- ""
					return
				}
			}
		}()
		select {
		case got := <-ch:
			if got == "" {
				t.Fatalf("attach stdout closed before seeing %q", substr)
			}
			return got
		case <-time.After(15 * time.Second):
			t.Fatalf("timed out waiting for %q on attach stdout", substr)
			return ""
		}
	}

	waitLine(`"relay":"live"`)
	_, _ = inPipe.Write(append(userMessageJSON("hello via cli attach shim"), '\n'))
	waitLine(`"type":"result"`)
	_ = inPipe.Close()
	if err := attachCmd.Wait(); err != nil {
		t.Fatalf("attach Wait: %v", err)
	}

	// 5. stop routes through daemon.sock and stops the supervised tab.
	stopOut, code := runCLI(nil, "stop", "--ws", "ws-cli", "--tab", "tab-cli")
	if code != 0 {
		t.Fatalf("stop exit %d: %s", code, stopOut)
	}
	var stopJSON struct {
		Stopped  bool `json:"stopped"`
		WasAlive bool `json:"was_alive"`
	}
	if err := json.Unmarshal([]byte(stopOut), &stopJSON); err != nil {
		t.Fatalf("parse stop output %q: %v", stopOut, err)
	}
	if !stopJSON.Stopped || !stopJSON.WasAlive {
		t.Fatalf("unexpected stop JSON: %+v", stopJSON)
	}

	// 6. Explicit --daemon fails cleanly when pointed at a non-existent socket.
	missingSock := filepath.Join(t.TempDir(), "no-daemon.sock")
	failCmd := exec.Command(agentBin, "--daemon", "list")
	failCmd.Env = append(os.Environ(), "JEANSH_DAEMON_SOCK="+missingSock)
	if out, err := failCmd.CombinedOutput(); err == nil {
		t.Fatalf("expected --daemon list to fail when daemon is not running, got: %s", string(out))
	}
}

func TestDaemonLaunchAgentPlistGeneration(t *testing.T) {
	bin := `/Users/dev & test/bin/jeansh-agent`
	sock := `/Users/dev & test/.local/state/jeansh/daemon<1>.sock`
	logDir := `/Users/dev & test/.local/state/jeansh`

	plist := renderLaunchAgentPlist(bin, sock, logDir)

	// Verify well-formed XML via encoding/xml decoder.
	dec := xml.NewDecoder(strings.NewReader(plist))
	for {
		_, err := dec.Token()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			t.Fatalf("invalid plist XML: %v\n%s", err, plist)
		}
	}

	for _, want := range []string{
		`<key>Label</key>`,
		`<string>dev.triasbrata.wren-agent</string>`,
		`<key>RunAtLoad</key>`,
		`<key>KeepAlive</key>`,
		`<key>LimitLoadToSessionType</key>`,
		`<string>Aqua</string>`,
		`<string>/Users/dev &amp; test/bin/jeansh-agent</string>`,
		`<string>/Users/dev &amp; test/.local/state/jeansh/daemon&lt;1&gt;.sock</string>`,
		`<key>StandardOutPath</key>`,
		`<key>StandardErrorPath</key>`,
	} {
		if !strings.Contains(plist, want) {
			t.Fatalf("plist missing %q:\n%s", want, plist)
		}
	}
}

func TestDaemonSystemdUnitGeneration(t *testing.T) {
	bin := `/opt/wren "test"/bin/jeansh-agent`
	sock := `/home/user/.local/state/jeansh/100%/daemon.sock`

	unit := renderSystemdUnit(bin, sock)
	for _, want := range []string{
		"[Unit]",
		"[Service]",
		"Type=simple",
		`ExecStart="/opt/wren \"test\"/bin/jeansh-agent" daemon --sock "/home/user/.local/state/jeansh/100%%/daemon.sock"`,
		"Restart=on-failure",
		"KillMode=process",
		"[Install]",
		"WantedBy=default.target",
	} {
		if !strings.Contains(unit, want) {
			t.Fatalf("systemd unit missing %q:\n%s", want, unit)
		}
	}
}

func TestDaemonServiceLifecycleLaunchd(t *testing.T) {
	_, sockPath := setupDaemonTestEnv(t)
	fakeHome := t.TempDir()
	var (
		mu       sync.Mutex
		calls    []string
		live     *Daemon
		failBoot bool
	)
	stopLive := func() {
		mu.Lock()
		d := live
		live = nil
		mu.Unlock()
		if d != nil {
			_ = d.Close()
		}
	}
	t.Cleanup(stopLive)

	startLive := func() error {
		d, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
		if err != nil {
			return err
		}
		mu.Lock()
		live = d
		mu.Unlock()
		return nil
	}

	env := &daemonServiceEnv{
		goos:         "darwin",
		homeDir:      fakeHome,
		uid:          501,
		binaryPath:   "/usr/local/bin/jeansh-agent",
		sockPath:     sockPath,
		lockPath:     filepath.Join(filepath.Dir(sockPath), "daemon.lock"),
		logDir:       filepath.Dir(sockPath),
		stopTimeout:  5 * time.Second,
		startTimeout: 5 * time.Second,
		runCmd: func(ctx context.Context, name string, args ...string) ([]byte, error) {
			cmdLine := name + " " + strings.Join(args, " ")
			mu.Lock()
			calls = append(calls, cmdLine)
			shouldFailBoot := failBoot
			mu.Unlock()
			if name != "launchctl" || len(args) == 0 {
				return nil, fmt.Errorf("unexpected cmd: %s", cmdLine)
			}
			switch args[0] {
			case "bootout":
				stopLive()
				return nil, nil
			case "enable", "disable":
				return nil, nil
			case "bootstrap":
				if shouldFailBoot {
					return []byte("already loaded"), errors.New("exit status 5")
				}
				return nil, startLive()
			case "kickstart":
				stopLive()
				return nil, startLive()
			default:
				return nil, fmt.Errorf("unexpected launchctl subcommand: %v", args)
			}
		},
	}

	ctx := context.Background()

	// 1. Install writes plist to fakeHome (never real ~/Library/LaunchAgents) and bootstraps.
	inst, err := env.install(ctx)
	if err != nil {
		t.Fatalf("install(launchd): %v", err)
	}
	wantPlist := launchAgentPath(fakeHome)
	if !inst.Installed || inst.ServiceManager != serviceManagerLaunchd || inst.ServicePath != wantPlist {
		t.Fatalf("unexpected install result: %+v", inst)
	}
	rawPlist, err := os.ReadFile(wantPlist)
	if err != nil {
		t.Fatalf("read written plist: %v", err)
	}
	if !strings.Contains(string(rawPlist), "<string>Aqua</string>") {
		t.Fatalf("written plist missing Aqua session type:\n%s", string(rawPlist))
	}

	// 2. Status probes daemon.sock (Version + ListTabs) + lockfile.
	st := env.status(ctx)
	if !st.Running || !st.ServiceInstalled || st.ServicePath != wantPlist || st.ServiceManager != serviceManagerLaunchd || st.Socket != sockPath || st.Version == "" {
		t.Fatalf("unexpected status while running: %+v", st)
	}
	if st.Tabs == nil {
		t.Fatalf("expected non-nil tabs slice in status JSON")
	}

	// 3. Restart via bootstrap.
	rest, err := env.restart(ctx)
	if err != nil {
		t.Fatalf("restart(launchd bootstrap): %v", err)
	}
	if !rest.Restarted || !rest.WasRunning || rest.ServiceManager != serviceManagerLaunchd {
		t.Fatalf("unexpected restart result: %+v", rest)
	}

	// 4. Restart falls back to kickstart -k if bootstrap reports already loaded.
	mu.Lock()
	failBoot = true
	mu.Unlock()
	rest2, err := env.restart(ctx)
	if err != nil {
		t.Fatalf("restart(launchd kickstart fallback): %v", err)
	}
	if !rest2.Restarted || !rest2.WasRunning {
		t.Fatalf("unexpected kickstart restart result: %+v", rest2)
	}

	// 5. Stop cleanly stops the daemon and status reports running=false.
	stopRes, err := env.stop(ctx)
	if err != nil {
		t.Fatalf("stop(launchd): %v", err)
	}
	if !stopRes.Stopped || !stopRes.WasRunning {
		t.Fatalf("unexpected stop result: %+v", stopRes)
	}
	stStopped := env.status(ctx)
	if stStopped.Running || len(stStopped.Tabs) != 0 || !stStopped.ServiceInstalled {
		t.Fatalf("unexpected status after stop: %+v", stStopped)
	}

	// 6. Uninstall removes plist and reports service_installed=false.
	uninst, err := env.uninstall(ctx)
	if err != nil {
		t.Fatalf("uninstall(launchd): %v", err)
	}
	if !uninst.Uninstalled || uninst.ServicePath != wantPlist {
		t.Fatalf("unexpected uninstall result: %+v", uninst)
	}
	if _, err := os.Stat(wantPlist); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("expected plist %s removed after uninstall, got %v", wantPlist, err)
	}
	stUninstalled := env.status(ctx)
	if stUninstalled.ServiceInstalled {
		t.Fatalf("expected service_installed=false after uninstall: %+v", stUninstalled)
	}

	mu.Lock()
	recorded := strings.Join(calls, "\n")
	mu.Unlock()
	for _, wantCall := range []string{
		"launchctl bootout gui/501/dev.triasbrata.wren-agent",
		"launchctl bootstrap gui/501 " + wantPlist,
		"launchctl kickstart -k gui/501/dev.triasbrata.wren-agent",
	} {
		if !strings.Contains(recorded, wantCall) {
			t.Fatalf("expected call %q in:\n%s", wantCall, recorded)
		}
	}
}

func TestDaemonServiceLifecycleSystemdAndDetachedFallback(t *testing.T) {
	t.Run("systemd_user", func(t *testing.T) {
		_, sockPath := setupDaemonTestEnv(t)
		fakeHome := t.TempDir()
		var (
			mu    sync.Mutex
			calls []string
			live  *Daemon
		)
		stopLive := func() {
			mu.Lock()
			d := live
			live = nil
			mu.Unlock()
			if d != nil {
				_ = d.Close()
			}
		}
		t.Cleanup(stopLive)

		startLive := func() error {
			d, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
			if err != nil {
				return err
			}
			mu.Lock()
			live = d
			mu.Unlock()
			return nil
		}

		env := &daemonServiceEnv{
			goos:         "linux",
			homeDir:      fakeHome,
			binaryPath:   "/usr/local/bin/jeansh-agent",
			sockPath:     sockPath,
			lockPath:     filepath.Join(filepath.Dir(sockPath), "daemon.lock"),
			logDir:       filepath.Dir(sockPath),
			stopTimeout:  5 * time.Second,
			startTimeout: 5 * time.Second,
			lookPath: func(file string) (string, error) {
				if file == "systemctl" {
					return "/usr/bin/systemctl", nil
				}
				return "", exec.ErrNotFound
			},
			runCmd: func(ctx context.Context, name string, args ...string) ([]byte, error) {
				cmdLine := name + " " + strings.Join(args, " ")
				mu.Lock()
				calls = append(calls, cmdLine)
				mu.Unlock()
				if name != "systemctl" || len(args) < 2 || args[0] != "--user" {
					return nil, fmt.Errorf("unexpected cmd: %s", cmdLine)
				}
				switch args[1] {
				case "show-environment", "daemon-reload", "enable":
					return nil, nil
				case "disable":
					stopLive()
					return nil, nil
				case "stop":
					stopLive()
					return nil, nil
				case "restart", "start":
					stopLive()
					return nil, startLive()
				default:
					return nil, fmt.Errorf("unexpected systemctl args: %v", args)
				}
			},
		}

		ctx := context.Background()
		inst, err := env.install(ctx)
		if err != nil {
			t.Fatalf("install(systemd): %v", err)
		}
		wantUnit := systemdUnitPath(fakeHome)
		if !inst.Installed || inst.ServiceManager != serviceManagerSystemd || inst.ServicePath != wantUnit || inst.Fallback {
			t.Fatalf("unexpected systemd install result: %+v", inst)
		}
		if _, err := os.Stat(wantUnit); err != nil {
			t.Fatalf("stat systemd unit: %v", err)
		}

		st := env.status(ctx)
		if !st.Running || !st.ServiceInstalled || st.ServiceManager != serviceManagerSystemd {
			t.Fatalf("unexpected systemd status: %+v", st)
		}

		rest, err := env.restart(ctx)
		if err != nil {
			t.Fatalf("restart(systemd): %v", err)
		}
		if !rest.Restarted || !rest.WasRunning || rest.ServiceManager != serviceManagerSystemd {
			t.Fatalf("unexpected systemd restart: %+v", rest)
		}

		stopRes, err := env.stop(ctx)
		if err != nil {
			t.Fatalf("stop(systemd): %v", err)
		}
		if !stopRes.Stopped || !stopRes.WasRunning {
			t.Fatalf("unexpected systemd stop: %+v", stopRes)
		}

		uninst, err := env.uninstall(ctx)
		if err != nil {
			t.Fatalf("uninstall(systemd): %v", err)
		}
		if !uninst.Uninstalled || uninst.ServicePath != wantUnit {
			t.Fatalf("unexpected systemd uninstall: %+v", uninst)
		}
		if _, err := os.Stat(wantUnit); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("expected systemd unit %s removed, got %v", wantUnit, err)
		}
		if env.status(ctx).ServiceInstalled {
			t.Fatalf("expected service_installed=false after systemd uninstall")
		}

		mu.Lock()
		recorded := strings.Join(calls, "\n")
		mu.Unlock()
		for _, want := range []string{
			"systemctl --user daemon-reload",
			"systemctl --user enable wren-agent.service",
			"systemctl --user restart wren-agent.service",
			"systemctl --user stop wren-agent.service",
		} {
			if !strings.Contains(recorded, want) {
				t.Fatalf("expected %q in:\n%s", want, recorded)
			}
		}
	})

	t.Run("linux_detached_fallback", func(t *testing.T) {
		_, sockPath := setupDaemonTestEnv(t)
		fakeHome := t.TempDir()
		var (
			mu            sync.Mutex
			live          *Daemon
			detachedCount int
			termCount     int
		)
		stopLive := func() {
			mu.Lock()
			d := live
			live = nil
			mu.Unlock()
			if d != nil {
				_ = d.Close()
			}
		}
		t.Cleanup(stopLive)

		env := &daemonServiceEnv{
			goos:         "linux",
			homeDir:      fakeHome,
			binaryPath:   "/usr/local/bin/jeansh-agent",
			sockPath:     sockPath,
			lockPath:     filepath.Join(filepath.Dir(sockPath), "daemon.lock"),
			logDir:       filepath.Dir(sockPath),
			stopTimeout:  5 * time.Second,
			startTimeout: 5 * time.Second,
			lookPath: func(file string) (string, error) {
				return "/usr/bin/systemctl", nil
			},
			runCmd: func(ctx context.Context, name string, args ...string) ([]byte, error) {
				// Simulate container/WSL where systemd --user bus is unavailable.
				return []byte("Failed to connect to bus: No such file or directory"), errors.New("exit status 1")
			},
			startDetached: func(bin, sock string) error {
				d, err := StartDaemon(DaemonConfig{SocketPath: sock})
				if err != nil {
					return err
				}
				mu.Lock()
				live = d
				detachedCount++
				mu.Unlock()
				return nil
			},
			signalTerm: func(pid int) error {
				mu.Lock()
				termCount++
				mu.Unlock()
				go stopLive()
				return nil
			},
		}

		ctx := context.Background()
		if got := env.detectServiceManager(ctx); got != serviceManagerDetached {
			t.Fatalf("detectServiceManager = %q, want %q", got, serviceManagerDetached)
		}

		inst, err := env.install(ctx)
		if err != nil {
			t.Fatalf("install(detached fallback): %v", err)
		}
		if !inst.Installed || !inst.Fallback || inst.ServiceManager != serviceManagerDetached {
			t.Fatalf("unexpected fallback install result: %+v", inst)
		}

		st := env.status(ctx)
		if !st.Running || st.ServiceManager != serviceManagerDetached {
			t.Fatalf("unexpected fallback status: %+v", st)
		}

		rest, err := env.restart(ctx)
		if err != nil {
			t.Fatalf("restart(detached fallback): %v", err)
		}
		if !rest.Restarted || !rest.WasRunning || rest.ServiceManager != serviceManagerDetached {
			t.Fatalf("unexpected fallback restart: %+v", rest)
		}

		stopRes, err := env.stop(ctx)
		if err != nil {
			t.Fatalf("stop(detached fallback): %v", err)
		}
		if !stopRes.Stopped || !stopRes.WasRunning {
			t.Fatalf("unexpected fallback stop: %+v", stopRes)
		}

		mu.Lock()
		dc, tc := detachedCount, termCount
		mu.Unlock()
		if dc != 2 || tc != 2 {
			t.Fatalf("expected detachedCount=2 termCount=2, got detached=%d term=%d", dc, tc)
		}
	})
}

func TestDaemonCLISubcommandStatus(t *testing.T) {
	_, sockPath := setupDaemonTestEnv(t)

	runStatus := func() daemonStatusResult {
		t.Helper()
		cmd := exec.Command(agentBin, "daemon", "status", "--sock", sockPath)
		cmd.Env = os.Environ()
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("daemon status failed: %v\n%s", err, string(out))
		}
		var res daemonStatusResult
		if err := json.Unmarshal(out, &res); err != nil {
			t.Fatalf("parse daemon status JSON %q: %v", string(out), err)
		}
		return res
	}

	// 1. Stopped daemon reports running=false and empty tabs slice.
	st0 := runStatus()
	if st0.Running || st0.Socket != sockPath || st0.ServiceManager == "" {
		t.Fatalf("unexpected stopped daemon status: %+v", st0)
	}

	// 2. Running daemon reports running=true, version, pid, socket, service_manager, tabs.
	_, _ = startTestDaemon(t, sockPath)
	st1 := runStatus()
	if !st1.Running || st1.Version == "" || st1.Socket != sockPath {
		t.Fatalf("unexpected running daemon status: %+v", st1)
	}
	if runtime.GOOS != "windows" && st1.PID != os.Getpid() {
		t.Fatalf("status PID = %d, want %d", st1.PID, os.Getpid())
	}

	// 3. Unknown daemon subcommand exits with usage code 2.
	bad := exec.Command(agentBin, "daemon", "bogus")
	bad.Env = os.Environ()
	if err := bad.Run(); err == nil {
		t.Fatalf("expected non-zero exit for unknown daemon subcommand")
	} else if ee, ok := err.(*exec.ExitError); !ok || ee.ExitCode() != 2 {
		t.Fatalf("expected exit code 2 for unknown daemon subcommand, got %v", err)
	}
}

func countLedgerMatches(t *testing.T, dir, substr string) (matches int, total int) {
	t.Helper()
	entries, err := readLedgerAfter(dir, 0)
	if err != nil {
		t.Fatalf("readLedgerAfter(%s): %v", dir, err)
	}
	var prevSeq int64
	for _, e := range entries {
		if e.Seq <= prevSeq {
			t.Fatalf("ledger seq not strictly monotonic in %s: prev=%d cur=%d", dir, prevSeq, e.Seq)
		}
		prevSeq = e.Seq
		raw, _ := json.Marshal(e)
		if strings.Contains(string(raw), substr) {
			matches++
		}
	}
	return matches, len(entries)
}

func TestDaemonRestartReconnectZeroDuplicateTurns(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)

	// ---- Phase 1: Start Daemon 1, start claude & agy tabs, run Turn 1 ------
	d1, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("StartDaemon 1: %v", err)
	}
	conn1, err := DialUnixGRPC(d1.SocketPath())
	if err != nil {
		_ = d1.Close()
		t.Fatalf("DialUnixGRPC 1: %v", err)
	}
	client1 := agentpb.NewAgentDaemonClient(conn1)

	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()

	claudeStart, err := client1.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws-restart",
		Tab:     "tab-claude",
		Cwd:     workDir,
		Backend: BackendClaude,
		Name:    "Claude Restart Tab",
	})
	if err != nil {
		_ = conn1.Close()
		_ = d1.Close()
		t.Fatalf("StartTab claude: %v", err)
	}
	agyStart, err := client1.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws-restart",
		Tab:     "tab-agy",
		Cwd:     workDir,
		Backend: BackendAgy,
		Name:    "Agy Restart Tab",
	})
	if err != nil {
		_ = conn1.Close()
		_ = d1.Close()
		t.Fatalf("StartTab agy: %v", err)
	}

	runTurn := func(client agentpb.AgentDaemonClient, tab string, fromSeq uint64, prompt string) (uint64, []*agentpb.AttachServerMessage) {
		t.Helper()
		sctx, scancel := context.WithCancel(ctx)
		defer scancel()
		stream, err := client.Attach(sctx)
		if err != nil {
			t.Fatalf("Attach %s: %v", tab, err)
		}
		if err := stream.Send(&agentpb.AttachClientMessage{
			Payload: &agentpb.AttachClientMessage_Hello{
				Hello: &agentpb.AttachHello{
					Ws:          "ws-restart",
					Tab:         tab,
					FromSeq:     fromSeq,
					DeviceLabel: "restart-test",
					Protocol:    Protocol,
				},
			},
		}); err != nil {
			t.Fatalf("Attach hello %s: %v", tab, err)
		}
		replayed, _ := recvUntil(t, stream, 15*time.Second, tab+" live", func(m *agentpb.AttachServerMessage) bool {
			return isRelayType(m, "live")
		})
		if err := stream.Send(&agentpb.AttachClientMessage{
			Payload: &agentpb.AttachClientMessage_RawJson{
				RawJson: userMessageJSON(prompt),
			},
		}); err != nil {
			t.Fatalf("Attach send %s: %v", tab, err)
		}
		_, res := recvUntil(t, stream, 15*time.Second, tab+" result", func(m *agentpb.AttachServerMessage) bool {
			return rawJSONType(m) == "result"
		})
		return res.GetSeq(), replayed
	}

	const (
		turn1Claude = "SAY turn1_claude_unique_9101"
		turn1Agy    = "SAY turn1_agy_unique_9202"
		turn2Claude = "SAY turn2_claude_unique_9303"
		turn2Agy    = "SAY turn2_agy_unique_9404"
	)

	claudeSeq1, _ := runTurn(client1, "tab-claude", 0, turn1Claude)
	agySeq1, _ := runTurn(client1, "tab-agy", 0, turn1Agy)
	if claudeSeq1 == 0 || agySeq1 == 0 {
		t.Fatalf("expected non-zero turn1 seqs, got claude=%d agy=%d", claudeSeq1, agySeq1)
	}

	claudeDir := agentDir("ws-restart", "tab-claude")
	agyDir := agentDir("ws-restart", "tab-agy")
	if m, _ := countLedgerMatches(t, claudeDir, "turn1_claude_unique_9101"); m == 0 {
		t.Fatalf("expected turn1 claude in ledger.jsonl before shutdown")
	}
	if m, _ := countLedgerMatches(t, agyDir, "turn1_agy_unique_9202"); m == 0 {
		t.Fatalf("expected turn1 agy in ledger.jsonl before shutdown")
	}

	// ---- Phase 2: Gracefully shut down Daemon 1 ----------------------------
	_ = conn1.Close()
	shutCtx, shutCancel := context.WithTimeout(context.Background(), 15*time.Second)
	if err := d1.Shutdown(shutCtx); err != nil {
		shutCancel()
		t.Fatalf("d1.Shutdown: %v", err)
	}
	shutCancel()

	// Verify daemon_tabs.json was persisted with both active tabs.
	handoffPath := filepath.Join(filepath.Dir(sockPath), daemonHandoffFile)
	handoff := loadDaemonHandoff(handoffPath)
	if len(handoff) != 2 {
		t.Fatalf("expected 2 handoff tabs in %s, got %d (%+v)", handoffPath, len(handoff), handoff)
	}

	// ---- Phase 3: Start Daemon 2 & transparently resume on reconnect -------
	_, client2 := startTestDaemon(t, sockPath)

	// 3a. Claude tab: reconnect directly via Attach(from_seq = claudeSeq1+1)
	// WITHOUT calling StartTab first -> must transparently resume via --resume!
	claudeSeq2, claudeReplayAfterRestart := runTurn(client2, "tab-claude", claudeSeq1+1, turn2Claude)
	if claudeSeq2 <= claudeSeq1 {
		t.Fatalf("expected claude turn2 seq > %d, got %d", claudeSeq1, claudeSeq2)
	}
	for _, m := range claudeReplayAfterRestart {
		if strings.Contains(string(m.GetRawJson()), "turn1_claude_unique_9101") {
			t.Fatalf("claude replayed turn 1 after restart with from_seq=%d: %s", claudeSeq1+1, string(m.GetRawJson()))
		}
	}

	// 3b. Agy tab: reconnect via StartTab (with empty Resume!) + Attach(from_seq = agySeq1+1)
	// -> must transparently resume via session/load with replay suppression!
	agyResumed, err := client2.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:      "ws-restart",
		Tab:     "tab-agy",
		Cwd:     workDir,
		Backend: BackendAgy,
	})
	if err != nil {
		t.Fatalf("StartTab agy after restart: %v", err)
	}
	if agyResumed.GetSession() != agyStart.GetSession() {
		t.Fatalf("agy session changed across restart: got %q, want %q", agyResumed.GetSession(), agyStart.GetSession())
	}
	agySeq2, agyReplayAfterRestart := runTurn(client2, "tab-agy", agySeq1+1, turn2Agy)
	if agySeq2 <= agySeq1 {
		t.Fatalf("expected agy turn2 seq > %d, got %d", agySeq1, agySeq2)
	}
	for _, m := range agyReplayAfterRestart {
		if strings.Contains(string(m.GetRawJson()), "turn1_agy_unique_9202") {
			t.Fatalf("agy replayed turn 1 after restart with from_seq=%d: %s", agySeq1+1, string(m.GetRawJson()))
		}
	}

	// Verify claude also preserved its original session ID across restart.
	listResp, err := client2.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: "ws-restart"})
	if err != nil {
		t.Fatalf("ListTabs after restart: %v", err)
	}
	for _, ti := range listResp.GetTabs() {
		switch ti.GetTab() {
		case "tab-claude":
			if ti.GetSession() != claudeStart.GetSession() {
				t.Fatalf("claude session changed across restart: got %q, want %q", ti.GetSession(), claudeStart.GetSession())
			}
		case "tab-agy":
			if ti.GetSession() != agyStart.GetSession() {
				t.Fatalf("agy session changed across restart: got %q, want %q", ti.GetSession(), agyStart.GetSession())
			}
		}
	}

	// ---- Phase 4: Assert ZERO duplicate turns in ledger.jsonl & full replay -
	checkNoDupLedger := func(dir, needle1, needle2 string) {
		t.Helper()
		entries, err := readLedgerAfter(dir, 0)
		if err != nil {
			t.Fatalf("readLedgerAfter(%s): %v", dir, err)
		}
		var user1, user2 int
		var prevSeq int64
		for _, e := range entries {
			if e.Seq <= prevSeq {
				t.Fatalf("non-monotonic ledger seq in %s: prev=%d cur=%d", dir, prevSeq, e.Seq)
			}
			prevSeq = e.Seq
			if e.Type != "user" || e.Message == nil {
				continue
			}
			raw := string(e.Message.Content)
			if strings.Contains(raw, needle1) {
				user1++
			}
			if strings.Contains(raw, needle2) {
				user2++
			}
		}
		if user1 != 1 || user2 != 1 {
			t.Fatalf("duplicate or missing user turns in %s ledger: turn1=%d turn2=%d (want 1, 1)", dir, user1, user2)
		}
	}

	checkNoDupLedger(claudeDir, "turn1_claude_unique_9101", "turn2_claude_unique_9303")
	checkNoDupLedger(agyDir, "turn1_agy_unique_9202", "turn2_agy_unique_9404")

	// Full replay from seq=1 must also contain each user turn exactly once.
	checkNoDupReplay := func(tab, needle1, needle2 string) {
		t.Helper()
		sctx, scancel := context.WithCancel(ctx)
		defer scancel()
		stream, err := client2.Attach(sctx)
		if err != nil {
			t.Fatalf("full replay Attach %s: %v", tab, err)
		}
		if err := stream.Send(&agentpb.AttachClientMessage{
			Payload: &agentpb.AttachClientMessage_Hello{
				Hello: &agentpb.AttachHello{
					Ws:          "ws-restart",
					Tab:         tab,
					FromSeq:     1,
					DeviceLabel: "replay-check",
					Protocol:    Protocol,
				},
			},
		}); err != nil {
			t.Fatalf("full replay hello %s: %v", tab, err)
		}
		replayed, _ := recvUntil(t, stream, 15*time.Second, tab+" full replay live", func(m *agentpb.AttachServerMessage) bool {
			return isRelayType(m, "live")
		})
		var asst1, asst2, totalResults int
		for _, m := range replayed {
			switch rawJSONType(m) {
			case "assistant":
				s := string(m.GetRawJson())
				if strings.Contains(s, needle1) {
					asst1++
				}
				if strings.Contains(s, needle2) {
					asst2++
				}
			case "result":
				totalResults++
			}
		}
		if asst1 != 1 || asst2 != 1 || totalResults != 2 {
			t.Fatalf("duplicate or missing turns in %s replay: asst1=%d asst2=%d results=%d (want 1, 1, 2)", tab, asst1, asst2, totalResults)
		}
	}

	checkNoDupReplay("tab-claude", "turn1_claude_unique_9101", "turn2_claude_unique_9303")
	checkNoDupReplay("tab-agy", "turn1_agy_unique_9202", "turn2_agy_unique_9404")
}

func TestAttachPermissionResponseDefaultsUpdatedInput(t *testing.T) {
	msg := &agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_PermissionResponse{
			PermissionResponse: &agentpb.AttachPermissionResponse{
				RequestId: "acp-perm-1",
				Allow:     true,
				UpdatedPermissionsJson: []byte(`[
					{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash","ruleContent":"git:*"}]}
				]`),
			},
		},
	}
	line, ok := attachClientMessageToLine(msg)
	if !ok {
		t.Fatal("attachClientMessageToLine returned ok=false")
	}
	rules := sessionRules(line)
	if len(rules) != 1 || rules[0].String() != "Bash(git:*)" {
		t.Fatalf("sessionRules = %v; want [Bash(git:*)]", rules)
	}
}
