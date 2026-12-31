package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// What the app reads of background work that the event stream does not carry:
// the end of a background task's output file, and the transcripts of a
// session's sub-agents, for a device whose relay log no longer begins at them.
// Both are named by ids (a session, a task, a sub-agent's file), never by a
// path the app was handed, so what a host's events say can reach no other file.

var (
	subFileRe    = regexp.MustCompile(`^agent-[0-9A-Za-z_-]{1,100}$`)
	subMetaRe    = regexp.MustCompile(`^agent-[0-9A-Za-z_-]*\.meta\.json$`)
	toolUseRe    = regexp.MustCompile(`"type": *"tool_use"`)
	timestampRe  = regexp.MustCompile(`"timestamp": *"([^"]*)"`)
	taskTailDef  = struct{ lines, bytes int64 }{20, 16 << 10}
	taskTailCap  = struct{ lines, bytes int64 }{200, 256 << 10}
	taskLineCap  = 2000
	subMetaCap   = 4096
	subCountTail = int64(2 << 20)
	subMaxFiles  = 200
)

// taskRoots are the folders Claude Code makes its claude-<uid> task folder in:
// its own CLAUDE_CODE_TMPDIR, /tmp, and the platform's temp folder, each as
// the file system really has it (a /tmp that is a link is followed here, once).
func taskRoots() []string {
	var roots []string
	seen := map[string]bool{}
	for _, r := range []string{os.Getenv("CLAUDE_CODE_TMPDIR"), "/tmp", os.TempDir()} {
		if r == "" || !filepath.IsAbs(r) {
			continue
		}
		real, err := filepath.EvalSymlinks(r)
		if err != nil || seen[real] {
			continue
		}
		seen[real] = true
		roots = append(roots, real)
	}
	return roots
}

// findTaskOutput locates <root>/claude-<uid>/<project>/<session>/tasks/<task>.output.
// The file and every folder above it, up to the root, must be what they say
// they are: a regular file that is no link, in a claude-<uid> folder that is
// this user's, and its resolved path still under the root.
func findTaskOutput(session, task string) string {
	for _, root := range taskRoots() {
		m, _ := filepath.Glob(filepath.Join(root, "claude-*", "*", session, "tasks", task+".output"))
		sort.Strings(m)
		for _, p := range m {
			rel, err := filepath.Rel(root, p)
			if err != nil {
				continue
			}
			uidDir := strings.SplitN(filepath.ToSlash(rel), "/", 2)[0]
			if uid := os.Getuid(); uid >= 0 && uidDir != "claude-"+strconv.Itoa(uid) {
				continue
			}
			st, err := os.Lstat(p)
			if err != nil || !st.Mode().IsRegular() {
				continue
			}
			real, err := filepath.EvalSymlinks(p)
			if err != nil || real != p || !strings.HasPrefix(real, root+string(filepath.Separator)) {
				continue
			}
			return p
		}
	}
	return ""
}

// readTail returns the last max bytes of f, from the start of a line: when the
// file is longer the piece cut at the front is dropped.
func readTail(f *os.File, max int64) ([]byte, error) {
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	cut := false
	if max > 0 && st.Size() > max {
		if _, err := f.Seek(st.Size()-max, io.SeekStart); err != nil {
			return nil, err
		}
		cut = true
	}
	b, err := io.ReadAll(f)
	if err != nil {
		return nil, err
	}
	if cut {
		i := bytes.IndexByte(b, '\n')
		if i < 0 {
			return nil, nil
		}
		b = b[i+1:]
	}
	return b, nil
}

func clampFlag(v, def, cap int64) int64 {
	if v <= 0 {
		return def
	}
	if v > cap {
		return cap
	}
	return v
}

// cmdTaskTail prints the end of a background task's output: the last --lines
// lines (default 20, at most 200) within the last --max bytes (default 16 KiB,
// at most 256 KiB), a long line cut. A task with no output file prints nothing.
func cmdTaskTail(args []string) int {
	fs := newFlags("tasktail")
	session := fs.String("session", "", "")
	task := fs.String("task", "", "")
	lines := fs.Int64("lines", 0, "")
	max := fs.Int64("max", 0, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "tasktail: %v", err)
	}
	if !validSession(*session) {
		return fail(2, "tasktail: --session is not a session id")
	}
	if !taskIDRe.MatchString(*task) {
		return fail(2, "tasktail: --task is not a task id")
	}
	path := findTaskOutput(*session, *task)
	if path == "" {
		return 0
	}
	f, err := os.Open(path)
	if err != nil {
		return fail(1, "tasktail: %v", err)
	}
	defer f.Close()
	b, err := readTail(f, clampFlag(*max, taskTailDef.bytes, taskTailCap.bytes))
	if err != nil {
		return fail(1, "tasktail: %v", err)
	}
	all := strings.Split(strings.TrimRight(string(b), "\r\n"), "\n")
	if n := int(clampFlag(*lines, taskTailDef.lines, taskTailCap.lines)); len(all) > n {
		all = all[len(all)-n:]
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	for _, l := range all {
		l = strings.TrimRight(l, "\r")
		if len(l) > taskLineCap {
			l = l[:taskLineCap]
		}
		w.WriteString(l)
		w.WriteByte('\n')
	}
	return 0
}

// subagentsDir is <the session's transcript without .jsonl>/subagents, or ""
// when there is none or a link is in the way: the session's folder, or its
// subagents folder, could otherwise name anything on the host.
func subagentsDir(session string) string {
	t := findTranscriptBySession(session)
	if t == "" {
		return ""
	}
	base := strings.TrimSuffix(t, ".jsonl")
	for _, d := range []string{base, filepath.Join(base, "subagents")} {
		st, err := os.Lstat(d)
		if err != nil || !st.IsDir() {
			return ""
		}
	}
	return filepath.Join(base, "subagents")
}

// cmdSubAgents lists a session's sub-agents, one line each, in the shape Chat
// mode's listing has, so the same parser reads both:
// `<file> TAB <meta json> TAB <tools> TAB <size> TAB <last timestamp>`: the meta
// is its first 4 KB with tabs and newlines made spaces, the tools are counted
// in the last 2 MB of the transcript, and the time is its last line's.
func cmdSubAgents(args []string) int {
	fs := newFlags("subagents")
	session := fs.String("session", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "subagents: %v", err)
	}
	if !validSession(*session) {
		return fail(2, "subagents: --session is not a session id")
	}
	dir := subagentsDir(*session)
	if dir == "" {
		return 0
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return 0
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	n := 0
	for _, e := range entries { // sorted by name
		if !subMetaRe.MatchString(e.Name()) {
			continue
		}
		if n++; n > subMaxFiles {
			break
		}
		meta := filepath.Join(dir, e.Name())
		base := strings.TrimSuffix(e.Name(), ".meta.json")
		tr := filepath.Join(dir, base+".jsonl")
		if isLink(meta) || isLink(tr) {
			continue
		}
		head := strings.NewReplacer("\n", " ", "\t", " ").Replace(string(readHead(meta, subMetaCap)))
		var size int64
		tools := 0
		last := ""
		if f, err := os.Open(tr); err == nil {
			if st, err := f.Stat(); err == nil {
				size = st.Size()
				tail, _ := readTailRaw(f, subCountTail)
				for _, l := range bytes.Split(tail, []byte("\n")) {
					if toolUseRe.Match(l) {
						tools++
					}
				}
				ls := bytes.Split(bytes.TrimRight(tail, "\n"), []byte("\n"))
				if len(ls) > 0 {
					if m := timestampRe.FindSubmatch(ls[len(ls)-1]); m != nil {
						last = string(m[1])
					}
				}
			}
			f.Close()
		}
		fmt.Fprintf(w, "%s\t%s\t%d\t%d\t%s\n", base, head, tools, size, last)
	}
	return 0
}

func isLink(p string) bool {
	st, err := os.Lstat(p)
	return err == nil && st.Mode()&os.ModeSymlink != 0
}

func readHead(p string, n int) []byte {
	f, err := os.Open(p)
	if err != nil {
		return nil
	}
	defer f.Close()
	b := make([]byte, n)
	k, _ := io.ReadFull(f, b)
	return b[:k]
}

// readTailRaw is the last max bytes, the cut piece at the front kept (a count
// of lines does not mind it).
func readTailRaw(f *os.File, max int64) ([]byte, error) {
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if st.Size() > max {
		if _, err := f.Seek(st.Size()-max, io.SeekStart); err != nil {
			return nil, err
		}
	}
	return io.ReadAll(f)
}

// asSaidTo is [line] of a sub-agent's transcript as its conversation has it. A
// message that reached it while it ran Claude Code keeps as an attachment, from
// its "coordinator", the main agent, and marked meta; unlike asSaid that is
// said to it, so it becomes a plain user line.
func asSaidTo(line []byte) []byte {
	if !bytes.Contains(line, []byte(`"queued_command"`)) {
		return line
	}
	var l struct {
		Type       string `json:"type"`
		Attachment struct {
			Type   string          `json:"type"`
			Mode   string          `json:"commandMode"`
			Prompt json.RawMessage `json:"prompt"`
			Origin struct {
				Kind string `json:"kind"`
			} `json:"origin"`
		} `json:"attachment"`
	}
	a := &l.Attachment
	if json.Unmarshal(line, &l) != nil || l.Type != "attachment" || a.Type != "queued_command" ||
		a.Mode != "prompt" && (a.Mode != "" || a.Origin.Kind != "coordinator") || len(a.Prompt) == 0 {
		return line
	}
	out, err := json.Marshal(map[string]any{"type": "user",
		"message": map[string]any{"role": "user", "content": a.Prompt}})
	if err != nil {
		return line
	}
	return out
}

// cmdSubAgent prints the conversation of one sub-agent of a session: the user
// and assistant lines of agent-<id>.jsonl, what was said to it while it ran
// among them (asSaidTo), the tail of at most --max bytes
// (default 2 MiB), a line cut at the start or longer than 512 KiB left out.
// Every line of it is a sidechain's, which is the point.
func cmdSubAgent(args []string) int {
	fs := newFlags("subagent")
	session := fs.String("session", "", "")
	file := fs.String("file", "", "")
	max := fs.Int64("max", transcriptDefaultMax, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "subagent: %v", err)
	}
	if !validSession(*session) {
		return fail(2, "subagent: --session is not a session id")
	}
	if !subFileRe.MatchString(*file) {
		return fail(2, "subagent: --file is not a sub-agent's file name")
	}
	dir := subagentsDir(*session)
	if dir == "" {
		return 0
	}
	p := filepath.Join(dir, *file+".jsonl")
	if isLink(p) {
		return 0
	}
	f, err := os.Open(p)
	if err != nil {
		return 0
	}
	defer f.Close()
	b, err := readTail(f, clampFlag(*max, transcriptDefaultMax, 32<<20))
	if err != nil {
		return fail(1, "subagent: %v", err)
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	for _, line := range bytes.Split(b, []byte("\n")) {
		line = bytes.TrimRight(line, "\r")
		if lean, ok := withoutResultPictures(line); ok {
			line = lean
		}
		if len(line) == 0 || len(line) > transcriptMaxLine {
			continue
		}
		line = asSaidTo(line)
		var h struct {
			Type string `json:"type"`
		}
		if json.Unmarshal(line, &h) == nil && (h.Type == "user" || h.Type == "assistant") {
			w.Write(line)
			w.WriteByte('\n')
		}
	}
	return 0
}

// cmdTaskFollow streams a background task's output as it grows: the last
// --lines lines first (default 20; --from N starts at byte N instead), then
// every complete line as it is written, a long line cut like tasktail's. It
// ends when the task has ended: with --ws and --tab, when the agent's relay no
// longer lists it as running (the file is read to its end first); without,
// when the file has been quiet for --quiet (default: never) or the reader is
// gone. The file is found as tasktail finds it, by ids alone.
func cmdTaskFollow(args []string) int {
	fs := newFlags("taskfollow")
	session := fs.String("session", "", "")
	task := fs.String("task", "", "")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	lines := fs.Int64("lines", 0, "")
	from := fs.Int64("from", -1, "")
	quiet := fs.Duration("quiet", 0, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "taskfollow: %v", err)
	}
	if !validSession(*session) {
		return fail(2, "taskfollow: --session is not a session id")
	}
	if !taskIDRe.MatchString(*task) {
		return fail(2, "taskfollow: --task is not a task id")
	}
	if (*ws == "") != (*tab == "") || (*ws != "" && (!validID(*ws) || !validID(*tab))) {
		return fail(2, "taskfollow: --ws and --tab go together")
	}
	started := time.Now()
	seen := false
	running := func() bool {
		if *ws == "" {
			return true
		}
		r := helloCmdValue(*ws, *tab, "taskrunning", *task)
		on, _ := r["running"].(bool)
		if on {
			seen = true
		}
		// A task claude has not listed yet is given a moment to appear.
		return on || (!seen && time.Since(started) < 3*time.Second)
	}
	// The file may not exist for a moment after the task starts.
	var path string
	for path == "" {
		if path = findTaskOutput(*session, *task); path != "" {
			break
		}
		if !running() || time.Since(started) > 5*time.Second {
			return 0
		}
		time.Sleep(100 * time.Millisecond)
	}
	f, err := os.Open(path)
	if err != nil {
		return fail(1, "taskfollow: %v", err)
	}
	defer f.Close()
	w := bufio.NewWriter(os.Stdout)
	emit := func(b []byte) bool {
		l := strings.TrimRight(string(b), "\r")
		if len(l) > taskLineCap {
			l = l[:taskLineCap]
		}
		w.WriteString(l)
		w.WriteByte('\n')
		return true
	}
	var off int64
	if *from >= 0 {
		off = *from
	} else {
		b, err := readTail(f, taskTailDef.bytes)
		if err != nil {
			return fail(1, "taskfollow: %v", err)
		}
		all := strings.Split(strings.TrimRight(string(b), "\r\n"), "\n")
		if n := int(clampFlag(*lines, taskTailDef.lines, taskTailCap.lines)); len(all) > n {
			all = all[len(all)-n:]
		}
		if len(b) > 0 {
			for _, l := range all {
				emit([]byte(l))
			}
		}
		off, _ = f.Seek(0, io.SeekEnd)
	}
	if w.Flush() != nil {
		return 0
	}
	var part []byte
	lastGrow, lastCheck := time.Now(), time.Now()
	buf := make([]byte, 32<<10)
	for {
		st, err := f.Stat()
		if err != nil {
			return 0
		}
		if st.Size() < off { // truncated: start over
			off, part = 0, nil
		}
		grew := false
		for st.Size() > off {
			n, err := f.ReadAt(buf, off)
			if n > 0 {
				grew = true
				off += int64(n)
				part = append(part, buf[:n]...)
				for {
					i := bytes.IndexByte(part, '\n')
					if i < 0 {
						break
					}
					emit(part[:i])
					part = part[i+1:]
				}
				if len(part) > taskLineCap*4 { // a line with no end in sight
					emit(part)
					part = nil
				}
			}
			if err != nil {
				break
			}
		}
		if grew {
			lastGrow = time.Now()
			if w.Flush() != nil {
				return 0
			}
			continue
		}
		over := false
		switch {
		case *ws != "":
			if time.Since(lastCheck) >= 500*time.Millisecond {
				lastCheck = time.Now()
				over = !running()
			}
		case *quiet > 0:
			over = time.Since(lastGrow) >= *quiet
		}
		if over {
			if len(part) > 0 {
				emit(part)
			}
			w.Flush()
			return 0
		}
		time.Sleep(100 * time.Millisecond)
	}
}
