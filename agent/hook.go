package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

// Waking a sleeping agent for a message from another Claude session (#569).
//
// Claude Code sends a message by looking the receiver up in
// ~/.claude/sessions and writing to the socket its entry names. A sleeping
// ADE agent has no process and so no entry: the sender is told it does not
// exist. A PreToolUse hook on SendMessage runs `jeansh-agent hook presend`
// before the send: it finds the sleeping agent the message is for, asks its
// relay to wake it, waits until the agent is reachable and exits 0, so the
// send that follows reaches it directly. Nothing passes through the relay and
// nothing is registered for the sleeping agent.

const (
	hookPre  = "presend"
	hookList = "listagents"
	// The note a resumed claude is given about its jobs: only in the settings
	// of an agent started by ADE, never installed into the user's.
	hookSession = "session-start"
	// What the hook may wait for an agent to be reachable.
	defaultHookWait = 10 * time.Second
)

func hookWait() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_HOOK_WAIT")); err == nil && d > 0 {
		return d
	}
	return defaultHookWait
}

func cmdHook(args []string) int {
	if len(args) == 0 {
		return fail(2, "hook: presend | listagents | session-start | install | uninstall | status")
	}
	switch args[0] {
	case hookPre:
		return hookPresend(os.Stdin, os.Stdout)
	case hookList:
		return hookListAgents(os.Stdout)
	case hookSession:
		return hookSessionStart(os.Stdin, os.Stdout)
	case "install", "uninstall", "status":
		return hookSettings(args[0], args[1:])
	}
	return fail(2, "hook: unknown %q", args[0])
}

// receiverName is the agent a SendMessage goes to: tool_input.to, which is a
// name, or "name [ref]" where several share one; empty for anything else.
func receiverName(stdin []byte) string {
	var in struct {
		ToolInput struct {
			To any `json:"to"`
		} `json:"tool_input"`
	}
	if json.Unmarshal(stdin, &in) != nil {
		return ""
	}
	to, _ := in.ToolInput.To.(string)
	to = strings.TrimSpace(to)
	if i := strings.Index(to, " ["); i > 0 {
		to = strings.TrimSpace(to[:i])
	}
	if to == "*" || strings.ContainsAny(to, "\r\n") {
		return ""
	}
	return to
}

type sleeper struct {
	ws, tab string
	meta    *meta
}

// sleepingAgents are the agents of this host whose relay is up and whose
// Claude is not: asleep, or waking.
func sleepingAgents() []sleeper {
	var out []sleeper
	wss, _ := os.ReadDir(agentsRoot())
	for _, w := range wss {
		if !w.IsDir() || !validID(w.Name()) {
			continue
		}
		tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		for _, t := range tabs {
			if !t.IsDir() || !validID(t.Name()) {
				continue
			}
			dir := agentDir(w.Name(), t.Name())
			m, err := readMeta(dir)
			if err != nil || (m.State != "sleeping" && m.State != "waking") || !agentRunning(dir) {
				continue
			}
			if !isClaudeBackend(normalizeBackend(m.Backend)) {
				continue
			}
			out = append(out, sleeper{w.Name(), t.Name(), m})
		}
	}
	return out
}

func (a sleeper) answersTo(name string) bool {
	return strings.EqualFold(a.meta.Name, name) || strings.EqualFold(a.tab, name) ||
		strings.EqualFold(a.ws+"/"+a.tab, name)
}

func (a sleeper) label() string {
	if a.meta.Name != "" {
		return a.meta.Name
	}
	return a.tab
}

// hookPresend wakes the sleeping agent the message is for. It never blocks
// the send: whatever happens, it exits 0, and a failed wake is said in a
// systemMessage.
func hookPresend(in io.Reader, out io.Writer) int {
	raw, _ := io.ReadAll(io.LimitReader(in, 1<<20))
	name := receiverName(raw)
	if name == "" {
		return 0
	}
	var target *sleeper
	for _, a := range sleepingAgents() {
		a := a
		if a.answersTo(name) {
			target = &a
			break
		}
	}
	if target == nil {
		return 0 // not a sleeping agent of this host: no delay
	}
	if err := wakeAgent(target.ws, target.tab, target.meta.SessionID, hookWait()); err != nil {
		b, _ := json.Marshal(map[string]any{"systemMessage": fmt.Sprintf("could not wake %s: %v", target.label(), err)})
		out.Write(append(b, '\n'))
		hookLog(target.ws, target.tab, "could not wake: "+err.Error())
	}
	return 0
}

// hookLog adds a line to the agent's diag.log.
func hookLog(ws, tab, line string) {
	f, err := os.OpenFile(filepath.Join(agentDir(ws, tab), "diag.log"), os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	f.WriteString(time.Now().UTC().Format(time.RFC3339) + " peer_wake " + line + "\n")
}

// wakeAgent asks the agent's relay to wake and waits until a registry entry
// of the agent's session answers on its socket.
func wakeAgent(ws, tab, session string, wait time.Duration) error {
	r := wakeOne(ws, tab)
	if ok, _ := r["ok"].(bool); !ok {
		why, _ := r["error"].(string)
		if why == "" {
			why = "the agent did not wake"
		}
		return errors.New(why)
	}
	deadline := time.Now().Add(wait)
	for {
		if reachable(session) {
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("it was not reachable after %s", wait.Round(time.Second))
		}
		if m, err := readMeta(agentDir(ws, tab)); err == nil && (m.State == "exited" || m.Exited) {
			return errors.New("the agent did not start")
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// reachable: a registry entry of the session whose socket takes a connection.
func reachable(session string) bool {
	files, _ := filepath.Glob(filepath.Join(claudeConfigDir(), "sessions", "*.json"))
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		var e struct {
			SessionID string `json:"sessionId"`
			Socket    string `json:"messagingSocketPath"`
		}
		if json.Unmarshal(b, &e) != nil || e.SessionID != session || e.Socket == "" {
			continue
		}
		c, err := net.DialTimeout("unix", e.Socket, 200*time.Millisecond)
		if err != nil {
			continue
		}
		c.Close()
		return true
	}
	return false
}

// wakeOne asks one relay over its socket (hello with cmd "wake").
func wakeOne(ws, tab string) map[string]any { return helloCmd(ws, tab, "wake") }

// hookListAgents adds the sleeping agents to what ListAgents answered, since
// they are not in the registry.
func hookListAgents(out io.Writer) int {
	var names []string
	for _, a := range sleepingAgents() {
		names = append(names, a.label())
	}
	if len(names) == 0 {
		return 0
	}
	sort.Strings(names)
	b, _ := json.Marshal(map[string]any{"hookSpecificOutput": map[string]any{
		"hookEventName": "PostToolUse",
		"additionalContext": "These agents are asleep and not listed above; a message to one wakes it: " +
			strings.Join(names, ", "),
	}})
	out.Write(append(b, '\n'))
	return 0
}

// ---- the hooks in a settings file --------------------------------------------

// ourHook says whether a hook command is jeansh-agent's: `… hook presend` or
// `… hook listagents`.
func ourHook(cmd string) bool {
	return strings.HasSuffix(strings.TrimSpace(cmd), " hook "+hookPre) ||
		strings.HasSuffix(strings.TrimSpace(cmd), " hook "+hookList)
}

func shellQuote(p string) string {
	if runtime.GOOS == "windows" {
		return `"` + p + `"`
	}
	return "'" + strings.ReplaceAll(p, "'", `'\''`) + "'"
}

// hookEntries are the two entries to add, by event.
func hookEntries(exe string) map[string][]any {
	cmd := func(sub string) map[string]any {
		return map[string]any{"type": "command", "command": shellQuote(exe) + " hook " + sub, "timeout": 20}
	}
	return map[string][]any{
		"PreToolUse":  {map[string]any{"matcher": "SendMessage", "hooks": []any{cmd(hookPre)}}},
		"PostToolUse": {map[string]any{"matcher": "ListAgents", "hooks": []any{cmd(hookList)}}},
	}
}

// hooksSettings is the file `--settings` gives an agent started by ADE.
func hooksSettings(exe string) []byte {
	h := map[string]any{}
	for ev, es := range hookEntries(exe) {
		h[ev] = es
	}
	if jobsSupported {
		h["SessionStart"] = []any{map[string]any{"matcher": "resume", "hooks": []any{map[string]any{
			"type": "command", "command": shellQuote(exe) + " hook " + hookSession, "timeout": 10}}}}
	}
	b, _ := json.MarshalIndent(map[string]any{"hooks": h}, "", " ")
	return append(b, '\n')
}

// agentHooksFile writes (when it differs) the settings file an agent started
// by ADE is given, and returns its path.
func agentHooksFile() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(dataRoot(), 0o700); err != nil {
		return "", err
	}
	p := filepath.Join(dataRoot(), "claude-hooks.json")
	want := hooksSettings(exe)
	if cur, err := os.ReadFile(p); err == nil && bytes.Equal(cur, want) {
		return p, nil
	}
	return p, writeFileAtomic(p, want)
}

// stripOurs removes jeansh-agent's hooks from a settings object's `hooks`,
// leaving every other entry, and reports whether anything went. An event or
// the hooks object that is left empty by it goes too.
func stripOurs(root map[string]any) bool {
	hooks, _ := root["hooks"].(map[string]any)
	if hooks == nil {
		return false
	}
	changed := false
	for ev, v := range hooks {
		groups, _ := v.([]any)
		var keep []any
		for _, g := range groups {
			gm, _ := g.(map[string]any)
			hs, _ := gm["hooks"].([]any)
			var left []any
			for _, h := range hs {
				hm, _ := h.(map[string]any)
				if c, _ := hm["command"].(string); ourHook(c) {
					changed = true
					continue
				}
				left = append(left, h)
			}
			if len(hs) > 0 && len(left) == 0 {
				continue // a group that held only ours
			}
			if gm != nil && len(hs) != len(left) {
				gm["hooks"] = left
			}
			keep = append(keep, g)
		}
		if len(keep) == 0 && len(groups) > 0 {
			delete(hooks, ev)
		} else if len(keep) != len(groups) || changed {
			hooks[ev] = keep
		}
	}
	if changed && len(hooks) == 0 {
		delete(root, "hooks")
	}
	return changed
}

// hasOurs: both of our hooks are in the settings object.
func hasOurs(root map[string]any, exe string) bool {
	want := hookEntries(exe)
	hooks, _ := root["hooks"].(map[string]any)
	for ev, es := range want {
		wantCmd := es[0].(map[string]any)["hooks"].([]any)[0].(map[string]any)["command"].(string)
		found := false
		groups, _ := hooks[ev].([]any)
		for _, g := range groups {
			gm, _ := g.(map[string]any)
			hs, _ := gm["hooks"].([]any)
			for _, h := range hs {
				hm, _ := h.(map[string]any)
				if c, _ := hm["command"].(string); c == wantCmd {
					found = true
				}
			}
		}
		if !found {
			return false
		}
	}
	return true
}

var errNotJSON = errors.New("settings.json is not valid JSON: it was not touched")

// installHooks merges our two hooks into the settings file at path: the rest
// of the file is kept as it is, the old file is kept beside it as
// <name>.jeansh-bak, and a file that is not a JSON object is left alone.
func installHooks(path, exe string) (changed bool, backup string, err error) {
	var root map[string]any
	old, rerr := os.ReadFile(path)
	switch {
	case rerr == nil && len(bytes.TrimSpace(old)) > 0:
		if json.Unmarshal(old, &root) != nil || root == nil {
			return false, "", errNotJSON
		}
	case rerr == nil || errors.Is(rerr, os.ErrNotExist):
		root = map[string]any{}
	default:
		return false, "", rerr
	}
	if hasOurs(root, exe) {
		return false, "", nil
	}
	stripOurs(root) // an older path of ours is replaced, not doubled
	hooks, _ := root["hooks"].(map[string]any)
	if root["hooks"] != nil && hooks == nil {
		return false, "", errors.New("\"hooks\" in settings.json is not an object: it was not touched")
	}
	if hooks == nil {
		hooks = map[string]any{}
		root["hooks"] = hooks
	}
	for ev, es := range hookEntries(exe) {
		cur, _ := hooks[ev].([]any)
		if hooks[ev] != nil && cur == nil {
			return false, "", fmt.Errorf("hooks.%s in settings.json is not a list: it was not touched", ev)
		}
		hooks[ev] = append(cur, es...)
	}
	if rerr == nil {
		backup = path + ".jeansh-bak"
		if err := os.WriteFile(backup, old, 0o600); err != nil {
			return false, "", err
		}
	}
	return true, backup, writeJSONFile(path, root, rerr == nil)
}

// removeHooks takes only our hooks out.
func removeHooks(path string) (changed bool, err error) {
	old, rerr := os.ReadFile(path)
	if errors.Is(rerr, os.ErrNotExist) {
		return false, nil
	}
	if rerr != nil {
		return false, rerr
	}
	var root map[string]any
	if json.Unmarshal(old, &root) != nil || root == nil {
		return false, errNotJSON
	}
	if !stripOurs(root) {
		return false, nil
	}
	if err := os.WriteFile(path+".jeansh-bak", old, 0o600); err != nil {
		return false, err
	}
	return true, writeJSONFile(path, root, true)
}

// writeJSONFile writes root atomically, with the file's own mode when it had one.
func writeJSONFile(path string, root map[string]any, existed bool) error {
	b, _ := json.MarshalIndent(root, "", "  ")
	b = append(b, '\n')
	mode := os.FileMode(0o600)
	if st, err := os.Stat(path); err == nil && existed {
		mode = st.Mode().Perm()
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	if err := writeFileAtomic(path, b); err != nil {
		return err
	}
	return os.Chmod(path, mode)
}

func settingsPath() string { return filepath.Join(claudeConfigDir(), "settings.json") }

// hookSettings serves `hook install | uninstall | status [--file F]`.
func hookSettings(op string, args []string) int {
	fs := newFlags("hook " + op)
	file := fs.String("file", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "hook %s: %v", op, err)
	}
	path := *file
	if path == "" {
		path = settingsPath()
	}
	exe, err := os.Executable()
	if err != nil {
		return fail(1, "hook %s: %v", op, err)
	}
	switch op {
	case "install":
		changed, backup, err := installHooks(path, exe)
		if err != nil {
			return fail(1, "hook install: %v", err)
		}
		return printJSON(map[string]any{"ok": true, "installed": true, "changed": changed, "file": path, "backup": backup})
	case "uninstall":
		changed, err := removeHooks(path)
		if err != nil {
			return fail(1, "hook uninstall: %v", err)
		}
		return printJSON(map[string]any{"ok": true, "installed": false, "changed": changed, "file": path})
	}
	// status
	var root map[string]any
	b, rerr := os.ReadFile(path)
	if rerr == nil && len(bytes.TrimSpace(b)) > 0 {
		if json.Unmarshal(b, &root) != nil {
			return fail(1, "hook status: %v", errNotJSON)
		}
	}
	has := false
	if root != nil {
		if hooks, _ := root["hooks"].(map[string]any); hooks != nil {
			for _, v := range hooks {
				groups, _ := v.([]any)
				for _, g := range groups {
					gm, _ := g.(map[string]any)
					hs, _ := gm["hooks"].([]any)
					for _, h := range hs {
						hm, _ := h.(map[string]any)
						if c, _ := hm["command"].(string); ourHook(c) {
							has = true
						}
					}
				}
			}
		}
	}
	return printJSON(map[string]any{"ok": true, "installed": has, "file": path})
}
