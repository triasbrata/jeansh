//go:build !windows

package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// A Bash call as Claude Code 2.1.356 runs one: the shell line of the tool,
// under CLAUDE_CODE_SHELL_PREFIX when that is set, in a process group of its
// own, with stdout and stderr both the task's output file (appended to) and
// CLAUDE_PID naming claude.
//
//	JOB ms name [code]   run_in_background: the command sleeps ms and ends
//	                     with code; the call returns at once
//	FG ms name [code]    the same in the foreground: the turn waits for it
//
// When a background one ends, Claude Code says so and starts a turn about it.
// On its way out it kills its tasks' process groups; resumed, it reports them
// as stopped (rebuilt from the transcript) and runs the SessionStart(resume)
// hooks of --settings, whose output is kept in $FAKE_CLAUDE_STATE/note.log.

type job struct {
	id   string
	pgid int
}

func running(pid int) bool { return syscall.Kill(pid, 0) == nil }

var (
	jobMu  sync.Mutex
	jobs   = map[string]*job{}
	jobSeq int
)

func quote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// prefixed is Claude Code's formatShellPrefixCommand.
func prefixed(line string) string {
	p := os.Getenv("CLAUDE_CODE_SHELL_PREFIX")
	if p == "" {
		return line
	}
	if i := strings.LastIndex(p, " -"); i > 0 {
		return quote(p[:i]) + p[i:] + " " + quote(line)
	}
	return quote(p) + " " + quote(line)
}

func startJob(ms int, name string, code int) (*job, *exec.Cmd, string, error) {
	jobMu.Lock()
	jobSeq++
	id := fmt.Sprintf("j%d-%d", os.Getpid(), jobSeq)
	jobMu.Unlock()
	out := bgOutPath(id)
	os.MkdirAll(filepath.Dir(out), 0o700)
	f, err := os.OpenFile(out, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, nil, "", err
	}
	defer f.Close()
	command := fmt.Sprintf("echo %s start; sleep %.3f; echo %s end; (exit %d)", name, float64(ms)/1000, name, code)
	line := "source /nonexistent/shell-snapshots/snapshot-bash-1.sh 2>/dev/null || true && eval " + quote(command) +
		" < /dev/null && pwd -P >| " + quote(filepath.Join(filepath.Dir(out), "..", "cwd"))
	// Claude Code runs the line with a shell; through the prefix it is the
	// prefix that is run.
	cmd := exec.Command("/bin/bash", "-c", line)
	if os.Getenv("CLAUDE_CODE_SHELL_PREFIX") != "" {
		cmd = exec.Command("/bin/sh", "-c", "exec "+prefixed(line))
	}
	cmd.Stdout, cmd.Stderr = f, f
	cmd.Env = append(os.Environ(), "CLAUDE_PID="+strconv.Itoa(os.Getpid()))
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		return nil, nil, "", err
	}
	j := &job{id: id, pgid: cmd.Process.Pid}
	jobMu.Lock()
	jobs[id] = j
	jobMu.Unlock()
	return j, cmd, out, nil
}

func jobTasks() []any {
	jobMu.Lock()
	defer jobMu.Unlock()
	out := []any{}
	for id := range jobs {
		out = append(out, map[string]any{"task_id": id, "task_type": "local_bash", "description": "job"})
	}
	return out
}

func exitOf(err error) int {
	if ee, ok := err.(*exec.ExitError); ok {
		if ws, ok := ee.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
			return 128 + int(ws.Signal())
		}
		return ee.ExitCode()
	}
	return 0
}

// jobFile keeps the ids of the background jobs not yet ended, as a transcript
// would tell a resumed claude.
func jobFile() string {
	if d := os.Getenv("FAKE_CLAUDE_STATE"); d != "" {
		return filepath.Join(d, sid+".jobs")
	}
	return ""
}

func noteJob(id string, ended bool) {
	p := jobFile()
	if p == "" {
		return
	}
	jobMu.Lock()
	defer jobMu.Unlock()
	b, _ := os.ReadFile(p)
	var keep []string
	for _, l := range strings.Fields(string(b)) {
		if l != id {
			keep = append(keep, l)
		}
	}
	if !ended {
		keep = append(keep, id)
	}
	os.WriteFile(p, []byte(strings.Join(keep, "\n")), 0o600)
}

func handleJob(f []string, result func(string)) bool {
	if len(f) < 3 || (f[0] != "JOB" && f[0] != "FG") {
		return false
	}
	ms, _ := strconv.Atoi(f[1])
	name, code := f[2], 0
	if len(f) > 3 {
		code, _ = strconv.Atoi(f[3])
	}
	call := uniqueID("toolu_job")
	useCall(call, "Bash", map[string]any{"command": name, "run_in_background": f[0] == "JOB"}, nil)
	j, cmd, out, err := startJob(ms, name, code)
	if err != nil {
		useResult(call, err.Error(), nil)
		result("failed " + name)
		return true
	}
	if f[0] == "FG" {
		rc := exitOf(cmd.Wait())
		jobMu.Lock()
		delete(jobs, j.id)
		jobMu.Unlock()
		b, _ := os.ReadFile(out)
		useResult(call, string(b), nil)
		result(fmt.Sprintf("ran %s exit %d: %s", name, rc, strings.Join(strings.Fields(string(b)), " ")))
		return true
	}
	noteJob(j.id, false)
	bgSystem("background_tasks_changed", map[string]any{"tasks": jobTasks()})
	bgSystem("task_started", map[string]any{"task_id": j.id, "task_type": "local_bash", "tool_use_id": call})
	useResult(call, "Command running in background with ID: "+j.id+". Output is being written to: "+out, nil)
	result("started " + j.id)
	go func() {
		rc := exitOf(cmd.Wait())
		jobMu.Lock()
		_, mine := jobs[j.id]
		delete(jobs, j.id)
		jobMu.Unlock()
		if !mine {
			return // claude stopped it
		}
		noteJob(j.id, true)
		bgSystem("task_notification", map[string]any{"task_id": j.id, "status": "completed", "output_file": out,
			"summary": fmt.Sprintf("%s exit %d", name, rc)})
		bgSystem("background_tasks_changed", map[string]any{"tasks": jobTasks()})
		bgSystem("init", map[string]any{"model": "fake"})
		text := fmt.Sprintf("job done: %s exit %d", name, rc)
		emit(map[string]any{"type": "assistant", "session_id": sid, "message": map[string]any{
			"role": "assistant", "content": []any{map[string]any{"type": "text", "text": text}}}})
		emit(map[string]any{"type": "result", "subtype": "success", "session_id": sid, "result": text,
			"origin": map[string]any{"kind": "task-notification"}})
	}()
	return true
}

// jobStop is stop_task for a job: claude kills the process group.
func jobStop(id string) bool {
	jobMu.Lock()
	j := jobs[id]
	delete(jobs, id)
	jobMu.Unlock()
	if j == nil {
		return false
	}
	syscall.Kill(-j.pgid, syscall.SIGTERM)
	noteJob(id, true)
	bgSystem("background_tasks_changed", map[string]any{"tasks": jobTasks()})
	return true
}

// killJobs is claude on its way out.
func killJobs() {
	jobMu.Lock()
	defer jobMu.Unlock()
	for id, j := range jobs {
		syscall.Kill(-j.pgid, syscall.SIGTERM)
		delete(jobs, id)
	}
	time.Sleep(50 * time.Millisecond)
}

// resumed says the last claude's tasks stopped and runs the resume hooks.
func resumed(args []string, state string) {
	if b, err := os.ReadFile(jobFile()); err == nil {
		for _, id := range strings.Fields(string(b)) {
			bgSystem("task_notification", map[string]any{"task_id": id, "status": "stopped",
				"summary": "Background shell command didn't finish before the previous session ended"})
		}
		os.Remove(jobFile())
	}
	for i, a := range args {
		if a != "--settings" || i+1 >= len(args) {
			continue
		}
		var s struct {
			Hooks map[string][]struct {
				Matcher string `json:"matcher"`
				Hooks   []struct {
					Command string `json:"command"`
				} `json:"hooks"`
			} `json:"hooks"`
		}
		b, _ := os.ReadFile(args[i+1])
		json.Unmarshal(b, &s)
		for _, g := range s.Hooks["SessionStart"] {
			for _, h := range g.Hooks {
				if g.Matcher != "resume" {
					continue
				}
				in, _ := json.Marshal(map[string]any{"session_id": sid, "source": "resume"})
				cmd := exec.Command("/bin/sh", "-c", prefixed(h.Command))
				cmd.Stdin = bytes.NewReader(in)
				out, _ := cmd.Output()
				if state != "" && len(out) > 0 {
					f, _ := os.OpenFile(filepath.Join(state, "note.log"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
					f.Write(out)
					f.Close()
				}
			}
		}
	}
}
