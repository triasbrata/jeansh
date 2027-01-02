package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestClaudeAPIBackendEnvArgvAndNoSecretLeakage(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses POSIX sh fake claude script")
	}
	r := newRig(t)
	secretKey := "sk-ant-custom-secret-do-not-leak-42"
	baseURL := "http://127.0.0.1:41234/v1"
	defaultModel := "custom-sonnet-4"

	// Create a fake claude binary that dumps its argv and relevant env vars to
	// a capture file, then speaks minimal stream-json.
	captureFile := filepath.Join(r.home, "claude_capture.txt")
	fakeBinDir := filepath.Join(r.home, "fakebin")
	if err := os.MkdirAll(fakeBinDir, 0o755); err != nil {
		t.Fatal(err)
	}
	fakeClaude := filepath.Join(fakeBinDir, "claude")
	script := `#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "2.1.0 (Claude Code)"
  exit 0
fi
{
  printf 'ARGV=%s\n' "$*"
  printf 'ANTHROPIC_BASE_URL=%s\n' "$ANTHROPIC_BASE_URL"
  printf 'ANTHROPIC_API_KEY=%s\n' "$ANTHROPIC_API_KEY"
  printf 'ANTHROPIC_AUTH_TOKEN=%s\n' "$ANTHROPIC_AUTH_TOKEN"
  printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$CLAUDE_CODE_OAUTH_TOKEN"
} > "` + captureFile + `"
printf '{"type":"system","subtype":"init","session_id":"00000000-0000-4000-8000-000000000001","model":"` + defaultModel + `"}\n'
while IFS= read -r line; do
  :
done
`
	if err := os.WriteFile(fakeClaude, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	// Put fakebin first on PATH and poison inherited env with old credentials.
	r.env = append(r.env,
		"PATH="+fakeBinDir+":"+os.Getenv("PATH"),
		"ANTHROPIC_BASE_URL=https://inherited.invalid",
		"ANTHROPIC_API_KEY=sk-inherited-invalid",
		"ANTHROPIC_AUTH_TOKEN=tok-inherited-invalid",
		"CLAUDE_CODE_OAUTH_TOKEN=oauth-inherited-invalid",
	)

	// Register custom provider via CLI stdin.
	payload := `{"id":"myproxy","name":"My Proxy","base_url":"` + baseURL + `","api_key":"` + secretKey + `","default_model":"` + defaultModel + `","kind":"anthropic"}`
	if out, code := r.run([]byte(payload), "providers", "set"); code != 0 {
		t.Fatalf("providers set failed (%d): %s", code, out)
	}

	cwd := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(cwd, 0o755); err != nil {
		t.Fatal(err)
	}

	// Start agent with --backend claude-api:myproxy (no explicit --model so
	// profile default_model should apply).
	out, code := r.run(nil, "start", "--ws", "w1", "--tab", "t1", "--cwd", cwd, "--backend", "claude-api:myproxy")
	if code != 0 {
		t.Fatalf("start failed (%d): %s", code, out)
	}
	defer r.run(nil, "stop", "--ws", "w1", "--tab", "t1")

	// Read captured argv and env from the spawned claude child.
	capBytes, err := os.ReadFile(captureFile)
	if err != nil {
		t.Fatalf("read capture file: %v", err)
	}
	capText := string(capBytes)
	if !strings.Contains(capText, "ANTHROPIC_BASE_URL="+baseURL+"\n") {
		t.Errorf("child did not receive ANTHROPIC_BASE_URL=%s:\n%s", baseURL, capText)
	}
	if !strings.Contains(capText, "ANTHROPIC_API_KEY="+secretKey+"\n") {
		t.Errorf("child did not receive ANTHROPIC_API_KEY:\n%s", capText)
	}
	if !strings.Contains(capText, "ANTHROPIC_AUTH_TOKEN=\n") {
		t.Errorf("inherited ANTHROPIC_AUTH_TOKEN was not stripped:\n%s", capText)
	}
	if !strings.Contains(capText, "CLAUDE_CODE_OAUTH_TOKEN=\n") {
		t.Errorf("inherited CLAUDE_CODE_OAUTH_TOKEN was not stripped:\n%s", capText)
	}
	if !strings.Contains(capText, "--model "+defaultModel) {
		t.Errorf("expected profile default_model %q in argv:\n%s", defaultModel, capText)
	}
	// API key must NEVER appear in argv.
	for _, line := range strings.Split(capText, "\n") {
		if strings.HasPrefix(line, "ARGV=") && strings.Contains(line, secretKey) {
			t.Fatalf("API key leaked into child argv: %s", line)
		}
	}

	// Verify API key does not appear in meta.json, ledger.jsonl, diag.log, agent.err, or ws files.
	agentStateDir := r.agentDir("w1", "t1")
	for _, name := range []string{"meta.json", "ledger.jsonl", "diag.log", "agent.err", "claude.err", "events.log"} {
		p := filepath.Join(agentStateDir, name)
		if b, err := os.ReadFile(p); err == nil {
			if strings.Contains(string(b), secretKey) {
				t.Errorf("secret leaked into %s!", name)
			}
		}
	}

	// Verify meta.json records backend = "claude-api:myproxy".
	metaBytes, err := os.ReadFile(filepath.Join(agentStateDir, "meta.json"))
	if err != nil {
		t.Fatalf("read meta.json: %v", err)
	}
	var m meta
	if err := json.Unmarshal(metaBytes, &m); err != nil {
		t.Fatalf("unmarshal meta.json: %v", err)
	}
	if m.Backend != "claude-api:myproxy" {
		t.Errorf("meta.Backend = %q; want claude-api:myproxy", m.Backend)
	}
}

func TestSwitchBackendWithCustomClaudeAPIProfile(t *testing.T) {
	// Verify parseBackend and server.switchBackend cleanly switch between
	// claude <-> claude-api:myproxy <-> agy using fake backends.
	dir := t.TempDir()
	t.Setenv("HOME", dir)
	t.Setenv("USERPROFILE", dir)
	t.Setenv("LOCALAPPDATA", filepath.Join(dir, "AppData", "Local"))
	t.Setenv("APPDATA", filepath.Join(dir, "AppData", "Roaming"))
	if err := writeProviderProfiles([]ProviderProfile{{
		ID:           "myproxy",
		Name:         "My Proxy",
		BaseURL:      "https://proxy.example.com",
		DefaultModel: "claude-sonnet-4-5",
		Kind:         ProviderKindAnthropic,
	}}); err != nil {
		t.Fatal(err)
	}
	if err := writeProviderSecrets(map[string]string{"myproxy": "sk-test-switch"}); err != nil {
		t.Fatal(err)
	}

	s, _ := newSwitchTestServer(t, BackendClaude, uuidV4(), "default")
	s.preflightBackendFn = func(target string) error {
		if pid, ok := claudeAPIProfileID(target); ok {
			_, _, err := lookupProvider(pid)
			return err
		}
		return nil
	}
	s.newBackendFn = func(backendID string, srv *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
		return newMockSwitchBackend(backendID, srv, onEvent), nil
	}

	c := attachFakeClient(s, "test-client")

	// 1. Switch claude -> claude-api:myproxy
	s.switchBackend(c, "req-1", "claude-api:myproxy", false)
	env, _ := waitRelayEvent(t, c, "backend_switched", 5*time.Second)
	if env.Ev["from"] != BackendClaude || env.Ev["to"] != "claude-api:myproxy" {
		t.Fatalf("unexpected switch event 1: %#v", env.Ev)
	}
	s.mu.Lock()
	gotBackend := s.backendIDLocked()
	s.mu.Unlock()
	if gotBackend != "claude-api:myproxy" {
		t.Fatalf("backend = %q; want claude-api:myproxy", gotBackend)
	}

	// 2. Switch claude-api:myproxy -> agy
	s.switchBackend(c, "req-2", BackendAgy, false)
	env, _ = waitRelayEvent(t, c, "backend_switched", 5*time.Second)
	if env.Ev["from"] != "claude-api:myproxy" || env.Ev["to"] != BackendAgy {
		t.Fatalf("unexpected switch event 2: %#v", env.Ev)
	}

	// 3. Switch agy -> claude-api:myproxy
	s.switchBackend(c, "req-3", "claude-api:myproxy", false)
	env, _ = waitRelayEvent(t, c, "backend_switched", 5*time.Second)
	if env.Ev["from"] != BackendAgy || env.Ev["to"] != "claude-api:myproxy" {
		t.Fatalf("unexpected switch event 3: %#v", env.Ev)
	}

	// 4. Switch claude-api:myproxy -> claude
	s.switchBackend(c, "req-4", BackendClaude, false)
	env, _ = waitRelayEvent(t, c, "backend_switched", 5*time.Second)
	if env.Ev["from"] != "claude-api:myproxy" || env.Ev["to"] != BackendClaude {
		t.Fatalf("unexpected switch event 4: %#v", env.Ev)
	}

	// Verify ledger.jsonl never contains the secret key.
	if b, err := os.ReadFile(filepath.Join(s.dir, ledgerFile)); err == nil {
		if strings.Contains(string(b), "sk-test-switch") {
			t.Fatalf("ledger.jsonl leaked API key!")
		}
	}
}
