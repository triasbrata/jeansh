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
