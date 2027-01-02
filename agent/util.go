package main

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"
)

var idRe = regexp.MustCompile(`^[a-z0-9-]{1,64}$`)

func validID(s string) bool { return idRe.MatchString(s) }

func home() string {
	// On Windows HOME, when something sets it (Git's bash does), is an
	// MSYS path; the profile folder is USERPROFILE.
	if runtime.GOOS == "windows" {
		if h := os.Getenv("USERPROFILE"); h != "" {
			return h
		}
	}
	if h := os.Getenv("HOME"); h != "" {
		return h
	}
	h, _ := os.UserHomeDir()
	return h
}

func stateRoot() string  { return stateBase() }
func agentsRoot() string { return filepath.Join(stateRoot(), "agents") }
func agentDir(ws, tab string) string {
	return filepath.Join(agentsRoot(), ws, tab)
}
func wsRoot() string { return filepath.Join(dataRoot(), "workspaces") }

func printJSON(v any) int {
	b, _ := json.Marshal(v)
	fmt.Fprintln(os.Stdout, string(b))
	return 0
}

// fail prints {"error":msg} on stdout (the app reads stdout) and returns code.
func fail(code int, format string, a ...any) int {
	msg := fmt.Sprintf(format, a...)
	printJSON(map[string]any{"error": msg})
	fmt.Fprintln(os.Stderr, "jeansh-agent:", msg)
	return code
}

func newFlags(name string) *flag.FlagSet {
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	return fs
}

func uuidV4() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}

func now() string { return time.Now().UTC().Format("2006-01-02T15:04:05.000Z") }

// mkPrivDirs creates dir and every missing level below base as 0700.
func mkPrivDirs(base, dir string) error {
	rel, err := filepath.Rel(base, dir)
	if err != nil || strings.HasPrefix(rel, "..") {
		return errors.New("bad dir")
	}
	cur := base
	if err := os.MkdirAll(base, 0o700); err != nil {
		return err
	}
	if err := os.Chmod(base, 0o700); err != nil {
		return err
	}
	if rel == "." {
		return nil
	}
	for _, p := range strings.Split(rel, string(filepath.Separator)) {
		cur = filepath.Join(cur, p)
		if err := os.Mkdir(cur, 0o700); err != nil && !os.IsExist(err) {
			return err
		}
		if err := os.Chmod(cur, 0o700); err != nil {
			return err
		}
	}
	return nil
}

// writeFileAtomic writes data to path via a 0600 temp file and a rename.
func writeFileAtomic(path string, data []byte) error {
	tmp := fmt.Sprintf("%s.tmp-%d-%x", path, os.Getpid(), time.Now().UnixNano())
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := replaceFile(tmp, path); err != nil {
		os.Remove(tmp)
		return err
	}
	return nil
}

// replaceFile renames tmp over path.
func replaceFile(tmp, path string) error {
	err := os.Rename(tmp, path)
	// Windows refuses a rename over a file another process has open for a
	// moment (a reader of the same workspace); a few tries get past it.
	for i := 0; err != nil && runtime.GOOS == "windows" && i < 20; i++ {
		time.Sleep(10 * time.Millisecond)
		err = os.Rename(tmp, path)
	}
	return err
}

// lockFile takes an exclusive flock on path (created 0600). With nonblock it
// reports ok=false instead of waiting when somebody else holds it.
func lockFile(path string, nonblock bool) (f *os.File, ok bool, err error) {
	f, err = os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return nil, false, err
	}
	got, err := tryLock(f, nonblock)
	if err != nil {
		f.Close()
		return nil, false, err
	}
	if !got {
		f.Close()
		return nil, false, nil
	}
	return f, true, nil
}

// agentRunning reports whether a daemon holds the agent's lock.
func agentRunning(dir string) bool {
	if _, err := os.Stat(filepath.Join(dir, "lock")); err != nil {
		return false
	}
	f, ok, err := lockFile(filepath.Join(dir, "lock"), true)
	if err != nil {
		return false
	}
	if ok {
		f.Close()
		return false
	}
	return true
}

// expandHome turns a leading ~ into $HOME.
func expandHome(p string) string {
	if runtime.GOOS == "windows" && sftpDrivePath(p) {
		p = p[1:]
	}
	if p == "~" {
		return home()
	}
	if strings.HasPrefix(p, "~/") || (runtime.GOOS == "windows" && strings.HasPrefix(p, `~\`)) {
		return filepath.Join(home(), p[2:])
	}
	return p
}

type slashCommandInfo struct {
	Name         string   `json:"name"`
	Description  string   `json:"description,omitempty"`
	ArgumentHint string   `json:"argumentHint,omitempty"`
	Aliases      []string `json:"aliases,omitempty"`
	Builtin      bool     `json:"builtin,omitempty"`
}

type backendStateEntry struct {
	SessionID     string             `json:"session_id,omitempty"`
	DeliveredSeq  int64              `json:"delivered_seq,omitempty"`
	CompletedSeq  int64              `json:"completed_seq,omitempty"`
	Model         string             `json:"model,omitempty"`
	PermMode      string             `json:"permission_mode,omitempty"`
	Effort        string             `json:"effort,omitempty"`
	Ultracode     *bool              `json:"ultracode,omitempty"`
	ContextWindow int                `json:"context_window,omitempty"`
	ContextUsed   int                `json:"context_used,omitempty"`
	SlashCommands []slashCommandInfo `json:"slash_commands,omitempty"`
}

type meta struct {
	Ws              string                        `json:"ws"`
	Tab             string                        `json:"tab"`
	Backend         string                        `json:"backend,omitempty"`
	SessionID       string                        `json:"session_id"`
	// ForkOf holds the source session id while a forked agent has not yet
	// received its own session id from Claude's init event, so a restart
	// never resumes the source session in two agents.
	ForkOf          string                        `json:"fork_of,omitempty"`
	BackendSessions map[string]string             `json:"backend_sessions,omitempty"`
	BackendState    map[string]*backendStateEntry `json:"backend_state,omitempty"`
	Cwd             string                        `json:"cwd"`
	Name            string                        `json:"name,omitempty"`
	Model           string                        `json:"model,omitempty"`
	PermMode        string                        `json:"permission_mode,omitempty"`
	Effort          string                        `json:"effort,omitempty"`
	Ultracode       bool                          `json:"ultracode,omitempty"`
	Started         string                        `json:"started"`
	// The jeansh-agent the relay runs; none from a relay older than reloads.
	HelperVersion string `json:"helper_version,omitempty"`
	ClaudeVersion string `json:"claude_version,omitempty"`
	ClaudePath    string `json:"claude_path,omitempty"`
	ClaudeSource  string `json:"claude_source,omitempty"`
	// Commands running under a supervisor.
	Jobs int `json:"jobs,omitempty"`
	// The installed claude, when it is no longer the running one.
	ClaudeInstalled string `json:"claude_installed,omitempty"`
	// The version a restart was last made for: one try each.
	ClaudeReloadFor string `json:"claude_reload_for,omitempty"`
	Pid             int    `json:"pid,omitempty"`
	ClaudePid       int    `json:"claude_pid,omitempty"`
	State           string `json:"state,omitempty"` // running | sleeping | waking | exited
	Idle            string `json:"idle,omitempty"`  // the idle time this agent started with (informational)
	// This agent's own "sleep when idle for": "" follows the host's, "0s" is never.
	IdleOverride string `json:"idle_override,omitempty"`
	// This agent's own "continue when the usage limit resets": "" follows the
	// host's, "on" or "off". And, kept current for `list`, what a turn the limit
	// cut off waits for ("waiting", or why not: limit.go) and when it goes on.
	LimitContinue string `json:"limit_continue,omitempty"`
	Limit         string `json:"limit,omitempty"`
	LimitAt       int64  `json:"limit_at,omitempty"` // unix ms
	// What keeps it awake and when it sleeps, kept current by the relay for `list`.
	Bg             int    `json:"bg,omitempty"`              // background tasks running
	Cron           int    `json:"cron,omitempty"`            // scheduled jobs (CronCreate, /loop, ScheduleWakeup) alive
	NextRun        int64  `json:"next_run,omitempty"`        // unix ms the soonest of them runs next
	SleepAt        int64  `json:"sleep_at,omitempty"`        // unix ms it will sleep, 0 when something holds it or it never does
	RestartPending string `json:"restart_pending,omitempty"` // a permission mode waiting for the tasks to finish
	// What it is doing now, kept current by the relay for `list`. Turn is a
	// pointer so that a relay from before it reads as unknown, not as idle.
	Turn     *bool `json:"turn,omitempty"`   // a turn is running
	Asking   int   `json:"asking,omitempty"` // permission asks nobody has answered
	Spoken   *bool `json:"spoken,omitempty"` // whether any conversation message exists yet
	// Bus worker isolation flags (#1416): set on tabs spawned via bus_spawn.
	SpawnedByBus bool `json:"spawned_by_bus,omitempty"`
	BusReadOnly  bool `json:"bus_read_only,omitempty"`
	Exited   bool  `json:"exited,omitempty"`
	ExitCode *int  `json:"exit_code,omitempty"`
	// The agent's sessions before this one, oldest first, for `prompts`.
	Past []string `json:"past_sessions,omitempty"`
	// What claude last had of each setting ("model", "effort", "ultracode")
	// picked while it could not be told (picks.go): there until claude answers.
	PickedFrom map[string]string `json:"picked_from,omitempty"`
	// Last known slash commands for the active backend, persisted across sleep
	// and relay restarts so clients can render `/` without waiting.
	SlashCommands []slashCommandInfo `json:"slash_commands,omitempty"`
}

// readFileRetry reads a file that writeFileAtomic rewrites. On Windows a read
// that meets the rename is refused ("being used by another process") about one
// time in five hundred while the file is busy; without a few tries an agent
// drops out of `list` for a moment and a hook does not find it.
func readFileRetry(path string) ([]byte, error) {
	b, err := os.ReadFile(path)
	for i := 0; err != nil && !os.IsNotExist(err) && runtime.GOOS == "windows" && i < 20; i++ {
		time.Sleep(10 * time.Millisecond)
		b, err = os.ReadFile(path)
	}
	return b, err
}

func readMeta(dir string) (*meta, error) {
	b, err := readFileRetry(filepath.Join(dir, "meta.json"))
	if err != nil {
		return nil, err
	}
	var m meta
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	m.Backend = normalizeBackend(m.Backend)
	return &m, nil
}

func writeMeta(dir string, m *meta) error {
	if old, err := readMeta(dir); err == nil {
		keepPast(old, m)
	}
	b, _ := json.MarshalIndent(m, "", " ")
	return writeFileAtomic(filepath.Join(dir, "meta.json"), append(b, '\n'))
}

// backendState returns the persisted per-backend state entry for backend,
// creating and seeding it if absent.
func (m *meta) backendState(backend string) *backendStateEntry {
	backend = normalizeBackend(backend)
	if m.BackendState == nil {
		m.BackendState = map[string]*backendStateEntry{}
	}
	st := m.BackendState[backend]
	if st == nil {
		st = &backendStateEntry{}
		if m.BackendSessions != nil && m.BackendSessions[backend] != "" {
			st.SessionID = m.BackendSessions[backend]
		}
		if normalizeBackend(m.Backend) == backend {
			if st.SessionID == "" {
				st.SessionID = m.SessionID
			}
			st.Model = m.Model
			st.PermMode = m.PermMode
			st.Effort = m.Effort
			u := m.Ultracode
			st.Ultracode = &u
			if len(m.SlashCommands) > 0 {
				st.SlashCommands = append([]slashCommandInfo(nil), m.SlashCommands...)
			}
		}
		m.BackendState[backend] = st
	}
	return st
}

// syncActiveBackendState copies top-level active settings (SessionID, Model,
// PermMode, Effort, Ultracode) into BackendState[active] and BackendSessions
// so per-backend state and top-level legacy fields stay in sync.
func (m *meta) syncActiveBackendState() {
	active := normalizeBackend(m.Backend)
	st := m.backendState(active)
	if m.SessionID != "" {
		st.SessionID = m.SessionID
		if m.BackendSessions == nil {
			m.BackendSessions = map[string]string{}
		}
		m.BackendSessions[active] = m.SessionID
	}
	st.Model = m.Model
	st.PermMode = m.PermMode
	st.Effort = m.Effort
	u := m.Ultracode
	st.Ultracode = &u
	if len(m.SlashCommands) > 0 {
		st.SlashCommands = append([]slashCommandInfo(nil), m.SlashCommands...)
	}
}

// applyBackendStateToTopLevel switches m.Backend to backend and restores its
// stored per-backend settings into the top-level compatibility fields.
func (m *meta) applyBackendStateToTopLevel(backend string) {
	backend = normalizeBackend(backend)
	m.Backend = backend
	st := m.backendState(backend)
	m.SessionID = st.SessionID
	if st.SessionID != "" {
		if m.BackendSessions == nil {
			m.BackendSessions = map[string]string{}
		}
		m.BackendSessions[backend] = st.SessionID
	}
	m.Model = st.Model
	m.PermMode = st.PermMode
	m.Effort = st.Effort
	if st.Ultracode != nil {
		m.Ultracode = *st.Ultracode
	} else {
		m.Ultracode = false
	}
	if len(st.SlashCommands) > 0 {
		m.SlashCommands = append([]slashCommandInfo(nil), st.SlashCommands...)
	} else {
		m.SlashCommands = nil
	}
}

// resetBackendWatermarks zeroes DeliveredSeq, CompletedSeq, and ContextUsed
// for backend when starting or re-seeding a fresh native session.
func (m *meta) resetBackendWatermarks(backend string) {
	st := m.backendState(backend)
	st.DeliveredSeq = 0
	st.CompletedSeq = 0
	st.ContextUsed = 0
}

// setBackendSession records sid as the session ID for backend and keeps
// BackendState, BackendSessions, and top-level SessionID synced.
func (m *meta) setBackendSession(backend, sid string) {
	backend = normalizeBackend(backend)
	if sid == "" {
		return
	}
	if m.BackendSessions == nil {
		m.BackendSessions = map[string]string{}
	}
	m.BackendSessions[backend] = sid
	st := m.backendState(backend)
	st.SessionID = sid
	if normalizeBackend(m.Backend) == backend {
		m.SessionID = sid
	}
}

// sessionForBackend returns the persisted session ID for backend, falling back
// to BackendSessions and top-level SessionID for legacy meta.json files.
func (m *meta) sessionForBackend(backend string) string {
	backend = normalizeBackend(backend)
	if m.BackendState != nil {
		if st := m.BackendState[backend]; st != nil && st.SessionID != "" {
			return st.SessionID
		}
	}
	if m.BackendSessions != nil {
		if sid := m.BackendSessions[backend]; sid != "" {
			return sid
		}
	}
	if normalizeBackend(m.Backend) == backend {
		return m.SessionID
	}
	return ""
}

// ownsSession reports whether session is owned by this tab on any backend
// (top-level SessionID, BackendSessions, or BackendState).
func (m *meta) ownsSession(session string) bool {
	if m == nil || session == "" {
		return false
	}
	if m.SessionID == session {
		return true
	}
	for _, sid := range m.BackendSessions {
		if sid == session {
			return true
		}
	}
	for _, st := range m.BackendState {
		if st != nil && st.SessionID == session {
			return true
		}
	}
	return false
}

// allSessionIDs returns all non-empty session IDs owned by this tab across
// top-level SessionID, BackendSessions, and BackendState (deduplicated).
func (m *meta) allSessionIDs() []string {
	if m == nil {
		return nil
	}
	seen := map[string]bool{}
	var out []string
	add := func(sid string) {
		if sid != "" && !seen[sid] {
			seen[sid] = true
			out = append(out, sid)
		}
	}
	add(m.SessionID)
	for _, sid := range m.BackendSessions {
		add(sid)
	}
	for _, st := range m.BackendState {
		if st != nil {
			add(st.SessionID)
		}
	}
	return out
}

// sftpDrivePath: Windows OpenSSH's SFTP names a drive as /C:/Users/me, which
// is how a file picker over SFTP hands a folder back.
func sftpDrivePath(p string) bool {
	return len(p) >= 3 && p[0] == '/' && p[2] == ':' &&
		(p[1] >= 'A' && p[1] <= 'Z' || p[1] >= 'a' && p[1] <= 'z')
}
