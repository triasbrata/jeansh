package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

func isolateStateEnv(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	t.Setenv("HOME", root)
	t.Setenv("XDG_STATE_HOME", filepath.Join(root, "state"))
	t.Setenv("LOCALAPPDATA", filepath.Join(root, "localappdata"))
	t.Setenv("APPDATA", filepath.Join(root, "appdata"))
	t.Setenv("USERPROFILE", root)
	return root
}

func saveTestOpenAIProvider(t *testing.T, id, name, baseURL, apiKey, defaultModel string) {
	t.Helper()
	profiles, err := readProviderProfiles()
	if err != nil {
		t.Fatalf("readProviderProfiles: %v", err)
	}
	secrets, err := readProviderSecrets()
	if err != nil {
		t.Fatalf("readProviderSecrets: %v", err)
	}
	p := ProviderProfile{
		ID:           id,
		Name:         name,
		BaseURL:      baseURL,
		DefaultModel: defaultModel,
		Kind:         ProviderKindOpenAIHTTP,
	}
	replaced := false
	for i := range profiles {
		if profiles[i].ID == id {
			profiles[i] = p
			replaced = true
			break
		}
	}
	if !replaced {
		profiles = append(profiles, p)
	}
	if apiKey != "" {
		secrets[id] = apiKey
	} else {
		delete(secrets, id)
	}
	if err := writeProviderSecrets(secrets); err != nil {
		t.Fatalf("writeProviderSecrets: %v", err)
	}
	if err := writeProviderProfiles(profiles); err != nil {
		t.Fatalf("writeProviderProfiles: %v", err)
	}
}

func newTestHTTPServer(t *testing.T, backendID, cwd, permMode, model string) *server {
	t.Helper()
	dir := t.TempDir()
	s := &server{
		dir:       dir,
		clients:   map[*client]struct{}{},
		pending:   map[string]bool{},
		dbAsks:    map[string]bool{},
		readBacks: map[string]string{},
		reqs:      map[string]settingReq{},
		maxLog:    defaultLogMax,
		state:     "running",
		meta: &meta{
			Ws:        "w1",
			Tab:       "t1",
			Backend:   backendID,
			SessionID: uuidV4(),
			Cwd:       cwd,
			Model:     model,
			PermMode:  permMode,
		},
	}
	if err := s.openLog(); err != nil {
		t.Fatalf("openLog: %v", err)
	}
	t.Cleanup(func() {
		if s.logF != nil {
			_ = s.logF.Close()
		}
	})
	return s
}

func TestOpenAIEndpointURL(t *testing.T) {
	cases := []struct {
		base, suffix, want string
	}{
		{"https://api.openai.com", "/chat/completions", "https://api.openai.com/v1/chat/completions"},
		{"https://api.openai.com/", "/chat/completions", "https://api.openai.com/v1/chat/completions"},
		{"https://api.openai.com/v1", "/chat/completions", "https://api.openai.com/v1/chat/completions"},
		{"https://api.openai.com/v1/", "/models", "https://api.openai.com/v1/models"},
		{"http://127.0.0.1:11434", "/models", "http://127.0.0.1:11434/v1/models"},
		{"https://openrouter.ai/api/v1", "/chat/completions", "https://openrouter.ai/api/v1/chat/completions"},
	}
	for _, tc := range cases {
		if got := openAIEndpointURL(tc.base, tc.suffix); got != tc.want {
			t.Errorf("openAIEndpointURL(%q, %q) = %q, want %q", tc.base, tc.suffix, got, tc.want)
		}
	}
}

func TestHTTPBackendStreamingAndModelsCatalog(t *testing.T) {
	isolateStateEnv(t)
	secretKey := "sk-openai-test-secret-do-not-leak"

	var authHeader string
	var gotModel string
	var mu sync.Mutex

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		authHeader = r.Header.Get("Authorization")
		mu.Unlock()
		switch r.URL.Path {
		case "/v1/models":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"data":[{"id":"gpt-4o"},{"id":"gpt-4o-mini"}]}`))
		case "/v1/chat/completions":
			var req struct {
				Model  string `json:"model"`
				Stream bool   `json:"stream"`
			}
			_ = json.NewDecoder(r.Body).Decode(&req)
			mu.Lock()
			gotModel = req.Model
			mu.Unlock()
			w.Header().Set("Content-Type", "text/event-stream")
			fl, _ := w.(http.Flusher)
			chunks := []string{
				`{"choices":[{"delta":{"content":"Hello "}}]}`,
				`{"choices":[{"delta":{"content":"from HTTP!"}}]}`,
				`{"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":5,"total_tokens":17}}`,
			}
			for _, c := range chunks {
				fmt.Fprintf(w, "data: %s\n\n", c)
				if fl != nil {
					fl.Flush()
				}
			}
			fmt.Fprint(w, "data: [DONE]\n\n")
			if fl != nil {
				fl.Flush()
			}
		default:
			http.NotFound(w, r)
		}
	}))
	defer ts.Close()

	saveTestOpenAIProvider(t, "local-oai", "Local OpenAI", ts.URL, secretKey, "gpt-4o-mini")

	// Verify probeBackends reports openai-http:local-oai as available without any CLI.
	backends := probeBackends()
	found := false
	for _, b := range backends {
		if b.ID == "openai-http:local-oai" {
			found = true
			if !b.Available {
				t.Errorf("expected openai-http:local-oai to be available")
			}
			if b.Kind != ProviderKindOpenAIHTTP {
				t.Errorf("kind = %q, want %q", b.Kind, ProviderKindOpenAIHTTP)
			}
		}
	}
	if !found {
		t.Fatalf("openai-http:local-oai missing from probeBackends(): %+v", backends)
	}

	cwd := t.TempDir()
	s := newTestHTTPServer(t, "openai-http:local-oai", cwd, "default", "")
	events := make(chan BackendEvent, 64)
	be, err := newBackend("openai-http:local-oai", s, s.meta, nil, func(ev BackendEvent) {
		events <- ev
		s.onBackendEvent(ev)
	})
	if err != nil {
		t.Fatalf("newBackend: %v", err)
	}
	s.backend = be

	if err := be.Start(false); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer func() {
		_ = be.Close()
		<-be.Done()
	}()

	// Models catalog should have been populated from /v1/models.
	s.mu.Lock()
	models := append([]claudeModel(nil), s.info.Models...)
	s.mu.Unlock()
	if len(models) != 2 {
		t.Fatalf("expected 2 models in catalog, got %+v", models)
	}

	userLine := []byte(`{"type":"user","uuid":"11111111-1111-4111-8111-111111111111","message":{"role":"user","content":"Say hello"}}`)
	if !be.SendUser(userLine) {
		t.Fatalf("SendUser returned false")
	}

	var gotText string
	var gotResult bool
	deadline := time.After(5 * time.Second)
	for !gotResult {
		select {
		case ev := <-events:
			if ev.Kind != BackendEventLine {
				continue
			}
			var m map[string]any
			if json.Unmarshal(ev.Line, &m) != nil {
				continue
			}
			if m["type"] == "assistant" {
				if msg, ok := m["message"].(map[string]any); ok {
					if content, ok := msg["content"].([]any); ok {
						for _, blk := range content {
							if bm, ok := blk.(map[string]any); ok && bm["type"] == "text" {
								gotText, _ = bm["text"].(string)
							}
						}
					}
				}
			}
			if m["type"] == "result" && m["subtype"] == "success" {
				gotResult = true
			}
		case <-deadline:
			t.Fatal("timed out waiting for streaming result")
		}
	}

	if gotText != "Hello from HTTP!" {
		t.Errorf("assistant text = %q, want %q", gotText, "Hello from HTTP!")
	}
	mu.Lock()
	if authHeader != "Bearer "+secretKey {
		t.Errorf("Authorization = %q, want Bearer <key>", authHeader)
	}
	if gotModel != "gpt-4o-mini" {
		t.Errorf("model = %q, want gpt-4o-mini", gotModel)
	}
	mu.Unlock()

	// Verify /v1/models fallback when endpoint fails and API key is empty (Ollama).
	tsFail := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "" {
			t.Errorf("unexpected Authorization header when API key is empty: %q", r.Header.Get("Authorization"))
		}
		http.Error(w, "not supported", http.StatusNotFound)
	}))
	defer tsFail.Close()

	fallbackModels := fetchOpenAIModels(t.Context(), tsFail.Client(), tsFail.URL, "", "llama3.2")
	if len(fallbackModels) != 1 || fallbackModels[0].Value != "llama3.2" {
		t.Fatalf("fallback models = %+v, want [llama3.2]", fallbackModels)
	}
}

func TestHTTPBackendToolLoopAndPermissionGate(t *testing.T) {
	isolateStateEnv(t)
	cwd := t.TempDir()

	var step int
	var stepMu sync.Mutex
	var sawDeniedToolOutput string
	var sawReadOutput string

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/models" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"data":[{"id":"test-model"}]}`))
			return
		}
		var req struct {
			Messages []oaiMessage `json:"messages"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)

		stepMu.Lock()
		step++
		cur := step
		stepMu.Unlock()

		w.Header().Set("Content-Type", "text/event-stream")
		writeSSE := func(chunk string) {
			fmt.Fprintf(w, "data: %s\n\n", chunk)
		}

		switch cur {
		case 1:
			// Step 1: call write_file (mutating -> requires permission in default mode).
			writeSSE(`{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_write","type":"function","function":{"name":"write_file","arguments":"{\"path\":\"hello.txt\","}}]}}]}`)
			writeSSE(`{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"content\":\"world 123\"}"}}]}}]}`)
			writeSSE(`{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}`)
		case 2:
			// Step 2: call read_file (read-only -> auto-allowed).
			writeSSE(`{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_read","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"hello.txt\"}"}}]}}]}`)
			writeSSE(`{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}`)
		case 3:
			for _, m := range req.Messages {
				if m.Role == "tool" && m.ToolCallID == "call_read" {
					sawReadOutput, _ = m.Content.(string)
				}
			}
			// Step 3: call run_command (shell -> requires permission, will be DENIED).
			writeSSE(`{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_cmd","type":"function","function":{"name":"run_command","arguments":"{\"command\":\"echo SHOULD_NOT_RUN > marker.txt\"}"}}]}}]}`)
			writeSSE(`{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}`)
		case 4:
			for _, m := range req.Messages {
				if m.Role == "tool" && m.ToolCallID == "call_cmd" {
					sawDeniedToolOutput, _ = m.Content.(string)
				}
			}
			writeSSE(`{"choices":[{"delta":{"content":"All done."},"finish_reason":"stop"}]}`)
		}
		fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer ts.Close()

	saveTestOpenAIProvider(t, "tool-oai", "Tool OAI", ts.URL, "", "test-model")
	s := newTestHTTPServer(t, "openai-http:tool-oai", cwd, "default", "test-model")
	events := make(chan BackendEvent, 128)
	be, err := newBackend("openai-http:tool-oai", s, s.meta, nil, func(ev BackendEvent) {
		events <- ev
		s.onBackendEvent(ev)
	})
	if err != nil {
		t.Fatalf("newBackend: %v", err)
	}
	s.backend = be

	if err := be.Start(false); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer func() {
		_ = be.Close()
		<-be.Done()
	}()

	be.SendUser([]byte(`{"type":"user","uuid":"22222222-2222-4222-8222-222222222222","message":{"role":"user","content":"Write, read, and run"}}`))

	permCount := 0
	toolMeta := map[string]map[string]any{}
	done := false
	deadline := time.After(10 * time.Second)
	for !done {
		select {
		case ev := <-events:
			if ev.Kind != BackendEventLine {
				continue
			}
			var m map[string]any
			if json.Unmarshal(ev.Line, &m) != nil {
				continue
			}
			if m["type"] == "user" {
				if rawMeta, ok := m["tool_result_meta"].([]any); ok {
					for _, item := range rawMeta {
						if entry, ok := item.(map[string]any); ok {
							if id, _ := entry["id"].(string); id != "" {
								toolMeta[id] = entry
							}
						}
					}
				}
			}
			if m["type"] == "control_request" {
				reqID, _ := m["request_id"].(string)
				reqObj, _ := m["request"].(map[string]any)
				if reqObj["subtype"] == "can_use_tool" {
					permCount++
					toolName, _ := reqObj["tool_name"].(string)
					switch toolName {
					case "write_file":
						ans, _ := json.Marshal(map[string]any{
							"type": "control_response",
							"response": map[string]any{
								"subtype":    "success",
								"request_id": reqID,
								"response":   map[string]any{"behavior": "allow"},
							},
						})
						if !be.AnswerPermission(ans) {
							t.Fatalf("AnswerPermission allow failed")
						}
					case "run_command":
						ans, _ := json.Marshal(map[string]any{
							"type": "control_response",
							"response": map[string]any{
								"subtype":    "success",
								"request_id": reqID,
								"response":   map[string]any{"behavior": "deny", "message": "Nope, blocked by user"},
							},
						})
						if !be.AnswerPermission(ans) {
							t.Fatalf("AnswerPermission deny failed")
						}
					default:
						t.Fatalf("unexpected permission request for tool %q", toolName)
					}
				}
			}
			if m["type"] == "result" && m["subtype"] == "success" {
				done = true
			}
		case <-deadline:
			t.Fatal("timed out waiting for tool loop")
		}
	}

	if permCount != 2 {
		t.Errorf("permCount = %d, want 2 (write_file + run_command, NOT read_file)", permCount)
	}
	if data, err := os.ReadFile(filepath.Join(cwd, "hello.txt")); err != nil || string(data) != "world 123" {
		t.Errorf("hello.txt = %q (err=%v), want %q", string(data), err, "world 123")
	}
	if sawReadOutput != "world 123" {
		t.Errorf("read_file output = %q, want %q", sawReadOutput, "world 123")
	}
	if _, err := os.Stat(filepath.Join(cwd, "marker.txt")); !os.IsNotExist(err) {
		t.Errorf("denied run_command should not have created marker.txt")
	}
	if !strings.Contains(sawDeniedToolOutput, "Nope, blocked by user") {
		t.Errorf("denied tool output = %q, want denial reason", sawDeniedToolOutput)
	}
	// Verify authoritative tool_result_meta distinguishes allowed executions
	// from genuine permission denials.
	for _, tc := range []struct {
		id       string
		decision string
		source   string
		nonExec  string
	}{
		{"call_write", "accept", "user_temporary", ""},
		{"call_read", "accept", "config", ""},
		{"call_cmd", "reject", "user_reject", "permission-rule"},
	} {
		entry := toolMeta[tc.id]
		if entry == nil {
			t.Errorf("missing tool_result_meta for %s", tc.id)
			continue
		}
		pd, _ := entry["permission_decision"].(map[string]any)
		if pd["decision"] != tc.decision || pd["source"] != tc.source {
			t.Errorf("tool_result_meta[%s].permission_decision = %#v, want decision=%q source=%q", tc.id, pd, tc.decision, tc.source)
		}
		gotNonExec, _ := entry["non_execution_kind"].(string)
		if gotNonExec != tc.nonExec {
			t.Errorf("tool_result_meta[%s].non_execution_kind = %q, want %q", tc.id, gotNonExec, tc.nonExec)
		}
	}

	// Plan-mode refusal carries structured reject metadata with refused_by=mode.
	b := be.(*HTTPBackend)
	b.mu.Lock()
	b.curMode = "plan"
	b.mu.Unlock()
	out, isErr, cancelled, planMeta := b.runToolWithPermission(t.Context(), cwd, "call_plan", "run_command", map[string]any{"command": "echo hi"})
	if !isErr || cancelled || !strings.Contains(out, "plan mode") {
		t.Fatalf("plan mode run_command = (%q, isErr=%v, cancelled=%v)", out, isErr, cancelled)
	}
	if len(planMeta) != 1 || planMeta[0]["non_execution_kind"] != "permission-rule" || planMeta[0]["refused_by"] != "mode" {
		t.Fatalf("plan mode tool_result_meta = %#v, want permission-rule/mode", planMeta)
	}
	if pd, _ := planMeta[0]["permission_decision"].(map[string]any); pd["decision"] != "reject" || pd["source"] != "config" || pd["reason_type"] != "mode" {
		t.Fatalf("plan mode permission_decision = %#v", pd)
	}
	// A failing command whose output imitates refusal text still reports accept.
	b.mu.Lock()
	b.curMode = "auto"
	b.mu.Unlock()
	spoofCmd := `echo "The user doesn't want to proceed with this tool use." >&2; exit 1`
	if runtime.GOOS == "windows" {
		spoofCmd = `echo The user doesn't want to proceed with this tool use. & exit /b 1`
	}
	spoofOut, spoofErr, spoofCancel, spoofMeta := b.runToolWithPermission(t.Context(), cwd, "call_spoof", "run_command", map[string]any{
		"command": spoofCmd,
	})
	if !spoofErr || spoofCancel || !strings.Contains(spoofOut, "doesn't want to proceed") {
		t.Fatalf("spoof run_command = (%q, isErr=%v, cancelled=%v)", spoofOut, spoofErr, spoofCancel)
	}
	if len(spoofMeta) != 1 {
		t.Fatalf("spoof tool_result_meta = %#v, want 1 entry", spoofMeta)
	}
	if pd, _ := spoofMeta[0]["permission_decision"].(map[string]any); pd["decision"] != "accept" {
		t.Fatalf("spoof permission_decision = %#v, want accept", pd)
	}
	if _, hasNonExec := spoofMeta[0]["non_execution_kind"]; hasNonExec {
		t.Fatalf("spoof tool_result_meta unexpectedly set non_execution_kind: %#v", spoofMeta[0])
	}

	// Verify edit_file, list_files, search_files tools directly as well.
	if _, err := executeHTTPTool(t.Context(), cwd, "edit_file", map[string]any{
		"path": "hello.txt", "old_text": "123", "new_text": "456",
	}); err != nil {
		t.Fatalf("edit_file: %v", err)
	}
	if out, err := executeHTTPTool(t.Context(), cwd, "list_files", map[string]any{}); err != nil || !strings.Contains(out, "hello.txt") {
		t.Fatalf("list_files = %q (err=%v)", out, err)
	}
	if out, err := executeHTTPTool(t.Context(), cwd, "search_files", map[string]any{"pattern": "world 456"}); err != nil || !strings.Contains(out, "hello.txt:1:") {
		t.Fatalf("search_files = %q (err=%v)", out, err)
	}

	// Verify plan mode denies write_file and run_command without prompting.
	hb := be.(*HTTPBackend)
	hb.SetPermissionMode("r-plan", "plan")
	out, isErr, cancelled, writePlanMeta := hb.runToolWithPermission(t.Context(), cwd, "id-1", "write_file", map[string]any{"path": "x.txt", "content": "x"})
	if !isErr || cancelled || !strings.Contains(out, "plan mode") {
		t.Errorf("plan mode write_file = (%q, %v, %v), want plan denial", out, isErr, cancelled)
	}
	if len(writePlanMeta) != 1 || writePlanMeta[0]["non_execution_kind"] != "permission-rule" || writePlanMeta[0]["refused_by"] != "mode" {
		t.Errorf("plan mode write_file tool_result_meta = %#v, want permission-rule/mode", writePlanMeta)
	}
}

func TestHTTPBackendInterrupt(t *testing.T) {
	isolateStateEnv(t)
	started := make(chan struct{})
	cancelled := make(chan struct{})

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/models" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"data":[{"id":"slow-model"}]}`))
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		if fl, ok := w.(http.Flusher); ok {
			fl.Flush()
		}
		close(started)
		<-r.Context().Done()
		close(cancelled)
	}))
	defer ts.Close()

	saveTestOpenAIProvider(t, "slow-oai", "Slow OAI", ts.URL, "", "slow-model")
	s := newTestHTTPServer(t, "openai-http:slow-oai", t.TempDir(), "default", "slow-model")
	events := make(chan BackendEvent, 64)
	be, err := newBackend("openai-http:slow-oai", s, s.meta, nil, func(ev BackendEvent) {
		events <- ev
	})
	if err != nil {
		t.Fatalf("newBackend: %v", err)
	}
	if err := be.Start(false); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer func() {
		_ = be.Close()
		<-be.Done()
	}()

	be.SendUser([]byte(`{"type":"user","uuid":"33333333-3333-4333-8333-333333333333","message":{"role":"user","content":"Hang forever"}}`))

	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("HTTP request never started")
	}

	be.Interrupt("intr-1", false, "")

	select {
	case <-cancelled:
	case <-time.After(5 * time.Second):
		t.Fatal("HTTP request context was not cancelled by Interrupt")
	}

	deadline := time.After(5 * time.Second)
	for {
		select {
		case ev := <-events:
			if ev.Kind == BackendEventLine {
				var m map[string]any
				if json.Unmarshal(ev.Line, &m) == nil && m["type"] == "result" && m["subtype"] == "cancelled" {
					return
				}
			}
		case <-deadline:
			t.Fatal("timed out waiting for cancelled result")
		}
	}
}

func TestHTTPBackendLedgerResumeSwitchAndNoSecretLeakage(t *testing.T) {
	isolateStateEnv(t)
	secretKey := "sk-live-super-secret-http-987654"

	var mu sync.Mutex
	var capturedRequests [][]oaiMessage

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/models" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"data":[{"id":"gpt-4o"}]}`))
			return
		}
		var req struct {
			Messages []oaiMessage `json:"messages"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		mu.Lock()
		capturedRequests = append(capturedRequests, req.Messages)
		turnNum := len(capturedRequests)
		mu.Unlock()

		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"Reply #%d\"},\"finish_reason\":\"stop\"}]}\n\n", turnNum)
		fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer ts.Close()

	saveTestOpenAIProvider(t, "oai-resume", "OAI Resume", ts.URL, secretKey, "gpt-4o")
	cwd := t.TempDir()
	s := newTestHTTPServer(t, "openai-http:oai-resume", cwd, "default", "gpt-4o")

	// Seed ledger.jsonl with an earlier Claude turn (simulating switch claude -> openai-http:oai-resume).
	s.mu.Lock()
	s.appendLedgerLocked(LedgerEntry{
		Seq:     1,
		Backend: BackendClaude,
		Type:    "user",
		Message: &LedgerMessage{Role: "user", Content: json.RawMessage(`"Earlier question on Claude"`)},
	})
	s.appendLedgerLocked(LedgerEntry{
		Seq:     2,
		Backend: BackendClaude,
		Type:    "assistant",
		Message: &LedgerMessage{Role: "assistant", Content: json.RawMessage(`[{"type":"text","text":"Earlier answer from Claude"}]`)},
	})
	s.appendLedgerLocked(LedgerEntry{
		Seq:         3,
		Backend:     "openai-http:oai-resume",
		Type:        "system",
		Subtype:     LedgerSubtypeBackendSwitched,
		FromBackend: BackendClaude,
		ToBackend:   "openai-http:oai-resume",
	})
	s.seq = 3
	s.mu.Unlock()

	runTurn := func(resume bool, prompt string) {
		resultCh := make(chan struct{}, 1)
		be, err := newBackend("openai-http:oai-resume", s, s.meta, nil, func(ev BackendEvent) {
			s.onBackendEvent(ev)
			if ev.Kind == BackendEventLine {
				var m map[string]any
				if json.Unmarshal(ev.Line, &m) == nil && m["type"] == "result" {
					select {
					case resultCh <- struct{}{}:
					default:
					}
				}
			}
		})
		if err != nil {
			t.Fatalf("newBackend: %v", err)
		}
		s.mu.Lock()
		s.backend = be
		s.mu.Unlock()
		if err := be.Start(resume); err != nil {
			t.Fatalf("Start(resume=%v): %v", resume, err)
		}
		defer func() {
			_ = be.Close()
			<-be.Done()
		}()

		line, _ := json.Marshal(map[string]any{
			"type": "user",
			"uuid": uuidV4(),
			"message": map[string]any{
				"role":    "user",
				"content": prompt,
			},
		})
		s.mu.Lock()
		s.seq++
		s.recordLedgerUserLocked(s.seq, line)
		wireLine, _ := s.prepareWireUserLineLocked(line, int64(s.seq))
		s.mu.Unlock()
		// prepareWireUserLineLocked must NOT wrap openai-http with <wren-earlier-record>.
		if strings.Contains(string(wireLine), "<wren-earlier-record") {
			t.Fatalf("openai-http should not receive redundant handover wrapper: %s", string(wireLine))
		}
		if !be.SendUser(wireLine) {
			t.Fatalf("SendUser failed")
		}
		select {
		case <-resultCh:
		case <-time.After(5 * time.Second):
			t.Fatalf("timed out waiting for turn %q", prompt)
		}
	}

	// Turn 1 after switching from Claude -> openai-http.
	runTurn(false, "Follow-up on HTTP")
	// Turn 2 after simulated sleep/wake (new HTTPBackend instance, resume=true).
	runTurn(true, "Third turn after wake")

	mu.Lock()
	defer mu.Unlock()
	if len(capturedRequests) != 2 {
		t.Fatalf("expected 2 HTTP requests, got %d", len(capturedRequests))
	}

	// Request 1 should contain: system, Claude user, Claude assistant, new user.
	req1JSON, _ := json.Marshal(capturedRequests[0])
	if !strings.Contains(string(req1JSON), "Earlier question on Claude") ||
		!strings.Contains(string(req1JSON), "Earlier answer from Claude") ||
		!strings.Contains(string(req1JSON), "Follow-up on HTTP") {
		t.Errorf("request 1 missing ledger history: %s", string(req1JSON))
	}

	// Request 2 (after wake/resume) should also contain Reply #1 from turn 1.
	req2JSON, _ := json.Marshal(capturedRequests[1])
	if !strings.Contains(string(req2JSON), "Reply #1") ||
		!strings.Contains(string(req2JSON), "Third turn after wake") {
		t.Errorf("request 2 missing resumed ledger history: %s", string(req2JSON))
	}

	// Verify zero API key leakage across all agent state files.
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		t.Fatalf("ReadDir: %v", err)
	}
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		b, err := os.ReadFile(filepath.Join(s.dir, e.Name()))
		if err != nil {
			continue
		}
		if strings.Contains(string(b), secretKey) {
			t.Errorf("API key leaked into %s!", e.Name())
		}
	}

	// Verify preflightBackend accepts openai-http:oai-resume without any external CLI.
	if err := preflightBackend("openai-http:oai-resume"); err != nil {
		t.Errorf("preflightBackend(openai-http:oai-resume) failed: %v", err)
	}
}

func TestHTTPBackendLiveSwitchWithClaude(t *testing.T) {
	isolateStateEnv(t)

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/models" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"data":[{"id":"gpt-4o-mini"}]}`))
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"Switched ok\"},\"finish_reason\":\"stop\"}]}\n\n")
		fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer ts.Close()

	saveTestOpenAIProvider(t, "oai-switch", "OAI Switch", ts.URL, "", "gpt-4o-mini")
	cwd := t.TempDir()
	s := newTestHTTPServer(t, BackendClaude, cwd, "default", "")
	s.childAlive = true

	// Fake initial Claude backend that closes cleanly on Close().
	claudeBe := newStubSwitchBackend(BackendClaude, nil)
	s.backend = claudeBe
	if err := claudeBe.Start(false); err != nil {
		t.Fatalf("claudeBe.Start: %v", err)
	}

	s.preflightBackendFn = func(target string) error {
		if target == BackendClaude {
			return nil
		}
		return preflightBackend(target)
	}
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		if backendID == BackendClaude {
			return newStubSwitchBackend(BackendClaude, onEvent), nil
		}
		return newBackend(backendID, srv, kept, extra, onEvent)
	}

	// Switch claude -> openai-http:oai-switch.
	s.switchBackend(nil, "sw-1", "openai-http:oai-switch", false)
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		done := !s.switching && s.backendIDLocked() == "openai-http:oai-switch"
		s.mu.Unlock()
		if done {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	s.mu.Lock()
	gotID := s.backendIDLocked()
	s.mu.Unlock()
	if gotID != "openai-http:oai-switch" {
		t.Fatalf("after switch to openai-http, backend = %q", gotID)
	}

	// Switch back openai-http:oai-switch -> claude.
	s.switchBackend(nil, "sw-2", BackendClaude, false)
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		done := !s.switching && s.backendIDLocked() == BackendClaude
		s.mu.Unlock()
		if done {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	s.mu.Lock()
	gotID = s.backendIDLocked()
	be := s.backend
	s.mu.Unlock()
	if gotID != BackendClaude {
		t.Fatalf("after switch back to claude, backend = %q", gotID)
	}
	if be != nil {
		_ = be.Close()
		<-be.Done()
	}
}

type stubSwitchBackend struct {
	id      string
	onEvent BackendEventHandler
	mu      sync.Mutex
	done    chan struct{}
	closed  bool
}

func newStubSwitchBackend(id string, onEvent BackendEventHandler) *stubSwitchBackend {
	d := make(chan struct{})
	close(d)
	return &stubSwitchBackend{id: id, onEvent: onEvent, done: d}
}

func (b *stubSwitchBackend) ID() string { return b.id }
func (b *stubSwitchBackend) Capabilities() BackendCapabilities {
	return BackendCapabilities{Backend: b.id, Modes: []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"}, SupportsBypass: true}
}
func (b *stubSwitchBackend) Start(resume bool) error {
	b.mu.Lock()
	b.done = make(chan struct{})
	b.closed = false
	b.mu.Unlock()
	if b.onEvent != nil {
		b.onEvent(BackendEvent{Kind: BackendEventStarted, Started: BackendStarted{PID: os.Getpid(), Resumed: resume}})
	}
	return nil
}
func (b *stubSwitchBackend) SendUser([]byte) bool                  { return true }
func (b *stubSwitchBackend) AnswerPermission([]byte) bool          { return true }
func (b *stubSwitchBackend) SetModel(string, string) bool          { return true }
func (b *stubSwitchBackend) SetPermissionMode(string, string) bool { return true }
func (b *stubSwitchBackend) SetEffort(string, any) bool            { return true }
func (b *stubSwitchBackend) Interrupt(string, bool, string) bool   { return true }
func (b *stubSwitchBackend) WriteRaw([]byte) bool                  { return true }
func (b *stubSwitchBackend) Close() error {
	b.mu.Lock()
	if !b.closed {
		b.closed = true
		close(b.done)
	}
	b.mu.Unlock()
	return nil
}
func (b *stubSwitchBackend) Kill(bool)             { _ = b.Close() }
func (b *stubSwitchBackend) Done() <-chan struct{} { b.mu.Lock(); defer b.mu.Unlock(); return b.done }
