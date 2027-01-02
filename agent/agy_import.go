package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// agySession represents one discovered Antigravity (agy) conversation.
type agySession struct {
	SessionID string
	Cwd       string
	Name      string
	UpdatedAt int64 // unix milliseconds
	State     string
	Status    string
	Live      bool
	Busy      bool
}

type agyConvRow struct {
	ID        string
	Status    string
	Title     string
	UpdatedAt int64
}

var agyConvLineRe = regexp.MustCompile(`^([A-Za-z0-9._-]+)\s+\S+\s+\S+\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+(\S+)\s*(.*)$`)

func sameDirPath(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	ca, cb := filepath.Clean(a), filepath.Clean(b)
	if ca == cb {
		return true
	}
	ra, erra := filepath.EvalSymlinks(ca)
	rb, errb := filepath.EvalSymlinks(cb)
	return erra == nil && errb == nil && ra == rb
}

// agyStatusFlags maps `agy conversations list` STATUS column values to Wren's
// live/busy/state representation.
func agyStatusFlags(status string) (live, busy bool, state string) {
	s := strings.ToLower(strings.TrimSpace(status))
	switch s {
	case "active", "working", "busy", "running":
		return true, true, "active"
	case "waiting", "blocked":
		return true, false, "blocked"
	case "idle", "done", "stopped", "":
		return false, false, "done"
	default:
		return false, false, s
	}
}

// agyConversationsList runs the official `agy conversations list --limit 0 --sort age`
// CLI command and parses its tabular output.
func agyConversationsList() (map[string]agyConvRow, error) {
	bin, _, err := findAgySource()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "conversations", "list", "--limit", "0", "--sort", "age")
	cmd.Env = childEnv()
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("agy conversations list failed: %v %s", err, bytes.TrimSpace(errb.Bytes()))
	}
	rows := map[string]agyConvRow{}
	sc := bufio.NewScanner(&out)
	headerSeen := false
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		if !headerSeen {
			if strings.HasPrefix(line, "ID") && strings.Contains(line, "STATUS") {
				headerSeen = true
			}
			continue
		}
		m := agyConvLineRe.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		id := m[1]
		modStr := strings.Join(strings.Fields(m[2]), " ")
		status := m[3]
		title := strings.TrimSpace(m[4])
		if title == "(untitled)" {
			title = ""
		}
		var updatedAt int64
		if t, perr := time.ParseInLocation("2006-01-02 15:04", modStr, time.Local); perr == nil {
			updatedAt = t.UnixMilli()
		}
		rows[id] = agyConvRow{
			ID:        id,
			Status:    status,
			Title:     title,
			UpdatedAt: updatedAt,
		}
	}
	return rows, nil
}

// acpSessionList queries the official ACP `session/list` RPC via `agy acp --stdio`.
func acpSessionList(cwd string) ([]agySession, error) {
	bin, _, err := findAgySource()
	if err != nil {
		return nil, err
	}
	workDir := cwd
	if workDir == "" {
		workDir = home()
	}
	if st, err := os.Stat(workDir); err != nil || !st.IsDir() {
		workDir = home()
	}

	args := acpDefaultArgs()
	cmd := exec.Command(bin, args...)
	cmd.Dir = workDir
	cmd.Env = childEnv()
	cmd.SysProcAttr = childAttr()

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	var errb bytes.Buffer
	cmd.Stderr = &errb
	if err := cmd.Start(); err != nil {
		return nil, err
	}

	client := newACPClient(stdin, stdout, nil, nil)
	defer func() {
		_ = client.Close()
		done := make(chan struct{})
		go func() {
			_ = cmd.Wait()
			close(done)
		}()
		select {
		case <-done:
		case <-time.After(1 * time.Second):
			if cmd.Process != nil {
				killGroup(cmd.Process.Pid, true)
			}
			<-done
		}
	}()

	initCtx, initCancel := context.WithTimeout(context.Background(), 15*time.Second)
	var initRes struct {
		AgentCapabilities struct {
			SessionCapabilities struct {
				List json.RawMessage `json:"list"`
			} `json:"sessionCapabilities"`
			SessionCapabilitiesSnake struct {
				List json.RawMessage `json:"list"`
			} `json:"session_capabilities"`
		} `json:"agentCapabilities"`
	}
	initErr := client.Call(initCtx, "initialize", map[string]any{
		"protocolVersion":    1,
		"clientCapabilities": map[string]any{},
		"clientInfo": map[string]any{
			"name":    "wren",
			"version": Version,
		},
	}, &initRes)
	initCancel()
	if initErr != nil {
		return nil, formatACPError("initialize", initErr)
	}

	// If the server explicitly omits sessionCapabilities.list (and snake_case
	// equivalent), avoid treating -32601 as fatal.
	hasListCap := len(initRes.AgentCapabilities.SessionCapabilities.List) > 0 ||
		len(initRes.AgentCapabilities.SessionCapabilitiesSnake.List) > 0

	var out []agySession
	seen := map[string]bool{}
	cursor := ""
	for page := 0; page < 20; page++ {
		params := map[string]any{}
		if cwd != "" {
			params["cwd"] = cwd
		}
		if cursor != "" {
			params["cursor"] = cursor
		}
		callCtx, callCancel := context.WithTimeout(context.Background(), 15*time.Second)
		var res struct {
			Sessions []struct {
				SessionID string `json:"sessionId"`
				Cwd       string `json:"cwd"`
				Title     string `json:"title"`
				UpdatedAt string `json:"updatedAt"`
			} `json:"sessions"`
			NextCursor string `json:"nextCursor"`
		}
		callErr := client.Call(callCtx, "session/list", params, &res)
		callCancel()
		if callErr != nil {
			var ae *acpError
			if errors.As(callErr, &ae) && ae.Code == -32601 && !hasListCap {
				return nil, nil
			}
			return nil, formatACPError("session/list", callErr)
		}
		for _, s := range res.Sessions {
			if !validAnySession(s.SessionID) || s.Cwd == "" || seen[s.SessionID] {
				continue
			}
			if cwd != "" && !sameDirPath(s.Cwd, cwd) {
				continue
			}
			seen[s.SessionID] = true
			var updatedMs int64
			if s.UpdatedAt != "" {
				if t, perr := time.Parse(time.RFC3339Nano, s.UpdatedAt); perr == nil {
					updatedMs = t.UnixMilli()
				}
			}
			out = append(out, agySession{
				SessionID: s.SessionID,
				Cwd:       s.Cwd,
				Name:      strings.TrimSpace(plainName(s.Title)),
				UpdatedAt: updatedMs,
				State:     "done",
			})
		}
		if res.NextCursor == "" || res.NextCursor == cursor {
			break
		}
		cursor = res.NextCursor
	}
	return out, nil
}

// listAgySessions discovers existing agy sessions via official ACP
// `session/list` enriched with `agy conversations list --limit 0 --sort age`
// live/idle statuses.
func listAgySessions(cwd string) ([]agySession, error) {
	if _, _, err := findAgySource(); err != nil {
		return nil, err
	}
	var (
		convRows map[string]agyConvRow
		convErr  error
		acpRows  []agySession
		acpErr   error
		wg       sync.WaitGroup
	)
	wg.Add(2)
	go func() {
		defer wg.Done()
		convRows, convErr = agyConversationsList()
	}()
	go func() {
		defer wg.Done()
		acpRows, acpErr = acpSessionList(cwd)
	}()
	wg.Wait()

	if acpErr != nil && convErr != nil {
		return nil, acpErr
	}

	seen := map[string]bool{}
	out := make([]agySession, 0, len(acpRows))
	for _, s := range acpRows {
		seen[s.SessionID] = true
		if row, ok := convRows[s.SessionID]; ok {
			live, busy, state := agyStatusFlags(row.Status)
			s.Live = live
			s.Busy = busy
			s.State = state
			s.Status = row.Status
			if s.Name == "" && row.Title != "" {
				s.Name = strings.TrimSpace(plainName(row.Title))
			}
			if s.UpdatedAt == 0 && row.UpdatedAt > 0 {
				s.UpdatedAt = row.UpdatedAt
			}
		}
		out = append(out, s)
	}

	// If closed.json remembers a workspace cwd for an agy conversation that
	// session/list did not return (e.g. an older agy CLI without session/list),
	// include it when it has a transcript.
	for _, c := range readClosed() {
		if seen[c.Session] || normalizeBackend(c.Backend) != BackendAgy || !validAnySession(c.Session) {
			continue
		}
		if cwd != "" && !sameDirPath(expandHome(c.Cwd), cwd) {
			continue
		}
		row, inConv := convRows[c.Session]
		if !inConv && !c.hasTranscript() {
			continue
		}
		seen[c.Session] = true
		live, busy, state := agyStatusFlags(row.Status)
		name := c.Name
		if name == "" {
			name = strings.TrimSpace(plainName(row.Title))
		}
		updatedAt := c.At
		if row.UpdatedAt > updatedAt {
			updatedAt = row.UpdatedAt
		}
		out = append(out, agySession{
			SessionID: c.Session,
			Cwd:       expandHome(c.Cwd),
			Name:      name,
			UpdatedAt: updatedAt,
			State:     state,
			Status:    row.Status,
			Live:      live,
			Busy:      busy,
		})
	}
	return out, nil
}

// agySessionStatus checks whether session exists and is currently active in
// `agy`. It probes the fast `agy conversations list` first and falls back to
// ACP `session/list` when needed.
func agySessionStatus(session string) (*agySession, error) {
	if !validSessionForBackend(BackendAgy, session) {
		return nil, nil
	}
	convRows, convErr := agyConversationsList()
	if convErr == nil {
		if row, ok := convRows[session]; ok {
			live, busy, state := agyStatusFlags(row.Status)
			return &agySession{
				SessionID: session,
				Name:      strings.TrimSpace(plainName(row.Title)),
				UpdatedAt: row.UpdatedAt,
				State:     state,
				Status:    row.Status,
				Live:      live,
				Busy:      busy,
			}, nil
		}
	}
	acpRows, acpErr := acpSessionList("")
	if acpErr != nil {
		if convErr != nil {
			return nil, acpErr
		}
		return nil, nil
	}
	for i := range acpRows {
		if acpRows[i].SessionID == session {
			if row, ok := convRows[session]; ok {
				live, busy, state := agyStatusFlags(row.Status)
				acpRows[i].Live = live
				acpRows[i].Busy = busy
				acpRows[i].State = state
				acpRows[i].Status = row.Status
			}
			return &acpRows[i], nil
		}
	}
	return nil, nil
}

// ---- Read-only agy transcript_full.jsonl mapping ---------------------------

// findAgyTranscriptBySession returns the read-only path to agy's
// transcript_full.jsonl for session if it exists as a regular file.
func findAgyTranscriptBySession(session string) string {
	if !validAnySession(session) {
		return ""
	}
	p := filepath.Join(home(), ".gemini", "antigravity-cli", "brain", session, ".system_generated", "logs", "transcript_full.jsonl")
	if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() && st.Size() > 0 {
		return p
	}
	return ""
}

func agyTranscriptCachePath(session string) string {
	return filepath.Join(indexDir(), session+".agy.jsonl")
}

func agyTranscriptCacheMetaPath(session string) string {
	return filepath.Join(indexDir(), session+".agy.meta")
}

// findAgyTranscriptCached materializes a read-only Claude-shaped JSONL file
// under indexDir() from agy's transcript_full.jsonl so transcript.go and
// history.go can page/read it without modifying agy's own files.
func findAgyTranscriptCached(session string) string {
	src := findAgyTranscriptBySession(session)
	if src == "" {
		return ""
	}
	st, err := os.Stat(src)
	if err != nil {
		return ""
	}
	stamp := fmt.Sprintf("%d:%d", st.Size(), st.ModTime().UnixNano())
	dst := agyTranscriptCachePath(session)
	metaPath := agyTranscriptCacheMetaPath(session)
	if curStamp, err := os.ReadFile(metaPath); err == nil && string(curStamp) == stamp {
		if dstSt, err := os.Stat(dst); err == nil && dstSt.Mode().IsRegular() && dstSt.Size() > 0 {
			return dst
		}
	}
	lines, err := convertAgyTranscriptFile(session, src)
	if err != nil || len(lines) == 0 {
		return ""
	}
	if err := mkPrivDirs(stateRoot(), indexDir()); err != nil {
		return ""
	}
	var buf bytes.Buffer
	for _, l := range lines {
		buf.Write(l)
		buf.WriteByte('\n')
	}
	if err := writeFileAtomic(dst, buf.Bytes()); err != nil {
		return ""
	}
	_ = writeFileAtomic(metaPath, []byte(stamp))
	return dst
}

func deterministicUUID(seed string, seq int64) string {
	sum := sha256.Sum256([]byte(fmt.Sprintf("%s:%d", seed, seq)))
	h := hex.EncodeToString(sum[:16])
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:32]
}

var (
	agyUserReqRe   = regexp.MustCompile(`(?s)<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>`)
	agyMetaTagRe   = regexp.MustCompile(`(?s)<(?:ADDITIONAL_METADATA|USER_SETTINGS_CHANGE)>.*?</(?:ADDITIONAL_METADATA|USER_SETTINGS_CHANGE)>`)
)

func extractAgyUserText(raw string) string {
	if m := agyUserReqRe.FindStringSubmatch(raw); m != nil {
		return strings.TrimSpace(m[1])
	}
	cleaned := agyMetaTagRe.ReplaceAllString(raw, "")
	return strings.TrimSpace(cleaned)
}

type agyTranscriptStep struct {
	StepIndex int    `json:"step_index"`
	Source    string `json:"source"`
	Type      string `json:"type"`
	Status    string `json:"status"`
	CreatedAt string `json:"created_at"`
	Model     string `json:"model"`
	Content   string `json:"content"`
	ExitCode  *int   `json:"exit_code"`
	ToolCalls []struct {
		Name string         `json:"name"`
		Args map[string]any `json:"args"`
	} `json:"tool_calls"`
}

func convertAgyTranscriptFile(session, srcPath string) ([][]byte, error) {
	f, err := os.Open(srcPath)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	var out [][]byte
	var pendingToolIDs []string
	var seq int64
	br := bufio.NewReaderSize(f, 1<<20)
	for {
		line, rerr := br.ReadBytes('\n')
		line = bytes.TrimSpace(line)
		if len(line) > 0 {
			var step agyTranscriptStep
			if json.Unmarshal(line, &step) == nil {
				switch step.Type {
				case "USER_INPUT":
					text := extractAgyUserText(step.Content)
					if text != "" {
						seq++
						b, merr := json.Marshal(map[string]any{
							"type":      "user",
							"uuid":      deterministicUUID(session, seq),
							"timestamp": step.CreatedAt,
							"message": map[string]any{
								"role":    "user",
								"content": text,
							},
						})
						if merr == nil {
							out = append(out, b)
						}
					}
				case "PLANNER_RESPONSE":
					var blocks []map[string]any
					if txt := strings.TrimSpace(step.Content); txt != "" {
						blocks = append(blocks, map[string]any{
							"type": "text",
							"text": step.Content,
						})
					}
					for idx, tc := range step.ToolCalls {
						argsRaw, _ := json.Marshal(tc.Args)
						mappedName, mappedInput := mapACPToolCall("", tc.Name, argsRaw, "")
						id := fmt.Sprintf("agy-step-%d-%d", step.StepIndex, idx)
						blocks = append(blocks, map[string]any{
							"type":  "tool_use",
							"id":    id,
							"name":  mappedName,
							"input": mappedInput,
						})
						pendingToolIDs = append(pendingToolIDs, id)
					}
					if len(blocks) > 0 {
						seq++
						msg := map[string]any{
							"role":    "assistant",
							"content": blocks,
						}
						if step.Model != "" {
							msg["model"] = step.Model
						}
						b, merr := json.Marshal(map[string]any{
							"type":      "assistant",
							"uuid":      deterministicUUID(session, seq),
							"timestamp": step.CreatedAt,
							"message":   msg,
						})
						if merr == nil {
							out = append(out, b)
						}
					}
				case "GENERIC":
					if step.Source == "MODEL" && len(pendingToolIDs) > 0 {
						id := pendingToolIDs[0]
						pendingToolIDs = pendingToolIDs[1:]
						isErr := step.ExitCode != nil && *step.ExitCode != 0
						seq++
						b, merr := json.Marshal(map[string]any{
							"type":      "user",
							"uuid":      deterministicUUID(session, seq),
							"timestamp": step.CreatedAt,
							"message": map[string]any{
								"role": "user",
								"content": []map[string]any{{
									"type":        "tool_result",
									"tool_use_id": id,
									"content":     step.Content,
									"is_error":    isErr,
								}},
							},
						})
						if merr == nil {
							out = append(out, b)
						}
					}
				}
			}
		}
		if rerr != nil {
			break
		}
	}
	return out, nil
}

// ---- ACP session/load replay -> ledger.jsonl collector ---------------------

type acpReplayKind int

const (
	acpReplayUser acpReplayKind = iota
	acpReplayAgentText
	acpReplayToolGroup
)

type acpReplayTool struct {
	state  *acpToolState
	failed bool
}

type acpReplayStep struct {
	kind      acpReplayKind
	text      strings.Builder
	messageID string
	toolOrder []string
	tools     map[string]*acpReplayTool
}

type acpReplayCollector struct {
	steps []*acpReplayStep
}

func newACPReplayCollector() *acpReplayCollector {
	return &acpReplayCollector{}
}

func (c *acpReplayCollector) addUserText(text string) {
	if text == "" {
		return
	}
	if n := len(c.steps); n > 0 && c.steps[n-1].kind == acpReplayUser {
		c.steps[n-1].text.WriteString(text)
		return
	}
	s := &acpReplayStep{kind: acpReplayUser}
	s.text.WriteString(text)
	c.steps = append(c.steps, s)
}

func (c *acpReplayCollector) addAgentText(text, messageID string) {
	if text == "" {
		return
	}
	if n := len(c.steps); n > 0 && c.steps[n-1].kind == acpReplayAgentText {
		last := c.steps[n-1]
		if messageID == "" || last.messageID == "" || last.messageID == messageID {
			if last.messageID == "" {
				last.messageID = messageID
			}
			last.text.WriteString(text)
			return
		}
	}
	s := &acpReplayStep{kind: acpReplayAgentText, messageID: messageID}
	s.text.WriteString(text)
	c.steps = append(c.steps, s)
}

func (c *acpReplayCollector) findTool(id string) *acpReplayTool {
	for i := len(c.steps) - 1; i >= 0; i-- {
		if c.steps[i].kind == acpReplayToolGroup {
			if t, ok := c.steps[i].tools[id]; ok {
				return t
			}
		}
	}
	return nil
}

func (c *acpReplayCollector) ensureToolGroup() *acpReplayStep {
	if n := len(c.steps); n > 0 && c.steps[n-1].kind == acpReplayToolGroup {
		return c.steps[n-1]
	}
	s := &acpReplayStep{
		kind:  acpReplayToolGroup,
		tools: map[string]*acpReplayTool{},
	}
	c.steps = append(c.steps, s)
	return s
}

func (c *acpReplayCollector) addToolCall(raw json.RawMessage) {
	var tc struct {
		ToolCallID string          `json:"toolCallId"`
		Title      string          `json:"title"`
		Kind       string          `json:"kind"`
		Status     string          `json:"status"`
		RawInput   json.RawMessage `json:"rawInput"`
		RawOutput  json.RawMessage `json:"rawOutput"`
		Locations  []struct {
			Path string `json:"path"`
			Line int    `json:"line,omitempty"`
		} `json:"locations"`
		Content []json.RawMessage `json:"content"`
	}
	if json.Unmarshal(raw, &tc) != nil || tc.ToolCallID == "" {
		return
	}
	name, input := mapACPToolCall(tc.Kind, tc.Title, tc.RawInput, firstLocationPath(tc.Locations))
	parts := formatACPToolContent(tc.Content)
	rt := c.findTool(tc.ToolCallID)
	if rt == nil {
		grp := c.ensureToolGroup()
		rt = &acpReplayTool{
			state: &acpToolState{
				id:    tc.ToolCallID,
				name:  name,
				title: tc.Title,
				kind:  tc.Kind,
				input: input,
			},
		}
		grp.tools[tc.ToolCallID] = rt
		grp.toolOrder = append(grp.toolOrder, tc.ToolCallID)
	} else if hasNonEmptyJSONObject(tc.RawInput) {
		rt.state.name = name
		rt.state.input = input
	}
	if len(parts) > 0 {
		rt.state.parts = append(rt.state.parts, parts...)
	}
	if len(tc.RawOutput) > 0 && string(tc.RawOutput) != "null" {
		rt.state.rawOutput = append(json.RawMessage(nil), tc.RawOutput...)
	}
	if tc.Status == "failed" {
		rt.failed = true
	}
	if tc.Status == "completed" || tc.Status == "failed" {
		rt.state.emittedResult = true
	}
}

func (c *acpReplayCollector) addToolCallUpdate(raw json.RawMessage) {
	var upd struct {
		ToolCallID string          `json:"toolCallId"`
		Title      string          `json:"title"`
		Kind       string          `json:"kind"`
		Status     string          `json:"status"`
		RawInput   json.RawMessage `json:"rawInput"`
		RawOutput  json.RawMessage `json:"rawOutput"`
		Locations  []struct {
			Path string `json:"path"`
			Line int    `json:"line,omitempty"`
		} `json:"locations"`
		Content []json.RawMessage `json:"content"`
	}
	if json.Unmarshal(raw, &upd) != nil || upd.ToolCallID == "" {
		return
	}
	parts := formatACPToolContent(upd.Content)
	rt := c.findTool(upd.ToolCallID)
	if rt == nil {
		grp := c.ensureToolGroup()
		name, input := mapACPToolCall(upd.Kind, upd.Title, upd.RawInput, firstLocationPath(upd.Locations))
		rt = &acpReplayTool{
			state: &acpToolState{
				id:    upd.ToolCallID,
				name:  name,
				title: upd.Title,
				kind:  upd.Kind,
				input: input,
			},
		}
		grp.tools[upd.ToolCallID] = rt
		grp.toolOrder = append(grp.toolOrder, upd.ToolCallID)
	} else if hasNonEmptyJSONObject(upd.RawInput) {
		kind := upd.Kind
		if kind == "" {
			kind = rt.state.kind
		}
		title := upd.Title
		if title == "" {
			title = rt.state.title
		}
		name, input := mapACPToolCall(kind, title, upd.RawInput, firstLocationPath(upd.Locations))
		rt.state.name = name
		rt.state.input = input
	}
	if len(parts) > 0 {
		rt.state.parts = append(rt.state.parts, parts...)
	}
	if len(upd.RawOutput) > 0 && string(upd.RawOutput) != "null" {
		rt.state.rawOutput = append(json.RawMessage(nil), upd.RawOutput...)
	}
	if upd.Status == "failed" {
		rt.failed = true
	}
	if upd.Status == "completed" || upd.Status == "failed" {
		rt.state.emittedResult = true
	}
}

func (c *acpReplayCollector) toLedgerEntries(sessionID, model string) []LedgerEntry {
	if len(c.steps) == 0 {
		return nil
	}
	ts := now()
	var entries []LedgerEntry
	var seq int64
	for _, step := range c.steps {
		switch step.kind {
		case acpReplayUser:
			text := step.text.String()
			if text == "" {
				continue
			}
			rawContent, _ := json.Marshal(text)
			cm, ok := compactMessage(rawContent, "user")
			if !ok {
				continue
			}
			seq++
			entries = append(entries, LedgerEntry{
				Seq:           seq,
				Backend:       BackendAgy,
				Timestamp:     ts,
				TS:            ts,
				UUID:          deterministicUUID(sessionID, seq),
				Type:          "user",
				SessionID:     sessionID,
				Clipped:       cm.clipped,
				OriginalBytes: cm.origBytes,
				Message: &LedgerMessage{
					Role:    "user",
					Content: cm.content,
				},
			})
		case acpReplayAgentText:
			text := step.text.String()
			if text == "" {
				continue
			}
			rawContent, _ := json.Marshal([]map[string]any{{"type": "text", "text": text}})
			cm, ok := compactMessage(rawContent, "assistant")
			if !ok {
				continue
			}
			seq++
			entries = append(entries, LedgerEntry{
				Seq:           seq,
				Backend:       BackendAgy,
				Timestamp:     ts,
				TS:            ts,
				UUID:          deterministicUUID(sessionID, seq),
				Type:          "assistant",
				SessionID:     sessionID,
				Clipped:       cm.clipped,
				OriginalBytes: cm.origBytes,
				Message: &LedgerMessage{
					Role:    "assistant",
					Model:   model,
					Content: cm.content,
				},
			})
		case acpReplayToolGroup:
			if len(step.toolOrder) == 0 {
				continue
			}
			var useBlocks []map[string]any
			var resBlocks []map[string]any
			for _, id := range step.toolOrder {
				rt := step.tools[id]
				if rt == nil || rt.state == nil {
					continue
				}
				input := rt.state.input
				if input == nil {
					input = map[string]any{}
				}
				useBlocks = append(useBlocks, map[string]any{
					"type":  "tool_use",
					"id":    rt.state.id,
					"name":  rt.state.name,
					"input": input,
				})
				resBlocks = append(resBlocks, map[string]any{
					"type":        "tool_result",
					"tool_use_id": rt.state.id,
					"content":     finalizeToolResult(rt.state),
					"is_error":    rt.failed,
				})
			}
			if len(useBlocks) > 0 {
				rawUse, _ := json.Marshal(useBlocks)
				if cm, ok := compactMessage(rawUse, "assistant"); ok {
					seq++
					entries = append(entries, LedgerEntry{
						Seq:           seq,
						Backend:       BackendAgy,
						Timestamp:     ts,
						TS:            ts,
						UUID:          deterministicUUID(sessionID, seq),
						Type:          "assistant",
						SessionID:     sessionID,
						Clipped:       cm.clipped,
						OriginalBytes: cm.origBytes,
						Message: &LedgerMessage{
							Role:    "assistant",
							Model:   model,
							Content: cm.content,
						},
					})
				}
			}
			if len(resBlocks) > 0 {
				rawRes, _ := json.Marshal(resBlocks)
				if cm, ok := compactMessage(rawRes, "user"); ok {
					seq++
					entries = append(entries, LedgerEntry{
						Seq:           seq,
						Backend:       BackendAgy,
						Timestamp:     ts,
						TS:            ts,
						UUID:          deterministicUUID(sessionID, seq),
						Type:          "user",
						SessionID:     sessionID,
						Clipped:       cm.clipped,
						OriginalBytes: cm.origBytes,
						Message: &LedgerMessage{
							Role:    "user",
							Content: cm.content,
						},
					})
				}
			}
		}
	}
	if len(entries) > 0 {
		seq++
		entries = append(entries, LedgerEntry{
			Seq:       seq,
			Backend:   BackendAgy,
			Timestamp: ts,
			TS:        ts,
			UUID:      deterministicUUID(sessionID, seq),
			Type:      "result",
			Subtype:   "success",
			Outcome:   LedgerOutcomeCompleted,
			SessionID: sessionID,
		})
	}
	return entries
}
