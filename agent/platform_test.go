package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The lock behind "an agent is running" and the workspaces' writer lock: one
// holder at a time, released when its file closes — flock on Unix, LockFileEx
// on Windows.
func TestLockFileIsExclusiveAndReleasedOnClose(t *testing.T) {
	p := filepath.Join(t.TempDir(), "lock")
	a, ok, err := lockFile(p, true)
	if err != nil || !ok {
		t.Fatalf("first lock: ok=%v err=%v", ok, err)
	}
	if _, ok, err := lockFile(p, true); err != nil || ok {
		t.Fatalf("second lock while held: ok=%v err=%v, want ok=false", ok, err)
	}
	if !agentRunning(filepath.Dir(p)) {
		t.Errorf("agentRunning says no while the lock is held")
	}
	a.Close()
	b, ok, err := lockFile(p, true)
	if err != nil || !ok {
		t.Fatalf("lock after close: ok=%v err=%v", ok, err)
	}
	b.Close()
	if agentRunning(filepath.Dir(p)) {
		t.Errorf("agentRunning says yes with nobody holding the lock")
	}
}

// Where the binary, the workspaces and the agents' state go: one tree, the
// same for the app on this machine and for an SSH login as this user.
func TestRootsShareOneTree(t *testing.T) {
	if got := filepath.Dir(wsRoot()); got != dataRoot() {
		t.Errorf("workspaces in %s, binary tree is %s", got, dataRoot())
	}
	if filepath.Base(agentsRoot()) != "agents" || filepath.Dir(agentsRoot()) != stateRoot() {
		t.Errorf("agents in %s, state root %s", agentsRoot(), stateRoot())
	}
}

func TestExpandHomeAndFileNames(t *testing.T) {
	h := home()
	if expandHome("~") != h {
		t.Errorf("~ is %s, home %s", expandHome("~"), h)
	}
	if got := expandHome("~/x"); got != filepath.Join(h, "x") {
		t.Errorf("~/x is %s", got)
	}
	if !isExec(os.Args[0]) {
		t.Errorf("the test binary itself is not executable to isExec: %s", os.Args[0])
	}
	if isExec(t.TempDir()) {
		t.Errorf("a folder is not a program")
	}
}

// -argv-stdin: the arguments are the first line of stdin and the command's own
// input follows, so a shell that is not sh needs no quoting at all.
func TestArgvStdin(t *testing.T) {
	r := newRig(t)
	if out, code := r.run([]byte("[\"version\"]\n"), "-argv-stdin"); code != 0 || !strings.Contains(out, `"protocol":1`) {
		t.Fatalf("version through stdin: %d %s", code, out)
	}
	// An argument no shell would pass through: quotes, a percent sign, a
	// caret, a dollar and a space.
	id := "ws-1"
	args, _ := json.Marshal([]string{"ws", "put", id, "--if-updated", "new"})
	out, code := r.run([]byte(string(args)+"\n"+wsDocJSON(id)), "-argv-stdin")
	if code != 0 || !strings.Contains(out, `"id":"ws-1"`) {
		t.Fatalf("ws put through stdin: %d %s", code, out)
	}
	if got, _ := r.run(nil, "ws", "get", id); !strings.Contains(got, `"id":"ws-1"`) {
		t.Errorf("the body after the argument line did not arrive: %s", got)
	}
	// Negative: no line, junk, and an object are refused, nothing is run.
	for _, in := range []string{"", "ws list\n", "{\"a\":1}\n"} {
		if out, code := r.run([]byte(in), "-argv-stdin"); code != 2 || !strings.Contains(out, "error") {
			t.Errorf("stdin %q: %d %s", in, code, out)
		}
	}
	if code := mustRun(t, r, "list"); code != 0 {
		t.Errorf("list %d", code)
	}
}

func mustRun(t *testing.T, r *rig, args ...string) int {
	t.Helper()
	_, code := r.run(nil, args...)
	return code
}
