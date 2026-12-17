//go:build !windows

package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseEnvDumpIgnoresWhatAProfilePrintsAndReadsNullOrNewline(t *testing.T) {
	banner := "welcome back!\nFOO=banner\n"
	nul := parseEnvDump([]byte(banner + "\n" + interactiveMarker + "\nA=1\x00B=two words\x00C=line1\nline2\x00"))
	if nul["A"] != "1" || nul["B"] != "two words" || nul["C"] != "line1\nline2" || nul["FOO"] != "" {
		t.Errorf("null separated: %v", nul)
	}
	nl := parseEnvDump([]byte(banner + "\n" + interactiveMarker + "\nA=1\nB=x\nnot a pair\n9X=no\n"))
	if nl["A"] != "1" || nl["B"] != "x" || len(nl) != 2 {
		t.Errorf("newline separated: %v", nl)
	}
	if parseEnvDump([]byte("no marker\nA=1\n")) != nil {
		t.Error("output with no marker was read")
	}
}

func TestMergeInteractiveEnvAddsOnlyWhatIsMissingAndNothingOfASession(t *testing.T) {
	env := []string{"HOME=/h", "PATH=/bin", "KEEP=relay"}
	extra := map[string]string{
		"KEEP":              "shell", // the relay's own wins
		"API_TOKEN":         "t",
		"CLAUDE_CONFIG_DIR": "/c",
		"EMPTY":             "",
		"PWD":               "/x",
		"SHLVL":             "2",
		"TMUX":              "/tmp/tmux-1/default,1,0",
		"SSH_AUTH_SOCK":     "/s",
		"TERM_SESSION_ID":   "w0",
		"JEANSH_AGENT_VIA":  "tmux",
	}
	out, added := mergeInteractiveEnv(env, extra)
	if strings.Join(added, ",") != "API_TOKEN,CLAUDE_CONFIG_DIR" {
		t.Errorf("added %v", added)
	}
	got := strings.Join(out, "\n")
	if !strings.Contains(got, "KEEP=relay") || strings.Contains(got, "KEEP=shell") {
		t.Errorf("the relay's value must win: %v", out)
	}
	if !strings.Contains(got, "API_TOKEN=t") {
		t.Errorf("missing: %v", out)
	}
}

// A sign-in that lives in a variable the user's profile exports: the relay's own
// environment lacks it, and claude says "Not logged in"; with the interactive
// login shell's environment it answers.
func loginEnvRig(t *testing.T, mode string) *rig {
	t.Helper()
	r := newRig(t, "SHELL=/bin/bash", "FAKE_CLAUDE_NEED_VAR=FAKE_AUTH", "JEANSH_AGENT_LOGIN_ENV="+mode)
	os.WriteFile(filepath.Join(r.home, ".bash_profile"),
		[]byte("echo 'welcome, last login: never'\nexport FAKE_AUTH=1\n"), 0o644)
	return r
}

func TestRelayClaudeGetsTheUsersInteractiveLoginEnvironment(t *testing.T) {
	r := loginEnvRig(t, "on")
	r.start("w", "t")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("claude's answer", func(e env) bool { return strings.Contains(string(e.raw()), "echo: hello") })
	b, _ := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "diag.log"))
	if !strings.Contains(string(b), "interactive_login_env_added=") || !strings.Contains(string(b), "FAKE_AUTH") {
		t.Errorf("diag.log should name the variable: %s", b)
	}
	if strings.Contains(string(b), "=1") && strings.Contains(string(b), "FAKE_AUTH=1") {
		t.Errorf("diag.log must hold names, never values: %s", b)
	}
}

func TestRelayClaudeIsSignedOutWithoutTheInteractiveEnvironment(t *testing.T) {
	r := loginEnvRig(t, "off")
	r.start("w", "t")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("Not logged in", func(e env) bool { return strings.Contains(string(e.raw()), "Not logged in") })
}
