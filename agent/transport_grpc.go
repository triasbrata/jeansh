package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

// ErrDaemonAlreadyRunning is returned when binding a daemon Unix socket that
// is already actively served by another live process.
var ErrDaemonAlreadyRunning = errors.New("daemon socket is already in use by a live server")

const daemonSocketProbeTimeout = 250 * time.Millisecond

// defaultDaemonSocketPath returns the default local Unix domain socket path
// for the persistent host daemon (~/.local/state/jeansh/daemon.sock on Unix).
func defaultDaemonSocketPath() string {
	return filepath.Join(stateRoot(), "daemon.sock")
}

// listenUnixSocket prepares the parent directory (0700), cleans up any stale
// socket file (rejecting the bind if a live server answers), binds a Unix
// domain socket at sockPath, and restricts its permissions to 0600.
func listenUnixSocket(sockPath string) (net.Listener, string, error) {
	if sockPath == "" {
		sockPath = defaultDaemonSocketPath()
	}
	dir := filepath.Dir(sockPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, "", fmt.Errorf("create daemon socket dir %s: %w", dir, err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return nil, "", fmt.Errorf("chmod daemon socket dir %s: %w", dir, err)
	}

	if _, err := os.Lstat(sockPath); err == nil {
		conn, dialErr := net.DialTimeout("unix", sockPath, daemonSocketProbeTimeout)
		if dialErr == nil {
			_ = conn.Close()
			return nil, "", fmt.Errorf("%w: %s", ErrDaemonAlreadyRunning, sockPath)
		}
		if rmErr := os.Remove(sockPath); rmErr != nil && !errors.Is(rmErr, os.ErrNotExist) {
			return nil, "", fmt.Errorf("remove stale daemon socket %s: %w", sockPath, rmErr)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, "", fmt.Errorf("stat daemon socket %s: %w", sockPath, err)
	}

	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		return nil, "", fmt.Errorf("listen unix %s: %w", sockPath, err)
	}
	if err := os.Chmod(sockPath, 0o600); err != nil {
		_ = ln.Close()
		_ = os.Remove(sockPath)
		return nil, "", fmt.Errorf("chmod daemon socket %s: %w", sockPath, err)
	}
	return ln, sockPath, nil
}

// AgentDaemonService implements the generated agentpb.AgentDaemonServer
// interface. Unimplemented methods are inherited via the embedded
// UnimplementedAgentDaemonServer so future RPCs can be wired incrementally.
type AgentDaemonService struct {
	agentpb.UnimplementedAgentDaemonServer

	// VersionHandler optionally overrides the default Version RPC behavior.
	VersionHandler func(context.Context, *agentpb.VersionRequest) (*agentpb.VersionResponse, error)

	// AttachHandler optionally overrides the default Attach streaming behavior.
	AttachHandler func(grpc.BidiStreamingServer[agentpb.AttachClientMessage, agentpb.AttachServerMessage]) error
}

// Version returns the daemon protocol, version, pre-release suffix, and
// advertised feature flags.
func (s *AgentDaemonService) Version(ctx context.Context, req *agentpb.VersionRequest) (*agentpb.VersionResponse, error) {
	if s.VersionHandler != nil {
		return s.VersionHandler(ctx, req)
	}
	v, pre, _ := strings.Cut(Version, "-")
	feats := append([]string(nil), features...)
	return &agentpb.VersionResponse{
		Protocol: Protocol,
		Version:  v,
		Pre:      pre,
		Features: feats,
	}, nil
}

// Attach serves a full-duplex bidirectional stream for attach messages.
// When AttachHandler is nil, it runs a deterministic PoC relay loop that
// acknowledges hello/control/permission frames, answers pings with pongs, and
// echoes raw_json payloads with monotonically increasing sequence numbers.
func (s *AgentDaemonService) Attach(stream grpc.BidiStreamingServer[agentpb.AttachClientMessage, agentpb.AttachServerMessage]) error {
	if s.AttachHandler != nil {
		return s.AttachHandler(stream)
	}
	var seq uint64
	for {
		msg, err := stream.Recv()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		nowMs := time.Now().UnixMilli()
		switch p := msg.Payload.(type) {
		case *agentpb.AttachClientMessage_Hello:
			reason := ""
			if p.Hello != nil {
				reason = fmt.Sprintf("%s/%s", p.Hello.Ws, p.Hello.Tab)
			}
			if err := stream.Send(&agentpb.AttachServerMessage{
				Seq:         0,
				TimestampMs: nowMs,
				Payload: &agentpb.AttachServerMessage_RelayEvent{
					RelayEvent: &agentpb.RelayEvent{
						RelayType: "ready",
						Reason:    reason,
					},
				},
			}); err != nil {
				return err
			}
		case *agentpb.AttachClientMessage_Ping:
			ts := nowMs
			if p.Ping != nil && p.Ping.TimestampMs != 0 {
				ts = p.Ping.TimestampMs
			}
			if err := stream.Send(&agentpb.AttachServerMessage{
				Seq:         0,
				TimestampMs: nowMs,
				Payload: &agentpb.AttachServerMessage_Pong{
					Pong: &agentpb.AttachPong{TimestampMs: ts},
				},
			}); err != nil {
				return err
			}
		case *agentpb.AttachClientMessage_RawJson:
			seq++
			if err := stream.Send(&agentpb.AttachServerMessage{
				Seq:         seq,
				TimestampMs: nowMs,
				Payload: &agentpb.AttachServerMessage_RawJson{
					RawJson: append([]byte(nil), p.RawJson...),
				},
			}); err != nil {
				return err
			}
		case *agentpb.AttachClientMessage_Control:
			reqID, subtype := "", ""
			if p.Control != nil {
				reqID = p.Control.RequestId
				subtype = p.Control.Subtype
			}
			if err := stream.Send(&agentpb.AttachServerMessage{
				Seq:         0,
				TimestampMs: nowMs,
				Payload: &agentpb.AttachServerMessage_RelayEvent{
					RelayEvent: &agentpb.RelayEvent{
						RelayType: "control_ack",
						RequestId: reqID,
						Reason:    subtype,
					},
				},
			}); err != nil {
				return err
			}
		case *agentpb.AttachClientMessage_PermissionResponse:
			reqID := ""
			if p.PermissionResponse != nil {
				reqID = p.PermissionResponse.RequestId
			}
			if err := stream.Send(&agentpb.AttachServerMessage{
				Seq:         0,
				TimestampMs: nowMs,
				Payload: &agentpb.AttachServerMessage_RelayEvent{
					RelayEvent: &agentpb.RelayEvent{
						RelayType: "permission_ack",
						RequestId: reqID,
					},
				},
			}); err != nil {
				return err
			}
		}
	}
}

// UnixGRPCServer hosts the AgentDaemon gRPC service over a local unix://
// domain socket with strict 0600 permissions and clean lifecycle management.
type UnixGRPCServer struct {
	sockPath  string
	listener  net.Listener
	server    *grpc.Server
	service   agentpb.AgentDaemonServer
	serveDone chan struct{}
	serveErr  error
	stopOnce  sync.Once
}

// NewUnixGRPCServer binds sockPath (or defaultDaemonSocketPath when empty),
// registers svc (or a default AgentDaemonService when nil), and starts serving
// gRPC requests in the background.
func NewUnixGRPCServer(sockPath string, svc agentpb.AgentDaemonServer, opts ...grpc.ServerOption) (*UnixGRPCServer, error) {
	if svc == nil {
		svc = &AgentDaemonService{}
	}
	ln, resolvedPath, err := listenUnixSocket(sockPath)
	if err != nil {
		return nil, err
	}
	srv := grpc.NewServer(opts...)
	agentpb.RegisterAgentDaemonServer(srv, svc)

	u := &UnixGRPCServer{
		sockPath:  resolvedPath,
		listener:  ln,
		server:    srv,
		service:   svc,
		serveDone: make(chan struct{}),
	}
	go func() {
		defer close(u.serveDone)
		u.serveErr = srv.Serve(ln)
	}()
	return u, nil
}

// SocketPath returns the bound Unix domain socket path.
func (u *UnixGRPCServer) SocketPath() string {
	return u.sockPath
}

// GracefulStop drains in-flight RPCs, stops the gRPC server, waits for Serve
// to exit, and removes the socket file from disk. Safe to call multiple times.
func (u *UnixGRPCServer) GracefulStop() {
	u.stopOnce.Do(func() {
		u.server.GracefulStop()
		<-u.serveDone
		_ = os.Remove(u.sockPath)
	})
}

// Stop immediately terminates all active RPCs and connections, waits for Serve
// to exit, and removes the socket file from disk. Safe to call multiple times.
func (u *UnixGRPCServer) Stop() {
	u.stopOnce.Do(func() {
		u.server.Stop()
		<-u.serveDone
		_ = os.Remove(u.sockPath)
	})
}

// Close gracefully stops the server and cleans up the socket file.
func (u *UnixGRPCServer) Close() error {
	u.GracefulStop()
	return nil
}

// DialUnixGRPC creates a gRPC client connection to a local Unix domain socket.
// Using passthrough with a custom Unix dialer keeps Windows drive-letter paths
// working identically to POSIX paths.
func DialUnixGRPC(sockPath string, opts ...grpc.DialOption) (*grpc.ClientConn, error) {
	if sockPath == "" {
		sockPath = defaultDaemonSocketPath()
	}
	dialer := &net.Dialer{}
	baseOpts := []grpc.DialOption{
		grpc.WithTransportCredentials(insecure.NewCredentials()),
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return dialer.DialContext(ctx, "unix", sockPath)
		}),
	}
	baseOpts = append(baseOpts, opts...)
	return grpc.NewClient("passthrough:///unix", baseOpts...)
}
