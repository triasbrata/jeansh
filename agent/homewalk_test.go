package main

import (
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestAWalkOfTheHomeKeepsOut(t *testing.T) {
	me := filepath.Join(t.TempDir(), "me")
	t.Setenv("HOME", me)
	t.Setenv("USERPROFILE", me)
	for _, f := range []string{"Documents", "Library", "Pictures", ".Trash", "OneDrive - Work",
		".cache", "go/pkg", ".cargo", ".pub-cache", "code/node_modules", "code/app",
		"w/Documents"} {
		put(t, filepath.Join(me, filepath.FromSlash(f), "a.txt"))
	}
	walk := func(root, goos string) []string {
		prune := homePrune(root, goos)
		var found []string
		filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
			if err == nil && d.IsDir() && p != root && prune(p) {
				return filepath.SkipDir
			}
			if err == nil && !d.IsDir() {
				rel, _ := filepath.Rel(me, filepath.Dir(p))
				found = append(found, filepath.ToSlash(rel))
			}
			return nil
		})
		slices.Sort(found)
		return found
	}
	mac := []string{"code/app", "w/Documents"}
	if got := walk(me, "darwin"); !slices.Equal(got, mac) {
		t.Errorf("mac: %q", got)
	}
	if got := walk(filepath.Dir(me), "darwin"); !slices.Equal(got, mac) {
		t.Errorf("from above: %q", got)
	}
	linux := []string{".Trash", "Documents", "Library", "OneDrive - Work", "Pictures",
		"code/app", "w/Documents"}
	if got := walk(me, "linux"); !slices.Equal(got, linux) {
		t.Errorf("linux: %q", got)
	}
	// A folder opened is walked whole, also a guarded one.
	for _, f := range []string{"Documents", "code"} {
		want := []string{f}
		if f == "code" {
			want = []string{"code/app", "code/node_modules"}
		}
		if got := walk(filepath.Join(me, f), "darwin"); !slices.Equal(got, want) {
			t.Errorf("%s: %q", f, got)
		}
	}
}

func put(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, nil, 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestFilesOfTheHomeLeaveTheCachesOut(t *testing.T) {
	r := newRig(t)
	put(t, filepath.Join(r.home, ".cargo", "registry", "a.txt"))
	put(t, filepath.Join(r.home, "code", "b.txt"))
	out, code := r.run(nil, "files", "--cwd", r.home)
	if code != 0 || !strings.Contains(out, "code/b.txt\n") || strings.Contains(out, "a.txt") {
		t.Errorf("files %d %q", code, out)
	}
}
