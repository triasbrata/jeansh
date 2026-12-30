package main

// What a walk that starts at the home folder, or above it, stays out of
// (#1206): the same rule as the app's own walks, lib/src/files/home_walk.dart.
// A Mac asks the person before a program first looks into these, and the look
// waits for the answer. A folder the person opened themselves is walked whole.

import (
	"os"
	"path/filepath"
	"strings"
)

// Caches and package stores, at any depth below the home.
var homeCaches = map[string]bool{
	".cache": true, "node_modules": true, ".cargo": true, ".pub-cache": true,
}

// What macOS guards, and where cloud drives are mounted, in the home itself.
var macGuarded = []string{
	"Library", "Music", "Pictures", "Movies", "Desktop", "Documents",
	"Downloads", "Public", ".Trash", "Dropbox*", "Google Drive*", "OneDrive*",
	"Box", "Box Sync", "iCloud Drive*", "Creative Cloud Files*",
}

// homePrune answers whether a walk of root stays out of the folder at path,
// a path under root as filepath.WalkDir says it.
func homePrune(root, goos string) func(path string) bool {
	none := func(string) bool { return false }
	real, err := filepath.EvalSymlinks(root)
	if err != nil {
		return none
	}
	me, err := filepath.EvalSymlinks(home())
	if err != nil {
		return none
	}
	// The home as the walk will say it, where root is it or above it.
	rel, err := filepath.Rel(real, me)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
		return none
	}
	mine := filepath.Join(root, rel)
	return func(path string) bool {
		name := filepath.Base(path)
		if homeCaches[name] || path == filepath.Join(mine, "go", "pkg") {
			return true
		}
		if goos != "darwin" {
			return false
		}
		if path == "/Volumes" || path == "/System/Volumes" {
			return true
		}
		if filepath.Dir(path) != mine {
			return false
		}
		for _, pattern := range macGuarded {
			if ok, _ := filepath.Match(pattern, name); ok {
				return true
			}
		}
		return false
	}
}
