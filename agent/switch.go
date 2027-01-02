package main

import (
	"fmt"
	"slices"
	"strings"
	"time"
)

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

	s.mu.Lock()
	prevBackend := s.backendIDLocked()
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
	case !force && (s.bgRunning > 0 || s.sched.active(s.timeNow()) > 0):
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

	go s.executeSwitchBackend(rid, prevBackend, target, by, wasRunning)
}

func (s *server) executeSwitchBackend(rid, prevBackend, target, by string, wasRunning bool) {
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

	// Phase 0: Preflight target backend BEFORE touching the active backend.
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

	// Phase 1: Graceful stop of outgoing backend.
	s.mu.Lock()
	s.cancelLimitForSwitchLocked()
	prevPerm := s.meta.PermMode
	s.meta.syncActiveBackendState()
	oldBe := s.backend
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
	s.appendLedgerLocked(LedgerEntry{
		Seq:         int64(s.seq + 1),
		Backend:     normalizeBackend(target),
		Type:        "system",
		Subtype:     LedgerSubtypeBackendSwitched,
		FromBackend: normalizeBackend(prevBackend),
		ToBackend:   normalizeBackend(target),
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
