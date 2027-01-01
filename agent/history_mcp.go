package main

// `mcp-history`: per-tab read-only stdio MCP server ("wren-history") exposing
// `tab_history_search` and `tab_history_range` strictly scoped to
// `agentDir(ws, tab)/ledger.jsonl` (#1413). Both ClaudeBackend (`mcp.json`)
// and ACPBackend (`mcpServers` on `session/new` and `session/load`) attach it
// automatically so an agent can retrieve earlier turns across backend switches
// or log rotations without bloating every prompt.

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
	"sync"
	"unicode/utf8"
)

const (
	historyServerName         = "wren-history"
	historyRangeMaxBytes      = 16 << 10 // 16 KiB max JSON payload for tab_history_range
	historySearchDefaultLimit = 20
	historySearchMaxLimit     = 50
	historySearchSnippetRunes = 200
)

const historyInstructions = "Read-only conversation ledger for this tab (across all backends and turns, " +
	"including turns before backend switches or log rotation). Use tab_history_search to locate earlier " +
	"turns by keyword, and tab_history_range to read entries by sequence range [from_seq, to_seq]. " +
	"Entries marked clipped:true had oversized text or tool output truncated in the compact ledger."

// HistorySearchMatch is one keyword match returned by tab_history_search.
type HistorySearchMatch struct {
	Seq     int64  `json:"seq"`
	Backend string `json:"backend"`
	Role    string `json:"role"`
	Clipped bool   `json:"clipped"`
	Snippet string `json:"snippet"`
}

// HistorySearchResult is the JSON payload returned by tab_history_search.
type HistorySearchResult struct {
	Matches      []HistorySearchMatch `json:"matches"`
	TotalMatches int                  `json:"total_matches"`
}

// HistoryRangeResult is the JSON payload returned by tab_history_range.
type HistoryRangeResult struct {
	Entries   []LedgerEntry `json:"entries"`
	Truncated bool          `json:"truncated"`
	NextSeq   int64         `json:"next_seq"`
}

// selfAgentExe returns os.Executable() when running as the compiled helper
// binary (e.g. jeansh-agent), and ("", false) when running inside an in-process
// `go test` binary (*.test / *.test.exe) that does not dispatch subcommands.
func selfAgentExe() (string, bool) {
	exe, err := os.Executable()
	if err != nil || exe == "" {
		return "", false
	}
	base := strings.ToLower(filepath.Base(exe))
	if strings.HasSuffix(base, ".test") || strings.HasSuffix(base, ".test.exe") {
		return "", false
	}
	return exe, true
}

// acpHistoryMCPServers returns the ACP `mcpServers` list for `session/new` and
// `session/load`, attaching the per-tab read-only `wren-history` server when
// ws and tab are valid IDs and JEANSH_AGENT_HISTORY_MCP != "off".
func acpHistoryMCPServers(ws, tab string) []any {
	if os.Getenv("JEANSH_AGENT_HISTORY_MCP") == "off" || !validID(ws) || !validID(tab) {
		return []any{}
	}
	exe, ok := selfAgentExe()
	if !ok {
		return []any{}
	}
	return []any{
		map[string]any{
			"name":    historyServerName,
			"command": exe,
			"args":    []string{"mcp-history", "--ws", ws, "--tab", tab},
			"env":     []any{},
		},
	}
}

func historyTools() []map[string]any {
	return []map[string]any{
		{
			"name":        "tab_history_search",
			"description": "Case-insensitive keyword search over this tab's canonical conversation ledger (across Claude and Antigravity turns).",
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"query": map[string]any{
						"type":        "string",
						"description": "Case-insensitive keyword or phrase to search for",
					},
					"limit": map[string]any{
						"type":        "integer",
						"description": "Maximum matches to return (default 20, max 50)",
					},
				},
				"required": []string{"query"},
			},
		},
		{
			"name":        "tab_history_range",
			"description": "Read canonical ledger entries for this tab in [from_seq, to_seq], capped at 16 KiB per response. When truncated is true, call again with from_seq = next_seq.",
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"from_seq": map[string]any{
						"type":        "integer",
						"description": "Inclusive start sequence number (>= 0)",
					},
					"to_seq": map[string]any{
						"type":        "integer",
						"description": "Inclusive end sequence number (>= from_seq)",
					},
				},
				"required": []string{"from_seq", "to_seq"},
			},
		},
	}
}

type historyMCPServer struct {
	ws, tab string
	outMu   sync.Mutex
	out     io.Writer
}

func newHistoryMCPServer(ws, tab string, out io.Writer) *historyMCPServer {
	return &historyMCPServer{ws: ws, tab: tab, out: out}
}

func (s *historyMCPServer) send(v map[string]any) {
	v["jsonrpc"] = "2.0"
	line, _ := json.Marshal(v)
	s.outMu.Lock()
	defer s.outMu.Unlock()
	_, _ = s.out.Write(append(line, '\n'))
}

func (s *historyMCPServer) reply(id json.RawMessage, result any) {
	s.send(map[string]any{"id": id, "result": result})
}

func (s *historyMCPServer) sendError(id json.RawMessage, code int, message string) {
	s.send(map[string]any{
		"id": id,
		"error": map[string]any{
			"code":    code,
			"message": message,
		},
	})
}

func (s *historyMCPServer) handle(line []byte) {
	var m struct {
		ID     json.RawMessage `json:"id"`
		Method string          `json:"method"`
		Params json.RawMessage `json:"params"`
	}
	if json.Unmarshal(line, &m) != nil || m.Method == "" {
		return
	}
	trimmedID := bytes.TrimSpace(m.ID)
	hasID := len(trimmedID) > 0 && !bytes.Equal(trimmedID, []byte("null"))

	switch m.Method {
	case "initialize":
		if !hasID {
			return
		}
		var p struct {
			ProtocolVersion string `json:"protocolVersion"`
		}
		_ = json.Unmarshal(m.Params, &p)
		if p.ProtocolVersion == "" {
			p.ProtocolVersion = "2025-06-18"
		}
		s.reply(m.ID, map[string]any{
			"protocolVersion": p.ProtocolVersion,
			"capabilities":    map[string]any{"tools": map[string]any{}},
			"serverInfo":      map[string]any{"name": historyServerName, "version": Version},
			"instructions":    historyInstructions,
		})
	case "ping":
		if hasID {
			s.reply(m.ID, map[string]any{})
		}
	case "tools/list":
		if hasID {
			s.reply(m.ID, map[string]any{"tools": historyTools()})
		}
	case "tools/call":
		if !hasID {
			return
		}
		var p struct {
			Name      string          `json:"name"`
			Arguments json.RawMessage `json:"arguments"`
		}
		if json.Unmarshal(m.Params, &p) != nil || p.Name == "" {
			s.sendError(m.ID, -32602, "Invalid params")
			return
		}
		text, failed := s.callTool(p.Name, p.Arguments)
		s.reply(m.ID, map[string]any{
			"content": []map[string]any{{"type": "text", "text": text}},
			"isError": failed,
		})
	default:
		// Surprise B2: Antigravity (`agy acp`) probes non-standard methods like
		// `server/discover` before `initialize` and sends notifications without
		// an ID (`notifications/initialized`, `notifications/roots/list_changed`).
		// Reply cleanly with -32601 Method not found when an ID is present and
		// silently ignore unknown notifications without an ID.
		if hasID {
			s.sendError(m.ID, -32601, "Method not found")
		}
	}
}

func (s *historyMCPServer) callTool(name string, rawArgs json.RawMessage) (string, bool) {
	switch name {
	case "tab_history_search":
		var args struct {
			Query string `json:"query"`
			Limit *int   `json:"limit"`
		}
		if len(bytes.TrimSpace(rawArgs)) > 0 && json.Unmarshal(rawArgs, &args) != nil {
			return "invalid arguments for tab_history_search", true
		}
		q := strings.TrimSpace(args.Query)
		if q == "" {
			return "query is required", true
		}
		limit := historySearchDefaultLimit
		if args.Limit != nil {
			limit = *args.Limit
		}
		res, err := searchTabLedger(s.ws, s.tab, q, limit)
		if err != nil {
			return err.Error(), true
		}
		b, err := json.Marshal(res)
		if err != nil {
			return err.Error(), true
		}
		return string(b), false

	case "tab_history_range":
		var args struct {
			FromSeq *int64 `json:"from_seq"`
			ToSeq   *int64 `json:"to_seq"`
		}
		if len(bytes.TrimSpace(rawArgs)) > 0 && json.Unmarshal(rawArgs, &args) != nil {
			return "invalid arguments for tab_history_range", true
		}
		if args.FromSeq == nil || args.ToSeq == nil {
			return "from_seq and to_seq are required", true
		}
		if *args.FromSeq < 0 || *args.ToSeq < *args.FromSeq {
			return "invalid sequence range: require 0 <= from_seq <= to_seq", true
		}
		res, err := readTabLedgerRange(s.ws, s.tab, *args.FromSeq, *args.ToSeq, historyRangeMaxBytes)
		if err != nil {
			return err.Error(), true
		}
		b, err := json.Marshal(res)
		if err != nil {
			return err.Error(), true
		}
		return string(b), false

	default:
		return fmt.Sprintf("unknown tool %q", name), true
	}
}

func cmdMCPHistory(args []string) int {
	fs := newFlags("mcp-history")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	if err := fs.Parse(args); err != nil || !validID(*ws) || !validID(*tab) {
		return fail(exitUsage, "mcp-history: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	s := newHistoryMCPServer(*ws, *tab, os.Stdout)
	in := bufio.NewReaderSize(os.Stdin, 64<<10)
	for {
		line, err := readLine(in, maxBridgeLine)
		if err != nil {
			break
		}
		s.handle(line)
	}
	return 0
}

// ---- Scoped ledger queries (agentDir(ws, tab)/ledger.jsonl ONLY) -----------

func scopedTabLedgerPath(ws, tab string) (string, error) {
	if !validID(ws) || !validID(tab) {
		return "", errors.New("invalid workspace or tab id")
	}
	return ledgerPath(agentDir(ws, tab)), nil
}

// searchTabLedger performs a case-insensitive keyword search strictly over
// agentDir(ws, tab)/ledger.jsonl, returning up to limit matches (default 20,
// max 50) along with total_matches.
func searchTabLedger(ws, tab, query string, limit int) (HistorySearchResult, error) {
	path, err := scopedTabLedgerPath(ws, tab)
	if err != nil {
		return HistorySearchResult{}, err
	}
	q := strings.TrimSpace(query)
	if q == "" {
		return HistorySearchResult{}, errors.New("query is required")
	}
	if limit <= 0 {
		limit = historySearchDefaultLimit
	}
	if limit > historySearchMaxLimit {
		limit = historySearchMaxLimit
	}

	out := HistorySearchResult{Matches: []HistorySearchMatch{}}
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return out, nil
		}
		return out, err
	}
	defer f.Close()

	qLow := strings.ToLower(q)
	words := strings.Fields(qLow)
	if len(words) == 0 {
		return out, nil
	}

	br := bufio.NewReaderSize(f, 256<<10)
	for {
		line, rerr := br.ReadBytes('\n')
		line = bytes.TrimSpace(line)
		if len(line) > 0 {
			var e LedgerEntry
			if json.Unmarshal(line, &e) == nil {
				role, text := extractLedgerEntryText(e)
				if text != "" {
					textLow := strings.ToLower(text)
					matched := true
					for _, w := range words {
						if !strings.Contains(textLow, w) {
							matched = false
							break
						}
					}
					if matched {
						out.TotalMatches++
						if len(out.Matches) < limit {
							needle := qLow
							if !strings.Contains(textLow, needle) {
								needle = words[0]
							}
							out.Matches = append(out.Matches, HistorySearchMatch{
								Seq:     e.Seq,
								Backend: normalizeBackend(e.Backend),
								Role:    role,
								Clipped: e.Clipped,
								Snippet: buildHistorySnippet(text, needle, historySearchSnippetRunes),
							})
						}
					}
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

// readTabLedgerRange reads entries in [fromSeq, toSeq] strictly from
// agentDir(ws, tab)/ledger.jsonl, capping the serialized JSON response payload
// at maxBytes (16 KiB by default) and returning (truncated=true, next_seq) when
// more matching entries remain.
func readTabLedgerRange(ws, tab string, fromSeq, toSeq int64, maxBytes int) (HistoryRangeResult, error) {
	path, err := scopedTabLedgerPath(ws, tab)
	if err != nil {
		return HistoryRangeResult{}, err
	}
	if fromSeq < 0 || toSeq < fromSeq {
		return HistoryRangeResult{}, errors.New("invalid sequence range")
	}
	if maxBytes <= 0 {
		maxBytes = historyRangeMaxBytes
	}

	res := HistoryRangeResult{Entries: []LedgerEntry{}}
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return res, nil
		}
		return res, err
	}
	defer f.Close()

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
				if e.Seq >= fromSeq && e.Seq <= toSeq {
					probe := HistoryRangeResult{
						Entries:   append(append([]LedgerEntry(nil), res.Entries...), e),
						Truncated: true,
						NextSeq:   e.Seq + 1,
					}
					b, merr := json.Marshal(probe)
					if merr == nil && len(b) <= maxBytes {
						res.Entries = append(res.Entries, e)
					} else if len(res.Entries) == 0 {
						// Guarantee forward progress even if a single entry's
						// 16 KiB text block + JSON framing slightly exceeds maxBytes.
						res.Entries = append(res.Entries, shrinkLedgerEntryToFit(e, maxBytes))
					} else {
						res.Truncated = true
						res.NextSeq = e.Seq
						return res, nil
					}
				}
			}
		}
		if rerr != nil {
			if errors.Is(rerr, io.EOF) {
				return res, nil
			}
			return res, rerr
		}
	}
}

func shrinkLedgerEntryToFit(e LedgerEntry, maxBytes int) LedgerEntry {
	budget := max(maxBytes-1024, 256)
	e.Clipped = true
	if e.Message != nil && len(e.Message.Content) > 0 {
		if e.OriginalBytes == 0 {
			e.OriginalBytes = len(e.Message.Content)
		}
		_, text := extractLedgerEntryText(e)
		if e.OriginalBytes < len(text) {
			e.OriginalBytes = len(text)
		}
		clipped := clipHeadTail(text, budget)
		b, _ := json.Marshal(clipped)
		msgCopy := *e.Message
		msgCopy.Content = b
		e.Message = &msgCopy
	}
	if len(e.Error) > budget/2 {
		if e.OriginalBytes == 0 {
			e.OriginalBytes = len(e.Error)
		}
		e.Error = clipHeadTail(e.Error, budget/2)
	}
	return e
}

func extractLedgerEntryText(e LedgerEntry) (role string, text string) {
	if e.Message != nil {
		role = e.Message.Role
		if role == "" {
			role = e.Type
		}
		trimmed := bytes.TrimSpace(e.Message.Content)
		if len(trimmed) == 0 {
			return role, ""
		}
		if trimmed[0] == '"' {
			var s string
			if json.Unmarshal(trimmed, &s) == nil {
				return role, s
			}
		}
		var blocks []map[string]any
		if json.Unmarshal(trimmed, &blocks) == nil {
			var parts []string
			for _, blk := range blocks {
				kind, _ := blk["type"].(string)
				switch kind {
				case "text":
					if s, _ := blk["text"].(string); s != "" {
						parts = append(parts, s)
					}
				case "tool_use":
					name, _ := blk["name"].(string)
					inBytes, _ := json.Marshal(blk["input"])
					parts = append(parts, "[tool_use "+name+"] "+string(inBytes))
				case "tool_result":
					if s := extractToolResultText(blk["content"]); s != "" {
						parts = append(parts, s)
					}
				case "image":
					if src, ok := blk["source"].(map[string]any); ok {
						if p, _ := src["path"].(string); p != "" {
							parts = append(parts, "[image "+p+"]")
						}
					}
				}
			}
			return role, strings.Join(parts, "\n")
		}
		return role, string(trimmed)
	}

	switch e.Type {
	case "result":
		var parts []string
		if e.Outcome != "" {
			parts = append(parts, e.Outcome)
		}
		if e.Error != "" {
			parts = append(parts, e.Error)
		}
		return "result", strings.Join(parts, ": ")
	case "system":
		var parts []string
		if e.Subtype != "" {
			parts = append(parts, e.Subtype)
		}
		if e.FromBackend != "" || e.ToBackend != "" {
			parts = append(parts, e.FromBackend+" -> "+e.ToBackend)
		}
		if e.Reason != "" {
			parts = append(parts, e.Reason)
		}
		return "system", strings.Join(parts, " ")
	default:
		return e.Type, ""
	}
}

func extractToolResultText(raw any) string {
	switch v := raw.(type) {
	case string:
		return v
	case []any:
		var parts []string
		for _, item := range v {
			blk, ok := item.(map[string]any)
			if !ok {
				continue
			}
			switch blk["type"] {
			case "text":
				if s, _ := blk["text"].(string); s != "" {
					parts = append(parts, s)
				}
			case "image":
				if src, ok := blk["source"].(map[string]any); ok {
					if p, _ := src["path"].(string); p != "" {
						parts = append(parts, "[image "+p+"]")
					}
				}
			}
		}
		return strings.Join(parts, "\n")
	default:
		if raw == nil {
			return ""
		}
		b, _ := json.Marshal(raw)
		return string(b)
	}
}

func buildHistorySnippet(text, needleLow string, maxRunes int) string {
	clean := strings.Join(strings.Fields(text), " ")
	runes := []rune(clean)
	if len(runes) <= maxRunes || maxRunes <= 0 {
		return clean
	}
	low := strings.ToLower(clean)
	idx := strings.Index(low, needleLow)
	matchRune := 0
	if idx > 0 {
		matchRune = min(utf8.RuneCountInString(low[:idx]), len(runes))
	}
	needleRunes := utf8.RuneCountInString(needleLow)
	half := max((maxRunes-needleRunes)/2, 16)
	start := max(0, matchRune-half)
	end := min(len(runes), start+maxRunes)
	if end-start < maxRunes {
		start = max(0, end-maxRunes)
	}
	out := string(runes[start:end])
	if start > 0 {
		out = "..." + out
	}
	if end < len(runes) {
		out = out + "..."
	}
	return out
}
