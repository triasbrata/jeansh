//go:build !windows

package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// jobRig is a rig whose claude keeps its task files under the test's own HOME,
// and whose relay is quick to say what it finds.
func jobRig(t *testing.T, extra ...string) *rig {
	t.Helper()
	tmp := t.TempDir()
	r := newRig(t, append([]string{"CLAUDE_CODE_TMPDIR=" + tmp, "JEANSH_AGENT_JOB_GRACE=700ms"}, extra...)...)
	// Whatever a failed test leaves running is stopped with the rig.
	t.Cleanup(func() {
		m, _ := filepath.Glob(filepath.Join(tmp, "claude-*", "*", "*", jobsDirName, "*"))
		for _, dir := range m {
			jobRequest(dir, "stop")
		}
		for _, dir := range m {
			for i := 0; i < 80 && jobHeld(dir); i++ {
				time.Sleep(50 * time.Millisecond)
			}
		}
	})
	return r
}

type jobRowT struct {
	ID, Command, State, Log, By string
	Pid                         int
	Exit                        *int
}

func (r *rig) jobList(ws, tab string) []jobRowT {
	out, code := r.run(nil, "jobs", "list", "--ws", ws, "--tab", tab)
	if code != 0 {
		r.t.Fatalf("jobs list: %d %s", code, out)
	}
	var l struct{ Jobs []jobRowT }
	if err := json.Unmarshal([]byte(out), &l); err != nil {
		r.t.Fatalf("jobs list: %q", out)
	}
	return l.Jobs
}

// theJob waits for the one job of the agent to be running.
func (r *rig) theJob(ws, tab string) jobRowT {
	r.t.Helper()
	var j jobRowT
	waitFor(r.t, "a running job", 15*time.Second, func() bool {
		l := r.jobList(ws, tab)
		if len(l) == 1 && l[0].State == "running" {
			j = l[0]
			return true
		}
		return false
	})
	return j
}

// told are the messages the relay gave claude of its own.
func (a *attached) told() []string {
	var out []string
	for _, e := range a.snapshot() {
		if e.typ() == "relay:user" && e.Ev["by"] == "jeansh" {
			m, _ := e.Ev["message"].(map[string]any)
			msg, _ := m["message"].(map[string]any)
			s, _ := msg["content"].(string)
			out = append(out, s)
		}
	}
	return out
}

// heard counts the lines claude itself recorded that hold s.
func (r *rig) heard(sid, s string) int { return strings.Count(r.memory(sid), s) }

func startedJob(a *attached) {
	a.mustWait("job started", resultText("started j"))
}

// The matrix: claude kept or killed and resumed, and the job ending by itself
// or stopped with `jobs stop`. Claude is told exactly once either way: by
// claude itself when it lived on, by the relay when it did not.
func TestJobsMatrix(t *testing.T) {
	for _, killed := range []bool{false, true} {
		for _, stopped := range []bool{false, true} {
			name := map[bool]string{false: "kept", true: "killed-resumed"}[killed] + "/" +
				map[bool]string{false: "finishes", true: "stopped"}[stopped]
			t.Run(name, func(t *testing.T) {
				t.Parallel()
				r := jobRig(t)
				sid := r.start("w", "t")
				a := r.attach("A")
				ms := "4000"
				if stopped {
					ms = "60000"
				}
				a.user("JOB " + ms + " build 3")
				startedJob(a)
				j := r.theJob("w", "t")
				if !strings.Contains(j.Command, "echo build start") || j.Pid == 0 {
					t.Fatalf("job %+v", j)
				}
				if killed {
					pid := r.claudePid("w", "t")
					killPid(pid)
					a.mustWait("claude gone", relayIs("exited"))
					time.Sleep(time.Second) // past the grace a lone shim gets
					if !pidAlive(j.Pid) || r.theJob("w", "t").ID != j.ID {
						t.Fatal("the job went with claude")
					}
					if got := r.start("w", "t", "--resume", sid); got != sid {
						t.Fatalf("resumed %s, want %s", got, sid)
					}
					a = r.attach("B")
					waitFor(t, "the note", 10*time.Second, func() bool {
						b, _ := os.ReadFile(filepath.Join(r.state, "note.log"))
						return strings.Contains(string(b), "job "+j.ID+" (pid "+strconv.Itoa(j.Pid)+")")
					})
				}
				if stopped {
					out, code := r.run(nil, "jobs", "stop", "--ws", "w", "--tab", "t", "--id", j.ID)
					if code != 0 || !strings.Contains(out, `"stopped":true`) {
						t.Fatalf("stop: %d %s", code, out)
					}
					waitFor(t, "the command gone", 10*time.Second, func() bool { return !pidAlive(j.Pid) })
				}
				exit := 3
				if stopped {
					exit = 143
				}
				if killed {
					how := "finished"
					if stopped {
						how = "was stopped by the user"
					}
					want := fmt.Sprintf("[jeansh] job %s %s, exit %d, log %s%s", j.ID, how, exit, j.Log, relayNote)
					a.mustWait("told", resultText("echo: [jeansh] job "+j.ID))
					time.Sleep(time.Second)
					if got := a.told(); len(got) != 1 || got[0] != want {
						t.Errorf("told %q, want one %q", got, want)
					}
					if n := r.heard(sid, "[jeansh] job"); n != 1 {
						t.Errorf("claude heard of it %d times", n)
					}
				} else {
					a.mustWait("claude says so itself", resultText(fmt.Sprintf("job done: build exit %d", exit)))
					time.Sleep(time.Second)
					if got := a.told(); len(got) != 0 || r.heard(sid, "[jeansh]") != 0 {
						t.Errorf("the relay told claude too: %q", got)
					}
				}
				waitFor(t, "no job left", 5*time.Second, func() bool { return len(r.jobList("w", "t")) == 0 })
				log, _ := os.ReadFile(j.Log)
				if !strings.Contains(string(log), "build start") || strings.Contains(string(log), "build end") == stopped {
					t.Errorf("log %q", log)
				}
			})
		}
	}
}

// The agent sleeps while the job runs; the job ends; it wakes with the message
// and takes exactly one turn about it.
func TestJobEndingWakesASleepingAgent(t *testing.T) {
	r := jobRig(t)
	// The idle time is set once the job runs, so no sleep can come before it.
	sid := r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("JOB 6000 build 0")
	startedJob(a)
	j := r.theJob("w", "t")
	cpid := r.claudePid("w", "t")
	r.setIdle("w", "t", "400ms")
	a.mustWait("sleeps with the job running", relayIs("sleeping"))
	waitFor(t, "claude gone", 5*time.Second, func() bool { return !pidAlive(cpid) })
	time.Sleep(1200 * time.Millisecond)
	if !pidAlive(j.Pid) || r.jobList("w", "t")[0].State != "running" {
		t.Fatal("sleeping ended the job")
	}
	if len(a.told()) != 0 || a.count(relayIs("waking")) != 0 {
		t.Fatal("woke before the job ended")
	}
	out, _ := r.run(nil, "list")
	if !strings.Contains(out, `"jobs":1`) || !strings.Contains(out, `"state":"sleeping"`) {
		t.Errorf("list %s", out)
	}
	a.mustWait("told", resultText("echo: [jeansh] job "+j.ID+" finished, exit 0"))
	// It sleeps again, and nothing wakes it a second time.
	waitFor(t, "asleep again", 10*time.Second, func() bool { return a.count(relayIs("sleeping")) == 2 })
	time.Sleep(time.Second)
	if got := a.told(); len(got) != 1 {
		t.Errorf("told %q", got)
	}
	if n := a.count(relayIs("waking")); n != 1 {
		t.Errorf("woke %d times", n)
	}
	turns := a.count(func(e env) bool { return e.typ() == "result" })
	if turns != 2 || r.heard(sid, "[jeansh]") != 1 {
		t.Errorf("%d turns (want the start and one wake), heard %d", turns, r.heard(sid, "[jeansh]"))
	}
}

// A relay that left and was started again still says how the job ended.
func TestJobsOutliveTheRelay(t *testing.T) {
	r := jobRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("JOB 5000 build 0")
	startedJob(a)
	j := r.theJob("w", "t")
	m, _ := readMetaFor(r, "w", "t")
	killPid(m.Pid)
	killPid(m.ClaudePid)
	waitFor(t, "relay gone", 10*time.Second, func() bool { return !r.alive("w", "t") })
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	b.mustWait("told", resultText("echo: [jeansh] job "+j.ID+" finished, exit 0"))
}

// Claude stopping its own task (TaskStop, a timeout) still stops it.
func TestClaudeStoppingATaskStopsTheJob(t *testing.T) {
	r := jobRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("JOB 60000 loop")
	startedJob(a)
	j := r.theJob("w", "t")
	a.send(ctl("s1", "stop_task", map[string]any{"task_id": j.ID}))
	a.mustWait("answered", respondedTo("s1", "success"))
	waitFor(t, "the command gone", 10*time.Second, func() bool { return !pidAlive(j.Pid) })
	waitFor(t, "no job left", 5*time.Second, func() bool { return len(r.jobList("w", "t")) == 0 })
	time.Sleep(time.Second)
	if len(a.told()) != 0 {
		t.Errorf("told %q", a.told())
	}
}

// Closing the agent for good stops its jobs.
func TestStopStopsTheJobs(t *testing.T) {
	r := jobRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("JOB 60000 loop")
	startedJob(a)
	j := r.theJob("w", "t")
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "the command gone", 10*time.Second, func() bool { return !pidAlive(j.Pid) })
}

// A restart still waits for a background job: only sleeping does not.
func TestRestartStillWaitsForAJob(t *testing.T) {
	r := jobRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("JOB 2500 build")
	startedJob(a)
	r.theJob("w", "t")
	a.send(map[string]any{"type": "jeansh_restart", "permission_mode": "plan"})
	a.mustWait("deferred", relayIs("restart_deferred"))
	if a.count(relayIs("restarted")) != 0 {
		t.Fatal("restarted under the job")
	}
	a.mustWait("then restarts", relayIs("restarted"))
}

// The prefix not applying is said, and the task holds the agent as before.
func TestBackgroundTaskWithNoJobIsSaidSo(t *testing.T) {
	r := jobRig(t, "JEANSH_AGENT_UNWRAPPED_AFTER=300ms")
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	// BG is a task the fake runs with no shell at all.
	a.user("BG 3 inner")
	a.mustWait("said", func(e env) bool {
		if e.typ() != "relay:jobs" {
			return false
		}
		l, _ := e.Ev["jobs"].([]any)
		if len(l) != 1 {
			return false
		}
		row, _ := l[0].(map[string]any)
		return row["state"] == "unwrapped"
	})
	r.setIdle("w", "t", "400ms")
	time.Sleep(time.Second) // past the idle time, the task still running
	if a.count(relayIs("sleeping")) != 0 || r.agentState("w", "t") != "running" {
		t.Error("slept over a task claude runs itself")
	}
}

// A foreground command goes through unchanged: its output and its exit code
// reach claude, and nothing is left.
func TestForegroundCommandThroughThePrefix(t *testing.T) {
	r := jobRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("FG 100 quick 7")
	a.mustWait("ran", resultText("ran quick exit 7: quick start quick end"))
	var left []string
	for _, e := range r.env {
		if v, ok := strings.CutPrefix(e, "CLAUDE_CODE_TMPDIR="); ok {
			left, _ = filepath.Glob(filepath.Join(v, "claude-*", "*", sid, jobsDirName, "*"))
		}
	}
	if len(left) != 0 || len(a.told()) != 0 {
		t.Errorf("left %v, told %v", left, a.told())
	}
}

// A wakeup claude had pending when it went is sent by the relay, once.
func TestWakeupOfAKilledClaudeIsSent(t *testing.T) {
	r := jobRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("WAKE 5")
	a.mustWait("scheduled", resultText("wakeup in 5"))
	killPid(r.claudePid("w", "t"))
	a.mustWait("claude gone", relayIs("exited"))
	if m := r.meta(); !m.Exited {
		t.Errorf("claude said gone before meta says so")
	}
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	b.mustWait("sent", resultText("echo: "+wakeupDue+relayNote+"\nwake"))
	time.Sleep(time.Second)
	if got := b.told(); len(got) != 1 || got[0] != wakeupDue+relayNote+"\nwake" {
		t.Errorf("told %q", got)
	}
}

// A claude that lived on fires its own wakeup: the relay says nothing.
func TestWakeupOfALiveClaudeIsItsOwn(t *testing.T) {
	r := jobRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("WAKE 1")
	a.mustWait("scheduled", resultText("wakeup in 1"))
	time.Sleep(3 * time.Second)
	if got := a.told(); len(got) != 0 {
		t.Errorf("told %q", got)
	}
}

// A newer claude on the host is reported, and nothing is restarted for it at
// once (claude_reload_test.go for what follows).
func TestInstalledClaudeIsReported(t *testing.T) {
	v := filepath.Join(t.TempDir(), "version")
	os.WriteFile(v, []byte("1.0.0 (fake)"), 0o600)
	r := jobRig(t, "FAKE_CLAUDE_VERSION_FILE="+v, "JEANSH_AGENT_VERSION_CHECK=300ms")
	r.start("w", "t")
	a := r.attach("A")
	cpid := r.claudePid("w", "t")
	time.Sleep(800 * time.Millisecond)
	if a.count(relayIs("claude_update")) != 0 {
		t.Fatal("said a newer one with none")
	}
	os.WriteFile(v, []byte("2.0.0 (fake)"), 0o600)
	e := a.mustWait("said", relayIs("claude_update"))
	if e.Ev["running"] != "1.0.0 (fake)" || e.Ev["installed"] != "2.0.0 (fake)" {
		t.Errorf("%v", e.Ev)
	}
	time.Sleep(800 * time.Millisecond)
	if a.count(relayIs("claude_update")) != 1 || r.claudePid("w", "t") != cpid {
		t.Error("said twice, or restarted")
	}
	if out, _ := r.run(nil, "list"); !strings.Contains(out, `"claude_installed":"2.0.0 (fake)"`) {
		t.Errorf("list %s", out)
	}
}

// Each line the relay says to claude as the user ends by saying it is not the
// user's, two jobs ending together make two lines of one message, and such a
// message, in the old shape too, is nobody's prompt.
func TestRelayLines(t *testing.T) {
	zero, three := 0, 3
	var lines []string
	for _, c := range []struct {
		j    jobState
		want string
	}{
		{jobState{jobMeta: jobMeta{ID: "a1"}, RC: &zero, Log: "/tmp/a b/a1.output"},
			"[jeansh] job a1 finished, exit 0, log /tmp/a b/a1.output"},
		{jobState{jobMeta: jobMeta{ID: "a2"}, RC: &three, StoppedBy: "user", Log: `C:\t\a2.output`},
			`[jeansh] job a2 was stopped by the user, exit 3, log C:\t\a2.output`},
		{jobState{jobMeta: jobMeta{ID: "a3"}, Log: "/tmp/a3.output"},
			"[jeansh] job a3 ended without a result, log /tmp/a3.output"},
	} {
		got := jobNews(c.j)
		if got != c.want+relayNote {
			t.Errorf("told %q", got)
		}
		lines = append(lines, got, c.want) // the old shape too
	}
	lines = append(lines, wakeupDue, wakeupDue+relayNote)
	said := func(content any) string {
		raw, _ := json.Marshal(content)
		l := tline{Type: "user"}
		l.Message.Content = raw
		return typedPrompt(&l)
	}
	// Each line alone, the job and wakeup lines joined, and a held wakeup's
	// line with its prompt under it.
	for _, text := range append(lines, strings.Join(lines, "\n"), wakeupDue+relayNote+"\ncheck the deploy\nand say") {
		if !relaySaid(text) || said(text) != "" || said([]any{map[string]any{"type": "text", "text": text}}) != "" {
			t.Errorf("taken for the user's: %q", text)
		}
	}
	for _, text := range []string{
		"why does it say [jeansh] job a1 finished, exit 0, log /x ?",
		"[jeansh] is this you?",
		"[jeansh] job a1 finished",
		lines[0] + "\nwhat does this mean?",
		// Only the wakeup's line, as it is sent now, has words under it.
		wakeupDue + "\nwhat does this mean?",
	} {
		if relaySaid(text) || said(text) != text {
			t.Errorf("not taken for the user's: %q, prompt %q", text, said(text))
		}
	}

	tmp := t.TempDir()
	var refs []*jobRef
	for _, id := range []string{"a1", "a2"} {
		dir := filepath.Join(tmp, shimSession, jobsDirName, id)
		os.MkdirAll(dir, 0o700)
		os.WriteFile(filepath.Join(dir, "meta"), []byte(`{"claude":41}`), 0o600)
		os.WriteFile(filepath.Join(dir, "rc"), []byte("0\n"), 0o600)
		refs = append(refs, &jobRef{ID: id, Dir: dir, Claude: 41, wrapped: true})
	}
	s := &server{dir: tmp, meta: &meta{SessionID: shimSession, ClaudePid: 42}, maxLog: defaultLogMax,
		state: "running", childAlive: true, jobs: refs}
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	defer s.logF.Close()
	var line tline
	if err := json.Unmarshal(s.jobsSyncLocked(), &line); err != nil {
		t.Fatal(err)
	}
	var text string
	json.Unmarshal(line.Message.Content, &text)
	got := strings.Split(text, "\n")
	if len(got) != 2 || !strings.HasPrefix(got[0], "[jeansh] job a1 finished, exit 0, log ") ||
		!strings.HasPrefix(got[1], "[jeansh] job a2 ") || !strings.HasSuffix(got[0], relayNote) ||
		!strings.HasSuffix(got[1], relayNote) || !relaySaid(text) {
		t.Errorf("told %q", text)
	}
}

// A held wakeup's prompt goes under the wakeup's line, but for a slash command,
// which claude expands only at the start of a message.
func TestHeldWakeupGoesUnderItsLine(t *testing.T) {
	line := wakeupDue + relayNote
	for prompt, want := range map[string]string{
		"check the deploy":            line + "\ncheck the deploy",
		"/loop check the deploy":      "/loop check the deploy",
		"<<autonomous-loop-dynamic>>": line,
		"":                            line,
	} {
		s := &server{dir: t.TempDir(), meta: &meta{}, maxLog: defaultLogMax, state: "running",
			childAlive: true, held: &heldWakeup{Due: 1, Prompt: prompt}}
		if err := s.openLog(); err != nil {
			t.Fatal(err)
		}
		var l tline
		err := json.Unmarshal(s.wakeupSyncLocked(), &l)
		s.logF.Close()
		var got string
		json.Unmarshal(l.Message.Content, &got)
		if err != nil || got != want {
			t.Errorf("%q: sent %q, want %q (%v)", prompt, got, want, err)
		}
	}
}

// The relay keeps quiet while the claude that started a job can still say how
// it ended, and speaks once it cannot. The window is a moment wide with real
// processes, so it is held open here.
func TestJobsSyncTellsOnlyWhenItsClaudeIsGone(t *testing.T) {
	tmp := t.TempDir()
	dir := filepath.Join(tmp, shimSession, jobsDirName, "a1")
	os.MkdirAll(dir, 0o700)
	os.WriteFile(filepath.Join(dir, "meta"), []byte(`{"id":"a1","claude":41}`), 0o600)
	os.WriteFile(filepath.Join(dir, "rc"), []byte("0\n"), 0o600)
	s := &server{dir: tmp, meta: &meta{SessionID: shimSession, ClaudePid: 41}, maxLog: defaultLogMax,
		state: "running", childAlive: true, jobs: []*jobRef{{ID: "a1", Dir: dir, Claude: 41, wrapped: true}}}
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	defer s.logF.Close()
	if l := s.jobsSyncLocked(); l != nil || len(s.jobs) != 1 {
		t.Fatalf("told a claude that knows: %s", l)
	}
	s.meta.ClaudePid = 42
	if l := s.jobsSyncLocked(); !strings.Contains(string(l), "[jeansh] job a1 finished, exit 0, log ") || len(s.jobs) != 0 {
		t.Fatalf("not told: %q, %d left", l, len(s.jobs))
	}
	if l := s.jobsSyncLocked(); l != nil {
		t.Fatalf("told twice: %s", l)
	}
}

// ---- the shim by itself ------------------------------------------------------

// shim runs `_sh line` with stdout the output file of a task of session, as
// Claude Code gives it.
func shim(t *testing.T, line, session, of string, env ...string) (out, folder string, code int) {
	t.Helper()
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	tasks := filepath.Join(tmp, "claude-1", "-p", session, "tasks")
	os.MkdirAll(tasks, 0o700)
	f, err := os.OpenFile(filepath.Join(tasks, "a1.output"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	cmd := exec.Command(agentBin, "_sh", line)
	cmd.Env = append([]string{"PATH=/usr/bin:/bin", "HOME=" + tmp, "JEANSH_AGENT_SESSION=" + of,
		"CLAUDE_PID=" + strconv.Itoa(os.Getpid())}, env...)
	cmd.Stdout, cmd.Stderr = f, f
	err = cmd.Run()
	if ee, ok := err.(*exec.ExitError); ok {
		code = ee.ExitCode()
	} else if err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(f.Name())
	return string(b), filepath.Join(tmp, "claude-1", "-p", session, jobsDirName), code
}

const shimSession = "11111111-2222-4333-8444-555555555555"

func bashLine(cmd string) string {
	return "source /x/shell-snapshots/snapshot-bash-1.sh 2>/dev/null || true && eval " + shellQuote(cmd) +
		" < /dev/null && pwd -P >| /dev/null"
}

func TestShimRunsOnlyTheAgentsBashCallsAsJobs(t *testing.T) {
	// The command names its parent: a supervisor, or whoever ran the shim.
	line := bashLine(`ps -o command= -p $PPID; exit 5`)
	for _, c := range []struct {
		name, line, of string
		env            []string
		job            bool
	}{
		{"a Bash call", line, shimSession, nil, true},
		{"another session's claude", line, "99999999-2222-4333-8444-555555555555", nil, false},
		{"not the Bash tool", `ps -o command= -p $PPID; exit 5`, shimSession, nil, false},
		{"switched off", line, shimSession, []string{"JEANSH_AGENT_JOBS=off"}, false},
	} {
		out, folder, code := shim(t, c.line, shimSession, c.of, c.env...)
		_, err := os.Stat(folder)
		if code != 5 || strings.Contains(out, "_jobrun") != c.job || (err == nil) != c.job {
			t.Errorf("%s: code %d, folder %v, ran by %q", c.name, code, err == nil, out)
		}
	}
}

// The user's own shell prefix still wraps the command.
func TestShimKeepsTheUsersPrefix(t *testing.T) {
	p := filepath.Join(t.TempDir(), "my prefix.sh")
	os.WriteFile(p, []byte("#!/bin/sh\necho \"[$1]\"\nexec /bin/sh -c \"$2\"\n"), 0o700)
	out, _, _ := shim(t, "echo hi", shimSession, shimSession, "JEANSH_SHELL_PREFIX="+p+" -x")
	if out != "[-x]\nhi\n" {
		t.Errorf("%q", out)
	}
}

func TestToolCommandIsWhatTheModelWrote(t *testing.T) {
	line := `source /a/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true && setopt NO_EXTENDED_GLOB 2>/dev/null || true && eval 'echo '"'"'a b'"'"' && ls' < /dev/null && pwd -P >| /tmp/claude-1a2b-cwd`
	if got := toolCommand(line); got != "echo 'a b' && ls" {
		t.Errorf("%q", got)
	}
}

func TestJobsNeedsAPlainID(t *testing.T) {
	r := jobRig(t)
	r.start("w", "t")
	for _, id := range []string{"", "../x", "a/b", "nope"} {
		if out, code := r.run(nil, "jobs", "stop", "--ws", "w", "--tab", "t", "--id", id); code == 0 {
			t.Errorf("%q: %s", id, out)
		}
	}
}

// A newer helper waits for a running job: the reload comes after it ended and
// claude was told.
func TestReloadWaitsForAJob(t *testing.T) {
	r := jobRig(t, "JEANSH_AGENT_RELOAD_EVERY=200ms")
	r.bin = filepath.Join(r.home, "jeansh-agent")
	r.install("1.0.0")
	r.start("w", "t")
	a := r.attach("A")
	// It runs until stopped: the first build of 2.0.0 alone can take longer
	// than a job of a few seconds on a busy host.
	a.user("JOB 60000 slow")
	a.mustWait("turn over", isType("result"))
	j := r.theJob("w", "t")
	r.start("w", "clock")
	r.install("2.0.0")
	// An agent with no job takes the newer helper: the file is there to be
	// seen. Five more looks of the one with the job follow.
	waitFor(t, "the newer helper, with no job", 30*time.Second, func() bool {
		m, err := readMetaFor(r, "w", "clock")
		return err == nil && m.HelperVersion == "2.0.0"
	})
	time.Sleep(time.Second)
	if v := r.meta().HelperVersion; v != "1.0.0" {
		t.Fatalf("reloaded with a job running: %s", v)
	}
	if out, code := r.run(nil, "jobs", "stop", "--ws", "w", "--tab", "t", "--id", j.ID); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "the newer helper", 30*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
}

// A reload by hand keeps a job running, and has nothing to ask claude for.
func TestAReloadByHandKeepsTheJob(t *testing.T) {
	t.Parallel()
	r := jobRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("JOB 60000 loop")
	startedJob(a)
	j := r.theJob("w", "t")
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--reload"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	said := b.mustWait("reloaded", relayIs("claude_reloaded"))
	if said.Ev["version"] == "" {
		t.Errorf("%v", said.Ev)
	}
	time.Sleep(2 * time.Second)
	if !pidAlive(j.Pid) {
		t.Fatal("the job was stopped")
	}
	if b.count(relayIs("restore")) != 0 {
		t.Error("asked claude to start a job that runs")
	}
}

// A background job does not hold back a restart for a new claude: it runs on
// through it, and its end is told to the claude that came after.
func TestNewClaudeKeepsTheJobRunning(t *testing.T) {
	t.Parallel()
	v := filepath.Join(t.TempDir(), "version")
	os.WriteFile(v, []byte("1.0.0 (fake)"), 0o600)
	r := jobRig(t, "FAKE_CLAUDE_VERSION_FILE="+v, "JEANSH_AGENT_VERSION_CHECK=200ms", "JEANSH_AGENT_CLAUDE_SETTLE=400ms")
	r.start("w", "t")
	a := r.attach("A")
	a.user("JOB 8000 build 0")
	startedJob(a)
	j := r.theJob("w", "t")
	cpid := r.claudePid("w", "t")
	os.WriteFile(v, []byte("2.0.0 (fake)"), 0o600)
	a.mustWait("reloaded", reloadedFor("2.0.0 (fake)"))
	if r.claudePid("w", "t") == cpid {
		t.Fatal("same claude")
	}
	if !pidAlive(j.Pid) || r.theJob("w", "t").ID != j.ID {
		t.Fatal("the restart ended the job")
	}
	a.mustWait("told", resultText("echo: [jeansh] job "+j.ID+" finished, exit 0"))
}
