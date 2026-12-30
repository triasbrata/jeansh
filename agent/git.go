package main

import (
	"bytes"
	"context"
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

// gitCommand is git as this program runs it for itself, in dir, names kept as
// they are (#1178). core.fsmonitor is off, so that reading a working tree never
// starts a `git fsmonitor--daemon`, which outlives its caller. And nothing it
// reads rewrites the index, or holds index.lock while someone commits:
// GIT_OPTIONAL_LOCKS=0 is `--no-optional-locks` in a form git older than 2.15
// ignores, and diff needs diff.autoRefreshIndex off besides. Only for commands
// that read.
func gitCommand(dir string, args ...string) *exec.Cmd {
	return gitCommandContext(context.Background(), dir, args...)
}

func gitCommandContext(ctx context.Context, dir string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, "git", append([]string{"-c", "core.quotePath=false",
		"-c", "core.fsmonitor=false", "-c", "diff.autoRefreshIndex=false"}, args...)...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "GIT_OPTIONAL_LOCKS=0")
	return cmd
}

// runGit runs gitCommand and returns what it printed.
func runGit(dir string, args ...string) ([]byte, error) {
	cmd := gitCommand(dir, args...)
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

// cmdGitList prints what git status says is under --dir, one path a line as
// `status --porcelain -uall` writes it, at most 1000 lines: the files of an
// untracked folder, which status shows collapsed as `dir/`.
func cmdGitList(args []string) int {
	fs := newFlags("gitlist")
	cwd := fs.String("cwd", "", "")
	dirArg := fs.String("dir", "", "")
	if err := fs.Parse(args); err != nil || *cwd == "" || *dirArg == "" {
		return fail(2, "gitlist: --cwd and --dir are required")
	}
	dir, ok := gitFolder(*cwd)
	if !ok {
		return 1
	}
	out, _ := runGit(dir, "status", "--porcelain", "-uall", "--", *dirArg)
	lines := strings.SplitAfter(string(out), "\n")
	if len(lines) > 1000 {
		lines = lines[:1000]
	}
	os.Stdout.WriteString(strings.Join(lines, ""))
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
	cmd := gitCommand(dir, "diff", "--no-color",
		"--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/",
		"HEAD", "--", *file)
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
