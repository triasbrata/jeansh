//go:build !windows

package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLaunchViaChoosesTmuxOnAMacWithAServer(t *testing.T) {
	cases := []struct {
		goos, mode string
		server     bool
		want       string
	}{
		{"darwin", "", true, viaTmux},
		{"darwin", "auto", true, viaTmux},
		{"darwin", "", false, viaDirect}, // no server: the path as before
		{"linux", "", true, viaDirect},   // only a Mac has the Keychain problem
		{"linux", "auto", true, viaDirect},
		{"windows", "", true, viaDirect},
		{"darwin", "direct", true, viaDirect}, // never, when told so
		{"linux", "tmux", true, viaTmux},      // anywhere, when asked
		{"darwin", "tmux", false, viaDirect},  // asked, but nothing to ask
	}
	for _, c := range cases {
		if got := launchVia(c.goos, c.mode, c.server); got != c.want {
			t.Errorf("launchVia(%q, %q, server=%v) = %q, want %q", c.goos, c.mode, c.server, got, c.want)
		}
	}
}

func TestTmuxRelayCommandQuotesEveryWord(t *testing.T) {
	cmd := tmuxRelayCommand("/opt/it's/jeansh-agent", []string{"_serve", "--cwd", "/a b/$(touch x)", "--name", "it's"}, "/h/agent.err")
	for _, want := range []string{
		`'/opt/it'\''s/jeansh-agent'`,
		`'/a b/$(touch x)'`,
		`'it'\''s'`,
		`>>'/h/agent.err' 2>&1`,
	} {
		if !strings.Contains(cmd, want) {
			t.Errorf("command %q lacks %s", cmd, want)
		}
	}
	if !strings.HasPrefix(cmd, "exec env ") {
		t.Errorf("command should exec through env: %q", cmd)
	}
}

const fakeTmux = `#!/bin/sh
echo "$@" >> "$FAKE_TMUX_DIR/log"
case "$1" in
list-sessions) [ -f "$FAKE_TMUX_DIR/up" ]; exit $? ;;
kill-session) exit 0 ;;
new-session)
  for a; do cmd="$a"; done
  touch "$FAKE_TMUX_DIR/live"
  ( sh -c "$cmd"; rm -f "$FAKE_TMUX_DIR/live" ) </dev/null >/dev/null 2>&1 &
  exit 0 ;;
has-session) [ -f "$FAKE_TMUX_DIR/live" ]; exit $? ;;
esac
exit 0
`

// tmuxRig is a rig whose PATH has a stand-in tmux first, with or without a server.
func tmuxRig(t *testing.T, server bool, extra ...string) (*rig, string) {
	t.Helper()
	dir, err := os.MkdirTemp("", "ftmux")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	bin := filepath.Join(dir, "bin")
	os.MkdirAll(bin, 0o755)
	if err := os.WriteFile(filepath.Join(bin, "tmux"), []byte(fakeTmux), 0o755); err != nil {
		t.Fatal(err)
	}
	if server {
		os.WriteFile(filepath.Join(dir, "up"), nil, 0o600)
	}
	r := newRig(t, append([]string{"FAKE_TMUX_DIR=" + dir}, extra...)...)
	for i, kv := range r.env {
		if strings.HasPrefix(kv, "PATH=") {
			r.env[i] = "PATH=" + bin + ":" + strings.TrimPrefix(kv, "PATH=")
		}
	}
	return r, dir
}

func tmuxLog(dir string) string {
	b, _ := os.ReadFile(filepath.Join(dir, "log"))
	return string(b)
}

func TestStartInsideTheRunningTmuxServer(t *testing.T) {
	r, dir := tmuxRig(t, true, "JEANSH_AGENT_VIA=tmux")
	sid := r.start("w", "t")
	if sid == "" || !r.alive("w", "t") {
		t.Fatalf("the agent is not running (sid %q)", sid)
	}
	log := tmuxLog(dir)
	if !strings.Contains(log, "new-session -d -s jeansh-relay-w-t") {
		t.Errorf("the relay was not started in tmux:\n%s", log)
	}
	if !strings.Contains(log, "kill-session -t =jeansh-relay-w-t") {
		t.Errorf("a leftover session of the agent is not cleared first:\n%s", log)
	}
}

func TestStartFallsBackToTheDirectPathWithNoTmuxServer(t *testing.T) {
	r, dir := tmuxRig(t, false, "JEANSH_AGENT_VIA=tmux")
	r.start("w", "t")
	if !r.alive("w", "t") {
		t.Fatal("the agent is not running")
	}
	if strings.Contains(tmuxLog(dir), "new-session") {
		t.Errorf("tmux was used with no server:\n%s", tmuxLog(dir))
	}
}

func TestStartDirectWhenToldTo(t *testing.T) {
	r, dir := tmuxRig(t, true, "JEANSH_AGENT_VIA=direct")
	r.start("w", "t")
	if !r.alive("w", "t") {
		t.Fatal("the agent is not running")
	}
	if strings.Contains(tmuxLog(dir), "new-session") {
		t.Errorf("tmux was used though --via direct:\n%s", tmuxLog(dir))
	}
}

func TestViaFlagOverridesTheEnvironment(t *testing.T) {
	r, dir := tmuxRig(t, true, "JEANSH_AGENT_VIA=direct")
	r.start("w", "t", "--via", "tmux")
	if !strings.Contains(tmuxLog(dir), "new-session") {
		t.Errorf("--via tmux did not use tmux:\n%s", tmuxLog(dir))
	}
}
