package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Bringing a session into Wren (#1147): what `import adopt` does around the
// stop.

// setState rewrites the fake claude's row of session.
func (r *rig) setState(session, state, status string) {
	b, _ := os.ReadFile(r.agentsFile())
	var rows []map[string]any
	json.Unmarshal(b, &rows)
	for _, row := range rows {
		if row["sessionId"] == session {
			row["state"], row["status"] = state, status
		}
	}
	b, _ = json.Marshal(rows)
	os.WriteFile(r.agentsFile(), b, 0o600)
}

func TestImportAdoptRefusesATurnBegunSinceTheQuestion(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	// The app asked while it was idle, so it passes --stop alone.
	r.setState(sIdle, "working", "busy")
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 4 || !strings.Contains(out, `"busy":true`) {
		t.Fatalf("adopt of a session that began a turn: %d %s", code, out)
	}
	if r.stops() != "" || r.alive("w", "t") {
		t.Errorf("stopped %q, started %v", r.stops(), r.alive("w", "t"))
	}
}

func TestImportAdoptFailedStartAfterTheStopCanBeRepeated(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	// The agent's folder cannot be made: the start fails once the session has
	// been stopped.
	os.MkdirAll(filepath.Join(r.agentsRoot(), "w"), 0o700)
	os.WriteFile(filepath.Join(r.agentsRoot(), "w", "t"), nil, 0o600)
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code == 0 || r.stops() != "i3" {
		t.Fatalf("failed start: %d %s stops=%q", code, out, r.stops())
	}
	out, _ = r.run(nil, "import", "status", "--session", sIdle)
	if !strings.Contains(out, `"live":false`) || !strings.Contains(out, `"found":true`) {
		t.Errorf("after the failed start: %s", out)
	}
	// Going on needs no --stop.
	out, code = r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "again")
	if code != 0 || !r.alive("w", "again") {
		t.Fatalf("adopt again: %d %s", code, out)
	}
}

func TestImportAdoptStopsNothingForAGoneFolder(t *testing.T) {
	r := newRig(t)
	_, dirB := r.setupImport()
	if err := os.RemoveAll(dirB); err != nil {
		t.Fatal(err)
	}
	out, code := r.run(nil, "import", "adopt", "--session", sIdle, "--ws", "w", "--tab", "t", "--stop")
	if code != 2 || r.stops() != "" || !strings.Contains(out, "nothing was stopped") {
		t.Errorf("adopt into a gone folder: %d %s stops=%q", code, out, r.stops())
	}
}

func TestImportAdoptNeverRunsASecondCopy(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "a")
	if code != 0 {
		t.Fatalf("adopt: %d %s", code, out)
	}
	out, code = r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "b")
	if code != 2 || !strings.Contains(out, "w/a") || r.alive("w", "b") {
		t.Errorf("a second agent on one session: %d %s", code, out)
	}
	// The same agent again is the same copy.
	if out, code := r.run(nil, "import", "adopt", "--session", sDone, "--ws", "w", "--tab", "a"); code != 0 {
		t.Errorf("the same agent again: %d %s", code, out)
	}
	if out, _ := r.run(nil, "import", "list"); !strings.Contains(out, `"home":`) {
		t.Errorf("no home in the list: %s", out)
	}
}
