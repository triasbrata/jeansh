package main

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAPictureTooBigForATranscriptLineIsKeptAndHandedOut(t *testing.T) {
	r := newRig(t)
	data := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("p", transcriptMaxLine)))
	r.writeTranscript(sDone, []string{
		`{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"` + data + `"}},{"type":"text","text":"look"}]}}`,
	})
	out, code := r.run(nil, "transcript", "--session", sDone)
	var line struct {
		Message struct {
			Content []struct {
				Source struct{ Data, Ref string }
				Text   string
			}
		}
	}
	if err := json.Unmarshal([]byte(out), &line); code != 0 || err != nil {
		t.Fatalf("transcript: %d %v %.200s", code, err, out)
	}
	src := line.Message.Content[0].Source
	if src.Data != "" || src.Ref == "" || line.Message.Content[1].Text != "look" {
		t.Fatalf("want the line lean with a ref, got %+v", line.Message.Content)
	}
	got, code := r.run(nil, "picture", "--ref", src.Ref)
	var p struct{ Data string }
	if err := json.Unmarshal([]byte(got), &p); code != 0 || err != nil || p.Data != data {
		t.Fatalf("picture: %d %v", code, err)
	}
	if _, code := r.run(nil, "picture", "--ref", strings.Repeat("0", 64)); code == 0 {
		t.Error("a picture never kept was handed out")
	}
	if _, code := r.run(nil, "picture", "--ref", "../../x"); code == 0 {
		t.Error("a ref that is a path was taken")
	}
}

func TestThePicturesFolderStaysWithinItsCap(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("USERPROFILE", os.Getenv("HOME"))
	old := picturesCap
	defer func() { picturesCap = old }()
	picturesCap = 250
	var refs []string
	for i, c := range []string{"a", "b", "c"} {
		ref, ok := savePicture(base64.StdEncoding.EncodeToString([]byte(strings.Repeat(c, 100))))
		if !ok {
			t.Fatal("not kept")
		}
		at := time.Now().Add(time.Duration(i-3) * time.Hour)
		os.Chtimes(filepath.Join(picturesDir(), ref), at, at)
		refs = append(refs, ref)
	}
	if _, ok := savePicture(base64.StdEncoding.EncodeToString([]byte(strings.Repeat("d", 100)))); !ok {
		t.Fatal("not kept")
	}
	for i, want := range []bool{false, false, true} {
		_, err := os.Stat(filepath.Join(picturesDir(), refs[i]))
		if (err == nil) != want {
			t.Errorf("picture %d kept=%v, want %v", i, err == nil, want)
		}
	}
}

// A screenshot or a picture a tool read: the event stream and a transcript
// carry its name, never its bytes, nor Claude Code's second copy of them.
func TestAToolsPictureIsNamedNotSent(t *testing.T) {
	r := newRig(t)
	// This test also saves pictures itself: in a home folder of its own.
	t.Setenv("HOME", t.TempDir())
	t.Setenv("USERPROFILE", os.Getenv("HOME"))
	data := base64.StdEncoding.EncodeToString([]byte("a picture"))
	line := `{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"shot"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"` + data + `"}}]}]},"tool_use_result":{"type":"image","file":{"base64":"` + data + `"}},"toolUseResult":{"file":{"base64":"` + data + `"}}}`
	check := func(name, out string) {
		if strings.Contains(out, data) {
			t.Errorf("%s: the bytes were sent: %.300s", name, out)
		}
		if !strings.Contains(out, `"ref":"`) || !strings.Contains(out, `"omitted":true`) || !strings.Contains(out, "shot") {
			t.Errorf("%s: want the text and the picture's name, got %.300s", name, out)
		}
	}
	lean, ok := withoutResultPictures([]byte(line))
	if !ok {
		t.Fatal("not taken out")
	}
	check("live", string(lean))
	check("page", string(leanLine([]byte(line))))
	r.writeTranscript(sDone, []string{line})
	out, code := r.run(nil, "transcript", "--session", sDone)
	if code != 0 {
		t.Fatalf("transcript: %d", code)
	}
	check("transcript", out)
	writeSub(t, r, sBg, "a1", `{"toolUseId":"toolu_A"}`, []string{line})
	if out, code = r.run(nil, "subagent", "--session", sBg, "--file", "agent-a1"); code != 0 {
		t.Fatalf("subagent: %d", code)
	}
	check("subagent", out)
	var m struct {
		Message struct {
			Content []struct {
				Content []struct{ Source struct{ Ref string } }
			}
		}
	}
	if err := json.Unmarshal(lean, &m); err != nil {
		t.Fatal(err)
	}
	got, code := r.run(nil, "picture", "--ref", m.Message.Content[0].Content[1].Source.Ref)
	var p struct{ Data string }
	if err := json.Unmarshal([]byte(got), &p); code != 0 || err != nil || p.Data != data {
		t.Fatalf("picture: %d %v %s", code, err, got)
	}
	if _, ok := withoutResultPictures([]byte(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"an \"image\" in words"}]}}`)); ok {
		t.Error("a result with no picture was rewritten")
	}
}

// Claude's own line, on its way to the devices and into the relay's log.
func TestAPictureLineKeepsItsNumbers(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("USERPROFILE", os.Getenv("HOME"))
	line := `{"type":"user","n":9007199254740993,"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}]}]}}`
	lean, ok := withoutResultPictures([]byte(line))
	if !ok || !strings.Contains(string(lean), `"n":9007199254740993`) {
		t.Errorf("the number changed: %s", lean)
	}
}

func TestALiveToolPictureIsNamedNotSent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("mac")
	a.mustWait("live", func(e env) bool { return e.typ() == "relay:live" })
	a.user("SCREENSHOT")
	a.mustWait("the result", func(e env) bool { return e.typ() == "result" })
	for _, e := range a.snapshot() {
		b, _ := json.Marshal(e.Ev)
		if strings.Contains(string(b), "c2NyZWVuc2hvdA==") {
			t.Fatalf("the bytes were sent: %s", b)
		}
		if strings.Contains(string(b), `"tool_result"`) && strings.Contains(string(b), `"ref":"`) {
			return
		}
	}
	t.Fatal("no tool result named its picture")
}
