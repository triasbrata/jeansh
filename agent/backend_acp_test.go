package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func newAgyRig(t *testing.T, extra ...string) (*rig, string) {
	t.Helper()
	acpState := filepath.Join(t.TempDir(), "acpstate")
	if err := os.MkdirAll(acpState, 0o700); err != nil {
		t.Fatal(err)
	}
	base := []string{
		"JEANSH_AGY_BIN=" + filepath.Join(fakeDir, "fakeacp"+exeExt),
		"FAKE_ACP_STATE=" + acpState,
	}
	r := newRig(t, append(base, extra...)...)
	return r, acpState
}

func readJSONLines(t *testing.T, path string) []map[string]any {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	var out []map[string]any
	for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		if line == "" {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(line), &m); err != nil {
			t.Fatalf("unmarshal line in %s: %v (%s)", path, err, line)
		}
		out = append(out, m)
	}
	return out
}

func TestACPClientTransport(t *testing.T) {
	c2sR, c2sW := io.Pipe()
	s2cR, s2cW := io.Pipe()
	defer c2sW.Close()
	defer s2cW.Close()

	var (
		mu       sync.Mutex
		notified []string
		reqIDs   []string
	)

	var cli *acpClient
	cli = newACPClient(c2sW, s2cR,
		func(method string, params json.RawMessage) {
			mu.Lock()
			notified = append(notified, method+":"+string(params))
			mu.Unlock()
		},
		func(id json.RawMessage, method string, params json.RawMessage) {
			mu.Lock()
			reqIDs = append(reqIDs, string(id))
			mu.Unlock()
			switch method {
			case "session/request_permission":
				_ = cli.Respond(id, map[string]any{"ok": true})
			default:
				_ = cli.RespondError(id, -32601, "unsupported")
			}
		},
	)

	// Fake server goroutine speaking JSON-RPC 2.0 over the pipes.
	// Use a dedicated writer goroutine so unbuffered io.Pipe writes never
	// deadlock while the server reads responses from c2sR.
	serverSaw := make(chan map[string]any, 16)
	serverOut := make(chan []byte, 16)
	go func() {
		defer s2cW.Close()
		for b := range serverOut {
			if _, err := s2cW.Write(b); err != nil {
				return
			}
		}
	}()
	go func() {
		defer close(serverOut)
		br := bufio.NewReader(c2sR)
		var delayedID json.RawMessage
		for {
			line, err := br.ReadBytes('\n')
			if len(line) > 0 {
				var msg map[string]any
				if json.Unmarshal(line, &msg) == nil {
					serverSaw <- msg
					switch msg["method"] {
					case "slow":
						b, _ := json.Marshal(msg["id"])
						delayedID = b
					case "fast":
						// Answer fast BEFORE slow to test concurrent out-of-order responses.
						b, _ := json.Marshal(map[string]any{
							"jsonrpc": "2.0",
							"id":      msg["id"],
							"result":  map[string]any{"which": "fast"},
						})
						serverOut <- append(b, '\n')
						if len(delayedID) > 0 {
							b2, _ := json.Marshal(map[string]any{
								"jsonrpc": "2.0",
								"id":      json.RawMessage(delayedID),
								"result":  map[string]any{"which": "slow"},
							})
							serverOut <- append(b2, '\n')
						}
					case "trigger_server_events":
						// Notification (no id)
						serverOut <- []byte(`{"jsonrpc":"2.0","method":"session/update","params":{"n":1}}` + "\n")
						// Server -> Client request with STRING id "1"
						serverOut <- []byte(`{"jsonrpc":"2.0","id":"1","method":"session/request_permission","params":{}}` + "\n")
						// Server -> Client request with INTEGER id 42 for unknown method
						serverOut <- []byte(`{"jsonrpc":"2.0","id":42,"method":"unknown/op","params":{}}` + "\n")
						b, _ := json.Marshal(map[string]any{
							"jsonrpc": "2.0",
							"id":      msg["id"],
							"result":  map[string]any{"done": true},
						})
						serverOut <- append(b, '\n')
					case "hang":
						// Never replies: tests context cancellation.
					}
				}
			}
			if err != nil {
				return
			}
		}
	}()

	// 1. Concurrent out-of-order calls.
	var wg sync.WaitGroup
	var slowRes, fastRes struct{ Which string }
	var slowErr, fastErr error
	wg.Add(2)
	go func() {
		defer wg.Done()
		slowErr = cli.Call(context.Background(), "slow", map[string]any{"a": 1}, &slowRes)
	}()
	// Wait until server sees "slow" so ordering is deterministic.
	<-serverSaw
	go func() {
		defer wg.Done()
		fastErr = cli.Call(context.Background(), "fast", nil, &fastRes)
	}()
	<-serverSaw
	wg.Wait()
	if slowErr != nil || slowRes.Which != "slow" {
		t.Fatalf("slow call = %v, %+v; want slow", slowErr, slowRes)
	}
	if fastErr != nil || fastRes.Which != "fast" {
		t.Fatalf("fast call = %v, %+v; want fast", fastErr, fastRes)
	}

	// 2. Client -> Server notification has no id.
	if err := cli.Notify("session/cancel", map[string]any{"sessionId": "s1"}); err != nil {
		t.Fatalf("Notify: %v", err)
	}
	notifMsg := <-serverSaw
	if _, hasID := notifMsg["id"]; hasID {
		t.Errorf("Notify unexpectedly carried id: %#v", notifMsg)
	}

	// 3. Server notifications & requests (string id "1" and int id 42).
	if err := cli.Call(context.Background(), "trigger_server_events", nil, nil); err != nil {
		t.Fatalf("trigger_server_events: %v", err)
	}
	<-serverSaw // trigger_server_events request
	resp1 := <-serverSaw
	resp2 := <-serverSaw
	if resp1["id"] != "1" {
		t.Errorf("string request id not preserved as string: got %#v (%T)", resp1["id"], resp1["id"])
	}
	if resp2["id"] != float64(42) || resp2["error"] == nil {
		t.Errorf("expected error response for int id 42, got %#v", resp2)
	}

	mu.Lock()
	gotNotifs := append([]string(nil), notified...)
	gotReqIDs := append([]string(nil), reqIDs...)
	mu.Unlock()
	if len(gotNotifs) != 1 || !strings.HasPrefix(gotNotifs[0], "session/update:") {
		t.Errorf("notifications = %v; want session/update", gotNotifs)
	}
	if !slices.Equal(gotReqIDs, []string{`"1"`, `42`}) {
		t.Errorf("raw request ids = %v; want [\"1\" 42]", gotReqIDs)
	}

	// 4. Context cancellation.
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if err := cli.Call(ctx, "hang", nil, nil); err == nil {
		t.Fatal("expected context deadline error on hang")
	}

	// 5. Closing transport wakes pending Call with errACPClosed.
	_ = cli.Close()
	<-cli.Done()
	if err := cli.Call(context.Background(), "after_close", nil, nil); err == nil {
		t.Fatal("expected error calling after close")
	}
}

func TestAgyStartStreamToolDiffUsageAndCommands(t *testing.T) {
	r, _ := newAgyRig(t)
	sid := r.start("w", "t", "--backend", "agy")
	if sid != "agy_sess_001" {
		t.Fatalf("start session_id = %q; want agy_sess_001", sid)
	}

	// Verify meta.json persisted backend and backend_sessions.
	m, err := readMeta(r.agentDir("w", "t"))
	if err != nil {
		t.Fatalf("readMeta: %v", err)
	}
	if m.Backend != BackendAgy || m.SessionID != "agy_sess_001" || m.sessionForBackend(BackendAgy) != "agy_sess_001" {
		t.Fatalf("unexpected meta: %+v", m)
	}

	a := r.attach("dev1")

	// Verify seq-0 backend_info banner.
	bi := a.mustWait("backend_info", func(e env) bool {
		return e.Seq == 0 && e.Ev["relay"] == "backend_info"
	})
	if bi.Ev["backend"] != BackendAgy {
		t.Errorf("backend_info.backend = %v; want agy", bi.Ev["backend"])
	}
	if bi.Ev["supports_bypass"] != true || bi.Ev["supports_ultracode"] != false || bi.Ev["supports_effort"] != true {
		t.Errorf("backend_info flags = %#v", bi.Ev)
	}
	var modes []string
	for _, x := range bi.Ev["modes"].([]any) {
		modes = append(modes, x.(string))
	}
	if !slices.Equal(modes, []string{"default", "accept-edits", "auto", "plan", "bypassPermissions"}) {
		t.Errorf("backend_info.modes = %v", modes)
	}

	// Verify claude_models and claude_applied banners.
	cm := a.mustWait("claude_models", func(e env) bool {
		return e.Ev["relay"] == "claude_models"
	})
	rawModels, _ := cm.Ev["models"].([]any)
	if len(rawModels) != 3 {
		t.Fatalf("claude_models count = %d; want 3 (%#v)", len(rawModels), cm.Ev["models"])
	}
	firstModel := rawModels[0].(map[string]any)
	if firstModel["value"] != "gemini-4-neon" || firstModel["displayName"] != "Gemini 4 Neon" {
		t.Errorf("first model = %#v", firstModel)
	}
	var firstEfforts []string
	for _, x := range firstModel["effortLevels"].([]any) {
		firstEfforts = append(firstEfforts, x.(string))
	}
	if !slices.Equal(firstEfforts, []string{"low", "medium", "high", "xhigh"}) {
		t.Errorf("first model effortLevels = %v; want [low medium high xhigh]", firstEfforts)
	}

	ca := a.mustWait("claude_applied", func(e env) bool {
		return e.Ev["relay"] == "claude_applied"
	})
	if ca.Ev["model"] != "gemini-4-neon" || ca.Ev["effort"] != "high" {
		t.Errorf("claude_applied = %#v", ca.Ev)
	}

	// Verify available_commands relay event was emitted.
	a.mustWait("available_commands", func(e env) bool {
		return e.Ev["relay"] == "available_commands"
	})

	// Send TOOL_DIFF prompt and inspect translated assistant/tool_use/tool_result/result events.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "TOOL_DIFF"},
	})

	res := a.mustWait("turn result", func(e env) bool {
		return e.Ev["type"] == "result"
	})
	if res.Ev["subtype"] != "success" || res.Ev["is_error"] != false {
		t.Errorf("result = %#v", res.Ev)
	}
	usage, _ := res.Ev["usage"].(map[string]any)
	if usage["input_tokens"] != float64(120) || usage["output_tokens"] != float64(45) {
		t.Errorf("result usage = %#v", usage)
	}
	if res.Ev["total_cost_usd"] != float64(0.004) {
		t.Errorf("result cost = %v", res.Ev["total_cost_usd"])
	}

	// Verify streaming chunks were coalesced (1 assistant text before tool, 1 after)
	// and tool_use + diff tool_result appeared cleanly.
	a.mu.Lock()
	snapshot := append([]env(nil), a.seen...)
	a.mu.Unlock()

	var texts []string
	var sawToolUse, sawDiffResult, sawInitSlash bool
	for _, e := range snapshot {
		if e.Ev["type"] == "system" && e.Ev["subtype"] == "init" {
			if sc, ok := e.Ev["slash_commands"].([]any); ok && len(sc) >= 2 {
				sawInitSlash = true
			}
		}
		if e.Ev["type"] == "assistant" {
			msg, _ := e.Ev["message"].(map[string]any)
			content, _ := msg["content"].([]any)
			for _, raw := range content {
				blk, _ := raw.(map[string]any)
				if blk["type"] == "text" {
					texts = append(texts, blk["text"].(string))
				}
				if blk["type"] == "tool_use" && blk["id"] == "call_edit_1" && blk["name"] == "Edit" {
					sawToolUse = true
				}
			}
		}
		if e.Ev["type"] == "user" {
			msg, _ := e.Ev["message"].(map[string]any)
			content, _ := msg["content"].([]any)
			for _, raw := range content {
				blk, _ := raw.(map[string]any)
				if blk["type"] == "tool_result" && blk["tool_use_id"] == "call_edit_1" {
					s, _ := blk["content"].(string)
					if strings.Contains(s, "--- a/main.go") &&
						strings.Contains(s, "-func old() {}") &&
						strings.Contains(s, "+func updated() {}") {
						sawDiffResult = true
					}
				}
			}
		}
	}
	if !slices.Equal(texts, []string{"Applying the edit now.", "Edit complete."}) {
		t.Errorf("assistant texts = %#v; want coalesced [\"Applying the edit now.\" \"Edit complete.\"]", texts)
	}
	if !sawToolUse {
		t.Error("missing translated tool_use block for call_edit_1")
	}
	if !sawDiffResult {
		t.Error("missing translated diff tool_result for call_edit_1")
	}
	if !sawInitSlash {
		t.Error("expected system/init to include slash_commands")
	}

	// Verify session_info_update persisted the title in meta.json.
	a.mustWait("session_info", func(e env) bool {
		return e.Ev["relay"] == "session_info" && e.Ev["title"] == "Edit main.go"
	})
	if m2, err := readMeta(r.agentDir("w", "t")); err != nil || m2.Name != "Edit main.go" {
		t.Errorf("meta.Name = %q (err=%v); want \"Edit main.go\"", m2.Name, err)
	}

	// Verify image attachments in user prompt are forwarded as ACP image blocks.
	imgData := base64.StdEncoding.EncodeToString([]byte("fake-png-bytes"))
	afterSeq := res.Seq
	a.send(map[string]any{
		"type": "user",
		"message": map[string]any{
			"role": "user",
			"content": []map[string]any{
				{"type": "text", "text": "IMAGE_CHECK"},
				{"type": "image", "source": map[string]any{
					"type":       "base64",
					"media_type": "image/png",
					"data":       imgData,
				}},
			},
		},
	})
	a.mustWait("image reply", func(e env) bool {
		if e.Seq <= afterSeq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "saw image mime=image/png")
	})
	a.mustWait("image result", func(e env) bool {
		return e.Seq > afterSeq && e.Ev["type"] == "result"
	})
}

func TestAgyPermissionsAllowAndDeny(t *testing.T) {
	r, acpState := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. Allow flow (server request has string id "1").
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_PERM allow"},
	})
	req1 := a.mustWait("first permission request", func(e env) bool {
		if e.Ev["type"] != "control_request" {
			return false
		}
		inner, _ := e.Ev["request"].(map[string]any)
		return inner["subtype"] == "can_use_tool"
	})
	rid1, _ := req1.Ev["request_id"].(string)
	if rid1 == "" {
		t.Fatalf("empty request_id in %#v", req1.Ev)
	}
	a.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": rid1,
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": map[string]any{"command": "echo hi"},
			},
		},
	})
	a.mustWait("allow reply", func(e env) bool {
		if e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "Permission granted (allow_once)")
	})
	res1 := a.mustWait("allow turn result", func(e env) bool {
		return e.Seq > req1.Seq && e.Ev["type"] == "result"
	})

	// 2. Deny flow (server request has string id "2").
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_PERM deny"},
	})
	req2 := a.mustWait("second permission request", func(e env) bool {
		if e.Seq <= res1.Seq || e.Ev["type"] != "control_request" {
			return false
		}
		inner, _ := e.Ev["request"].(map[string]any)
		return inner["subtype"] == "can_use_tool"
	})
	rid2, _ := req2.Ev["request_id"].(string)
	a.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": rid2,
			"response": map[string]any{
				"behavior": "deny",
				"message":  "nope",
			},
		},
	})
	a.mustWait("deny reply", func(e env) bool {
		if e.Seq <= req2.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "Permission denied (reject_once)")
	})
	a.mustWait("deny turn result", func(e env) bool {
		return e.Seq > req2.Seq && e.Ev["type"] == "result"
	})

	// Verify exact JSON-RPC string IDs ("1", "2") and optionIds on wire.
	resps := readJSONLines(t, filepath.Join(acpState, "responses.log"))
	if len(resps) != 2 {
		t.Fatalf("responses.log len = %d; want 2 (%#v)", len(resps), resps)
	}
	if resps[0]["raw_id"] != `"1"` || resps[1]["raw_id"] != `"2"` {
		t.Errorf("raw_ids = [%v, %v]; want [\"1\", \"2\"]", resps[0]["raw_id"], resps[1]["raw_id"])
	}
}

func TestACPBackendToolResultMeta(t *testing.T) {
	var emitted []map[string]any
	b := &ACPBackend{
		tools: make(map[string]*acpToolState),
		onEvent: func(ev BackendEvent) {
			if ev.Kind == BackendEventLine {
				var m map[string]any
				if json.Unmarshal(ev.Line, &m) == nil {
					emitted = append(emitted, m)
				}
			}
		},
	}
	b.recordPermMeta("call_allow", true, "user_temporary")
	b.recordPermMeta("call_deny", false, "user_reject")

	b.handleToolCall(json.RawMessage(`{"toolCallId":"call_allow","name":"run_command","status":"failed","content":[{"type":"content","content":{"type":"text","text":"The user doesn't want to proceed."}}]}`))
	b.handleToolCall(json.RawMessage(`{"toolCallId":"call_deny","name":"run_command","status":"failed","content":[{"type":"content","content":{"type":"text","text":"Permission denied."}}]}`))

	metaByID := map[string]map[string]any{}
	for _, ev := range emitted {
		if raw, ok := ev["tool_result_meta"].([]any); ok {
			for _, item := range raw {
				if entry, ok := item.(map[string]any); ok {
					if id, _ := entry["id"].(string); id != "" {
						metaByID[id] = entry
					}
				}
			}
		}
	}
	allowPD, _ := metaByID["call_allow"]["permission_decision"].(map[string]any)
	if allowPD["decision"] != "accept" || allowPD["source"] != "user_temporary" {
		t.Fatalf("call_allow permission_decision = %#v, want accept/user_temporary", allowPD)
	}
	if _, has := metaByID["call_allow"]["non_execution_kind"]; has {
		t.Fatalf("call_allow unexpectedly set non_execution_kind: %#v", metaByID["call_allow"])
	}
	denyPD, _ := metaByID["call_deny"]["permission_decision"].(map[string]any)
	if denyPD["decision"] != "reject" || denyPD["source"] != "user_reject" {
		t.Fatalf("call_deny permission_decision = %#v, want reject/user_reject", denyPD)
	}
	if metaByID["call_deny"]["non_execution_kind"] != "permission-rule" {
		t.Fatalf("call_deny non_execution_kind = %#v, want permission-rule", metaByID["call_deny"]["non_execution_kind"])
	}
}

func TestAgyControlsModelEffortAndMode(t *testing.T) {
	r, acpState := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	live := a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
	_ = live

	// 1. SetModel to a model ID containing spaces/parens and different thought_level options.
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-model-1",
		"request":    map[string]any{"subtype": "set_model", "model": "Gemini Neon (High)"},
	})
	a.mustWait("settings_changed model", func(e env) bool {
		return e.Ev["relay"] == "settings_changed" && e.Ev["model"] == "Gemini Neon (High)"
	})
	a.mustWait("claude_applied model", func(e env) bool {
		return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "req-model-1" && e.Ev["model"] == "Gemini Neon (High)"
	})
	// Updated claude_models should reflect Gemini Neon (High)'s [low, high] effortLevels.
	cm := a.mustWait("updated claude_models", func(e env) bool {
		if e.Ev["relay"] != "claude_models" {
			return false
		}
		models, _ := e.Ev["models"].([]any)
		for _, raw := range models {
			m, _ := raw.(map[string]any)
			if m["value"] == "Gemini Neon (High)" {
				lvls, _ := m["effortLevels"].([]any)
				return len(lvls) == 2 && lvls[0] == "low" && lvls[1] == "high"
			}
		}
		return false
	})
	_ = cm

	// 2. Switch back to gemini-4-neon and set effort to xhigh, then low.
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-model-2",
		"request":    map[string]any{"subtype": "set_model", "model": "gemini-4-neon"},
	})
	a.mustWait("claude_applied gemini-4-neon", func(e env) bool {
		return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "req-model-2"
	})

	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-eff-1",
		"request": map[string]any{
			"subtype":  "apply_flag_settings",
			"settings": map[string]any{"effortLevel": "xhigh"},
		},
	})
	a.mustWait("claude_applied xhigh", func(e env) bool {
		return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "req-eff-1" && e.Ev["effort"] == "xhigh"
	})

	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-eff-2",
		"request": map[string]any{
			"subtype":  "apply_flag_settings",
			"settings": map[string]any{"effortLevel": "low"},
		},
	})
	a.mustWait("claude_applied low", func(e env) bool {
		return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "req-eff-2" && e.Ev["effort"] == "low"
	})

	// 3. SetPermissionMode with BOTH "accept-edits" and "acceptEdits" mapping cleanly.
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-mode-1",
		"request":    map[string]any{"subtype": "set_permission_mode", "mode": "accept-edits"},
	})
	a.mustWait("settings_changed accept-edits", func(e env) bool {
		return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "accept-edits"
	})

	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-mode-2",
		"request":    map[string]any{"subtype": "set_permission_mode", "mode": "plan"},
	})
	a.mustWait("settings_changed plan", func(e env) bool {
		return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "plan"
	})

	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-mode-3",
		"request":    map[string]any{"subtype": "set_permission_mode", "mode": "acceptEdits"},
	})
	a.mustWait("settings_changed acceptEdits", func(e env) bool {
		return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "acceptEdits"
	})

	// 4. bypassPermissions can now be enabled live via set_permission_mode
	//    without sending session/set_config_option(mode, "bypassPermissions").
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-mode-bypass",
		"request":    map[string]any{"subtype": "set_permission_mode", "mode": "bypassPermissions"},
	})
	a.mustWait("bypass success via live set_permission_mode", func(e env) bool {
		if e.Ev["type"] != "control_response" {
			return false
		}
		resp, _ := e.Ev["response"].(map[string]any)
		return resp["request_id"] == "req-mode-bypass" && resp["subtype"] == "success"
	})
	a.mustWait("settings_changed bypassPermissions", func(e env) bool {
		return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "bypassPermissions"
	})

	// Verify wire RPC log shows "accept-edits" sent for both accept-edits and acceptEdits.
	rpcs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))
	var modeValues []string
	for _, entry := range rpcs {
		if entry["method"] != "session/set_config_option" {
			continue
		}
		p, _ := entry["params"].(map[string]any)
		if p["configId"] == "mode" {
			modeValues = append(modeValues, p["value"].(string))
		}
	}
	if !slices.Equal(modeValues, []string{"accept-edits", "plan", "accept-edits"}) {
		t.Errorf("wire mode values = %v; want [accept-edits plan accept-edits]", modeValues)
	}
}

func TestAgyInterruptCancelsTurn(t *testing.T) {
	r, acpState := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "HANG"},
	})
	// Wait until system/init indicates the prompt is in flight.
	initEv := a.mustWait("turn init", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "init"
	})

	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-stop-1",
		"request":    map[string]any{"subtype": "interrupt"},
	})
	resEv := a.mustWait("cancelled result", func(e env) bool {
		return e.Seq > initEv.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "cancelled"
	})
	a.mustWait("interrupted relay event", func(e env) bool {
		return e.Seq > initEv.Seq && e.Ev["relay"] == "interrupted"
	})

	// Verify session/cancel was sent as a notification (no id).
	rpcs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))
	sawCancelNotif := false
	for _, entry := range rpcs {
		if entry["method"] == "session/cancel" && entry["has_id"] == false {
			sawCancelNotif = true
		}
	}
	if !sawCancelNotif {
		t.Fatalf("expected session/cancel JSON-RPC notification in rpc.log, got %#v", rpcs)
	}

	// Verify the agent is idle again and handles a follow-up turn cleanly.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "after cancel"},
	})
	a.mustWait("follow-up reply", func(e env) bool {
		if e.Seq <= resEv.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "Hello from agy: after cancel")
	})
	a.mustWait("follow-up result", func(e env) bool {
		return e.Seq > resEv.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
}

func TestAgySleepWakeResumeSuppressesReplayAndFallback(t *testing.T) {
	r, acpState := newAgyRig(t)
	sid1 := r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// Turn 1.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "first turn"},
	})
	r1 := a.mustWait("turn 1 result", func(e env) bool {
		return e.Ev["type"] == "result"
	})

	// Sleep agent.
	out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
	if code != 0 {
		t.Fatalf("sleep failed (%d): %s", code, out)
	}
	slp := a.mustWait("sleeping", func(e env) bool {
		return e.Seq > r1.Seq && e.Ev["relay"] == "sleeping"
	})

	// Wake agent with Turn 2 -> triggers session/load which replays Turn 1 BEFORE returning!
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "second turn"},
	})
	a.mustWait("started resumed", func(e env) bool {
		return e.Seq > slp.Seq && e.Ev["relay"] == "started" && e.Ev["resumed"] == true
	})
	r2 := a.mustWait("turn 2 result", func(e env) bool {
		return e.Seq > slp.Seq && e.Ev["type"] == "result"
	})

	// Check the raw relay log: "Hello from agy: first turn" must appear ONCE
	// (NOT duplicated by session/load replay), and replayed tool calls must NOT appear at all!
	logBytes, err := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "log"))
	if err != nil {
		t.Fatalf("read log: %v", err)
	}
	logStr := string(logBytes)
	if got := strings.Count(logStr, "Hello from agy: first turn"); got != 1 {
		t.Errorf("log count of turn 1 reply = %d; want 1 (replay was not suppressed!)", got)
	}
	if strings.Contains(logStr, "Replayed Read") || strings.Contains(logStr, "replayed output") {
		t.Errorf("replayed tool_call / tool_call_update leaked into relay log")
	}
	if got := strings.Count(logStr, "Hello from agy: second turn"); got != 1 {
		t.Errorf("log count of turn 2 reply = %d; want 1", got)
	}

	// Verify session/close was sent on sleep and session/load was sent on wake.
	rpcs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))
	var sawClose, sawLoad bool
	for _, entry := range rpcs {
		if entry["method"] == "session/close" {
			sawClose = true
		}
		if entry["method"] == "session/load" {
			sawLoad = true
		}
	}
	if !sawClose {
		t.Error("expected session/close RPC during sleep")
	}
	if !sawLoad {
		t.Error("expected session/load RPC during wake")
	}

	// Fallback test: sleep again, delete session file from fakeacp state so
	// session/load returns -32002 session not found -> must cleanly fall back to session/new!
	out, code = r.run(nil, "sleep", "--ws", "w", "--tab", "t")
	if code != 0 {
		t.Fatalf("second sleep failed (%d): %s", code, out)
	}
	slp2 := a.mustWait("second sleeping", func(e env) bool {
		return e.Seq > r2.Seq && e.Ev["relay"] == "sleeping"
	})
	if err := os.Remove(filepath.Join(acpState, "sessions", sid1+".json")); err != nil {
		t.Fatalf("remove fake session file: %v", err)
	}

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "third turn"},
	})
	sc := a.mustWait("session_changed fallback", func(e env) bool {
		return e.Seq > slp2.Seq && e.Ev["relay"] == "session_changed"
	})
	if sc.Ev["expected"] != sid1 || sc.Ev["actual"] == "" || sc.Ev["actual"] == sid1 {
		t.Errorf("unexpected session_changed payload: %#v", sc.Ev)
	}
	a.mustWait("turn 3 reply", func(e env) bool {
		if e.Seq <= slp2.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "Hello from agy: third turn")
	})
	a.mustWait("turn 3 result", func(e env) bool {
		return e.Seq > slp2.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// meta.json must have been updated to the new fallback session ID.
	m, err := readMeta(r.agentDir("w", "t"))
	if err != nil {
		t.Fatalf("readMeta after fallback: %v", err)
	}
	if m.SessionID != sc.Ev["actual"] || m.sessionForBackend(BackendAgy) != sc.Ev["actual"] {
		t.Errorf("meta after fallback = %+v; want session %v", m, sc.Ev["actual"])
	}
}

// Regression test for Empirical Surprise A1 & Review Finding 7: `agy acp` resets
// model, thought_level, and mode back to defaults on `session/load`. ACPBackend
// must immediately re-apply persisted model -> thought_level (if valid for that
// model) -> mode (mapping acceptEdits -> accept-edits) via session/set_config_option
// BEFORE any session/prompt runs, and when `agy` refuses an option or it is no
// longer present in configOptions, emit a visible relay refusal notice and
// revert active/persisted config so it never silently pretends the refused
// option is active.
func TestAgySessionLoadRestoresConfig(t *testing.T) {
	t.Run("restores_model_effort_and_mode_after_sleep_wake", func(t *testing.T) {
		r, acpState := newAgyRig(t)
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// 1. Choose non-default model, effort, and mode (acceptEdits -> accept-edits).
		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "set-m",
			"request":    map[string]any{"subtype": "set_model", "model": "Gemini Neon (High)"},
		})
		a.mustWait("model applied", func(e env) bool {
			return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "set-m" && e.Ev["model"] == "Gemini Neon (High)"
		})

		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "set-e",
			"request": map[string]any{
				"subtype":  "apply_flag_settings",
				"settings": map[string]any{"effortLevel": "low"},
			},
		})
		a.mustWait("effort applied", func(e env) bool {
			return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "set-e" && e.Ev["effort"] == "low"
		})

		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "set-mode",
			"request":    map[string]any{"subtype": "set_permission_mode", "mode": "acceptEdits"},
		})
		modeSet := a.mustWait("mode changed", func(e env) bool {
			return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "acceptEdits"
		})

		// 2. Sleep the agent.
		if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("sleep failed (%d): %s", code, out)
		}
		slp := a.mustWait("sleeping", func(e env) bool {
			return e.Seq > modeSet.Seq && e.Ev["relay"] == "sleeping"
		})

		// Record RPC log length before wake so we inspect ONLY post-session/load RPCs.
		beforeRPCs := len(readJSONLines(t, filepath.Join(acpState, "rpc.log")))

		// 3. Wake with CONFIG_CHECK -> fakeacp resets configOptions on session/load!
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "CONFIG_CHECK"},
		})
		a.mustWait("started resumed", func(e env) bool {
			return e.Seq > slp.Seq && e.Ev["relay"] == "started" && e.Ev["resumed"] == true
		})

		// Verify claude_applied and claude_models published after wake reflect restored config.
		a.mustWait("restored claude_applied", func(e env) bool {
			return e.Seq > slp.Seq && e.Ev["relay"] == "claude_applied" &&
				e.Ev["model"] == "Gemini Neon (High)" && e.Ev["effort"] == "low"
		})
		a.mustWait("restored claude_models", func(e env) bool {
			if e.Seq <= slp.Seq || e.Ev["relay"] != "claude_models" {
				return false
			}
			models, _ := e.Ev["models"].([]any)
			for _, raw := range models {
				m, _ := raw.(map[string]any)
				if m["value"] == "Gemini Neon (High)" {
					lvls, _ := m["effortLevels"].([]any)
					return len(lvls) == 2 && lvls[0] == "low" && lvls[1] == "high"
				}
			}
			return false
		})

		// Verify fakeacp actually ran CONFIG_CHECK under the restored model/effort/mode!
		a.mustWait("CONFIG_CHECK reply", func(e env) bool {
			if e.Seq <= slp.Seq || e.Ev["type"] != "assistant" {
				return false
			}
			b, _ := json.Marshal(e.Ev)
			return strings.Contains(string(b), "config model=Gemini Neon (High) effort=low mode=accept-edits")
		})
		a.mustWait("CONFIG_CHECK result", func(e env) bool {
			return e.Seq > slp.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})

		// Verify exact wire RPC sequence after wake: session/load -> set model -> set thought_level -> set mode -> session/prompt.
		afterRPCs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))[beforeRPCs:]
		var seq []string
		for _, entry := range afterRPCs {
			method, _ := entry["method"].(string)
			switch method {
			case "session/load", "session/prompt":
				seq = append(seq, method)
			case "session/set_config_option":
				p, _ := entry["params"].(map[string]any)
				seq = append(seq, fmt.Sprintf("set:%v=%v", p["configId"], p["value"]))
			}
		}
		want := []string{
			"session/load",
			"set:model=Gemini Neon (High)",
			"set:thought_level=low",
			"set:mode=accept-edits",
			"session/prompt",
		}
		if !slices.Equal(seq, want) {
			t.Fatalf("post-wake RPC sequence = %v; want %v", seq, want)
		}
	})

	t.Run("skips_invalid_effort_for_model_and_unsupported_bypass_mode", func(t *testing.T) {
		r, acpState := newAgyRig(t)
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// Sleep first, then write persisted meta with gemini-flash-lite (no thought_level)
		// + effort="xhigh" + permission_mode="unsupported-mode" (unsupported on agy).
		if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("sleep failed (%d): %s", code, out)
		}
		slp := a.mustWait("sleeping", func(e env) bool { return e.Ev["relay"] == "sleeping" })
		a.close()

		// Stop relay, mutate meta.json, and resume via start --resume.
		if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("stop failed (%d): %s", code, out)
		}
		dir := r.agentDir("w", "t")
		m, err := readMeta(dir)
		if err != nil {
			t.Fatalf("readMeta: %v", err)
		}
		m.Model = "gemini-flash-lite"
		m.Effort = "xhigh"
		m.PermMode = "unsupported-mode"
		if err := writeMeta(dir, m); err != nil {
			t.Fatalf("writeMeta: %v", err)
		}

		beforeRPCs := len(readJSONLines(t, filepath.Join(acpState, "rpc.log")))
		r.start("w", "t", "--backend", "agy", "--resume", m.SessionID)
		a2 := r.attach("dev2")
		a2.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
		a2.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "CONFIG_CHECK"},
		})
		a2.mustWait("CONFIG_CHECK reply", func(e env) bool {
			if e.Seq <= slp.Seq || e.Ev["type"] != "assistant" {
				return false
			}
			b, _ := json.Marshal(e.Ev)
			return strings.Contains(string(b), "config model=gemini-flash-lite") && strings.Contains(string(b), "mode=default")
		})
		a2.mustWait("CONFIG_CHECK result", func(e env) bool {
			return e.Seq > slp.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})

		afterRPCs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))[beforeRPCs:]
		var setCalls []string
		for _, entry := range afterRPCs {
			if entry["method"] == "session/set_config_option" {
				p, _ := entry["params"].(map[string]any)
				setCalls = append(setCalls, fmt.Sprintf("%v=%v", p["configId"], p["value"]))
			}
		}
		if !slices.Equal(setCalls, []string{"model=gemini-flash-lite"}) {
			t.Fatalf("set_config_option calls = %v; want ONLY [model=gemini-flash-lite] (invalid effort & bypassPermissions must be skipped)", setCalls)
		}

		// Verify visible refusal notices and reverted meta.json / settings_changed
		// were emitted for the unavailable effort ("xhigh") and mode ("bypassPermissions").
		snap := a2.snapshot()
		var refusedConfigs []string
		for _, e := range snap {
			if e.Ev["relay"] == "rejected" && e.Ev["kind"] == "config_restore" {
				cid, _ := e.Ev["config_id"].(string)
				refusedConfigs = append(refusedConfigs, cid)
			}
		}
		if !slices.Contains(refusedConfigs, "thought_level") || !slices.Contains(refusedConfigs, "mode") {
			t.Fatalf("expected config_restore refusal notices for thought_level and mode, got %v", refusedConfigs)
		}
		mAfter, err := readMeta(dir)
		if err != nil {
			t.Fatalf("readMeta after resume: %v", err)
		}
		if mAfter.Model != "gemini-flash-lite" || mAfter.Effort != "" || mAfter.PermMode != "default" {
			t.Fatalf("meta after unavailable options = {model:%q effort:%q perm:%q}; want {gemini-flash-lite \"\" default}",
				mAfter.Model, mAfter.Effort, mAfter.PermMode)
		}
	})

	t.Run("rpc_refusal_on_set_config_option_emits_notice_and_reverts_active_config", func(t *testing.T) {
		r, acpState := newAgyRig(t)
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// 1. Set non-default model ("Gemini Neon (High)"), effort ("low"), and mode ("plan").
		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "set-m",
			"request":    map[string]any{"subtype": "set_model", "model": "Gemini Neon (High)"},
		})
		a.mustWait("model applied", func(e env) bool {
			return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "set-m" && e.Ev["model"] == "Gemini Neon (High)"
		})
		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "set-e",
			"request": map[string]any{
				"subtype":  "apply_flag_settings",
				"settings": map[string]any{"effortLevel": "low"},
			},
		})
		a.mustWait("effort applied", func(e env) bool {
			return e.Ev["relay"] == "claude_applied" && e.Ev["request_id"] == "set-e" && e.Ev["effort"] == "low"
		})
		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "set-mode",
			"request":    map[string]any{"subtype": "set_permission_mode", "mode": "plan"},
		})
		a.mustWait("mode changed", func(e env) bool {
			return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "plan"
		})

		// 2. Stop relay and restart it with FAKE_ACP_REFUSE_CONFIG refusing BOTH
		//    model="Gemini Neon (High)" and mode="plan" on session/set_config_option
		//    (while allowing thought_level="low" on the fallback gemini-4-neon model!).
		a.close()
		if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("stop failed (%d): %s", code, out)
		}
		dir := r.agentDir("w", "t")
		mBefore, err := readMeta(dir)
		if err != nil {
			t.Fatalf("readMeta before restart: %v", err)
		}

		r.env = append(r.env, "FAKE_ACP_REFUSE_CONFIG=model=Gemini Neon (High),mode=plan")
		beforeRPCs := len(readJSONLines(t, filepath.Join(acpState, "rpc.log")))
		r.start("w", "t", "--backend", "agy", "--resume", mBefore.SessionID)

		a2 := r.attach("dev2")
		a2.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// Verify visible relay refusal notices were logged for BOTH refused model and refused mode!
		modelNotice := a2.mustWait("model refusal notice", func(e env) bool {
			return e.Ev["relay"] == "rejected" && e.Ev["kind"] == "config_restore" && e.Ev["config_id"] == "model"
		})
		if modelNotice.Ev["requested"] != "Gemini Neon (High)" || modelNotice.Ev["applied"] != "gemini-4-neon" {
			t.Errorf("unexpected model refusal notice: %#v", modelNotice.Ev)
		}
		if reason, _ := modelNotice.Ev["reason"].(string); !strings.Contains(reason, "Gemini Neon (High)") || !strings.Contains(reason, "config option refused") {
			t.Errorf("model refusal reason missing details: %q", reason)
		}

		modeNotice := a2.mustWait("mode refusal notice", func(e env) bool {
			return e.Ev["relay"] == "rejected" && e.Ev["kind"] == "config_restore" && e.Ev["config_id"] == "mode"
		})
		if modeNotice.Ev["requested"] != "plan" || modeNotice.Ev["applied"] != "default" {
			t.Errorf("unexpected mode refusal notice: %#v", modeNotice.Ev)
		}

		// Verify claude_applied and meta.json truthfully report fallback model="gemini-4-neon",
		// restored allowed effort="low", and fallback permission_mode="default" (never pretending
		// refused options are active!).
		a2.mustWait("truthful claude_applied", func(e env) bool {
			return e.Ev["relay"] == "claude_applied" &&
				e.Ev["model"] == "gemini-4-neon" && e.Ev["effort"] == "low"
		})
		mAfter, err := readMeta(dir)
		if err != nil {
			t.Fatalf("readMeta after refusal: %v", err)
		}
		if mAfter.Model != "gemini-4-neon" || mAfter.Effort != "low" || mAfter.PermMode != "default" {
			t.Fatalf("meta after RPC refusal = {model:%q effort:%q perm:%q}; want {gemini-4-neon low default}",
				mAfter.Model, mAfter.Effort, mAfter.PermMode)
		}

		// Send CONFIG_CHECK to verify prompt runs cleanly under the truthful fallback config
		// and all set_config_option attempts happened BEFORE session/prompt.
		a2.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "CONFIG_CHECK"},
		})
		a2.mustWait("CONFIG_CHECK reply", func(e env) bool {
			if e.Ev["type"] != "assistant" {
				return false
			}
			b, _ := json.Marshal(e.Ev)
			return strings.Contains(string(b), "config model=gemini-4-neon effort=low mode=default")
		})
		a2.mustWait("CONFIG_CHECK result", func(e env) bool {
			return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})

		afterRPCs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))[beforeRPCs:]
		var rpcSeq []string
		for _, entry := range afterRPCs {
			method, _ := entry["method"].(string)
			switch method {
			case "session/load", "session/prompt":
				rpcSeq = append(rpcSeq, method)
			case "session/set_config_option":
				p, _ := entry["params"].(map[string]any)
				rpcSeq = append(rpcSeq, fmt.Sprintf("set:%v=%v", p["configId"], p["value"]))
			}
		}
		wantSeq := []string{
			"session/load",
			"set:model=Gemini Neon (High)",
			"set:thought_level=low",
			"set:mode=plan",
			"session/prompt",
		}
		if !slices.Equal(rpcSeq, wantSeq) {
			t.Fatalf("refusal RPC sequence = %v; want %v", rpcSeq, wantSeq)
		}
	})
}

func TestAgyAuthErrorsMentionAgyLogin(t *testing.T) {
	t.Run("initialize", func(t *testing.T) {
		r, _ := newAgyRig(t, "FAKE_ACP_UNAUTH=initialize")
		cwd := filepath.Join(r.home, "proj")
		_ = os.MkdirAll(cwd, 0o700)
		out, code := r.run(nil, "start", "--ws", "w", "--tab", "t", "--cwd", cwd, "--backend", "agy")
		if code == 0 {
			t.Fatalf("expected start to fail on unauth initialize, got: %s", out)
		}
		if !strings.Contains(out, "agy login") {
			t.Errorf("start error = %s; want clear 'agy login' hint", out)
		}
	})

	t.Run("session_new", func(t *testing.T) {
		r, _ := newAgyRig(t, "FAKE_ACP_UNAUTH=session/new")
		cwd := filepath.Join(r.home, "proj")
		_ = os.MkdirAll(cwd, 0o700)
		out, code := r.run(nil, "start", "--ws", "w", "--tab", "t", "--cwd", cwd, "--backend", "agy")
		if code == 0 {
			t.Fatalf("expected start to fail on unauth session/new, got: %s", out)
		}
		if !strings.Contains(out, "agy login") {
			t.Errorf("start error = %s; want clear 'agy login' hint", out)
		}
	})

	t.Run("session_prompt", func(t *testing.T) {
		r, _ := newAgyRig(t)
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "AUTH_ERR"},
		})
		res := a.mustWait("auth error result", func(e env) bool {
			return e.Ev["type"] == "result" && e.Ev["is_error"] == true
		})
		if res.Ev["api_error_status"] != float64(401) {
			t.Errorf("api_error_status = %v; want 401", res.Ev["api_error_status"])
		}
		msg, _ := res.Ev["result"].(string)
		if !strings.Contains(msg, "agy login") || !strings.Contains(msg, "Not logged in") {
			t.Errorf("auth error result = %q; want 'Not logged in' and 'agy login'", msg)
		}
	})
}

func TestAgyAuditRegressions(t *testing.T) {
	t.Run("signin_stamp_no_restart_loop", func(t *testing.T) {
		r, _ := newAgyRig(t)
		// Write a Claude sign-in stamp BEFORE starting agy, and update it AFTER starting.
		stateDir := filepath.Join(r.home, ".local", "state", "jeansh")
		if err := os.MkdirAll(stateDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(stateDir, "signin"), []byte("1000"), 0o600); err != nil {
			t.Fatal(err)
		}
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// Mutate signin stamp while agy is running (simulating `claude auth login` on the same host).
		if err := os.WriteFile(filepath.Join(stateDir, "signin"), []byte("2000"), 0o600); err != nil {
			t.Fatal(err)
		}
		time.Sleep(400 * time.Millisecond)

		// Send a turn to verify agy is still alive on its original process and never restarted.
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "still here"},
		})
		a.mustWait("reply", func(e env) bool {
			return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})
		a.mu.Lock()
		starts := 0
		for _, e := range a.seen {
			if e.Ev["relay"] == "started" {
				starts++
			}
		}
		a.mu.Unlock()
		if starts != 1 {
			t.Errorf("started count = %d; want 1 (signin stamp triggered restart on agy!)", starts)
		}
	})

	t.Run("opaque_session_id_validation", func(t *testing.T) {
		if validSessionForBackend(BackendClaude, "agy_sess_001") {
			t.Error("validSessionForBackend(claude, opaque) = true; want false")
		}
		if !validSessionForBackend(BackendAgy, "agy_sess_001") {
			t.Error("validSessionForBackend(agy, opaque) = false; want true")
		}
		if validSessionForBackend(BackendAgy, "../escape") {
			t.Error("validSessionForBackend(agy, ../escape) = true; want false")
		}
		r, _ := newAgyRig(t)
		cwd := filepath.Join(r.home, "proj")
		_ = os.MkdirAll(cwd, 0o700)
		// Claude rejects non-UUID --resume with exit 2.
		out, code := r.run(nil, "start", "--ws", "w", "--tab", "c", "--cwd", cwd, "--backend", "claude", "--resume", "agy_sess_001")
		if code != 2 || !strings.Contains(out, "not a session id") {
			t.Errorf("claude opaque resume: exit=%d out=%s; want exit 2 'not a session id'", code, out)
		}
		// Agy accepts opaque --resume (falls back to session/new cleanly if missing).
		out, code = r.run(nil, "start", "--ws", "w", "--tab", "a", "--cwd", cwd, "--backend", "agy", "--resume", "agy_sess_001")
		if code != 0 {
			t.Errorf("agy opaque resume failed: exit=%d out=%s", code, out)
		}
	})

	t.Run("ws_backend_fields_and_keepTabBackend", func(t *testing.T) {
		r := newRig(t)
		cwd := filepath.Join(r.home, "proj")
		_ = os.MkdirAll(cwd, 0o700)

		doc1 := map[string]any{
			"v":    2,
			"id":   "ws1",
			"name": "Main",
			"projects": []map[string]any{{
				"id":              "p1",
				"name":            "Proj",
				"path":            cwd,
				"default_backend": "agy",
				"tabs": []map[string]any{{
					"id":         "t1",
					"name":       "Agy Tab",
					"session":    nil,
					"backend":    "agy",
					"permission": "accept-edits",
				}},
			}},
		}
		b1, _ := json.Marshal(doc1)
		out, code := r.run(b1, "ws", "put", "ws1")
		if code != 0 {
			t.Fatalf("ws put with backend fields failed (%d): %s", code, out)
		}
		if !strings.Contains(out, `"default_backend":"agy"`) || !strings.Contains(out, `"backend":"agy"`) {
			t.Fatalf("ws put output missing backend fields: %s", out)
		}

		// Older client puts the same workspace without backend / default_backend:
		// keepTabBackend must preserve them.
		doc2 := map[string]any{
			"v":    2,
			"id":   "ws1",
			"name": "Main",
			"projects": []map[string]any{{
				"id":   "p1",
				"name": "Proj",
				"path": cwd,
				"tabs": []map[string]any{{
					"id":      "t1",
					"name":    "Agy Tab Renamed",
					"session": nil,
				}},
			}},
		}
		b2, _ := json.Marshal(doc2)
		out, code = r.run(b2, "ws", "put", "ws1")
		if code != 0 {
			t.Fatalf("older ws put failed (%d): %s", code, out)
		}
		if !strings.Contains(out, `"default_backend":"agy"`) || !strings.Contains(out, `"backend":"agy"`) {
			t.Fatalf("keepTabBackend did not preserve backend fields: %s", out)
		}

		// Invalid backend is rejected with exit 2.
		docBad := map[string]any{
			"v":    2,
			"id":   "ws1",
			"name": "Main",
			"projects": []map[string]any{{
				"id":   "p1",
				"name": "Proj",
				"path": cwd,
				"tabs": []map[string]any{{
					"id":      "t1",
					"name":    "Bad",
					"session": nil,
					"backend": "bogus",
				}},
			}},
		}
		bBad, _ := json.Marshal(docBad)
		out, code = r.run(bBad, "ws", "put", "ws1")
		if code != 2 || !strings.Contains(out, "unknown backend") {
			t.Errorf("invalid ws tab backend: exit=%d out=%s; want exit 2 'unknown backend'", code, out)
		}
	})

	t.Run("findAgySource_env_and_fixed_path", func(t *testing.T) {
		tmp := t.TempDir()
		bin := filepath.Join(tmp, "my-agy"+exeExt)
		if err := os.WriteFile(bin, []byte("#!/bin/sh\n"), 0o755); err != nil {
			t.Fatal(err)
		}
		t.Setenv("JEANSH_AGY_BIN", bin)
		got, src, err := findAgySource()
		if err != nil || got != bin || src != "env" {
			t.Fatalf("findAgySource(env) = (%q, %q, %v); want (%q, env, nil)", got, src, err, bin)
		}

		// Verify fixed-path candidate includes ~/.local/bin/agy (or agy.exe on Windows)
		// and passes platform isExec.
		fixed := filepath.Join(tmp, ".local", "bin", "agy"+exeExt)
		if err := os.MkdirAll(filepath.Dir(fixed), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(fixed, []byte("#!/bin/sh\n"), 0o755); err != nil {
			t.Fatal(err)
		}
		if !slices.Contains(agyCandidates(tmp), fixed) {
			t.Errorf("agyCandidates(%q) = %v; want %q included", tmp, agyCandidates(tmp), fixed)
		}
		if !isExec(fixed) {
			t.Errorf("isExec(%q) = false; want true", fixed)
		}
	})
}

func TestAgyBypassModeStartAndRestartToggle(t *testing.T) {
	// 1. Capabilities advertises SupportsBypass: true and "bypassPermissions".
	be := &ACPBackend{backendID: BackendAgy}
	caps := be.Capabilities()
	if !caps.SupportsBypass {
		t.Fatalf("ACPBackend.Capabilities().SupportsBypass = false; want true")
	}
	if !slices.Contains(caps.Modes, "bypassPermissions") {
		t.Fatalf("ACPBackend.Capabilities().Modes = %v; want bypassPermissions included", caps.Modes)
	}

	// 2. Starting agy in bypassPermissions passes --dangerously-skip-permissions
	//    and skips session/set_config_option(mode, "bypassPermissions").
	r, acpState := newAgyRig(t)
	r.start("w", "t", "--backend", "agy", "--permission-mode", "bypassPermissions")
	a := r.attach("dev1")
	info := a.mustWait("backend_info", func(e env) bool { return e.Ev["relay"] == "backend_info" })
	if info.Ev["supports_bypass"] != true {
		t.Fatalf("backend_info supports_bypass = %v; want true", info.Ev["supports_bypass"])
	}
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
	status := a.mustWait("status bypassPermissions", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "bypassPermissions"
	})
	sid, _ := status.Ev["session_id"].(string)
	if sid == "" {
		t.Fatalf("expected session_id in status event: %#v", status.Ev)
	}

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "CONFIG_CHECK"},
	})
	a.mustWait("CONFIG_CHECK bypass=true", func(e env) bool {
		if e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "bypass=true")
	})
	turn1 := a.mustWait("turn1 result", func(e env) bool {
		return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// Verify startup args had --dangerously-skip-permissions and no set_config_option(mode=bypassPermissions).
	argsLog := readJSONLines(t, filepath.Join(acpState, "args.log"))
	if len(argsLog) != 1 {
		t.Fatalf("expected 1 startup in args.log, got %d", len(argsLog))
	}
	if !strings.Contains(fmt.Sprint(argsLog[0]["args"]), "--dangerously-skip-permissions") {
		t.Fatalf("startup args = %v; want --dangerously-skip-permissions", argsLog[0]["args"])
	}
	for _, entry := range readJSONLines(t, filepath.Join(acpState, "rpc.log")) {
		if entry["method"] == "session/set_config_option" {
			p, _ := entry["params"].(map[string]any)
			if p["configId"] == "mode" && p["value"] == "bypassPermissions" {
				t.Fatalf("must not send session/set_config_option(mode, bypassPermissions)")
			}
		}
	}

	// 3. Toggle OUT of bypassPermissions to plan via jeansh_restart -> restarts
	//    WITHOUT --dangerously-skip-permissions and preserves session via session/load!
	a.send(map[string]any{"type": "jeansh_restart", "permission_mode": "plan"})
	a.mustWait("restarted plan", func(e env) bool {
		return e.Seq > turn1.Seq && e.Ev["relay"] == "restarted" && e.Ev["permission_mode"] == "plan"
	})
	restartedPlan := a.mustWait("status plan", func(e env) bool {
		return e.Seq > turn1.Seq && e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "plan"
	})
	if restartedPlan.Ev["session_id"] != sid {
		t.Fatalf("session_id changed across restart out of bypass: got %v, want %q", restartedPlan.Ev["session_id"], sid)
	}
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "CONFIG_CHECK"},
	})
	a.mustWait("CONFIG_CHECK mode=plan bypass=false", func(e env) bool {
		if e.Seq <= restartedPlan.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "mode=plan bypass=false")
	})
	turn2 := a.mustWait("turn2 result", func(e env) bool {
		return e.Seq > restartedPlan.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 4. Toggle BACK INTO bypassPermissions via jeansh_restart -> restarts
	//    WITH --dangerously-skip-permissions and preserves session via session/load!
	a.send(map[string]any{"type": "jeansh_restart", "permission_mode": "bypassPermissions"})
	a.mustWait("restarted bypass", func(e env) bool {
		return e.Seq > turn2.Seq && e.Ev["relay"] == "restarted" && e.Ev["permission_mode"] == "bypassPermissions"
	})
	restartedBypass := a.mustWait("status bypass again", func(e env) bool {
		return e.Seq > turn2.Seq && e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "bypassPermissions"
	})
	if restartedBypass.Ev["session_id"] != sid {
		t.Fatalf("session_id changed across restart into bypass: got %v, want %q", restartedBypass.Ev["session_id"], sid)
	}
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "CONFIG_CHECK"},
	})
	a.mustWait("CONFIG_CHECK bypass=true again", func(e env) bool {
		if e.Seq <= restartedBypass.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "bypass=true")
	})
	a.mustWait("turn3 result", func(e env) bool {
		return e.Seq > restartedBypass.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// Confirm 3 process launches: [bypass, non-bypass, bypass] and session/load used on restarts.
	argsLog = readJSONLines(t, filepath.Join(acpState, "args.log"))
	if len(argsLog) != 3 {
		t.Fatalf("expected 3 launches in args.log, got %d", len(argsLog))
	}
	if !strings.Contains(fmt.Sprint(argsLog[0]["args"]), "--dangerously-skip-permissions") ||
		strings.Contains(fmt.Sprint(argsLog[1]["args"]), "--dangerously-skip-permissions") ||
		!strings.Contains(fmt.Sprint(argsLog[2]["args"]), "--dangerously-skip-permissions") {
		t.Fatalf("unexpected bypass flag sequence across launches: %v", argsLog)
	}
	loadCount := 0
	for _, entry := range readJSONLines(t, filepath.Join(acpState, "rpc.log")) {
		if entry["method"] == "session/load" {
			loadCount++
		}
	}
	if loadCount != 2 {
		t.Fatalf("expected 2 session/load calls across 2 restarts, got %d", loadCount)
	}
}

func TestAgyRunCommandAndScheduleNormalization(t *testing.T) {
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. run_command permission request & tool_call normalize CommandLine -> command
	//    and toolSummary -> description, dropping noisy ACP keys.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_COMMAND_PERM"},
	})
	permEv := a.mustWait("run_command permission request", func(e env) bool {
		if e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	reqMap := permEv.Ev["request"].(map[string]any)
	if reqMap["tool_name"] != "Bash" {
		t.Fatalf("tool_name = %v; want Bash", reqMap["tool_name"])
	}
	permIn, _ := reqMap["input"].(map[string]any)
	if permIn["command"] != "git status" || permIn["description"] != "Check git status" || permIn["bypass_sandbox"] != true {
		t.Fatalf("normalized permission input = %#v; want command/description/bypass_sandbox", permIn)
	}
	for _, noisy := range []string{"CommandLine", "toolSummary", "title", "WaitMsBeforeAsync", "IsDaemon", "NotificationTimeoutSeconds", "BypassSandbox"} {
		if _, exists := permIn[noisy]; exists {
			t.Errorf("noisy ACP key %q leaked into permission input: %#v", noisy, permIn)
		}
	}

	// Approve permission and verify tool_use also carries clean normalized input.
	reqID, _ := permEv.Ev["request_id"].(string)
	a.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": reqID,
			"response":   map[string]any{"behavior": "allow"},
		},
	})
	toolUseEv := a.mustWait("normalized Bash tool_use", func(e env) bool {
		if e.Ev["type"] != "assistant" {
			return false
		}
		msg, _ := e.Ev["message"].(map[string]any)
		content, _ := msg["content"].([]any)
		if len(content) == 0 {
			return false
		}
		blk, _ := content[0].(map[string]any)
		return blk["type"] == "tool_use" && blk["name"] == "Bash"
	})
	toolBlk := toolUseEv.Ev["message"].(map[string]any)["content"].([]any)[0].(map[string]any)
	toolIn := toolBlk["input"].(map[string]any)
	if toolIn["command"] != "git status" || toolIn["description"] != "Check git status" || toolIn["bypass_sandbox"] != true {
		t.Fatalf("normalized tool_use input = %#v", toolIn)
	}
	if _, hasWait := toolIn["WaitMsBeforeAsync"]; hasWait {
		t.Fatalf("WaitMsBeforeAsync leaked into tool_use input: %#v", toolIn)
	}
	turn1 := a.mustWait("run_command turn done", func(e env) bool {
		return e.Seq > permEv.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 2. schedule tool call preserves Prompt, DurationSeconds, TimerCondition,
	//    readable description, and tool_result text so the row expands cleanly.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_SCHEDULE"},
	})
	schedUse := a.mustWait("schedule tool_use", func(e env) bool {
		if e.Seq <= turn1.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		msg, _ := e.Ev["message"].(map[string]any)
		content, _ := msg["content"].([]any)
		if len(content) == 0 {
			return false
		}
		blk, _ := content[0].(map[string]any)
		return blk["type"] == "tool_use" && blk["name"] == "Run schedule"
	})
	schedBlk := schedUse.Ev["message"].(map[string]any)["content"].([]any)[0].(map[string]any)
	schedIn := schedBlk["input"].(map[string]any)
	if schedIn["Prompt"] != "Check build status" || schedIn["DurationSeconds"] != float64(60) || schedIn["TimerCondition"] != "any" {
		t.Fatalf("schedule input missing fields: %#v", schedIn)
	}
	if desc, _ := schedIn["description"].(string); !strings.Contains(desc, "60s") || !strings.Contains(desc, "Check build status") {
		t.Fatalf("schedule description = %q; want summary containing 60s and prompt", desc)
	}
	if _, hasDupTitle := schedIn["title"]; hasDupTitle {
		t.Fatalf("duplicated title key present in schedule input: %#v", schedIn)
	}
	schedRes := a.mustWait("schedule tool_result", func(e env) bool {
		if e.Seq <= schedUse.Seq || e.Ev["type"] != "user" {
			return false
		}
		msg, _ := e.Ev["message"].(map[string]any)
		content, _ := msg["content"].([]any)
		if len(content) == 0 {
			return false
		}
		blk, _ := content[0].(map[string]any)
		return blk["type"] == "tool_result" && blk["tool_use_id"] == "call_sched_1"
	})
	resBlk := schedRes.Ev["message"].(map[string]any)["content"].([]any)[0].(map[string]any)
	if resBlk["content"] != "Scheduled timer for 60s" {
		t.Fatalf("schedule tool_result content = %v; want 'Scheduled timer for 60s'", resBlk["content"])
	}
	a.mustWait("schedule turn done", func(e env) bool {
		return e.Seq > schedRes.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
}

func TestACPQuotaErrorDetectionAndResetParsing(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)

	t.Run("parseACPResetFromText", func(t *testing.T) {
		cases := []struct {
			name string
			text string
			want int64
		}{
			{
				name: "full_hms_with_period",
				text: "Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 1h13m23s.",
				want: now.Add(1*time.Hour + 13*time.Minute + 23*time.Second).Unix(),
			},
			{
				name: "hm_no_period",
				text: "Quota reached. Resets in 2h5m",
				want: now.Add(2*time.Hour + 5*time.Minute).Unix(),
			},
			{
				name: "minutes_with_period",
				text: "RESOURCE_EXHAUSTED: Resets in 45m.",
				want: now.Add(45 * time.Minute).Unix(),
			},
			{
				name: "seconds_no_period",
				text: "Rate limit hit. resets in 30s",
				want: now.Add(30 * time.Second).Unix(),
			},
			{
				name: "missing_reset_text",
				text: "Individual quota reached. Please upgrade your subscription.",
				want: 0,
			},
			{
				name: "zero_duration_ignored",
				text: "Individual quota reached. Resets in 0s.",
				want: 0,
			},
		}
		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				got := parseACPResetFromText(tc.text, now)
				if got != tc.want {
					t.Errorf("parseACPResetFromText(%q) = %d; want %d", tc.text, got, tc.want)
				}
			})
		}
	})

	t.Run("parseACPResetTime_structured_data", func(t *testing.T) {
		cases := []struct {
			name string
			err  *acpError
			want int64
		}{
			{
				name: "resetsAt_unix_seconds",
				err: &acpError{
					Code:    429,
					Message: "quota reached",
					Data:    json.RawMessage(`{"resetsAt": 1800003600}`),
				},
				want: 1_800_003_600,
			},
			{
				name: "reset_at_unix_millis",
				err: &acpError{
					Code:    429,
					Message: "quota reached",
					Data:    json.RawMessage(`{"reset_at": 1800003600000}`),
				},
				want: 1_800_003_600,
			},
			{
				name: "reset_at_rfc3339",
				err: &acpError{
					Code:    429,
					Message: "quota reached",
					Data:    json.RawMessage(`{"reset_at": "2027-01-15T10:00:00Z"}`),
				},
				want: time.Date(2027, 1, 15, 10, 0, 0, 0, time.UTC).Unix(),
			},
			{
				name: "retryAfter_seconds",
				err: &acpError{
					Code:    429,
					Message: "rate limit",
					Data:    json.RawMessage(`{"retryAfter": 90}`),
				},
				want: now.Add(90 * time.Second).Unix(),
			},
			{
				name: "retry_after_duration_string",
				err: &acpError{
					Code:    429,
					Message: "rate limit",
					Data:    json.RawMessage(`{"retry_after": "2m30s"}`),
				},
				want: now.Add(2*time.Minute + 30*time.Second).Unix(),
			},
			{
				name: "fallback_to_message_text",
				err: &acpError{
					Code:    -32603,
					Message: "Individual quota reached. Resets in 45m.",
					Data:    json.RawMessage(`{"status":"RESOURCE_EXHAUSTED"}`),
				},
				want: now.Add(45 * time.Minute).Unix(),
			},
		}
		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				got := parseACPResetTime(now, tc.err, nil)
				if got != tc.want {
					t.Errorf("parseACPResetTime(%+v) = %d; want %d", tc.err, got, tc.want)
				}
			})
		}
	})

	t.Run("isACPQuotaError", func(t *testing.T) {
		positives := []*acpError{
			{Code: 429, Message: "too many requests"},
			{Code: -32603, Message: "RESOURCE_EXHAUSTED: Individual quota reached. Resets in 1h."},
			{Code: -32603, Message: "HTTP 429 from upstream"},
			{Code: -32603, Message: "quota reached"},
			{Code: -32603, Message: "Rate limit exceeded"},
		}
		for _, ae := range positives {
			if !isACPQuotaError(ae) {
				t.Errorf("isACPQuotaError(%+v) = false; want true", ae)
			}
		}
		negatives := []*acpError{
			{Code: 401, Message: "Unauthenticated: run agy login"},
			{Code: -32602, Message: "invalid params"},
			{Code: -32000, Message: "request cancelled"},
		}
		for _, ae := range negatives {
			if isACPQuotaError(ae) {
				t.Errorf("isACPQuotaError(%+v) = true; want false", ae)
			}
		}
	})
}

func TestAgyQuotaLimitAutoResumeAndManualContinue(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_LIMIT_DELAY=0")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. Normal assistant prose mentioning 429 / quota / Resets in 2s must NOT
	//    trigger a usage limit.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "QUOTA_PROSE"},
	})
	proseDone := a.mustWait("prose result", func(e env) bool {
		return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	if a.count(func(e env) bool { return e.Seq <= proseDone.Seq && e.Ev["relay"] == "limit" }) != 0 {
		t.Fatalf("normal assistant prose falsely triggered relay:limit")
	}

	// 2. Quota error with "Resets in 2s." emits synthetic rate_limit_event +
	//    result(usage_limit_reached), arms relay:limit waiting with accurate
	//    reset timestamp, and auto-resumes with limitDue after reset.
	before := time.Now()
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "QUOTA_LIMIT 2s"},
	})
	waitEv := a.mustWait("agy limit waiting", func(e env) bool {
		return e.Seq > proseDone.Seq && e.Ev["relay"] == "limit" && e.Ev["state"] == "waiting"
	})
	resetMs, _ := waitEv.Ev["reset"].(float64)
	minReset := float64(before.Add(2*time.Second).Unix() * 1000)
	maxReset := float64(time.Now().Add(4*time.Second).Unix() * 1000)
	if resetMs < minReset || resetMs > maxReset {
		t.Fatalf("waiting reset = %.0f; want in [%.0f, %.0f]", resetMs, minReset, maxReset)
	}

	// Verify synthetic rate_limit_event preceded the usage_limit_reached result.
	rlEv := a.mustWait("rate_limit_event", func(e env) bool {
		return e.Seq > proseDone.Seq && e.Ev["type"] == "rate_limit_event"
	})
	resErrEv := a.mustWait("usage_limit_reached result", func(e env) bool {
		return e.Seq > proseDone.Seq && e.Ev["type"] == "result" && e.Ev["api_error"] == "usage_limit_reached"
	})
	if rlEv.Seq >= resErrEv.Seq {
		t.Fatalf("rate_limit_event seq=%d must precede result seq=%d", rlEv.Seq, resErrEv.Seq)
	}

	// After ~2s, limit.go automatically sends limitDue to agy.
	a.mustWait("limit continued", func(e env) bool {
		return e.Seq > waitEv.Seq && e.Ev["relay"] == "limit" && e.Ev["state"] == "none" && e.Ev["why"] == "continued"
	})
	autoReply := a.mustWait("agy auto-resumed reply", func(e env) bool {
		if e.Seq <= waitEv.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "Hello from agy: "+limitDue)
	})
	autoDone := a.mustWait("agy auto-resumed result", func(e env) bool {
		return e.Seq > autoReply.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 3. Quota error with no reset text holds with why="no_reset" and responds
	//    to manual "now" CTA with limitAsked.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "QUOTA_LIMIT none"},
	})
	heldEv := a.mustWait("agy limit held no_reset", func(e env) bool {
		return e.Seq > autoDone.Seq && e.Ev["relay"] == "limit" && e.Ev["state"] == "held" && e.Ev["why"] == "no_reset"
	})
	if _, hasReset := heldEv.Ev["reset"]; hasReset {
		t.Fatalf("no_reset limit unexpectedly included reset: %#v", heldEv.Ev)
	}
	a.send(map[string]any{"type": "jeansh_limit", "action": "now"})
	manualReply := a.mustWait("agy manual continue reply", func(e env) bool {
		if e.Seq <= heldEv.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "Hello from agy: "+limitAsked)
	})
	a.mustWait("agy manual continue result", func(e env) bool {
		return e.Seq > manualReply.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
}

func TestAgyQuotaLimitSwitchToClaudeCancelsTimer(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_LIMIT_DELAY=0")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// Arm a 2s quota limit timer on agy.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "QUOTA_LIMIT 2s"},
	})
	waitEv := a.mustWait("agy limit waiting", func(e env) bool {
		return e.Ev["relay"] == "limit" && e.Ev["state"] == "waiting"
	})

	// Switch agy -> claude while the timer is armed.
	a.send(map[string]any{
		"type":       "jeansh_switch_backend",
		"request_id": "sw-agy-claude-limit",
		"backend":    "claude",
	})
	a.mustWait("limit dropped on switch", func(e env) bool {
		return e.Seq > waitEv.Seq && e.Ev["relay"] == "limit" && e.Ev["state"] == "none" && e.Ev["why"] == "switched"
	})
	swEv := a.mustWait("backend switched to claude", func(e env) bool {
		return e.Seq > waitEv.Seq && e.Ev["relay"] == "backend_switched" && e.Ev["from"] == BackendAgy && e.Ev["to"] == BackendClaude
	})

	// Wait past the 2s reset window and verify limitDue never fires into Claude.
	time.Sleep(2500 * time.Millisecond)
	a.mu.Lock()
	snapshot := append([]env(nil), a.seen...)
	a.mu.Unlock()
	for _, e := range snapshot {
		if e.Seq <= swEv.Seq {
			continue
		}
		b, _ := json.Marshal(e.Ev)
		if strings.Contains(string(b), limitDue) {
			t.Fatalf("agy limit timer leaked into claude after switch: %s", string(b))
		}
	}
}

func TestAgyRememberAllowForThisAgentAndSleepWake(t *testing.T) {
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy", "--idle", "0")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. First git command prompts with permission_suggestions containing Bash(git:*).
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD git status"},
	})
	perm1 := a.mustWait("first git permission request", func(e env) bool {
		if e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	req1Map := perm1.Ev["request"].(map[string]any)
	sugg, _ := req1Map["permission_suggestions"].([]any)
	if len(sugg) == 0 {
		t.Fatalf("expected permission_suggestions on agy can_use_tool, got %#v", req1Map)
	}
	suggObj, _ := sugg[0].(map[string]any)
	suggRules, _ := suggObj["rules"].([]any)
	if len(suggRules) != 1 {
		t.Fatalf("expected 1 suggested rule, got %#v", suggObj)
	}
	suggRule, _ := suggRules[0].(map[string]any)
	if suggRule["toolName"] != "Bash" || suggRule["ruleContent"] != "git:*" {
		t.Fatalf("suggested rule = %#v; want Bash(git:*)", suggRule)
	}

	// Approve with "Allow for this agent" (destination: session).
	reqID1, _ := perm1.Ev["request_id"].(string)
	a.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": reqID1,
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": req1Map["input"],
				"updatedPermissions": []any{
					map[string]any{
						"type":        "addRules",
						"behavior":    "allow",
						"destination": "session",
						"rules":       []any{map[string]any{"toolName": "Bash", "ruleContent": "git:*"}},
					},
				},
			},
		},
	})
	res1 := a.mustWait("first git turn complete", func(e env) bool {
		return e.Seq > perm1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 2. Next git command auto-approves WITHOUT emitting can_use_tool, emitting relay:auto_allowed.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD git diff --stat"},
	})
	auto1 := a.mustWait("auto_allowed event", func(e env) bool {
		return e.Seq > res1.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["destination"] == "session"
	})
	if auto1.Ev["rule"] != "Bash(git:*)" {
		t.Fatalf("auto_allowed rule = %v; want Bash(git:*)", auto1.Ev["rule"])
	}
	res2 := a.mustWait("second git turn complete", func(e env) bool {
		return e.Seq > auto1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	for _, e := range a.snapshot() {
		if e.Seq > res1.Seq && e.Seq < res2.Seq && e.Ev["type"] == "control_request" {
			t.Fatalf("unexpected control_request for remembered git command: %#v", e.Ev)
		}
	}

	// 3. Survives sleep/wake (session/load) and auto-approves git log after wake.
	r.sleepNow(a)
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD git log -n 1"},
	})
	auto2 := a.mustWait("auto_allowed after wake", func(e env) bool {
		return e.Seq > res2.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["destination"] == "session"
	})
	res3 := a.mustWait("third git turn complete after wake", func(e env) bool {
		return e.Seq > auto2.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	for _, e := range a.snapshot() {
		if e.Seq > res2.Seq && e.Seq < res3.Seq && e.Ev["type"] == "control_request" {
			t.Fatalf("unexpected control_request after wake for remembered git command: %#v", e.Ev)
		}
	}

	// 4. Unrelated command (rm -rf /tmp/foo) STILL prompts with can_use_tool!
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD rm -rf /tmp/foo"},
	})
	permRM := a.mustWait("rm permission request", func(e env) bool {
		if e.Seq <= res3.Seq || e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	reqIDRM, _ := permRM.Ev["request_id"].(string)
	a.send(denyMsg(reqIDRM))
	a.mustWait("rm turn complete", func(e env) bool {
		return e.Seq > permRM.Seq && e.Ev["type"] == "result"
	})

	// 5. Stopping the agent forgets the session rule (no project settings written).
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	if _, err := os.Stat(r.rulesPath()); err == nil {
		t.Fatalf("expected rules.json to be removed on stop")
	}
}

func TestAgyRememberAllowAlwaysProjectScoped(t *testing.T) {
	r, _ := newAgyRig(t)
	projA := filepath.Join(r.home, "projA")
	projB := filepath.Join(r.home, "projB")
	if err := os.MkdirAll(projA, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(projB, 0o755); err != nil {
		t.Fatal(err)
	}

	// Tab 1 in projA approves Bash(git:*) with "Allow always" (localSettings).
	r.start("w", "t1", "--backend", "agy", "--cwd", projA, "--idle", "0")
	a1 := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "t1", "--label", "dev1"})
	a1.mustWait("t1 live", func(e env) bool { return e.Ev["relay"] == "live" })

	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD git status"},
	})
	perm1 := a1.mustWait("t1 git permission request", func(e env) bool {
		if e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	req1Map := perm1.Ev["request"].(map[string]any)
	reqID1, _ := perm1.Ev["request_id"].(string)
	a1.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": reqID1,
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": req1Map["input"],
				"updatedPermissions": []any{
					map[string]any{
						"type":        "addRules",
						"behavior":    "allow",
						"destination": "localSettings",
						"rules":       []any{map[string]any{"toolName": "Bash", "ruleContent": "git:*"}},
					},
				},
			},
		},
	})
	a1.mustWait("t1 git turn complete", func(e env) bool {
		return e.Seq > perm1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// Tab 2 in the SAME project (projA) auto-approves git diff without prompting!
	r.start("w", "t2", "--backend", "agy", "--cwd", projA, "--idle", "0")
	a2 := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "t2", "--label", "dev2"})
	a2.mustWait("t2 live", func(e env) bool { return e.Ev["relay"] == "live" })
	a2.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD git diff"},
	})
	auto2 := a2.mustWait("t2 auto_allowed from project rule", func(e env) bool {
		return e.Ev["relay"] == "auto_allowed" && e.Ev["destination"] == "localSettings" && e.Ev["rule"] == "Bash(git:*)"
	})
	res2 := a2.mustWait("t2 git turn complete", func(e env) bool {
		return e.Seq > auto2.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	for _, e := range a2.snapshot() {
		if e.Seq < res2.Seq && e.Ev["type"] == "control_request" {
			t.Fatalf("t2 in same project should not have prompted: %#v", e.Ev)
		}
	}

	// Tab 3 in a DIFFERENT project (projB) STILL prompts for git diff!
	r.start("w", "t3", "--backend", "agy", "--cwd", projB, "--idle", "0")
	a3 := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "t3", "--label", "dev3"})
	a3.mustWait("t3 live", func(e env) bool { return e.Ev["relay"] == "live" })
	a3.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_CMD git diff"},
	})
	perm3 := a3.mustWait("t3 in different project must prompt", func(e env) bool {
		if e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	reqID3, _ := perm3.Ev["request_id"].(string)
	a3.send(denyMsg(reqID3))
	a3.mustWait("t3 turn complete", func(e env) bool {
		return e.Seq > perm3.Seq && e.Ev["type"] == "result"
	})
}

func TestAgyBackgroundScheduleTracksDockReleasesSpinnerAndPreventsIdleSleep(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_IDLE=300ms")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_BG_SCHEDULE_FIRE"},
	})

	// 1. Run schedule tool_use and synthetic tool_result close immediately.
	schedRes := a.mustWait("schedule tool_result emitted before fire", func(e env) bool {
		if e.Ev["type"] != "user" {
			return false
		}
		msg, _ := e.Ev["message"].(map[string]any)
		content, _ := msg["content"].([]any)
		if len(content) == 0 {
			return false
		}
		blk, _ := content[0].(map[string]any)
		return blk["type"] == "tool_result" && blk["tool_use_id"] == "call_sched_bg_1"
	})

	// 2. relay:schedules lists the active job with prompt and next run.
	schedEv := a.mustWait("active schedule in dock", schedulesWith(func(e env) bool {
		return findJob(e, "jobs", "check deploy") != nil
	}))
	j := findJob(schedEv, "jobs", "check deploy")
	if j["id"] != "call_sched_bg_1" || j["kind"] != "wakeup" || j["state"] != "active" || num(j["next"]) <= num(j["created"]) {
		t.Fatalf("unexpected active schedule job: %#v", j)
	}

	// 3. Foreground turn settles (result emitted -> turnActive=false) while
	//    the schedule is still running in the background.
	a.mustWait("foreground spinner released while waiting", func(e env) bool {
		return e.Seq > schedRes.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 4. Wait longer than JEANSH_AGENT_IDLE (300ms) while the 900ms fake timer
	//    is still active: agent must stay running (not idle-sleep), with turn=false, cron=1.
	time.Sleep(450 * time.Millisecond)
	listed := r.listed()
	if listed["state"] != "running" {
		t.Fatalf("agent slept while agy schedule was active: %#v", listed)
	}
	if turn, _ := listed["turn"].(bool); turn {
		t.Fatalf("turnActive stuck true while waiting for background agy schedule: %#v", listed)
	}
	if cron, _ := listed["cron"].(float64); cron != 1 {
		t.Fatalf("listed cron = %v; want 1 (%#v)", listed["cron"], listed)
	}

	// 5. Once the timer fires, the job moves to past as "fired" with a run,
	//    and the agent is now allowed to idle-sleep.
	firedEv := a.mustWait("one-shot schedule moved to past on fire", schedulesWith(func(e env) bool {
		p := findJob(e, "past", "check deploy")
		return p != nil && p["state"] == "fired" && findJob(e, "jobs", "check deploy") == nil
	}))
	p := findJob(firedEv, "past", "check deploy")
	if len(runsOf(p)) != 1 {
		t.Fatalf("expected 1 run on fired agy schedule, got %#v", p)
	}

	a.mustWait("agent idle-sleeps after schedule finishes", func(e env) bool {
		return e.Seq > firedEv.Seq && e.Ev["relay"] == "sleeping"
	})
}

func TestAgyBackgroundCronCancelledViaManageTaskRemovesFromDock(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_IDLE=300ms")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "RUN_BG_SCHEDULE_CANCEL"},
	})

	// Cron job first registers in the Schedules dock as active recurring cron.
	made := a.mustWait("cron schedule registered", schedulesWith(func(e env) bool {
		return findJob(e, "jobs", "poll build") != nil
	}))
	j := findJob(made, "jobs", "poll build")
	if j["kind"] != "cron" || j["recurring"] != true || j["pattern"] != "*/5 * * * *" || j["state"] != "active" {
		t.Fatalf("unexpected cron job: %#v", j)
	}

	// After manage_task(kill) + schedule completion, job moves to past as "cancelled".
	cancelled := a.mustWait("cron schedule cancelled", schedulesWith(func(e env) bool {
		p := findJob(e, "past", "poll build")
		return p != nil && p["state"] == "cancelled" && findJob(e, "jobs", "poll build") == nil
	}))

	// With no active schedules left, the agent can idle-sleep cleanly.
	a.mustWait("agent idle-sleeps after cron cancel", func(e env) bool {
		return e.Seq > cancelled.Seq && e.Ev["relay"] == "sleeping"
	})
}

func TestAgyWakeOnSlashCommandsWhileSleepingThenAutoSleeps(t *testing.T) {
	r, _ := newAgyRig(t, "JEANSH_AGENT_IDLE=600ms")
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
	a.mustWait("initial agy commands", func(e env) bool {
		return hasCommandName(e, "plan") && hasCommandName(e, "review")
	})
	a.mustWait("agy idle-sleeps", func(e env) bool { return e.Ev["relay"] == "sleeping" })

	m, err := readMetaFor(r, "w", "t")
	if err != nil || len(m.SlashCommands) < 2 {
		t.Fatalf("agy meta.SlashCommands not cached: err=%v meta=%+v", err, m)
	}

	// Attaching while asleep delivers cached commands immediately without waking.
	b := r.attach("dev2")
	b.mustWait("cached agy commands on attach", func(e env) bool {
		return hasCommandName(e, "plan") && hasCommandName(e, "review")
	})
	if st := r.agentState("w", "t"); st != "sleeping" {
		t.Fatalf("attaching woke sleeping agy agent: %s", st)
	}

	// jeansh_wake wakes agy, emits available_commands, and auto-sleeps on --idle.
	var afterSeq uint64
	for _, e := range a.snapshot() {
		afterSeq = max(afterSeq, e.Seq)
	}
	resultsBefore := a.count(isType("result"))
	a.send(map[string]any{
		"type":       "jeansh_wake",
		"request_id": "agy-wake-1",
		"refresh":    true,
	})
	a.mustWait("agy waking", func(e env) bool {
		return e.Seq > afterSeq && relayIs("waking")(e)
	})
	cmdEv := a.mustWait("agy available_commands after wake", func(e env) bool {
		return e.Seq > afterSeq && hasCommandName(e, "plan") && hasCommandName(e, "review")
	})
	if got := a.count(isType("result")); got != resultsBefore {
		t.Errorf("agy wake sent a prompt: results=%d want %d", got, resultsBefore)
	}
	a.mustWait("agy auto-sleeps after wake", func(e env) bool {
		return e.typ() == "relay:sleeping" && e.Seq > cmdEv.Seq
	})
}

func TestAgyRealRunCommandRepeatAndProjectAllow(t *testing.T) {
	r, _ := newAgyRig(t)
	proj := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(proj, 0o755); err != nil {
		t.Fatal(err)
	}

	r.start("w", "t1", "--backend", "agy", "--cwd", proj, "--idle", "0")
	a1 := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "t1", "--label", "dev1"})
	a1.mustWait("t1 live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. Compound/chained real agy run_command payload (`name:"run_command"`,
	// `CommandLine`, `WaitMsBeforeAsync`, `toolSummary`, options: allow/deny).
	chainCmd := "rm -f /tmp/nope_1532 && echo done"
	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD " + chainCmd},
	})
	perm1 := a1.mustWait("real run_command perm", func(e env) bool {
		if e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	req1 := perm1.Ev["request"].(map[string]any)
	if req1["tool_name"] != "Bash" {
		t.Fatalf("tool_name = %v; want Bash", req1["tool_name"])
	}
	in1 := req1["input"].(map[string]any)
	if in1["command"] != chainCmd {
		t.Fatalf("input.command = %v; want %q", in1["command"], chainCmd)
	}
	sugg1 := req1["permission_suggestions"].([]any)[0].(map[string]any)["rules"].([]any)[0].(map[string]any)
	if sugg1["toolName"] != "Bash" || sugg1["ruleContent"] != chainCmd {
		t.Fatalf("suggested rule = %#v; want exact %q", sugg1, chainCmd)
	}

	// Approve "For this agent" (session).
	a1.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": perm1.Ev["request_id"],
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": in1,
				"updatedPermissions": []any{
					map[string]any{
						"type":        "addRules",
						"behavior":    "allow",
						"destination": "session",
						"rules":       []any{map[string]any{"toolName": "Bash", "ruleContent": chainCmd}},
					},
				},
			},
		},
	})
	res1 := a1.mustWait("first chained command done", func(e env) bool {
		return e.Seq > perm1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// Repeat identical chained command -> auto-allowed without prompting!
	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD " + chainCmd},
	})
	autoChain := a1.mustWait("chained command auto_allowed", func(e env) bool {
		return e.Seq > res1.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["destination"] == "session"
	})
	res2 := a1.mustWait("second chained command done", func(e env) bool {
		return e.Seq > autoChain.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	for _, e := range a1.snapshot() {
		if e.Seq > res1.Seq && e.Seq < res2.Seq && e.Ev["type"] == "control_request" {
			t.Fatalf("unexpected prompt for repeated chained agy command: %#v", e.Ev)
		}
	}

	// Different chained command STILL prompts!
	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD rm -f /tmp/other_1532 && echo done"},
	})
	permDiff := a1.mustWait("different chained command prompts", func(e env) bool {
		if e.Seq <= res2.Seq || e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	a1.send(denyMsg(permDiff.Ev["request_id"].(string)))
	res3 := a1.mustWait("denied different chained command done", func(e env) bool {
		return e.Seq > permDiff.Seq && e.Ev["type"] == "result"
	})

	// 2. MCP tool with kind:"other", rawInput:{}, args:{repo:"wren"} -> suggests tool name & auto-allows.
	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_MCP mcp__github__list_issues"},
	})
	permMCP := a1.mustWait("mcp perm", func(e env) bool {
		if e.Seq <= res3.Seq || e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	reqMCP := permMCP.Ev["request"].(map[string]any)
	if reqMCP["tool_name"] != "mcp__github__list_issues" {
		t.Fatalf("mcp tool_name = %v; want mcp__github__list_issues", reqMCP["tool_name"])
	}
	a1.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": permMCP.Ev["request_id"],
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": reqMCP["input"],
				"updatedPermissions": []any{
					map[string]any{
						"type":        "addRules",
						"behavior":    "allow",
						"destination": "session",
						"rules":       []any{map[string]any{"toolName": "mcp__github__list_issues"}},
					},
				},
			},
		},
	})
	res4 := a1.mustWait("mcp turn 1 done", func(e env) bool {
		return e.Seq > permMCP.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_MCP mcp__github__list_issues"},
	})
	a1.mustWait("mcp auto_allowed", func(e env) bool {
		return e.Seq > res4.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["rule"] == "mcp__github__list_issues"
	})
	res5 := a1.mustWait("mcp turn 2 done", func(e env) bool {
		return e.Seq > res4.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 3. Long safe git command (> 300 chars) approved "Always for this project" -> auto-allows in tab 2!
	longGit := "git commit -m " + strings.Repeat("x", 320)
	a1.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD " + longGit},
	})
	permLong := a1.mustWait("long git perm", func(e env) bool {
		if e.Seq <= res5.Seq || e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	reqLong := permLong.Ev["request"].(map[string]any)
	suggLong, _ := reqLong["permission_suggestions"].([]any)
	if len(suggLong) == 0 {
		t.Fatalf("expected permission_suggestions on long git command, got %#v", reqLong)
	}
	a1.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": permLong.Ev["request_id"],
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": reqLong["input"],
				"updatedPermissions": []any{
					map[string]any{
						"type":        "addRules",
						"behavior":    "allow",
						"destination": "localSettings",
						"rules":       []any{map[string]any{"toolName": "Bash", "ruleContent": "git:*"}},
					},
				},
			},
		},
	})
	a1.mustWait("long git turn done", func(e env) bool {
		return e.Seq > permLong.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// Tab 2 in same project auto-approves git diff without prompting.
	r.start("w", "t2", "--backend", "agy", "--cwd", proj, "--idle", "0")
	a2 := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "t2", "--label", "dev2"})
	a2.mustWait("t2 live", func(e env) bool { return e.Ev["relay"] == "live" })
	a2.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD git diff --stat"},
	})
	autoProj := a2.mustWait("t2 git diff auto_allowed", func(e env) bool {
		return e.Ev["relay"] == "auto_allowed" && e.Ev["destination"] == "localSettings" && e.Ev["rule"] == "Bash(git:*)"
	})
	resT2 := a2.mustWait("t2 done", func(e env) bool {
		return e.Seq > autoProj.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	for _, e := range a2.snapshot() {
		if e.Seq < resT2.Seq && e.Ev["type"] == "control_request" {
			t.Fatalf("t2 should not prompt for project-allowed git command: %#v", e.Ev)
		}
	}

	// 4. Real agy edit_file with capitalized Path and empty locations.
	targetFile := filepath.Join(proj, "main.go")
	a2.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_EDIT_PATH " + targetFile},
	})
	permEdit := a2.mustWait("edit_file perm", func(e env) bool {
		if e.Seq <= resT2.Seq || e.Ev["type"] != "control_request" {
			return false
		}
		req, _ := e.Ev["request"].(map[string]any)
		return req["subtype"] == "can_use_tool"
	})
	reqEdit := permEdit.Ev["request"].(map[string]any)
	suggEdit, _ := reqEdit["permission_suggestions"].([]any)
	if len(suggEdit) == 0 {
		t.Fatalf("expected permission_suggestions for edit_file with Path, got %#v", reqEdit)
	}
	editRules := suggEdit[0].(map[string]any)["rules"].([]any)
	a2.send(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype":    "success",
			"request_id": permEdit.Ev["request_id"],
			"response": map[string]any{
				"behavior":     "allow",
				"updatedInput": reqEdit["input"],
				"updatedPermissions": []any{
					map[string]any{
						"type":        "addRules",
						"behavior":    "allow",
						"destination": "session",
						"rules":       editRules,
					},
				},
			},
		},
	})
	resEdit1 := a2.mustWait("edit_file turn 1 done", func(e env) bool {
		return e.Seq > permEdit.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	a2.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_EDIT_PATH " + targetFile},
	})
	a2.mustWait("edit_file auto_allowed", func(e env) bool {
		return e.Seq > resEdit1.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["destination"] == "session"
	})
	a2.mustWait("edit_file turn 2 done", func(e env) bool {
		return e.Seq > resEdit1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
}

func TestAgySessionLoadFallbackAndAllowRulesControlRequest(t *testing.T) {
	r, acpState := newAgyRig(t)
	r.start("w", "t", "--backend", "agy", "--idle", "0")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// 1. Add exact rule via jeansh_allow_rules while running -> immediately live (no live:false).
	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "jeansh-dev1-allow-1",
		"request": map[string]any{
			"subtype": allowRulesSubtype,
			"updatedPermissions": []any{
				map[string]any{
					"type":        "addRules",
					"behavior":    "allow",
					"destination": "session",
					"rules":       []any{map[string]any{"toolName": "Bash", "ruleContent": "git status"}},
				},
			},
		},
	})
	keptEv := a.mustWait("rules_kept live on agy", func(e env) bool {
		return e.Ev["relay"] == "rules_kept" && e.Ev["request_id"] == "jeansh-dev1-allow-1"
	})
	if live, has := keptEv.Ev["live"]; has && live == false {
		t.Fatalf("expected rules_kept to be live on agy, got %#v", keptEv.Ev)
	}

	// Verify it immediately auto-allows without prompting.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD git status"},
	})
	auto1 := a.mustWait("auto_allowed from jeansh_allow_rules", func(e env) bool {
		return e.Seq > keptEv.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["rule"] == "Bash(git status)"
	})
	res1 := a.mustWait("turn 1 done", func(e env) bool {
		return e.Seq > auto1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})

	// 2. Sleep, delete saved ACP session so session/load falls back to session/new,
	// wake, and verify session rules migrated to the new session ID!
	mBefore, err := readMeta(r.agentDir("w", "t"))
	if err != nil {
		t.Fatal(err)
	}
	r.sleepNow(a)
	if err := os.Remove(filepath.Join(acpState, "sessions", mBefore.SessionID+".json")); err != nil {
		t.Fatal(err)
	}
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "ASK_REAL_RUNCMD git status"},
	})
	a.mustWait("session_changed on fallback", func(e env) bool {
		return e.Seq > res1.Seq && e.Ev["relay"] == "session_changed"
	})
	auto2 := a.mustWait("auto_allowed after session/load fallback", func(e env) bool {
		return e.Seq > res1.Seq && e.Ev["relay"] == "auto_allowed" && e.Ev["rule"] == "Bash(git status)"
	})
	res2 := a.mustWait("turn 2 done", func(e env) bool {
		return e.Seq > auto2.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	for _, e := range a.snapshot() {
		if e.Seq > res1.Seq && e.Seq < res2.Seq && e.Ev["type"] == "control_request" {
			t.Fatalf("unexpected prompt after session/load fallback: %#v", e.Ev)
		}
	}
}

func TestAgyMCPServersNormalizationAndSilentAutoAllow(t *testing.T) {
	// 1. acpMCPServersForExe registers jeansh-db, wren-history, and wren-bus and respects env flags.
	t.Run("acpMCPServers", func(t *testing.T) {
		setupDaemonTestEnv(t)
		t.Setenv("JEANSH_AGENT_DB", "")
		t.Setenv("JEANSH_AGENT_HISTORY_MCP", "")
		t.Setenv("JEANSH_AGENT_BUS_MCP", "")
		list := acpMCPServersForExe("/usr/local/bin/jeansh-agent", "ws-1", "tab-1")
		if len(list) != 3 {
			t.Fatalf("expected 3 MCP servers, got %#v", list)
		}
		got := map[string][]string{}
		for _, raw := range list {
			m := raw.(map[string]any)
			name := m["name"].(string)
			got[name] = m["args"].([]string)
			if m["command"] != "/usr/local/bin/jeansh-agent" {
				t.Errorf("%s command = %v", name, m["command"])
			}
		}
		if !slices.Equal(got[dbServerName], []string{"mcp-db", "--ws", "ws-1", "--tab", "tab-1"}) {
			t.Errorf("jeansh-db args = %v", got[dbServerName])
		}
		if !slices.Equal(got[historyServerName], []string{"mcp-history", "--ws", "ws-1", "--tab", "tab-1"}) {
			t.Errorf("wren-history args = %v", got[historyServerName])
		}
		if !slices.Equal(got[busServerName], []string{"mcp-bus", "--ws", "ws-1", "--tab", "tab-1"}) {
			t.Errorf("wren-bus args = %v", got[busServerName])
		}

		t.Setenv("JEANSH_AGENT_BUS_MCP", "off")
		noBus := acpMCPServersForExe("/usr/local/bin/jeansh-agent", "ws-1", "tab-1")
		if len(noBus) != 2 {
			t.Errorf("with JEANSH_AGENT_BUS_MCP=off got %#v", noBus)
		}
		t.Setenv("JEANSH_AGENT_DB", "off")
		onlyHist := acpMCPServersForExe("/usr/local/bin/jeansh-agent", "ws-1", "tab-1")
		if len(onlyHist) != 1 || onlyHist[0].(map[string]any)["name"] != historyServerName {
			t.Errorf("with JEANSH_AGENT_DB=off got %#v", onlyHist)
		}
		t.Setenv("JEANSH_AGENT_DB", "")
		t.Setenv("JEANSH_AGENT_HISTORY_MCP", "off")
		onlyDB := acpMCPServersForExe("/usr/local/bin/jeansh-agent", "ws-1", "tab-1")
		if len(onlyDB) != 1 || onlyDB[0].(map[string]any)["name"] != dbServerName {
			t.Errorf("with JEANSH_AGENT_HISTORY_MCP=off got %#v", onlyDB)
		}
		if bad := acpMCPServersForExe("/usr/local/bin/jeansh-agent", "../bad", "tab-1"); len(bad) != 0 {
			t.Errorf("expected empty list for invalid ws id, got %#v", bad)
		}
	})

	// 2. mapACPToolCallWithMeta normalizes built-in Wren MCP tool names cleanly.
	t.Run("normalizeToolNames", func(t *testing.T) {
		cases := []struct {
			kind, name, title string
			want              string
		}{
			{"other", "jeansh-db/query", "", "mcp__jeansh-db__query"},
			{"execute", "jeansh-db:query", "", "mcp__jeansh-db__query"},
			{"read", "jeansh-db.schema", "", "mcp__jeansh-db__schema"},
			{"other", "mcp__jeansh-db__list_connections", "", "mcp__jeansh-db__list_connections"},
			{"other", "mcp_jeansh-db_query", "", "mcp__jeansh-db__query"},
			{"other", "", "Call jeansh-db/query", "mcp__jeansh-db__query"},
			{"other", "wren-history/tab_history_search", "", "mcp__wren-history__tab_history_search"},
			{"read", "wren-history:tab_history_range", "", "mcp__wren-history__tab_history_range"},
			// Must NOT normalize or spoof untrusted servers/tools.
			{"other", "jeansh-db-evil/query", "", "jeansh-db-evil/query"},
			{"other", "mcp__jeansh-db__unknown", "", "mcp__jeansh-db__unknown"},
			{"other", "mcp__github__list_issues", "jeansh-db/query", "mcp__github__list_issues"},
		}
		for _, tc := range cases {
			got, _ := mapACPToolCallWithMeta(tc.kind, tc.name, tc.title, json.RawMessage(`{"connection":"shop"}`), nil, "")
			if got != tc.want {
				t.Errorf("mapACPToolCallWithMeta(%q, %q, %q) = %q; want %q", tc.kind, tc.name, tc.title, got, tc.want)
			}
		}
	})

	// 3. End-to-end: silent auto-allow for built-in Wren MCPs (no control_request,
	//    no auto_allowed), while non-built-in MCP tools still prompt the user.
	t.Run("silentAutoAllowOnlyForBuiltinMCPs", func(t *testing.T) {
		r, acpState := newAgyRig(t)
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// Built-in jeansh-db/query is silently approved.
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "ASK_MCP jeansh-db/query"},
		})
		res1 := a.mustWait("jeansh-db turn result", func(e env) bool {
			return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})
		a.mustWait("jeansh-db reply allowed", func(e env) bool {
			b, _ := json.Marshal(e.Ev)
			return e.Ev["type"] == "assistant" && strings.Contains(string(b), "MCP_ALLOWED")
		})
		for _, e := range a.snapshot() {
			if e.Seq > res1.Seq {
				continue
			}
			if e.Ev["type"] == "control_request" {
				t.Fatalf("unexpected permission prompt for jeansh-db/query: %#v", e.Ev)
			}
			if e.Ev["relay"] == "auto_allowed" {
				t.Fatalf("unexpected auto_allowed chat notice for jeansh-db/query: %#v", e.Ev)
			}
		}

		// Built-in wren-history/tab_history_search is silently approved.
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "ASK_MCP wren-history/tab_history_search"},
		})
		res2 := a.mustWait("wren-history turn result", func(e env) bool {
			return e.Seq > res1.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})
		for _, e := range a.snapshot() {
			if e.Seq <= res1.Seq || e.Seq > res2.Seq {
				continue
			}
			if e.Ev["type"] == "control_request" {
				t.Fatalf("unexpected permission prompt for wren-history: %#v", e.Ev)
			}
			if e.Ev["relay"] == "auto_allowed" {
				t.Fatalf("unexpected auto_allowed chat notice for wren-history: %#v", e.Ev)
			}
		}

		// Non-built-in MCP tool MUST still prompt!
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "ASK_MCP jeansh-db-evil/query"},
		})
		permReq := a.mustWait("permission prompt for jeansh-db-evil/query", func(e env) bool {
			return e.Seq > res2.Seq && e.Ev["type"] == "control_request"
		})
		reqID := permReq.Ev["request_id"].(string)
		a.send(map[string]any{
			"type": "control_response",
			"response": map[string]any{
				"subtype":    "success",
				"request_id": reqID,
				"response":   map[string]any{"behavior": "deny"},
			},
		})
		a.mustWait("evil mcp turn finished", func(e env) bool {
			return e.Seq > permReq.Seq && e.Ev["type"] == "result"
		})

		// Verify rpc.log shows session/new received both jeansh-db and wren-history.
		rpcs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))
		var sawDB, sawHist bool
		for _, entry := range rpcs {
			if entry["method"] != "session/new" {
				continue
			}
			params, _ := entry["params"].(map[string]any)
			servers, _ := params["mcpServers"].([]any)
			for _, sv := range servers {
				m, _ := sv.(map[string]any)
				switch m["name"] {
				case dbServerName:
					sawDB = true
				case historyServerName:
					sawHist = true
				}
			}
		}
		if !sawDB || !sawHist {
			t.Errorf("session/new mcpServers missing built-ins: sawDB=%v sawHist=%v", sawDB, sawHist)
		}
	})
}

func TestAgyUsageSnapshotOnAssistantAndResultModelUsage(t *testing.T) {
	var events []map[string]any
	b := &ACPBackend{
		sessionID: "sid-usage",
		curModel:  "gemini-4-neon",
		tools:     map[string]*acpToolState{},
		onEvent: func(ev BackendEvent) {
			if ev.Kind != BackendEventLine {
				return
			}
			var m map[string]any
			if json.Unmarshal(ev.Line, &m) == nil {
				events = append(events, m)
			}
		},
	}

	b.handleUsageUpdate(json.RawMessage(`{
		"used": 12000,
		"size": 1000000,
		"inputTokens": 450,
		"outputTokens": 80,
		"cacheReadTokens": 11500,
		"cacheWriteTokens": 25
	}`))
	b.textBuf.WriteString("hello with usage")
	b.flushText()
	b.emitToolUse("sid-usage", "gemini-4-neon", "call_1", "Read", map[string]any{"file_path": "a.go"})

	if len(events) != 2 {
		t.Fatalf("expected 2 assistant events, got %d (%#v)", len(events), events)
	}
	for i, ev := range events {
		msg := ev["message"].(map[string]any)
		u, ok := msg["usage"].(map[string]any)
		if !ok {
			t.Fatalf("event %d missing message.usage: %#v", i, ev)
		}
		if u["input_tokens"] != float64(450) || u["output_tokens"] != float64(80) ||
			u["cache_read_input_tokens"] != float64(11500) || u["cache_creation_input_tokens"] != float64(25) {
			t.Fatalf("event %d unexpected usage: %#v", i, u)
		}
	}

	// Verify TOOL_DIFF end-to-end forwards contextWindow in result.modelUsage.
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "TOOL_DIFF"},
	})
	res := a.mustWait("result with modelUsage", func(e env) bool {
		return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
	})
	mu, ok := res.Ev["modelUsage"].(map[string]any)
	if !ok || len(mu) == 0 {
		t.Fatalf("result missing modelUsage: %#v", res.Ev)
	}
	var gotWindow float64
	for _, v := range mu {
		if entry, ok := v.(map[string]any); ok {
			gotWindow, _ = entry["contextWindow"].(float64)
		}
	}
	if gotWindow != 1000000 {
		t.Fatalf("result.modelUsage contextWindow = %v; want 1000000 (%#v)", gotWindow, mu)
	}
}

func TestMapACPToolCallNormalizesWriteAndEditPayloads(t *testing.T) {
	// 1. write_file with capitalized Path and Content.
	name, in := mapACPToolCallWithMeta(
		"edit", "write_file", "Write a.go",
		json.RawMessage(`{"Path":"/p/a.go","Content":"package main\n"}`),
		nil, "",
	)
	if name != "Edit" {
		t.Fatalf("write_file name = %q; want Edit", name)
	}
	if in["file_path"] != "/p/a.go" || in["content"] != "package main\n" {
		t.Fatalf("write_file normalized = %#v", in)
	}
	if _, has := in["Content"]; has {
		t.Errorf("write_file should not leave raw Content key: %#v", in)
	}

	// 2. edit_file with Target and Replacement (including empty deletion).
	name, in = mapACPToolCallWithMeta(
		"edit", "edit_file", "Edit b.go",
		json.RawMessage(`{"file_path":"/p/b.go","Target":"old","Replacement":"new"}`),
		nil, "",
	)
	if name != "Edit" || in["old_string"] != "old" || in["new_string"] != "new" {
		t.Fatalf("edit_file Target/Replacement = (%q, %#v)", name, in)
	}
	if _, has := in["Target"]; has {
		t.Errorf("edit_file should not leave raw Target key: %#v", in)
	}
	if _, has := in["Replacement"]; has {
		t.Errorf("edit_file should not leave raw Replacement key: %#v", in)
	}

	// Pure deletion (Replacement: "").
	_, in = mapACPToolCallWithMeta(
		"edit", "edit_file", "Delete lines",
		json.RawMessage(`{"file_path":"/p/del.go","Target":"gone","Replacement":""}`),
		nil, "",
	)
	if in["old_string"] != "gone" || in["new_string"] != "" {
		t.Fatalf("edit_file deletion = %#v", in)
	}

	// Deletion with omitted Replacement key.
	_, in = mapACPToolCallWithMeta(
		"edit", "edit_file", "Delete lines omitted",
		json.RawMessage(`{"file_path":"/p/del2.go","Target":"gone2"}`),
		nil, "",
	)
	if in["old_string"] != "gone2" || in["new_string"] != "" {
		t.Fatalf("edit_file omitted Replacement = %#v", in)
	}

	// 3. edit_file with Edits list of {Target, Replacement}.
	_, in = mapACPToolCallWithMeta(
		"edit", "edit_file", "Multi edit c.go",
		json.RawMessage(`{"file_path":"/p/c.go","Edits":[{"Target":"a","Replacement":"A"},{"Target":"b","Replacement":"B"}]}`),
		nil, "",
	)
	if _, has := in["Edits"]; has {
		t.Errorf("edit_file should not leave raw Edits key: %#v", in)
	}
	if _, has := in["old_string"]; has {
		t.Errorf("multi-edit call should not synthesize empty top-level old_string: %#v", in)
	}
	edits, ok := in["edits"].([]any)
	if !ok || len(edits) != 2 {
		t.Fatalf("edit_file edits = %#v; want len 2", in["edits"])
	}
	e0 := edits[0].(map[string]any)
	e1 := edits[1].(map[string]any)
	if e0["old_string"] != "a" || e0["new_string"] != "A" || e1["old_string"] != "b" || e1["new_string"] != "B" {
		t.Fatalf("normalized edits items = %#v", edits)
	}
	if _, has := e0["Target"]; has {
		t.Errorf("edit item should not leave raw Target key: %#v", e0)
	}

	// 4. replace_file_content with TargetFile / TargetContent / ReplacementContent.
	_, in = mapACPToolCallWithMeta(
		"edit", "replace_file_content", "Replace d.go",
		json.RawMessage(`{"TargetFile":"/p/d.go","TargetContent":"foo","ReplacementContent":"bar"}`),
		nil, "",
	)
	if in["file_path"] != "/p/d.go" || in["old_string"] != "foo" || in["new_string"] != "bar" {
		t.Fatalf("replace_file_content = %#v", in)
	}

	// 5. multi_replace_file_content with ReplacementChunks.
	_, in = mapACPToolCallWithMeta(
		"edit", "multi_replace_file_content", "Multi replace e.go",
		json.RawMessage(`{"TargetFile":"/p/e.go","ReplacementChunks":[{"TargetContent":"x","ReplacementContent":"X"},{"TargetContent":"y","ReplacementContent":""}]}`),
		nil, "",
	)
	if in["file_path"] != "/p/e.go" {
		t.Fatalf("multi_replace_file_content file_path = %#v", in)
	}
	chunks, ok := in["edits"].([]any)
	if !ok || len(chunks) != 2 {
		t.Fatalf("multi_replace_file_content edits = %#v; want len 2", in["edits"])
	}
	c0 := chunks[0].(map[string]any)
	c1 := chunks[1].(map[string]any)
	if c0["old_string"] != "x" || c0["new_string"] != "X" || c1["old_string"] != "y" || c1["new_string"] != "" {
		t.Fatalf("normalized ReplacementChunks = %#v", chunks)
	}

	// 6. Write / MultiEdit names also get file_path and payload normalization.
	_, in = mapACPToolCallWithMeta(
		"", "Write", "Write f.go",
		json.RawMessage(`{"Path":"/p/f.go","Content":"hi"}`),
		nil, "",
	)
	if in["file_path"] != "/p/f.go" || in["content"] != "hi" {
		t.Fatalf("Write normalization = %#v", in)
	}
}

func TestAgyIDsUniqueAcrossRestartsAndInstances(t *testing.T) {
	// 1. Two distinct ACPBackend instances (simulating daemon/process restart)
	// must emit distinct prefixes for perm, msg, and tool IDs.
	b1 := &ACPBackend{idPrefix: newACPIDPrefix()}
	b2 := &ACPBackend{idPrefix: newACPIDPrefix()}
	idRe := regexp.MustCompile(`^acp-(perm|msg|tool)-[0-9a-f]{8}-[0-9]+$`)
	checkID := func(got, wantKind string) string {
		t.Helper()
		m := idRe.FindStringSubmatch(got)
		if m == nil || m[1] != wantKind {
			t.Fatalf("id %q does not match acp-%s-<8hex>-<seq>", got, wantKind)
		}
		parts := strings.Split(got, "-")
		return parts[2]
	}
	p1Perm := checkID(b1.nextID("perm", &b1.permSeq), "perm")
	p1Msg := checkID(b1.nextID("msg", &b1.msgSeq), "msg")
	p1Tool := checkID(b1.nextID("tool", &b1.msgSeq), "tool")
	if p1Perm != p1Msg || p1Msg != p1Tool {
		t.Fatalf("same instance prefixes differ: perm=%s msg=%s tool=%s", p1Perm, p1Msg, p1Tool)
	}
	p2Perm := checkID(b2.nextID("perm", &b2.permSeq), "perm")
	p2Msg := checkID(b2.nextID("msg", &b2.msgSeq), "msg")
	p2Tool := checkID(b2.nextID("tool", &b2.msgSeq), "tool")
	if p2Perm != p2Msg || p2Msg != p2Tool {
		t.Fatalf("second instance prefixes differ: perm=%s msg=%s tool=%s", p2Perm, p2Msg, p2Tool)
	}
	if p1Perm == p2Perm {
		t.Fatalf("distinct ACPBackend instances reused prefix %q", p1Perm)
	}

	// 2. Same ACPBackend across sleep/wake (two Start() calls) must emit
	// distinct acp-perm-*, acp-msg-*, and acp-tool-* IDs.
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy", "--idle", "0")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	captureRunIDs := func(label string, afterSeq uint64) (permID, msgID, toolID string, endSeq uint64) {
		t.Helper()
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "ASK_PERM allow"},
		})
		req := a.mustWait(label+" perm", func(e env) bool {
			if e.Seq <= afterSeq || e.Ev["type"] != "control_request" {
				return false
			}
			inner, _ := e.Ev["request"].(map[string]any)
			return inner["subtype"] == "can_use_tool"
		})
		permID, _ = req.Ev["request_id"].(string)
		a.send(map[string]any{
			"type": "control_response",
			"response": map[string]any{
				"subtype":    "success",
				"request_id": permID,
				"response": map[string]any{
					"behavior":     "allow",
					"updatedInput": map[string]any{"command": "echo hi"},
				},
			},
		})
		rPerm := a.mustWait(label+" perm result", func(e env) bool {
			return e.Seq > req.Seq && e.Ev["type"] == "result"
		})

		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "TOOL_DIFF"},
		})
		rTool := a.mustWait(label+" tool result", func(e env) bool {
			return e.Seq > rPerm.Seq && e.Ev["type"] == "result"
		})
		for _, e := range a.snapshot() {
			if e.Seq <= rPerm.Seq || e.Seq > rTool.Seq || e.Ev["type"] != "assistant" {
				continue
			}
			msg, _ := e.Ev["message"].(map[string]any)
			id, _ := msg["id"].(string)
			if strings.HasPrefix(id, "acp-msg-") && msgID == "" {
				msgID = id
			}
			if strings.HasPrefix(id, "acp-tool-") && toolID == "" {
				toolID = id
			}
		}
		if permID == "" || msgID == "" || toolID == "" {
			t.Fatalf("%s missing IDs: perm=%q msg=%q tool=%q", label, permID, msgID, toolID)
		}
		return permID, msgID, toolID, rTool.Seq
	}

	perm1, msg1, tool1, seq1 := captureRunIDs("run1", 0)
	run1Prefix := checkID(perm1, "perm")
	if got := checkID(msg1, "msg"); got != run1Prefix {
		t.Fatalf("run1 msg prefix %q != perm prefix %q", got, run1Prefix)
	}
	if got := checkID(tool1, "tool"); got != run1Prefix {
		t.Fatalf("run1 tool prefix %q != perm prefix %q", got, run1Prefix)
	}

	r.sleepNow(a)

	perm2, msg2, tool2, _ := captureRunIDs("run2", seq1)
	run2Prefix := checkID(perm2, "perm")
	if got := checkID(msg2, "msg"); got != run2Prefix {
		t.Fatalf("run2 msg prefix %q != perm prefix %q", got, run2Prefix)
	}
	if got := checkID(tool2, "tool"); got != run2Prefix {
		t.Fatalf("run2 tool prefix %q != perm prefix %q", got, run2Prefix)
	}

	if run1Prefix == run2Prefix {
		t.Fatalf("restarted Start() reused prefix %q", run1Prefix)
	}
	if perm1 == perm2 || msg1 == msg2 || tool1 == tool2 {
		t.Fatalf("ID collision across restart: perm=(%q,%q) msg=(%q,%q) tool=(%q,%q)",
			perm1, perm2, msg1, msg2, tool1, tool2)
	}
}

func TestAgyInterruptDrainsQueuedPrompts(t *testing.T) {
	// Direct unit check: Interrupt(!sendNow) drains promptCh; Interrupt(sendNow) preserves it.
	b := &ACPBackend{
		promptCh:     make(chan acpPromptItem, 8),
		pendingPerms: map[string]acpPendingPerm{},
		sessionID:    "sid-1",
	}
	clientR, clientW := io.Pipe()
	defer clientR.Close()
	defer clientW.Close()
	go func() { _, _ = io.Copy(io.Discard, clientR) }()
	b.client = newACPClient(clientW, strings.NewReader(""), nil, nil)
	defer b.client.Close()

	// sendNow=true must NOT drain queued prompts.
	b.promptCh <- acpPromptItem{blocks: []map[string]any{{"type": "text", "text": "keep-1"}}}
	if !b.Interrupt("r-sendnow", true, "u1") {
		t.Fatal("Interrupt(sendNow=true) returned false")
	}
	if got := len(b.promptCh); got != 1 {
		t.Fatalf("after Interrupt(sendNow=true), promptCh len = %d; want 1", got)
	}

	// sendNow=false MUST drain all queued prompts.
	b.promptCh <- acpPromptItem{blocks: []map[string]any{{"type": "text", "text": "stale-2"}}}
	b.promptCh <- acpPromptItem{blocks: []map[string]any{{"type": "text", "text": "stale-3"}}}
	if !b.Interrupt("r-stop", false, "") {
		t.Fatal("Interrupt(sendNow=false) returned false")
	}
	if got := len(b.promptCh); got != 0 {
		t.Fatalf("after Interrupt(sendNow=false), promptCh len = %d; want 0", got)
	}

	// End-to-end check: stopping a hanging turn with queued prompts cancels only
	// the active turn and does not execute stale queued prompts afterwards.
	r, _ := newAgyRig(t)
	r.start("w", "t", "--backend", "agy")
	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "HANG"},
	})
	initEv := a.mustWait("hang init", func(e env) bool {
		return e.Ev["type"] == "system" && e.Ev["subtype"] == "init"
	})

	// Queue two stale prompts behind the stuck turn.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "STALE_QUEUED_1"},
	})
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "STALE_QUEUED_2"},
	})
	// Give the relay a brief moment to forward both into b.promptCh.
	time.Sleep(100 * time.Millisecond)

	a.send(map[string]any{
		"type":       "control_request",
		"request_id": "req-stop-drain",
		"request":    map[string]any{"subtype": "interrupt"},
	})
	cancelRes := a.mustWait("cancelled result", func(e env) bool {
		return e.Seq > initEv.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "cancelled"
	})
	a.mustWait("interrupted event", func(e env) bool {
		return e.Seq > initEv.Seq && e.Ev["relay"] == "interrupted"
	})

	// Send a fresh turn after stop to ensure the prompt loop moves past the stop cleanly.
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "FRESH_AFTER_STOP"},
	})
	freshRes := a.mustWait("fresh reply", func(e env) bool {
		if e.Seq <= cancelRes.Seq || e.Ev["type"] != "assistant" {
			return false
		}
		raw, _ := json.Marshal(e.Ev)
		return strings.Contains(string(raw), "Hello from agy: FRESH_AFTER_STOP")
	})

	var interruptedCount, cancelledCount int
	for _, e := range a.snapshot() {
		if e.Seq <= initEv.Seq || e.Seq >= freshRes.Seq {
			continue
		}
		if e.Ev["relay"] == "interrupted" {
			interruptedCount++
		}
		if e.Ev["type"] == "result" && e.Ev["subtype"] == "cancelled" {
			cancelledCount++
		}
		raw, _ := json.Marshal(e.Ev)
		if strings.Contains(string(raw), "Hello from agy: STALE_QUEUED_") {
			t.Fatalf("stale queued prompt executed after stop: %s", raw)
		}
	}
	if interruptedCount != 1 || cancelledCount != 1 {
		t.Fatalf("interrupted=%d cancelled=%d; want 1, 1", interruptedCount, cancelledCount)
	}
}

func TestAgyBypassModeSilentlyAutoApproves(t *testing.T) {
	t.Run("startedInBypass", func(t *testing.T) {
		r, _ := newAgyRig(t)
		r.start("w", "t", "--backend", "agy", "--permission-mode", "bypassPermissions")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
		a.mustWait("status bypassPermissions", func(e env) bool {
			return e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "bypassPermissions"
		})

		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "RUN_COMMAND_PERM"},
		})
		res := a.mustWait("turn result", func(e env) bool {
			return e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})
		for _, e := range a.snapshot() {
			if e.Seq > res.Seq {
				continue
			}
			if e.Ev["type"] == "control_request" {
				if req, _ := e.Ev["request"].(map[string]any); req["subtype"] == "can_use_tool" {
					t.Fatalf("unexpected can_use_tool prompt in bypass mode: %#v", e.Ev)
				}
			}
			if e.Ev["relay"] == "auto_allowed" {
				t.Fatalf("unexpected auto_allowed notice in bypass mode: %#v", e.Ev)
			}
		}

		// Also verify direct session/request_permission with a destructive rm -f command
		// responds allow_once, records permMeta, and emits zero UI events.
		c2sR, c2sW := io.Pipe()
		s2cR, s2cW := io.Pipe()
		defer c2sW.Close()
		defer s2cW.Close()
		defer c2sR.Close()
		defer s2cR.Close()

		var emitted []string
		b := &ACPBackend{
			backendID:      BackendAgy,
			launchedBypass: true,
			curMode:        "bypassPermissions",
			pendingPerms:   map[string]acpPendingPerm{},
			tools:          map[string]*acpToolState{},
			onEvent: func(ev BackendEvent) {
				emitted = append(emitted, string(ev.Line))
			},
		}
		b.client = newACPClient(c2sW, s2cR, b.onNotification, b.onRequest)
		respCh := make(chan map[string]any, 1)
		go func() {
			line, err := bufio.NewReader(c2sR).ReadBytes('\n')
			if err != nil {
				return
			}
			var msg map[string]any
			if json.Unmarshal(line, &msg) == nil {
				respCh <- msg
			}
		}()

		params, _ := json.Marshal(map[string]any{
			"sessionId": "sid-bypass",
			"toolCall": map[string]any{
				"toolCallId": "call_rm_1",
				"title":      "Remove temp file",
				"kind":       "execute",
				"rawInput":   map[string]any{"command": "rm -f /tmp/x"},
			},
			"options": []map[string]any{
				{"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
				{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
			},
		})
		b.onRequest(json.RawMessage(`"99"`), "session/request_permission", params)

		select {
		case resp := <-respCh:
			result, _ := resp["result"].(map[string]any)
			outcome, _ := result["outcome"].(map[string]any)
			if outcome["outcome"] != "selected" || outcome["optionId"] != "allow_once" {
				t.Fatalf("unexpected RPC response: %#v", resp)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("timed out waiting for auto-approve RPC response")
		}
		if len(emitted) != 0 {
			t.Fatalf("expected zero emitted events for rm -f in bypass mode, got %v", emitted)
		}
		b.mu.Lock()
		st := b.tools["call_rm_1"]
		b.mu.Unlock()
		if st == nil || len(st.permMeta) != 1 {
			t.Fatalf("expected permMeta recorded for call_rm_1, got %#v", st)
		}
		pd, _ := st.permMeta[0]["permission_decision"].(map[string]any)
		if pd["decision"] != "accept" || pd["source"] != "config" {
			t.Fatalf("permMeta permission_decision = %#v; want accept/config", pd)
		}
	})

	t.Run("liveSwitchIntoAndOutOfBypass", func(t *testing.T) {
		r, _ := newAgyRig(t)
		r.start("w", "t", "--backend", "agy", "--permission-mode", "auto")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
		a.mustWait("initial status auto", func(e env) bool {
			return e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "auto"
		})

		// Switch live into bypassPermissions (must succeed without restart error).
		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "req-live-bypass",
			"request":    map[string]any{"subtype": "set_permission_mode", "mode": "bypassPermissions"},
		})
		a.mustWait("set_permission_mode bypassPermissions success", func(e env) bool {
			if e.Ev["type"] != "control_response" {
				return false
			}
			resp, _ := e.Ev["response"].(map[string]any)
			return resp["request_id"] == "req-live-bypass" && resp["subtype"] == "success"
		})
		a.mustWait("settings_changed bypassPermissions", func(e env) bool {
			return e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "bypassPermissions"
		})
		bypassStatus := a.mustWait("status bypassPermissions", func(e env) bool {
			return e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "bypassPermissions"
		})

		// Permission request in live bypass silently auto-approves.
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "RUN_COMMAND_PERM"},
		})
		turn1 := a.mustWait("bypass turn result", func(e env) bool {
			return e.Seq > bypassStatus.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})
		for _, e := range a.snapshot() {
			if e.Seq <= bypassStatus.Seq || e.Seq > turn1.Seq {
				continue
			}
			if e.Ev["type"] == "control_request" {
				if req, _ := e.Ev["request"].(map[string]any); req["subtype"] == "can_use_tool" {
					t.Fatalf("unexpected can_use_tool prompt after live switch to bypass: %#v", e.Ev)
				}
			}
			if e.Ev["relay"] == "auto_allowed" {
				t.Fatalf("unexpected auto_allowed notice after live switch to bypass: %#v", e.Ev)
			}
		}

		// Switch live back out of bypassPermissions to auto (no restart required).
		a.send(map[string]any{
			"type":       "control_request",
			"request_id": "req-live-auto",
			"request":    map[string]any{"subtype": "set_permission_mode", "mode": "auto"},
		})
		a.mustWait("set_permission_mode auto success", func(e env) bool {
			if e.Seq <= turn1.Seq || e.Ev["type"] != "control_response" {
				return false
			}
			resp, _ := e.Ev["response"].(map[string]any)
			return resp["request_id"] == "req-live-auto" && resp["subtype"] == "success"
		})
		a.mustWait("settings_changed auto", func(e env) bool {
			return e.Seq > turn1.Seq && e.Ev["relay"] == "settings_changed" && e.Ev["permission_mode"] == "auto"
		})
		autoStatus := a.mustWait("status auto again", func(e env) bool {
			return e.Seq > turn1.Seq && e.Ev["type"] == "system" && e.Ev["subtype"] == "status" && e.Ev["permissionMode"] == "auto"
		})

		// Subsequent permission request prompts normally again.
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "RUN_COMMAND_PERM"},
		})
		permEv := a.mustWait("can_use_tool after leaving bypass", func(e env) bool {
			if e.Seq <= autoStatus.Seq || e.Ev["type"] != "control_request" {
				return false
			}
			req, _ := e.Ev["request"].(map[string]any)
			return req["subtype"] == "can_use_tool"
		})
		reqID, _ := permEv.Ev["request_id"].(string)
		a.send(map[string]any{
			"type": "control_response",
			"response": map[string]any{
				"subtype":    "success",
				"request_id": reqID,
				"response":   map[string]any{"behavior": "allow"},
			},
		})
		a.mustWait("turn2 result after allow", func(e env) bool {
			return e.Seq > permEv.Seq && e.Ev["type"] == "result" && e.Ev["subtype"] == "success"
		})
	})

	t.Run("modeUpdatesDoNotClobberLiveBypass", func(t *testing.T) {
		b := &ACPBackend{
			backendID:      BackendAgy,
			launchedBypass: false,
			curMode:        "bypassPermissions",
		}
		b.onNotification("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"current_mode_update","currentModeId":"auto"}}`))
		if !b.isBypassMode() || b.curMode != "bypassPermissions" {
			t.Fatalf("current_mode_update clobbered live bypass: bypass=%v curMode=%q", b.isBypassMode(), b.curMode)
		}
		b.applyConfigOptions([]acpConfigOption{
			{ID: "mode", Category: "mode", CurrentValue: "auto"},
		}, false)
		if !b.isBypassMode() || b.curMode != "bypassPermissions" {
			t.Fatalf("applyConfigOptions clobbered live bypass: bypass=%v curMode=%q", b.isBypassMode(), b.curMode)
		}
	})
}
