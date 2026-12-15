//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
)

const exeExt = ".exe"

// baseEnv is a throwaway profile (USERPROFILE, LOCALAPPDATA) with the fake
// claude first on PATH. SystemRoot stays: a Windows program without it cannot
// so much as open a socket.
func (r *rig) baseEnv(h string) []string {
	path := fakeDir + string(os.PathListSeparator) + os.Getenv("SystemRoot") + `\System32`
	// git, for the commands that run it.
	if g, err := exec.LookPath("git"); err == nil {
		path += string(os.PathListSeparator) + filepath.Dir(g)
	}
	return []string{
		"USERPROFILE=" + h,
		"LOCALAPPDATA=" + filepath.Join(h, "AppData", "Local"),
		"APPDATA=" + filepath.Join(h, "AppData", "Roaming"),
		"PATH=" + path,
		"SystemRoot=" + os.Getenv("SystemRoot"),
		"SystemDrive=" + os.Getenv("SystemDrive"),
		"TEMP=" + h,
		"TMP=" + h,
	}
}

func (r *rig) dataDir() string {
	return filepath.Join(r.home, "AppData", "Local", "jeansh")
}
func (r *rig) wsDir() string      { return filepath.Join(r.dataDir(), "workspaces") }
func (r *rig) agentsRoot() string { return filepath.Join(r.dataDir(), "state", "agents") }
func (r *rig) agentDir(ws, tab string) string {
	return filepath.Join(r.agentsRoot(), ws, tab)
}

func killPid(pid int) {
	if p, err := os.FindProcess(pid); err == nil {
		p.Kill()
	}
}

// pidAlive: the process exists and has not exited (exit code STILL_ACTIVE).
func pidAlive(pid int) bool {
	h, err := syscall.OpenProcess(syscall.PROCESS_QUERY_INFORMATION, false, uint32(pid))
	if err != nil {
		return false
	}
	defer syscall.CloseHandle(h)
	var code uint32
	if syscall.GetExitCodeProcess(h, &code) != nil {
		return false
	}
	return code == 259
}
