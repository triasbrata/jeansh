//go:build !windows

package main

import (
	"os"
	"path/filepath"
	"syscall"
)

// The parts of the agent that differ between Unix and Windows (proc_windows.go).

// childAttr puts claude in a process group of its own, so the whole tree can
// be signalled.
func childAttr() *syscall.SysProcAttr { return &syscall.SysProcAttr{Setpgid: true} }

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

// claudeCandidates are the usual install places of the claude binary.
func claudeCandidates(h string) []string {
	return []string{
		filepath.Join(h, ".local", "bin", "claude"),
		filepath.Join(h, ".claude", "local", "claude"),
		"/opt/homebrew/bin/claude", "/usr/local/bin/claude",
		filepath.Join(h, ".bun", "bin", "claude"),
	}
}

// shellFindsClaude: whether the login shell's PATH is worth asking.
const shellFindsClaude = true
