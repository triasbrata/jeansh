package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func jobsOf(e env, key string) []map[string]any {
	l, _ := e.Ev[key].([]any)
	var out []map[string]any
	for _, x := range l {
		if m, ok := x.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func findJob(e env, key, prompt string) map[string]any {
	for _, j := range jobsOf(e, key) {
		if j["prompt"] == prompt {
			return j
		}
	}
	return nil
}

func runsOf(j map[string]any) []any { r, _ := j["runs"].([]any); return r }

// schedulesWith waits for a `schedules` relay event where want holds.
func schedulesWith(want func(env) bool) func(env) bool {
	return func(e env) bool { return e.typ() == "relay:schedules" && want(e) }
}

func (r *rig) schedules(ws, tab string) env {
	r.t.Helper()
	out, code := r.run(nil, "schedules", "--ws", ws, "--tab", tab)
	if code != 0 {
		r.t.Fatalf("schedules: %d %s", code, out)
	}
	var m map[string]any
	if err := json.Unmarshal([]byte(out), &m); err != nil {
		r.t.Fatalf("schedules: %v: %s", err, out)
	}
	return env{Ev: m}
}

// listed is the one agent `list` gives.
func (r *rig) listed() map[string]any {
	out, _ := r.run(nil, "list")
	var l struct{ Agents []map[string]any }
	json.Unmarshal([]byte(out), &l)
	if len(l.Agents) != 1 {
		r.t.Fatalf("list: %s", out)
	}
	return l.Agents[0]
}

func TestSchedulesKeepEachJobsFactsAndItsRuns(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0", "FAKE_CLAUDE_CRON_PERIOD=2")
	r.start("w", "t")
	a := r.attach("A")
	a.user("CRON tick-A")
	made := a.mustWait("the job listed", schedulesWith(func(e env) bool { return findJob(e, "jobs", "tick-A") != nil }))
	j := findJob(made, "jobs", "tick-A")
	if j["kind"] != "cron" || j["recurring"] != true || j["pattern"] != "* * * * *" || j["human"] != "Every minute" ||
		j["state"] != "active" || num(j["created"]) == 0 || num(j["next"]) <= num(j["created"]) {
		t.Errorf("the job's facts: %v", j)
	}
	id, _ := j["id"].(string)

	// It fires: the run is the turn that began with command_lifecycle started.
	ran := a.mustWait("a run recorded", schedulesWith(func(e env) bool {
		j := findJob(e, "jobs", "tick-A")
		return j != nil && len(runsOf(j)) > 0
	}))
	run := runsOf(findJob(ran, "jobs", "tick-A"))[0].(map[string]any)
	seq := uint64(num(run["seq"]))
	var start *env
	for _, e := range a.snapshot() {
		if e.Seq == seq {
			e := e
			start = &e
		}
	}
	if start == nil || start.typ() != "system" || start.Ev["subtype"] != "command_lifecycle" || start.Ev["state"] != "started" {
		t.Errorf("run.seq %d is not the fire's start: %+v", seq, start)
	}
	if run["uuid"] == nil || run["uuid"] == "" || num(run["at"]) == 0 {
		t.Errorf("the run: %v", run)
	}
	// And how its turn went, with the soonest next run in `list`.
	if run["result"] != "ran: tick-A" || run["failed"] != nil {
		t.Errorf("the run's result: %v", run)
	}
	listed := func() int64 { n, _ := r.listed()["next_run"].(float64); return int64(n) }
	for deadline := time.Now().Add(5 * time.Second); listed() <= int64(num(run["at"])); time.Sleep(50 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("list's next_run after a run at %v: %v", run["at"], r.listed())
		}
	}
	// The next run moved on from the fire.
	if j := findJob(ran, "jobs", "tick-A"); num(j["next"]) <= num(run["at"]) {
		t.Errorf("next %v is not after the run at %v", j["next"], run["at"])
	}

	// The command reads the same, from the file the relay keeps.
	if j := findJob(r.schedules("w", "t"), "jobs", "tick-A"); j == nil || j["id"] != id || len(runsOf(j)) == 0 {
		t.Errorf("schedules command: %v", j)
	}

	// Cancelled, it is history and makes no more runs.
	a.user("CRONDEL " + id)
	gone := a.mustWait("cancelled", schedulesWith(func(e env) bool {
		p := findJob(e, "past", "tick-A")
		return p != nil && p["state"] == "cancelled" && findJob(e, "jobs", "tick-A") == nil
	}))
	n := len(runsOf(findJob(gone, "past", "tick-A")))
	time.Sleep(2500 * time.Millisecond)
	if after := len(runsOf(findJob(r.schedules("w", "t"), "past", "tick-A"))); after != n {
		t.Errorf("runs after the cancel: %d, was %d", after, n)
	}
}

// A fire is matched to the job whose prompt it ran, not to just any.
func TestSchedulesMatchEachRunToItsOwnJobAndAOneShotEndsInTheHistory(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0", "FAKE_CLAUDE_CRON_PERIOD=3")
	r.start("w", "t")
	a := r.attach("A")
	a.user("CRON recurring-b")
	a.user("CRON1 1 once-a")
	done, ok := a.wait(schedulesWith(func(e env) bool {
		b := findJob(e, "jobs", "recurring-b")
		o := findJob(e, "past", "once-a")
		return b != nil && len(runsOf(b)) > 0 && o != nil && len(runsOf(o)) > 0
	}), 30*time.Second)
	if !ok {
		// What the relay last said, to see which of the two never came.
		var last env
		for _, e := range a.snapshot() {
			if e.typ() == "relay:schedules" {
				last = e
			}
		}
		b, _ := json.Marshal(last.Ev)
		t.Fatalf("both jobs never ran; the last schedules event: %s\nschedules.json: %s", b, mustRead(r.agentDir("w", "t")+"/schedules.json"))
	}
	o := findJob(done, "past", "once-a")
	if o["state"] != "fired" || len(runsOf(o)) != 1 {
		t.Errorf("the one-shot: %v", o)
	}
	if findJob(done, "jobs", "once-a") != nil {
		t.Errorf("a fired one-shot is still live")
	}
	b := findJob(done, "jobs", "recurring-b")
	if b["state"] != "active" || len(runsOf(b)) != 1 {
		t.Errorf("the recurring one: %v", b)
	}
	// The two runs are two different turns.
	ra, rb := runsOf(o)[0].(map[string]any), runsOf(b)[0].(map[string]any)
	if ra["seq"] == rb["seq"] || ra["uuid"] == rb["uuid"] {
		t.Errorf("one turn for two jobs: %v %v", ra, rb)
	}
}

// A wake-up is one job too: made by ScheduleWakeup, with its prompt.
func TestSchedulesIncludeAWakeup(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0")
	r.start("w", "t")
	a := r.attach("A")
	a.user("WAKE 1")
	e := a.mustWait("wakeup", schedulesWith(func(e env) bool {
		return findJob(e, "past", "wake") != nil || findJob(e, "jobs", "wake") != nil
	}))
	_ = e
	done := a.mustWait("it ran", schedulesWith(func(e env) bool {
		p := findJob(e, "past", "wake")
		return p != nil && p["state"] == "fired" && len(runsOf(p)) == 1 && p["kind"] == "wakeup"
	}))
	if findJob(done, "jobs", "wake") != nil {
		t.Errorf("still live: %v", done.Ev["jobs"])
	}
}

// A device that attaches later gets the picture at once, and the history
// outlives the relay.
func TestSchedulesReachALateDeviceAndOutliveTheRelay(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=0", "FAKE_CLAUDE_CRON_PERIOD=2")
	r.start("w", "t")
	a := r.attach("A")
	a.user("CRON1 1 first")
	a.user("CRON later")
	if _, ok := a.wait(schedulesWith(func(e env) bool { return findJob(e, "past", "first") != nil }), 30*time.Second); !ok {
		t.Fatalf("first never ran\n%s", schedDiag(r, a))
	}
	b := r.attach("B", "--from", "999999")
	got := b.mustWait("a banner for the late device", func(e env) bool {
		return e.Seq == 0 && e.typ() == "relay:schedules" && findJob(e, "jobs", "later") != nil && findJob(e, "past", "first") != nil
	})
	_ = got
	r.run(nil, "stop", "--ws", "w", "--tab", "t")
	deadline := time.Now().Add(10 * time.Second)
	for r.alive("w", "t") && time.Now().Before(deadline) {
		time.Sleep(50 * time.Millisecond)
	}
	snap := r.schedules("w", "t")
	if findJob(snap, "past", "first") == nil {
		t.Errorf("the history is gone: %v", snap.Ev)
	}
}

func TestCronNext(t *testing.T) {
	at := time.Date(2026, 12, 22, 0, 17, 30, 0, time.Local) // a Tuesday
	cases := []struct {
		expr string
		want time.Time
	}{
		{"* * * * *", time.Date(2026, 12, 22, 0, 18, 0, 0, time.Local)},
		{"*/15 * * * *", time.Date(2026, 12, 22, 0, 30, 0, 0, time.Local)},
		{"0 9 * * *", time.Date(2026, 12, 22, 9, 0, 0, 0, time.Local)},
		{"0 9 * * 1-5", time.Date(2026, 12, 22, 9, 0, 0, 0, time.Local)},
		{"0 9 * * sat", time.Date(2026, 12, 26, 9, 0, 0, 0, time.Local)},
		{"30 8 1 * *", time.Date(2027, 1, 1, 8, 30, 0, 0, time.Local)},
		{"0 0 25 dec *", time.Date(2026, 12, 25, 0, 0, 0, 0, time.Local)},
		{"5,10 1 * * *", time.Date(2026, 12, 22, 1, 5, 0, 0, time.Local)},
		{"5,10 0 * * *", time.Date(2026, 12, 23, 0, 5, 0, 0, time.Local)},
		// day of month and day of week both given: either one
		{"0 12 23 * tue", time.Date(2026, 12, 22, 12, 0, 0, 0, time.Local)},
		{"0 12 * * 7", time.Date(2026, 12, 27, 12, 0, 0, 0, time.Local)},
	}
	for _, c := range cases {
		got, ok := cronNext(c.expr, at)
		if !ok || !got.Equal(c.want) {
			t.Errorf("%q after %v: %v %v, want %v", c.expr, at, got, ok, c.want)
		}
	}
	for _, bad := range []string{"", "* * * *", "60 * * * *", "* 24 * * *", "x * * * *", "*/0 * * * *", "5-1 * * * *", "0 0 31 2 *"} {
		if got, ok := cronNext(bad, at); ok {
			t.Errorf("%q should not be a schedule, got %v", bad, got)
		}
	}
}

func TestSchedFiresWithNoKnownPromptAreKeptApart(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	var c sched
	do := func(id, name string, in map[string]any, answer string) {
		c.observe(schedLine("assistant", callBlock(id, name, in)), now)
		c.observe(schedLine("user", resBlock(id, answer)), now)
	}
	do("1", "CronCreate", map[string]any{"cron": "*/5 * * * *", "prompt": "check", "recurring": true},
		"Scheduled recurring job aaaa1111 (Every 5 minutes). Next run: Dec 22 12:20am. Session-only")
	start := []byte(`{"type":"system","subtype":"command_lifecycle","state":"started","command_uuid":"u1","wakeup_source":"schedule_wakeup"}`)
	end := []byte(`{"type":"system","subtype":"command_lifecycle","state":"completed","command_uuid":"u1"}`)
	// A fire whose prompt the transcript does not give: no job is guessed.
	c.lifecycle(start, now, 7, nil)
	c.lifecycle(end, now, 8, func(int64) []metaLine { return nil })
	if j := c.jobs["aaaa1111"]; len(j.runs) != 0 || len(c.orphans) != 1 || c.orphans[0].Seq != 7 {
		t.Errorf("an unmatched fire: %+v orphans %+v", j.runs, c.orphans)
	}
	// A fire that is no scheduled one (no wakeup_source) is not a run.
	c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"started","command_uuid":"u2"}`), now, 9, nil)
	c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"completed","command_uuid":"u2"}`), now, 10,
		func(int64) []metaLine { return nil })
	if len(c.jobs["aaaa1111"].runs) != 0 {
		t.Errorf("a turn that was no schedule's counted as a run")
	}
	// The matched one gets its run, and the next time moves on from the fire.
	later := now.Add(2 * time.Minute)
	c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"started","command_uuid":"u3","wakeup_source":"schedule_wakeup"}`), later, 11, nil)
	c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"completed","command_uuid":"u3"}`), later, 12,
		func(int64) []metaLine { return []metaLine{{text: "check", uuid: "line-uuid", end: 10}} })
	j := c.jobs["aaaa1111"]
	want := time.Date(2026, 12, 22, 0, 20, 0, 0, time.Local)
	if len(j.runs) != 1 || j.runs[0].Seq != 11 || j.runs[0].UUID != "line-uuid" || !j.next.Equal(want) {
		t.Errorf("the matched run: %+v next %v", j.runs, j.next)
	}
}

func TestAFiresRunSaysHowItsTurnWent(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 10, 0, 0, time.Local)
	c := &sched{}
	c.put("aaaa1111", &schedJob{recurring: true, pattern: "*/5 * * * *", prompt: "check", ends: now.Add(time.Hour)})
	read := func(int64) []metaLine { return []metaLine{{text: "check", uuid: "u", end: 1}} }
	fire := func(id, result, state string) schedRun {
		c.turnResult([]byte(`{"type":"result","subtype":"success","result":"a turn before the fire"}`))
		c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"started","command_uuid":"`+id+`","wakeup_source":"schedule_wakeup"}`), now, 1, nil)
		if result != "" {
			c.turnResult([]byte(result))
			c.turnResult([]byte(`{"type":"result","subtype":"success","result":"a turn after it"}`))
		}
		c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"`+state+`","command_uuid":"`+id+`"}`), now, 2, read)
		runs := c.jobs["aaaa1111"].runs
		return runs[len(runs)-1]
	}
	long := strings.Repeat("x", 500)
	if r := fire("u1", `{"type":"result","subtype":"success","result":"all\ngood\u001b"}`, "completed"); r.Result != "all good" || r.Failed {
		t.Errorf("a good turn: %+v", r)
	}
	if r := fire("u2", `{"type":"result","subtype":"success","result":"`+long+`"}`, "completed"); len(r.Result) != peersPreviewMax {
		t.Errorf("a long answer kept %d", len(r.Result))
	}
	if r := fire("u3", `{"type":"result","subtype":"error_during_execution"}`, "completed"); !r.Failed || r.Result != "" {
		t.Errorf("a turn that broke: %+v", r)
	}
	if r := fire("u4", `{"type":"result","subtype":"success","is_error":true,"result":"Not logged in"}`, "completed"); !r.Failed || r.Result != "Not logged in" {
		t.Errorf("an error answer: %+v", r)
	}
	if r := fire("u5", "", "cancelled"); !r.Failed || r.Result != "" {
		t.Errorf("a fire cancelled before its answer: %+v", r)
	}
}

func TestMetaLinesAfterAnOffsetAreReadInOrderAndNeverAnOldOne(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", home)
	sess := "44444444-4444-4444-8444-444444444444"
	dir := home + "/projects/-p"
	os.MkdirAll(dir, 0o700)
	path := dir + "/" + sess + ".jsonl"
	lines := []string{
		`{"type":"user","uuid":"a","message":{"role":"user","content":"hello"}}`,
		`{"type":"user","isMeta":true,"uuid":"m1","message":{"role":"user","content":"first job"}}`,
		`{"type":"assistant","uuid":"x","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}`,
		`{"type":"user","isMeta":true,"uuid":"m2","message":{"role":"user","content":"tick-B"}}`,
	}
	os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600)
	got := metaLinesAfter(sess, 0)
	if len(got) != 2 || got[0].text != "first job" || got[0].uuid != "m1" || got[1].text != "tick-B" {
		t.Fatalf("from the start: %+v", got)
	}
	// From where the first ended, only what came after.
	after := metaLinesAfter(sess, got[0].end)
	if len(after) != 1 || after[0].uuid != "m2" {
		t.Errorf("after the first: %+v", after)
	}
	if size := transcriptSize(sess); size != after[0].end {
		t.Errorf("size %d, end of the last line %d", size, after[0].end)
	}
	// A line still being written is left for next time.
	f, _ := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	f.WriteString(`{"type":"user","isMeta":true,"uuid":"m3","message":{"role":"user","content":"half`)
	f.Close()
	if again := metaLinesAfter(sess, got[0].end); len(again) != 1 {
		t.Errorf("a half line was read: %+v", again)
	}
	// An offset past the end is not this file's: read from the start.
	if all := metaLinesAfter(sess, 1<<30); len(all) != 2 {
		t.Errorf("a stale offset: %+v", all)
	}
	if got := metaLinesAfter("55555555-5555-4555-8555-555555555555", 0); got != nil {
		t.Errorf("no transcript: %+v", got)
	}
	if transcriptSize("55555555-5555-4555-8555-555555555555") != 0 {
		t.Errorf("size of no transcript")
	}
}

// Claude runs scheduled turns one at a time and writes each one's prompt line
// as it takes it, so a relay that reads the stream late still pairs the
// fires with the lines in order, and does not give the first fire the newest
// line.
func TestSchedFiresArePairedWithTheirLinesInOrderWhateverTheLag(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	var c sched
	do := func(id string, in map[string]any, answer string) {
		c.observe(schedLine("assistant", callBlock(id, "CronCreate", in)), now)
		c.observe(schedLine("user", resBlock(id, answer)), now)
	}
	do("1", map[string]any{"cron": "* * * * *", "prompt": "later", "recurring": true}, "Scheduled recurring job l1 (Every minute). Next run: Dec 22 12:18am.")
	do("2", map[string]any{"cron": "* * * * *", "prompt": "first", "recurring": false}, "Scheduled one-shot task f1 (* * * * *). Next run: Dec 22 12:18am.")
	// Both fires have been written to the transcript by the time the relay
	// reads the first one's end.
	lines := []metaLine{{text: "first", uuid: "F", end: 10}, {text: "later", uuid: "L", end: 20}}
	start := func(u string, seq uint64) {
		c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"started","command_uuid":"`+u+`","wakeup_source":"schedule_wakeup"}`), now, seq, nil)
	}
	end := func(u string, read func(int64) []metaLine) {
		c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"completed","command_uuid":"`+u+`"}`), now, 0, read)
	}
	start("u1", 5)
	start("u2", 9)
	end("u1", func(off int64) []metaLine { return lines })
	if f := c.past[len(c.past)-1]; f.id != "f1" || f.state != "fired" || len(f.runs) != 1 || f.runs[0].UUID != "F" {
		t.Fatalf("the first fire: %+v", c.past)
	}
	if c.metaOff != 10 {
		t.Errorf("consumed up to %d, want just after the first line", c.metaOff)
	}
	end("u2", func(off int64) []metaLine {
		if off != 10 {
			t.Errorf("read from %d", off)
		}
		return lines[1:]
	})
	if r := c.jobs["l1"].runs; len(r) != 1 || r[0].UUID != "L" || r[0].Seq != 9 {
		t.Errorf("the second fire: %+v", r)
	}
	if len(c.orphans) != 0 {
		t.Errorf("orphans: %+v", c.orphans)
	}
}

// ---- taskfollow ---------------------------------------------------------------

type follower struct {
	r     *rig
	lines chan string
	done  chan int
}

func (r *rig) follow(args ...string) *follower {
	c := r.cmd(append([]string{"taskfollow"}, args...)...)
	out, _ := c.StdoutPipe()
	if err := c.Start(); err != nil {
		r.t.Fatal(err)
	}
	f := &follower{r: r, lines: make(chan string, 1000), done: make(chan int, 1)}
	go func() {
		br := bufio.NewReader(out)
		for {
			l, err := br.ReadString('\n')
			if l != "" {
				f.lines <- strings.TrimRight(l, "\n")
			}
			if err != nil {
				break
			}
		}
		code := 0
		if err := c.Wait(); err != nil {
			code = 1
			if ee, ok := err.(interface{ ExitCode() int }); ok {
				code = ee.ExitCode()
			}
		}
		f.done <- code
	}()
	// Kill on a process already waited for does nothing; asking ProcessState
	// first raced with the Wait above.
	r.t.Cleanup(func() { c.Process.Kill() })
	return f
}

func (f *follower) next(timeout time.Duration) (string, bool) {
	select {
	case l := <-f.lines:
		return l, true
	case <-time.After(timeout):
		return "", false
	}
}

func TestTaskFollowStreamsTheOutputAndEndsWhenTheTaskDoes(t *testing.T) {
	r, root := taskRig(t)
	session := r.start("w", "t")
	a := r.attach("A")
	a.user("BG 2 slow job")
	a.mustWait("running", changedTo(1))

	f := r.follow("--session", session, "--task", "t1", "--ws", "w", "--tab", "t", "--lines", "2")
	for _, want := range []string{"slow job line 29", "slow job line 30"} {
		if l, ok := f.next(5 * time.Second); !ok || l != want {
			t.Fatalf("the tail first: got %q %v, want %q", l, ok, want)
		}
	}
	// What the task writes later streams as it is written, a line at a time.
	p := writeTaskPath(t, root, session, "t1")
	appendTo(t, p, "late 1\nlate ")
	if l, ok := f.next(3 * time.Second); !ok || l != "late 1" {
		t.Fatalf("a line written later: %q %v", l, ok)
	}
	if l, ok := f.next(300 * time.Millisecond); ok {
		t.Fatalf("a half line was printed: %q", l)
	}
	appendTo(t, p, "2\n")
	if l, ok := f.next(3 * time.Second); !ok || l != "late 2" {
		t.Fatalf("the rest of it: %q %v", l, ok)
	}
	// The task ends (the fake writes its last line), and so does the stream.
	var rest []string
	for {
		l, ok := f.next(5 * time.Second)
		if !ok {
			break
		}
		rest = append(rest, l)
		if l == "slow job finished" {
			break
		}
	}
	if len(rest) == 0 || rest[len(rest)-1] != "slow job finished" {
		t.Fatalf("the end of the output: %v", rest)
	}
	select {
	case code := <-f.done:
		if code != 0 {
			t.Errorf("exit %d", code)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("taskfollow did not end with the task")
	}
}

func TestTaskFollowOfAFinishedTaskPrintsItAndEnds(t *testing.T) {
	r, _ := taskRig(t)
	session := r.start("w", "t")
	a := r.attach("A")
	a.user("BG 1 quick")
	a.mustWait("ended", subtypeIs("task_notification"))
	a.mustWait("no tasks", changedTo(0))
	f := r.follow("--session", session, "--task", "t1", "--ws", "w", "--tab", "t", "--lines", "1")
	if l, ok := f.next(5 * time.Second); !ok || l != "quick finished" {
		t.Fatalf("got %q %v", l, ok)
	}
	select {
	case <-f.done:
	case <-time.After(6 * time.Second):
		t.Fatal("did not end for a task that is over")
	}
}

// With no relay to ask it goes on until the reader leaves or the file is
// quiet for as long as --quiet says.
func TestTaskFollowWithoutAnAgentEndsWhenQuiet(t *testing.T) {
	r, root := taskRig(t)
	writeTask(t, root, uidDir(), sBg, "b9", "one\ntwo\n")
	f := r.follow("--session", sBg, "--task", "b9", "--quiet", "700ms")
	for _, want := range []string{"one", "two"} {
		if l, ok := f.next(3 * time.Second); !ok || l != want {
			t.Fatalf("got %q %v want %q", l, ok, want)
		}
	}
	started := time.Now()
	select {
	case <-f.done:
		if time.Since(started) < 500*time.Millisecond {
			t.Errorf("ended before it was quiet for long enough")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("never ended")
	}
	// Without --quiet and without an agent it does not end by itself.
	g := r.follow("--session", sBg, "--task", "b9")
	for i := 0; i < 2; i++ {
		g.next(2 * time.Second)
	}
	select {
	case <-g.done:
		t.Error("it ended with nothing to end it")
	case <-time.After(1500 * time.Millisecond):
	}
}

func TestTaskFollowTakesIdsAndNoPath(t *testing.T) {
	r, root := taskRig(t)
	writeTask(t, root, uidDir(), sBg, "b1", "secret\n")
	for _, c := range [][]string{
		{"--session", "../../etc", "--task", "b1"},
		{"--session", sBg, "--task", "../b1"},
		{"--session", sBg, "--task", "b1", "--ws", "w"},
		{"--session", sBg, "--task", "b1", "--ws", "../x", "--tab", "t"},
	} {
		out, code := r.run(nil, append([]string{"taskfollow"}, c...)...)
		if code != 2 || out == "" || strings.Contains(out, "secret") {
			t.Errorf("%v: %d %q", c, code, out)
		}
	}
	// A task with no file ends at once, with nothing printed.
	if out, code := r.run(nil, "taskfollow", "--session", sBg, "--task", "nope"); code != 0 || out != "" {
		t.Errorf("a task with no file: %d %q", code, out)
	}
}

var _ = io.EOF

// Of two jobs due, the run belongs to the one whose prompt it ran, even when
// the other is due first.
func TestSchedAFireGoesToTheJobWhosePromptItRan(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	var c sched
	do := func(id string, in map[string]any, answer string) {
		c.observe(schedLine("assistant", callBlock(id, "CronCreate", in)), now)
		c.observe(schedLine("user", resBlock(id, answer)), now)
	}
	do("1", map[string]any{"cron": "* * * * *", "prompt": "early", "recurring": true}, "Scheduled recurring job e1 (Every minute). Next run: Dec 22 12:18am.")
	do("2", map[string]any{"cron": "30 0 * * *", "prompt": "late", "recurring": true}, "Scheduled recurring job l1 (At 12:30 AM). Next run: Dec 22 12:30am.")
	c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"started","command_uuid":"u","wakeup_source":"schedule_wakeup"}`), now, 3, nil)
	c.lifecycle([]byte(`{"type":"system","subtype":"command_lifecycle","state":"completed","command_uuid":"u"}`), now, 4,
		func(int64) []metaLine { return []metaLine{{text: "late", uuid: "L", end: 5}} })
	if len(c.jobs["l1"].runs) != 1 || len(c.jobs["e1"].runs) != 0 {
		t.Errorf("late %+v early %+v", c.jobs["l1"].runs, c.jobs["e1"].runs)
	}
}

func mustRead(p string) string {
	b, err := os.ReadFile(p)
	if err != nil {
		return err.Error()
	}
	return string(b)
}

// schedDiag is what there is to know when a scheduled job did not show up:
// the schedules events and tool answers the device saw, and the files.
func schedDiag(r *rig, a *attached) string {
	var b strings.Builder
	n := 0
	for _, e := range a.snapshot() {
		raw, _ := json.Marshal(e.Ev)
		if n < 25 || e.typ() == "relay:exited" {
			fmt.Fprintf(&b, "ev %d %s %.300s\n", e.Seq, e.typ(), raw)
		}
		n++
	}
	evs := a.snapshot()
	for i := len(evs) - 1; i >= 0; i-- {
		if evs[i].typ() == "relay:schedules" {
			raw, _ := json.Marshal(evs[i].Ev)
			fmt.Fprintf(&b, "last schedules: %s\n", raw)
			break
		}
	}
	for _, f := range []string{"schedules.json", "claude.err", "agent.err"} {
		fmt.Fprintf(&b, "%s: %.2000s\n", f, mustRead(filepath.Join(r.agentDir("w", "t"), f)))
	}
	m, _ := filepath.Glob(filepath.Join(r.home, ".claude", "projects", "*", "*.jsonl"))
	for _, p := range m {
		fmt.Fprintf(&b, "transcript %s: %.1500s\n", p, mustRead(p))
	}
	return b.String()
}
