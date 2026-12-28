//go:build !windows

package main

import (
	"bufio"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// Behind a terminal (here /dev/null, a character device like one) claude reads
// it itself, and Cancel is the hang-up that closing the pty sends.
func TestLoginHangUpStopsClaude(t *testing.T) {
	r := newRig(t)
	c := r.cmd("login")
	out, err := c.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Process.Kill() })
	br := bufio.NewReader(out)
	for {
		line, err := br.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(line, "https://") {
			break
		}
	}
	b, err := os.ReadFile(filepath.Join(r.state, "login.pid"))
	if err != nil {
		t.Fatal(err)
	}
	pid, _ := strconv.Atoi(string(b))
	c.Process.Signal(syscall.SIGHUP)
	done := make(chan struct{})
	go func() { br.ReadString(0); c.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(20 * time.Second):
		t.Fatal("login went on")
	}
	waitFor(t, "claude to end", 10*time.Second, func() bool { return !pidAlive(pid) })
}
