package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestPrompts(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", home)
	proj := filepath.Join(home, "projects", "p")
	os.MkdirAll(proj, 0o700)
	const id = "11111111-1111-4111-8111-111111111111"
	var b strings.Builder
	for _, l := range []tentry{
		{"type": "user", "message": map[string]any{"content": "first"}},
		{"type": "user", "isMeta": true, "message": map[string]any{"content": "meta"}},
		{"type": "assistant", "message": map[string]any{"content": "user"}},
		{"type": "user", "message": map[string]any{"content": []any{map[string]any{"type": "tool_result", "content": "out"}}}},
		{"type": "user", "message": map[string]any{"content": []any{map[string]any{"type": "text", "text": "[Request interrupted by user]"}}}},
		{"type": "user", "message": map[string]any{"content": "<task-notification>x</task-notification>"}},
		{"type": "user", "message": map[string]any{"content": []any{map[string]any{"type": "text", "text": restoreMarker + " Claude Code was restarted, which stopped these."}}}},
		{"type": "user", "message": map[string]any{"content": "<command-message>model</command-message>\n<command-name>/model</command-name>\n<command-args>haiku</command-args>"}},
		{"type": "user", "message": map[string]any{"content": strings.Repeat("y", promptMaxBytes+1)}},
		{"type": "user", "message": map[string]any{"content": []any{map[string]any{"type": "text", "text": "second"}}}},
	} {
		j, _ := json.Marshal(l)
		b.Write(append(j, '\n'))
	}
	os.WriteFile(filepath.Join(proj, id+".jsonl"), []byte(b.String()), 0o600)
	got := sessionPrompts(findTranscriptBySession(id))
	if want := []string{"first", "/model haiku", "second"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}

	// Every write of meta keeps the sessions the agent has left.
	dir := t.TempDir()
	write := func(sid string) []string {
		if err := writeMeta(dir, &meta{SessionID: sid}); err != nil {
			t.Fatal(err)
		}
		m, err := readMeta(dir)
		if err != nil {
			t.Fatal(err)
		}
		return m.Past
	}
	write("a")
	write("a")
	write("b")
	if got := write("c"); !reflect.DeepEqual(got, []string{"a", "b"}) {
		t.Fatalf("past %q", got)
	}
	if got := write("a"); !reflect.DeepEqual(got, []string{"b", "c"}) {
		t.Fatalf("past after going back %q", got)
	}
}
