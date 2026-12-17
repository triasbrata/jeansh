package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A transcript as Claude Code writes one: lines of many types, a sidechain, a
// line that is only a piece.
func (r *rig) writeTranscript(session string, lines []string) {
	dir := filepath.Join(r.home, ".claude", "projects", "-some-project")
	os.MkdirAll(dir, 0o755)
	os.WriteFile(filepath.Join(dir, session+".jsonl"), []byte(strings.Join(lines, "\n")+"\n"), 0o600)
}

func TestTranscriptPrintsTheConversationOnly(t *testing.T) {
	r := newRig(t)
	r.writeTranscript(sDone, []string{
		`{"type":"summary","summary":"x"}`,
		`{"type":"user","uuid":"u1","message":{"role":"user","content":"hello there"}}`,
		`{"type":"assistant","uuid":"a1","message":{"role":"assistant","model":"claude-x","content":[{"type":"text","text":"hi"}]}}`,
		`{"type":"assistant","isSidechain":true,"uuid":"s1","message":{"role":"assistant","content":"sub-agent"}}`,
		`{"type":"system","subtype":"x"}`,
		`{"type":"user","uuid":"u2","message":{"role":"user","content":"second"}}`,
	})
	out, code := r.run(nil, "transcript", "--session", sDone)
	if code != 0 {
		t.Fatalf("transcript: %d %s", code, out)
	}
	lines := strings.Split(out, "\n")
	if len(lines) != 3 {
		t.Fatalf("want the 3 conversation lines, got %d: %s", len(lines), out)
	}
	for i, want := range []string{"u1", "a1", "u2"} {
		var l struct{ UUID string }
		if err := json.Unmarshal([]byte(lines[i]), &l); err != nil || l.UUID != want {
			t.Errorf("line %d: %s", i, lines[i])
		}
	}
}

func TestTranscriptTailDropsTheCutLineAndAnyHugeOne(t *testing.T) {
	r := newRig(t)
	var lines []string
	for i := 0; i < 50; i++ {
		lines = append(lines, fmt.Sprintf(`{"type":"user","uuid":"u%d","message":{"role":"user","content":"%s"}}`, i, strings.Repeat("x", 200)))
	}
	lines = append(lines, `{"type":"user","uuid":"huge","message":{"role":"user","content":"`+strings.Repeat("y", transcriptMaxLine+10)+`"}}`)
	lines = append(lines, `{"type":"user","uuid":"last","message":{"role":"user","content":"end"}}`)
	r.writeTranscript(sDone, lines)
	out, _ := r.run(nil, "transcript", "--session", sDone, "--max", "3000")
	if !strings.Contains(out, `"last"`) {
		t.Error("the tail lost its last line")
	}
	if strings.Contains(out, `"huge"`) {
		t.Error("an oversized line was printed")
	}
	if strings.Contains(out, `"u0"`) {
		t.Error("the tail went back past --max")
	}
	for _, l := range strings.Split(out, "\n") {
		var v map[string]any
		if json.Unmarshal([]byte(l), &v) != nil {
			t.Errorf("a cut line was printed: %.60s", l)
		}
	}
}

func TestTranscriptOfASessionWithNoneIsEmptyAndABadIDRefused(t *testing.T) {
	r := newRig(t)
	if out, code := r.run(nil, "transcript", "--session", sDone); code != 0 || out != "" {
		t.Errorf("no transcript: %d %q", code, out)
	}
	if _, code := r.run(nil, "transcript", "--session", "../x"); code != 2 {
		t.Errorf("a bad id gave %d, want 2", code)
	}
}

func TestImportStatusSaysWhoIsAlive(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	for _, c := range []struct {
		session     string
		found, live bool
		busy        bool
	}{
		{sDone, true, false, false},
		{sStopped, true, false, false},
		{sIdle, true, true, false},
		{sWorking, true, true, true},
		{sTerm, true, true, false},
		{"99999999-9999-4999-8999-999999999999", false, false, false},
	} {
		out, code := r.run(nil, "import", "status", "--session", c.session)
		var s struct {
			Found, Live, Busy bool
			ID                string
		}
		if code != 0 || json.Unmarshal([]byte(out), &s) != nil {
			t.Fatalf("status %s: %d %s", c.session[:2], code, out)
		}
		if s.Found != c.found || s.Live != c.live || s.Busy != c.busy {
			t.Errorf("status %s: %+v, want found=%v live=%v busy=%v", c.session[:2], s, c.found, c.live, c.busy)
		}
	}
	out, _ := r.run(nil, "import", "status", "--session", sIdle)
	if !strings.Contains(out, `"id":"i3"`) {
		t.Errorf("the background id is missing: %s", out)
	}
}

// Claude refusing to resume a session that runs in the background: the relay
// says why, in claude's words and as a reason a client can act on.
func TestRelayExitedCarriesClaudesWordsAndTheBackgroundReason(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_LINGER=10s")
	r.setupImport()
	r.start("w", "t", "--resume", sIdle)
	a := r.attach("A")
	ex := a.mustWait("exit event", isType("relay:exited"))
	if ex.Ev["code"] != float64(1) {
		t.Errorf("exit %v", ex.Ev)
	}
	if s, _ := ex.Ev["stderr"].(string); !strings.Contains(s, "running in the background") {
		t.Errorf("stderr %q", ex.Ev["stderr"])
	}
	if ex.Ev["reason"] != "running_in_background" {
		t.Errorf("reason %v", ex.Ev["reason"])
	}
}

// --fork-session is what the same claude takes to branch a copy off.
func TestAForkOfARunningSessionStartsUnderAnIDOfItsOwn(t *testing.T) {
	r := newRig(t)
	r.setupImport()
	r.start("w", "t", "--resume", sIdle, "--", "--fork-session")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("the session changing to the copy's id", isType("relay:session_changed"))
	m, _ := readMetaFor(r, "w", "t")
	if m.SessionID == sIdle || !strings.HasPrefix(m.SessionID, "f0f0f0f0") {
		t.Errorf("session %s", m.SessionID)
	}
}
