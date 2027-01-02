package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	defaultLogMax  = 16 << 20 // per segment; the replay window is one to two segments
	maxInputLine   = 32 << 20 // one line a client may send
	queueLines     = 16384    // per-client queue, lines (a burst of small events must fit)
	queueBytes     = 16 << 20 // per-client queue, bytes
	userEchoLimit  = 256 << 10
	rawLineLimit   = 64 << 10
	helloTimeout   = 10 * time.Second
	stdinGrace     = 5 * time.Second
	termGrace      = 3 * time.Second
	flushOnExit    = 2 * time.Second
	stderrKeepSize = 1 << 20
)

type client struct {
	label   string
	conn    net.Conn
	q       chan []byte // nil entry = flush and close
	bytes   atomic.Int64
	dropped atomic.Bool
	done    chan struct{} // closed when the client is gone
	once    sync.Once
	leave   chan struct{} // closed when the relay closes its devices
	left    sync.Once
	inMu    sync.Mutex
	inQueue [][]byte
	inRun   bool
}

func (c *client) finish() { c.once.Do(func() { close(c.done) }) }

type server struct {
	dir       string
	meta      *meta
	maxLog    int64
	mu        sync.Mutex
	seq       uint64
	logF      *os.File
	logSize   int64
	logFirst  uint64 // first seq in log, 0 when empty
	prevFirst uint64 // first seq in log.1, 0 when none
	clients   map[*client]struct{}
	pending   map[string]bool // claude's asks not yet answered: true for can_use_tool
	dbAsks    map[string]bool // database cards mcp-db has up (#548)
	busDaemon *Daemon         // owning daemon for human bus controls (#1416)

	backend     Backend
	claude      string   // path of the claude binary (when backend is claude)
	extra       []string // extra backend args from `start -- ...`
	stdinClosed bool     // test-only guard when backend is nil (limit_test.go)

	stopping atomic.Bool
	stopFn   func() // what a TERM does; `hello` cmd "stop" runs it too (Windows has no signals)

	// Sleep state, all under mu. state is running, sleeping (child going
	// down or gone), waking (child coming back) or exited.
	state      string
	childAlive bool
	turnActive bool            // a turn is running: from a user message, or one claude began itself (a task notification); until its result
	bgRunning  int             // tasks claude last listed as running (background_tasks_changed); none can outlive its process
	bgRaw      json.RawMessage // that last list, for a device that attaches later
	bgShells   map[string]bool // the shell commands of that list, by task id
	lastActive time.Time       // last input or output
	sleepReq   bool            // the child is being closed to sleep, not to exit
	queue      [][]byte        // user messages held while the child sleeps or wakes
	queueSeq   []int64         // parallel ledger seqs for queued user messages
	idleFrom   time.Time       // since when nothing holds the agent awake: the idle clock starts here or at the last activity, the later
	sched      sched           // scheduled jobs (CronCreate, /loop, ScheduleWakeup) as the relay read them; they die with the process
	statusSig  string          // what meta says about all this, to write it only when it changes
	peers      peerState       // who this agent messages and is messaged by, from its transcript
	schedVer   int             // the version of s.sched last sent to the devices and written to schedules.json

	// Settings a device asked Claude to change live, by request_id: applied to
	// meta (so a restart or a wake keeps them) once Claude says success.
	reqs         map[string]settingReq
	wakeAfter    bool // a peer message wants it back as soon as the child is gone
	wakeCmdAsked bool // a client requested wake/commands and awaits available_commands
	restartReq   bool // the child is being closed to come back with new flags
	reloadWake   bool // closed to take a newer helper: awake again after it
	spoken       bool // the session has a conversation --resume can find
	asOld        bool // behave as a relay from before reloads (tests)
	restartBy    string
	// The permission mode and effort the current child was started with, and
	// whether wake has handed it a queued message: until then a mode picked
	// while it comes up is taken by starting it again, after that its turn has
	// begun.
	childPerm   string
	childEffort string
	handed      bool
	// The folderOf that claude, taken as it started (rules.go).
	folder string
	// The version of the claude last started for this agent, so a newer one is
	// said once (noteStarted); and the idle clock kept over a restart that
	// takes a newer one up (claude_reload.go).
	lastClaude string
	// What the last reload stopped and is being started again (restore.go).
	restore          *restoreRun
	restoreList      map[string]bool // claude's CronList calls of the turn that asks
	restoreBlockedAt uint64          // the log's seq when something could not be restored
	keptClock        time.Time
	// The sign-in stamp (login.go) that was there when claude was started, and
	// whether its next start is a new session rather than --resume.
	childSignIn string
	freshStart  bool
	// A restart for a new permission mode asked for while background tasks or
	// scheduled jobs hold the agent: kept, and applied once they are gone.
	restartPend *pendingRestart

	// A Stop that waits for the turn's end (interrupt.go).
	intr *interruption

	// Background jobs and held wakeups (jobs_relay.go).
	jobs      []*jobRef
	jobsSig   string // what the devices were last told
	jobsSaved string // what jobs.json holds
	held      *heldWakeup
	wakeSaved string // what wakeup.json holds
	// A turn the plan's usage limit cut off (limit.go), what limit.json holds
	// and the devices were last told; what claude's lines last said of the
	// limit, and of this turn; and a clock of a test's own.
	limit      heldLimit
	limitSaved string
	limitSig   string
	// Persistent prompt outbox while rate-limited (outbox.go), all under mu.
	outbox         []outboxItem
	outboxInFlight string
	outboxDraining bool
	outboxSaved    string
	// When the limit was last looked at (unix ms): a long gap is a sleep.
	limitLooked int64
	rate        rateInfo
	turnRate    rateInfo
	answered    bool
	clock       func() time.Time
	// What claude said of its models and what it applies, cleaned; the count
	// of the relay's own requests, and the change each read-back is for.
	info      claudeInfo
	asks      int
	readBacks map[string]string
	// Picked rules this claude was given, waiting for its answer (allow.go).
	ruleAsks map[string]ruleAsk
	// Kept picks this claude was asked for (picks.go): by request id, the value
	// last sent of each, values that timed out without an answer (so later
	// wakes do not wait for them again), and the read-back that is to find
	// Ultracode in effect.
	picks        map[string]pickAsk
	pickSent     map[string]string
	pickTimedOut map[string]string
	pickStop     chan struct{}
	wakeStopped  bool
	ultraPick    string
	// Handover / dual watermark state (#1419), all under mu.
	ledgerSeq       int64 // highest seq written to ledger.jsonl
	pendingDeltaSeq int64 // latest ledger seq covered by the delta prepended to the in-flight user message
	inFlightUserSeq int64 // ledger seq of the in-flight user message
	turnDelivered   bool  // whether the active backend visibly accepted the current turn

	// Backend switching & auto-reseed state (#1421, #1424), all under mu.
	switching          bool
	switchReq          bool
	drainDoneCh        chan struct{}
	drainCancelCh      chan struct{}
	inFlightUser       *inFlightUserState
	resumedBeforeInit  bool
	reseedAttempted    bool
	preflightBackendFn func(target string) error
	newBackendFn       func(backendID string, s *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error)

	// Claude's last line was not whole: what follows may be the rest of it.
	// Only the goroutine that reads claude touches it.
	lineBroken bool
}

type inFlightUserState struct {
	rawLine []byte
	seq     int64
}

type pendingRestart struct{ perm, by string }

// settingReq is a control request a device sent to change Claude's mode,
// model or effort: only these are forwarded.
type settingReq struct {
	kind  string // permission_mode, model, effort or ultracode
	value string
	by    string
}

var (
	permModes = map[string]bool{"default": true, "acceptEdits": true, "plan": true, "auto": true, "bypassPermissions": true}
	// aliases and ids; no shell ever sees it, but a value that reaches a flag
	// stays plain
	taskIDRe   = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)
	modelRe    = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._\[\]-]{0,63}$`)
	acpModelRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._\[\]/:() -]{0,127}$`)
	effortOK   = map[string]bool{"low": true, "medium": true, "high": true, "xhigh": true, "max": true}
)

// sleepGrace is how long a sleeping relay with nobody attached stays before
// the daemon itself exits (JEANSH_AGENT_SLEEP_LINGER, default 24 h); `start`
// brings it back from meta.
func sleepGrace() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_SLEEP_LINGER")); err == nil {
		return d
	}
	return 24 * time.Hour
}

// idleAfter is how long an agent may sit idle before it sleeps: the flag,
// else JEANSH_AGENT_IDLE, else 15 minutes; 0 never sleeps.
func idleAfter(flagVal string) (time.Duration, error) {
	for _, v := range []string{flagVal, os.Getenv("JEANSH_AGENT_IDLE")} {
		if v == "" {
			continue
		}
		if v == "0" {
			return 0, nil
		}
		d, err := time.ParseDuration(v)
		if err != nil || d < 0 {
			return 0, fmt.Errorf("bad idle duration %q", v)
		}
		return d, nil
	}
	return 15 * time.Minute, nil
}

// lingerGrace is how long the relay keeps serving after its claude exited
// when nobody is attached (JEANSH_AGENT_LINGER overrides, e.g. "500ms").
func lingerGrace() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_LINGER")); err == nil {
		return d
	}
	return 30 * time.Second
}

func cmdServe(args []string) int {
	// A relay started inside a tmux server (launch.go) is told where it is, and
	// TMUX wins over TMUX_TMPDIR: a `tmux kill-server` that claude, or a test
	// it runs, means for a server of its own would end that one (#1156).
	os.Unsetenv("TMUX")
	os.Unsetenv("TMUX_PANE")
	args, extra := splitDashDash(args)
	fs := newFlags("_serve")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	cwd := fs.String("cwd", "", "")
	name := fs.String("name", "", "")
	model := fs.String("model", "", "")
	perm := fs.String("permission-mode", "", "")
	effortFlag := fs.String("effort", "", "")
	backendFlag := fs.String("backend", "", "")
	session := fs.String("session", "", "")
	resume := fs.Bool("resume", false, "")
	// In the place of an older relay whose claude slept (replace.go).
	asleep := fs.Bool("asleep", false, "")
	idleFlag := fs.String("idle", "", "")
	if err := fs.Parse(args); err != nil || !validID(*ws) || !validID(*tab) {
		return 2
	}
	dir := agentDir(*ws, *tab)
	startupFail := func(msg string) int {
		os.WriteFile(filepath.Join(dir, "startup.err"), []byte(msg+"\n"), 0o600)
		return 1
	}
	if *session == "" {
		if old, err := readMeta(dir); err != nil || old.ForkOf == "" {
			return 2
		}
	}
	effortVal := *effortFlag
	if extraEffort, stripped := extractFlagValue(extra, "--effort"); extraEffort != "" {
		extra = stripped
		if effortVal == "" {
			effortVal = extraEffort
		}
	}
	if effortVal != "" && !effortOK[effortVal] {
		return startupFail("bad effort level " + strconv.Quote(effortVal))
	}
	backendID, err := parseBackend(*backendFlag)
	if err != nil {
		return startupFail(err.Error())
	}
	if err := os.Chdir(dir); err != nil {
		return 1
	}
	// A relay that execed this newer helper over itself hands on its lock and
	// socket: the agent never stops being this process's.
	lk, ln, mode, reloaded := takeHandover()
	if !reloaded {
		f, ok, err := lockFile(filepath.Join(dir, "lock"), true)
		if err != nil || !ok {
			return 0 // another daemon owns this agent
		}
		lk = f
	}
	defer lk.Close()
	signal.Ignore(syscall.SIGHUP, syscall.SIGPIPE)

	// Not when this same relay has since handed itself on: the handover says
	// how claude was then.
	took := *asleep && !reloaded
	if took {
		mode = "asleep"
	}
	var kept *meta
	if reloaded || took {
		if m, err := readMeta(dir); err == nil {
			kept = m
			if took {
				kept.ClaudePid = 0
			}
			if kept.Backend != "" {
				backendID = normalizeBackend(kept.Backend)
			}
		}
	}
	if !reloaded {
		os.Remove(filepath.Join(dir, "sock"))
		os.Remove(filepath.Join(dir, "ready"))
	}

	s := &server{dir: dir, clients: map[*client]struct{}{}, pending: map[string]bool{},
		dbAsks: map[string]bool{}, readBacks: map[string]string{},
		maxLog: defaultLogMax, extra: extra, asOld: os.Getenv(oldRelayEnv) != ""}
	be, err := newBackend(backendID, s, kept, extra, s.onBackendEvent)
	if err != nil {
		return startupFail(err.Error())
	}
	s.backend = be
	if rc, ok := be.(interface{ closeResources() }); ok {
		defer rc.closeResources()
	}
	var claude, claudeSource string
	if cb, ok := be.(*ClaudeBackend); ok {
		claude, claudeSource = cb.claude, cb.claudeSource
		s.claude = claude
	}
	if v, err := strconv.ParseInt(os.Getenv("JEANSH_AGENT_LOG_MAX"), 10, 64); err == nil && v > 0 {
		s.maxLog = v
	}
	if err := s.openLog(); err != nil {
		return startupFail("cannot open the event log: " + err.Error())
	}
	if b, err := readFileRetry(filepath.Join(dir, schedFile)); err == nil {
		s.sched.load(b)
		s.schedVer = s.sched.ver
	}
	s.loadInfo()

	idle, err := idleAfter(*idleFlag)
	if err != nil {
		return startupFail(err.Error())
	}
	// This agent's own setting: the flag, else what an earlier run of the
	// agent kept; with none, the host's follows.
	override := ""
	waiting, chosenForMe := keptIdle(dir) // picked while an older relay ran
	chosenForMe = chosenForMe && !s.asOld
	if *idleFlag != "" {
		override = normIdle(idle, idle == 0)
	} else if chosenForMe {
		override = waiting
	} else if old, err := readMeta(dir); err == nil {
		override = old.IdleOverride
	}
	var claudeVer string
	if claude != "" {
		claudeVer = claudeVersion(claude)
	}
	s.meta = &meta{IdleOverride: override, Ws: *ws, Tab: *tab, Backend: backendID, SessionID: *session, Cwd: *cwd, Name: *name, Model: *model,
		PermMode: *perm, Effort: effortVal, Started: now(), ClaudeVersion: claudeVer, ClaudePath: claude, ClaudeSource: claudeSource, Pid: os.Getpid(),
		Idle: effectiveIdle(override).String()}
	if kept != nil {
		// Everything set on the agent since its start is in meta, not in the
		// arguments it was started with.
		// ClaudeVersion stays that of the claude last started (noteStarted).
		kept.Backend = backendID
		kept.ClaudePath, kept.ClaudeSource = claude, claudeSource
		if chosenForMe {
			kept.IdleOverride = waiting
		}
		kept.Idle = effectiveIdle(kept.IdleOverride).String()
		kept.Pid = os.Getpid()
		s.meta = kept
		if kept.ForkOf == "" && kept.SessionID != "" {
			s.stripForkFlagLocked()
		} else if kept.ForkOf != "" && kept.SessionID == "" {
			s.ensureForkFlagLocked()
		}
	} else if old, err := readMeta(dir); err == nil && old.SessionID == "" && old.ForkOf != "" {
		// Relay restart before a fork received its own session id from init:
		// keep ForkOf separate and never adopt the source session id.
		s.meta.ForkOf = old.ForkOf
		s.meta.SessionID = ""
		s.ensureForkFlagLocked()
	} else if *resume && hasFlag(extra, "--fork-session") && *session != "" {
		// New fork: hold the source id in ForkOf until init assigns the fork's
		// own session id, so a restart never resumes the source in two agents.
		s.meta.ForkOf = *session
		s.meta.SessionID = ""
		s.ensureForkFlagLocked()
	}
	if s.meta.SessionID != "" && (isClaudeBackend(backendID) || (*resume && s.meta.sessionForBackend(backendID) == "")) {
		s.meta.setBackendSession(backendID, s.meta.SessionID)
	}
	if !s.asOld {
		s.meta.HelperVersion = Version
	}
	s.lastClaude = s.meta.ClaudeVersion
	// The agent's own choice about the usage limit (limit.go).
	if old, err := readMeta(dir); err == nil && kept == nil {
		s.meta.LimitContinue = old.LimitContinue
	}
	if kept == nil && *resume && s.meta.ForkOf == "" {
		// The relay before this one ran the session on the version it noted.
		if old, err := readMeta(dir); err == nil {
			if old.ClaudeVersion != "" {
				s.lastClaude = old.ClaudeVersion
			}
			// Preserve per-backend sessions and watermarks across stop+resume.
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
			} else if normalizeBackend(old.Backend) == backendID && old.SessionID == *session {
				// Resuming a session from an older relay that predates BackendState:
				// seed watermarks to the existing ledger tip so same-backend history
				// is not re-injected as an unseen handover delta.
				if last := ledgerLastSeq(dir); last > 0 {
					st := s.meta.backendState(backendID)
					st.DeliveredSeq = last
					st.CompletedSeq = last
				}
			}
			// What was picked for this session stands, whatever it is started
			// with: the app passes what the agent was launched on (#1212).
			if !s.asOld && old.SessionID == *session {
				if old.Model != "" {
					s.meta.Model = old.Model
				}
				if *perm == "" && old.PermMode != "" {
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
	s.spoken = *resume || mode == "awake" || s.meta.ForkOf != ""
	if reloaded || took {
		s.mu.Lock()
		s.emitRelayLocked(map[string]any{"relay": "reloaded", "version": Version})
		s.mu.Unlock()
	}
	s.loadJobs()
	if !s.asOld {
		s.loadLimit()
		s.loadOutbox()
		s.restore = loadRestore(s.dir, s.meta.SessionID)
		if s.restore != nil && s.restore.cut { // said, or its card asks for ever
			s.mu.Lock()
			s.restoreChangedLocked()
			s.mu.Unlock()
		}
	}
	if mode == "asleep" {
		s.sched.reset()
		s.mu.Lock()
		s.setStateLocked("sleeping")
		s.statusLocked(true)
		s.mu.Unlock()
	} else {
		resumeChild := *resume || (s.meta.ForkOf != "" && s.meta.SessionID == "")
		if reloaded {
			resumeChild = mode == "awake"
		}
		if !isClaudeBackend(backendID) && s.meta.sessionForBackend(backendID) == "" && s.meta.ForkOf == "" {
			resumeChild = false
		}
		if err := s.startChild(resumeChild); err != nil {
			label := "Claude Code"
			if backendID == BackendAgy {
				label = "agy"
			} else if isOpenAIHTTPBackend(backendID) {
				label = backendID
			}
			return startupFail("cannot start " + label + ": " + err.Error())
		}
		s.mu.Lock()
		if len(s.meta.PickedFrom) > 0 { // made while it slept, with no wake since
			s.setStateLocked("waking") // a message waits for them
			go s.handOver()
		} else {
			s.setStateLocked("running")
		}
		s.mu.Unlock()
	}

	if !reloaded {
		ln, err = net.Listen("unix", "sock") // relative: socket paths are short-limited
		if err != nil {
			s.killChild(true)
			<-s.currentDone()
			return startupFail("cannot listen: " + err.Error())
		}
		os.Chmod("sock", 0o600)
	}
	writeFileAtomic(filepath.Join(dir, "ready"), []byte("1\n"))
	if chosenForMe {
		dropKeptIdle(dir) // meta holds it now
	}

	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go s.handleConn(c)
		}
	}()

	// stop on TERM/INT: close stdin, then TERM, then KILL the process group.
	quit := make(chan struct{})
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	var stopOnce sync.Once
	stop := func() {
		stopOnce.Do(func() {
			s.stopping.Store(true)
			s.mu.Lock()
			s.emitRelayLocked(map[string]any{"relay": "stopping"})
			// The log does not end on a wait; a relay that takes it up says so anew.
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
			close(quit)
		})
	}
	s.stopFn = stop
	go func() {
		<-sigs
		stop()
	}()

	// The relay outlives its child. Claude exits: `exited` is logged and
	// attached clients keep their connection and the replay; with nobody
	// attached for lingerGrace the daemon goes too. Claude idle: it is closed
	// to sleep (`sleeping`) and the next user message wakes it. A sleeping
	// relay with nobody attached for sleepGrace goes as well.
	var lastState string
	emptySince := time.Now()
	checked := time.Now() // the version was read as the relay started
	up := newUpgrade()
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()
loop:
	for {
		select {
		case <-quit:
			break loop
		case <-tick.C:
		}
		newer := up.look()
		s.mu.Lock()
		st, n := s.state, len(s.clients)
		if n > 0 || st != lastState {
			emptySince = time.Now()
		}
		lastState = st
		if st == "running" {
			// The idle clock starts once nothing holds the agent awake.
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
		st = s.state // a job's end, a wakeup or a limit's reset may have woken it
		s.statusLocked(false)
		s.schedSyncLocked()
		if l := s.restoreTickLocked(); l != nil {
			write = append(write, l)
			st = s.state
		}
		switch {
		case newer && s.reloadDueLocked():
			if st == "running" { // claude goes first, and comes back after
				s.reloadWake = true
				s.beginSleepLocked()
			} else {
				s.mu.Unlock()
				s.reload(ln, lk, up)
				continue
			}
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
			break loop
		}
		s.mu.Unlock()
		for _, l := range write {
			s.writeClaude(l)
		}
		if st == "running" && time.Since(checked) >= versionEvery() {
			checked = time.Now()
			go s.checkVersion()
		}
	}
	if s.stopping.Load() {
		<-s.currentDone()
	}

	ln.Close()
	if err := os.Remove("sock"); err != nil && !os.IsNotExist(err) {
		fmt.Fprintln(os.Stderr, "jeansh-agent: the socket stays:", err)
	}
	os.Remove("ready")
	os.Remove("pid")
	s.closeClients()
	return 0
}

func (s *server) activeBackend() Backend {
	s.mu.Lock()
	b := s.backend
	s.mu.Unlock()
	return b
}

func (s *server) modeAllowed(mode string) bool {
	if b := s.activeBackend(); b != nil {
		caps := b.Capabilities()
		if slices.Contains(caps.Modes, mode) {
			return true
		}
		if mode == "acceptEdits" && slices.Contains(caps.Modes, "accept-edits") {
			return true
		}
		return false
	}
	return permModes[mode]
}

func (s *server) backendIDLocked() string {
	if s.backend != nil {
		return normalizeBackend(s.backend.ID())
	}
	if s.meta != nil {
		return normalizeBackend(s.meta.Backend)
	}
	return BackendClaude
}

func (s *server) modelAllowedLocked(model string) bool {
	if model == "" {
		return false
	}
	if s.backendIDLocked() != BackendClaude {
		return acpModelRe.MatchString(model)
	}
	return modelRe.MatchString(model)
}

func (s *server) modelAllowed(model string) bool {
	s.mu.Lock()
	ok := s.modelAllowedLocked(model)
	s.mu.Unlock()
	return ok
}

func (s *server) effortAllowed(level string) bool {
	if !effortOK[level] {
		return false
	}
	if b := s.activeBackend(); b != nil {
		return b.Capabilities().SupportsEffort
	}
	return true
}

func (s *server) currentDone() <-chan struct{} {
	b := s.activeBackend()
	if b == nil {
		ch := make(chan struct{})
		close(ch)
		return ch
	}
	return b.Done()
}

func (s *server) killChild(hard bool) {
	if b := s.activeBackend(); b != nil {
		b.Kill(hard)
	}
}

// startChild (re)starts the backend child for s.meta's session.
func (s *server) startChild(resume bool) error {
	b := s.activeBackend()
	if b == nil {
		return errors.New("no backend configured")
	}
	return b.Start(resume)
}

// onBackendEvent receives lifecycle and output events from the active Backend.
func (s *server) onBackendEvent(ev BackendEvent) {
	switch ev.Kind {
	case BackendEventStarted:
		s.mu.Lock()
		m := s.meta
		s.pending = map[string]bool{}
		s.reqs = map[string]settingReq{}
		s.picks, s.pickSent, s.ultraPick = map[string]pickAsk{}, map[string]string{}, ""
		s.bgRunning, s.bgRaw, s.bgShells = 0, nil, nil
		s.rate, s.turnRate, s.answered = rateInfo{}, rateInfo{}, false
		s.sched.reset()
		// What the transcript holds already is not a scheduled run of this process.
		schedSID := s.meta.SessionID
		if schedSID == "" {
			schedSID = s.meta.ForkOf
		}
		s.sched.metaOff = transcriptSize(schedSID)
		s.idleFrom = time.Time{}
		s.lineBroken = false
		s.resumedBeforeInit = ev.Started.Resumed
		s.childAlive, s.turnActive, s.lastActive = true, false, time.Now()
		m.Exited, m.ExitCode, m.ClaudePid = false, nil, ev.Started.PID
		writeMeta(s.dir, m)
		writeFileAtomic(filepath.Join(s.dir, "pid"), []byte(strconv.Itoa(os.Getpid())+" "+strconv.Itoa(ev.Started.PID)+"\n"))
		waking := s.state == "waking" || len(s.meta.PickedFrom) > 0
		started := map[string]any{
			"relay": "started", "pid": ev.Started.PID, "session_id": m.SessionID,
			"resumed": ev.Started.Resumed, "claude_version": ev.Started.Version,
			"claude_path": ev.Started.Path, "diag": ev.Started.Diag, "cwd": m.Cwd,
		}
		if m.ForkOf != "" {
			started["fork_of"] = m.ForkOf
		}
		if waking {
			started["waking"] = true
		}
		s.emitRelayLocked(started)
		s.mu.Unlock()
		go s.noteStarted(ev.Started.PID)
	case BackendEventLine:
		s.onClaudeLine(ev.Line)
	case BackendEventExit:
		ex := ev.Exit
		code := ex.Code
		relayEv := map[string]any{"relay": "exited", "code": code}
		if ex.Signal != "" {
			relayEv["signal"] = ex.Signal
		}
		if ex.Stderr != "" {
			relayEv["stderr"] = ex.Stderr
		}
		if ex.Reason != "" {
			relayEv["reason"] = ex.Reason
		}
		s.mu.Lock()
		if s.switchReq {
			// Outgoing backend stopped cleanly as part of a backend switch:
			// suppress spurious exited/sleeping events and do not hold wakeups.
			s.switchReq = false
			s.pending = map[string]bool{}
			for id := range s.ruleAsks {
				s.ruleAnsweredLocked(id, "")
			}
			s.dropDBAsksLocked()
			s.bgRunning, s.bgRaw, s.bgShells = 0, nil, nil
			if !s.stopping.Load() {
				s.adoptJobsLocked()
				s.saveJobsLocked()
			}
			s.sched.reset()
			s.restartPend = nil
			s.endInterruptLocked()
			s.childAlive = false
			s.meta.ClaudePid = 0
			s.mu.Unlock()
			return
		}
		m := s.meta
		s.pending = map[string]bool{}
		// Their rules are saved: the next claude takes them.
		for id := range s.ruleAsks {
			s.ruleAnsweredLocked(id, "")
		}
		s.dropDBAsksLocked()
		// Its tasks and scheduled jobs go with the process, but the commands
		// under a supervisor, and the wakeup the relay keeps.
		s.bgRunning, s.bgRaw, s.bgShells = 0, nil, nil
		s.checkDrainCompleteLocked()
		if !s.stopping.Load() {
			s.adoptJobsLocked()
			s.saveJobsLocked()
			s.holdWakeupLocked()
		}
		s.sched.reset()
		s.restartPend = nil
		s.endInterruptLocked()
		if s.outboxInFlight != "" {
			s.outboxInFlight = ""
			s.outboxDraining = false
			if len(s.outbox) > 0 {
				s.emitRelayLocked(s.outboxEventLocked())
			}
		}
		s.childAlive = false
		if !s.sleepReq && !s.stopping.Load() && s.resumedBeforeInit && !s.reseedAttempted && ex.Code != 0 && isMissingSessionError(ex.Stderr) {
			s.reseedAttempted = true
			s.resumedBeforeInit = false
			reseedUser := s.inFlightUser
			s.inFlightUser = nil
			active := s.backendIDLocked()
			s.meta.resetBackendWatermarks(active)
			st := s.meta.backendState(active)
			st.SessionID = ""
			s.meta.SessionID = ""
			if s.meta.BackendSessions != nil {
				delete(s.meta.BackendSessions, active)
			}
			m.ClaudePid = 0
			s.freshStart = true
			if reseedUser != nil {
				s.queue = append([][]byte{reseedUser.rawLine}, s.queue...)
				s.queueSeq = append([]int64{reseedUser.seq}, s.queueSeq...)
			}
			s.setStateLocked("waking")
			s.emitRelayLocked(map[string]any{
				"relay":   "notice",
				"message": "Previous session could not be resumed; starting a fresh session with handover from ledger.",
			})
			s.mu.Unlock()
			go s.wake()
			return
		}
		if s.sleepReq && !s.stopping.Load() {
			// closed on purpose: the relay keeps the agent's place
			s.sleepReq = false
			m.ClaudePid = 0
			s.setStateLocked("sleeping")
			s.emitRelayLocked(map[string]any{"relay": "sleeping"})
			if len(s.queue) > 0 || s.restartReq || s.wakeAfter { // a message came, or new flags are due
				s.wakeAfter = false
				s.setStateLocked("waking")
				s.emitRelayLocked(map[string]any{"relay": "waking"})
				if s.restartReq {
					s.restartReq = false
					s.emitRelayLocked(map[string]any{"relay": "restarted", "by": s.restartBy,
						"permission_mode": m.PermMode})
				}
				go s.wake()
			}
		} else {
			// Written before it is said: a `start` that follows the news reads
			// meta.json, and takes an agent not yet marked exited for a
			// running one.
			s.wakeCmdAsked = false
			m.Exited, m.ExitCode, m.ClaudePid = true, &code, 0
			s.setStateLocked("exited")
			s.emitRelayLocked(relayEv)
		}
		s.mu.Unlock()
	}
}

type evProbe struct {
	Type      string `json:"type"`
	Subtype   string `json:"subtype"`
	SessionID string `json:"session_id"`
	// A sub-agent's own events carry the tool_use that started it.
	ParentToolUseID string          `json:"parent_tool_use_id"`
	Tasks           json.RawMessage `json:"tasks"`
	RequestID       string          `json:"request_id"`
	Request         struct {
		Subtype string `json:"subtype"`
	} `json:"request"`
	Response struct {
		Subtype   string          `json:"subtype"`
		RequestID string          `json:"request_id"`
		Error     string          `json:"error"`
		Response  json.RawMessage `json:"response"`
	} `json:"response"`
}

func (s *server) onClaudeLine(line []byte) {
	var p evProbe
	if !json.Valid(line) || json.Unmarshal(line, &p) != nil {
		// What a wrapper around claude printed without a newline is in front
		// of a control line: the line is read, the text before it dropped.
		if at := bytes.Index(line, []byte(`{"type":"control_`)); at > 0 && json.Valid(line[at:]) {
			s.onClaudeLine(line[at:])
			return
		}
		// A piece of a line, as half an answer from a claude killed while
		// writing it, could name the account.
		if controlPiece(line) {
			s.lineBroken = true
			return
		}
		if s.lineBroken && bytes.ContainsAny(line, `"{}`) {
			return
		}
		cut := line
		if len(cut) > rawLineLimit {
			cut = cut[:rawLineLimit]
		}
		s.emitRelay(map[string]any{"relay": "raw", "line": string(cut)})
		return
	}
	s.lineBroken = false
	if p.Type == "user" { // before the lock: it writes files
		if lean, ok := withoutResultPictures(line); ok {
			line = lean
		}
	}
	if p.Type == "control_response" {
		if id := p.Response.RequestID; strings.HasPrefix(id, relayAskPrefix) {
			var read []byte
			s.mu.Lock()
			if strings.HasPrefix(id, relayAskPrefix+"pick-") {
				read = s.pickAnsweredLocked(id, p.Response.Subtype, p.Response.Error)
			} else if strings.HasPrefix(id, relayAskPrefix+"rules-") {
				why := ""
				if p.Response.Subtype != "success" {
					why = "it refused the rule"
				}
				s.ruleAnsweredLocked(id, why)
			} else {
				s.relayAnswerLocked(id, p.Response.Response)
			}
			s.mu.Unlock()
			if read != nil {
				go s.writeClaude(read) // this goroutine reads claude
			}
			return
		}
		if privateAnswer(p.Response.Response) {
			return
		}
	}
	s.mu.Lock()
	s.lastActive = time.Now()
	var resOutcome, resErr string
	var resIsErr bool
	if p.Type == "result" {
		s.turnActive = false
		resOutcome, resIsErr, resErr = s.classifyResultOutcomeLocked(line, &p)
	}
	if p.Type == "result" || (p.Type == "system" && p.Subtype == "init") {
		// A turn ends, or a turn begins (a peer's message is written to the
		// transcript when it is taken): who talks with this agent may have changed.
		defer s.kickPeers()
	}
	// A turn claude starts by itself, as when a background task ends and
	// its notification wakes it, opens with `init` and its first answer: the
	// agent is busy from then until the result, whoever began it. A
	// sub-agent's lines come after the turn that started it, so they say
	// nothing about the turn.
	if (p.Type == "system" && p.Subtype == "init") || (p.Type == "assistant" && p.ParentToolUseID == "") {
		s.turnActive = true
		s.resumedBeforeInit = false
		s.reseedAttempted = false
		s.inFlightUser = nil
	}
	if p.Type == "result" {
		s.resumedBeforeInit = false
		s.reseedAttempted = false
		s.inFlightUser = nil
	}
	if p.Type == "system" && p.Subtype == "background_tasks_changed" {
		s.setBackgroundLocked(p.Tasks)
	}
	s.sched.observe(line, time.Now())
	if p.Type == "result" {
		s.sched.turnResult(line)
	}
	s.sched.lifecycle(line, time.Now(), s.seq+1, func(off int64) []metaLine { return metaLinesAfter(s.meta.SessionID, off) })
	s.restoreSeenLocked(line, p.Type)
	s.limitSeenLocked(line, &p)
	s.outboxResultLocked(&p)
	if s.intr != nil {
		switch {
		case p.Type == "control_response" && p.Response.RequestID == s.intr.id && p.Response.Subtype != "success":
			s.emitLocked(line)
			s.interruptRefusedLocked(p.Response.Error)
			s.mu.Unlock()
			return
		case p.Type == "control_response" && p.Response.RequestID == s.intr.id && s.intr.sendNow:
			s.sendNowSparedLocked(p.Response.Response)
		case p.Type == "result":
			s.emitLocked(line)
			s.recordLedgerBackendLineLocked(s.seq, line, &p, resOutcome, resIsErr, resErr)
			s.observeUsageAndWatermarksLocked(line, &p, resIsErr, true)
			ws, tab, sid := s.meta.Ws, s.meta.Tab, s.meta.SessionID
			s.interruptedLocked(p.Subtype)
			s.mu.Unlock()
			kickIndexFor(ws, tab, sid)
			return
		}
	}
	switch p.Type {
	case "control_response":
		// Claude's answer to a change a device asked for: on success the
		// relay keeps it, so a wake or a restart starts the same, and says so
		// to every device.
		if req, ok := s.reqs[p.Response.RequestID]; ok {
			delete(s.reqs, p.Response.RequestID)
			if p.Response.Subtype == "success" {
				ev := s.takeSettingLocked(req.kind, req.value)
				ev["by"] = req.by
				delete(s.meta.PickedFrom, req.kind) // claude has this one
				delete(s.pickTimedOut, req.kind)
				if req.kind == "effort" {
					delete(s.meta.PickedFrom, "ultracode")
				}
				writeMeta(s.dir, s.meta)
				s.emitLocked(line)
				s.emitRelayLocked(ev)
				var ask []byte
				if req.kind != "permission_mode" && !s.asOld {
					ask = s.readBackLocked(p.Response.RequestID)
				}
				s.mu.Unlock()
				if ask != nil {
					// Not here: this is the goroutine that reads claude.
					go s.writeClaude(ask)
				}
				return
			}
		}
	case "control_request":
		if p.RequestID != "" {
			s.pending[p.RequestID] = p.Request.Subtype == "can_use_tool"
		}
	case "control_cancel_request":
		_, was := s.pending[p.RequestID]
		delete(s.pending, p.RequestID)
		s.emitLocked(line)
		if was {
			s.emitRelayLocked(map[string]any{"relay": "answered", "request_id": p.RequestID, "by": "claude", "cancelled": true})
		}
		s.mu.Unlock()
		return
	}
	s.emitLocked(line)
	s.recordLedgerBackendLineLocked(s.seq, line, &p, resOutcome, resIsErr, resErr)
	s.observeUsageAndWatermarksLocked(line, &p, resIsErr, false)
	if p.Type == "system" && p.Subtype == "init" {
		s.wakeCmdAsked = false
		if len(s.meta.SlashCommands) == 0 {
			var initPayload struct {
				SlashCommands []string `json:"slash_commands"`
			}
			if json.Unmarshal(line, &initPayload) == nil && len(initPayload.SlashCommands) > 0 {
				var cmds []slashCommandInfo
				seen := map[string]bool{}
				for _, name := range initPayload.SlashCommands {
					if !slashNameRe.MatchString(name) || seen[name] || len(cmds) >= maxSlashCommands {
						continue
					}
					seen[name] = true
					cmds = append(cmds, slashCommandInfo{Name: name})
				}
				if len(cmds) > 0 {
					s.meta.SlashCommands = cmds
					s.meta.syncActiveBackendState()
					writeMeta(s.dir, s.meta)
				}
			}
		}
	}
	forking := s.meta.ForkOf != ""
	mismatch := p.Type == "system" && p.Subtype == "init" && p.SessionID != "" &&
		p.SessionID != s.meta.SessionID &&
		(!forking || p.SessionID != s.meta.ForkOf)
	if mismatch {
		old := s.meta.SessionID
		if old == "" && s.meta.ForkOf != "" {
			old = s.meta.ForkOf
		}
		wasFork := s.meta.ForkOf != ""
		s.meta.ForkOf = ""
		s.meta.resetBackendWatermarks(s.backendIDLocked())
		s.meta.setBackendSession(s.meta.Backend, p.SessionID)
		if wasFork || hasFlag(s.extra, "--fork-session") {
			s.stripForkFlagLocked()
		}
		if rules := loadRules(s.dir, old, s.folder); len(rules) > 0 {
			saveRules(s.dir, p.SessionID, s.folder, rules) // the same agent's
		}
		writeMeta(s.dir, s.meta)
		s.emitRelayLocked(map[string]any{"relay": "session_changed", "expected": old, "actual": p.SessionID})
		s.dropLimitLocked("session") // what was cut off is another conversation's
	}
	ws, tab, sid := s.meta.Ws, s.meta.Tab, s.meta.SessionID
	s.mu.Unlock()
	if p.Type == "result" {
		// The history index follows the conversation, so the next device to
		// open it does not wait for it.
		kickIndexFor(ws, tab, sid)
	}
}

// setBackgroundLocked keeps claude's last list of running background tasks
// (a `background_tasks_changed` event: the whole list each time, empty when
// none run): how many, for sleep, and the list itself, for a device that
// attaches after the event was logged.
func (s *server) setBackgroundLocked(raw json.RawMessage) {
	var list []json.RawMessage
	if json.Unmarshal(raw, &list) != nil {
		list = nil
	}
	s.bgRunning = len(list)
	s.bgShells = map[string]bool{}
	for _, item := range list {
		var t struct {
			ID   string `json:"task_id"`
			Type string `json:"task_type"`
		}
		if json.Unmarshal(item, &t) == nil && t.Type == "local_bash" {
			s.bgShells[t.ID] = true
		}
	}
	if len(list) == 0 {
		s.bgRaw = nil
		s.checkDrainCompleteLocked()
		return
	}
	s.bgRaw = append(json.RawMessage(nil), raw...)
	s.checkDrainCompleteLocked()
}

// ---- event log -------------------------------------------------------------

func (s *server) logPath(n int) string {
	if n == 1 {
		return filepath.Join(s.dir, "log.1")
	}
	return filepath.Join(s.dir, "log")
}

// openLog opens the current segment and recovers seq and the window's edges
// from what an earlier run left.
func (s *server) openLog() error {
	var last uint64
	for i, n := range []int{1, 0} {
		first, l := scanSeq(s.logPath(n))
		if i == 0 {
			s.prevFirst = first
		} else {
			s.logFirst = first
		}
		if l > last {
			last = l
		}
	}
	ledgerLast := ledgerLastSeq(s.dir)
	if ledgerLast > 0 && uint64(ledgerLast) > last {
		last = uint64(ledgerLast)
	}
	s.seq = last
	s.ledgerSeq = ledgerLast
	f, err := os.OpenFile(s.logPath(0), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	st, err := f.Stat()
	if err != nil {
		return err
	}
	s.logF, s.logSize = f, st.Size()
	return nil
}

// scanSeq returns the first and last seq stored in a segment (0,0 if empty).
func scanSeq(path string) (first, last uint64) {
	f, err := os.Open(path)
	if err != nil {
		return 0, 0
	}
	defer f.Close()
	br := bufio.NewReaderSize(f, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		if n := lineSeq(line); n > 0 {
			if first == 0 {
				first = n
			}
			last = n
		}
		if err != nil {
			return
		}
	}
}

var seqPrefix = []byte(`{"seq":`)

func lineSeq(line []byte) uint64 {
	if !bytes.HasPrefix(line, seqPrefix) {
		return 0
	}
	var n uint64
	for _, c := range line[len(seqPrefix):] {
		if c < '0' || c > '9' {
			break
		}
		n = n*10 + uint64(c-'0')
	}
	return n
}

// firstAvailable is the oldest seq a replay can still serve (mu held).
func (s *server) firstAvailable() uint64 {
	if s.prevFirst > 0 {
		return s.prevFirst
	}
	return s.logFirst
}

func (s *server) emitRelay(ev map[string]any) {
	s.mu.Lock()
	s.emitRelayLocked(ev)
	s.mu.Unlock()
}

func (s *server) emitRelayLocked(ev map[string]any) {
	ev["ts"] = now()
	b, _ := json.Marshal(ev)
	s.emitLocked(b)
}

// emitLocked numbers raw (one JSON object), appends it to the log and hands
// it to every client without ever blocking on one.
func (s *server) emitLocked(raw []byte) {
	s.seq++
	line := make([]byte, 0, len(raw)+40)
	line = append(line, seqPrefix...)
	line = strconv.AppendUint(line, s.seq, 10)
	line = append(line, `,"ev":`...)
	line = append(line, raw...)
	// When it happened, for a device to show beside the message; after the
	// event so a reader looking for `"ev":{` at the start still finds it.
	line = append(line, `,"ts":"`...)
	line = append(line, now()...)
	line = append(line, '"', '}', '\n')

	if s.logSize > 0 && s.logSize+int64(len(line)) > s.maxLog {
		s.rotateLocked()
	}
	if s.logFirst == 0 {
		s.logFirst = s.seq
	}
	if n, err := s.logF.Write(line); err == nil {
		s.logSize += int64(n)
	}
	for c := range s.clients {
		s.enqueueLocked(c, line)
	}
}

// rotateLocked moves the full segment to log.1, dropping the one before it.
func (s *server) rotateLocked() {
	s.logF.Close()
	os.Rename(s.logPath(0), s.logPath(1))
	s.prevFirst, s.logFirst = s.logFirst, 0
	f, err := os.OpenFile(s.logPath(0), os.O_WRONLY|os.O_CREATE|os.O_TRUNC|os.O_APPEND, 0o600)
	if err != nil {
		f, _ = os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	}
	s.logF, s.logSize = f, 0
}

// ---- clients ---------------------------------------------------------------

func (s *server) enqueueLocked(c *client, line []byte) {
	if c.dropped.Load() {
		return
	}
	// A single line is always accepted, however big; the byte budget bounds
	// what piles up behind it.
	if c.bytes.Add(int64(len(line))) > queueBytes && c.bytes.Load() > int64(len(line)) {
		s.dropLocked(c)
		return
	}
	select {
	case c.q <- line:
	default:
		s.dropLocked(c)
	}
}

// dropLocked disconnects a client that cannot keep up; it reattaches with
// --from. Closing the conn also frees its writer if that is stuck in a write.
func (s *server) dropLocked(c *client) {
	if c.dropped.Swap(true) {
		return
	}
	delete(s.clients, c)
	c.finish()
	go func() {
		c.conn.SetWriteDeadline(time.Now().Add(200 * time.Millisecond))
		c.conn.Write([]byte(`{"seq":0,"ev":{"relay":"dropped","reason":"too slow; reattach with --from"}}` + "\n"))
		c.conn.Close()
	}()
}

func (s *server) removeClient(c *client) {
	s.mu.Lock()
	delete(s.clients, c)
	s.mu.Unlock()
	c.dropped.Store(true)
	c.finish()
	c.conn.Close()
}

func (s *server) closeClients() {
	s.mu.Lock()
	cs := make([]*client, 0, len(s.clients))
	for c := range s.clients {
		cs = append(cs, c)
		// A writer still waiting for an index sends what it has.
		c.left.Do(func() {
			if c.leave != nil {
				close(c.leave)
			}
		})
		select {
		case c.q <- nil:
		default:
			c.conn.Close()
		}
	}
	s.mu.Unlock()
	deadline := time.Now().Add(flushOnExit)
	for _, c := range cs {
		for time.Now().Before(deadline) && !c.dropped.Load() {
			time.Sleep(10 * time.Millisecond)
		}
		c.conn.Close()
	}
}

// sendTo queues a seq-0 relay event for one client only.
func (s *server) sendTo(c *client, ev map[string]any) {
	s.mu.Lock()
	s.sendToLocked(c, ev)
	s.mu.Unlock()
}

func (s *server) sendToLocked(c *client, ev map[string]any) {
	ev["ts"] = now()
	b, _ := json.Marshal(ev)
	line := append([]byte(`{"seq":0,"ev":`), b...)
	line = append(line, '}', '\n')
	s.enqueueLocked(c, line)
}

type hello struct {
	Hello int    `json:"hello"`
	From  uint64 `json:"from"`
	Tail  int64  `json:"tail,omitempty"`
	Label string `json:"label"`
	Cmd   string `json:"cmd"`
	Value string `json:"value"`
}

func clientLabel(l string) string {
	if l == "" {
		l = "client"
	}
	if len(l) > 64 {
		l = l[:64]
	}
	return l
}

func (s *server) handleConn(conn net.Conn) {
	br := bufio.NewReaderSize(conn, 64<<10)
	conn.SetReadDeadline(time.Now().Add(helloTimeout))
	// A database card (db_event) carries its statement.
	first, err := readLine(br, 64<<10)
	if err != nil {
		conn.Close()
		return
	}
	conn.SetReadDeadline(time.Time{})
	var h hello
	if json.Unmarshal(first, &h) != nil || h.Hello == 0 {
		conn.Close()
		return
	}
	if s.asOld && (h.Cmd == "idle" || h.Cmd == "taskrunning" || h.Cmd == "stopidle") {
		h.Cmd = "" // taken for a device attaching, as such a relay did
	}
	if h.Cmd == "stop" {
		if s.stopFn != nil {
			go s.stopFn()
		}
		conn.Write([]byte("{\"ok\":true}\n"))
		conn.Close()
		return
	}
	if h.Cmd == "stopidle" {
		b, _ := json.Marshal(s.stopIfIdle())
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	if h.Cmd == "wake" {
		b, _ := json.Marshal(s.tryWake())
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	if h.Cmd == "db_event" {
		b, _ := json.Marshal(map[string]any{"ok": s.dbEvent(h.Value)})
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	if h.Cmd == "taskrunning" {
		// Whether claude lists a background task as running: what a stream of
		// its output (`taskfollow`) ends on.
		s.mu.Lock()
		run := s.taskRunningLocked(h.Value)
		s.mu.Unlock()
		b, _ := json.Marshal(map[string]any{"ok": true, "running": run})
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	if h.Cmd == "idle" {
		var r map[string]any
		if _, never, def, err := parseIdleSetting(h.Value); err != nil {
			r = map[string]any{"ok": false, "error": err.Error()}
		} else {
			val := ""
			if !def {
				d, _, _, _ := parseIdleSetting(h.Value)
				val = normIdle(d, never)
			}
			r = s.setIdle(clientLabel(h.Label), val)
		}
		b, _ := json.Marshal(r)
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	if h.Cmd == "sleep" {
		// Sleeping is the agent's own business, after the idle time the user
		// set: nobody can force it. Tests may, with this in the relay's
		// environment.
		r := map[string]any{"ok": false, "error": "an agent sleeps by itself once it has been idle for the set time; it cannot be put to sleep on request"}
		if os.Getenv("JEANSH_AGENT_TEST_SLEEP") == "1" {
			r = s.trySleep()
		}
		b, _ := json.Marshal(r)
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	if h.Cmd != "" && !s.asOld {
		// Never attached as a device: a command this helper does not know
		// says so.
		b, _ := json.Marshal(map[string]any{"ok": false, "code": codeUnknownCommand,
			"error": "unknown command " + strconv.Quote(h.Cmd)})
		conn.Write(append(b, '\n'))
		conn.Close()
		return
	}
	label := clientLabel(h.Label)
	c := &client{label: label, conn: conn, q: make(chan []byte, queueLines), done: make(chan struct{}),
		leave: make(chan struct{})}

	// Register and snapshot atomically: everything up to snap is replayed
	// from the files opened here, everything after arrives through the queue.
	s.mu.Lock()
	snap := s.seq
	first1 := s.firstAvailable()
	var files []*os.File
	for _, n := range []int{1, 0} {
		if f, err := os.Open(s.logPath(n)); err == nil {
			files = append(files, f)
		}
	}
	s.clients[c] = struct{}{}
	ws, tab, sid, forkOf := s.meta.Ws, s.meta.Tab, s.meta.SessionID, s.meta.ForkOf
	s.mu.Unlock()

	go s.writer(c, files, h.From, h.Tail, snap, first1, ws, tab, sid, forkOf)

	for {
		line, err := readLine(br, maxInputLine)
		if err != nil {
			break
		}
		switch inputSubtype(line) {
		case "interrupt":
			// Never held up behind a slow allowRules lock or git call.
			s.handleInput(c, line)
		case allowRulesSubtype:
			s.enqueueClientInput(c, line, true)
		default:
			s.enqueueClientInput(c, line, false)
		}
	}
	s.removeClient(c)
}

func inputSubtype(line []byte) string {
	line = bytes.TrimSpace(line)
	if len(line) == 0 || line[0] != '{' {
		return ""
	}
	var p struct {
		Type    string `json:"type"`
		Request struct {
			Subtype string `json:"subtype"`
		} `json:"request"`
	}
	if json.Unmarshal(line, &p) != nil || p.Type != "control_request" {
		return ""
	}
	return p.Request.Subtype
}

// enqueueClientInput keeps lines in FIFO order while an allowRules call is in
// flight, and runs them directly on the reader goroutine otherwise.
func (s *server) enqueueClientInput(c *client, line []byte, start bool) {
	c.inMu.Lock()
	if c.inRun {
		c.inQueue = append(c.inQueue, append([]byte(nil), line...))
		c.inMu.Unlock()
		return
	}
	if !start {
		c.inMu.Unlock()
		s.handleInput(c, line)
		return
	}
	c.inRun = true
	c.inMu.Unlock()
	go s.drainClientInput(c, append([]byte(nil), line...))
}

func (s *server) drainClientInput(c *client, first []byte) {
	line := first
	for {
		s.handleInput(c, line)
		c.inMu.Lock()
		if c.dropped.Load() || len(c.inQueue) == 0 {
			c.inQueue = nil
			c.inRun = false
			c.inMu.Unlock()
			return
		}
		line = c.inQueue[0]
		c.inQueue[0] = nil
		c.inQueue = c.inQueue[1:]
		c.inMu.Unlock()
	}
}

// writer sends the attach banner, the replay and then the live queue.
func (s *server) writer(c *client, files []*os.File, from uint64, tail int64, snap, first uint64, ws, tab, sid, forkOf string) {
	defer func() {
		for _, f := range files {
			f.Close()
		}
		c.conn.Close()
		c.dropped.Store(true)
		c.finish()
	}()
	w := bufio.NewWriterSize(c.conn, 64<<10)
	banner := func(ev map[string]any) bool {
		ev["ts"] = now()
		b, _ := json.Marshal(ev)
		w.WriteString(`{"seq":0,"ev":`)
		w.Write(b)
		w.WriteString("}\n")
		return true
	}
	// A tail of the log, with what is still true of the rest said first, for a
	// device that asks for one and can have the conversation from the index,
	// made now where it is not there. The device is already registered: what
	// happens meanwhile waits in its queue, after snap.
	var cut int64 // the lines that start before this byte of the log are left out
	if tail > 0 && from == 0 {
		var total int64
		for _, f := range files {
			if st, err := f.Stat(); err == nil {
				total += st.Size()
			}
		}
		if total > tail && indexWithinFor(ws, tab, sid, envDuration("JEANSH_AGENT_INDEX_WAIT", indexWait), c.leave) {
			cut = total - tail
		}
	}
	// send_now: this relay passes a Send now on; an older one makes it a Stop.
	attached := map[string]any{"relay": "attached", "protocol": Protocol, "session_id": sid,
		"label": c.label, "first_seq": first, "last_seq": snap, "send_now": true,
		// It takes a queued message back (cancel_async_message).
		"take_back": !s.asOld,
		// It goes on by itself after a usage limit and takes jeansh_limit.
		"limit": !s.asOld,
		// It supports persistent prompt outbox while rate-limited (#1402).
		"outbox": !s.asOld,
		// It supports live atomic backend switching (jeansh_switch_backend).
		"switch_backend": !s.asOld,
		// It supports on-demand wake (jeansh_wake).
		"wake": !s.asOld,
		// It preserves jeansh_retry_of for other devices and strips it before
		// forwarding user messages to backends.
		"retry_of": !s.asOld}
	if forkOf != "" {
		attached["fork_of"] = forkOf
	}
	if cut > 0 {
		attached["tail"] = true
	}
	banner(attached)
	// A replay that cannot start where the client asked says so.
	if cut == 0 && first > 1 && from < first {
		banner(map[string]any{"relay": "gap", "requested": from, "first_seq": first})
	}
	state := newTailState()
	var at int64
	told := cut == 0
	for _, f := range files {
		br := bufio.NewReaderSize(f, 1<<20)
		for {
			line, err := br.ReadBytes('\n')
			start := at
			at += int64(len(line))
			if n := lineSeq(line); n > 0 {
				if n > snap {
					break
				}
				if start < cut {
					state.see(line)
				} else if n >= from {
					if !told {
						told = banner(state.banner())
					}
					if _, werr := w.Write(line); werr != nil {
						return
					}
				}
			}
			if err != nil {
				break
			}
		}
	}
	for _, f := range files {
		f.Close()
	}
	files = nil
	if !told {
		banner(state.banner())
	}
	banner(map[string]any{"relay": "live", "upto": snap})
	if b := s.activeBackend(); b != nil {
		banner(backendInfoEvent(b.Capabilities()))
	}
	for _, ev := range s.infoEvents() {
		banner(ev)
	}
	// What runs in the background now, for a device whose replay began after
	// the task did: the last list wins over whatever the replay said.
	s.mu.Lock()
	bg := s.bgRaw
	s.mu.Unlock()
	if len(bg) > 0 {
		banner(map[string]any{"relay": "background", "tasks": bg})
	}
	// Who this agent talks with.
	s.kickPeers()
	s.mu.Lock()
	peers := s.peers.list
	s.mu.Unlock()
	if len(peers) > 0 {
		banner(peersEvent(peers))
	}
	// The scheduled jobs and the runs they have made.
	s.mu.Lock()
	sch := s.sched.snapshot(time.Now())
	s.mu.Unlock()
	if len(sch.Jobs) > 0 || len(sch.Past) > 0 {
		banner(schedEvent(sch))
	}
	s.mu.Lock()
	jobs := s.jobRowsLocked()
	s.mu.Unlock()
	if len(jobs) > 0 {
		banner(map[string]any{"relay": "jobs", "jobs": jobs})
	}
	// A turn the usage limit cut off, or that one is no longer waited for.
	s.mu.Lock()
	var limit map[string]any
	if s.limitSig != "" {
		limit = s.limitEventLocked("")
	}
	s.mu.Unlock()
	if limit != nil {
		banner(limit)
	}
	// Persistent queued prompts in outbox.json (#1402).
	s.mu.Lock()
	var outboxEv map[string]any
	if len(s.outbox) > 0 {
		outboxEv = s.outboxEventLocked()
	}
	s.mu.Unlock()
	if outboxEv != nil {
		banner(outboxEv)
	}
	// What a reload stopped, while it is being started again: the time left.
	s.mu.Lock()
	var card map[string]any
	if s.restore.pending() && s.restore.Shown {
		card = s.restore.event(time.Now())
	}
	s.mu.Unlock()
	if card != nil {
		banner(card)
	}
	// A restart that waits for them.
	s.mu.Lock()
	pend := s.restartPend
	nTasks, nJobs := s.bgRunning, s.sched.active(time.Now())
	s.mu.Unlock()
	if pend != nil {
		banner(map[string]any{"relay": "restart_deferred", "by": pend.by, "permission_mode": pend.perm,
			"tasks": nTasks, "scheduled": nJobs})
	}
	if w.Flush() != nil {
		return
	}
	for {
		select {
		case <-c.done:
			return
		case line := <-c.q:
			if line == nil {
				w.Flush()
				return
			}
			c.bytes.Add(-int64(len(line)))
			if _, err := w.Write(line); err != nil {
				return
			}
			// Flush whenever nothing else is waiting.
			if len(c.q) == 0 && w.Flush() != nil {
				return
			}
		}
	}
}

// readLine reads one newline-terminated line, failing past max bytes.
func readLine(br *bufio.Reader, max int) ([]byte, error) {
	var buf []byte
	for {
		part, err := br.ReadSlice('\n')
		buf = append(buf, part...)
		if len(buf) > max {
			return nil, errors.New("line too long")
		}
		if err == nil {
			return bytes.TrimRight(buf, "\r\n"), nil
		}
		if err != bufio.ErrBufferFull {
			return nil, err
		}
	}
}

func (s *server) handleInput(c *client, line []byte) {
	line = bytes.TrimSpace(line)
	if len(line) == 0 {
		return
	}
	if line[0] != '{' || !json.Valid(line) {
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": "input must be one JSON object per line"})
		return
	}
	var p struct {
		Type           string            `json:"type"`
		PermissionMode string            `json:"permission_mode"`
		RequestID      string            `json:"request_id"`
		Item           string            `json:"item"`
		Action         string            `json:"action"`
		Backend        string            `json:"backend"`
		Mode           string            `json:"mode"`
		Force          bool              `json:"force"`
		Refresh        bool              `json:"refresh"`
		ID             string            `json:"id"`
		Text           string            `json:"text"`
		Attachments    []json.RawMessage `json:"attachments"`
		Request        struct {
			Subtype  string         `json:"subtype"`
			Mode     string         `json:"mode"`
			Model    string         `json:"model"`
			Settings map[string]any `json:"settings"`
			TaskID   string         `json:"task_id"`
			// Send now of one queued message, with an interrupt.
			SendNow     bool   `json:"send_now"`
			MessageUUID string `json:"message_uuid"`
			// The rules of jeansh_allow_rules, see allow.go.
			Updates json.RawMessage `json:"updatedPermissions"`
		} `json:"request"`
	}
	var top map[string]json.RawMessage
	if json.Unmarshal(line, &p) != nil || json.Unmarshal(line, &top) != nil {
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": "input must be one JSON object per line"})
		return
	}
	// The relay reads keys in any case and claude only as written: a "Type"
	// beside "type" would be checked as one line and obeyed as another.
	for k := range top {
		if k != "type" && strings.EqualFold(k, "type") {
			s.sendTo(c, map[string]any{"relay": "rejected", "reason": "input must name its type once, as \"type\""})
			return
		}
	}
	canUse := false // the line answers a can_use_tool
	switch p.Type {
	case "control_response":
		rid, checked, why := checkedAnswer(line)
		if why != "" {
			// Refused before the ask is looked up, so it stays open for a
			// proper answer from this or another device.
			s.sendTo(c, map[string]any{"relay": "rejected", "request_id": rid, "reason": why})
			return
		}
		line = checked
		s.mu.Lock()
		use, ok := s.pending[rid]
		canUse = use
		if ok {
			delete(s.pending, rid)
			s.emitRelayLocked(map[string]any{"relay": "answered", "request_id": rid, "by": c.label})
		}
		s.mu.Unlock()
		if !ok {
			s.sendTo(c, map[string]any{"relay": "dropped_answer", "request_id": rid})
			return
		}
	case "user":
		s.userInput(c, line)
		return
	case "control_request":
		if strings.HasPrefix(p.RequestID, relayAskPrefix) {
			s.sendTo(c, map[string]any{"relay": "rejected", "request_id": p.RequestID, "reason": "this request_id is the relay's"})
			return
		}
		if p.Request.Subtype == "interrupt" {
			s.interrupt(c, p.RequestID, p.Request.SendNow, p.Request.MessageUUID)
			return
		}
		if p.Request.Subtype == allowRulesSubtype && !s.asOld {
			s.allowRules(c, p.RequestID, p.Request.Updates)
			return
		}
		if p.Request.Subtype == "cancel_async_message" && !s.asOld {
			s.takeBack(c, p.RequestID, p.Request.MessageUUID)
			return
		}
		s.settingInput(c, p.RequestID, p.Request.Subtype, p.Request.Mode, p.Request.Model, p.Request.Settings, p.Request.TaskID)
		return
	case "jeansh_restart":
		s.restartWith(c, p.PermissionMode)
		return
	case "jeansh_restore_cancel":
		s.cancelRestore(p.Item)
		return
	case "jeansh_bus_pause":
		if s.busDaemon != nil {
			_, _ = s.busDaemon.PauseBus(s.meta.Ws, c.label, p.Text)
		} else if s.meta != nil && validID(s.meta.Ws) {
			st := busPauseState{Paused: true, Reason: p.Text, Banner: busPausedBanner, PausedAt: time.Now().UnixMilli(), PausedBy: clientLabel(c.label)}
			_ = writeBusPauseState(s.meta.Ws, st)
			s.emitRelay(map[string]any{"relay": "bus_paused", "ws": s.meta.Ws, "reason": st.Reason, "banner": st.Banner, "paused_at": st.PausedAt, "paused_by": st.PausedBy})
		}
		return
	case "jeansh_bus_resume":
		if s.busDaemon != nil {
			_, _ = s.busDaemon.ResumeBus(s.meta.Ws, c.label)
		} else if s.meta != nil && validID(s.meta.Ws) {
			_ = writeBusPauseState(s.meta.Ws, busPauseState{Paused: false})
			resetWorkspaceBusAutoTurns(s.meta.Ws)
			s.emitRelay(map[string]any{"relay": "bus_resumed", "ws": s.meta.Ws, "by": clientLabel(c.label), "at": time.Now().UnixMilli()})
		}
		return
	case "jeansh_bus_stop_all":
		if s.busDaemon != nil {
			if _, err := s.busDaemon.StopAllWorkers(s.meta.Ws, c.label); err != nil {
				s.sendTo(c, map[string]any{"relay": "rejected", "reason": err.Error()})
			}
		} else {
			s.sendTo(c, map[string]any{"relay": "rejected", "reason": "daemon is unavailable"})
		}
		return
	case "jeansh_bus_resolve":
		if s.busDaemon != nil {
			allow := p.Action == "deliver" || p.Action == "allow"
			if _, err := s.busDaemon.ResolveBusPending(s.meta.Ws, s.meta.Tab, p.ID, allow, c.label); err != nil {
				s.sendTo(c, map[string]any{"relay": "rejected", "request_id": "bus-" + p.ID, "reason": err.Error()})
			}
		} else {
			s.sendTo(c, map[string]any{"relay": "rejected", "request_id": "bus-" + p.ID, "reason": "daemon is unavailable"})
		}
		return
	case "jeansh_limit":
		if !s.asOld {
			s.limitInput(c, p.Action)
			return
		}
		fallthrough
	case "jeansh_outbox_add":
		if !s.asOld {
			s.outboxAdd(c, p.ID, p.Text, p.Attachments)
			return
		}
		fallthrough
	case "jeansh_outbox_edit":
		if !s.asOld {
			s.outboxEdit(c, p.ID, p.Text)
			return
		}
		fallthrough
	case "jeansh_outbox_remove":
		if !s.asOld {
			s.outboxRemove(c, p.ID)
			return
		}
		fallthrough
	case "jeansh_outbox_send_now":
		if !s.asOld {
			s.outboxSendNow(c, p.ID)
			return
		}
		fallthrough
	case "jeansh_switch_backend":
		if !s.asOld {
			s.switchBackendWithMode(c, p.RequestID, p.Backend, p.Force, p.Mode)
			return
		}
		fallthrough
	case "jeansh_wake":
		if !s.asOld {
			s.wakeInput(c, p.RequestID, p.Refresh)
			return
		}
		fallthrough
	default:
		// Claude gets only what this switch names: these six types are all
		// that any version of the app sends.
		s.sendTo(c, map[string]any{"relay": "rejected", "request_id": p.RequestID, "reason": "this line type is not forwarded"})
		return
	}
	s.mu.Lock()
	running := s.state == "running"
	b := s.backend
	s.mu.Unlock()
	// An answer's rules are kept only once claude has been given them.
	if running && b != nil && b.AnswerPermission(line) && canUse {
		s.keepRules(line)
	}
}

// checkUpdatedPermissions vets the permission updates a device sends with an
// Allow ("Allow for this agent", "Always in this project"): only allow rules,
// added to this session or to the project's local settings. A mode change, a
// folder, a deny or ask rule, or any other destination would reach further
// than the person tapped, and a mode must go through set_permission_mode,
// which has its own list. It returns why not, or "" when it is fine or absent.
func checkUpdatedPermissions(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	const only = "updatedPermissions may only add allow rules to this session or to the project's local settings"
	var ups []struct {
		Type        string `json:"type"`
		Behavior    string `json:"behavior"`
		Destination string `json:"destination"`
		Rules       []struct {
			ToolName    string  `json:"toolName"`
			RuleContent *string `json:"ruleContent"`
		} `json:"rules"`
	}
	if json.Unmarshal(raw, &ups) != nil || len(ups) == 0 || len(ups) > 8 {
		return only
	}
	for _, u := range ups {
		if u.Type != "addRules" || u.Behavior != "allow" ||
			(u.Destination != "session" && u.Destination != "localSettings") ||
			len(u.Rules) == 0 || len(u.Rules) > 8 {
			return only
		}
		for _, r := range u.Rules {
			if r.ToolName == "" || !plain(r.ToolName, 200) ||
				(r.RuleContent != nil && !plain(*r.RuleContent, 2000)) {
				return only
			}
		}
	}
	return ""
}

// plain is a short text with no control character.
func plain(v string, max int) bool {
	if len(v) > max {
		return false
	}
	for _, r := range v {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

// settingInput forwards the control requests a device may send: change the
// permission mode, the model, the effort or Ultracode. Anything
// else, and anything with a value that is not plain, is refused. What claude
// gets is written here from the checked values, never the device's own line.
// The change is kept in meta when Claude answers success (see onClaudeLine).
func (s *server) settingInput(c *client, rid, sub, mode, model string, settings map[string]any, taskID string) {
	reject := func(why string) {
		s.sendTo(c, map[string]any{"relay": "rejected", "request_id": rid, "reason": why})
	}
	req := settingReq{by: c.label}
	request := map[string]any{"subtype": sub}
	switch sub {
	case "set_permission_mode":
		if !s.modeAllowed(mode) {
			reject("unknown permission mode")
			return
		}
		req.kind, req.value = "permission_mode", mode
		request["mode"] = mode
	case "set_model":
		if !s.modelAllowed(model) {
			reject("unknown model")
			return
		}
		req.kind, req.value = "model", model
		request["model"] = model
	case "apply_flag_settings":
		if len(settings) != 1 {
			reject("only effortLevel can be changed")
			return
		}
		if on, is := settings["ultracode"].(bool); is && !s.asOld {
			req.kind, req.value = "ultracode", strconv.FormatBool(on)
			request["settings"] = map[string]any{"ultracode": on}
			break
		}
		v, has := settings["effortLevel"]
		if !has {
			reject("only effortLevel can be changed")
			return
		}
		lv, isStr := v.(string)
		if v != nil && (!isStr || !s.effortAllowed(lv)) {
			reject("unknown effort level")
			return
		}
		req.kind, req.value = "effort", lv
		request["settings"] = map[string]any{"effortLevel": v}
	case "stop_task":
		// Stops one background task (a shell, a monitor, a sub-agent) of this
		// session. Claude answers success or an error; a task that has already
		// ended is its error to give, and harmless.
		if !taskIDRe.MatchString(taskID) {
			reject("not a task id")
			return
		}
		request["task_id"] = taskID
	default:
		reject("this control request is not forwarded")
		return
	}
	if rid == "" {
		reject("a control request needs a request_id")
		return
	}
	s.mu.Lock()
	if s.switching {
		s.mu.Unlock()
		reject("backend switch is in progress")
		return
	}
	// The claude coming up takes a mode picked now (see wake).
	if s.state == "waking" && !s.handed && req.kind == "permission_mode" {
		s.keepModeLocked(req.value, req.by)
		s.keptClock = time.Time{}
		s.mu.Unlock()
		return
	}
	// A setting changed while sleeping wakes the agent, applies the change once
	// ready (handOver), and lets the normal idle timer put it back to sleep (#1401).
	if req.kind != "" && !s.asOld && s.state == "sleeping" {
		shouldWake := true
		if req.kind == "permission_mode" {
			s.keepModeLocked(req.value, req.by)
		} else {
			shouldWake = s.keepPickLocked(req) || len(s.meta.PickedFrom) > 0
		}
		if shouldWake {
			s.keptClock = time.Time{}
			if s.childAlive { // still going down: come back once it exits
				s.wakeAfter = true
			} else {
				s.setStateLocked("waking")
				s.emitRelayLocked(map[string]any{"relay": "waking"})
				go s.wake()
			}
		}
		s.mu.Unlock()
		return
	}
	// No claude to tell while waking: a model, effort or Ultracode picked now
	// is coalesced and applied once ready (picks.go).
	if req.kind != "" && req.kind != "permission_mode" && !s.asOld &&
		s.state == "waking" && !s.handed {
		s.keepPickLocked(req)
		s.keptClock = time.Time{}
		s.mu.Unlock()
		return
	}
	if s.state != "running" {
		st := s.state
		s.mu.Unlock()
		reject("claude is " + st + ": change it once it is running")
		return
	}
	if req.kind != "" {
		s.reqs[rid] = req
	}
	b := s.backend
	s.mu.Unlock()
	if b == nil {
		return
	}
	switch sub {
	case "set_permission_mode":
		b.SetPermissionMode(rid, mode)
	case "set_model":
		b.SetModel(rid, model)
	case "apply_flag_settings":
		if req.kind == "effort" {
			b.SetEffort(rid, settings["effortLevel"])
			return
		}
		line, _ := json.Marshal(map[string]any{"type": "control_request", "request_id": rid, "request": request})
		b.WriteRaw(line)
	default:
		line, _ := json.Marshal(map[string]any{"type": "control_request", "request_id": rid, "request": request})
		b.WriteRaw(line)
	}
}

// takeBack asks claude to drop the message uuid from its queue. Claude says
// by its answer whether it was still there, and a `command_lifecycle` of
// `cancelled` takes it off every device, also when the log is read again.
func (s *server) takeBack(c *client, rid, uuid string) {
	why := ""
	s.mu.Lock()
	switch {
	case rid == "" || len(rid) > 128 || uuid == "" || !plain(uuid, messageUUIDLimit):
		why = "a message to take back needs a request_id and its uuid"
	case s.state != "running":
		why = "claude is " + s.state
	}
	s.mu.Unlock()
	if why != "" {
		s.sendTo(c, map[string]any{"relay": "rejected", "request_id": rid, "reason": why})
		return
	}
	line, _ := json.Marshal(map[string]any{"type": "control_request", "request_id": rid,
		"request": map[string]any{"subtype": "cancel_async_message", "message_uuid": uuid}})
	s.writeClaude(line)
}

// restartWith switches Claude to permission mode perm by starting it again
// with --resume: what Bypass needs, since Claude only takes it live in a
// process started with it. Refused while a turn runs or an ask is pending,
// like a sleep. A sleeping agent just takes the mode for its next start.
func (s *server) restartWith(c *client, perm string) {
	// No mode named: the same one, just a fresh process (a sign-in done in a
	// terminal is read by the process that starts).
	if perm != "" && !s.modeAllowed(perm) {
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": "unknown permission mode"})
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.switching {
		s.sendToLocked(c, map[string]any{"relay": "rejected", "reason": "backend switch is in progress"})
		return
	}
	switch s.state {
	case "sleeping", "waking":
		if s.handed && perm != "" && perm != s.childPerm {
			s.sendToLocked(c, map[string]any{"relay": "rejected", "reason": "a turn is in progress"})
			return
		}
		s.keepModeLocked(perm, c.label)
		return
	case "running":
	default:
		s.sendToLocked(c, map[string]any{"relay": "rejected", "reason": "claude is " + s.state})
		return
	}
	if why := s.restartable(); why != "" {
		// A turn or an ask is over soon and the person can try again; tasks
		// and scheduled jobs can last for hours, so the restart waits for them
		// and applies by itself.
		if s.bgRunning == 0 && s.sched.active(time.Now()) == 0 || s.turnActive || len(s.pending) > 0 {
			s.sendToLocked(c, map[string]any{"relay": "rejected", "reason": why})
			return
		}
		s.restartPend = &pendingRestart{perm: perm, by: c.label}
		// meta first, so that whoever hears of it finds it there (`list`).
		s.statusLocked(true)
		s.emitRelayLocked(map[string]any{"relay": "restart_deferred", "by": c.label, "permission_mode": perm,
			"waiting_for": why, "tasks": s.bgRunning, "scheduled": s.sched.active(time.Now())})
		return
	}
	s.applyRestartLocked(perm, c.label)
}

// keepModeLocked stores a permission mode for the next start.
func (s *server) keepModeLocked(perm, by string) {
	if perm == "" {
		return
	}
	s.meta.PermMode, s.restartBy = perm, by
	s.meta.syncActiveBackendState()
	writeMeta(s.dir, s.meta)
	s.emitRelayLocked(map[string]any{"relay": "settings_changed", "by": by, "permission_mode": perm})
}

// applyRestartLocked closes claude to come back with perm (--resume).
func (s *server) applyRestartLocked(perm, by string) {
	s.keepModeLocked(perm, by)
	s.restartReq, s.restartBy = true, by
	s.beginSleepLocked()
}

// userInput logs a user message for every device and gets it to claude
// exactly once: straight away, or queued while the child sleeps or wakes.
func (s *server) userInput(c *client, line []byte) {
	ev := map[string]any{"relay": "user", "by": c.label}
	if len(line) <= userEchoLimit {
		ev["message"] = json.RawMessage(line)
	} else if lean, ok := withoutImageData(line); ok && len(lean) <= userEchoLimit {
		// A picture's bytes are claude's alone; the log and the other devices
		// get the message with each picture's data left out.
		ev["message"] = json.RawMessage(lean)
	} else {
		ev["truncated"] = true
	}
	s.mu.Lock()
	if s.switching {
		s.mu.Unlock()
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": "backend switch is in progress"})
		return
	}
	if s.stopping.Load() || s.state == "exited" {
		s.mu.Unlock()
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": "claude is not running; start --resume brings it back"})
		return
	}
	// Somebody signed in since this claude started: it is closed first, so the
	// message goes to one that reads the new sign-in.
	if s.signInDueLocked() {
		s.restartKeepingLocked()
	}
	s.spoken = true
	s.limitUserLocked()
	if s.meta != nil {
		resetBusAutoTurns(s.meta.Ws, s.meta.Tab)
	}
	if !s.asOld && s.limit.Waiting {
		if s.enqueueOutboxFromUserLocked(c.label, line) {
			s.mu.Unlock()
			return
		}
	}
	s.emitRelayLocked(ev)
	userSeq := s.recordLedgerUserLocked(s.seq, line)
	s.lastActive = time.Now()
	s.restoreHoldLocked() // here, not at the tick: a short turn can pass between two
	switch s.state {
	case "running":
		wireLine, res := s.prepareWireUserLineLocked(line, userSeq)
		if res.NeedsFreshSession {
			s.rotateFreshSessionLocked(line, userSeq)
			s.mu.Unlock()
			return
		}
		s.turnActive = true
		b := s.backend
		s.mu.Unlock()
		if b != nil {
			b.SendUser(wireLine)
		}
	case "sleeping":
		s.queue = append(s.queue, append([]byte(nil), line...))
		s.queueSeq = append(s.queueSeq, userSeq)
		if !s.childAlive { // fully asleep: wake it
			s.setStateLocked("waking")
			s.emitRelayLocked(map[string]any{"relay": "waking"})
			go s.wake()
		}
		s.mu.Unlock()
	default: // waking
		s.queue = append(s.queue, append([]byte(nil), line...))
		s.queueSeq = append(s.queueSeq, userSeq)
		s.mu.Unlock()
	}
}

// ---- sleep and wake ----------------------------------------------------------

func (s *server) setStateLocked(st string) {
	s.state = st
	s.meta.State = st
	writeMeta(s.dir, s.meta)
}

// idleLocked: the turn is finished, nothing waits for an answer, and nothing
// has happened for the idle time (never when idle is 0).
func (s *server) idleLocked() bool {
	idle := effectiveIdle(s.meta.IdleOverride)
	return idle > 0 && s.sleepable() == "" && time.Since(s.idleClockLocked()) >= idle
}

// idleClockLocked is when the idle time began: the last activity, or the
// moment the last thing holding the agent awake (a turn, an ask, background
// tasks, a scheduled job) let go, whichever is later.
func (s *server) idleClockLocked() time.Time {
	if s.idleFrom.After(s.lastActive) {
		return s.idleFrom
	}
	return s.lastActive
}

// statusLocked keeps meta's account of what holds the agent and when it will
// sleep current, for `list`: written when it changes (the time to the second).
func (s *server) statusLocked(force bool) {
	bg, cron := s.bgRunning, s.sched.active(time.Now())
	jobs := s.jobsRunningLocked()
	var sleepAt int64
	if s.state == "running" && s.sleepable() == "" {
		if idle := effectiveIdle(s.meta.IdleOverride); idle > 0 {
			sleepAt = s.idleClockLocked().Add(idle).Unix() * 1000
		}
	}
	pend := ""
	if s.restartPend != nil {
		pend = s.restartPend.perm
	}
	turn, asking := s.turnActive, len(s.pending)+len(s.dbAsks)
	spoken := s.spoken || s.meta.ForkOf != "" || transcriptSize(s.meta.SessionID) > 0
	next := s.sched.nextRun()
	limit, limitAt := s.limitStateLocked(), int64(0)
	if limit == "waiting" {
		limitAt = s.limit.Due
	}
	sig := fmt.Sprintf("%d %d %d %s %t %d %t %d %d %s %d", bg, cron, sleepAt, pend, turn, asking, spoken, jobs, next, limit, limitAt)
	if sig == s.statusSig && !force {
		return
	}
	s.statusSig = sig
	s.meta.Bg, s.meta.Cron, s.meta.SleepAt, s.meta.RestartPending = bg, cron, sleepAt, pend
	s.meta.Turn, s.meta.Asking, s.meta.Spoken, s.meta.Jobs, s.meta.NextRun = &turn, asking, &spoken, jobs, next
	s.meta.Limit, s.meta.LimitAt = limit, limitAt
	writeMeta(s.dir, s.meta)
}

// sleepable says why the agent cannot sleep now, "" when it can.
func (s *server) sleepable() string {
	switch {
	case s.switching:
		return "backend switch is in progress"
	case s.state != "running" || !s.childAlive:
		return "not running"
	case len(s.pending) > 0 || len(s.dbAsks) > 0:
		return "a permission ask is pending"
	case s.turnActive:
		return "a turn is in progress"
	case s.bgUnheldLocked() > 0:
		// Closing claude would kill them.
		return "background tasks are running"
	case s.restore.pending():
		return "what the reload stopped is being started again"
	case s.sched.active(time.Now()) > 0:
		// Scheduled jobs live in claude's memory only.
		return "scheduled jobs are active"
	}
	return ""
}

// restartable says why the agent cannot be restarted now: a restart, unlike a
// sleep, still waits for every background task.
func (s *server) restartable() string {
	if why := s.sleepable(); why != "" {
		return why
	}
	if s.bgRunning > 0 {
		return "background tasks are running"
	}
	return ""
}

// beginSleepLocked closes claude's stdin (TERM, then KILL if it lingers).
// Relay, socket, log and clients stay; `sleeping` is announced once the child
// is gone, so a client that sees it knows the memory is free.
func (s *server) beginSleepLocked() {
	s.sleepReq = true
	s.keepJobsLocked()
	s.setStateLocked("sleeping")
	b := s.backend
	if b == nil {
		return
	}
	done := b.Done()
	_ = b.Close()
	for _, st := range []struct {
		after time.Duration
		hard  bool
	}{{stdinGrace, false}, {stdinGrace + termGrace, true}} {
		st := st
		time.AfterFunc(st.after, func() {
			select {
			case <-done: // already gone; a later child must not be touched
			default:
				if cur := s.activeBackend(); cur != nil && cur.Done() == done {
					cur.Kill(st.hard)
				}
			}
		})
	}
}

// trySleep serves `jeansh-agent sleep`: sleep now if the agent is idle.
func (s *server) trySleep() map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state == "sleeping" {
		return map[string]any{"ok": true, "state": "sleeping", "already": true}
	}
	if why := s.sleepable(); why != "" {
		return map[string]any{"ok": false, "state": s.state, "error": why}
	}
	s.beginSleepLocked()
	return map[string]any{"ok": true, "state": "sleeping"}
}

// busyLocked says what a stop would cut off now, "" for nothing: `sleepable`'s
// reasons, and what a sleeping agent keeps that a stop ends.
func (s *server) busyLocked() string {
	switch {
	case s.switching:
		return "backend switch is in progress"
	case s.jobsRunningLocked() > 0 || s.bgRunning > 0:
		return "background tasks are running"
	case s.state == "exited":
		return ""
	case s.state == "waking" || s.wakeAfter || len(s.queue) > 0:
		return "a message is waiting for claude"
	case len(s.pending) > 0 || len(s.dbAsks) > 0:
		return "a permission ask is pending"
	case s.turnActive:
		return "a turn is in progress"
	case s.restore.pending():
		return "what the reload stopped is being started again"
	case s.sched.active(time.Now()) > 0 || s.sched.nextRun() > 0 || s.held != nil:
		return "scheduled jobs are active"
	case s.limitStateLocked() == "waiting":
		return "it is waiting for the usage limit to reset"
	case s.outboxOwedLocked():
		return "queued prompts are waiting to be delivered"
	}
	return ""
}

// stopIfIdle serves `jeansh-agent stop --if-idle`: the stop is taken where it
// cuts nothing off, and no message is taken from then on.
func (s *server) stopIfIdle() map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	if why := s.busyLocked(); why != "" {
		return map[string]any{"ok": false, "code": codeBusy, "error": why}
	}
	if s.stopFn != nil {
		s.stopping.Store(true)
		go s.stopFn() // it takes s.mu, let go on return
	}
	return map[string]any{"ok": true}
}

// reloadDueLocked says nothing is lost by replacing this relay now: no job
// runs, and claude is asleep, or idle long enough with no turn, ask, task or
// scheduled job.
func (s *server) reloadDueLocked() bool {
	if s.switching || s.jobsRunningLocked() > 0 {
		return false
	}
	switch s.state {
	case "sleeping":
		return !s.childAlive && !s.wakeAfter && len(s.queue) == 0
	case "running":
		return s.sleepable() == "" && s.restartPend == nil &&
			time.Since(s.idleClockLocked()) >= reloadEvery()
	}
	return false
}

// reload execs the newer helper over this relay, whose claude is not running.
// It returns when a message came first, or when the exec failed.
func (s *server) reload(ln net.Listener, lk *os.File, up *upgrade) {
	s.mu.Lock()
	s.emitRelayLocked(map[string]any{"relay": "reloading"})
	s.mu.Unlock()
	s.closeClients() // flushed; each device attaches again where it was
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.stopping.Load() || s.state != "sleeping" || !s.reloadDueLocked() {
		return // served first; reloads at the next safe moment
	}
	mode := "asleep"
	if s.reloadWake {
		mode = "fresh"
		if s.spoken || s.meta.ForkOf != "" || transcriptSize(s.meta.SessionID) > 0 {
			mode = "awake"
		}
	}
	err := handover(up.self, ln, lk, mode)
	// Still here: this file is not one to run, and the relay goes on.
	up.bad, up.ready = up.seen, false
	fmt.Fprintln(os.Stderr, "jeansh-agent: cannot reload:", err)
	if s.reloadWake {
		s.reloadWake = false
		s.setStateLocked("waking")
		s.emitRelayLocked(map[string]any{"relay": "waking"})
		go s.wake()
	}
}

// wakeInput handles `jeansh_wake` from a client (for example when opening the
// `/` slash-command menu on a sleeping agent tab): wakes a sleeping agent via
// the #1401 wake + `--idle` auto-sleep path, surfaces cached commands when
// already running, and rejects cleanly if exited or switching.
func (s *server) wakeInput(c *client, rid string, refresh bool) {
	reply := func(ev map[string]any) {
		if c != nil {
			s.sendToLocked(c, ev)
		} else {
			s.emitRelayLocked(ev)
		}
	}
	s.mu.Lock()
	if s.switching {
		reply(map[string]any{"relay": "rejected", "request_id": rid, "reason": "backend switch is in progress"})
		s.mu.Unlock()
		return
	}
	switch s.state {
	case "exited":
		reply(map[string]any{"relay": "rejected", "request_id": rid, "reason": "the agent has exited"})
		s.mu.Unlock()
		return
	case "running":
		s.keptClock = time.Time{}
		s.lastActive = s.timeNow()
		s.idleFrom = time.Time{}
		var ask []byte
		if !refresh && len(s.meta.SlashCommands) > 0 {
			s.wakeCmdAsked = false
			reply(commandsEvent(s.meta.SlashCommands))
		} else if s.childAlive && s.backend != nil && isClaudeBackend(s.backendIDLocked()) && !s.asOld {
			s.wakeCmdAsked = true
			_, ask = s.askLineLocked("init", map[string]any{"subtype": "initialize"})
		} else if b, ok := s.backend.(*ACPBackend); ok {
			if cmds := b.snapshotSlashCommands(); len(cmds) > 0 {
				s.setSlashCommandsLocked(acpToSlashCommands(cmds))
			} else if len(s.meta.SlashCommands) > 0 {
				s.wakeCmdAsked = false
				reply(commandsEvent(s.meta.SlashCommands))
			} else {
				s.wakeCmdAsked = false
				reply(commandsEvent(nil))
			}
		} else if len(s.meta.SlashCommands) > 0 {
			s.wakeCmdAsked = false
			reply(commandsEvent(s.meta.SlashCommands))
		} else {
			s.wakeCmdAsked = false
			reply(commandsEvent(nil))
		}
		s.mu.Unlock()
		if ask != nil {
			s.writeClaude(ask)
		}
		return
	case "waking":
		s.keptClock = time.Time{}
		s.wakeCmdAsked = true
		s.mu.Unlock()
		return
	case "sleeping":
		s.keptClock = time.Time{}
		s.wakeCmdAsked = true
		if s.childAlive { // still going down: come back once it exits
			s.wakeAfter = true
		} else {
			s.setStateLocked("waking")
			by := "client"
			if c != nil && c.label != "" {
				by = c.label
			}
			s.emitRelayLocked(map[string]any{"relay": "waking", "by": by})
			go s.wake()
		}
		s.mu.Unlock()
		return
	}
	s.mu.Unlock()
}

// tryWake serves `hook presend`: wake a sleeping agent now (a message for it
// is on its way from another Claude session), and say so once it is up or
// coming up. A running agent is simply fine; an exited one cannot be woken.
func (s *server) tryWake() map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.switching {
		return map[string]any{"ok": false, "state": s.state, "error": "backend switch is in progress"}
	}
	switch s.state {
	case "running", "waking":
		return map[string]any{"ok": true, "state": s.state, "already": true}
	case "sleeping":
		if s.childAlive { // still going down: it comes back by itself
			s.wakeAfter = true
		} else {
			s.setStateLocked("waking")
			s.emitRelayLocked(map[string]any{"relay": "waking", "by": "peer message"})
			go s.wake()
		}
		return map[string]any{"ok": true, "state": "waking"}
	}
	return map[string]any{"ok": false, "state": s.state, "error": "the agent has exited"}
}

// wake brings the child back with --resume and hands it the queued messages,
// each once and in order.
func (s *server) wake() {
	s.mu.Lock()
	fresh := s.freshStart
	resume := !fresh && (s.meta.sessionForBackend(s.meta.Backend) != "" || s.meta.ForkOf != "")
	s.freshStart = false
	if fresh {
		active := s.backendIDLocked()
		s.meta.resetBackendWatermarks(active)
		s.meta.ForkOf = ""
		s.stripForkFlagLocked()
		if isClaudeBackend(active) && s.meta.SessionID == "" {
			s.meta.setBackendSession(active, uuidV4())
		}
		writeMeta(s.dir, s.meta)
	} else if active := s.backendIDLocked(); isClaudeBackend(active) && s.meta.SessionID == "" && s.meta.ForkOf == "" {
		s.meta.setBackendSession(active, uuidV4())
		writeMeta(s.dir, s.meta)
	}
	s.mu.Unlock()
	if err := s.startChild(resume); err != nil {
		s.mu.Lock()
		n := len(s.queue)
		s.queue, s.queueSeq = nil, nil
		s.wakeCmdAsked = false
		s.setStateLocked("exited")
		s.emitRelayLocked(map[string]any{"relay": "wake_failed", "error": err.Error(), "lost_messages": n})
		s.mu.Unlock()
		return
	}
	s.handOver()
}

// handOver gives a claude that is coming up what was picked for it and the
// messages that waited, and then it runs.
func (s *server) handOver() {
	for {
		s.mu.Lock()
		if s.state == "exited" { // claude went while it was being asked
			s.queue, s.queueSeq, s.handed = nil, nil, false
			s.mu.Unlock()
			return
		}
		// A mode picked after this claude got its arguments: start it again
		// before it is given anything, so no turn runs under the old one.
		if s.childAlive && s.meta.PermMode != s.childPerm {
			s.applyRestartLocked("", s.restartBy)
			s.mu.Unlock()
			return
		}
		// What was picked for it while it could not be told, before any message.
		if kind, value, line, answered, noWait := s.nextPickLocked(); line != nil {
			s.mu.Unlock()
			s.askPick(kind, value, line, answered, noWait)
			continue
		}
		if len(s.queue) == 0 {
			s.handed = false
			s.wakeStopped = false
			s.reloadWake = false // it reloads once it is idle again
			if s.wakeCmdAsked && !isClaudeBackend(s.backendIDLocked()) {
				s.wakeCmdAsked = false
				s.emitRelayLocked(commandsEvent(s.meta.SlashCommands))
			}
			if s.keptClock.IsZero() {
				s.lastActive = s.timeNow()
				s.idleFrom = time.Time{}
			} else {
				s.restoreClockLocked()
			}
			wasWaking := s.state == "waking"
			s.setStateLocked("running")
			if wasWaking {
				s.emitRelayLocked(map[string]any{"relay": "running"})
			}
			s.mu.Unlock()
			return
		}
		q := s.queue
		qSeq := s.queueSeq
		s.queue, s.queueSeq, s.handed = nil, nil, true
		s.keptClock = time.Time{} // a message: the idle time starts over
		s.turnActive, s.lastActive = true, time.Now()
		wireLines := make([][]byte, 0, len(q))
		rotated := false
		for i, l := range q {
			var uSeq int64
			if i < len(qSeq) {
				uSeq = qSeq[i]
			}
			wl, res := s.prepareWireUserLineLocked(l, uSeq)
			if res.NeedsFreshSession {
				s.queue = append(q[i:], s.queue...)
				if i < len(qSeq) {
					s.queueSeq = append(qSeq[i:], s.queueSeq...)
				}
				s.rotateFreshSessionLocked(nil, 0)
				rotated = true
				break
			}
			wireLines = append(wireLines, wl)
		}
		b := s.backend
		s.mu.Unlock()
		if rotated {
			return
		}
		if b != nil {
			for _, wl := range wireLines {
				b.SendUser(wl)
			}
		}
	}
}

// withoutRetryTag removes the relay-only jeansh_retry_of marker before a user
// message is sent to a backend.
func withoutRetryTag(line []byte) []byte {
	if !bytes.Contains(line, []byte(`"jeansh_retry_of"`)) {
		return line
	}
	var m map[string]json.RawMessage
	if json.Unmarshal(line, &m) != nil {
		return line
	}
	if _, ok := m["jeansh_retry_of"]; !ok {
		return line
	}
	delete(m, "jeansh_retry_of")
	out, err := json.Marshal(m)
	if err != nil {
		return line
	}
	return out
}

// prepareWireUserLineLocked builds the wire-only handover delta for rawLine
// (leaving rawLine and ledger.jsonl untouched) and arms dual-watermark
// tracking for the in-flight turn (#1419).
func (s *server) prepareWireUserLineLocked(rawLine []byte, userSeq int64) ([]byte, HandoverResult) {
	s.inFlightUserSeq = userSeq
	s.inFlightUser = &inFlightUserState{rawLine: append([]byte(nil), rawLine...), seq: userSeq}
	s.turnDelivered = false
	wire := withoutRetryTag(rawLine)
	if s.dir == "" || s.meta == nil {
		return wire, HandoverResult{}
	}
	active := s.backendIDLocked()
	if isOpenAIHTTPBackend(active) {
		// HTTPBackend reconstructs full OpenAI messages directly from
		// ledger.jsonl, so do not wrap rawLine with a handover delta block.
		return wire, HandoverResult{}
	}
	st := s.meta.backendState(active)
	var maxSeq int64
	if userSeq > 0 {
		maxSeq = userSeq - 1
	}
	res, err := buildHandoverDelta(s.dir, active, st, len(wire), HandoverOptions{MaxSeq: maxSeq})
	if err != nil || res.Delta == "" {
		return wire, res
	}
	if res.LastCoveredSeq > s.pendingDeltaSeq {
		s.pendingDeltaSeq = res.LastCoveredSeq
	}
	return wrapUserLineWithDelta(wire, res.Delta), res
}

// rotateFreshSessionLocked rotates a warm backend session whose context window
// is too full for the handover delta to a fresh session with ledger re-seed.
func (s *server) rotateFreshSessionLocked(rawLine []byte, userSeq int64) {
	active := s.backendIDLocked()
	s.meta.resetBackendWatermarks(active)
	st := s.meta.backendState(active)
	st.SessionID = ""
	s.meta.SessionID = ""
	if s.meta.BackendSessions != nil {
		delete(s.meta.BackendSessions, active)
	}
	s.freshStart = true
	s.inFlightUser = nil
	s.pendingDeltaSeq = 0
	s.inFlightUserSeq = 0
	s.turnDelivered = false
	s.turnActive = false
	s.handed = false
	if len(rawLine) > 0 {
		s.queue = append([][]byte{append([]byte(nil), rawLine...)}, s.queue...)
		s.queueSeq = append([]int64{userSeq}, s.queueSeq...)
	}
	s.emitRelayLocked(map[string]any{
		"relay":   "notice",
		"message": "Session context is full; rotating to a fresh session with handover from ledger.",
	})
	s.wakeAfter = true
	s.beginSleepLocked()
}

// observeUsageAndWatermarksLocked records per-backend context window/usage
// metrics and advances BackendState[active].DeliveredSeq / CompletedSeq (#1419).
func (s *server) observeUsageAndWatermarksLocked(line []byte, p *evProbe, resIsErr bool, interrupted bool) {
	if p.ParentToolUseID != "" || s.meta == nil {
		return
	}
	active := s.backendIDLocked()
	st := s.meta.backendState(active)
	dirty := false

	switch p.Type {
	case "assistant":
		var e struct {
			IsAPIError bool   `json:"isApiErrorMessage"`
			Error      string `json:"error"`
			Message    struct {
				Model string `json:"model"`
				Usage struct {
					Input   int `json:"input_tokens"`
					Created int `json:"cache_creation_input_tokens"`
					Read    int `json:"cache_read_input_tokens"`
				} `json:"usage"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &e) != nil {
			return
		}
		if e.IsAPIError || e.Error != "" || strings.HasPrefix(e.Message.Model, "<") {
			return
		}
		if used := max(0, e.Message.Usage.Input) + max(0, e.Message.Usage.Created) + max(0, e.Message.Usage.Read); used > 0 {
			st.ContextUsed = used
		}
		firstDelivery := !s.turnDelivered
		s.turnDelivered = true
		target := max(s.pendingDeltaSeq, max(s.inFlightUserSeq, max(int64(s.seq), s.ledgerSeq)))
		if target > st.DeliveredSeq {
			st.DeliveredSeq = target
			// Persist meta.json once on first delivery of a turn; subsequent
			// streaming chunks update in memory and flush on result.
			if firstDelivery {
				dirty = true
			}
		}
	case "tool_use", "tool_call":
		firstDelivery := !s.turnDelivered
		s.turnDelivered = true
		target := max(s.pendingDeltaSeq, max(s.inFlightUserSeq, max(int64(s.seq), s.ledgerSeq)))
		if target > st.DeliveredSeq {
			st.DeliveredSeq = target
			if firstDelivery {
				dirty = true
			}
		}
	case "user":
		// Backend-emitted tool_result lines belong to the active turn on this
		// backend; advance DeliveredSeq so a mid-turn follow-up never treats
		// this backend's own tool_result as an unseen cross-backend delta.
		if s.turnDelivered {
			if curSeq := max(int64(s.seq), s.ledgerSeq); curSeq > st.DeliveredSeq {
				st.DeliveredSeq = curSeq
			}
		}
	case "result":
		var e struct {
			Usage struct {
				Input   int `json:"input_tokens"`
				Created int `json:"cache_creation_input_tokens"`
				Read    int `json:"cache_read_input_tokens"`
			} `json:"usage"`
			Models map[string]struct {
				Window int `json:"contextWindow"`
			} `json:"modelUsage"`
		}
		if json.Unmarshal(line, &e) == nil {
			for _, m := range e.Models {
				if m.Window > 0 && st.ContextWindow != m.Window {
					st.ContextWindow = m.Window
					dirty = true
					break
				}
			}
			if used := max(0, e.Usage.Input) + max(0, e.Usage.Created) + max(0, e.Usage.Read); used > 0 && st.ContextUsed != used {
				st.ContextUsed = used
				dirty = true
			}
		}
		clean := !resIsErr && p.Subtype == "success" && !interrupted
		curSeq := max(int64(s.seq), s.ledgerSeq)
		if clean {
			s.turnDelivered = true
			if curSeq > st.DeliveredSeq {
				st.DeliveredSeq = curSeq
				dirty = true
			}
			if curSeq > st.CompletedSeq {
				st.CompletedSeq = curSeq
				dirty = true
			}
		} else if s.turnDelivered {
			// The backend already visibly accepted this turn (e.g., interrupted
			// mid-turn after emitting output): advance DeliveredSeq past its
			// own events so a follow-up on the same backend doesn't re-inject
			// them, while keeping CompletedSeq unchanged.
			if curSeq > st.DeliveredSeq {
				st.DeliveredSeq = curSeq
				dirty = true
			}
		}
		s.pendingDeltaSeq = 0
		s.inFlightUserSeq = 0
		s.turnDelivered = false
	}

	if dirty && s.dir != "" {
		writeMeta(s.dir, s.meta)
	}
}

// writeClaude says whether the backend's stdin took the line.
func (s *server) writeClaude(line []byte) bool {
	s.mu.Lock()
	closed, b := s.stdinClosed, s.backend
	s.mu.Unlock()
	if closed || b == nil {
		return false
	}
	return b.WriteRaw(line)
}

func (s *server) closeStdin() {
	if b := s.activeBackend(); b != nil {
		_ = b.Close()
	}
}

// withoutImageData is the user line with the base64 of every image block taken
// out of its source and "omitted" set, so a message with pictures can still be
// echoed whole. Each picture is kept and named by "ref" (see savePicture).
// False when the line has no image block or is not a message.
func withoutImageData(line []byte) ([]byte, bool) {
	var m map[string]any
	if json.Unmarshal(line, &m) != nil {
		return nil, false
	}
	msg, _ := m["message"].(map[string]any)
	blocks, _ := msg["content"].([]any)
	found := false
	for _, b := range blocks {
		blk, _ := b.(map[string]any)
		if omitPicture(blk) {
			found = true
		}
	}
	if !found {
		return nil, false
	}
	out, err := json.Marshal(m)
	return out, err == nil
}

// omitPicture keeps the picture of the block [blk] and leaves its name where
// its bytes were. False when it is no image block.
func omitPicture(blk map[string]any) bool {
	if blk["type"] != "image" {
		return false
	}
	src, _ := blk["source"].(map[string]any)
	data, has := src["data"]
	if !has {
		return false
	}
	if text, _ := data.(string); text != "" {
		if ref, ok := savePicture(text); ok {
			src["ref"] = ref
		}
	}
	src["data"] = ""
	src["omitted"] = true
	return true
}

// withoutResultPictures is the line with the bytes of every picture a tool
// answered with taken out, as withoutImageData does for a message: a device
// asks for one (`picture`) when it shows it. The copy Claude Code keeps beside
// the result, which holds the bytes again, goes too. False when no tool's
// result on the line holds a picture.
func withoutResultPictures(line []byte) ([]byte, bool) {
	if !bytes.Contains(line, []byte(`"tool_result"`)) || !bytes.Contains(line, []byte(`"image"`)) {
		return nil, false
	}
	var m map[string]any
	// Numbers as they were written: a float would round one above 2^53.
	dec := json.NewDecoder(bytes.NewReader(line))
	dec.UseNumber()
	if dec.Decode(&m) != nil {
		return nil, false
	}
	msg, _ := m["message"].(map[string]any)
	blocks, _ := msg["content"].([]any)
	found := false
	for _, b := range blocks {
		blk, _ := b.(map[string]any)
		if blk["type"] != "tool_result" {
			continue
		}
		inner, _ := blk["content"].([]any)
		for _, c := range inner {
			if pic, ok := c.(map[string]any); ok && omitPicture(pic) {
				found = true
			}
		}
	}
	if !found {
		return nil, false
	}
	delete(m, "tool_use_result")
	delete(m, "toolUseResult")
	out, err := json.Marshal(m)
	return out, err == nil
}

func hasFlag(args []string, flag string) bool {
	for _, a := range args {
		if a == flag || strings.HasPrefix(a, flag+"=") {
			return true
		}
	}
	return false
}

// stripFlag returns a copy of args without flag or flag=value entries.
func stripFlag(args []string, flag string) []string {
	out := make([]string, 0, len(args))
	for _, a := range args {
		if a == flag || strings.HasPrefix(a, flag+"=") {
			continue
		}
		out = append(out, a)
	}
	return out
}

// extractFlagValue extracts the last value of flag (as "flag value" or
// "flag=value") and returns the remaining args without those occurrences.
func extractFlagValue(args []string, flag string) (string, []string) {
	val := ""
	out := make([]string, 0, len(args))
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == flag && i+1 < len(args) {
			val = args[i+1]
			i++
			continue
		}
		if strings.HasPrefix(a, flag+"=") {
			val = a[len(flag)+1:]
			continue
		}
		out = append(out, a)
	}
	return val, out
}

// stripForkFlagLocked removes --fork-session from s.extra and the active
// backend so subsequent wakes never fork again.
func (s *server) stripForkFlagLocked() {
	s.extra = stripFlag(s.extra, "--fork-session")
	if b, ok := s.backend.(interface{ stripForkFlag() }); ok {
		b.stripForkFlag()
	}
}

// ensureForkFlagLocked guarantees --fork-session is present on s.extra and the
// active backend while a fork has not yet received its own session id.
func (s *server) ensureForkFlagLocked() {
	if !hasFlag(s.extra, "--fork-session") {
		s.extra = append(append([]string(nil), s.extra...), "--fork-session")
	}
	if b, ok := s.backend.(interface{ ensureForkFlag() }); ok {
		b.ensureForkFlag()
	}
}

// schedEvent is the relay event that carries the schedule snapshot.
func schedEvent(snap schedSnapshot) map[string]any {
	return map[string]any{"relay": "schedules", "jobs": snap.Jobs, "past": snap.Past, "unmatched_runs": snap.Orphans}
}

// schedSyncLocked tells the devices and writes schedules.json when the
// scheduled jobs (or their runs) have changed.
func (s *server) schedSyncLocked() {
	now := time.Now()
	s.sched.active(now)
	if s.sched.ver == s.schedVer {
		return
	}
	s.schedVer = s.sched.ver
	snap := s.sched.snapshot(now)
	if b, err := json.Marshal(snap); err == nil {
		writeFileAtomic(filepath.Join(s.dir, schedFile), append(b, '\n'))
	}
	s.emitRelayLocked(schedEvent(snap))
}

// completeACPSchedule updates the schedule tracker when an Antigravity (ACP)
// background schedule tool call completes (fires or is cancelled).
func (s *server) completeACPSchedule(toolCallID string, cancelled bool) {
	if s == nil || toolCallID == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sched.completeACP(toolCallID, cancelled, s.timeNow(), s.seq+1) {
		s.schedSyncLocked()
	}
}

// taskRunningLocked: claude's last list of running background tasks names it.
func (s *server) taskRunningLocked(id string) bool {
	var list []struct {
		TaskID string `json:"task_id"`
		ID     string `json:"id"`
	}
	if json.Unmarshal(s.bgRaw, &list) != nil {
		return false
	}
	for _, t := range list {
		if t.TaskID == id || t.ID == id {
			return true
		}
	}
	return false
}
