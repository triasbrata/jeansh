//go:build !windows

package main

import (
	"os"
	"os/exec"
	"strings"
	"syscall"
	"testing"
	"time"
)

// The claude a relay started may be a wrapper's child, in the wrapper's group.
func TestStartedByTheWrappersGroup(t *testing.T) {
	c := exec.Command("sleep", "30")
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { c.Process.Kill(); c.Wait() }()
	if !startedBy(c.Process.Pid, syscall.Getpgrp()) || !startedBy(c.Process.Pid, c.Process.Pid) {
		t.Error("a process of the group is not known")
	}
	if startedBy(c.Process.Pid, os.Getpid()+1<<20) || startedBy(0, syscall.Getpgrp()) {
		t.Error("a stranger is taken for it")
	}
}

// No relay is replaced on Windows.
func TestImportAdoptLeavesAnOrphanThatCannotBeAsked(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	r.setupImport()
	r.env = append(r.env, "JEANSH_AGENT_ORPHAN_AGE=0s")
	r.start("gone", "t", "--resume", sDone)
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 1 || !strings.Contains(out, "does not say") || !r.alive("gone", "t") || r.alive("w", "t") {
		t.Fatalf("an orphan that cannot be asked: %d %s", code, out)
	}
	// Asleep, it is replaced by one that answers.
	if out, code := r.run(nil, "sleep", "--ws", "gone", "--tab", "t"); code != 0 {
		t.Fatalf("sleep: %d %s", code, out)
	}
	waitFor(t, "asleep, its claude gone", 10*time.Second, func() bool {
		m, err := readMeta(r.agentDir("gone", "t"))
		return err == nil && m.State == "sleeping" && m.ClaudePid == 0
	})
	r.env = withoutEnv(r.env, oldRelayEnv)
	out, code = r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "t")
	if code != 0 || r.alive("gone", "t") || !r.alive("w", "t") {
		t.Errorf("an old orphan asleep: %d %s", code, out)
	}
}
