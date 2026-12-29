package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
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
//	Delete the schedule id …   the same, as the app asks for it
//	CRONLIST          CronList
//
// Jobs are session-only, as in Claude: they go with this process. A job fires
// when its time comes (a recurring one again every FAKE_CLAUDE_CRON_PERIOD
// seconds, default 60), as Claude shows it: system/command_lifecycle started
// (wakeup_source schedule_wakeup), system/init, an answer, a result,
// command_lifecycle completed — no prompt in the stream; the prompt is in the
// transcript as a user line with isMeta, written here to
// $CLAUDE_CONFIG_DIR (or $HOME/.claude)/projects/-fake/<session>.jsonl.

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
	id := uniqueID("toolu_cr")
	useCall(id, name, input, nil)
	return id
}

func handleCron(f []string, result func(string)) bool {
	if len(f) < 1 {
		return false
	}
	// The app's own words for cancelling one.
	if len(f) >= 4 && f[0] == "Delete" && f[1] == "the" && f[2] == "schedule" {
		f = []string{"CRONDEL", f[3]}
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
		j.next = time.Now().Add(cronPeriod())
		if !j.recurring {
			j.next = time.Now().Add(time.Duration(secs) * time.Second)
		}
		cronJobs = append(cronJobs, j)
		cronMu.Unlock()
		go cronWatch(j)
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
		wj := &cronJob{id: fmt.Sprintf("w%03d", cronN), prompt: "wake", next: at}
		cronJobs = append(cronJobs, wj)
		cronMu.Unlock()
		go cronWatch(wj)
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

func cronPeriod() time.Duration {
	if n, err := strconv.Atoi(os.Getenv("FAKE_CLAUDE_CRON_PERIOD")); err == nil && n > 0 {
		return time.Duration(n) * time.Second
	}
	return time.Minute
}

// transcriptDir is where this session's transcript and what is beside it go.
func transcriptDir() string {
	dir := os.Getenv("CLAUDE_CONFIG_DIR")
	if dir == "" {
		home := os.Getenv("USERPROFILE") // Windows; HOME there may be an MSYS path
		if home == "" {
			home = os.Getenv("HOME")
		}
		if home == "" {
			home, _ = os.UserHomeDir()
		}
		dir = filepath.Join(home, ".claude")
	}
	return filepath.Join(dir, "projects", "-fake")
}

// appendLines adds lines to a transcript, making it and its folder.
func appendLines(path string, lines ...map[string]any) {
	os.MkdirAll(filepath.Dir(path), 0o700)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	for _, l := range lines {
		b, _ := json.Marshal(l)
		f.Write(append(b, '\n'))
	}
}

func cronTranscript(prompt, uuid string) {
	appendLines(filepath.Join(transcriptDir(), sid+".jsonl"), map[string]any{"type": "user",
		"isMeta": true, "uuid": uuid, "message": map[string]any{"role": "user", "content": prompt}})
}

// cronWatch fires j when its time comes, until it is cancelled.
func cronWatch(j *cronJob) {
	for {
		cronMu.Lock()
		wait := time.Until(j.next)
		cronMu.Unlock()
		if wait > 0 {
			time.Sleep(wait)
		}
		cronMu.Lock()
		alive := false
		for _, x := range cronJobs {
			alive = alive || x == j
		}
		if alive {
			if j.recurring {
				j.next = time.Now().Add(cronPeriod())
			} else {
				for i, x := range cronJobs {
					if x == j {
						cronJobs = append(cronJobs[:i], cronJobs[i+1:]...)
						break
					}
				}
			}
		}
		cronMu.Unlock()
		if !alive {
			return
		}
		uuid := uniqueID("fire-")
		bgSystem("command_lifecycle", map[string]any{"command_uuid": uuid, "state": "started", "wakeup_source": "schedule_wakeup"})
		bgSystem("init", map[string]any{"model": "fake"})
		time.Sleep(200 * time.Millisecond)
		text := "ran: " + j.prompt
		emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
			"role": "assistant", "content": []any{map[string]any{"type": "text", "text": text}}}})
		emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid, "result": text})
		cronTranscript(j.prompt, uuid)
		bgSystem("command_lifecycle", map[string]any{"command_uuid": uuid, "state": "completed"})
		if !j.recurring {
			return
		}
	}
}
