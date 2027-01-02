package main

import (
	"bytes"
	"time"
)

// A newer Claude Code installed on the host (checkVersion) is taken up by
// closing claude and starting it again with --resume, the same relay going on.
// Only when that loses nothing: no turn, ask or queued message, no background
// task but jobs (which live on), no scheduled job but a wakeup (which the relay
// holds and sends). A sleeping agent is left asleep, since its next wake starts
// the new claude anyway, and an awake one keeps its idle clock, so its sleep
// setting holds as if nothing had happened.

// claudeReloadSettle is how long an agent must have been quiet before it is
// restarted, so that somebody reading an answer is not interrupted by it.
func claudeReloadSettle() time.Duration {
	return envDuration("JEANSH_AGENT_CLAUDE_SETTLE", 10*time.Second)
}

// claudeReloadDueLocked says claude can be restarted for the installed version
// now. Each version is tried once, so one that does not take cannot loop.
func (s *server) claudeReloadDueLocked() bool {
	if !isClaudeBackend(s.backendIDLocked()) || s.meta == nil {
		return false
	}
	v := s.meta.ClaudeInstalled
	if v == "" || v == s.meta.ClaudeReloadFor {
		return false
	}
	// Nobody has spoken to it: --resume would find no conversation.
	if !s.conversationLocked() || time.Since(s.lastActive) < claudeReloadSettle() {
		return false
	}
	return s.restartLosesNothingLocked()
}

// signInDueLocked says somebody signed in from the app (login.go) since this
// claude started, and it can be started again now to read the new sign-in: at
// once when it is idle, else when its turn ends.
func (s *server) signInDueLocked() bool {
	if !isClaudeBackend(s.backendIDLocked()) {
		return false
	}
	return signInStamp() != s.childSignIn && s.restartLosesNothingLocked()
}

func (s *server) conversationLocked() bool {
	return s.spoken || transcriptSize(s.meta.SessionID) > 0
}

// restartLosesNothingLocked: claude runs, and closing it now to start it again
// loses nothing.
func (s *server) restartLosesNothingLocked() bool {
	if s.state != "running" || !s.childAlive || s.turnActive || len(s.pending) > 0 ||
		len(s.queue) > 0 || s.restartPend != nil || s.intr != nil || s.restore.pending() {
		return false
	}
	// A sub-agent cannot be started again.
	if bytes.Contains(s.bgRaw, []byte(`"local_agent"`)) {
		return false
	}
	if s.restoreBlockedAt > 0 && s.seq == s.restoreBlockedAt {
		return false
	}
	// Nor can a task whose call is no longer in the log; looked at again once
	// something more is logged.
	if s.restoreBlockedLocked() {
		s.restoreBlockedAt = s.seq
		return false
	}
	return true
}

// claudeReloadLocked closes claude to come back as the installed version.
func (s *server) claudeReloadLocked() {
	s.meta.ClaudeReloadFor = s.meta.ClaudeInstalled
	writeMeta(s.dir, s.meta)
	s.restartKeepingLocked()
}

// restartKeepingLocked closes claude to start it again with nothing to say to
// it: the idle time goes on, and what it ran is started again (restore.go).
// One nobody has spoken to starts as a new session, having none to resume.
func (s *server) restartKeepingLocked() {
	s.freshStart = !s.conversationLocked()
	// Before the close: startChild counts as activity.
	s.keptClock = s.idleClockLocked()
	s.keepRestoreLocked()
	s.applyRestartLocked("", "jeansh")
}

// restoreClockLocked gives the idle time back to an agent that was restarted
// with nothing to say to it.
func (s *server) restoreClockLocked() {
	if !s.keptClock.IsZero() {
		s.lastActive, s.idleFrom, s.keptClock = s.keptClock, s.keptClock, time.Time{}
	}
}
