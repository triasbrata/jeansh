package main

import (
	"bytes"
	"encoding/json"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Scheduled jobs of a Claude Code session: CronCreate (and /loop with an
// interval), ScheduleWakeup (/loop that paces itself). They live in claude's
// memory only ("session-only: dies when Claude exits", measured on 2.1.353 in
// -p stream-json, where `durable` is ignored), so closing claude to sleep
// would end them. Claude prints no event for them, only the calls the model
// made and what they answered, so the relay keeps the list by reading those:
//
//	CronCreate  → "Scheduled recurring job ID (…). Next run: Dec 22 12:17am. …"
//	              "Scheduled one-shot task ID (…). Next run: Dec 22 12:21am. …"
//	ScheduleWakeup → "Next wakeup scheduled for 00:22:00 (in 113s). …"
//	CronDelete  → "Cancelled job ID."
//	CronList    → one "ID — … (recurring|one-shot) [session-only], next run …: prompt"
//	              line a job; the whole list, so it replaces what the relay knew
//
// A recurring job lasts until it is cancelled (or 30 days); a one-shot one
// until it has fired, which is its next run plus a grace. When a job fires,
// the turn it begins keeps the agent awake on its own.

var (
	reCronMade   = regexp.MustCompile(`Scheduled (recurring job|one-shot task) ([A-Za-z0-9_-]+)`)
	reWakeMade   = regexp.MustCompile(`Next wakeup scheduled for [0-9:]+ \(in (\d+)s\)`)
	reCronGone   = regexp.MustCompile(`Cancelled job ([A-Za-z0-9_-]+)`)
	reCronLine   = regexp.MustCompile(`(?m)^([A-Za-z0-9_-]{3,}) — (.*)$`)
	reNextRun    = regexp.MustCompile(`[Nn]ext run:? ([A-Z][a-z]{2}) (\d{1,2}) (\d{1,2}):(\d{2})(am|pm)`)
	reNextRunTwo = regexp.MustCompile(`next run ([A-Z][a-z]{2}) (\d{1,2}) (\d{1,2}):(\d{2})(am|pm)`)
)

const (
	cronRecurringLife = 30 * 24 * time.Hour
	cronUnknownLife   = 24 * time.Hour
)

// cronGrace is how long past its time a one-shot job still counts: it fires
// within the minute (JEANSH_AGENT_CRON_GRACE overrides, e.g. "300ms").
func cronGrace() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_CRON_GRACE")); err == nil {
		return d
	}
	return 90 * time.Second
}

type schedJob struct {
	recurring bool
	ends      time.Time // when it stops counting

	// What the schedule tab shows (see sched_data.go).
	id, kind, pattern, human, prompt string // kind: "cron" or "wakeup"
	full                             string // a wakeup's whole prompt
	created, next                    time.Time
	runs                             []schedRun
	state, reason                    string // state: "active", "fired", "cancelled", "expired", "ended"
}

// schedCall is a scheduling tool call waiting for its answer.
type schedCall struct {
	name, id        string
	pattern, prompt string
	recurring       bool
	delaySecs       int
	full            string // a wakeup's whole prompt
	stop            bool   // ScheduleWakeup that ends the loop
}

// sched is the relay's view of the session's scheduled jobs.
type sched struct {
	jobs  map[string]*schedJob
	calls map[string]schedCall // tool_use id → the call, until its result arrives

	past    []*schedJob          // finished jobs, newest last, for the run history
	orphans []schedRun           // runs no job could be matched to
	fires   map[string]schedFire // command uuid → a run that has started
	metaOff int64                // the transcript is consumed up to here (see fired)
	ver     int                  // counts every change a device would see
	// When claude last ended its loop (ScheduleWakeup stop), unix ms.
	wakeStopped int64
}

// reset: claude is gone (or starting), and its jobs with it.
func (c *sched) reset() {
	for id, j := range c.jobs {
		c.retire(id, j, "ended", "claude exited")
	}
	c.jobs, c.calls, c.fires = nil, nil, nil
}

// retire moves a job to the history.
func (c *sched) retire(id string, j *schedJob, state, why string) {
	delete(c.jobs, id)
	j.state, j.reason = state, why
	c.past = append(c.past, j)
	if len(c.past) > schedPastCap {
		c.past = c.past[len(c.past)-schedPastCap:]
	}
	c.ver++
}

// active counts the jobs still alive at now, dropping the ones that are not.
func (c *sched) active(now time.Time) int {
	for id, j := range c.jobs {
		if now.After(j.ends) {
			c.retire(id, j, "expired", "its time passed")
		}
	}
	return len(c.jobs)
}

// nextRun is when the soonest live job runs next, unix ms; 0 when no job says.
func (c *sched) nextRun() int64 {
	var soonest int64
	for _, j := range c.jobs {
		if j.next.IsZero() {
			continue
		}
		if at := j.next.UnixMilli(); soonest == 0 || at < soonest {
			soonest = at
		}
	}
	return soonest
}

func (c *sched) put(id string, j *schedJob) {
	if c.jobs == nil {
		c.jobs = map[string]*schedJob{}
	}
	j.id, j.state = id, "active"
	c.jobs[id] = j
	c.ver++
}

// parseNextRun reads "Dec 22 12:17am" as a time of the host's own clock: this
// year, or the next when that would be long past.
func parseNextRun(re *regexp.Regexp, text string, now time.Time) (time.Time, bool) {
	m := re.FindStringSubmatch(text)
	if m == nil {
		return time.Time{}, false
	}
	mon, err := time.Parse("Jan", m[1])
	if err != nil {
		return time.Time{}, false
	}
	day, _ := strconv.Atoi(m[2])
	hour, _ := strconv.Atoi(m[3])
	min, _ := strconv.Atoi(m[4])
	if hour < 1 || hour > 12 || min > 59 || day < 1 || day > 31 {
		return time.Time{}, false
	}
	hour %= 12
	if m[5] == "pm" {
		hour += 12
	}
	t := time.Date(now.Year(), mon.Month(), day, hour, min, 0, 0, now.Location())
	if t.Before(now.AddDate(0, -6, 0)) {
		t = t.AddDate(1, 0, 0)
	}
	return t, true
}

func (c *sched) oneShot(now time.Time, text string, re *regexp.Regexp) *schedJob {
	if t, ok := parseNextRun(re, text, now); ok {
		return &schedJob{ends: t.Add(cronGrace()), next: t}
	}
	if t, ok := parseOnceAt(text, now); ok {
		return &schedJob{ends: t.Add(cronGrace()), next: t}
	}
	return &schedJob{ends: now.Add(cronUnknownLife)}
}

// observe reads one claude line: a tool call to the scheduling tools, or the
// answer to one.
func (c *sched) observe(line []byte, now time.Time) {
	isCall := bytes.Contains(line, []byte(`"tool_use"`)) &&
		(bytes.Contains(line, []byte("Cron")) ||
			bytes.Contains(line, []byte("ScheduleWakeup")) ||
			bytes.Contains(line, []byte("schedule")) ||
			bytes.Contains(line, []byte("Schedule")) ||
			bytes.Contains(line, []byte("manage_task")))
	isResult := len(c.calls) > 0 && bytes.Contains(line, []byte(`"tool_result"`))
	if !isCall && !isResult {
		return
	}
	var ev struct {
		Type    string `json:"type"`
		Message struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &ev) != nil {
		return
	}
	var blocks []struct {
		Type      string          `json:"type"`
		ID        string          `json:"id"`
		Name      string          `json:"name"`
		Input     json.RawMessage `json:"input"`
		ToolUseID string          `json:"tool_use_id"`
		Content   json.RawMessage `json:"content"`
		IsError   bool            `json:"is_error"`
	}
	if json.Unmarshal(ev.Message.Content, &blocks) != nil {
		return
	}
	for _, b := range blocks {
		switch {
		case ev.Type == "assistant" && b.Type == "tool_use":
			switch b.Name {
			case "CronCreate", "CronDelete", "CronList", "ScheduleWakeup":
				if c.calls == nil {
					c.calls = map[string]schedCall{}
				}
				if len(c.calls) < 256 {
					call := schedCall{name: b.Name}
					var in struct {
						ID        string `json:"id"`
						Cron      string `json:"cron"`
						Prompt    string `json:"prompt"`
						Recurring bool   `json:"recurring"`
						Delay     int    `json:"delaySeconds"`
						Stop      bool   `json:"stop"`
					}
					json.Unmarshal(b.Input, &in)
					call.id, call.pattern, call.prompt = in.ID, in.Cron, capText(in.Prompt)
					call.recurring, call.delaySecs = in.Recurring, in.Delay
					call.stop = in.Stop
					if b.Name == "ScheduleWakeup" && len(in.Prompt) <= jobFileMax {
						call.full = in.Prompt
					}
					c.calls[b.ID] = call
				}
			default:
				if c.calls == nil {
					c.calls = map[string]schedCall{}
				}
				if len(c.calls) >= 256 {
					break
				}
				lowName := strings.ToLower(b.Name)
				switch {
				case strings.Contains(lowName, "schedule"):
					var in struct {
						DurationSeconds float64 `json:"DurationSeconds"`
						CronExpression  string  `json:"CronExpression"`
						Prompt          string  `json:"Prompt"`
					}
					if json.Unmarshal(b.Input, &in) == nil {
						cronExpr := strings.TrimSpace(in.CronExpression)
						delaySecs := int(in.DurationSeconds)
						if cronExpr != "" || delaySecs > 0 {
							prompt := strings.TrimSpace(in.Prompt)
							call := schedCall{
								name:      "acp_schedule",
								pattern:   cronExpr,
								prompt:    capText(prompt),
								recurring: cronExpr != "",
								delaySecs: delaySecs,
							}
							if !call.recurring && len(prompt) <= jobFileMax {
								call.full = prompt
							}
							c.calls[b.ID] = call
						}
					}
				case strings.Contains(lowName, "manage_task"):
					var in struct {
						Action string `json:"Action"`
						TaskID string `json:"TaskId"`
					}
					if json.Unmarshal(b.Input, &in) == nil &&
						strings.EqualFold(strings.TrimSpace(in.Action), "kill") &&
						strings.TrimSpace(in.TaskID) != "" {
						c.calls[b.ID] = schedCall{
							name: "acp_manage_kill",
							id:   strings.TrimSpace(in.TaskID),
						}
					}
				}
			}
		case ev.Type == "user" && b.Type == "tool_result":
			call, ok := c.calls[b.ToolUseID]
			if !ok {
				continue
			}
			delete(c.calls, b.ToolUseID)
			if b.IsError {
				continue
			}
			c.result(call, b.ToolUseID, toolResultText(b.Content), now)
		}
	}
}

// toolResultText is a tool result's content as text: a string, or text blocks.
func toolResultText(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var bl []struct {
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &bl) != nil {
		return ""
	}
	var out []string
	for _, b := range bl {
		out = append(out, b.Text)
	}
	return strings.Join(out, "\n")
}

func (c *sched) result(call schedCall, toolUse, text string, now time.Time) {
	switch call.name {
	case "CronCreate":
		m := reCronMade.FindStringSubmatch(text)
		if m == nil {
			return
		}
		var j *schedJob
		if m[1] == "recurring job" {
			j = &schedJob{recurring: true, ends: now.Add(cronRecurringLife)}
			// The expression says it to the second; the answer only to the minute.
			if t, ok := cronNext(call.pattern, now); ok {
				j.next = t
			} else if t, ok := parseNextRun(reNextRun, text, now); ok {
				j.next = t
			}
		} else {
			j = c.oneShot(now, text, reNextRun)
		}
		j.kind, j.pattern, j.prompt, j.created = "cron", call.pattern, call.prompt, now
		j.human = humanOf(text)
		c.put(m[2], j)
	case "ScheduleWakeup":
		if call.stop {
			c.wakeStopped = now.UnixMilli()
			for id, j := range c.jobs {
				if j.kind == "wakeup" {
					c.retire(id, j, "cancelled", "the loop ended")
				}
			}
			return
		}
		m := reWakeMade.FindStringSubmatch(text)
		if m == nil {
			return
		}
		n, _ := strconv.Atoi(m[1])
		at := now.Add(time.Duration(n) * time.Second)
		c.put("wake-"+toolUse, &schedJob{kind: "wakeup", prompt: call.prompt, full: call.full, created: now, next: at,
			human: "in " + strconv.Itoa(n) + " s", ends: at.Add(cronGrace())})
	case "CronDelete":
		id := call.id
		if m := reCronGone.FindStringSubmatch(text); m != nil {
			id = m[1]
		} else if id == "" || !strings.Contains(strings.ToLower(text), "cancel") {
			return
		}
		if j, ok := c.jobs[id]; ok {
			c.retire(id, j, "cancelled", "cancelled")
		}
	case "CronList":
		// The whole list: what it does not name is gone.
		lines := reCronLine.FindAllStringSubmatch(text, -1)
		old := c.jobs
		c.jobs = nil
		for _, l := range lines {
			id, rest := l[1], l[2]
			if j, ok := old[id]; ok {
				delete(old, id)
				c.put(id, j)
				if t, ok := parseNextRun(reNextRunTwo, rest, now); ok {
					j.next = t
				}
				if j.prompt == "" {
					j.prompt = promptOfLine(rest)
				}
				continue
			}
			var j *schedJob
			if strings.Contains(rest, "(recurring)") {
				j = &schedJob{recurring: true, ends: now.Add(cronRecurringLife)}
				if t, ok := parseNextRun(reNextRunTwo, rest, now); ok {
					j.next = t
				}
			} else {
				j = c.oneShot(now, rest, reNextRunTwo)
			}
			j.kind, j.created, j.prompt = "cron", now, promptOfLine(rest)
			if i := strings.Index(rest, " ("); i > 0 {
				j.human = rest[:i]
			}
			c.put(id, j)
		}
		// What the list does not name is gone (not cancelled by anyone we saw).
		for id, j := range old {
			c.retire(id, j, "ended", "not in claude's list")
		}
	case "acp_schedule":
		id := sanitizeSchedID(toolUse)
		if call.recurring {
			j := &schedJob{
				recurring: true,
				ends:      now.Add(cronRecurringLife),
				kind:      "cron",
				pattern:   call.pattern,
				human:     call.pattern,
				prompt:    call.prompt,
				created:   now,
			}
			if t, ok := cronNext(call.pattern, now); ok {
				j.next = t
			}
			c.put(id, j)
			return
		}
		if call.delaySecs <= 0 {
			return
		}
		at := now.Add(time.Duration(call.delaySecs) * time.Second)
		c.put(id, &schedJob{
			kind:    "wakeup",
			prompt:  call.prompt,
			full:    call.full,
			created: now,
			next:    at,
			human:   "in " + strconv.Itoa(call.delaySecs) + " s",
			ends:    at.Add(cronGrace()),
		})
	case "acp_manage_kill":
		for _, cand := range []string{call.id, sanitizeSchedID(call.id)} {
			if j, ok := c.jobs[cand]; ok {
				c.retire(cand, j, "cancelled", "cancelled")
				return
			}
		}
	}
}

// sanitizeSchedID keeps only [A-Za-z0-9_-] up to 64 chars so schedule IDs
// always satisfy the Flutter Schedules dock's ID validation.
func sanitizeSchedID(id string) string {
	var sb strings.Builder
	for _, r := range id {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_' || r == '-' {
			sb.WriteRune(r)
			if sb.Len() == 64 {
				break
			}
		}
	}
	if sb.Len() == 0 {
		return "sched"
	}
	return sb.String()
}

// completeACP records that an Antigravity (ACP) background schedule tool call
// finished — either fired or cancelled — and updates or retires the job.
func (c *sched) completeACP(toolCallID string, cancelled bool, now time.Time, seq uint64) bool {
	var matchedID string
	var j *schedJob
	for _, cand := range []string{toolCallID, sanitizeSchedID(toolCallID)} {
		if cand == "" {
			continue
		}
		if hit, ok := c.jobs[cand]; ok {
			matchedID, j = cand, hit
			break
		}
	}
	if j == nil {
		return false
	}
	if cancelled {
		c.retire(matchedID, j, "cancelled", "cancelled")
		return true
	}
	j.runs = append(j.runs, schedRun{At: now.UnixMilli(), Seq: seq})
	if len(j.runs) > schedRunCap {
		j.runs = j.runs[len(j.runs)-schedRunCap:]
	}
	if !j.recurring {
		c.retire(matchedID, j, "fired", "it ran")
		return true
	}
	if t, ok := cronNext(j.pattern, now); ok {
		j.next = t
	} else {
		j.next = time.Time{}
	}
	c.ver++
	return true
}
