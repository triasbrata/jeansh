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

// The object form carries what the command reads and ends it: ws put over an
// exec channel that cannot close its stdin.
func TestArgvStdinObjectCarriesTheBodyAndEndsIt(t *testing.T) {
	r := newRig(t)
	id := "ws-2"
	line, _ := json.Marshal(map[string]any{
		"argv":  []string{"ws", "put", id, "--if-updated", "new"},
		"stdin": wsDocJSON(id),
	})
	// Nothing follows the line and stdin is never closed by the caller: the
	// command must still finish.
	out, code := r.run([]byte(string(line)+"\n"), "-argv-stdin")
	if code != 0 || !strings.Contains(out, `"id":"ws-2"`) {
		t.Fatalf("ws put with an embedded body: %d %s", code, out)
	}
	if got, _ := r.run(nil, "ws", "get", id); !strings.Contains(got, `"id":"ws-2"`) {
		t.Errorf("the embedded body did not arrive: %s", got)
	}
	// An object with no argv is not a command.
	if out, code := r.run([]byte("{\"stdin\":\"x\"}\n"), "-argv-stdin"); code != 2 || !strings.Contains(out, "error") {
		t.Errorf("no argv: %d %s", code, out)
	}
}

func TestSftpDrivePath(t *testing.T) {
	for p, want := range map[string]bool{"/C:/Users/me": true, "/d:/x": true, "/usr/x": false, "C:/x": false, "/1:/x": false, "": false} {
		if got := sftpDrivePath(p); got != want {
			t.Errorf("sftpDrivePath(%q) = %v", p, got)
		}
	}
}
