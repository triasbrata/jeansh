package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// What the relay does about jobs (jobs.go) and about the wakeups claude loses:
// it sets the shell prefix, keeps an index of the background jobs, lets the
// agent sleep while they run, tells claude how one ended when the claude that
// started it is gone, and does the same for a pending ScheduleWakeup, which
// dies with its process.

const (
	shellFile  = "claude-shell.sh"
	wakeupFile = "wakeup.json"
)

// unwrappedAfter is how long a background task may have no job folder before
// it is called one claude runs itself.
func unwrappedAfter() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_UNWRAPPED_AFTER")); err == nil && d > 0 {
		return d
	}
	return 5 * time.Second
}

func jobsOn() bool { return jobsSupported && os.Getenv("JEANSH_AGENT_JOBS") != "off" }

// agentShellFile writes (when it differs) the script CLAUDE_CODE_SHELL_PREFIX
// names. Claude Code takes a prefix as one path, so the subcommand is in the
// script; with the binary gone it runs the line as claude would have.
func agentShellFile() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(dataRoot(), 0o700); err != nil {
		return "", err
	}
	q := shellQuote(exe)
	want := "#!/bin/sh\n" +
		"[ -x " + q + " ] && exec " + q + " _sh \"$@\"\n" +
		"case \"$1\" in\n" +
		"*/shell-snapshots/snapshot-zsh-*) exec zsh -c \"$1\" ;;\n" +
		"*/shell-snapshots/snapshot-bash-*) exec bash -c \"$1\" ;;\n" +
		"esac\n" +
		"exec /bin/sh -c \"$1\"\n"
	p := filepath.Join(dataRoot(), shellFile)
	if cur, err := os.ReadFile(p); err != nil || string(cur) != want {
		if err := writeFileAtomic(p, []byte(want)); err != nil {
			return "", err
		}
	}
	return p, os.Chmod(p, 0o700)
}

// jobsEnv is claude's environment with the shell prefix in it. A prefix the
// user had set is kept for the shim to apply.
func (s *server) jobsEnv(env []string) []string {
	if !jobsOn() {
		return env
	}
	wrapper, err := agentShellFile()
	if err != nil {
		return env
	}
	var user, kept string
	out := make([]string, 0, len(env)+4)
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		switch k {
		case "CLAUDE_CODE_SHELL_PREFIX":
			user = v
		case "JEANSH_SHELL_PREFIX":
			kept = v
		case "JEANSH_AGENT_SESSION", "JEANSH_AGENT_SELF":
		default:
			out = append(out, kv)
		}
	}
	// A relay started from inside another agent has that agent's wrapper set.
	if user == "" || filepath.Base(user) == shellFile {
		user = kept
	}
	return append(out, "CLAUDE_CODE_SHELL_PREFIX="+wrapper, "JEANSH_SHELL_PREFIX="+user,
		"JEANSH_AGENT_SESSION="+s.meta.SessionID, "JEANSH_AGENT_SELF="+s.meta.Ws+"/"+s.meta.Tab)
}

// ---- the index ----------------------------------------------------------------

func (s *server) jobByID(id string) *jobRef {
	for _, r := range s.jobs {
		if r.ID == id {
			return r
		}
	}
	return nil
}

// loadJobs takes up what an earlier relay kept: its claude is gone, so whoever
// ends now is told.
func (s *server) loadJobs() {
	if !jobsOn() {
		return
	}
	s.jobs = readJobRefs(s.dir)
	for _, r := range s.jobs {
		r.Claude = -1
		r.running = jobHeld(r.Dir)
	}
	s.adoptJobsLocked()
	if b, err := readFileRetry(filepath.Join(s.dir, wakeupFile)); err == nil {
		var w heldWakeup
		if json.Unmarshal(b, &w) == nil && w.Due > 0 {
			s.held = &w
		}
	}
}

// adoptJobsLocked takes into the index every job folder of the session that
// nobody has taken the result of: claude is gone, and with it the commands
// that were running in the foreground of its turn are jobs too.
func (s *server) adoptJobsLocked() {
	if !jobsOn() {
		return
	}
	for _, sid := range s.meta.allSessionIDs() {
		for _, dir := range sessionJobDirs(sid) {
			id := filepath.Base(dir)
			if r := s.jobByID(id); r != nil {
				if !r.wrapped {
					r.Dir, r.wrapped, r.running = dir, true, jobHeld(dir)
				}
				continue
			}
			if _, ok := readJob(dir); ok {
				s.jobs = append(s.jobs, &jobRef{ID: id, Dir: dir, Claude: -1, wrapped: true, running: jobHeld(dir)})
			}
		}
	}
}

// keepJobsLocked says that claude is about to be closed on purpose, so that a
// supervisor whose shim goes does not take it for claude stopping the task.
func (s *server) keepJobsLocked() {
	s.adoptRunningLocked()
	for _, r := range s.jobs {
		if r.wrapped && jobHeld(r.Dir) {
			jobRequest(r.Dir, "keep")
		}
	}
}

// adoptRunningLocked is adoptJobsLocked for the commands running now.
func (s *server) adoptRunningLocked() {
	if !jobsOn() {
		return
	}
	for _, sid := range s.meta.allSessionIDs() {
		for _, dir := range sessionJobDirs(sid) {
			id := filepath.Base(dir)
			if s.jobByID(id) == nil && jobHeld(dir) {
				s.jobs = append(s.jobs, &jobRef{ID: id, Dir: dir, Claude: s.meta.ClaudePid, wrapped: true, running: true})
			}
		}
	}
}

// bgUnheldLocked counts the background tasks that closing claude would end:
// all but the shell commands running under a supervisor.
func (s *server) bgUnheldLocked() int {
	n := s.bgRunning
	for _, r := range s.jobs {
		if r.wrapped && r.running && s.bgShells[r.ID] {
			n--
		}
	}
	return n
}

// jobsSyncLocked brings the index up to date and says how the jobs ended whose
// claude is not there to. It returns what is to be written to claude, once
// s.mu is let go.
func (s *server) jobsSyncLocked() (write []byte) {
	if !jobsOn() {
		return nil
	}
	for id := range s.bgShells {
		if jobIDRe.MatchString(id) && s.jobByID(id) == nil {
			s.jobs = append(s.jobs, &jobRef{ID: id, Claude: s.meta.ClaudePid, seen: time.Now()})
		}
	}
	var keep []*jobRef
	var rows, ended []map[string]any
	var news []string
	for _, r := range s.jobs {
		if !r.wrapped {
			if !s.bgShells[r.ID] {
				continue // claude's own task, gone with it or with claude
			}
			if dir := findJobDir(s.meta.SessionID, r.ID); dir != "" {
				if _, ok := readJob(dir); ok {
					r.Dir, r.wrapped, r.unwrapped = dir, true, false
				}
			}
			if !r.wrapped {
				if !r.unwrapped && time.Since(r.seen) > unwrappedAfter() {
					r.unwrapped = true
					hookLog(s.meta.Ws, s.meta.Tab, "background task "+r.ID+" has no job: the shell prefix did not apply")
				}
				if r.unwrapped {
					rows = append(rows, map[string]any{"id": r.ID, "state": "unwrapped"})
				}
				keep = append(keep, r)
				continue
			}
		}
		j, ok := readJob(r.Dir)
		if !ok {
			continue // claude took its result, or stopped it
		}
		r.running = j.Running
		ours := false
		slashed := filepath.ToSlash(r.Dir)
		for _, sid := range s.meta.allSessionIDs() {
			if strings.Contains(slashed, "/"+sid+"/") {
				ours = true
				break
			}
		}
		switch {
		case j.Running,
			// The claude that started it says so itself.
			s.childAlive && r.Claude == s.meta.ClaudePid,
			// Kept for the next start.
			ours && (s.state == "exited" || s.stopping.Load()):
			keep = append(keep, r)
			rows = append(rows, jobRow(j))
			continue
		}
		ended = append(ended, jobRow(j))
		if ours {
			news = append(news, jobNews(j))
		}
		removeJob(r.Dir)
	}
	s.jobs = keep
	s.saveJobsLocked()

	sig := ""
	for _, row := range append(rows, ended...) {
		sig += fmt.Sprintf("%v=%v;", row["id"], row["state"])
	}
	if sig != s.jobsSig {
		s.jobsSig = sig
		s.emitRelayLocked(map[string]any{"relay": "jobs", "jobs": append(append([]map[string]any{}, rows...), ended...)})
	}
	if len(news) > 0 {
		write = s.injectLocked(strings.Join(news, "\n"))
	}
	return write
}

// relayNote ends every line the relay says to claude as a user message, so
// that claude takes none for the user's word. A helper older than it sent the
// lines without; the app reads both (relayRows in claude_chat.dart).
const relayNote = " (an automatic event from jeansh-agent, not a message or an answer from the user)"

const wakeupDue = "[jeansh] the wakeup you scheduled is due."

// relayLineRe is one such line, in either shape.
var relayLineRe = regexp.MustCompile(`^(\[jeansh\] job [A-Za-z0-9_-]+ ` +
	`((finished|was stopped by the user), exit -?\d+|ended without a result), log .+?|` +
	regexp.QuoteMeta(wakeupDue) + `)(` + regexp.QuoteMeta(relayNote) + `)?$|` +
	// The usage limit's lines always carry the note: without it they are typed.
	`^(` + regexp.QuoteMeta(limitDue) + `|` + regexp.QuoteMeta(limitAsked) + `)` + regexp.QuoteMeta(relayNote) + `$`)

// relaySaid says that the text of a user line is the relay's own, not typed:
// the ask after a reload, a held wakeup's line with its prompt under it, or
// nothing but job and wakeup lines. A message that only mentions [jeansh] is
// the user's.
func relaySaid(text string) bool {
	if strings.HasPrefix(text, restoreMarker+" Claude Code was restarted") {
		return true
	}
	lines := strings.Split(strings.TrimSpace(text), "\n")
	if strings.TrimRight(lines[0], "\r") == wakeupDue+relayNote {
		return true
	}
	for _, line := range lines {
		if !relayLineRe.MatchString(strings.TrimRight(line, "\r")) {
			return false
		}
	}
	return true
}

// jobNews is what claude is told of an ended job: ids, a number and a path,
// nothing the command wrote.
func jobNews(j jobState) string {
	how := "ended without a result"
	switch {
	case j.RC == nil:
	case j.StoppedBy == "user":
		how = fmt.Sprintf("was stopped by the user, exit %d", *j.RC)
	default:
		how = fmt.Sprintf("finished, exit %d", *j.RC)
	}
	return fmt.Sprintf("[jeansh] job %s %s, log %s%s", j.ID, how, j.Log, relayNote)
}

// removeJob takes a job folder away: its own files, then the folder if that
// left it empty.
func removeJob(dir string) {
	for _, n := range []string{"meta", "lock", "rc", "stopped", "stop", "keep"} {
		os.Remove(filepath.Join(dir, n))
	}
	os.Remove(dir)
}

func (s *server) saveJobsLocked() {
	refs := []*jobRef{}
	for _, r := range s.jobs {
		if r.wrapped {
			refs = append(refs, r)
		}
	}
	b, _ := json.Marshal(refs)
	if string(b) == s.jobsSaved || (s.jobsSaved == "" && len(refs) == 0) {
		return
	}
	s.jobsSaved = string(b)
	writeFileAtomic(filepath.Join(s.dir, jobsFile), b)
}

// jobRowsLocked are the jobs for a device that attaches now.
func (s *server) jobRowsLocked() []map[string]any {
	var rows []map[string]any
	for _, r := range s.jobs {
		if r.unwrapped {
			rows = append(rows, map[string]any{"id": r.ID, "state": "unwrapped"})
		} else if r.wrapped {
			if j, ok := readJob(r.Dir); ok {
				rows = append(rows, jobRow(j))
			}
		}
	}
	return rows
}

func (s *server) jobsRunningLocked() (n int) {
	for _, r := range s.jobs {
		if r.wrapped && r.running {
			n++
		}
	}
	return n
}

// owesLocked: something is still to be said to claude, so a sleeping relay
// stays.
func (s *server) owesLocked() bool {
	for _, r := range s.jobs {
		if r.wrapped {
			return true
		}
	}
	return (s.held != nil && s.wakeupMatchesBackendLocked(s.held)) || s.limitOwedLocked() || s.outboxOwedLocked()
}

// injectLocked gives claude a message of the relay's own, as a device's is
// given: logged, and written now or queued for the wake it causes. It returns
// the line to write once s.mu is let go, nil when it was queued.
func (s *server) injectLocked(text string) []byte {
	line, _ := json.Marshal(map[string]any{"type": "user",
		"message": map[string]any{"role": "user", "content": text}})
	s.emitRelayLocked(map[string]any{"relay": "user", "by": "jeansh", "message": json.RawMessage(line)})
	s.recordLedgerUserLocked(s.seq, line)
	s.lastActive = time.Now()
	switch s.state {
	case "running":
		s.turnActive = true
		return line
	case "sleeping":
		s.queue = append(s.queue, line)
		if !s.childAlive {
			s.setStateLocked("waking")
			s.emitRelayLocked(map[string]any{"relay": "waking", "by": "jeansh"})
			go s.wake()
		}
	default:
		s.queue = append(s.queue, line)
	}
	return nil
}

// ---- wakeups ------------------------------------------------------------------

// heldWakeup is a ScheduleWakeup whose claude is gone before it was due.
type heldWakeup struct {
	Due     int64  `json:"due"` // unix ms
	Created int64  `json:"created"`
	Prompt  string `json:"prompt"`
	Backend string `json:"backend,omitempty"`
}

func (s *server) wakeupMatchesBackendLocked(w *heldWakeup) bool {
	if w == nil {
		return false
	}
	return normalizeBackend(w.Backend) == s.backendIDLocked()
}

// liveWakeupLocked is the latest wakeup the running claude has pending.
func (s *server) liveWakeupLocked() (w *heldWakeup, j *schedJob) {
	for _, job := range s.sched.jobs {
		if job.kind == "wakeup" && (j == nil || job.created.After(j.created)) {
			j = job
		}
	}
	if j == nil {
		return nil, nil
	}
	return &heldWakeup{Due: j.next.UnixMilli(), Created: j.created.UnixMilli(), Prompt: j.full, Backend: s.backendIDLocked()}, j
}

// holdWakeupLocked keeps the pending wakeup of a claude that has exited. To be
// called before sched.reset.
func (s *server) holdWakeupLocked() {
	if w, j := s.liveWakeupLocked(); w != nil {
		s.held = w
		s.sched.retire(j.id, j, "ended", "claude exited; jeansh-agent sends it when it is due")
		// Written now: the relay may be stopped before its next tick.
		s.saveWakeupLocked(w)
	}
}

// wakeupSyncLocked sends a held wakeup when it is due, and keeps the file that
// brings it through a relay's restart. It returns what is to be written.
func (s *server) wakeupSyncLocked() (write []byte) {
	live, _ := s.liveWakeupLocked()
	// A wakeup the new claude made, or its loop's end, replaces the old one.
	if s.held != nil && (live != nil || s.sched.wakeStopped > s.held.Created) {
		s.held = nil
	}
	if w := s.held; w != nil && s.wakeupMatchesBackendLocked(w) && time.Now().UnixMilli() >= w.Due && !s.stopping.Load() &&
		!s.switching && s.state != "exited" && !(s.state == "sleeping" && s.childAlive) {
		s.held = nil
		text := w.Prompt
		switch {
		// A loop's sentinel is for claude's own timer to expand, not a prompt.
		case text == "" || strings.HasPrefix(text, "<<"):
			text = wakeupDue + relayNote
		// claude expands a slash command, as a /loop's prompt is, only at the
		// start of a message: that one goes as it is.
		case !strings.HasPrefix(text, "/"):
			text = wakeupDue + relayNote + "\n" + text
		}
		write = s.injectLocked(text)
	}
	save := s.held
	if save == nil {
		save = live
	}
	s.saveWakeupLocked(save)
	return write
}

// saveWakeupLocked keeps wakeup.json saying what is pending, nil for nothing.
func (s *server) saveWakeupLocked(save *heldWakeup) {
	b := ""
	if save != nil {
		raw, _ := json.Marshal(save)
		b = string(raw)
	}
	if b != s.wakeSaved {
		s.wakeSaved = b
		if b == "" {
			os.Remove(filepath.Join(s.dir, wakeupFile))
		} else {
			writeFileAtomic(filepath.Join(s.dir, wakeupFile), []byte(b))
		}
	}
}

// ---- the version -------------------------------------------------------------

func versionEvery() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_VERSION_CHECK")); err == nil && d > 0 {
		return d
	}
	return 15 * time.Minute
}

// noteStarted records the version of the claude just started, which may not be
// the one the relay began with.
func (s *server) noteStarted(pid int) {
	if s.claude == "" {
		return
	}
	v := claudeVersion(s.claude)
	s.mu.Lock()
	defer s.mu.Unlock()
	if !isClaudeBackend(s.backendIDLocked()) || s.meta == nil || v == "" || !s.childAlive || s.meta.ClaudePid != pid {
		return
	}
	prev := s.lastClaude
	s.lastClaude = v
	s.meta.ClaudeVersion, s.meta.ClaudeInstalled = v, ""
	writeMeta(s.dir, s.meta)
	manual := s.restore != nil && s.restore.Manual
	if manual {
		s.restore.Manual = false
		saveRestore(s.dir, s.restore)
	}
	if manual || prev != "" && prev != v {
		s.emitRelayLocked(map[string]any{"relay": "claude_reloaded", "version": v, "from": prev})
	}
}

// checkVersion notes when the installed claude is no longer the running one,
// and says so; claude_reload.go takes it up once the agent is idle.
func (s *server) checkVersion() {
	if s.claude == "" {
		return
	}
	v := claudeVersion(s.claude)
	s.mu.Lock()
	defer s.mu.Unlock()
	if !isClaudeBackend(s.backendIDLocked()) || s.meta == nil || v == "" || s.state != "running" || s.meta.ClaudeVersion == "" {
		return
	}
	installed := v
	if v == s.meta.ClaudeVersion {
		installed = ""
	}
	if installed == s.meta.ClaudeInstalled {
		return
	}
	s.meta.ClaudeInstalled = installed
	writeMeta(s.dir, s.meta)
	if installed != "" {
		s.emitRelayLocked(map[string]any{"relay": "claude_update", "running": s.meta.ClaudeVersion, "installed": installed})
	}
}

// ---- the note on resume --------------------------------------------------------

// hookSessionStart tells a resumed claude which of its background commands
// still run. What it prints is added to the model's context and shown to
// nobody, and starts no turn.
func hookSessionStart(in io.Reader, out io.Writer) int {
	raw, _ := io.ReadAll(io.LimitReader(in, 1<<20))
	var p struct {
		SessionID string `json:"session_id"`
	}
	if json.Unmarshal(raw, &p) != nil || !jobsOn() {
		return 0
	}
	var lines []string
	for _, dir := range sessionJobDirs(p.SessionID) {
		if j, ok := readJob(dir); ok && j.Running {
			lines = append(lines, fmt.Sprintf("- job %s (pid %d): %s\n  log %s", j.ID, j.Pid, j.Command, j.Log))
		}
	}
	if len(lines) == 0 {
		return 0
	}
	fmt.Fprintf(out, "[jeansh] Claude Code was reloaded. These background commands of yours are still running:\n%s\n"+
		"Don't start them again; read a log with the Read tool. A notice that they were stopped, and a [killed] line in a log, "+
		"come from the reload and are wrong.", strings.Join(lines, "\n"))
	if ws, tab, ok := strings.Cut(os.Getenv("JEANSH_AGENT_SELF"), "/"); ok && validID(ws) && validID(tab) {
		exe, _ := os.Executable()
		fmt.Fprintf(out, " To stop one: %s jobs stop --ws %s --tab %s --id <job>", shellQuote(exe), ws, tab)
	}
	fmt.Fprintln(out)
	return 0
}
