package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"
)

const (
	ledgerFile               = "ledger.jsonl"
	ledgerMaxTextBytes       = 16 << 10 // head+tail clip for plain user/assistant text blocks
	ledgerMaxToolResultBytes = 4 << 10  // head+tail clip for verbose tool_result content
	ledgerMaxToolInputBytes  = 16 << 10 // head+tail clip for large tool_use input strings
	ledgerMaxErrorBytes      = 1 << 10  // head+tail clip for result error summaries

	LedgerOutcomeCompleted   = "completed"
	LedgerOutcomeRateLimited = "rate_limited"
	LedgerOutcomeError       = "error"
	LedgerOutcomeInterrupted = "interrupted"

	LedgerSubtypeReset           = "ledger_reset"
	LedgerSubtypeBackendSwitched = "backend_switched"
)

// LedgerEntry is one canonical, compact, append-only record in
// agentDir(ws, tab)/ledger.jsonl. It is both:
//   - directly readable by history.go, transcript.go, search.go, and prompts.go
//     (carrying type, uuid, timestamp, and Claude-shaped message {role, content}), and
//   - self-describing for multi-backend delta handover (#1419) via monotonic seq,
//     originating backend tag, turn result outcome, and boundary markers.
type LedgerEntry struct {
	Seq           int64           `json:"seq"`
	Backend       string          `json:"backend"`
	Timestamp     string          `json:"timestamp"`
	TS            string          `json:"ts,omitempty"`
	UUID          string          `json:"uuid"`
	Type          string          `json:"type"`
	Subtype       string          `json:"subtype,omitempty"`
	Outcome       string          `json:"outcome,omitempty"`
	Clipped       bool            `json:"clipped,omitempty"`
	OriginalBytes int             `json:"original_bytes,omitempty"`
	SessionID     string          `json:"session_id,omitempty"`
	IsAPIError    bool            `json:"isApiErrorMessage,omitempty"`
	IsError       bool            `json:"is_error,omitempty"`
	Error         string          `json:"error,omitempty"`
	FromBackend   string          `json:"from_backend,omitempty"`
	ToBackend     string          `json:"to_backend,omitempty"`
	Reason        string          `json:"reason,omitempty"`
	Message       *LedgerMessage  `json:"message,omitempty"`
	ToolUseResult json.RawMessage `json:"toolUseResult,omitempty"`
}

// LedgerMessage matches the standard Claude/history {role, model, content} shape.
type LedgerMessage struct {
	Role    string          `json:"role"`
	Model   string          `json:"model,omitempty"`
	Content json.RawMessage `json:"content"`
}

// ledgerPath returns the canonical ledger.jsonl path for an agent directory.
func ledgerPath(dir string) string {
	return filepath.Join(dir, ledgerFile)
}

// ledgerExists reports whether dir/ledger.jsonl exists as a non-empty regular file.
func ledgerExists(dir string) bool {
	if dir == "" {
		return false
	}
	st, err := os.Stat(ledgerPath(dir))
	return err == nil && st.Mode().IsRegular() && st.Size() > 0
}

// validAnySession accepts any safe session identifier across all backends:
// Claude UUIDs as well as opaque ACP/agy session identifiers ([A-Za-z0-9._-]{1,128}).
func validAnySession(s string) bool {
	if s == "" || s == "." || s == ".." {
		return false
	}
	return validSessionForBackend(BackendAgy, s)
}

// ledgerLastSeq returns the highest seq recorded in dir/ledger.jsonl (0 if none).
func ledgerLastSeq(dir string) int64 {
	if dir == "" {
		return 0
	}
	f, err := os.Open(ledgerPath(dir))
	if err != nil {
		return 0
	}
	defer f.Close()
	br := bufio.NewReaderSize(f, 256<<10)
	var last int64
	for {
		line, err := br.ReadBytes('\n')
		line = bytes.TrimSpace(line)
		if len(line) > 0 {
			var probe struct {
				Seq int64 `json:"seq"`
			}
			if json.Unmarshal(line, &probe) == nil && probe.Seq > last {
				last = probe.Seq
			}
		}
		if err != nil {
			return last
		}
	}
}

// readLedgerAfter returns all LedgerEntry records in dir/ledger.jsonl whose
// seq is strictly greater than afterSeq, in append order. Returns (nil, nil)
// when ledger.jsonl does not exist yet.
func readLedgerAfter(dir string, afterSeq int64) ([]LedgerEntry, error) {
	if dir == "" {
		return nil, nil
	}
	f, err := os.Open(ledgerPath(dir))
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	defer f.Close()

	var out []LedgerEntry
	br := bufio.NewReaderSize(f, 256<<10)
	for {
		line, rerr := br.ReadBytes('\n')
		line = bytes.TrimSpace(line)
		if len(line) > 0 {
			var e LedgerEntry
			if json.Unmarshal(line, &e) == nil {
				if e.Timestamp == "" && e.TS != "" {
					e.Timestamp = e.TS
				}
				if e.TS == "" && e.Timestamp != "" {
					e.TS = e.Timestamp
				}
				if e.Seq > afterSeq {
					out = append(out, e)
				}
			}
		}
		if rerr != nil {
			if errors.Is(rerr, io.EOF) {
				return out, nil
			}
			return out, rerr
		}
	}
}

// readLedgerSinceLastReset returns entries with seq > afterSeq starting after
// the latest ledger_reset boundary marker (if any appeared after afterSeq).
// Useful for delta handover (#1419) so turns before /clear are not re-injected.
func readLedgerSinceLastReset(dir string, afterSeq int64) ([]LedgerEntry, error) {
	entries, err := readLedgerAfter(dir, afterSeq)
	if err != nil || len(entries) == 0 {
		return entries, err
	}
	lastReset := -1
	for i, e := range entries {
		if e.Type == "system" && e.Subtype == LedgerSubtypeReset {
			lastReset = i
		}
	}
	if lastReset >= 0 {
		return entries[lastReset+1:], nil
	}
	return entries, nil
}

// appendLedgerEntry appends a single normalized LedgerEntry line to
// dir/ledger.jsonl (creating the file with mode 0600 if needed).
func appendLedgerEntry(dir string, entry LedgerEntry) error {
	if dir == "" {
		return nil
	}
	raw, err := marshalLedgerEntry(entry)
	if err != nil {
		return err
	}
	f, err := os.OpenFile(ledgerPath(dir), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	_, werr := f.Write(raw)
	cerr := f.Close()
	if werr != nil {
		return werr
	}
	return cerr
}

func marshalLedgerEntry(entry LedgerEntry) ([]byte, error) {
	if entry.Timestamp == "" && entry.TS != "" {
		entry.Timestamp = entry.TS
	}
	if entry.Timestamp == "" {
		entry.Timestamp = now()
	}
	if entry.TS == "" {
		entry.TS = entry.Timestamp
	}
	if entry.UUID == "" {
		entry.UUID = uuidV4()
	}
	entry.Backend = normalizeBackend(entry.Backend)
	b, err := json.Marshal(entry)
	if err != nil {
		return nil, err
	}
	return append(b, '\n'), nil
}

// findLedgerBySession locates the non-empty ledger.jsonl of the agent tab that
// owns session (matching either meta.SessionID or any entry of meta.BackendSessions).
func findLedgerBySession(session string) string {
	if !validAnySession(session) {
		return ""
	}
	wss, err := os.ReadDir(agentsRoot())
	if err != nil {
		return ""
	}
	var bestPath string
	var bestMod int64
	for _, w := range wss {
		if !w.IsDir() || !validID(w.Name()) {
			continue
		}
		tabs, err := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		if err != nil {
			continue
		}
		for _, t := range tabs {
			if !t.IsDir() || !validID(t.Name()) {
				continue
			}
			dir := agentDir(w.Name(), t.Name())
			lp := ledgerPath(dir)
			st, err := os.Stat(lp)
			if err != nil || !st.Mode().IsRegular() || st.Size() == 0 {
				continue
			}
			m, err := readMeta(dir)
			if err != nil {
				continue
			}
			matched := m.SessionID == session
			if !matched {
				for _, bsid := range m.BackendSessions {
					if bsid == session {
						matched = true
						break
					}
				}
			}
			if !matched {
				continue
			}
			mod := st.ModTime().UnixNano()
			if bestPath == "" || mod > bestMod {
				bestPath = lp
				bestMod = mod
			}
		}
	}
	return bestPath
}

// resolveLedgerPath returns the tab's non-empty ledger.jsonl path when known
// from (ws, tab) or by resolving session through meta.json / BackendSessions.
func resolveLedgerPath(ws, tab, session string) string {
	if validID(ws) && validID(tab) {
		if dir := agentDir(ws, tab); ledgerExists(dir) {
			return ledgerPath(dir)
		}
	}
	if session != "" {
		return findLedgerBySession(session)
	}
	return ""
}

// resolveConversationFile returns the canonical conversation file for a tab or
// session: ledger.jsonl when present and non-empty, falling back to Claude's
// native ~/.claude/projects/*/<session>.jsonl or agy's transcript_full.jsonl
// (read-only) when no ledger exists yet.
func resolveConversationFile(ws, tab, session string) (path string, isLedger bool) {
	if lp := resolveLedgerPath(ws, tab, session); lp != "" {
		return lp, true
	}
	if validSession(session) {
		if p := findTranscriptBySession(session); p != "" {
			return p, false
		}
	}
	if validAnySession(session) {
		if p := findAgyTranscriptCached(session); p != "" {
			return p, false
		}
	}
	return "", false
}

// ---- Compaction helpers (images -> pictures/<sha256>, head+tail clipping) ---

// clipHeadTail keeps s unchanged when len(s) <= maxBytes; otherwise it retains
// valid-UTF-8 head and tail slices around "\n[... truncated N chars ...]\n"
// so the returned string never exceeds maxBytes (for maxBytes >= 64).
func clipHeadTail(s string, maxBytes int) string {
	if maxBytes <= 0 || len(s) <= maxBytes {
		return s
	}
	const minMarkerBudget = 64
	if maxBytes < minMarkerBudget {
		return trimUTF8Prefix(s, maxBytes)
	}
	// Reserve room for the marker (worst-case ~48 bytes) and split remaining
	// bytes evenly between head and tail.
	half := (maxBytes - 48) / 2
	if half < 16 {
		half = 16
	}
	head := trimUTF8Prefix(s, half)
	tail := trimUTF8Suffix(s, half)
	if len(head)+len(tail) >= len(s) {
		return s
	}
	omittedChars := utf8.RuneCountInString(s[len(head) : len(s)-len(tail)])
	if omittedChars <= 0 {
		return s
	}
	marker := fmt.Sprintf("\n[... truncated %d chars ...]\n", omittedChars)
	if len(head)+len(marker)+len(tail) > maxBytes {
		avail := maxBytes - len(marker)
		if avail < 0 {
			return trimUTF8Prefix(s, maxBytes)
		}
		head = trimUTF8Prefix(s, avail/2)
		tail = trimUTF8Suffix(s, avail-len(head))
		omittedChars = utf8.RuneCountInString(s[len(head) : len(s)-len(tail)])
		marker = fmt.Sprintf("\n[... truncated %d chars ...]\n", omittedChars)
	}
	return head + marker + tail
}

func trimUTF8Prefix(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	n := maxBytes
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

func trimUTF8Suffix(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	start := len(s) - maxBytes
	for start < len(s) && !utf8.RuneStart(s[start]) {
		start++
	}
	return s[start:]
}

// compactImageBlock replaces inline base64 data inside an image block with a
// pictures/<sha256> reference saved via savePicture.
func compactImageBlock(blk map[string]any) map[string]any {
	out := make(map[string]any, len(blk))
	for k, v := range blk {
		out[k] = v
	}
	src, ok := blk["source"].(map[string]any)
	if !ok {
		return out
	}
	newSrc := make(map[string]any, len(src)+2)
	for k, v := range src {
		newSrc[k] = v
	}
	if data, _ := src["data"].(string); data != "" {
		if ref, ok := savePicture(data); ok {
			newSrc["ref"] = ref
			newSrc["path"] = "pictures/" + ref
		}
		newSrc["data"] = ""
		newSrc["omitted"] = true
	} else if ref, _ := src["ref"].(string); ref != "" {
		if _, hasPath := newSrc["path"]; !hasPath {
			newSrc["path"] = "pictures/" + ref
		}
	}
	out["source"] = newSrc
	return out
}

// compactToolResultContent caps verbose tool_result content (string or block
// array) to ledgerMaxToolResultBytes and strips any inline base64 images.
func compactToolResultContent(raw any) any {
	out, _, _ := compactToolResultContentStats(raw)
	return out
}

func compactToolResultContentStats(raw any) (compacted any, clipped bool, origBytes int) {
	switch v := raw.(type) {
	case string:
		c := clipHeadTail(v, ledgerMaxToolResultBytes)
		return c, c != v, len(v)
	case []any:
		out := make([]any, 0, len(v))
		budget := ledgerMaxToolResultBytes
		for _, item := range v {
			blk, ok := item.(map[string]any)
			if !ok {
				continue
			}
			switch blk["type"] {
			case "image":
				out = append(out, compactImageBlock(blk))
			case "text":
				txt, _ := blk["text"].(string)
				origBytes += len(txt)
				if budget <= 0 {
					if len(txt) > 0 {
						clipped = true
					}
					continue
				}
				c := clipHeadTail(txt, budget)
				if c != txt {
					clipped = true
				}
				budget -= len(c)
				cp := make(map[string]any, len(blk))
				for k, val := range blk {
					cp[k] = val
				}
				cp["text"] = c
				out = append(out, cp)
			default:
				out = append(out, blk)
			}
		}
		return out, clipped, origBytes
	default:
		if raw == nil {
			return "", false, 0
		}
		b, err := json.Marshal(raw)
		if err != nil {
			return "", false, 0
		}
		s := string(b)
		c := clipHeadTail(s, ledgerMaxToolResultBytes)
		return c, c != s, len(s)
	}
}

// compactToolUseInput caps oversized string fields inside a tool_use input map
// so huge file writes do not bloat ledger.jsonl while preserving paths/metadata.
func compactToolUseInput(raw any) any {
	out, _, _ := compactToolUseInputStats(raw)
	return out
}

func compactToolUseInputStats(raw any) (compacted any, clipped bool, origBytes int) {
	m, ok := raw.(map[string]any)
	if !ok {
		return raw, false, 0
	}
	out := make(map[string]any, len(m))
	for k, v := range m {
		switch val := v.(type) {
		case string:
			origBytes += len(val)
			c := clipHeadTail(val, ledgerMaxToolInputBytes)
			if c != val {
				clipped = true
			}
			out[k] = c
		case map[string]any:
			sub, subClipped, subBytes := compactToolUseInputStats(val)
			origBytes += subBytes
			if subClipped {
				clipped = true
			}
			out[k] = sub
		default:
			out[k] = v
		}
	}
	return out, clipped, origBytes
}

type compactedMessage struct {
	content       json.RawMessage
	hasToolResult bool
	clipped       bool
	origBytes     int
}

// compactMessageContent compacts a user or assistant message content payload
// (string or block array). Returns (compacted, hasToolResult, keep).
func compactMessageContent(raw json.RawMessage, role string) (json.RawMessage, bool, bool) {
	cm, ok := compactMessage(raw, role)
	return cm.content, cm.hasToolResult, ok
}

// compactMessage compacts a user or assistant message content payload and
// records whether any text, tool_result, or tool_use input was truncated along
// with the unclipped byte length (for LedgerEntry.Clipped / OriginalBytes).
func compactMessage(raw json.RawMessage, role string) (compactedMessage, bool) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return compactedMessage{}, false
	}
	if trimmed[0] == '"' {
		var s string
		if json.Unmarshal(trimmed, &s) != nil || s == "" {
			return compactedMessage{}, false
		}
		c := clipHeadTail(s, ledgerMaxTextBytes)
		b, err := json.Marshal(c)
		if err != nil {
			return compactedMessage{}, false
		}
		clipped := c != s
		origBytes := 0
		if clipped {
			origBytes = len(s)
		}
		return compactedMessage{
			content:   b,
			clipped:   clipped,
			origBytes: origBytes,
		}, true
	}
	var blocks []map[string]any
	if json.Unmarshal(trimmed, &blocks) != nil {
		return compactedMessage{}, false
	}
	kept := make([]map[string]any, 0, len(blocks))
	hasToolResult := false
	clipped := false
	totalBytes := 0
	for _, blk := range blocks {
		kind, _ := blk["type"].(string)
		switch kind {
		case "thinking", "redacted_thinking":
			// Drop verbose reasoning/signature blocks from compact ledger.
			continue
		case "text":
			txt, _ := blk["text"].(string)
			if txt == "" {
				continue
			}
			totalBytes += len(txt)
			c := clipHeadTail(txt, ledgerMaxTextBytes)
			if c != txt {
				clipped = true
			}
			cp := make(map[string]any, len(blk))
			for k, v := range blk {
				cp[k] = v
			}
			cp["text"] = c
			kept = append(kept, cp)
		case "image":
			kept = append(kept, compactImageBlock(blk))
		case "tool_use":
			cp := make(map[string]any, len(blk))
			for k, v := range blk {
				cp[k] = v
			}
			if in, ok := blk["input"]; ok {
				sub, subClipped, subBytes := compactToolUseInputStats(in)
				totalBytes += subBytes
				if subClipped {
					clipped = true
				}
				cp["input"] = sub
			}
			kept = append(kept, cp)
		case "tool_result":
			hasToolResult = true
			cp := make(map[string]any, len(blk))
			for k, v := range blk {
				cp[k] = v
			}
			sub, subClipped, subBytes := compactToolResultContentStats(blk["content"])
			totalBytes += subBytes
			if subClipped {
				clipped = true
			}
			cp["content"] = sub
			kept = append(kept, cp)
		default:
			if role == "assistant" {
				// Assistant ledger entries only retain text, tool_use, and image blocks.
				continue
			}
			kept = append(kept, blk)
		}
	}
	if len(kept) == 0 {
		return compactedMessage{hasToolResult: hasToolResult}, false
	}
	b, err := json.Marshal(kept)
	if err != nil {
		return compactedMessage{hasToolResult: hasToolResult}, false
	}
	origBytes := 0
	if clipped {
		origBytes = totalBytes
	}
	return compactedMessage{
		content:       b,
		hasToolResult: hasToolResult,
		clipped:       clipped,
		origBytes:     origBytes,
	}, true
}

// isClearCommand reports whether raw user content represents a /clear command.
func isClearCommand(content json.RawMessage) bool {
	trimmed := bytes.TrimSpace(content)
	if len(trimmed) == 0 {
		return false
	}
	checkText := func(s string) bool {
		t := strings.TrimSpace(s)
		if t == "/clear" {
			return true
		}
		if m := commandNameRe.FindStringSubmatch(t); m != nil {
			cmd := "/" + strings.TrimPrefix(strings.TrimSpace(m[1]), "/")
			return cmd == "/clear"
		}
		return false
	}
	if trimmed[0] == '"' {
		var s string
		return json.Unmarshal(trimmed, &s) == nil && checkText(s)
	}
	var blocks []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(trimmed, &blocks) != nil {
		return false
	}
	var texts []string
	for _, b := range blocks {
		if b.Type == "text" && strings.TrimSpace(b.Text) != "" {
			texts = append(texts, b.Text)
		} else if b.Type == "image" {
			return false
		}
	}
	return len(texts) == 1 && checkText(texts[0])
}

// ---- Server integration helpers (mu held) ----------------------------------

func (s *server) nextLedgerSeqLocked(relaySeq uint64) int64 {
	return max(int64(relaySeq), s.ledgerSeq+1)
}

func (s *server) appendLedgerLocked(entry LedgerEntry) {
	if s.dir == "" {
		return
	}
	if entry.Backend == "" {
		entry.Backend = s.backendIDLocked()
	}
	if entry.SessionID == "" && s.meta != nil {
		entry.SessionID = s.meta.SessionID
	}
	if entry.Seq > s.ledgerSeq {
		s.ledgerSeq = entry.Seq
	}
	_ = appendLedgerEntry(s.dir, entry)
}

func ledgerUUID(existing string) string {
	if parseUUID(existing) != ([16]byte{}) {
		return existing
	}
	return uuidV4()
}

// recordLedgerUserLocked records a raw user input message into ledger.jsonl at
// the given relay seq (or next monotonic ledger seq), returning the seq used.
func (s *server) recordLedgerUserLocked(seq uint64, line []byte) int64 {
	var msg struct {
		UUID    string `json:"uuid"`
		Message struct {
			Role    string          `json:"role"`
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &msg) != nil || len(msg.Message.Content) == 0 {
		return max(int64(seq), s.ledgerSeq)
	}
	lseq := s.nextLedgerSeqLocked(seq)
	if isClearCommand(msg.Message.Content) {
		s.appendLedgerLocked(LedgerEntry{
			Seq:     lseq,
			UUID:    ledgerUUID(msg.UUID),
			Type:    "system",
			Subtype: LedgerSubtypeReset,
			Reason:  "clear",
		})
		return lseq
	}
	cm, ok := compactMessage(msg.Message.Content, "user")
	if !ok {
		return max(int64(seq), s.ledgerSeq)
	}
	s.appendLedgerLocked(LedgerEntry{
		Seq:           lseq,
		UUID:          ledgerUUID(msg.UUID),
		Type:          "user",
		Clipped:       cm.clipped,
		OriginalBytes: cm.origBytes,
		Message: &LedgerMessage{
			Role:    "user",
			Content: cm.content,
		},
	})
	return lseq
}

// appendLedgerResetLocked writes a ledger_reset boundary marker at the next seq.
func (s *server) appendLedgerResetLocked(reason string) {
	s.appendLedgerLocked(LedgerEntry{
		Seq:     s.nextLedgerSeqLocked(s.seq),
		Type:    "system",
		Subtype: LedgerSubtypeReset,
		Reason:  reason,
	})
}

// appendLedgerBackendSwitchedLocked writes a backend_switched boundary marker
// at the next seq (used by #1419 when switching active backends on a tab).
func (s *server) appendLedgerBackendSwitchedLocked(fromBackend, toBackend string) {
	s.appendLedgerLocked(LedgerEntry{
		Seq:         s.nextLedgerSeqLocked(s.seq),
		Backend:     normalizeBackend(toBackend),
		Type:        "system",
		Subtype:     LedgerSubtypeBackendSwitched,
		FromBackend: normalizeBackend(fromBackend),
		ToBackend:   normalizeBackend(toBackend),
	})
}

// classifyResultOutcome determines the canonical turn outcome for a backend
// result line before limitSeenLocked clears s.turnRate.
func (s *server) classifyResultOutcomeLocked(line []byte, p *evProbe) (outcome string, isErr bool, errText string) {
	var e struct {
		IsError bool   `json:"is_error"`
		APIErr  string `json:"api_error"`
		Status  int    `json:"api_error_status"`
		Result  string `json:"result"`
	}
	_ = json.Unmarshal(line, &e)
	isErr = e.IsError
	if isErr && e.Result != "" {
		errText = clipHeadTail(e.Result, ledgerMaxErrorBytes)
	}
	interrupted := (s.intr != nil && p.Subtype != "success") ||
		p.Subtype == "cancelled" || p.Subtype == "interrupted"
	if interrupted {
		return LedgerOutcomeInterrupted, isErr, errText
	}
	if isResultRateLimited(e.IsError, e.APIErr, e.Status, e.Result, s.turnRate, s.rateStandsLocked(), s.rate.Window) {
		return LedgerOutcomeRateLimited, true, errText
	}
	if e.IsError || p.Subtype == "error" || strings.HasPrefix(p.Subtype, "error_") {
		return LedgerOutcomeError, true, errText
	}
	return LedgerOutcomeCompleted, false, ""
}

func isResultRateLimited(isErr bool, apiErr string, status int, result string, turnRate rateInfo, rateStands bool, rateWindow string) bool {
	if !isErr {
		return false
	}
	if apiErr == "usage_limit_reached" || apiErr == "rate_limit" {
		return true
	}
	if status == 429 && (apiErr == "" && rateStands && rateWindow != "" || turnRate.Status != "" || rateWindow == "") {
		// Status 429 on a failed turn is rate-limited (covers both Claude and ACP 429s).
		return true
	}
	if turnRate.Status == "rejected" {
		return true
	}
	low := strings.ToLower(result)
	return strings.Contains(low, "usage_limit_reached") ||
		strings.Contains(low, "rate limit") ||
		strings.Contains(low, "rate_limit") ||
		strings.Contains(low, "quota exceeded") ||
		strings.Contains(low, "resource_exhausted")
}

// recordLedgerBackendLineLocked records canonical assistant, user tool_result,
// and turn result entries emitted by the active backend (claude or agy).
func (s *server) recordLedgerBackendLineLocked(seq uint64, line []byte, p *evProbe, resultOutcome string, resultIsErr bool, resultErr string) {
	if p.ParentToolUseID != "" {
		return
	}
	switch p.Type {
	case "assistant":
		var msg struct {
			UUID       string `json:"uuid"`
			IsAPIError bool   `json:"isApiErrorMessage"`
			Error      string `json:"error"`
			Message    struct {
				Role    string          `json:"role"`
				Model   string          `json:"model"`
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &msg) != nil {
			return
		}
		cm, ok := compactMessage(msg.Message.Content, "assistant")
		if !ok {
			return
		}
		s.appendLedgerLocked(LedgerEntry{
			Seq:           s.nextLedgerSeqLocked(seq),
			UUID:          ledgerUUID(msg.UUID),
			Type:          "assistant",
			Clipped:       cm.clipped,
			OriginalBytes: cm.origBytes,
			IsAPIError:    msg.IsAPIError || msg.Error != "",
			Message: &LedgerMessage{
				Role:    "assistant",
				Model:   msg.Message.Model,
				Content: cm.content,
			},
		})
	case "user":
		var msg struct {
			UUID          string          `json:"uuid"`
			ToolUseResult json.RawMessage `json:"toolUseResult"`
			Message       struct {
				Role    string          `json:"role"`
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &msg) != nil {
			return
		}
		cm, ok := compactMessage(msg.Message.Content, "user")
		if !ok || !cm.hasToolResult {
			return
		}
		entry := LedgerEntry{
			Seq:           s.nextLedgerSeqLocked(seq),
			UUID:          ledgerUUID(msg.UUID),
			Type:          "user",
			Clipped:       cm.clipped,
			OriginalBytes: cm.origBytes,
			Message: &LedgerMessage{
				Role:    "user",
				Content: cm.content,
			},
		}
		if bytes.Contains(msg.ToolUseResult, []byte(`"answers"`)) {
			entry.ToolUseResult = msg.ToolUseResult
		}
		s.appendLedgerLocked(entry)
	case "result":
		outcome := resultOutcome
		if outcome == "" {
			outcome = LedgerOutcomeCompleted
		}
		var errClipped bool
		var errOrigBytes int
		if resultIsErr && resultErr != "" {
			var probe struct {
				Result string `json:"result"`
			}
			if json.Unmarshal(line, &probe) == nil && len(probe.Result) > len(resultErr) {
				errClipped = true
				errOrigBytes = len(probe.Result)
			}
		}
		s.appendLedgerLocked(LedgerEntry{
			Seq:           s.nextLedgerSeqLocked(seq),
			Type:          "result",
			Subtype:       p.Subtype,
			Outcome:       outcome,
			Clipped:       errClipped,
			OriginalBytes: errOrigBytes,
			IsError:       resultIsErr,
			Error:         resultErr,
		})
	}
}
