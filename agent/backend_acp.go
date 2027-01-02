package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	acpInitTimeout  = 30 * time.Second
	acpCallTimeout  = 15 * time.Second
	acpCloseTimeout = 500 * time.Millisecond
	acpBgIdleDelay  = 50 * time.Millisecond
)

// acpConfigOption mirrors an ACP SessionConfigOption (model, thought_level, mode).
type acpConfigOption struct {
	ID           string          `json:"id"`
	Name         string          `json:"name"`
	Category     string          `json:"category"`
	Type         string          `json:"type"`
	CurrentValue string          `json:"currentValue"`
	Options      json.RawMessage `json:"options"`
}

type acpSelectOption struct {
	Value       string `json:"value"`
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
}

type acpSelectGroup struct {
	Group   string            `json:"group"`
	Name    string            `json:"name"`
	Options []acpSelectOption `json:"options"`
}

type acpPermOption struct {
	OptionID string `json:"optionId"`
	Name     string `json:"name"`
	Kind     string `json:"kind"`
}

type acpPendingPerm struct {
	rpcID     json.RawMessage
	options   []acpPermOption
	toolUseID string
}

type acpToolState struct {
	id            string
	name          string
	title         string
	kind          string
	input         map[string]any
	emittedStart  bool
	emittedResult bool
	isSchedule    bool
	bgSchedule    bool
	isManageKill  bool
	runCmd        acpRunCmdMeta
	manageTask    acpManageTaskMeta
	bgTaskID      string
	parts         []string
	rawOutput     json.RawMessage
	permMeta      []map[string]any
}

type acpTurnUsage struct {
	inputTokens      int64
	outputTokens     int64
	cacheReadTokens  int64
	cacheWriteTokens int64
	contextWindow    int64
	contextUsed      int64
	hasCost          bool
	costUSD          float64
}

type acpSlashCommand struct {
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
}

type acpPromptItem struct {
	blocks []map[string]any
}

// ACPBackend runs an Agent Client Protocol (ACP) child process such as
// Antigravity (`agy acp --stdio --disable-telemetry`) behind the relay
// server's Backend interface, translating ACP JSON-RPC 2.0 events into the
// Claude stream-json contract understood by the relay and Flutter clients.
type ACPBackend struct {
	s         *server
	backendID string
	bin       string
	binSource string
	baseArgs  []string
	extra     []string
	errf      *os.File
	onEvent   BackendEventHandler

	suppressReplay atomic.Bool
	replay         *acpReplayCollector
	msgSeq         atomic.Int64
	permSeq        atomic.Int64
	idPrefix       string // guarded by mu; refreshed on Start()

	mu               sync.Mutex
	cmd              *exec.Cmd
	client           *acpClient
	childDone        chan struct{}
	closing          bool
	sessionID        string
	agentVersion     string
	curModel         string
	curEffort        string
	defaultEffort    string
	curMode          string
	launchedBypass   bool
	modes            []string
	models           []claudeModel
	modelEfforts     map[string][]string
	slashCommands    []acpSlashCommand
	textBuf          strings.Builder
	turnText         strings.Builder
	turnErr          *acpError
	tools            map[string]*acpToolState
	tasks            *acpTaskTracker
	turnUsage        acpTurnUsage
	pendingPerms     map[string]acpPendingPerm
	projectRoot      string
	projectRootFor   string
	promptActive     bool
	bgIdle           bool
	bgIdleTimer      *time.Timer
	lastManageKillAt time.Time
	subAgents        acpSubAgentTracker

	promptCh     chan acpPromptItem
	promptClosed bool
}

func newAgyBackend(s *server, kept *meta, extra []string, onEvent BackendEventHandler) (*ACPBackend, error) {
	bin, source, err := findAgySource()
	if err != nil {
		if kept == nil || kept.ClaudePath == "" || normalizeBackend(kept.Backend) != BackendAgy {
			return nil, err
		}
		bin, source = kept.ClaudePath, kept.ClaudeSource
	}
	var errf *os.File
	if s != nil && s.dir != "" {
		stderrPath := filepath.Join(s.dir, "agy.err")
		if st, err := os.Stat(stderrPath); err == nil && st.Size() > stderrKeepSize {
			os.Remove(stderrPath)
		}
		errf, err = os.OpenFile(stderrPath, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
		if err != nil {
			return nil, err
		}
	}
	done := make(chan struct{})
	close(done)
	return &ACPBackend{
		s:            s,
		backendID:    BackendAgy,
		bin:          bin,
		binSource:    source,
		baseArgs:     acpDefaultArgs(),
		extra:        extra,
		errf:         errf,
		onEvent:      onEvent,
		idPrefix:     newACPIDPrefix(),
		childDone:    done,
		modelEfforts: map[string][]string{},
		tools:        map[string]*acpToolState{},
		tasks:        newACPTaskTracker(),
		pendingPerms: map[string]acpPendingPerm{},
		subAgents:    newACPSubAgentTracker(),
		promptClosed: true,
	}, nil
}

func newACPIDPrefix() string {
	var buf [4]byte
	if _, err := rand.Read(buf[:]); err == nil {
		return hex.EncodeToString(buf[:])
	}
	return fmt.Sprintf("%08x", time.Now().UnixNano()&0xffffffff)
}

func (b *ACPBackend) nextID(kind string, seq *atomic.Int64) string {
	b.mu.Lock()
	prefix := b.idPrefix
	if prefix == "" {
		prefix = newACPIDPrefix()
		b.idPrefix = prefix
	}
	b.mu.Unlock()
	return fmt.Sprintf("acp-%s-%s-%d", kind, prefix, seq.Add(1))
}

func (b *ACPBackend) stripForkFlag() {
	b.mu.Lock()
	b.extra = stripFlag(b.extra, "--fork-session")
	b.mu.Unlock()
}

func (b *ACPBackend) ensureForkFlag() {
	b.mu.Lock()
	if !hasFlag(b.extra, "--fork-session") {
		b.extra = append(append([]string(nil), b.extra...), "--fork-session")
	}
	b.mu.Unlock()
}

func (b *ACPBackend) closeResources() {
	if b.errf != nil {
		b.errf.Close()
	}
}

func (b *ACPBackend) ID() string { return b.backendID }

func (b *ACPBackend) Capabilities() BackendCapabilities {
	return BackendCapabilities{
		Backend:           b.backendID,
		Modes:             []string{"default", "accept-edits", "auto", "plan", "bypassPermissions"},
		SupportsBypass:    true,
		SupportsUltracode: false,
		SupportsEffort:    true,
	}
}

// Start spawns `agy acp --stdio --disable-telemetry`, performs the ACP
// `initialize` handshake and `session/new` or `session/load`, applies any
// persisted model/mode/effort settings, emits BackendEventStarted, and starts
// the prompt worker and exit waiter.
func (b *ACPBackend) Start(resume bool) error {
	s := b.s
	m := s.meta
	s.mu.Lock()
	ws, tab := m.Ws, m.Tab
	cwd := m.Cwd
	wantPerm := m.PermMode
	wantModel := m.Model
	wantEffort := m.Effort
	if from, kept := m.PickedFrom["model"]; kept {
		wantModel = from
	}
	if from, kept := m.PickedFrom["effort"]; kept {
		wantEffort = from
	}
	existingSid := m.sessionForBackend(b.backendID)
	folder := folderOf(cwd)
	s.folder = folder
	s.childPerm = wantPerm
	s.childSignIn = signInStamp()
	s.mu.Unlock()

	workDir := cwd
	if folder != "" && runtime.GOOS != "windows" {
		workDir = folder
	}

	args := append(append([]string(nil), b.baseArgs...), b.extra...)
	if wantPerm == "bypassPermissions" && !slices.Contains(args, "--dangerously-skip-permissions") {
		args = append(args, "--dangerously-skip-permissions")
	}
	launchedBypass := wantPerm == "bypassPermissions" || slices.Contains(args, "--dangerously-skip-permissions")
	var errFrom int64
	if b.errf != nil {
		if st, err := b.errf.Stat(); err == nil {
			errFrom = st.Size()
		}
	}

	cmd := exec.Command(b.bin, args...)
	cmd.Dir = workDir
	cmd.Env = busWorkerChildEnv(childEnv(), m.SpawnedByBus)
	if b.errf != nil {
		cmd.Stderr = b.errf
	}
	cmd.SysProcAttr = childAttr()

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}

	cleanupFailed := func() {
		_ = stdin.Close()
		killGroup(cmd.Process.Pid, true)
		_ = cmd.Wait()
	}

	// Reset per-process runtime state before hooking up the ACP reader.
	b.mu.Lock()
	b.idPrefix = newACPIDPrefix()
	b.cmd = cmd
	b.closing = false
	b.curModel = ""
	b.curEffort = ""
	b.defaultEffort = ""
	b.curMode = ""
	b.launchedBypass = launchedBypass
	b.modes = nil
	b.textBuf.Reset()
	b.turnText.Reset()
	b.turnErr = nil
	b.tools = map[string]*acpToolState{}
	b.tasks = newACPTaskTracker()
	b.turnUsage = acpTurnUsage{}
	b.pendingPerms = map[string]acpPendingPerm{}
	b.projectRoot = ""
	b.projectRootFor = ""
	b.slashCommands = nil
	b.promptActive = false
	b.bgIdle = false
	b.cancelBgIdleTimerLocked()
	b.lastManageKillAt = time.Time{}
	b.resetSubAgentsLocked()
	b.mu.Unlock()

	client := newACPClient(stdin, stdout, b.onNotification, b.onRequest)
	b.mu.Lock()
	b.client = client
	b.mu.Unlock()

	// 1. initialize
	initCtx, initCancel := context.WithTimeout(context.Background(), acpInitTimeout)
	var initRes struct {
		ProtocolVersion int `json:"protocolVersion"`
		AgentInfo       struct {
			Name    string `json:"name"`
			Version string `json:"version"`
		} `json:"agentInfo"`
		AgentCapabilities struct {
			LoadSession bool `json:"loadSession"`
		} `json:"agentCapabilities"`
	}
	initErr := client.Call(initCtx, "initialize", map[string]any{
		"protocolVersion":    1,
		"clientCapabilities": map[string]any{},
		"clientInfo": map[string]any{
			"name":    "wren",
			"version": Version,
		},
	}, &initRes)
	initCancel()
	if initErr != nil {
		cleanupFailed()
		<-client.Done()
		return formatACPError("initialize", initErr)
	}

	// 2. session/load (when resuming with a known agy session) or session/new
	type sessionResp struct {
		SessionID     string            `json:"sessionId"`
		ConfigOptions []acpConfigOption `json:"configOptions"`
		Modes         *struct {
			CurrentModeID string `json:"currentModeId"`
		} `json:"modes"`
		Models *struct {
			CurrentModelID  string `json:"currentModelId"`
			AvailableModels []struct {
				ModelID string `json:"modelId"`
				Name    string `json:"name"`
			} `json:"availableModels"`
		} `json:"models"`
	}

	var sessRes sessionResp
	var actualSid string
	var fellBackFrom string
	usedResume := false
	mcpServers := acpMCPServers(ws, tab)

	callSessionNew := func() error {
		ctx, cancel := context.WithTimeout(context.Background(), acpInitTimeout)
		defer cancel()
		return client.Call(ctx, "session/new", map[string]any{
			"cwd":        workDir,
			"mcpServers": mcpServers,
		}, &sessRes)
	}

	var replayCollector *acpReplayCollector
	if resume && existingSid != "" {
		if b.s != nil && b.s.dir != "" && !ledgerExists(b.s.dir) {
			replayCollector = newACPReplayCollector()
		}
		b.mu.Lock()
		b.replay = replayCollector
		b.mu.Unlock()
		b.suppressReplay.Store(true)
		loadCtx, loadCancel := context.WithTimeout(context.Background(), acpInitTimeout)
		loadErr := client.Call(loadCtx, "session/load", map[string]any{
			"sessionId":  existingSid,
			"cwd":        workDir,
			"mcpServers": mcpServers,
		}, &sessRes)
		loadCancel()
		b.suppressReplay.Store(false)
		b.mu.Lock()
		b.replay = nil
		b.mu.Unlock()

		if loadErr == nil {
			usedResume = true
			actualSid = sessRes.SessionID
			if actualSid == "" {
				actualSid = existingSid
			}
		} else if isACPAuthError(loadErr) {
			cleanupFailed()
			<-client.Done()
			return formatACPError("session/load", loadErr)
		} else if isACPSessionNotFound(loadErr) {
			replayCollector = nil
			fellBackFrom = existingSid
			sessRes = sessionResp{}
			if newErr := callSessionNew(); newErr != nil {
				cleanupFailed()
				<-client.Done()
				return formatACPError("session/new", newErr)
			}
			actualSid = sessRes.SessionID
		} else {
			cleanupFailed()
			<-client.Done()
			return formatACPError("session/load", loadErr)
		}
	} else {
		if newErr := callSessionNew(); newErr != nil {
			cleanupFailed()
			<-client.Done()
			return formatACPError("session/new", newErr)
		}
		actualSid = sessRes.SessionID
	}

	if actualSid == "" {
		actualSid = uuidV4()
	}

	ver := initRes.AgentInfo.Version
	if ver == "" {
		ver = agyVersion(b.bin)
	}

	// Record session ID and process handles.
	done := make(chan struct{})
	promptCh := make(chan acpPromptItem, 64)
	b.mu.Lock()
	b.sessionID = actualSid
	b.agentVersion = ver
	b.childDone = done
	b.promptCh = promptCh
	b.promptClosed = false
	b.mu.Unlock()

	// Process initial configOptions / legacy modes & models.
	if len(sessRes.ConfigOptions) > 0 {
		b.applyConfigOptions(sessRes.ConfigOptions, false)
	} else {
		b.applyLegacySessionMeta(sessRes.Modes, sessRes.Models)
	}

	// If this tab had no ledger yet (newly imported agy session), flush the
	// official session/load replay turns into ledger.jsonl and advance the agy
	// delivery watermarks so history/transcript load the prior conversation and
	// future turns do not re-inject it.
	if usedResume && b.s != nil && b.s.dir != "" && !ledgerExists(b.s.dir) {
		if collectorEntries := func() []LedgerEntry {
			b.mu.Lock()
			model := b.curModel
			b.mu.Unlock()
			if replayCollector == nil {
				return nil
			}
			return replayCollector.toLedgerEntries(actualSid, model)
		}(); len(collectorEntries) > 0 {
			for _, e := range collectorEntries {
				_ = appendLedgerEntry(b.s.dir, e)
			}
			lastSeq := collectorEntries[len(collectorEntries)-1].Seq
			b.s.mu.Lock()
			if lastSeq > b.s.ledgerSeq {
				b.s.ledgerSeq = lastSeq
			}
			b.s.spoken = true
			st := m.backendState(b.backendID)
			if lastSeq > st.DeliveredSeq {
				st.DeliveredSeq = lastSeq
			}
			if lastSeq > st.CompletedSeq {
				st.CompletedSeq = lastSeq
			}
			b.s.mu.Unlock()
		}
	}

	// Apply persisted model / effort / permission mode BEFORE any prompt runs.
	// On session/load, `agy acp` resets all configOptions back to defaults
	// (Surprise A1), so restore model -> thought_level (if valid for that model)
	// -> mode immediately, and capture any refusal or missing-option notices so
	// we never silently pretend a refused option is active.
	configNotices := b.applyStartupConfig(client, actualSid, usedResume, wantModel, wantEffort, wantPerm)

	// Persist session ID, binary info, and any reverted config fallbacks in meta.
	s.mu.Lock()
	if fellBackFrom != "" && actualSid != "" && fellBackFrom != actualSid {
		if rules := loadRules(s.dir, fellBackFrom, folder); len(rules) > 0 {
			_ = saveRules(s.dir, actualSid, folder, rules)
		}
	}
	m.setBackendSession(b.backendID, actualSid)
	m.ClaudePath, m.ClaudeSource, m.ClaudeVersion = b.bin, b.binSource, ver
	for _, n := range configNotices {
		switch n.metaKind {
		case "model":
			if _, kept := m.PickedFrom["model"]; !kept {
				m.Model = n.applied
			}
		case "effort":
			if _, kept := m.PickedFrom["effort"]; !kept {
				m.Effort = n.applied
			}
		case "permission_mode":
			m.PermMode = n.applied
			s.childPerm = n.applied
		}
	}
	writeMeta(s.dir, m)
	s.mu.Unlock()

	diag := diagnosis(b.bin+" ("+b.binSource+")", ver, cmd.Env)
	b.onEvent(BackendEvent{
		Kind: BackendEventStarted,
		Started: BackendStarted{
			PID:     cmd.Process.Pid,
			Resumed: usedResume,
			Version: ver,
			Path:    b.bin,
			Diag:    diag,
		},
	})

	// Emit visible refusal notices and reverted settings_changed events before
	// publishing applied config info or running queued prompts.
	for _, n := range configNotices {
		s.emitRelay(map[string]any{
			"relay":     "rejected",
			"kind":      "config_restore",
			"config_id": n.configID,
			"requested": n.requested,
			"applied":   n.applied,
			"reason":    n.reason,
			"message":   n.reason,
		})
		s.emitRelay(map[string]any{
			"relay":    "settings_changed",
			"by":       "jeansh",
			n.metaKind: n.applied,
		})
	}

	// Publish initial model catalog, applied settings, and session status.
	b.publishConfigInfo("", true)
	b.emitStatusLine()
	if fellBackFrom != "" {
		s.emitRelay(map[string]any{
			"relay":    "session_changed",
			"expected": fellBackFrom,
			"actual":   actualSid,
			"reason":   "previous agy session not found; started a new session",
		})
	}
	if cmds := b.snapshotSlashCommands(); len(cmds) > 0 {
		s.setSlashCommands(acpToSlashCommands(cmds))
	}

	go b.promptLoop(client, promptCh)
	go b.runWait(cmd, client, promptCh, errFrom, done)
	return nil
}

type acpConfigNotice struct {
	configID  string
	metaKind  string
	requested string
	applied   string
	reason    string
}

func acpFallbackLabel(val, emptyFallback string) string {
	if val == "" {
		return emptyFallback
	}
	return val
}

func (b *ACPBackend) applyStartupConfig(client *acpClient, sid string, reloaded bool, wantModel, wantEffort, wantPerm string) []acpConfigNotice {
	var notices []acpConfigNotice

	setOpt := func(configID, value string) error {
		ctx, cancel := context.WithTimeout(context.Background(), acpCallTimeout)
		defer cancel()
		var res struct {
			ConfigOptions []acpConfigOption `json:"configOptions"`
		}
		if err := client.Call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sid,
			"configId":  configID,
			"value":     value,
		}, &res); err != nil {
			return err
		}
		if len(res.ConfigOptions) > 0 {
			b.applyConfigOptions(res.ConfigOptions, false)
		} else {
			b.mu.Lock()
			switch configID {
			case "model":
				b.curModel = value
			case "thought_level":
				b.curEffort = value
			case "mode":
				b.curMode = value
			}
			b.mu.Unlock()
		}
		return nil
	}

	// 1. Restore model first so model-specific thought_level options refresh.
	if wantModel != "" && wantModel != "default" {
		b.mu.Lock()
		curModel := b.curModel
		hasCatalog := len(b.models) > 0
		inCatalog := slices.ContainsFunc(b.models, func(cm claudeModel) bool {
			return cm.Value == wantModel
		})
		b.mu.Unlock()

		if hasCatalog && !inCatalog {
			notices = append(notices, acpConfigNotice{
				configID:  "model",
				metaKind:  "model",
				requested: wantModel,
				applied:   curModel,
				reason:    fmt.Sprintf("Antigravity model %q is no longer available; using %q", wantModel, acpFallbackLabel(curModel, "default")),
			})
		} else if (reloaded && curModel == "") || wantModel != curModel {
			if err := setOpt("model", wantModel); err != nil {
				b.mu.Lock()
				actual := b.curModel
				b.mu.Unlock()
				notices = append(notices, acpConfigNotice{
					configID:  "model",
					metaKind:  "model",
					requested: wantModel,
					applied:   actual,
					reason:    fmt.Sprintf("Antigravity refused model %q (using %q): %s", wantModel, acpFallbackLabel(actual, "default"), plainReason(err.Error())),
				})
			} else {
				b.mu.Lock()
				actual := b.curModel
				b.mu.Unlock()
				if actual != "" && actual != wantModel {
					notices = append(notices, acpConfigNotice{
						configID:  "model",
						metaKind:  "model",
						requested: wantModel,
						applied:   actual,
						reason:    fmt.Sprintf("Antigravity did not apply model %q; using %q", wantModel, actual),
					})
				}
			}
		}
	}

	// 2. Restore thought_level (effort), emitting a visible warning if the
	// active model no longer supports it or `agy` refuses the option.
	if wantEffort != "" {
		b.mu.Lock()
		curModel := b.curModel
		curEffort := b.curEffort
		efforts, hasEffortList := b.modelEfforts[curModel]
		b.mu.Unlock()

		effortValid := effortOK[wantEffort] && (!hasEffortList || slices.Contains(efforts, wantEffort))
		if !effortValid {
			var reason string
			if hasEffortList && len(efforts) == 0 {
				reason = fmt.Sprintf("Antigravity model %q does not support effort %q; effort cleared", acpFallbackLabel(curModel, "current"), wantEffort)
			} else {
				reason = fmt.Sprintf("Antigravity thought_level %q is not available for %q; using %q", wantEffort, acpFallbackLabel(curModel, "current"), acpFallbackLabel(curEffort, "default"))
			}
			notices = append(notices, acpConfigNotice{
				configID:  "thought_level",
				metaKind:  "effort",
				requested: wantEffort,
				applied:   curEffort,
				reason:    reason,
			})
		} else if (reloaded && curEffort == "") || wantEffort != curEffort {
			if err := setOpt("thought_level", wantEffort); err != nil {
				b.mu.Lock()
				actual := b.curEffort
				b.mu.Unlock()
				notices = append(notices, acpConfigNotice{
					configID:  "thought_level",
					metaKind:  "effort",
					requested: wantEffort,
					applied:   actual,
					reason:    fmt.Sprintf("Antigravity refused thought_level %q (using %q): %s", wantEffort, acpFallbackLabel(actual, "default"), plainReason(err.Error())),
				})
			} else {
				b.mu.Lock()
				actual := b.curEffort
				b.mu.Unlock()
				if actual != "" && actual != wantEffort {
					notices = append(notices, acpConfigNotice{
						configID:  "thought_level",
						metaKind:  "effort",
						requested: wantEffort,
						applied:   actual,
						reason:    fmt.Sprintf("Antigravity did not apply thought_level %q; using %q", wantEffort, actual),
					})
				}
			}
		}
	}

	// 3. Restore mode, mapping acceptEdits -> accept-edits.
	// bypassPermissions is a process-level CLI flag (--dangerously-skip-permissions),
	// NOT a configOptions value, so record it locally and skip set_config_option.
	if wantPerm == "bypassPermissions" {
		b.mu.Lock()
		b.curMode = "bypassPermissions"
		b.mu.Unlock()
	} else if wantPerm != "" {
		acpMode := toACPMode(wantPerm)
		b.mu.Lock()
		curMode := b.curMode
		availModes := append([]string(nil), b.modes...)
		b.mu.Unlock()
		if len(availModes) == 0 {
			availModes = b.Capabilities().Modes
		}

		actualPerm := func(m string) string {
			p := fromACPMode(m)
			if p == "" {
				return "default"
			}
			return p
		}

		if !slices.Contains(availModes, acpMode) {
			applied := actualPerm(curMode)
			notices = append(notices, acpConfigNotice{
				configID:  "mode",
				metaKind:  "permission_mode",
				requested: wantPerm,
				applied:   applied,
				reason:    fmt.Sprintf("Antigravity does not support mode %q; using %q", wantPerm, applied),
			})
		} else if (reloaded && curMode == "") || acpMode != curMode {
			if err := setOpt("mode", acpMode); err != nil {
				b.mu.Lock()
				actualMode := b.curMode
				b.mu.Unlock()
				applied := actualPerm(actualMode)
				notices = append(notices, acpConfigNotice{
					configID:  "mode",
					metaKind:  "permission_mode",
					requested: wantPerm,
					applied:   applied,
					reason:    fmt.Sprintf("Antigravity refused mode %q (using %q): %s", wantPerm, applied, plainReason(err.Error())),
				})
			} else {
				b.mu.Lock()
				actualMode := b.curMode
				b.mu.Unlock()
				if actualMode != "" && actualMode != acpMode {
					applied := actualPerm(actualMode)
					notices = append(notices, acpConfigNotice{
						configID:  "mode",
						metaKind:  "permission_mode",
						requested: wantPerm,
						applied:   applied,
						reason:    fmt.Sprintf("Antigravity did not apply mode %q; using %q", wantPerm, applied),
					})
				}
			}
		}
	}

	return notices
}

func (b *ACPBackend) runWait(cmd *exec.Cmd, client *acpClient, promptCh chan acpPromptItem, errFrom int64, done chan struct{}) {
	<-client.Done()
	b.closePromptQueue(promptCh)
	waitErr := cmd.Wait()

	ex := BackendExit{}
	var ee *exec.ExitError
	if errors.As(waitErr, &ee) {
		ex.Code = ee.ExitCode()
		if ws, ok := ee.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
			ex.Signal = ws.Signal().String()
		}
	}
	if b.errf != nil {
		if tail := stderrSince(b.errf.Name(), errFrom); tail != "" {
			ex.Stderr = tail
		}
	}
	b.onEvent(BackendEvent{Kind: BackendEventExit, Exit: ex})
	close(done)
}

func (b *ACPBackend) closePromptQueue(ch chan acpPromptItem) {
	b.mu.Lock()
	if b.promptCh == ch && !b.promptClosed {
		b.promptClosed = true
		close(ch)
	}
	b.mu.Unlock()
}

// ---- Backend input & control methods ---------------------------------------

func (b *ACPBackend) SendUser(line []byte) bool {
	blocks := parseUserPromptBlocks(line)
	if len(blocks) == 0 {
		return false
	}
	b.mu.Lock()
	if b.promptClosed || b.promptCh == nil || b.closing {
		b.mu.Unlock()
		return false
	}
	ch := b.promptCh
	b.mu.Unlock()

	select {
	case ch <- acpPromptItem{blocks: blocks}:
		return true
	default:
		// Channel full (unlikely at cap 64); block in goroutine if still open.
		go func() {
			defer func() { _ = recover() }()
			ch <- acpPromptItem{blocks: blocks}
		}()
		return true
	}
}

func (b *ACPBackend) promptLoop(client *acpClient, promptCh chan acpPromptItem) {
	for item := range promptCh {
		b.executePrompt(client, item.blocks)
	}
}

func (b *ACPBackend) executePrompt(client *acpClient, blocks []map[string]any) {
	b.mu.Lock()
	sid := b.sessionID
	curModel := b.curModel
	curMode := b.curMode
	cmds := make([]string, 0, len(b.slashCommands))
	for _, c := range b.slashCommands {
		cmds = append(cmds, c.Name)
	}
	b.textBuf.Reset()
	b.turnText.Reset()
	b.turnErr = nil
	b.tools = map[string]*acpToolState{}
	b.turnUsage = acpTurnUsage{}
	b.promptActive = true
	b.bgIdle = false
	b.cancelBgIdleTimerLocked()
	b.mu.Unlock()
	defer func() {
		b.mu.Lock()
		b.promptActive = false
		b.bgIdle = false
		b.cancelBgIdleTimerLocked()
		b.mu.Unlock()
	}()

	var cwd string
	if b.s != nil && b.s.meta != nil {
		b.s.mu.Lock()
		cwd = b.s.meta.Cwd
		b.s.mu.Unlock()
	}

	// Emit system/init at turn start (when turnActive is already true) so
	// clients receive slash_commands, model, cwd, and permissionMode cleanly
	// without falsely marking an idle agent as working.
	initEv := map[string]any{
		"type":           "system",
		"subtype":        "init",
		"session_id":     sid,
		"cwd":            cwd,
		"model":          curModel,
		"permissionMode": fromACPMode(curMode),
	}
	if len(cmds) > 0 {
		initEv["slash_commands"] = cmds
	}
	b.emitJSON(initEv)

	var res struct {
		StopReason string    `json:"stopReason"`
		Error      *acpError `json:"error"`
		Usage      *struct {
			InputTokens      int64 `json:"inputTokens"`
			OutputTokens     int64 `json:"outputTokens"`
			CacheReadTokens  int64 `json:"cacheReadTokens"`
			CachedReadTokens int64 `json:"cachedReadTokens"`
			CacheWriteTokens int64 `json:"cacheWriteTokens"`
		} `json:"usage"`
	}
	err := client.Call(context.Background(), "session/prompt", map[string]any{
		"sessionId": sid,
		"prompt":    blocks,
	}, &res)

	// Flush any buffered assistant text before emitting the turn result.
	b.mu.Lock()
	b.cancelBgIdleTimerLocked()
	var leftoverSchedules []string
	for _, st := range b.tools {
		if st.bgSchedule && !isACPDaemonSchedule(st.input) {
			st.bgSchedule = false
			leftoverSchedules = append(leftoverSchedules, st.id)
		}
	}
	b.mu.Unlock()
	if len(leftoverSchedules) > 0 && b.s != nil {
		cancelled := err != nil || res.Error != nil || res.StopReason == "cancelled"
		for _, id := range leftoverSchedules {
			b.s.completeACPSchedule(id, cancelled)
		}
	}
	b.flushText()

	// Merge usage from the prompt response with any usage_update notifications.
	b.mu.Lock()
	u := b.turnUsage
	model := b.curModel
	turnText := b.turnText.String()
	turnErr := b.turnErr
	b.mu.Unlock()
	if res.Usage != nil {
		if res.Usage.InputTokens > 0 {
			u.inputTokens = res.Usage.InputTokens
		}
		if res.Usage.OutputTokens > 0 {
			u.outputTokens = res.Usage.OutputTokens
		}
		if res.Usage.CacheReadTokens > 0 {
			u.cacheReadTokens = res.Usage.CacheReadTokens
		} else if res.Usage.CachedReadTokens > 0 {
			u.cacheReadTokens = res.Usage.CachedReadTokens
		}
		if res.Usage.CacheWriteTokens > 0 {
			u.cacheWriteTokens = res.Usage.CacheWriteTokens
		}
	}

	if err != nil {
		if isACPAuthError(err) {
			b.emitJSON(map[string]any{
				"type":             "result",
				"subtype":          "error",
				"is_error":         true,
				"api_error_status": 401,
				"session_id":       sid,
				"result":           "Not logged in to Antigravity: run 'agy login' on this host (" + err.Error() + ")",
			})
			return
		}
		if errors.Is(err, errACPClosed) {
			return
		}
		if isACPCancelledError(err) {
			b.emitJSON(map[string]any{
				"type":       "result",
				"subtype":    "cancelled",
				"is_error":   false,
				"session_id": sid,
			})
			return
		}
		if isACPQuotaError(err) || isACPQuotaError(turnErr) || isACPQuotaText(turnText) {
			resetsAt := parseACPResetTime(b.timeNow(), err, turnErr, turnText)
			b.emitQuotaLimitResult(sid, resetsAt, err.Error())
			return
		}
		b.emitJSON(map[string]any{
			"type":       "result",
			"subtype":    "error",
			"is_error":   true,
			"session_id": sid,
			"result":     err.Error(),
		})
		return
	}

	if res.Error != nil {
		if isACPAuthError(res.Error) {
			b.emitJSON(map[string]any{
				"type":             "result",
				"subtype":          "error",
				"is_error":         true,
				"api_error_status": 401,
				"session_id":       sid,
				"result":           "Not logged in to Antigravity: run 'agy login' on this host (" + res.Error.Error() + ")",
			})
			return
		}
		if isACPQuotaError(res.Error) || isACPQuotaError(turnErr) || isACPQuotaText(turnText) {
			resetsAt := parseACPResetTime(b.timeNow(), res.Error, turnErr, turnText)
			b.emitQuotaLimitResult(sid, resetsAt, res.Error.Error())
			return
		}
		b.emitJSON(map[string]any{
			"type":       "result",
			"subtype":    "error",
			"is_error":   true,
			"session_id": sid,
			"result":     res.Error.Error(),
		})
		return
	}

	if turnErr != nil && isACPQuotaError(turnErr) {
		resetsAt := parseACPResetTime(b.timeNow(), turnErr, nil, turnText)
		b.emitQuotaLimitResult(sid, resetsAt, turnErr.Error())
		return
	}

	if isACPQuotaStopReason(res.StopReason) || (isACPErrorStopReason(res.StopReason) && isACPQuotaText(turnText)) {
		resetsAt := parseACPResetTime(b.timeNow(), nil, turnErr, turnText)
		msg := strings.TrimSpace(turnText)
		if msg == "" {
			msg = "Antigravity quota limit reached (" + res.StopReason + ")"
		}
		b.emitQuotaLimitResult(sid, resetsAt, msg)
		return
	}

	subtype := "success"
	if res.StopReason == "cancelled" {
		subtype = "cancelled"
	}
	ev := map[string]any{
		"type":       "result",
		"subtype":    subtype,
		"is_error":   false,
		"session_id": sid,
	}
	if usage := usageSnapshotMap(u); usage != nil {
		ev["usage"] = usage
	}
	if u.contextWindow > 0 {
		ev["modelUsage"] = map[string]any{
			model: map[string]any{"contextWindow": u.contextWindow},
		}
	}
	if u.hasCost && u.costUSD >= 0 {
		ev["total_cost_usd"] = u.costUSD
	}
	b.emitJSON(ev)
}

func (b *ACPBackend) AnswerPermission(line []byte) bool {
	var msg struct {
		Response struct {
			RequestID string `json:"request_id"`
			Response  struct {
				Behavior           string          `json:"behavior"`
				UpdatedPermissions json.RawMessage `json:"updatedPermissions"`
			} `json:"response"`
		} `json:"response"`
	}
	if json.Unmarshal(line, &msg) != nil || msg.Response.RequestID == "" {
		return false
	}
	b.mu.Lock()
	perm, ok := b.pendingPerms[msg.Response.RequestID]
	if ok {
		delete(b.pendingPerms, msg.Response.RequestID)
	}
	client := b.client
	b.mu.Unlock()
	if !ok || client == nil {
		return false
	}

	allow := msg.Response.Response.Behavior == "allow"
	if allow && b.s != nil {
		// Persist remembered rules BEFORE replying to `agy acp` so a back-to-back
		// permission request in the same turn immediately sees them.
		b.s.keepRules(line)
		b.saveProjectRulesFromAnswer(line)
	}
	// Always reply allow_once / reject_once to `agy acp`: Wren owns the narrow
	// remembered rules (per-agent and per-project) and auto-approves matches.
	optionID := pickACPPermissionOption(perm.options, allow, false)
	if allow {
		b.recordPermMeta(perm.toolUseID, true, "user_temporary")
	} else {
		b.recordPermMeta(perm.toolUseID, false, "user_reject")
	}

	err := client.Respond(perm.rpcID, map[string]any{
		"outcome": map[string]any{
			"outcome":  "selected",
			"optionId": optionID,
		},
	})
	return err == nil
}

func (b *ACPBackend) currentFolder() string {
	if b.s == nil {
		return ""
	}
	b.s.mu.Lock()
	folder := b.s.folder
	if folder == "" && b.s.meta != nil {
		folder = folderOf(b.s.meta.Cwd)
	}
	b.s.mu.Unlock()
	return folder
}

func (b *ACPBackend) resolvedProjectRoot(folder string) string {
	if folder == "" {
		return ""
	}
	b.mu.Lock()
	if b.projectRoot != "" && b.projectRootFor == folder {
		root := b.projectRoot
		b.mu.Unlock()
		return root
	}
	b.mu.Unlock()

	root, err := settingsRoot(folder)
	if err != nil || root == "" {
		return ""
	}
	b.mu.Lock()
	b.projectRoot = root
	b.projectRootFor = folder
	b.mu.Unlock()
	return root
}

func (b *ACPBackend) saveProjectRulesFromAnswer(line []byte) {
	proj := projectRules(line)
	if len(proj) == 0 {
		return
	}
	folder := b.currentFolder()
	root := b.resolvedProjectRoot(folder)
	if root == "" {
		return
	}
	if err := saveProjectRules(root, proj); err != nil {
		os.Stderr.WriteString("jeansh-agent: cannot keep project allowed rules: " + err.Error() + "\n")
	}
}

func (b *ACPBackend) matchRemembered(toolName string, input map[string]any) (keptRule, string, bool) {
	if b.s == nil {
		return keptRule{}, "", false
	}
	b.s.mu.Lock()
	dir := b.s.dir
	var sid string
	if b.s.meta != nil {
		sid = b.s.meta.SessionID
	}
	folder := b.s.folder
	if folder == "" && b.s.meta != nil {
		folder = folderOf(b.s.meta.Cwd)
	}
	b.s.mu.Unlock()
	if folder == "" {
		return keptRule{}, "", false
	}
	sessAllow := loadRules(dir, sid, folder)
	var projAllow, projDeny []keptRule
	if root := b.resolvedProjectRoot(folder); root != "" {
		projAllow, projDeny = loadProjectRules(root)
	}
	return matchRememberedRule(sessAllow, projAllow, projDeny, toolName, input, folder)
}

func pickACPPermissionOption(options []acpPermOption, allow, wantAlways bool) string {
	if allow {
		if wantAlways {
			for _, o := range options {
				if o.Kind == "allow_always" || o.OptionID == "allow_always" {
					return o.OptionID
				}
			}
		}
		for _, o := range options {
			if o.Kind == "allow_once" || o.OptionID == "allow_once" {
				return o.OptionID
			}
		}
		for _, o := range options {
			if strings.HasPrefix(o.Kind, "allow") || strings.Contains(strings.ToLower(o.OptionID), "allow") {
				return o.OptionID
			}
		}
		return "allow"
	}
	for _, o := range options {
		if o.Kind == "reject_once" || o.OptionID == "reject_once" {
			return o.OptionID
		}
	}
	for _, o := range options {
		k := strings.ToLower(o.Kind)
		id := strings.ToLower(o.OptionID)
		if strings.HasPrefix(k, "reject") || strings.HasPrefix(k, "deny") ||
			strings.Contains(id, "reject") || strings.Contains(id, "deny") {
			return o.OptionID
		}
	}
	return "deny"
}

func (b *ACPBackend) SetModel(rid, model string) bool {
	client, sid := b.activeClient()
	if client == nil || sid == "" {
		return false
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), acpCallTimeout)
		defer cancel()
		var res struct {
			ConfigOptions []acpConfigOption `json:"configOptions"`
		}
		err := client.Call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sid,
			"configId":  "model",
			"value":     model,
		}, &res)
		if err != nil {
			b.emitControlResponse(rid, "error", formatACPError("set model", err).Error(), nil)
			return
		}
		if len(res.ConfigOptions) > 0 {
			b.applyConfigOptions(res.ConfigOptions, false)
		} else {
			b.mu.Lock()
			b.curModel = model
			b.mu.Unlock()
		}
		// Publish refreshed models (per-model effortLevels may have changed).
		b.publishModelsOnly()
		b.emitControlResponse(rid, "success", "", map[string]any{})
		b.emitStatusLine()
	}()
	return true
}

func (b *ACPBackend) isBypassMode() bool {
	b.mu.Lock()
	if b.launchedBypass || b.curMode == "bypassPermissions" {
		b.mu.Unlock()
		return true
	}
	curMode := b.curMode
	b.mu.Unlock()
	if curMode != "" || b.s == nil {
		return false
	}
	b.s.mu.Lock()
	bypass := b.s.meta != nil && b.s.meta.PermMode == "bypassPermissions"
	b.s.mu.Unlock()
	return bypass
}

func (b *ACPBackend) SetPermissionMode(rid, mode string) bool {
	client, sid := b.activeClient()
	if client == nil || sid == "" {
		return false
	}
	b.mu.Lock()
	launchedBypass := b.launchedBypass
	b.mu.Unlock()

	if mode == "bypassPermissions" {
		go func() {
			b.mu.Lock()
			b.curMode = "bypassPermissions"
			b.mu.Unlock()
			if b.s != nil {
				b.s.mu.Lock()
				b.s.childPerm = mode
				if b.s.meta != nil {
					b.s.meta.PermMode = mode
				}
				b.s.mu.Unlock()
			}
			b.emitControlResponse(rid, "success", "", map[string]any{})
			b.emitStatusLine()
		}()
		return true
	}
	if launchedBypass {
		go b.emitControlResponse(rid, "error", "leaving bypassPermissions requires restarting agy", nil)
		return true
	}
	acpMode := toACPMode(mode)
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), acpCallTimeout)
		defer cancel()
		var res struct {
			ConfigOptions []acpConfigOption `json:"configOptions"`
		}
		err := client.Call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sid,
			"configId":  "mode",
			"value":     acpMode,
		}, &res)
		if err != nil {
			b.emitControlResponse(rid, "error", formatACPError("set mode", err).Error(), nil)
			return
		}
		b.mu.Lock()
		b.curMode = acpMode
		b.mu.Unlock()
		if len(res.ConfigOptions) > 0 {
			b.applyConfigOptions(res.ConfigOptions, false)
		}
		if b.s != nil {
			b.s.mu.Lock()
			b.s.childPerm = mode
			if b.s.meta != nil {
				b.s.meta.PermMode = mode
			}
			b.s.mu.Unlock()
		}
		b.emitControlResponse(rid, "success", "", map[string]any{})
		b.emitStatusLine()
	}()
	return true
}

func (b *ACPBackend) SetEffort(rid string, effort any) bool {
	client, sid := b.activeClient()
	if client == nil || sid == "" {
		return false
	}
	val, _ := effort.(string)
	if val == "" {
		b.mu.Lock()
		val = b.defaultEffort
		b.mu.Unlock()
		if val == "" {
			val = "medium"
		}
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), acpCallTimeout)
		defer cancel()
		var res struct {
			ConfigOptions []acpConfigOption `json:"configOptions"`
		}
		err := client.Call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sid,
			"configId":  "thought_level",
			"value":     val,
		}, &res)
		if err != nil {
			b.emitControlResponse(rid, "error", formatACPError("set effort", err).Error(), nil)
			return
		}
		if len(res.ConfigOptions) > 0 {
			b.applyConfigOptions(res.ConfigOptions, false)
		} else {
			b.mu.Lock()
			b.curEffort = val
			b.mu.Unlock()
		}
		b.emitControlResponse(rid, "success", "", map[string]any{})
	}()
	return true
}

func (b *ACPBackend) Interrupt(rid string, sendNow bool, messageUUID string) bool {
	client, sid := b.activeClient()
	if client == nil || sid == "" {
		return false
	}
	if err := client.Notify("session/cancel", map[string]any{
		"sessionId": sid,
	}); err != nil {
		go b.emitControlResponse(rid, "error", err.Error(), nil)
		return false
	}
	// Cancel any open permission requests and drain queued prompts (when not
	// sending a replacement message) so stopping a stuck turn does not fire
	// stale queued prompts and emit duplicate Interrupted rows.
	b.mu.Lock()
	open := make([]acpPendingPerm, 0, len(b.pendingPerms))
	for id, p := range b.pendingPerms {
		open = append(open, p)
		delete(b.pendingPerms, id)
	}
	var ch chan acpPromptItem
	if !sendNow {
		ch = b.promptCh
	}
	b.mu.Unlock()
	if ch != nil {
	drain:
		for {
			select {
			case _, ok := <-ch:
				if !ok {
					break drain
				}
			default:
				break drain
			}
		}
	}
	for _, p := range open {
		_ = client.Respond(p.rpcID, map[string]any{
			"outcome": map[string]any{"outcome": "cancelled"},
		})
	}
	return true
}

// WriteRaw handles relay-internal messages such as injected user prompts
// (usage-limit auto-continue, job/wakeup notifications) and control_request
// messages (such as get_settings read-backs and picks from waking agents).
func (b *ACPBackend) WriteRaw(line []byte) bool {
	var msg struct {
		Type      string `json:"type"`
		RequestID string `json:"request_id"`
		Request   struct {
			Subtype  string         `json:"subtype"`
			Model    string         `json:"model"`
			Mode     string         `json:"mode"`
			TaskID   string         `json:"task_id"`
			Settings map[string]any `json:"settings"`
		} `json:"request"`
	}
	if json.Unmarshal(line, &msg) != nil {
		return false
	}
	if msg.Type == "user" {
		return b.SendUser(line)
	}
	if msg.Type != "control_request" {
		return false
	}
	rid := msg.RequestID
	switch msg.Request.Subtype {
	case "get_settings":
		b.mu.Lock()
		model, effort := b.curModel, b.curEffort
		b.mu.Unlock()
		go b.emitControlResponse(rid, "success", "", map[string]any{
			"applied": map[string]any{
				"model":              model,
				"effort":             effort,
				"ultracode":          false,
				"ultracodeAvailable": false,
			},
		})
		return true
	case "set_model":
		return b.SetModel(rid, msg.Request.Model)
	case "set_permission_mode":
		return b.SetPermissionMode(rid, msg.Request.Mode)
	case "apply_flag_settings":
		if v, ok := msg.Request.Settings["effortLevel"]; ok {
			return b.SetEffort(rid, v)
		}
		if rid != "" {
			go b.emitControlResponse(rid, "error", "this setting is not supported by agy", nil)
		}
		return true
	case "stop_task":
		taskID := msg.Request.TaskID
		b.mu.Lock()
		isSubAgent := b.subAgents.byID[taskID] != nil || b.subAgents.byToolCall[taskID] != ""
		b.mu.Unlock()
		if isSubAgent {
			return b.stopSubAgentTask(rid, taskID)
		}
		return b.StopTask(rid, taskID)
	default:
		if rid != "" {
			go b.emitControlResponse(rid, "error", "control request "+msg.Request.Subtype+" is not supported by agy", nil)
		}
		return false
	}
}

// Close sends a best-effort session/close notification/request with a short
// timeout and closes stdin. Safe to call while server.mu is held.
func (b *ACPBackend) Close() error {
	b.mu.Lock()
	if b.closing {
		b.mu.Unlock()
		return nil
	}
	b.closing = true
	b.cancelBgIdleTimerLocked()
	client := b.client
	sid := b.sessionID
	promptCh := b.promptCh
	b.mu.Unlock()

	b.closePromptQueue(promptCh)
	if client == nil {
		return nil
	}
	go func() {
		if sid != "" {
			ctx, cancel := context.WithTimeout(context.Background(), acpCloseTimeout)
			_ = client.Call(ctx, "session/close", map[string]any{"sessionId": sid}, nil)
			cancel()
		}
		_ = client.Close()
	}()
	return nil
}

func (b *ACPBackend) Kill(hard bool) {
	b.mu.Lock()
	c := b.cmd
	b.mu.Unlock()
	if c != nil && c.Process != nil {
		killGroup(c.Process.Pid, hard)
	}
}

func (b *ACPBackend) Done() <-chan struct{} {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.childDone
}

func (b *ACPBackend) activeClient() (*acpClient, string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closing {
		return nil, ""
	}
	return b.client, b.sessionID
}

// ---- ACP Server -> Client notifications & requests -------------------------

func (b *ACPBackend) onNotification(method string, params json.RawMessage) {
	if method != "session/update" {
		return
	}
	var env struct {
		SessionID string          `json:"sessionId"`
		Update    json.RawMessage `json:"update"`
	}
	if json.Unmarshal(params, &env) != nil || len(env.Update) == 0 {
		return
	}
	var kindProbe struct {
		SessionUpdate string `json:"sessionUpdate"`
	}
	if json.Unmarshal(env.Update, &kindProbe) != nil {
		return
	}

	suppress := b.suppressReplay.Load()
	switch kindProbe.SessionUpdate {
	case "config_option_update":
		var u struct {
			ConfigOptions []acpConfigOption `json:"configOptions"`
		}
		if json.Unmarshal(env.Update, &u) == nil && len(u.ConfigOptions) > 0 {
			b.applyConfigOptions(u.ConfigOptions, !suppress)
		}
	case "current_mode_update":
		var u struct {
			CurrentModeID string `json:"currentModeId"`
		}
		if json.Unmarshal(env.Update, &u) == nil && u.CurrentModeID != "" {
			b.mu.Lock()
			if !b.launchedBypass && b.curMode != "bypassPermissions" {
				b.curMode = u.CurrentModeID
			}
			b.mu.Unlock()
			if !suppress {
				b.emitStatusLine()
			}
		}
	case "available_commands_update":
		var u struct {
			AvailableCommands []acpSlashCommand `json:"availableCommands"`
		}
		if json.Unmarshal(env.Update, &u) == nil {
			b.mu.Lock()
			b.slashCommands = append([]acpSlashCommand(nil), u.AvailableCommands...)
			b.mu.Unlock()
			if !suppress && b.s != nil && len(u.AvailableCommands) > 0 {
				b.s.setSlashCommands(acpToSlashCommands(u.AvailableCommands))
			}
		}
	case "session_info_update":
		var u struct {
			Title string `json:"title"`
		}
		if json.Unmarshal(env.Update, &u) == nil {
			title := strings.TrimSpace(plainName(u.Title))
			if title != "" && b.s != nil && !suppress {
				b.s.mu.Lock()
				changed := b.s.meta.Name != title
				if changed {
					b.s.meta.Name = title
					writeMeta(b.s.dir, b.s.meta)
				}
				b.s.mu.Unlock()
				if changed {
					b.s.emitRelay(map[string]any{
						"relay": "session_info",
						"title": title,
					})
				}
			}
		}
	case "agent_message_chunk":
		var u struct {
			MessageID string `json:"messageId"`
			Content   struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
		}
		if json.Unmarshal(env.Update, &u) == nil && u.Content.Type == "text" && u.Content.Text != "" {
			if suppress {
				b.mu.Lock()
				if b.replay != nil {
					b.replay.addAgentText(u.Content.Text, u.MessageID)
				}
				b.mu.Unlock()
				return
			}
			b.promoteOpenSchedulesToBackground()
			b.mu.Lock()
			b.cancelBgIdleTimerLocked()
			b.textBuf.WriteString(u.Content.Text)
			b.turnText.WriteString(u.Content.Text)
			b.mu.Unlock()
		}
	case "error":
		if suppress {
			return
		}
		var u struct {
			Code    int             `json:"code"`
			Message string          `json:"message"`
			Error   *acpError       `json:"error"`
			Data    json.RawMessage `json:"data"`
		}
		if json.Unmarshal(env.Update, &u) == nil {
			var ae *acpError
			if u.Error != nil {
				ae = u.Error
			} else if u.Message != "" || u.Code != 0 || len(u.Data) > 0 {
				ae = &acpError{Code: u.Code, Message: u.Message, Data: u.Data}
			}
			if ae != nil {
				b.mu.Lock()
				b.turnErr = ae
				b.mu.Unlock()
			}
		}
	case "user_message_chunk":
		if suppress {
			var u struct {
				Content struct {
					Type string `json:"type"`
					Text string `json:"text"`
				} `json:"content"`
			}
			if json.Unmarshal(env.Update, &u) == nil && u.Content.Type == "text" && u.Content.Text != "" {
				b.mu.Lock()
				if b.replay != nil {
					b.replay.addUserText(u.Content.Text)
				}
				b.mu.Unlock()
			}
		}
		return
	case "agent_thought_chunk", "plan":
		// Thinking chunks and plan summaries are ignored.
		return
	case "tool_call":
		if suppress {
			b.mu.Lock()
			if b.replay != nil {
				b.replay.addToolCall(env.Update)
			}
			b.mu.Unlock()
			return
		}
		b.handleToolCall(env.Update)
	case "tool_call_update":
		if suppress {
			b.mu.Lock()
			if b.replay != nil {
				b.replay.addToolCallUpdate(env.Update)
			}
			b.mu.Unlock()
			return
		}
		b.handleToolCallUpdate(env.Update)
	case "usage_update":
		if suppress {
			return
		}
		b.handleUsageUpdate(env.Update)
	}
}

func (b *ACPBackend) onRequest(id json.RawMessage, method string, params json.RawMessage) {
	if method != "session/request_permission" {
		if client, _ := b.activeClient(); client != nil {
			_ = client.RespondError(id, -32601, "method not supported: "+method)
		}
		return
	}
	var req struct {
		SessionID string             `json:"sessionId"`
		ToolCall  acpToolCallPayload `json:"toolCall"`
		Options   []acpPermOption    `json:"options"`
	}
	if err := json.Unmarshal(params, &req); err != nil {
		if client, _ := b.activeClient(); client != nil {
			_ = client.RespondError(id, -32602, "invalid permission params: "+err.Error())
		}
		return
	}

	b.mu.Lock()
	b.cancelBgIdleTimerLocked()
	b.mu.Unlock()
	b.flushText()

	toolName, input := mapACPToolCallWithMeta(
		req.ToolCall.Kind,
		req.ToolCall.Name,
		req.ToolCall.Title,
		req.ToolCall.RawInput,
		req.ToolCall.Args,
		firstLocationPath(req.ToolCall.Locations),
	)
	if req.ToolCall.Title != "" && req.ToolCall.Title != toolName && input["title"] == nil && input["description"] == nil && input["command"] == nil {
		input["description"] = req.ToolCall.Title
	}

	// Silently auto-approve Wren's built-in internal MCP servers (`jeansh-db`
	// and `wren-history`) so users only see Wren's own AdeDbCard gate,
	// matching Claude's `--allowedTools mcp__jeansh-db mcp__wren-history`.
	if isBuiltinWrenMCPTool(toolName) {
		b.recordPermMeta(req.ToolCall.ToolCallID, true, "config")
		if client, _ := b.activeClient(); client != nil {
			optionID := pickACPPermissionOption(req.Options, true, false)
			_ = client.Respond(id, map[string]any{
				"outcome": map[string]any{
					"outcome":  "selected",
					"optionId": optionID,
				},
			})
		}
		return
	}

	// Silently auto-approve all permission requests in bypassPermissions mode
	// without emitting `can_use_tool` or `auto_allowed` banners.
	if b.isBypassMode() {
		b.recordPermMeta(req.ToolCall.ToolCallID, true, "config")
		if client, _ := b.activeClient(); client != nil {
			optionID := pickACPPermissionOption(req.Options, true, false)
			_ = client.Respond(id, map[string]any{
				"outcome": map[string]any{
					"outcome":  "selected",
					"optionId": optionID,
				},
			})
		}
		return
	}

	// Check remembered per-agent and per-project allow rules before interrupting
	// the user with a `can_use_tool` permission card.
	if rule, dest, matched := b.matchRemembered(toolName, input); matched {
		b.recordPermMeta(req.ToolCall.ToolCallID, true, "config")
		if client, _ := b.activeClient(); client != nil {
			optionID := pickACPPermissionOption(req.Options, true, false)
			_ = client.Respond(id, map[string]any{
				"outcome": map[string]any{
					"outcome":  "selected",
					"optionId": optionID,
				},
			})
		}
		if b.s != nil {
			b.s.emitRelay(map[string]any{
				"relay":       "auto_allowed",
				"tool_name":   toolName,
				"rule":        rule.String(),
				"destination": dest,
			})
		}
		return
	}

	reqID := b.nextID("perm", &b.permSeq)
	b.mu.Lock()
	b.pendingPerms[reqID] = acpPendingPerm{
		rpcID:     append(json.RawMessage(nil), id...),
		options:   append([]acpPermOption(nil), req.Options...),
		toolUseID: req.ToolCall.ToolCallID,
	}
	b.mu.Unlock()

	reqBody := map[string]any{
		"subtype":   "can_use_tool",
		"tool_name": toolName,
		"input":     input,
	}
	if req.ToolCall.ToolCallID != "" {
		reqBody["tool_use_id"] = req.ToolCall.ToolCallID
	}
	if suggested := acpSuggestedRules(toolName, input, b.currentFolder()); len(suggested) > 0 {
		reqBody["permission_suggestions"] = []map[string]any{
			{
				"type":     "addRules",
				"behavior": "allow",
				"rules":    suggested,
			},
		}
	}
	ctrl := map[string]any{
		"type":       "control_request",
		"request_id": reqID,
		"request":    reqBody,
	}
	b.emitJSON(ctrl)
}

func (b *ACPBackend) handleToolCall(raw json.RawMessage) {
	var tc acpToolCallPayload
	if json.Unmarshal(raw, &tc) != nil || tc.ToolCallID == "" {
		return
	}

	b.promoteOpenSchedulesToBackground()
	b.mu.Lock()
	b.cancelBgIdleTimerLocked()
	b.mu.Unlock()
	b.flushText()

	toolName, input := mapACPToolCallWithMeta(tc.Kind, tc.Name, tc.Title, tc.RawInput, tc.Args, firstLocationPath(tc.Locations))
	parts := formatACPToolContent(tc.Content)
	hasRawInput := hasNonEmptyJSONObject(tc.RawInput) || hasNonEmptyJSONObject(tc.Args)
	isFinal := tc.Status == "completed" || tc.Status == "failed"
	isSched := isACPScheduleCall(toolName, tc.Title, input)
	isKill := isACPManageTaskKill(toolName, tc.Title, input)
	runCmd := extractACPRunCmdMeta(tc.Kind, tc.Name, tc.Title, tc.RawInput, tc.Args)
	manageTask := extractACPManageTaskMeta(tc.Name, tc.Title, tc.RawInput, tc.Args)

	var emitStart bool
	var emitResult bool
	var resultText string
	var resultRaw json.RawMessage
	var resultName string
	var resultInput map[string]any
	var resultPermMeta []map[string]any
	var isErr bool
	var sid, model string
	var taskEvents []acpTaskEvent

	b.mu.Lock()
	if b.tasks == nil {
		b.tasks = newACPTaskTracker()
	}
	sid, model = b.sessionID, b.curModel
	st := b.tools[tc.ToolCallID]
	if st == nil {
		st = &acpToolState{
			id:           tc.ToolCallID,
			name:         toolName,
			title:        tc.Title,
			kind:         tc.Kind,
			input:        input,
			isSchedule:   isSched,
			isManageKill: isKill,
			runCmd:       runCmd,
			manageTask:   manageTask,
		}
		b.tools[tc.ToolCallID] = st
	} else if hasRawInput {
		st.name = toolName
		st.input = input
		st.isSchedule = isSched
		st.isManageKill = isKill
		if runCmd.isRunCmd {
			st.runCmd = runCmd
		}
		if manageTask.isManage {
			st.manageTask = manageTask
		}
	}
	if !st.emittedStart && (hasRawInput || isFinal) {
		st.emittedStart = true
		emitStart = true
	}
	if len(parts) > 0 {
		st.parts = append(st.parts, parts...)
	}
	if len(tc.RawOutput) > 0 && string(tc.RawOutput) != "null" {
		st.rawOutput = append(json.RawMessage(nil), tc.RawOutput...)
	}
	if isFinal && !st.emittedResult {
		st.emittedResult = true
		emitResult = true
		isErr = tc.Status == "failed"
		resultText = finalizeToolResult(st)
		resultRaw = append(json.RawMessage(nil), st.rawOutput...)
		resultName = st.name
		resultInput = st.input
		resultPermMeta = st.permMeta
		if st.isManageKill && !isErr {
			b.lastManageKillAt = b.timeNow()
		}
	}
	if emitStart || emitResult {
		now := b.timeNow()
		taskEvents = append(taskEvents, b.collectRunCmdEventsLocked(st, tc.ToolCallID, emitResult, isErr, resultText, now)...)
		if emitResult {
			taskEvents = append(taskEvents, b.collectManageTaskEventsLocked(st, isErr, resultText, now)...)
		}
	}
	b.mu.Unlock()

	if emitStart {
		b.emitToolUse(sid, model, tc.ToolCallID, toolName, input)
		b.observeSubAgentToolStart(toolName, input)
	}
	if emitResult {
		b.emitToolResult(sid, tc.ToolCallID, resultText, isErr, resultPermMeta)
		b.observeSubAgentToolResult(sid, tc.ToolCallID, resultName, resultInput, resultText, resultRaw, isErr)
	}
	if len(taskEvents) > 0 {
		b.emitTaskEvents(taskEvents)
	}
}

func (b *ACPBackend) handleToolCallUpdate(raw json.RawMessage) {
	var upd acpToolCallPayload
	if json.Unmarshal(raw, &upd) != nil || upd.ToolCallID == "" {
		return
	}

	parts := formatACPToolContent(upd.Content)

	var emitStart bool
	var startName string
	var startInput map[string]any
	var emitResult bool
	var resultText string
	var resultRaw json.RawMessage
	var resultName string
	var resultInput map[string]any
	var resultPermMeta []map[string]any
	var isErr bool
	var completeSched bool
	var completeSchedCancelled bool
	var sid, model string
	var taskEvents []acpTaskEvent

	b.mu.Lock()
	if b.tasks == nil {
		b.tasks = newACPTaskTracker()
	}
	b.cancelBgIdleTimerLocked()
	sid, model = b.sessionID, b.curModel
	st := b.tools[upd.ToolCallID]
	locPath := firstLocationPath(upd.Locations)
	hasInput := hasNonEmptyJSONObject(upd.RawInput) || hasNonEmptyJSONObject(upd.Args)
	if st == nil {
		name, input := mapACPToolCallWithMeta(upd.Kind, upd.Name, upd.Title, upd.RawInput, upd.Args, locPath)
		st = &acpToolState{
			id:           upd.ToolCallID,
			name:         name,
			title:        upd.Title,
			kind:         upd.Kind,
			input:        input,
			isSchedule:   isACPScheduleCall(name, upd.Title, input),
			isManageKill: isACPManageTaskKill(name, upd.Title, input),
			runCmd:       extractACPRunCmdMeta(upd.Kind, upd.Name, upd.Title, upd.RawInput, upd.Args),
			manageTask:   extractACPManageTaskMeta(upd.Name, upd.Title, upd.RawInput, upd.Args),
		}
		b.tools[upd.ToolCallID] = st
	} else if hasInput {
		kind := upd.Kind
		if kind == "" {
			kind = st.kind
		}
		title := upd.Title
		if title == "" {
			title = st.title
		}
		name, input := mapACPToolCallWithMeta(kind, upd.Name, title, upd.RawInput, upd.Args, locPath)
		st.name = name
		st.input = input
		st.isSchedule = isACPScheduleCall(name, title, input)
		st.isManageKill = isACPManageTaskKill(name, title, input)
		nameHint := upd.Name
		if nameHint == "" {
			nameHint = st.name
		}
		if rc := extractACPRunCmdMeta(kind, nameHint, title, upd.RawInput, upd.Args); rc.isRunCmd {
			st.runCmd = rc
		}
		if mt := extractACPManageTaskMeta(nameHint, title, upd.RawInput, upd.Args); mt.isManage {
			st.manageTask = mt
		}
	}
	if !st.emittedStart {
		st.emittedStart = true
		emitStart = true
		startName = st.name
		startInput = st.input
	}
	if len(parts) > 0 {
		st.parts = append(st.parts, parts...)
	}
	if len(upd.RawOutput) > 0 && string(upd.RawOutput) != "null" {
		st.rawOutput = append(json.RawMessage(nil), upd.RawOutput...)
	}
	if upd.Status == "completed" || upd.Status == "failed" {
		isErr = upd.Status == "failed"
		if !st.emittedResult {
			st.emittedResult = true
			emitResult = true
			resultText = finalizeToolResult(st)
			resultRaw = append(json.RawMessage(nil), st.rawOutput...)
			resultName = st.name
			resultInput = st.input
			resultPermMeta = st.permMeta
			if st.isManageKill && !isErr {
				b.lastManageKillAt = b.timeNow()
			}
		} else if st.bgSchedule {
			// Background schedule completed (fired or cancelled by manage_task kill).
			st.bgSchedule = false
			b.bgIdle = false
			completeSched = true
			completeSchedCancelled = isErr || (!b.lastManageKillAt.IsZero() && b.timeNow().Sub(b.lastManageKillAt) <= 2*time.Second)
		}
	}
	if emitStart || emitResult {
		now := b.timeNow()
		taskEvents = append(taskEvents, b.collectRunCmdEventsLocked(st, upd.ToolCallID, emitResult, isErr, resultText, now)...)
		if emitResult {
			taskEvents = append(taskEvents, b.collectManageTaskEventsLocked(st, isErr, resultText, now)...)
		}
	}
	b.mu.Unlock()

	if emitStart {
		b.flushText()
		b.emitToolUse(sid, model, upd.ToolCallID, startName, startInput)
		b.observeSubAgentToolStart(startName, startInput)
	}
	if emitResult {
		b.emitToolResult(sid, upd.ToolCallID, resultText, isErr, resultPermMeta)
		b.observeSubAgentToolResult(sid, upd.ToolCallID, resultName, resultInput, resultText, resultRaw, isErr)
	}
	if len(taskEvents) > 0 {
		b.emitTaskEvents(taskEvents)
	}
	if completeSched && b.s != nil {
		b.s.completeACPSchedule(upd.ToolCallID, completeSchedCancelled)
	}
}

func (b *ACPBackend) handleUsageUpdate(raw json.RawMessage) {
	var u struct {
		Used             int64 `json:"used"`
		Size             int64 `json:"size"`
		InputTokens      int64 `json:"inputTokens"`
		OutputTokens     int64 `json:"outputTokens"`
		CacheReadTokens  int64 `json:"cacheReadTokens"`
		CachedReadTokens int64 `json:"cachedReadTokens"`
		CacheWriteTokens int64 `json:"cacheWriteTokens"`
		Cost             *struct {
			Amount   float64 `json:"amount"`
			Currency string  `json:"currency"`
		} `json:"cost"`
	}
	if json.Unmarshal(raw, &u) != nil {
		return
	}
	b.mu.Lock()
	if u.Used > 0 {
		b.turnUsage.contextUsed = u.Used
	}
	if u.Size > 0 {
		b.turnUsage.contextWindow = u.Size
	}
	if u.InputTokens > 0 {
		b.turnUsage.inputTokens = u.InputTokens
	}
	if u.OutputTokens > 0 {
		b.turnUsage.outputTokens = u.OutputTokens
	}
	if u.CacheReadTokens > 0 {
		b.turnUsage.cacheReadTokens = u.CacheReadTokens
	} else if u.CachedReadTokens > 0 {
		b.turnUsage.cacheReadTokens = u.CachedReadTokens
	}
	if u.CacheWriteTokens > 0 {
		b.turnUsage.cacheWriteTokens = u.CacheWriteTokens
	}
	if u.Cost != nil && (u.Cost.Currency == "" || strings.EqualFold(u.Cost.Currency, "USD")) {
		b.turnUsage.hasCost = true
		b.turnUsage.costUSD = u.Cost.Amount
	}
	b.mu.Unlock()

	// If agy has registered a background schedule and just finished its
	// assistant step (signalled by usage_update), close the schedule tool row
	// if still open and arm a short debounce to release the foreground spinner.
	b.promoteOpenSchedulesToBackground()
	b.mu.Lock()
	if b.promptActive && !b.closing && !b.bgIdle && b.hasActiveBgScheduleLocked() && !b.hasOpenNonScheduleToolLocked() {
		b.armBgIdleTimerLocked()
	}
	b.mu.Unlock()
}

// promoteOpenSchedulesToBackground closes any in-progress `schedule` tool calls
// once agy moves on to assistant text, another tool, or usage_update. In real
// `agy acp`, `schedule` stays `in_progress` until the timer fires or is killed,
// so emitting a synthetic tool_result closes the chat tool row and registers
// the job in Wren's Schedules dock immediately.
func (b *ACPBackend) promoteOpenSchedulesToBackground() {
	type promoted struct {
		sid, id, text string
	}
	var list []promoted
	b.mu.Lock()
	sid := b.sessionID
	for _, st := range b.tools {
		if st.isSchedule && st.emittedStart && !st.emittedResult {
			st.emittedResult = true
			st.bgSchedule = true
			list = append(list, promoted{
				sid:  sid,
				id:   st.id,
				text: formatACPScheduleRegistered(st.input),
			})
		}
	}
	b.mu.Unlock()
	for _, p := range list {
		b.emitToolResult(p.sid, p.id, p.text, false, nil)
	}
}

func (b *ACPBackend) hasActiveBgScheduleLocked() bool {
	for _, st := range b.tools {
		if st.bgSchedule {
			return true
		}
	}
	return false
}

func (b *ACPBackend) hasOpenNonScheduleToolLocked() bool {
	for _, st := range b.tools {
		if st.emittedStart && !st.emittedResult && !st.isSchedule {
			return true
		}
	}
	return false
}

func (b *ACPBackend) armBgIdleTimerLocked() {
	if b.bgIdleTimer != nil {
		b.bgIdleTimer.Stop()
	}
	b.bgIdleTimer = time.AfterFunc(acpBgIdleDelay, b.enterBgScheduleIdle)
}

func (b *ACPBackend) cancelBgIdleTimerLocked() {
	if b.bgIdleTimer != nil {
		b.bgIdleTimer.Stop()
		b.bgIdleTimer = nil
	}
}

func (b *ACPBackend) enterBgScheduleIdle() {
	b.mu.Lock()
	if b.closing || !b.promptActive || b.bgIdle || !b.hasActiveBgScheduleLocked() || b.hasOpenNonScheduleToolLocked() {
		b.mu.Unlock()
		return
	}
	b.bgIdle = true
	b.bgIdleTimer = nil
	sid := b.sessionID
	model := b.curModel
	u := b.turnUsage
	b.mu.Unlock()

	b.flushText()
	ev := map[string]any{
		"type":       "result",
		"subtype":    "success",
		"is_error":   false,
		"session_id": sid,
	}
	if usage := usageSnapshotMap(u); usage != nil {
		ev["usage"] = usage
	}
	if u.contextWindow > 0 {
		ev["modelUsage"] = map[string]any{
			model: map[string]any{"contextWindow": u.contextWindow},
		}
	}
	b.emitJSON(ev)
}

// ---- ConfigOptions & capability mapping ------------------------------------

func (b *ACPBackend) applyConfigOptions(opts []acpConfigOption, publish bool) {
	var modelOpt, effortOpt, modeOpt *acpConfigOption
	for i := range opts {
		o := &opts[i]
		switch {
		case o.ID == "model" || o.Category == "model":
			modelOpt = o
		case o.ID == "thought_level" || o.Category == "thought_level":
			effortOpt = o
		case o.ID == "mode" || o.Category == "mode":
			modeOpt = o
		}
	}

	b.mu.Lock()
	if modelOpt != nil && modelOpt.CurrentValue != "" {
		b.curModel = modelOpt.CurrentValue
	}
	if modeOpt != nil {
		if modeOpt.CurrentValue != "" && !b.launchedBypass && b.curMode != "bypassPermissions" {
			b.curMode = modeOpt.CurrentValue
		}
		var parsedModes []string
		for _, sel := range parseACPSelectOptions(modeOpt.Options) {
			if sel.Value != "" && !slices.Contains(parsedModes, sel.Value) {
				parsedModes = append(parsedModes, sel.Value)
			}
		}
		if len(parsedModes) > 0 {
			b.modes = parsedModes
		}
	}
	var currentEfforts []string
	hasEffortOpt := effortOpt != nil
	if effortOpt != nil {
		if effortOpt.CurrentValue != "" {
			b.curEffort = effortOpt.CurrentValue
			if b.defaultEffort == "" {
				b.defaultEffort = effortOpt.CurrentValue
			}
		}
		for _, sel := range parseACPSelectOptions(effortOpt.Options) {
			if effortOK[sel.Value] && !slices.Contains(currentEfforts, sel.Value) {
				currentEfforts = append(currentEfforts, sel.Value)
			}
		}
		if b.curModel != "" {
			b.modelEfforts[b.curModel] = append([]string{}, currentEfforts...)
		}
	} else if modelOpt != nil && b.curModel != "" {
		// If configOptions lists model without thought_level, this model takes no effort.
		b.curEffort = ""
		b.modelEfforts[b.curModel] = []string{}
	}

	if modelOpt != nil {
		sels := parseACPSelectOptions(modelOpt.Options)
		if len(sels) > 0 {
			models := make([]claudeModel, 0, len(sels))
			seen := map[string]bool{}
			for _, sel := range sels {
				if sel.Value == "" || seen[sel.Value] || len(models) >= maxModels {
					continue
				}
				seen[sel.Value] = true
				levels, known := b.modelEfforts[sel.Value]
				if !known {
					if hasEffortOpt {
						levels = append([]string{}, currentEfforts...)
					} else {
						levels = []string{}
					}
				}
				if levels == nil {
					levels = []string{}
				}
				name := plainName(sel.Name)
				if name == "" {
					name = plainName(sel.Value)
				}
				models = append(models, claudeModel{
					Value:        sel.Value,
					DisplayName:  name,
					EffortLevels: levels,
				})
			}
			b.models = models
		}
	} else if hasEffortOpt && len(b.models) > 0 && b.curModel != "" {
		for i := range b.models {
			if b.models[i].Value == b.curModel {
				b.models[i].EffortLevels = append([]string{}, currentEfforts...)
			}
		}
	}
	b.mu.Unlock()

	if publish {
		b.publishConfigInfo("", false)
		if modeOpt != nil || modelOpt != nil {
			b.emitStatusLine()
		}
	}
}

func (b *ACPBackend) applyLegacySessionMeta(
	modes *struct {
		CurrentModeID string `json:"currentModeId"`
	},
	models *struct {
		CurrentModelID  string `json:"currentModelId"`
		AvailableModels []struct {
			ModelID string `json:"modelId"`
			Name    string `json:"name"`
		} `json:"availableModels"`
	},
) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if modes != nil && modes.CurrentModeID != "" && !b.launchedBypass && b.curMode != "bypassPermissions" {
		b.curMode = modes.CurrentModeID
	}
	if models != nil {
		if models.CurrentModelID != "" {
			b.curModel = models.CurrentModelID
		}
		if len(models.AvailableModels) > 0 {
			out := make([]claudeModel, 0, len(models.AvailableModels))
			for _, m := range models.AvailableModels {
				if m.ModelID == "" || len(out) >= maxModels {
					continue
				}
				name := plainName(m.Name)
				if name == "" {
					name = plainName(m.ModelID)
				}
				out = append(out, claudeModel{
					Value:        m.ModelID,
					DisplayName:  name,
					EffortLevels: []string{},
				})
			}
			b.models = out
		}
	}
}

func (b *ACPBackend) publishConfigInfo(rid string, includeApplied bool) {
	if b.s == nil {
		return
	}
	b.mu.Lock()
	models := make([]claudeModel, len(b.models))
	for i, m := range b.models {
		cp := m
		cp.EffortLevels = append([]string{}, m.EffortLevels...)
		models[i] = cp
	}
	var applied *claudeApplied
	if includeApplied || b.curModel != "" || b.curEffort != "" {
		a := claudeApplied{
			Model:              b.curModel,
			Effort:             b.curEffort,
			Ultracode:          false,
			UltracodeAvailable: false,
		}
		applied = &a
	}
	b.mu.Unlock()
	b.s.setBackendInfo(models, applied, rid)
}

func (b *ACPBackend) publishModelsOnly() {
	if b.s == nil {
		return
	}
	b.mu.Lock()
	models := make([]claudeModel, len(b.models))
	for i, m := range b.models {
		cp := m
		cp.EffortLevels = append([]string{}, m.EffortLevels...)
		models[i] = cp
	}
	b.mu.Unlock()
	if len(models) > 0 {
		b.s.setBackendInfo(models, nil, "")
	}
}

func (b *ACPBackend) snapshotSlashCommands() []acpSlashCommand {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.slashCommands) == 0 {
		return nil
	}
	return append([]acpSlashCommand(nil), b.slashCommands...)
}

// ---- Stream-json emission helpers ------------------------------------------

func usageSnapshotMap(u acpTurnUsage) map[string]any {
	inTok := u.inputTokens
	if inTok == 0 && u.contextUsed > 0 {
		inTok = u.contextUsed
	}
	if inTok == 0 && u.outputTokens == 0 && u.cacheReadTokens == 0 && u.cacheWriteTokens == 0 {
		return nil
	}
	return map[string]any{
		"input_tokens":                inTok,
		"output_tokens":               u.outputTokens,
		"cache_read_input_tokens":     u.cacheReadTokens,
		"cache_creation_input_tokens": u.cacheWriteTokens,
	}
}

func (b *ACPBackend) flushText() {
	b.mu.Lock()
	if b.textBuf.Len() == 0 {
		b.mu.Unlock()
		return
	}
	text := b.textBuf.String()
	b.textBuf.Reset()
	sid := b.sessionID
	model := b.curModel
	usage := usageSnapshotMap(b.turnUsage)
	b.mu.Unlock()

	if strings.TrimSpace(text) == "" {
		return
	}
	msg := map[string]any{
		"id":    b.nextID("msg", &b.msgSeq),
		"role":  "assistant",
		"model": model,
		"content": []map[string]any{
			{"type": "text", "text": text},
		},
	}
	if usage != nil {
		msg["usage"] = usage
	}
	b.emitJSON(map[string]any{
		"type":       "assistant",
		"session_id": sid,
		"message":    msg,
	})
}

func (b *ACPBackend) emitToolUse(sid, model, id, name string, input map[string]any) {
	if input == nil {
		input = map[string]any{}
	}
	b.mu.Lock()
	usage := usageSnapshotMap(b.turnUsage)
	b.mu.Unlock()
	msg := map[string]any{
		"id":    b.nextID("tool", &b.msgSeq),
		"role":  "assistant",
		"model": model,
		"content": []map[string]any{
			{
				"type":  "tool_use",
				"id":    id,
				"name":  name,
				"input": input,
			},
		},
	}
	if usage != nil {
		msg["usage"] = usage
	}
	b.emitJSON(map[string]any{
		"type":       "assistant",
		"session_id": sid,
		"message":    msg,
	})
}

func (b *ACPBackend) recordPermMeta(toolUseID string, accepted bool, source string) {
	if toolUseID == "" {
		return
	}
	meta := toolResultMetaEntry(toolUseID, accepted, source, "", "")
	b.mu.Lock()
	if b.tools == nil {
		b.tools = make(map[string]*acpToolState)
	}
	st := b.tools[toolUseID]
	if st == nil {
		st = &acpToolState{id: toolUseID}
		b.tools[toolUseID] = st
	}
	st.permMeta = meta
	b.mu.Unlock()
}

func (b *ACPBackend) emitToolResult(sid, toolUseID, content string, isErr bool, meta []map[string]any) {
	ev := map[string]any{
		"type":       "user",
		"session_id": sid,
		"message": map[string]any{
			"role": "user",
			"content": []map[string]any{
				{
					"type":        "tool_result",
					"tool_use_id": toolUseID,
					"content":     content,
					"is_error":    isErr,
				},
			},
		},
	}
	if len(meta) > 0 {
		ev["tool_result_meta"] = meta
	}
	b.emitJSON(ev)
}

func (b *ACPBackend) emitStatusLine() {
	b.mu.Lock()
	sid, model, mode := b.sessionID, b.curModel, b.curMode
	b.mu.Unlock()
	if sid == "" && model == "" && mode == "" {
		return
	}
	ev := map[string]any{
		"type":       "system",
		"subtype":    "status",
		"session_id": sid,
	}
	if model != "" {
		ev["model"] = model
	}
	if mode != "" {
		ev["permissionMode"] = fromACPMode(mode)
	}
	b.emitJSON(ev)
}

func (b *ACPBackend) emitControlResponse(rid, subtype, errMsg string, resp map[string]any) {
	inner := map[string]any{
		"subtype":    subtype,
		"request_id": rid,
	}
	if errMsg != "" {
		inner["error"] = errMsg
	}
	if resp != nil {
		inner["response"] = resp
	}
	b.emitJSON(map[string]any{
		"type":     "control_response",
		"response": inner,
	})
}

func (b *ACPBackend) emitJSON(v any) {
	if b.onEvent == nil {
		return
	}
	line := marshalPlain(v)
	b.onEvent(BackendEvent{Kind: BackendEventLine, Line: line})
}

// ---- Translation helpers ---------------------------------------------------

func toACPMode(mode string) string {
	if mode == "acceptEdits" {
		return "accept-edits"
	}
	return mode
}

func fromACPMode(mode string) string {
	if mode == "accept-edits" {
		return "acceptEdits"
	}
	return mode
}

// parseACPSelectOptions parses either a flat list of SessionConfigSelectOption
// or a grouped list of SessionConfigSelectGroup.
func parseACPSelectOptions(raw json.RawMessage) []acpSelectOption {
	if len(raw) == 0 || string(raw) == "null" {
		return nil
	}
	var items []json.RawMessage
	if json.Unmarshal(raw, &items) != nil {
		return nil
	}
	var out []acpSelectOption
	for _, it := range items {
		var grp acpSelectGroup
		if json.Unmarshal(it, &grp) == nil && len(grp.Options) > 0 {
			out = append(out, grp.Options...)
			continue
		}
		var opt acpSelectOption
		if json.Unmarshal(it, &opt) == nil && opt.Value != "" {
			out = append(out, opt)
		}
	}
	return out
}

// parseUserPromptBlocks extracts ACP prompt content blocks (text and base64
// images) from a Claude stream-json user message line.
func parseUserPromptBlocks(line []byte) []map[string]any {
	var msg struct {
		Message struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &msg) != nil || len(msg.Message.Content) == 0 {
		return nil
	}
	var str string
	if json.Unmarshal(msg.Message.Content, &str) == nil {
		return []map[string]any{{"type": "text", "text": str}}
	}
	var rawBlocks []struct {
		Type   string `json:"type"`
		Text   string `json:"text"`
		Source *struct {
			Type      string `json:"type"`
			MediaType string `json:"media_type"`
			Data      string `json:"data"`
		} `json:"source"`
	}
	if json.Unmarshal(msg.Message.Content, &rawBlocks) != nil {
		return nil
	}
	var out []map[string]any
	for _, blk := range rawBlocks {
		switch blk.Type {
		case "text":
			if blk.Text != "" {
				out = append(out, map[string]any{"type": "text", "text": blk.Text})
			}
		case "image":
			if blk.Source != nil && blk.Source.Data != "" {
				mime := blk.Source.MediaType
				if mime == "" {
					mime = "image/png"
				}
				out = append(out, map[string]any{
					"type":     "image",
					"data":     blk.Source.Data,
					"mimeType": mime,
				})
			}
		}
	}
	return out
}

type acpToolLocation struct {
	Path string `json:"path"`
	Line int    `json:"line,omitempty"`
}

type acpToolCallPayload struct {
	ToolCallID string            `json:"toolCallId"`
	Name       string            `json:"name"`
	Title      string            `json:"title"`
	Kind       string            `json:"kind"`
	Status     string            `json:"status"`
	RawInput   json.RawMessage   `json:"rawInput"`
	Args       json.RawMessage   `json:"args"`
	RawOutput  json.RawMessage   `json:"rawOutput"`
	Locations  []acpToolLocation `json:"locations"`
	Content    []json.RawMessage `json:"content"`
}

func firstLocationPath(locs []acpToolLocation) string {
	for _, l := range locs {
		if l.Path != "" {
			return l.Path
		}
	}
	return ""
}

func hasNonEmptyJSONObject(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	return len(trimmed) > 0 && !bytes.Equal(trimmed, []byte("null")) && !bytes.Equal(trimmed, []byte("{}"))
}

func mapACPToolCall(kind, title string, rawInput json.RawMessage, locPath string) (string, map[string]any) {
	return mapACPToolCallWithMeta(kind, "", title, rawInput, nil, locPath)
}

func mapACPToolCallWithMeta(kind, nameHint, title string, rawInput, args json.RawMessage, locPath string) (string, map[string]any) {
	name := acpKindToToolNameWithHint(kind, nameHint, title)
	raw := rawInput
	if !hasNonEmptyJSONObject(raw) && hasNonEmptyJSONObject(args) {
		raw = args
	}
	input := map[string]any{}
	if len(raw) > 0 && string(raw) != "null" {
		var obj map[string]any
		if json.Unmarshal(raw, &obj) == nil && obj != nil {
			input = obj
		} else {
			var anyVal any
			if json.Unmarshal(raw, &anyVal) == nil && anyVal != nil {
				input["input"] = anyVal
			}
		}
	}
	if locPath != "" && input["file_path"] == nil && input["path"] == nil {
		input["file_path"] = locPath
	}

	// Keep normalized built-in Wren MCP tool names intact.
	if isBuiltinWrenMCPTool(name) {
		return name, input
	}

	// Normalize Antigravity run_command (mapped to Bash) inputs so Wren renders
	// clean Bash rows and permission cards without duplicated/noisy ACP fields.
	if name == "Bash" || input["CommandLine"] != nil {
		name = "Bash"
		if existing, _ := input["command"].(string); existing == "" {
			for _, k := range []string{"CommandLine", "cmd", "Command", "command_line"} {
				if cmd, ok := input[k].(string); ok && cmd != "" {
					input["command"] = cmd
					break
				}
			}
		}
		if summary, ok := input["toolSummary"].(string); ok && summary != "" {
			if existing, _ := input["description"].(string); existing == "" {
				input["description"] = summary
			}
		}
		bypass, _ := input["BypassSandbox"].(bool)
		delete(input, "CommandLine")
		delete(input, "toolSummary")
		delete(input, "title")
		delete(input, "WaitMsBeforeAsync")
		delete(input, "IsDaemon")
		delete(input, "NotificationTimeoutSeconds")
		delete(input, "BypassSandbox")
		if bypass {
			input["bypass_sandbox"] = true
		}
		return name, input
	}

	if name == "Read" || name == "Write" || name == "Edit" || name == "MultiEdit" {
		if input["file_path"] == nil && input["notebook_path"] == nil && input["path"] == nil {
			for _, k := range []string{"Path", "TargetFile", "AbsolutePath", "filePath"} {
				if p, ok := input[k].(string); ok && strings.TrimSpace(p) != "" {
					input["file_path"] = p
					break
				}
			}
		}
	}
	if name == "Write" || name == "Edit" || name == "MultiEdit" {
		normalizeACPEditInput(input)
	}

	// Normalize schedule tool calls so the collapsed row shows a readable
	// summary and expanding reveals Prompt / DurationSeconds / CronExpression.
	if isACPScheduleTool(name, title, input) {
		delete(input, "title")
		if existing, _ := input["description"].(string); existing == "" {
			if desc := formatACPScheduleSummary(input); desc != "" {
				input["description"] = desc
			}
		}
		return name, input
	}

	// Normalize official `agy` sub-agent / workflow tool inputs while keeping
	// original fields (TypeName, Role, Prompt, Model, Workspace, Recipient, ...).
	if canonical := isACPSubAgentToolName(name); canonical != "" {
		name = canonical
		normalizeACPSubAgentInput(canonical, input)
		return name, input
	}

	if title != "" && title != name && input["title"] == nil && input["command"] == nil && input["file_path"] == nil {
		input["title"] = title
	}
	return name, input
}

func normalizeACPEditInput(input map[string]any) {
	if _, ok := input["content"].(string); !ok {
		if s, ok := input["Content"].(string); ok {
			input["content"] = s
			delete(input, "Content")
		}
	}

	normalizePair := func(m map[string]any) {
		_, hasOld := m["old_string"].(string)
		if !hasOld {
			for _, k := range []string{"Target", "TargetContent"} {
				if s, ok := m[k].(string); ok {
					m["old_string"] = s
					hasOld = true
					break
				}
			}
		}
		_, hasNew := m["new_string"].(string)
		if !hasNew {
			for _, k := range []string{"Replacement", "ReplacementContent"} {
				if s, ok := m[k].(string); ok {
					m["new_string"] = s
					hasNew = true
					break
				}
			}
		}
		if hasOld || hasNew {
			if !hasOld {
				m["old_string"] = ""
			}
			if !hasNew {
				m["new_string"] = ""
			}
			delete(m, "Target")
			delete(m, "TargetContent")
			delete(m, "Replacement")
			delete(m, "ReplacementContent")
		}
	}

	normalizePair(input)

	if rawEdits, ok := input["edits"].([]any); ok && len(rawEdits) > 0 {
		input["edits"] = normalizeACPEditList(rawEdits, normalizePair)
	} else {
		for _, k := range []string{"Edits", "ReplacementChunks"} {
			if rawEdits, ok := input[k].([]any); ok && len(rawEdits) > 0 {
				input["edits"] = normalizeACPEditList(rawEdits, normalizePair)
				delete(input, k)
				break
			}
		}
	}
}

func normalizeACPEditList(list []any, normalizePair func(map[string]any)) []any {
	out := make([]any, len(list))
	for i, item := range list {
		if m, ok := item.(map[string]any); ok {
			cp := make(map[string]any, len(m))
			for k, v := range m {
				cp[k] = v
			}
			normalizePair(cp)
			out[i] = cp
		} else {
			out[i] = item
		}
	}
	return out
}

func isACPScheduleTool(name, title string, input map[string]any) bool {
	if strings.Contains(strings.ToLower(name), "schedule") ||
		strings.Contains(strings.ToLower(title), "schedule") {
		return true
	}
	_, hasDur := input["DurationSeconds"]
	_, hasCron := input["CronExpression"]
	_, hasPrompt := input["Prompt"]
	return hasPrompt && (hasDur || hasCron)
}

func isACPScheduleCall(name, title string, input map[string]any) bool {
	if !isACPScheduleTool(name, title, input) {
		return false
	}
	if cron, ok := input["CronExpression"].(string); ok && strings.TrimSpace(cron) != "" {
		return true
	}
	if dur, ok := input["DurationSeconds"].(float64); ok && dur > 0 {
		return true
	}
	return false
}

func isACPDaemonSchedule(input map[string]any) bool {
	v, _ := input["IsDaemon"].(bool)
	return v
}

func isACPManageTaskKill(name, title string, input map[string]any) bool {
	if !strings.Contains(strings.ToLower(name), "manage_task") &&
		!strings.Contains(strings.ToLower(title), "manage_task") {
		return false
	}
	act, _ := input["Action"].(string)
	return strings.EqualFold(strings.TrimSpace(act), "kill")
}

func formatACPScheduleRegistered(input map[string]any) string {
	if cron, ok := input["CronExpression"].(string); ok && strings.TrimSpace(cron) != "" {
		return "Scheduled in background (" + strings.TrimSpace(cron) + ")"
	}
	if dur, ok := input["DurationSeconds"].(float64); ok && dur > 0 {
		return fmt.Sprintf("Scheduled in background (%ds)", int64(dur))
	}
	return "Scheduled in background"
}

func formatACPScheduleSummary(input map[string]any) string {
	var parts []string
	if cron, ok := input["CronExpression"].(string); ok && strings.TrimSpace(cron) != "" {
		parts = append(parts, strings.TrimSpace(cron))
	} else if dur, ok := input["DurationSeconds"].(float64); ok && dur > 0 {
		parts = append(parts, fmt.Sprintf("%ds", int64(dur)))
	}
	if cond, ok := input["TimerCondition"].(string); ok && strings.TrimSpace(cond) != "" && cond != "never" {
		parts = append(parts, "until "+strings.TrimSpace(cond))
	}
	prompt, _ := input["Prompt"].(string)
	prompt = strings.TrimSpace(prompt)
	prefix := strings.Join(parts, " · ")
	switch {
	case prefix != "" && prompt != "":
		return prefix + ": " + prompt
	case prompt != "":
		return prompt
	default:
		return prefix
	}
}

func acpKindToToolName(kind, title string) string {
	return acpKindToToolNameWithHint(kind, "", title)
}

func acpKindToToolNameWithHint(kind, nameHint, title string) string {
	if norm := normalizeACPMCPToolName(nameHint); norm != "" {
		return norm
	}
	if strings.TrimSpace(nameHint) == "" {
		if norm := normalizeACPMCPTitle(title); norm != "" {
			return norm
		}
	}
	switch strings.ToLower(kind) {
	case "read":
		return "Read"
	case "edit", "delete":
		return "Edit"
	case "execute":
		return "Bash"
	case "search":
		return "Grep"
	case "fetch":
		return "WebFetch"
	case "think":
		return "Think"
	case "move":
		return "Move"
	}
	if n := strings.TrimSpace(plainName(nameHint)); n != "" {
		switch strings.ToLower(n) {
		case "run_command", "bash":
			return "Bash"
		case "read_file", "view_file", "view_file_outline", "view_code_item":
			return "Read"
		case "edit_file", "write_file", "write_to_file", "replace_file_content", "multi_replace_file_content":
			return "Edit"
		case "grep_search":
			return "Grep"
		case "find_by_name", "list_dir":
			return "Glob"
		case "read_url_content":
			return "WebFetch"
		case "search_web":
			return "WebSearch"
		}
		if toolNameRe.MatchString(n) {
			return n
		}
		if len(n) > 48 {
			n = n[:48]
		}
		return n
	}
	if t := strings.TrimSpace(plainName(title)); t != "" {
		if len(t) > 48 {
			t = t[:48]
		}
		return t
	}
	if kind != "" {
		return plainName(kind)
	}
	return "Tool"
}

func formatACPToolContent(items []json.RawMessage) []string {
	var parts []string
	for _, raw := range items {
		var item struct {
			Type    string `json:"type"`
			Text    string `json:"text"`
			Path    string `json:"path"`
			OldText string `json:"oldText"`
			NewText string `json:"newText"`
			Content *struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
			TerminalID string `json:"terminalId"`
		}
		if json.Unmarshal(raw, &item) != nil {
			continue
		}
		switch item.Type {
		case "content":
			if item.Content != nil && item.Content.Text != "" {
				parts = append(parts, item.Content.Text)
			}
		case "text":
			if item.Text != "" {
				parts = append(parts, item.Text)
			}
		case "diff":
			parts = append(parts, formatACPDiff(item.Path, item.OldText, item.NewText))
		case "terminal":
			if item.TerminalID != "" {
				parts = append(parts, "[terminal "+item.TerminalID+"]")
			}
		}
	}
	return parts
}

func formatACPDiff(path, oldText, newText string) string {
	var sb strings.Builder
	p := path
	if p == "" {
		p = "file"
	}
	sb.WriteString("--- a/")
	sb.WriteString(p)
	sb.WriteString("\n+++ b/")
	sb.WriteString(p)
	sb.WriteByte('\n')

	oldLines := splitDiffLines(oldText)
	newLines := splitDiffLines(newText)

	// Trim matching prefix and suffix so small edits stay concise.
	prefix := 0
	for prefix < len(oldLines) && prefix < len(newLines) && oldLines[prefix] == newLines[prefix] {
		prefix++
	}
	oldEnd, newEnd := len(oldLines), len(newLines)
	for oldEnd > prefix && newEnd > prefix && oldLines[oldEnd-1] == newLines[newEnd-1] {
		oldEnd--
		newEnd--
	}

	const ctxLines = 2
	start := max(0, prefix-ctxLines)
	endOld := min(len(oldLines), oldEnd+ctxLines)
	endNew := min(len(newLines), newEnd+ctxLines)

	for i := start; i < prefix; i++ {
		sb.WriteByte(' ')
		sb.WriteString(oldLines[i])
		sb.WriteByte('\n')
	}
	for i := prefix; i < oldEnd; i++ {
		sb.WriteByte('-')
		sb.WriteString(oldLines[i])
		sb.WriteByte('\n')
	}
	for i := prefix; i < newEnd; i++ {
		sb.WriteByte('+')
		sb.WriteString(newLines[i])
		sb.WriteByte('\n')
	}
	for i := oldEnd; i < endOld && i-oldEnd < endNew-newEnd; i++ {
		sb.WriteByte(' ')
		sb.WriteString(oldLines[i])
		sb.WriteByte('\n')
	}
	return strings.TrimRight(sb.String(), "\n")
}

func splitDiffLines(s string) []string {
	if s == "" {
		return nil
	}
	s = strings.TrimSuffix(s, "\n")
	return strings.Split(s, "\n")
}

func finalizeToolResult(st *acpToolState) string {
	if len(st.parts) > 0 {
		return strings.Join(st.parts, "\n")
	}
	if len(st.rawOutput) > 0 && string(st.rawOutput) != "null" {
		var s string
		if json.Unmarshal(st.rawOutput, &s) == nil {
			return s
		}
		return string(st.rawOutput)
	}
	return ""
}

// ---- Error classification --------------------------------------------------

func (b *ACPBackend) timeNow() time.Time {
	if b.s != nil {
		return b.s.timeNow()
	}
	return time.Now()
}

func (b *ACPBackend) emitQuotaLimitResult(sid string, resetsAt int64, errText string) {
	info := map[string]any{
		"status":   "rejected",
		"resetsAt": resetsAt,
	}
	b.emitJSON(map[string]any{
		"type":            "rate_limit_event",
		"rate_limit_info": info,
		"session_id":      sid,
	})
	b.emitJSON(map[string]any{
		"type":             "result",
		"subtype":          "error",
		"is_error":         true,
		"api_error":        "usage_limit_reached",
		"api_error_status": 429,
		"session_id":       sid,
		"result":           errText,
	})
}

var (
	acpHTTP429Re  = regexp.MustCompile(`\b429\b`)
	acpResetsInRe = regexp.MustCompile(`(?i)\bresets\s+in\s+(\d+(?:\.\d+)?(?:ms|h|m|s)(?:\s*\d+(?:\.\d+)?(?:ms|h|m|s))*)\b`)
)

func isACPQuotaText(s string) bool {
	if s == "" {
		return false
	}
	low := strings.ToLower(s)
	for _, needle := range []string{
		"resource_exhausted",
		"individual quota reached",
		"quota reached",
		"quota exceeded",
		"usage limit",
		"usage_limit_reached",
		"rate limit",
		"rate_limit",
		"ratelimit",
		"too many requests",
	} {
		if strings.Contains(low, needle) {
			return true
		}
	}
	return acpHTTP429Re.MatchString(low)
}

func isACPQuotaError(err error) bool {
	if err == nil || isACPAuthError(err) || isACPCancelledError(err) {
		return false
	}
	var ae *acpError
	if errors.As(err, &ae) {
		if ae.Code == 429 {
			return true
		}
		if isACPQuotaText(ae.Message) || isACPQuotaText(string(ae.Data)) {
			return true
		}
	}
	return isACPQuotaText(err.Error())
}

func isACPQuotaStopReason(stopReason string) bool {
	switch strings.ToLower(strings.TrimSpace(stopReason)) {
	case "rate_limit", "rate_limited", "quota_exceeded", "quota_reached", "resource_exhausted", "usage_limit_reached":
		return true
	default:
		return false
	}
}

func isACPErrorStopReason(stopReason string) bool {
	switch strings.ToLower(strings.TrimSpace(stopReason)) {
	case "error", "refusal":
		return true
	default:
		return false
	}
}

func acpResetsAtFromDuration(now time.Time, dur time.Duration) int64 {
	if dur <= 0 {
		return 0
	}
	target := now.Add(dur)
	sec := target.Unix()
	if target.Nanosecond() > 0 {
		sec++
	}
	return sec
}

// parseACPResetTime extracts a unix-seconds reset timestamp from an ACP error's
// structured JSON-RPC data or relative "Resets in <dur>" text. Returns 0 when
// no reset time can be parsed.
func parseACPResetTime(now time.Time, err error, turnErr *acpError, texts ...string) int64 {
	if err != nil {
		var ae *acpError
		if errors.As(err, &ae) && len(ae.Data) > 0 {
			if ts := parseACPResetFromData(ae.Data, now); ts > 0 {
				return ts
			}
		}
	}
	if turnErr != nil && len(turnErr.Data) > 0 {
		if ts := parseACPResetFromData(turnErr.Data, now); ts > 0 {
			return ts
		}
	}
	if err != nil {
		if ts := parseACPResetFromText(err.Error(), now); ts > 0 {
			return ts
		}
	}
	if turnErr != nil {
		if ts := parseACPResetFromText(turnErr.Error(), now); ts > 0 {
			return ts
		}
	}
	for _, txt := range texts {
		if ts := parseACPResetFromText(txt, now); ts > 0 {
			return ts
		}
	}
	return 0
}

func parseACPResetFromText(s string, now time.Time) int64 {
	if s == "" {
		return 0
	}
	m := acpResetsInRe.FindStringSubmatch(s)
	if len(m) < 2 {
		return 0
	}
	raw := strings.ToLower(strings.ReplaceAll(m[1], " ", ""))
	dur, err := time.ParseDuration(raw)
	if err != nil || dur <= 0 {
		return 0
	}
	return acpResetsAtFromDuration(now, dur)
}

func parseACPResetFromData(raw json.RawMessage, now time.Time) int64 {
	if len(raw) == 0 || string(bytes.TrimSpace(raw)) == "null" {
		return 0
	}
	var v any
	if json.Unmarshal(raw, &v) != nil {
		return 0
	}
	return extractACPResetFromValue(v, now, 0)
}

func extractACPResetFromValue(v any, now time.Time, depth int) int64 {
	if depth > 4 || v == nil {
		return 0
	}
	switch x := v.(type) {
	case string:
		return parseACPResetFromText(x, now)
	case map[string]any:
		for k, val := range x {
			switch strings.ToLower(k) {
			case "resetsat", "reset_at", "resets_at", "resetat", "resettime", "reset_time":
				if ts := parseACPResetTimestampVal(val, now); ts > 0 {
					return ts
				}
			case "retryafter", "retry_after", "retrydelay", "retry_delay", "retryafterseconds", "retry_after_seconds", "resetsin", "resets_in":
				if ts := parseACPRetryAfterVal(val, now); ts > 0 {
					return ts
				}
			}
		}
		for _, val := range x {
			if ts := extractACPResetFromValue(val, now, depth+1); ts > 0 {
				return ts
			}
		}
	case []any:
		for _, item := range x {
			if ts := extractACPResetFromValue(item, now, depth+1); ts > 0 {
				return ts
			}
		}
	}
	return 0
}

func parseACPResetTimestampVal(val any, now time.Time) int64 {
	switch x := val.(type) {
	case float64:
		if x <= 0 {
			return 0
		}
		if x >= 1e11 {
			return int64(x / 1000)
		}
		return int64(x)
	case string:
		s := strings.TrimSpace(x)
		if s == "" {
			return 0
		}
		if t, err := time.Parse(time.RFC3339Nano, s); err == nil && t.Unix() > 0 {
			return t.Unix()
		}
		if t, err := time.Parse(time.RFC3339, s); err == nil && t.Unix() > 0 {
			return t.Unix()
		}
		if f, err := strconv.ParseFloat(s, 64); err == nil && f > 0 {
			if f >= 1e11 {
				return int64(f / 1000)
			}
			return int64(f)
		}
		if dur, err := time.ParseDuration(strings.ToLower(s)); err == nil && dur > 0 {
			return acpResetsAtFromDuration(now, dur)
		}
	}
	return 0
}

func parseACPRetryAfterVal(val any, now time.Time) int64 {
	switch x := val.(type) {
	case float64:
		if x <= 0 {
			return 0
		}
		return acpResetsAtFromDuration(now, time.Duration(x*float64(time.Second)))
	case string:
		s := strings.TrimSpace(x)
		if s == "" {
			return 0
		}
		if dur, err := time.ParseDuration(strings.ToLower(s)); err == nil && dur > 0 {
			return acpResetsAtFromDuration(now, dur)
		}
		if f, err := strconv.ParseFloat(s, 64); err == nil && f > 0 {
			return acpResetsAtFromDuration(now, time.Duration(f*float64(time.Second)))
		}
		if t, err := time.Parse(time.RFC3339Nano, s); err == nil && t.Unix() > 0 {
			return t.Unix()
		}
		if t, err := time.Parse(time.RFC3339, s); err == nil && t.Unix() > 0 {
			return t.Unix()
		}
	}
	return 0
}

func isACPAuthError(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	for _, needle := range []string{
		"unauthenticated", "not authenticated", "authentication",
		"unauthorized", "not logged in", "login required",
		"sign in", "agy login", "invalid credentials", "401",
	} {
		if strings.Contains(msg, needle) {
			return true
		}
	}
	var ae *acpError
	if errors.As(err, &ae) && ae.Code == 401 {
		return true
	}
	return false
}

func isACPSessionNotFound(err error) bool {
	if err == nil || isACPAuthError(err) {
		return false
	}
	var ae *acpError
	if errors.As(err, &ae) {
		if ae.Code == -32002 || ae.Code == -32601 {
			return true
		}
	}
	msg := strings.ToLower(err.Error())
	for _, needle := range []string{
		"not found", "does not exist", "no such session",
		"unknown session", "invalid session", "missing session",
		"cannot find session", "session expired", "loadsession",
	} {
		if strings.Contains(msg, needle) {
			return true
		}
	}
	return false
}

func isACPCancelledError(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.Canceled) {
		return true
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "cancelled") || strings.Contains(msg, "canceled")
}

func formatACPError(op string, err error) error {
	if err == nil {
		return nil
	}
	if isACPAuthError(err) {
		return fmt.Errorf("Antigravity is not authenticated (run 'agy login' on this host): %v", err)
	}
	return fmt.Errorf("agy %s: %w", op, err)
}

// ---- Finding agy -----------------------------------------------------------

func acpDefaultArgs() []string {
	if raw, ok := os.LookupEnv("JEANSH_AGY_ARGS"); ok {
		trimmed := strings.TrimSpace(raw)
		if trimmed == "" {
			return nil
		}
		if strings.HasPrefix(trimmed, "[") {
			var parsed []string
			if json.Unmarshal([]byte(trimmed), &parsed) == nil {
				return parsed
			}
		}
		return strings.Fields(trimmed)
	}
	return []string{"acp", "--stdio", "--disable-telemetry"}
}

func agyCandidates(h string) []string {
	if runtime.GOOS == "windows" {
		localApp := os.Getenv("LOCALAPPDATA")
		if localApp == "" {
			localApp = filepath.Join(h, "AppData", "Local")
		}
		out := []string{
			filepath.Join(h, ".local", "bin", "agy.exe"),
			filepath.Join(localApp, "Programs", "agy", "agy.exe"),
		}
		if a := os.Getenv("APPDATA"); a != "" {
			out = append(out, filepath.Join(a, "npm", "agy.cmd"))
		}
		return out
	}
	return []string{
		filepath.Join(h, ".local", "bin", "agy"),
		"/opt/homebrew/bin/agy",
		"/usr/local/bin/agy",
		filepath.Join(h, ".antigravity", "bin", "agy"),
		filepath.Join(h, ".bun", "bin", "agy"),
	}
}

// findAgySource locates the `agy` binary via JEANSH_AGY_BIN, the user's login
// shell PATH, current PATH, or standard install folders (~/.local/bin/agy).
func findAgySource() (string, string, error) {
	if p := strings.TrimSpace(os.Getenv("JEANSH_AGY_BIN")); p != "" {
		if isExec(p) {
			return p, "env", nil
		}
		if abs, err := exec.LookPath(p); err == nil {
			return abs, "env", nil
		}
		return "", "", fmt.Errorf("JEANSH_AGY_BIN %q is not an executable file", p)
	}
	name := "agy"
	if runtime.GOOS == "windows" {
		name = "agy.exe"
	}
	login, _ := loginInfo()
	if shellPath := mergePathLists(interactiveInfo()["PATH"], login["PATH"]); shellPath != "" {
		for _, dir := range filepath.SplitList(shellPath) {
			if dir == "" {
				continue
			}
			cand := filepath.Join(dir, name)
			if isExec(cand) {
				return cand, "login shell", nil
			}
		}
	}
	if p, err := exec.LookPath("agy"); err == nil {
		if abs, aerr := filepath.Abs(p); aerr == nil && isExec(abs) {
			return abs, "PATH", nil
		}
		if filepath.IsAbs(p) {
			return p, "PATH", nil
		}
	}
	h := home()
	for _, p := range agyCandidates(h) {
		if isExec(p) {
			return p, "fixed path", nil
		}
	}
	return "", "", errors.New("Antigravity (agy) is not installed on this host (not found in login shell PATH, PATH, or ~/.local/bin/agy)")
}

func agyVersion(bin string) string {
	cmd := exec.Command(bin, "--version")
	cmd.Env = childEnv()
	done := make(chan []byte, 1)
	go func() { b, _ := cmd.Output(); done <- b }()
	select {
	case b := <-done:
		return strings.TrimSpace(string(b))
	case <-time.After(5 * time.Second):
		if cmd.Process != nil {
			cmd.Process.Kill()
		}
		return ""
	}
}
