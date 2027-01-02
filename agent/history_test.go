package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func msgID(n int) string { return fmt.Sprintf("00000000-0000-4000-8000-%012d", n) }

func said(n int, text string) string {
	return fmt.Sprintf(`{"type":"user","uuid":"%s","timestamp":"2026-12-24T08:00:00Z","message":{"role":"user","content":%q}}`, msgID(n), text)
}

func answer(n int, text string) string {
	return fmt.Sprintf(`{"type":"assistant","uuid":"%s","message":{"role":"assistant","content":[{"type":"text","text":%q}]}}`, msgID(n), text)
}

func call(n int, id, name string) string {
	return fmt.Sprintf(`{"type":"assistant","uuid":"%s","message":{"role":"assistant","content":[{"type":"tool_use","id":%q,"name":%q,"input":{"file_path":"/f"}}]}}`, msgID(n), id, name)
}

func gave(n int, id, out string, failed bool) string {
	return fmt.Sprintf(`{"type":"user","uuid":"%s","toolUseResult":{"stdout":%q},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":%q,"content":%q,"is_error":%v}]}}`, msgID(n), out, id, out, failed)
}

func talk(from, to int) []string {
	var out []string
	for i := from; i < to; i++ {
		if i%2 == 0 {
			out = append(out, said(i, fmt.Sprintf("question %d", i)))
		} else {
			out = append(out, answer(i, fmt.Sprintf("answer %d", i)))
		}
	}
	return out
}

type page struct {
	head struct {
		At, N, Total            int
		First, Last, Generation string
		MoreBefore              bool `json:"more_before"`
		MoreAfter               bool `json:"more_after"`
	}
	lines []string
	ids   []string
}

func (r *rig) history(args ...string) page {
	r.t.Helper()
	out, code := r.run(nil, append([]string{"history"}, args...)...)
	if code != 0 {
		r.t.Fatalf("history %v: %d %s", args, code, out)
	}
	all := strings.Split(out, "\n")
	var p page
	if err := json.Unmarshal([]byte(all[0]), &p.head); err != nil {
		r.t.Fatalf("header %q: %v", all[0], err)
	}
	p.lines = all[1:]
	for _, l := range p.lines {
		var v struct{ UUID string }
		if json.Unmarshal([]byte(l), &v) != nil {
			r.t.Fatalf("not a line: %.80s", l)
		}
		p.ids = append(p.ids, v.UUID)
	}
	return p
}

func (p page) spans(t *testing.T, from, to int) {
	t.Helper()
	if len(p.ids) != to-from || len(p.ids) > 0 && (p.ids[0] != msgID(from) || p.ids[len(p.ids)-1] != msgID(to-1)) {
		t.Fatalf("want messages %d..%d, got %d: %v", from, to-1, len(p.ids), p.ids)
	}
}

func transcriptFile(r *rig, session string) string {
	return filepath.Join(r.home, ".claude", "projects", "-some-project", session+".jsonl")
}

func (r *rig) indexFile(session string) string {
	return filepath.Join(filepath.Dir(r.agentsRoot()), "index", session+".idx")
}

func (r *rig) appendTo(session, s string) {
	f, err := os.OpenFile(transcriptFile(r, session), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		r.t.Fatal(err)
	}
	defer f.Close()
	f.WriteString(s)
}

func TestHistoryPagesAndAppends(t *testing.T) {
	r := newRig(t)
	lines := talk(0, 120)
	lines = append([]string{
		`{"type":"summary","summary":"x"}`,
		`{"type":"assistant","isSidechain":true,"uuid":"s","message":{"content":"sub-agent"}}`,
		`{"type":"user","isMeta":true,"uuid":"m","message":{"content":"meta"}}`,
	}, lines...)
	r.writeTranscript(sDone, lines)

	p := r.history("open", "--session", sDone)
	p.spans(t, 70, 120)
	if p.head.At != 70 || p.head.N != 50 || p.head.Total != 120 || !p.head.MoreBefore || p.head.MoreAfter ||
		p.head.First != msgID(70) || p.head.Last != msgID(119) || p.head.Generation == "" {
		t.Fatalf("header: %+v", p.head)
	}
	gen := p.head.Generation
	if st, err := os.Stat(r.indexFile(sDone)); err != nil || st.Mode().Perm() != 0o600 && os.PathSeparator == '/' {
		t.Fatalf("the index: %v %v", st, err)
	}
	r.history("page", "--session", sDone, "--before", msgID(70)).spans(t, 20, 70)
	first := r.history("page", "--session", sDone, "--before", msgID(20), "--limit", "200")
	first.spans(t, 0, 20)
	if first.head.MoreBefore {
		t.Error("nothing is before the first")
	}
	r.history("page", "--session", sDone, "--after", msgID(9), "--limit", "5").spans(t, 10, 15)
	j := r.history("jump", "--session", sDone, "--id", msgID(60), "--around", "3")
	j.spans(t, 57, 64)
	if !j.head.MoreAfter || !j.head.MoreBefore {
		t.Errorf("jump header: %+v", j.head)
	}
	r.history("jump", "--session", sDone, "--id", msgID(1), "--around", "3").spans(t, 0, 5)

	// What is written since is indexed on the next call, a half line left for
	// the one after; the index is the same one.
	half := said(121, "half")
	r.appendTo(sDone, said(120, "new")+"\n"+half[:20])
	p = r.history("open", "--session", sDone, "--tail", "2")
	p.spans(t, 119, 121)
	if p.head.Total != 121 || p.head.Generation != gen {
		t.Fatalf("after an append: %+v", p.head)
	}
	r.appendTo(sDone, half[20:]+"\n")
	p = r.history("open", "--session", sDone, "--tail", "2")
	p.spans(t, 120, 122)
	if p.head.Generation != gen {
		t.Error("an append rebuilt the index")
	}

	for _, args := range [][]string{
		{"jump", "--session", sDone, "--id", msgID(999)},
		{"page", "--session", sDone, "--before", msgID(999)},
		{"page", "--session", sDone, "--after", "not-an-id"},
	} {
		if out, code := r.run(nil, append([]string{"history"}, args...)...); code != 1 || !strings.Contains(out, `"not found"`) {
			t.Errorf("%v: %d %s", args, code, out)
		}
	}
	for _, args := range [][]string{
		{}, {"drop"}, {"open"}, {"open", "--session", "../x"}, {"open", "--session", sDone, "--tail", "0"},
		{"open", "--session", sDone, "--tail", "501"}, {"page", "--session", sDone},
		{"page", "--session", sDone, "--before", "a", "--after", "b"},
		{"jump", "--session", sDone, "--id", "a", "--around", "-1"}, {"open", "--nope"},
	} {
		if _, code := r.run(nil, append([]string{"history"}, args...)...); code != exitUsage {
			t.Errorf("%v: %d, want usage", args, code)
		}
	}
}

// Lines that end CRLF are records as any, and a page of them reads.
func TestHistoryWithCarriageReturns(t *testing.T) {
	r := newRig(t)
	r.writeTranscript(sDone, talk(0, 8))
	b, err := os.ReadFile(transcriptFile(r, sDone))
	if err != nil {
		t.Fatal(err)
	}
	os.WriteFile(transcriptFile(r, sDone), bytes.ReplaceAll(b, []byte("\n"), []byte("\r\n")), 0o600)
	p := r.history("open", "--session", sDone)
	p.spans(t, 0, 8)
	r.appendTo(sDone, said(8, "more")+"\r\n")
	q := r.history("open", "--session", sDone, "--tail", "3")
	q.spans(t, 6, 9)
	if q.head.Generation != p.head.Generation {
		t.Error("an append rebuilt the index")
	}
}

// An index cut anywhere, or with any byte of it wrong, is read or refused,
// never a crash.
func TestDecodeIndexOfAnything(t *testing.T) {
	x := &histIndex{covered: 100, recs: []histRec{{off: 0, n: 40}, {off: 41, n: 50}}}
	good := x.encode()
	for i := range good {
		decodeIndex(good[:i])
		bad := bytes.Clone(good)
		bad[i] ^= 0xff
		decodeIndex(bad)
	}
}

func TestHistoryRebuildsWhatNoLongerMatches(t *testing.T) {
	r := newRig(t)
	r.writeTranscript(sDone, talk(0, 10))
	gen := r.history("open", "--session", sDone).head.Generation

	again := func(what string, from, to int) {
		t.Helper()
		p := r.history("open", "--session", sDone)
		p.spans(t, from, to)
		if p.head.Generation == gen {
			t.Fatalf("%s did not rebuild the index", what)
		}
		gen = p.head.Generation
	}
	// Cut short.
	r.writeTranscript(sDone, talk(0, 6))
	again("a shorter transcript", 0, 6)
	// Rewritten longer, with another end where the index stopped.
	r.writeTranscript(sDone, talk(100, 112))
	again("a rewritten transcript", 100, 112)
	// Another file in its place with the very same bytes at the end.
	b, _ := os.ReadFile(transcriptFile(r, sDone))
	os.WriteFile(transcriptFile(r, sDone)+".new", b, 0o600)
	os.Rename(transcriptFile(r, sDone)+".new", transcriptFile(r, sDone))
	if os.PathSeparator == '/' {
		again("another file", 100, 112)
	}
	// A damaged index, in every way it can be.
	good, _ := os.ReadFile(r.indexFile(sDone))
	damaged := map[string][]byte{
		"garbage":       []byte("not an index at all"),
		"cut":           good[:len(good)-7],
		"version":       append(append(append([]byte{}, good[:4]...), 9), good[5:]...),
		"a wild offset": append(append([]byte{}, good[:histHeaderLen]...), append([]byte{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f}, good[histHeaderLen+8:]...)...),
	}
	for what, bytes := range damaged {
		os.WriteFile(r.indexFile(sDone), bytes, 0o600)
		again("a "+what+" index", 100, 112)
	}
	// A change in the middle that keeps the end, seen when the line is read.
	long := talk(0, 200)
	r.writeTranscript(sDone, long)
	again("a new transcript", 150, 200)
	raw, _ := os.ReadFile(transcriptFile(r, sDone))
	changed := strings.Replace(string(raw), msgID(160), msgID(960), 1)
	f, _ := os.OpenFile(transcriptFile(r, sDone), os.O_WRONLY, 0o600)
	f.WriteString(changed) // in place: the same file, the same length
	f.Close()
	p := r.history("open", "--session", sDone)
	if p.ids[10] != msgID(960) || p.head.Generation == gen {
		t.Fatalf("an edit in the middle was not seen: %v %s", p.ids[10], p.head.Generation)
	}
}

func TestHistoryKeepsAToolWithItsCallAndAPageWithinItsBytes(t *testing.T) {
	r := newRig(t)
	lines := talk(0, 4)
	lines = append(lines, call(4, "a", "Bash"), call(5, "b", "Bash"), gave(6, "a", "A", false), gave(7, "b", "B", false))
	lines = append(lines, talk(8, 10)...)
	r.writeTranscript(sDone, lines)
	// The last three would start at b's result; both calls come with them.
	r.history("open", "--session", sDone, "--tail", "3").spans(t, 4, 10)
	p := r.history("open", "--session", sDone, "--tail", "3")
	if strings.Contains(p.lines[2], "toolUseResult") || !strings.Contains(p.lines[2], `"A"`) {
		t.Errorf("a result is carried once: %s", p.lines[2])
	}
	// A result with no call anywhere does not pull the whole file in.
	r.writeTranscript(sDone, append(talk(0, histWidenMax+20), gave(9999, "lost", "x", false)))
	if p := r.history("open", "--session", sDone, "--tail", "1"); len(p.ids) != histWidenMax+1 {
		t.Errorf("%d lines for a lost call", len(p.ids))
	}

	big := strings.Repeat("y", 200<<10)
	lines = nil
	for i := 0; i < 10; i++ {
		lines = append(lines, answer(i, big))
	}
	r.writeTranscript(sDone, lines)
	r.history("open", "--session", sDone).spans(t, 8, 10)
	r.history("page", "--session", sDone, "--after", msgID(0)).spans(t, 1, 3)
	r.history("jump", "--session", sDone, "--id", msgID(5)).spans(t, 4, 6)

	// A line too long for any page stays one line: a tool's result saying so,
	// its error flag kept; anything else empty. A picture gives up its bytes.
	huge := strings.Repeat("z", transcriptMaxLine+1)
	picture := fmt.Sprintf(`{"type":"user","uuid":"%s","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"%s"}},{"type":"text","text":"look"}]}}`,
		msgID(3), strings.Repeat("QUJD", transcriptMaxLine/4+1))
	asked := fmt.Sprintf(`{"type":"user","uuid":"%s","toolUseResult":{"answers":{"q":"a"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q","content":"ok"}]}}`, msgID(5))
	r.writeTranscript(sDone, []string{call(0, "a", "Bash"), gave(1, "a", huge, true), answer(2, huge), picture, call(4, "q", "AskUserQuestion"), asked})
	p = r.history("open", "--session", sDone)
	p.spans(t, 0, 6)
	if len(p.lines[1]) > 1000 || !strings.Contains(p.lines[1], "too large") || !strings.Contains(p.lines[1], `"is_error":true`) {
		t.Errorf("a huge result: %.200s", p.lines[1])
	}
	if len(p.lines[2]) > 1000 || !strings.Contains(p.lines[2], `"content":[]`) {
		t.Errorf("a huge answer: %.200s", p.lines[2])
	}
	if !strings.Contains(p.lines[3], `"omitted":true`) || !strings.Contains(p.lines[3], `"look"`) {
		t.Errorf("a picture: %.300s", p.lines[3])
	}
	if !strings.Contains(p.lines[5], `"answers"`) {
		t.Errorf("a question's answer is only beside its result: %s", p.lines[5])
	}
}

func TestHistoryPromptsAndChanges(t *testing.T) {
	r := newRig(t)
	r.writeTranscript(sDone, []string{
		said(0, "do it"),
		call(1, "w", "Write"), gave(2, "w", "written", false),
		call(3, "e", "Edit"), gave(4, "e", "no", true),
		call(5, "b", "Bash"), gave(6, "b", "ran", false),
		said(7, "<command-name>/compact</command-name><command-args></command-args>"),
		said(8, strings.Repeat("long ", promptMaxBytes)),
		call(9, "open", "Write"),
		call(10, "r", "Read"), gave(11, "r", "text of the file", false),
		call(12, "a", "Agent"), gave(13, "a", "found", false),
	})
	out, code := r.run(nil, "history", "prompts", "--session", sDone)
	var got struct{ Prompts []struct{ UUID, Text string } }
	if code != 0 || json.Unmarshal([]byte(out), &got) != nil || len(got.Prompts) != 2 ||
		got.Prompts[0].Text != "do it" || got.Prompts[1].Text != "/compact" || got.Prompts[1].UUID != msgID(7) {
		t.Fatalf("prompts: %d %s", code, out)
	}
	out, _ = r.run(nil, "history", "prompts", "--session", sDone, "--limit", "1")
	if json.Unmarshal([]byte(out), &got) != nil || len(got.Prompts) != 1 || got.Prompts[0].Text != "/compact" {
		t.Fatalf("the newest prompts: %s", out)
	}

	out, code = r.run(nil, "history", "changes", "--session", sDone)
	lines := strings.Split(out, "\n")
	if code != 0 || len(lines) != 4 || lines[0] != `{"truncated":false}` || !strings.Contains(lines[1], `"id":"w"`) ||
		!strings.Contains(lines[2], `"id":"r"`) || !strings.Contains(lines[3], `"id":"a"`) ||
		strings.Contains(out, "text of the file") {
		t.Fatalf("changes: %d %s", code, out)
	}
	big := fmt.Sprintf(`{"type":"assistant","uuid":"%s","message":{"content":[{"type":"tool_use","id":"ID","name":"Write","input":{"content":"%s"}}]}}`, msgID(0), strings.Repeat("c", 400<<10))
	var many []string
	for i := 0; i < 4; i++ {
		id := fmt.Sprint("x", i)
		many = append(many, strings.Replace(big, `"ID"`, `"`+id+`"`, 1), gave(100+i, id, "ok", false))
	}
	r.writeTranscript(sDone, many)
	out, _ = r.run(nil, "history", "changes", "--session", sDone)
	lines = strings.Split(out, "\n")
	if len(lines) != 3 || lines[0] != `{"truncated":true}` || !strings.Contains(lines[2], `"id":"x3"`) {
		t.Fatalf("changes past its bytes: %d lines %.40s", len(lines), out)
	}
}

func TestHistoryWithNoTranscriptAndTwoAtOnce(t *testing.T) {
	r := newRig(t)
	if p := r.history("open", "--session", sDone); p.head.Total != 0 || len(p.lines) != 0 || p.head.MoreBefore {
		t.Fatalf("no transcript: %+v", p.head)
	}
	if indexReady(sDone) {
		t.Error("ready with no transcript")
	}
	r.writeTranscript(sDone, talk(0, 3000))
	var wg sync.WaitGroup
	got := make([]page, 6)
	for i := range got {
		wg.Add(1)
		go func() {
			defer wg.Done()
			got[i] = r.history("open", "--session", sDone)
		}()
	}
	wg.Wait()
	for _, p := range got {
		p.spans(t, 2950, 3000)
		if p.head.Generation != got[0].head.Generation {
			t.Error("two built it apart")
		}
	}
}

func TestIndexReadyAndKept(t *testing.T) {
	r := newRig(t)
	t.Setenv("HOME", r.home)
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	t.Setenv("USERPROFILE", r.home)
	t.Setenv("LOCALAPPDATA", filepath.Join(r.home, "local"))
	r.writeTranscript(sDone, talk(0, 10))
	if indexReady(sDone) || indexReady("../x") {
		t.Error("ready before it was built")
	}
	kickIndex("../x")
	kickIndex(sDone)
	kickIndex(sDone)
	for end := time.Now().Add(10 * time.Second); !indexReady(sDone); time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("never built")
		}
	}
	r.writeTranscript(sDone, talk(0, 2))
	if indexReady(sDone) {
		t.Error("ready for a transcript that was cut")
	}
}

// oldLog leaves the log an earlier run of the agent w/t wrote: n events of
// some 600 bytes.
func (r *rig) oldLog(n int) {
	dir := r.agentDir("w", "t")
	os.MkdirAll(dir, 0o700)
	var log strings.Builder
	for i := 1; i <= n; i++ {
		ev := fmt.Sprintf(`{"type":"assistant","message":{"content":[{"type":"text","text":"line %d %s"}]}}`, i, strings.Repeat("x", 500))
		if i == 1 {
			ev = `{"type":"system","subtype":"init","model":"claude-x"}`
		}
		fmt.Fprintf(&log, `{"seq":%d,"ev":%s,"ts":"2026-12-24T08:00:00Z"}`+"\n", i, ev)
	}
	os.WriteFile(filepath.Join(dir, "log"), []byte(log.String()), 0o600)
}

// replayed counts the lines of the log among all, and names the first.
func replayed(all []env) (lines int, first uint64) {
	for _, e := range all {
		if e.Seq > 0 {
			lines++
			if first == 0 {
				first = e.Seq
			}
		}
	}
	return
}

// An agent with no index, as one that finished no turn since the index came:
// the index is made first, and its long log is not sent whole (#1329).
func TestAttachTailMakesTheIndexFirst(t *testing.T) {
	r := newRig(t)
	r.writeTranscript(sDone, talk(0, 40))
	r.oldLog(9000) // over 5 MB
	r.start("w", "t", "--resume", sDone)
	if _, err := os.Stat(r.indexFile(sDone)); err == nil {
		t.Fatal("an index before the attach")
	}
	a := r.attach("dev", "--tail", "262144")
	a.mustWait("live", isType("relay:live"))
	all := a.snapshot()
	a.mu.Lock()
	size := a.size
	a.mu.Unlock()
	if all[0].Ev["tail"] != true || size >= 1<<20 {
		t.Fatalf("%v, %d bytes", all[0].Ev, size)
	}
}

// An index that cannot be made, or not in time: the whole log, as before.
func TestAttachTailSendsAllWhereNoIndexCanBeHad(t *testing.T) {
	for name, block := range map[string]func(*testing.T, *rig){
		"its folder is a file": func(t *testing.T, r *rig) {
			dir := filepath.Dir(r.indexFile(sDone))
			os.MkdirAll(filepath.Dir(dir), 0o700)
			if err := os.WriteFile(dir, nil, 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"it takes too long": func(t *testing.T, r *rig) { r.holdIndex(t, sDone) },
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			r.writeTranscript(sDone, talk(0, 40))
			r.oldLog(300)
			r.start("w", "t", "--resume", sDone)
			block(t, r)
			a := r.attach("dev", "--tail", "20000")
			a.mustWait("live", isType("relay:live"))
			all := a.snapshot()
			if n, first := replayed(all); all[0].Ev["tail"] != nil || n < 300 || first != 1 {
				t.Fatalf("%v, %d lines from %d", all[0].Ev, n, first)
			}
		})
	}
}

// holdIndex keeps the session's index from being made, as another helper at
// work on it would, until the returned call or the end of the test.
func (r *rig) holdIndex(t *testing.T, session string) (release func()) {
	t.Helper()
	dir := filepath.Dir(r.indexFile(session))
	os.MkdirAll(dir, 0o700)
	f, _, err := lockFile(filepath.Join(dir, session+".lock"), false)
	if err != nil {
		t.Fatal(err)
	}
	release = sync.OnceFunc(func() { f.Close() })
	t.Cleanup(release)
	return release
}

// What happens while the index is made reaches the device once, in order,
// after what the log held when it attached.
func TestAttachTailLosesNothingWhileTheIndexIsMade(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_INDEX_WAIT=1m")
	r.writeTranscript(sDone, talk(0, 40))
	r.oldLog(300)
	r.start("w", "t", "--resume", sDone)
	release := r.holdIndex(t, sDone)
	other := r.attach("other")
	other.mustWait("live", isType("relay:live"))

	// The device's own input shows that it is registered.
	a := r.attach("dev", "--tail", "20000")
	a.user("one")
	other.mustWait("answer", resultText("echo: one"))
	if got := a.snapshot(); len(got) != 0 {
		t.Fatalf("sent before the index was there: %v", types(got))
	}
	release()
	a.mustWait("answer", resultText("echo: one"))
	a.user("two")
	a.mustWait("answer", resultText("echo: two"))

	all := a.snapshot()
	if all[0].Ev["tail"] != true {
		t.Fatalf("no tail: %v", all[0].Ev)
	}
	var last uint64
	answers, live := 0, false
	for _, e := range all {
		live = live || e.typ() == "relay:live"
		if resultText("echo: one")(e) {
			answers++
			if !live {
				t.Error("the answer is before live")
			}
		}
		if e.Seq == 0 {
			continue
		}
		if last != 0 && e.Seq != last+1 {
			t.Fatalf("seq %d after %d", e.Seq, last)
		}
		last = e.Seq
	}
	if answers != 1 || last < 303 {
		t.Fatalf("%d answers, up to seq %d", answers, last)
	}
}

func TestAttachTail(t *testing.T) {
	r := newRig(t)
	r.writeTranscript(sDone, talk(0, 40))
	r.oldLog(300)
	r.start("w", "t", "--resume", sDone)

	live := isType("relay:live")
	read := func(more ...string) (map[string]any, []env) {
		a := r.attach("dev", more...)
		a.mustWait("live", live)
		all := a.snapshot()
		a.close()
		return all[0].Ev, all
	}
	// The end of the log, after what is still true of the rest: with no index
	// yet, which is then made first, and with one.
	var head map[string]any
	var all []env
	for range 2 {
		head, all = read("--tail", "20000")
		n, first := replayed(all)
		if head["tail"] != true || n < 20 || n > 60 || first < 250 {
			t.Fatalf("tail: %v, %d lines from %d", head, n, first)
		}
		if all[1].typ() != "relay:state" || all[1].Ev["init"].(map[string]any)["model"] != "claude-x" || all[2].Seq != first {
			t.Fatalf("the state banner: %v %v", types(all[:3]), all[1].Ev)
		}
	}
	// A log no bigger than the tail, a device that has read before, and one
	// that asks for no tail: the replay as it was.
	for _, args := range [][]string{{"--tail", "10000000"}, {"--tail", "20000", "--from", "5"}, {}} {
		head, all = read(args...)
		for _, e := range all {
			if e.typ() == "relay:state" {
				t.Fatalf("%v: a state banner", args)
			}
		}
		if head["tail"] != nil {
			t.Fatalf("%v: %v", args, head)
		}
	}
}

func TestVersionNamesTheFeatures(t *testing.T) {
	r := newRig(t)
	out, _ := r.run(nil, "version")
	var v struct{ Features []string }
	if json.Unmarshal([]byte(out), &v) != nil || strings.Join(v.Features, ",") != "history,tail,bring,limit,backends,switch_backend,providers,daemon_grpc" {
		t.Errorf("version: %s", out)
	}
}

// What was said while a turn ran is kept by Claude Code as an attachment; a
// page has it as the user line it is, and ↑ recalls it.
func TestHistoryHasWhatWasSaidMidTurn(t *testing.T) {
	r := newRig(t)
	queued := func(n int, mode, prompt, origin string, meta bool) string {
		return fmt.Sprintf(`{"type":"attachment","uuid":"%s","timestamp":"2026-12-24T08:00:01Z","userType":"external",`+
			`"attachment":{"type":"queued_command","commandMode":%q,"prompt":%s,"isMeta":%v%s}}`, msgID(n), mode, prompt, meta, origin)
	}
	r.writeTranscript(sDone, []string{
		said(0, "first"),
		queued(1, "prompt", `"said mid turn"`, "", false),
		queued(2, "prompt", `[{"type":"text","text":"with blocks"}]`, `,"origin":{"kind":"human"}`, false),
		queued(3, "task-notification", `"<task-notification>\n<task-id>t</task-id>\n</task-notification>"`,
			`,"origin":{"kind":"task-notification"}`, false),
		queued(4, "prompt", `"from another session"`, `,"origin":{"kind":"peer"}`, false),
		queued(5, "prompt", `"a reminder"`, "", true),
		queued(6, "bash", `"ls"`, "", false),
		queued(7, "prompt", `""`, "", false),
		`{"type":"attachment","uuid":"` + msgID(8) + `","attachment":{"type":"file","note":"queued_command"}}`,
		answer(9, "done"),
	})
	p := r.history("open", "--session", sDone)
	if want := []string{msgID(0), msgID(1), msgID(2), msgID(3), msgID(7), msgID(9)}; !slices.Equal(p.ids, want) {
		t.Fatalf("messages: %v", p.ids)
	}
	var line struct {
		Type, Timestamp string
		Message         struct {
			Role    string
			Content any
		}
	}
	if err := json.Unmarshal([]byte(p.lines[1]), &line); err != nil || line.Type != "user" ||
		line.Message.Role != "user" || line.Message.Content != "said mid turn" || line.Timestamp != "2026-12-24T08:00:01Z" {
		t.Errorf("the line: %v %s", err, p.lines[1])
	}
	out, _ := r.run(nil, "history", "prompts", "--session", sDone)
	var got struct{ Prompts []struct{ Text string } }
	json.Unmarshal([]byte(out), &got)
	texts := []string{}
	for _, x := range got.Prompts {
		texts = append(texts, x.Text)
	}
	if !slices.Equal(texts, []string{"first", "said mid turn", "with blocks"}) {
		t.Errorf("prompts: %q", texts)
	}
}

// An agent stopped, or reloaded, while a device waits for the index: the
// device still hears how it ended.
func TestStopWhileADeviceWaitsForTheIndex(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_INDEX_WAIT=1m")
	r.writeTranscript(sDone, talk(0, 40))
	r.oldLog(300)
	r.start("w", "t", "--resume", sDone)
	r.holdIndex(t, sDone)
	other := r.attach("other")
	other.mustWait("live", isType("relay:live"))
	a := r.attach("dev", "--tail", "20000")
	a.user("one") // the device's own input shows that it is registered
	other.mustWait("answer", resultText("echo: one"))

	r.run(nil, "stop", "--ws", "w", "--tab", "t")
	a.mustWait("exited", isType("relay:exited"))
	if first := a.snapshot()[0]; first.Ev["tail"] != true {
		t.Fatalf("no tail: %v", first.Ev)
	}
}

func TestPruneOrphanHistoryIndexes(t *testing.T) {
	r := newRig(t)
	const sKeep = "11111111-1111-4111-8111-111111111111"
	const sGone = "22222222-2222-4222-8222-222222222222"
	const sShared = "33333333-3333-4333-8333-333333333333"

	r.writeTranscript(sKeep, talk(0, 4))
	r.writeTranscript(sGone, talk(0, 4))
	r.writeTranscript(sShared, talk(0, 4))

	// Put w1 with sKeep + sGone + sShared, and w2 also referencing sShared.
	wsJSON := func(id string, tabs ...struct{ id, sess string }) string {
		var ts []string
		for _, tb := range tabs {
			ts = append(ts, fmt.Sprintf(`{"id":%q,"name":%q,"session":%q}`, tb.id, tb.id, tb.sess))
		}
		return fmt.Sprintf(`{"v":2,"id":%q,"name":%q,"projects":[{"id":"p1","path":%q,"name":"p","tabs":[%s]}]}`,
			id, id, "/some/project", strings.Join(ts, ","))
	}
	if out, code := r.run([]byte(wsJSON("w1",
		struct{ id, sess string }{"t1", sKeep},
		struct{ id, sess string }{"t2", sGone},
		struct{ id, sess string }{"t3", sShared},
	)), "ws", "put", "w1"); code != 0 {
		t.Fatalf("ws put w1: %d %s", code, out)
	}
	if out, code := r.run([]byte(wsJSON("w2",
		struct{ id, sess string }{"t3", sShared},
	)), "ws", "put", "w2"); code != 0 {
		t.Fatalf("ws put w2: %d %s", code, out)
	}

	// Build history indexes for all three sessions.
	r.history("open", "--session", sKeep)
	r.history("open", "--session", sGone)
	r.history("open", "--session", sShared)

	idxDir := filepath.Join(filepath.Dir(r.agentsRoot()), "index")
	for _, s := range []string{sKeep, sGone, sShared} {
		if _, err := os.Stat(filepath.Join(idxDir, s+".idx")); err != nil {
			t.Fatalf("expected index for %s: %v", s, err)
		}
	}

	// Place a foreign file and a symlink in indexDir: both must be left alone.
	foreign := filepath.Join(idxDir, "foreign.txt")
	if err := os.WriteFile(foreign, []byte("keep me"), 0o600); err != nil {
		t.Fatal(err)
	}
	victim := filepath.Join(t.TempDir(), "victim.txt")
	if err := os.WriteFile(victim, []byte("do not touch"), 0o600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(idxDir, "44444444-4444-4444-8444-444444444444.idx")
	linkCreated := os.Symlink(victim, link) == nil

	// Remove t2 (sGone) and t3 (sShared) from w1 via ws put:
	// sGone has no remaining workspace -> its .idx and .lock are pruned.
	// sShared is still in w2 -> its .idx stays.
	if out, code := r.run([]byte(wsJSON("w1",
		struct{ id, sess string }{"t1", sKeep},
	)), "ws", "put", "w1"); code != 0 {
		t.Fatalf("ws put w1 remove tabs: %d %s", code, out)
	}
	if _, err := os.Stat(filepath.Join(idxDir, sGone+".idx")); !os.IsNotExist(err) {
		t.Errorf("sGone.idx should be pruned after tab removal, got err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(idxDir, sGone+".lock")); !os.IsNotExist(err) {
		t.Errorf("sGone.lock should be pruned after tab removal, got err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(idxDir, sKeep+".idx")); err != nil {
		t.Errorf("sKeep.idx should remain: %v", err)
	}
	if _, err := os.Stat(filepath.Join(idxDir, sShared+".idx")); err != nil {
		t.Errorf("sShared.idx should remain (still in w2): %v", err)
	}

	// Delete w2 -> sShared is now orphaned and pruned.
	if out, code := r.run(nil, "ws", "delete", "w2"); code != 0 {
		t.Fatalf("ws delete w2: %d %s", code, out)
	}
	if _, err := os.Stat(filepath.Join(idxDir, sShared+".idx")); !os.IsNotExist(err) {
		t.Errorf("sShared.idx should be pruned after w2 delete, got err=%v", err)
	}

	// Also verify _index cleans up an orphan index whose transcript is gone.
	const sOrphan = "55555555-5555-4555-8555-555555555555"
	if err := os.WriteFile(filepath.Join(idxDir, sOrphan+".idx"), []byte("stale"), 0o600); err != nil {
		t.Fatal(err)
	}
	if out, code := r.run(nil, "_index"); code != 0 {
		t.Fatalf("_index: %d %s", code, out)
	}
	if _, err := os.Stat(filepath.Join(idxDir, sOrphan+".idx")); !os.IsNotExist(err) {
		t.Errorf("sOrphan.idx should be pruned by _index, got err=%v", err)
	}

	// Foreign file and symlink target must be completely untouched.
	if got, err := os.ReadFile(foreign); err != nil || string(got) != "keep me" {
		t.Errorf("foreign file changed: %q %v", got, err)
	}
	if linkCreated {
		if got, err := os.ReadFile(victim); err != nil || string(got) != "do not touch" {
			t.Errorf("symlink target changed: %q %v", got, err)
		}
		if _, err := os.Lstat(link); err != nil {
			t.Errorf("symlink itself should not have been removed: %v", err)
		}
	}
}
