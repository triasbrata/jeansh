package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A relay that dies while starting is said with its own reason, not waited out.
func TestStartSaysARelayThatDiedEarly(t *testing.T) {
	r := newRig(t)
	cwd := filepath.Join(r.home, "proj")
	// A folder where the socket goes: the relay cannot listen, and leaves.
	for _, d := range []string{cwd, filepath.Join(r.agentDir("w", "t"), "sock", "in")} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	c := r.cmd("start", "--ws", "w", "--tab", "t", "--cwd", cwd)
	var out bytes.Buffer
	c.Stdout = &out
	if err := c.Run(); err == nil || !strings.Contains(out.String(), "cannot listen") {
		t.Errorf("start: %v %s", err, out.String())
	}
}
