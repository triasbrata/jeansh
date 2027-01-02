package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	httpModelsTimeout     = 5 * time.Second
	httpMaxToolIterations = 24
	httpMaxToolOutput     = 64 << 10
	httpMaxSearchFileSize = 1 << 20
	httpMaxSearchMatches  = 100
	httpMaxListEntries    = 200
	httpDefaultCmdTimeout = 60 * time.Second
	httpMaxCmdTimeout     = 300 * time.Second
)

type httpPromptItem struct {
	uuid string
	text string
}

type httpPermDecision struct {
	allow     bool
	cancelled bool
	message   string
}

type oaiMessage struct {
	Role       string        `json:"role"`
	Content    any           `json:"content,omitempty"`
	ToolCalls  []oaiToolCall `json:"tool_calls,omitempty"`
	ToolCallID string        `json:"tool_call_id,omitempty"`
}

type oaiToolCall struct {
	ID       string          `json:"id"`
	Type     string          `json:"type"`
	Function oaiToolFunction `json:"function"`
}

type oaiToolFunction struct {
	Name      string `json:"name"`
	Arguments string `json:"arguments"`
}

type oaiUsage struct {
	PromptTokens     int64 `json:"prompt_tokens"`
	CompletionTokens int64 `json:"completion_tokens"`
	TotalTokens      int64 `json:"total_tokens"`
}

type oaiStreamResult struct {
	text         string
	toolCalls    []oaiToolCall
	finishReason string
	usage        oaiUsage
}

// HTTPBackend implements Backend using pure HTTP/SSE calls to any
// OpenAI-compatible /v1/chat/completions endpoint with a built-in agentic
// tool loop, Wren can_use_tool permission gating, and native ledger.jsonl
// conversation state.
type HTTPBackend struct {
	s          *server
	backendID  string
	profileID  string
	onEvent    BackendEventHandler
	httpClient *http.Client

	msgSeq  atomic.Int64
	permSeq atomic.Int64
	toolSeq atomic.Int64

	mu             sync.Mutex
	sessionID      string
	baseURL        string
	apiKey         string
	defaultModel   string
	curModel       string
	curMode        string
	models         []claudeModel
	closing        bool
	done           chan struct{}
	promptCh       chan httpPromptItem
	promptClosed   bool
	turnCancel     context.CancelFunc
	pendingPerms   map[string]chan httpPermDecision
	projectRoot    string
	projectRootFor string
}

func newHTTPBackend(s *server, kept *meta, extra []string, onEvent BackendEventHandler, backendID, profileID string) (*HTTPBackend, error) {
	profile, _, err := lookupProvider(profileID)
	if err != nil {
		return nil, err
	}
	if profile.Kind != ProviderKindOpenAIHTTP {
		return nil, fmt.Errorf("provider %q has kind %q, expected %q", profileID, profile.Kind, ProviderKindOpenAIHTTP)
	}
	done := make(chan struct{})
	close(done)
	if backendID == "" {
		backendID = BackendOpenAIHTTPPrefix + profileID
	}
	return &HTTPBackend{
		s:            s,
		backendID:    backendID,
		profileID:    profileID,
		onEvent:      onEvent,
		httpClient:   &http.Client{},
		done:         done,
		promptClosed: true,
		pendingPerms: map[string]chan httpPermDecision{},
	}, nil
}

func (b *HTTPBackend) ID() string { return b.backendID }

func (b *HTTPBackend) Capabilities() BackendCapabilities {
	return BackendCapabilities{
		Backend:           b.backendID,
		Modes:             []string{"default", "accept-edits", "auto", "plan", "bypassPermissions"},
		SupportsBypass:    true,
		SupportsUltracode: false,
		SupportsEffort:    false,
	}
}

func openAIEndpointURL(baseURL, suffix string) string {
	base := strings.TrimRight(strings.TrimSpace(baseURL), "/")
	if !strings.HasPrefix(suffix, "/") {
		suffix = "/" + suffix
	}
	if strings.HasSuffix(base, "/v1") {
		return base + suffix
	}
	return base + "/v1" + suffix
}

func normalizeHTTPMode(mode string) string {
	switch mode {
	case "", "default":
		return "default"
	case "acceptEdits", "accept-edits":
		return "accept-edits"
	case "auto":
		return "auto"
	case "plan":
		return "plan"
	case "bypassPermissions":
		return "bypassPermissions"
	default:
		return "default"
	}
}

func (b *HTTPBackend) scrubKey(msg string) string {
	b.mu.Lock()
	key := b.apiKey
	b.mu.Unlock()
	if key == "" {
		return msg
	}
	return strings.ReplaceAll(msg, key, "[REDACTED]")
}

func (b *HTTPBackend) Start(resume bool) error {
	profile, apiKey, err := lookupProvider(b.profileID)
	if err != nil {
		return err
	}
	if profile.Kind != ProviderKindOpenAIHTTP {
		return fmt.Errorf("provider %q has kind %q, expected %q", b.profileID, profile.Kind, ProviderKindOpenAIHTTP)
	}

	var wantModel, wantPerm, existingSid, topSid, cwd string
	if b.s != nil && b.s.meta != nil {
		b.s.mu.Lock()
		m := b.s.meta
		wantModel = m.Model
		wantPerm = m.PermMode
		if from, kept := m.PickedFrom["model"]; kept {
			wantModel = from
		}
		existingSid = m.sessionForBackend(b.backendID)
		topSid = m.SessionID
		cwd = m.Cwd
		b.s.folder = folderOf(cwd)
		b.s.childPerm = wantPerm
		b.s.mu.Unlock()
	}

	sid := existingSid
	if sid == "" {
		if topSid != "" {
			sid = topSid
		} else {
			sid = uuidV4()
		}
	}

	modelsCtx, modelsCancel := context.WithTimeout(context.Background(), httpModelsTimeout)
	models := fetchOpenAIModels(modelsCtx, b.httpClient, profile.BaseURL, apiKey, profile.DefaultModel)
	modelsCancel()

	curModel := wantModel
	if curModel == "" {
		curModel = profile.DefaultModel
	}
	if curModel == "" && len(models) > 0 {
		curModel = models[0].Value
	}
	curMode := normalizeHTTPMode(wantPerm)

	done := make(chan struct{})
	promptCh := make(chan httpPromptItem, 64)

	b.mu.Lock()
	b.sessionID = sid
	b.baseURL = profile.BaseURL
	b.apiKey = apiKey
	b.defaultModel = profile.DefaultModel
	b.curModel = curModel
	b.curMode = curMode
	b.models = models
	b.closing = false
	b.done = done
	b.promptCh = promptCh
	b.promptClosed = false
	b.turnCancel = nil
	b.pendingPerms = map[string]chan httpPermDecision{}
	b.mu.Unlock()

	if b.s != nil && b.s.meta != nil {
		b.s.mu.Lock()
		b.s.meta.setBackendSession(b.backendID, sid)
		if curModel != "" && b.s.meta.Model == "" {
			b.s.meta.Model = curModel
		}
		writeMeta(b.s.dir, b.s.meta)
		b.s.mu.Unlock()
	}

	b.onEvent(BackendEvent{
		Kind: BackendEventStarted,
		Started: BackendStarted{
			PID:     os.Getpid(),
			Resumed: resume && existingSid != "",
			Version: Version,
			Path:    "http",
			Diag:    "openai-http profile=" + b.profileID,
		},
	})

	b.publishInfo("")
	b.emitStatusLine()

	go b.promptLoop(promptCh, done)
	return nil
}

func (b *HTTPBackend) publishInfo(rid string) {
	if b.s == nil {
		return
	}
	b.mu.Lock()
	models := make([]claudeModel, len(b.models))
	copy(models, b.models)
	applied := &claudeApplied{
		Model:              b.curModel,
		Ultracode:          false,
		UltracodeAvailable: false,
	}
	b.mu.Unlock()
	b.s.setBackendInfo(models, applied, rid)
}

func (b *HTTPBackend) emitStatusLine() {
	b.mu.Lock()
	sid, model, mode := b.sessionID, b.curModel, b.curMode
	b.mu.Unlock()
	if sid == "" && model == "" && mode == "" {
		return
	}
	b.emitJSON(map[string]any{
		"type":           "system",
		"subtype":        "status",
		"session_id":     sid,
		"model":          model,
		"permissionMode": mode,
	})
}

func (b *HTTPBackend) emitJSON(v map[string]any) {
	raw, err := json.Marshal(v)
	if err != nil {
		return
	}
	b.onEvent(BackendEvent{Kind: BackendEventLine, Line: raw})
}

func (b *HTTPBackend) emitControlResponse(rid, subtype, errMsg string, body map[string]any) {
	if rid == "" {
		return
	}
	resp := map[string]any{
		"subtype":    subtype,
		"request_id": rid,
	}
	if errMsg != "" {
		resp["error"] = b.scrubKey(errMsg)
	}
	if body != nil {
		resp["response"] = body
	}
	b.emitJSON(map[string]any{
		"type":     "control_response",
		"response": resp,
	})
}

func (b *HTTPBackend) SendUser(line []byte) bool {
	var msg struct {
		UUID    string `json:"uuid"`
		Message struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &msg) != nil || len(msg.Message.Content) == 0 {
		return false
	}
	text := extractHandoverUserText(msg.Message.Content)
	if strings.TrimSpace(text) == "" {
		return false
	}

	b.mu.Lock()
	if b.promptClosed || b.promptCh == nil || b.closing {
		b.mu.Unlock()
		return false
	}
	ch := b.promptCh
	b.mu.Unlock()

	item := httpPromptItem{uuid: msg.UUID, text: text}
	select {
	case ch <- item:
		return true
	default:
		go func() {
			defer func() { _ = recover() }()
			ch <- item
		}()
		return true
	}
}

func (b *HTTPBackend) AnswerPermission(line []byte) bool {
	var msg struct {
		Response struct {
			RequestID string `json:"request_id"`
			Response  struct {
				Behavior string `json:"behavior"`
				Message  string `json:"message"`
			} `json:"response"`
		} `json:"response"`
	}
	if json.Unmarshal(line, &msg) != nil || msg.Response.RequestID == "" {
		return false
	}
	b.mu.Lock()
	ch, ok := b.pendingPerms[msg.Response.RequestID]
	if ok {
		delete(b.pendingPerms, msg.Response.RequestID)
	}
	b.mu.Unlock()
	if !ok {
		return false
	}

	allow := msg.Response.Response.Behavior == "allow"
	if allow && b.s != nil {
		b.s.keepRules(line)
		b.saveProjectRulesFromAnswer(line)
	}
	select {
	case ch <- httpPermDecision{allow: allow, message: msg.Response.Response.Message}:
	default:
	}
	return true
}

func (b *HTTPBackend) SetModel(rid, model string) bool {
	if strings.TrimSpace(model) == "" {
		go b.emitControlResponse(rid, "error", "model is required", nil)
		return false
	}
	b.mu.Lock()
	if b.closing {
		b.mu.Unlock()
		return false
	}
	b.curModel = model
	b.mu.Unlock()

	go func() {
		b.publishInfo(rid)
		b.emitControlResponse(rid, "success", "", map[string]any{})
		b.emitStatusLine()
	}()
	return true
}

func (b *HTTPBackend) SetPermissionMode(rid, mode string) bool {
	norm := normalizeHTTPMode(mode)
	b.mu.Lock()
	if b.closing {
		b.mu.Unlock()
		return false
	}
	b.curMode = norm
	b.mu.Unlock()

	if b.s != nil {
		b.s.mu.Lock()
		b.s.childPerm = mode
		b.s.mu.Unlock()
	}
	go func() {
		b.emitControlResponse(rid, "success", "", map[string]any{})
		b.emitStatusLine()
	}()
	return true
}

func (b *HTTPBackend) SetEffort(rid string, effort any) bool {
	go b.emitControlResponse(rid, "error", "effort level is not supported by openai-http", nil)
	return true
}

func (b *HTTPBackend) Interrupt(rid string, sendNow bool, messageUUID string) bool {
	b.mu.Lock()
	cancel := b.turnCancel
	pending := make([]chan httpPermDecision, 0, len(b.pendingPerms))
	for id, ch := range b.pendingPerms {
		pending = append(pending, ch)
		delete(b.pendingPerms, id)
	}
	b.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	for _, ch := range pending {
		select {
		case ch <- httpPermDecision{cancelled: true}:
		default:
		}
	}
	if rid != "" {
		go b.emitControlResponse(rid, "success", "", map[string]any{})
	}
	return true
}

func (b *HTTPBackend) WriteRaw(line []byte) bool {
	var msg struct {
		Type      string `json:"type"`
		RequestID string `json:"request_id"`
		Request   struct {
			Subtype string `json:"subtype"`
			Model   string `json:"model"`
			Mode    string `json:"mode"`
		} `json:"request"`
	}
	if json.Unmarshal(line, &msg) != nil {
		return false
	}
	if msg.Type == "user" {
		return b.SendUser(line)
	}
	if msg.Type != "control_request" {
		return false
	}
	rid := msg.RequestID
	switch msg.Request.Subtype {
	case "get_settings":
		b.mu.Lock()
		model := b.curModel
		b.mu.Unlock()
		go b.emitControlResponse(rid, "success", "", map[string]any{
			"applied": map[string]any{
				"model":              model,
				"effort":             "",
				"ultracode":          false,
				"ultracodeAvailable": false,
			},
		})
		return true
	case "set_model":
		return b.SetModel(rid, msg.Request.Model)
	case "set_permission_mode":
		return b.SetPermissionMode(rid, msg.Request.Mode)
	default:
		if rid != "" {
			go b.emitControlResponse(rid, "error", "control request "+msg.Request.Subtype+" is not supported by openai-http", nil)
		}
		return false
	}
}

func (b *HTTPBackend) Close() error {
	b.stopLoop()
	return nil
}

func (b *HTTPBackend) Kill(hard bool) {
	b.stopLoop()
}

func (b *HTTPBackend) stopLoop() {
	b.mu.Lock()
	b.closing = true
	cancel := b.turnCancel
	pending := make([]chan httpPermDecision, 0, len(b.pendingPerms))
	for id, ch := range b.pendingPerms {
		pending = append(pending, ch)
		delete(b.pendingPerms, id)
	}
	if !b.promptClosed && b.promptCh != nil {
		b.promptClosed = true
		close(b.promptCh)
	}
	b.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	for _, ch := range pending {
		select {
		case ch <- httpPermDecision{cancelled: true}:
		default:
		}
	}
}

func (b *HTTPBackend) Done() <-chan struct{} {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.done
}

func (b *HTTPBackend) promptLoop(ch chan httpPromptItem, done chan struct{}) {
	for item := range ch {
		b.executeTurn(item)
	}
	b.onEvent(BackendEvent{Kind: BackendEventExit, Exit: BackendExit{Code: 0}})
	close(done)
}

func (b *HTTPBackend) executeTurn(item httpPromptItem) {
	ctx, cancel := context.WithCancel(context.Background())
	b.mu.Lock()
	if b.closing {
		b.mu.Unlock()
		cancel()
		return
	}
	b.turnCancel = cancel
	sid := b.sessionID
	model := b.curModel
	mode := b.curMode
	baseURL := b.baseURL
	apiKey := b.apiKey
	b.mu.Unlock()

	defer func() {
		cancel()
		b.mu.Lock()
		b.turnCancel = nil
		b.mu.Unlock()
	}()

	var cwd, dir string
	if b.s != nil {
		b.s.mu.Lock()
		dir = b.s.dir
		if b.s.meta != nil {
			cwd = b.s.meta.Cwd
		}
		b.s.mu.Unlock()
	}

	b.emitJSON(map[string]any{
		"type":           "system",
		"subtype":        "init",
		"session_id":     sid,
		"cwd":            cwd,
		"model":          model,
		"permissionMode": mode,
	})

	if strings.TrimSpace(model) == "" {
		b.emitJSON(map[string]any{
			"type":       "result",
			"subtype":    "error",
			"is_error":   true,
			"session_id": sid,
			"result":     "No model configured for " + b.backendID + ". Pick a model or set a default model in Settings > Agents > API providers.",
		})
		return
	}

	sysPrompt := buildHTTPSystemPrompt(cwd, mode)
	messages := buildOpenAIMessagesFromLedger(dir, sysPrompt, item.uuid, item.text)
	tools := openAIToolDefinitions()

	var totalIn, totalOut int64
	for iter := 0; iter < httpMaxToolIterations; iter++ {
		if ctx.Err() != nil {
			b.emitCancelledResult(sid)
			return
		}

		b.mu.Lock()
		activeModel := b.curModel
		if activeModel == "" {
			activeModel = model
		}
		b.mu.Unlock()

		res, statusCode, err := b.streamChatCompletion(ctx, baseURL, apiKey, activeModel, messages, tools)
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, context.Canceled) {
				b.emitCancelledResult(sid)
				return
			}
			ev := map[string]any{
				"type":       "result",
				"subtype":    "error",
				"is_error":   true,
				"session_id": sid,
				"result":     b.scrubKey(err.Error()),
			}
			if statusCode > 0 {
				ev["api_error_status"] = statusCode
				if statusCode == http.StatusTooManyRequests {
					ev["api_error"] = "rate_limit"
				}
			}
			b.emitJSON(ev)
			return
		}

		totalIn += res.usage.PromptTokens
		totalOut += res.usage.CompletionTokens

		if strings.TrimSpace(res.text) != "" {
			b.emitAssistantText(sid, activeModel, res.text, res.usage)
		}

		if len(res.toolCalls) == 0 {
			b.emitSuccessResult(sid, totalIn, totalOut)
			return
		}

		// Record assistant message with tool_calls in conversation history.
		var asstContent any
		if res.text != "" {
			asstContent = res.text
		}
		messages = append(messages, oaiMessage{
			Role:      "assistant",
			Content:   asstContent,
			ToolCalls: res.toolCalls,
		})

		// Execute each tool call sequentially with permission gating.
		for _, tc := range res.toolCalls {
			if ctx.Err() != nil {
				b.emitCancelledResult(sid)
				return
			}
			callID := tc.ID
			if callID == "" {
				callID = fmt.Sprintf("http-tool-%d", b.toolSeq.Add(1))
			}
			toolName := tc.Function.Name
			input := parseToolArguments(tc.Function.Arguments)

			b.emitToolUse(sid, activeModel, callID, toolName, input)

			output, isErr, cancelled, meta := b.runToolWithPermission(ctx, cwd, callID, toolName, input)
			if cancelled || ctx.Err() != nil {
				b.emitToolResult(sid, callID, "Interrupted by user.", true, nil)
				b.emitCancelledResult(sid)
				return
			}
			b.emitToolResult(sid, callID, output, isErr, meta)
			messages = append(messages, oaiMessage{
				Role:       "tool",
				ToolCallID: callID,
				Content:    output,
			})
		}
	}

	b.emitJSON(map[string]any{
		"type":       "result",
		"subtype":    "error",
		"is_error":   true,
		"session_id": sid,
		"result":     fmt.Sprintf("Reached maximum tool iterations (%d) for a single turn.", httpMaxToolIterations),
	})
}

func (b *HTTPBackend) emitAssistantText(sid, model, text string, usage oaiUsage) {
	msg := map[string]any{
		"id":    fmt.Sprintf("http-msg-%d", b.msgSeq.Add(1)),
		"role":  "assistant",
		"model": model,
		"content": []map[string]any{
			{"type": "text", "text": text},
		},
	}
	if usage.PromptTokens > 0 || usage.CompletionTokens > 0 {
		msg["usage"] = map[string]any{
			"input_tokens":  usage.PromptTokens,
			"output_tokens": usage.CompletionTokens,
		}
	}
	b.emitJSON(map[string]any{
		"type":       "assistant",
		"session_id": sid,
		"message":    msg,
	})
}

func (b *HTTPBackend) emitToolUse(sid, model, id, name string, input map[string]any) {
	if input == nil {
		input = map[string]any{}
	}
	b.emitJSON(map[string]any{
		"type":       "assistant",
		"session_id": sid,
		"message": map[string]any{
			"id":    fmt.Sprintf("http-tool-%d", b.msgSeq.Add(1)),
			"role":  "assistant",
			"model": model,
			"content": []map[string]any{
				{
					"type":  "tool_use",
					"id":    id,
					"name":  name,
					"input": input,
				},
			},
		},
	})
}

func (b *HTTPBackend) emitToolResult(sid, toolUseID, content string, isErr bool, meta []map[string]any) {
	ev := map[string]any{
		"type":       "user",
		"session_id": sid,
		"message": map[string]any{
			"role": "user",
			"content": []map[string]any{
				{
					"type":        "tool_result",
					"tool_use_id": toolUseID,
					"content":     content,
					"is_error":    isErr,
				},
			},
		},
	}
	if len(meta) > 0 {
		ev["tool_result_meta"] = meta
	}
	b.emitJSON(ev)
}

func (b *HTTPBackend) emitSuccessResult(sid string, inputTokens, outputTokens int64) {
	ev := map[string]any{
		"type":       "result",
		"subtype":    "success",
		"is_error":   false,
		"session_id": sid,
	}
	if inputTokens > 0 || outputTokens > 0 {
		ev["usage"] = map[string]any{
			"input_tokens":  inputTokens,
			"output_tokens": outputTokens,
		}
	}
	b.emitJSON(ev)
}

func (b *HTTPBackend) emitCancelledResult(sid string) {
	b.emitJSON(map[string]any{
		"type":       "result",
		"subtype":    "cancelled",
		"is_error":   false,
		"session_id": sid,
	})
}

// ---- OpenAI HTTP / SSE client ----------------------------------------------

func fetchOpenAIModels(ctx context.Context, client *http.Client, baseURL, apiKey, defaultModel string) []claudeModel {
	fallback := func() []claudeModel {
		if defaultModel == "" {
			return nil
		}
		return []claudeModel{{
			Value:        defaultModel,
			DisplayName:  plainName(defaultModel),
			EffortLevels: []string{},
		}}
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, openAIEndpointURL(baseURL, "/models"), nil)
	if err != nil {
		return fallback()
	}
	req.Header.Set("Accept", "application/json")
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}
	resp, err := client.Do(req)
	if err != nil {
		return fallback()
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fallback()
	}
	var payload struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 2<<20)).Decode(&payload); err != nil {
		return fallback()
	}

	ids := make([]string, 0, len(payload.Data)+1)
	seen := map[string]bool{}
	if defaultModel != "" && acpModelRe.MatchString(defaultModel) {
		seen[defaultModel] = true
		ids = append(ids, defaultModel)
	}
	fetched := make([]string, 0, len(payload.Data))
	for _, m := range payload.Data {
		id := strings.TrimSpace(m.ID)
		if id == "" || seen[id] || !acpModelRe.MatchString(id) {
			continue
		}
		seen[id] = true
		fetched = append(fetched, id)
	}
	sort.Strings(fetched)
	ids = append(ids, fetched...)
	if len(ids) == 0 {
		return fallback()
	}
	if len(ids) > maxModels {
		ids = ids[:maxModels]
	}
	out := make([]claudeModel, 0, len(ids))
	for _, id := range ids {
		out = append(out, claudeModel{
			Value:        id,
			DisplayName:  plainName(id),
			EffortLevels: []string{},
		})
	}
	return out
}

func (b *HTTPBackend) streamChatCompletion(
	ctx context.Context,
	baseURL, apiKey, model string,
	messages []oaiMessage,
	tools []map[string]any,
) (oaiStreamResult, int, error) {
	body := map[string]any{
		"model":          model,
		"messages":       messages,
		"tools":          tools,
		"stream":         true,
		"stream_options": map[string]any{"include_usage": true},
	}
	reqBytes, err := json.Marshal(body)
	if err != nil {
		return oaiStreamResult{}, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, openAIEndpointURL(baseURL, "/chat/completions"), bytes.NewReader(reqBytes))
	if err != nil {
		return oaiStreamResult{}, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "text/event-stream")
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

	resp, err := b.httpClient.Do(req)
	if err != nil {
		return oaiStreamResult{}, 0, err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		errBody, _ := io.ReadAll(io.LimitReader(resp.Body, 2048))
		msg := strings.TrimSpace(string(errBody))
		if msg == "" {
			msg = resp.Status
		}
		return oaiStreamResult{}, resp.StatusCode, fmt.Errorf("HTTP %d from API: %s", resp.StatusCode, msg)
	}

	ct := strings.ToLower(resp.Header.Get("Content-Type"))
	if strings.Contains(ct, "application/json") && !strings.Contains(ct, "text/event-stream") {
		return parseOpenAINonStreamResponse(resp.Body)
	}
	return parseOpenAISSEStream(ctx, resp.Body)
}

func parseOpenAINonStreamResponse(r io.Reader) (oaiStreamResult, int, error) {
	var resp struct {
		Choices []struct {
			FinishReason string `json:"finish_reason"`
			Message      struct {
				Content   string        `json:"content"`
				ToolCalls []oaiToolCall `json:"tool_calls"`
			} `json:"message"`
		} `json:"choices"`
		Usage *oaiUsage `json:"usage"`
	}
	if err := json.NewDecoder(io.LimitReader(r, 8<<20)).Decode(&resp); err != nil {
		return oaiStreamResult{}, 0, err
	}
	var out oaiStreamResult
	if len(resp.Choices) > 0 {
		out.text = resp.Choices[0].Message.Content
		out.toolCalls = resp.Choices[0].Message.ToolCalls
		out.finishReason = resp.Choices[0].FinishReason
	}
	if resp.Usage != nil {
		out.usage = *resp.Usage
	}
	return out, http.StatusOK, nil
}

func parseOpenAISSEStream(ctx context.Context, r io.Reader) (oaiStreamResult, int, error) {
	br := bufio.NewReaderSize(r, 256<<10)
	var textBuf strings.Builder
	type accTool struct {
		id   string
		typ  string
		name string
		args strings.Builder
	}
	toolsByIdx := map[int]*accTool{}
	var finishReason string
	var usage oaiUsage

	for {
		if ctx.Err() != nil {
			return oaiStreamResult{}, 0, ctx.Err()
		}
		line, err := br.ReadString('\n')
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "data:") {
			data := strings.TrimSpace(strings.TrimPrefix(trimmed, "data:"))
			if data == "[DONE]" {
				break
			}
			if data != "" {
				var chunk struct {
					Choices []struct {
						FinishReason string `json:"finish_reason"`
						Delta        struct {
							Content   string `json:"content"`
							ToolCalls []struct {
								Index    int    `json:"index"`
								ID       string `json:"id"`
								Type     string `json:"type"`
								Function struct {
									Name      string `json:"name"`
									Arguments string `json:"arguments"`
								} `json:"function"`
							} `json:"tool_calls"`
						} `json:"delta"`
					} `json:"choices"`
					Usage *oaiUsage `json:"usage"`
				}
				if json.Unmarshal([]byte(data), &chunk) == nil {
					if chunk.Usage != nil {
						usage = *chunk.Usage
					}
					if len(chunk.Choices) > 0 {
						c := chunk.Choices[0]
						if c.FinishReason != "" {
							finishReason = c.FinishReason
						}
						if c.Delta.Content != "" {
							textBuf.WriteString(c.Delta.Content)
						}
						for _, tc := range c.Delta.ToolCalls {
							acc := toolsByIdx[tc.Index]
							if acc == nil {
								acc = &accTool{typ: "function"}
								toolsByIdx[tc.Index] = acc
							}
							if tc.ID != "" {
								acc.id = tc.ID
							}
							if tc.Type != "" {
								acc.typ = tc.Type
							}
							if tc.Function.Name != "" {
								acc.name += tc.Function.Name
							}
							if tc.Function.Arguments != "" {
								acc.args.WriteString(tc.Function.Arguments)
							}
						}
					}
				}
			}
		}
		if err != nil {
			if errors.Is(err, io.EOF) {
				break
			}
			return oaiStreamResult{}, 0, err
		}
	}

	var toolCalls []oaiToolCall
	if len(toolsByIdx) > 0 {
		idxs := make([]int, 0, len(toolsByIdx))
		for idx := range toolsByIdx {
			idxs = append(idxs, idx)
		}
		sort.Ints(idxs)
		toolCalls = make([]oaiToolCall, 0, len(idxs))
		for _, idx := range idxs {
			acc := toolsByIdx[idx]
			if acc.name == "" {
				continue
			}
			typ := acc.typ
			if typ == "" {
				typ = "function"
			}
			toolCalls = append(toolCalls, oaiToolCall{
				ID:   acc.id,
				Type: typ,
				Function: oaiToolFunction{
					Name:      acc.name,
					Arguments: acc.args.String(),
				},
			})
		}
	}

	return oaiStreamResult{
		text:         textBuf.String(),
		toolCalls:    toolCalls,
		finishReason: finishReason,
		usage:        usage,
	}, http.StatusOK, nil
}

// ---- Native ledger.jsonl -> OpenAI messages reconstruction -----------------

func buildHTTPSystemPrompt(cwd, mode string) string {
	var sb strings.Builder
	sb.WriteString("You are a helpful coding assistant running inside Wren.")
	if cwd != "" {
		sb.WriteString(" Current working directory: ")
		sb.WriteString(cwd)
		sb.WriteString(".")
	}
	if mode == "plan" {
		sb.WriteString(" Permission mode is 'plan': do not attempt to modify files or run shell commands; analyze and propose a plan instead.")
	}
	return sb.String()
}

func buildOpenAIMessagesFromLedger(dir, systemPrompt, currentUUID, currentUserText string) []oaiMessage {
	msgs := []oaiMessage{}
	if systemPrompt != "" {
		msgs = append(msgs, oaiMessage{Role: "system", Content: systemPrompt})
	}
	entries, err := readLedgerSinceLastReset(dir, 0)
	if err == nil && len(entries) > 0 {
		// serve.go records the incoming user message to ledger.jsonl before
		// calling SendUser. Exclude that trailing duplicate so we append the
		// current user prompt cleanly once.
		last := entries[len(entries)-1]
		if last.Type == "user" && last.Message != nil && !isToolResultContent(last.Message.Content) {
			if (currentUUID != "" && last.UUID == currentUUID) ||
				strings.TrimSpace(extractHandoverUserText(last.Message.Content)) == strings.TrimSpace(currentUserText) {
				entries = entries[:len(entries)-1]
			}
		}

		// Track pending tool_call IDs emitted by an assistant message so we
		// guarantee valid OpenAI message ordering (every assistant tool_call
		// followed by matching role:"tool" messages, no orphaned tool messages).
		var openToolIDs []string
		openToolSet := map[string]bool{}
		closeOrphanTools := func() {
			for _, id := range openToolIDs {
				if openToolSet[id] {
					msgs = append(msgs, oaiMessage{
						Role:       "tool",
						ToolCallID: id,
						Content:    "[tool result unavailable]",
					})
					delete(openToolSet, id)
				}
			}
			openToolIDs = nil
		}

		for _, e := range entries {
			if e.Message == nil {
				continue
			}
			switch e.Type {
			case "user":
				if isToolResultContent(e.Message.Content) {
					var blocks []map[string]any
					if json.Unmarshal(e.Message.Content, &blocks) == nil {
						for _, blk := range blocks {
							if blk["type"] != "tool_result" {
								continue
							}
							id, _ := blk["tool_use_id"].(string)
							if id == "" || !openToolSet[id] {
								continue
							}
							delete(openToolSet, id)
							msgs = append(msgs, oaiMessage{
								Role:       "tool",
								ToolCallID: id,
								Content:    extractToolResultText(blk["content"]),
							})
						}
					}
					continue
				}
				closeOrphanTools()
				txt := extractHandoverUserText(e.Message.Content)
				if txt != "" {
					msgs = append(msgs, oaiMessage{Role: "user", Content: txt})
				}
			case "assistant":
				closeOrphanTools()
				text, toolCalls := extractOpenAIAssistantParts(e.Message.Content)
				if text == "" && len(toolCalls) == 0 {
					continue
				}
				m := oaiMessage{Role: "assistant"}
				if text != "" {
					m.Content = text
				}
				if len(toolCalls) > 0 {
					m.ToolCalls = toolCalls
					for _, tc := range toolCalls {
						openToolIDs = append(openToolIDs, tc.ID)
						openToolSet[tc.ID] = true
					}
				}
				msgs = append(msgs, m)
			}
		}
		closeOrphanTools()
	}

	if strings.TrimSpace(currentUserText) != "" {
		msgs = append(msgs, oaiMessage{Role: "user", Content: currentUserText})
	}
	return msgs
}

func extractOpenAIAssistantParts(raw json.RawMessage) (string, []oaiToolCall) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return "", nil
	}
	if trimmed[0] == '"' {
		var s string
		if json.Unmarshal(trimmed, &s) == nil {
			return strings.TrimSpace(s), nil
		}
		return "", nil
	}
	var blocks []map[string]any
	if json.Unmarshal(trimmed, &blocks) != nil {
		return "", nil
	}
	var texts []string
	var calls []oaiToolCall
	for _, blk := range blocks {
		switch blk["type"] {
		case "text":
			if s, _ := blk["text"].(string); strings.TrimSpace(s) != "" {
				texts = append(texts, s)
			}
		case "tool_use":
			id, _ := blk["id"].(string)
			name, _ := blk["name"].(string)
			if id == "" || name == "" {
				continue
			}
			argsJSON := "{}"
			if in, ok := blk["input"]; ok && in != nil {
				if b, err := json.Marshal(in); err == nil {
					argsJSON = string(b)
				}
			}
			calls = append(calls, oaiToolCall{
				ID:   id,
				Type: "function",
				Function: oaiToolFunction{
					Name:      name,
					Arguments: argsJSON,
				},
			})
		}
	}
	return strings.Join(texts, "\n"), calls
}

// ---- Tool definitions, permission gating, and execution --------------------

func openAIToolDefinitions() []map[string]any {
	return []map[string]any{
		{
			"type": "function",
			"function": map[string]any{
				"name":        "read_file",
				"description": "Read the contents of a file on disk.",
				"parameters": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"path":       map[string]any{"type": "string", "description": "File path (relative to working directory or absolute)."},
						"start_line": map[string]any{"type": "integer", "description": "Optional 1-indexed start line."},
						"end_line":   map[string]any{"type": "integer", "description": "Optional 1-indexed end line (inclusive)."},
					},
					"required": []string{"path"},
				},
			},
		},
		{
			"type": "function",
			"function": map[string]any{
				"name":        "write_file",
				"description": "Create or overwrite a file with the given content.",
				"parameters": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"path":    map[string]any{"type": "string", "description": "File path (relative to working directory or absolute)."},
						"content": map[string]any{"type": "string", "description": "Full content to write to the file."},
					},
					"required": []string{"path", "content"},
				},
			},
		},
		{
			"type": "function",
			"function": map[string]any{
				"name":        "edit_file",
				"description": "Replace an exact substring in an existing file.",
				"parameters": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"path":     map[string]any{"type": "string", "description": "File path (relative to working directory or absolute)."},
						"old_text": map[string]any{"type": "string", "description": "Exact text to replace."},
						"new_text": map[string]any{"type": "string", "description": "Replacement text."},
					},
					"required": []string{"path", "old_text", "new_text"},
				},
			},
		},
		{
			"type": "function",
			"function": map[string]any{
				"name":        "run_command",
				"description": "Execute a shell command in the working directory.",
				"parameters": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"command":         map[string]any{"type": "string", "description": "Shell command to run."},
						"timeout_seconds": map[string]any{"type": "integer", "description": "Optional timeout in seconds (default 60, max 300)."},
					},
					"required": []string{"command"},
				},
			},
		},
		{
			"type": "function",
			"function": map[string]any{
				"name":        "list_files",
				"description": "List files and directories under a path.",
				"parameters": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"path":      map[string]any{"type": "string", "description": "Directory path (default '.')."},
						"max_depth": map[string]any{"type": "integer", "description": "Maximum traversal depth (default 3)."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": map[string]any{
				"name":        "search_files",
				"description": "Search text files for a pattern (regex or substring).",
				"parameters": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"pattern": map[string]any{"type": "string", "description": "Regex or text pattern to search for."},
						"path":    map[string]any{"type": "string", "description": "Directory or file path to search (default '.')."},
					},
					"required": []string{"pattern"},
				},
			},
		},
	}
}

func parseToolArguments(raw string) map[string]any {
	var out map[string]any
	if err := json.Unmarshal([]byte(raw), &out); err != nil || out == nil {
		return map[string]any{}
	}
	return out
}

func (b *HTTPBackend) runToolWithPermission(ctx context.Context, cwd, toolUseID, toolName string, input map[string]any) (output string, isErr bool, cancelled bool, meta []map[string]any) {
	b.mu.Lock()
	mode := b.curMode
	b.mu.Unlock()

	needsPrompt := false
	switch toolName {
	case "read_file", "list_files", "search_files":
		needsPrompt = false
	case "write_file", "edit_file":
		switch mode {
		case "plan":
			return "Permission denied: file modifications are disabled in plan mode.", true, false,
				toolResultMetaEntry(toolUseID, false, "config", "mode", "mode")
		case "accept-edits", "auto", "bypassPermissions":
			needsPrompt = false
		default:
			needsPrompt = true
		}
	case "run_command":
		switch mode {
		case "plan":
			return "Permission denied: shell commands are disabled in plan mode.", true, false,
				toolResultMetaEntry(toolUseID, false, "config", "mode", "mode")
		case "auto", "bypassPermissions":
			needsPrompt = false
		default:
			needsPrompt = true
		}
	default:
		return fmt.Sprintf("Unknown tool %q", toolName), true, false, nil
	}

	acceptSource := "config"
	if needsPrompt {
		if rule, dest, matched := b.matchRemembered(toolName, input); matched {
			acceptSource = "config"
			if b.s != nil {
				b.s.emitRelay(map[string]any{
					"relay":       "auto_allowed",
					"tool_name":   toolName,
					"rule":        rule.String(),
					"destination": dest,
				})
			}
		} else {
			dec, wasCancelled := b.requestPermission(ctx, toolUseID, toolName, input)
			if wasCancelled || dec.cancelled {
				return "", true, true, nil
			}
			if !dec.allow {
				msg := strings.TrimSpace(dec.message)
				if msg == "" {
					msg = "Permission denied by user."
				}
				return msg, true, false, toolResultMetaEntry(toolUseID, false, "user_reject", "", "")
			}
			acceptSource = "user_temporary"
		}
	}

	meta = toolResultMetaEntry(toolUseID, true, acceptSource, "", "")
	out, err := executeHTTPTool(ctx, cwd, toolName, input)
	if ctx.Err() != nil {
		return "", true, true, nil
	}
	if err != nil {
		return err.Error(), true, false, meta
	}
	return out, false, false, meta
}

func (b *HTTPBackend) requestPermission(ctx context.Context, toolUseID, toolName string, input map[string]any) (httpPermDecision, bool) {
	reqID := fmt.Sprintf("http-perm-%d", b.permSeq.Add(1))
	ch := make(chan httpPermDecision, 1)
	b.mu.Lock()
	b.pendingPerms[reqID] = ch
	b.mu.Unlock()

	defer func() {
		b.mu.Lock()
		delete(b.pendingPerms, reqID)
		b.mu.Unlock()
	}()

	reqBody := map[string]any{
		"subtype":   "can_use_tool",
		"tool_name": toolName,
		"input":     input,
	}
	if toolUseID != "" {
		reqBody["tool_use_id"] = toolUseID
	}
	b.emitJSON(map[string]any{
		"type":       "control_request",
		"request_id": reqID,
		"request":    reqBody,
	})

	select {
	case dec := <-ch:
		return dec, dec.cancelled
	case <-ctx.Done():
		b.emitJSON(map[string]any{
			"type":       "control_cancel_request",
			"request_id": reqID,
		})
		return httpPermDecision{cancelled: true}, true
	}
}

func (b *HTTPBackend) currentFolder() string {
	if b.s == nil {
		return ""
	}
	b.s.mu.Lock()
	folder := b.s.folder
	if folder == "" && b.s.meta != nil {
		folder = folderOf(b.s.meta.Cwd)
	}
	b.s.mu.Unlock()
	return folder
}

func (b *HTTPBackend) resolvedProjectRoot(folder string) string {
	if folder == "" {
		return ""
	}
	b.mu.Lock()
	if b.projectRoot != "" && b.projectRootFor == folder {
		root := b.projectRoot
		b.mu.Unlock()
		return root
	}
	b.mu.Unlock()

	root, err := settingsRoot(folder)
	if err != nil || root == "" {
		return ""
	}
	b.mu.Lock()
	b.projectRoot = root
	b.projectRootFor = folder
	b.mu.Unlock()
	return root
}

func (b *HTTPBackend) saveProjectRulesFromAnswer(line []byte) {
	proj := projectRules(line)
	if len(proj) == 0 {
		return
	}
	folder := b.currentFolder()
	root := b.resolvedProjectRoot(folder)
	if root == "" {
		return
	}
	_ = saveProjectRules(root, proj)
}

func (b *HTTPBackend) matchRemembered(toolName string, input map[string]any) (keptRule, string, bool) {
	if b.s == nil {
		return keptRule{}, "", false
	}
	b.s.mu.Lock()
	dir := b.s.dir
	var sid string
	if b.s.meta != nil {
		sid = b.s.meta.SessionID
	}
	folder := b.s.folder
	if folder == "" && b.s.meta != nil {
		folder = folderOf(b.s.meta.Cwd)
	}
	b.s.mu.Unlock()
	if folder == "" {
		return keptRule{}, "", false
	}
	sessAllow := loadRules(dir, sid, folder)
	var projAllow, projDeny []keptRule
	if root := b.resolvedProjectRoot(folder); root != "" {
		projAllow, projDeny = loadProjectRules(root)
	}
	return matchRememberedRule(sessAllow, projAllow, projDeny, toolName, input, folder)
}

func resolveToolPath(cwd, rawPath string) (string, error) {
	p := strings.TrimSpace(rawPath)
	if p == "" {
		return "", errors.New("path is required")
	}
	if filepath.IsAbs(p) {
		return filepath.Clean(p), nil
	}
	if cwd == "" {
		return filepath.Abs(p)
	}
	return filepath.Clean(filepath.Join(cwd, p)), nil
}

func intArg(input map[string]any, key string) int {
	v, ok := input[key]
	if !ok || v == nil {
		return 0
	}
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	case int64:
		return int(n)
	default:
		return 0
	}
}

func executeHTTPTool(ctx context.Context, cwd, name string, input map[string]any) (string, error) {
	switch name {
	case "read_file":
		p, err := resolveToolPath(cwd, fmt.Sprint(input["path"]))
		if err != nil {
			return "", err
		}
		data, err := os.ReadFile(p)
		if err != nil {
			return "", err
		}
		text := string(data)
		startLine := intArg(input, "start_line")
		endLine := intArg(input, "end_line")
		if startLine > 0 || endLine > 0 {
			lines := strings.Split(text, "\n")
			if startLine < 1 {
				startLine = 1
			}
			if endLine <= 0 || endLine > len(lines) {
				endLine = len(lines)
			}
			if startLine > len(lines) {
				return "", nil
			}
			text = strings.Join(lines[startLine-1:endLine], "\n")
		}
		return clipHeadTail(text, httpMaxToolOutput), nil

	case "write_file":
		rawPath, _ := input["path"].(string)
		content, _ := input["content"].(string)
		p, err := resolveToolPath(cwd, rawPath)
		if err != nil {
			return "", err
		}
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			return "", err
		}
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			return "", err
		}
		return fmt.Sprintf("Wrote %d bytes to %s", len(content), p), nil

	case "edit_file":
		rawPath, _ := input["path"].(string)
		oldText, _ := input["old_text"].(string)
		newText, _ := input["new_text"].(string)
		if oldText == "" {
			return "", errors.New("old_text must be non-empty")
		}
		p, err := resolveToolPath(cwd, rawPath)
		if err != nil {
			return "", err
		}
		data, err := os.ReadFile(p)
		if err != nil {
			return "", err
		}
		orig := string(data)
		if !strings.Contains(orig, oldText) {
			return "", errors.New("old_text not found in file")
		}
		updated := strings.Replace(orig, oldText, newText, 1)
		if err := os.WriteFile(p, []byte(updated), 0o644); err != nil {
			return "", err
		}
		return fmt.Sprintf("Edited %s", p), nil

	case "run_command":
		command, _ := input["command"].(string)
		if strings.TrimSpace(command) == "" {
			return "", errors.New("command is required")
		}
		timeout := httpDefaultCmdTimeout
		if secs := intArg(input, "timeout_seconds"); secs > 0 {
			timeout = time.Duration(secs) * time.Second
			if timeout > httpMaxCmdTimeout {
				timeout = httpMaxCmdTimeout
			}
		}
		cmdCtx, cancel := context.WithTimeout(ctx, timeout)
		defer cancel()

		var cmd *exec.Cmd
		if runtime.GOOS == "windows" {
			cmd = exec.CommandContext(cmdCtx, "cmd", "/C", command)
		} else {
			cmd = exec.CommandContext(cmdCtx, "sh", "-c", command)
		}
		if cwd != "" {
			cmd.Dir = cwd
		}
		cmd.Env = childEnv()
		cmd.SysProcAttr = childAttr()

		var outBuf bytes.Buffer
		cmd.Stdout = &outBuf
		cmd.Stderr = &outBuf

		if err := cmd.Start(); err != nil {
			return "", err
		}
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()

		var waitErr error
		select {
		case waitErr = <-done:
		case <-cmdCtx.Done():
			if cmd.Process != nil {
				killGroup(cmd.Process.Pid, true)
			}
			waitErr = <-done
			if ctx.Err() != nil {
				return "", ctx.Err()
			}
			return fmt.Sprintf("Command timed out after %v\n%s", timeout, clipHeadTail(outBuf.String(), httpMaxToolOutput)), errors.New("command timed out")
		}

		out := clipHeadTail(outBuf.String(), httpMaxToolOutput)
		if waitErr != nil {
			var ee *exec.ExitError
			if errors.As(waitErr, &ee) {
				return fmt.Sprintf("Exit code %d:\n%s", ee.ExitCode(), out), fmt.Errorf("exit code %d: %s", ee.ExitCode(), out)
			}
			return out, waitErr
		}
		return out, nil

	case "list_files":
		rawPath, _ := input["path"].(string)
		if strings.TrimSpace(rawPath) == "" {
			rawPath = "."
		}
		root, err := resolveToolPath(cwd, rawPath)
		if err != nil {
			return "", err
		}
		maxDepth := intArg(input, "max_depth")
		if maxDepth <= 0 {
			maxDepth = 3
		}
		if maxDepth > 10 {
			maxDepth = 10
		}
		var entries []string
		walkErr := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if path == root {
				return nil
			}
			rel, rerr := filepath.Rel(root, path)
			if rerr != nil {
				return nil
			}
			if d.IsDir() && (d.Name() == ".git" || d.Name() == "node_modules") {
				return filepath.SkipDir
			}
			depth := strings.Count(filepath.ToSlash(rel), "/") + 1
			if depth > maxDepth {
				if d.IsDir() {
					return filepath.SkipDir
				}
				return nil
			}
			if len(entries) >= httpMaxListEntries {
				return filepath.SkipAll
			}
			label := filepath.ToSlash(rel)
			if d.IsDir() {
				label += "/"
			}
			entries = append(entries, label)
			return nil
		})
		if walkErr != nil && !errors.Is(walkErr, filepath.SkipAll) {
			return "", walkErr
		}
		return strings.Join(entries, "\n"), nil

	case "search_files":
		pattern, _ := input["pattern"].(string)
		if pattern == "" {
			return "", errors.New("pattern is required")
		}
		re, err := regexp.Compile(pattern)
		if err != nil {
			re = regexp.MustCompile(regexp.QuoteMeta(pattern))
		}
		rawPath, _ := input["path"].(string)
		if strings.TrimSpace(rawPath) == "" {
			rawPath = "."
		}
		root, err := resolveToolPath(cwd, rawPath)
		if err != nil {
			return "", err
		}
		var matches []string
		walkErr := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if d.IsDir() {
				if d.Name() == ".git" || d.Name() == "node_modules" {
					return filepath.SkipDir
				}
				return nil
			}
			info, ierr := d.Info()
			if ierr != nil || info.Size() > httpMaxSearchFileSize {
				return nil
			}
			data, rerr := os.ReadFile(path)
			if rerr != nil {
				return nil
			}
			probe := data
			if len(probe) > 512 {
				probe = probe[:512]
			}
			if bytes.IndexByte(probe, 0) >= 0 {
				return nil
			}
			rel, _ := filepath.Rel(root, path)
			if rel == "" || rel == "." {
				rel = filepath.Base(path)
			}
			lines := strings.Split(string(data), "\n")
			for i, line := range lines {
				if re.MatchString(line) {
					matches = append(matches, fmt.Sprintf("%s:%d: %s", filepath.ToSlash(rel), i+1, strings.TrimRight(line, "\r")))
					if len(matches) >= httpMaxSearchMatches {
						return filepath.SkipAll
					}
				}
			}
			return nil
		})
		if walkErr != nil && !errors.Is(walkErr, filepath.SkipAll) {
			return "", walkErr
		}
		if len(matches) == 0 {
			return "No matches found.", nil
		}
		return clipHeadTail(strings.Join(matches, "\n"), httpMaxToolOutput), nil

	default:
		return "", fmt.Errorf("unknown tool %q", name)
	}
}
