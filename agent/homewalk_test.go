package main

import (
	"io/fs"
	"os"
	"path/filepath"
	"slices"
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
	// The home by another name is the home all the same: a link to it, and
	// on a Mac another letter case.
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(me, link); err != nil {
		t.Skip(err)
	}
	t.Setenv("HOME", link)
	t.Setenv("USERPROFILE", link)
	if got := walk(me, "darwin"); !slices.Equal(got, mac) {
		t.Errorf("home a link: %q", got)
	}
	upper := filepath.Join(filepath.Dir(me), "ME")
	if _, err := os.Stat(upper); err == nil {
		if !homePrune(upper, "darwin")(filepath.Join(upper, "Documents")) {
			t.Error("another letter case: Documents is walked")
		}
	}
	t.Setenv("HOME", me)
	t.Setenv("USERPROFILE", me)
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
	// run trims what was printed, its last newline too.
	out, code := r.run(nil, "files", "--cwd", r.home)
	if code != 0 || out != "code/\ncode/b.txt" {
		t.Errorf("files %d %q", code, out)
	}
}
