package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

const sBg = "33333333-3333-4333-8333-333333333333"

// A rig whose Claude task folder is a folder of the test's own.
func taskRig(t *testing.T) (r *rig, root string) {
	t.Helper()
	d, err := os.MkdirTemp("", "ct")
	if err != nil {
		t.Fatal(err)
	}
	root, _ = filepath.EvalSymlinks(d)
	t.Cleanup(func() { os.RemoveAll(root) })
	return newRig(t, "CLAUDE_CODE_TMPDIR="+root), root
}

func uidDir() string { return "claude-" + strconv.Itoa(os.Getuid()) }

func writeTask(t *testing.T, root, uid, session, task, body string) string {
	t.Helper()
	dir := filepath.Join(root, uid, "-proj", session, "tasks")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	p := filepath.Join(dir, task+".output")
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func symlinkOrSkip(t *testing.T, target, link string) {
	t.Helper()
	if err := os.Symlink(target, link); err != nil {
		t.Skipf("no symlinks here: %v", err)
	}
}

func TestTaskTailPrintsTheEndOfTheOutput(t *testing.T) {
	r, root := taskRig(t)
	var b strings.Builder
	for i := 0; i < 500; i++ {
		fmt.Fprintf(&b, "line %d\n", i)
	}
	b.WriteString(strings.Repeat("z", taskLineCap+500) + "\n")
	writeTask(t, root, uidDir(), sBg, "b1", b.String())

	out, code := r.run(nil, "tasktail", "--session", sBg, "--task", "b1")
	if code != 0 {
		t.Fatalf("tasktail: %d %s", code, out)
	}
	lines := strings.Split(strings.TrimRight(out, "\n"), "\n")
	if len(lines) != 20 {
		t.Fatalf("want the last 20 lines, got %d", len(lines))
	}
	if lines[18] != "line 499" || len(lines[19]) != taskLineCap {
		t.Errorf("the end is wrong: %q … %d bytes", lines[18], len(lines[19]))
	}
	out, _ = r.run(nil, "tasktail", "--session", sBg, "--task", "b1", "--lines", "3")
	if n := len(strings.Split(strings.TrimRight(out, "\n"), "\n")); n != 3 {
		t.Errorf("--lines 3 gave %d", n)
	}
	// A bigger ask than the cap is given the cap.
	out, _ = r.run(nil, "tasktail", "--session", sBg, "--task", "b1", "--lines", "100000")
	if n := len(strings.Split(strings.TrimRight(out, "\n"), "\n")); n != 200 {
		t.Errorf("--lines 100000 gave %d, want the cap 200", n)
	}
	// The byte window cuts the first line it starts in.
	out, _ = r.run(nil, "tasktail", "--session", sBg, "--task", "b1", "--lines", "200", "--max", "100")
	if strings.Contains(out, "line 49") && !strings.Contains(out, "line 499") {
		t.Errorf("a cut line was printed: %q", out)
	}
	// Nothing for a task with no output.
	if out, code := r.run(nil, "tasktail", "--session", sBg, "--task", "nope"); code != 0 || out != "" {
		t.Errorf("no output file: %d %q", code, out)
	}
}

func TestTaskTailNeverLeavesClaudesTaskFolder(t *testing.T) {
	r, root := taskRig(t)
	secret := filepath.Join(root, "secret.txt")
	os.WriteFile(secret, []byte("TOPSECRET\n"), 0o600)

	// The output file itself a link to another file.
	dir := filepath.Join(root, uidDir(), "-proj", sBg, "tasks")
	os.MkdirAll(dir, 0o700)
	symlinkOrSkip(t, secret, filepath.Join(dir, "linked.output"))
	// The tasks folder a link to a folder holding a real file.
	other := filepath.Join(root, "elsewhere")
	os.MkdirAll(other, 0o700)
	os.WriteFile(filepath.Join(other, "viadir.output"), []byte("TOPSECRET\n"), 0o600)
	d2 := filepath.Join(root, uidDir(), "-proj2", sBg)
	os.MkdirAll(d2, 0o700)
	symlinkOrSkip(t, other, filepath.Join(d2, "tasks"))
	// Another user's claude folder.
	writeTask(t, root, "claude-4242424", sBg, "theirs", "TOPSECRET\n")
	if os.Getuid() == 4242424 {
		t.Skip("the test's own uid")
	}

	tasks := []string{"linked", "viadir", "theirs"}
	if os.Getuid() < 0 {
		// Windows has no user ids to tell a claude-<uid> folder by; its temp
		// folder is the user's own already.
		tasks = tasks[:2]
	}
	for _, task := range tasks {
		if out, code := r.run(nil, "tasktail", "--session", sBg, "--task", task); code != 0 || strings.Contains(out, "TOPSECRET") {
			t.Errorf("task %s: %d %q", task, code, out)
		}
	}
	// Names that are not ids are refused, never joined into a path.
	for _, task := range []string{"../../secret", "a/b", "a b", "", strings.Repeat("a", 65)} {
		if out, code := r.run(nil, "tasktail", "--session", sBg, "--task", task); code != 2 {
			t.Errorf("task %q: %d %q, want 2", task, code, out)
		}
	}
	if _, code := r.run(nil, "tasktail", "--session", "../x", "--task", "b1"); code != 2 {
		t.Errorf("a bad session gave %d, want 2", code)
	}
}

// A session's transcript and a sub-agent beside it, as Claude Code lays them out.
func writeSub(t *testing.T, r *rig, session, id, meta string, lines []string) string {
	t.Helper()
	r.writeTranscript(session, []string{`{"type":"user","message":{"role":"user","content":"hi"}}`})
	dir := filepath.Join(r.home, ".claude", "projects", "-some-project", session, "subagents")
	os.MkdirAll(dir, 0o755)
	os.WriteFile(filepath.Join(dir, "agent-"+id+".meta.json"), []byte(meta), 0o600)
	os.WriteFile(filepath.Join(dir, "agent-"+id+".jsonl"), []byte(strings.Join(lines, "\n")+"\n"), 0o600)
	return dir
}

func TestSubAgentsListsInTheShapeChatModeReads(t *testing.T) {
	r := newRig(t)
	writeSub(t, r, sBg, "a1",
		"{\"agentType\":\"general-purpose\",\n\"description\":\"fg\techo\",\"toolUseId\":\"toolu_A\",\"finished\":true}",
		[]string{
			`{"type":"user","isSidechain":true,"timestamp":"2026-12-21T08:42:17.000Z","message":{"role":"user","content":"go"}}`,
			`{"type":"assistant","isSidechain":true,"timestamp":"2026-12-21T08:42:18.000Z","message":{"content":[{"type": "tool_use","id":"x","name":"Bash","input":{}}]}}`,
			`{"type":"assistant","isSidechain":true,"timestamp":"2026-12-21T08:42:19.500Z","message":{"content":[{"type":"text","text":"done"}]}}`,
		})
	out, code := r.run(nil, "subagents", "--session", sBg)
	if code != 0 {
		t.Fatalf("subagents: %d %s", code, out)
	}
	parts := strings.Split(strings.TrimRight(out, "\n"), "\t")
	if len(parts) != 5 || parts[0] != "agent-a1" {
		t.Fatalf("shape: %q", out)
	}
	if !strings.Contains(parts[1], `"toolUseId":"toolu_A"`) || strings.ContainsAny(parts[1], "\n") {
		t.Errorf("meta: %q", parts[1])
	}
	if parts[2] != "1" || parts[4] != "2026-12-21T08:42:19.500Z" {
		t.Errorf("tools %q last %q", parts[2], parts[4])
	}
	if n, _ := strconv.Atoi(parts[3]); n < 100 {
		t.Errorf("size %q", parts[3])
	}
	// A session with none, and a bad id.
	if out, code := r.run(nil, "subagents", "--session", sDone); code != 0 || out != "" {
		t.Errorf("none: %d %q", code, out)
	}
	if _, code := r.run(nil, "subagents", "--session", "x"); code != 2 {
		t.Errorf("bad id: %d", code)
	}
}

func TestSubAgentPrintsOnlyItsOwnConversation(t *testing.T) {
	r := newRig(t)
	var lines []string
	for i := 0; i < 40; i++ {
		lines = append(lines, fmt.Sprintf(`{"type":"assistant","isSidechain":true,"uuid":"u%d","message":{"content":[{"type":"text","text":"%s"}]}}`, i, strings.Repeat("x", 200)))
	}
	lines = append(lines, `{"type":"system","subtype":"x"}`,
		`{"type":"user","isSidechain":true,"uuid":"huge","message":{"content":"`+strings.Repeat("y", transcriptMaxLine+10)+`"}}`,
		`{"type":"user","isSidechain":true,"uuid":"last","message":{"content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}`)
	writeSub(t, r, sBg, "a1", `{"toolUseId":"toolu_A"}`, lines)

	out, code := r.run(nil, "subagent", "--session", sBg, "--file", "agent-a1", "--max", "3000")
	if code != 0 {
		t.Fatalf("subagent: %d", code)
	}
	if !strings.Contains(out, `"last"`) || strings.Contains(out, `"huge"`) || strings.Contains(out, `"u0"`) || strings.Contains(out, `"system"`) {
		t.Errorf("wrong lines: %.200s", out)
	}
	for _, l := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
		if !strings.HasPrefix(l, "{") || !strings.HasSuffix(l, "}") {
			t.Errorf("a cut line: %.60s", l)
		}
	}
	for _, bad := range []string{"../x", "a1", "agent-../x", "agent-a/b", ""} {
		if _, code := r.run(nil, "subagent", "--session", sBg, "--file", bad); code != 2 {
			t.Errorf("file %q: %d, want 2", bad, code)
		}
	}
}

func TestSubAgentPrintsWhatWasSaidToItWhileItRan(t *testing.T) {
	r := newRig(t)
	writeSub(t, r, sBg, "a1", `{"toolUseId":"toolu_A"}`, []string{
		// As Claude Code 2.1.358 writes it.
		`{"type":"attachment","isSidechain":true,"attachment":{"type":"queued_command","prompt":"only the tests","origin":{"kind":"coordinator"},"isMeta":true}}`,
		`{"type":"attachment","isSidechain":true,"attachment":{"type":"queued_command","commandMode":"task-notification","prompt":"a task ended"}}`,
		`{"type":"attachment","isSidechain":true,"attachment":{"type":"queued_command","prompt":"nobody's"}}`,
		`{"type":"attachment","isSidechain":true,"attachment":{"type":"file","prompt":"not said"}}`,
	})
	out, code := r.run(nil, "subagent", "--session", sBg, "--file", "agent-a1")
	want := `{"message":{"content":"only the tests","role":"user"},"type":"user"}`
	if code != 0 || strings.TrimSpace(out) != want {
		t.Errorf("subagent: %d %q, want %q", code, out, want)
	}
}

func TestSubAgentFilesNeverFollowALink(t *testing.T) {
	r := newRig(t)
	dir := writeSub(t, r, sBg, "a1", `{"toolUseId":"toolu_A"}`, []string{`{"type":"user","message":{"content":"ok"}}`})
	secret := filepath.Join(r.home, "secret.jsonl")
	os.WriteFile(secret, []byte(`{"type":"user","message":{"content":"TOPSECRET"}}`+"\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "agent-b1.meta.json"), []byte(`{"toolUseId":"toolu_B"}`), 0o600)
	symlinkOrSkip(t, secret, filepath.Join(dir, "agent-b1.jsonl"))
	out, _ := r.run(nil, "subagent", "--session", sBg, "--file", "agent-b1")
	if strings.Contains(out, "TOPSECRET") {
		t.Error("a linked transcript was read")
	}
	out, _ = r.run(nil, "subagents", "--session", sBg)
	if strings.Contains(out, "agent-b1") {
		t.Errorf("a linked transcript was listed: %q", out)
	}
	if !strings.Contains(out, "agent-a1") {
		t.Error("the plain one went too")
	}

	// The subagents folder itself a link.
	sess := filepath.Join(r.home, ".claude", "projects", "-some-project", sDone)
	r.writeTranscript(sDone, []string{`{"type":"user","message":{"content":"x"}}`})
	elsewhere := filepath.Join(r.home, "elsewhere")
	os.MkdirAll(elsewhere, 0o755)
	os.WriteFile(filepath.Join(elsewhere, "agent-c1.meta.json"), []byte(`{"toolUseId":"toolu_C"}`), 0o600)
	os.MkdirAll(sess, 0o755)
	symlinkOrSkip(t, elsewhere, filepath.Join(sess, "subagents"))
	if out, _ := r.run(nil, "subagents", "--session", sDone); out != "" {
		t.Errorf("a linked folder was listed: %q", out)
	}
}

// A shell task's output file, as the fake claude writes it where Claude Code
// does, is what the helper's tasktail reads: while the task runs and after.
func TestTaskTailReadsWhatTheFakeWritesForARunningAndAFinishedTask(t *testing.T) {
	r, _ := taskRig(t)
	session := r.start("w", "t")
	a := r.attach("A")
	a.user("BG 3 slow job")
	a.mustWait("started", resultText("started slow job"))
	a.mustWait("listed", changedTo(1))

	out, code := r.run(nil, "tasktail", "--session", session, "--task", "t1", "--lines", "3")
	if code != 0 || out != "slow job line 28\nslow job line 29\nslow job line 30" {
		t.Errorf("while running: %d %q", code, out)
	}
	note := a.mustWait("notification", subtypeIs("task_notification"))
	file, _ := note.Ev["output_file"].(string)
	if !strings.HasSuffix(file, filepath.Join(session, "tasks", "t1.output")) {
		t.Errorf("the notification names %q", file)
	}
	out, _ = r.run(nil, "tasktail", "--session", session, "--task", "t1", "--lines", "2")
	if out != "slow job line 30\nslow job finished" {
		t.Errorf("after it ended: %q", out)
	}
	// A task nobody started has no such file.
	if out, _ := r.run(nil, "tasktail", "--session", session, "--task", "t2"); out != "" {
		t.Errorf("a task nobody started: %q", out)
	}
}

func writeTaskPath(t *testing.T, root, session, task string) string {
	t.Helper()
	m, _ := filepath.Glob(filepath.Join(root, "claude-*", "*", session, "tasks", task+".output"))
	if len(m) != 1 {
		t.Fatalf("task file: %v", m)
	}
	return m[0]
}

func appendTo(t *testing.T, p, s string) {
	t.Helper()
	f, err := os.OpenFile(p, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	f.WriteString(s)
}
