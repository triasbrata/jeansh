package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
)

const (
	BackendClaudeAPIPrefix  = "claude-api:"
	BackendOpenAIHTTPPrefix = "openai-http:"
	ProviderKindAnthropic   = "anthropic"
	ProviderKindOpenAIHTTP  = "openai-http"

	providersFileName   = "providers.json"
	providerSecretsFile = "provider_secrets.json"
	providersLockFile   = "providers.lock"

	maxProviderStdinBytes = 64 << 10
	maxProviderKeyLen     = 8192
	maxProviderNameLen    = 100
	maxProviderModelLen   = 128
)

// ProviderProfile is a named custom Anthropic-compatible API endpoint stored
// in stateRoot()/providers.json. API keys are NEVER stored in this struct or
// file — they live exclusively in provider_secrets.json (0600).
type ProviderProfile struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	BaseURL      string `json:"base_url"`
	DefaultModel string `json:"default_model,omitempty"`
	Kind         string `json:"kind"`
}

// ProviderInfo is the sanitized response returned by `jeansh-agent providers`
// commands. It never contains raw API keys.
type ProviderInfo struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	BaseURL      string `json:"base_url"`
	DefaultModel string `json:"default_model,omitempty"`
	Kind         string `json:"kind"`
	HasKey       bool   `json:"has_key"`
}

type providersFilePayload struct {
	Providers []ProviderProfile `json:"providers"`
}

type providerSecretsPayload struct {
	Keys map[string]string `json:"keys"`
}

func providersPath() string       { return filepath.Join(stateRoot(), providersFileName) }
func providerSecretsPath() string { return filepath.Join(stateRoot(), providerSecretsFile) }
func providersLockPath() string   { return filepath.Join(stateRoot(), providersLockFile) }

// isClaudeAPIBackend reports whether id is a valid custom Anthropic-compatible
// backend ID of the form "claude-api:<profile-id>".
func isClaudeAPIBackend(id string) bool {
	_, ok := claudeAPIProfileID(id)
	return ok
}

// claudeAPIProfileID extracts <profile-id> from "claude-api:<profile-id>".
func claudeAPIProfileID(id string) (string, bool) {
	if !strings.HasPrefix(id, BackendClaudeAPIPrefix) {
		return "", false
	}
	pid := strings.TrimPrefix(id, BackendClaudeAPIPrefix)
	if !validID(pid) {
		return "", false
	}
	return pid, true
}

// isClaudeBackend reports whether id runs on ClaudeBackend (either default
// "claude" or a custom "claude-api:<profile-id>").
func isClaudeBackend(id string) bool {
	id = normalizeBackend(id)
	return id == BackendClaude || isClaudeAPIBackend(id)
}

// isOpenAIHTTPBackend reports whether id is a valid pure-HTTP OpenAI-compatible
// backend ID of the form "openai-http:<profile-id>".
func isOpenAIHTTPBackend(id string) bool {
	_, ok := openAIHTTPProfileID(id)
	return ok
}

// openAIHTTPProfileID extracts <profile-id> from "openai-http:<profile-id>".
func openAIHTTPProfileID(id string) (string, bool) {
	if !strings.HasPrefix(id, BackendOpenAIHTTPPrefix) {
		return "", false
	}
	pid := strings.TrimPrefix(id, BackendOpenAIHTTPPrefix)
	if !validID(pid) {
		return "", false
	}
	return pid, true
}

// backendIDForProvider returns the canonical backend ID for a ProviderProfile.
func backendIDForProvider(p ProviderProfile) string {
	if p.Kind == ProviderKindOpenAIHTTP {
		return BackendOpenAIHTTPPrefix + p.ID
	}
	return BackendClaudeAPIPrefix + p.ID
}

func hasControlChars(s string) bool {
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return true
		}
	}
	return false
}

// isRFC1918 reports whether ip is in 10.0.0.0/8, 172.16.0.0/12, or 192.168.0.0/16.
func isRFC1918(ip net.IP) bool {
	v4 := ip.To4()
	if v4 == nil {
		return false
	}
	switch {
	case v4[0] == 10:
		return true
	case v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31:
		return true
	case v4[0] == 192 && v4[1] == 168:
		return true
	default:
		return false
	}
}

// isPrivateOrLoopbackHost reports whether host is localhost, a loopback IP, or
// an RFC1918 private IPv4 address.
func isPrivateOrLoopbackHost(host string) bool {
	h := strings.ToLower(strings.TrimSuffix(host, "."))
	if h == "localhost" || strings.HasSuffix(h, ".localhost") {
		return true
	}
	ip := net.ParseIP(h)
	if ip == nil {
		return false
	}
	return ip.IsLoopback() || isRFC1918(ip)
}

// validateProviderBaseURL validates a custom Anthropic-compatible API base URL.
// Allows https:// for any host, and http:// ONLY for loopback or RFC1918
// private hosts. Rejects empty URLs, unsupported schemes, userinfo, and
// control characters.
func validateProviderBaseURL(raw string) (string, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return "", errors.New("base_url is required")
	}
	if hasControlChars(s) {
		return "", errors.New("base_url contains control characters")
	}
	u, err := url.Parse(s)
	if err != nil {
		return "", fmt.Errorf("invalid base_url: %w", err)
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "https" && scheme != "http" {
		return "", fmt.Errorf("base_url scheme %q is not allowed (use https://, or http:// for loopback/private hosts)", u.Scheme)
	}
	if u.User != nil {
		return "", errors.New("base_url must not contain embedded credentials")
	}
	host := u.Hostname()
	if host == "" {
		return "", errors.New("base_url must include a host")
	}
	if scheme == "http" && !isPrivateOrLoopbackHost(host) {
		return "", fmt.Errorf("http:// base_url is only allowed for localhost, loopback, or RFC1918 private hosts (got %q); use https://", host)
	}
	return s, nil
}

func validateProviderAPIKey(key string) error {
	if len(key) > maxProviderKeyLen {
		return fmt.Errorf("api_key exceeds %d bytes", maxProviderKeyLen)
	}
	if hasControlChars(key) {
		return errors.New("api_key contains control characters")
	}
	return nil
}

func readProviderProfiles() ([]ProviderProfile, error) {
	b, err := readFileRetry(providersPath())
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	var payload providersFilePayload
	if err := json.Unmarshal(b, &payload); err != nil {
		return nil, err
	}
	out := make([]ProviderProfile, 0, len(payload.Providers))
	for _, p := range payload.Providers {
		if !validID(p.ID) {
			continue
		}
		if p.Kind == "" {
			p.Kind = ProviderKindAnthropic
		}
		out = append(out, p)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out, nil
}

func readProviderSecrets() (map[string]string, error) {
	path := providerSecretsPath()
	b, err := readFileRetry(path)
	if err != nil {
		if os.IsNotExist(err) {
			return map[string]string{}, nil
		}
		return nil, err
	}
	var payload providerSecretsPayload
	if err := json.Unmarshal(b, &payload); err != nil {
		return nil, err
	}
	if payload.Keys == nil {
		return map[string]string{}, nil
	}
	return payload.Keys, nil
}

func writeProviderProfiles(profiles []ProviderProfile) error {
	if err := mkPrivDirs(stateRoot(), stateRoot()); err != nil {
		return err
	}
	sorted := append([]ProviderProfile(nil), profiles...)
	sort.Slice(sorted, func(i, j int) bool { return sorted[i].ID < sorted[j].ID })
	b, err := json.MarshalIndent(providersFilePayload{Providers: sorted}, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(providersPath(), append(b, '\n'))
}

func writeProviderSecrets(keys map[string]string) error {
	if err := mkPrivDirs(stateRoot(), stateRoot()); err != nil {
		return err
	}
	clean := map[string]string{}
	for k, v := range keys {
		if validID(k) && v != "" {
			clean[k] = v
		}
	}
	b, err := json.MarshalIndent(providerSecretsPayload{Keys: clean}, "", "  ")
	if err != nil {
		return err
	}
	path := providerSecretsPath()
	if err := writeFileAtomic(path, append(b, '\n')); err != nil {
		return err
	}
	if runtime.GOOS != "windows" {
		if err := os.Chmod(path, 0o600); err != nil {
			return err
		}
	}
	return nil
}

// lookupProvider resolves a custom provider profile and its API key from the
// host secret store.
func lookupProvider(id string) (ProviderProfile, string, error) {
	if !validID(id) {
		return ProviderProfile{}, "", fmt.Errorf("invalid provider id %q", id)
	}
	profiles, err := readProviderProfiles()
	if err != nil {
		return ProviderProfile{}, "", fmt.Errorf("cannot read providers: %w", err)
	}
	for _, p := range profiles {
		if p.ID != id {
			continue
		}
		if _, err := validateProviderBaseURL(p.BaseURL); err != nil {
			return ProviderProfile{}, "", fmt.Errorf("provider %q has invalid base_url: %w", id, err)
		}
		secrets, err := readProviderSecrets()
		if err != nil {
			return ProviderProfile{}, "", fmt.Errorf("cannot read provider secrets: %w", err)
		}
		return p, secrets[id], nil
	}
	return ProviderProfile{}, "", fmt.Errorf("unknown API provider %q", id)
}

func isAnthropicCredentialEnv(key string) bool {
	if runtime.GOOS == "windows" {
		key = strings.ToUpper(key)
	}
	switch key {
	case "ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN":
		return true
	default:
		return false
	}
}

// applyClaudeAPIEnv returns a copy of baseEnv with any inherited Anthropic or
// Claude OAuth credential variables stripped, and ANTHROPIC_BASE_URL (plus
// ANTHROPIC_API_KEY when non-empty) injected.
func applyClaudeAPIEnv(baseEnv []string, baseURL, apiKey string) []string {
	out := make([]string, 0, len(baseEnv)+2)
	for _, kv := range baseEnv {
		k, _, ok := strings.Cut(kv, "=")
		if ok && isAnthropicCredentialEnv(k) {
			continue
		}
		out = append(out, kv)
	}
	if baseURL != "" {
		out = append(out, "ANTHROPIC_BASE_URL="+baseURL)
	}
	if apiKey != "" {
		out = append(out, "ANTHROPIC_API_KEY="+apiKey)
	}
	return out
}

func listProviderInfos() ([]ProviderInfo, error) {
	profiles, err := readProviderProfiles()
	if err != nil {
		return nil, err
	}
	secrets, err := readProviderSecrets()
	if err != nil {
		return nil, err
	}
	out := make([]ProviderInfo, 0, len(profiles))
	for _, p := range profiles {
		out = append(out, ProviderInfo{
			ID:           p.ID,
			Name:         p.Name,
			BaseURL:      p.BaseURL,
			DefaultModel: p.DefaultModel,
			Kind:         p.Kind,
			HasKey:       secrets[p.ID] != "",
		})
	}
	return out, nil
}

func cmdProviders(args []string) int {
	if len(args) == 0 {
		return fail(2, "providers: expected list, set, or remove")
	}
	switch args[0] {
	case "list":
		return cmdProvidersList(args[1:])
	case "set":
		return cmdProvidersSet(args[1:])
	case "remove":
		return cmdProvidersRemove(args[1:])
	default:
		return fail(2, "providers: unknown subcommand %q (expected list, set, or remove)", args[0])
	}
}

func cmdProvidersList(args []string) int {
	fs := newFlags("providers list")
	if err := fs.Parse(args); err != nil {
		return fail(2, "providers list: %v", err)
	}
	infos, err := listProviderInfos()
	if err != nil {
		return fail(1, "providers list: %v", err)
	}
	return printJSON(map[string]any{"providers": infos})
}

func cmdProvidersSet(args []string) int {
	fs := newFlags("providers set")
	if err := fs.Parse(args); err != nil {
		return fail(2, "providers set: %v", err)
	}
	if fs.NArg() > 0 {
		return fail(2, "providers set: pass JSON payload on stdin (never as CLI arguments)")
	}
	var req struct {
		ID           string `json:"id"`
		Name         string `json:"name"`
		BaseURL      string `json:"base_url"`
		APIKey       string `json:"api_key"`
		ClearKey     bool   `json:"clear_key"`
		DefaultModel string `json:"default_model"`
		Kind         string `json:"kind"`
	}
	dec := json.NewDecoder(io.LimitReader(os.Stdin, maxProviderStdinBytes))
	if err := dec.Decode(&req); err != nil {
		return fail(2, "providers set: invalid JSON payload on stdin: %v", err)
	}
	id := strings.TrimSpace(req.ID)
	if !validID(id) {
		return fail(2, "providers set: id must match [a-z0-9-]{1,64}")
	}
	name := strings.TrimSpace(req.Name)
	if name == "" {
		return fail(2, "providers set: name is required")
	}
	if len(name) > maxProviderNameLen || hasControlChars(name) {
		return fail(2, "providers set: invalid name")
	}
	baseURL, err := validateProviderBaseURL(req.BaseURL)
	if err != nil {
		return fail(2, "providers set: %v", err)
	}
	kind := strings.TrimSpace(req.Kind)
	if kind == "" {
		kind = ProviderKindAnthropic
	}
	if kind != ProviderKindAnthropic && kind != ProviderKindOpenAIHTTP {
		return fail(2, "providers set: unsupported kind %q (expected %q or %q)", kind, ProviderKindAnthropic, ProviderKindOpenAIHTTP)
	}
	defaultModel := strings.TrimSpace(req.DefaultModel)
	if defaultModel != "" {
		if len(defaultModel) > maxProviderModelLen || hasControlChars(defaultModel) || !acpModelRe.MatchString(defaultModel) {
			return fail(2, "providers set: invalid default_model")
		}
	}
	if err := validateProviderAPIKey(req.APIKey); err != nil {
		return fail(2, "providers set: %v", err)
	}

	if err := mkPrivDirs(stateRoot(), stateRoot()); err != nil {
		return fail(1, "providers set: %v", err)
	}
	lk, ok, err := lockFile(providersLockPath(), false)
	if err != nil || !ok {
		return fail(1, "providers set: cannot lock provider store: %v", err)
	}
	defer lk.Close()

	profiles, err := readProviderProfiles()
	if err != nil {
		return fail(1, "providers set: %v", err)
	}
	secrets, err := readProviderSecrets()
	if err != nil {
		return fail(1, "providers set: %v", err)
	}

	profile := ProviderProfile{
		ID:           id,
		Name:         name,
		BaseURL:      baseURL,
		DefaultModel: defaultModel,
		Kind:         kind,
	}
	replaced := false
	for i := range profiles {
		if profiles[i].ID == id {
			profiles[i] = profile
			replaced = true
			break
		}
	}
	if !replaced {
		profiles = append(profiles, profile)
	}

	if req.ClearKey {
		delete(secrets, id)
	} else if req.APIKey != "" {
		secrets[id] = req.APIKey
	}

	if err := writeProviderSecrets(secrets); err != nil {
		return fail(1, "providers set: cannot write secrets: %v", err)
	}
	if err := writeProviderProfiles(profiles); err != nil {
		return fail(1, "providers set: cannot write profiles: %v", err)
	}

	return printJSON(map[string]any{
		"provider": ProviderInfo{
			ID:           profile.ID,
			Name:         profile.Name,
			BaseURL:      profile.BaseURL,
			DefaultModel: profile.DefaultModel,
			Kind:         profile.Kind,
			HasKey:       secrets[id] != "",
		},
	})
}

func cmdProvidersRemove(args []string) int {
	fs := newFlags("providers remove")
	idFlag := fs.String("id", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "providers remove: %v", err)
	}
	id := strings.TrimSpace(*idFlag)
	if id == "" && fs.NArg() == 1 {
		id = strings.TrimSpace(fs.Arg(0))
	}
	if !validID(id) {
		return fail(2, "providers remove: --id must match [a-z0-9-]{1,64}")
	}

	if err := mkPrivDirs(stateRoot(), stateRoot()); err != nil {
		return fail(1, "providers remove: %v", err)
	}
	lk, ok, err := lockFile(providersLockPath(), false)
	if err != nil || !ok {
		return fail(1, "providers remove: cannot lock provider store: %v", err)
	}
	defer lk.Close()

	profiles, err := readProviderProfiles()
	if err != nil {
		return fail(1, "providers remove: %v", err)
	}
	secrets, err := readProviderSecrets()
	if err != nil {
		return fail(1, "providers remove: %v", err)
	}

	found := false
	kept := make([]ProviderProfile, 0, len(profiles))
	for _, p := range profiles {
		if p.ID == id {
			found = true
			continue
		}
		kept = append(kept, p)
	}
	_, hadSecret := secrets[id]
	delete(secrets, id)

	if found {
		if err := writeProviderProfiles(kept); err != nil {
			return fail(1, "providers remove: cannot write profiles: %v", err)
		}
	}
	if hadSecret {
		if err := writeProviderSecrets(secrets); err != nil {
			return fail(1, "providers remove: cannot write secrets: %v", err)
		}
	}

	return printJSON(map[string]any{"removed": found || hadSecret, "id": id})
}
