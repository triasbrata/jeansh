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
