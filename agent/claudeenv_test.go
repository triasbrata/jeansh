//go:build !windows

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// ---- ~/.config/jeansh/claude.env ---------------------------------------------

func writeEnvFile(t *testing.T, r *rig, mode os.FileMode, body string) {
	t.Helper()
	dir := filepath.Join(r.home, ".config", "jeansh")
	os.MkdirAll(dir, 0o700)
	p := filepath.Join(dir, "claude.env")
	os.Remove(p)
	if err := os.WriteFile(p, []byte(body), mode); err != nil {
		t.Fatal(err)
	}
	os.Chmod(p, mode)
}

func TestClaudeEnvFileLoading(t *testing.T) {
	dir := t.TempDir()
	write := func(name string, mode os.FileMode, body string) string {
		p := filepath.Join(dir, name)
		os.WriteFile(p, []byte(body), mode)
		os.Chmod(p, mode)
		return p
	}
	uid := os.Getuid()
	good := "# a comment\nOTHER_SECRET=nope\nCLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-abc\n"
	if got := loadClaudeEnv(write("ok", 0o600, good), uid); len(got) != 1 || got[0] != "CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-abc" {
		t.Errorf("good file: %v", got)
	}
	for name, mode := range map[string]os.FileMode{"group": 0o640, "world": 0o644, "exec": 0o700, "ro": 0o400} {
		if got := loadClaudeEnv(write(name, mode, good), uid); got != nil {
			t.Errorf("mode %o was read: %v", mode, got)
		}
	}
	// Owned by someone else.
	if got := loadClaudeEnv(filepath.Join(dir, "ok"), uid+1); got != nil {
		t.Errorf("a file of another user was read: %v", got)
	}
	// A link, a missing file, other keys alone, and odd values.
	os.Symlink(filepath.Join(dir, "ok"), filepath.Join(dir, "link"))
	if got := loadClaudeEnv(filepath.Join(dir, "link"), uid); got != nil {
		t.Errorf("a link was followed: %v", got)
	}
	if got := loadClaudeEnv(filepath.Join(dir, "none"), uid); got != nil {
		t.Errorf("a missing file gave %v", got)
	}
	if got := loadClaudeEnv(write("other", 0o600, "ANTHROPIC_API_KEY=x\nPATH=/evil\nLD_PRELOAD=/x\n"), uid); got != nil {
		t.Errorf("other keys were taken: %v", got)
	}
	if got := loadClaudeEnv(write("empty", 0o600, "CLAUDE_CODE_OAUTH_TOKEN=\n"), uid); got != nil {
		t.Errorf("an empty value was taken: %v", got)
	}
	if got := loadClaudeEnv(write("ctl", 0o600, "CLAUDE_CODE_OAUTH_TOKEN=a\x01b\n"), uid); got != nil {
		t.Errorf("a control character was taken: %v", got)
	}
	if got := loadClaudeEnv(write("quoted", 0o600, "CLAUDE_CODE_OAUTH_TOKEN=\"tok-1\"\n"), uid); len(got) != 1 || got[0] != "CLAUDE_CODE_OAUTH_TOKEN=tok-1" {
		t.Errorf("quoted value: %v", got)
	}
}

// The value reaches the claude the relay starts, and nothing else of the file;
// a file that fails the checks is as if absent.
func TestClaudeEnvFilePassedToTheChild(t *testing.T) {
	r := newRig(t, "OTHER_SECRET=from-the-relay-env")
	writeEnvFile(t, r, 0o600, "CLAUDE_CODE_OAUTH_TOKEN=tok-123\nOTHER_SECRET=from-the-file\n")
	r.start("w", "t")
	a := r.attach("A")
	a.user("TOKENVALUE")
	res := a.mustWait("token", resultText("token:"))
	got := fmt.Sprint(res.Ev["result"])
	if !strings.Contains(got, "token: tok-123") {
		t.Errorf("the child did not get the token: %s", got)
	}
	if !strings.Contains(got, "other: from-the-relay-env") {
		t.Errorf("another key of the file leaked into the child, or the relay's environment was lost: %s", got)
	}
	// The relay itself records nothing of the value (the event log holds what
	// claude printed, which here is the fake echoing it back).
	for _, f := range []string{"claude.err", "agent.err", "meta.json", "pid"} {
		b, _ := os.ReadFile(filepath.Join(r.home, ".local/state/jeansh/agents/w/t", f))
		if strings.Contains(string(b), "tok-123") {
			t.Errorf("%s holds the token", f)
		}
	}
}

func TestClaudeEnvFileWithWrongModeIsIgnored(t *testing.T) {
	r := newRig(t)
	writeEnvFile(t, r, 0o644, "CLAUDE_CODE_OAUTH_TOKEN=tok-123\n")
	r.start("w", "t")
	a := r.attach("A")
	a.user("TOKENVALUE")
	res := a.mustWait("token", resultText("token:"))
	if got := fmt.Sprint(res.Ev["result"]); strings.Contains(got, "tok-123") {
		t.Errorf("a world-readable file was used: %s", got)
	}
}

// Not signed in until a token is saved: the card's flow, from the host's side.
func TestSavedTokenSignsTheNextStartIn(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("NOLOGIN")
	a.mustWait("the sign-in error", func(e env) bool { return e.typ() == "result" && e.Ev["is_error"] == true })
	writeEnvFile(t, r, 0o600, "CLAUDE_CODE_OAUTH_TOKEN=tok-9\n")
	a.send(map[string]any{"type": "jeansh_restart"})
	a.mustWait("started again", func(e env) bool { return e.typ() == "relay:started" && e.Ev["resumed"] == true })
	a.user("NOLOGIN")
	a.mustWait("signed in", resultText("signed in"))
}
