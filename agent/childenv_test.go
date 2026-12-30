//go:build !windows

package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func envMap(kv []string) map[string]string {
	m := map[string]string{}
	for _, e := range kv {
		k, v, _ := strings.Cut(e, "=")
		m[k] = v
	}
	return m
}

func TestChildEnvIsCompletedFromTheLoginEnvironment(t *testing.T) {
	base := []string{"PATH=/usr/bin", "SHELL=/bin/zsh", "CLAUDE_CONFIG_DIR=/keep/me"}
	login := map[string]string{"PATH": "/opt/homebrew/bin:/usr/bin:/home/u/.local/bin", "TMPDIR": "/var/tmp/u/", "LANG": "en_US.UTF-8"}
	got := envMap(buildChildEnv(base, login, "/home/u", "trias"))
	if got["HOME"] != "/home/u" || got["USER"] != "trias" || got["LOGNAME"] != "trias" {
		t.Errorf("HOME/USER/LOGNAME: %v", got)
	}
	if got["PATH"] != "/opt/homebrew/bin:/usr/bin:/home/u/.local/bin" {
		t.Errorf("PATH is the login one first, without duplicates: %q", got["PATH"])
	}
	if got["TMPDIR"] != "/var/tmp/u/" || got["LANG"] != "en_US.UTF-8" {
		t.Errorf("TMPDIR/LANG: %v", got)
	}
	if got["CLAUDE_CONFIG_DIR"] != "/keep/me" || got["SHELL"] != "/bin/zsh" {
		t.Errorf("what came is kept as it came: %v", got)
	}
	// What is there is never replaced.
	got = envMap(buildChildEnv([]string{"HOME=/h", "USER=u1", "LOGNAME=l1", "TMPDIR=/t"}, login, "/home/u", "trias"))
	if got["HOME"] != "/h" || got["USER"] != "u1" || got["LOGNAME"] != "l1" || got["TMPDIR"] != "/t" {
		t.Errorf("an inherited value was replaced: %v", got)
	}
}

func TestDiagnosisNamesNeverValues(t *testing.T) {
	d := diagnosis("/x/claude", "2.1.0", []string{"HOME=/secret/home", "USER=hunter2", "PATH=/a:/b"})
	if strings.Contains(d, "secret") || strings.Contains(d, "hunter2") {
		t.Errorf("a value leaked: %s", d)
	}
	for _, want := range []string{"claude=/x/claude", "version=2.1.0", "USER=yes", "LOGNAME=no", "path_entries=2"} {
		if !strings.Contains(d, want) {
			t.Errorf("%q missing from %s", want, d)
		}
	}
}

// The reproduction: a host whose exec channel gave the relay no USER. The fake
// claude, like the real one, finds no sign-in then. Before the fix this
// answered "Not logged in"; with the login environment it is signed in.
func TestChildGetsUserFromTheSystemNotTheChannel(t *testing.T) {
	r := newRig(t, "FAKE_CLAUDE_NEED_ENV=1")
	for _, kv := range r.env {
		if strings.HasPrefix(kv, "USER=") || strings.HasPrefix(kv, "LOGNAME=") {
			t.Fatalf("the rig must not give USER: %s", kv)
		}
	}
	r.start("w", "t")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("signed in, not the not-logged-in error", func(e env) bool {
		return e.typ() == "result" && e.Ev["is_error"] != true
	})
	b, _ := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "diag.log"))
	if !strings.Contains(string(b), "USER=yes") || !strings.Contains(string(b), "claude=") {
		t.Errorf("diag.log: %s", b)
	}
}

// The relay may live in a tmux pane, as on a Mac: neither claude nor anything
// it starts carries that server's name (#1156).
func TestChildDoesNotCarryTheRelaysTmux(t *testing.T) {
	r := newRig(t, "TMUX=/nonexistent/default,1,0", "TMUX_PANE=%1")
	r.start("w", "t")
	a := r.attach("A")
	a.user("TMUXENV")
	res := a.mustWait("claude's tmux variables", resultText("tmux="))
	if got := fmt.Sprint(res.Ev["result"]); got != "tmux= pane=" {
		t.Errorf("claude was handed %q", got)
	}
}

// The claude the agent starts is the one a login shell finds, not the first on
// the channel's bare PATH.
func TestClaudeResolvedAsTheLoginShellDoes(t *testing.T) {
	loginBin := t.TempDir()
	src, err := os.ReadFile(filepath.Join(fakeDir, "claude"+exeExt))
	if err != nil {
		t.Fatal(err)
	}
	loginClaude := filepath.Join(loginBin, "claude")
	if err := os.WriteFile(loginClaude, src, 0o755); err != nil {
		t.Fatal(err)
	}
	shdir := t.TempDir()
	login := filepath.Join(shdir, "loginsh")
	os.WriteFile(login, []byte("#!/bin/sh\nPATH=\""+loginBin+":$PATH\"; export PATH\nshift\nexec /bin/sh -c \"$1\"\n"), 0o755)

	r := newRig(t)
	// A decoy in a fixed install folder, as an old or signed-out claude is.
	os.MkdirAll(filepath.Join(r.home, ".local", "bin"), 0o755)
	os.WriteFile(filepath.Join(r.home, ".local", "bin", "claude"), src, 0o755)
	for i, kv := range r.env {
		if strings.HasPrefix(kv, "SHELL=") {
			r.env[i] = "SHELL=" + login
		}
	}
	// What the person's own login shell says.
	want, err := exec.Command(login, "-lc", "command -v claude").Output()
	if err != nil || strings.TrimSpace(string(want)) != loginClaude {
		t.Fatalf("test setup: %q %v", want, err)
	}
	r.start("w", "t")
	a := r.attach("A")
	a.user("WHICH")
	res := a.mustWait("which", resultText("which:"))
	got := fmt.Sprint(res.Ev["result"])
	if !strings.Contains(got, "which: "+loginClaude+" ") {
		t.Errorf("started %s, the login shell finds %s", got, loginClaude)
	}
	if !strings.Contains(got, "path="+loginBin+":") {
		t.Errorf("the child's PATH does not lead with the login PATH: %s", got)
	}
	meta, _ := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "meta.json"))
	if !strings.Contains(string(meta), loginClaude) {
		t.Errorf("meta does not name the claude path: %s", meta)
	}
}

// Without a login shell that finds claude, the fixed folders are the last
// resort, and the agent says that is what it used.
func TestFixedPathIsOnlyALastResort(t *testing.T) {
	r := newRig(t)
	for i, kv := range r.env {
		if strings.HasPrefix(kv, "PATH=") {
			r.env[i] = "PATH=/usr/bin:/bin"
		}
	}
	src, _ := os.ReadFile(filepath.Join(fakeDir, "claude"+exeExt))
	dir := filepath.Join(r.home, ".local", "bin")
	os.MkdirAll(dir, 0o755)
	os.WriteFile(filepath.Join(dir, "claude"), src, 0o755)
	r.start("w", "t")
	meta, _ := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "meta.json"))
	if !strings.Contains(string(meta), `"claude_source": "fixed path"`) && !strings.Contains(string(meta), `"claude_source":"fixed path"`) {
		t.Errorf("meta: %s", meta)
	}
}
