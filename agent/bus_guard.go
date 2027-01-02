package main

// Bus topology, resource, isolation, and circuit-breaker guardrails (#1416):
//   - Spawn depth cap = 1 by default (can_spawn: false on workers unless
//     explicitly delegated and still below max depth).
//   - Hard live worker cap per host (default 6, configurable).
//   - Per-pair message rate limit + max consecutive autonomous bus-triggered
//     turns without human input before pausing with a Wren banner
//     ("Agent exchange paused — Resume?").
//   - Process, env & worktree isolation on bus_spawn:
//       strip CLAUDE_*, TMUX*, JEANSH_AGENT_*;
//       isolate each worker in its own PGID owned by the daemon;
//       enforce 1-writer-per-worktree lock;
//       scope bus visibility to same workspace by default;
//       never inherit db_grants across spawned workers.
//   - Audit trail: log bus_* lifecycle events into canonical ledger.jsonl.

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
)

const (
	busEventLedgerSub = "wren_bus_event"

	busDefaultMaxDepth        = 1
	busDefaultMaxWorkers      = 6
	busDefaultPairRateLimit   = 10
	busDefaultPairRateWindowS = 60
	busDefaultMaxAutoTurns    = 6

	busPausedBanner = "Agent exchange paused — Resume?"
)

// busHostConfig configures host-level worker bus guardrails. Values <= 0 fall
// back to defaults; matching environment variables override persisted config.
type busHostConfig struct {
	MaxWorkers        int `json:"max_workers,omitempty"`
	MaxDepth          int `json:"max_depth,omitempty"`
	PairRateLimit     int `json:"pair_rate_limit,omitempty"`
	PairRateWindowSec int `json:"pair_rate_window_sec,omitempty"`
	MaxAutoTurns      int `json:"max_auto_turns,omitempty"`
}

// busPauseState stores the per-workspace bus pause / circuit-breaker state.
type busPauseState struct {
	Paused       bool   `json:"paused"`
	Reason       string `json:"reason,omitempty"`
	Banner       string `json:"banner,omitempty"`
	PausedAt     int64  `json:"paused_at,omitempty"`
	PausedBy     string `json:"paused_by,omitempty"`
	AutoTurns    int    `json:"auto_turns,omitempty"`
	MaxAutoTurns int    `json:"max_auto_turns,omitempty"`
}

// busSpawnMeta carries spawn isolation flags from BusSpawn into Daemon.launchTab
// so the worker's very first child process starts with scrubbed env and metadata.
type busSpawnMeta struct {
	SpawnedByBus bool
	ReadOnly     bool
	ParentTab    string
	SpawnDepth   int
	CanSpawn     bool
}

func busConfigPath() string {
	return filepath.Join(stateRoot(), "bus", "config.json")
}

func busPausePath(ws string) string {
	return filepath.Join(stateRoot(), "bus", "pause_"+ws+".json")
}

func readBusHostConfig() busHostConfig {
	cfg := busHostConfig{
		MaxWorkers:        busDefaultMaxWorkers,
		MaxDepth:          busDefaultMaxDepth,
		PairRateLimit:     busDefaultPairRateLimit,
		PairRateWindowSec: busDefaultPairRateWindowS,
		MaxAutoTurns:      busDefaultMaxAutoTurns,
	}
	if b, err := readFileRetry(busConfigPath()); err == nil {
		var saved busHostConfig
		if json.Unmarshal(b, &saved) == nil {
			if saved.MaxWorkers > 0 {
				cfg.MaxWorkers = saved.MaxWorkers
			}
			if saved.MaxDepth >= 0 {
				cfg.MaxDepth = saved.MaxDepth
			}
			if saved.PairRateLimit > 0 {
				cfg.PairRateLimit = saved.PairRateLimit
			}
			if saved.PairRateWindowSec > 0 {
				cfg.PairRateWindowSec = saved.PairRateWindowSec
			}
			if saved.MaxAutoTurns > 0 {
				cfg.MaxAutoTurns = saved.MaxAutoTurns
			}
		}
	}
	if v, ok := envPositiveInt("JEANSH_BUS_MAX_WORKERS"); ok {
		cfg.MaxWorkers = v
	}
	if v, ok := envNonNegativeInt("JEANSH_BUS_MAX_DEPTH"); ok {
		cfg.MaxDepth = v
	}
	if v, ok := envPositiveInt("JEANSH_BUS_PAIR_RATE_LIMIT"); ok {
		cfg.PairRateLimit = v
	}
	if v, ok := envPositiveInt("JEANSH_BUS_PAIR_RATE_WINDOW_SEC"); ok {
		cfg.PairRateWindowSec = v
	}
	if v, ok := envPositiveInt("JEANSH_BUS_MAX_AUTO_TURNS"); ok {
		cfg.MaxAutoTurns = v
	}
	return cfg
}

func writeBusHostConfig(cfg busHostConfig) error {
	path := busConfigPath()
	if err := mkPrivDirs(stateRoot(), filepath.Dir(path)); err != nil {
		return err
	}
	b, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	return writeFileAtomic(path, append(b, '\n'))
}

func envPositiveInt(name string) (int, bool) {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return 0, false
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n <= 0 {
		return 0, false
	}
	return n, true
}

func envNonNegativeInt(name string) (int, bool) {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return 0, false
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 0 {
		return 0, false
	}
	return n, true
}

// ---- Env scrubbing & process isolation -------------------------------------

func isScrubbedBusEnvKey(key string) bool {
	return strings.HasPrefix(key, "CLAUDE_") ||
		strings.HasPrefix(key, "TMUX") ||
		strings.HasPrefix(key, "JEANSH_AGENT_")
}

// scrubBusWorkerEnv returns a copy of env with all CLAUDE_*, TMUX*, and
// JEANSH_AGENT_* entries removed so bus-spawned workers never inherit parent
// agent tokens, tmux sockets, or relay control variables.
func scrubBusWorkerEnv(env []string) []string {
	out := make([]string, 0, len(env))
	for _, kv := range env {
		k, _, ok := strings.Cut(kv, "=")
		if !ok {
			continue
		}
		if isScrubbedBusEnvKey(k) {
			continue
		}
		out = append(out, kv)
	}
	return out
}

// busWorkerChildEnv scrubs env when spawnedByBus is true, leaving non-worker
// tabs untouched.
func busWorkerChildEnv(env []string, spawnedByBus bool) []string {
	if !spawnedByBus {
		return env
	}
	return scrubBusWorkerEnv(env)
}

// isBusSpawnedTab reports whether (ws, tab) was spawned by bus_spawn. Used by
// db_grants.go to ensure spawned workers never inherit parent/workspace grants.
func isBusSpawnedTab(ws, tab string) bool {
	if !validID(ws) || !validID(tab) {
		return false
	}
	dir := agentDir(ws, tab)
	if m, err := readMeta(dir); err == nil && m.SpawnedByBus {
		return true
	}
	busFileMu.Lock()
	st, ok := busStateLockedRead(dir)
	busFileMu.Unlock()
	return ok && st.SpawnedByBus
}

// ---- Spawn depth & live worker cap -----------------------------------------

func busTabCanSpawn(st busTabState) bool {
	if st.CanSpawn != nil {
		return *st.CanSpawn
	}
	// Root tabs (not spawned by bus) may spawn by default; bus-spawned workers
	// default to can_spawn: false unless explicitly delegated.
	return !st.SpawnedByBus
}

// checkBusSpawnDepth verifies that parent (fromWs, fromTab) is permitted to
// spawn a child and has not hit the configured spawn depth ceiling.
func checkBusSpawnDepth(fromWs, fromTab string, allowSpawn bool, cfg busHostConfig) (childDepth int, childCanSpawn bool, err error) {
	st, err := ensureBusState(fromWs, fromTab)
	if err != nil {
		return 0, false, err
	}
	if !busTabCanSpawn(st) {
		return 0, false, fmt.Errorf("spawn denied: tab %s has can_spawn=false", fromTab)
	}
	maxDepth := cfg.MaxDepth
	if maxDepth < 0 {
		maxDepth = busDefaultMaxDepth
	}
	if st.SpawnDepth >= maxDepth {
		return 0, false, fmt.Errorf("spawn depth cap reached (%d/%d); workers cannot recursively spawn", st.SpawnDepth, maxDepth)
	}
	childDepth = st.SpawnDepth + 1
	// Workers default to can_spawn: false unless explicitly delegated AND strictly
	// below the max depth cap.
	childCanSpawn = allowSpawn && childDepth < maxDepth
	return childDepth, childCanSpawn, nil
}

// countLiveBusWorkers counts live (non-exited) bus-spawned worker tabs across
// the entire host daemon.
func (d *Daemon) countLiveBusWorkers() int {
	if d == nil {
		return 0
	}
	d.mu.Lock()
	live := make([]*supervisedTab, 0, len(d.tabs))
	for _, t := range d.tabs {
		live = append(live, t)
	}
	d.mu.Unlock()
	count := 0
	for _, t := range live {
		s := t.srv
		s.mu.Lock()
		st := s.state
		metaSpawned := s.meta != nil && s.meta.SpawnedByBus
		s.mu.Unlock()
		if st == "exited" {
			continue
		}
		if metaSpawned || isBusSpawnedTab(t.key.ws, t.key.tab) {
			count++
		}
	}
	return count
}

func (d *Daemon) checkBusLiveWorkerCap(cfg busHostConfig) error {
	maxWorkers := cfg.MaxWorkers
	if maxWorkers <= 0 {
		maxWorkers = busDefaultMaxWorkers
	}
	live := d.countLiveBusWorkers()
	if live >= maxWorkers {
		return fmt.Errorf("live worker cap reached (%d/%d); stop a worker before spawning another", live, maxWorkers)
	}
	return nil
}

// ---- 1-writer-per-worktree lock --------------------------------------------

func canonicalWorktreeDir(cwd string) string {
	trimmed := strings.TrimSpace(cwd)
	if trimmed == "" {
		return ""
	}
	abs, err := filepath.Abs(trimmed)
	if err != nil {
		abs = filepath.Clean(trimmed)
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		return filepath.Clean(resolved)
	}
	return filepath.Clean(abs)
}

func isWriteCapableBusMode(mode string, readOnly bool) bool {
	if readOnly {
		return false
	}
	return canonBusMode(mode) != "plan"
}

// checkWorktreeWriteLock enforces 1-writer-per-worktree across all live tabs
// on this host: refuses spawning a write-capable worker into a cwd owned by
// another live write-capable agent.
func (d *Daemon) checkWorktreeWriteLock(cwd, permMode string, readOnly bool, excludeWs, excludeTab string) error {
	if d == nil || !isWriteCapableBusMode(permMode, readOnly) {
		return nil
	}
	target := canonicalWorktreeDir(cwd)
	if target == "" {
		return nil
	}
	d.mu.Lock()
	live := make([]*supervisedTab, 0, len(d.tabs))
	for _, t := range d.tabs {
		live = append(live, t)
	}
	d.mu.Unlock()

	for _, t := range live {
		if t.key.ws == excludeWs && t.key.tab == excludeTab {
			continue
		}
		s := t.srv
		s.mu.Lock()
		st := s.state
		otherCwd := ""
		otherMode := ""
		otherRO := false
		if s.meta != nil {
			otherCwd = s.meta.Cwd
			otherMode = s.meta.PermMode
			otherRO = s.meta.BusReadOnly
		}
		s.mu.Unlock()
		if st == "exited" {
			continue
		}
		if !otherRO {
			busFileMu.Lock()
			bst, ok := busStateLockedRead(agentDir(t.key.ws, t.key.tab))
			busFileMu.Unlock()
			if ok && bst.ReadOnly {
				otherRO = true
			}
		}
		if !isWriteCapableBusMode(otherMode, otherRO) {
			continue
		}
		if canonicalWorktreeDir(otherCwd) == target {
			return fmt.Errorf("worktree write lock conflict: %s is already owned by live agent %s/%s", target, t.key.ws, t.key.tab)
		}
	}
	return nil
}

// ---- Pause state, rate limits & autonomous-turn circuit breaker ------------

func readBusPauseState(ws string) busPauseState {
	if !validID(ws) {
		return busPauseState{}
	}
	busFileMu.Lock()
	defer busFileMu.Unlock()
	b, err := readFileRetry(busPausePath(ws))
	if err != nil {
		return busPauseState{}
	}
	var st busPauseState
	_ = json.Unmarshal(b, &st)
	return st
}

func writeBusPauseState(ws string, st busPauseState) error {
	if !validID(ws) {
		return errors.New("invalid ws id")
	}
	busFileMu.Lock()
	defer busFileMu.Unlock()
	path := busPausePath(ws)
	if err := mkPrivDirs(stateRoot(), filepath.Dir(path)); err != nil {
		return err
	}
	b, err := json.Marshal(st)
	if err != nil {
		return err
	}
	return writeFileAtomic(path, append(b, '\n'))
}

func busPairKey(ws, a, b string) string {
	if b < a {
		a, b = b, a
	}
	return ws + ":" + a + "<->" + b
}

func (d *Daemon) checkAndRecordBusPairRate(ws, fromTab, toTab string, cfg busHostConfig) error {
	limit := cfg.PairRateLimit
	if limit <= 0 {
		limit = busDefaultPairRateLimit
	}
	windowSec := cfg.PairRateWindowSec
	if windowSec <= 0 {
		windowSec = busDefaultPairRateWindowS
	}
	nowMs := time.Now().UnixMilli()
	cutoff := nowMs - int64(windowSec)*1000
	key := busPairKey(ws, fromTab, toTab)

	d.busMu.Lock()
	defer d.busMu.Unlock()
	if d.busPairHits == nil {
		d.busPairHits = map[string][]int64{}
	}
	prev := d.busPairHits[key]
	kept := prev[:0]
	for _, ts := range prev {
		if ts >= cutoff {
			kept = append(kept, ts)
		}
	}
	if len(kept) >= limit {
		d.busPairHits[key] = kept
		return fmt.Errorf("per-pair rate limit exceeded (%d messages per %ds between %s and %s)", limit, windowSec, fromTab, toTab)
	}
	d.busPairHits[key] = append(kept, nowMs)
	return nil
}

func (d *Daemon) clearBusPairRates(ws string) {
	if d == nil {
		return
	}
	prefix := ws + ":"
	d.busMu.Lock()
	defer d.busMu.Unlock()
	for k := range d.busPairHits {
		if strings.HasPrefix(k, prefix) {
			delete(d.busPairHits, k)
		}
	}
}

// resetBusAutoTurns resets the consecutive autonomous bus-triggered turn
// counter for (ws, tab) when a human sends input.
func resetBusAutoTurns(ws, tab string) {
	if !validID(ws) || !validID(tab) {
		return
	}
	dir := agentDir(ws, tab)
	busFileMu.Lock()
	defer busFileMu.Unlock()
	st, ok := busStateLockedRead(dir)
	if !ok || st.AutoTurns == 0 {
		return
	}
	st.AutoTurns = 0
	_ = busStateLockedWrite(dir, st)
}

func incrementBusAutoTurns(ws, tab string) int {
	if !validID(ws) || !validID(tab) {
		return 0
	}
	dir := agentDir(ws, tab)
	busFileMu.Lock()
	defer busFileMu.Unlock()
	st, ok := busStateLockedRead(dir)
	if !ok {
		st.Token = randomHexBytes(32)
		st.Nonce = randomHexBytes(16)
	}
	st.AutoTurns++
	_ = busStateLockedWrite(dir, st)
	return st.AutoTurns
}

func resetWorkspaceBusAutoTurns(ws string) {
	if !validID(ws) {
		return
	}
	tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), ws))
	for _, te := range tabs {
		if te.IsDir() && validID(te.Name()) {
			resetBusAutoTurns(ws, te.Name())
		}
	}
}

// ---- Audit trail logging into ledger.jsonl ---------------------------------

func (d *Daemon) recordBusEvent(ws, tab, action string, details map[string]any) {
	if !validID(ws) || !validID(tab) {
		return
	}
	payload := map[string]any{
		"action": action,
		"at":     time.Now().UnixMilli(),
		"ws":     ws,
		"tab":    tab,
	}
	for k, v := range details {
		payload[k] = v
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return
	}
	if d != nil {
		if t := d.getTab(ws, tab); t != nil {
			s := t.srv
			s.mu.Lock()
			lseq := s.nextLedgerSeqLocked(s.seq)
			s.appendLedgerLocked(LedgerEntry{
				Seq:           lseq,
				Backend:       s.backendIDLocked(),
				Timestamp:     time.Now().UTC().Format(time.RFC3339Nano),
				UUID:          uuidV4(),
				Type:          busLedgerType,
				Subtype:       busEventLedgerSub,
				Reason:        action,
				ToolUseResult: raw,
			})
			s.mu.Unlock()
			return
		}
	}
	dir := agentDir(ws, tab)
	if err := mkPrivDirs(agentsRoot(), dir); err != nil {
		return
	}
	seq := ledgerLastSeq(dir) + 1
	_ = appendLedgerEntry(dir, LedgerEntry{
		Seq:           seq,
		Timestamp:     time.Now().UTC().Format(time.RFC3339Nano),
		UUID:          uuidV4(),
		Type:          busLedgerType,
		Subtype:       busEventLedgerSub,
		Reason:        action,
		ToolUseResult: raw,
	})
}

func (d *Daemon) emitWorkspaceBusRelay(ws string, ev map[string]any) {
	if d == nil {
		return
	}
	d.mu.Lock()
	tabs := make([]*supervisedTab, 0, len(d.tabs))
	for _, t := range d.tabs {
		if t.key.ws == ws {
			tabs = append(tabs, t)
		}
	}
	d.mu.Unlock()
	for _, t := range tabs {
		t.srv.mu.Lock()
		t.srv.emitRelayLocked(ev)
		t.srv.mu.Unlock()
	}
}

// ---- Pause / Resume / Stop-All Kill Switch ---------------------------------

// BusPauseState returns the current pause/circuit-breaker state for ws.
func (d *Daemon) BusPauseState(ws string) busPauseState {
	return readBusPauseState(ws)
}

// PauseBus pauses all bus message exchanges in workspace ws and broadcasts a
// relay:bus_paused banner event to live tabs.
func (d *Daemon) PauseBus(ws, by, reason string) (busPauseState, error) {
	if !validID(ws) {
		return busPauseState{}, errors.New("invalid ws id")
	}
	cfg := readBusHostConfig()
	if strings.TrimSpace(reason) == "" {
		reason = "paused by " + clientLabel(by)
	}
	st := busPauseState{
		Paused:       true,
		Reason:       reason,
		Banner:       busPausedBanner,
		PausedAt:     time.Now().UnixMilli(),
		PausedBy:     clientLabel(by),
		MaxAutoTurns: cfg.MaxAutoTurns,
	}
	if err := writeBusPauseState(ws, st); err != nil {
		return busPauseState{}, err
	}
	if d != nil {
		d.emitWorkspaceBusRelay(ws, map[string]any{
			"relay":          "bus_paused",
			"ws":             ws,
			"reason":         st.Reason,
			"banner":         st.Banner,
			"paused_at":      st.PausedAt,
			"paused_by":      st.PausedBy,
			"max_auto_turns": st.MaxAutoTurns,
		})
		d.mu.Lock()
		for _, t := range d.tabs {
			if t.key.ws == ws {
				go d.recordBusEvent(ws, t.key.tab, "bus_paused", map[string]any{
					"by":     st.PausedBy,
					"reason": st.Reason,
				})
				break
			}
		}
		d.mu.Unlock()
	}
	return st, nil
}

// ResumeBus clears pause state, resets autonomous turn counters and per-pair
// rate-limit windows for ws, and broadcasts relay:bus_resumed.
func (d *Daemon) ResumeBus(ws, by string) (busPauseState, error) {
	if !validID(ws) {
		return busPauseState{}, errors.New("invalid ws id")
	}
	st := busPauseState{Paused: false}
	if err := writeBusPauseState(ws, st); err != nil {
		return busPauseState{}, err
	}
	resetWorkspaceBusAutoTurns(ws)
	if d != nil {
		d.clearBusPairRates(ws)
		d.emitWorkspaceBusRelay(ws, map[string]any{
			"relay": "bus_resumed",
			"ws":    ws,
			"by":    clientLabel(by),
			"at":    time.Now().UnixMilli(),
		})
		d.mu.Lock()
		for _, t := range d.tabs {
			if t.key.ws == ws {
				go d.recordBusEvent(ws, t.key.tab, "bus_resumed", map[string]any{
					"by": clientLabel(by),
				})
				break
			}
		}
		d.mu.Unlock()
	}
	return st, nil
}

// StopAllWorkers stops every live bus-spawned worker tab in workspace ws
// without touching non-worker root tabs.
func (d *Daemon) StopAllWorkers(ws, by string) ([]string, error) {
	if d == nil {
		return nil, errors.New("daemon is unavailable")
	}
	if !validID(ws) {
		return nil, errors.New("invalid ws id")
	}
	d.mu.Lock()
	var targets []string
	for _, t := range d.tabs {
		if t.key.ws != ws {
			continue
		}
		t.srv.mu.Lock()
		st := t.srv.state
		metaSpawned := t.srv.meta != nil && t.srv.meta.SpawnedByBus
		t.srv.mu.Unlock()
		if st == "exited" {
			continue
		}
		if metaSpawned || isBusSpawnedTab(t.key.ws, t.key.tab) {
			targets = append(targets, t.key.tab)
		}
	}
	d.mu.Unlock()

	var stopped []string
	for _, tab := range targets {
		if _, err := d.StopTab(d.ctx, &agentpb.StopTabRequest{Ws: ws, Tab: tab}); err == nil {
			stopped = append(stopped, tab)
			d.recordBusEvent(ws, tab, "bus_stop_all", map[string]any{"by": clientLabel(by)})
		}
	}
	d.emitWorkspaceBusRelay(ws, map[string]any{
		"relay":   "bus_workers_stopped",
		"ws":      ws,
		"by":      clientLabel(by),
		"stopped": stopped,
		"count":   len(stopped),
		"at":      time.Now().UnixMilli(),
	})
	return stopped, nil
}

func (d *Daemon) tripBusAutoTurnBreaker(ws, fromTab, toTab string, autoTurns, maxTurns int) busPauseState {
	reason := fmt.Sprintf("max consecutive autonomous bus turns reached (%d/%d) between %s and %s", autoTurns, maxTurns, fromTab, toTab)
	st := busPauseState{
		Paused:       true,
		Reason:       reason,
		Banner:       busPausedBanner,
		PausedAt:     time.Now().UnixMilli(),
		PausedBy:     "circuit-breaker",
		AutoTurns:    autoTurns,
		MaxAutoTurns: maxTurns,
	}
	_ = writeBusPauseState(ws, st)
	if d != nil {
		d.emitWorkspaceBusRelay(ws, map[string]any{
			"relay":          "bus_paused",
			"ws":             ws,
			"reason":         st.Reason,
			"banner":         st.Banner,
			"paused_at":      st.PausedAt,
			"paused_by":      st.PausedBy,
			"auto_turns":     autoTurns,
			"max_auto_turns": maxTurns,
		})
		d.recordBusEvent(ws, fromTab, "bus_circuit_breaker", map[string]any{
			"to":             toTab,
			"auto_turns":     autoTurns,
			"max_auto_turns": maxTurns,
			"reason":         reason,
		})
	}
	return st
}
