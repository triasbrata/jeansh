package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func attachTestTab(t *testing.T, d *Daemon, ws, tab, name, backend, mode, state, cwd string, spawnedByBus, readOnly bool) (*supervisedTab, *recordingBusBackend) {
	t.Helper()
	dir := agentDir(ws, tab)
	if err := mkPrivDirs(agentsRoot(), dir); err != nil {
		t.Fatal(err)
	}
	be := &recordingBusBackend{id: backend}
	s := &server{
		dir:       dir,
		backend:   be,
		state:     state,
		busDaemon: d,
		clients:   map[*client]struct{}{},
		pending:   map[string]bool{},
		dbAsks:    map[string]bool{},
		meta: &meta{
			Ws:           ws,
			Tab:          tab,
			Name:         name,
			Backend:      backend,
			PermMode:     mode,
			SessionID:    uuidV4(),
			Cwd:          cwd,
			State:        state,
			SpawnedByBus: spawnedByBus,
			BusReadOnly:  readOnly,
		},
		stopFn: func() {},
	}
	if err := writeMeta(dir, s.meta); err != nil {
		t.Fatal(err)
	}
	if _, err := ensureBusState(ws, tab); err != nil {
		t.Fatal(err)
	}
	if spawnedByBus || readOnly {
		busFileMu.Lock()
		bst, _ := busStateLockedRead(dir)
		bst.SpawnedByBus = spawnedByBus
		bst.ReadOnly = readOnly
		if spawnedByBus {
			f := false
			bst.CanSpawn = &f
			bst.SpawnDepth = 1
		}
		_ = busStateLockedWrite(dir, bst)
		busFileMu.Unlock()
	}
	st := &supervisedTab{
		daemon: d,
		key:    tabKey{ws: ws, tab: tab},
		dir:    dir,
		srv:    s,
		quit:   make(chan struct{}),
		done:   make(chan struct{}),
	}
	d.mu.Lock()
	d.tabs[st.key] = st
	d.mu.Unlock()
	go func() {
		<-st.quit
		close(st.done)
	}()
	return st, be
}

func readBusEvents(dir string) []map[string]any {
	b, err := os.ReadFile(ledgerPath(dir))
	if err != nil {
		return nil
	}
	var out []map[string]any
	for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		if line == "" || !strings.Contains(line, busEventLedgerSub) {
			continue
		}
		var e LedgerEntry
		if json.Unmarshal([]byte(line), &e) == nil && e.Type == busLedgerType && e.Subtype == busEventLedgerSub {
			var p map[string]any
			if json.Unmarshal(e.ToolUseResult, &p) == nil {
				out = append(out, p)
			}
		}
	}
	return out
}

func TestBusGuardDepthCapAndCanSpawn(t *testing.T) {
	setupDaemonTestEnv(t)
	t.Setenv("JEANSH_BUS_MAX_DEPTH", "") // default = 1

	cfg := readBusHostConfig()
	if cfg.MaxDepth != 1 {
		t.Fatalf("default MaxDepth = %d; want 1", cfg.MaxDepth)
	}

	// Root tab can spawn depth=1 worker, which defaults to can_spawn=false.
	depth, canSpawn, err := checkBusSpawnDepth("ws1", "root", false, cfg)
	if err != nil || depth != 1 || canSpawn {
		t.Fatalf("root->worker default: depth=%d canSpawn=%v err=%v", depth, canSpawn, err)
	}

	// Even if root asks allowSpawn=true, max depth=1 keeps child can_spawn=false.
	depth, canSpawn, err = checkBusSpawnDepth("ws1", "root", true, cfg)
	if err != nil || depth != 1 || canSpawn {
		t.Fatalf("root->worker allowSpawn at maxDepth=1: depth=%d canSpawn=%v err=%v", depth, canSpawn, err)
	}

	// Seed worker as depth=1, can_spawn=false.
	if _, err := ensureBusState("ws1", "worker1"); err != nil {
		t.Fatal(err)
	}
	busFileMu.Lock()
	wst, _ := busStateLockedRead(agentDir("ws1", "worker1"))
	f := false
	wst.SpawnDepth = 1
	wst.SpawnedByBus = true
	wst.CanSpawn = &f
	_ = busStateLockedWrite(agentDir("ws1", "worker1"), wst)
	busFileMu.Unlock()

	if _, _, err := checkBusSpawnDepth("ws1", "worker1", false, cfg); err == nil {
		t.Fatal("worker with can_spawn=false must be denied spawn")
	}

	// When maxDepth=2 and worker has explicit can_spawn=true, it can spawn depth=2.
	t.Setenv("JEANSH_BUS_MAX_DEPTH", "2")
	cfg2 := readBusHostConfig()
	depth, canSpawn, err = checkBusSpawnDepth("ws1", "root", true, cfg2)
	if err != nil || depth != 1 || !canSpawn {
		t.Fatalf("root->worker allowSpawn at maxDepth=2: depth=%d canSpawn=%v err=%v", depth, canSpawn, err)
	}
	busFileMu.Lock()
	tr := true
	wst.CanSpawn = &tr
	_ = busStateLockedWrite(agentDir("ws1", "worker1"), wst)
	busFileMu.Unlock()
	depth, canSpawn, err = checkBusSpawnDepth("ws1", "worker1", true, cfg2)
	if err != nil || depth != 2 || canSpawn {
		t.Fatalf("worker->grandchild at maxDepth=2: depth=%d canSpawn=%v err=%v", depth, canSpawn, err)
	}
	// Grandchild at depth=2 cannot spawn even if can_spawn were true.
	if _, err := ensureBusState("ws1", "grand"); err != nil {
		t.Fatal(err)
	}
	busFileMu.Lock()
	gst, _ := busStateLockedRead(agentDir("ws1", "grand"))
	gst.SpawnDepth = 2
	gst.CanSpawn = &tr
	_ = busStateLockedWrite(agentDir("ws1", "grand"), gst)
	busFileMu.Unlock()
	if _, _, err := checkBusSpawnDepth("ws1", "grand", false, cfg2); err == nil || !strings.Contains(err.Error(), "depth cap") {
		t.Fatalf("expected depth cap error at depth=2, got %v", err)
	}
}

func TestBusGuardLiveWorkerCap(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	d, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("StartDaemon: %v", err)
	}
	t.Cleanup(func() { _ = d.Close() })

	// Default cap is 6.
	t.Setenv("JEANSH_BUS_MAX_WORKERS", "")
	cfg := readBusHostConfig()
	if cfg.MaxWorkers != 6 {
		t.Fatalf("default MaxWorkers = %d; want 6", cfg.MaxWorkers)
	}
	attachTestTab(t, d, "ws1", "orch", "orch", BackendAgy, "default", "running", workDir, false, false)
	for i := 0; i < 6; i++ {
		tab := "w-" + string(rune('a'+i))
		attachTestTab(t, d, "ws1", tab, tab, BackendAgy, "default", "running", filepath.Join(workDir, tab), true, false)
	}
	if err := d.checkBusLiveWorkerCap(cfg); err == nil || !strings.Contains(err.Error(), "live worker cap") {
		t.Fatalf("expected live worker cap error at 6/6, got %v", err)
	}
	// Configurable cap via persisted config and env override.
	if err := writeBusHostConfig(busHostConfig{MaxWorkers: 8}); err != nil {
		t.Fatal(err)
	}
	if err := d.checkBusLiveWorkerCap(readBusHostConfig()); err != nil {
		t.Fatalf("expected cap=8 to allow 6 live workers, got %v", err)
	}
	t.Setenv("JEANSH_BUS_MAX_WORKERS", "2")
	if err := d.checkBusLiveWorkerCap(readBusHostConfig()); err == nil {
		t.Fatal("env override JEANSH_BUS_MAX_WORKERS=2 should reject 6 live workers")
	}
}

func TestBusGuardRateLimitAndAutoTurnBreakerAndKillSwitch(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	d, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("StartDaemon: %v", err)
	}
	t.Cleanup(func() { _ = d.Close() })

	t.Setenv("JEANSH_BUS_PAIR_RATE_LIMIT", "3")
	t.Setenv("JEANSH_BUS_PAIR_RATE_WINDOW_SEC", "60")
	t.Setenv("JEANSH_BUS_MAX_AUTO_TURNS", "10")

	attachTestTab(t, d, "ws1", "a", "alpha", BackendAgy, "default", "running", workDir, false, false)
	attachTestTab(t, d, "ws1", "b", "beta", BackendClaude, "default", "running", filepath.Join(workDir, "b"), true, false)
	attachTestTab(t, d, "ws1", "c", "gamma", BackendAgy, "default", "running", filepath.Join(workDir, "c"), true, false)

	// Per-pair rate limit = 3.
	for i := 0; i < 3; i++ {
		if _, err := d.BusSend("ws1", "a", "b", "ping", ""); err != nil {
			t.Fatalf("send %d failed unexpectedly: %v", i+1, err)
		}
	}
	if _, err := d.BusSend("ws1", "b", "a", "pong", ""); err == nil || !strings.Contains(err.Error(), "rate limit") {
		t.Fatalf("expected per-pair rate limit error on 4th msg between a<->b, got %v", err)
	}
	if evs := readBusEvents(agentDir("ws1", "b")); len(evs) == 0 || evs[0]["action"] != "bus_rate_limited" {
		t.Fatalf("expected bus_rate_limited audit event, got %+v", evs)
	}

	// Autonomous turn circuit breaker = 2 consecutive turns without human input.
	t.Setenv("JEANSH_BUS_PAIR_RATE_LIMIT", "20")
	t.Setenv("JEANSH_BUS_MAX_AUTO_TURNS", "2")
	d.clearBusPairRates("ws1")
	if _, err := d.BusSend("ws1", "a", "c", "turn 1", ""); err != nil {
		t.Fatalf("turn 1: %v", err)
	}
	if _, err := d.BusSend("ws1", "a", "c", "turn 2", ""); err != nil {
		t.Fatalf("turn 2: %v", err)
	}
	// Human input resets counter so next 2 turns succeed.
	resetBusAutoTurns("ws1", "c")
	if _, err := d.BusSend("ws1", "a", "c", "turn 1 after human", ""); err != nil {
		t.Fatalf("turn 1 after human: %v", err)
	}
	if _, err := d.BusSend("ws1", "a", "c", "turn 2 after human", ""); err != nil {
		t.Fatalf("turn 2 after human: %v", err)
	}
	// 3rd consecutive autonomous turn trips circuit breaker and pauses with Wren banner.
	if _, err := d.BusSend("ws1", "a", "c", "turn 3 trips", ""); err == nil || !strings.Contains(err.Error(), busPausedBanner) {
		t.Fatalf("expected circuit breaker pause banner %q, got %v", busPausedBanner, err)
	}
	ps := d.BusPauseState("ws1")
	if !ps.Paused || ps.Banner != busPausedBanner {
		t.Fatalf("unexpected pause state: %+v", ps)
	}
	// Subsequent sends are blocked while paused.
	if _, err := d.BusSend("ws1", "a", "b", "blocked", ""); err == nil || !strings.Contains(err.Error(), busPausedBanner) {
		t.Fatalf("expected paused error, got %v", err)
	}

	// Resume clears pause state and resets counters/rates.
	if res, err := d.ResumeBus("ws1", "human-ui"); err != nil || res.Paused {
		t.Fatalf("ResumeBus: (%+v, %v)", res, err)
	}
	if _, err := d.BusSend("ws1", "a", "c", "after resume", ""); err != nil {
		t.Fatalf("send after resume failed: %v", err)
	}

	// Manual PauseBus / StopAllWorkers kill switch: stops workers b & c, leaves root a alive.
	if ps, err := d.PauseBus("ws1", "human-ui", "manual stop"); err != nil || !ps.Paused {
		t.Fatalf("PauseBus: (%+v, %v)", ps, err)
	}
	stopped, err := d.StopAllWorkers("ws1", "human-ui")
	if err != nil {
		t.Fatalf("StopAllWorkers: %v", err)
	}
	slices.Sort(stopped)
	if !slices.Equal(stopped, []string{"b", "c"}) {
		t.Fatalf("StopAllWorkers stopped = %v; want [b c]", stopped)
	}
	if d.getTab("ws1", "a") == nil {
		t.Fatal("StopAllWorkers must NOT stop non-worker root tab a")
	}
}

func TestBusGuardEnvScrubbingAndPGIDIsolation(t *testing.T) {
	in := []string{
		"HOME=/Users/dev",
		"PATH=/usr/bin:/bin",
		"CLAUDE_CODE_OAUTH_TOKEN=secret",
		"CLAUDE_CONFIG_DIR=/custom",
		"TMUX=/tmp/tmux-501/default,123,0",
		"TMUX_PANE=%4",
		"JEANSH_AGENT_DB=on",
		"JEANSH_AGENT_TOKEN=xyz",
		"LANG=en_US.UTF-8",
	}
	got := scrubBusWorkerEnv(in)
	for _, kv := range got {
		k, _, _ := strings.Cut(kv, "=")
		if strings.HasPrefix(k, "CLAUDE_") || strings.HasPrefix(k, "TMUX") || strings.HasPrefix(k, "JEANSH_AGENT_") {
			t.Errorf("scrubbed env leaked %q", kv)
		}
	}
	if !slices.Contains(got, "HOME=/Users/dev") || !slices.Contains(got, "LANG=en_US.UTF-8") {
		t.Errorf("scrubbed env dropped safe vars: %v", got)
	}
	// Non-worker env is untouched.
	if len(busWorkerChildEnv(in, false)) != len(in) {
		t.Error("non-worker env must not be scrubbed")
	}

	// PGID isolation: child started with childAttr() leads its own PGID.
	cmd := exec.Command("sh", "-c", "sleep 2")
	cmd.SysProcAttr = childAttr()
	if err := cmd.Start(); err != nil {
		t.Fatalf("start child: %v", err)
	}
	defer func() {
		killGroup(cmd.Process.Pid, true)
		_ = cmd.Wait()
	}()
	if !isPGIDLeader(cmd.Process.Pid) {
		t.Fatalf("expected child pid %d to lead its own PGID", cmd.Process.Pid)
	}
}

func TestBusGuardWorktreeWriteLockAndDBGrantsNonInheritance(t *testing.T) {
	workDir, sockPath := setupDaemonTestEnv(t)
	d, err := StartDaemon(DaemonConfig{SocketPath: sockPath})
	if err != nil {
		t.Fatalf("StartDaemon: %v", err)
	}
	t.Cleanup(func() { _ = d.Close() })

	repo := filepath.Join(workDir, "repo")
	if err := os.MkdirAll(repo, 0o700); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(workDir, "repo-link")
	_ = os.Symlink(repo, alias)

	attachTestTab(t, d, "ws1", "owner", "owner", BackendClaude, "default", "running", repo, false, false)

	// Write-capable worker into same cwd (even via symlink) must be refused.
	if err := d.checkWorktreeWriteLock(alias, "default", false, "", ""); err == nil || !strings.Contains(err.Error(), "write lock") {
		t.Fatalf("expected 1-writer-per-worktree lock conflict, got %v", err)
	}
	// Read-only or plan-mode worker into same cwd is allowed.
	if err := d.checkWorktreeWriteLock(repo, "default", true, "", ""); err != nil {
		t.Fatalf("read_only worker should be allowed: %v", err)
	}
	if err := d.checkWorktreeWriteLock(repo, "plan", false, "", ""); err != nil {
		t.Fatalf("plan-mode worker should be allowed: %v", err)
	}
	// Separate worktree is allowed.
	other := filepath.Join(workDir, "other")
	_ = os.MkdirAll(other, 0o700)
	if err := d.checkWorktreeWriteLock(other, "default", false, "", ""); err != nil {
		t.Fatalf("separate worktree should be allowed: %v", err)
	}

	// db_grants non-inheritance: workspace and parent grants MUST NOT leak to bus-spawned worker.
	conn := dbConn{
		FP:     "0123456789abcdef0123456789abcdef",
		Name:   "prod-db",
		Engine: "postgres",
	}
	if err := addDBGrants("ws1", "", []dbConn{conn}); err != nil {
		t.Fatal(err)
	}
	if err := addDBGrants("ws1", "owner", []dbConn{conn}); err != nil {
		t.Fatal(err)
	}
	attachTestTab(t, d, "ws1", "worker-ro", "worker-ro", BackendAgy, "plan", "running", repo, true, true)
	if got := effectiveGrants("ws1", "owner"); len(got) != 1 {
		t.Fatalf("owner should see workspace grant, got %+v", got)
	}
	if got := effectiveGrants("ws1", "worker-ro"); len(got) != 0 {
		t.Fatalf("bus-spawned worker must NOT inherit workspace/parent db_grants, got %+v", got)
	}
	// Explicit post-spawn grant directly to the worker IS visible.
	if err := addDBGrants("ws1", "worker-ro", []dbConn{conn}); err != nil {
		t.Fatal(err)
	}
	if got := effectiveGrants("ws1", "worker-ro"); len(got) != 1 {
		t.Fatalf("explicit worker grant should be visible, got %+v", got)
	}
}

func TestBusMCPWiringClaudeAndACP(t *testing.T) {
	workDir, _ := setupDaemonTestEnv(t)
	t.Setenv("JEANSH_AGENT_DB", "")
	t.Setenv("JEANSH_AGENT_HISTORY_MCP", "")
	t.Setenv("JEANSH_AGENT_BUS_MCP", "")
	t.Setenv("JEANSH_BUS_SOCK", filepath.Join(workDir, "bus.sock"))

	// Claude mcp.json + allowedTools.
	dir := agentDir("ws1", "cl1")
	if err := mkPrivDirs(agentsRoot(), dir); err != nil {
		t.Fatal(err)
	}
	cfgPath, allowed, err := agentMCPFileForExe("/usr/local/bin/jeansh-agent", dir, "ws1", "cl1")
	if err != nil {
		t.Fatalf("agentMCPFileForExe: %v", err)
	}
	if !slices.Contains(allowed, "mcp__wren-bus") {
		t.Fatalf("allowedTools missing mcp__wren-bus: %v", allowed)
	}
	raw, err := os.ReadFile(cfgPath)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), `"wren-bus"`) || !strings.Contains(string(raw), `"WREN_BUS_TOKEN"`) {
		t.Fatalf("mcp.json missing wren-bus config/token: %s", string(raw))
	}

	// ACP mcpServers + safe auto-allow (forbidden tools MUST NOT be auto-allowed).
	servers := acpMCPServersForExe("/usr/local/bin/jeansh-agent", "ws1", "ag1")
	foundBus := false
	for _, item := range servers {
		m := item.(map[string]any)
		if m["name"] == busServerName {
			foundBus = true
		}
	}
	if !foundBus {
		t.Fatalf("acpMCPServersForExe missing wren-bus: %#v", servers)
	}
	for _, safe := range []string{"bus_list", "bus_send", "bus_reply", "bus_spawn", "bus_stop"} {
		if !isBuiltinWrenMCPTool("mcp__wren-bus__" + safe) {
			t.Errorf("expected mcp__wren-bus__%s to be silently auto-allowed", safe)
		}
	}
	for _, bad := range []string{"bus_resolve", "approve_bus", "deliver_bus", "can_use_tool", "db_bridge"} {
		if isBuiltinWrenMCPTool("mcp__wren-bus__" + bad) {
			t.Errorf("forbidden tool mcp__wren-bus__%s must NEVER be auto-allowed", bad)
		}
	}
	t.Setenv("JEANSH_AGENT_BUS_MCP", "off")
	if isBuiltinWrenMCPTool("mcp__wren-bus__bus_send") {
		t.Error("mcp__wren-bus__bus_send should not be auto-allowed when JEANSH_AGENT_BUS_MCP=off")
	}
}
