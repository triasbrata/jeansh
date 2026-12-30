//go:build !windows

package main

import (
	"path/filepath"
	"syscall"
)

const exeExt = ""

// baseEnv is a throwaway HOME with the fake claude first on PATH.
func (r *rig) baseEnv(h string) []string {
	// TMUX_TMPDIR: a tmux the agent runs only looks in the rig's own folder.
	return []string{"HOME=" + h, "PATH=" + fakeDir + ":/usr/bin:/bin", "SHELL=/nonexistent",
		"TMUX_TMPDIR=" + h}
}

func (r *rig) dataDir() string    { return filepath.Join(r.home, ".local/share/jeansh") }
func (r *rig) wsDir() string      { return filepath.Join(r.dataDir(), "workspaces") }
func (r *rig) agentsRoot() string { return filepath.Join(r.home, ".local/state/jeansh/agents") }
func (r *rig) agentDir(ws, tab string) string {
	return filepath.Join(r.agentsRoot(), ws, tab)
}

func killPid(pid int)       { syscall.Kill(pid, syscall.SIGKILL) }
func pidAlive(pid int) bool { return syscall.Kill(pid, 0) == nil }
