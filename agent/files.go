package main

import (
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
)

// `files` lists what the app's "@" picker offers in a project's folder: the
// files git knows (tracked, and untracked and not ignored) when the folder is
// in a work tree, else a walk that leaves out the usual heavy folders. Paths
// are relative to --cwd with "/" separators, a folder has a trailing "/", and
// one name a line. A name holding a control character is left out, since it
// could not be written into a message. A list past --max ends with the line
// "...TRUNCATED".

const (
	defaultFileMax = 5000
	truncatedLine  = "...TRUNCATED"
)

var skipWalk = map[string]bool{
	".git": true, "node_modules": true, ".dart_tool": true, "build": true,
	".gradle": true, "target": true, "vendor": true, ".venv": true, "__pycache__": true,
}

func cmdFiles(args []string) int {
	flags := newFlags("files")
	cwd := flags.String("cwd", "", "")
	max := flags.Int("max", defaultFileMax, "")
	if err := flags.Parse(args); err != nil || *cwd == "" || *max < 1 {
		return fail(2, "files: --cwd is required")
	}
	dir, ok := gitFolder(*cwd)
	if !ok {
		return 1
	}
	var paths []string
	if in, err := runGit(dir, "rev-parse", "--is-inside-work-tree"); err == nil && strings.TrimSpace(string(in)) == "true" {
		out, err := runGit(dir, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ".")
		if err == nil {
			for _, p := range strings.Split(string(out), "\x00") {
				if p != "" {
					paths = append(paths, p)
				}
			}
		}
	} else {
		prune := homePrune(dir, runtime.GOOS)
		filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if p == dir {
				return nil
			}
			if d.IsDir() && (skipWalk[d.Name()] || prune(p)) {
				return filepath.SkipDir
			}
			if !d.IsDir() {
				if rel, err := filepath.Rel(dir, p); err == nil {
					paths = append(paths, filepath.ToSlash(rel))
				}
			}
			if len(paths) > *max*4 {
				return filepath.SkipAll
			}
			return nil
		})
	}
	// Every folder on the way to a file is offered too ("@dir/").
	seen := map[string]bool{}
	var entries []string
	for _, p := range paths {
		if strings.ContainsAny(p, "\n\r\x00") || strings.IndexFunc(p, func(r rune) bool { return r < 0x20 || r == 0x7f }) >= 0 {
			continue
		}
		for i := 0; i < len(p); i++ {
			if p[i] == '/' && !seen[p[:i+1]] {
				seen[p[:i+1]] = true
				entries = append(entries, p[:i+1])
			}
		}
		entries = append(entries, p)
	}
	sort.Strings(entries)
	cut := false
	if len(entries) > *max {
		entries, cut = entries[:*max], true
	}
	var b strings.Builder
	for _, e := range entries {
		b.WriteString(e)
		b.WriteByte('\n')
	}
	if cut {
		b.WriteString(truncatedLine + "\n")
	}
	os.Stdout.WriteString(b.String())
	return 0
}

// `exclude` keeps a pattern out of a repository's status without touching the
// user's files: it is added to the repository's own .git/info/exclude (never
// a .gitignore), once. A folder that is in no work tree is left alone.
func cmdExclude(args []string) int {
	flags := newFlags("exclude")
	cwd := flags.String("cwd", "", "")
	pattern := flags.String("pattern", "", "")
	if err := flags.Parse(args); err != nil || *cwd == "" || *pattern == "" ||
		strings.ContainsAny(*pattern, "\n\r") {
		return fail(2, "exclude: --cwd and --pattern are required")
	}
	dir, ok := gitFolder(*cwd)
	if !ok {
		return 1
	}
	if in, err := runGit(dir, "rev-parse", "--is-inside-work-tree"); err != nil || strings.TrimSpace(string(in)) != "true" {
		return 0
	}
	out, err := runGit(dir, "rev-parse", "--git-path", "info/exclude")
	if err != nil {
		return 0
	}
	path := strings.TrimSpace(string(out))
	if !filepath.IsAbs(path) {
		path = filepath.Join(dir, path)
	}
	have, _ := os.ReadFile(path)
	for _, l := range strings.Split(string(have), "\n") {
		if strings.TrimSpace(l) == *pattern {
			return 0
		}
	}
	os.MkdirAll(filepath.Dir(path), 0o755)
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return fail(1, "exclude: %v", err)
	}
	defer f.Close()
	line := *pattern + "\n"
	if len(have) > 0 && !strings.HasSuffix(string(have), "\n") {
		line = "\n" + line
	}
	f.WriteString(line)
	return 0
}
