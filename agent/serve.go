package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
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

	claude string   // path of the claude binary
	extra  []string // extra claude args from `start -- ...`
	errf   *os.File // claude's stderr

	stdinMu     sync.Mutex
	stdin       io.WriteCloser
	stdinClosed bool

	childMu   sync.Mutex
	child     *exec.Cmd
	childDone chan struct{} // closed when the current child has been reaped
	stopping  atomic.Bool
	stopFn    func() // what a TERM does; `hello` cmd "stop" runs it too (Windows has no signals)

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
	idleFrom   time.Time       // since when nothing holds the agent awake: the idle clock starts here or at the last activity, the later
	sched      sched           // scheduled jobs (CronCreate, /loop, ScheduleWakeup) as the relay read them; they die with the process
	statusSig  string          // what meta says about all this, to write it only when it changes
	peers      peerState       // who this agent messages and is messaged by, from its transcript
	schedVer   int             // the version of s.sched last sent to the devices and written to schedules.json

	// Settings a device asked Claude to change live, by request_id: applied to
	// meta (so a restart or a wake keeps them) once Claude says success.
	reqs       map[string]settingReq
	wakeAfter  bool // a peer message wants it back as soon as the child is gone
	restartReq bool // the child is being closed to come back with new flags
	reloadWake bool // closed to take a newer helper: awake again after it
	spoken     bool // the session has a conversation --resume can find
	asOld      bool // behave as a relay from before reloads (tests)
	restartBy  string
	// The permission mode the current child was started with, and whether wake
	// has handed it a queued message: until then a mode picked while it comes up
	// is taken by starting it again, after that its turn has begun.
	childPerm string
	handed    bool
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
	// last sent of each, and the read-back that is to find Ultracode in effect.
	picks     map[string]pickAsk
	pickSent  map[string]string
	ultraPick string
	// Claude's last line was not whole: what follows may be the rest of it.
	// Only the goroutine that reads claude touches it.
	lineBroken bool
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
	taskIDRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)
	modelRe  = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._\[\]-]{0,63}$`)
	effortOK = map[string]bool{"low": true, "medium": true, "high": true, "xhigh": true, "max": true}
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
	session := fs.String("session", "", "")
	resume := fs.Bool("resume", false, "")
	// In the place of an older relay whose claude slept (replace.go).
	asleep := fs.Bool("asleep", false, "")
	idleFlag := fs.String("idle", "", "")
	if err := fs.Parse(args); err != nil || !validID(*ws) || !validID(*tab) || *session == "" {
		return 2
	}
	dir := agentDir(*ws, *tab)
	startupFail := func(msg string) int {
		os.WriteFile(filepath.Join(dir, "startup.err"), []byte(msg+"\n"), 0o600)
		return 1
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
		}
	}
	claude, claudeSource, err := findClaudeSource()
	if err != nil {
		if kept == nil || kept.ClaudePath == "" {
			return startupFail(err.Error())
		}
		claude, claudeSource = kept.ClaudePath, kept.ClaudeSource
	}
	if !reloaded {
		os.Remove(filepath.Join(dir, "sock"))
		os.Remove(filepath.Join(dir, "ready"))
	}

	s := &server{dir: dir, clients: map[*client]struct{}{}, pending: map[string]bool{},
		dbAsks: map[string]bool{},
		maxLog: defaultLogMax, claude: claude, extra: extra, asOld: os.Getenv(oldRelayEnv) != ""}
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
	stderrPath := filepath.Join(dir, "claude.err")
	if st, err := os.Stat(stderrPath); err == nil && st.Size() > stderrKeepSize {
		os.Remove(stderrPath)
	}
	if s.errf, err = os.OpenFile(stderrPath, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600); err != nil {
		return startupFail(err.Error())
	}
	defer s.errf.Close()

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
	s.meta = &meta{IdleOverride: override, Ws: *ws, Tab: *tab, SessionID: *session, Cwd: *cwd, Name: *name, Model: *model,
		PermMode: *perm, Started: now(), ClaudeVersion: claudeVersion(claude), ClaudePath: claude, ClaudeSource: claudeSource, Pid: os.Getpid(),
		Idle: effectiveIdle(override).String()}
	if kept != nil {
		// Everything set on the agent since its start is in meta, not in the
		// arguments it was started with.
		// ClaudeVersion stays that of the claude last started (noteStarted).
		kept.ClaudePath, kept.ClaudeSource = claude, claudeSource
		if chosenForMe {
			kept.IdleOverride = waiting
		}
		kept.Idle = effectiveIdle(kept.IdleOverride).String()
		kept.Pid = os.Getpid()
		s.meta = kept
	}
	if !s.asOld {
		s.meta.HelperVersion = Version
	}
	s.lastClaude = s.meta.ClaudeVersion
	// The agent's own choice about the usage limit (limit.go).
	if old, err := readMeta(dir); err == nil && kept == nil {
		s.meta.LimitContinue = old.LimitContinue
	}
	if kept == nil && *resume {
		// The relay before this one ran the session on the version it noted.
		if old, err := readMeta(dir); err == nil {
			if old.ClaudeVersion != "" {
				s.lastClaude = old.ClaudeVersion
			}
			// What was picked for this session stands, whatever it is started
			// with: the app passes what the agent was launched on (#1212).
			if !s.asOld && (old.SessionID == *session || slices.Contains(old.Past, *session)) {
				if old.Model != "" {
					s.meta.Model = old.Model
				}
				s.meta.Effort, s.meta.Ultracode, s.meta.PickedFrom = old.Effort, old.Ultracode, old.PickedFrom
			}
		}
	}
	s.spoken = *resume || mode == "awake"
	if reloaded || took {
		s.mu.Lock()
		s.emitRelayLocked(map[string]any{"relay": "reloaded", "version": Version})
		s.mu.Unlock()
	}
	s.loadJobs()
	if !s.asOld {
		s.loadLimit()
		s.restore = loadRestore(s.dir, s.meta.SessionID)
		if s.restore != nil && s.restore.cut { // said, or its card asks for ever
			s.mu.Lock()
			s.restoreChangedLocked()
			s.mu.Unlock()
		}
	}
	if mode == "asleep" {
		done := make(chan struct{})
		close(done)
		s.childDone, s.stdinClosed = done, true
		s.sched.reset()
		s.mu.Lock()
		s.setStateLocked("sleeping")
		s.statusLocked(true)
		s.mu.Unlock()
	} else {
		resumeChild := *resume
		if reloaded {
			resumeChild = mode == "awake"
		}
		if err := s.startChild(resumeChild); err != nil {
			return startupFail("cannot start Claude Code: " + err.Error())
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

func (s *server) currentDone() chan struct{} {
	s.childMu.Lock()
	defer s.childMu.Unlock()
	return s.childDone
}

func (s *server) killChild(hard bool) {
	s.childMu.Lock()
	c := s.child
	s.childMu.Unlock()
	if c != nil && c.Process != nil {
		killGroup(c.Process.Pid, hard)
	}
}

// startChild (re)starts claude for s.meta's session in s.meta.Cwd: a new
// session with --session-id the first time, --resume afterwards.
func (s *server) startChild(resume bool) error {
	m := s.meta
	s.mu.Lock()
	perm := m.PermMode
	s.childPerm = perm
	model, effort := m.Model, m.Effort
	// A model claude has not taken yet is asked for once it is up (picks.go).
	if from, kept := m.PickedFrom["model"]; kept {
		model = from
	}
	folder := folderOf(m.Cwd)
	s.folder = folder
	// Read before the start: a sign-in that lands while claude comes up is not
	// taken as read by it.
	s.childSignIn = signInStamp()
	s.mu.Unlock()
	cargs := []string{"-p", "--input-format", "stream-json", "--output-format", "stream-json",
		"--verbose", "--permission-prompt-tool", "stdio"}
	if resume {
		cargs = append(cargs, "--resume", m.SessionID)
	} else {
		cargs = append(cargs, "--session-id", m.SessionID)
		if m.Name != "" {
			cargs = append(cargs, "--name", m.Name)
		}
	}
	if model != "" {
		cargs = append(cargs, "--model", model)
	}
	if perm != "" {
		cargs = append(cargs, "--permission-mode", perm)
	}
	if effort != "" {
		cargs = append(cargs, "--effort", effort)
	}
	// The databases the app holds, as tools (#548). Allowed up front: the app
	// asks for what needs asking, on the device.
	if os.Getenv("JEANSH_AGENT_DB") != "off" {
		if f, err := dbMCPFile(s.dir, m.Ws, m.Tab); err == nil {
			cargs = append(cargs, "--mcp-config", f, "--allowedTools", "mcp__"+dbServerName)
		}
	}
	cargs = append(cargs, s.settingsArgs(m.SessionID, folder)...)
	cargs = append(cargs, s.extra...)

	var errFrom int64
	if st, err := s.errf.Stat(); err == nil {
		errFrom = st.Size()
	}
	cmd := exec.Command(s.claude, cargs...)
	cmd.Dir = m.Cwd
	// Into the folder the rules were compared with, whatever a link says by
	// now. Not on Windows, where a folder keeps the spelling it was given and
	// claude files a session by it.
	if folder != "" && runtime.GOOS != "windows" {
		cmd.Dir = folder
	}
	// A long-lived sign-in the person saved for this host (claude setup-token):
	// read afresh at each start, so a retry after saving picks it up.
	cmd.Env = s.jobsEnv(append(childEnv(), claudeEnv()...))
	cmd.Stderr = s.errf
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
	done := make(chan struct{})
	asks := s.firstAsks()
	s.stdinMu.Lock()
	s.stdin, s.stdinClosed = stdin, false
	for _, l := range asks {
		stdin.Write(append(l, '\n'))
	}
	s.stdinMu.Unlock()
	s.childMu.Lock()
	s.child, s.childDone = cmd, done
	s.childMu.Unlock()

	s.mu.Lock()
	s.pending = map[string]bool{}
	s.reqs = map[string]settingReq{}
	s.picks, s.pickSent, s.ultraPick = map[string]pickAsk{}, map[string]string{}, ""
	s.bgRunning, s.bgRaw, s.bgShells = 0, nil, nil
	s.rate, s.turnRate, s.answered = rateInfo{}, rateInfo{}, false
	s.sched.reset()
	// What the transcript holds already is not a scheduled run of this process.
	s.sched.metaOff = transcriptSize(s.meta.SessionID)
	s.idleFrom = time.Time{}
	s.childAlive, s.turnActive, s.lastActive = true, false, time.Now()
	m.Exited, m.ExitCode, m.ClaudePid = false, nil, cmd.Process.Pid
	writeMeta(s.dir, m)
	// Which claude was started, and what parts of the environment it had:
	// names and counts only, for a sign-in that works in a terminal and not here.
	diag := diagnosis(m.ClaudePath+" ("+m.ClaudeSource+")", m.ClaudeVersion, cmd.Env)
	if f, err := os.OpenFile(filepath.Join(s.dir, "diag.log"), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600); err == nil {
		f.WriteString(time.Now().UTC().Format(time.RFC3339) + " " + diag + "\n")
		// Which variables came from the user's interactive login shell and
		// not from the relay's environment: names only, never a value.
		f.WriteString(time.Now().UTC().Format(time.RFC3339) + " interactive_login_env_added=" + strings.Join(interactiveNames(), ",") + "\n")
		f.Close()
	}
	writeFileAtomic(filepath.Join(s.dir, "pid"), []byte(strconv.Itoa(os.Getpid())+" "+strconv.Itoa(cmd.Process.Pid)+"\n"))
	s.emitRelayLocked(map[string]any{"relay": "started", "pid": cmd.Process.Pid, "session_id": m.SessionID,
		"resumed": resume, "claude_version": m.ClaudeVersion, "claude_path": m.ClaudePath, "diag": diag, "cwd": m.Cwd})
	s.mu.Unlock()
	go s.noteStarted(cmd.Process.Pid)

	go func() {
		s.pump(stdout)
		waitErr := cmd.Wait()
		code := 0
		ev := map[string]any{"relay": "exited"}
		var ee *exec.ExitError
		if errors.As(waitErr, &ee) {
			code = ee.ExitCode()
			if ws, ok := ee.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
				ev["signal"] = ws.Signal().String()
			}
		}
		ev["code"] = code
		// Why it went, in claude's own words, when it said: an exit with no
		// reason is the thing nobody can act on.
		if tail := stderrSince(s.errf.Name(), errFrom); tail != "" {
			ev["stderr"] = tail
			if reasonBackground(tail) {
				ev["reason"] = "running_in_background"
			}
		}
		s.mu.Lock()
		s.pending = map[string]bool{}
		// Their rules are saved: the next claude takes them.
		for id := range s.ruleAsks {
			s.ruleAnsweredLocked(id, "")
		}
		s.dropDBAsksLocked()
		// Its tasks and scheduled jobs go with the process, but the commands
		// under a supervisor, and the wakeup the relay keeps.
		s.bgRunning, s.bgRaw, s.bgShells = 0, nil, nil
		if !s.stopping.Load() {
			s.adoptJobsLocked()
			s.saveJobsLocked()
			s.holdWakeupLocked()
		}
		s.sched.reset()
		s.restartPend = nil
		s.endInterruptLocked()
		s.childAlive = false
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
			m.Exited, m.ExitCode, m.ClaudePid = true, &code, 0
			s.setStateLocked("exited")
			s.emitRelayLocked(ev)
		}
		s.mu.Unlock()
		close(done)
	}()
	return nil
}

// pump reads Claude's stdout until it closes, logging and broadcasting every
// line, and tracks init and control requests on the way.
func (s *server) pump(r io.Reader) {
	br := bufio.NewReaderSize(r, 1<<20)
	s.lineBroken = false // nothing of this Claude's has been read
	for {
		line, err := br.ReadBytes('\n')
		line = bytes.TrimRight(line, "\r\n")
		if len(line) > 0 {
			s.onClaudeLine(line)
		}
		if err != nil {
			return
		}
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
	if p.Type == "result" {
		s.turnActive = false
		// The history index follows the conversation, so the next device to
		// open it does not wait for it.
		kickIndex(s.meta.SessionID)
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
			s.interruptedLocked(p.Subtype)
			s.mu.Unlock()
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
	mismatch := p.Type == "system" && p.Subtype == "init" && p.SessionID != "" && p.SessionID != s.meta.SessionID
	if mismatch {
		old := s.meta.SessionID
		s.meta.SessionID = p.SessionID
		if rules := loadRules(s.dir, old, s.folder); len(rules) > 0 {
			saveRules(s.dir, p.SessionID, s.folder, rules) // the same agent's
		}
		writeMeta(s.dir, s.meta)
		s.emitRelayLocked(map[string]any{"relay": "session_changed", "expected": old, "actual": p.SessionID})
		s.dropLimitLocked("session") // what was cut off is another conversation's
	}
	s.mu.Unlock()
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
		return
	}
	s.bgRaw = append(json.RawMessage(nil), raw...)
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
	s.seq = last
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
	sid := s.meta.SessionID
	s.mu.Unlock()

	go s.writer(c, files, h.From, h.Tail, snap, first1, sid)

	for {
		line, err := readLine(br, maxInputLine)
		if err != nil {
			break
		}
		s.handleInput(c, line)
	}
	s.removeClient(c)
}

// writer sends the attach banner, the replay and then the live queue.
func (s *server) writer(c *client, files []*os.File, from uint64, tail int64, snap, first uint64, sid string) {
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
		if total > tail && indexWithin(sid, envDuration("JEANSH_AGENT_INDEX_WAIT", indexWait), c.leave) {
			cut = total - tail
		}
	}
	// send_now: this relay passes a Send now on; an older one makes it a Stop.
	attached := map[string]any{"relay": "attached", "protocol": Protocol, "session_id": sid,
		"label": c.label, "first_seq": first, "last_seq": snap, "send_now": true,
		// It takes a queued message back (cancel_async_message).
		"take_back": !s.asOld,
		// It goes on by itself after a usage limit and takes jeansh_limit.
		"limit": !s.asOld}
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
	if !told {
		banner(state.banner())
	}
	banner(map[string]any{"relay": "live", "upto": snap})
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
		Type           string `json:"type"`
		PermissionMode string `json:"permission_mode"`
		RequestID      string `json:"request_id"`
		Item           string `json:"item"`
		Action         string `json:"action"`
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
	case "jeansh_limit":
		if !s.asOld {
			s.limitInput(c, p.Action)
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
	s.mu.Unlock()
	// An answer's rules are kept only once claude has been given them.
	if running && s.writeClaude(line) && canUse {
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
		if !permModes[mode] {
			reject("unknown permission mode")
			return
		}
		req.kind, req.value = "permission_mode", mode
		request["mode"] = mode
	case "set_model":
		if !modelRe.MatchString(model) {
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
		if v != nil && (!isStr || !effortOK[lv]) {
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
	// The claude coming up takes a mode picked now (see wake).
	if s.state == "waking" && !s.handed && req.kind == "permission_mode" {
		s.keepModeLocked(req.value, req.by)
		s.mu.Unlock()
		return
	}
	// No claude to tell: a model, effort or Ultracode picked now is kept for
	// the next one (picks.go).
	if req.kind != "" && req.kind != "permission_mode" && !s.asOld &&
		(s.state == "sleeping" || s.state == "waking" && !s.handed) {
		s.keepPickLocked(req)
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
	s.mu.Unlock()
	line, _ := json.Marshal(map[string]any{"type": "control_request", "request_id": rid, "request": request})
	s.writeClaude(line)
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
	if perm != "" && !permModes[perm] {
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": "unknown permission mode"})
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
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
	s.emitRelayLocked(ev)
	s.lastActive = time.Now()
	s.restoreHoldLocked() // here, not at the tick: a short turn can pass between two
	switch s.state {
	case "running":
		s.turnActive = true
		s.mu.Unlock()
		s.writeClaude(line)
	case "sleeping":
		s.queue = append(s.queue, append([]byte(nil), line...))
		if !s.childAlive { // fully asleep: wake it
			s.setStateLocked("waking")
			s.emitRelayLocked(map[string]any{"relay": "waking"})
			go s.wake()
		}
		s.mu.Unlock()
	default: // waking
		s.queue = append(s.queue, append([]byte(nil), line...))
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
	next := s.sched.nextRun()
	limit, limitAt := s.limitStateLocked(), int64(0)
	if limit == "waiting" {
		limitAt = s.limit.Due
	}
	sig := fmt.Sprintf("%d %d %d %s %t %d %d %d %s %d", bg, cron, sleepAt, pend, turn, asking, jobs, next, limit, limitAt)
	if sig == s.statusSig && !force {
		return
	}
	s.statusSig = sig
	s.meta.Bg, s.meta.Cron, s.meta.SleepAt, s.meta.RestartPending = bg, cron, sleepAt, pend
	s.meta.Turn, s.meta.Asking, s.meta.Jobs, s.meta.NextRun = &turn, asking, jobs, next
	s.meta.Limit, s.meta.LimitAt = limit, limitAt
	writeMeta(s.dir, s.meta)
}

// sleepable says why the agent cannot sleep now, "" when it can.
func (s *server) sleepable() string {
	switch {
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
	s.childMu.Lock()
	cmd, done := s.child, s.childDone
	s.childMu.Unlock()
	s.closeStdin()
	for _, st := range []struct {
		after time.Duration
		hard  bool
	}{{stdinGrace, false}, {stdinGrace + termGrace, true}} {
		st := st
		time.AfterFunc(st.after, func() {
			select {
			case <-done: // already gone; a later child must not be touched
			default:
				killGroup(cmd.Process.Pid, st.hard)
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
	if s.jobsRunningLocked() > 0 {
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
		if s.spoken || transcriptSize(s.meta.SessionID) > 0 {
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

// tryWake serves `hook presend`: wake a sleeping agent now (a message for it
// is on its way from another Claude session), and say so once it is up or
// coming up. A running agent is simply fine; an exited one cannot be woken.
func (s *server) tryWake() map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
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
	resume := !s.freshStart
	s.freshStart = false
	s.mu.Unlock()
	if err := s.startChild(resume); err != nil {
		s.mu.Lock()
		n := len(s.queue)
		s.queue = nil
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
			s.queue, s.handed = nil, false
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
		if line, answered := s.nextPickLocked(); line != nil {
			s.mu.Unlock()
			s.askPick(line, answered)
			continue
		}
		if len(s.queue) == 0 {
			s.handed = false
			s.reloadWake = false // it reloads once it is idle again
			s.restoreClockLocked()
			s.setStateLocked("running")
			s.mu.Unlock()
			return
		}
		q := s.queue
		s.queue, s.handed = nil, true
		s.keptClock = time.Time{} // a message: the idle time starts over
		s.turnActive, s.lastActive = true, time.Now()
		s.mu.Unlock()
		for _, l := range q {
			s.writeClaude(l)
		}
	}
}

// writeClaude says whether claude's stdin took the line.
func (s *server) writeClaude(line []byte) bool {
	s.stdinMu.Lock()
	defer s.stdinMu.Unlock()
	if s.stdinClosed {
		return false
	}
	buf := make([]byte, 0, len(line)+1)
	buf = append(append(buf, line...), '\n')
	_, err := s.stdin.Write(buf)
	return err == nil
}

func (s *server) closeStdin() {
	s.stdinMu.Lock()
	defer s.stdinMu.Unlock()
	if !s.stdinClosed {
		s.stdinClosed = true
		s.stdin.Close()
	}
}

// ---- finding claude --------------------------------------------------------

// findClaude mirrors the app's finder (claude_chat.dart _findClaude): PATH,
// the usual install folders, then the login shell's PATH. An SSH exec channel
// has a bare PATH, which is why the folders are tried by hand.
func findClaude() (string, error) {
	p, _, err := findClaudeSource()
	return p, err
}

// findClaudeSource is findClaude and where the answer came from: "login shell"
// (what the person's own terminal runs, the only first choice), or, only when
// that lookup finds nothing, "PATH" or "fixed path".
func findClaudeSource() (string, string, error) {
	if _, p := loginInfo(); p != "" {
		return p, "login shell", nil
	}
	if p, err := exec.LookPath("claude"); err == nil && filepath.IsAbs(p) {
		return p, "PATH", nil
	}
	h := home()
	for _, p := range claudeCandidates(h) {
		if isExec(p) {
			return p, "fixed path", nil
		}
	}
	return "", "", errors.New("Claude Code is not installed on this host (the login shell finds no claude, and none is on PATH or in the usual install folders)")
}

func claudeVersion(claude string) string {
	cmd := exec.Command(claude, "--version")
	cmd.Env = childEnv()
	done := make(chan []byte, 1)
	go func() { b, _ := cmd.Output(); done <- b }()
	select {
	case b := <-done:
		return strings.TrimSpace(string(b))
	case <-time.After(5 * time.Second):
		cmd.Process.Kill()
		return ""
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

// stderrSince reads what claude wrote to its stderr file since [from], its last
// 600 bytes, trimmed. A line of the control protocol, as a debug log writes,
// is left out: it can name the account.
func stderrSince(path string, from int64) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || st.Size() <= from {
		return ""
	}
	// Far more than is kept, so a line is judged whole, not by its end.
	start := max(from, st.Size()-stderrScanSize)
	b := make([]byte, st.Size()-start)
	n, _ := f.ReadAt(b, start)
	lines := strings.Split(string(b[:n]), "\n")
	if start > from {
		lines = lines[1:] // the end of a line, whatever it was
	}
	lines = slices.DeleteFunc(lines, func(l string) bool { return controlWords.MatchString(l) })
	out := strings.Join(lines, "\n")
	if len(out) > 600 {
		out = out[len(out)-600:]
	}
	return strings.TrimSpace(out)
}

// reasonBackground: claude refusing to resume a session that still runs as a
// background session elsewhere.
func reasonBackground(stderr string) bool {
	return strings.Contains(stderr, "running in the background")
}

func hasFlag(args []string, flag string) bool {
	for _, a := range args {
		if a == flag || strings.HasPrefix(a, flag+"=") {
			return true
		}
	}
	return false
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
