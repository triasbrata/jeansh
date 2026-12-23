package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestFilesInAndOutOfARepo(t *testing.T) {
	r := newRig(t)
	repo := filepath.Join(r.home, "repo")
	os.MkdirAll(filepath.Join(repo, "src", "sub dir"), 0o755)
	os.MkdirAll(filepath.Join(repo, "node_modules", "x"), 0o755)
	write := func(rel string) { os.WriteFile(filepath.Join(repo, rel), []byte("x\n"), 0o644) }
	write("a.txt")
	write("src/main.go")
	write("src/sub dir/é file.txt")
	write("node_modules/x/i.js")
	write("ignored.log")
	write(".gitignore") // lists ignored.log and node_modules
	os.WriteFile(filepath.Join(repo, ".gitignore"), []byte("ignored.log\nnode_modules/\n"), 0o644)

	// Not a repository: a walk that skips node_modules.
	out, code := r.run(nil, "files", "--cwd", repo)
	if code != 0 {
		t.Fatalf("files %d %s", code, out)
	}
	plain := strings.Split(strings.TrimSpace(out), "\n")
	want := func(list []string, p string, yes bool) {
		t.Helper()
		got := false
		for _, l := range list {
			if l == p {
				got = true
			}
		}
		if got != yes {
			t.Errorf("%q in list = %v, want %v: %q", p, got, yes, list)
		}
	}
	want(plain, "a.txt", true)
	want(plain, "src/", true)
	want(plain, "src/sub dir/", true)
	want(plain, "src/sub dir/é file.txt", true)
	want(plain, "node_modules/x/i.js", false)
	want(plain, "node_modules/", false)

	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	for _, a := range [][]string{{"init", "-q", "-b", "main"}, {"add", "a.txt", ".gitignore"}} {
		c := exec.Command("git", a...)
		c.Dir = repo
		if o, err := c.CombinedOutput(); err != nil {
			t.Fatalf("git %v %s", a, o)
		}
	}
	out, code = r.run(nil, "files", "--cwd", repo)
	if code != 0 {
		t.Fatalf("files %d %s", code, out)
	}
	git := strings.Split(strings.TrimSpace(out), "\n")
	want(git, "a.txt", true)                  // tracked
	want(git, "src/main.go", true)            // untracked, not ignored
	want(git, "src/sub dir/é file.txt", true) // paths are not quoted
	want(git, "ignored.log", false)           // ignored
	want(git, "node_modules/x/i.js", false)   // ignored folder
	want(git, "src/", true)

	// A cap says so.
	out, _ = r.run(nil, "files", "--cwd", repo, "--max", "2")
	lines := strings.Split(strings.TrimSpace(out), "\n")
	if len(lines) != 3 || lines[2] != "...TRUNCATED" {
		t.Errorf("capped: %q", lines)
	}
	if _, code := r.run(nil, "files"); code != 2 {
		t.Errorf("no --cwd: %d", code)
	}
	if _, code := r.run(nil, "files", "--cwd", filepath.Join(r.home, "gone")); code != 1 {
		t.Errorf("no folder: %d", code)
	}
}

func TestWithoutImageData(t *testing.T) {
	// Pictures are kept under the home folder: one of the test's own.
	t.Setenv("HOME", t.TempDir())
	t.Setenv("USERPROFILE", os.Getenv("HOME"))
	line := []byte(`{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}},{"type":"text","text":"hi"}]}}`)
	lean, ok := withoutImageData(line)
	if !ok {
		t.Fatal("no image found")
	}
	var m map[string]any
	if err := json.Unmarshal(lean, &m); err != nil {
		t.Fatal(err)
	}
	blocks := m["message"].(map[string]any)["content"].([]any)
	src := blocks[0].(map[string]any)["source"].(map[string]any)
	if src["data"] != "" || src["omitted"] != true || src["media_type"] != "image/png" {
		t.Errorf("source %v", src)
	}
	if ref, _ := src["ref"].(string); !pictureRefRe.MatchString(ref) {
		t.Errorf("no ref to fetch it by: %v", src)
	}
	if blocks[1].(map[string]any)["text"] != "hi" {
		t.Errorf("text lost: %v", blocks[1])
	}
	if _, ok := withoutImageData([]byte(`{"type":"user","message":{"role":"user","content":"plain"}}`)); ok {
		t.Error("a plain message has no image")
	}
	if _, ok := withoutImageData([]byte(`not json`)); ok {
		t.Error("not json")
	}
}

func TestExcludeIsLocalAndOnce(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	r := newRig(t)
	repo := filepath.Join(r.home, "repo")
	os.MkdirAll(filepath.Join(repo, "sub"), 0o755)
	c := exec.Command("git", "init", "-q", "-b", "main")
	c.Dir = repo
	if o, err := c.CombinedOutput(); err != nil {
		t.Fatalf("%s", o)
	}
	os.MkdirAll(filepath.Join(repo, ".jeansh", "uploads"), 0o755)
	os.WriteFile(filepath.Join(repo, ".jeansh", "uploads", "a.txt"), []byte("x"), 0o644)
	status := func() string {
		c := exec.Command("git", "status", "--porcelain", "-uall")
		c.Dir = repo
		o, _ := c.CombinedOutput()
		return string(o)
	}
	if !strings.Contains(status(), ".jeansh") {
		t.Fatalf("not untracked to begin with: %q", status())
	}
	// From a subfolder too, twice: one line.
	for _, dir := range []string{repo, filepath.Join(repo, "sub"), repo} {
		if out, code := r.run(nil, "exclude", "--cwd", dir, "--pattern", ".jeansh/"); code != 0 {
			t.Fatalf("exclude %d %s", code, out)
		}
	}
	if strings.Contains(status(), ".jeansh") {
		t.Errorf("still in the status: %q", status())
	}
	b, _ := os.ReadFile(filepath.Join(repo, ".git", "info", "exclude"))
	if n := strings.Count(string(b), ".jeansh/"); n != 1 {
		t.Errorf("%d lines in exclude: %q", n, b)
	}
	if _, err := os.Stat(filepath.Join(repo, ".gitignore")); err == nil {
		t.Error("a .gitignore was made")
	}
	// Not a repository: nothing written, nothing failed.
	plain := filepath.Join(r.home, "plain")
	os.MkdirAll(plain, 0o755)
	if _, code := r.run(nil, "exclude", "--cwd", plain, "--pattern", ".jeansh/"); code != 0 {
		t.Errorf("plain folder: %d", code)
	}
	if ents, _ := os.ReadDir(plain); len(ents) != 0 {
		t.Errorf("plain folder was written to: %v", ents)
	}
	if _, code := r.run(nil, "exclude", "--cwd", repo); code != 2 {
		t.Errorf("no pattern: %d", code)
	}
}
