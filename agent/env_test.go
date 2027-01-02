//go:build !windows

package main

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestMergeInteractiveEnvMergesPathWithoutDuplicates(t *testing.T) {
	env := []string{"HOME=/home/u", "PATH=/opt/homebrew/bin:/usr/bin:/bin", "KEEP=relay"}
	extra := map[string]string{
		"PATH":            "/home/u/.local/bin:/opt/homebrew/bin:/usr/bin",
		"MY_CUSTOM_TOKEN": "secret-val",
		"KEEP":            "shell",
		"SHLVL":           "3",
	}
	out, added := mergeInteractiveEnv(env, extra)
	if strings.Join(added, ",") != "MY_CUSTOM_TOKEN" {
		t.Fatalf("added = %v, want [MY_CUSTOM_TOKEN]", added)
	}
	pathCount := 0
	for _, kv := range out {
		if strings.HasPrefix(kv, "PATH=") {
			pathCount++
		}
	}
	if pathCount != 1 {
		t.Fatalf("expected exactly 1 PATH entry, got %d: %v", pathCount, out)
	}
	got := envMap(out)
	wantPath := "/home/u/.local/bin:/opt/homebrew/bin:/usr/bin:/bin"
	if got["PATH"] != wantPath {
		t.Errorf("PATH = %q, want %q", got["PATH"], wantPath)
	}
	if got["MY_CUSTOM_TOKEN"] != "secret-val" {
		t.Errorf("MY_CUSTOM_TOKEN = %q, want %q", got["MY_CUSTOM_TOKEN"], "secret-val")
	}
	if got["KEEP"] != "relay" {
		t.Errorf("KEEP = %q, want relay", got["KEEP"])
	}
	if _, ok := got["SHLVL"]; ok {
		t.Errorf("session var SHLVL should not be merged: %v", got)
	}
}

func TestBuildChildEnvIncludesLocalBinFallbackWhenDirExists(t *testing.T) {
	homeWithBin := t.TempDir()
	localBin := filepath.Join(homeWithBin, ".local", "bin")
	if err := os.MkdirAll(localBin, 0o755); err != nil {
		t.Fatal(err)
	}
	got := envMap(buildChildEnv([]string{"PATH=/usr/bin:/bin"}, nil, homeWithBin, "alice"))
	parts := filepath.SplitList(got["PATH"])
	if !slices.Contains(parts, localBin) {
		t.Errorf("expected %q in PATH %q", localBin, got["PATH"])
	}

	homeWithoutBin := t.TempDir()
	got2 := envMap(buildChildEnv([]string{"PATH=/usr/bin:/bin"}, nil, homeWithoutBin, "alice"))
	if got2["PATH"] != "/usr/bin:/bin" {
		t.Errorf("unexpected PATH when ~/.local/bin does not exist: %q", got2["PATH"])
	}
}

// writeFakeInteractiveShell creates a POSIX shell script that mimics macOS zsh:
//   - `-lc`  (non-interactive login, ~/.zprofile only): bare PATH=/usr/bin:/bin
//   - `-lic` (interactive login, ~/.zprofile + ~/.zshrc): adds localBin to PATH
//     and exports MY_CUSTOM_TOKEN=secret-val plus any extraExports.
func writeFakeInteractiveShell(t *testing.T, localBin string, extraExports map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	shPath := filepath.Join(dir, "fakesh")
	var exports strings.Builder
	exports.WriteString("export MY_CUSTOM_TOKEN='secret-val'\n")
	for k, v := range extraExports {
		exports.WriteString("export " + k + "=" + shellQuote(v) + "\n")
	}
	script := "#!/bin/sh\n" +
		"mode=\"$1\"\n" +
		"cmd=\"$2\"\n" +
		"case \"$mode\" in\n" +
		"  -lic)\n" +
		"    PATH=" + shellQuote(localBin+":/usr/bin:/bin") + "\n" +
		"    export PATH\n" +
		exports.String() +
		"    ;;\n" +
		"  -lc)\n" +
		"    PATH=/usr/bin:/bin\n" +
		"    export PATH\n" +
		"    ;;\n" +
		"esac\n" +
		"exec /bin/sh -c \"$cmd\"\n"
	if err := os.WriteFile(shPath, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return shPath
}

func replaceRigEnv(env []string, key, val string) []string {
	prefix := key + "="
	for i, kv := range env {
		if strings.HasPrefix(kv, prefix) {
			env[i] = prefix + val
			return env
		}
	}
	return append(env, prefix+val)
}

func TestAllBackendsReceiveInteractiveShellPathAndEnv(t *testing.T) {
	t.Run("ClaudeBackend", func(t *testing.T) {
		r := newRig(t)
		localBin := filepath.Join(r.home, ".local", "bin")
		if err := os.MkdirAll(localBin, 0o755); err != nil {
			t.Fatal(err)
		}
		fakeShell := writeFakeInteractiveShell(t, localBin, nil)
		captureFile := filepath.Join(r.home, "claude_env_capture.txt")

		// Install fake claude inside ~/.local/bin (only reachable via -lic PATH).
		fakeClaude := filepath.Join(localBin, "claude")
		claudeScript := `#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "2.1.0 (Claude Code)"
  exit 0
fi
{
  printf 'PATH=%s\n' "$PATH"
  printf 'MY_CUSTOM_TOKEN=%s\n' "$MY_CUSTOM_TOKEN"
} > "` + captureFile + `"
printf '{"type":"system","subtype":"init","session_id":"00000000-0000-4000-8000-000000000001","model":"claude-sonnet-4"}\n'
while IFS= read -r line; do
  :
done
`
		if err := os.WriteFile(fakeClaude, []byte(claudeScript), 0o755); err != nil {
			t.Fatal(err)
		}

		r.env = replaceRigEnv(r.env, "SHELL", fakeShell)
		r.env = replaceRigEnv(r.env, "PATH", "/usr/bin:/bin")
		r.env = replaceRigEnv(r.env, "JEANSH_AGENT_LOGIN_ENV", "on")

		cwd := filepath.Join(r.home, "proj")
		if err := os.MkdirAll(cwd, 0o755); err != nil {
			t.Fatal(err)
		}
		if out, code := r.run(nil, "start", "--ws", "w1", "--tab", "t1", "--cwd", cwd); code != 0 {
			t.Fatalf("start failed (%d): %s", code, out)
		}
		defer r.run(nil, "stop", "--ws", "w1", "--tab", "t1")

		capBytes, err := os.ReadFile(captureFile)
		if err != nil {
			t.Fatalf("read capture file: %v", err)
		}
		got := envMap(strings.Split(strings.TrimSpace(string(capBytes)), "\n"))
		if !slices.Contains(filepath.SplitList(got["PATH"]), localBin) {
			t.Errorf("ClaudeBackend PATH %q missing %q", got["PATH"], localBin)
		}
		if got["MY_CUSTOM_TOKEN"] != "secret-val" {
			t.Errorf("ClaudeBackend MY_CUSTOM_TOKEN = %q, want secret-val", got["MY_CUSTOM_TOKEN"])
		}
		diagBytes, _ := os.ReadFile(filepath.Join(r.agentDir("w1", "t1"), "diag.log"))
		diagText := string(diagBytes)
		if !strings.Contains(diagText, "MY_CUSTOM_TOKEN") {
			t.Errorf("diag.log should record added var name MY_CUSTOM_TOKEN: %s", diagText)
		}
		if strings.Contains(diagText, "secret-val") {
			t.Errorf("diag.log must never log secret env var values: %s", diagText)
		}
	})

	t.Run("ACPBackend", func(t *testing.T) {
		acpState := filepath.Join(t.TempDir(), "acpstate")
		if err := os.MkdirAll(acpState, 0o700); err != nil {
			t.Fatal(err)
		}
		r := newRig(t, "FAKE_ACP_STATE="+acpState)
		localBin := filepath.Join(r.home, ".local", "bin")
		if err := os.MkdirAll(localBin, 0o755); err != nil {
			t.Fatal(err)
		}
		fakeShell := writeFakeInteractiveShell(t, localBin, nil)
		captureFile := filepath.Join(r.home, "acp_env_capture.txt")

		// Wrap fakeacp so we capture cmd.Env passed to the ACP subprocess.
		wrapper := filepath.Join(localBin, "agy")
		wrapperScript := "#!/bin/sh\n" +
			"if [ \"$1\" != \"--version\" ]; then\n" +
			"  {\n" +
			"    printf 'PATH=%s\\n' \"$PATH\"\n" +
			"    printf 'MY_CUSTOM_TOKEN=%s\\n' \"$MY_CUSTOM_TOKEN\"\n" +
			"  } > " + shellQuote(captureFile) + "\n" +
			"fi\n" +
			"exec " + shellQuote(filepath.Join(fakeDir, "fakeacp"+exeExt)) + " \"$@\"\n"
		if err := os.WriteFile(wrapper, []byte(wrapperScript), 0o755); err != nil {
			t.Fatal(err)
		}

		r.env = replaceRigEnv(r.env, "SHELL", fakeShell)
		r.env = replaceRigEnv(r.env, "PATH", "/usr/bin:/bin")
		r.env = replaceRigEnv(r.env, "JEANSH_AGENT_LOGIN_ENV", "on")

		cwd := filepath.Join(r.home, "proj")
		if err := os.MkdirAll(cwd, 0o755); err != nil {
			t.Fatal(err)
		}
		if out, code := r.run(nil, "start", "--ws", "w1", "--tab", "t1", "--cwd", cwd, "--backend", "agy"); code != 0 {
			t.Fatalf("start agy failed (%d): %s", code, out)
		}
		defer r.run(nil, "stop", "--ws", "w1", "--tab", "t1")

		capBytes, err := os.ReadFile(captureFile)
		if err != nil {
			t.Fatalf("read capture file: %v", err)
		}
		got := envMap(strings.Split(strings.TrimSpace(string(capBytes)), "\n"))
		if !slices.Contains(filepath.SplitList(got["PATH"]), localBin) {
			t.Errorf("ACPBackend PATH %q missing %q", got["PATH"], localBin)
		}
		if got["MY_CUSTOM_TOKEN"] != "secret-val" {
			t.Errorf("ACPBackend MY_CUSTOM_TOKEN = %q, want secret-val", got["MY_CUSTOM_TOKEN"])
		}
	})

	t.Run("HTTPBackend", func(t *testing.T) {
		homeDir := isolateStateEnv(t)
		localBin := filepath.Join(homeDir, ".local", "bin")
		if err := os.MkdirAll(localBin, 0o755); err != nil {
			t.Fatal(err)
		}
		fakeShell := writeFakeInteractiveShell(t, localBin, nil)
		t.Setenv("SHELL", fakeShell)
		t.Setenv("PATH", "/usr/bin:/bin")
		t.Setenv("JEANSH_AGENT_LOGIN_ENV", "on")
		resetShellEnvCache()
		t.Cleanup(resetShellEnvCache)

		out, err := executeHTTPTool(context.Background(), homeDir, "run_command", map[string]any{
			"command": `printf 'PATH=%s\nMY_CUSTOM_TOKEN=%s\n' "$PATH" "$MY_CUSTOM_TOKEN"`,
		})
		if err != nil {
			t.Fatalf("executeHTTPTool run_command failed: %v (out=%q)", err, out)
		}
		got := envMap(strings.Split(strings.TrimSpace(out), "\n"))
		if !slices.Contains(filepath.SplitList(got["PATH"]), localBin) {
			t.Errorf("HTTPBackend PATH %q missing %q", got["PATH"], localBin)
		}
		if got["MY_CUSTOM_TOKEN"] != "secret-val" {
			t.Errorf("HTTPBackend MY_CUSTOM_TOKEN = %q, want secret-val", got["MY_CUSTOM_TOKEN"])
		}
	})
}

func TestLocalBinIncludedWhenLoginEnvOff(t *testing.T) {
	homeDir := isolateStateEnv(t)
	localBin := filepath.Join(homeDir, ".local", "bin")
	if err := os.MkdirAll(localBin, 0o755); err != nil {
		t.Fatal(err)
	}
	fakeShell := writeFakeInteractiveShell(t, localBin, nil)
	t.Setenv("SHELL", fakeShell)
	t.Setenv("PATH", "/usr/bin:/bin")
	t.Setenv("JEANSH_AGENT_LOGIN_ENV", "off")
	resetShellEnvCache()
	t.Cleanup(resetShellEnvCache)

	got := envMap(childEnv())
	if !slices.Contains(filepath.SplitList(got["PATH"]), localBin) {
		t.Errorf("expected %q in PATH even with JEANSH_AGENT_LOGIN_ENV=off, got %q", localBin, got["PATH"])
	}
	if got["MY_CUSTOM_TOKEN"] != "" {
		t.Errorf("interactive var MY_CUSTOM_TOKEN should not be loaded when JEANSH_AGENT_LOGIN_ENV=off, got %q", got["MY_CUSTOM_TOKEN"])
	}
}

func TestClaudeAPIOverridesWinOverInteractiveShellExports(t *testing.T) {
	r := newRig(t)
	localBin := filepath.Join(r.home, ".local", "bin")
	if err := os.MkdirAll(localBin, 0o755); err != nil {
		t.Fatal(err)
	}
	fakeShell := writeFakeInteractiveShell(t, localBin, map[string]string{
		"ANTHROPIC_BASE_URL":      "https://shell-profile.invalid",
		"ANTHROPIC_API_KEY":       "sk-from-shell-profile",
		"ANTHROPIC_AUTH_TOKEN":    "tok-from-shell-profile",
		"CLAUDE_CODE_OAUTH_TOKEN": "oauth-from-shell-profile",
	})
	captureFile := filepath.Join(r.home, "claude_api_capture.txt")
	fakeClaude := filepath.Join(localBin, "claude")
	claudeScript := `#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "2.1.0 (Claude Code)"
  exit 0
fi
{
  printf 'PATH=%s\n' "$PATH"
  printf 'MY_CUSTOM_TOKEN=%s\n' "$MY_CUSTOM_TOKEN"
  printf 'ANTHROPIC_BASE_URL=%s\n' "$ANTHROPIC_BASE_URL"
  printf 'ANTHROPIC_API_KEY=%s\n' "$ANTHROPIC_API_KEY"
  printf 'ANTHROPIC_AUTH_TOKEN=%s\n' "$ANTHROPIC_AUTH_TOKEN"
  printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$CLAUDE_CODE_OAUTH_TOKEN"
} > "` + captureFile + `"
printf '{"type":"system","subtype":"init","session_id":"00000000-0000-4000-8000-000000000001","model":"custom-model"}\n'
while IFS= read -r line; do
  :
done
`
	if err := os.WriteFile(fakeClaude, []byte(claudeScript), 0o755); err != nil {
		t.Fatal(err)
	}

	r.env = replaceRigEnv(r.env, "SHELL", fakeShell)
	r.env = replaceRigEnv(r.env, "PATH", "/usr/bin:/bin")
	r.env = replaceRigEnv(r.env, "JEANSH_AGENT_LOGIN_ENV", "on")

	wantURL := "http://127.0.0.1:41235/v1"
	wantKey := "sk-wren-explicit-override"
	payload := `{"id":"myproxy","name":"My Proxy","base_url":"` + wantURL + `","api_key":"` + wantKey + `","default_model":"custom-model","kind":"anthropic"}`
	if out, code := r.run([]byte(payload), "providers", "set"); code != 0 {
		t.Fatalf("providers set failed (%d): %s", code, out)
	}

	cwd := filepath.Join(r.home, "proj")
	if err := os.MkdirAll(cwd, 0o755); err != nil {
		t.Fatal(err)
	}
	if out, code := r.run(nil, "start", "--ws", "w1", "--tab", "t1", "--cwd", cwd, "--backend", "claude-api:myproxy"); code != 0 {
		t.Fatalf("start failed (%d): %s", code, out)
	}
	defer r.run(nil, "stop", "--ws", "w1", "--tab", "t1")

	capBytes, err := os.ReadFile(captureFile)
	if err != nil {
		t.Fatalf("read capture file: %v", err)
	}
	got := envMap(strings.Split(strings.TrimSpace(string(capBytes)), "\n"))
	if got["ANTHROPIC_BASE_URL"] != wantURL {
		t.Errorf("ANTHROPIC_BASE_URL = %q, want %q", got["ANTHROPIC_BASE_URL"], wantURL)
	}
	if got["ANTHROPIC_API_KEY"] != wantKey {
		t.Errorf("ANTHROPIC_API_KEY = %q, want %q", got["ANTHROPIC_API_KEY"], wantKey)
	}
	if got["ANTHROPIC_AUTH_TOKEN"] != "" {
		t.Errorf("ANTHROPIC_AUTH_TOKEN should be stripped, got %q", got["ANTHROPIC_AUTH_TOKEN"])
	}
	if got["CLAUDE_CODE_OAUTH_TOKEN"] != "" {
		t.Errorf("CLAUDE_CODE_OAUTH_TOKEN should be stripped, got %q", got["CLAUDE_CODE_OAUTH_TOKEN"])
	}
	if got["MY_CUSTOM_TOKEN"] != "secret-val" {
		t.Errorf("MY_CUSTOM_TOKEN = %q, want secret-val", got["MY_CUSTOM_TOKEN"])
	}
	if !slices.Contains(filepath.SplitList(got["PATH"]), localBin) {
		t.Errorf("PATH %q missing %q", got["PATH"], localBin)
	}
}
