//go:build !windows

package main

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// A relay outlives the helper it was started from: the app puts a newer one on
// disk and the running relay knows none of its commands. So at a safe moment
// (claude asleep, or idle with nothing that dies with it) the relay execs the
// newer file over itself: same pid, the lock and the listening socket handed
// over, what it knows read back from the agent's folder. Devices reattach.

const (
	// reloadEnv carries "<lock fd>,<socket fd>,<asleep|awake|fresh>" into the
	// new image.
	reloadEnv = "JEANSH_AGENT_RELOAD"
	// oldRelayEnv makes a relay behave as one from before reloads, for tests.
	oldRelayEnv = "JEANSH_AGENT_TEST_OLD_RELAY"
)

// reloadEvery is how often the file on disk is looked at, and how long an
// awake agent must have been idle before it is restarted.
func reloadEvery() time.Duration { return envDuration("JEANSH_AGENT_RELOAD_EVERY", 2*time.Second) }

// versionTries is how many looks a file gets to say its version. macOS now and
// then kills a program the moment it is started (seen: syspolicyd, "Malware
// rejection"), and one such kill must not hide a newer helper for good.
const versionTries = 5

type upgrade struct {
	self   string
	seen   string // the file last looked at
	mute   string // one that has not said its version yet, and how often
	tries  int
	bad    string // one that could not be run over this relay
	ready  bool
	looked time.Time
}

func newUpgrade() *upgrade {
	self, err := os.Executable()
	if err != nil || os.Getenv(oldRelayEnv) != "" {
		self = ""
	}
	return &upgrade{self: self}
}

// look reports whether the file this relay came from now holds a newer
// jeansh-agent. The file is only run when it changed.
func (u *upgrade) look() bool {
	if u.self == "" || time.Since(u.looked) < reloadEvery() {
		return u.ready
	}
	u.looked = time.Now()
	st, err := os.Stat(u.self)
	if err != nil {
		return u.ready // being replaced
	}
	mark := fmt.Sprintf("%d %d", st.ModTime().UnixNano(), st.Size())
	if s, ok := st.Sys().(*syscall.Stat_t); ok {
		mark += fmt.Sprintf(" %d", s.Ino)
	}
	if mark == u.seen || mark == u.bad {
		return u.ready
	}
	version := versionOf(u.self)
	if version == "" {
		if u.mute != mark {
			u.mute, u.tries = mark, 0
		}
		if u.tries++; u.tries < versionTries {
			return u.ready
		}
	}
	u.seen = mark
	u.ready = newerVersion(version, Version)
	return u.ready
}

func versionOf(path string) string {
	cmd := exec.Command(path, "version")
	cmd.WaitDelay = time.Second
	timer := time.AfterFunc(10*time.Second, func() {
		if cmd.Process != nil {
			cmd.Process.Kill()
		}
	})
	defer timer.Stop()
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return answeredVersion(out)
}

// handover execs path over this process. It returns only when that failed.
func handover(path string, ln net.Listener, lk *os.File, mode string) error {
	lockFd, err := inheritable(lk)
	if err != nil {
		return err
	}
	defer syscall.Close(lockFd)
	ul, ok := ln.(*net.UnixListener)
	if !ok {
		return fmt.Errorf("not a unix socket")
	}
	lnFd, err := inheritable(ul)
	if err != nil {
		return err
	}
	defer syscall.Close(lnFd)
	env := append(os.Environ(), reloadEnv+"="+strconv.Itoa(lockFd)+","+strconv.Itoa(lnFd)+","+mode)
	// Only a profiling build does anything here (profile_on.go).
	resume := profilePause()
	defer resume()
	return syscall.Exec(path, append([]string{path}, os.Args[1:]...), env)
}

// inheritable is a second descriptor of c that stays open across an exec.
func inheritable(c syscall.Conn) (int, error) {
	rc, err := c.SyscallConn()
	if err != nil {
		return 0, err
	}
	fd, derr := -1, error(nil)
	if err := rc.Control(func(old uintptr) { fd, derr = syscall.Dup(int(old)) }); err != nil {
		return 0, err
	}
	return fd, derr
}

// takeHandover is what a relay execed over an older one was handed; ok false
// for a relay that was started the ordinary way.
func takeHandover() (lk *os.File, ln net.Listener, mode string, ok bool) {
	v := os.Getenv(reloadEnv)
	os.Unsetenv(reloadEnv) // never claude's
	p := strings.Split(v, ",")
	if len(p) != 3 {
		return nil, nil, "", false
	}
	lockFd, err1 := strconv.Atoi(p[0])
	lnFd, err2 := strconv.Atoi(p[1])
	if err1 != nil || err2 != nil {
		return nil, nil, "", false
	}
	syscall.CloseOnExec(lockFd)
	syscall.CloseOnExec(lnFd)
	lk = os.NewFile(uintptr(lockFd), "lock")
	f := os.NewFile(uintptr(lnFd), "sock")
	ln, err := net.FileListener(f) // its own duplicate
	f.Close()
	if err != nil {
		lk.Close()
		return nil, nil, "", false
	}
	return lk, ln, p[2], true
}
