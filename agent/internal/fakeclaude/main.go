// fakeclaude is a stand-in for `claude -p --input-format stream-json ...` used
// by jeansh-agent's tests. Triggers in a user message:
//
//	ASK     ask can_use_tool (Write) and act on the answer
//	QUESTION ask one AskUserQuestion; the answers are in responses.log
//	CANCEL  ask can_use_tool, then cancel it
//	OPENASK ask can_use_tool and end the turn with the ask still up
//	MANY    print 5000 small lines
//	BIG     print 40 lines of ~256 KB each
//	RECALL  answer with every message remembered so far (kept across --resume)
//	EXIT3   exit with code 3
//	HANG    a tool call that only a Stop (interrupt) ends, see interrupt.go
//	WRITE f a|b   write file f (relative to the folder claude runs in) with the
//	              lines a and b, as a Write tool call that succeeds
//	EDIT f old new  replace the first old by new in f, as an Edit tool call
//	REFUSE f      a Write tool call for f that was refused: nothing is written
//	SAY text      answer with text as it is
//	RUN cmd       a Bash call for cmd: runs at once when an allow rule for
//	              exactly Bash(cmd) was added (by an Allow's updatedPermissions,
//	              for this process alone), by apply_flag_settings, by the
//	              project's .claude/settings.local.json or given at the start
//	              (bashRules),
//	              else asks can_use_tool with permission_suggestions, and a
//	              deny comes back as a failed result. A command listed in
//	              $FAKE_CLAUDE_DENY_ONCE (comma separated) is first refused by a
//	              rule, with no ask, and asks the next time. A message that
//	              reads "The user now allows `Bash(cmd)` ..." is a retry: RUN cmd.
//	BG secs name, SUB secs desc, SUBSUB secs desc   background work, see bg.go
//	JOB ms name [code], FG ms name [code]   a Bash call run for real under
//	              CLAUDE_CODE_SHELL_PREFIX, see jobs_unix.go
//	CRON name, CRON1 secs name, WAKE secs, CRONDEL id, CRONLIST   scheduled jobs, see cron.go
//	NEWSID        the next message's init names another session id
//	HOOKASK       asks a hook_callback, which is not a permission
//	NOLOGIN       answer as a claude that is not signed in does, unless it was
//	              signed in when it started ($FAKE_CLAUDE_STATE/signed-in, or a
//	              token), then with "signed in"
//
// `auth status` answers {"loggedIn":…} for the same. `auth login` prints a
// sign-in address and reads a code: "good-code" signs in, "no-keychain" says it
// did but keeps nothing, anything else fails. Its pid is in login.pid.
//
// Control requests on stdin are answered as Claude Code 2.1.346 does:
// set_permission_mode (bypassPermissions only when started with it, else an
// error bypass_not_launched; a success is followed by a system/status event),
// set_model (the model "no-such-model" is refused, after 300 ms),
// apply_flag_settings and get_settings. Each is recorded, one JSON
// per line, in $FAKE_CLAUDE_STATE/controls.log (those of the relay's own, with
// a jeansh-relay- id, in relay.log), and init carries the permissionMode the
// process runs in.
//
// initialize lists models and get_settings says what is applied, ultracode
// included, as 2.1.358 does; both also carry a made-up account and settings,
// which must never leave the relay. $FAKE_CLAUDE_MODELS, comma separated:
// "old" (no model list and no ultracode, as an older Claude Code), "no-ultracode"
// (asked for and not available), "ultracode-off" (accepted, not in effect),
// "older-model" (a sixth row), "no-effort" (haiku takes none) and
// "mute-readback" (only the first get_settings is answered, as from a claude
// that is gone before the next one).
//
// With FAKE_CLAUDE_REGISTRY (a folder standing for ~/.claude/sessions) and
// FAKE_CLAUDE_SOCKS (a folder for sockets) set, it registers itself as Claude
// Code 2.1.352 does: a <pid>.json entry with its session id, name and a
// messagingSocketPath, first with a placeholder name (30 ms) and then final,
// and a socket that takes one JSON line from a peer. A line is appended to
// $FAKE_CLAUDE_STATE/peer.log and answered as a turn whose result has
// origin {kind: peer, name: <from>}; an empty connection is ignored. The entry
// and the socket go when claude exits.
//
// FAKE_CLAUDE_STATE (a folder) holds <session>.txt (memory),
// responses.log (every control_response received, one JSON per line),
// said.log (each user message's words, one JSON string per line) and
// rules.log (each allow rule added, "<destination> <Tool(content)>", and each
// Bash command that ran, "ran <cmd>") and unknown.log (every line of another type).
package main

import (
	"bufio"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	outMu sync.Mutex
	sid   string
	// What this process started with: a real claude holds its sign-in.
	loggedIn bool
)

func emit(v any) {
	b, _ := json.Marshal(v)
	outMu.Lock()
	os.Stdout.Write(append(b, '\n'))
	outMu.Unlock()
}

// bashCommand is the command a Bash rule's text names.
func bashCommand(rule string) (string, bool) {
	c, ok := strings.CutPrefix(rule, "Bash(")
	return strings.NewReplacer(`\(`, "(", `\)`, ")", `\\`, `\`).Replace(strings.TrimSuffix(c, ")")), ok
}

// fileAllows says the project's settings.local.json allows cmd: read at each
// call, as Claude Code follows the file while it runs.
func fileAllows(cmd string) bool {
	var f struct {
		Permissions struct {
			Allow []string `json:"allow"`
		} `json:"permissions"`
	}
	b, _ := os.ReadFile(filepath.Join(".claude", "settings.local.json"))
	json.Unmarshal(b, &f)
	for _, r := range f.Permissions.Allow {
		if c, ok := bashCommand(r); ok && c == cmd {
			return true
		}
	}
	return false
}

// bashRules are the commands allowed as claude starts: the exact Bash rules of
// `--allowedTools` and of the `--settings` file's permissions.allow. all is
// every command: the text `Bash`, or `Bash(*)`, which Claude Code reads as the
// whole tool (a rule of the process with `*` allows nothing).
func bashRules(args []string) (rules map[string]bool, all bool) {
	var given []string
	for i, a := range args {
		switch {
		case a == "--allowedTools":
			for _, v := range args[i+1:] {
				if strings.HasPrefix(v, "--") {
					break
				}
				given = append(given, v)
			}
		case a == "--settings" && i+1 < len(args):
			var f struct {
				Permissions struct {
					Allow []string `json:"allow"`
				} `json:"permissions"`
			}
			b, _ := os.ReadFile(args[i+1])
			json.Unmarshal(b, &f)
			given = append(given, f.Permissions.Allow...)
		}
	}
	rules = map[string]bool{}
	for _, r := range given {
		all = all || r == "Bash" || r == "Bash(*)"
		if c, ok := bashCommand(r); ok {
			rules[c] = true
		}
	}
	return rules, all
}

func main() {
	args := os.Args[1:]
	if len(args) > 0 && (args[0] == "agents" || args[0] == "stop") {
		subcommand(args)
		return
	}
	if len(args) > 1 && args[0] == "auth" {
		auth(args[1])
		return
	}
	for _, a := range args {
		if a == "--version" {
			if b, err := os.ReadFile(os.Getenv("FAKE_CLAUDE_VERSION_FILE")); err == nil {
				// Said, for a test that must not install before the relay has asked.
				if f, err := os.OpenFile(os.Getenv("FAKE_CLAUDE_VERSION_FILE")+".reads", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
					f.WriteString("read\n")
					f.Close()
				}
				fmt.Println(strings.TrimSpace(string(b)))
				return
			}
			fmt.Println("9.9.9 (fake)")
			return
		}
	}
	state := os.Getenv("FAKE_CLAUDE_STATE")
	if args0 := os.Getenv("FAKE_CLAUDE_ARGS"); args0 != "" {
		os.WriteFile(args0, []byte(strings.Join(args, "\n")+"\ncwd="+mustWd()+"\n"), 0o600)
	}
	for i, a := range args {
		if (a == "--session-id" || a == "--resume") && i+1 < len(args) {
			sid = args[i+1]
		}
	}
	resuming, forking := false, false
	for _, a := range args {
		resuming = resuming || a == "--resume"
		forking = forking || a == "--fork-session"
	}
	origSID := sid
	if resuming && forking {
		// Real claude --fork-session always branches off a copy under a new id,
		// whether or not the source session is currently running elsewhere.
		if strings.HasPrefix(sid, "f0f0f0f0-") {
			sid = "f1f1f1f1-0000-4000-8000-" + sid[24:]
		} else if len(sid) >= 36 {
			sid = "f0f0f0f0-0000-4000-8000-" + sid[24:]
		} else {
			sid = "f0f0f0f0-0000-4000-8000-000000000001"
		}
		if state != "" && origSID != sid {
			if b, err := os.ReadFile(state + "/" + origSID + ".txt"); err == nil {
				os.WriteFile(state+"/"+sid+".txt", b, 0o600)
			}
		}
	} else if resuming && liveElsewhere(sid) {
		fmt.Fprintf(os.Stderr, "Error: That session is running in the background (%s). Run `claude attach …` or `claude stop …` first to resume it here. Add --fork-session to branch off a copy instead.\n", sid[:8])
		os.Exit(1)
	}
	initSID := sid
	if o := os.Getenv("FAKE_CLAUDE_INIT_SID"); o != "" {
		initSID = o
	}
	var memory []string
	memFile := ""
	if state != "" {
		memFile = state + "/" + sid + ".txt"
		if b, err := os.ReadFile(memFile); err == nil {
			memory = strings.Split(strings.TrimRight(string(b), "\n"), "\n")
		}
	}
	remember := func(t string) {
		memory = append(memory, t)
		if memFile != "" {
			os.WriteFile(memFile, []byte(strings.Join(memory, "\n")+"\n"), 0o600)
		}
	}

	loggedIn = signedIn()
	mode, effort := "default", "medium"
	launchedBypass := false
	for i, a := range args {
		if a == "--permission-mode" && i+1 < len(args) {
			mode = args[i+1]
			launchedBypass = mode == "bypassPermissions"
		}
		if a == "--effort" && i+1 < len(args) {
			effort = args[i+1]
		}
	}
	// What get_settings says is applied.
	applied, ultracode := "fake", false
	for i, a := range args {
		if a == "--model" && i+1 < len(args) {
			applied = "claude-" + args[i+1] + "-fake"
		}
	}
	is := func(f string) bool {
		return strings.Contains(","+os.Getenv("FAKE_CLAUDE_MODELS")+",", ","+f+",")
	}
	var cmu sync.Mutex
	reads := 0
	// The Bash commands apply_flag_settings allowed: each apply replaces them.
	var fmu sync.Mutex
	flagRules := map[string]bool{}
	control := func(line []byte) {
		var c struct {
			RequestID string `json:"request_id"`
			Request   struct {
				Subtype  string         `json:"subtype"`
				Mode     string         `json:"mode"`
				Model    string         `json:"model"`
				Settings map[string]any `json:"settings"`
				TaskID   string         `json:"task_id"`

				SendNow     bool   `json:"send_now"`
				MessageUUID string `json:"message_uuid"`
			} `json:"request"`
		}
		if json.Unmarshal(line, &c) != nil {
			return
		}
		cmu.Lock()
		defer cmu.Unlock()
		if state != "" {
			log := "/controls.log"
			if strings.HasPrefix(c.RequestID, "jeansh-relay-") {
				log = "/relay.log"
			}
			f, _ := os.OpenFile(state+log, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
			f.Write(line)
			f.Close()
		}
		ok := func(resp any) {
			emit(map[string]any{"type": "control_response", "response": map[string]any{
				"subtype": "success", "request_id": c.RequestID, "response": resp}})
		}
		switch c.Request.Subtype {
		case "interrupt":
			interrupt(c.RequestID, c.Request.SendNow, c.Request.MessageUUID)
		case "cancel_async_message":
			cancelQueued(c.RequestID, c.Request.MessageUUID)
		case "set_permission_mode":
			if c.Request.Mode == "bypassPermissions" && !launchedBypass {
				emit(map[string]any{"type": "control_response", "response": map[string]any{
					"subtype": "error", "request_id": c.RequestID, "error_code": "bypass_not_launched",
					"error": "Cannot set permission mode to bypassPermissions because the session was not launched with --dangerously-skip-permissions"}})
				return
			}
			mode = c.Request.Mode
			ok(map[string]any{"mode": mode})
			emit(map[string]any{"type": "system", "subtype": "status", "status": nil, "permissionMode": mode})
		case "set_model":
			if is("silent-model") {
				return
			}
			// An unknown model is refused, as the CLI's own check does, and late:
			// it asks the API first.
			if c.Request.Model == "no-such-model" {
				go func() {
					time.Sleep(300 * time.Millisecond)
					emit(map[string]any{"type": "control_response", "response": map[string]any{
						"subtype": "error", "request_id": c.RequestID, "error": "There is no such model · model not changed"}})
				}()
				return
			}
			applied = "claude-" + c.Request.Model + "-fake"
			ok(map[string]any{"model": applied})
		case "apply_flag_settings":
			if v, has := c.Request.Settings["effortLevel"]; has {
				level, isStr := v.(string)
				if !isStr {
					level = "medium" // null: the model's own again
				}
				// Another level turns ultracode off.
				if level != effort {
					effort, ultracode = level, false
				}
			}
			if v, isBool := c.Request.Settings["ultracode"].(bool); isBool {
				ultracode = v && !is("old")
			}
			if perms, has := c.Request.Settings["permissions"].(map[string]any); has {
				// A claude that does not take rules this way.
				if is("dierules") {
					os.Exit(1)
				}
				if is("hangrules") {
					return
				}
				if is("norules") {
					emit(map[string]any{"type": "control_response", "response": map[string]any{
						"subtype": "error", "request_id": c.RequestID, "error": "permissions cannot be set"}})
					return
				}
				list, _ := perms["allow"].([]any)
				fmu.Lock()
				flagRules = map[string]bool{}
				for _, r := range list {
					text, _ := r.(string)
					if cmd, ok := bashCommand(text); ok {
						flagRules[cmd] = true
					}
				}
				fmu.Unlock()
			}
			ok(nil)
		case "stop_task":
			if bgStop(c.Request.TaskID) || jobStop(c.Request.TaskID) {
				ok(map[string]any{})
			} else {
				emit(map[string]any{"type": "control_response", "response": map[string]any{
					"subtype": "error", "request_id": c.RequestID, "error": "No running task found with ID: " + c.Request.TaskID}})
			}
		case "initialize":
			// The slash commands, as the app asks for them before a session.
			answer := map[string]any{"commands": []map[string]any{
				{"name": "compact", "description": "Keep a summary", "builtin": true},
				{"name": "code-review", "description": "Review the diff", "builtin": true},
				{"name": "deploy-check", "description": "Check a deploy"},
			}, "account": map[string]any{"email": "owner@example.com", "organization": "Fake Org"}}
			if !is("old") {
				row := func(value, id, name string) map[string]any {
					m := map[string]any{"value": value, "resolvedModel": id, "displayName": name,
						"description": name + " · $5 per Mtok"}
					if value != "haiku" || !is("no-effort") {
						m["supportsEffort"] = true
						m["supportedEffortLevels"] = []string{"low", "medium", "high", "xhigh", "max"}
					}
					return m
				}
				models := []map[string]any{
					row("default", "claude-opus-5-6", "Default (recommended)"),
					row("opus", "claude-opus-5-6", "Opus"),
					row("fable", "claude-fable-5-2", "Fable"),
					row("sonnet", "claude-sonnet-5-6", "Sonnet"),
					row("haiku", "claude-haiku-5-5", "Haiku"),
				}
				if is("older-model") {
					models = append(models, row("claude-opus-4-8", "claude-opus-4-8", "Opus 4.8"))
				}
				answer["models"] = models
			}
			ok(answer)
		case "get_settings":
			reads++
			if is("mute-readback") && reads > 1 {
				return
			}
			now := map[string]any{"model": applied, "effort": effort}
			if is("no-effort") && strings.Contains(applied, "haiku") {
				now["effort"] = nil
			}
			if !is("old") {
				available := !is("no-ultracode")
				now["ultracodeRequested"] = ultracode
				now["ultracodeAvailable"] = available
				now["ultracode"] = ultracode && available && !is("ultracode-off")
			}
			ok(map[string]any{"applied": now,
				"effective": map[string]any{"env": map[string]any{"TOKEN": "fake-settings-secret"}},
				"sources":   []any{map[string]any{"source": "userSettings"}}})
		default:
			ok(nil)
		}
	}

	responses := make(map[string]chan string)
	var rmu sync.Mutex
	// An ask's id is used once, also by the process a wake or a restart
	// starts: claude's are UUIDs, and a device takes one it has seen for the
	// ask it already shows.
	askFor := func(tool string, input map[string]any) (string, chan string) {
		id := uniqueID("req-")
		ch := make(chan string, 4)
		rmu.Lock()
		responses[id] = ch
		rmu.Unlock()
		emit(map[string]any{"type": "control_request", "request_id": id, "request": map[string]any{
			"subtype": "can_use_tool", "tool_name": tool, "tool_use_id": uniqueID("toolu_"), "input": input}})
		return id, ch
	}
	ups := map[string]any{}
	rules, allBash := bashRules(args)
	deniedOnce := map[string]bool{}
	logLine := func(l string) {
		if state == "" {
			return
		}
		f, _ := os.OpenFile(state+"/rules.log", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
		fmt.Fprintln(f, l)
		f.Close()
	}
	var result func(text string)
	runCmd := func(cmd string) {
		input := map[string]any{"command": cmd, "description": "run " + cmd}
		ran := func() {
			logLine("ran " + cmd)
			tool("Bash", input, false, "ran: "+cmd)
			result("ran " + cmd)
		}
		for _, d := range strings.Split(os.Getenv("FAKE_CLAUDE_DENY_ONCE"), ",") {
			if d != "" && d == cmd && !deniedOnce[cmd] {
				deniedOnce[cmd] = true
				tool("Bash", input, true, "Permission to use Bash with command "+cmd+" has been denied.")
				result("denied by rule " + cmd)
				return
			}
		}
		rmu.Lock()
		allowed := allBash || rules[cmd]
		rmu.Unlock()
		fmu.Lock()
		allowed = allowed || flagRules[cmd]
		fmu.Unlock()
		allowed = allowed || fileAllows(cmd)
		if allowed {
			ran()
			return
		}
		id := uniqueID("req-")
		ch := make(chan string, 4)
		rmu.Lock()
		responses[id] = ch
		rmu.Unlock()
		callID := uniqueID("toolu_")
		emit(map[string]any{"type": "control_request", "request_id": id, "request": map[string]any{
			"subtype": "can_use_tool", "tool_name": "Bash", "input": input, "tool_use_id": callID,
			"permission_suggestions": []any{
				map[string]any{"type": "addRules", "behavior": "allow", "destination": "localSettings",
					"rules": []any{map[string]any{"toolName": "Bash", "ruleContent": cmd}}},
				map[string]any{"type": "setMode", "mode": "acceptEdits", "destination": "session"},
			}}})
		select {
		case b := <-ch:
			rmu.Lock()
			u := ups[id]
			rmu.Unlock()
			if b != "allow" {
				toolWith(callID, "Bash", input, true, "The user denied this.")
				result("denied " + cmd)
				return
			}
			if list, ok := u.([]any); ok {
				for _, e := range list {
					m, _ := e.(map[string]any)
					if m["type"] != "addRules" {
						continue
					}
					dest, _ := m["destination"].(string)
					rs, _ := m["rules"].([]any)
					for _, r := range rs {
						rm, _ := r.(map[string]any)
						content, _ := rm["ruleContent"].(string)
						logLine(fmt.Sprintf("%s %v(%s)", dest, rm["toolName"], content))
						if rm["toolName"] == "Bash" {
							rmu.Lock()
							rules[content] = true
							rmu.Unlock()
						}
					}
				}
			}
			logLine("ran " + cmd)
			toolWith(callID, "Bash", input, false, "ran: "+cmd)
			result("ran " + cmd)
		case <-time.After(60 * time.Second):
			result("timeout")
		}
	}
	result = func(text string) {
		emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
			"role": "assistant", "content": []any{map[string]any{"type": "text", "text": text}}}})
		emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid, "result": text})
	}

	if reg := os.Getenv("FAKE_CLAUDE_REGISTRY"); reg != "" {
		defer startPeer(reg, state)()
	}

	if resuming {
		resumed(args, state)
	}
	defer killJobs()

	r := bufio.NewReaderSize(os.Stdin, 1<<20)
	started := false
	for {
		line, err := r.ReadBytes('\n')
		if len(line) > 0 {
			var m struct {
				Type     string                `json:"type"`
				UUID     string                `json:"uuid"`
				Message  struct{ Content any } `json:"message"`
				Response struct {
					RequestID string         `json:"request_id"`
					Response  map[string]any `json:"response"`
				} `json:"response"`
			}
			if json.Unmarshal(line, &m) == nil {
				switch m.Type {
				case "control_request":
					control(line)
				case "control_response":
					if state != "" {
						f, _ := os.OpenFile(state+"/responses.log", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
						f.Write(line)
						f.Close()
					}
					rmu.Lock()
					ch := responses[m.Response.RequestID]
					rmu.Unlock()
					if ch != nil {
						b, _ := m.Response.Response["behavior"].(string)
						rmu.Lock()
						ups[m.Response.RequestID] = m.Response.Response["updatedPermissions"]
						rmu.Unlock()
						ch <- b
					}
				default:
					// The relay passes no other type on: a test reads this.
					if state != "" {
						f, _ := os.OpenFile(state+"/unknown.log", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
						f.Write(line)
						f.Close()
					}
				case "user":
					text, _ := m.Message.Content.(string)
					if blocks, isList := m.Message.Content.([]any); isList {
						text = blocksText(blocks)
					}
					if state != "" {
						said, _ := json.Marshal(text)
						f, _ := os.OpenFile(state+"/said.log", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
						f.Write(append(said, '\n'))
						f.Close()
					}
					if text == "HOOKASK" {
						// An ask of the host that is no permission's: an
						// answer to it adds no rule.
						emit(map[string]any{"type": "control_request", "request_id": uniqueID("hook-"),
							"request": map[string]any{"subtype": "hook_callback", "callback_id": "h", "input": map[string]any{}}})
						result("asked the hook")
						continue
					}
					if text == "NEWSID" {
						// The conversation goes on under another id, said by
						// the next message's init.
						initSID, started = "c1ea5000-0000-4000-8000-"+sid[24:], false
						result("new id next")
						continue
					}
					if !started {
						started = true
						cmu.Lock()
						emit(map[string]any{"type": "system", "subtype": "init", "session_id": initSID, "model": "fake", "permissionMode": mode,
							"slash_commands": []string{"compact", "clear", "login", "model", "deploy-check", "release-notes"},
							"skills":         []string{"deploy-check", "release-notes"},
							"capabilities":   []string{"interrupt_send_now_v1", "msg_lifecycle_v1"}})
						cmu.Unlock()
					}
					remember(text)
					take := memory
					// As Claude Code 2.1.357: a message with a uuid that arrives
					// while a turn hangs waits, and is taken up once a Stop ends it.
					if !queueBehind(m.UUID, text, func() { handle(text, take, askFor, result, runCmd) }) {
						go handle(text, take, askFor, result, runCmd)
					}
				}
			}
		}
		if err != nil {
			return
		}
	}
}

// tool emits one tool call of the conversation and its result.
func tool(name string, input map[string]any, failed bool, out string) {
	toolWith(uniqueID("toolu_"), name, input, failed, out)
}

// toolWith is tool under a given tool_use_id.
func toolWith(id, name string, input map[string]any, failed bool, out string) {
	emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
		"role": "assistant", "content": []any{map[string]any{"type": "tool_use", "id": id, "name": name, "input": input}}}})
	emit(map[string]any{"type": "user", "session_id": sid, "message": map[string]any{
		"role": "user", "content": []any{map[string]any{"type": "tool_result", "tool_use_id": id, "content": out, "is_error": failed}}}})
}

func absIn(rel string) string {
	if strings.HasPrefix(rel, "/") {
		return rel
	}
	return mustWd() + "/" + rel
}

func handle(text string, memory []string, askFor func(string, map[string]any) (string, chan string), result func(string), runCmd func(string)) {
	ask := func() (string, chan string) {
		return askFor("Write", map[string]any{"file_path": "x.txt", "content": "hi"})
	}
	f := strings.Fields(text)
	if refusedForLimit(f) {
		return
	}
	if handleToSub(text, result) || handleRestore(text, askFor, result) || handleMON(f, result) || handleBG(f, result) || handleCron(f, result) || handleJob(f, result) {
		return
	}
	switch {
	case strings.HasPrefix(text, "HANG"):
		hang(text)
		return
	case strings.HasPrefix(text, "The user now allows `Bash(") && strings.Contains(text, ")`"):
		runCmd(text[len("The user now allows `Bash("):strings.Index(text, ")`")])
		return
	case len(f) >= 4 && f[0] == "MCP":
		args := strings.Join(f[3:], " ")
		out, failed := callMCP(f[1], f[2], args)
		var input map[string]any
		json.Unmarshal([]byte(args), &input)
		tool("mcp__"+f[1]+"__"+f[2], input, failed, out)
		result("mcp done")
		return
	case len(f) >= 2 && f[0] == "RUN":
		runCmd(strings.TrimSpace(strings.TrimPrefix(text, "RUN")))
		return
	case len(f) >= 2 && f[0] == "WRITE":
		path := absIn(f[1])
		body := ""
		if len(f) > 2 {
			body = strings.ReplaceAll(strings.Join(f[2:], " "), "|", "\n") + "\n"
		}
		os.WriteFile(path, []byte(body), 0o644)
		tool("Write", map[string]any{"file_path": path, "content": body}, false, "File created")
		result("wrote " + f[1])
		return
	case len(f) >= 2 && f[0] == "READ":
		path := absIn(f[1])
		b, err := os.ReadFile(path)
		if err != nil {
			tool("Read", map[string]any{"file_path": path}, true, err.Error())
		} else {
			tool("Read", map[string]any{"file_path": path}, false, string(b))
		}
		result("read " + f[1])
		return
	case len(f) >= 4 && f[0] == "EDIT":
		path := absIn(f[1])
		b, _ := os.ReadFile(path)
		os.WriteFile(path, []byte(strings.Replace(string(b), f[2], f[3], 1)), 0o644)
		tool("Edit", map[string]any{"file_path": path, "old_string": f[2], "new_string": f[3]}, false, "File edited")
		result("edited " + f[1])
		return
	case len(f) >= 2 && f[0] == "REFUSE":
		tool("Write", map[string]any{"file_path": absIn(f[1]), "content": "nope\n"}, true, "The user doesn't want to proceed with this tool use.")
		result("refused " + f[1])
		return
	case len(f) >= 2 && f[0] == "SAY":
		result(strings.Join(f[1:], " "))
		return
	}
	// A host whose environment lacks USER or HOME: Claude Code finds no
	// sign-in (it keys it on the login name), whatever the message says.
	if os.Getenv("FAKE_CLAUDE_NEED_ENV") != "" && (os.Getenv("USER") == "" || os.Getenv("HOME") == "") {
		text = "NOLOGIN"
	}
	// A sign-in that lives in a variable the user's shell profile exports.
	if n := os.Getenv("FAKE_CLAUDE_NEED_VAR"); n != "" && os.Getenv(n) == "" {
		text = "NOLOGIN"
	}
	switch {
	case strings.Contains(text, "NOLOGIN") && !loggedIn:
		// Claude Code not signed in, as the stream says it: an assistant
		// message flagged authentication_failed and an error result.
		emit(map[string]any{"type": "assistant", "session_id": sid, "error": "authentication_failed",
			"message": map[string]any{"role": "assistant", "content": []any{map[string]any{"type": "text", "text": "Not logged in · Please run /login"}}}})
		emit(map[string]any{"type": "result", "subtype": "success", "is_error": true, "session_id": sid,
			"result": "Not logged in · Please run /login", "api_error_status": nil})
	case strings.Contains(text, "NOLOGIN"):
		result("signed in")
	case strings.Contains(text, "SCREENSHOT"):
		// A tool that answers with a picture, as a Read of one does.
		id := uniqueID("toolu_")
		emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
			"role": "assistant", "content": []any{map[string]any{"type": "tool_use", "id": id, "name": "Read", "input": map[string]any{"file_path": absIn("shot.png")}}}}})
		emit(map[string]any{"type": "user", "session_id": sid, "message": map[string]any{
			"role": "user", "content": []any{map[string]any{"type": "tool_result", "tool_use_id": id, "content": []any{
				map[string]any{"type": "image", "source": map[string]any{"type": "base64", "media_type": "image/png", "data": "c2NyZWVuc2hvdA=="}}}}}},
			"tool_use_result": map[string]any{"type": "image", "file": map[string]any{"base64": "c2NyZWVuc2hvdA=="}}})
		result("looked")
	case strings.Contains(text, "MERMAID"):
		result("The flow:\n\n```mermaid\nflowchart TD\n  A[Start] --> B{Ok?}\n  B -->|yes| C[Done]\n  B -->|no| A\n```\n\nthat is all")
	case strings.Contains(text, "WHICH"):
		exe, _ := os.Executable()
		result("which: " + exe + " user=" + os.Getenv("USER") + " path=" + os.Getenv("PATH"))
	case strings.Contains(text, "TMUXENV"):
		result("tmux=" + os.Getenv("TMUX") + " pane=" + os.Getenv("TMUX_PANE"))
	case strings.Contains(text, "TOKENVALUE"):
		result("token: " + os.Getenv("CLAUDE_CODE_OAUTH_TOKEN") + " other: " + os.Getenv("OTHER_SECRET"))
	case strings.Contains(text, "EXIT3"):
		os.Exit(3)
	case strings.Contains(text, "SKIPPED"):
		tool("Bash", map[string]any{"command": "ls skipped"}, true,
			"<tool_use_error>This call has not run, because a message for you came first. Please address it and call again if it is still needed.</tool_use_error>")
		tool("Read", map[string]any{"file_path": "/nope"}, true, "<tool_use_error>File does not exist.</tool_use_error>")
		result("skipped done")
	case strings.HasPrefix(text, "LONG "):
		// LONG n: n answers of mixed heights, each opening with "msg i".
		n, _ := strconv.Atoi(strings.TrimSpace(strings.TrimPrefix(text, "LONG ")))
		for i := 0; i < n; i++ {
			var b strings.Builder
			fmt.Fprintf(&b, "msg %d", i)
			for k := 1; k < 1+(i*7)%6; k++ {
				fmt.Fprintf(&b, "\n\nline %d of message %d", k, i)
			}
			emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
				"role": "assistant", "content": []any{map[string]any{"type": "text", "text": b.String()}}}})
		}
		result("long done")
	case strings.HasPrefix(text, "LATER "):
		// LATER n: after four seconds, n more answers, as a reader scrolled
		// up sees them arrive.
		n, _ := strconv.Atoi(strings.TrimSpace(strings.TrimPrefix(text, "LATER ")))
		time.Sleep(4 * time.Second)
		for i := 0; i < n; i++ {
			emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
				"role": "assistant", "content": []any{map[string]any{"type": "text", "text": fmt.Sprintf("later %d", i)}}}})
		}
		result("later done")
	case strings.Contains(text, "SLOW"):
		time.Sleep(1500 * time.Millisecond)
		result("slow done")
	case strings.Contains(text, "MANY"):
		for i := 0; i < 5000; i++ {
			emit(map[string]any{"type": "assistant", "n": i})
		}
		result("many done")
	case strings.Contains(text, "BIG"):
		blob := strings.Repeat("x", 256<<10)
		for i := 0; i < 40; i++ {
			emit(map[string]any{"type": "assistant", "n": i, "blob": blob})
		}
		result("big done")
	case strings.Contains(text, "RECALL"):
		result("memory: " + strings.Join(memory, " | "))
	case strings.Contains(text, "CANCEL"):
		id, _ := ask()
		time.Sleep(50 * time.Millisecond)
		emit(map[string]any{"type": "control_cancel_request", "request_id": id})
		result("cancelled")
	case strings.Contains(text, "QUESTION"):
		_, ch := askFor("AskUserQuestion", map[string]any{"questions": []any{map[string]any{
			"question": "What should change?", "header": "Change", "multiSelect": false,
			"options": []any{
				map[string]any{"label": "Nothing", "description": "Leave it."},
				map[string]any{"label": "Everything", "description": "Start over."},
			}}}})
		select {
		case <-ch:
			result("answered")
		case <-time.After(60 * time.Second):
			result("timeout")
		}
	case strings.HasPrefix(text, "OPENASK"): // before ASK, which it contains
		ask()
		result("asked")
	case strings.Contains(text, "ASK"):
		id, ch := ask()
		t := interruptible(id)
		select {
		case <-t.abort:
			interrupted("", " for tool use")
		case b := <-ch:
			answered(t)
			if b == "allow" {
				result("allowed")
			} else {
				result("denied")
			}
		case <-time.After(60 * time.Second):
			result("timeout")
		}
	default:
		result("echo: " + text)
	}
}

// auth fakes `claude auth status` and `claude auth login`.
func auth(verb string) {
	state := os.Getenv("FAKE_CLAUDE_STATE")
	switch verb {
	case "status":
		in := signedIn()
		fmt.Printf("{\n  \"loggedIn\": %t\n}\n", in)
		if !in {
			os.Exit(1)
		}
	case "login":
		os.WriteFile(state+"/login.pid", []byte(strconv.Itoa(os.Getpid())), 0o600)
		fmt.Println("Opening browser to sign in…")
		fmt.Println("If the browser didn't open, visit: https://claude.example/oauth/authorize?code=true&state=fake")
		fmt.Print("Paste code here if prompted > ")
		line, err := bufio.NewReader(os.Stdin).ReadString('\n')
		if err != nil {
			// Nothing more will come, and a browser never calls back.
			time.Sleep(time.Hour)
		}
		switch strings.TrimSpace(line) {
		case "good-code":
			os.WriteFile(state+"/signed-in", nil, 0o600)
		case "no-keychain": // said to be in, and nothing kept
		default:
			fmt.Println("Login failed: Invalid code")
			os.Exit(1)
		}
		fmt.Println("Login successful.")
	default:
		os.Exit(2)
	}
}

// signedIn: a test that has "signed in" leaves $FAKE_CLAUDE_STATE/signed-in.
func signedIn() bool {
	if os.Getenv("CLAUDE_CODE_OAUTH_TOKEN") != "" {
		return true
	}
	state := os.Getenv("FAKE_CLAUDE_STATE")
	if state == "" {
		return false
	}
	_, err := os.Stat(state + "/signed-in")
	return err == nil
}

func mustWd() string { d, _ := os.Getwd(); return d }

// subcommand fakes `claude agents --json --all [--cwd P]` and `claude stop ID`
// over the JSON array in $FAKE_CLAUDE_AGENTS. A stop turns the entry into a
// stopped one (no status) and is recorded in $FAKE_CLAUDE_STATE/stops.log.
func subcommand(args []string) {
	file := os.Getenv("FAKE_CLAUDE_AGENTS")
	b, err := os.ReadFile(file)
	if err != nil {
		fmt.Fprintln(os.Stderr, "no agents file")
		os.Exit(1)
	}
	var rows []map[string]any
	json.Unmarshal(b, &rows)
	if args[0] == "agents" {
		cwd := ""
		for i, a := range args {
			if a == "--cwd" && i+1 < len(args) {
				cwd = args[i+1]
			}
		}
		out := []map[string]any{}
		for _, r := range rows {
			if c, _ := r["cwd"].(string); !ended(r) && (cwd == "" || strings.HasPrefix(c, cwd)) {
				out = append(out, r)
			}
		}
		b, _ := json.Marshal(out)
		fmt.Println(string(b))
		return
	}
	if len(args) < 2 {
		os.Exit(2)
	}
	for _, r := range rows {
		if r["id"] == args[1] {
			delete(r, "status")
			r["state"] = "stopped"
		}
	}
	b, _ = json.Marshal(rows)
	os.WriteFile(file, b, 0o600)
	if st := os.Getenv("FAKE_CLAUDE_STATE"); st != "" {
		f, _ := os.OpenFile(st+"/stops.log", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
		fmt.Fprintln(f, args[1])
		f.Close()
	}
}

// blocksText is a user message given as content blocks, as text: the text
// blocks joined by a newline, and each image as "[image MEDIA-TYPE N bytes]"
// where N is the length of its decoded data, so a test can see what arrived.
func blocksText(blocks []any) string {
	var parts []string
	for _, b := range blocks {
		blk, _ := b.(map[string]any)
		switch blk["type"] {
		case "text":
			if t, ok := blk["text"].(string); ok {
				parts = append(parts, t)
			}
		case "image":
			src, _ := blk["source"].(map[string]any)
			data, _ := src["data"].(string)
			raw, _ := base64.StdEncoding.DecodeString(data)
			parts = append(parts, fmt.Sprintf("[image %v %d bytes]", src["media_type"], len(raw)))
		}
	}
	return strings.Join(parts, "\n")
}

// ended: the row is of a process that has gone, which claude no longer lists.
func ended(r map[string]any) bool {
	pid, ok := r["pid"].(float64)
	return ok && !running(int(pid))
}

// liveElsewhere says whether the session is listed as still running (the
// agents file's status idle or busy, state blocked or working): what the real
// claude refuses to resume without --fork-session.
func liveElsewhere(session string) bool {
	b, err := os.ReadFile(os.Getenv("FAKE_CLAUDE_AGENTS"))
	if err != nil {
		return false
	}
	var rows []map[string]any
	if json.Unmarshal(b, &rows) != nil {
		return false
	}
	// Every row of it: an old one can be listed before the live one.
	for _, r := range rows {
		if r["sessionId"] != session || ended(r) {
			continue
		}
		st, _ := r["status"].(string)
		state, _ := r["state"].(string)
		if st == "idle" || st == "busy" || state == "blocked" || state == "working" {
			return true
		}
	}
	return false
}

// startPeer registers this process like a claude that takes peer messages and
// returns what removes the registration again.
func startPeer(reg, state string) func() {
	socks := os.Getenv("FAKE_CLAUDE_SOCKS")
	os.MkdirAll(reg, 0o700)
	os.MkdirAll(socks, 0o700)
	pid := os.Getpid()
	entry := filepath.Join(reg, fmt.Sprintf("%d.json", pid))
	sock := filepath.Join(socks, fmt.Sprintf("fake-%d.sock", pid))
	write := func(name, path string) {
		b, _ := json.Marshal(map[string]any{"pid": pid, "sessionId": sid, "name": name,
			"cwd": mustWd(), "procStart": "fake", "peerProtocol": 1, "messagingSocketPath": path})
		if err := replaceFile(entry, b); err != nil {
			fmt.Fprintln(os.Stderr, "fakeclaude: registry entry:", err)
		}
	}
	var once sync.Once
	cleanup := func() {
		once.Do(func() {
			os.Remove(entry)
			os.Remove(sock)
		})
	}
	// A placeholder name made from the folder shows for a moment, as in the
	// real thing, and the socket takes connections only afterwards.
	write(filepath.Base(mustWd()), "")
	go func() {
		time.Sleep(30 * time.Millisecond)
		ln, err := net.Listen("unix", sock)
		if err != nil {
			return
		}
		write("peer-"+sid[:8], sock)
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				c.SetReadDeadline(time.Now().Add(3 * time.Second))
				line, _ := bufio.NewReader(c).ReadBytes('\n')
				if len(strings.TrimSpace(string(line))) == 0 {
					return // a probe
				}
				var m struct {
					From string `json:"from"`
					Text string `json:"text"`
				}
				json.Unmarshal(line, &m)
				if state != "" {
					f, _ := os.OpenFile(state+"/peer.log", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
					f.WriteString(strings.TrimSpace(string(line)) + "\n")
					f.Close()
				}
				emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
					"role": "assistant", "content": []any{map[string]any{"type": "text", "text": "peer: " + m.Text}}}})
				emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid,
					"result": "peer: " + m.Text, "origin": map[string]any{"kind": "peer", "name": m.From}})
			}()
		}
	}()
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sigs
		cleanup()
		os.Exit(0)
	}()
	return cleanup
}
