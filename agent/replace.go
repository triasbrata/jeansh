//go:build !windows

package main

import (
	"os"
	"path/filepath"
	"time"
)

// A relay from before reloads can never take a newer helper by itself, and so
// keeps its old rules, the sleep settings among what it lacks. Asleep it holds
// nothing: no claude, no turn, no task. Then, when the agent is next listed,
// attached to or started, the helper that was asked takes its place, asleep
// too, on the same conversation with the same settings; the next message wakes
// it there. An awake or working relay is never touched.
//
// keepOldRelayEnv leaves it where it is: the app on a Mac sets it on a `list`
// or an `attach` it runs as its own child, since a relay started from one
// would end with the app's background activity. Its `start` does not have it.
const keepOldRelayEnv = "JEANSH_AGENT_KEEP_OLD_RELAY"

func replaceOldRelay(ws, tab string) {
	dir := agentDir(ws, tab)
	// A CLI told to behave like an old helper would only start another.
	if os.Getenv(oldRelayEnv) != "" || os.Getenv(keepOldRelayEnv) != "" ||
		oldAsleep(dir) == nil {
		return
	}
	self, err := os.Executable()
	if err != nil {
		return
	}
	// One at a time: every device asks for the list.
	lk, ok, err := lockFile(filepath.Join(dir, "replace.lock"), true)
	if err != nil || !ok {
		return
	}
	defer lk.Close()
	m := oldAsleep(dir)
	if m == nil {
		return
	}
	// Killed, not asked: a stop marks a sleeping agent exited, and there is no
	// claude of its to close.
	killDaemon(m.Pid)
	for i := 0; i < 100 && agentRunning(dir); i++ {
		time.Sleep(20 * time.Millisecond)
	}
	if agentRunning(dir) {
		return
	}
	os.Remove(filepath.Join(dir, "ready"))
	sargs := []string{"_serve", "--ws", ws, "--tab", tab, "--cwd", m.Cwd, "--session", m.SessionID, "--resume", "--asleep"}
	if m.Name != "" {
		sargs = append(sargs, "--name", m.Name)
	}
	if m.Model != "" {
		sargs = append(sargs, "--model", m.Model)
	}
	if m.PermMode != "" {
		sargs = append(sargs, "--permission-mode", m.PermMode)
	}
	// A failure leaves a sleeping agent with no relay, which `start` brings back.
	exited, cmd, err := spawnRelay(dir, ws, tab, self, sargs, "")
	if err != nil {
		return
	}
	deadline := time.After(20 * time.Second)
	for {
		if _, err := os.Stat(filepath.Join(dir, "ready")); err == nil {
			if cmd != nil {
				cmd.Process.Release()
			}
			return
		}
		select {
		case <-exited:
			return
		case <-deadline:
			return
		case <-time.After(20 * time.Millisecond):
		}
	}
}

// oldAsleep is the meta of an agent whose relay is older than reloads, runs,
// and has nothing going on, else nil.
func oldAsleep(dir string) *meta {
	if !agentRunning(dir) {
		return nil
	}
	m, err := readMeta(dir)
	if err != nil || m.HelperVersion != "" || m.State != "sleeping" || m.Exited ||
		m.Pid <= 0 || m.SessionID == "" || m.ClaudePid > 0 && processAlive(m.ClaudePid) ||
		m.Bg > 0 || m.Cron > 0 {
		return nil
	}
	for _, row := range jobRows(dir) {
		if row["state"] == "running" {
			return nil
		}
	}
	return m
}
