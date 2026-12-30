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
	"time"
)

// Exit code of `import adopt` when the session is alive and the caller did not
// say it may be stopped (the app asks the user, then passes --stop [--force]).
const exitLive = 4

// claudeAgent is one row of `claude agents --json --all`.
type claudeAgent struct {
	ID        string `json:"id"`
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
	rows, err := listClaudeAgents(expandHome(*cwd))
	if err != nil {
		return fail(1, "import list: %v", err)
	}
	type session struct {
		ID        string `json:"id"`
		SessionID string `json:"sessionId"`
		Name      string `json:"name"`
		Kind      string `json:"kind,omitempty"`
		StartedAt int64  `json:"startedAt"`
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
	for _, r := range rows {
		if r.SessionID == "" {
			continue
		}
		g := by[r.Cwd]
		if g == nil {
			g = &group{Cwd: r.Cwd, Sessions: []session{}}
			by[r.Cwd] = g
		}
		g.Sessions = append(g.Sessions, session{r.ID, r.SessionID, r.Name, r.Kind, r.StartedAt,
			r.State, r.Status, r.live(), r.busy()})
	}
	// Closed agents' conversations, which claude no longer lists.
	for _, c := range readClosed() {
		if slices.ContainsFunc(rows, func(r claudeAgent) bool { return r.SessionID == c.Session }) ||
			(*cwd != "" && expandHome(c.Cwd) != expandHome(*cwd)) || !c.hasTranscript() {
			continue
		}
		g := by[c.Cwd]
		if g == nil {
			g = &group{Cwd: c.Cwd, Sessions: []session{}}
			by[c.Cwd] = g
		}
		g.Sessions = append(g.Sessions, session{SessionID: c.Session, Name: c.Name, StartedAt: c.At, State: "done"})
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
		out["peer"] = peerSessions(*ws, *tab, *peer, named)
	}
	return printJSON(out)
}

// importStatus says whether a Claude Code session is still alive: what the
// app asks before it starts a relay on it, since Claude refuses to resume a
// session that runs in the background elsewhere.
func importStatus(args []string) int {
	fs := newFlags("import status")
	session := fs.String("session", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "import status: %v", err)
	}
	if !validSession(*session) {
		return fail(2, "import status: --session is not a session id")
	}
	rows, err := listClaudeAgents("")
	if err != nil {
		return fail(1, "import status: %v", err)
	}
	for _, r := range rows {
		if r.SessionID == *session {
			return printJSON(map[string]any{"found": true, "live": r.live(), "busy": r.busy(),
				"id": r.ID, "state": r.State, "status": r.Status, "cwd": r.Cwd})
		}
	}
	return printJSON(map[string]any{"found": false, "live": false, "busy": false})
}

// relayOn is the agent other than ws/tab whose relay holds session, "" with
// none: a second relay on it would be a second running copy.
func relayOn(session, ws, tab string) string {
	wss, _ := os.ReadDir(agentsRoot())
	for _, w := range wss {
		tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		for _, t := range tabs {
			if w.Name() == ws && t.Name() == tab {
				continue
			}
			dir := agentDir(w.Name(), t.Name())
			m, err := readMeta(dir)
			if err == nil && m.SessionID == session && !m.Exited && agentRunning(dir) {
				return w.Name() + "/" + t.Name()
			}
		}
	}
	return ""
}

// importAdopt resumes a Claude Code session as a jeansh-agent tab. A session
// whose process is alive is never touched without --stop (and --force when it
// is mid-turn): stopping loses a pending ask, which the app has told the user.
// What would make the start fail or make a second copy is looked at first, so
// that nothing is stopped for it.
func importAdopt(args []string) int {
	fs := newFlags("import adopt")
	session := fs.String("session", "", "")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	name := fs.String("name", "", "")
	stop := fs.Bool("stop", false, "")
	force := fs.Bool("force", false, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "import adopt: %v", err)
	}
	if !validSession(*session) || !validID(*ws) || !validID(*tab) {
		return fail(2, "import adopt: --session (a uuid), --ws and --tab are required")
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
	if other := relayOn(*session, *ws, *tab); other != "" {
		return fail(2, "import adopt: the agent %s already runs this session", other)
	}
	// The agent asked for may be there already. With another session a start
	// would hand that one back, after this one was stopped for nothing. With
	// this one (another device took it over) it is joined, and nothing more.
	dir := agentDir(*ws, *tab)
	m, merr := readMeta(dir)
	held := false
	if agentRunning(dir) {
		if merr != nil || m.SessionID == "" {
			return fail(2, "import adopt: the agent %s/%s is starting; nothing was stopped", *ws, *tab)
		}
		if !m.Exited {
			if m.SessionID != *session {
				return fail(2, "import adopt: the agent %s/%s already runs another session; nothing was stopped", *ws, *tab)
			}
			return startAgent([]string{"--ws", *ws, "--tab", *tab, "--cwd", m.Cwd, "--resume", *session}, true)
		}
	} else if merr == nil && !m.Exited && m.SessionID == *session {
		held = true // its relay left while it slept
	}
	rows, err := listClaudeAgents("")
	if err != nil {
		return fail(1, "import adopt: %v", err)
	}
	var a *claudeAgent
	for i := range rows {
		if rows[i].SessionID == *session {
			a = &rows[i]
			break
		}
	}
	if a == nil {
		c := findClosed(*session)
		if c == nil {
			return fail(2, "import adopt: no session %s in claude agents", *session)
		}
		a = &claudeAgent{SessionID: c.Session, Cwd: c.Cwd, Name: c.Name}
	}

	if a.live() {
		refuse := func(needs []string, why string) int {
			printJSON(map[string]any{"error": why, "state": a.State, "status": a.Status, "live": true,
				"busy": a.busy(), "needs": needs, "pending_ask_lost": a.waits()})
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
		if st, err := os.Stat(expandHome(a.Cwd)); err != nil || !st.IsDir() {
			return fail(2, "import adopt: its folder %q is not there; nothing was stopped", a.Cwd)
		}
		if err := stopClaudeSession(a.ID, *session); err != nil {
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

// stopClaudeSession runs `claude stop <id>` and waits until the session's
// process is gone.
func stopClaudeSession(id, session string) error {
	claude, err := findClaude()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if out, err := exec.CommandContext(ctx, claude, "stop", id).CombinedOutput(); err != nil {
		return fmt.Errorf("claude stop %s failed: %v %s", id, err, bytes.TrimSpace(out))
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
