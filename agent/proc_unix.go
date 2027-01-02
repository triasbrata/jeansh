//go:build !windows

package main

import (
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
)

// The parts of the agent that differ between Unix and Windows (proc_windows.go).

// childAttr puts claude in a process group of its own, so the whole tree can
// be signalled.
func childAttr() *syscall.SysProcAttr { return &syscall.SysProcAttr{Setpgid: true} }

// startedBy: pid is the claude started as leader, or one a wrapper of that name
// runs in its group.
func startedBy(pid, leader int) bool {
	if pid <= 0 {
		return false
	}
	group, err := syscall.Getpgid(pid)
	return pid == leader || err == nil && group == leader
}

// isPGIDLeader reports whether pid leads its own isolated process group.
func isPGIDLeader(pid int) bool {
	if pid <= 0 {
		return false
	}
	pgid, err := syscall.Getpgid(pid)
	return err == nil && pgid == pid
}

// daemonAttr detaches the daemon from the terminal and session that started it.
func daemonAttrs() []*syscall.SysProcAttr {
	return []*syscall.SysProcAttr{{Setsid: true}}
}

// killGroup ends claude's process tree: TERM, or KILL when hard.
func killGroup(pid int, hard bool) {
	sig := syscall.SIGTERM
	if hard {
		sig = syscall.SIGKILL
	}
	syscall.Kill(-pid, sig)
}

// termDaemon asks the daemon (pid, state in dir) to stop; it closes claude's
// stdin, then TERMs, then KILLs it.
func termDaemon(dir string, pid int) { syscall.Kill(pid, syscall.SIGTERM) }

// killDaemon ends the daemon itself.
func killDaemon(pid int) { syscall.Kill(pid, syscall.SIGKILL) }

// tryLock takes an exclusive lock on f; with nonblock it reports ok=false
// instead of waiting when somebody else holds it. Released when f closes.
func tryLock(f *os.File, nonblock bool) (ok bool, err error) {
	how := syscall.LOCK_EX
	if nonblock {
		how |= syscall.LOCK_NB
	}
	if err := syscall.Flock(int(f.Fd()), how); err != nil {
		if err == syscall.EWOULDBLOCK {
			return false, nil
		}
		return false, err
	}
	return true, nil
}

// lowPriority puts the work of the calling goroutine behind everybody else's.
func lowPriority() {
	runtime.LockOSThread() // Linux keeps a niceness for each thread
	syscall.Setpriority(syscall.PRIO_PROCESS, 0, 19)
}

// freeBytes is the disk space this user has left where dir is.
func freeBytes(dir string) (uint64, bool) {
	var s syscall.Statfs_t
	if syscall.Statfs(dir, &s) != nil {
		return 0, false
	}
	return uint64(s.Bavail) * uint64(s.Bsize), true
}

// isExec: a regular file somebody may run.
func isExec(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir() && st.Mode()&0o111 != 0
}

// dataRoot is where the agent binary and the workspaces live: the same place
// on a server, so an SSH login as this user sees what this machine's app made.
func dataRoot() string { return filepath.Join(home(), ".local", "share", "jeansh") }

// stateBase is where each agent's socket, log and meta live.
func stateBase() string { return filepath.Join(home(), ".local", "state", "jeansh") }

// fileID names a file on its disk, so one put in another's place is told apart.
func fileID(st os.FileInfo) (dev, ino uint64) {
	if s, ok := st.Sys().(*syscall.Stat_t); ok {
		return uint64(s.Dev), uint64(s.Ino)
	}
	return 0, 0
}

// claudeCandidates are the usual install places of the claude binary.
func claudeCandidates(h string) []string {
	return []string{
		filepath.Join(h, ".local", "bin", "claude"),
		filepath.Join(h, ".claude", "local", "claude"),
		"/opt/homebrew/bin/claude", "/usr/local/bin/claude",
		filepath.Join(h, ".bun", "bin", "claude"),
	}
}

// loginProbe asks the user's login shell for what a terminal of theirs would
// have: its PATH, TMPDIR and locale, and which claude `command -v` finds.
// A relay started from an SSH exec channel inherits that channel's bare
// environment, which is not what the person's own `claude` runs with. Output
// lines carry a prefix of their own so what a profile prints is ignored. The
// values are used, never logged.
func loginProbe() (env map[string]string, claude string) {
	sh := os.Getenv("SHELL")
	if sh == "" {
		return nil, ""
	}
	script := `printf 'JEANSH_LOGIN_PATH=%s\n' "$PATH"; ` +
		`printf 'JEANSH_LOGIN_TMPDIR=%s\n' "$TMPDIR"; ` +
		`printf 'JEANSH_LOGIN_LANG=%s\n' "$LANG"; ` +
		`printf 'JEANSH_LOGIN_LC_ALL=%s\n' "$LC_ALL"; ` +
		`printf 'JEANSH_LOGIN_CLAUDE=%s\n' "$(command -v claude)"`
	cmd := exec.Command(sh, "-lc", script)
	cmd.Stdin = nil
	done := make(chan []byte, 1)
	go func() { b, _ := cmd.Output(); done <- b }()
	var out []byte
	select {
	case out = <-done:
	case <-time.After(10 * time.Second):
		cmd.Process.Kill()
		return nil, ""
	}
	env = map[string]string{}
	for _, line := range strings.Split(string(out), "\n") {
		k, v, ok := strings.Cut(line, "=")
		if !ok || !strings.HasPrefix(k, "JEANSH_LOGIN_") || v == "" {
			continue
		}
		k = strings.TrimPrefix(k, "JEANSH_LOGIN_")
		if k == "CLAUDE" {
			if filepath.IsAbs(v) && isExec(v) {
				claude = v
			}
			continue
		}
		env[k] = v
	}
	return env, claude
}

// interactiveProbe runs the user's shell as an interactive login shell, as a
// terminal of theirs does, and reads the variables it ends up with. It is
// skipped (nil) when JEANSH_AGENT_LOGIN_ENV is off, with no SHELL, or when the
// shell takes longer than 15 s.
func interactiveProbe() map[string]string {
	sh := os.Getenv("SHELL")
	if sh == "" || os.Getenv("JEANSH_AGENT_LOGIN_ENV") == "off" {
		return nil
	}
	script := `printf '\n` + interactiveMarker + `\n'; env -0 2>/dev/null || env`
	cmd := exec.Command(sh, "-lic", script)
	cmd.Stdin = nil
	done := make(chan []byte, 1)
	go func() { b, _ := cmd.Output(); done <- b }()
	select {
	case out := <-done:
		return parseEnvDump(out)
	case <-time.After(15 * time.Second):
		cmd.Process.Kill()
		return nil
	}
}

// userName is the login name of the user the relay runs as, from the system
// rather than from an environment a channel may not have set.
func userName() string {
	if u, err := user.Current(); err == nil && u.Username != "" {
		return u.Username
	}
	if b, err := exec.Command("id", "-un").Output(); err == nil {
		return strings.TrimSpace(string(b))
	}
	return ""
}
