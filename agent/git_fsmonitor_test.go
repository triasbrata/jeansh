package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

// What the panels ask of a folder never starts a `git fsmonitor--daemon`, even
// where the repository turns core.fsmonitor on (#1178).
func TestOwnGitLeavesFsmonitorOff(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	r := newRig(t)
	repo := filepath.Join(r.home, "repo")
	os.MkdirAll(repo, 0o755)
	// The rig's own env: none of this machine's git config.
	command := func(args ...string) *exec.Cmd {
		c := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@t"}, args...)...)
		c.Dir = repo
		c.Env = append(os.Environ(), r.env...)
		c.Env = append(c.Env, "GIT_CONFIG_NOSYSTEM=1", "XDG_CONFIG_HOME="+r.home)
		return c
	}
	git := func(args ...string) {
		t.Helper()
		// No pipe: a daemon that kept one open would hang the test.
		if err := command(args...).Run(); err != nil {
			t.Fatalf("git %v: %v", args, err)
		}
	}
	git("init", "-q", "-b", "main")
	os.WriteFile(filepath.Join(repo, "base.txt"), []byte("one\n"), 0o644)
	git("add", "base.txt")
	git("commit", "-q", "-m", "init")
	os.WriteFile(filepath.Join(repo, "base.txt"), []byte("two\n"), 0o644)
	// Only ever this test's own repository, so only a daemon it started.
	t.Cleanup(func() { command("fsmonitor--daemon", "stop").Run() })

	everyOwnCommand := func() {
		t.Helper()
		for _, args := range [][]string{
			{"gitprobe", "--cwd", repo},
			{"gitlist", "--cwd", repo, "--dir", "."},
			{"gitdiff", "--cwd", repo, "--file", "base.txt"},
			{"files", "--cwd", repo},
		} {
			if out, code := r.run(nil, args...); code != 0 {
				t.Fatalf("%v: %d %q", args, code, out)
			}
		}
	}

	// A hook in core.fsmonitor is run wherever a daemon would have been asked,
	// so this holds on Linux too, where git has no daemon of its own.
	if runtime.GOOS != "windows" {
		ran := filepath.Join(r.home, "hook-ran")
		hook := filepath.Join(r.home, "hook.sh")
		os.WriteFile(hook, []byte("#!/bin/sh\necho ran >>'"+ran+"'\nexit 1\n"), 0o755)
		git("config", "core.fsmonitor", hook)
		everyOwnCommand()
		if _, err := os.Stat(ran); err == nil {
			t.Error("core.fsmonitor was asked")
		}
		git("status") // the same hook does run for git as the user types it
		if _, err := os.Stat(ran); err != nil {
			t.Fatalf("the hook never runs, so the test proves nothing: %v", err)
		}
	}

	git("config", "core.fsmonitor", "true")
	watched := func() bool { return command("fsmonitor--daemon", "status").Run() == nil }
	everyOwnCommand()
	if watched() {
		t.Error("a daemon watches the repository")
	}
	git("status")
	if !watched() {
		t.Log("this git has no fsmonitor daemon: only the hook was checked")
	}
}
