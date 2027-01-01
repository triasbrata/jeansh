package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
)

func shortTempSocketPath(t *testing.T, name string) string {
	t.Helper()
	// Keep the path short to stay well under macOS/BSD's 104-byte sun_path limit.
	dir, err := os.MkdirTemp("", "wren-grpc-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return filepath.Join(dir, "state", name)
}

func TestUnixGRPCServerPermissionsAndLifecycle(t *testing.T) {
	sockPath := shortTempSocketPath(t, "daemon.sock")

	srv, err := NewUnixGRPCServer(sockPath, nil)
	if err != nil {
		t.Fatalf("NewUnixGRPCServer: %v", err)
	}

	if srv.SocketPath() != sockPath {
		t.Fatalf("SocketPath() = %q, want %q", srv.SocketPath(), sockPath)
	}

	if runtime.GOOS != "windows" {
		info, err := os.Stat(sockPath)
		if err != nil {
			t.Fatalf("Stat socket: %v", err)
		}
		if got := info.Mode().Perm(); got != 0o600 {
			t.Fatalf("socket mode = %04o, want 0600", got)
		}
		dirInfo, err := os.Stat(filepath.Dir(sockPath))
		if err != nil {
			t.Fatalf("Stat socket parent dir: %v", err)
		}
		if got := dirInfo.Mode().Perm(); got != 0o700 {
			t.Fatalf("socket parent dir mode = %04o, want 0700", got)
		}
	}

	srv.GracefulStop()
	// Calling GracefulStop a second time must be a safe no-op.
	srv.GracefulStop()

	if _, err := os.Lstat(sockPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("socket still exists after GracefulStop: err=%v", err)
	}
}

func TestUnixGRPCServerStaleSocketCleanup(t *testing.T) {
	t.Run("dead unix socket", func(t *testing.T) {
		sockPath := shortTempSocketPath(t, "stale.sock")
		if err := os.MkdirAll(filepath.Dir(sockPath), 0o700); err != nil {
			t.Fatalf("MkdirAll: %v", err)
		}

		// Create a real Unix socket on disk and close it without unlinking so
		// it mimics a crashed daemon leaving a stale socket file behind.
		ln, err := net.Listen("unix", sockPath)
		if err != nil {
			t.Fatalf("Listen stale socket: %v", err)
		}
		if uln, ok := ln.(*net.UnixListener); ok {
			uln.SetUnlinkOnClose(false)
		}
		_ = ln.Close()

		if _, err := os.Lstat(sockPath); err != nil {
			t.Fatalf("expected stale socket file to exist: %v", err)
		}

		srv, err := NewUnixGRPCServer(sockPath, nil)
		if err != nil {
			t.Fatalf("NewUnixGRPCServer over stale socket: %v", err)
		}
		defer srv.GracefulStop()

		conn, err := DialUnixGRPC(sockPath)
		if err != nil {
			t.Fatalf("DialUnixGRPC: %v", err)
		}
		defer conn.Close()

		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		resp, err := agentpb.NewAgentDaemonClient(conn).Version(ctx, &agentpb.VersionRequest{})
		if err != nil {
			t.Fatalf("Version RPC after stale cleanup: %v", err)
		}
		if resp.Protocol != Protocol {
			t.Fatalf("Protocol = %d, want %d", resp.Protocol, Protocol)
		}
	})

	t.Run("stale regular file", func(t *testing.T) {
		sockPath := shortTempSocketPath(t, "leftover.sock")
		if err := os.MkdirAll(filepath.Dir(sockPath), 0o700); err != nil {
			t.Fatalf("MkdirAll: %v", err)
		}
		if err := os.WriteFile(sockPath, []byte("stale"), 0o600); err != nil {
			t.Fatalf("WriteFile: %v", err)
		}

		srv, err := NewUnixGRPCServer(sockPath, nil)
		if err != nil {
			t.Fatalf("NewUnixGRPCServer over leftover file: %v", err)
		}
		defer srv.GracefulStop()
	})
}

func TestUnixGRPCServerRejectsLiveSocket(t *testing.T) {
	sockPath := shortTempSocketPath(t, "live.sock")

	first, err := NewUnixGRPCServer(sockPath, nil)
	if err != nil {
		t.Fatalf("first NewUnixGRPCServer: %v", err)
	}
	defer first.GracefulStop()

	second, err := NewUnixGRPCServer(sockPath, nil)
	if err == nil {
		second.Stop()
		t.Fatalf("expected error when binding live socket, got nil")
	}
	if !errors.Is(err, ErrDaemonAlreadyRunning) {
		t.Fatalf("err = %v, want ErrDaemonAlreadyRunning", err)
	}

	// Verify the first server is still healthy and was not clobbered.
	conn, err := DialUnixGRPC(sockPath)
	if err != nil {
		t.Fatalf("DialUnixGRPC: %v", err)
	}
	defer conn.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	resp, err := agentpb.NewAgentDaemonClient(conn).Version(ctx, &agentpb.VersionRequest{})
	if err != nil {
		t.Fatalf("first server Version RPC failed: %v", err)
	}
	if resp.Protocol != Protocol {
		t.Fatalf("Protocol = %d, want %d", resp.Protocol, Protocol)
	}
}

func TestUnixGRPCVersionAndAttachRoundTrip(t *testing.T) {
	sockPath := shortTempSocketPath(t, "roundtrip.sock")

	srv, err := NewUnixGRPCServer(sockPath, nil)
	if err != nil {
		t.Fatalf("NewUnixGRPCServer: %v", err)
	}
	defer srv.GracefulStop()

	conn, err := DialUnixGRPC(sockPath)
	if err != nil {
		t.Fatalf("DialUnixGRPC: %v", err)
	}
	defer conn.Close()

	client := agentpb.NewAgentDaemonClient(conn)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	// 1. Unary Version RPC
	ver, err := client.Version(ctx, &agentpb.VersionRequest{})
	if err != nil {
		t.Fatalf("Version: %v", err)
	}
	wantVer, wantPre, _ := strings.Cut(Version, "-")
	if ver.Protocol != Protocol {
		t.Fatalf("Version.Protocol = %d, want %d", ver.Protocol, Protocol)
	}
	if ver.Version != wantVer || ver.Pre != wantPre {
		t.Fatalf("Version = (%q, %q), want (%q, %q)", ver.Version, ver.Pre, wantVer, wantPre)
	}
	if len(ver.Features) != len(features) {
		t.Fatalf("Features = %v, want %v", ver.Features, features)
	}

	// 2. Full-duplex bidirectional Attach stream
	stream, err := client.Attach(ctx)
	if err != nil {
		t.Fatalf("Attach: %v", err)
	}

	// Send Hello -> expect RelayEvent(ready)
	if err := stream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Hello{
			Hello: &agentpb.AttachHello{
				Ws:          "ws-1",
				Tab:         "tab-1",
				DeviceLabel: "go-test",
				Protocol:    Protocol,
			},
		},
	}); err != nil {
		t.Fatalf("Send Hello: %v", err)
	}
	helloResp, err := stream.Recv()
	if err != nil {
		t.Fatalf("Recv Hello: %v", err)
	}
	relay := helloResp.GetRelayEvent()
	if relay == nil || relay.RelayType != "ready" || relay.Reason != "ws-1/tab-1" {
		t.Fatalf("unexpected hello response: %v", helloResp)
	}

	// Send Ping -> expect Pong with same timestamp
	const pingTs = int64(1700000000123)
	if err := stream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Ping{
			Ping: &agentpb.AttachPing{TimestampMs: pingTs},
		},
	}); err != nil {
		t.Fatalf("Send Ping: %v", err)
	}
	pongResp, err := stream.Recv()
	if err != nil {
		t.Fatalf("Recv Pong: %v", err)
	}
	if pongResp.GetPong() == nil || pongResp.GetPong().TimestampMs != pingTs {
		t.Fatalf("unexpected pong response: %v", pongResp)
	}

	// Send multiple RawJson messages -> expect sequenced echoes
	payloads := []string{`{"type":"user","text":"hello"}`, `{"type":"user","text":"world"}`}
	for i, raw := range payloads {
		if err := stream.Send(&agentpb.AttachClientMessage{
			Payload: &agentpb.AttachClientMessage_RawJson{RawJson: []byte(raw)},
		}); err != nil {
			t.Fatalf("Send RawJson[%d]: %v", i, err)
		}
		got, err := stream.Recv()
		if err != nil {
			t.Fatalf("Recv RawJson[%d]: %v", i, err)
		}
		wantSeq := uint64(i + 1)
		if got.Seq != wantSeq {
			t.Fatalf("RawJson[%d] seq = %d, want %d", i, got.Seq, wantSeq)
		}
		if string(got.GetRawJson()) != raw {
			t.Fatalf("RawJson[%d] = %q, want %q", i, string(got.GetRawJson()), raw)
		}
	}

	// Send Control -> expect control_ack
	if err := stream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Control{
			Control: &agentpb.AttachControl{
				RequestId: "ctrl-99",
				Subtype:   "interrupt",
			},
		},
	}); err != nil {
		t.Fatalf("Send Control: %v", err)
	}
	ctrlResp, err := stream.Recv()
	if err != nil {
		t.Fatalf("Recv Control: %v", err)
	}
	if re := ctrlResp.GetRelayEvent(); re == nil || re.RelayType != "control_ack" || re.RequestId != "ctrl-99" || re.Reason != "interrupt" {
		t.Fatalf("unexpected control response: %v", ctrlResp)
	}

	// Half-close client side -> expect clean EOF from server
	if err := stream.CloseSend(); err != nil {
		t.Fatalf("CloseSend: %v", err)
	}
	if _, err := stream.Recv(); !errors.Is(err, io.EOF) {
		t.Fatalf("expected io.EOF after CloseSend, got %v", err)
	}
}

// TestUnixGRPCDaemonHelper is a helper entry point used by cross-language
// Dart <-> Go integration tests (test/agent_grpc_transport_test.dart).
// During normal `go test ./...` runs, WREN_GRPC_TEST_SOCKET is unset and this
// test returns immediately.
func TestUnixGRPCDaemonHelper(t *testing.T) {
	sockPath := os.Getenv("WREN_GRPC_TEST_SOCKET")
	if sockPath == "" {
		return
	}
	srv, err := NewUnixGRPCServer(sockPath, nil)
	if err != nil {
		t.Fatalf("NewUnixGRPCServer(%q): %v", sockPath, err)
	}
	defer srv.GracefulStop()

	fmt.Printf("READY %s\n", srv.SocketPath())
	// Stay alive until the parent test creates the .stop sentinel file
	// (`go test` redirects os.Stdin to /dev/null, so stdin EOF cannot be used).
	stopFile := sockPath + ".stop"
	deadline := time.Now().Add(2 * time.Minute)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(stopFile); err == nil {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
}
