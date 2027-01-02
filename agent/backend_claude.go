package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"
)

// ClaudeBackend runs Claude Code (`claude -p --input-format stream-json ...`)
// behind the Backend interface, preserving the existing stream-json protocol,
// environment, settings, and stderr diagnostics.
type ClaudeBackend struct {
	s            *server
	backendID    string
	profileID    string
	claude       string
	claudeSource string
	extra        []string
	errf         *os.File
	onEvent      BackendEventHandler

	stdinMu     sync.Mutex
	stdin       io.WriteCloser
	stdinClosed bool

	childMu   sync.Mutex
	child     *exec.Cmd
	childDone chan struct{}
}

func newClaudeBackend(s *server, kept *meta, extra []string, onEvent BackendEventHandler) (*ClaudeBackend, error) {
	return newClaudeAPIBackend(s, kept, extra, onEvent, BackendClaude, "")
}

func newClaudeAPIBackend(s *server, kept *meta, extra []string, onEvent BackendEventHandler, backendID, profileID string) (*ClaudeBackend, error) {
	if profileID != "" {
		if _, _, err := lookupProvider(profileID); err != nil {
			return nil, err
		}
	}
	claude, claudeSource, err := findClaudeSource()
	if err != nil {
		if kept == nil || kept.ClaudePath == "" {
			return nil, err
		}
		claude, claudeSource = kept.ClaudePath, kept.ClaudeSource
	}
	stderrPath := filepath.Join(s.dir, "claude.err")
	if st, err := os.Stat(stderrPath); err == nil && st.Size() > stderrKeepSize {
		os.Remove(stderrPath)
	}
	errf, err := os.OpenFile(stderrPath, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return nil, err
	}
	done := make(chan struct{})
	close(done)
	if backendID == "" {
		backendID = BackendClaude
	}
	return &ClaudeBackend{
		s:            s,
		backendID:    backendID,
		profileID:    profileID,
		claude:       claude,
		claudeSource: claudeSource,
		extra:        extra,
		errf:         errf,
		onEvent:      onEvent,
		stdinClosed:  true,
		childDone:    done,
	}, nil
}

func (b *ClaudeBackend) closeResources() {
	if b.errf != nil {
		b.errf.Close()
	}
}

func (b *ClaudeBackend) ID() string {
	if b.backendID != "" {
		return b.backendID
	}
	return BackendClaude
}

func (b *ClaudeBackend) Capabilities() BackendCapabilities {
	return BackendCapabilities{
		Backend:           b.ID(),
		Modes:             []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"},
		SupportsBypass:    true,
		SupportsUltracode: true,
		SupportsEffort:    true,
	}
}

func (b *ClaudeBackend) stripForkFlag() {
	b.childMu.Lock()
	b.extra = stripFlag(b.extra, "--fork-session")
	b.childMu.Unlock()
}

func (b *ClaudeBackend) ensureForkFlag() {
	b.childMu.Lock()
	if !hasFlag(b.extra, "--fork-session") {
		b.extra = append(append([]string(nil), b.extra...), "--fork-session")
	}
	b.childMu.Unlock()
}

// Start (re)starts claude for s.meta's session in s.meta.Cwd: a new session
// with --session-id the first time, --resume afterwards.
func (b *ClaudeBackend) Start(resume bool) error {
	s := b.s
	m := s.meta
	s.mu.Lock()
	perm := m.PermMode
	s.childPerm = perm
	model, effort := m.Model, m.Effort
	// A model claude has not taken yet is asked for once it is up (picks.go).
	if from, kept := m.PickedFrom["model"]; kept {
		model = from
	}
	s.childEffort = effort
	folder := folderOf(m.Cwd)
	s.folder = folder
	// Read before the start: a sign-in that lands while claude comes up is not
	// taken as read by it.
	s.childSignIn = signInStamp()
	s.mu.Unlock()

	var providerBaseURL, providerAPIKey string
	if b.profileID != "" {
		profile, apiKey, err := lookupProvider(b.profileID)
		if err != nil {
			return err
		}
		providerBaseURL, providerAPIKey = profile.BaseURL, apiKey
		if model == "" && profile.DefaultModel != "" {
			model = profile.DefaultModel
		}
	}

	cargs := []string{"-p", "--input-format", "stream-json", "--output-format", "stream-json",
		"--verbose", "--permission-prompt-tool", "stdio"}
	if resume {
		resumeID := m.SessionID
		if resumeID == "" && m.ForkOf != "" {
			resumeID = m.ForkOf
		}
		cargs = append(cargs, "--resume", resumeID)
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
	// The databases the app holds (#548), this tab's read-only conversation
	// ledger (#1413), and the cross-backend Worker Bus (#1410, #1557), as stdio
	// MCP servers. Allowed up front: db asks on the device when needed,
	// wren-history is read-only for (ws, tab), and bus_ask approval gates are
	// strictly human-approved relay events (never MCP tools).
	if f, allowed, err := agentMCPFile(s.dir, m.Ws, m.Tab); err == nil && len(allowed) > 0 {
		cargs = append(cargs, "--mcp-config", f)
		for _, tool := range allowed {
			cargs = append(cargs, "--allowedTools", tool)
		}
	}
	settingsID := m.SessionID
	if settingsID == "" && m.ForkOf != "" {
		settingsID = m.ForkOf
	}
	cargs = append(cargs, s.settingsArgs(settingsID, folder)...)
	b.childMu.Lock()
	extra := append([]string(nil), b.extra...)
	b.childMu.Unlock()
	cargs = append(cargs, extra...)

	var errFrom int64
	if st, err := b.errf.Stat(); err == nil {
		errFrom = st.Size()
	}
	cmd := exec.Command(b.claude, cargs...)
	cmd.Dir = m.Cwd
	// Into the folder the rules were compared with, whatever a link says by
	// now. Not on Windows, where a folder keeps the spelling it was given and
	// claude files a session by it.
	if folder != "" && runtime.GOOS != "windows" {
		cmd.Dir = folder
	}
	baseEnv := busWorkerChildEnv(childEnv(), m.SpawnedByBus)
	if b.profileID != "" {
		// Custom Anthropic-compatible API endpoint: inject ANTHROPIC_BASE_URL
		// and ANTHROPIC_API_KEY strictly via child env after stripping any
		// inherited Anthropic/Claude OAuth credentials.
		cmd.Env = s.jobsEnv(applyClaudeAPIEnv(baseEnv, providerBaseURL, providerAPIKey))
	} else {
		// A long-lived sign-in the person saved for this host (claude setup-token):
		// read afresh at each start, so a retry after saving picks it up.
		cmd.Env = s.jobsEnv(append(baseEnv, claudeEnv()...))
	}
	cmd.Stderr = b.errf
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
	b.stdinMu.Lock()
	b.stdin, b.stdinClosed = stdin, false
	for _, l := range asks {
		stdin.Write(append(l, '\n'))
	}
	b.stdinMu.Unlock()
	b.childMu.Lock()
	b.child, b.childDone = cmd, done
	b.childMu.Unlock()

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

	b.onEvent(BackendEvent{
		Kind: BackendEventStarted,
		Started: BackendStarted{
			PID:     cmd.Process.Pid,
			Resumed: resume,
			Version: m.ClaudeVersion,
			Path:    m.ClaudePath,
			Diag:    diag,
		},
	})

	go b.runPump(cmd, stdout, errFrom, done)
	return nil
}

func (b *ClaudeBackend) runPump(cmd *exec.Cmd, stdout io.Reader, errFrom int64, done chan struct{}) {
	b.pump(stdout)
	waitErr := cmd.Wait()
	ex := BackendExit{}
	var ee *exec.ExitError
	if errors.As(waitErr, &ee) {
		ex.Code = ee.ExitCode()
		if ws, ok := ee.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
			ex.Signal = ws.Signal().String()
		}
	}
	// Why it went, in claude's own words, when it said: an exit with no
	// reason is the thing nobody can act on.
	if tail := stderrSince(b.errf.Name(), errFrom); tail != "" {
		ex.Stderr = tail
		if reasonBackground(tail) {
			ex.Reason = "running_in_background"
		}
	}
	b.onEvent(BackendEvent{Kind: BackendEventExit, Exit: ex})
	close(done)
}

// pump reads Claude's stdout until it closes, delivering each non-empty line
// to the relay server.
func (b *ClaudeBackend) pump(r io.Reader) {
	br := bufio.NewReaderSize(r, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		line = bytes.TrimRight(line, "\r\n")
		if len(line) > 0 {
			b.onEvent(BackendEvent{Kind: BackendEventLine, Line: line})
		}
		if err != nil {
			return
		}
	}
}

func (b *ClaudeBackend) SendUser(line []byte) bool {
	return b.WriteRaw(line)
}

func (b *ClaudeBackend) AnswerPermission(line []byte) bool {
	return b.WriteRaw(line)
}

func (b *ClaudeBackend) SetModel(rid, model string) bool {
	line, _ := json.Marshal(map[string]any{
		"type":       "control_request",
		"request_id": rid,
		"request":    map[string]any{"subtype": "set_model", "model": model},
	})
	return b.WriteRaw(line)
}

func (b *ClaudeBackend) SetPermissionMode(rid, mode string) bool {
	line, _ := json.Marshal(map[string]any{
		"type":       "control_request",
		"request_id": rid,
		"request":    map[string]any{"subtype": "set_permission_mode", "mode": mode},
	})
	return b.WriteRaw(line)
}

func (b *ClaudeBackend) SetEffort(rid string, effort any) bool {
	line, _ := json.Marshal(map[string]any{
		"type":       "control_request",
		"request_id": rid,
		"request": map[string]any{
			"subtype":  "apply_flag_settings",
			"settings": map[string]any{"effortLevel": effort},
		},
	})
	return b.WriteRaw(line)
}

func (b *ClaudeBackend) Interrupt(rid string, sendNow bool, messageUUID string) bool {
	req := map[string]any{"subtype": "interrupt"}
	if sendNow {
		req["send_now"] = true
		if messageUUID != "" && len(messageUUID) <= messageUUIDLimit {
			req["message_uuid"] = messageUUID
		}
	}
	line, _ := json.Marshal(map[string]any{
		"type":       "control_request",
		"request_id": rid,
		"request":    req,
	})
	return b.WriteRaw(line)
}

// WriteRaw writes one NDJSON line to claude's stdin.
func (b *ClaudeBackend) WriteRaw(line []byte) bool {
	b.stdinMu.Lock()
	defer b.stdinMu.Unlock()
	if b.stdinClosed || b.stdin == nil {
		return false
	}
	buf := make([]byte, 0, len(line)+1)
	buf = append(append(buf, line...), '\n')
	_, err := b.stdin.Write(buf)
	return err == nil
}

func (b *ClaudeBackend) Close() error {
	b.stdinMu.Lock()
	defer b.stdinMu.Unlock()
	if b.stdinClosed || b.stdin == nil {
		return nil
	}
	b.stdinClosed = true
	return b.stdin.Close()
}

func (b *ClaudeBackend) Kill(hard bool) {
	b.childMu.Lock()
	c := b.child
	b.childMu.Unlock()
	if c != nil && c.Process != nil {
		killGroup(c.Process.Pid, hard)
	}
}

func (b *ClaudeBackend) Done() <-chan struct{} {
	b.childMu.Lock()
	defer b.childMu.Unlock()
	return b.childDone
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
	if interactive := interactiveInfo(); interactive["PATH"] != "" {
		name := "claude"
		if runtime.GOOS == "windows" {
			name = "claude.exe"
		}
		for _, dir := range filepath.SplitList(interactive["PATH"]) {
			if dir == "" {
				continue
			}
			cand := filepath.Join(dir, name)
			if isExec(cand) {
				return cand, "login shell", nil
			}
		}
	}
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
