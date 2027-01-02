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
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const (
	daemonCLITimeout       = 30 * time.Second
	daemonAutostartTimeout = 5 * time.Second
)

// daemonSocketPath returns the active daemon Unix domain socket path, honoring
// JEANSH_DAEMON_SOCK when set and otherwise defaulting to defaultDaemonSocketPath().
func daemonSocketPath() string {
	if p := strings.TrimSpace(os.Getenv("JEANSH_DAEMON_SOCK")); p != "" {
		return p
	}
	return defaultDaemonSocketPath()
}

func envBool(name string) bool {
	switch strings.ToLower(strings.TrimSpace(os.Getenv(name))) {
	case "1", "true", "yes", "on":
		return true
	default:
		return false
	}
}

func probeDaemonSocket(sockPath string) bool {
	conn, err := net.DialTimeout("unix", sockPath, daemonSocketProbeTimeout)
	if err != nil {
		return false
	}
	_ = conn.Close()
	return true
}

// stripDaemonFlag extracts any --daemon / -daemon flag appearing before a bare
// "--" separator, returning the remaining args and whether --daemon was requested.
func stripDaemonFlag(args []string) ([]string, bool) {
	out := make([]string, 0, len(args))
	forced := false
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			out = append(out, args[i:]...)
			break
		}
		switch a {
		case "--daemon", "-daemon":
			forced = true
			continue
		case "--daemon=true", "--daemon=1", "-daemon=true", "-daemon=1":
			forced = true
			continue
		case "--daemon=false", "--daemon=0", "-daemon=false", "-daemon=0":
			continue
		}
		out = append(out, a)
	}
	return out, forced
}

// autoStartDaemon spawns `jeansh-agent daemon --sock <sockPath>` detached in the
// background and waits until the socket accepts connections.
func autoStartDaemon(sockPath string) error {
	dir := filepath.Dir(sockPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create daemon dir: %w", err)
	}
	self, err := os.Executable()
	if err != nil {
		return fmt.Errorf("locate executable: %w", err)
	}
	errf, err := os.OpenFile(filepath.Join(dir, "daemon.err"), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return fmt.Errorf("open daemon.err: %w", err)
	}
	defer errf.Close()

	var cmd *exec.Cmd
	for _, attr := range daemonAttrs() {
		cmd = exec.Command(self, "daemon", "--sock", sockPath)
		cmd.Dir = dir
		cmd.Stdout, cmd.Stderr = errf, errf
		cmd.SysProcAttr = attr
		if err = cmd.Start(); err == nil {
			break
		}
	}
	if err != nil {
		return fmt.Errorf("start daemon: %w", err)
	}
	exited := make(chan struct{})
	go func(c *exec.Cmd) { _ = c.Wait(); close(exited) }(cmd)

	deadline := time.After(daemonAutostartTimeout)
	tick := time.NewTicker(25 * time.Millisecond)
	defer tick.Stop()
	for {
		if probeDaemonSocket(sockPath) {
			return nil
		}
		select {
		case <-exited:
			if probeDaemonSocket(sockPath) {
				return nil
			}
			return fmt.Errorf("daemon exited during autostart (see %s)", filepath.Join(dir, "daemon.err"))
		case <-deadline:
			return fmt.Errorf("daemon did not become ready at %s within %v", sockPath, daemonAutostartTimeout)
		case <-tick.C:
		}
	}
}

// connectDaemonForCLI checks whether the current CLI command should route
// through the persistent daemon over daemon.sock. When routed == false, the
// caller must preserve legacy per-tab behavior.
func connectDaemonForCLI(force bool) (client agentpb.AgentDaemonClient, cleanup func(), routed bool, err error) {
	sockPath := daemonSocketPath()
	wantForce := force || envBool("JEANSH_DAEMON")
	wantAuto := envBool("JEANSH_DAEMON_AUTOSTART")

	live := probeDaemonSocket(sockPath)
	if !live && wantAuto {
		if aerr := autoStartDaemon(sockPath); aerr != nil {
			return nil, nil, true, aerr
		}
		live = true
	}
	if !live {
		if wantForce {
			return nil, nil, true, fmt.Errorf("daemon is not running at %s", sockPath)
		}
		return nil, nil, false, nil
	}

	conn, derr := DialUnixGRPC(sockPath)
	if derr != nil {
		return nil, nil, true, derr
	}
	return agentpb.NewAgentDaemonClient(conn), func() { _ = conn.Close() }, true, nil
}

// ---- Backwards-compatible CLI shims ----------------------------------------

func tryDaemonList(args []string, force bool) (int, bool) {
	args, flagForce := stripDaemonFlag(args)
	client, cleanup, routed, err := connectDaemonForCLI(force || flagForce)
	if !routed {
		return 0, false
	}
	if err != nil {
		return fail(1, "list: %v", err), true
	}
	defer cleanup()

	fs := newFlags("list")
	only := fs.String("ws", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "list: %v", err), true
	}

	ctx, cancel := context.WithTimeout(context.Background(), daemonCLITimeout)
	defer cancel()
	resp, err := client.ListTabs(ctx, &agentpb.ListTabsRequest{Ws: *only})
	if err != nil {
		return fail(1, "list: %v", err), true
	}

	type row struct {
		Ws              string `json:"ws"`
		Tab             string `json:"tab"`
		Backend         string `json:"backend"`
		Session         string `json:"session"`
		Pid             int    `json:"pid"`
		ClaudePid       int    `json:"claude_pid"`
		Alive           bool   `json:"alive"`
		State           string `json:"state"`
		IdleSecs        int64  `json:"idle_secs"`
		IdleSet         string `json:"idle_set,omitempty"`
		Bg              int    `json:"bg,omitempty"`
		Cron            int    `json:"cron,omitempty"`
		NextRun         int64  `json:"next_run,omitempty"`
		SleepAt         int64  `json:"sleep_at,omitempty"`
		RestartPending  string `json:"restart_pending,omitempty"`
		Turn            *bool  `json:"turn,omitempty"`
		Asking          int    `json:"asking,omitempty"`
		Jobs            int    `json:"jobs,omitempty"`
		ClaudeInstalled string `json:"claude_installed,omitempty"`
		Limit           string `json:"limit,omitempty"`
		LimitAt         int64  `json:"limit_at,omitempty"`
		NeedsReload     bool   `json:"needs_reload,omitempty"`
		Cwd             string `json:"cwd"`
		Name            string `json:"name,omitempty"`
		Started         string `json:"started"`
		Exited          bool   `json:"exited"`
		ExitCode        *int   `json:"exit_code,omitempty"`
	}
	rows := make([]row, 0, len(resp.GetTabs()))
	for _, ti := range resp.GetTabs() {
		r := row{
			Ws:              ti.GetWs(),
			Tab:             ti.GetTab(),
			Backend:         ti.GetBackend(),
			Session:         ti.GetSession(),
			Pid:             int(ti.GetPid()),
			ClaudePid:       int(ti.GetClaudePid()),
			Alive:           ti.GetAlive(),
			State:           ti.GetState(),
			IdleSecs:        ti.GetIdleSecs(),
			IdleSet:         ti.GetIdleSet(),
			Bg:              int(ti.GetBg()),
			Cron:            int(ti.GetCron()),
			NextRun:         ti.GetNextRunMs(),
			SleepAt:         ti.GetSleepAtMs(),
			RestartPending:  ti.GetRestartPending(),
			Asking:          int(ti.GetAsking()),
			Jobs:            int(ti.GetJobs()),
			ClaudeInstalled: ti.GetClaudeInstalled(),
			Limit:           ti.GetLimit(),
			LimitAt:         ti.GetLimitAtMs(),
			NeedsReload:     ti.GetNeedsReload(),
			Cwd:             ti.GetCwd(),
			Name:            ti.GetName(),
			Started:         ti.GetStarted(),
			Exited:          ti.GetExited(),
		}
		if ti.Turn != nil {
			tv := ti.GetTurn()
			r.Turn = &tv
		}
		if ti.ExitCode != nil {
			ec := int(ti.GetExitCode())
			r.ExitCode = &ec
		}
		rows = append(rows, r)
	}
	return printJSON(map[string]any{"agents": rows}), true
}

func tryDaemonStart(args []string, force bool) (int, bool) {
	args, flagForce := stripDaemonFlag(args)
	client, cleanup, routed, err := connectDaemonForCLI(force || flagForce)
	if !routed {
		return 0, false
	}
	if err != nil {
		return fail(1, "start: %v", err), true
	}
	defer cleanup()

	args, extra := splitDashDash(args)
	fs := newFlags("start")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	cwd := fs.String("cwd", "", "")
	name := fs.String("name", "", "")
	model := fs.String("model", "", "")
	perm := fs.String("permission-mode", "", "")
	effort := fs.String("effort", "", "")
	backend := fs.String("backend", "", "")
	provider := fs.String("provider", "", "")
	resume := fs.String("resume", "", "")
	idle := fs.String("idle", "", "")
	via := fs.String("via", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "start: %v", err), true
	}
	if *provider != "" {
		if !validID(*provider) {
			return fail(2, "start: --provider must match [a-z0-9-]{1,64}"), true
		}
		target := BackendClaudeAPIPrefix + *provider
		if *backend != "" && *backend != target {
			return fail(2, "start: --backend %q conflicts with --provider %q", *backend, *provider), true
		}
		*backend = target
	}
	if *effort != "" && !effortOK[*effort] {
		return fail(2, "start: --effort must be low, medium, high, xhigh or max"), true
	}
	if *effort != "" && !hasFlag(extra, "--effort") {
		extra = append(append([]string(nil), extra...), "--effort", *effort)
	}

	ctx, cancel := context.WithTimeout(context.Background(), daemonCLITimeout)
	defer cancel()
	resp, err := client.StartTab(ctx, &agentpb.StartTabRequest{
		Ws:             *ws,
		Tab:            *tab,
		Cwd:            *cwd,
		Name:           *name,
		Model:          *model,
		PermissionMode: *perm,
		Backend:        *backend,
		Resume:         *resume,
		Idle:           *idle,
		Via:            *via,
		ExtraArgs:      extra,
	})
	if err != nil {
		if st, ok := status.FromError(err); ok && st.Code() == codes.InvalidArgument {
			return fail(2, "start: %s", st.Message()), true
		}
		return fail(1, "start: %v", err), true
	}
	out := map[string]any{
		"session_id":  resp.GetSession(),
		"agent":       resp.GetAgent(),
		"was_running": resp.GetWasRunning(),
	}
	if resp.GetSession() == "" {
		if m, merr := readMeta(agentDir(*ws, *tab)); merr == nil && m.ForkOf != "" {
			out["fork_of"] = m.ForkOf
		}
	}
	return printJSON(out), true
}

func tryDaemonStop(args []string, force bool) (int, bool) {
	args, flagForce := stripDaemonFlag(args)
	client, cleanup, routed, err := connectDaemonForCLI(force || flagForce)
	if !routed {
		return 0, false
	}
	if err != nil {
		return fail(1, "stop: %v", err), true
	}
	defer cleanup()

	fs := newFlags("stop")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	reload := fs.Bool("reload", false, "")
	ifIdle := fs.Bool("if-idle", false, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "stop: %v", err), true
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "stop: --ws and --tab must match [a-z0-9-]{1,64}"), true
	}

	ctx, cancel := context.WithTimeout(context.Background(), daemonCLITimeout)
	defer cancel()
	resp, err := client.StopTab(ctx, &agentpb.StopTabRequest{
		Ws:     *ws,
		Tab:    *tab,
		Reload: *reload,
		IfIdle: *ifIdle,
	})
	if err != nil {
		return fail(1, "stop: %v", err), true
	}
	if resp.GetBusy() {
		printJSON(map[string]any{"code": codeBusy, "error": resp.GetError()})
		fmt.Fprintln(os.Stderr, "jeansh-agent: stop:", resp.GetError())
		return exitBusy, true
	}
	return printJSON(map[string]any{
		"stopped":   resp.GetStopped(),
		"was_alive": resp.GetWasAlive(),
	}), true
}

func attachServerMessageToEnvelopeLine(msg *agentpb.AttachServerMessage) ([]byte, bool) {
	if msg == nil {
		return nil, false
	}
	var ev json.RawMessage
	switch p := msg.Payload.(type) {
	case *agentpb.AttachServerMessage_RawJson:
		if len(p.RawJson) == 0 {
			return nil, false
		}
		ev = json.RawMessage(p.RawJson)
	case *agentpb.AttachServerMessage_RelayEvent:
		re := p.RelayEvent
		if re == nil {
			return nil, false
		}
		if len(re.GetDetailJson()) > 0 && json.Valid(re.GetDetailJson()) {
			ev = json.RawMessage(re.GetDetailJson())
		} else {
			m := map[string]any{"relay": re.GetRelayType()}
			if re.GetBackend() != "" {
				m["backend"] = re.GetBackend()
			}
			if re.GetReason() != "" {
				m["reason"] = re.GetReason()
			}
			if re.GetRequestId() != "" {
				m["request_id"] = re.GetRequestId()
			}
			b, _ := json.Marshal(m)
			ev = json.RawMessage(b)
		}
	default:
		return nil, false
	}

	env := map[string]any{"ev": ev}
	if msg.GetSeq() > 0 {
		env["seq"] = msg.GetSeq()
	}
	b, err := json.Marshal(env)
	if err != nil {
		return nil, false
	}
	return append(b, '\n'), true
}

func tryDaemonAttach(args []string, force bool) (int, bool) {
	args, flagForce := stripDaemonFlag(args)
	client, cleanup, routed, err := connectDaemonForCLI(force || flagForce)
	if !routed {
		return 0, false
	}
	if err != nil {
		return fail(1, "attach: %v", err), true
	}
	defer cleanup()

	fs := newFlags("attach")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	from := fs.Uint64("from", 0, "")
	tail := fs.Int64("tail", 0, "")
	label := fs.String("label", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "attach: %v", err), true
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "attach: --ws and --tab must match [a-z0-9-]{1,64}"), true
	}
	if *label == "" {
		*label = "client-" + strconv.Itoa(os.Getpid())
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	stream, err := client.Attach(ctx)
	if err != nil {
		return fail(1, "attach: %v", err), true
	}
	if err := stream.Send(&agentpb.AttachClientMessage{
		Payload: &agentpb.AttachClientMessage_Hello{
			Hello: &agentpb.AttachHello{
				Ws:          *ws,
				Tab:         *tab,
				FromSeq:     *from,
				TailBytes:   max(0, *tail),
				DeviceLabel: *label,
				Protocol:    Protocol,
			},
		},
	}); err != nil {
		return fail(1, "attach: %v", err), true
	}

	// Read stdin lines and forward as raw_json; closing stdin ends attach cleanly.
	go func() {
		br := bufio.NewReaderSize(os.Stdin, 256<<10)
		for {
			line, rerr := br.ReadBytes('\n')
			trimmed := bytes.TrimSpace(line)
			if len(trimmed) > 0 {
				if serr := stream.Send(&agentpb.AttachClientMessage{
					Payload: &agentpb.AttachClientMessage_RawJson{
						RawJson: append([]byte(nil), trimmed...),
					},
				}); serr != nil {
					cancel()
					return
				}
			}
			if rerr != nil {
				_ = stream.CloseSend()
				cancel()
				return
			}
		}
	}()

	for {
		msg, rerr := stream.Recv()
		if errors.Is(rerr, io.EOF) {
			return 0, true
		}
		if rerr != nil {
			if ctx.Err() != nil {
				return 0, true
			}
			if st, ok := status.FromError(rerr); ok && st.Code() == codes.NotFound {
				return fail(1, "attach: agent %s/%s is not running", *ws, *tab), true
			}
			return fail(1, "attach: %v", rerr), true
		}
		if line, ok := attachServerMessageToEnvelopeLine(msg); ok {
			_, _ = os.Stdout.Write(line)
		}
	}
}

func tryDaemonWS(args []string, force bool) (int, bool) {
	args, flagForce := stripDaemonFlag(args)
	if len(args) == 0 {
		return 0, false
	}
	sub, rest := args[0], args[1:]
	// Only list, get, and put have AgentDaemon RPCs; delete and pref fall
	// through to legacy cmdWS.
	if sub != "list" && sub != "get" && sub != "put" {
		return 0, false
	}

	client, cleanup, routed, err := connectDaemonForCLI(force || flagForce)
	if !routed {
		return 0, false
	}
	if err != nil {
		return fail(1, "ws %s: %v", sub, err), true
	}
	defer cleanup()

	ctx, cancel := context.WithTimeout(context.Background(), daemonCLITimeout)
	defer cancel()

	if sub == "list" {
		resp, err := client.GetWorkspaces(ctx, &agentpb.GetWorkspacesRequest{})
		if err != nil {
			return fail(1, "ws list: %v", err), true
		}
		docs := make([]json.RawMessage, 0, len(resp.GetWorkspaces()))
		for _, w := range resp.GetWorkspaces() {
			if len(w.GetJsonPayload()) > 0 {
				docs = append(docs, json.RawMessage(w.GetJsonPayload()))
			}
		}
		var prefs any = readPrefs()
		if len(resp.GetPrefsJson()) > 0 && json.Valid(resp.GetPrefsJson()) {
			prefs = json.RawMessage(resp.GetPrefsJson())
		}
		return printJSON(map[string]any{"workspaces": docs, "prefs": prefs}), true
	}

	if len(rest) == 0 {
		return fail(exitUsage, "ws %s: missing id", sub), true
	}
	id := rest[0]
	fs := newFlags("ws " + sub)
	ifUpdated := fs.String("if-updated", "", "")
	if err := fs.Parse(rest[1:]); err != nil {
		return fail(exitUsage, "ws %s: %v", sub, err), true
	}
	if !validID(id) {
		return fail(exitUsage, "ws %s: id must match [a-z0-9-]{1,64}", sub), true
	}
	ifSet := false
	fs.Visit(func(f *flag.Flag) {
		if f.Name == "if-updated" {
			ifSet = true
		}
	})

	switch sub {
	case "get":
		resp, err := client.GetWorkspaces(ctx, &agentpb.GetWorkspacesRequest{WorkspaceId: id})
		if err != nil {
			if st, ok := status.FromError(err); ok && st.Code() == codes.NotFound {
				return fail(exitNotFound, "workspace %s not found", id), true
			}
			return fail(1, "ws get: %v", err), true
		}
		if len(resp.GetWorkspaces()) == 0 {
			return fail(exitNotFound, "workspace %s not found", id), true
		}
		os.Stdout.Write(resp.GetWorkspaces()[0].GetJsonPayload())
		fmt.Println()
		return 0, true

	case "put":
		body, err := io.ReadAll(io.LimitReader(os.Stdin, maxWorkspaceBytes+1))
		if err != nil || len(body) > maxWorkspaceBytes {
			return fail(exitUsage, "ws put: body unreadable or over 1 MiB"), true
		}
		cond := ""
		if ifSet {
			cond = *ifUpdated
		}
		resp, err := client.PutWorkspaces(ctx, &agentpb.WorkspacesPayload{
			Workspaces: []*agentpb.WorkspaceDocument{
				{
					Id:          id,
					IfUpdated:   cond,
					JsonPayload: body,
				},
			},
		})
		if err != nil {
			if st, ok := status.FromError(err); ok && st.Code() == codes.InvalidArgument {
				return fail(exitUsage, "ws put: %s", st.Message()), true
			}
			return fail(1, "ws put: %v", err), true
		}
		if resp.GetConflict() {
			return conflict(resp.GetConflictUpdated()), true
		}
		if len(resp.GetWorkspaces()) > 0 {
			os.Stdout.Write(resp.GetWorkspaces()[0].GetJsonPayload())
			fmt.Println()
		}
		return 0, true
	}

	return 0, false
}
