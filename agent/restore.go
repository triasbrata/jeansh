// What a restart of claude stops and can be started again: monitors, shell
// commands run in the background without a job, and scheduled jobs. The relay
// writes them down before the restart, waits ten seconds in which a device
// can say not to, and then asks claude, in one message, to make the same tool
// calls again. The relay runs nothing and allows nothing itself: claude's own
// permission rules meet each call, as they met the first one.
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	restoreFile    = "restore.json"
	restoreLabel   = 200
	restoreReason  = 120
	restoreMarker  = "[jeansh]"
	restoreSettled = time.Second // the new claude is up and quiet before the count starts
)

// restoreWait is how long a device has to say not to.
func restoreWait() time.Duration { return envDuration("JEANSH_AGENT_RESTORE_WAIT", 10*time.Second) }

// Where an item stands: pending (will be asked for), skipped (a device said
// not to), cant, starting (asked), restarted, failed, not_restarted.
type restoreItem struct {
	ID     string          `json:"id"`
	Kind   string          `json:"kind"` // monitor, shell, cron, loop or agent
	Label  string          `json:"label"`
	State  string          `json:"state"`
	Reason string          `json:"reason,omitempty"`
	Tool   string          `json:"tool,omitempty"`  // the call that started it
	Input  json.RawMessage `json:"input,omitempty"` // and what it was given
	call   string          // claude's call that starts it again
}

// restoreRun is one reload's worth: waiting (for claude to be idle), counting,
// asking (claude's turn for it) or done.
type restoreRun struct {
	ID      string         `json:"id"`
	Session string         `json:"session"`
	Phase   string         `json:"phase"`
	Manual  bool           `json:"manual,omitempty"`
	Items   []*restoreItem `json:"items"`
	Asked   string         `json:"asked,omitempty"`
	Shown   bool           `json:"shown,omitempty"` // a device has been told
	due     time.Time
	cut     bool // loaded done mid-ask, which no device has been told
}

func clip(s string, n int) string {
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > n {
		return string(r[:n]) + "…"
	}
	return s
}

// toolBlock is a content block of a claude line, a call or the answer to one.
type toolBlock struct {
	Type      string          `json:"type"`
	ID        string          `json:"id"`
	Name      string          `json:"name"`
	Input     json.RawMessage `json:"input"`
	ToolUseID string          `json:"tool_use_id"`
	Content   json.RawMessage `json:"content"`
	IsError   bool            `json:"is_error"`
}

type claudeLine struct {
	Type            string `json:"type"`
	Subtype         string `json:"subtype"`
	Relay           string `json:"relay"`
	ParentToolUseID string `json:"parent_tool_use_id"`
	TaskID          string `json:"task_id"`
	ToolUseID       string `json:"tool_use_id"`
	Message         struct {
		Content json.RawMessage `json:"content"`
	} `json:"message"`
	Tasks []struct {
		ID          string `json:"task_id"`
		Type        string `json:"task_type"`
		Description string `json:"description"`
	} `json:"tasks"`
}

func (l *claudeLine) blocks() []toolBlock {
	var b []toolBlock
	json.Unmarshal(l.Message.Content, &b)
	return b
}

type startArgs struct {
	Command    string `json:"command"`
	Background bool   `json:"run_in_background"`
	Cron       string `json:"cron"`
	Prompt     string `json:"prompt"`
}

func argsOf(raw json.RawMessage) (a startArgs) {
	json.Unmarshal(raw, &a)
	return a
}

// startsTask says whether a call starts something that runs on in claude.
func startsTask(name string, input json.RawMessage) bool {
	return name == "Monitor" || name == "Bash" && argsOf(input).Background
}

// eachLogged reads the event log, oldest first, for the lines that say what
// claude called, started and scheduled.
func eachLogged(dir string, fn func(raw []byte, ev claudeLine)) {
	for _, name := range []string{"log.1", "log"} {
		f, err := os.Open(filepath.Join(dir, name))
		if err != nil {
			continue
		}
		br := bufio.NewReaderSize(f, 1<<20)
		for {
			b, err := br.ReadBytes('\n')
			if bytes.Contains(b, []byte(`"tool_`)) || bytes.Contains(b, []byte(`"task_`)) ||
				bytes.Contains(b, []byte(`"relay":"started"`)) || bytes.Contains(b, []byte(`background_tasks_changed`)) {
				var line struct {
					Ev json.RawMessage `json:"ev"`
				}
				var ev claudeLine
				if json.Unmarshal(b, &line) == nil && json.Unmarshal(line.Ev, &ev) == nil {
					fn(line.Ev, ev)
				}
			}
			if err != nil {
				break
			}
		}
		f.Close()
	}
}

// scheduledJobs is the jobs a relay holds, told from its files: what it last
// wrote down, which can be a moment behind, and the calls in its log.
func scheduledJobs(dir string) []schedJobView {
	var seen sched
	gone := map[string]bool{}
	eachLogged(dir, func(raw []byte, ev claudeLine) {
		if ev.Relay == "started" {
			seen.reset()
			return
		}
		seen.observe(raw, time.Now())
		for _, b := range ev.blocks() {
			var in struct {
				ID string `json:"id"`
			}
			if b.Type == "tool_use" && b.Name == "CronDelete" && json.Unmarshal(b.Input, &in) == nil {
				gone[in.ID] = true
			}
		}
	})
	jobs := seen.snapshot(time.Now()).Jobs
	var kept schedSnapshot
	if b, err := readFileRetry(filepath.Join(dir, schedFile)); err == nil {
		json.Unmarshal(b, &kept)
	}
	for _, j := range kept.Jobs {
		if !gone[j.ID] && !slices.ContainsFunc(jobs, func(have schedJobView) bool { return have.ID == j.ID }) {
			jobs = append(jobs, j)
		}
	}
	return jobs
}

// restoreItemsOf is what closing claude would stop now: the tasks its last
// list named that no job holds, told apart by the calls in the event log that
// started them, and the scheduled jobs.
func restoreItemsOf(dir, session string, jobs []schedJobView) []*restoreItem {
	type call struct {
		name  string
		input json.RawMessage
	}
	calls := map[string]call{}
	started := map[string]string{} // task id → the call that started it
	var running claudeLine
	eachLogged(dir, func(raw []byte, ev claudeLine) {
		switch {
		case ev.Relay == "started": // a new process: the old one's tasks are gone
			running = claudeLine{}
		case ev.Type == "system" && ev.Subtype == "background_tasks_changed":
			running = ev
		case ev.Type == "system" && ev.Subtype == "task_started":
			started[ev.TaskID] = ev.ToolUseID
		case ev.Type == "assistant":
			for _, b := range ev.blocks() {
				if b.Type == "tool_use" && startsTask(b.Name, b.Input) {
					calls[b.ID] = call{b.Name, b.Input}
				}
			}
		}
	})
	var items []*restoreItem
	add := func(it *restoreItem) {
		it.ID = "r" + strconv.Itoa(len(items)+1)
		it.Label = clip(it.Label, restoreLabel)
		if it.State == "" {
			it.State = "pending"
		}
		items = append(items, it)
	}
	for _, t := range running.Tasks {
		if d := findJobDir(session, t.ID); d != "" && jobsOn() && jobHeld(d) {
			continue // a job: it runs on
		}
		c, known := calls[started[t.ID]]
		switch {
		case t.Type == "local_agent":
			add(&restoreItem{Kind: "agent", Label: t.Description, State: "cant"})
		case !known:
			add(&restoreItem{Kind: "shell", Label: t.Description, State: "cant"})
		case c.name == "Monitor":
			add(&restoreItem{Kind: "monitor", Label: argsOf(c.input).Command, Tool: c.name, Input: c.input})
		default:
			add(&restoreItem{Kind: "shell", Label: argsOf(c.input).Command, Tool: c.name, Input: c.input})
		}
	}
	for _, j := range jobs {
		if j.Kind != "cron" || j.State != "active" {
			continue // a wakeup is the relay's to hold
		}
		it := &restoreItem{Kind: "cron", Label: j.Pattern + " " + j.Prompt, Tool: "CronCreate"}
		if strings.HasPrefix(j.Prompt, "/loop") {
			it.Kind = "loop"
		}
		it.Input, _ = json.Marshal(map[string]any{"cron": j.Pattern, "prompt": j.Prompt, "recurring": j.Recurring})
		if len(j.Prompt) >= schedPromptCap { // only the start of it was kept
			it.State = "cant"
		}
		add(it)
	}
	return items
}

func newRestore(session string, items []*restoreItem, manual bool) *restoreRun {
	r := &restoreRun{Session: session, ID: strconv.FormatInt(time.Now().UnixMilli(), 36), Phase: "waiting", Manual: manual, Items: items}
	if r.count("pending") == 0 {
		r.Phase = "done"
	}
	return r
}

func (r *restoreRun) count(state string) (n int) {
	for _, it := range r.Items {
		if it.State == state {
			n++
		}
	}
	return n
}

func (r *restoreRun) move(from, to, why string) {
	for _, it := range r.Items {
		if it.State == from {
			it.State, it.Reason = to, why
		}
	}
}

// pending says a restore is still to be finished.
func (r *restoreRun) pending() bool { return r != nil && r.Phase != "done" }

// event is the whole card, as logged and as a device that attaches is told.
func (r *restoreRun) event(now time.Time) map[string]any {
	items := make([]restoreItem, 0, len(r.Items))
	for _, it := range r.Items {
		c := *it
		c.Tool, c.Input = "", nil
		items = append(items, c)
	}
	ev := map[string]any{"relay": "restore", "id": r.ID, "phase": r.Phase, "items": items}
	if r.Asked != "" {
		ev["asked"] = r.Asked
	}
	if r.Phase == "counting" {
		ev["left_ms"] = max(r.due.Sub(now).Milliseconds(), 0)
	}
	return ev
}

// message is what claude is asked: the calls again, with what they were given.
func (r *restoreRun) message() string {
	var b strings.Builder
	b.WriteString(restoreMarker + " Claude Code was restarted, which stopped these. Start each one again now with " +
		"exactly these arguments, and do nothing else.")
	if r.scheduled() {
		b.WriteString(" For a CronCreate one, run CronList first and create it only if it is not listed.")
	}
	n := 0
	for _, it := range r.Items {
		if it.State != "pending" {
			continue
		}
		n++
		var in bytes.Buffer
		json.Compact(&in, it.Input)
		fmt.Fprintf(&b, "\n%d. %s %s", n, it.Tool, in.String())
	}
	return b.String()
}

func (r *restoreRun) scheduled() bool {
	for _, it := range r.Items {
		if it.State == "pending" && it.Tool == "CronCreate" {
			return true
		}
	}
	return false
}

// matches says a call of claude's is the one that starts it again.
func (it *restoreItem) matches(b toolBlock) bool {
	if it.State != "starting" || b.Name != it.Tool || it.call != "" {
		return false
	}
	want, got := argsOf(it.Input), argsOf(b.Input)
	return want.Command == got.Command && want.Cron == got.Cron && want.Prompt == got.Prompt &&
		(b.Name != "Bash" || got.Background)
}

// observe reads one line of claude's turn for the restore, and says whether
// an item changed.
func (r *restoreRun) observe(line []byte, listCalls map[string]bool, stopping bool) (changed bool) {
	var ev claudeLine
	if json.Unmarshal(line, &ev) != nil || ev.ParentToolUseID != "" {
		return false
	}
	for _, b := range ev.blocks() {
		switch {
		case ev.Type == "assistant" && b.Type == "tool_use":
			if b.Name == "CronList" {
				listCalls[b.ID] = true
			}
			for _, it := range r.Items {
				if it.matches(b) {
					it.call = b.ID
					break
				}
			}
		case ev.Type == "user" && b.Type == "tool_result":
			text := toolResultText(b.Content)
			for _, it := range r.Items {
				switch {
				case it.State != "starting":
				case b.IsError && stopping: // the Stop's refusal, not a failure: the turn's end says it
				case it.call == b.ToolUseID && b.IsError:
					it.State, it.Reason, changed = "failed", clip(text, restoreReason), true
				case it.call == b.ToolUseID:
					it.State, changed = "restarted", true
				case listCalls[b.ToolUseID] && !b.IsError && it.Tool == "CronCreate" && listed(text, argsOf(it.Input).Prompt):
					// claude brought it back itself
					it.State, changed = "restarted", true
				}
			}
		}
	}
	return changed
}

// listed says a CronList answer names a job with this prompt.
func listed(text, prompt string) bool {
	for _, l := range reCronLine.FindAllStringSubmatch(text, -1) {
		if p := promptOfLine(l[2]); p != "" && p == strings.TrimSpace(prompt) {
			return true
		}
	}
	return false
}

// stopForReload is `stop --reload`'s part before the agent is stopped: what
// that stops is written down for the relay started next, and the jobs are
// told to run on. It reads the files the relay left, so it works on any relay.
func stopForReload(dir string) {
	m, err := readMeta(dir)
	if err != nil {
		return
	}
	items := restoreItemsOf(dir, m.SessionID, scheduledJobs(dir))
	saveRestore(dir, newRestore(m.SessionID, items, true))
	if !jobsOn() {
		return
	}
	for _, d := range sessionJobDirs(m.SessionID) {
		if jobHeld(d) {
			jobRequest(d, "keep")
		}
	}
}

// restoreBlockedLocked says something would be stopped that cannot be started
// again.
func (s *server) restoreBlockedLocked() bool {
	for _, it := range restoreItemsOf(s.dir, s.meta.SessionID, s.sched.snapshot(time.Now()).Jobs) {
		if it.State == "cant" {
			return true
		}
	}
	return false
}

// keepRestoreLocked writes down what closing claude for a new version stops.
func (s *server) keepRestoreLocked() {
	items := restoreItemsOf(s.dir, s.meta.SessionID, s.sched.snapshot(time.Now()).Jobs)
	if len(items) == 0 {
		s.restore = nil
		os.Remove(filepath.Join(s.dir, restoreFile))
		return
	}
	s.restore = newRestore(s.meta.SessionID, items, false)
	saveRestore(s.dir, s.restore)
}

// ---- the relay's half --------------------------------------------------------

func saveRestore(dir string, r *restoreRun) {
	b, _ := json.Marshal(r)
	writeFileAtomic(filepath.Join(dir, restoreFile), b)
}

// loadRestore reads what an earlier claude or relay of this session left: a
// turn that was under way then is over.
func loadRestore(dir, session string) *restoreRun {
	b, err := readFileRetry(filepath.Join(dir, restoreFile))
	if err != nil {
		return nil
	}
	var r restoreRun
	if json.Unmarshal(b, &r) != nil || r.Session != session {
		return nil
	}
	switch r.Phase {
	case "asking":
		r.move("starting", "not_restarted", "the agent was restarted")
		r.Phase, r.cut = "done", true
	case "counting":
		r.Phase = "waiting"
	}
	return &r
}

func (s *server) restoreChangedLocked() {
	s.restore.Shown = true
	saveRestore(s.dir, s.restore)
	s.emitRelayLocked(s.restore.event(time.Now()))
}

// restoreHoldLocked stops the count: something else has the turn, and the ten
// seconds start over once it is done.
func (s *server) restoreHoldLocked() {
	if r := s.restore; r != nil && r.Phase == "counting" {
		r.Phase = "waiting"
		s.restoreChangedLocked()
	}
}

// restoreTickLocked moves the count along, and returns the message to write to
// claude when it has run out.
func (s *server) restoreTickLocked() (write []byte) {
	r := s.restore
	if !r.pending() {
		return nil
	}
	if r.Phase == "asking" {
		if !s.childAlive {
			r.move("starting", "not_restarted", "Claude exited")
			r.Phase = "done"
			s.restoreChangedLocked()
		}
		return nil
	}
	idle := s.state == "running" && s.childAlive && !s.turnActive && len(s.pending) == 0 && len(s.queue) == 0 && s.intr == nil
	switch {
	case !idle:
		s.restoreHoldLocked()
	case r.Phase == "waiting":
		if time.Since(s.lastActive) >= restoreSettled {
			r.Phase, r.due = "counting", time.Now().Add(restoreWait())
			s.restoreChangedLocked()
		}
	case !time.Now().Before(r.due):
		r.Asked = r.message()
		r.move("pending", "starting", "")
		r.Phase = "asking"
		s.spoken, s.turnActive, s.lastActive = true, true, time.Now()
		s.restoreList = map[string]bool{}
		s.restoreChangedLocked()
		write, _ = json.Marshal(map[string]any{"type": "user", "message": map[string]any{"role": "user",
			"content": []any{map[string]any{"type": "text", "text": r.Asked}}}})
	}
	return write
}

// restoreSeenLocked reads a line of claude's while it is asked; result ends it.
func (s *server) restoreSeenLocked(line []byte, typ string) {
	r := s.restore
	if r == nil || r.Phase != "asking" {
		return
	}
	switch typ {
	case "result":
		why := "Claude didn't start it"
		if s.intr != nil {
			why = "Stopped"
		}
		r.move("starting", "not_restarted", why)
		r.Phase = "done"
		s.restoreChangedLocked()
	case "assistant", "user":
		if r.observe(line, s.restoreList, s.intr != nil) {
			s.restoreChangedLocked()
		}
	}
}

// cancelRestore is a device saying not to: one item, or all with none named.
// The first word counts, and there is no taking it back.
func (s *server) cancelRestore(item string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	r := s.restore
	if r == nil || r.Phase != "waiting" && r.Phase != "counting" {
		return
	}
	changed := false
	for _, it := range r.Items {
		if it.State == "pending" && (item == "" || it.ID == item) {
			it.State, it.Reason, changed = "skipped", "you skipped it", true
		}
	}
	if !changed {
		return
	}
	if r.count("pending") == 0 {
		r.Phase = "done"
	}
	s.restoreChangedLocked()
}
