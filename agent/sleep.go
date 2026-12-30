package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"time"
)

// Exit code of `sleep` when the agent was not idle (nothing slept).
const exitBusy = 3

// cmdSleep puts one agent, or every idle one, to sleep now: claude's process
// is closed, the relay, log and clients stay, the next message wakes it.
func cmdSleep(args []string) int {
	// Nobody puts an agent to sleep: it sleeps when it has been idle for the
	// time set (`idle`), and never while a turn, an ask, a background task or
	// a scheduled job holds it. The command stays for the tests.
	if os.Getenv("JEANSH_AGENT_TEST_SLEEP") != "1" {
		return fail(2, "sleep: agents are not put to sleep on request; they sleep after the idle time set with `idle` (or never)")
	}
	fs := newFlags("sleep")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	all := fs.Bool("all-idle", false, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "sleep: %v", err)
	}
	if *all {
		type res struct {
			Ws    string `json:"ws"`
			Tab   string `json:"tab"`
			Ok    bool   `json:"ok"`
			State string `json:"state,omitempty"`
			Err   string `json:"error,omitempty"`
		}
		results := []res{}
		wss, _ := os.ReadDir(agentsRoot())
		for _, w := range wss {
			if !w.IsDir() || !validID(w.Name()) {
				continue
			}
			tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
			for _, t := range tabs {
				if !t.IsDir() || !validID(t.Name()) || !agentRunning(agentDir(w.Name(), t.Name())) {
					continue
				}
				r := sleepOne(w.Name(), t.Name())
				ok, _ := r["ok"].(bool)
				st, _ := r["state"].(string)
				er, _ := r["error"].(string)
				// only agents that are awake are interesting
				if !ok && st == "exited" {
					continue
				}
				results = append(results, res{w.Name(), t.Name(), ok, st, er})
			}
		}
		return printJSON(map[string]any{"results": results})
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "sleep: --ws and --tab (or --all-idle) required")
	}
	if !agentRunning(agentDir(*ws, *tab)) {
		return fail(1, "sleep: agent %s/%s is not running", *ws, *tab)
	}
	r := sleepOne(*ws, *tab)
	r["ws"], r["tab"] = *ws, *tab
	printJSON(r)
	if ok, _ := r["ok"].(bool); !ok {
		return exitBusy
	}
	return 0
}

// sleepOne asks one daemon over its socket (hello with cmd "sleep").
func sleepOne(ws, tab string) map[string]any { return helloCmd(ws, tab, "sleep") }

// helloCmd sends one command (hello with cmd) to a relay and reads its answer.
func helloCmd(ws, tab, cmd string) map[string]any { return helloCmdValue(ws, tab, cmd, "") }

func helloCmdValue(ws, tab, cmd, value string) map[string]any {
	dir := agentDir(ws, tab)
	cwd, _ := os.Getwd()
	defer os.Chdir(cwd)
	if err := os.Chdir(dir); err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	conn, err := net.DialTimeout("unix", "sock", 5*time.Second)
	if err != nil {
		return map[string]any{"ok": false, "error": "cannot reach the agent: " + err.Error()}
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	h, _ := json.Marshal(hello{Hello: 1, Cmd: cmd, Value: value, Label: cmd + "-cmd"})
	if _, err := fmt.Fprintf(conn, "%s\n", h); err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	line, err := bufio.NewReader(conn).ReadBytes('\n')
	if err != nil {
		return map[string]any{"ok": false, "error": "no answer from the agent"}
	}
	return parseReply(line)
}

// The codes a command's failure carries, for the app to act on.
const (
	codeUnknownCommand = "unknown_command" // the relay, to its caller
	codeHelperTooOld   = "helper_too_old"  // what the caller tells the app
	codeBusy           = "agent_busy"      // `stop --if-idle` would cut work off
)

// parseReply reads a relay's answer to a command. A relay older than the
// command either says it does not know it or, before that, took the caller for
// a device and sent the attach banner.
func parseReply(line []byte) map[string]any {
	var r map[string]any
	if json.Unmarshal(line, &r) != nil {
		return map[string]any{"ok": false, "error": "unreadable answer"}
	}
	if _, attached := r["ev"]; attached || r["code"] == codeUnknownCommand {
		return map[string]any{"ok": false, "code": codeHelperTooOld,
			"error": "this agent runs an older helper; reload it"}
	}
	return r
}

// failReply ends a command with what the relay answered.
func failReply(cmd string, r map[string]any) int {
	msg, _ := r["error"].(string)
	code, _ := r["code"].(string)
	if code == "" {
		return fail(1, "%s: %s", cmd, msg)
	}
	printJSON(map[string]any{"error": msg, "code": code})
	fmt.Fprintln(os.Stderr, "jeansh-agent:", cmd+":", msg)
	return 1
}
