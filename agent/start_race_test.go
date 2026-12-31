//go:build !windows

// Not on Windows: there Process.Release and Wait share nothing unguarded, so
// there is no race for the detector to see.

package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// raceHelper is jeansh-agent built with the race detector, which needs cgo. Ask
// for it before the rig: the rig's cleanup still runs it.
func raceHelper(t *testing.T) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "jeansh-agent")
	c := exec.Command("go", "build", "-race", "-o", bin, ".")
	c.Env = append(os.Environ(), "CGO_ENABLED=1")
	if out, err := c.CombinedOutput(); err != nil {
		t.Fatalf("go build -race: %v\n%s", err, out)
	}
	return bin
}

// raceFree runs the command and wants no word from the race detector.
func raceFree(t *testing.T, r *rig, args ...string) {
	t.Helper()
	c := r.cmd(args...)
	var out, errs bytes.Buffer
	c.Stdout, c.Stderr = &out, &errs
	if err := c.Run(); err != nil || strings.Contains(errs.String(), "DATA RACE") {
		t.Fatalf("%s: %v %s\n%s", args[0], err, out.String(), errs.String())
	}
}

func TestStartingARelayHasNoDataRace(t *testing.T) {
	bin := raceHelper(t)

	t.Run("start", func(t *testing.T) {
		r := newRig(t)
		r.bin = bin
		cwd := filepath.Join(r.home, "proj")
		if err := os.MkdirAll(cwd, 0o755); err != nil {
			t.Fatal(err)
		}
		raceFree(t, r, "start", "--ws", "w", "--tab", "t", "--cwd", cwd)
	})

	t.Run("replacement", func(t *testing.T) {
		r, sid, _ := oldSleeper(t)
		r.bin = bin
		before := r.meta()
		raceFree(t, r, "list")
		replaced(t, r, sid, before)
	})
}
