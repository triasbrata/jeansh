package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// Compile-time guarantees that ClaudeBackend and ACPBackend satisfy Backend.
var (
	_ Backend = (*ClaudeBackend)(nil)
	_ Backend = (*ACPBackend)(nil)
)

func TestParseAndNormalizeBackend(t *testing.T) {
	cases := []struct {
		in      string
		want    string
		wantErr bool
	}{
		{in: "", want: BackendClaude},
		{in: "claude", want: BackendClaude},
		{in: "agy", want: BackendAgy},
		{in: "codex", wantErr: true},
		{in: "CLAUDE", wantErr: true},
	}
	for _, tc := range cases {
		got, err := parseBackend(tc.in)
		if tc.wantErr {
			if err == nil {
				t.Errorf("parseBackend(%q) = %q, nil; want error", tc.in, got)
			}
			continue
		}
		if err != nil {
			t.Errorf("parseBackend(%q) error = %v; want %q", tc.in, err, tc.want)
			continue
		}
		if got != tc.want {
			t.Errorf("parseBackend(%q) = %q; want %q", tc.in, got, tc.want)
		}
	}
	if got := normalizeBackend(""); got != BackendClaude {
		t.Errorf("normalizeBackend(\"\") = %q; want %q", got, BackendClaude)
	}
	if got := normalizeBackend(BackendAgy); got != BackendAgy {
		t.Errorf("normalizeBackend(%q) = %q; want %q", BackendAgy, got, BackendAgy)
	}
}

func TestBackendInfoEvent(t *testing.T) {
	caps := BackendCapabilities{
		Backend:           BackendClaude,
		Modes:             []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"},
		SupportsBypass:    true,
		SupportsUltracode: true,
		SupportsEffort:    true,
	}
	ev := backendInfoEvent(caps)
	if ev["relay"] != "backend_info" {
		t.Fatalf("relay = %v; want backend_info", ev["relay"])
	}
	if ev["backend"] != BackendClaude {
		t.Fatalf("backend = %v; want %q", ev["backend"], BackendClaude)
	}
	if ev["supports_bypass"] != true || ev["supports_ultracode"] != true || ev["supports_effort"] != true {
		t.Fatalf("unexpected capability flags: %#v", ev)
	}
	modes, ok := ev["modes"].([]string)
	if !ok || !slices.Equal(modes, caps.Modes) {
		t.Fatalf("modes = %#v; want %#v", ev["modes"], caps.Modes)
	}
	// Mutating the event slice must not mutate the source capabilities.
	modes[0] = "mutated"
	if caps.Modes[0] != "default" {
		t.Fatalf("caps.Modes was aliased and mutated: %#v", caps.Modes)
	}
}

func TestVersionIncludesBackendsFeature(t *testing.T) {
	r := newRig(t)
	out, code := r.run(nil, "version")
	if code != 0 {
		t.Fatalf("version exit %d: %s", code, out)
	}
	var v struct {
		Features []string `json:"features"`
	}
	if err := json.Unmarshal([]byte(out), &v); err != nil {
		t.Fatalf("unmarshal version: %v (%s)", err, out)
	}
	if !slices.Contains(v.Features, "backends") {
		t.Errorf("version features = %v; want \"backends\" included", v.Features)
	}
}

func TestStartBackendValidation(t *testing.T) {
	r := newRig(t)
	cwd := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(cwd, 0o700); err != nil {
		t.Fatal(err)
	}

	// Unknown backend is rejected at CLI flag validation with exit code 2.
	out, code := r.run(nil, "start", "--ws", "w", "--tab", "bad", "--cwd", cwd, "--backend", "nope")
	if code != 2 {
		t.Errorf("unknown backend exit = %d, want 2; out=%s", code, out)
	}
	if !strings.Contains(out, "unknown backend") {
		t.Errorf("unknown backend error = %s; want \"unknown backend\"", out)
	}

	// Recognized "agy" backend passes CLI validation and, when agy is not
	// installed on the test host, returns a clear not-installed error.
	out, code = r.run(nil, "start", "--ws", "w", "--tab", "agy", "--cwd", cwd, "--backend", "agy")
	if code == 0 {
		t.Fatalf("start --backend agy unexpectedly succeeded: %s", out)
	}
	if !strings.Contains(out, "not installed") {
		t.Errorf("start --backend agy error = %s; want \"not installed\"", out)
	}
}

func TestBackendMetaPersistenceListAndBanner(t *testing.T) {
	r := newRig(t)
	cwd := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(cwd, 0o700); err != nil {
		t.Fatal(err)
	}

	// Start with explicit --backend claude.
	out, code := r.run(nil, "start", "--ws", "w", "--tab", "t", "--cwd", cwd, "--backend", "claude")
	if code != 0 {
		t.Fatalf("start exit %d: %s", code, out)
	}

	// Verify meta.json persisted "backend": "claude".
	rawMeta, err := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "meta.json"))
	if err != nil {
		t.Fatalf("read raw meta.json: %v", err)
	}
	var metaMap map[string]any
	if err := json.Unmarshal(rawMeta, &metaMap); err != nil {
		t.Fatalf("unmarshal meta.json: %v", err)
	}
	if metaMap["backend"] != BackendClaude {
		t.Errorf("meta.json backend = %v; want %q", metaMap["backend"], BackendClaude)
	}
	mCur, err := readMeta(r.agentDir("w", "t"))
	if err != nil {
		t.Fatalf("readMeta(w/t): %v", err)
	}
	if mCur.BackendSessions[BackendClaude] != mCur.SessionID || mCur.SessionID == "" {
		t.Errorf("BackendSessions[%q] = %q, SessionID = %q; want non-empty and equal",
			BackendClaude, mCur.BackendSessions[BackendClaude], mCur.SessionID)
	}
	if got := mCur.sessionForBackend(BackendClaude); got != mCur.SessionID {
		t.Errorf("sessionForBackend(claude) = %q; want %q", got, mCur.SessionID)
	}
	if got := mCur.sessionForBackend(BackendAgy); got != "" {
		t.Errorf("sessionForBackend(agy) = %q; want empty", got)
	}
	// Multi-backend session map keeps each backend's session ID while syncing
	// SessionID only for the active backend.
	mCur.setBackendSession(BackendAgy, "agy-session-123")
	if mCur.sessionForBackend(BackendAgy) != "agy-session-123" {
		t.Errorf("sessionForBackend(agy) = %q; want agy-session-123", mCur.sessionForBackend(BackendAgy))
	}
	if mCur.SessionID != mCur.BackendSessions[BackendClaude] {
		t.Errorf("SessionID changed when setting inactive backend session: got %q, want %q",
			mCur.SessionID, mCur.BackendSessions[BackendClaude])
	}

	// Write a legacy meta.json without a "backend" field and verify readMeta
	// and `list` default it to "claude".
	legacyDir := r.agentDir("w", "legacy")
	if err := os.MkdirAll(legacyDir, 0o700); err != nil {
		t.Fatal(err)
	}
	legacyJSON := `{"ws":"w","tab":"legacy","session_id":"11111111-1111-4111-8111-111111111111","cwd":"` +
		strings.ReplaceAll(cwd, `\`, `\\`) + `","started":"2026-01-01T00:00:00.000Z"}`
	if err := os.WriteFile(filepath.Join(legacyDir, "meta.json"), []byte(legacyJSON), 0o600); err != nil {
		t.Fatal(err)
	}
	legacyMeta, err := readMeta(legacyDir)
	if err != nil {
		t.Fatalf("readMeta(legacy): %v", err)
	}
	if legacyMeta.Backend != BackendClaude {
		t.Errorf("readMeta(legacy).Backend = %q; want %q", legacyMeta.Backend, BackendClaude)
	}
	if legacyMeta.sessionForBackend(BackendClaude) != "11111111-1111-4111-8111-111111111111" {
		t.Errorf("legacyMeta.sessionForBackend(claude) = %q; want legacy SessionID", legacyMeta.sessionForBackend(BackendClaude))
	}

	// Verify `list` includes "backend": "claude" for both agents.
	listOut, code := r.run(nil, "list", "--ws", "w")
	if code != 0 {
		t.Fatalf("list exit %d: %s", code, listOut)
	}
	var listed struct {
		Agents []struct {
			Tab     string `json:"tab"`
			Backend string `json:"backend"`
		} `json:"agents"`
	}
	if err := json.Unmarshal([]byte(listOut), &listed); err != nil {
		t.Fatalf("unmarshal list: %v (%s)", err, listOut)
	}
	byTab := map[string]string{}
	for _, a := range listed.Agents {
		byTab[a.Tab] = a.Backend
	}
	if byTab["t"] != BackendClaude {
		t.Errorf("list[t].backend = %q; want %q", byTab["t"], BackendClaude)
	}
	if byTab["legacy"] != BackendClaude {
		t.Errorf("list[legacy].backend = %q; want %q", byTab["legacy"], BackendClaude)
	}

	// Verify attach emits the seq-0 backend_info relay banner.
	a := r.attach("dev1")
	ev := a.mustWait("backend_info", func(e env) bool {
		return e.Seq == 0 && e.Ev["relay"] == "backend_info"
	})
	if ev.Ev["backend"] != BackendClaude {
		t.Errorf("backend_info.backend = %v; want %q", ev.Ev["backend"], BackendClaude)
	}
	if ev.Ev["supports_bypass"] != true {
		t.Errorf("backend_info.supports_bypass = %v; want true", ev.Ev["supports_bypass"])
	}
	if ev.Ev["supports_ultracode"] != true {
		t.Errorf("backend_info.supports_ultracode = %v; want true", ev.Ev["supports_ultracode"])
	}
	if ev.Ev["supports_effort"] != true {
		t.Errorf("backend_info.supports_effort = %v; want true", ev.Ev["supports_effort"])
	}
	rawModes, ok := ev.Ev["modes"].([]any)
	if !ok || len(rawModes) != 5 {
		t.Fatalf("backend_info.modes = %#v; want 5 modes", ev.Ev["modes"])
	}
	var gotModes []string
	for _, m := range rawModes {
		s, _ := m.(string)
		gotModes = append(gotModes, s)
	}
	wantModes := []string{"default", "acceptEdits", "plan", "auto", "bypassPermissions"}
	if !slices.Equal(gotModes, wantModes) {
		t.Errorf("backend_info.modes = %v; want %v", gotModes, wantModes)
	}
}
