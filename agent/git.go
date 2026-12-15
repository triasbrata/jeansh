package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// `gitprobe` and `gitdiff` are what the app's File and Git panel asks of a
// project's folder, here as the program's own commands so a host with no
// POSIX sh (Windows) answers them as any other: git.exe is run directly. The
// words printed are the ones the app reads from its sh script.

const maxGitDiff = 400000

// runGit runs git in dir with the config that keeps names as they are.
func runGit(dir string, args ...string) ([]byte, error) {
	cmd := exec.Command("git", append([]string{"-c", "core.quotePath=false"}, args...)...)
	cmd.Dir = dir
	var out bytes.Buffer
	cmd.Stdout = &out
	err := cmd.Run()
	return out.Bytes(), err
}

func gitFolder(cwd string) (string, bool) {
	abs, err := filepath.Abs(expandHome(cwd))
	if err != nil {
		return "", false
	}
	if st, err := os.Stat(abs); err != nil || !st.IsDir() {
		return "", false
	}
	return abs, true
}

// cmdGitProbe: whether --cwd is in a git work tree and, if so, its status
// and numstat.
func cmdGitProbe(args []string) int {
	fs := newFlags("gitprobe")
	cwd := fs.String("cwd", "", "")
	if err := fs.Parse(args); err != nil || *cwd == "" {
		return fail(2, "gitprobe: --cwd is required")
	}
	dir, ok := gitFolder(*cwd)
	if _, err := exec.LookPath("git"); !ok || err != nil {
		os.Stdout.WriteString("NOGIT\n")
		return 0
	}
	if in, err := runGit(dir, "rev-parse", "--is-inside-work-tree"); err != nil || strings.TrimSpace(string(in)) != "true" {
		os.Stdout.WriteString("NOGIT\n")
		return 0
	}
	status, _ := runGit(dir, "status", "--porcelain=v2", "-b")
	numstat, _ := runGit(dir, "diff", "--numstat", "HEAD")
	os.Stdout.WriteString("GITSTATUS\n")
	os.Stdout.Write(status)
	os.Stdout.WriteString("GITNUMSTAT\n")
	os.Stdout.Write(numstat)
	os.Stdout.WriteString("GITEND\n")
	return 0
}

// cmdGitDiff prints the diff of --file against HEAD, staged and unstaged
// together, as git writes it, at most 400 KB of it.
func cmdGitDiff(args []string) int {
	fs := newFlags("gitdiff")
	cwd := fs.String("cwd", "", "")
	file := fs.String("file", "", "")
	if err := fs.Parse(args); err != nil || *cwd == "" || *file == "" {
		return fail(2, "gitdiff: --cwd and --file are required")
	}
	dir, ok := gitFolder(*cwd)
	if !ok {
		return 1
	}
	cmd := exec.Command("git", "-c", "core.quotePath=false", "diff", "--no-color",
		"--no-ext-diff", "--no-textconv", "HEAD", "--", *file)
	cmd.Dir = dir
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	cmd.Run()
	b := out.Bytes()
	if len(b) > maxGitDiff {
		b = b[:maxGitDiff]
	}
	os.Stdout.Write(b)
	return 0
}
