package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"time"
)

// Pictures a message carried that are too big to echo or to print are kept
// here by the hash of their bytes, so any device of the user's can ask for
// one. They stay on this host: nothing sends them anywhere but to an attached
// app, and their bytes are never logged.

// picturesCap is the most the folder holds; the oldest go first.
var picturesCap int64 = 200 << 20

var pictureRefRe = regexp.MustCompile(`^[0-9a-f]{64}$`)

func picturesDir() string { return filepath.Join(stateRoot(), "pictures") }

// savePicture keeps the picture in base64 [data] and names it. False when it
// is no base64 or could not be written: the message then says nothing of it.
func savePicture(data string) (string, bool) {
	b, err := base64.StdEncoding.DecodeString(data)
	if err != nil || len(b) == 0 || int64(len(b)) > picturesCap {
		return "", false
	}
	sum := sha256.Sum256(b)
	ref := hex.EncodeToString(sum[:])
	dir := picturesDir()
	if mkPrivDirs(stateRoot(), dir) != nil {
		return "", false
	}
	path := filepath.Join(dir, ref)
	now := time.Now()
	if os.Chtimes(path, now, now) != nil { // not there yet
		if writeFileAtomic(path, b) != nil {
			return "", false
		}
		prunePictures(dir, ref)
	}
	return ref, true
}

// prunePictures removes the oldest pictures until the folder is within its
// cap, never [keep].
func prunePictures(dir, keep string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	var files []os.FileInfo
	var total int64
	for _, e := range entries {
		if info, err := e.Info(); err == nil && info.Mode().IsRegular() {
			files = append(files, info)
			total += info.Size()
		}
	}
	slices.SortFunc(files, func(a, b os.FileInfo) int {
		return a.ModTime().Compare(b.ModTime())
	})
	for _, f := range files {
		if total <= picturesCap {
			return
		}
		if f.Name() != keep && os.Remove(filepath.Join(dir, f.Name())) == nil {
			total -= f.Size()
		}
	}
}

// cmdPicture prints a kept picture as {"data": base64}.
func cmdPicture(args []string) int {
	fs := newFlags("picture")
	ref := fs.String("ref", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "picture: %v", err)
	}
	if !pictureRefRe.MatchString(*ref) {
		return fail(2, "picture: --ref is not a picture's name")
	}
	b, err := os.ReadFile(filepath.Join(picturesDir(), *ref))
	if err != nil {
		return fail(1, "picture: no longer kept")
	}
	return printJSON(map[string]any{"data": base64.StdEncoding.EncodeToString(b)})
}
