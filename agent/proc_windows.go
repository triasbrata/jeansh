//go:build windows

package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The Windows half of proc_unix.go. Sockets are AF_UNIX (Windows 10 1803 and
// later), which the Go standard library speaks as it does on Unix, so the
// attach protocol is unchanged; there are no signals, so a stop is a message
// on the socket and a hard kill is TerminateProcess / taskkill /T.

const (
	createNewProcessGroup = 0x00000200
	createNoWindow        = 0x08000000
	detachedProcess       = 0x00000008
)

// startedBy: pid is the claude started as leader.
func startedBy(pid, leader int) bool { return pid > 0 && pid == leader }

// isPGIDLeader reports whether pid leads its own isolated process group.
func isPGIDLeader(pid int) bool { return pid > 0 }

func childAttr() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{CreationFlags: createNewProcessGroup | createNoWindow, HideWindow: true}
}

// daemonAttrs: no console, no window, its own process group, so closing the
// shell or the app that started it does not take the daemon down. First out
// of the job its parent is in, which a Windows OpenSSH session ends with the
// login; where the job forbids breaking away, the same without it.
func daemonAttrs() []*syscall.SysProcAttr {
	const breakaway uint32 = 0x01000000 // CREATE_BREAKAWAY_FROM_JOB
	base := uint32(detachedProcess | createNewProcessGroup | createNoWindow)
	return []*syscall.SysProcAttr{
		{CreationFlags: base | breakaway, HideWindow: true},
		{CreationFlags: base, HideWindow: true},
	}
}

// lowPriority puts this process behind everybody else's, its disk use too.
func lowPriority() {
	windows.SetPriorityClass(windows.CurrentProcess(), windows.PROCESS_MODE_BACKGROUND_BEGIN)
}

// freeBytes is the disk space this user has left where dir is.
func freeBytes(dir string) (uint64, bool) {
	p, err := windows.UTF16PtrFromString(dir)
	var free uint64
	if err != nil || windows.GetDiskFreeSpaceEx(p, &free, nil, nil) != nil {
		return 0, false
	}
	return free, true
}

// killGroup ends claude's process tree. There is no TERM on Windows: claude
// leaves on the end of its stdin, which was closed first, so only the hard
// kill does anything, taking the tree with it.
func killGroup(pid int, hard bool) {
	if !hard {
		return
	}
	cmd := exec.Command("taskkill", "/T", "/F", "/PID", fmt.Sprint(pid))
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: createNoWindow, HideWindow: true}
	if err := cmd.Run(); err != nil {
		if p, err := os.FindProcess(pid); err == nil {
			p.Kill()
		}
	}
}

// termDaemon asks the daemon to stop over its socket (hello with cmd "stop"):
// a detached process has no console to send a signal to.
func termDaemon(dir string, pid int) {
	cwd, _ := os.Getwd()
	defer os.Chdir(cwd)
	if os.Chdir(dir) != nil {
		return
	}
	conn, err := net.DialTimeout("unix", "sock", 5*time.Second)
	if err != nil {
		return
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	h, _ := json.Marshal(hello{Hello: 1, Cmd: "stop", Label: "stop-cmd"})
	fmt.Fprintf(conn, "%s\n", h)
	bufio.NewReader(conn).ReadBytes('\n')
}

func killDaemon(pid int) {
	if p, err := os.FindProcess(pid); err == nil {
		p.Kill()
	}
}

var (
	kernel32     = syscall.NewLazyDLL("kernel32.dll")
	procLockFile = kernel32.NewProc("LockFileEx")
)

const (
	lockfileFailImmediately = 0x1
	lockfileExclusiveLock   = 0x2
	errorLockViolation      = syscall.Errno(33)
)

// tryLock: LockFileEx on the first byte, which Windows drops when the handle
// closes or the process dies, as flock does.
func tryLock(f *os.File, nonblock bool) (ok bool, err error) {
	flags := uintptr(lockfileExclusiveLock)
	if nonblock {
		flags |= lockfileFailImmediately
	}
	var ol syscall.Overlapped
	r1, _, e1 := procLockFile.Call(f.Fd(), flags, 0, 1, 0, uintptr(unsafe.Pointer(&ol)))
	if r1 != 0 {
		return true, nil
	}
	if e1 == errorLockViolation {
		return false, nil
	}
	return false, e1
}

// isExec: a regular file with an extension Windows runs.
func isExec(p string) bool {
	st, err := os.Stat(p)
	if err != nil || st.IsDir() {
		return false
	}
	switch strings.ToLower(filepath.Ext(p)) {
	case ".exe", ".cmd", ".bat", ".com":
		return true
	}
	return false
}

// localAppData is %LOCALAPPDATA%, or where it is by default.
func localAppData() string {
	if d := os.Getenv("LOCALAPPDATA"); d != "" {
		return d
	}
	return filepath.Join(home(), "AppData", "Local")
}

// dataRoot is %LOCALAPPDATA%\jeansh: the binary (jeansh-agent.exe) and
// workspaces\ are in it, for the app on this machine and for an SSH login as
// this user alike.
func dataRoot() string { return filepath.Join(localAppData(), "jeansh") }

// stateBase is %LOCALAPPDATA%\jeansh\state: agents\<ws>\<tab>\ below it.
func stateBase() string { return filepath.Join(dataRoot(), "state") }

// fileID is not had from a FileInfo here: the size and the hash of what was
// indexed are what tell a file apart.
func fileID(os.FileInfo) (dev, ino uint64) { return 0, 0 }

func claudeCandidates(h string) []string {
	out := []string{
		filepath.Join(h, ".local", "bin", "claude.exe"),
		filepath.Join(h, ".claude", "local", "claude.exe"),
		filepath.Join(localAppData(), "Programs", "claude", "claude.exe"),
		filepath.Join(h, ".bun", "bin", "claude.exe"),
	}
	if a := os.Getenv("APPDATA"); a != "" {
		out = append(out, filepath.Join(a, "npm", "claude.cmd"))
	}
	return out
}

// loginProbe: there is no login shell to ask on Windows.
func loginProbe() (map[string]string, string) { return nil, "" }

// interactiveProbe: nothing to ask on Windows.
func interactiveProbe() map[string]string { return nil }

// userName: Windows keeps the environment the process was given.
func userName() string { return "" }
