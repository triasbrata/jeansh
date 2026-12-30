//go:build !windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// What is left of a relay started inside a tmux server once that server has
// ended (#1156): it has no pane and lives on, and the agent goes on with it.
// With a real tmux, on a server whose socket is in the rig's own home.
func TestARelayWhosePaneHasGoneIsAttachedSleptAndEnded(t *testing.T) {
	tmux := findTmux()
	if tmux == "" {
		t.Skip("no tmux here")
	}
	r := newRig(t, "JEANSH_AGENT_VIA=tmux")
	sockets := filepath.Join(r.home, "tmux-"+strconv.Itoa(os.Getuid()))
	if err := os.Mkdir(sockets, 0o700); err != nil {
		t.Fatal(err)
	}
	// -S, and the rig's environment alone: this server and no other.
	try := func(args ...string) (string, error) {
		c := exec.Command(tmux, append([]string{"-S", filepath.Join(sockets, "default")}, args...)...)
		c.Env = r.env
		out, err := c.CombinedOutput()
		return strings.TrimSpace(string(out)), err
	}
	run := func(args ...string) string {
		t.Helper()
		out, err := try(args...)
		if err != nil {
			t.Fatalf("tmux %v: %v: %s", args, err, out)
		}
		return out
	}
	// Its sessions gone, a server ends by itself.
	t.Cleanup(func() {
		try("kill-session", "-t", "=hold")
		try("kill-session", "-t", "=jeansh-relay-w-t2")
	})

	run("new-session", "-d", "-s", "hold")
	sid := r.start("w", "t", "--idle", "0")
	relay, err := strconv.Atoi(run("display", "-p", "-t", "=jeansh-relay-w-t:", "#{pane_pid}"))
	if err != nil {
		t.Fatal(err)
	}
	a := r.attach("A")
	a.user("one")
	a.mustWait("answer", resultText("echo: one"))

	run("kill-session", "-t", "=jeansh-relay-w-t")
	run("kill-session", "-t", "=hold")
	waitFor(t, "the server ended", 10*time.Second, func() bool {
		_, err := try("list-sessions")
		return err != nil
	})
	// Long enough for the hang-up to have ended what it ends.
	time.Sleep(500 * time.Millisecond)
	if !pidAlive(relay) {
		t.Fatal("the relay ended with its pane")
	}

	// A new server starts, and it has none of this relay.
	run("new-session", "-d", "-s", "hold")
	if again := r.start("w", "t"); again != sid {
		t.Errorf("a new session %q, was %q", again, sid)
	}
	b := r.attach("B", "--from", "0")
	b.mustWait("the conversation", resultText("echo: one"))
	b.user("two")
	b.mustWait("answer with no pane", resultText("echo: two"))

	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 || !strings.Contains(out, `"ok":true`) {
		t.Fatalf("sleep: %d %s", code, out)
	}
	b.mustWait("sleeping", relayIs("sleeping"))
	b.user("three")
	b.mustWait("woken", resultText("echo: three"))

	// Another agent goes into the new server.
	r.start("w", "t2")
	run("has-session", "-t", "=jeansh-relay-w-t2")

	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 || !strings.Contains(out, `"was_alive":true`) {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "the relay ended", 10*time.Second, func() bool { return !pidAlive(relay) })
}
