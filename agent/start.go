package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// splitDashDash returns args before and after a bare "--".
func splitDashDash(args []string) (before, after []string) {
	for i, a := range args {
		if a == "--" {
			return args[:i], args[i+1:]
		}
	}
	return args, nil
}

func cmdStart(args []string) int {
	if code, handled := tryDaemonStart(args, false); handled {
		return code
	}
	return startAgent(args, false)
}

// startAgent is cmdStart. The answer says `was_running` when the agent was
// there before this call, existed saying so for one with no relay up: whoever
// asked did not make it, and must not stop it as their own.
func startAgent(args []string, existed bool) int {
	args, extra := splitDashDash(args)
	fs := newFlags("start")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	cwd := fs.String("cwd", "", "")
	name := fs.String("name", "", "")
	model := fs.String("model", "", "")
	perm := fs.String("permission-mode", "", "")
	effort := fs.String("effort", "", "")
	backend := fs.String("backend", "", "")
	provider := fs.String("provider", "", "")
	resume := fs.String("resume", "", "")
	idle := fs.String("idle", "", "")
	via := fs.String("via", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "start: %v", err)
	}
	if *provider != "" {
		if !validID(*provider) {
			return fail(2, "start: --provider must match [a-z0-9-]{1,64}")
		}
		target := BackendClaudeAPIPrefix + *provider
		if profile, _, err := lookupProvider(*provider); err == nil {
			target = backendIDForProvider(profile)
		}
		if *backend != "" && *backend != target {
			return fail(2, "start: --backend %q conflicts with --provider %q", *backend, *provider)
		}
		*backend = target
	}
	backendID, err := parseBackend(*backend)
	if err != nil {
		return fail(2, "start: %v", err)
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "start: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	if *effort != "" && !effortOK[*effort] {
		return fail(2, "start: --effort must be low, medium, high, xhigh or max")
	}
	if *resume != "" && !validSessionForBackend(backendID, *resume) {
		return fail(2, "start: --resume is not a session id")
	}
	if *cwd == "" {
		return fail(2, "start: --cwd is required")
	}
	abs, err := filepath.Abs(expandHome(*cwd))
	if err != nil {
		return fail(2, "start: bad --cwd: %v", err)
	}
	if st, err := os.Stat(abs); err != nil || !st.IsDir() {
		return fail(2, "start: --cwd %q is not a folder", *cwd)
	}
	dir := agentDir(*ws, *tab)
	if err := mkPrivDirs(agentsRoot(), dir); err != nil {
		return fail(1, "start: %v", err)
	}
	agent := *ws + "/" + *tab
	replaceOldRelay(*ws, *tab)
	if agentRunning(dir) {
		m, err := readMeta(dir)
		if err != nil || !m.Exited {
			return printRunning(dir, agent)
		}
		// Claude exited but the relay lingers for attached clients: end it so
		// this start brings the agent back.
		if _, err := stopDaemon(dir); err != nil {
			return fail(1, "start: %v", err)
		}
	}

	sid := *resume
	if sid == "" {
		// A relay that left while its agent slept comes back from meta.
		if m, err := readMeta(dir); err == nil {
			if m.SessionID == "" && m.ForkOf != "" {
				// Pending fork whose relay died before init: keep ForkOf separate
				// and resume with --fork-session, never storing the source id.
				sid, *resume = m.ForkOf, m.ForkOf
				if !hasFlag(extra, "--fork-session") {
					extra = append(append([]string(nil), extra...), "--fork-session")
				}
				if *backend == "" && m.Backend != "" {
					backendID = normalizeBackend(m.Backend)
				}
			} else if m.State == "sleeping" && m.SessionID != "" {
				sid, *resume = m.SessionID, m.SessionID
				if *backend == "" && m.Backend != "" {
					backendID = normalizeBackend(m.Backend)
				}
			} else {
				sid = uuidV4()
			}
		} else {
			sid = uuidV4()
		}
	}
	isForkStart := *resume != "" && hasFlag(extra, "--fork-session")
	os.Remove(filepath.Join(dir, "ready"))
	os.Remove(filepath.Join(dir, "startup.err"))
	self, err := os.Executable()
	if err != nil {
		return fail(1, "start: %v", err)
	}
	sargs := []string{"_serve", "--ws", *ws, "--tab", *tab, "--cwd", abs, "--session", sid, "--backend", backendID}
	if *resume != "" {
		sargs = append(sargs, "--resume")
	}
	if *name != "" {
		sargs = append(sargs, "--name", *name)
	}
	if *model != "" {
		sargs = append(sargs, "--model", *model)
	}
	if *perm != "" {
		sargs = append(sargs, "--permission-mode", *perm)
	}
	if *effort != "" {
		sargs = append(sargs, "--effort", *effort)
	}
	if *idle != "" {
		if _, err := idleAfter(*idle); err != nil {
			return fail(2, "start: %v", err)
		}
		sargs = append(sargs, "--idle", *idle)
	}
	if len(extra) > 0 {
		sargs = append(sargs, "--")
		sargs = append(sargs, extra...)
	}
	exited, err := spawnRelay(dir, *ws, *tab, self, sargs, *via)
	if err != nil {
		return fail(1, "start: %v", err)
	}

	deadline := time.After(20 * time.Second)
	tick := time.NewTicker(25 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-tick.C:
			if _, err := os.Stat(filepath.Join(dir, "ready")); err == nil {
				outSid := sid
				outForkOf := ""
				if isForkStart {
					outSid = ""
					outForkOf = sid
				}
				if m, err := readMeta(dir); err == nil {
					if m.SessionID != "" {
						outSid = m.SessionID
						outForkOf = ""
					} else if m.ForkOf != "" {
						outSid = ""
						outForkOf = m.ForkOf
					}
				}
				resp := map[string]any{"session_id": outSid, "agent": agent, "was_running": existed}
				if outForkOf != "" {
					resp["fork_of"] = outForkOf
				}
				return printJSON(resp)
			}
		case <-exited:
			if b, err := os.ReadFile(filepath.Join(dir, "startup.err")); err == nil && len(b) > 0 {
				return fail(1, "%s", strings.TrimSpace(string(b)))
			}
			if agentRunning(dir) { // lost a race with another start
				return printRunning(dir, agent)
			}
			return fail(1, "start: the agent exited while starting (see %s)", filepath.Join(dir, "agent.err"))
		case <-deadline:
			return fail(1, "start: the agent did not become ready in 20 s")
		}
	}
}

// spawnRelay launches `self sargs` as the agent's relay, detached. exited is
// closed when it ends. A relay started here is waited for, so one that dies
// while the caller still runs leaves no zombie, and never released: Release
// beside that Wait is a data race. One that outlives the caller goes on alone.
func spawnRelay(dir, ws, tab, self string, sargs []string, via string) (exited <-chan struct{}, err error) {
	errf, err := os.OpenFile(filepath.Join(dir, "agent.err"), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return nil, err
	}
	defer errf.Close()
	if tmux := findTmux(); launchVia(hostOS(), viaMode(via), tmuxServerUp(tmux)) == viaTmux {
		if gone, terr := startInTmux(tmux, dir, ws, tab, self, sargs); terr == nil {
			return gone, nil
		}
	}
	var cmd *exec.Cmd
	for _, attr := range daemonAttrs() {
		cmd = exec.Command(self, sargs...)
		cmd.Dir = dir
		cmd.Stdout, cmd.Stderr = errf, errf
		cmd.SysProcAttr = attr
		if err = cmd.Start(); err == nil {
			break
		}
	}
	if err != nil {
		return nil, err
	}
	done := make(chan struct{})
	go func(c *exec.Cmd) { c.Wait(); close(done) }(cmd)
	return done, nil
}

// metaWait is how long a start waits for the meta of an agent that holds its
// lock but is still setting up (JEANSH_AGENT_META_WAIT overrides, for tests).
func metaWait() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_META_WAIT")); err == nil && d > 0 {
		return d
	}
	return 5 * time.Second
}

func printRunning(dir, agent string) int {
	deadline := time.Now().Add(metaWait())
	for {
		m, err := readMeta(dir)
		if err == nil && (m.SessionID != "" || m.ForkOf != "") {
			resp := map[string]any{"session_id": m.SessionID, "agent": agent, "was_running": true}
			if m.SessionID == "" && m.ForkOf != "" {
				resp["fork_of"] = m.ForkOf
			}
			return printJSON(resp)
		}
		if !agentRunning(dir) {
			return fail(1, "start: the agent stopped before it wrote its meta")
		}
		if time.Now().After(deadline) {
			if err == nil {
				err = fmt.Errorf("no session id yet")
			}
			return fail(1, "start: agent is running but has no meta after %v: %v", metaWait(), err)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// validSession accepts what Claude Code uses for session ids: a UUID.
func validSession(s string) bool {
	if len(s) != 36 {
		return false
	}
	for i, c := range s {
		switch {
		case i == 8 || i == 13 || i == 18 || i == 23:
			if c != '-' {
				return false
			}
		case (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'):
		default:
			return false
		}
	}
	return true
}

// validSessionForBackend validates a --resume session id for backend: strict
// UUID for Claude Code, and safe opaque identifiers ([A-Za-z0-9._-]{1,128})
// for non-Claude backends such as ACP/agy.
func validSessionForBackend(backend, s string) bool {
	if isClaudeBackend(normalizeBackend(backend)) {
		return validSession(s)
	}
	if len(s) == 0 || len(s) > 128 {
		return false
	}
	for _, c := range s {
		switch {
		case (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'):
		case c == '.' || c == '_' || c == '-':
		default:
			return false
		}
	}
	return true
}

func cmdList(args []string) int {
	if code, handled := tryDaemonList(args, false); handled {
		return code
	}
	fs := newFlags("list")
	only := fs.String("ws", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "list: %v", err)
	}
	type row struct {
		Ws        string `json:"ws"`
		Tab       string `json:"tab"`
		Backend   string `json:"backend"`
		Session   string `json:"session"`
		ForkOf    string `json:"fork_of,omitempty"`
		Pid       int    `json:"pid"`
		ClaudePid int    `json:"claude_pid"`
		Alive     bool   `json:"alive"`
		State     string `json:"state"`
		// What the agent sleeps after (0 never), its own setting ("" follows
		// the host), what holds it awake and when it will sleep.
		IdleSecs       int64  `json:"idle_secs"`
		IdleSet        string `json:"idle_set,omitempty"`
		Bg             int    `json:"bg,omitempty"`
		Cron           int    `json:"cron,omitempty"`
		NextRun        int64  `json:"next_run,omitempty"`
		SleepAt        int64  `json:"sleep_at,omitempty"`
		RestartPending string `json:"restart_pending,omitempty"`
		// A turn running, and permission asks waiting: a running agent only.
		Turn   *bool `json:"turn,omitempty"`
		Asking int   `json:"asking,omitempty"`
		Spoken *bool `json:"spoken,omitempty"`
		// Commands running under a supervisor, alive whether claude is or not.
		Jobs            int    `json:"jobs,omitempty"`
		ClaudeInstalled string `json:"claude_installed,omitempty"`
		// A turn the usage limit cut off: "waiting" until LimitAt, else why it
		// does not go on by itself.
		Limit   string `json:"limit,omitempty"`
		LimitAt int64  `json:"limit_at,omitempty"`
		// A running relay from before relays reload themselves: only a stop
		// and a start bring it up to the helper on disk.
		NeedsReload bool   `json:"needs_reload,omitempty"`
		Cwd         string `json:"cwd"`
		Name        string `json:"name,omitempty"`
		Started     string `json:"started"`
		Exited      bool   `json:"exited"`
		ExitCode    *int   `json:"exit_code,omitempty"`
	}
	rows := []row{}
	wss, _ := os.ReadDir(agentsRoot())
	for _, w := range wss {
		if !w.IsDir() || !validID(w.Name()) || (*only != "" && *only != w.Name()) {
			continue
		}
		tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		for _, t := range tabs {
			if !t.IsDir() || !validID(t.Name()) {
				continue
			}
			dir := agentDir(w.Name(), t.Name())
			replaceOldRelay(w.Name(), t.Name())
			m, err := readMeta(dir)
			if err != nil {
				continue
			}
			alive := agentRunning(dir)
			r := row{Ws: w.Name(), Tab: t.Name(), Backend: normalizeBackend(m.Backend), Session: m.SessionID, ForkOf: m.ForkOf, Alive: alive,
				Cwd: m.Cwd, Name: m.Name, Started: m.Started, Exited: m.Exited, ExitCode: m.ExitCode}
			r.State, r.ClaudeInstalled = m.State, m.ClaudeInstalled
			for _, row := range jobRows(dir) {
				if row["state"] == "running" {
					r.Jobs++
				}
			}
			own := ownIdle(dir, m)
			r.IdleSecs, r.IdleSet = idleSecs(effectiveIdle(own)), own
			if alive {
				r.Pid, r.ClaudePid = m.Pid, m.ClaudePid
				r.NeedsReload = m.HelperVersion == ""
				r.Bg, r.Cron, r.SleepAt, r.RestartPending = m.Bg, m.Cron, m.SleepAt, m.RestartPending
				r.Turn, r.Asking, r.Spoken = m.Turn, m.Asking, m.Spoken
				r.NextRun = m.NextRun
				r.Limit, r.LimitAt = m.Limit, m.LimitAt
			} else if m.State != "sleeping" {
				r.State = "exited" // the relay is gone, so claude is
			}
			if r.State == "" {
				r.State = "running"
			}
			rows = append(rows, r)
		}
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Ws != rows[j].Ws {
			return rows[i].Ws < rows[j].Ws
		}
		return rows[i].Tab < rows[j].Tab
	})
	return printJSON(map[string]any{"agents": rows})
}

func cmdStop(args []string) int {
	if code, handled := tryDaemonStop(args, false); handled {
		return code
	}
	fs := newFlags("stop")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	reload := fs.Bool("reload", false, "")
	ifIdle := fs.Bool("if-idle", false, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "stop: %v", err)
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "stop: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	dir := agentDir(*ws, *tab)
	if !agentRunning(dir) {
		if !*reload {
			forgetRules(dir)
			os.Remove(filepath.Join(dir, limitFile))
		}
		stopAgentJobs(dir)
		return printJSON(map[string]any{"stopped": true, "was_alive": false})
	}
	if *ifIdle {
		// The relay looks and takes the stop in one step, so no turn begins in
		// between. Skip the check only on a relay too old to answer; take any
		// other failure as busy, so that the app asks.
		if r := helloCmd(*ws, *tab, "stopidle"); r["ok"] != true && r["code"] != codeHelperTooOld {
			if r["code"] != codeBusy {
				r["code"] = codeBusy
			}
			printJSON(r)
			fmt.Fprintln(os.Stderr, "jeansh-agent: stop:", r["error"])
			return exitBusy
		}
	}
	if *reload {
		stopForReload(dir)
	}
	end := endAgent
	if *reload {
		end = stopDaemon // what runs beside it stays for the next relay
	}
	killed, err := end(dir)
	if err != nil {
		return fail(1, "stop: %v", err)
	}
	r := map[string]any{"stopped": true, "was_alive": true}
	if killed {
		r["killed"] = true
	}
	return printJSON(r)
}

// endAgent stops the agent's relay for good, with what it kept and ran.
func endAgent(dir string) (killed bool, err error) {
	// Before the stop too: one cut short must not leave them.
	forgetRules(dir)
	os.Remove(filepath.Join(dir, limitFile))
	if killed, err = stopDaemon(dir); err != nil {
		return killed, err
	}
	// And after: an answer on its way may have been kept since.
	forgetRules(dir)
	os.Remove(filepath.Join(dir, restoreFile))
	os.Remove(filepath.Join(dir, limitFile))
	stopAgentJobs(dir)
	return killed, nil
}

// stopDaemon asks the daemon to stop (it closes claude's stdin, then TERMs,
// then KILLs it: about 8 s) and kills it if it is still there after 12 s.
func stopDaemon(dir string) (killed bool, err error) {
	m, err := readMeta(dir)
	if err != nil || m.Pid <= 0 {
		return false, fmt.Errorf("agent is running but its meta is unreadable")
	}
	termDaemon(dir, m.Pid)
	for i := 0; i < 240; i++ {
		if !agentRunning(dir) {
			return false, nil
		}
		time.Sleep(50 * time.Millisecond)
	}
	if m.ClaudePid > 0 {
		killGroup(m.ClaudePid, true)
	}
	killDaemon(m.Pid)
	for i := 0; i < 100 && agentRunning(dir); i++ {
		time.Sleep(50 * time.Millisecond)
	}
	if agentRunning(dir) {
		return true, fmt.Errorf("the agent did not stop")
	}
	return true, nil
}
