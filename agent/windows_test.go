//go:build windows

package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWindowsPathsAreAbsoluteOrHome(t *testing.T) {
	for p, want := range map[string]bool{
		`C:\Users\me\proj`: true,
		`D:/work/x`:        true,
		`\\server\share\x`: true,
		`~\proj`:           true,
		`~/proj`:           true,
		`~`:                true,
		`proj\x`:           false,
		`..\x`:             false,
		``:                 false,
	} {
		if got := validPath(p); got != want {
			t.Errorf("validPath(%q) = %v, want %v", p, got, want)
		}
	}
	if got := expandHome(`~\proj`); got != filepath.Join(home(), "proj") {
		t.Errorf(`~\proj expands to %s`, got)
	}
}

func TestWindowsDataRootIsLocalAppData(t *testing.T) {
	d := t.TempDir()
	t.Setenv("LOCALAPPDATA", d)
	if dataRoot() != filepath.Join(d, "jeansh") {
		t.Errorf("dataRoot %s", dataRoot())
	}
	if wsRoot() != filepath.Join(d, "jeansh", "workspaces") {
		t.Errorf("wsRoot %s", wsRoot())
	}
	if agentsRoot() != filepath.Join(d, "jeansh", "state", "agents") {
		t.Errorf("agentsRoot %s", agentsRoot())
	}
	t.Setenv("LOCALAPPDATA", "")
	if !strings.HasSuffix(dataRoot(), filepath.Join("AppData", "Local", "jeansh")) {
		t.Errorf("without LOCALAPPDATA the default is %s", dataRoot())
	}
}

func TestWindowsExecIsByExtension(t *testing.T) {
	d := t.TempDir()
	for name, want := range map[string]bool{"a.exe": true, "b.cmd": true, "c.txt": false, "d": false} {
		p := filepath.Join(d, name)
		os.WriteFile(p, []byte("x"), 0o600)
		if got := isExec(p); got != want {
			t.Errorf("isExec(%s) = %v, want %v", name, got, want)
		}
	}
}

// The agent's layout on disk and its detached daemon, through the real
// binary and the fake claude: the files are where the SSH side will look,
// the daemon outlives `start`, a stop over the socket ends it and claude.
func TestWindowsAgentLayoutDetachAndStop(t *testing.T) {
	r := newRig(t)
	body := wsDocJSON("ws-1")
	if out, code := r.run([]byte(body), "ws", "put", "ws-1", "--if-updated", "new"); code != 0 {
		t.Fatalf("ws put: %d %s", code, out)
	}
	if _, err := os.Stat(filepath.Join(r.wsDir(), "ws-1.json")); err != nil {
		t.Fatalf("workspace file: %v", err)
	}
	r.start("w", "t")
	for _, f := range []string{"sock", "meta.json", "log", "pid", "lock"} {
		if _, err := os.Stat(filepath.Join(r.agentDir("w", "t"), f)); err != nil {
			t.Errorf("%s: %v", f, err)
		}
	}
	if !r.alive("w", "t") {
		t.Fatal("the daemon is not running after start returned")
	}
	m, err := readMeta(r.agentDir("w", "t"))
	if err != nil || m.ClaudePid <= 0 || m.Pid <= 0 {
		t.Fatalf("meta %+v %v", m, err)
	}
	if !pidAlive(m.Pid) || !pidAlive(m.ClaudePid) {
		t.Fatalf("daemon %v / claude %v not alive", pidAlive(m.Pid), pidAlive(m.ClaudePid))
	}
	out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t")
	if code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "the daemon to go", 20*1e9, func() bool { return !pidAlive(m.Pid) })
	waitFor(t, "claude to go", 20*1e9, func() bool { return !pidAlive(m.ClaudePid) })
	if r.alive("w", "t") {
		t.Errorf("still reads as running after stop")
	}
}

// claude.env is never loaded on Windows: its owner and access cannot be
// vouched for there, so even a well-formed file gives nothing.
func TestWindowsDoesNotLoadClaudeEnv(t *testing.T) {
	p := filepath.Join(t.TempDir(), "claude.env")
	if err := os.WriteFile(p, []byte("CLAUDE_CODE_OAUTH_TOKEN=tok\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := loadClaudeEnv(p, os.Getuid()); got != nil {
		t.Errorf("claude.env was loaded on Windows: %v", got)
	}
	if claudeEnvSupported {
		t.Error("claudeEnvSupported is true on Windows")
	}
}
