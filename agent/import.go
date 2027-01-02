package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

// Exit code of `import adopt` when the session is alive and the caller did not
// say it may be stopped (the app asks the user, then passes --stop [--force]).
const exitLive = 4

// claudeAgent is one row of `claude agents --json --all`.
type claudeAgent struct {
	ID        string `json:"id"`
	Pid       int    `json:"pid"` // of one whose process is alive
	SessionID string `json:"sessionId"`
	Cwd       string `json:"cwd"`
	Name      string `json:"name"`
	Kind      string `json:"kind"`
	StartedAt int64  `json:"startedAt"`
	State     string `json:"state"`
	Status    string `json:"status"`
}

// live: the session's process is still there; busy: it is mid-turn; waits: it
// has a question open, which stopping it loses. `claude agents` says a status,
// whichever it is ("waiting" for a terminal session at a permission), only
// while the process is alive.
func (a claudeAgent) live() bool {
	return a.Status != "" || a.State == "blocked" || a.State == "working"
}
func (a claudeAgent) busy() bool  { return a.Status == "busy" || a.State == "working" }
func (a claudeAgent) waits() bool { return a.Status == "waiting" || a.State == "blocked" }

// weight ranks the rows of one session by what they say of it.
func (a claudeAgent) weight() int {
	switch {
	case a.busy():
		return 3
	case a.waits():
		return 2
	case a.live():
		return 1
	}
	return 0
}

// claudeSession is every row of one session as one: claude can list a session
// twice, an old row beside the live one. The row is the one that says most
// (mid-turn, then waiting, then alive, then the newest), with no id where the
// session lives in a terminal, which no id stops.
type claudeSession struct {
	claudeAgent
	stop    []string // the background rows that are alive
	waiting bool     // a row has a question open
}

// sessions are rows as one each, in the order first listed.
func sessions(rows []claudeAgent) []*claudeSession {
	by := map[string]*claudeSession{}
	var out []*claudeSession
	terminal := map[string]bool{}
	for _, r := range rows {
		if r.SessionID == "" {
			continue
		}
		s := by[r.SessionID]
		if s == nil {
			s = &claudeSession{claudeAgent: r}
			by[r.SessionID] = s
			out = append(out, s)
		} else if r.weight() > s.weight() || r.weight() == s.weight() && r.StartedAt > s.StartedAt {
			s.claudeAgent = r
		}
		if r.live() {
			if r.ID == "" {
				terminal[r.SessionID] = true
			} else if !slices.Contains(s.stop, r.ID) {
				s.stop = append(s.stop, r.ID)
			}
		}
		s.waiting = s.waiting || r.waits()
	}
	for _, s := range out {
		if terminal[s.SessionID] {
			s.ID = ""
		}
	}
	return out
}

// findSession is the session of rows, nil where none is it.
func findSession(rows []claudeAgent, session string) *claudeSession {
	for _, s := range sessions(rows) {
		if s.SessionID == session {
			return s
		}
	}
	return nil
}

func listClaudeAgents(cwd string) ([]claudeAgent, error) {
	claude, err := findClaude()
	if err != nil {
		return nil, err
	}
	args := []string{"agents", "--json", "--all"}
	if cwd != "" {
		args = append(args, "--cwd", cwd)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, claude, args...)
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("claude agents failed: %v %s", err, bytes.TrimSpace(errb.Bytes()))
	}
	var rows []claudeAgent
	if err := json.Unmarshal(out.Bytes(), &rows); err != nil {
		return nil, fmt.Errorf("claude agents printed something unreadable: %v", err)
	}
	return rows, nil
}

func cmdImport(args []string) int {
	if len(args) == 0 {
		return fail(2, "import: list | adopt")
	}
	switch args[0] {
	case "list":
		return importList(args[1:])
	case "adopt":
		return importAdopt(args[1:])
	case "status":
		return importStatus(args[1:])
	}
	return fail(2, "import: unknown subcommand %q", args[0])
}

// repeated is a flag that may be given several times.
type repeated []string

func (r *repeated) String() string     { return strings.Join(*r, " ") }
func (r *repeated) Set(v string) error { *r = append(*r, v); return nil }

func importList(args []string) int {
	fs := newFlags("import list")
	cwd := fs.String("cwd", "", "")
	// What bringing one session in asks besides: the folders of the app's
	// projects, and the agent and the name it knows another session by.
	var folders repeated
	fs.Var(&folders, "folder", "")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	peer := fs.String("peer", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "import list: %v", err)
	}
	expandedCwd := expandHome(*cwd)
	var (
		rows      []claudeAgent
		claudeErr error
		agyRows   []agySession
		agyErr    error
		wg        sync.WaitGroup
	)
	wg.Add(2)
	go func() {
		defer wg.Done()
		rows, claudeErr = listClaudeAgents(expandedCwd)
	}()
	go func() {
		defer wg.Done()
		if _, _, err := findAgySource(); err == nil {
			agyRows, agyErr = listAgySessions(expandedCwd)
		} else {
			agyErr = err
		}
	}()
	wg.Wait()
	closed := readClosed()
	hasClosed := slices.ContainsFunc(closed, func(c closedSession) bool {
		return (*cwd == "" || sameDirPath(expandHome(c.Cwd), expandedCwd)) && c.hasTranscript()
	})
	if claudeErr != nil && agyErr != nil && !hasClosed {
		return fail(1, "import list: %v", claudeErr)
	}
	if claudeErr != nil {
		fmt.Fprintln(os.Stderr, "jeansh-agent: import list:", claudeErr)
	}
	type session struct {
		ID        string `json:"id"`
		SessionID string `json:"sessionId"`
		Name      string `json:"name"`
		Kind      string `json:"kind,omitempty"`
		Backend   string `json:"backend,omitempty"`
		StartedAt int64  `json:"startedAt"`
		UpdatedAt int64  `json:"updatedAt,omitempty"`
		State     string `json:"state"`
		Status    string `json:"status,omitempty"`
		Live      bool   `json:"live"`
		Busy      bool   `json:"busy"`
	}
	type group struct {
		Cwd      string    `json:"cwd"`
		Sessions []session `json:"sessions"`
	}
	by := map[string]*group{}
	for _, r := range sessions(rows) {
		g := by[r.Cwd]
		if g == nil {
			g = &group{Cwd: r.Cwd, Sessions: []session{}}
			by[r.Cwd] = g
		}
		g.Sessions = append(g.Sessions, session{
			ID:        r.ID,
			SessionID: r.SessionID,
			Name:      r.Name,
			Kind:      r.Kind,
			Backend:   BackendClaude,
			StartedAt: r.StartedAt,
			State:     r.State,
			Status:    r.Status,
			Live:      r.live(),
			Busy:      r.busy(),
		})
	}
	for _, r := range agyRows {
		g := by[r.Cwd]
		if g == nil {
			g = &group{Cwd: r.Cwd, Sessions: []session{}}
			by[r.Cwd] = g
		}
		g.Sessions = append(g.Sessions, session{
			SessionID: r.SessionID,
			Name:      r.Name,
			Backend:   BackendAgy,
			StartedAt: r.UpdatedAt,
			UpdatedAt: r.UpdatedAt,
			State:     r.State,
			Status:    r.Status,
			Live:      r.Live,
			Busy:      r.Busy,
		})
	}
	// Closed agents' conversations, which claude/agy no longer lists.
	for _, c := range closed {
		if slices.ContainsFunc(rows, func(r claudeAgent) bool { return r.SessionID == c.Session }) ||
			slices.ContainsFunc(agyRows, func(r agySession) bool { return r.SessionID == c.Session }) ||
			(*cwd != "" && !sameDirPath(expandHome(c.Cwd), expandedCwd)) || !c.hasTranscript() {
			continue
		}
		g := by[c.Cwd]
		if g == nil {
			g = &group{Cwd: c.Cwd, Sessions: []session{}}
			by[c.Cwd] = g
		}
		g.Sessions = append(g.Sessions, session{
			SessionID: c.Session,
			Name:      c.Name,
			Backend:   normalizeBackend(c.Backend),
			StartedAt: c.At,
			State:     "done",
		})
	}
	groups := make([]*group, 0, len(by))
	for _, g := range by {
		sort.Slice(g.Sessions, func(i, j int) bool { return g.Sessions[i].StartedAt > g.Sessions[j].StartedAt })
		groups = append(groups, g)
	}
	sort.Slice(groups, func(i, j int) bool { return groups[i].Cwd < groups[j].Cwd })
	// The same folder by another path (a symlink, /tmp on a Mac) is one.
	real := map[string]string{}
	resolve := func(p string) {
		if r, err := filepath.EvalSymlinks(expandHome(p)); err == nil {
			real[p] = r
		}
	}
	for _, p := range folders {
		resolve(p)
	}
	for _, g := range groups {
		resolve(g.Cwd)
	}
	// home: a project's folder may be written "~/…", a session's never is.
	out := map[string]any{"groups": groups, "home": home(), "real": real}
	if *peer != "" && validID(*ws) && validID(*tab) {
		var named []string // the listed sessions that go by the name
		for _, g := range groups {
			for _, s := range g.Sessions {
				if peerKey(s.Name) == peerKey(*peer) {
					named = append(named, s.SessionID)
				}
			}
		}
		out["peer"], out["peerCopies"] = peerSessions(*ws, *tab, *peer, named)
	}
	return printJSON(out)
}

// importStatus says whether a Claude Code or agy session is still alive: what
// the app asks before it starts a relay on it, since backends refuse to
// resume a session that runs elsewhere.
func importStatus(args []string) int {
	fs := newFlags("import status")
	session := fs.String("session", "", "")
	backend := fs.String("backend", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "import status: %v", err)
	}
	backendID := ""
	if *backend != "" {
		parsed, err := parseBackend(*backend)
		if err != nil || (parsed != BackendClaude && parsed != BackendAgy) {
			return fail(2, "import status: unsupported --backend %q", *backend)
		}
		backendID = parsed
	}
	switch backendID {
	case BackendClaude:
		if !validSession(*session) {
			return fail(2, "import status: --session is not a session id")
		}
	case BackendAgy:
		if !validSessionForBackend(BackendAgy, *session) {
			return fail(2, "import status: --session is not a session id")
		}
	default:
		if !validAnySession(*session) {
			return fail(2, "import status: --session is not a session id")
		}
	}

	if (backendID == "" || backendID == BackendClaude) && validSession(*session) {
		rows, err := listClaudeAgents("")
		if err != nil {
			if backendID == BackendClaude {
				return fail(1, "import status: %v", err)
			}
		} else if r := findSession(rows, *session); r != nil {
			return printJSON(map[string]any{"found": true, "backend": BackendClaude, "live": r.live(), "busy": r.busy(),
				"id": r.ID, "state": r.State, "status": r.Status, "cwd": r.Cwd})
		} else if backendID == BackendClaude {
			return printJSON(map[string]any{"found": false, "backend": BackendClaude, "live": false, "busy": false})
		}
	}

	if backendID == "" || backendID == BackendAgy {
		if _, _, err := findAgySource(); err != nil {
			if backendID == BackendAgy {
				return fail(1, "import status: %v", err)
			}
		} else {
			s, err := agySessionStatus(*session)
			if err != nil {
				if backendID == BackendAgy {
					return fail(1, "import status: %v", err)
				}
			} else if s != nil {
				res := map[string]any{
					"found":   true,
					"backend": BackendAgy,
					"live":    s.Live,
					"busy":    s.Busy,
					"id":      "",
					"state":   s.State,
					"status":  s.Status,
				}
				if s.Cwd != "" {
					res["cwd"] = s.Cwd
				}
				return printJSON(res)
			} else if backendID == BackendAgy {
				return printJSON(map[string]any{"found": false, "backend": BackendAgy, "live": false, "busy": false})
			}
		}
	}
	return printJSON(map[string]any{"found": false, "live": false, "busy": false})
}

// wsGone: there is no file for the workspace, so no device lists its agents.
func wsGone(ws string) bool {
	_, err := os.Stat(wsPath(ws))
	return os.IsNotExist(err)
}

// orphaned: an agent of a workspace that is gone. A young one may be another
// device's import into a workspace not yet written, and so may any one of a
// workspace something was lately imported into (markImport), unless that is
// into, the workspace this import adds to.
func orphaned(ws, tab, into string) bool {
	if !wsGone(ws) {
		return false
	}
	age, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_ORPHAN_AGE"))
	if err != nil {
		age = 2 * time.Minute
	}
	if ws != into {
		st, err := os.Stat(filepath.Join(agentsRoot(), ws))
		if err != nil || time.Since(st.ModTime()) < age {
			return false
		}
	}
	m, err := readMeta(agentDir(ws, tab))
	if err != nil {
		return false
	}
	started, err := time.Parse(time.RFC3339, m.Started)
	return err == nil && time.Since(started) >= age
}

// markImport says ws was imported into now. Its file is written only once the
// last agent is in, however long that takes; the mark is the time of the
// folder that holds its agents.
func markImport(ws string) {
	now := time.Now()
	os.Chtimes(filepath.Join(agentsRoot(), ws), now, now)
}

type relay struct {
	ws, tab string
	m       *meta
}

// relaysOn are the agents other than ws/tab whose relay holds session: a
// second relay on it would be a second running copy.
func relaysOn(session, ws, tab string) (out []relay) {
	wss, _ := os.ReadDir(agentsRoot())
	for _, w := range wss {
		tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		for _, t := range tabs {
			if w.Name() == ws && t.Name() == tab {
				continue
			}
			dir := agentDir(w.Name(), t.Name())
			m, err := readMeta(dir)
			if err == nil && m.ownsSession(session) && !m.Exited && agentRunning(dir) {
				out = append(out, relay{w.Name(), t.Name(), m})
			}
		}
	}
	return out
}

// stopOrphans ends the relays of orphans, never one mid-turn or one that does
// not say whether it is. 0 with all of them ended, else the exit code of what
// was printed.
func stopOrphans(orphans []relay) int {
	for _, o := range orphans {
		// An older relay that sleeps cannot answer: it is replaced first.
		replaceOldRelay(o.ws, o.tab)
		r := helloCmd(o.ws, o.tab, "stopidle")
		if r["code"] == codeBusy {
			printJSON(map[string]any{"code": codeBusy, "error": "Wren still runs it for a workspace that is gone, " +
				"in the middle of a turn. Import it again once that ends."})
			return exitBusy
		}
		if r["ok"] != true {
			return fail(1, "import adopt: the agent %s/%s, of a workspace that is gone, does not say whether "+
				"it is in the middle of a turn (%v); it was not stopped", o.ws, o.tab, r["error"])
		}
		if _, err := endAgent(agentDir(o.ws, o.tab)); err != nil {
			return fail(1, "import adopt: %v", err)
		}
	}
	return 0
}

// importAdopt resumes a Claude Code or agy session as a jeansh-agent tab. A
// session whose process is alive is never touched without --stop (and --force
// when it is mid-turn); live interactive sessions (including active agy
// sessions) are refused safely without force-killing. What would make the
// start fail or make a second copy is looked at first, so that nothing is
// stopped for it: the agent of a gone workspace included.
func importAdopt(args []string) int {
	fs := newFlags("import adopt")
	session := fs.String("session", "", "")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	name := fs.String("name", "", "")
	backend := fs.String("backend", "", "")
	stop := fs.Bool("stop", false, "")
	force := fs.Bool("force", false, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "import adopt: %v", err)
	}
	backendID := ""
	if *backend != "" {
		parsed, err := parseBackend(*backend)
		if err != nil || (parsed != BackendClaude && parsed != BackendAgy) {
			return fail(2, "import adopt: unsupported --backend %q", *backend)
		}
		backendID = parsed
	}
	sessionValid := validAnySession(*session)
	if backendID == BackendClaude {
		sessionValid = validSession(*session)
	} else if backendID == BackendAgy {
		sessionValid = validSessionForBackend(BackendAgy, *session)
	}
	if !sessionValid || !validID(*ws) || !validID(*tab) {
		return fail(2, "import adopt: --session, --ws and --tab are required")
	}
	// One adopt at a time: two devices taking the same session over would else
	// both find it free.
	if err := mkPrivDirs(agentsRoot(), agentsRoot()); err != nil {
		return fail(1, "import adopt: %v", err)
	}
	lock, _, err := lockFile(filepath.Join(agentsRoot(), "adopt.lock"), false)
	if err != nil {
		return fail(1, "import adopt: %v", err)
	}
	defer lock.Close()
	defer markImport(*ws)
	// An agent of a workspace that is gone is nobody's: it is stopped for the
	// one asked for, once nothing else stands in the way.
	orphans := relaysOn(*session, *ws, *tab)
	// Its claude is listed as one in a terminal is: told apart by its process.
	var own []int
	for _, o := range orphans {
		if !orphaned(o.ws, o.tab, *ws) {
			if wsGone(o.ws) {
				return fail(2, "import adopt: the workspace of the agent %s/%s, which runs this session, "+
					"is gone; try again in two minutes", o.ws, o.tab)
			}
			return fail(2, "import adopt: the agent %s/%s already runs this session", o.ws, o.tab)
		}
		if o.m.ClaudePid > 0 {
			own = append(own, o.m.ClaudePid)
		}
	}
	// The agent asked for may be there already. With another session a start
	// would hand that one back, after this one was stopped for nothing, or
	// write over the record of one that sleeps. With this one (another device
	// took it over) it is joined, and nothing more; but one that sleeps has no
	// child of its own, so what runs the session is looked at as for any.
	dir := agentDir(*ws, *tab)
	m, merr := readMeta(dir)
	running := agentRunning(dir)
	if running && (merr != nil || m.SessionID == "") {
		return fail(2, "import adopt: the agent %s/%s is starting; nothing was stopped", *ws, *tab)
	}
	held := false
	if merr == nil && !m.Exited && (running || m.State == "sleeping") {
		if !m.ownsSession(*session) {
			return fail(2, "import adopt: the agent %s/%s already runs another session; nothing was stopped", *ws, *tab)
		}
		if running && m.State != "sleeping" {
			if code := stopOrphans(orphans); code != 0 {
				return code
			}
			effBackend := backendID
			if effBackend == "" {
				effBackend = normalizeBackend(m.Backend)
			}
			return startAgent([]string{"--ws", *ws, "--tab", *tab, "--cwd", m.Cwd, "--backend", effBackend, "--resume", *session}, true)
		}
		held = true
	} else if !running && merr == nil && !m.Exited && m.ownsSession(*session) {
		held = true // its relay is gone
	}

	if backendID == "" {
		if held && m.Backend != "" {
			backendID = normalizeBackend(m.Backend)
		} else if len(orphans) > 0 && orphans[0].m.Backend != "" {
			backendID = normalizeBackend(orphans[0].m.Backend)
		}
	}

	var rows []claudeAgent
	var claudeErr error
	if backendID == "" || backendID == BackendClaude {
		if validSession(*session) {
			rows, claudeErr = listClaudeAgents("")
			if claudeErr == nil {
				filtered := slices.DeleteFunc(slices.Clone(rows), func(r claudeAgent) bool {
					return slices.ContainsFunc(own, func(pid int) bool { return startedBy(r.Pid, pid) })
				})
				if findSession(filtered, *session) != nil {
					backendID = BackendClaude
				}
			}
		}
	}

	if backendID == "" {
		if _, _, aerr := findAgySource(); aerr == nil {
			if agyRows, lerr := listAgySessions(""); lerr == nil {
				if slices.ContainsFunc(agyRows, func(s agySession) bool { return s.SessionID == *session }) {
					backendID = BackendAgy
				}
			}
		}
	}
	if backendID == "" {
		if c := findClosed(*session); c != nil {
			backendID = normalizeBackend(c.Backend)
		} else {
			backendID = BackendClaude
		}
	}

	if backendID == BackendAgy {
		agyRows, err := listAgySessions("")
		if err != nil {
			return fail(1, "import adopt: %v", err)
		}
		var agySess *agySession
		for i := range agyRows {
			if agyRows[i].SessionID == *session {
				agySess = &agyRows[i]
				break
			}
		}
		if agySess == nil {
			cwd, title := "", ""
			if c := findClosed(*session); c != nil && normalizeBackend(c.Backend) == BackendAgy {
				cwd, title = c.Cwd, c.Name
			} else if held {
				cwd, title = m.Cwd, m.Name
			} else if len(orphans) > 0 {
				cwd, title = orphans[0].m.Cwd, orphans[0].m.Name
			} else {
				return fail(2, "import adopt: no session %s in agy", *session)
			}
			agySess = &agySession{SessionID: *session, Cwd: cwd, Name: title}
		}
		if st, err := os.Stat(expandHome(agySess.Cwd)); err != nil || !st.IsDir() {
			return fail(2, "import adopt: its folder %q is not there; nothing was stopped", agySess.Cwd)
		}
		if len(orphans) > 0 {
			if code := stopOrphans(orphans); code != 0 {
				return code
			}
			if st, err := agySessionStatus(*session); err == nil && st != nil {
				agySess.Live = st.Live
				agySess.Busy = st.Busy
				agySess.State = st.State
				agySess.Status = st.Status
			}
		}
		if agySess.Live {
			printJSON(map[string]any{
				"error":  "this agy session is currently active; close it there first",
				"code":   "session_live",
				"state":  agySess.State,
				"status": agySess.Status,
				"live":   true,
				"busy":   agySess.Busy,
				"needs":  nil,
			})
			return exitLive
		}
		n := *name
		if n == "" {
			n = agySess.Name
		}
		sargs := []string{"--ws", *ws, "--tab", *tab, "--cwd", agySess.Cwd, "--backend", BackendAgy, "--resume", *session}
		if n != "" {
			sargs = append(sargs, "--name", n)
		}
		return startAgent(sargs, held)
	}

	var a *claudeSession
	if claudeErr == nil && rows == nil {
		rows, claudeErr = listClaudeAgents("")
	}
	if claudeErr != nil {
		if c := findClosed(*session); c != nil && normalizeBackend(c.Backend) == BackendClaude {
			fmt.Fprintln(os.Stderr, "jeansh-agent: import adopt:", claudeErr)
			a = &claudeSession{claudeAgent: claudeAgent{SessionID: *session, Cwd: c.Cwd, Name: c.Name}}
		} else {
			return fail(1, "import adopt: %v", claudeErr)
		}
	} else {
		rows = slices.DeleteFunc(rows, func(r claudeAgent) bool {
			return slices.ContainsFunc(own, func(pid int) bool { return startedBy(r.Pid, pid) })
		})
		a = findSession(rows, *session)
	}
	if a == nil {
		cwd, title := "", ""
		if c := findClosed(*session); c != nil {
			cwd, title = c.Cwd, c.Name
		} else if held {
			cwd, title = m.Cwd, m.Name
		} else if len(orphans) > 0 {
			cwd, title = orphans[0].m.Cwd, orphans[0].m.Name
		} else {
			return fail(2, "import adopt: no session %s in claude agents", *session)
		}
		a = &claudeSession{claudeAgent: claudeAgent{SessionID: *session, Cwd: cwd, Name: title}}
	}

	if a.live() {
		refuse := func(needs []string, why string) int {
			printJSON(map[string]any{"error": why, "code": "session_live", "state": a.State, "status": a.Status, "live": true,
				"busy": a.busy(), "needs": needs, "pending_ask_lost": a.waiting})
			return exitLive
		}
		switch {
		case a.ID == "":
			return refuse(nil, "this session runs in a terminal, not as a background session; close it there first")
		case a.busy() && !(*stop && *force):
			return refuse([]string{"--stop", "--force"},
				fmt.Sprintf("session is working (state %s, status %s): stopping it now cuts the turn short", a.State, a.Status))
		case !a.busy() && !*stop:
			return refuse([]string{"--stop"},
				fmt.Sprintf("session is alive (state %s, status %s): stopping it loses a pending ask", a.State, a.Status))
		}
	}
	if st, err := os.Stat(expandHome(a.Cwd)); err != nil || !st.IsDir() {
		return fail(2, "import adopt: its folder %q is not there; nothing was stopped", a.Cwd)
	}
	// Nothing was stopped so far.
	if code := stopOrphans(orphans); code != 0 {
		return code
	}
	if a.live() {
		if err := stopClaudeSession(a.stop, *session); err != nil {
			return fail(1, "import adopt: %v", err)
		}
	}

	n := *name
	if n == "" {
		n = a.Name
	}
	sargs := []string{"--ws", *ws, "--tab", *tab, "--cwd", a.Cwd, "--resume", *session}
	if n != "" {
		sargs = append(sargs, "--name", n)
	}
	return startAgent(sargs, held)
}

// stopClaudeSession runs `claude stop` for each of ids, the session's live
// rows, and waits until none of it is alive.
func stopClaudeSession(ids []string, session string) error {
	claude, err := findClaude()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	for _, id := range ids {
		if out, err := exec.CommandContext(ctx, claude, "stop", id).CombinedOutput(); err != nil {
			return fmt.Errorf("claude stop %s failed: %v %s", id, err, bytes.TrimSpace(out))
		}
	}
	for end := time.Now().Add(20 * time.Second); time.Now().Before(end); time.Sleep(250 * time.Millisecond) {
		rows, err := listClaudeAgents("")
		if err != nil {
			return err
		}
		gone := true
		for _, r := range rows {
			if r.SessionID == session && r.live() {
				gone = false
			}
		}
		if gone {
			return nil
		}
	}
	return fmt.Errorf("session %s is still alive 20 s after claude stop", session)
}
