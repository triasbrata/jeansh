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
}

type schedCall struct{ name, id string }

// sched is the relay's view of the session's scheduled jobs.
type sched struct {
	jobs  map[string]*schedJob
	calls map[string]schedCall // tool_use id → the call, until its result arrives
}

func (c *sched) reset() { c.jobs, c.calls = nil, nil }

// active counts the jobs still alive at now, dropping the ones that are not.
func (c *sched) active(now time.Time) int {
	for id, j := range c.jobs {
		if now.After(j.ends) {
			delete(c.jobs, id)
		}
	}
	return len(c.jobs)
}

func (c *sched) put(id string, j *schedJob) {
	if c.jobs == nil {
		c.jobs = map[string]*schedJob{}
	}
	c.jobs[id] = j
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
		return &schedJob{ends: t.Add(cronGrace())}
	}
	return &schedJob{ends: now.Add(cronUnknownLife)}
}

// observe reads one claude line: a tool call to the scheduling tools, or the
// answer to one.
func (c *sched) observe(line []byte, now time.Time) {
	isCall := bytes.Contains(line, []byte(`"tool_use"`)) &&
		(bytes.Contains(line, []byte("Cron")) || bytes.Contains(line, []byte("ScheduleWakeup")))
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
					if b.Name == "CronDelete" {
						var in struct {
							ID string `json:"id"`
						}
						json.Unmarshal(b.Input, &in)
						call.id = in.ID
					}
					c.calls[b.ID] = call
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
		if m[1] == "recurring job" {
			c.put(m[2], &schedJob{recurring: true, ends: now.Add(cronRecurringLife)})
		} else {
			c.put(m[2], c.oneShot(now, text, reNextRun))
		}
	case "ScheduleWakeup":
		m := reWakeMade.FindStringSubmatch(text)
		if m == nil {
			return
		}
		n, _ := strconv.Atoi(m[1])
		c.put("wake-"+toolUse, &schedJob{ends: now.Add(time.Duration(n)*time.Second + cronGrace())})
	case "CronDelete":
		if m := reCronGone.FindStringSubmatch(text); m != nil {
			delete(c.jobs, m[1])
		} else if call.id != "" && strings.Contains(strings.ToLower(text), "cancel") {
			delete(c.jobs, call.id)
		}
	case "CronList":
		// The whole list: what it does not name is gone.
		lines := reCronLine.FindAllStringSubmatch(text, -1)
		old := c.jobs
		c.jobs = nil
		for _, l := range lines {
			id, rest := l[1], l[2]
			if j, ok := old[id]; ok {
				c.put(id, j)
				continue
			}
			if strings.Contains(rest, "(recurring)") {
				c.put(id, &schedJob{recurring: true, ends: now.Add(cronRecurringLife)})
			} else {
				c.put(id, c.oneShot(now, rest, reNextRunTwo))
			}
		}
	}
}
