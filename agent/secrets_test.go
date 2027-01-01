package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
)

func TestValidateProviderBaseURL(t *testing.T) {
	valid := []string{
		"https://api.anthropic.com",
		"https://proxy.example.com:8443/v1",
		"https://1.2.3.4/anthropic",
		"http://localhost:8080",
		"http://localhost:11434/v1",
		"http://api.localhost:3000",
		"http://127.0.0.1:4000",
		"http://127.0.1.1:8000",
		"http://[::1]:8080",
		"http://10.0.0.5:8080",
		"http://172.16.1.10:8080",
		"http://172.31.255.1:8080",
		"http://192.168.1.50:8080",
	}
	for _, u := range valid {
		if _, err := validateProviderBaseURL(u); err != nil {
			t.Errorf("validateProviderBaseURL(%q) unexpected error: %v", u, err)
		}
	}

	invalid := []string{
		"",
		"   ",
		"http://api.example.com",
		"http://8.8.8.8:8080",
		"http://172.15.0.1:8080",
		"http://172.32.0.1:8080",
		"http://192.169.1.1:8080",
		"ftp://example.com",
		"file:///etc/passwd",
		"https://",
		"https://user:pass@api.example.com",
		"https://api.example.com\nX-Bad: 1",
		"not-a-url",
	}
	for _, u := range invalid {
		if got, err := validateProviderBaseURL(u); err == nil {
			t.Errorf("validateProviderBaseURL(%q) = %q, nil; want error", u, got)
		}
	}
}

func TestApplyClaudeAPIEnvStripsInheritedCredentials(t *testing.T) {
	base := []string{
		"PATH=/usr/bin",
		"HOME=/tmp/home",
		"ANTHROPIC_BASE_URL=https://old.example.com",
		"ANTHROPIC_API_KEY=sk-old-secret",
		"ANTHROPIC_AUTH_TOKEN=tok-old",
		"CLAUDE_CODE_OAUTH_TOKEN=oauth-old",
		"OTHER_VAR=keepme",
	}
	got := applyClaudeAPIEnv(base, "https://new.example.com", "sk-new-secret")
	envMap := map[string]string{}
	for _, kv := range got {
		k, v, ok := strings.Cut(kv, "=")
		if !ok {
			t.Fatalf("bad env entry %q", kv)
		}
		if _, dup := envMap[k]; dup {
			t.Errorf("duplicate env key %q", k)
		}
		envMap[k] = v
	}
	if envMap["ANTHROPIC_BASE_URL"] != "https://new.example.com" {
		t.Errorf("ANTHROPIC_BASE_URL = %q; want https://new.example.com", envMap["ANTHROPIC_BASE_URL"])
	}
	if envMap["ANTHROPIC_API_KEY"] != "sk-new-secret" {
		t.Errorf("ANTHROPIC_API_KEY = %q; want sk-new-secret", envMap["ANTHROPIC_API_KEY"])
	}
	if _, ok := envMap["ANTHROPIC_AUTH_TOKEN"]; ok {
		t.Errorf("ANTHROPIC_AUTH_TOKEN should be stripped")
	}
	if _, ok := envMap["CLAUDE_CODE_OAUTH_TOKEN"]; ok {
		t.Errorf("CLAUDE_CODE_OAUTH_TOKEN should be stripped")
	}
	if envMap["OTHER_VAR"] != "keepme" {
		t.Errorf("OTHER_VAR = %q; want keepme", envMap["OTHER_VAR"])
	}
}

func TestProvidersCLILifecycleAndFilePermissions(t *testing.T) {
	r := newRig(t)
	secretKey := "sk-ant-super-secret-value-99999"

	// Initially empty.
	out, code := r.run(nil, "providers", "list")
	if code != 0 {
		t.Fatalf("providers list exit %d: %s", code, out)
	}
	var listResp struct {
		Providers []ProviderInfo `json:"providers"`
	}
	if err := json.Unmarshal([]byte(out), &listResp); err != nil {
		t.Fatalf("unmarshal list: %v (%s)", err, out)
	}
	if len(listResp.Providers) != 0 {
		t.Fatalf("expected 0 providers, got %d", len(listResp.Providers))
	}

	// Reject CLI args to `providers set`.
	if _, code := r.run(nil, "providers", "set", "--api-key", secretKey); code == 0 {
		t.Fatalf("providers set with CLI args should fail")
	}

	// Reject public http:// URL.
	badPayload := `{"id":"pub","name":"Bad","base_url":"http://api.example.com","api_key":"sk-1"}`
	if _, code := r.run([]byte(badPayload), "providers", "set"); code == 0 {
		t.Fatalf("providers set with public http:// should fail")
	}

	// Set a valid provider via stdin.
	payload := `{"id":"myproxy","name":"My Proxy","base_url":"https://proxy.example.com/v1","api_key":"` + secretKey + `","default_model":"claude-sonnet-4-5","kind":"anthropic"}`
	out, code = r.run([]byte(payload), "providers", "set")
	if code != 0 {
		t.Fatalf("providers set exit %d: %s", code, out)
	}
	if strings.Contains(out, secretKey) {
		t.Fatalf("providers set output leaked API key: %s", out)
	}

	// Verify file permissions on Unix: parent dir 0700, provider_secrets.json 0600.
	stateDir := filepath.Join(r.home, ".local", "state", "jeansh")
	providersFile := filepath.Join(stateDir, providersFileName)
	secretsFile := filepath.Join(stateDir, providerSecretsFile)
	if runtime.GOOS != "windows" {
		if st, err := os.Stat(stateDir); err != nil {
			t.Fatalf("stat stateDir: %v", err)
		} else if perm := st.Mode().Perm(); perm != 0o700 {
			t.Errorf("stateDir perm = %#o; want 0700", perm)
		}
		if st, err := os.Stat(secretsFile); err != nil {
			t.Fatalf("stat provider_secrets.json: %v", err)
		} else if perm := st.Mode().Perm(); perm != 0o600 {
			t.Errorf("provider_secrets.json perm = %#o; want 0600", perm)
		}
	}

	// providers.json must NEVER contain the API key.
	if b, err := os.ReadFile(providersFile); err != nil {
		t.Fatalf("read providers.json: %v", err)
	} else if strings.Contains(string(b), secretKey) {
		t.Fatalf("providers.json leaked API key!")
	}

	// `providers list` must return has_key: true and NEVER echo the raw key.
	out, code = r.run(nil, "providers", "list")
	if code != 0 {
		t.Fatalf("providers list exit %d: %s", code, out)
	}
	if strings.Contains(out, secretKey) {
		t.Fatalf("providers list leaked API key: %s", out)
	}
	if err := json.Unmarshal([]byte(out), &listResp); err != nil {
		t.Fatalf("unmarshal list: %v", err)
	}
	if len(listResp.Providers) != 1 {
		t.Fatalf("expected 1 provider, got %d", len(listResp.Providers))
	}
	p := listResp.Providers[0]
	if p.ID != "myproxy" || p.Name != "My Proxy" || p.BaseURL != "https://proxy.example.com/v1" || p.DefaultModel != "claude-sonnet-4-5" || !p.HasKey {
		t.Fatalf("unexpected provider info: %+v", p)
	}

	// Update profile without api_key -> preserves existing secret key!
	editPayload := `{"id":"myproxy","name":"My Proxy Renamed","base_url":"http://127.0.0.1:4000","default_model":"deepseek-chat"}`
	out, code = r.run([]byte(editPayload), "providers", "set")
	if code != 0 {
		t.Fatalf("providers set (edit) exit %d: %s", code, out)
	}
	if strings.Contains(out, secretKey) {
		t.Fatalf("providers set (edit) leaked API key")
	}
	var setResp struct {
		Provider ProviderInfo `json:"provider"`
	}
	if err := json.Unmarshal([]byte(out), &setResp); err != nil {
		t.Fatalf("unmarshal set resp: %v", err)
	}
	if !setResp.Provider.HasKey || setResp.Provider.Name != "My Proxy Renamed" {
		t.Fatalf("expected preserved key and updated name, got %+v", setResp.Provider)
	}

	// `jeansh-agent backends` exposes claude-api:myproxy and never leaks key.
	out, code = r.run(nil, "backends")
	if code != 0 {
		t.Fatalf("backends exit %d: %s", code, out)
	}
	if strings.Contains(out, secretKey) {
		t.Fatalf("backends output leaked API key!")
	}
	var backends []backendAvailability
	if err := json.Unmarshal([]byte(out), &backends); err != nil {
		t.Fatalf("unmarshal backends: %v (%s)", err, out)
	}
	idx := slices.IndexFunc(backends, func(b backendAvailability) bool { return b.ID == "claude-api:myproxy" })
	if idx < 0 {
		t.Fatalf("expected claude-api:myproxy in backends output: %+v", backends)
	}
	if backends[idx].Name != "My Proxy Renamed" || backends[idx].BaseURL != "http://127.0.0.1:4000" || backends[idx].DefaultModel != "deepseek-chat" {
		t.Fatalf("unexpected backend entry: %+v", backends[idx])
	}

	// Remove deletes both profile and secret.
	out, code = r.run(nil, "providers", "remove", "--id", "myproxy")
	if code != 0 {
		t.Fatalf("providers remove exit %d: %s", code, out)
	}
	out, code = r.run(nil, "providers", "list")
	if code != 0 {
		t.Fatalf("providers list after remove exit %d: %s", code, out)
	}
	listResp.Providers = nil
	if err := json.Unmarshal([]byte(out), &listResp); err != nil {
		t.Fatalf("unmarshal list: %v", err)
	}
	if len(listResp.Providers) != 0 {
		t.Fatalf("expected 0 providers after remove, got %d", len(listResp.Providers))
	}
	if b, err := os.ReadFile(secretsFile); err == nil && strings.Contains(string(b), secretKey) {
		t.Fatalf("provider_secrets.json still contains removed API key!")
	}
}

func TestVersionIncludesProvidersFeature(t *testing.T) {
	r := newRig(t)
	out, code := r.run(nil, "version")
	if code != 0 {
		t.Fatalf("version exit %d: %s", code, out)
	}
	var v struct {
		Features []string `json:"features"`
	}
	if err := json.Unmarshal([]byte(out), &v); err != nil {
		t.Fatalf("unmarshal version: %v", err)
	}
	if !slices.Contains(v.Features, "providers") {
		t.Errorf("version features = %v; want \"providers\" included", v.Features)
	}
}
