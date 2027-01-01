package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"
)

func TestLedgerClipHeadTailAndCompaction(t *testing.T) {
	// 1. Short strings are unchanged.
	if got := clipHeadTail("hello world", 100); got != "hello world" {
		t.Fatalf("short string changed: %q", got)
	}

	// 2. Oversized ASCII and multi-byte UTF-8 strings clip safely within maxBytes.
	bigUTF8 := strings.Repeat("こんにちは世界🚀", 4000) // ~96 KiB
	clipped := clipHeadTail(bigUTF8, ledgerMaxTextBytes)
	if len(clipped) > ledgerMaxTextBytes {
		t.Fatalf("clipped len = %d > %d", len(clipped), ledgerMaxTextBytes)
	}
	if !utf8.ValidString(clipped) {
		t.Fatal("clipped string is not valid UTF-8")
	}
	if !strings.Contains(clipped, "[... truncated ") || !strings.Contains(clipped, " chars ...]") {
		t.Fatalf("missing truncation marker in %q", clipped[:min(len(clipped), 200)])
	}
	if !strings.HasPrefix(clipped, "こんにちは") || !strings.HasSuffix(clipped, "世界🚀") {
		t.Fatalf("head/tail not preserved: prefix=%q suffix=%q", clipped[:30], clipped[len(clipped)-30:])
	}

	// 3. Base64 image stripping saves to pictures/<sha256> and strips inline data.
	tmp := t.TempDir()
	t.Setenv("HOME", tmp)
	t.Setenv("XDG_STATE_HOME", filepath.Join(tmp, "state"))
	t.Setenv("LOCALAPPDATA", filepath.Join(tmp, "local"))

	rawImg := []byte("fake-png-binary-payload-1234567890")
	b64 := base64.StdEncoding.EncodeToString(rawImg)
	rawContent, _ := json.Marshal([]map[string]any{
		{"type": "text", "text": "describe this screenshot"},
		{"type": "image", "source": map[string]any{
			"type":       "base64",
			"media_type": "image/png",
			"data":       b64,
		}},
	})
	compacted, hasToolRes, ok := compactMessageContent(rawContent, "user")
	if !ok || hasToolRes {
		t.Fatalf("compactMessageContent = ok:%v hasToolRes:%v", ok, hasToolRes)
	}
	var blocks []map[string]any
	if err := json.Unmarshal(compacted, &blocks); err != nil || len(blocks) != 2 {
		t.Fatalf("unmarshal compacted blocks: %v (%s)", err, compacted)
	}
	src, _ := blocks[1]["source"].(map[string]any)
	ref, _ := src["ref"].(string)
	if !pictureRefRe.MatchString(ref) {
		t.Fatalf("expected 64-hex sha256 ref, got %q (%#v)", ref, src)
	}
	if src["path"] != "pictures/"+ref || src["data"] != "" || src["omitted"] != true {
		t.Fatalf("unexpected compacted image source: %#v", src)
	}
	saved, err := os.ReadFile(filepath.Join(picturesDir(), ref))
	if err != nil || string(saved) != string(rawImg) {
		t.Fatalf("saved picture = %q, err=%v; want %q", saved, err, rawImg)
	}

	// 4. Verbose tool_result text is capped at 4 KiB and nested images stripped.
	hugeOut := "START_OUTPUT " + strings.Repeat("verbose log line\n", 1000) + " END_OUTPUT"
	trContent, _ := json.Marshal([]map[string]any{
		{
			"type":        "tool_result",
			"tool_use_id": "tu_1",
			"content":     hugeOut,
		},
		{
			"type":        "tool_result",
			"tool_use_id": "tu_2",
			"content": []map[string]any{
				{"type": "text", "text": hugeOut},
				{"type": "image", "source": map[string]any{
					"type":       "base64",
					"media_type": "image/jpeg",
					"data":       b64,
				}},
			},
		},
	})
	trCompacted, hasToolRes, ok := compactMessageContent(trContent, "user")
	if !ok || !hasToolRes {
		t.Fatalf("tool_result compaction failed: ok=%v hasToolRes=%v", ok, hasToolRes)
	}
	var trBlocks []map[string]any
	if err := json.Unmarshal(trCompacted, &trBlocks); err != nil || len(trBlocks) != 2 {
		t.Fatalf("unmarshal tool_result blocks: %v", err)
	}
	strRes, _ := trBlocks[0]["content"].(string)
	if len(strRes) > ledgerMaxToolResultBytes || !strings.HasPrefix(strRes, "START_OUTPUT") || !strings.HasSuffix(strRes, "END_OUTPUT") {
		t.Fatalf("tool_result string cap failed: len=%d", len(strRes))
	}
	arrRes, _ := trBlocks[1]["content"].([]any)
	if len(arrRes) != 2 {
		t.Fatalf("nested tool_result blocks len = %d; want 2", len(arrRes))
	}
	nestedImg := arrRes[1].(map[string]any)["source"].(map[string]any)
	if nestedImg["data"] != "" || nestedImg["path"] != "pictures/"+ref {
		t.Fatalf("nested image not stripped: %#v", nestedImg)
	}

	// 5. Thinking-only assistant message is dropped.
	thinkOnly, _ := json.Marshal([]map[string]any{
		{"type": "thinking", "thinking": "secret chain of thought", "signature": "sig123"},
	})
	if _, _, keep := compactMessageContent(thinkOnly, "assistant"); keep {
		t.Fatal("thinking-only assistant content should not be kept in ledger")
	}

	// 6. Clipped marker & original_bytes tracking (Review Finding 1a):
	//    - Unclipped entries (even when base64 images are stripped to pictures/<sha256>)
	//      must leave Clipped=false and OriginalBytes=0 (omitted in JSON).
	//    - Truncated user string, assistant text block, tool_result, tool_use input,
	//      and oversized result error must set Clipped=true and OriginalBytes=<unclipped len>.
	cmImg, ok := compactMessage(rawContent, "user")
	if !ok || cmImg.clipped || cmImg.origBytes != 0 {
		t.Fatalf("image-only compaction should not mark clipped: %+v ok=%v", cmImg, ok)
	}

	rawBigStr, _ := json.Marshal(bigUTF8)
	cmStr, ok := compactMessage(rawBigStr, "user")
	if !ok || !cmStr.clipped || cmStr.origBytes != len(bigUTF8) {
		t.Fatalf("oversized string compactMessage = %+v ok=%v; want clipped=true origBytes=%d", cmStr, ok, len(bigUTF8))
	}

	cmTR, ok := compactMessage(trContent, "user")
	wantTRBytes := len(hugeOut) * 2
	if !ok || !cmTR.clipped || cmTR.origBytes != wantTRBytes {
		t.Fatalf("oversized tool_result compactMessage = %+v ok=%v; want clipped=true origBytes=%d", cmTR, ok, wantTRBytes)
	}

	// Verify LedgerEntry JSON serialization omits clipped/original_bytes when false/0
	// and includes them when truncated, end-to-end through server recording helpers.
	srvDir := t.TempDir()
	srv := &server{
		dir:  srvDir,
		meta: &meta{Ws: "w", Tab: "t", Backend: BackendClaude, SessionID: sDone},
	}
	defer srv.closeLedger()

	shortUserLine, _ := json.Marshal(map[string]any{
		"type":    "user",
		"uuid":    msgID(10),
		"message": map[string]any{"role": "user", "content": "short unclipped prompt"},
	})
	bigUserLine, _ := json.Marshal(map[string]any{
		"type":    "user",
		"uuid":    msgID(11),
		"message": map[string]any{"role": "user", "content": bigUTF8},
	})
	bigAssistantText := strings.Repeat("assistant-paragraph-", 1500) // 30,000 bytes
	bigAssistantLine, _ := json.Marshal(map[string]any{
		"type": "assistant",
		"uuid": msgID(12),
		"message": map[string]any{
			"role":  "assistant",
			"model": "claude-opus",
			"content": []map[string]any{
				{"type": "text", "text": bigAssistantText},
			},
		},
	})
	bigToolResLine, _ := json.Marshal(map[string]any{
		"type": "user",
		"uuid": msgID(13),
		"message": map[string]any{
			"role": "user",
			"content": []map[string]any{
				{"type": "tool_result", "tool_use_id": "tu_99", "content": hugeOut},
			},
		},
	})
	bigResultErr := strings.Repeat("fatal stack trace line\n", 100) // > 1 KiB
	bigResultLine, _ := json.Marshal(map[string]any{
		"type":     "result",
		"subtype":  "error",
		"is_error": true,
		"result":   bigResultErr,
	})

	srv.mu.Lock()
	srv.recordLedgerUserLocked(1, shortUserLine)
	srv.recordLedgerUserLocked(2, bigUserLine)
	var pAsst, pTR, pRes evProbe
	_ = json.Unmarshal(bigAssistantLine, &pAsst)
	srv.recordLedgerBackendLineLocked(3, bigAssistantLine, &pAsst, "", false, "")
	_ = json.Unmarshal(bigToolResLine, &pTR)
	srv.recordLedgerBackendLineLocked(4, bigToolResLine, &pTR, "", false, "")
	_ = json.Unmarshal(bigResultLine, &pRes)
	resOut, resIsErr, resErrText := srv.classifyResultOutcomeLocked(bigResultLine, &pRes)
	srv.recordLedgerBackendLineLocked(5, bigResultLine, &pRes, resOut, resIsErr, resErrText)
	srv.mu.Unlock()

	rawLines, err := os.ReadFile(ledgerPath(srvDir))
	if err != nil {
		t.Fatalf("read ledger.jsonl: %v", err)
	}
	lines := strings.Split(strings.TrimSpace(string(rawLines)), "\n")
	if len(lines) != 5 {
		t.Fatalf("ledger lines = %d; want 5", len(lines))
	}
	if strings.Contains(lines[0], `"clipped"`) || strings.Contains(lines[0], `"original_bytes"`) {
		t.Errorf("unclipped entry should omit clipped and original_bytes: %s", lines[0])
	}

	recorded, err := readLedgerAfter(srvDir, 0)
	if err != nil || len(recorded) != 5 {
		t.Fatalf("readLedgerAfter = %d, err=%v", len(recorded), err)
	}
	if recorded[0].Clipped || recorded[0].OriginalBytes != 0 {
		t.Errorf("entry 0 (short user) = clipped:%v orig:%d; want false/0", recorded[0].Clipped, recorded[0].OriginalBytes)
	}
	if !recorded[1].Clipped || recorded[1].OriginalBytes != len(bigUTF8) {
		t.Errorf("entry 1 (big user) = clipped:%v orig:%d; want true/%d", recorded[1].Clipped, recorded[1].OriginalBytes, len(bigUTF8))
	}
	if !recorded[2].Clipped || recorded[2].OriginalBytes != len(bigAssistantText) {
		t.Errorf("entry 2 (big assistant) = clipped:%v orig:%d; want true/%d", recorded[2].Clipped, recorded[2].OriginalBytes, len(bigAssistantText))
	}
	if !recorded[3].Clipped || recorded[3].OriginalBytes != len(hugeOut) {
		t.Errorf("entry 3 (big tool_result) = clipped:%v orig:%d; want true/%d", recorded[3].Clipped, recorded[3].OriginalBytes, len(hugeOut))
	}
	if !recorded[4].Clipped || recorded[4].OriginalBytes != len(bigResultErr) {
		t.Errorf("entry 4 (big result error) = clipped:%v orig:%d; want true/%d", recorded[4].Clipped, recorded[4].OriginalBytes, len(bigResultErr))
	}
}

func TestLedgerReadAfterAndResetBoundaries(t *testing.T) {
	dir := t.TempDir()
	if ledgerExists(dir) {
		t.Fatal("empty dir should not report ledgerExists")
	}
	if got := ledgerLastSeq(dir); got != 0 {
		t.Fatalf("empty dir ledgerLastSeq = %d; want 0", got)
	}
	if entries, err := readLedgerAfter(dir, 0); err != nil || len(entries) != 0 {
		t.Fatalf("missing ledger readLedgerAfter = %v, %v", entries, err)
	}

	mustAppend := func(e LedgerEntry) {
		t.Helper()
		if err := appendLedgerEntry(dir, e); err != nil {
			t.Fatalf("appendLedgerEntry: %v", err)
		}
	}
	mustAppend(LedgerEntry{Seq: 1, Backend: BackendClaude, Type: "user", Message: &LedgerMessage{Role: "user", Content: json.RawMessage(`"turn 1"`)}})
	mustAppend(LedgerEntry{Seq: 2, Backend: BackendClaude, Type: "assistant", Message: &LedgerMessage{Role: "assistant", Content: json.RawMessage(`[{"type":"text","text":"reply 1"}]`)}})
	mustAppend(LedgerEntry{Seq: 3, Backend: BackendClaude, Type: "result", Outcome: LedgerOutcomeCompleted})
	mustAppend(LedgerEntry{Seq: 4, Backend: BackendClaude, Type: "system", Subtype: LedgerSubtypeReset, Reason: "clear"})
	mustAppend(LedgerEntry{Seq: 5, Backend: BackendAgy, Type: "system", Subtype: LedgerSubtypeBackendSwitched, FromBackend: BackendClaude, ToBackend: BackendAgy})
	mustAppend(LedgerEntry{Seq: 6, Backend: BackendAgy, Type: "user", Message: &LedgerMessage{Role: "user", Content: json.RawMessage(`"turn 2 after clear"`)}})
	mustAppend(LedgerEntry{Seq: 7, Backend: BackendAgy, Type: "result", Outcome: LedgerOutcomeRateLimited, IsError: true})

	if !ledgerExists(dir) {
		t.Fatal("ledgerExists = false after writes")
	}
	if got := ledgerLastSeq(dir); got != 7 {
		t.Fatalf("ledgerLastSeq = %d; want 7", got)
	}

	after3, err := readLedgerAfter(dir, 3)
	if err != nil {
		t.Fatalf("readLedgerAfter(3): %v", err)
	}
	if len(after3) != 4 || after3[0].Seq != 4 || after3[0].Subtype != LedgerSubtypeReset || after3[3].Outcome != LedgerOutcomeRateLimited {
		t.Fatalf("readLedgerAfter(3) = %+v", after3)
	}

	sinceReset, err := readLedgerSinceLastReset(dir, 0)
	if err != nil {
		t.Fatalf("readLedgerSinceLastReset(0): %v", err)
	}
	if len(sinceReset) != 3 || sinceReset[0].Seq != 5 || sinceReset[0].Subtype != LedgerSubtypeBackendSwitched || sinceReset[1].Seq != 6 || sinceReset[2].Seq != 7 {
		t.Fatalf("readLedgerSinceLastReset(0) = %+v", sinceReset)
	}
}

func TestLedgerResultOutcomes(t *testing.T) {
	dir := t.TempDir()
	s := &server{
		dir:  dir,
		meta: &meta{Ws: "w", Tab: "t", Backend: BackendClaude, SessionID: sDone},
	}
	defer s.closeLedger()

	cases := []struct {
		name    string
		setup   func()
		line    string
		wantOut string
	}{
		{
			name:    "completed",
			line:    `{"type":"result","subtype":"success","is_error":false}`,
			wantOut: LedgerOutcomeCompleted,
		},
		{
			name:    "rate_limited_usage_limit_reached",
			line:    `{"type":"result","subtype":"error","is_error":true,"api_error":"usage_limit_reached","api_error_status":429,"result":"limit reached"}`,
			wantOut: LedgerOutcomeRateLimited,
		},
		{
			name:    "error",
			line:    `{"type":"result","subtype":"error","is_error":true,"result":"internal server error"}`,
			wantOut: LedgerOutcomeError,
		},
		{
			name: "interrupted_via_stop",
			setup: func() {
				s.intr = &interruption{id: "stop-1", by: "dev"}
			},
			line:    `{"type":"result","subtype":"error_during_execution","is_error":true}`,
			wantOut: LedgerOutcomeInterrupted,
		},
		{
			name:    "interrupted_via_acp_cancelled",
			line:    `{"type":"result","subtype":"cancelled","is_error":false}`,
			wantOut: LedgerOutcomeInterrupted,
		},
	}

	for i, tc := range cases {
		s.mu.Lock()
		s.intr = nil
		s.turnRate = rateInfo{}
		s.rate = rateInfo{}
		if tc.setup != nil {
			tc.setup()
		}
		var p evProbe
		_ = json.Unmarshal([]byte(tc.line), &p)
		out, isErr, errText := s.classifyResultOutcomeLocked([]byte(tc.line), &p)
		s.seq = uint64(i + 1)
		s.recordLedgerBackendLineLocked(s.seq, []byte(tc.line), &p, out, isErr, errText)
		s.mu.Unlock()
	}

	entries, err := readLedgerAfter(dir, 0)
	if err != nil {
		t.Fatalf("readLedgerAfter: %v", err)
	}
	if len(entries) != len(cases) {
		t.Fatalf("entries len = %d; want %d", len(entries), len(cases))
	}
	for i, tc := range cases {
		if entries[i].Outcome != tc.wantOut {
			t.Errorf("%s: outcome = %q; want %q", tc.name, entries[i].Outcome, tc.wantOut)
		}
		if entries[i].Seq != int64(i+1) {
			t.Errorf("%s: seq = %d; want %d", tc.name, entries[i].Seq, i+1)
		}
	}
}

func TestLedgerSurvivesLogRotationAndAgyUnifiedReaders(t *testing.T) {
	// Tiny log max (4 KiB) forces multiple log -> log.1 rotations during the session!
	r, _ := newAgyRig(t, "JEANSH_AGENT_LOG_MAX=4096")
	cwd := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(cwd, 0o700); err != nil {
		t.Fatal(err)
	}
	sid := r.start("w", "t", "--backend", "agy", "--cwd", cwd)
	if sid != "agy_sess_001" {
		t.Fatalf("sid = %q; want agy_sess_001", sid)
	}

	// Register workspace JSON for `search` and `_index`.
	wsJSON := wsV2JSON("w", fmt.Sprintf(
		`{"id":"p1","name":"Proj","path":%q,"tabs":[{"id":"t","name":"Agy Tab","session":%q,"backend":"agy","model":"gemini-4-neon"}]}`,
		cwd, sid,
	))
	if out, code := r.run([]byte(wsJSON), "ws", "put", "w"); code != 0 {
		t.Fatalf("ws put: %d %s", code, out)
	}

	a := r.attach("dev1")
	a.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })

	// Turn 1: early unique keyword that will be rotated out of log/log.1!
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "uniqueearlyalpha question"},
	})
	r1 := a.mustWait("turn 1 result", func(e env) bool { return e.Ev["type"] == "result" })

	// Turn 2: TOOL_DIFF (produces assistant text + Edit tool_use + diff tool_result).
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": "TOOL_DIFF"},
	})
	r2 := a.mustWait("turn 2 result", func(e env) bool { return e.Seq > r1.Seq && e.Ev["type"] == "result" })

	// Turn 3: Image attachment (stripped to pictures/<sha256> in ledger.jsonl).
	imgBytes := []byte("agy-ledger-image-bytes")
	imgB64 := base64.StdEncoding.EncodeToString(imgBytes)
	a.send(map[string]any{
		"type": "user",
		"message": map[string]any{
			"role": "user",
			"content": []map[string]any{
				{"type": "text", "text": "IMAGE_CHECK look closely"},
				{"type": "image", "source": map[string]any{
					"type":       "base64",
					"media_type": "image/png",
					"data":       imgB64,
				}},
			},
		},
	})
	r3 := a.mustWait("turn 3 result", func(e env) bool { return e.Seq > r2.Seq && e.Ev["type"] == "result" })

	// Turn 4: Huge prompt (>256 KiB, exceeds userEchoLimit so log drops it, but ledger keeps clipped head+tail!).
	hugePrompt := "HUGE_HEAD_MARKER " + strings.Repeat("filler padding text ", 15000) + " HUGE_TAIL_MARKER"
	if len(hugePrompt) <= userEchoLimit {
		t.Fatalf("hugePrompt len = %d; want > %d", len(hugePrompt), userEchoLimit)
	}
	a.send(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": hugePrompt},
	})
	r4 := a.mustWait("turn 4 result", func(e env) bool { return e.Seq > r3.Seq && e.Ev["type"] == "result" })

	// Force multiple log rotations past 2 * 4 KiB so turn 1 is evicted from BOTH log and log.1!
	lastSeq := r4.Seq
	for i := 0; i < 8; i++ {
		pad := fmt.Sprintf("rotation_turn_%d %s", i, strings.Repeat("z", 1200))
		a.send(map[string]any{
			"type":    "user",
			"message": map[string]any{"role": "user", "content": pad},
		})
		res := a.mustWait(fmt.Sprintf("rotation turn %d result", i), func(e env) bool {
			return e.Seq > lastSeq && e.Ev["type"] == "result"
		})
		lastSeq = res.Seq
	}

	dir := r.agentDir("w", "t")
	// Verify log rotated and evicted turn 1 from log + log.1.
	log0, _ := os.ReadFile(filepath.Join(dir, "log"))
	log1, err := os.ReadFile(filepath.Join(dir, "log.1"))
	if err != nil {
		t.Fatalf("expected log.1 after rotation: %v", err)
	}
	if strings.Contains(string(log0)+string(log1), "uniqueearlyalpha") {
		t.Fatal("expected turn 1 to be rotated out of log and log.1")
	}

	// Verify ledger.jsonl kept ALL turns with strictly monotonic seq and backend="agy".
	entries, err := readLedgerAfter(dir, 0)
	if err != nil {
		t.Fatalf("readLedgerAfter: %v", err)
	}
	var prevSeq int64
	var sawEarly, sawHugeHead, sawHugeTail, sawPictureRef, sawToolUse, sawToolRes bool
	for _, e := range entries {
		if e.Seq <= prevSeq {
			t.Fatalf("ledger seq not strictly monotonic: %d after %d", e.Seq, prevSeq)
		}
		prevSeq = e.Seq
		if e.Backend != BackendAgy {
			t.Errorf("entry seq=%d backend=%q; want agy", e.Seq, e.Backend)
		}
		raw, _ := json.Marshal(e)
		s := string(raw)
		if strings.Contains(s, "uniqueearlyalpha") {
			sawEarly = true
		}
		if strings.Contains(s, "HUGE_HEAD_MARKER") {
			sawHugeHead = true
			if len(raw) > 20<<10 {
				t.Errorf("huge prompt entry not clipped in ledger: %d bytes", len(raw))
			}
		}
		if strings.Contains(s, "HUGE_TAIL_MARKER") {
			sawHugeTail = true
		}
		if strings.Contains(s, `"path":"pictures/`) && !strings.Contains(s, imgB64) {
			sawPictureRef = true
		}
		if strings.Contains(s, `"type":"tool_use"`) && strings.Contains(s, `"name":"Edit"`) {
			sawToolUse = true
		}
		if strings.Contains(s, `"type":"tool_result"`) {
			sawToolRes = true
		}
	}
	if !sawEarly || !sawHugeHead || !sawHugeTail || !sawPictureRef || !sawToolUse || !sawToolRes {
		t.Fatalf("ledger missing expected content: early=%v hugeHead=%v hugeTail=%v pic=%v toolUse=%v toolRes=%v",
			sawEarly, sawHugeHead, sawHugeTail, sawPictureRef, sawToolUse, sawToolRes)
	}

	// Unified reader 1: `history open` / `page` / `jump` / `prompts` / `changes` by opaque agy session ID AND by --ws/--tab!
	pBySid := r.history("open", "--session", sid)
	if pBySid.head.Total < 20 || len(pBySid.lines) < 20 {
		t.Fatalf("history open --session %s: total=%d lines=%d", sid, pBySid.head.Total, len(pBySid.lines))
	}
	pByTab := r.history("open", "--ws", "w", "--tab", "t")
	if pByTab.head.Total != pBySid.head.Total {
		t.Fatalf("history by tab total=%d != by sid total=%d", pByTab.head.Total, pBySid.head.Total)
	}
	// Jump to first message (turn 1, evicted from log/log.1!).
	j := r.history("jump", "--session", sid, "--id", pBySid.ids[0], "--around", "1")
	if len(j.lines) == 0 || !strings.Contains(j.lines[0], "uniqueearlyalpha") {
		t.Fatalf("history jump did not return turn 1: %v", j.lines)
	}
	// History prompts and changes work on pure agy tab.
	out, code := r.run(nil, "history", "prompts", "--session", sid)
	if code != 0 || !strings.Contains(out, "uniqueearlyalpha question") {
		t.Fatalf("history prompts on agy: %d %s", code, out)
	}
	out, code = r.run(nil, "history", "changes", "--session", sid)
	if code != 0 || !strings.Contains(out, `"name":"Edit"`) {
		t.Fatalf("history changes on agy: %d %s", code, out)
	}

	// Unified reader 2: `transcript` works by --session and by --ws/--tab.
	tout, code := r.run(nil, "transcript", "--session", sid)
	if code != 0 || !strings.Contains(tout, "uniqueearlyalpha") || !strings.Contains(tout, "HUGE_HEAD_MARKER") {
		t.Fatalf("transcript --session %s: %d %.200s", sid, code, tout)
	}
	tout2, code := r.run(nil, "transcript", "--ws", "w", "--tab", "t")
	if code != 0 || tout2 != tout {
		t.Fatalf("transcript --ws/--tab mismatch: code=%d len=%d vs %d", code, len(tout2), len(tout))
	}

	// Unified reader 3: `search` (direct AND indexed with `_index` SQLite FTS5) finds turn 1!
	hits, done := r.search("uniqueearlyalpha")
	if len(hits) < 1 || done.Scanned != 1 {
		t.Fatalf("direct search on agy ledger: hits=%+v done=%+v", hits, done)
	}
	r.index()
	hitsIdx, doneIdx := r.search("uniqueearlyalpha")
	if len(hitsIdx) < 1 || doneIdx.Indexed == 0 {
		t.Fatalf("indexed search on agy ledger: hits=%+v done=%+v", hitsIdx, doneIdx)
	}

	// Unified reader 4: `attach --tail` succeeds with tail=true on pure agy tab!
	a2 := r.attach("dev2", "--tail", "1024")
	a2.mustWait("live", func(e env) bool { return e.Ev["relay"] == "live" })
	snap2 := a2.snapshot()
	if snap2[0].Ev["tail"] != true {
		t.Fatalf("attach --tail on agy tab did not use tail: %#v", snap2[0].Ev)
	}
	a2.close()
	a.close()
}

func TestLedgerMixedClaudeAndAgyAndLegacyFallback(t *testing.T) {
	r := newRig(t)
	cwd := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(cwd, 0o700); err != nil {
		t.Fatal(err)
	}

	const (
		mixedClaudeSid = "11111111-1111-4111-8111-111111111111"
		mixedAgySid    = "agy_sess_mixed_99"
		legacySid      = "22222222-2222-4222-8222-222222222222"
	)

	// 1. Set up a mixed claude+agy tab (w/mixed) with >256 KiB in ledger.jsonl
	//    and meta.BackendSessions referencing BOTH claude and agy sessions.
	mixedDir := r.agentDir("w", "mixed")
	if err := os.MkdirAll(mixedDir, 0o700); err != nil {
		t.Fatal(err)
	}
	m := &meta{
		Ws:        "w",
		Tab:       "mixed",
		Backend:   BackendAgy,
		SessionID: mixedAgySid,
		BackendSessions: map[string]string{
			BackendClaude: mixedClaudeSid,
			BackendAgy:    mixedAgySid,
		},
		Past: []string{mixedClaudeSid},
		Cwd:  cwd,
	}
	if err := writeMeta(mixedDir, m); err != nil {
		t.Fatal(err)
	}

	var seq int64
	nextSeq := func() int64 { seq++; return seq }
	// Early Claude turns
	_ = appendLedgerEntry(mixedDir, LedgerEntry{
		Seq:       nextSeq(),
		Backend:   BackendClaude,
		SessionID: mixedClaudeSid,
		UUID:      msgID(1),
		Type:      "user",
		Message:   &LedgerMessage{Role: "user", Content: json.RawMessage(`"claudeorigin prompt"`)},
	})
	_ = appendLedgerEntry(mixedDir, LedgerEntry{
		Seq:       nextSeq(),
		Backend:   BackendClaude,
		SessionID: mixedClaudeSid,
		UUID:      msgID(2),
		Type:      "assistant",
		Message:   &LedgerMessage{Role: "assistant", Model: "claude-opus", Content: json.RawMessage(`[{"type":"text","text":"claude answered first"}]`)},
	})
	_ = appendLedgerEntry(mixedDir, LedgerEntry{
		Seq:       nextSeq(),
		Backend:   BackendClaude,
		SessionID: mixedClaudeSid,
		Type:      "result",
		Outcome:   LedgerOutcomeCompleted,
	})
	// Switch boundary marker
	_ = appendLedgerEntry(mixedDir, LedgerEntry{
		Seq:         nextSeq(),
		Backend:     BackendAgy,
		SessionID:   mixedAgySid,
		Type:        "system",
		Subtype:     LedgerSubtypeBackendSwitched,
		FromBackend: BackendClaude,
		ToBackend:   BackendAgy,
	})
	// >256 KiB of Agy turns (40 turns * ~8 KiB each = ~320 KiB)
	for i := 0; i < 40; i++ {
		uText, _ := json.Marshal(fmt.Sprintf("agyturn_%02d %s", i, strings.Repeat("a", 4000)))
		aText, _ := json.Marshal([]map[string]any{{"type": "text", "text": fmt.Sprintf("agyreply_%02d %s", i, strings.Repeat("b", 4000))}})
		_ = appendLedgerEntry(mixedDir, LedgerEntry{
			Seq:       nextSeq(),
			Backend:   BackendAgy,
			SessionID: mixedAgySid,
			UUID:      msgID(100 + i*2),
			Type:      "user",
			Message:   &LedgerMessage{Role: "user", Content: uText},
		})
		_ = appendLedgerEntry(mixedDir, LedgerEntry{
			Seq:       nextSeq(),
			Backend:   BackendAgy,
			SessionID: mixedAgySid,
			UUID:      msgID(101 + i*2),
			Type:      "assistant",
			Message:   &LedgerMessage{Role: "assistant", Model: "gemini-4-neon", Content: aText},
		})
		_ = appendLedgerEntry(mixedDir, LedgerEntry{
			Seq:       nextSeq(),
			Backend:   BackendAgy,
			SessionID: mixedAgySid,
			Type:      "result",
			Outcome:   LedgerOutcomeCompleted,
		})
	}

	st, err := os.Stat(ledgerPath(mixedDir))
	if err != nil || st.Size() <= 256<<10 {
		t.Fatalf("expected mixed ledger > 256 KiB, got %v (err=%v)", st, err)
	}

	// 2. Set up a legacy Claude-only tab (w/legacy) with NO ledger.jsonl,
	//    only ~/.claude/projects/-some-project/<legacySid>.jsonl.
	r.writeTranscript(legacySid, []string{
		said(500, "legacyclaudemarker question"),
		answer(501, "legacyclaude answer"),
	})

	// Register both tabs in workspace JSON.
	wsJSON := wsV2JSON("w", fmt.Sprintf(
		`{"id":"p1","name":"Proj","path":%q,"tabs":[{"id":"mixed","name":"Mixed","session":%q,"backend":"agy"},{"id":"legacy","name":"Legacy","session":%q,"backend":"claude"}]}`,
		cwd, mixedAgySid, legacySid,
	))
	if out, code := r.run([]byte(wsJSON), "ws", "put", "w"); code != 0 {
		t.Fatalf("ws put: %d %s", code, out)
	}

	// History on mixed tab works via agy session ID, claude session ID, AND --ws/--tab!
	// Total conversation messages = 2 (claude) + 80 (agy) = 82.
	for _, args := range [][]string{
		{"open", "--session", mixedAgySid, "--tail", "100"},
		{"open", "--session", mixedClaudeSid, "--tail", "100"},
		{"open", "--ws", "w", "--tab", "mixed", "--tail", "100"},
	} {
		p := r.history(args...)
		if p.head.Total != 82 {
			t.Errorf("history %v: total = %d; want 82", args, p.head.Total)
		}
	}
	// Jump to early Claude turn (msgID(1)) and early Agy turn (msgID(100)) both work!
	j1 := r.history("jump", "--session", mixedAgySid, "--id", msgID(1), "--around", "1")
	if !strings.Contains(strings.Join(j1.lines, "\n"), "claudeorigin prompt") {
		t.Fatalf("jump to claude turn failed: %v", j1.lines)
	}
	j2 := r.history("jump", "--session", mixedAgySid, "--id", msgID(100), "--around", "1")
	if !strings.Contains(strings.Join(j2.lines, "\n"), "agyturn_00") {
		t.Fatalf("jump to agy turn 00 failed: %v", j2.lines)
	}

	// Transcript on mixed tab includes BOTH early claude turn and agy turns.
	tout, code := r.run(nil, "transcript", "--session", mixedAgySid)
	if code != 0 || !strings.Contains(tout, "claudeorigin prompt") || !strings.Contains(tout, "agyturn_00") || !strings.Contains(tout, "agyreply_39") {
		t.Fatalf("mixed transcript missing turns: code=%d len=%d", code, len(tout))
	}

	// Prompts command recovers past claude session prompts directly from ledger.jsonl!
	pout, code := r.run(nil, "prompts", "--ws", "w", "--tab", "mixed")
	var pr struct{ Prompts []string }
	if code != 0 || json.Unmarshal([]byte(pout), &pr) != nil || !slices.Equal(pr.Prompts, []string{"claudeorigin prompt"}) {
		t.Fatalf("prompts on mixed tab: code=%d out=%s", code, pout)
	}

	// Legacy tab falls back cleanly to Claude's native .jsonl across history, transcript, and search.
	lp := r.history("open", "--session", legacySid)
	if lp.head.Total != 2 || !strings.Contains(lp.lines[0], "legacyclaudemarker") {
		t.Fatalf("legacy history fallback failed: %+v", lp)
	}
	ltout, code := r.run(nil, "transcript", "--session", legacySid)
	if code != 0 || !strings.Contains(ltout, "legacyclaudemarker") {
		t.Fatalf("legacy transcript fallback failed: %d %s", code, ltout)
	}

	// Search (direct and FTS5 indexed) finds Claude turn in mixed tab, Agy turn >256 KiB ago, AND legacy tab!
	for _, indexed := range []bool{false, true} {
		for _, q := range []string{"claudeorigin", "agyturn_00", "agyreply_39", "legacyclaudemarker"} {
			hits, done := r.search(q)
			if len(hits) == 0 {
				t.Errorf("indexed=%v search(%q) returned 0 hits (done=%+v)", indexed, q, done)
			}
			if indexed && done.Indexed == 0 {
				t.Errorf("indexed=true search(%q) did not use index (done=%+v)", q, done)
			}
		}
		if !indexed {
			r.index()
		}
	}
}
