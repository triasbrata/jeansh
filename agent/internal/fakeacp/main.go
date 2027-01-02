// fakeacp is a standalone ACP (Agent Client Protocol) JSON-RPC 2.0 stdio
// test server modeling Antigravity (`agy 1.6.7 acp --stdio --disable-telemetry`).
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type rpcEnvelope struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   json.RawMessage `json:"error,omitempty"`
}

type savedTurn struct {
	UserText  string `json:"user_text"`
	AgentText string `json:"agent_text"`
}

type mcpServerSpec struct {
	Name    string   `json:"name"`
	Command string   `json:"command"`
	Args    []string `json:"args"`
}

type sessionState struct {
	ID         string          `json:"id"`
	Cwd        string          `json:"cwd"`
	Model      string          `json:"model"`
	Effort     string          `json:"effort"`
	Mode       string          `json:"mode"`
	Title      string          `json:"title,omitempty"`
	UpdatedAt  string          `json:"updatedAt,omitempty"`
	Status     string          `json:"status,omitempty"`
	MCPServers []mcpServerSpec `json:"mcp_servers,omitempty"`
	History    []savedTurn     `json:"history,omitempty"`
}

var (
	outMu          sync.Mutex
	stateDir       string
	launchedBypass bool
	serverReqN     atomic.Int64

	sessMu sync.Mutex
	cur    *sessionState

	respMu      sync.Mutex
	permWaiters = map[string]chan json.RawMessage{}

	cancelMu sync.Mutex
	cancelCh chan struct{}
)

func main() {
	stateDir = os.Getenv("FAKE_ACP_STATE")
	if len(os.Args) >= 2 && os.Args[1] == "login" {
		runLogin()
		return
	}
	if len(os.Args) >= 3 && os.Args[1] == "conversations" && os.Args[2] == "list" {
		runConversationsList()
		return
	}
	for _, a := range os.Args[1:] {
		if a == "--version" {
			fmt.Println("agy 1.6.7")
			return
		}
		if a == "--dangerously-skip-permissions" {
			launchedBypass = true
		}
	}
	if stateDir != "" {
		_ = os.MkdirAll(filepath.Join(stateDir, "sessions"), 0o700)
		appendLog("args.log", map[string]any{"args": os.Args[1:]})
	}

	br := bufio.NewReaderSize(os.Stdin, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		trimmed := bytes.TrimSpace(line)
		if len(trimmed) > 0 && trimmed[0] == '{' {
			handleLine(trimmed)
		}
		if err != nil {
			cancelAll()
			return
		}
	}
}

func writeJSON(v any) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
	outMu.Lock()
	_, _ = os.Stdout.Write(buf.Bytes())
	outMu.Unlock()
}

func sendResult(id json.RawMessage, result any) {
	writeJSON(struct {
		JSONRPC string          `json:"jsonrpc"`
		ID      json.RawMessage `json:"id"`
		Result  any             `json:"result"`
	}{JSONRPC: "2.0", ID: id, Result: result})
}

func sendError(id json.RawMessage, code int, msg string) {
	writeJSON(struct {
		JSONRPC string          `json:"jsonrpc"`
		ID      json.RawMessage `json:"id"`
		Error   map[string]any  `json:"error"`
	}{JSONRPC: "2.0", ID: id, Error: map[string]any{"code": code, "message": msg}})
}

func sendNotify(method string, params any) {
	writeJSON(struct {
		JSONRPC string `json:"jsonrpc"`
		Method  string `json:"method"`
		Params  any    `json:"params"`
	}{JSONRPC: "2.0", Method: method, Params: params})
}

func sendSessionUpdate(sid string, update map[string]any) {
	sendNotify("session/update", map[string]any{
		"sessionId": sid,
		"update":    update,
	})
}

func appendLog(name string, v any) {
	if stateDir == "" {
		return
	}
	b, _ := json.Marshal(v)
	f, err := os.OpenFile(filepath.Join(stateDir, name), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return
	}
	_, _ = f.Write(append(b, '\n'))
	_ = f.Close()
}

func saveSession(st *sessionState) {
	if stateDir == "" || st == nil || st.ID == "" {
		return
	}
	b, _ := json.MarshalIndent(st, "", "  ")
	_ = os.WriteFile(filepath.Join(stateDir, "sessions", st.ID+".json"), b, 0o600)
}

func loadSession(sid string) (*sessionState, error) {
	if stateDir == "" {
		return nil, os.ErrNotExist
	}
	b, err := os.ReadFile(filepath.Join(stateDir, "sessions", sid+".json"))
	if err != nil {
		return nil, err
	}
	var st sessionState
	if err := json.Unmarshal(b, &st); err != nil {
		return nil, err
	}
	return &st, nil
}

func configOptionsFor(st *sessionState) []map[string]any {
	opts := []map[string]any{
		{
			"id":           "model",
			"name":         "Model",
			"category":     "model",
			"type":         "select",
			"currentValue": st.Model,
			"options": []map[string]any{
				{"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
				{"value": "Gemini Neon (High)", "name": "Gemini Neon (High)"},
				{"value": "gemini-flash-lite", "name": "Gemini Flash Lite"},
			},
		},
		{
			"id":           "mode",
			"name":         "Mode",
			"category":     "mode",
			"type":         "select",
			"currentValue": st.Mode,
			"options": []map[string]any{
				{"value": "default", "name": "Default"},
				{"value": "accept-edits", "name": "Accept Edits"},
				{"value": "auto", "name": "Auto"},
				{"value": "plan", "name": "Plan"},
			},
		},
	}

	switch st.Model {
	case "gemini-flash-lite":
		// No thought_level for flash-lite.
	case "Gemini Neon (High)":
		if st.Effort != "low" && st.Effort != "high" {
			st.Effort = "high"
		}
		opts = append(opts, map[string]any{
			"id":           "thought_level",
			"name":         "Thought Level",
			"category":     "thought_level",
			"type":         "select",
			"currentValue": st.Effort,
			"options": []map[string]any{
				{"value": "low", "name": "Low"},
				{"value": "high", "name": "High"},
			},
		})
	default:
		if st.Effort == "" {
			st.Effort = "high"
		}
		opts = append(opts, map[string]any{
			"id":           "thought_level",
			"name":         "Thought Level",
			"category":     "thought_level",
			"type":         "select",
			"currentValue": st.Effort,
			"options": []map[string]any{
				{"value": "low", "name": "Low"},
				{"value": "medium", "name": "Medium"},
				{"value": "high", "name": "High"},
				{"value": "xhigh", "name": "Extra High"},
			},
		})
	}
	return opts
}

func handleLine(line []byte) {
	var env rpcEnvelope
	if json.Unmarshal(line, &env) != nil {
		return
	}
	hasID := len(bytes.TrimSpace(env.ID)) > 0 && !bytes.Equal(bytes.TrimSpace(env.ID), []byte("null"))

	// Response from client to our server->client request (e.g. session/request_permission).
	if env.Method == "" && hasID {
		rawID := string(bytes.TrimSpace(env.ID))
		appendLog("responses.log", map[string]any{
			"raw_id": rawID,
			"result": env.Result,
			"error":  env.Error,
		})
		respMu.Lock()
		ch, ok := permWaiters[rawID]
		if ok {
			delete(permWaiters, rawID)
		}
		respMu.Unlock()
		if ok {
			ch <- append(json.RawMessage(nil), env.Result...)
		}
		return
	}

	appendLog("rpc.log", map[string]any{
		"method": env.Method,
		"has_id": hasID,
		"params": env.Params,
	})

	switch env.Method {
	case "initialize":
		if os.Getenv("FAKE_ACP_UNAUTH") == "initialize" {
			sendError(env.ID, -32001, "Unauthenticated: please run agy login")
			return
		}
		sendResult(env.ID, map[string]any{
			"protocolVersion": 1,
			"agentCapabilities": map[string]any{
				"loadSession": true,
				"sessionCapabilities": map[string]any{
					"list": map[string]any{},
					"load": map[string]any{},
				},
			},
			"agentInfo": map[string]any{
				"name":    "antigravity",
				"version": "1.6.7",
			},
		})

	case "session/list":
		var p struct {
			Cwd string `json:"cwd"`
		}
		_ = json.Unmarshal(env.Params, &p)
		list := listSavedSessions(p.Cwd)
		sendResult(env.ID, map[string]any{
			"sessions": list,
		})

	case "session/new":
		if os.Getenv("FAKE_ACP_UNAUTH") == "session/new" {
			sendError(env.ID, -32001, "Not authenticated: run agy login")
			return
		}
		var p struct {
			Cwd        string          `json:"cwd"`
			MCPServers []mcpServerSpec `json:"mcpServers"`
		}
		_ = json.Unmarshal(env.Params, &p)
		sid := os.Getenv("FAKE_ACP_SESSION_ID")
		if sid == "" {
			sid = nextSessionID()
		}
		st := &sessionState{
			ID:         sid,
			Cwd:        p.Cwd,
			Model:      "gemini-4-neon",
			Effort:     "high",
			Mode:       "default",
			MCPServers: p.MCPServers,
		}
		sessMu.Lock()
		cur = st
		saveSession(st)
		sessMu.Unlock()

		sendResult(env.ID, map[string]any{
			"sessionId":     st.ID,
			"configOptions": configOptionsFor(st),
		})
		sendSessionUpdate(st.ID, map[string]any{
			"sessionUpdate": "available_commands_update",
			"availableCommands": []map[string]any{
				{"name": "plan", "description": "Switch to plan mode"},
				{"name": "review", "description": "Review recent changes"},
			},
		})

	case "session/load":
		if os.Getenv("FAKE_ACP_UNAUTH") == "session/load" {
			sendError(env.ID, -32001, "Unauthenticated: run agy login")
			return
		}
		var p struct {
			SessionID  string          `json:"sessionId"`
			Cwd        string          `json:"cwd"`
			MCPServers []mcpServerSpec `json:"mcpServers"`
		}
		_ = json.Unmarshal(env.Params, &p)
		st, err := loadSession(p.SessionID)
		if err != nil {
			sendError(env.ID, -32002, "session not found: "+p.SessionID)
			return
		}
		if p.Cwd != "" {
			st.Cwd = p.Cwd
		}
		st.MCPServers = p.MCPServers
		// Empirical Surprise A1: real `agy acp` resets model, thought_level, and
		// mode back to defaults on session/load!
		st.Model = "gemini-4-neon"
		st.Effort = "high"
		st.Mode = "default"
		sessMu.Lock()
		cur = st
		saveSession(st)
		sessMu.Unlock()

		// CRITICAL agy 1.6.7 QUIRK: replay all prior turns as session/update
		// notifications BEFORE returning the session/load response!
		for i, turn := range st.History {
			sendSessionUpdate(st.ID, map[string]any{
				"sessionUpdate": "user_message_chunk",
				"content":       map[string]any{"type": "text", "text": turn.UserText},
			})
			sendSessionUpdate(st.ID, map[string]any{
				"sessionUpdate": "tool_call",
				"toolCallId":    fmt.Sprintf("replayed-call-%d", i+1),
				"title":         "Replayed Read",
				"kind":          "read",
				"status":        "completed",
				"rawInput":      map[string]any{"file_path": "replayed.txt"},
			})
			sendSessionUpdate(st.ID, map[string]any{
				"sessionUpdate": "tool_call_update",
				"toolCallId":    fmt.Sprintf("replayed-call-%d", i+1),
				"status":        "completed",
				"content": []map[string]any{
					{"type": "content", "content": map[string]any{"type": "text", "text": "replayed output"}},
				},
			})
			sendSessionUpdate(st.ID, map[string]any{
				"sessionUpdate": "agent_message_chunk",
				"content":       map[string]any{"type": "text", "text": turn.AgentText},
			})
		}
		sendSessionUpdate(st.ID, map[string]any{
			"sessionUpdate": "available_commands_update",
			"availableCommands": []map[string]any{
				{"name": "plan", "description": "Switch to plan mode"},
				{"name": "review", "description": "Review recent changes"},
			},
		})
		sendResult(env.ID, map[string]any{
			"sessionId":     st.ID,
			"configOptions": configOptionsFor(st),
		})

	case "session/set_config_option":
		var p struct {
			SessionID string `json:"sessionId"`
			ConfigID  string `json:"configId"`
			Value     string `json:"value"`
		}
		_ = json.Unmarshal(env.Params, &p)
		sessMu.Lock()
		st := cur
		if st == nil {
			sessMu.Unlock()
			sendError(env.ID, -32002, "no active session")
			return
		}
		if shouldRefuseConfig(p.ConfigID, p.Value) {
			sessMu.Unlock()
			sendError(env.ID, -32602, "config option refused: "+p.ConfigID+"="+p.Value)
			return
		}
		switch p.ConfigID {
		case "model":
			if p.Value == "bad-model" {
				sessMu.Unlock()
				sendError(env.ID, -32602, "unknown model: "+p.Value)
				return
			}
			st.Model = p.Value
		case "thought_level":
			st.Effort = p.Value
		case "mode":
			valid := map[string]bool{"default": true, "accept-edits": true, "auto": true, "plan": true}
			if !valid[p.Value] {
				sessMu.Unlock()
				sendError(env.ID, -32602, "invalid mode: "+p.Value)
				return
			}
			st.Mode = p.Value
		default:
			sessMu.Unlock()
			sendError(env.ID, -32602, "unknown configId: "+p.ConfigID)
			return
		}
		opts := configOptionsFor(st)
		saveSession(st)
		sessMu.Unlock()
		sendResult(env.ID, map[string]any{"configOptions": opts})

	case "session/cancel":
		cancelAll()

	case "session/close":
		sendResult(env.ID, map[string]any{})

	case "session/prompt":
		// Run prompt in a goroutine so stdin keeps reading permission responses
		// and session/cancel notifications while a turn is active!
		idCopy := append(json.RawMessage(nil), env.ID...)
		paramsCopy := append(json.RawMessage(nil), env.Params...)
		go handlePrompt(idCopy, paramsCopy)

	default:
		if hasID {
			sendError(env.ID, -32601, "method not found: "+env.Method)
		}
	}
}

func handlePrompt(id json.RawMessage, params json.RawMessage) {
	if os.Getenv("FAKE_ACP_UNAUTH") == "session/prompt" {
		sendError(id, 401, "Unauthenticated: run agy login")
		return
	}
	var p struct {
		SessionID string `json:"sessionId"`
		Prompt    []struct {
			Type     string `json:"type"`
			Text     string `json:"text"`
			Data     string `json:"data"`
			MimeType string `json:"mimeType"`
		} `json:"prompt"`
	}
	_ = json.Unmarshal(params, &p)

	var textParts []string
	var imgMime string
	var imgLen int
	for _, blk := range p.Prompt {
		if blk.Type == "text" {
			textParts = append(textParts, blk.Text)
		} else if blk.Type == "image" {
			imgMime = blk.MimeType
			imgLen = len(blk.Data)
		}
	}
	text := strings.TrimSpace(strings.Join(textParts, "\n"))

	sessMu.Lock()
	st := cur
	sessMu.Unlock()
	if st == nil {
		sendError(id, -32002, "no active session")
		return
	}
	sid := st.ID

	cch := make(chan struct{})
	cancelMu.Lock()
	cancelCh = cch
	cancelMu.Unlock()
	defer func() {
		cancelMu.Lock()
		if cancelCh == cch {
			cancelCh = nil
		}
		cancelMu.Unlock()
	}()

	switch {
	case strings.Contains(text, "AUTH_ERR"):
		sendError(id, 401, "Unauthenticated: token expired")
		return

	case strings.HasPrefix(text, "QUOTA_LIMIT"):
		rest := strings.TrimSpace(strings.TrimPrefix(text, "QUOTA_LIMIT"))
		if rest == "" || rest == "none" {
			sendError(id, 429, "Individual quota reached. Please upgrade your subscription to increase your limits.")
		} else {
			sendError(id, 429, fmt.Sprintf("Individual quota reached. Please upgrade your subscription to increase your limits. Resets in %s.", rest))
		}
		return

	case strings.Contains(text, "QUOTA_PROSE"):
		reply := "HTTP 429 RESOURCE_EXHAUSTED: Individual quota reached. Resets in 2s. (This is normal documentation prose.)"
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		recordTurn(st, text, reply)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "HANG"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Working on long task..."},
		})
		<-cch
		sendResult(id, map[string]any{"stopReason": "cancelled"})
		return

	case strings.Contains(text, "TOOL_DIFF"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Applying "},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "the edit now."},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_edit_1",
			"title":         "Edit main.go",
			"kind":          "edit",
			"status":        "pending",
			"rawInput":      map[string]any{"file_path": "main.go"},
			"locations":     []map[string]any{{"path": "main.go", "line": 2}},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_edit_1",
			"status":        "in_progress",
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_edit_1",
			"status":        "completed",
			"content": []map[string]any{
				{
					"type":    "diff",
					"path":    "main.go",
					"oldText": "package main\nfunc old() {}\n",
					"newText": "package main\nfunc updated() {}\n",
				},
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Edit complete."},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "usage_update",
			"used":          1500,
			"size":          1000000,
			"inputTokens":   120,
			"outputTokens":  45,
			"cost":          map[string]any{"amount": 0.004, "currency": "USD"},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "session_info_update",
			"title":         "Edit main.go",
		})
		recordTurn(st, text, "Edit complete.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "ASK_PERM"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Need permission to run command."},
		})
		// agy 1.6.7 sends STRING IDs like "1" for server -> client requests!
		reqNum := serverReqN.Add(1)
		strID := strconv.FormatInt(reqNum, 10)
		rawID := json.RawMessage(`"` + strID + `"`)
		waitCh := make(chan json.RawMessage, 1)
		respMu.Lock()
		permWaiters[string(rawID)] = waitCh
		respMu.Unlock()

		writeJSON(struct {
			JSONRPC string          `json:"jsonrpc"`
			ID      json.RawMessage `json:"id"`
			Method  string          `json:"method"`
			Params  any             `json:"params"`
		}{
			JSONRPC: "2.0",
			ID:      rawID,
			Method:  "session/request_permission",
			Params: map[string]any{
				"sessionId": sid,
				"toolCall": map[string]any{
					"toolCallId": "call_perm_" + strID,
					"title":      "Run echo hi",
					"kind":       "execute",
					"rawInput":   map[string]any{"command": "echo hi"},
				},
				"options": []map[string]any{
					{"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
					{"optionId": "allow_always", "name": "Allow always", "kind": "allow_always"},
					{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
				},
			},
		})

		select {
		case resRaw := <-waitCh:
			var res struct {
				Outcome struct {
					Outcome  string `json:"outcome"`
					OptionID string `json:"optionId"`
				} `json:"outcome"`
			}
			_ = json.Unmarshal(resRaw, &res)
			if res.Outcome.Outcome == "cancelled" {
				sendResult(id, map[string]any{"stopReason": "cancelled"})
				return
			}
			reply := "Permission denied (" + res.Outcome.OptionID + ")"
			if strings.HasPrefix(res.Outcome.OptionID, "allow") {
				sendSessionUpdate(sid, map[string]any{
					"sessionUpdate": "tool_call",
					"toolCallId":    "call_perm_" + strID,
					"title":         "Run echo hi",
					"kind":          "execute",
					"status":        "completed",
					"rawInput":      map[string]any{"command": "echo hi"},
					"rawOutput":     "hi\n",
				})
				reply = "Permission granted (" + res.Outcome.OptionID + ")"
			}
			sendSessionUpdate(sid, map[string]any{
				"sessionUpdate": "agent_message_chunk",
				"content":       map[string]any{"type": "text", "text": reply},
			})
			recordTurn(st, text, reply)
			sendResult(id, map[string]any{"stopReason": "end_turn"})
			return
		case <-cch:
			sendResult(id, map[string]any{"stopReason": "cancelled"})
			return
		}

	case strings.Contains(text, "RUN_COMMAND_PERM"):
		reqNum := serverReqN.Add(1)
		strID := strconv.FormatInt(reqNum, 10)
		rawID := json.RawMessage(`"` + strID + `"`)
		waitCh := make(chan json.RawMessage, 1)
		respMu.Lock()
		permWaiters[string(rawID)] = waitCh
		respMu.Unlock()

		rawIn := map[string]any{
			"CommandLine":                "git status",
			"toolSummary":                "Check git status",
			"WaitMsBeforeAsync":          5000,
			"IsDaemon":                   false,
			"NotificationTimeoutSeconds": 30,
			"BypassSandbox":              true,
			"title":                      "Run git status",
		}
		writeJSON(struct {
			JSONRPC string          `json:"jsonrpc"`
			ID      json.RawMessage `json:"id"`
			Method  string          `json:"method"`
			Params  any             `json:"params"`
		}{
			JSONRPC: "2.0",
			ID:      rawID,
			Method:  "session/request_permission",
			Params: map[string]any{
				"sessionId": sid,
				"toolCall": map[string]any{
					"toolCallId": "call_runcmd_" + strID,
					"title":      "Run git status",
					"kind":       "execute",
					"rawInput":   rawIn,
				},
				"options": []map[string]any{
					{"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
					{"optionId": "allow_always", "name": "Allow always", "kind": "allow_always"},
					{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
				},
			},
		})

		select {
		case resRaw := <-waitCh:
			var res struct {
				Outcome struct {
					Outcome  string `json:"outcome"`
					OptionID string `json:"optionId"`
				} `json:"outcome"`
			}
			_ = json.Unmarshal(resRaw, &res)
			if res.Outcome.Outcome == "cancelled" {
				sendResult(id, map[string]any{"stopReason": "cancelled"})
				return
			}
			reply := "Denied (" + res.Outcome.OptionID + ")"
			if strings.HasPrefix(res.Outcome.OptionID, "allow") {
				sendSessionUpdate(sid, map[string]any{
					"sessionUpdate": "tool_call",
					"toolCallId":    "call_runcmd_" + strID,
					"title":         "Run git status",
					"kind":          "execute",
					"status":        "completed",
					"rawInput":      rawIn,
					"rawOutput":     "On branch main\n",
				})
				reply = "Allowed (" + res.Outcome.OptionID + ")"
			}
			sendSessionUpdate(sid, map[string]any{
				"sessionUpdate": "agent_message_chunk",
				"content":       map[string]any{"type": "text", "text": reply},
			})
			recordTurn(st, text, reply)
			sendResult(id, map[string]any{"stopReason": "end_turn"})
			return
		case <-cch:
			sendResult(id, map[string]any{"stopReason": "cancelled"})
			return
		}

	case strings.HasPrefix(text, "ASK_CMD "):
		cmdStr := strings.TrimSpace(strings.TrimPrefix(text, "ASK_CMD "))
		runFakeACPPermTurn(id, sid, st, text, map[string]any{
			"toolCallId": "call_cmd_" + nextReqNum(),
			"title":      "Run " + cmdStr,
			"kind":       "execute",
			"rawInput":   map[string]any{"command": cmdStr},
		}, []map[string]any{
			{"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
			{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
		}, "CMD_ALLOWED", "CMD_DENIED", cmdStr, cch)
		return

	case strings.HasPrefix(text, "ASK_REAL_RUNCMD "):
		cmdStr := strings.TrimSpace(strings.TrimPrefix(text, "ASK_REAL_RUNCMD "))
		rawIn := map[string]any{
			"CommandLine":       cmdStr,
			"WaitMsBeforeAsync": 5000,
			"toolSummary":       "Run shell command",
		}
		runFakeACPPermTurn(id, sid, st, text, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_real_cmd_" + nextReqNum(),
			"name":          "run_command",
			"args":          rawIn,
			"status":        "pending",
			"kind":          "execute",
			"title":         cmdStr,
			"rawInput":      rawIn,
		}, []map[string]any{
			{"optionId": "allow", "name": "Allow", "kind": "allow_once"},
			{"optionId": "deny", "name": "Deny", "kind": "reject_once"},
		}, "REAL_CMD_ALLOWED", "REAL_CMD_DENIED", cmdStr, cch)
		return

	case strings.HasPrefix(text, "ASK_MCP "):
		mcpName := strings.TrimSpace(strings.TrimPrefix(text, "ASK_MCP "))
		runFakeACPPermTurn(id, sid, st, text, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_mcp_" + nextReqNum(),
			"name":          mcpName,
			"args":          map[string]any{"repo": "wren"},
			"status":        "pending",
			"kind":          "other",
			"title":         "Call " + mcpName,
			"rawInput":      map[string]any{},
		}, []map[string]any{
			{"optionId": "allow", "name": "Allow", "kind": "allow_once"},
			{"optionId": "deny", "name": "Deny", "kind": "reject_once"},
		}, "MCP_ALLOWED", "MCP_DENIED", mcpName, cch)
		return

	case strings.HasPrefix(text, "ASK_EDIT_PATH "):
		filePath := strings.TrimSpace(strings.TrimPrefix(text, "ASK_EDIT_PATH "))
		rawIn := map[string]any{
			"Path":        filePath,
			"Target":      "old",
			"Replacement": "new",
		}
		runFakeACPPermTurn(id, sid, st, text, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_edit_" + nextReqNum(),
			"name":          "edit_file",
			"args":          rawIn,
			"status":        "pending",
			"kind":          "edit",
			"title":         "Edit " + filePath,
			"rawInput":      rawIn,
		}, []map[string]any{
			{"optionId": "allow", "name": "Allow", "kind": "allow_once"},
			{"optionId": "deny", "name": "Deny", "kind": "reject_once"},
		}, "EDIT_ALLOWED", "EDIT_DENIED", filePath, cch)
		return

	case strings.Contains(text, "RUN_SCHEDULE"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_sched_1",
			"title":         "Run schedule",
			"kind":          "other",
			"status":        "pending",
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_sched_1",
			"title":         "Run schedule",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"Prompt":          "Check build status",
				"DurationSeconds": 60,
				"TimerCondition":  "any",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_sched_1",
			"status":        "completed",
			"content": []map[string]any{
				{"type": "content", "content": map[string]any{"type": "text", "text": "Scheduled timer for 60s"}},
			},
		})
		recordTurn(st, text, "Timer scheduled.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "RUN_BG_SCHEDULE_FIRE"):
		// Mirrors empirical `agy acp` behavior: schedule tool_call stays in_progress
		// and session/prompt stays open while waiting for the timer to fire.
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_sched_bg_1",
			"name":          "schedule",
			"title":         "Run schedule",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"DurationSeconds": 180,
				"Prompt":          "check deploy",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Scheduled check deploy."},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "usage_update",
			"used":          1200,
			"size":          1048576,
		})
		select {
		case <-time.After(900 * time.Millisecond):
		case <-cch:
			sendResult(id, map[string]any{"stopReason": "cancelled"})
			return
		}
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_sched_bg_1",
			"name":          "schedule",
			"title":         "Run schedule",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"DurationSeconds": 180,
				"Prompt":          "check deploy",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Timer fired."},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "usage_update",
			"used":          1500,
			"size":          1048576,
		})
		recordTurn(st, text, "Scheduled check deploy. Timer fired.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "RUN_BG_SCHEDULE_CANCEL"):
		// Mirrors empirical `agy acp` behavior: cron schedule followed by manage_task kill.
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_sched_cron_1",
			"name":          "schedule",
			"title":         "Run schedule",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"CronExpression": "*/5 * * * *",
				"Prompt":         "poll build",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Scheduled poll build."},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "usage_update",
			"used":          1200,
			"size":          1048576,
		})
		time.Sleep(150 * time.Millisecond)
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_manage_kill_1",
			"name":          "manage_task",
			"title":         "Run manage_task",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"Action": "kill",
				"TaskId": sid + "/task-2",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_manage_kill_1",
			"name":          "manage_task",
			"title":         "Run manage_task",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"Action": "kill",
				"TaskId": sid + "/task-2",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_sched_cron_1",
			"name":          "schedule",
			"title":         "Run schedule",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"CronExpression": "*/5 * * * *",
				"Prompt":         "poll build",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": "Cancelled."},
		})
		recordTurn(st, text, "Cancelled.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "RUN_BG_DAEMON"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_bg_daemon_1",
			"name":          "run_command",
			"title":         "Start dev server",
			"kind":          "execute",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"CommandLine": "npm run dev",
				"IsDaemon":    true,
				"toolSummary": "Start dev server",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_bg_daemon_1",
			"status":        "completed",
			"rawOutput": map[string]any{
				"taskId": sid + "/task-1",
				"status": "running",
			},
			"content": []map[string]any{
				{"type": "content", "content": map[string]any{"type": "text", "text": "Started background task " + sid + "/task-1"}},
			},
		})
		recordTurn(st, text, "Dev server running in background.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "RUN_BG_ASYNC"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "call_bg_async_1",
			"name":          "run_command",
			"title":         "Build project",
			"kind":          "execute",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"CommandLine":       "make build",
				"WaitMsBeforeAsync": 500,
				"toolSummary":       "Build project",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "call_bg_async_1",
			"status":        "completed",
			"content": []map[string]any{
				{"type": "content", "content": map[string]any{"type": "text", "text": "Command running in background task bg-build-42"}},
			},
		})
		recordTurn(st, text, "Build moved to background.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.HasPrefix(text, "MANAGE_TASK_KILL "):
		tid := strings.TrimSpace(strings.TrimPrefix(text, "MANAGE_TASK_KILL "))
		if tid == "DAEMON" {
			tid = sid + "/task-1"
		}
		callID := "call_mt_kill_" + nextReqNum()
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    callID,
			"name":          "manage_task",
			"title":         "Run manage_task",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"Action": "kill",
				"TaskId": tid,
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    callID,
			"status":        "completed",
			"content": []map[string]any{
				{"type": "content", "content": map[string]any{"type": "text", "text": "Killed task " + tid}},
			},
		})
		recordTurn(st, text, "Killed "+tid)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.HasPrefix(text, "MANAGE_TASK_STATUS "):
		parts := strings.Fields(strings.TrimPrefix(text, "MANAGE_TASK_STATUS "))
		tid := parts[0]
		status := "completed"
		exitCode := 0
		if len(parts) > 1 {
			status = parts[1]
		}
		if len(parts) > 2 {
			fmt.Sscanf(parts[2], "%d", &exitCode)
		}
		callID := "call_mt_status_" + nextReqNum()
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    callID,
			"name":          "manage_task",
			"title":         "Run manage_task",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"Action": "status",
				"TaskId": tid,
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    callID,
			"status":        "completed",
			"rawOutput": map[string]any{
				"taskId":   tid,
				"status":   status,
				"exitCode": exitCode,
			},
		})
		recordTurn(st, text, "Status "+status)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "MANAGE_TASK_LIST_EMPTY"):
		callID := "call_mt_list_" + nextReqNum()
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    callID,
			"name":          "manage_task",
			"title":         "Run manage_task",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"Action": "list",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    callID,
			"status":        "completed",
			"rawOutput": map[string]any{
				"tasks": []any{},
			},
		})
		recordTurn(st, text, "No active tasks.")
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "CONFIG_CHECK"):
		sessMu.Lock()
		reply := fmt.Sprintf("config model=%s effort=%s mode=%s bypass=%v", st.Model, st.Effort, st.Mode, launchedBypass)
		sessMu.Unlock()
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		recordTurn(st, text, reply)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.HasPrefix(text, "MCP "):
		sessMu.Lock()
		servers := append([]mcpServerSpec(nil), st.MCPServers...)
		sessMu.Unlock()
		reply := callACPMCP(servers, strings.TrimSpace(strings.TrimPrefix(text, "MCP ")))
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		recordTurn(st, text, reply)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "INVOKE_SUBAGENT"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "sub-call-1",
			"name":          "invoke_subagent",
			"title":         "Invoke subagent",
			"kind":          "other",
			"status":        "in_progress",
			"rawInput": map[string]any{
				"TypeName":  "research",
				"Role":      "Codebase Researcher",
				"Prompt":    "Find all ACP handlers",
				"Model":     "flash",
				"Workspace": "inherit",
			},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    "sub-call-1",
			"status":        "completed",
			"rawOutput": map[string]any{
				"conversationId": "sub-conv-1",
			},
		})
		reply := "Launched sub-conv-1"
		recordTurn(st, text, reply)
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "SEND_SUBAGENT_MSG"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "send-call-1",
			"name":          "send_message",
			"title":         "Send message",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"Recipient": "sub-conv-1",
				"Message":   "Focus on acp_subagents.go",
			},
			"rawOutput": map[string]any{
				"success": true,
			},
		})
		reply := "Sent follow-up"
		recordTurn(st, text, reply)
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "LIST_SUBAGENTS_DONE"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "list-call-1",
			"name":          "manage_subagents",
			"title":         "Manage subagents",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"Action": "list",
			},
			"rawOutput": []map[string]any{
				{
					"conversationId": "sub-conv-1",
					"status":         "completed",
					"summary":        "Found 3 ACP files",
				},
			},
		})
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "manage_subagents") && strings.Contains(text, `"kill"`) && strings.Contains(text, "sub-conv-1"):
		appendLog("sub_kill.log", map[string]any{"prompt": text})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "kill-call-1",
			"name":          "manage_subagents",
			"title":         "Manage subagents",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"Action":          "kill",
				"ConversationIds": []string{"sub-conv-1"},
			},
			"rawOutput": map[string]any{"success": true},
		})
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "INVOKE_TWO_SUBAGENTS"):
		for _, cid := range []string{"sub-a", "sub-b"} {
			sendSessionUpdate(sid, map[string]any{
				"sessionUpdate": "tool_call",
				"toolCallId":    "call-" + cid,
				"name":          "invoke_subagent",
				"kind":          "other",
				"status":        "completed",
				"rawInput": map[string]any{
					"TypeName": "research",
					"Role":     "Worker " + cid,
					"Prompt":   "Work on " + cid,
				},
				"rawOutput": map[string]any{"conversationId": cid},
			})
		}
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "KILL_ALL_SUBAGENTS"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "kill-all-1",
			"name":          "manage_subagents",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"Action": "kill_all",
			},
			"rawOutput": map[string]any{"success": true},
		})
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "RUN_WORKFLOW_BG"):
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "tool_call",
			"toolCallId":    "wf-call-1",
			"name":          "run_workflow",
			"kind":          "other",
			"status":        "completed",
			"rawInput": map[string]any{
				"Description": "Parallel review",
			},
			"rawOutput": map[string]any{
				"workflow_id": "wf-1",
				"status":      "running",
			},
		})
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	case strings.Contains(text, "IMAGE_CHECK"):
		reply := fmt.Sprintf("saw image mime=%s len=%d", imgMime, imgLen)
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		recordTurn(st, text, reply)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return

	default:
		reply := "Hello from agy: " + text
		// Stream in two chunks to test coalescing.
		mid := len(reply) / 2
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply[:mid]},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply[mid:]},
		})
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "usage_update",
			"used":          512,
			"size":          1000000,
			"inputTokens":   50,
			"outputTokens":  12,
		})
		recordTurn(st, text, reply)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
		return
	}
}

func recordTurn(st *sessionState, userText, agentText string) {
	sessMu.Lock()
	st.History = append(st.History, savedTurn{UserText: userText, AgentText: agentText})
	saveSession(st)
	sessMu.Unlock()
}

func cancelAll() {
	cancelMu.Lock()
	if cancelCh != nil {
		select {
		case <-cancelCh:
		default:
			close(cancelCh)
		}
	}
	cancelMu.Unlock()
}

func nextReqNum() string {
	return strconv.FormatInt(serverReqN.Add(1), 10)
}

func runFakeACPPermTurn(
	id json.RawMessage,
	sid string,
	st *sessionState,
	text string,
	toolCall map[string]any,
	options []map[string]any,
	allowPrefix, denyPrefix, subject string,
	cch <-chan struct{},
) {
	strID := nextReqNum()
	rawID := json.RawMessage(`"` + strID + `"`)
	waitCh := make(chan json.RawMessage, 1)
	respMu.Lock()
	permWaiters[string(rawID)] = waitCh
	respMu.Unlock()

	writeJSON(struct {
		JSONRPC string          `json:"jsonrpc"`
		ID      json.RawMessage `json:"id"`
		Method  string          `json:"method"`
		Params  any             `json:"params"`
	}{
		JSONRPC: "2.0",
		ID:      rawID,
		Method:  "session/request_permission",
		Params: map[string]any{
			"sessionId": sid,
			"toolCall":  toolCall,
			"options":   options,
		},
	})

	select {
	case resRaw := <-waitCh:
		var res struct {
			Outcome struct {
				Outcome  string `json:"outcome"`
				OptionID string `json:"optionId"`
			} `json:"outcome"`
		}
		_ = json.Unmarshal(resRaw, &res)
		if res.Outcome.Outcome == "cancelled" {
			sendResult(id, map[string]any{"stopReason": "cancelled"})
			return
		}
		reply := denyPrefix + " (" + res.Outcome.OptionID + "): " + subject
		if strings.HasPrefix(res.Outcome.OptionID, "allow") {
			reply = allowPrefix + " (" + res.Outcome.OptionID + "): " + subject
		}
		sendSessionUpdate(sid, map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": reply},
		})
		recordTurn(st, text, reply)
		sendResult(id, map[string]any{"stopReason": "end_turn"})
	case <-cch:
		sendResult(id, map[string]any{"stopReason": "cancelled"})
	}
}

func nextSessionID() string {
	// Deterministic monotonic opaque non-UUID session ID (tests non-UUID handling too!).
	n := 1
	if stateDir != "" {
		seqPath := filepath.Join(stateDir, "session_seq")
		if b, err := os.ReadFile(seqPath); err == nil {
			if prev, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil && prev > 0 {
				n = prev + 1
			}
		}
		_ = os.WriteFile(seqPath, []byte(strconv.Itoa(n)), 0o600)
	}
	return fmt.Sprintf("agy_sess_%03d", n)
}

func shouldRefuseConfig(configID, value string) bool {
	raw := strings.TrimSpace(os.Getenv("FAKE_ACP_REFUSE_CONFIG"))
	if raw == "" {
		return false
	}
	for _, item := range strings.Split(raw, ",") {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		if item == configID || item == configID+"="+value {
			return true
		}
	}
	return false
}

func callACPMCP(servers []mcpServerSpec, rest string) string {
	fields := strings.SplitN(rest, " ", 3)
	if len(fields) < 3 {
		return "bad MCP syntax"
	}
	serverName, toolName, argsJSON := fields[0], fields[1], fields[2]
	var spec *mcpServerSpec
	for i := range servers {
		if servers[i].Name == serverName {
			spec = &servers[i]
			break
		}
	}
	if spec == nil || spec.Command == "" {
		return "no such MCP server: " + serverName
	}
	cmd := exec.Command(spec.Command, spec.Args...)
	cmd.Env = os.Environ()
	in, err := cmd.StdinPipe()
	if err != nil {
		return "mcp stdin: " + err.Error()
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return "mcp stdout: " + err.Error()
	}
	if err := cmd.Start(); err != nil {
		return "mcp start: " + err.Error()
	}
	defer func() {
		_ = in.Close()
		_ = cmd.Wait()
	}()

	br := bufio.NewReaderSize(out, 1<<20)
	sendRPC := func(v map[string]any) {
		b, _ := json.Marshal(v)
		_, _ = in.Write(append(b, '\n'))
	}
	readReply := func(wantID any) map[string]any {
		for {
			line, err := br.ReadBytes('\n')
			var m map[string]any
			if json.Unmarshal(line, &m) == nil && m["id"] == wantID {
				return m
			}
			if err != nil {
				return nil
			}
		}
	}

	// Simulate Antigravity (`agy acp`) Surprise B2: probe `server/discover`
	// with string ID before `initialize` and require a clean -32601 error.
	sendRPC(map[string]any{"jsonrpc": "2.0", "id": "disc-1", "method": "server/discover", "params": map[string]any{}})
	disc := readReply("disc-1")
	errObj, _ := disc["error"].(map[string]any)
	if errObj == nil || errObj["code"] != float64(-32601) {
		return fmt.Sprintf("server/discover did not return -32601: %#v", disc)
	}

	sendRPC(map[string]any{"jsonrpc": "2.0", "id": float64(1), "method": "initialize", "params": map[string]any{"protocolVersion": "2025-03-26"}})
	if initReply := readReply(float64(1)); initReply["result"] == nil {
		return fmt.Sprintf("initialize failed: %#v", initReply)
	}
	// Notifications without ID must be ignored without stray output.
	sendRPC(map[string]any{"jsonrpc": "2.0", "method": "notifications/initialized"})
	sendRPC(map[string]any{"jsonrpc": "2.0", "method": "notifications/roots/list_changed"})

	sendRPC(map[string]any{
		"jsonrpc": "2.0",
		"id":      float64(2),
		"method":  "tools/call",
		"params": map[string]any{
			"name":      toolName,
			"arguments": json.RawMessage(argsJSON),
		},
	})
	callReply := readReply(float64(2))
	res, _ := callReply["result"].(map[string]any)
	if res == nil {
		return fmt.Sprintf("tools/call failed: %#v", callReply)
	}
	content, _ := res["content"].([]any)
	if len(content) == 0 {
		return ""
	}
	first, _ := content[0].(map[string]any)
	txt, _ := first["text"].(string)
	return txt
}

func loadAllSavedSessions() []*sessionState {
	if stateDir == "" {
		return nil
	}
	entries, err := os.ReadDir(filepath.Join(stateDir, "sessions"))
	if err != nil {
		return nil
	}
	var out []*sessionState
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		b, err := os.ReadFile(filepath.Join(stateDir, "sessions", e.Name()))
		if err != nil {
			continue
		}
		var st sessionState
		if json.Unmarshal(b, &st) == nil && st.ID != "" {
			out = append(out, &st)
		}
	}
	return out
}

func listSavedSessions(cwdFilter string) []map[string]any {
	var out []map[string]any
	for _, st := range loadAllSavedSessions() {
		if st.Cwd == "" {
			continue
		}
		if cwdFilter != "" && st.Cwd != cwdFilter {
			continue
		}
		updatedAt := st.UpdatedAt
		if updatedAt == "" {
			updatedAt = time.Now().UTC().Format(time.RFC3339)
		}
		out = append(out, map[string]any{
			"sessionId": st.ID,
			"cwd":       st.Cwd,
			"title":     st.Title,
			"updatedAt": updatedAt,
		})
	}
	return out
}

func runConversationsList() {
	sessions := loadAllSavedSessions()
	fmt.Printf("Saved conversations: %d (total 1.0 MB)\n\n", len(sessions))
	fmt.Println("ID                                    SIZE      MODIFIED          STATUS  TITLE")
	for _, st := range sessions {
		status := st.Status
		if status == "" {
			status = "idle"
		}
		title := st.Title
		if title == "" {
			title = "(untitled)"
		}
		mod := time.Now().Format("2006-01-02 15:04")
		if st.UpdatedAt != "" {
			if t, err := time.Parse(time.RFC3339Nano, st.UpdatedAt); err == nil {
				mod = t.Local().Format("2006-01-02 15:04")
			}
		}
		fmt.Printf("%-36s  544.0 KB  %s  %-6s  %s\n", st.ID, mod, status, title)
	}
}

func runLogin() {
	if stateDir != "" {
		_ = os.MkdirAll(stateDir, 0o700)
	}
	signedInPath := filepath.Join(stateDir, "signed-in")
	for _, a := range os.Args[2:] {
		if a == "--status" {
			if stateDir != "" {
				if _, err := os.Stat(signedInPath); err == nil {
					os.Exit(0)
				}
			}
			os.Exit(1)
		}
	}
	if stateDir != "" {
		_ = os.WriteFile(filepath.Join(stateDir, "login.pid"), []byte(strconv.Itoa(os.Getpid())), 0o600)
	}
	fmt.Println("Open this URL in your browser to sign in:")
	fmt.Println("https://agy.example/oauth/login?mode=no-browser")
	fmt.Println("Paste authorization code here:")
	br := bufio.NewReader(os.Stdin)
	line, err := br.ReadString('\n')
	if err != nil {
		os.Exit(1)
	}
	code := strings.TrimSpace(line)
	switch code {
	case "good-code":
		if stateDir != "" {
			_ = os.WriteFile(signedInPath, nil, 0o600)
		}
		fmt.Println("Signed in.")
		os.Exit(0)
	case "no-status":
		os.Exit(0)
	default:
		fmt.Println("Login failed: invalid authorization code")
		os.Exit(1)
	}
}
