package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// What the schedule tab of an agent shows: every job with its pattern, prompt,
// next run and the runs it has made, each run pointing at the turn it began
// (its seq in the event log, and its line in claude's transcript).
//
// Claude gives no list of jobs to anyone outside (`list_scheduled_tasks` and
// the like answer "unsupported" over the control protocol, measured on
// 2.1.353), and its one stream event for a fire, system/command_lifecycle,
// names neither the job nor its prompt. So the job's facts come from the tool
// calls that made it, and a fire is matched to a job by its prompt: the
// transcript records it as a user line with isMeta, which the relay reads when
// the fire is over.

const (
	schedPastCap   = 30
	schedRunCap    = 30
	schedPromptCap = 2000
)

var (
	reOnceAt  = regexp.MustCompile(`Once at (\d{1,2}):(\d{2}) ?([AP]M)`)
	reHuman   = regexp.MustCompile(`^Scheduled (?:recurring job|one-shot task) [A-Za-z0-9_-]+ \(([^)]*)\)`)
	reLinePat = regexp.MustCompile(`next run [A-Z][a-z]{2} \d{1,2} \d{1,2}:\d{2}[ap]m: ?(.*)$`)
)

func capText(s string) string {
	if len(s) > schedPromptCap {
		return s[:schedPromptCap]
	}
	return s
}

func humanOf(text string) string {
	if m := reHuman.FindStringSubmatch(text); m != nil {
		return m[1]
	}
	return ""
}

// promptOfLine is the prompt at the end of a CronList line.
func promptOfLine(rest string) string {
	if m := reLinePat.FindStringSubmatch(rest); m != nil {
		return capText(strings.TrimSpace(m[1]))
	}
	return ""
}

// parseOnceAt reads "Once at 12:22 AM": the next time the clock shows it.
func parseOnceAt(text string, now time.Time) (time.Time, bool) {
	m := reOnceAt.FindStringSubmatch(text)
	if m == nil {
		return time.Time{}, false
	}
	h, _ := strconv.Atoi(m[1])
	min, _ := strconv.Atoi(m[2])
	if h < 1 || h > 12 || min > 59 {
		return time.Time{}, false
	}
	h %= 12
	if m[3] == "PM" {
		h += 12
	}
	t := time.Date(now.Year(), now.Month(), now.Day(), h, min, 0, 0, now.Location())
	if t.Before(now.Add(-time.Hour)) {
		t = t.AddDate(0, 0, 1)
	}
	return t, true
}

// ---- cron expressions --------------------------------------------------------

type cronField struct {
	any  bool
	vals [64]bool
}

func (f cronField) has(v int) bool { return f.any || f.vals[v] }

// parseCronField reads one of the five fields: *, N, a-b, */n, a-b/n, lists.
func parseCronField(s string, lo, hi int, names map[string]int) (cronField, bool) {
	var f cronField
	if s == "*" {
		f.any = true
		return f, true
	}
	for _, part := range strings.Split(s, ",") {
		step := 1
		if i := strings.IndexByte(part, '/'); i >= 0 {
			n, err := strconv.Atoi(part[i+1:])
			if err != nil || n < 1 {
				return f, false
			}
			step, part = n, part[:i]
		}
		a, b := lo, hi
		if part != "*" {
			rng := strings.SplitN(part, "-", 2)
			var ok bool
			if a, ok = cronNum(rng[0], names); !ok {
				return f, false
			}
			b = a
			if len(rng) == 2 {
				if b, ok = cronNum(rng[1], names); !ok {
					return f, false
				}
			} else if step > 1 {
				b = hi
			}
		}
		if a < lo || b > hi || a > b {
			return f, false
		}
		for v := a; v <= b; v += step {
			f.vals[v] = true
		}
	}
	return f, true
}

func cronNum(s string, names map[string]int) (int, bool) {
	if n, err := strconv.Atoi(s); err == nil {
		return n, true
	}
	n, ok := names[strings.ToLower(s)]
	return n, ok
}

var (
	cronMonths = map[string]int{"jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
		"jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12}
	cronDays = map[string]int{"sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6}
)

// cronNext is the first minute after `after` that the five-field expression
// (minute hour day-of-month month day-of-week, the host's local time) names.
func cronNext(expr string, after time.Time) (time.Time, bool) {
	fs := strings.Fields(expr)
	if len(fs) != 5 {
		return time.Time{}, false
	}
	var f [5]cronField
	bounds := [5][2]int{{0, 59}, {0, 23}, {1, 31}, {1, 12}, {0, 7}}
	for i := range f {
		var names map[string]int
		switch i {
		case 3:
			names = cronMonths
		case 4:
			names = cronDays
		}
		var ok bool
		if f[i], ok = parseCronField(fs[i], bounds[i][0], bounds[i][1], names); !ok {
			return time.Time{}, false
		}
	}
	if f[4].vals[7] { // 7 is Sunday too
		f[4].vals[0] = true
	}
	domAny, dowAny := fs[2] == "*", fs[4] == "*"
	t := after.Truncate(time.Minute).Add(time.Minute)
	limit := after.AddDate(1, 0, 1)
	for t.Before(limit) {
		if !f[3].has(int(t.Month())) {
			t = time.Date(t.Year(), t.Month()+1, 1, 0, 0, 0, 0, t.Location())
			continue
		}
		dom, dow := f[2].has(t.Day()), f[4].has(int(t.Weekday()))
		day := dom && dow
		if !domAny && !dowAny {
			day = dom || dow
		}
		if !day {
			t = time.Date(t.Year(), t.Month(), t.Day()+1, 0, 0, 0, 0, t.Location())
			continue
		}
		if !f[1].has(t.Hour()) {
			t = time.Date(t.Year(), t.Month(), t.Day(), t.Hour()+1, 0, 0, 0, t.Location())
			continue
		}
		if !f[0].has(t.Minute()) {
			t = t.Add(time.Minute)
			continue
		}
		return t, true
	}
	return time.Time{}, false
}

// ---- fires -------------------------------------------------------------------

// schedRun is one fire of a job: when, which turn it began (seq of its first
// event in the relay's log, uuid of its prompt line in the transcript).
type schedRun struct {
	At   int64  `json:"at"`
	Seq  uint64 `json:"seq"`
	UUID string `json:"uuid,omitempty"`
	Job  string `json:"job,omitempty"` // only on a run no job is known for
	// How the turn went: the first line or so of its answer, and whether it
	// failed. Both empty from a relay that did not record them.
	Result string `json:"result,omitempty"`
	Failed bool   `json:"failed,omitempty"`
}

type schedFire struct {
	at     time.Time
	seq    uint64
	ended  bool // its turn's result has been seen
	result string
	failed bool
}

// turnResult reads a `result` event: the answer of the turn a fire began, which
// comes between the fire's "started" and its "completed".
func (c *sched) turnResult(line []byte) {
	if len(c.fires) == 0 {
		return
	}
	var ev struct {
		Type, Subtype, Result string
		IsError               bool `json:"is_error"`
	}
	if json.Unmarshal(line, &ev) != nil || ev.Type != "result" {
		return
	}
	for id, f := range c.fires {
		if !f.ended {
			f.ended, f.result, f.failed = true, peerPreview(ev.Result), ev.IsError || ev.Subtype != "success"
			c.fires[id] = f
		}
	}
}

// lifecycle reads a system/command_lifecycle line. A fire starts with a state
// "started" carrying wakeup_source and ends with "completed"; read is asked
// for then, for the transcript's prompt lines after the offset the relay has
// consumed up to.
func (c *sched) lifecycle(line []byte, now time.Time, seq uint64, read func(off int64) []metaLine) {
	if !bytes.Contains(line, []byte("command_lifecycle")) {
		return
	}
	var ev struct {
		Type, Subtype, State string
		CommandUUID          string `json:"command_uuid"`
		WakeupSource         string `json:"wakeup_source"`
	}
	if json.Unmarshal(line, &ev) != nil || ev.Type != "system" || ev.Subtype != "command_lifecycle" {
		return
	}
	switch ev.State {
	case "started":
		if ev.WakeupSource == "" || ev.CommandUUID == "" {
			return
		}
		if c.fires == nil {
			c.fires = map[string]schedFire{}
		}
		if len(c.fires) < 64 {
			c.fires[ev.CommandUUID] = schedFire{at: now, seq: seq}
		}
	case "completed", "failed", "cancelled":
		f, ok := c.fires[ev.CommandUUID]
		if !ok {
			return
		}
		delete(c.fires, ev.CommandUUID)
		f.failed = f.failed || ev.State != "completed"
		var lines []metaLine
		if read != nil {
			lines = read(c.metaOff)
		}
		c.fired(f, lines)
	}
}

// fired puts a run on the job whose prompt it ran. Claude runs one scheduled
// turn at a time and writes each one's prompt to the transcript as it takes
// it, so the fires and those lines come in the same order: the first line,
// after the ones already consumed, that a live job's prompt matches is this
// fire's (a relay that is slow to read the stream still pairs them right).
// Of several jobs with that prompt, the one due first.
func (c *sched) fired(f schedFire, lines []metaLine) {
	run := schedRun{At: f.at.UnixMilli(), Seq: f.seq, Result: f.result, Failed: f.failed}
	var hit *schedJob
	for _, l := range lines {
		for _, j := range c.jobs {
			if l.text == "" || j.prompt != l.text {
				continue
			}
			if hit == nil || (!j.next.IsZero() && (hit.next.IsZero() || j.next.Before(hit.next))) {
				hit = j
			}
		}
		if hit != nil {
			run.UUID = l.uuid
			c.metaOff = l.end
			break
		}
	}
	c.ver++
	if hit == nil {
		c.orphans = append(c.orphans, run)
		if len(c.orphans) > schedRunCap {
			c.orphans = c.orphans[len(c.orphans)-schedRunCap:]
		}
		return
	}
	hit.runs = append(hit.runs, run)
	if len(hit.runs) > schedRunCap {
		hit.runs = hit.runs[len(hit.runs)-schedRunCap:]
	}
	if !hit.recurring {
		// a one-shot job fires once and is deleted by claude
		c.retire(hit.id, hit, "fired", "it ran")
		return
	}
	if t, ok := cronNext(hit.pattern, f.at); ok {
		hit.next = t
	} else {
		hit.next = time.Time{}
	}
}

// ---- what a device sees ------------------------------------------------------

type schedJobView struct {
	ID        string     `json:"id"`
	Kind      string     `json:"kind"`
	Recurring bool       `json:"recurring"`
	Pattern   string     `json:"pattern,omitempty"`
	Human     string     `json:"human,omitempty"`
	Prompt    string     `json:"prompt,omitempty"`
	Created   int64      `json:"created"`
	Next      int64      `json:"next,omitempty"`
	State     string     `json:"state"`
	Reason    string     `json:"reason,omitempty"`
	Runs      []schedRun `json:"runs"`
}

type schedSnapshot struct {
	Jobs    []schedJobView `json:"jobs"`
	Past    []schedJobView `json:"past"`
	Orphans []schedRun     `json:"unmatched_runs,omitempty"`
}

func viewOf(j *schedJob) schedJobView {
	v := schedJobView{ID: j.id, Kind: j.kind, Recurring: j.recurring, Pattern: j.pattern, Human: j.human,
		Prompt: j.prompt, State: j.state, Reason: j.reason, Runs: append([]schedRun{}, j.runs...)}
	if !j.created.IsZero() {
		v.Created = j.created.UnixMilli()
	}
	if !j.next.IsZero() {
		v.Next = j.next.UnixMilli()
	}
	return v
}

// snapshot is every live job (soonest first) and the history; the live ones
// are those still counted at now.
func (c *sched) snapshot(now time.Time) schedSnapshot {
	c.active(now)
	s := schedSnapshot{Jobs: []schedJobView{}, Past: []schedJobView{}, Orphans: c.orphans}
	for _, j := range c.jobs {
		s.Jobs = append(s.Jobs, viewOf(j))
	}
	sortJobViews(s.Jobs)
	for _, j := range c.past {
		s.Past = append(s.Past, viewOf(j))
	}
	return s
}

func sortJobViews(v []schedJobView) {
	for i := 1; i < len(v); i++ {
		for k := i; k > 0 && less(v[k], v[k-1]); k-- {
			v[k], v[k-1] = v[k-1], v[k]
		}
	}
}

func less(a, b schedJobView) bool {
	if (a.Next == 0) != (b.Next == 0) {
		return a.Next != 0
	}
	if a.Next != b.Next {
		return a.Next < b.Next
	}
	return a.ID < b.ID
}

// ---- the transcript ----------------------------------------------------------

// metaLine is a user line of the transcript marked isMeta (what a scheduled
// job's fire is recorded as), with the offset just after it.
type metaLine struct {
	text, uuid string
	end        int64
}

const metaScanMax = 1 << 20

// transcriptSize is the size of a session's transcript, 0 when it has none.
func transcriptSize(session string) int64 {
	if path := findTranscriptBySession(session); path != "" {
		if st, err := os.Stat(path); err == nil {
			return st.Size()
		}
	}
	return 0
}

// metaLinesAfter reads the isMeta user lines written after byte offset off
// (a whole line each: one still being written is left for next time), at most
// a mebibyte of the file at a time.
func metaLinesAfter(session string, off int64) []metaLine {
	path := findTranscriptBySession(session)
	if path == "" {
		return nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil
	}
	if off < 0 || off > st.Size() {
		off = 0 // the file is not the one the offset was of
	}
	buf := make([]byte, 0, 64<<10)
	chunk := make([]byte, 64<<10)
	pos := off
	for pos < st.Size() && int64(len(buf)) < metaScanMax {
		n, err := f.ReadAt(chunk, pos)
		buf = append(buf, chunk[:n]...)
		pos += int64(n)
		if err != nil {
			break
		}
	}
	var out []metaLine
	at := off
	for {
		i := bytes.IndexByte(buf, '\n')
		if i < 0 {
			break
		}
		l := buf[:i]
		buf = buf[i+1:]
		at += int64(i) + 1
		if !bytes.Contains(l, []byte(`"isMeta"`)) {
			continue
		}
		var ev struct {
			Type    string `json:"type"`
			IsMeta  bool   `json:"isMeta"`
			UUID    string `json:"uuid"`
			Message struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(l, &ev) != nil || ev.Type != "user" || !ev.IsMeta {
			continue
		}
		var text string
		if json.Unmarshal(ev.Message.Content, &text) == nil {
			out = append(out, metaLine{text: capText(text), uuid: ev.UUID, end: at})
		}
	}
	return out
}

// schedFile is where the relay keeps the snapshot, for `schedules` and for the
// history to outlive the relay.
const schedFile = "schedules.json"

// load takes the history of an earlier relay: its jobs ended with claude.
func (c *sched) load(raw []byte) {
	var snap schedSnapshot
	if json.Unmarshal(raw, &snap) != nil {
		return
	}
	for _, v := range append(snap.Past, snap.Jobs...) {
		j := &schedJob{id: v.ID, kind: v.Kind, recurring: v.Recurring, pattern: v.Pattern, human: v.Human,
			prompt: v.Prompt, state: v.State, reason: v.Reason, runs: v.Runs}
		if v.Created > 0 {
			j.created = time.UnixMilli(v.Created)
		}
		if v.Next > 0 {
			j.next = time.UnixMilli(v.Next)
		}
		if j.state == "active" {
			j.state, j.reason = "ended", "the agent was restarted"
		}
		c.past = append(c.past, j)
	}
	if len(c.past) > schedPastCap {
		c.past = c.past[len(c.past)-schedPastCap:]
	}
	c.orphans = snap.Orphans
}

// cmdSchedules prints an agent's scheduled jobs, their runs and the history
// as the relay last wrote them: {"jobs":[…],"past":[…]}. next is unix ms;
// a job whose next run has passed is waiting for its turn.
func cmdSchedules(args []string) int {
	fs := newFlags("schedules")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "schedules: %v", err)
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "schedules: --ws and --tab required")
	}
	b, err := readFileRetry(filepath.Join(agentDir(*ws, *tab), schedFile))
	if err != nil {
		return printJSON(schedSnapshot{Jobs: []schedJobView{}, Past: []schedJobView{}})
	}
	os.Stdout.Write(b)
	return 0
}
