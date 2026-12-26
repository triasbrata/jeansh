//go:build !windows

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// asleep starts an agent in mode, gives it one turn and puts it to sleep.
func (r *rig) asleep(mode string) *attached {
	r.t.Helper()
	r.start("w", "t", "--permission-mode", mode)
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	waitFor(r.t, "sleep", 10*time.Second, func() bool {
		_, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		return code == 0
	})
	a.mustWait("sleeping", relayIs("sleeping"))
	return a
}

// A mode picked while claude wakes, after the arguments of the claude coming up
// were built, is the mode its turn runs under.
func TestModePickedWhileWakingIsTheOneThatRuns(t *testing.T) {
	for _, c := range []struct {
		name, from, to string
		pick           map[string]any
	}{
		{"live change", "bypassPermissions", "default",
			ctl("m-1", "set_permission_mode", map[string]any{"mode": "default"})},
		{"restart", "default", "bypassPermissions",
			map[string]any{"type": "jeansh_restart", "permission_mode": "bypassPermissions"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			argsFile := filepath.Join(t.TempDir(), "args")
			r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
			a := r.asleep(c.from)
			old := a.count(isType("system"))

			// startChild reads the hooks file after it has put the mode into
			// claude's arguments: a pipe in its place holds it right there.
			hooks := filepath.Join(r.dataDir(), "claude-hooks.json")
			if err := os.Remove(hooks); err != nil {
				t.Fatal(err)
			}
			if err := syscall.Mkfifo(hooks, 0o600); err != nil {
				t.Fatal(err)
			}
			a.user("again")
			var held *os.File
			// Opens for writing only once somebody reads it.
			waitFor(t, "claude's arguments to be built", 10*time.Second, func() bool {
				f, err := os.OpenFile(hooks, os.O_WRONLY|syscall.O_NONBLOCK, 0)
				held = f
				return err == nil
			})
			defer held.Close()

			a.send(c.pick)
			a.mustWait("the pick", func(e env) bool {
				return settingsChanged("permission_mode", c.to)(e) || e.typ() == "relay:rejected"
			})
			if n := a.count(relayIs("rejected")); n != 0 {
				t.Errorf("the pick was refused")
			}
			held.Close()
			a.mustWait("the queued message's answer", resultText("echo: again"))

			inits := 0
			for _, e := range a.snapshot() {
				if e.typ() != "system" || e.Ev["subtype"] != "init" {
					continue
				}
				if inits++; inits > old && e.Ev["permissionMode"] != c.to {
					t.Errorf("a turn ran in %v, want %s", e.Ev["permissionMode"], c.to)
				}
			}
			if args := lastArgs(t, argsFile); !strings.Contains(args, "--permission-mode\n"+c.to) {
				t.Errorf("claude runs with:\n%s", args)
			}
			if m, _ := readMetaFor(r, "w", "t"); m.PermMode != c.to {
				t.Errorf("meta %q", m.PermMode)
			}
			if n := a.count(resultText("echo: again")); n != 1 {
				t.Errorf("answered %d times", n)
			}
		})
	}
}

// Once the queued message is with the claude coming up its turn runs under that
// claude's mode, so a pick is refused rather than only announced.
func TestModePickedAfterTheMessageWasHandedOverIsRefused(t *testing.T) {
	dir := t.TempDir()
	hold := filepath.Join(dir, "hold")
	// A claude that reads nothing while the hold file is there.
	script := "#!/bin/sh\n[ \"$1\" = --version ] || while [ -e " + shellQuote(hold) + " ]; do sleep 0.05; done\nexec " +
		shellQuote(filepath.Join(fakeDir, "claude")) + " \"$@\"\n"
	if err := os.WriteFile(filepath.Join(dir, "claude"), []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	r := newRig(t)
	for i, kv := range r.env {
		if strings.HasPrefix(kv, "PATH=") {
			r.env[i] = "PATH=" + dir + ":" + strings.TrimPrefix(kv, "PATH=")
		}
	}
	a := r.asleep("acceptEdits")
	if err := os.WriteFile(hold, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Remove(hold) })
	started := a.count(relayIs("started"))
	// Larger than a pipe holds, so it is still being handed over.
	big := "big " + strconv.Itoa(1) + strings.Repeat("x", 1<<20)
	a.user(big)
	waitFor(t, "claude to start", 10*time.Second, func() bool { return a.count(relayIs("started")) > started })

	for i, pick := range []map[string]any{
		ctl("m-1", "set_permission_mode", map[string]any{"mode": "plan"}),
		{"type": "jeansh_restart", "permission_mode": "plan"},
	} {
		a.send(pick)
		waitFor(t, fmt.Sprintf("refusal %d", i+1), 10*time.Second, func() bool {
			return a.count(relayIs("rejected")) > i || a.count(relayIs("settings_changed")) > 0
		})
	}
	if n := a.count(relayIs("settings_changed")); n != 0 {
		t.Errorf("a pick that no turn runs under was announced")
	}
	if m, _ := readMetaFor(r, "w", "t"); m.PermMode != "acceptEdits" {
		t.Errorf("meta %q", m.PermMode)
	}
	os.Remove(hold)
	a.mustWait("the answer", func(e env) bool { return e.typ() == "result" })
}
