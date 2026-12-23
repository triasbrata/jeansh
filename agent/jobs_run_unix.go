//go:build !windows

package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// The shim (`_sh`) and the supervisor (`_job`, `_jobrun`) of jobs.go.

// How long a supervisor whose shim is gone waits to see whether claude goes
// too, when the relay said nothing. A claude that stops one of its tasks
// lives on; a claude that is ending takes its shims first.
func jobGrace() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_JOB_GRACE")); err == nil && d > 0 {
		return d
	}
	return 3 * time.Second
}

const jobKillWait = 3 * time.Second // TERM, then KILL

// bashToolScript: the line is Claude Code's Bash tool (or PowerShell's on
// Unix, which does not exist), not a hook, a status line or an MCP server.
func bashToolScript(script string) bool {
	return strings.Contains(script, "/shell-snapshots/snapshot-") || strings.Contains(script, " pwd -P >| ")
}

// shellFor is the shell Claude Code would have run the line with: for a Bash
// tool call the one its snapshot was taken from, else $SHELL when that is one
// claude takes, else bash; for everything else /bin/sh.
func shellFor(script string) string {
	if !bashToolScript(script) {
		return "/bin/sh"
	}
	login := os.Getenv("SHELL")
	named := func(name string) string {
		if filepath.Base(login) == name && isExec(login) {
			return login
		}
		if p, err := exec.LookPath(name); err == nil {
			return p
		}
		return "/bin/" + name
	}
	switch {
	case strings.Contains(script, "/shell-snapshots/snapshot-zsh-"):
		return named("zsh")
	case strings.Contains(script, "/shell-snapshots/snapshot-bash-"):
		return named("bash")
	}
	if b := filepath.Base(login); (b == "zsh" || b == "bash") && isExec(login) {
		return login
	}
	return named("bash")
}

// cmdShim runs one command line for Claude Code. A Bash call is run under a
// supervisor, so that it outlives claude; anything else, and anything that
// goes wrong before the command has started, runs here as it would without
// the prefix.
func cmdShim(args []string) int {
	if len(args) == 0 {
		return fail(2, "_sh: a command line")
	}
	script := strings.Join(args, " ")
	bash := bashToolScript(script)
	shell := shellFor(script)
	// The user's own prefix still wraps the command, as it did.
	if p := os.Getenv("JEANSH_SHELL_PREFIX"); p != "" {
		script = withPrefix(p, script)
	}
	plain := func() int {
		err := syscall.Exec(shell, []string{shell, "-c", script}, os.Environ())
		return fail(127, "_sh: %s: %v", shell, err)
	}
	if !bash || os.Getenv("JEANSH_AGENT_JOBS") == "off" {
		return plain()
	}
	log, err := stdoutPath()
	if err != nil {
		return plain()
	}
	job, _ := jobDirOf(log)
	// Only the agent's own session: a claude run by a command of it is left
	// as it is, since nothing would look after its jobs.
	if m := jobLogRe.FindStringSubmatch(log); m == nil || m[1] != os.Getenv("JEANSH_AGENT_SESSION") {
		return plain()
	}
	if job == "" || os.MkdirAll(filepath.Dir(job), 0o700) != nil || os.Mkdir(job, 0o700) != nil {
		return plain()
	}
	claude, _ := strconv.Atoi(os.Getenv("CLAUDE_PID"))
	if claude <= 1 {
		claude = os.Getppid()
	}
	self, err := os.Executable()
	if err != nil {
		os.RemoveAll(job)
		return plain()
	}
	// result: the supervisor says "started" and then the exit code.
	// life: its end closing is how the supervisor knows this shim is gone.
	resultR, resultW, err1 := os.Pipe()
	lifeR, lifeW, err2 := os.Pipe()
	if err1 != nil || err2 != nil {
		os.RemoveAll(job)
		return plain()
	}
	first := exec.Command(self, "_job", job, strconv.Itoa(claude), shell, script)
	first.Stdout, first.Stderr = os.Stdout, os.Stderr
	first.ExtraFiles = []*os.File{resultW, lifeR}
	first.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	err = first.Run()
	resultW.Close()
	lifeR.Close()
	br := bufio.NewReader(resultR)
	line, rerr := br.ReadString('\n')
	if err != nil || rerr != nil || line != "started\n" {
		os.RemoveAll(job)
		return plain() // nothing was run
	}
	line, rerr = br.ReadString('\n')
	lifeW.Close()
	code, cerr := strconv.Atoi(strings.TrimSpace(line))
	if rerr != nil || cerr != nil {
		return fail(1, "_sh: the command's supervisor is gone")
	}
	// Claude is here to take the result, and is not being closed: nothing to
	// keep.
	if _, err := os.Lstat(filepath.Join(job, "keep")); err != nil && processAlive(claude) {
		os.RemoveAll(job)
	}
	return code
}

// withPrefix is the line under a shell prefix, as Claude Code builds it: the
// last " -" of the prefix starts its arguments.
func withPrefix(prefix, script string) string {
	if i := strings.LastIndex(prefix, " -"); i > 0 {
		return shellQuote(prefix[:i]) + prefix[i:] + " " + shellQuote(script)
	}
	return shellQuote(prefix) + " " + shellQuote(script)
}

// cmdJobStart is the supervisor's first half: it starts the second and leaves,
// so the second is no descendant of claude for claude to end with its task.
func cmdJobStart(args []string) int {
	self, err := os.Executable()
	if err != nil || len(args) != 4 {
		return 1
	}
	c := exec.Command(self, append([]string{"_jobrun"}, args...)...)
	c.Stdout, c.Stderr = os.Stdout, os.Stderr
	c.ExtraFiles = []*os.File{os.NewFile(3, "result"), os.NewFile(4, "life")}
	c.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if c.Start() != nil {
		return 1
	}
	return 0
}

// cmdJobRun is the supervisor: `_jobrun <job folder> <claude pid> <shell> <line>`.
func cmdJobRun(args []string) int {
	if len(args) != 4 {
		return 2
	}
	job, shell, script := args[0], args[2], args[3]
	claude, _ := strconv.Atoi(args[1])
	syscall.CloseOnExec(3)
	syscall.CloseOnExec(4)
	result, life := os.NewFile(3, "result"), os.NewFile(4, "life")
	lock, ok, err := lockFile(filepath.Join(job, "lock"), true)
	if err != nil || !ok {
		return 1
	}
	defer lock.Close()
	cmd := exec.Command(shell, "-c", script)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr // claude's own task output file
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		return 1
	}
	meta, _ := json.Marshal(jobMeta{ID: filepath.Base(job), Command: toolCommand(script),
		Pid: cmd.Process.Pid, Claude: claude, Started: now()})
	writeFileAtomic(filepath.Join(job, "meta"), meta)
	fmt.Fprintln(result, "started")

	done := make(chan int, 1)
	go func() {
		err := cmd.Wait()
		done <- exitCode(cmd.ProcessState, err)
	}()
	shimGone := make(chan struct{})
	go func() {
		io.Copy(io.Discard, life)
		close(shimGone)
	}()

	var gone, killAt time.Time
	var code int
	kept, stoppedBy := false, ""
	exists := func(name string) bool { _, err := os.Lstat(filepath.Join(job, name)); return err == nil }
	stop := func(by string) {
		if stoppedBy == "" {
			stoppedBy, killAt = by, time.Now().Add(jobKillWait)
			writeFileAtomic(filepath.Join(job, "stopped"), []byte(by))
			syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM)
		}
	}
	tick := time.NewTicker(50 * time.Millisecond)
	defer tick.Stop()
loop:
	for {
		select {
		case code = <-done:
			break loop
		case <-shimGone:
			shimGone, gone = nil, time.Now()
		case <-tick.C:
		}
		if exists("stop") {
			stop("user")
		}
		if !killAt.IsZero() && time.Now().After(killAt) {
			syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		}
		if !gone.IsZero() && !kept {
			switch {
			case exists("keep") || !processAlive(claude):
				kept = true
			case time.Since(gone) > jobGrace():
				stop("claude")
			}
		}
	}
	if stoppedBy == "claude" { // claude knows: it asked
		os.RemoveAll(job)
	} else {
		writeFileAtomic(filepath.Join(job, "rc"), []byte(strconv.Itoa(code)+"\n"))
	}
	fmt.Fprintln(result, code) // nobody there once the shim is gone
	return 0
}

// toolCommand is the command the model wrote, out of the Bash tool's line, for
// display; the whole line when it is not of the shape known.
func toolCommand(script string) string {
	i := strings.Index(script, " eval ")
	j := strings.LastIndex(script, " && pwd -P >| ")
	if i < 0 || j < i+6 {
		return oneLine(script, jobCmdMax)
	}
	body := strings.TrimSuffix(script[i+6:j], " < /dev/null")
	if len(body) >= 2 && body[0] == '\'' && body[len(body)-1] == '\'' {
		body = strings.ReplaceAll(body[1:len(body)-1], `'"'"'`, "'")
		body = strings.ReplaceAll(body, `'\''`, "'")
	}
	return oneLine(body, jobCmdMax)
}

func exitCode(st *os.ProcessState, err error) int {
	if st != nil {
		if ws, ok := st.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
			return 128 + int(ws.Signal())
		}
		return st.ExitCode()
	}
	if err != nil {
		return 1
	}
	return 0
}

// processAlive: a signal can be sent to it, or would be refused.
func processAlive(pid int) bool {
	if pid <= 1 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err == nil || err == syscall.EPERM
}

// jobsSupported: the shell prefix is set for claude on this system.
const jobsSupported = true
