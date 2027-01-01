package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestHistoryMCPFlagValidation(t *testing.T) {
	r := newRig(t)
	badCases := [][]string{
		{"mcp-history"},
		{"mcp-history", "--ws", "w"},
		{"mcp-history", "--tab", "t"},
		{"mcp-history", "--ws", "../escape", "--tab", "t"},
		{"mcp-history", "--ws", "w", "--tab", "../other"},
		{"mcp-history", "--ws", "UPPER", "--tab", "t"},
		{"mcp-history", "--ws", "w", "--tab", "t/sub"},
	}
	for _, args := range badCases {
		if _, code := r.run(nil, args...); code != exitUsage {
			t.Errorf("run(%v) exit = %d; want %d", args, code, exitUsage)
		}
	}
}

func TestHistoryMCPProtocolToolsPaginationAndIsolation(t *testing.T) {
	r := newRig(t)

	// Populate w/t1 with mixed Claude + Agy entries, including clipped entries
	// and >40 KiB of data to test 16 KiB pagination.
	dirT1 := r.agentDir("w", "t1")
	if err := os.MkdirAll(dirT1, 0o700); err != nil {
		t.Fatal(err)
	}
	// Populate sibling tab w/t2 and other workspace w2/t1 with secret markers
	// that w/t1's mcp-history server must NEVER see.
	for _, other := range [][2]string{{"w", "t2"}, {"w2", "t1"}} {
		d := r.agentDir(other[0], other[1])
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := appendLedgerEntry(d, LedgerEntry{
			Seq:     1,
			Backend: BackendClaude,
			Type:    "user",
			Message: &LedgerMessage{Role: "user", Content: json.RawMessage(`"CROSS_TAB_SECRET_MARKER do not leak"`)},
		}); err != nil {
			t.Fatal(err)
		}
	}

	mustAppend := func(e LedgerEntry) {
		t.Helper()
		if err := appendLedgerEntry(dirT1, e); err != nil {
			t.Fatalf("appendLedgerEntry: %v", err)
		}
	}

	// Non-contiguous seq numbers (as real relay logs produce) + clipped markers.
	mustAppend(LedgerEntry{
		Seq:     2,
		Backend: BackendClaude,
		Type:    "user",
		Message: &LedgerMessage{Role: "user", Content: json.RawMessage(`"Design auth token refresh in gateway.go"`)},
	})
	bigClippedReply := "AUTH_HEAD_ANCHOR " + strings.Repeat("detailed token validation step ", 500) + "\n[... truncated 24000 chars ...]\nAUTH_TAIL_ANCHOR"
	replyBlocks, _ := json.Marshal([]map[string]any{{"type": "text", "text": bigClippedReply}})
	mustAppend(LedgerEntry{
		Seq:           5,
		Backend:       BackendClaude,
		Type:          "assistant",
		Clipped:       true,
		OriginalBytes: 40123,
		Message:       &LedgerMessage{Role: "assistant", Model: "claude-opus", Content: replyBlocks},
	})
	mustAppend(LedgerEntry{
		Seq:     6,
		Backend: BackendClaude,
		Type:    "result",
		Outcome: LedgerOutcomeRateLimited,
		IsError: true,
		Error:   "usage_limit_reached",
	})
	mustAppend(LedgerEntry{
		Seq:         7,
		Backend:     BackendAgy,
		Type:        "system",
		Subtype:     LedgerSubtypeBackendSwitched,
		FromBackend: BackendClaude,
		ToBackend:   BackendAgy,
	})

	// Append 10 ~4.5 KiB Agy entries (seqs 10, 13, ..., 37) = ~45 KiB total (> 16 KiB!).
	expectedSeqs := []int64{2, 5, 6, 7}
	for i := 0; i < 10; i++ {
		seq := int64(10 + i*3)
		expectedSeqs = append(expectedSeqs, seq)
		txt := fmt.Sprintf("paginated_keyword_item_%02d %s", i, strings.Repeat("x", 4500))
		rawTxt, _ := json.Marshal(txt)
		mustAppend(LedgerEntry{
			Seq:           seq,
			Backend:       BackendAgy,
			Type:          "user",
			Clipped:       i%2 == 1,
			OriginalBytes: map[bool]int{true: 25000, false: 0}[i%2 == 1],
			Message:       &LedgerMessage{Role: "user", Content: rawTxt},
		})
	}
	// Also append one max-sized entry (16 KiB text block, so entry JSON > 16 KiB) at seq 100
	// to verify single-entry shrinking never violates the 16 KiB cap or stalls pagination!
	maxBlock, _ := json.Marshal([]map[string]any{{"type": "text", "text": strings.Repeat("M", ledgerMaxTextBytes)}})
	mustAppend(LedgerEntry{
		Seq:           100,
		Backend:       BackendAgy,
		Type:          "assistant",
		Clipped:       true,
		OriginalBytes: 65536,
		Message:       &LedgerMessage{Role: "assistant", Content: maxBlock},
	})
	expectedSeqs = append(expectedSeqs, 100)

	// Start stdio mcp-history subprocess scoped strictly to w/t1.
	srv := r.lines("mcp-history", "mcp-history", "--ws", "w", "--tab", "t1")

	// 1. Surprise B2: unknown requests (`server/discover` with string ID and int ID)
	//    must return clean JSON-RPC -32601 Method not found!
	srv.say(map[string]any{"jsonrpc": "2.0", "id": "disc-agy", "method": "server/discover", "params": map[string]any{}})
	discResp := srv.next()
	if discResp["id"] != "disc-agy" {
		t.Fatalf("server/discover id = %#v; want \"disc-agy\"", discResp["id"])
	}
	errMap, _ := discResp["error"].(map[string]any)
	if errMap == nil || errMap["code"] != float64(-32601) {
		t.Fatalf("server/discover error = %#v; want code -32601", discResp)
	}

	srv.say(map[string]any{"jsonrpc": "2.0", "id": 99, "method": "resources/list"})
	resListResp := srv.next()
	if resListResp["id"] != float64(99) || resListResp["error"].(map[string]any)["code"] != float64(-32601) {
		t.Fatalf("resources/list error = %#v; want code -32601", resListResp)
	}

	// 2. initialize + unknown notifications without ID (must produce ZERO stray output!).
	srv.say(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": map[string]any{"protocolVersion": "2025-03-26"}})
	initResp := srv.next()
	initRes, _ := initResp["result"].(map[string]any)
	if initResp["id"] != float64(1) || initRes["protocolVersion"] != "2025-03-26" ||
		initRes["serverInfo"].(map[string]any)["name"] != "wren-history" {
		t.Fatalf("unexpected initialize response: %#v", initResp)
	}
	srv.say(map[string]any{"jsonrpc": "2.0", "method": "notifications/initialized"})
	srv.say(map[string]any{"jsonrpc": "2.0", "method": "notifications/roots/list_changed"})
	srv.say(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "ping"})
	pingResp := srv.next()
	if pingResp["id"] != float64(2) || pingResp["result"] == nil {
		t.Fatalf("unexpected ping response (or notification leaked output): %#v", pingResp)
	}

	// 3. tools/list exposes exactly tab_history_search and tab_history_range.
	srv.say(map[string]any{"jsonrpc": "2.0", "id": 3, "method": "tools/list"})
	listResp := srv.next()
	rawTools, _ := listResp["result"].(map[string]any)["tools"].([]any)
	var toolNames []string
	for _, rt := range rawTools {
		toolNames = append(toolNames, rt.(map[string]any)["name"].(string))
	}
	if !slices.Equal(toolNames, []string{"tab_history_search", "tab_history_range"}) {
		t.Fatalf("tools/list names = %v; want [tab_history_search tab_history_range]", toolNames)
	}

	callTool := func(id int, name string, args map[string]any) (string, bool) {
		t.Helper()
		srv.say(map[string]any{
			"jsonrpc": "2.0",
			"id":      id,
			"method":  "tools/call",
			"params":  map[string]any{"name": name, "arguments": args},
		})
		resp := srv.next()
		if resp["id"] != float64(id) {
			t.Fatalf("tool %s response id = %#v; want %d (%#v)", name, resp["id"], id, resp)
		}
		res := resp["result"].(map[string]any)
		txt := res["content"].([]any)[0].(map[string]any)["text"].(string)
		failed, _ := res["isError"].(bool)
		return txt, failed
	}

	// 4. tab_history_search: case-insensitive search + clipped preservation + limit enforcement.
	searchTxt, failed := callTool(10, "tab_history_search", map[string]any{"query": "auth_head_anchor"})
	if failed {
		t.Fatalf("tab_history_search failed: %s", searchTxt)
	}
	var sr HistorySearchResult
	if err := json.Unmarshal([]byte(searchTxt), &sr); err != nil {
		t.Fatalf("unmarshal search result: %v (%s)", err, searchTxt)
	}
	if sr.TotalMatches != 1 || len(sr.Matches) != 1 {
		t.Fatalf("search matches = %+v; want 1 match", sr)
	}
	if sr.Matches[0].Seq != 5 || sr.Matches[0].Backend != BackendClaude || sr.Matches[0].Role != "assistant" || !sr.Matches[0].Clipped {
		t.Fatalf("unexpected match metadata: %+v", sr.Matches[0])
	}
	if !strings.Contains(sr.Matches[0].Snippet, "AUTH_HEAD_ANCHOR") {
		t.Fatalf("snippet missing keyword: %q", sr.Matches[0].Snippet)
	}

	// Limit parameter caps returned matches while reporting full total_matches.
	limTxt, failed := callTool(11, "tab_history_search", map[string]any{"query": "PAGINATED_KEYWORD_ITEM", "limit": 3})
	if failed || json.Unmarshal([]byte(limTxt), &sr) != nil {
		t.Fatalf("limited search failed: %v %s", failed, limTxt)
	}
	if sr.TotalMatches != 10 || len(sr.Matches) != 3 {
		t.Fatalf("limited search: total=%d len=%d; want total=10 len=3", sr.TotalMatches, len(sr.Matches))
	}

	// Cross-tab isolation: searching for CROSS_TAB_SECRET_MARKER must return 0 matches!
	isoTxt, failed := callTool(12, "tab_history_search", map[string]any{"query": "CROSS_TAB_SECRET_MARKER"})
	if failed || json.Unmarshal([]byte(isoTxt), &sr) != nil {
		t.Fatalf("isolation search failed: %v %s", failed, isoTxt)
	}
	if sr.TotalMatches != 0 || len(sr.Matches) != 0 {
		t.Fatalf("CROSS-TAB LEAK in tab_history_search: %+v", sr)
	}

	// 5. tab_history_range: paginate across [0, 200], verifying every page payload
	//    is strictly <= 16 KiB (16384 bytes) and reassembling all entries via next_seq!
	var gotSeqs []int64
	var sawClippedSeq5, sawClippedSeq100 bool
	pages := 0
	from := int64(0)
	for {
		pages++
		if pages > 20 {
			t.Fatal("pagination did not terminate within 20 pages")
		}
		rangeTxt, failed := callTool(20+pages, "tab_history_range", map[string]any{
			"from_seq": from,
			"to_seq":   200,
		})
		if failed {
			t.Fatalf("tab_history_range(from=%d) failed: %s", from, rangeTxt)
		}
		if len(rangeTxt) > historyRangeMaxBytes {
			t.Fatalf("page %d payload len = %d > %d (16 KiB cap violated!)", pages, len(rangeTxt), historyRangeMaxBytes)
		}
		var rr HistoryRangeResult
		if err := json.Unmarshal([]byte(rangeTxt), &rr); err != nil {
			t.Fatalf("unmarshal range page %d: %v", pages, err)
		}
		if len(rr.Entries) == 0 {
			t.Fatalf("page %d returned 0 entries with truncated=%v next_seq=%d", pages, rr.Truncated, rr.NextSeq)
		}
		for _, e := range rr.Entries {
			gotSeqs = append(gotSeqs, e.Seq)
			if e.Seq == 5 && e.Clipped && e.OriginalBytes == 40123 {
				sawClippedSeq5 = true
			}
			if e.Seq == 100 && e.Clipped && e.OriginalBytes == 65536 {
				sawClippedSeq100 = true
			}
			if strings.Contains(string(e.Message.statusSafeContent()), "CROSS_TAB_SECRET_MARKER") {
				t.Fatal("CROSS-TAB LEAK in tab_history_range")
			}
		}
		if !rr.Truncated {
			if rr.NextSeq != 0 {
				t.Errorf("final page truncated=false had non-zero next_seq=%d", rr.NextSeq)
			}
			break
		}
		if rr.NextSeq <= rr.Entries[len(rr.Entries)-1].Seq {
			t.Fatalf("next_seq=%d did not advance past last entry seq=%d", rr.NextSeq, rr.Entries[len(rr.Entries)-1].Seq)
		}
		from = rr.NextSeq
	}
	if pages < 3 {
		t.Fatalf("expected multi-page pagination (>= 3 pages for >60 KiB data), got %d pages", pages)
	}
	if !slices.Equal(gotSeqs, expectedSeqs) {
		t.Fatalf("reassembled seqs = %v; want %v", gotSeqs, expectedSeqs)
	}
	if !sawClippedSeq5 || !sawClippedSeq100 {
		t.Fatalf("clipped markers not preserved across tab_history_range: seq5=%v seq100=%v", sawClippedSeq5, sawClippedSeq100)
	}
}

func (m *LedgerMessage) statusSafeContent() json.RawMessage {
	if m == nil {
		return nil
	}
	return m.Content
}

func TestHistoryMCPWiredIntoClaudeAndAgyBackends(t *testing.T) {
	t.Run("claude_backend_mcp_json_and_live_call", func(t *testing.T) {
		r := newRig(t)
		r.start("w", "t", "--backend", "claude")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// Turn 1: write a unique phrase into the tab's ledger.jsonl.
		a.user("SAY claude_ledger_needle_42")
		r1 := a.mustWait("turn 1 result", func(e env) bool { return e.Ev["type"] == "result" })

		// Turn 2: instruct fakeclaude to invoke the pre-allowed `wren-history` MCP server!
		a.user(`MCP wren-history tab_history_search {"query":"claude_ledger_needle_42"}`)
		a.mustWait("mcp tool_result with needle", func(e env) bool {
			if e.Seq <= r1.Seq || e.Ev["type"] != "user" {
				return false
			}
			b, _ := json.Marshal(e.Ev)
			s := string(b)
			return strings.Contains(s, "tool_result") &&
				strings.Contains(s, "claude_ledger_needle_42") &&
				strings.Contains(s, "total_matches")
		})
		a.mustWait("turn 2 result", func(e env) bool {
			return e.Seq > r1.Seq && e.Ev["type"] == "result"
		})
	})

	t.Run("agy_backend_session_new_and_load_mcpServers_and_live_call", func(t *testing.T) {
		r, acpState := newAgyRig(t)
		r.start("w", "t", "--backend", "agy")
		a := r.attach("dev1")
		a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

		// Turn 1: write a unique phrase into the tab's ledger.jsonl via agy.
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": "agy_ledger_needle_99"},
		})
		r1 := a.mustWait("turn 1 result", func(e env) bool { return e.Ev["type"] == "result" })

		// Sleep and wake so BOTH session/new AND session/load are exercised!
		if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("sleep failed (%d): %s", code, out)
		}
		slp := a.mustWait("sleeping", func(e env) bool {
			return e.Seq > r1.Seq && e.Ev["relay"] == "sleeping"
		})

		// Wake with an MCP call through fakeacp (which also probes `server/discover` -> -32601!).
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": `MCP wren-history tab_history_search {"query":"agy_ledger_needle_99"}`},
		})
		a.mustWait("agy mcp reply with needle", func(e env) bool {
			if e.Seq <= slp.Seq || e.Ev["type"] != "assistant" {
				return false
			}
			b, _ := json.Marshal(e.Ev)
			s := string(b)
			return strings.Contains(s, "agy_ledger_needle_99") && strings.Contains(s, "total_matches")
		})
		a.mustWait("turn 2 result", func(e env) bool {
			return e.Seq > slp.Seq && e.Ev["type"] == "result"
		})

		// Verify rpc.log shows `wren-history` in mcpServers on BOTH session/new AND session/load.
		rpcs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))
		for _, method := range []string{"session/new", "session/load"} {
			found := false
			for _, entry := range rpcs {
				if entry["method"] != method {
					continue
				}
				params, _ := entry["params"].(map[string]any)
				servers, _ := params["mcpServers"].([]any)
				for _, sv := range servers {
					m, _ := sv.(map[string]any)
					if m["name"] == "wren-history" {
						var gotArgs []string
						for _, x := range m["args"].([]any) {
							gotArgs = append(gotArgs, x.(string))
						}
						if slices.Equal(gotArgs, []string{"mcp-history", "--ws", "w", "--tab", "t"}) {
							found = true
						}
					}
				}
			}
			if !found {
				t.Errorf("%s did not pass expected wren-history entry in mcpServers", method)
			}
		}
	})
}
