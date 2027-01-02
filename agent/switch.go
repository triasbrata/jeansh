package main

import (
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strings"
	"time"
)

const (
	// defaultSwitchDrainTimeout bounds how long draining_for_switch waits for
	// active in-process subagents to wrap up before falling back to zero-token
	// harvest (#1424).
	defaultSwitchDrainTimeout = 45 * time.Second

	switchModeStrict  = ""
	switchModeDrain   = "drain"
	switchModeHarvest = "harvest"

	switchDrainPrompt = "[jeansh] A backend switch has been requested. Please ask all active subagents to wrap up immediately and hand over a concise summary of progress, changed files, findings, and remaining steps. Do not start new work."
)

// switchDrainTimeout returns the bounded drain countdown duration. Tests can
// override it via JEANSH_AGENT_SWITCH_DRAIN_TIMEOUT (e.g. "120ms").
func switchDrainTimeout() time.Duration {
	if raw := strings.TrimSpace(os.Getenv("JEANSH_AGENT_SWITCH_DRAIN_TIMEOUT")); raw != "" {
		if d, err := time.ParseDuration(raw); err == nil && d > 0 {
			return d
		}
	}
	return defaultSwitchDrainTimeout
}

func normalizeSwitchMode(raw string, force bool) (string, error) {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "":
		return switchModeStrict, nil
	case "drain":
		return switchModeDrain, nil
	case "harvest":
		return switchModeHarvest, nil
	case "strict":
		return switchModeStrict, nil
	case "force":
		return switchModeStrict, nil
	default:
		return "", fmt.Errorf("unknown switch mode %q", raw)
	}
}

// runningSubAgentsLocked returns snapshots of currently running in-process
// subagents (`task_type == "local_agent"`) from s.bgRaw. Caller must hold s.mu.
func (s *server) runningSubAgentsLocked() []map[string]any {
	if len(s.bgRaw) == 0 {
		return nil
	}
	var list []struct {
		TaskID       string `json:"task_id"`
		ID           string `json:"id"`
		TaskType     string `json:"task_type"`
		SubagentType string `json:"subagent_type"`
		Description  string `json:"description"`
	}
	if json.Unmarshal(s.bgRaw, &list) != nil {
		return nil
	}
	var out []map[string]any
	for _, t := range list {
		if t.TaskType != "local_agent" {
			continue
		}
		id := t.TaskID
		if id == "" {
			id = t.ID
		}
		item := map[string]any{
			"task_id":   id,
			"task_type": t.TaskType,
		}
		if t.SubagentType != "" {
			item["subagent_type"] = t.SubagentType
		}
		if t.Description != "" {
			item["description"] = t.Description
		}
		out = append(out, item)
	}
	return out
}

// checkDrainCompleteLocked signals drainDoneCh if draining_for_switch is active
// and no in-process subagents remain running. Caller must hold s.mu.
func (s *server) checkDrainCompleteLocked() {
	if s.drainDoneCh == nil {
		return
	}
	if len(s.runningSubAgentsLocked()) == 0 {
		close(s.drainDoneCh)
		s.drainDoneCh = nil
	}
}

// cancelDrainLocked cancels an in-progress drain countdown so the switch falls
// back immediately to zero-token harvest. Caller must hold s.mu.
func (s *server) cancelDrainLocked() bool {
	if s.drainCancelCh == nil {
		return false
	}
	close(s.drainCancelCh)
	s.drainCancelCh = nil
	return true
}

// preflightBackend verifies that the target backend binary is installed and
// discoverable on this host BEFORE stopping the currently running backend.
func preflightBackend(target string) error {
	norm := normalizeBackend(target)
	switch {
	case norm == BackendClaude:
		_, _, err := findClaudeSource()
		return err
	case isClaudeAPIBackend(norm):
		pid, _ := claudeAPIProfileID(norm)
		if _, _, err := lookupProvider(pid); err != nil {
			return err
		}
		_, _, err := findClaudeSource()
		return err
	case isOpenAIHTTPBackend(norm):
		pid, _ := openAIHTTPProfileID(norm)
		profile, _, err := lookupProvider(pid)
		if err != nil {
			return err
		}
		if profile.Kind != ProviderKindOpenAIHTTP {
			return fmt.Errorf("provider %q has kind %q, not %q", pid, profile.Kind, ProviderKindOpenAIHTTP)
		}
		return nil
	case norm == BackendAgy:
		_, _, err := findAgySource()
		return err
	default:
		return fmt.Errorf("unknown backend %q", target)
	}
}

func capsSupportsMode(caps BackendCapabilities, mode string) bool {
	if slices.Contains(caps.Modes, mode) {
		return true
	}
	if mode == "acceptEdits" && slices.Contains(caps.Modes, "accept-edits") {
		return true
	}
	return false
}

// downgradePermModeForCaps maps an unsupported permission mode (such as
// bypassPermissions on agy) to a safe supported mode and returns a user-visible
// notice describing the downgrade.
func downgradePermModeForCaps(mode string, caps BackendCapabilities) (string, string) {
	if mode == "" || capsSupportsMode(caps, mode) {
		return mode, ""
	}
	fallback := "default"
	if mode == "bypassPermissions" && !caps.SupportsBypass && slices.Contains(caps.Modes, "auto") {
		fallback = "auto"
	}
	return fallback, fmt.Sprintf("Permission mode %q is not supported by %s; switched to %q.", mode, caps.Backend, fallback)
}

// switchBackend implements the atomic 2-phase gate for jeansh_switch_backend (#1421).
func (s *server) switchBackend(c *client, rid, targetRaw string, force bool) {
	s.switchBackendWithMode(c, rid, targetRaw, force, switchModeStrict)
}

// switchBackendWithMode extends switchBackend with bounded subagent drain
// ("drain") and immediate zero-token harvest ("harvest") modes (#1424).
func (s *server) switchBackendWithMode(c *client, rid, targetRaw string, force bool, modeRaw string) {
	reject := func(reason string) {
		ev := map[string]any{"relay": "rejected", "reason": reason}
		if rid != "" {
			ev["request_id"] = rid
		}
		if c != nil {
			s.sendTo(c, ev)
		}
	}

	if strings.TrimSpace(targetRaw) == "" {
		reject("target backend is required")
		return
	}
	target, err := parseBackend(targetRaw)
	if err != nil {
		reject(err.Error())
		return
	}
	mode, err := normalizeSwitchMode(modeRaw, force)
	if err != nil {
		reject(err.Error())
		return
	}

	s.mu.Lock()
	// If already draining_for_switch and the user requests immediate zero-token
	// harvest (or force), cancel the remaining countdown right away.
	if s.state == "draining_for_switch" && (mode == switchModeHarvest || force) && s.cancelDrainLocked() {
		s.mu.Unlock()
		return
	}
	prevBackend := s.backendIDLocked()
	hasRunning := s.bgRunning > 0 || s.sched.active(s.timeNow()) > 0
	switch {
	case target == prevBackend:
		s.mu.Unlock()
		reject(fmt.Sprintf("already using backend %q", target))
		return
	case s.switching:
		s.mu.Unlock()
		reject("backend switch is already in progress")
		return
	case s.stopping.Load():
		s.mu.Unlock()
		reject("agent is stopping")
		return
	case !(s.state == "running" || (s.state == "sleeping" && !s.childAlive)):
		st := s.state
		s.mu.Unlock()
		reject("cannot switch backend while state is " + st)
		return
	case s.turnActive:
		s.mu.Unlock()
		reject("a turn is in progress")
		return
	case len(s.pending) > 0 || len(s.dbAsks) > 0:
		s.mu.Unlock()
		reject("a permission ask is pending")
		return
	case len(s.queue) > 0:
		s.mu.Unlock()
		reject("queued messages are waiting")
		return
	case s.wakeAfter || s.sleepReq || s.restartReq:
		s.mu.Unlock()
		reject("a lifecycle transition is in progress")
		return
	case s.intr != nil:
		s.mu.Unlock()
		reject("an interrupt is in progress")
		return
	case s.restore.pending():
		s.mu.Unlock()
		reject("reload restore is in progress")
		return
	case !force && mode == switchModeStrict && hasRunning:
		s.mu.Unlock()
		reject("subagents or background jobs are still running")
		return
	}

	s.switching = true
	s.restartPend = nil
	wasRunning := s.state == "running" && s.childAlive
	by := "jeansh"
	if c != nil && c.label != "" {
		by = c.label
	}
	s.mu.Unlock()

	go s.executeSwitchBackendWithMode(rid, prevBackend, target, by, wasRunning, mode)
}

func (s *server) executeSwitchBackend(rid, prevBackend, target, by string, wasRunning bool) {
	s.executeSwitchBackendWithMode(rid, prevBackend, target, by, wasRunning, switchModeStrict)
}

func (s *server) executeSwitchBackendWithMode(rid, prevBackend, target, by string, wasRunning bool, mode string) {
	emitFailedLocked := func(reason string) {
		ev := map[string]any{
			"relay":  "switch_failed",
			"from":   prevBackend,
			"target": target,
			"reason": reason,
		}
		if rid != "" {
			ev["request_id"] = rid
		}
		s.emitRelayLocked(ev)
	}

	// Phase 0: Preflight target backend BEFORE touching or draining the active backend.
	preflight := preflightBackend
	if s.preflightBackendFn != nil {
		preflight = s.preflightBackendFn
	}
	if err := preflight(target); err != nil {
		s.mu.Lock()
		s.switching = false
		emitFailedLocked(err.Error())
		s.mu.Unlock()
		return
	}

	// Phase 0.5: Bounded subagent drain or zero-token harvest (#1424).
	var handoverMode string
	var handoverPath string
	var handoverTokens *int

	s.mu.Lock()
	limitWaiting := s.limit.Waiting
	subagents := s.runningSubAgentsLocked()
	oldBe := s.backend
	s.mu.Unlock()

	switch {
	case (mode == switchModeDrain && limitWaiting) || mode == switchModeHarvest:
		// Outgoing backend is rate-limited (limit.Waiting == true) or the user
		// chose immediate zero-token harvest: skip LLM wrap-up completely.
		reason := "switch_harvest"
		handoverMode = "harvested"
		if limitWaiting {
			reason = "rate_limited"
			handoverMode = "harvested_rate_limited"
		}
		if pkt, err := s.harvestHandoverForSwitch(prevBackend, target, reason); err == nil && pkt != nil {
			handoverPath = pkt.MarkdownPath
		}
		zero := 0
		handoverTokens = &zero

	case mode == switchModeDrain && !limitWaiting && wasRunning && oldBe != nil && len(subagents) > 0:
		timeout := switchDrainTimeout()
		deadline := s.timeNow().Add(timeout)
		drainDone := make(chan struct{})
		drainCancel := make(chan struct{})

		s.mu.Lock()
		s.drainDoneCh = drainDone
		s.drainCancelCh = drainCancel
		s.setStateLocked("draining_for_switch")
		reqMeta, _ := json.Marshal(map[string]any{
			"subagents":       subagents,
			"count":           len(subagents),
			"timeout_ms":      timeout.Milliseconds(),
			"deadline_ms":     deadline.UnixMilli(),
			"timeout_seconds": int(timeout.Seconds()),
		})
		s.appendLedgerDrainMarkerLocked(LedgerSubtypeDrainRequested, prevBackend, target, "drain", reqMeta)
		drainEv := map[string]any{
			"relay":           "draining_for_switch",
			"from":            prevBackend,
			"to":              target,
			"subagents":       subagents,
			"count":           len(subagents),
			"timeout_seconds": int(timeout.Seconds()),
			"timeout_ms":      timeout.Milliseconds(),
			"deadline_ms":     deadline.UnixMilli(),
		}
		if rid != "" {
			drainEv["request_id"] = rid
		}
		s.emitRelayLocked(drainEv)
		s.mu.Unlock()

		// Broadcast wrap-up request to outgoing backend so active subagents
		// can wrap up and commit their hand-backs to ledger.jsonl.
		wrapLine, _ := json.Marshal(map[string]any{
			"type": "user",
			"message": map[string]any{
				"role":    "user",
				"content": switchDrainPrompt,
			},
		})
		_ = oldBe.SendUser(wrapLine)

		timer := time.NewTimer(timeout)
		var drained bool
		var cancelled bool
		var timedOut bool
		oldDone := oldBe.Done()
		select {
		case <-drainDone:
			drained = true
		case <-drainCancel:
			cancelled = true
		case <-timer.C:
			timedOut = true
		case <-oldDone:
			// Outgoing backend exited during drain; fall back to zero-token harvest.
			timedOut = true
		}
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}

		s.mu.Lock()
		s.drainDoneCh = nil
		s.drainCancelCh = nil
		s.turnActive = false
		s.setStateLocked("running")
		s.mu.Unlock()

		if drained {
			handoverMode = "drained"
			s.mu.Lock()
			doneMeta, _ := json.Marshal(map[string]any{"outcome": "drained"})
			s.appendLedgerDrainMarkerLocked(LedgerSubtypeDrainCompleted, prevBackend, target, "drained", doneMeta)
			s.mu.Unlock()
		} else {
			reason := "switch_timeout"
			handoverMode = "harvested_timeout"
			if cancelled {
				reason = "switch_harvest"
				handoverMode = "harvested"
			}
			if pkt, err := s.harvestHandoverForSwitch(prevBackend, target, reason); err == nil && pkt != nil {
				handoverPath = pkt.MarkdownPath
			}
			zero := 0
			handoverTokens = &zero
			_ = timedOut
		}
	}

	// Phase 1: Graceful stop of outgoing backend.
	s.mu.Lock()
	s.cancelLimitForSwitchLocked()
	prevPerm := s.meta.PermMode
	s.meta.syncActiveBackendState()
	oldBe = s.backend
	oldClaude := s.claude
	var oldDone <-chan struct{}
	if wasRunning && oldBe != nil {
		s.switchReq = true
		s.keepJobsLocked()
		oldDone = oldBe.Done()
	}
	s.mu.Unlock()

	if wasRunning && oldBe != nil {
		_ = oldBe.Close()
		s.waitStopBackend(oldBe, oldDone)
		s.mu.Lock()
		s.switchReq = false
		s.childAlive = false
		s.meta.ClaudePid = 0
		s.mu.Unlock()
	}

	// Phase 2: Construct target backend, apply state, and start (with rollback).
	makeBe := newBackend
	if s.newBackendFn != nil {
		makeBe = s.newBackendFn
	}
	s.mu.Lock()
	metaRef := s.meta
	extra := s.extra
	s.mu.Unlock()

	newBe, err := makeBe(target, s, metaRef, extra, s.onBackendEvent)
	if err != nil {
		s.mu.Lock()
		s.meta.applyBackendStateToTopLevel(prevBackend)
		s.backend = oldBe
		s.claude = oldClaude
		s.loadInfoLocked()
		if wasRunning {
			s.setStateLocked("sleeping")
		} else {
			writeMeta(s.dir, s.meta)
		}
		s.switching = false
		emitFailedLocked(err.Error())
		s.mu.Unlock()
		return
	}

	targetCaps := newBe.Capabilities()
	s.mu.Lock()
	hadSession := s.meta.sessionForBackend(target) != ""
	s.meta.applyBackendStateToTopLevel(target)
	if s.meta.PermMode == "" && prevPerm != "" {
		s.meta.PermMode = prevPerm
	}
	downgraded, notice := downgradePermModeForCaps(s.meta.PermMode, targetCaps)
	s.meta.PermMode = downgraded
	if isClaudeBackend(target) && s.meta.SessionID == "" {
		s.meta.setBackendSession(target, uuidV4())
	}
	s.backend = newBe
	if cb, ok := newBe.(*ClaudeBackend); ok {
		s.claude = cb.claude
		s.meta.ClaudePath, s.meta.ClaudeSource = cb.claude, cb.claudeSource
	} else {
		s.claude = ""
	}
	s.meta.syncActiveBackendState()
	s.loadInfoLocked()
	writeMeta(s.dir, s.meta)
	s.mu.Unlock()

	if wasRunning {
		if startErr := newBe.Start(hadSession); startErr != nil {
			if rc, ok := newBe.(interface{ closeResources() }); ok {
				rc.closeResources()
			}
			s.mu.Lock()
			s.meta.applyBackendStateToTopLevel(prevBackend)
			s.backend = oldBe
			s.claude = oldClaude
			s.childAlive = false
			s.meta.ClaudePid = 0
			s.loadInfoLocked()
			s.setStateLocked("sleeping")
			s.switching = false
			emitFailedLocked(startErr.Error())
			s.mu.Unlock()
			return
		}
		if rc, ok := oldBe.(interface{ closeResources() }); ok {
			rc.closeResources()
		}
		s.mu.Lock()
		s.setStateLocked("running")
		s.mu.Unlock()
	} else {
		if rc, ok := oldBe.(interface{ closeResources() }); ok {
			rc.closeResources()
		}
	}

	// Success: persist meta + status + ledger boundary BEFORE emitting
	// backend_switched so any client reacting to the event sees all files
	// already committed on disk.
	s.mu.Lock()
	s.switching = false
	s.meta.syncActiveBackendState()
	s.statusLocked(true)
	ev := map[string]any{
		"relay":           "backend_switched",
		"from":            prevBackend,
		"to":              target,
		"by":              by,
		"capabilities":    targetCaps,
		"model":           s.meta.Model,
		"permission_mode": s.meta.PermMode,
		"effort":          s.meta.Effort,
	}
	if rid != "" {
		ev["request_id"] = rid
	}
	if notice != "" {
		ev["notice"] = notice
	}
	if handoverMode != "" {
		ev["handover_mode"] = handoverMode
	}
	if handoverPath != "" {
		ev["handover_path"] = handoverPath
	}
	if handoverTokens != nil {
		ev["handover_tokens"] = *handoverTokens
	}
	s.appendLedgerLocked(LedgerEntry{
		Seq:         int64(s.seq + 1),
		Backend:     normalizeBackend(target),
		Type:        "system",
		Subtype:     LedgerSubtypeBackendSwitched,
		FromBackend: normalizeBackend(prevBackend),
		ToBackend:   normalizeBackend(target),
		Reason:      handoverMode,
	})
	s.emitRelayLocked(ev)
	if len(s.meta.SlashCommands) > 0 {
		s.emitRelayLocked(commandsEvent(s.meta.SlashCommands))
	}
	s.mu.Unlock()
}

func (s *server) waitStopBackend(be Backend, done <-chan struct{}) {
	if done == nil {
		return
	}
	select {
	case <-done:
		return
	case <-time.After(stdinGrace):
		be.Kill(false)
	}
	select {
	case <-done:
		return
	case <-time.After(termGrace):
		be.Kill(true)
	}
	<-done
}

// isMissingSessionError reports whether a backend exit stderr indicates that
// a resumed native session disappeared or is corrupt on disk.
func isMissingSessionError(stderr string) bool {
	if stderr == "" {
		return false
	}
	low := strings.ToLower(stderr)
	for _, needle := range []string{
		"no conversation found with session id",
		"session not found",
		"invalid session",
		"corrupt session",
		"could not resume session",
	} {
		if strings.Contains(low, needle) {
			return true
		}
	}
	return false
}
