package main

import (
	"bytes"
	"encoding/json"
	"os"
	"slices"
	"strconv"
	"strings"
	"testing"
)

const tailFixtures = "../test/fixtures/agent_tail/"

// The banner for the recorded log is kept beside it, where the app's own test
// (test/agent_history_tail_test.dart) reads it: a tail attach must leave a device
// as a full replay would. JEANSH_UPDATE_FIXTURES=1 writes it again.
func TestTailStateOfTheRecordedLog(t *testing.T) {
	log, err := os.ReadFile(tailFixtures + "log.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	c, _ := os.ReadFile(tailFixtures + "cut.txt")
	cut, _ := strconv.Atoi(strings.TrimSpace(string(c)))
	banner := func(log []byte) []byte {
		st := newTailState()
		for _, line := range bytes.SplitAfter(log, []byte("\n"))[:cut] {
			st.see(line)
		}
		b, _ := json.MarshalIndent(st.banner(), "", " ")
		return append(b, '\n')
	}
	got := banner(log)
	// A log whose lines end CRLF says the same.
	if crlf := banner(bytes.ReplaceAll(log, []byte("\n"), []byte("\r\n"))); !bytes.Equal(crlf, got) {
		t.Errorf("with CRLF lines:\n%s", crlf)
	}
	if os.Getenv("JEANSH_UPDATE_FIXTURES") != "" {
		os.WriteFile(tailFixtures+"state.json", got, 0o644)
	}
	want, _ := os.ReadFile(tailFixtures + "state.json")
	if !bytes.Equal(got, want) {
		t.Errorf("the state banner changed:\n%s", got)
	}
}

func state(t *testing.T, lines ...string) map[string]any {
	t.Helper()
	st := newTailState()
	for _, l := range lines {
		st.see([]byte(`{"seq":1,"ev":` + l + "}\n"))
	}
	b, _ := json.Marshal(st.banner())
	var m map[string]any
	json.Unmarshal(b, &m)
	return m
}

func TestTailStateRules(t *testing.T) {
	const (
		user    = `{"relay":"user","by":"a","message":{"type":"user","uuid":"u1","message":{"content":"x"}}}`
		initEv  = `{"type":"system","subtype":"init"}`
		ask     = `{"type":"control_request","request_id":"p","request":{"subtype":"can_use_tool"}}`
		task    = `{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c"}`
		refused = `{"type":"result","is_error":true,"api_error_status":401}`
	)
	n := func(m map[string]any, key string) int { l, _ := m[key].([]any); return len(l) }

	m := state(t, initEv, ask, task, user, `{"relay":"exited","reason":"running_in_background"}`)
	if m["working"] != false || m["bg_refused"] != true || n(m, "open") != 0 {
		t.Errorf("after an exit: %v", m)
	}
	if bg := m["bg"].([]any); bg[len(bg)-1].(map[string]any)["type"] != "end_all" {
		t.Errorf("an exit ends the tasks: %v", bg)
	}
	m = state(t, initEv, ask, `{"relay":"sleeping"}`)
	if m["sleep"] != "sleeping" || m["working"] != false {
		t.Errorf("asleep: %v", m)
	}
	m = state(t, `{"relay":"sleeping"}`, `{"relay":"waking"}`)
	if m["sleep"] != "waking" {
		t.Errorf("waking: %v", m)
	}
	m = state(t, `{"relay":"sleeping"}`, `{"relay":"wake_failed"}`)
	if _, has := m["sleep"]; has {
		t.Errorf("a failed wake is no sleep: %v", m)
	}
	m = state(t, initEv, ask, `{"relay":"sleeping"}`, `{"relay":"started","claude_version":"9"}`)
	if m["working"] != false || n(m, "open") != 0 || m["sleep"] != nil || m["started"].(map[string]any)["claude_version"] != "9" {
		t.Errorf("a new process waits on nothing: %v", m)
	}
	m = state(t, initEv, `{"relay":"interrupted"}`)
	if m["working"] != false {
		t.Errorf("interrupted: %v", m)
	}
	m = state(t, initEv, refused)
	if m["not_signed_in"] != true || m["working"] != false {
		t.Errorf("refused sign-in: %v", m)
	}
	m = state(t, `{"type":"assistant","error":"authentication_failed","message":{}}`)
	if m["not_signed_in"] != true {
		t.Errorf("refused sign-in: %v", m)
	}
	m = state(t, refused, `{"type":"assistant","message":{}}`)
	if m["not_signed_in"] != false {
		t.Errorf("signed in again: %v", m)
	}
	m = state(t, refused, `{"type":"result","is_error":false}`)
	if m["not_signed_in"] != false {
		t.Errorf("signed in again: %v", m)
	}
	// A message said mid-turn that was taken up is not held any more.
	m = state(t, initEv, ask, user, `{"type":"command_lifecycle","command_uuid":"u1","state":"queued"}`,
		`{"type":"command_lifecycle","command_uuid":"u1","state":"started"}`)
	if n(m, "open") != 1 {
		t.Errorf("taken up: %v", m)
	}
	m = state(t, initEv, user, `{"type":"result"}`)
	if n(m, "open") != 0 {
		t.Errorf("read in the turn that ended: %v", m)
	}
	// Only the last list of what runs, and of one task's progress.
	m = state(t, `{"type":"system","subtype":"background_tasks_changed","tasks":[1]}`,
		`{"type":"system","subtype":"background_tasks_changed","tasks":[]}`)
	if n(m, "bg") != 1 {
		t.Errorf("one list: %v", m)
	}
	many := []string{}
	for i := 0; i < bgEventsMax+5; i++ {
		many = append(many, `{"type":"system","subtype":"task_updated","task_id":"t`+strconv.Itoa(i)+`"}`)
	}
	if got := n(state(t, many...), "bg"); got != bgEventsMax {
		t.Errorf("%d events kept", got)
	}
	// A line that is not JSON, or says nothing of the state, is passed over.
	st := newTailState()
	st.see([]byte(`{"seq":1,"ev":{"type":"system"` + "\n"))
	st.see([]byte(`{"seq":2,"ev":{"type":"user","message":{}}}` + "\n"))
	if st.working {
		t.Error("working from nothing")
	}
}

func TestTailStateReloadedVersion(t *testing.T) {
	m := state(t, `{"relay":"started","claude_version":"2.1.1 (Claude Code)","claude_path":"/c"}`,
		`{"relay":"claude_reloaded","version":"2.1.2 (Claude Code)","from":"2.1.1 (Claude Code)"}`)
	st, _ := m["started"].(map[string]any)
	if st["claude_version"] != "2.1.2 (Claude Code)" || st["claude_path"] != "/c" {
		t.Errorf("after a reload: %v", m)
	}
	// With no start in the log, there is nothing to say it of.
	if m = state(t, `{"relay":"claude_reloaded","version":"2.1.2"}`); m["started"] != nil {
		t.Errorf("no start: %v", m)
	}
}

// Of a run of plain answers only the last is decoded, to the same end as all.
func TestTailStateRunOfWords(t *testing.T) {
	words := func(model string, tokens int) string {
		return `{"type":"assistant","message":{"model":"` + model + `","content":[{"type":"text","text":"x"}],` +
			`"usage":{"input_tokens":` + strconv.Itoa(tokens) + `}}}`
	}
	tokens := func(m map[string]any) any {
		c, _ := m["context"].(map[string]any)
		u, _ := c["usage"].(map[string]any)
		return u["input_tokens"]
	}
	m := state(t, words("claude-a", 1), words("claude-b", 2))
	if m["model"] != "claude-b" || tokens(m) != 2.0 {
		t.Errorf("the last words: %v", m)
	}
	// What comes after them is after them.
	m = state(t, words("claude-a", 1), `{"type":"system","subtype":"init","model":"claude-c"}`)
	if m["model"] != "claude-c" || tokens(m) != 1.0 {
		t.Errorf("an init after words: %v", m)
	}
	// An error Claude Code wrote itself keeps the context, and a sub-agent's
	// words change nothing.
	m = state(t, words("claude-a", 1), words("<synthetic>", 9),
		`{"type":"assistant","parent_tool_use_id":"c","message":{"model":"claude-sub","usage":{"input_tokens":7}}}`)
	if m["model"] != "claude-a" || tokens(m) != 1.0 {
		t.Errorf("synthetic and sub-agent: %v", m)
	}
	// A refused login stays said until words come.
	m = state(t, `{"type":"assistant","error":"authentication_failed","message":{"model":"<synthetic>"}}`)
	if m["not_signed_in"] != true {
		t.Errorf("not signed in: %v", m)
	}
	m = state(t, `{"type":"assistant","error":"authentication_failed","message":{"model":"<synthetic>"}}`, words("claude-a", 1))
	if m["not_signed_in"] != false {
		t.Errorf("signed in again: %v", m)
	}
}

// A finished restore is one row, where it began; one still going is the
// banner's, after `live`.
// A pick of the default names no model, so a device attaching before the next
// turn must not be told the old one.
func TestTailStateDefaultModel(t *testing.T) {
	init := func(model string) string {
		return `{"type":"system","subtype":"init","model":"` + model + `"}`
	}
	pick := func(model string) string { return `{"relay":"settings_changed","model":"` + model + `"}` }
	if m := state(t, init("claude-a"), pick("default")); m["model"] != nil {
		t.Errorf("after default: %v", m["model"])
	}
	if m := state(t, init("claude-a"), pick("default"), init("claude-b")); m["model"] != "claude-b" {
		t.Errorf("after a turn: %v", m["model"])
	}
	if m := state(t, init("claude-a"), pick("sonnet")); m["model"] != "claude-a" {
		t.Errorf("after another pick: %v", m["model"])
	}
}

func TestTailStateKeepsAFinishedRestore(t *testing.T) {
	st := newTailState()
	card := func(id, phase, at string) {
		st.see([]byte(`{"seq":1,"ev":{"relay":"restore","id":"` + id + `","phase":"` + phase + `"},"ts":"` + at + `"}` + "\n"))
	}
	card("a", "waiting", "1")
	card("a", "asking", "2")
	if len(st.rows) != 0 {
		t.Fatalf("a running one is a row: %v", st.rows)
	}
	card("a", "done", "3")
	card("b", "counting", "4")
	card("b", "done", "5")
	got := []string{}
	for _, r := range st.rows {
		got = append(got, r.At+" "+string(r.Ev[0]))
	}
	want := []string{`1 {"relay":"restore","id":"a","phase":"done"}`, `4 {"relay":"restore","id":"b","phase":"done"}`}
	if !slices.Equal(got, want) {
		t.Errorf("%q", got)
	}
}

func TestTailStateReloadAndRestoreOrder(t *testing.T) {
	st := newTailState()
	see := func(ev, at string) {
		st.see([]byte(`{"seq":1,"ev":` + ev + `,"ts":"` + at + `"}` + "\n"))
	}
	// Reload 1: nothing to restore -> note alone.
	see(`{"relay":"started","claude_version":"2.1.0"}`, "1")
	see(`{"relay":"claude_reloaded","version":"2.1.1","from":"2.1.0"}`, "2")
	// Reload 2: restore arrives before claude_reloaded, finishes after.
	see(`{"relay":"started","claude_version":"2.1.1"}`, "3")
	see(`{"relay":"restore","id":"r2","phase":"counting"}`, "4")
	see(`{"relay":"claude_reloaded","version":"2.1.2","from":"2.1.1"}`, "5")
	see(`{"relay":"restore","id":"r2","phase":"done"}`, "6")
	// Reload 3: restore finishes before claude_reloaded arrives.
	see(`{"relay":"started","claude_version":"2.1.2"}`, "7")
	see(`{"relay":"restore","id":"r3","phase":"counting"}`, "8")
	see(`{"relay":"restore","id":"r3","phase":"done"}`, "9")
	see(`{"relay":"claude_reloaded","version":"2.1.3","from":"2.1.2"}`, "10")

	var got []string
	for _, r := range st.rows {
		var kinds []string
		for _, raw := range r.Ev {
			var e struct {
				Relay string `json:"relay"`
				ID    string `json:"id"`
				Ver   string `json:"version"`
			}
			json.Unmarshal(raw, &e)
			kinds = append(kinds, e.Relay+":"+e.Ver+e.ID)
		}
		got = append(got, r.At+" "+strings.Join(kinds, "+"))
	}
	want := []string{
		"2 claude_reloaded:2.1.1",
		"4 claude_reloaded:2.1.2",
		"4 restore:r2",
		"8 claude_reloaded:2.1.3+restore:r3",
	}
	if !slices.Equal(got, want) {
		t.Errorf("got %v, want %v", got, want)
	}
}

func TestTailStateRows(t *testing.T) {
	ask := func(id, tool, input string) string {
		return `{"type":"control_request","request_id":"` + id + `","request":{"subtype":"can_use_tool","tool_name":"` + tool + `","input":` + input + `}}`
	}
	rows := func(m map[string]any) []string {
		out := []string{}
		for _, r := range m["rows"].([]any) {
			kinds := []string{}
			for _, e := range r.(map[string]any)["ev"].([]any) {
				ev := e.(map[string]any)
				k, _ := ev["relay"].(string)
				if k == "" {
					k, _ = ev["type"].(string)
				}
				kinds = append(kinds, k)
			}
			out = append(out, strings.Join(kinds, "+"))
		}
		return out
	}
	// A question is the transcript's; an answer for nothing asked is no row.
	got := rows(state(t, ask("q", "AskUserQuestion", `{}`), `{"relay":"answered","request_id":"q"}`,
		`{"relay":"answered","request_id":"none"}`, `{"type":"result","subtype":"success"}`))
	if len(got) != 0 {
		t.Errorf("no rows: %v", got)
	}
	// A card still waiting when its process goes is withdrawn; an exit's note
	// goes when another claude starts.
	got = rows(state(t, ask("a", "Bash", `{}`), `{"relay":"exited","code":1}`))
	if !slices.Equal(got, []string{"control_request+control_cancel_request", "exited"}) {
		t.Errorf("exit: %v", got)
	}
	got = rows(state(t, `{"relay":"exited","code":1}`, ask("a", "Bash", `{}`), `{"relay":"started"}`))
	if !slices.Equal(got, []string{"control_request+control_cancel_request"}) {
		t.Errorf("started: %v", got)
	}
	// A restart is waited for until it happens or the process goes.
	wait := `{"relay":"restart_deferred","tasks":1}`
	if state(t, wait)["restart"] == nil {
		t.Error("the wait is not said")
	}
	for _, over := range []string{`{"relay":"restarted"}`, `{"relay":"exited"}`} {
		if got := state(t, wait, over)["restart"]; got != nil {
			t.Errorf("after %s: %v", over, got)
		}
	}
	// A database card is an ask of the relay's: it waits, is answered, and is
	// withdrawn with its claude as the relay says it.
	db := `{"relay":"db_ask","request_id":"db-1","kind":"read"}`
	m := state(t, db, db, `{"relay":"db_ask","request_id":"claude-like"}`)
	if open := m["open"].([]any); len(open) != 1 || open[0].(map[string]any)["request_id"] != "db-1" {
		t.Errorf("open: %v", open)
	}
	if got := rows(state(t, db, `{"relay":"answered","request_id":"db-1"}`)); !slices.Equal(got, []string{"db_ask+answered"}) {
		t.Errorf("answered: %v", got)
	}
	m = state(t, db, `{"relay":"exited","code":0}`)
	ev := m["rows"].([]any)[0].(map[string]any)["ev"].([]any)[1].(map[string]any)
	if ev["relay"] != "answered" || ev["cancelled"] != true {
		t.Errorf("withdrawn: %v", ev)
	}

	// A long input is cut, and the oldest rows go past the cap.
	long := strings.Repeat("é", rowStringMax)
	var lines []string
	for i := range 40 {
		id := "c" + strconv.Itoa(i)
		lines = append(lines, ask(id, "Write", `{"content":"`+long+`","more":["`+long+`",1]}`),
			`{"relay":"answered","request_id":"`+id+`"}`)
	}
	m = state(t, lines...)
	all := m["rows"].([]any)
	b, _ := json.Marshal(all)
	if len(all) == 0 || len(all) >= 40 || len(b) > rowsMax+rowsMax/8 {
		t.Fatalf("capped: %d rows, %d bytes", len(all), len(b))
	}
	evs := all[len(all)-1].(map[string]any)["ev"].([]any)
	if evs[1].(map[string]any)["request_id"] != "c39" {
		t.Errorf("the newest is not kept: %v", evs[1])
	}
	input := evs[0].(map[string]any)["request"].(map[string]any)["input"].(map[string]any)
	content := input["content"].(string)
	if len(content) > rowStringMax+len("…") || !strings.HasSuffix(content, "é…") {
		t.Errorf("cut: %d bytes", len(content))
	}
}

func TestTailStateAvailableCommands(t *testing.T) {
	cmds := `{"relay":"available_commands","commands":[{"name":"compact","description":"Keep a summary","builtin":true},{"name":"deploy-check","description":"Check deploy"}]}`
	m := state(t, cmds)
	raw, ok := m["available_commands"].(map[string]any)
	if !ok {
		t.Fatalf("missing available_commands in banner: %v", m)
	}
	list, _ := raw["commands"].([]any)
	if len(list) != 2 {
		t.Fatalf("available_commands count = %d, want 2: %v", len(list), raw)
	}
	// Switching backends clears stale commands until the new backend emits its own.
	m = state(t, cmds, `{"relay":"backend_switched","from":"claude","to":"agy"}`)
	if _, has := m["available_commands"]; has {
		t.Errorf("stale available_commands kept across backend_switched: %v", m)
	}
	m = state(t, cmds, `{"relay":"backend_switched","from":"claude","to":"agy"}`,
		`{"relay":"available_commands","commands":[{"name":"plan","description":"Plan mode"}]}`)
	raw, ok = m["available_commands"].(map[string]any)
	if !ok {
		t.Fatalf("new backend available_commands missing: %v", m)
	}
	if list, _ := raw["commands"].([]any); len(list) != 1 || list[0].(map[string]any)["name"] != "plan" {
		t.Errorf("unexpected agy available_commands: %v", raw)
	}
}

func TestTailStateResultBuildsContextWhenMissing(t *testing.T) {
	// No prior assistant usage: result populates t.context and t.window.
	m := state(t, `{"type":"result","subtype":"success","usage":{"input_tokens":1200,"cache_read_input_tokens":300,"output_tokens":80},"modelUsage":{"gemini-4-neon":{"contextWindow":1048576}}}`)
	ctx, ok := m["context"].(map[string]any)
	if !ok {
		t.Fatalf("expected context built from result, got %#v", m)
	}
	if ctx["model"] != "gemini-4-neon" {
		t.Errorf("context.model = %v; want gemini-4-neon", ctx["model"])
	}
	u := ctx["usage"].(map[string]any)
	if u["input_tokens"] != 1200.0 || u["cache_read_input_tokens"] != 300.0 || u["output_tokens"] != 80.0 {
		t.Errorf("context.usage = %#v", u)
	}
	if m["usage"].(map[string]any)["window"] != 1048576.0 {
		t.Errorf("usage.window = %v; want 1048576", m["usage"].(map[string]any)["window"])
	}

	// Prior assistant usage already present: result preserves it while updating window.
	m = state(t,
		`{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":56000}}}`,
		`{"type":"result","subtype":"success","usage":{"input_tokens":5,"output_tokens":7},"modelUsage":{"claude-opus-5-5":{"contextWindow":1000000}}}`,
	)
	ctx = m["context"].(map[string]any)
	if ctx["usage"].(map[string]any)["input_tokens"] != 56000.0 {
		t.Errorf("existing context overwritten by result: %#v", ctx)
	}
	if m["usage"].(map[string]any)["window"] != 1000000.0 {
		t.Errorf("usage.window = %v; want 1000000", m["usage"].(map[string]any)["window"])
	}
}
