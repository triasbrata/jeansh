package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// Jobs: the Bash commands of an agent's claude, run so that they outlive it.
//
// Claude Code is given CLAUDE_CODE_SHELL_PREFIX, so each Bash call comes to
// `jeansh-agent _sh` (jobs_run_unix.go), which runs it under a supervisor of
// its own session. A claude that is closed to sleep or restarted takes its
// shim with it and not the command. Permission is decided by Claude Code on
// the command as the model wrote it, before the prefix is applied.
//
// A job is a folder beside claude's own task output, which is where a
// sandboxed command may write too:
//
//	<claude tmp>/claude-<uid>/<project>/<session>/tasks/<id>.output   the log
//	<claude tmp>/claude-<uid>/<project>/<session>/jeansh-jobs/<id>/
//	    meta     {id, command, pid, claude, started}
//	    lock     held by the supervisor while the command runs
//	    rc       the exit code, once it has ended
//	    stopped  who stopped it: claude or user
//	    stop     a request to stop it (only the supervisor signals its child)
//	    keep     the relay is closing claude on purpose: do not stop it
//
// Anything the user's commands can write, they can forge: what is read here is
// read as data, from regular files only and capped, a pid found in a file is
// never signalled, and a log is named by the folder, never by the file's word.

const (
	jobsDirName = "jeansh-jobs"
	jobFileMax  = 64 << 10
	jobCmdMax   = 2000
)

var (
	jobIDRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)
	// A Bash call's stdout: <root>/claude-<uid>/<project>/<session>/tasks/<id>.output
	jobLogRe = regexp.MustCompile(`[/\\]claude-[0-9]+[/\\][^/\\]+[/\\]([0-9a-fA-F-]{36})[/\\]tasks[/\\]([A-Za-z0-9_-]{1,64})\.output$`)
)

// jobMeta is what the supervisor writes about its command.
type jobMeta struct {
	ID      string `json:"id"`
	Command string `json:"command"`
	Pid     int    `json:"pid"`
	Claude  int    `json:"claude"`
	Started string `json:"started"`
}

// jobState is a job folder as it is now.
type jobState struct {
	jobMeta
	Dir       string
	Log       string
	Running   bool
	RC        *int // nil while running, or lost with no result
	StoppedBy string
}

// state is one word for the devices: running, finished, stopped, or lost (the
// supervisor went without a result, as after a reboot).
func (j jobState) state() string {
	switch {
	case j.Running:
		return "running"
	case j.StoppedBy != "":
		return "stopped"
	case j.RC != nil:
		return "finished"
	}
	return "lost"
}

// jobDirOf is the folder of the job whose log this is, "" for a path that is
// not a Bash call's output.
func jobDirOf(log string) (dir, id string) {
	m := jobLogRe.FindStringSubmatch(log)
	if m == nil {
		return "", ""
	}
	return filepath.Join(filepath.Dir(filepath.Dir(log)), jobsDirName, m[2]), m[2]
}

func jobLog(dir, id string) string {
	return filepath.Join(filepath.Dir(filepath.Dir(dir)), "tasks", id+".output")
}

// findJobDir is the folder of a session's job id, "" when there is none.
func findJobDir(session, id string) string {
	if !validSession(session) || !jobIDRe.MatchString(id) {
		return ""
	}
	for _, root := range taskRoots() {
		m, _ := filepath.Glob(filepath.Join(root, "claude-*", "*", session, jobsDirName, id))
		sort.Strings(m)
		for _, p := range m {
			if ownFolder(root, p) {
				return p
			}
		}
	}
	return ""
}

// sessionJobDirs are all the job folders of a session.
func sessionJobDirs(session string) []string {
	var out []string
	if !validSession(session) {
		return nil
	}
	for _, root := range taskRoots() {
		m, _ := filepath.Glob(filepath.Join(root, "claude-*", "*", session, jobsDirName, "*"))
		for _, p := range m {
			if jobIDRe.MatchString(filepath.Base(p)) && ownFolder(root, p) {
				out = append(out, p)
			}
		}
	}
	sort.Strings(out)
	return out
}

// ownFolder: a real folder under root, in this user's claude-<uid>, with no
// link on the way.
func ownFolder(root, p string) bool {
	rel, err := filepath.Rel(root, p)
	if err != nil {
		return false
	}
	uidDir := strings.SplitN(filepath.ToSlash(rel), "/", 2)[0]
	if uid := os.Getuid(); uid >= 0 && uidDir != "claude-"+strconv.Itoa(uid) {
		return false
	}
	st, err := os.Lstat(p)
	if err != nil || !st.IsDir() {
		return false
	}
	real, err := filepath.EvalSymlinks(p)
	return err == nil && real == p && strings.HasPrefix(real, root+string(filepath.Separator))
}

// jobFile reads one file of a job folder: a regular file, at most 64 KiB.
func jobFile(dir, name string) (string, bool) {
	p := filepath.Join(dir, name)
	if st, err := os.Lstat(p); err != nil || !st.Mode().IsRegular() {
		return "", false
	}
	f, err := os.Open(p)
	if err != nil {
		return "", false
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, jobFileMax))
	return string(b), err == nil
}

// jobHeld: the supervisor holds the job's lock, so the command runs. Unlike a
// pid this cannot be somebody else by now, and it needs no `ps`, which a
// sandbox forbids.
func jobHeld(dir string) bool {
	p := filepath.Join(dir, "lock")
	if st, err := os.Lstat(p); err != nil || !st.Mode().IsRegular() {
		return false
	}
	f, ok, err := lockFile(p, true)
	if err != nil {
		return false
	}
	if ok {
		f.Close()
		return false
	}
	return true
}

// readJob reads the job in dir; false when there is none (yet, or any more).
func readJob(dir string) (jobState, bool) {
	raw, ok := jobFile(dir, "meta")
	if !ok {
		return jobState{}, false
	}
	var m jobMeta
	if json.Unmarshal([]byte(raw), &m) != nil {
		return jobState{}, false
	}
	m.ID = filepath.Base(dir)
	m.Command = oneLine(m.Command, jobCmdMax)
	j := jobState{jobMeta: m, Dir: dir, Log: jobLog(dir, m.ID)}
	// The lock first: a supervisor writes rc before it lets go.
	j.Running = jobHeld(dir)
	if v, ok := jobFile(dir, "rc"); ok {
		if n, err := strconv.Atoi(strings.TrimSpace(v)); err == nil {
			j.RC, j.Running = &n, false
		}
	}
	if v, ok := jobFile(dir, "stopped"); ok {
		j.StoppedBy = oneLine(v, 16)
	}
	return j, true
}

// oneLine is s as one printable line of at most max bytes.
func oneLine(s string, max int) string {
	s = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\t' || r == '\r' {
			return ' '
		}
		if r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, strings.TrimSpace(s))
	if len(s) > max {
		for max > 0 && !utf8.RuneStart(s[max]) {
			max--
		}
		s = s[:max] + "…"
	}
	return s
}

// jobRequest asks something of a job's supervisor by creating a file; O_EXCL,
// so a link somebody planted there is not followed.
func jobRequest(dir, name string) error {
	f, err := os.OpenFile(filepath.Join(dir, name), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		if os.IsExist(err) {
			return nil
		}
		return err
	}
	return f.Close()
}

// ---- the relay's index -------------------------------------------------------

// jobRef is one background job of an agent, kept in the agent's own folder,
// which no job can write to: where it is, which claude started it, and whether
// the agent has been told how it ended.
type jobRef struct {
	ID     string `json:"id"`
	Dir    string `json:"dir,omitempty"`
	Claude int    `json:"claude"`
	Told   bool   `json:"told,omitempty"`

	seen      time.Time // when the relay first heard of it
	wrapped   bool      // it runs under a supervisor of ours
	running   bool      // as last looked at
	unwrapped bool      // claude runs it itself: the prefix did not apply
}

const jobsFile = "jobs.json"

func readJobRefs(agent string) []*jobRef {
	b, err := readFileRetry(filepath.Join(agent, jobsFile))
	if err != nil {
		return nil
	}
	var refs []*jobRef
	if json.Unmarshal(b, &refs) != nil {
		return nil
	}
	var out []*jobRef
	for _, r := range refs {
		if r != nil && jobIDRe.MatchString(r.ID) && r.Dir != "" {
			r.wrapped = true
			out = append(out, r)
		}
	}
	return out
}

// jobRows are an agent's jobs as the devices see them.
func jobRows(agent string) []map[string]any {
	rows := []map[string]any{}
	for _, r := range readJobRefs(agent) {
		if j, ok := readJob(r.Dir); ok {
			rows = append(rows, jobRow(j))
		}
	}
	return rows
}

func jobRow(j jobState) map[string]any {
	row := map[string]any{"id": j.ID, "command": j.Command, "state": j.state(), "log": j.Log, "started": j.Started}
	if j.RC != nil {
		row["exit"] = *j.RC
	}
	if j.StoppedBy != "" {
		row["by"] = j.StoppedBy
	}
	if j.Running {
		row["pid"] = j.Pid
	}
	return row
}

// stopAgentJobs asks every running job of an agent to stop, and forgets what
// it was to be told: the agent is being closed for good.
func stopAgentJobs(agent string) {
	var dirs []string
	for _, r := range readJobRefs(agent) {
		dirs = append(dirs, r.Dir)
	}
	if m, err := readMeta(agent); err == nil {
		dirs = append(dirs, sessionJobDirs(m.SessionID)...)
	}
	for _, dir := range dirs {
		if j, ok := readJob(dir); ok && j.Running {
			jobRequest(dir, "stop")
		}
	}
	os.Remove(filepath.Join(agent, jobsFile))
	os.Remove(filepath.Join(agent, wakeupFile))
}

// ---- the command line --------------------------------------------------------

// cmdJobs serves `jobs list | stop | tail`, for any device with a login to the
// host, whether or not the agent's claude is up.
func cmdJobs(args []string) int {
	if len(args) == 0 {
		return fail(2, "jobs: list | stop | tail")
	}
	op := args[0]
	fs := newFlags("jobs " + op)
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	id := fs.String("id", "", "")
	lines := fs.Int64("lines", 0, "")
	if err := fs.Parse(args[1:]); err != nil {
		return fail(2, "jobs %s: %v", op, err)
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "jobs %s: --ws and --tab required", op)
	}
	agent := agentDir(*ws, *tab)
	if op == "list" {
		return printJSON(map[string]any{"jobs": jobRows(agent)})
	}
	if !jobIDRe.MatchString(*id) {
		return fail(2, "jobs %s: --id required", op)
	}
	var job *jobState
	for _, r := range readJobRefs(agent) {
		if j, ok := readJob(r.Dir); ok && r.ID == *id {
			job = &j
		}
	}
	if job == nil {
		return fail(1, "jobs %s: no job %s", op, *id)
	}
	switch op {
	case "stop":
		if !job.Running {
			return printJSON(map[string]any{"stopped": false, "state": job.state()})
		}
		if err := jobRequest(job.Dir, "stop"); err != nil {
			return fail(1, "jobs stop: %v", err)
		}
		for i := 0; i < 100 && jobHeld(job.Dir); i++ {
			time.Sleep(100 * time.Millisecond)
		}
		if jobHeld(job.Dir) {
			return fail(1, "jobs stop: %s did not stop", *id)
		}
		return printJSON(map[string]any{"stopped": true})
	case "tail":
		st, err := os.Lstat(job.Log)
		if err != nil || !st.Mode().IsRegular() {
			return fail(1, "jobs tail: no output")
		}
		f, err := os.Open(job.Log)
		if err != nil {
			return fail(1, "jobs tail: %v", err)
		}
		defer f.Close()
		b, err := readTail(f, taskTailCap.bytes)
		if err != nil {
			return fail(1, "jobs tail: %v", err)
		}
		all := strings.SplitAfter(string(b), "\n")
		if n := clampFlag(*lines, taskTailDef.lines, taskTailCap.lines); int64(len(all)) > n+1 {
			all = all[int64(len(all))-n-1:]
		}
		fmt.Print(strings.Join(all, ""))
		return 0
	}
	return fail(2, "jobs: unknown %q", op)
}
