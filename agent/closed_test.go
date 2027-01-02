package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A closed agent's conversation: claude does not list it, so `import list` has
// it from what `ws put` took off, and `import adopt` resumes it.
func TestClosedAgentIsListedAndAdoptedAgain(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	const spoke, silent = "77777777-7777-4777-8777-777777777777", "88888888-8888-4888-8888-888888888888"
	logs := filepath.Join(r.home, ".claude", "projects", "p")
	os.MkdirAll(logs, 0o700)
	os.WriteFile(filepath.Join(logs, spoke+".jsonl"), []byte("{}\n"), 0o600)
	doc := func(tabs ...string) []byte {
		return []byte(wsV2JSON("w", fmt.Sprintf(`{"id":"p","name":"p","path":%q,"tabs":[%s]}`, dirA, strings.Join(tabs, ","))))
	}
	tab := func(id, name, session string) string {
		return fmt.Sprintf(`{"id":%q,"name":%q,"session":%q}`, id, name, session)
	}
	listed := func() map[string]string {
		out, code := r.run(nil, "import", "list")
		if code != 0 {
			t.Fatalf("import list: %d %s", code, out)
		}
		var l struct {
			Groups []struct {
				Cwd      string
				Sessions []struct{ SessionID, Name, State string }
			}
		}
		if err := json.Unmarshal([]byte(out), &l); err != nil {
			t.Fatal(err)
		}
		got := map[string]string{}
		for _, g := range l.Groups {
			for _, s := range g.Sessions {
				if s.SessionID == spoke || s.SessionID == silent {
					got[s.SessionID] = g.Cwd + " " + s.Name + " " + s.State
				}
			}
		}
		return got
	}
	put := func(body []byte) {
		if out, code := r.run(body, "ws", "put", "w"); code != 0 {
			t.Fatalf("put: %d %s", code, out)
		}
	}

	put(doc(tab("a", "Hello", spoke), tab("b", "Never used", silent)))
	if got := listed(); len(got) != 0 {
		t.Errorf("open agents listed: %v", got)
	}
	put(doc())
	if got := listed(); len(got) != 1 || got[spoke] != dirA+" Hello done" {
		t.Errorf("closed agents listed: %v", got)
	}
	out, code := r.run(nil, "import", "adopt", "--session", spoke, "--ws", "w", "--tab", "again")
	if code != 0 || !strings.Contains(out, spoke) {
		t.Fatalf("adopt: %d %s", code, out)
	}
	if m, _ := readMetaFor(r, "w", "again"); m.SessionID != spoke || m.Cwd != dirA || m.Name != "Hello" {
		t.Errorf("meta %+v", m)
	}
	a := r.attachArgs([]string{"attach", "--ws", "w", "--tab", "again", "--label", "A"})
	a.mustWait("resumed start", func(e env) bool { return e.typ() == "relay:started" && e.Ev["resumed"] == true })
	if out, code := r.run(nil, "import", "adopt", "--session", silent, "--ws", "w", "--tab", "s"); code != 2 {
		t.Errorf("a session with no conversation was adopted: %d %s", code, out)
	}
}

// The workspace is saved by the time closed.json is written: one that cannot be
// is no failure of the close.
func TestWsPutSucceedsWhenClosedCannotBeWritten(t *testing.T) {
	r := newRig(t)
	doc := func(tabs string) []byte {
		return []byte(wsV2JSON("w", `{"id":"p","name":"p","path":"/srv/p","tabs":[`+tabs+`]}`))
	}
	if out, code := r.run(doc(`{"id":"a","name":"a","session":"77777777-7777-4777-8777-777777777777"}`), "ws", "put", "w"); code != 0 {
		t.Fatalf("put: %d %s", code, out)
	}
	// A folder where the file goes: it cannot be replaced.
	stored, _ := r.run(nil, "ws", "list")
	if err := os.MkdirAll(filepath.Join(r.home, ".local", "share", "jeansh", "closed.json", "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	out, code := r.run(doc(""), "ws", "put", "w")
	if code != 0 || strings.Contains(out, `"error"`) {
		t.Fatalf("put: %d %s", code, out)
	}
	after, _ := r.run(nil, "ws", "list")
	if stored == after || strings.Contains(after, `"id":"a"`) {
		t.Errorf("the close was not saved: %s", after)
	}
}

// `ws delete` notes the workspace's agents in closed.json, so `import list`
// offers them again and `import adopt` resumes them.
func TestWsDeleteRecordsClosedAgents(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	const spoke, silent = "77777777-7777-4777-8777-777777777777", "88888888-8888-4888-8888-888888888888"
	logs := filepath.Join(r.home, ".claude", "projects", "p")
	os.MkdirAll(logs, 0o700)
	os.WriteFile(filepath.Join(logs, spoke+".jsonl"), []byte("{}\n"), 0o600)
	doc := []byte(wsV2JSON("w", fmt.Sprintf(
		`{"id":"p","name":"p","path":%q,"tabs":[{"id":"a","name":"Hello","session":%q},{"id":"b","name":"Never used","session":%q}]}`,
		dirA, spoke, silent,
	)))
	if out, code := r.run(doc, "ws", "put", "w"); code != 0 {
		t.Fatalf("put: %d %s", code, out)
	}
	if out, code := r.run(nil, "ws", "delete", "w"); code != 0 || !strings.Contains(out, `"deleted":true`) {
		t.Fatalf("ws delete: %d %s", code, out)
	}
	out, code := r.run(nil, "import", "list")
	if code != 0 {
		t.Fatalf("import list: %d %s", code, out)
	}
	var l struct {
		Groups []struct {
			Cwd      string
			Sessions []struct{ SessionID, Name, State string }
		}
	}
	if err := json.Unmarshal([]byte(out), &l); err != nil {
		t.Fatal(err)
	}
	found := map[string]string{}
	for _, g := range l.Groups {
		for _, s := range g.Sessions {
			if s.SessionID == spoke || s.SessionID == silent {
				found[s.SessionID] = g.Cwd + " " + s.Name + " " + s.State
			}
		}
	}
	if len(found) != 1 || found[spoke] != dirA+" Hello done" {
		t.Fatalf("closed agents after ws delete: %v", found)
	}
	out, code = r.run(nil, "import", "adopt", "--session", spoke, "--ws", "w2", "--tab", "again")
	if code != 0 || !strings.Contains(out, spoke) {
		t.Fatalf("adopt after ws delete: %d %s", code, out)
	}
	if m, _ := readMetaFor(r, "w2", "again"); m.SessionID != spoke || m.Cwd != dirA || m.Name != "Hello" {
		t.Errorf("meta %+v", m)
	}
}

// The workspace is deleted even when closed.json cannot be written.
func TestWsDeleteSucceedsWhenClosedCannotBeWritten(t *testing.T) {
	r := newRig(t)
	doc := []byte(wsV2JSON("w", `{"id":"p","name":"p","path":"/srv/p","tabs":[{"id":"a","name":"a","session":"77777777-7777-4777-8777-777777777777"}]}`))
	if out, code := r.run(doc, "ws", "put", "w"); code != 0 {
		t.Fatalf("put: %d %s", code, out)
	}
	if err := os.MkdirAll(filepath.Join(r.home, ".local", "share", "jeansh", "closed.json", "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	out, code := r.run(nil, "ws", "delete", "w")
	if code != 0 || !strings.Contains(out, `"deleted":true`) {
		t.Fatalf("ws delete: %d %s", code, out)
	}
	if after, _ := r.run(nil, "ws", "list"); strings.Contains(after, `"id":"w"`) {
		t.Errorf("workspace still listed after ws delete: %s", after)
	}
}

// When `claude agents` fails, `import list` still offers closed conversations
// from closed.json and `import adopt` still resumes them.
func TestImportListAndAdoptClosedWhenClaudeAgentsFails(t *testing.T) {
	r := newRig(t)
	dirA, _ := r.setupImport()
	const spoke, unknown = "77777777-7777-4777-8777-777777777777", "99999999-9999-4999-8999-999999999999"
	logs := filepath.Join(r.home, ".claude", "projects", "p")
	os.MkdirAll(logs, 0o700)
	os.WriteFile(filepath.Join(logs, spoke+".jsonl"), []byte("{}\n"), 0o600)

	// Wrapper claude: fail `agents`, delegate everything else to fakeDir/claude.
	binDir := t.TempDir()
	wrapper := filepath.Join(binDir, "claude")
	script := fmt.Sprintf("#!/bin/sh\nif [ \"$1\" = \"agents\" ]; then\n  echo \"boom\" >&2\n  exit 1\nfi\nexec %q \"$@\"\n", filepath.Join(fakeDir, "claude"))
	if err := os.WriteFile(wrapper, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	for i, kv := range r.env {
		if strings.HasPrefix(kv, "PATH=") {
			r.env[i] = "PATH=" + binDir + ":" + strings.TrimPrefix(kv, "PATH=")
		}
	}

	// With no closed conversations, `import list` still fails.
	if out, code := r.run(nil, "import", "list"); code == 0 {
		t.Fatalf("expected import list failure with no closed sessions, got: %s", out)
	}

	// Record a closed session via ws put + ws delete.
	doc := []byte(wsV2JSON("w", fmt.Sprintf(`{"id":"p","name":"p","path":%q,"tabs":[{"id":"a","name":"Saved","session":%q}]}`, dirA, spoke)))
	if out, code := r.run(doc, "ws", "put", "w"); code != 0 {
		t.Fatalf("put: %d %s", code, out)
	}
	if out, code := r.run(nil, "ws", "delete", "w"); code != 0 {
		t.Fatalf("ws delete: %d %s", code, out)
	}

	// `import list` succeeds and offers the closed conversation.
	out, code := r.run(nil, "import", "list")
	if code != 0 {
		t.Fatalf("import list with closed session failed (%d): %s", code, out)
	}
	var l struct {
		Groups []struct {
			Cwd      string
			Sessions []struct{ SessionID, Name, State string }
		}
	}
	if err := json.Unmarshal([]byte(out), &l); err != nil {
		t.Fatalf("decode import list: %v\n%s", err, out)
	}
	if len(l.Groups) != 1 || l.Groups[0].Cwd != dirA || len(l.Groups[0].Sessions) != 1 ||
		l.Groups[0].Sessions[0].SessionID != spoke || l.Groups[0].Sessions[0].Name != "Saved" ||
		l.Groups[0].Sessions[0].State != "done" {
		t.Fatalf("unexpected import list output: %s", out)
	}

	// `import adopt` resumes the closed session even though `claude agents` fails.
	out, code = r.run(nil, "import", "adopt", "--session", spoke, "--ws", "w2", "--tab", "back")
	if code != 0 || !strings.Contains(out, spoke) {
		t.Fatalf("import adopt closed session failed (%d): %s", code, out)
	}
	if m, _ := readMetaFor(r, "w2", "back"); m.SessionID != spoke || m.Cwd != dirA || m.Name != "Saved" {
		t.Errorf("meta %+v", m)
	}

	// A session not in closed.json still fails when `claude agents` fails.
	if out, code := r.run(nil, "import", "adopt", "--session", unknown, "--ws", "w2", "--tab", "miss"); code == 0 {
		t.Fatalf("expected import adopt failure for unknown session, got: %s", out)
	}
}
