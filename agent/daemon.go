package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// DaemonConfig configures a single-process jeansh-agent host daemon.
type DaemonConfig struct {
	// SocketPath is the Unix domain socket path to bind. Defaults to
	// defaultDaemonSocketPath() (~/.local/state/jeansh/daemon.sock on Unix,
	// %LOCALAPPDATA%\jeansh\state\daemon.sock on Windows).
	SocketPath string

	// LockPath is the single-instance lockfile path. Defaults to daemon.lock
	// in the same directory as SocketPath.
	LockPath string

	// GRPCServerOpts appends optional gRPC server options.
	GRPCServerOpts []grpc.ServerOption
}

type tabKey struct {
	ws  string
	tab string
}

func (k tabKey) String() string {
	return k.ws + "/" + k.tab
}

type tabPanic struct {
	At    time.Time
	Where string
	Error string
	Stack string
}

const daemonHandoffFile = "daemon_tabs.json"

type daemonTabSnapshot struct {
	Ws             string   `json:"ws"`
	Tab            string   `json:"tab"`
	Backend        string   `json:"backend"`
	SessionID      string   `json:"session_id"`
	ForkOf         string   `json:"fork_of,omitempty"`
	Cwd            string   `json:"cwd"`
	Name           string   `json:"name,omitempty"`
	Model          string   `json:"model,omitempty"`
	PermissionMode string   `json:"permission_mode,omitempty"`
	IdleOverride   string   `json:"idle_override,omitempty"`
	ExtraArgs      []string `json:"extra_args,omitempty"`
}

type daemonHandoffState struct {
	Tabs []daemonTabSnapshot `json:"tabs"`
}

func loadDaemonHandoff(path string) map[tabKey]daemonTabSnapshot {
	out := map[tabKey]daemonTabSnapshot{}
	b, err := readFileRetry(path)
	if err != nil {
		return out
	}
	var st daemonHandoffState
	if json.Unmarshal(b, &st) != nil {
		return out
	}
	for _, snap := range st.Tabs {
		if !validID(snap.Ws) || !validID(snap.Tab) || (snap.SessionID == "" && snap.ForkOf == "") || snap.Cwd == "" {
			continue
		}
		out[tabKey{ws: snap.Ws, tab: snap.Tab}] = snap
	}
	return out
}

func saveDaemonHandoff(path string, tabs map[tabKey]daemonTabSnapshot) {
	if len(tabs) == 0 {
		_ = os.Remove(path)
		return
	}
	list := make([]daemonTabSnapshot, 0, len(tabs))
	for _, snap := range tabs {
		list = append(list, snap)
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].Ws != list[j].Ws {
			return list[i].Ws < list[j].Ws
		}
		return list[i].Tab < list[j].Tab
	})
	b, err := json.Marshal(daemonHandoffState{Tabs: list})
	if err != nil {
		return
	}
	_ = writeFileAtomic(path, append(b, '\n'))
}

func syncFile(path string) {
	f, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return
	}
	_ = f.Sync()
	_ = f.Close()
}

// Daemon is the single-process jeansh-agent host daemon supervising multiple
// isolated agent tabs behind one Unix-socket gRPC server.
type Daemon struct {
	agentpb.UnimplementedAgentDaemonServer

	sockPath   string
	lockPath   string
	lockFile   *os.File
	grpcServer *UnixGRPCServer

	busLn       net.Listener
	busSockPath string

	busMu           sync.Mutex
	busPairHits     map[string][]int64
	busPendingSpawn map[tabKey]busSpawnMeta

	ctx    context.Context
	cancel context.CancelFunc

	mu          sync.Mutex
	outboxMu    sync.Mutex
	closed      bool
	tabs        map[tabKey]*supervisedTab
	handoffTabs map[tabKey]daemonTabSnapshot
	starting    map[tabKey]chan struct{}
	eventHooks  map[tabKey]func(BackendEvent)
	attachHooks map[tabKey]func([]byte)

	stopOnce sync.Once
}

// StartDaemon acquires the single-instance daemon.lock, cleans up any stale
// daemon.sock, binds the UnixGRPCServer (mode 0600), and returns a live Daemon.
func StartDaemon(cfg DaemonConfig) (*Daemon, error) {
	sockPath := cfg.SocketPath
	if sockPath == "" {
		sockPath = defaultDaemonSocketPath()
	}
	lockPath := cfg.LockPath
	if lockPath == "" {
		lockPath = filepath.Join(filepath.Dir(sockPath), "daemon.lock")
	}

	dir := filepath.Dir(lockPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create daemon state dir %s: %w", dir, err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return nil, fmt.Errorf("chmod daemon state dir %s: %w", dir, err)
	}

	// Acquire the single-instance lockfile BEFORE touching the socket so a
	// second daemon never clobbers a live daemon's socket.
	lk, ok, err := lockFile(lockPath, true)
	if err != nil {
		return nil, fmt.Errorf("lock daemon lockfile %s: %w", lockPath, err)
	}
	if !ok {
		return nil, fmt.Errorf("%w: lockfile %s is held by another daemon", ErrDaemonAlreadyRunning, lockPath)
	}
	_ = lk.Truncate(0)
	_, _ = lk.Seek(0, io.SeekStart)
	_, _ = fmt.Fprintf(lk, "%d\n", os.Getpid())
	pidPath := filepath.Join(filepath.Dir(lockPath), "daemon.pid")
	_ = writeFileAtomic(pidPath, []byte(fmt.Sprintf("%d\n", os.Getpid())))

	ctx, cancel := context.WithCancel(context.Background())
	handoffPath := filepath.Join(filepath.Dir(sockPath), daemonHandoffFile)
	d := &Daemon{
		sockPath:    sockPath,
		lockPath:    lockPath,
		lockFile:    lk,
		ctx:         ctx,
		cancel:      cancel,
		tabs:        map[tabKey]*supervisedTab{},
		handoffTabs: loadDaemonHandoff(handoffPath),
		starting:    map[tabKey]chan struct{}{},
		eventHooks:  map[tabKey]func(BackendEvent){},
		attachHooks: map[tabKey]func([]byte){},
	}

	opts := make([]grpc.ServerOption, 0, len(cfg.GRPCServerOpts)+2)
	opts = append(opts,
		grpc.UnaryInterceptor(d.unaryRecoveryInterceptor),
		grpc.StreamInterceptor(d.streamRecoveryInterceptor),
	)
	opts = append(opts, cfg.GRPCServerOpts...)

	srv, err := NewUnixGRPCServer(sockPath, d, opts...)
	if err != nil {
		cancel()
		_ = os.Remove(pidPath)
		_ = lk.Close()
		return nil, err
	}
	d.grpcServer = srv
	d.sockPath = srv.SocketPath()
	if err := d.startBusSocket(); err != nil {
		srv.Stop()
		cancel()
		_ = os.Remove(pidPath)
		_ = lk.Close()
		return nil, err
	}
	return d, nil
}

// SocketPath returns the bound Unix domain socket path.
func (d *Daemon) SocketPath() string { return d.sockPath }

// LockPath returns the single-instance lockfile path.
func (d *Daemon) LockPath() string { return d.lockPath }

func (d *Daemon) handoffPath() string {
	return filepath.Join(filepath.Dir(d.sockPath), daemonHandoffFile)
}

func (d *Daemon) peekHandoffTab(key tabKey) (daemonTabSnapshot, bool) {
	d.mu.Lock()
	snap, ok := d.handoffTabs[key]
	d.mu.Unlock()
	return snap, ok
}

func (d *Daemon) consumeHandoffTab(key tabKey) {
	d.mu.Lock()
	if _, ok := d.handoffTabs[key]; !ok {
		d.mu.Unlock()
		return
	}
	delete(d.handoffTabs, key)
	cp := make(map[tabKey]daemonTabSnapshot, len(d.handoffTabs))
	for k, v := range d.handoffTabs {
		cp[k] = v
	}
	d.mu.Unlock()
	saveDaemonHandoff(d.handoffPath(), cp)
}

// Shutdown gracefully stops all active Attach streams, flushes meta.json and
// ledger.jsonl for every active tab, persists active-tab handoff state for
// clean restart/upgrade, stops every supervised tab (reaping child processes
// and closing file handles), stops the gRPC server (removing daemon.sock), and
// releases daemon.lock. Safe to call multiple times.
func (d *Daemon) Shutdown(ctx context.Context) error {
	if ctx == nil {
		ctx = context.Background()
	}
	d.stopOnce.Do(func() {
		type tabToStop struct {
			tab       *supervisedTab
			wasActive bool
		}
		d.mu.Lock()
		d.closed = true
		tabs := make([]tabToStop, 0, len(d.tabs))
		for k, t := range d.tabs {
			t.srv.mu.Lock()
			wasActive := !t.srv.meta.Exited && t.srv.state != "exited"
			t.srv.mu.Unlock()
			tabs = append(tabs, tabToStop{tab: t, wasActive: wasActive})
			delete(d.tabs, k)
		}
		handoff := make(map[tabKey]daemonTabSnapshot, len(d.handoffTabs)+len(tabs))
		for k, v := range d.handoffTabs {
			handoff[k] = v
		}
		d.mu.Unlock()

		// Unblock all active Attach streams first so GracefulStop does not hang.
		d.cancel()

		var hmu sync.Mutex
		var wg sync.WaitGroup
		for _, item := range tabs {
			wg.Add(1)
			go func(ts tabToStop) {
				defer wg.Done()
				ts.tab.stop()

				// Flush final meta.json (including backend watermarks) and
				// fsync ledger.jsonl after the child process has exited.
				s := ts.tab.srv
				s.mu.Lock()
				s.meta.syncActiveBackendState()
				_ = writeMeta(ts.tab.dir, s.meta)
				snap := daemonTabSnapshot{
					Ws:             ts.tab.key.ws,
					Tab:            ts.tab.key.tab,
					Backend:        s.backendIDLocked(),
					SessionID:      s.meta.SessionID,
					ForkOf:         s.meta.ForkOf,
					Cwd:            s.meta.Cwd,
					Name:           s.meta.Name,
					Model:          s.meta.Model,
					PermissionMode: s.meta.PermMode,
					IdleOverride:   s.meta.IdleOverride,
					ExtraArgs:      append([]string(nil), s.extra...),
				}
				s.mu.Unlock()
				syncFile(ledgerPath(ts.tab.dir))

				if ts.wasActive && (snap.SessionID != "" || snap.ForkOf != "") && snap.Cwd != "" {
					hmu.Lock()
					handoff[ts.tab.key] = snap
					hmu.Unlock()
				}
			}(item)
		}
		wg.Wait()

		// Persist handoff state before releasing daemon.lock so a restarted
		// daemon sees every active tab immediately upon startup.
		saveDaemonHandoff(d.handoffPath(), handoff)

		d.stopBusSocket()

		if d.grpcServer != nil {
			stopped := make(chan struct{})
			go func() {
				defer close(stopped)
				d.grpcServer.GracefulStop()
			}()
			select {
			case <-stopped:
			case <-ctx.Done():
				d.grpcServer.Stop()
				<-stopped
			}
		}

		if d.lockPath != "" {
			_ = os.Remove(filepath.Join(filepath.Dir(d.lockPath), "daemon.pid"))
		}
		if d.lockFile != nil {
			_ = d.lockFile.Close()
		}
	})
	return nil
}

// Close shuts down the daemon with a bounded grace period.
func (d *Daemon) Close() error {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	return d.Shutdown(ctx)
}

// setTabEventHook installs a package-internal hook invoked before a tab's
// server.onBackendEvent (used by tests to inject panics or observe events).
func (d *Daemon) setTabEventHook(ws, tab string, fn func(BackendEvent)) {
	key := tabKey{ws: ws, tab: tab}
	d.mu.Lock()
	if fn == nil {
		delete(d.eventHooks, key)
	} else {
		d.eventHooks[key] = fn
	}
	if t := d.tabs[key]; t != nil {
		t.setEventHook(fn)
	}
	d.mu.Unlock()
}

// setTabAttachHook installs a package-internal hook invoked on inbound raw
// attach lines for (ws, tab) (used by tests to inject panics in RPC/input).
func (d *Daemon) setTabAttachHook(ws, tab string, fn func([]byte)) {
	key := tabKey{ws: ws, tab: tab}
	d.mu.Lock()
	if fn == nil {
		delete(d.attachHooks, key)
	} else {
		d.attachHooks[key] = fn
	}
	if t := d.tabs[key]; t != nil {
		t.setAttachHook(fn)
	}
	d.mu.Unlock()
}

func (d *Daemon) getTab(ws, tab string) *supervisedTab {
	d.mu.Lock()
	t := d.tabs[tabKey{ws: ws, tab: tab}]
	d.mu.Unlock()
	return t
}

func (d *Daemon) unaryRecoveryInterceptor(
	ctx context.Context,
	req any,
	info *grpc.UnaryServerInfo,
	handler grpc.UnaryHandler,
) (resp any, err error) {
	defer func() {
		if r := recover(); r != nil {
			fmt.Fprintf(os.Stderr, "jeansh-agent daemon: panic in unary RPC %s: %v\n%s\n", info.FullMethod, r, debug.Stack())
			err = status.Errorf(codes.Internal, "internal panic in %s: %v", info.FullMethod, r)
		}
	}()
	return handler(ctx, req)
}

func (d *Daemon) streamRecoveryInterceptor(
	srv any,
	ss grpc.ServerStream,
	info *grpc.StreamServerInfo,
	handler grpc.StreamHandler,
) (err error) {
	defer func() {
		if r := recover(); r != nil {
			fmt.Fprintf(os.Stderr, "jeansh-agent daemon: panic in stream RPC %s: %v\n%s\n", info.FullMethod, r, debug.Stack())
			err = status.Errorf(codes.Internal, "internal panic in %s: %v", info.FullMethod, r)
		}
	}()
	return handler(srv, ss)
}

// ---- AgentDaemon gRPC methods ----------------------------------------------

func capsToProto(c BackendCapabilities) *agentpb.BackendCapabilities {
	return &agentpb.BackendCapabilities{
		Backend:           c.Backend,
		Modes:             append([]string(nil), c.Modes...),
		SupportsBypass:    c.SupportsBypass,
		SupportsUltracode: c.SupportsUltracode,
		SupportsEffort:    c.SupportsEffort,
	}
}

func staticBackendCaps(id string) BackendCapabilities {
	switch normalizeBackend(id) {
	case BackendAgy:
		return BackendCapabilities{
			Backend:           BackendAgy,
			Modes:             []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"},
			SupportsBypass:    true,
			SupportsUltracode: false,
			SupportsEffort:    true,
		}
	default:
		return BackendCapabilities{
			Backend:           BackendClaude,
			Modes:             []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"},
			SupportsBypass:    true,
			SupportsUltracode: true,
			SupportsEffort:    true,
		}
	}
}

func probeBackendsProto() []*agentpb.BackendAvailability {
	avail := probeBackends()
	out := make([]*agentpb.BackendAvailability, 0, len(avail))
	for _, b := range avail {
		out = append(out, &agentpb.BackendAvailability{
			Id:           b.ID,
			Name:         b.Name,
			Available:    b.Available,
			Path:         b.Path,
			Capabilities: capsToProto(staticBackendCaps(b.ID)),
		})
	}
	return out
}

// Version returns the daemon protocol, version, features, and installed backends.
func (d *Daemon) Version(ctx context.Context, req *agentpb.VersionRequest) (*agentpb.VersionResponse, error) {
	v, pre, _ := strings.Cut(Version, "-")
	return &agentpb.VersionResponse{
		Protocol: Protocol,
		Version:  v,
		Pre:      pre,
		Features: append([]string(nil), features...),
		Backends: probeBackendsProto(),
	}, nil
}

// ListBackends probes supported agent backends installed on this host.
func (d *Daemon) ListBackends(ctx context.Context, req *agentpb.ListBackendsRequest) (*agentpb.ListBackendsResponse, error) {
	return &agentpb.ListBackendsResponse{
		Backends: probeBackendsProto(),
	}, nil
}

// StartTab starts (or returns already-running) an isolated supervised tab inside
// the daemon process. Spawned backend child processes are direct children of
// the daemon (PPID == daemon PID) and survive client Attach disconnects.
func (d *Daemon) StartTab(ctx context.Context, req *agentpb.StartTabRequest) (*agentpb.StartTabResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "start request is required")
	}
	ws, tab := req.GetWs(), req.GetTab()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "ws and tab must match [a-z0-9-]{1,64}")
	}
	backendID, err := parseBackend(req.GetBackend())
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}
	if req.GetResume() != "" && !validSessionForBackend(backendID, req.GetResume()) {
		return nil, status.Error(codes.InvalidArgument, "resume is not a valid session id")
	}
	if req.GetCwd() == "" {
		return nil, status.Error(codes.InvalidArgument, "cwd is required")
	}
	absCwd, err := filepath.Abs(expandHome(req.GetCwd()))
	if err != nil {
		return nil, status.Errorf(codes.InvalidArgument, "bad cwd: %v", err)
	}
	if st, err := os.Stat(absCwd); err != nil || !st.IsDir() {
		return nil, status.Errorf(codes.InvalidArgument, "cwd %q is not a folder", req.GetCwd())
	}
	idleDur, err := idleAfter(req.GetIdle())
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}

	key := tabKey{ws: ws, tab: tab}

	// Serialize concurrent StartTab calls for the same (ws, tab).
	for {
		d.mu.Lock()
		if d.closed {
			d.mu.Unlock()
			return nil, status.Error(codes.Unavailable, "daemon is shutting down")
		}
		if waitCh, busy := d.starting[key]; busy {
			d.mu.Unlock()
			select {
			case <-waitCh:
				continue
			case <-ctx.Done():
				return nil, status.FromContextError(ctx.Err()).Err()
			}
		}
		existing := d.tabs[key]
		if existing != nil {
			existing.srv.mu.Lock()
			exited := existing.srv.meta.Exited || existing.srv.state == "exited"
			st := existing.srv.state
			sid := existing.srv.meta.SessionID
			beID := existing.srv.backendIDLocked()
			existing.srv.mu.Unlock()
			if !exited {
				d.mu.Unlock()
				return &agentpb.StartTabResponse{
					Agent:      key.String(),
					Session:    sid,
					Backend:    beID,
					Pid:        int32(os.Getpid()),
					WasRunning: true,
					State:      st,
				}, nil
			}
			// Exited tab lingers: stop and replace it.
			delete(d.tabs, key)
		}
		startCh := make(chan struct{})
		d.starting[key] = startCh
		eventHook := d.eventHooks[key]
		attachHook := d.attachHooks[key]
		d.mu.Unlock()

		if existing != nil {
			existing.stop()
		}

		defer func() {
			d.mu.Lock()
			delete(d.starting, key)
			close(startCh)
			d.mu.Unlock()
		}()

		effReq := req
		effBackend := backendID
		effIdle := idleDur
		if snap, ok := d.peekHandoffTab(key); ok && req.GetResume() == "" && (snap.SessionID != "" || snap.ForkOf != "") {
			handoffResume := snap.SessionID
			extraArgs := append([]string(nil), req.GetExtraArgs()...)
			if handoffResume == "" && snap.ForkOf != "" {
				handoffResume = snap.ForkOf
				if !hasFlag(extraArgs, "--fork-session") {
					extraArgs = append(extraArgs, "--fork-session")
				}
			}
			cp := &agentpb.StartTabRequest{
				Ws:             req.GetWs(),
				Tab:            req.GetTab(),
				Cwd:            req.GetCwd(),
				Name:           req.GetName(),
				Model:          req.GetModel(),
				PermissionMode: req.GetPermissionMode(),
				Backend:        req.GetBackend(),
				Resume:         handoffResume,
				Idle:           req.GetIdle(),
				Via:            req.GetVia(),
				ExtraArgs:      extraArgs,
			}
			if cp.Backend == "" && snap.Backend != "" {
				cp.Backend = snap.Backend
				effBackend = normalizeBackend(snap.Backend)
			}
			if cp.Name == "" {
				cp.Name = snap.Name
			}
			if cp.Model == "" {
				cp.Model = snap.Model
			}
			if cp.PermissionMode == "" {
				cp.PermissionMode = snap.PermissionMode
			}
			if cp.Idle == "" && snap.IdleOverride != "" {
				cp.Idle = snap.IdleOverride
				if parsed, perr := idleAfter(cp.Idle); perr == nil {
					effIdle = parsed
				}
			}
			if len(cp.ExtraArgs) == 0 && len(snap.ExtraArgs) > 0 {
				cp.ExtraArgs = append([]string(nil), snap.ExtraArgs...)
			}
			effReq = cp
		}

		stTab, err := d.launchTab(key, effReq, absCwd, effBackend, effIdle, eventHook, attachHook)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "start tab %s: %v", key, err)
		}

		d.mu.Lock()
		if d.closed {
			d.mu.Unlock()
			stTab.stop()
			return nil, status.Error(codes.Unavailable, "daemon is shutting down")
		}
		d.tabs[key] = stTab
		d.mu.Unlock()
		d.consumeHandoffTab(key)

		stTab.srv.mu.Lock()
		sid := stTab.srv.meta.SessionID
		st := stTab.srv.state
		beID := stTab.srv.backendIDLocked()
		stTab.srv.mu.Unlock()

		return &agentpb.StartTabResponse{
			Agent:      key.String(),
			Session:    sid,
			Backend:    beID,
			Pid:        int32(os.Getpid()),
			WasRunning: false,
			State:      st,
		}, nil
	}
}

func (d *Daemon) launchTab(
	key tabKey,
	req *agentpb.StartTabRequest,
	absCwd string,
	backendID string,
	idleDur time.Duration,
	eventHook func(BackendEvent),
	attachHook func([]byte),
) (*supervisedTab, error) {
	dir := agentDir(key.ws, key.tab)
	if err := mkPrivDirs(agentsRoot(), dir); err != nil {
		return nil, err
	}

	lk, ok, err := lockFile(filepath.Join(dir, "lock"), true)
	if err != nil {
		return nil, fmt.Errorf("lock tab %s: %w", key, err)
	}
	if !ok {
		return nil, fmt.Errorf("tab %s is already owned by another process", key)
	}

	resumeFlag := req.GetResume()
	sid := resumeFlag
	if sid == "" {
		if m, err := readMeta(dir); err == nil {
			if m.SessionID == "" && m.ForkOf != "" {
				sid = m.ForkOf
				resumeFlag = m.ForkOf
				if req.GetBackend() == "" && m.Backend != "" {
					backendID = normalizeBackend(m.Backend)
				}
			} else if m.State == "sleeping" && m.SessionID != "" {
				sid = m.SessionID
				resumeFlag = m.SessionID
				if req.GetBackend() == "" && m.Backend != "" {
					backendID = normalizeBackend(m.Backend)
				}
			} else {
				sid = uuidV4()
			}
		} else {
			sid = uuidV4()
		}
	}
	isResume := resumeFlag != ""

	extra := append([]string(nil), req.GetExtraArgs()...)
	effortVal, strippedExtra := extractFlagValue(extra, "--effort")
	if effortVal != "" {
		extra = strippedExtra
		if !effortOK[effortVal] {
			_ = lk.Close()
			return nil, fmt.Errorf("bad effort level %q", effortVal)
		}
	}
	s := &server{
		dir:       dir,
		clients:   map[*client]struct{}{},
		pending:   map[string]bool{},
		dbAsks:    map[string]bool{},
		readBacks: map[string]string{},
		maxLog:    defaultLogMax,
		extra:     extra,
		asOld:     os.Getenv(oldRelayEnv) != "",
	}
	if v, err := strconv.ParseInt(os.Getenv("JEANSH_AGENT_LOG_MAX"), 10, 64); err == nil && v > 0 {
		s.maxLog = v
	}

	tab := &supervisedTab{
		daemon:     d,
		key:        key,
		dir:        dir,
		lk:         lk,
		srv:        s,
		quit:       make(chan struct{}),
		done:       make(chan struct{}),
		eventHook:  eventHook,
		attachHook: attachHook,
	}

	be, err := newBackend(backendID, s, nil, extra, tab.onBackendEvent)
	if err != nil {
		_ = lk.Close()
		return nil, err
	}
	s.backend = be

	var claude, claudeSource string
	if cb, ok := be.(*ClaudeBackend); ok {
		claude, claudeSource = cb.claude, cb.claudeSource
		s.claude = claude
	}

	if err := s.openLog(); err != nil {
		if rc, ok := be.(interface{ closeResources() }); ok {
			rc.closeResources()
		}
		_ = lk.Close()
		return nil, fmt.Errorf("open event log: %w", err)
	}
	if b, err := readFileRetry(filepath.Join(dir, schedFile)); err == nil {
		s.sched.load(b)
		s.schedVer = s.sched.ver
	}
	s.loadInfo()

	override := ""
	if req.GetIdle() != "" {
		override = normIdle(idleDur, idleDur == 0)
	} else if old, err := readMeta(dir); err == nil {
		override = old.IdleOverride
	}

	var claudeVer string
	if claude != "" {
		claudeVer = claudeVersion(claude)
	}
	s.meta = &meta{
		IdleOverride:  override,
		Ws:            key.ws,
		Tab:           key.tab,
		Backend:       backendID,
		SessionID:     sid,
		Cwd:           absCwd,
		Name:          req.GetName(),
		Model:         req.GetModel(),
		PermMode:      req.GetPermissionMode(),
		Effort:        effortVal,
		Started:       now(),
		ClaudeVersion: claudeVer,
		ClaudePath:    claude,
		ClaudeSource:  claudeSource,
		Pid:           os.Getpid(),
		Idle:          effectiveIdle(override).String(),
	}
	if old, err := readMeta(dir); err == nil && old.SessionID == "" && old.ForkOf != "" {
		s.meta.ForkOf = old.ForkOf
		s.meta.SessionID = ""
		s.ensureForkFlagLocked()
	} else if isResume && hasFlag(extra, "--fork-session") && sid != "" {
		s.meta.ForkOf = sid
		s.meta.SessionID = ""
		s.ensureForkFlagLocked()
	}
	if s.meta.SessionID != "" && (backendID == BackendClaude || (isResume && s.meta.sessionForBackend(backendID) == "")) {
		s.meta.setBackendSession(backendID, s.meta.SessionID)
	}
	if !s.asOld {
		s.meta.HelperVersion = Version
	}
	s.lastClaude = s.meta.ClaudeVersion
	if old, err := readMeta(dir); err == nil {
		s.meta.LimitContinue = old.LimitContinue
		if isResume {
			if old.ClaudeVersion != "" {
				s.lastClaude = old.ClaudeVersion
			}
			if len(old.BackendSessions) > 0 {
				if s.meta.BackendSessions == nil {
					s.meta.BackendSessions = map[string]string{}
				}
				for k, v := range old.BackendSessions {
					if v != "" {
						s.meta.BackendSessions[k] = v
					}
				}
			}
			if len(old.BackendState) > 0 {
				if s.meta.BackendState == nil {
					s.meta.BackendState = map[string]*backendStateEntry{}
				}
				for k, v := range old.BackendState {
					if v != nil {
						cp := *v
						s.meta.BackendState[k] = &cp
					}
				}
			} else if normalizeBackend(old.Backend) == backendID && old.SessionID == sid {
				if last := ledgerLastSeq(dir); last > 0 {
					st := s.meta.backendState(backendID)
					st.DeliveredSeq = last
					st.CompletedSeq = last
				}
			}
			if len(old.Past) > 0 {
				s.meta.Past = append([]string(nil), old.Past...)
			}
			if !s.asOld && old.SessionID == sid {
				if old.Model != "" {
					s.meta.Model = old.Model
				}
				if req.GetPermissionMode() == "" && old.PermMode != "" {
					s.meta.PermMode = old.PermMode
				}
				if effortVal == "" && old.Effort != "" {
					s.meta.Effort = old.Effort
				}
				s.meta.Ultracode, s.meta.PickedFrom = old.Ultracode, old.PickedFrom
			}
		}
	}
	s.meta.syncActiveBackendState()
	s.busDaemon = d
	d.busMu.Lock()
	pendingSpawn, hasPendingSpawn := d.busPendingSpawn[key]
	d.busMu.Unlock()
	if hasPendingSpawn {
		s.meta.SpawnedByBus = pendingSpawn.SpawnedByBus
		s.meta.BusReadOnly = pendingSpawn.ReadOnly
	} else if isBusSpawnedTab(key.ws, key.tab) {
		s.meta.SpawnedByBus = true
	}
	_, _ = ensureBusState(key.ws, key.tab)
	s.spoken = isResume || s.meta.ForkOf != ""
	s.loadJobs()
	if !s.asOld {
		s.loadLimit()
		s.loadOutbox()
		s.restore = loadRestore(s.dir, s.meta.SessionID)
		if s.restore != nil && s.restore.cut {
			s.mu.Lock()
			s.restoreChangedLocked()
			s.mu.Unlock()
		}
	}

	// Ensure backend switches inside this daemon also wrap the new backend's
	// event callback in tab.onBackendEvent for panic isolation.
	s.newBackendFn = func(id string, srv *server, kept *meta, ex []string, _ BackendEventHandler) (Backend, error) {
		return newBackend(id, srv, kept, ex, tab.onBackendEvent)
	}
	s.stopFn = func() {
		tab.requestStop()
	}

	resumeChild := isResume || (s.meta.ForkOf != "" && s.meta.SessionID == "")
	if backendID != BackendClaude && s.meta.sessionForBackend(backendID) == "" && s.meta.ForkOf == "" {
		resumeChild = false
	}
	if err := s.startChild(resumeChild); err != nil {
		if s.logF != nil {
			_ = s.logF.Close()
		}
		if rc, ok := be.(interface{ closeResources() }); ok {
			rc.closeResources()
		}
		_ = lk.Close()
		label := "Claude Code"
		if backendID == BackendAgy {
			label = "agy"
		}
		return nil, fmt.Errorf("cannot start %s: %w", label, err)
	}

	s.mu.Lock()
	if len(s.meta.PickedFrom) > 0 {
		s.setStateLocked("waking")
		tab.safeGo("handOver", s.handOver)
	} else {
		s.setStateLocked("running")
	}
	s.statusLocked(true)
	s.mu.Unlock()

	_ = writeFileAtomic(filepath.Join(dir, "ready"), []byte("1\n"))

	go tab.runLoop()
	return tab, nil
}

// StopTab stops a supervised tab on this host.
func (d *Daemon) StopTab(ctx context.Context, req *agentpb.StopTabRequest) (*agentpb.StopTabResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "stop request is required")
	}
	ws, tab := req.GetWs(), req.GetTab()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "ws and tab must match [a-z0-9-]{1,64}")
	}
	key := tabKey{ws: ws, tab: tab}
	dir := agentDir(ws, tab)
	d.consumeHandoffTab(key)

	d.mu.Lock()
	t := d.tabs[key]
	if t == nil {
		d.mu.Unlock()
		if !req.GetReload() {
			forgetRules(dir)
			_ = os.Remove(filepath.Join(dir, limitFile))
		}
		stopAgentJobs(dir)
		return &agentpb.StopTabResponse{Stopped: true, WasAlive: false}, nil
	}
	if req.GetIfIdle() {
		t.srv.mu.Lock()
		why := t.srv.busyLocked()
		t.srv.mu.Unlock()
		if why != "" {
			d.mu.Unlock()
			return &agentpb.StopTabResponse{
				Stopped:  false,
				WasAlive: true,
				Busy:     true,
				Error:    why,
			}, nil
		}
	}
	delete(d.tabs, key)
	d.mu.Unlock()

	if !req.GetReload() {
		forgetRules(dir)
		_ = os.Remove(filepath.Join(dir, limitFile))
	}
	t.stop()
	if !req.GetReload() {
		forgetRules(dir)
		_ = os.Remove(filepath.Join(dir, restoreFile))
		_ = os.Remove(filepath.Join(dir, limitFile))
		stopAgentJobs(dir)
	}
	return &agentpb.StopTabResponse{Stopped: true, WasAlive: true}, nil
}

// ListTabs returns metadata for all supervised and persisted tabs on this host.
func (d *Daemon) ListTabs(ctx context.Context, req *agentpb.ListTabsRequest) (*agentpb.ListTabsResponse, error) {
	only := ""
	if req != nil {
		only = req.GetWs()
	}

	seen := map[tabKey]*agentpb.TabInfo{}

	// Snapshot live supervised tabs first.
	d.mu.Lock()
	liveTabs := make([]*supervisedTab, 0, len(d.tabs))
	for _, t := range d.tabs {
		if only != "" && t.key.ws != only {
			continue
		}
		liveTabs = append(liveTabs, t)
	}
	d.mu.Unlock()

	for _, t := range liveTabs {
		info := t.tabInfo()
		seen[t.key] = info
	}

	// Merge persisted tabs on disk that are not currently live in memory.
	wss, _ := os.ReadDir(agentsRoot())
	for _, w := range wss {
		if !w.IsDir() || !validID(w.Name()) || (only != "" && only != w.Name()) {
			continue
		}
		tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		for _, te := range tabs {
			if !te.IsDir() || !validID(te.Name()) {
				continue
			}
			key := tabKey{ws: w.Name(), tab: te.Name()}
			if _, ok := seen[key]; ok {
				continue
			}
			dir := agentDir(w.Name(), te.Name())
			m, err := readMeta(dir)
			if err != nil {
				continue
			}
			alive := agentRunning(dir)
			seen[key] = metaToTabInfo(dir, m, alive)
		}
	}

	rows := make([]*agentpb.TabInfo, 0, len(seen))
	for _, r := range seen {
		rows = append(rows, r)
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Ws != rows[j].Ws {
			return rows[i].Ws < rows[j].Ws
		}
		return rows[i].Tab < rows[j].Tab
	})
	return &agentpb.ListTabsResponse{Tabs: rows}, nil
}

func metaToTabInfo(dir string, m *meta, alive bool) *agentpb.TabInfo {
	own := ownIdle(dir, m)
	info := &agentpb.TabInfo{
		Ws:              m.Ws,
		Tab:             m.Tab,
		Backend:         normalizeBackend(m.Backend),
		Session:         m.SessionID,
		Alive:           alive,
		State:           m.State,
		IdleSecs:        idleSecs(effectiveIdle(own)),
		IdleSet:         own,
		ClaudeInstalled: m.ClaudeInstalled,
		Cwd:             m.Cwd,
		Name:            m.Name,
		Started:         m.Started,
		Exited:          m.Exited,
	}
	if m.ExitCode != nil {
		ec := int32(*m.ExitCode)
		info.ExitCode = &ec
	}
	for _, row := range jobRows(dir) {
		if row["state"] == "running" {
			info.Jobs++
		}
	}
	if alive {
		info.Pid = int32(m.Pid)
		info.ClaudePid = int32(m.ClaudePid)
		info.NeedsReload = m.HelperVersion == ""
		info.Bg = int32(m.Bg)
		info.Cron = int32(m.Cron)
		info.SleepAtMs = m.SleepAt
		info.RestartPending = m.RestartPending
		if m.Turn != nil {
			tv := *m.Turn
			info.Turn = &tv
		}
		info.Asking = int32(m.Asking)
		info.NextRunMs = m.NextRun
		info.Limit = m.Limit
		info.LimitAtMs = m.LimitAt
	} else if m.State != "sleeping" {
		info.State = "exited"
	}
	if info.State == "" {
		info.State = "running"
	}
	return info
}

// SwitchBackend atomically switches a supervised tab between backends.
func (d *Daemon) SwitchBackend(ctx context.Context, req *agentpb.SwitchBackendRequest) (*agentpb.SwitchBackendResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "switch_backend request is required")
	}
	ws, tab := req.GetWs(), req.GetTab()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "ws and tab must match [a-z0-9-]{1,64}")
	}
	target, err := parseBackend(req.GetTargetBackend())
	if err != nil {
		return &agentpb.SwitchBackendResponse{Switched: false, Error: err.Error()}, nil
	}
	t := d.getTab(ws, tab)
	if t == nil {
		return nil, status.Errorf(codes.NotFound, "tab %s/%s is not running", ws, tab)
	}

	s := t.srv
	s.mu.Lock()
	prevBackend := s.backendIDLocked()
	var rejectReason string
	switch {
	case target == prevBackend:
		rejectReason = fmt.Sprintf("already using backend %q", target)
	case s.switching:
		rejectReason = "backend switch is already in progress"
	case s.stopping.Load():
		rejectReason = "agent is stopping"
	case !(s.state == "running" || (s.state == "sleeping" && !s.childAlive)):
		rejectReason = "cannot switch backend while state is " + s.state
	case s.turnActive:
		rejectReason = "a turn is in progress"
	case len(s.pending) > 0 || len(s.dbAsks) > 0:
		rejectReason = "a permission ask is pending"
	case len(s.queue) > 0:
		rejectReason = "queued messages are waiting"
	case s.wakeAfter || s.sleepReq || s.restartReq:
		rejectReason = "a lifecycle transition is in progress"
	case s.intr != nil:
		rejectReason = "an interrupt is in progress"
	case s.restore.pending():
		rejectReason = "reload restore is in progress"
	case !req.GetForce() && (s.bgRunning > 0 || s.sched.active(s.timeNow()) > 0):
		rejectReason = "subagents or background jobs are still running"
	}
	if rejectReason != "" {
		s.mu.Unlock()
		return &agentpb.SwitchBackendResponse{
			Switched:    false,
			FromBackend: prevBackend,
			ToBackend:   target,
			Error:       rejectReason,
		}, nil
	}
	s.switching = true
	s.restartPend = nil
	wasRunning := s.state == "running" && s.childAlive
	by := clientLabel(req.GetDeviceLabel())
	s.mu.Unlock()

	var panicErr error
	func() {
		defer func() {
			if r := recover(); r != nil {
				t.handleRecoveredPanic("switch-backend", r)
				panicErr = fmt.Errorf("panic during backend switch: %v", r)
			}
		}()
		s.executeSwitchBackend(req.GetRequestId(), prevBackend, target, by, wasRunning)
	}()
	if panicErr != nil {
		s.mu.Lock()
		s.switching = false
		s.mu.Unlock()
		return &agentpb.SwitchBackendResponse{
			Switched:    false,
			FromBackend: prevBackend,
			ToBackend:   target,
			Error:       panicErr.Error(),
		}, nil
	}

	s.mu.Lock()
	curBackend := s.backendIDLocked()
	model := s.meta.Model
	permMode := s.meta.PermMode
	effort := s.meta.Effort
	be := s.backend
	s.mu.Unlock()

	if curBackend != target {
		return &agentpb.SwitchBackendResponse{
			Switched:    false,
			FromBackend: prevBackend,
			ToBackend:   target,
			Error:       fmt.Sprintf("failed to switch backend from %s to %s", prevBackend, target),
		}, nil
	}
	var caps *agentpb.BackendCapabilities
	if be != nil {
		caps = capsToProto(be.Capabilities())
	}
	return &agentpb.SwitchBackendResponse{
		Switched:       true,
		FromBackend:    prevBackend,
		ToBackend:      target,
		Capabilities:   caps,
		Model:          model,
		PermissionMode: permMode,
		Effort:         effort,
	}, nil
}

// Attach serves a bidirectional attach stream for a supervised tab.
// Disconnecting the client cleanly detaches without stopping the tab or its
// backend child process; re-attaching replays from from_seq and resumes live.
func (d *Daemon) Attach(stream grpc.BidiStreamingServer[agentpb.AttachClientMessage, agentpb.AttachServerMessage]) (retErr error) {
	first, err := stream.Recv()
	if errors.Is(err, io.EOF) {
		return nil
	}
	if err != nil {
		return err
	}
	helloPayload, ok := first.Payload.(*agentpb.AttachClientMessage_Hello)
	if !ok || helloPayload.Hello == nil {
		return status.Error(codes.InvalidArgument, "first attach message must be AttachHello")
	}
	h := helloPayload.Hello
	if !validID(h.GetWs()) || !validID(h.GetTab()) {
		return status.Error(codes.InvalidArgument, "ws and tab must match [a-z0-9-]{1,64}")
	}

	t := d.getTab(h.GetWs(), h.GetTab())
	if t == nil {
		// Transparently resume an active tab persisted across a clean daemon
		// restart/upgrade before serving Attach replay + live streaming.
		if snap, ok := d.peekHandoffTab(tabKey{ws: h.GetWs(), tab: h.GetTab()}); ok && snap.SessionID != "" && snap.Cwd != "" {
			if _, serr := d.StartTab(stream.Context(), &agentpb.StartTabRequest{
				Ws:             snap.Ws,
				Tab:            snap.Tab,
				Cwd:            snap.Cwd,
				Name:           snap.Name,
				Model:          snap.Model,
				PermissionMode: snap.PermissionMode,
				Backend:        snap.Backend,
				Resume:         snap.SessionID,
				Idle:           snap.IdleOverride,
				ExtraArgs:      append([]string(nil), snap.ExtraArgs...),
			}); serr != nil {
				return serr
			}
			t = d.getTab(h.GetWs(), h.GetTab())
		}
	}
	if t == nil {
		return status.Errorf(codes.NotFound, "tab %s/%s is not running", h.GetWs(), h.GetTab())
	}

	defer func() {
		if r := recover(); r != nil {
			t.handleRecoveredPanic("attach-rpc", r)
			retErr = status.Errorf(codes.Internal, "tab %s panic in attach: %v", t.key, r)
		}
	}()

	clientConn, serverConn := net.Pipe()
	defer clientConn.Close()

	// Tear down the pipe if either the daemon shuts down or the client context cancels.
	stopCancel := context.AfterFunc(d.ctx, func() { _ = clientConn.Close() })
	defer stopCancel()
	stopStreamCancel := context.AfterFunc(stream.Context(), func() { _ = clientConn.Close() })
	defer stopStreamCancel()

	// Run server.handleConn inside a per-tab panic boundary.
	t.safeGo("attach-conn", func() {
		defer serverConn.Close()
		t.srv.handleConn(serverConn)
	})

	// Send the JSON hello line expected by server.handleConn.
	protoVer := int(h.GetProtocol())
	if protoVer == 0 {
		protoVer = Protocol
	}
	helloLine, err := json.Marshal(hello{
		Hello: protoVer,
		From:  h.GetFromSeq(),
		Tail:  h.GetTailBytes(),
		Label: clientLabel(h.GetDeviceLabel()),
	})
	if err != nil {
		return status.Errorf(codes.Internal, "marshal hello: %v", err)
	}
	if _, err := clientConn.Write(append(helloLine, '\n')); err != nil {
		return status.Errorf(codes.Unavailable, "attach handshake failed: %v", err)
	}

	var sendMu sync.Mutex
	sendMsg := func(msg *agentpb.AttachServerMessage) error {
		sendMu.Lock()
		defer sendMu.Unlock()
		return stream.Send(msg)
	}

	// Outbound pump: server envelopes -> gRPC AttachServerMessage.
	outErrCh := make(chan error, 1)
	go func() {
		var pumpErr error
		defer func() {
			if r := recover(); r != nil {
				t.handleRecoveredPanic("attach-outbound", r)
				pumpErr = status.Errorf(codes.Internal, "tab %s panic in attach outbound: %v", t.key, r)
			}
			outErrCh <- pumpErr
		}()
		br := bufio.NewReaderSize(clientConn, 256<<10)
		for {
			line, rerr := br.ReadBytes('\n')
			line = bytes.TrimSpace(line)
			if len(line) > 0 {
				if msg, ok := envelopeToAttachServerMessage(line); ok {
					if serr := sendMsg(msg); serr != nil {
						pumpErr = serr
						_ = clientConn.Close()
						return
					}
				}
			}
			if rerr != nil {
				if !errors.Is(rerr, io.EOF) && !errors.Is(rerr, net.ErrClosed) && !errors.Is(rerr, io.ErrClosedPipe) {
					pumpErr = rerr
				}
				return
			}
		}
	}()

	// Inbound pump: gRPC AttachClientMessage -> server.handleConn.
	var inErr error
	for {
		msg, rerr := stream.Recv()
		if errors.Is(rerr, io.EOF) {
			break
		}
		if rerr != nil {
			inErr = rerr
			break
		}
		if ping, ok := msg.Payload.(*agentpb.AttachClientMessage_Ping); ok {
			nowMs := time.Now().UnixMilli()
			ts := nowMs
			if ping.Ping != nil && ping.Ping.TimestampMs != 0 {
				ts = ping.Ping.TimestampMs
			}
			if serr := sendMsg(&agentpb.AttachServerMessage{
				Seq:         0,
				TimestampMs: nowMs,
				Payload: &agentpb.AttachServerMessage_Pong{
					Pong: &agentpb.AttachPong{TimestampMs: ts},
				},
			}); serr != nil {
				inErr = serr
				break
			}
			continue
		}
		line, ok := attachClientMessageToLine(msg)
		if !ok || len(line) == 0 {
			continue
		}
		if hook := t.getAttachHook(); hook != nil {
			var hookPanicked bool
			func() {
				defer func() {
					if r := recover(); r != nil {
						hookPanicked = true
						t.handleRecoveredPanic("attach-input", r)
					}
				}()
				hook(line)
			}()
			if hookPanicked {
				continue
			}
		}
		buf := make([]byte, 0, len(line)+1)
		buf = append(append(buf, bytes.TrimRight(line, "\r\n")...), '\n')
		if _, werr := clientConn.Write(buf); werr != nil {
			if !errors.Is(werr, net.ErrClosed) && !errors.Is(werr, io.ErrClosedPipe) {
				inErr = werr
			}
			break
		}
	}

	// Closing clientConn triggers server.removeClient(c) cleanly while leaving
	// the supervised tab and its backend child process running.
	_ = clientConn.Close()
	outErr := <-outErrCh

	if inErr != nil && stream.Context().Err() == nil && d.ctx.Err() == nil {
		return inErr
	}
	if outErr != nil && stream.Context().Err() == nil && d.ctx.Err() == nil {
		return outErr
	}
	return nil
}

// ---- supervisedTab ---------------------------------------------------------

type supervisedTab struct {
	daemon *Daemon
	key    tabKey
	dir    string
	lk     *os.File
	srv    *server

	quit     chan struct{}
	done     chan struct{}
	stopOnce sync.Once

	hookMu     sync.RWMutex
	eventHook  func(BackendEvent)
	attachHook func([]byte)

	panicMu sync.Mutex
	panics  []tabPanic
}

func (t *supervisedTab) setEventHook(fn func(BackendEvent)) {
	t.hookMu.Lock()
	t.eventHook = fn
	t.hookMu.Unlock()
}

func (t *supervisedTab) setAttachHook(fn func([]byte)) {
	t.hookMu.Lock()
	t.attachHook = fn
	t.hookMu.Unlock()
}

func (t *supervisedTab) getAttachHook() func([]byte) {
	t.hookMu.RLock()
	fn := t.attachHook
	t.hookMu.RUnlock()
	return fn
}

func (t *supervisedTab) safeGo(where string, fn func()) {
	go func() {
		defer t.recoverPanic(where)
		fn()
	}()
}

func (t *supervisedTab) recoverPanic(where string) {
	if r := recover(); r != nil {
		t.handleRecoveredPanic(where, r)
	}
}

func (t *supervisedTab) handleRecoveredPanic(where string, r any) {
	msg := fmt.Sprintf("tab %s panic in %s: %v", t.key, where, r)
	stack := string(debug.Stack())
	t.panicMu.Lock()
	t.panics = append(t.panics, tabPanic{
		At:    time.Now(),
		Where: where,
		Error: msg,
		Stack: stack,
	})
	t.panicMu.Unlock()

	fmt.Fprintf(os.Stderr, "jeansh-agent daemon: %s\n%s\n", msg, stack)

	// Surface a structured error event to attached clients of this tab without
	// risking deadlock if s.mu was held by the panicking goroutine. A brief
	// retry window handles normal contention with sibling goroutines.
	if t.srv != nil {
		acquired := false
		for i := 0; i < 40; i++ {
			if t.srv.mu.TryLock() {
				acquired = true
				break
			}
			time.Sleep(5 * time.Millisecond)
		}
		if acquired {
			t.srv.emitRelayLocked(map[string]any{
				"relay":  "error",
				"reason": msg,
				"where":  where,
			})
			t.srv.mu.Unlock()
		}
	}
}

func (t *supervisedTab) panicHistory() []tabPanic {
	t.panicMu.Lock()
	out := append([]tabPanic(nil), t.panics...)
	t.panicMu.Unlock()
	return out
}

// onBackendEvent wraps server.onBackendEvent inside a strict per-tab recover()
// boundary so a panic on one tab's backend pump never terminates sibling tabs
// or crashes the daemon process.
func (t *supervisedTab) onBackendEvent(ev BackendEvent) {
	defer t.recoverPanic("backend-event")
	observeBackendEventForTaint(t.key.ws, t.key.tab, ev)
	t.hookMu.RLock()
	hook := t.eventHook
	t.hookMu.RUnlock()
	if hook != nil {
		hook(ev)
	}
	t.srv.onBackendEvent(ev)
}

func (t *supervisedTab) tabInfo() *agentpb.TabInfo {
	s := t.srv
	s.mu.Lock()
	m := *s.meta
	if m.Turn != nil {
		tv := *m.Turn
		m.Turn = &tv
	}
	if m.ExitCode != nil {
		ec := *m.ExitCode
		m.ExitCode = &ec
	}
	m.State = s.state
	s.mu.Unlock()
	return metaToTabInfo(t.dir, &m, true)
}

func (t *supervisedTab) requestStop() {
	t.stopOnce.Do(func() {
		s := t.srv
		s.stopping.Store(true)
		s.mu.Lock()
		s.emitRelayLocked(map[string]any{"relay": "stopping"})
		if s.limit.Waiting {
			s.emitRelayLocked(map[string]any{"relay": "limit", "state": "none"})
		}
		if !s.childAlive {
			s.meta.Exited = true
			s.setStateLocked("exited")
		}
		s.mu.Unlock()
		s.closeStdin()
		time.AfterFunc(stdinGrace, func() { s.killChild(false) })
		time.AfterFunc(stdinGrace+termGrace, func() { s.killChild(true) })
		close(t.quit)
	})
}

func (t *supervisedTab) stop() {
	t.requestStop()
	<-t.done
}

func (t *supervisedTab) runLoop() {
	defer close(t.done)
	defer t.cleanup()
	defer t.recoverPanic("supervisor")

	s := t.srv
	var lastState string
	emptySince := time.Now()
	checked := time.Now()
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()

	for {
		select {
		case <-t.quit:
			return
		case <-tick.C:
		}
		s.mu.Lock()
		st, n := s.state, len(s.clients)
		if n > 0 || st != lastState {
			emptySince = time.Now()
		}
		lastState = st
		if st == "running" {
			if s.sleepable() != "" {
				s.idleFrom = time.Time{}
			} else if s.idleFrom.IsZero() {
				s.idleFrom = time.Now()
			}
		}
		var write [][]byte
		if l := s.jobsSyncLocked(); l != nil {
			write = append(write, l)
		}
		if l := s.wakeupSyncLocked(); l != nil {
			write = append(write, l)
		}
		if l := s.limitTickLocked(); l != nil {
			write = append(write, l)
		}
		if l := s.outboxTickLocked(); l != nil {
			write = append(write, l)
		}
		st = s.state
		s.statusLocked(false)
		s.schedSyncLocked()
		if l := s.restoreTickLocked(); l != nil {
			write = append(write, l)
			st = s.state
		}
		switch {
		case st == "running" && s.restartPend != nil && s.restartable() == "":
			p := s.restartPend
			s.restartPend = nil
			s.applyRestartLocked(p.perm, p.by)
			s.statusLocked(true)
		case st == "running" && s.signInDueLocked():
			s.restartKeepingLocked()
		case st == "running" && s.idleLocked():
			s.beginSleepLocked()
		case s.claudeReloadDueLocked():
			s.claudeReloadLocked()
		case st == "sleeping" && !s.childAlive && n == 0 && !s.owesLocked() && time.Since(emptySince) >= sleepGrace(),
			st == "exited" && n == 0 && time.Since(emptySince) >= lingerGrace():
			s.mu.Unlock()
			return
		}
		s.mu.Unlock()
		for _, l := range write {
			s.writeClaude(l)
		}
		if st == "running" && time.Since(checked) >= versionEvery() {
			checked = time.Now()
			t.safeGo("check-version", s.checkVersion)
		}
	}
}

func (t *supervisedTab) cleanup() {
	s := t.srv
	// Remove from daemon registry if still pointing at this instance.
	t.daemon.mu.Lock()
	if t.daemon.tabs[t.key] == t {
		delete(t.daemon.tabs, t.key)
	}
	t.daemon.mu.Unlock()

	if s.stopping.Load() {
		<-s.currentDone()
	}
	s.closeClients()
	if be := s.activeBackend(); be != nil {
		if rc, ok := be.(interface{ closeResources() }); ok {
			rc.closeResources()
		}
	}
	s.mu.Lock()
	if s.logF != nil {
		_ = s.logF.Sync()
		_ = s.logF.Close()
		s.logF = nil
	}
	s.mu.Unlock()
	_ = os.Remove(filepath.Join(t.dir, "ready"))
	_ = os.Remove(filepath.Join(t.dir, "pid"))
	if t.lk != nil {
		_ = t.lk.Close()
	}
}

// ---- Attach envelope / message conversion ----------------------------------

func envelopeToAttachServerMessage(line []byte) (*agentpb.AttachServerMessage, bool) {
	var env struct {
		Seq uint64          `json:"seq"`
		Ev  json.RawMessage `json:"ev"`
		TS  string          `json:"ts"`
	}
	if json.Unmarshal(line, &env) != nil || len(env.Ev) == 0 {
		return nil, false
	}

	var probe struct {
		Relay             string               `json:"relay"`
		Backend           string               `json:"backend"`
		To                string               `json:"to"`
		Reason            string               `json:"reason"`
		Error             string               `json:"error"`
		Message           string               `json:"message"`
		RequestID         string               `json:"request_id"`
		TS                string               `json:"ts"`
		Modes             []string             `json:"modes"`
		SupportsBypass    bool                 `json:"supports_bypass"`
		SupportsUltracode bool                 `json:"supports_ultracode"`
		SupportsEffort    bool                 `json:"supports_effort"`
		Capabilities      *BackendCapabilities `json:"capabilities"`
	}
	_ = json.Unmarshal(env.Ev, &probe)

	tsMs := time.Now().UnixMilli()
	for _, tsStr := range []string{env.TS, probe.TS} {
		if tsStr != "" {
			if parsed, err := time.Parse(time.RFC3339Nano, tsStr); err == nil {
				tsMs = parsed.UnixMilli()
				break
			}
		}
	}

	if probe.Relay != "" {
		backend := probe.Backend
		if backend == "" {
			backend = probe.To
		}
		reason := probe.Reason
		if reason == "" {
			reason = probe.Error
		}
		if reason == "" {
			reason = probe.Message
		}
		re := &agentpb.RelayEvent{
			RelayType:  probe.Relay,
			Backend:    backend,
			Reason:     reason,
			RequestId:  probe.RequestID,
			DetailJson: append([]byte(nil), env.Ev...),
		}
		if probe.Capabilities != nil {
			re.Capabilities = capsToProto(*probe.Capabilities)
		} else if probe.Relay == "backend_info" {
			re.Capabilities = &agentpb.BackendCapabilities{
				Backend:           probe.Backend,
				Modes:             append([]string(nil), probe.Modes...),
				SupportsBypass:    probe.SupportsBypass,
				SupportsUltracode: probe.SupportsUltracode,
				SupportsEffort:    probe.SupportsEffort,
			}
		}
		return &agentpb.AttachServerMessage{
			Seq:         env.Seq,
			TimestampMs: tsMs,
			Payload: &agentpb.AttachServerMessage_RelayEvent{
				RelayEvent: re,
			},
		}, true
	}

	return &agentpb.AttachServerMessage{
		Seq:         env.Seq,
		TimestampMs: tsMs,
		Payload: &agentpb.AttachServerMessage_RawJson{
			RawJson: append([]byte(nil), env.Ev...),
		},
	}, true
}

func attachClientMessageToLine(msg *agentpb.AttachClientMessage) ([]byte, bool) {
	if msg == nil {
		return nil, false
	}
	switch p := msg.Payload.(type) {
	case *agentpb.AttachClientMessage_RawJson:
		return p.RawJson, len(p.RawJson) > 0
	case *agentpb.AttachClientMessage_Control:
		c := p.Control
		if c == nil {
			return nil, false
		}
		switch c.GetSubtype() {
		case "set_model":
			b, _ := json.Marshal(map[string]any{
				"type":       "control_request",
				"request_id": c.GetRequestId(),
				"request":    map[string]any{"subtype": "set_model", "model": c.GetModel()},
			})
			return b, true
		case "set_permission_mode":
			b, _ := json.Marshal(map[string]any{
				"type":       "control_request",
				"request_id": c.GetRequestId(),
				"request":    map[string]any{"subtype": "set_permission_mode", "mode": c.GetPermissionMode()},
			})
			return b, true
		case "set_effort":
			var eff any = c.GetEffort()
			if c.GetEffort() == "" {
				eff = nil
			}
			b, _ := json.Marshal(map[string]any{
				"type":       "control_request",
				"request_id": c.GetRequestId(),
				"request": map[string]any{
					"subtype":  "apply_flag_settings",
					"settings": map[string]any{"effortLevel": eff},
				},
			})
			return b, true
		case "interrupt", "send_now":
			req := map[string]any{"subtype": "interrupt"}
			if c.GetSendNow() || c.GetSubtype() == "send_now" {
				req["send_now"] = true
				if c.GetMessageUuid() != "" {
					req["message_uuid"] = c.GetMessageUuid()
				}
			}
			b, _ := json.Marshal(map[string]any{
				"type":       "control_request",
				"request_id": c.GetRequestId(),
				"request":    req,
			})
			return b, true
		case "switch_backend":
			var params struct {
				Backend string `json:"backend"`
				Force   bool   `json:"force"`
			}
			_ = json.Unmarshal(c.GetParamsJson(), &params)
			b, _ := json.Marshal(map[string]any{
				"type":       "jeansh_switch_backend",
				"request_id": c.GetRequestId(),
				"backend":    params.Backend,
				"force":      params.Force,
			})
			return b, true
		default:
			if len(c.GetParamsJson()) > 0 && json.Valid(c.GetParamsJson()) {
				return c.GetParamsJson(), true
			}
			b, _ := json.Marshal(map[string]any{
				"type":       "control_request",
				"request_id": c.GetRequestId(),
				"request":    map[string]any{"subtype": c.GetSubtype()},
			})
			return b, true
		}
	case *agentpb.AttachClientMessage_PermissionResponse:
		pr := p.PermissionResponse
		if pr == nil {
			return nil, false
		}
		behavior := pr.GetBehavior()
		if behavior == "" {
			if pr.GetAllow() {
				behavior = "allow"
			} else {
				behavior = "deny"
			}
		}
		inner := map[string]any{"behavior": behavior}
		if pr.GetMessage() != "" {
			inner["message"] = pr.GetMessage()
		}
		if len(pr.GetUpdatedInputJson()) > 0 && json.Valid(pr.GetUpdatedInputJson()) {
			inner["updatedInput"] = json.RawMessage(pr.GetUpdatedInputJson())
		} else if behavior == "allow" {
			inner["updatedInput"] = map[string]any{}
		}
		if len(pr.GetUpdatedPermissionsJson()) > 0 && json.Valid(pr.GetUpdatedPermissionsJson()) {
			inner["updatedPermissions"] = json.RawMessage(pr.GetUpdatedPermissionsJson())
		}
		b, _ := json.Marshal(map[string]any{
			"type": "control_response",
			"response": map[string]any{
				"subtype":    "success",
				"request_id": pr.GetRequestId(),
				"response":   inner,
			},
		})
		return b, true
	}
	return nil, false
}

// ---- CLI entry point -------------------------------------------------------

// cmdDaemon implements `jeansh-agent daemon [install|uninstall|status|restart|stop] [--sock <path>]`,
// either managing the OS background service or running the persistent
// single-process tab supervisor in the foreground until SIGINT or SIGTERM.
func cmdDaemon(args []string) int {
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		switch args[0] {
		case "install":
			return cmdDaemonInstall(args[1:])
		case "uninstall":
			return cmdDaemonUninstall(args[1:])
		case "status":
			return cmdDaemonStatus(args[1:])
		case "stop":
			return cmdDaemonStop(args[1:])
		case "restart":
			return cmdDaemonRestart(args[1:])
		default:
			return fail(2, "daemon: unknown subcommand %q (want install|uninstall|status|restart|stop)", args[0])
		}
	}

	os.Unsetenv("TMUX")
	os.Unsetenv("TMUX_PANE")
	fs := flag.NewFlagSet("daemon", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	sockPath := fs.String("sock", "", "path to daemon Unix domain socket (default ~/.local/state/jeansh/daemon.sock)")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		return fail(2, "daemon: unexpected arguments: %v", fs.Args())
	}

	signal.Ignore(syscall.SIGHUP, syscall.SIGPIPE)
	d, err := StartDaemon(DaemonConfig{SocketPath: *sockPath})
	if err != nil {
		return fail(1, "daemon: %v", err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	<-ctx.Done()

	shutCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = d.Shutdown(shutCtx)
	return 0
}
