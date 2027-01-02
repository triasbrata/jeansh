package main

import (
	"encoding/json"
	"fmt"
	"testing"
	"time"
)

func schedLine(kind string, blocks ...map[string]any) []byte {
	b, _ := json.Marshal(map[string]any{"type": kind, "message": map[string]any{"role": kind, "content": blocks}})
	return b
}

func callBlock(id, name string, in map[string]any) map[string]any {
	return map[string]any{"type": "tool_use", "id": id, "name": name, "input": in}
}

func resBlock(id, text string) map[string]any {
	return map[string]any{"type": "tool_result", "tool_use_id": id, "content": text}
}

func TestSchedReadsTheScheduleToolsAnswersAsClaudePrintsThem(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	var c sched
	do := func(id, name string, in map[string]any, answer string) {
		c.observe(schedLine("assistant", callBlock(id, name, in)), now)
		c.observe(schedLine("user", resBlock(id, answer)), now)
	}
	do("1", "CronCreate", map[string]any{"recurring": true}, "Scheduled recurring job 09b5a8e6 (Every minute). Next run: Dec 22 12:21am. Session-only (not written to disk, dies when Claude exits).")
	do("2", "CronCreate", map[string]any{"recurring": false}, "Scheduled one-shot task 9fff5572 (* * * * *). Next run: Dec 22 12:21am. Session-only. It will fire once then auto-delete.")
	do("3", "ScheduleWakeup", map[string]any{"delaySeconds": 60}, "Next wakeup scheduled for 00:22:00 (in 113s). If you owe the user a status update...")
	if n := c.active(now); n != 3 {
		t.Fatalf("3 jobs made, %d active", n)
	}
	// The one-shot jobs are over once their time has passed (plus the grace),
	// the recurring one is not.
	if n := c.active(now.Add(3 * time.Minute)); n != 3 {
		t.Errorf("3 minutes on, before the one-shots' time: %d active", n)
	}
	if n := c.active(now.Add(6 * time.Minute)); n != 1 {
		t.Errorf("6 minutes on: %d active, want the recurring one", n)
	}
	do("4", "CronDelete", map[string]any{"id": "09b5a8e6"}, "Cancelled job 09b5a8e6.")
	if n := c.active(now); n != 0 {
		t.Errorf("after the cancel: %d", n)
	}
}

func TestSchedCronListIsTheWholeTruth(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	var c sched
	list := func(id, answer string) {
		c.observe(schedLine("assistant", callBlock(id, "CronList", map[string]any{})), now)
		c.observe(schedLine("user", resBlock(id, answer)), now)
	}
	// Jobs the relay never saw made are added, from the list alone.
	list("1", "09b5a8e6 — Every minute (recurring) [session-only], next run Dec 22 12:21am: tick-A\n"+
		"7ae98b02 — Once at 12:22 AM (one-shot) [session-only], next run Dec 22 12:22am: tick-C")
	if n := c.active(now); n != 2 {
		t.Fatalf("listed 2, %d active", n)
	}
	if !c.jobs["09b5a8e6"].recurring || c.jobs["7ae98b02"].recurring {
		t.Error("recurring and one-shot mixed up")
	}
	// What a later list does not name is gone.
	list("2", "7ae98b02 — Once at 12:22 AM (one-shot) [session-only], next run Dec 22 12:22am: tick-C")
	if _, ok := c.jobs["09b5a8e6"]; ok || c.active(now) != 1 {
		t.Errorf("a job the list left out is still there: %v", c.jobs)
	}
	list("3", "No scheduled jobs.")
	if c.active(now) != 0 {
		t.Error("an empty list left jobs")
	}
}

func TestSchedIgnoresWhatIsNotItsBusiness(t *testing.T) {
	now := time.Now()
	var c sched
	// An error answer, an answer to another tool, a result with no call,
	// and an ordinary assistant line.
	c.observe(schedLine("assistant", callBlock("1", "CronCreate", map[string]any{})), now)
	c.observe(schedLine("user", map[string]any{"type": "tool_result", "tool_use_id": "1", "is_error": true, "content": "Scheduled recurring job abc12345 (x)"}), now)
	c.observe(schedLine("user", resBlock("9", "Scheduled recurring job abc12345 (x)")), now)
	c.observe(schedLine("assistant", map[string]any{"type": "text", "text": "Scheduled recurring job abc12345"}), now)
	c.observe([]byte("not json CronCreate tool_use"), now)
	if c.active(now) != 0 {
		t.Errorf("jobs from nothing: %v", c.jobs)
	}
	// Results arrive as text blocks too.
	c.observe(schedLine("assistant", callBlock("2", "CronCreate", map[string]any{})), now)
	c.observe(schedLine("user", map[string]any{"type": "tool_result", "tool_use_id": "2",
		"content": []any{map[string]any{"type": "text", "text": "Scheduled recurring job abc12345 (Every minute). Next run: Dec 22 12:21am."}}}), now)
	if c.active(now) != 1 {
		t.Error("a result in a text block was not read")
	}
	c.reset()
	if c.active(now) != 0 || len(c.calls) != 0 {
		t.Error("reset kept something")
	}
}

func TestParseNextRun(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	for _, c := range []struct {
		text string
		want time.Time
		ok   bool
	}{
		{"Next run: Dec 22 12:21am.", time.Date(2026, 12, 22, 0, 21, 0, 0, time.Local), true},
		{"Next run: Dec 22 12:21pm.", time.Date(2026, 12, 22, 12, 21, 0, 0, time.Local), true},
		{"Next run: Dec 22 1:05pm.", time.Date(2026, 12, 22, 13, 5, 0, 0, time.Local), true},
		{"Next run: Jan 2 9:00am.", time.Date(2027, 1, 2, 9, 0, 0, 0, time.Local), true}, // the year turns
		{"Next run: soon.", time.Time{}, false},
		{"Next run: Dec 22 13:21am.", time.Time{}, false},
	} {
		got, ok := parseNextRun(reNextRun, c.text, now)
		if ok != c.ok || (ok && !got.Equal(c.want)) {
			t.Errorf("%q: %v %v, want %v %v", c.text, got, ok, c.want, c.ok)
		}
	}
	if got := fmt.Sprint(idleSecs(300 * time.Millisecond)); got != "1" {
		t.Errorf("a short time is %s s, want 1 (0 is never)", got)
	}
}

func TestSchedTracksAgyScheduleAndManageTaskKill(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 17, 0, 0, time.Local)
	var c sched
	do := func(id, name string, in map[string]any, answer string) {
		c.observe(schedLine("assistant", callBlock(id, name, in)), now)
		c.observe(schedLine("user", resBlock(id, answer)), now)
	}

	// 1. One-shot duration timer via agy `Run schedule`
	do("call_timer_1", "Run schedule", map[string]any{
		"DurationSeconds": 180,
		"Prompt":          "check deploy",
	}, "Scheduled in background (180s)")
	// 2. Recurring cron via agy `Run schedule`
	do("call_cron_1", "Run schedule", map[string]any{
		"CronExpression": "*/5 * * * *",
		"Prompt":         "poll CI",
	}, "Scheduled in background (*/5 * * * *)")

	if n := c.active(now); n != 2 {
		t.Fatalf("expected 2 active agy schedules, got %d", n)
	}
	timerJob := c.jobs["call_timer_1"]
	if timerJob == nil || timerJob.kind != "wakeup" || timerJob.recurring || timerJob.prompt != "check deploy" || timerJob.human != "in 180 s" {
		t.Fatalf("timer job = %+v", timerJob)
	}
	if !timerJob.next.Equal(now.Add(180 * time.Second)) {
		t.Fatalf("timer next = %v, want %v", timerJob.next, now.Add(180*time.Second))
	}
	cronJob := c.jobs["call_cron_1"]
	if cronJob == nil || cronJob.kind != "cron" || !cronJob.recurring || cronJob.pattern != "*/5 * * * *" || cronJob.prompt != "poll CI" {
		t.Fatalf("cron job = %+v", cronJob)
	}
	if wantNext := time.Date(2026, 12, 22, 0, 20, 0, 0, time.Local); !cronJob.next.Equal(wantNext) {
		t.Fatalf("cron next = %v, want %v", cronJob.next, wantNext)
	}

	// 3. Cron fires via completeACP -> records a run, stays active, advances next.
	fireAt := time.Date(2026, 12, 22, 0, 20, 1, 0, time.Local)
	if !c.completeACP("call_cron_1", false, fireAt, 42) {
		t.Fatalf("completeACP(call_cron_1, false) = false")
	}
	if len(cronJob.runs) != 1 || cronJob.runs[0].Seq != 42 {
		t.Fatalf("cron runs = %+v", cronJob.runs)
	}
	if wantNext := time.Date(2026, 12, 22, 0, 25, 0, 0, time.Local); !cronJob.next.Equal(wantNext) {
		t.Fatalf("cron next after fire = %v, want %v", cronJob.next, wantNext)
	}

	// 4. Cancel cron via manage_task(Action: "kill", TaskId: "call_cron_1").
	do("call_kill_1", "Run manage_task", map[string]any{
		"Action": "kill",
		"TaskId": "call_cron_1",
	}, "killed")
	if _, ok := c.jobs["call_cron_1"]; ok {
		t.Fatalf("cron job still active after manage_task kill")
	}
	if n := c.active(now); n != 1 {
		t.Fatalf("active after kill = %d, want 1", n)
	}
	if got := c.past[len(c.past)-1]; got.id != "call_cron_1" || got.state != "cancelled" {
		t.Fatalf("cancelled cron in past = %+v", got)
	}

	// 5. One-shot timer fires via completeACP -> retires to past as "fired".
	if !c.completeACP("call_timer_1", false, now.Add(180*time.Second), 99) {
		t.Fatalf("completeACP(call_timer_1, false) = false")
	}
	if n := c.active(now); n != 0 {
		t.Fatalf("active after one-shot fire = %d, want 0", n)
	}
	if got := c.past[len(c.past)-1]; got.id != "call_timer_1" || got.state != "fired" || len(got.runs) != 1 || got.runs[0].Seq != 99 {
		t.Fatalf("fired timer in past = %+v", got)
	}

	// 6. sanitizeSchedID keeps valid IDs and strips disallowed characters.
	if got := sanitizeSchedID("call_8255562303195024006"); got != "call_8255562303195024006" {
		t.Errorf("sanitizeSchedID valid = %q", got)
	}
	if got := sanitizeSchedID("sess/task:1"); got != "sesstask1" {
		t.Errorf("sanitizeSchedID strip = %q", got)
	}
}

func TestParseIdleSetting(t *testing.T) {
	for _, c := range []struct {
		in           string
		d            time.Duration
		never, deflt bool
		bad          bool
	}{
		{"5m", 5 * time.Minute, false, false, false},
		{"1h", time.Hour, false, false, false},
		{"never", 0, true, false, false},
		{"0", 0, true, false, false},
		{"0s", 0, true, false, false},
		{"default", 0, false, true, false},
		{"", 0, false, true, false},
		{"soon", 0, false, false, true},
		{"-5m", 0, false, false, true},
		{"1ms", 0, false, false, true},
		{"9999h", 0, false, false, true},
	} {
		d, never, def, err := parseIdleSetting(c.in)
		if (err != nil) != c.bad || (err == nil && (d != c.d || never != c.never || def != c.deflt)) {
			t.Errorf("%q: %v %v %v %v", c.in, d, never, def, err)
		}
	}
}
