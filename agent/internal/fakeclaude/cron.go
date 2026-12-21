package main

import (
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Scheduled jobs, as Claude Code 2.1.353 answers its scheduling tools in
// stream-json (measured): the calls and their answers are all there is, no
// system event.
//
//	CRON name         CronCreate, recurring, every minute
//	CRON1 secs name   CronCreate, one-shot, next run in secs seconds
//	WAKE secs         ScheduleWakeup in secs seconds
//	CRONDEL id        CronDelete
//	CRONLIST          CronList
//
// Jobs are session-only, as in Claude: they go with this process.

type cronJob struct {
	id, prompt, desc string
	recurring        bool
	next             time.Time
}

var (
	cronMu   sync.Mutex
	cronJobs []*cronJob
	cronN    int
)

func nextRunText(t time.Time) string {
	h := t.Hour() % 12
	if h == 0 {
		h = 12
	}
	ap := "am"
	if t.Hour() >= 12 {
		ap = "pm"
	}
	return fmt.Sprintf("%s %d %d:%02d%s", t.Format("Jan"), t.Day(), h, t.Minute(), ap)
}

func cronCall(name string, input map[string]any) string {
	id := fmt.Sprintf("toolu_cr%d", time.Now().UnixNano())
	useCall(id, name, input, nil)
	return id
}

func handleCron(f []string, result func(string)) bool {
	if len(f) < 1 {
		return false
	}
	switch f[0] {
	case "CRON", "CRON1":
		secs, name := 0, ""
		rest := f[1:]
		if f[0] == "CRON1" && len(rest) > 0 {
			secs, _ = strconv.Atoi(rest[0])
			rest = rest[1:]
		}
		name = strings.Join(rest, " ")
		cronMu.Lock()
		cronN++
		j := &cronJob{id: fmt.Sprintf("c%03d", cronN), prompt: name, recurring: f[0] == "CRON"}
		j.next = time.Now().Add(time.Minute)
		if !j.recurring {
			j.next = time.Now().Add(time.Duration(secs) * time.Second)
		}
		cronJobs = append(cronJobs, j)
		cronMu.Unlock()
		in := map[string]any{"cron": "* * * * *", "recurring": j.recurring, "prompt": name}
		call := cronCall("CronCreate", in)
		if j.recurring {
			useResult(call, "Scheduled recurring job "+j.id+" (Every minute). Next run: "+nextRunText(j.next)+". Session-only (not written to disk, dies when Claude exits). Auto-expires after 30 days. Use CronDelete to cancel sooner.", nil)
		} else {
			useResult(call, "Scheduled one-shot task "+j.id+" (* * * * *). Next run: "+nextRunText(j.next)+". Session-only (not written to disk, dies when Claude exits). It will fire once then auto-delete.", nil)
		}
		result("scheduled " + name)
		return true
	case "WAKE":
		secs := 60
		if len(f) > 1 {
			secs, _ = strconv.Atoi(f[1])
		}
		call := cronCall("ScheduleWakeup", map[string]any{"delaySeconds": secs, "reason": "fake", "prompt": "wake"})
		at := time.Now().Add(time.Duration(secs) * time.Second)
		useResult(call, fmt.Sprintf("Next wakeup scheduled for %s (in %ds). If you owe the user a status update this tick, write it now.", at.Format("15:04:05"), secs), nil)
		cronMu.Lock()
		cronN++
		cronJobs = append(cronJobs, &cronJob{id: fmt.Sprintf("w%03d", cronN), prompt: "wake", next: at})
		cronMu.Unlock()
		result("wakeup in " + strconv.Itoa(secs))
		return true
	case "CRONDEL":
		id := ""
		if len(f) > 1 {
			id = f[1]
		}
		cronMu.Lock()
		found := false
		for i, j := range cronJobs {
			if j.id == id {
				cronJobs = append(cronJobs[:i], cronJobs[i+1:]...)
				found = true
				break
			}
		}
		cronMu.Unlock()
		call := cronCall("CronDelete", map[string]any{"id": id})
		if found {
			useResult(call, "Cancelled job "+id+".", nil)
		} else {
			useResult(call, "No job with id "+id+".", nil)
		}
		result("deleted " + id)
		return true
	case "CRONLIST":
		cronMu.Lock()
		var b strings.Builder
		for _, j := range cronJobs {
			kind := "(one-shot)"
			if j.recurring {
				kind = "(recurring)"
			}
			fmt.Fprintf(&b, "%s — Every minute %s [session-only], next run %s: %s\n", j.id, kind, nextRunText(j.next), j.prompt)
		}
		cronMu.Unlock()
		call := cronCall("CronList", map[string]any{})
		useResult(call, strings.TrimRight(b.String(), "\n"), nil)
		result("listed")
		return true
	}
	return false
}
