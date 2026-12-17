package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// How the relay (`_serve`) is started. macOS keeps the login Keychain, where
// Claude Code's sign-in lives, per security session: a process detached from an
// SSH login (setsid, ppid 1) cannot read it, so its claude answers "Not logged
// in" while the same claude in the user's own tmux, a server older than the SSH
// login, answers fine. So on a Mac with a tmux server running, the relay is
// started inside that server, from where it inherits a session that reaches the
// Keychain. Without a server, or anywhere else, nothing changes.

const (
	viaDirect = "direct"
	viaTmux   = "tmux"
)

// launchVia chooses how a relay starts. mode is `--via` or JEANSH_AGENT_VIA:
// "auto" (the default) picks tmux on macOS when a tmux server is up, "tmux" asks
// for it anywhere, "direct" never uses it. A tmux that is not there is always
// the direct path.
func launchVia(goos, mode string, tmuxServer bool) string {
	switch mode {
	case viaDirect:
		return viaDirect
	case viaTmux:
		if tmuxServer {
			return viaTmux
		}
		return viaDirect
	default:
		if goos == "darwin" && tmuxServer {
			return viaTmux
		}
		return viaDirect
	}
}

func viaMode(flag string) string {
	if flag != "" {
		return flag
	}
	return strings.TrimSpace(os.Getenv("JEANSH_AGENT_VIA"))
}

// findTmux looks on PATH and where a non-login SSH PATH leaves out.
func findTmux() string {
	if p, err := exec.LookPath("tmux"); err == nil {
		return p
	}
	for _, p := range []string{"/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"} {
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	return ""
}

// tmuxServerUp reports whether a tmux server is running for this user.
func tmuxServerUp(tmux string) bool {
	if tmux == "" {
		return false
	}
	return exec.Command(tmux, "list-sessions").Run() == nil
}

func shQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// tmuxRelayName is the tmux session a relay lives in.
func tmuxRelayName(ws, tab string) string { return "jeansh-relay-" + ws + "-" + tab }

// relayEnv are the variables the tmux server does not have but the relay needs:
// the agent's own settings and where claude is found. Nothing secret.
func relayEnv() []string {
	var out []string
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		if strings.HasPrefix(k, "JEANSH_") || k == "CLAUDE_CONFIG_DIR" || k == "PATH" || k == "HOME" {
			out = append(out, kv)
		}
	}
	return out
}

// tmuxRelayCommand is the shell command the tmux session runs.
func tmuxRelayCommand(self string, sargs []string, errPath string) string {
	var b strings.Builder
	b.WriteString("exec env")
	for _, kv := range relayEnv() {
		b.WriteString(" " + shQuote(kv))
	}
	b.WriteString(" " + shQuote(self))
	for _, a := range sargs {
		b.WriteString(" " + shQuote(a))
	}
	b.WriteString(" >>" + shQuote(errPath) + " 2>&1")
	return b.String()
}

// startInTmux starts the relay as a new session of the running tmux server. It
// returns a channel that closes when that session is gone, or an error when
// tmux would not take it (the caller then starts it directly).
func startInTmux(tmux, dir, ws, tab, self string, sargs []string) (<-chan struct{}, error) {
	name := tmuxRelayName(ws, tab)
	// A leftover of an earlier relay of this agent.
	exec.Command(tmux, "kill-session", "-t", "="+name).Run()
	cmd := exec.Command(tmux, "new-session", "-d", "-s", name, "-c", dir,
		tmuxRelayCommand(self, sargs, filepath.Join(dir, "agent.err")))
	if out, err := cmd.CombinedOutput(); err != nil {
		_ = out
		return nil, err
	}
	gone := make(chan struct{})
	go func() {
		for {
			time.Sleep(300 * time.Millisecond)
			if exec.Command(tmux, "has-session", "-t", "="+name).Run() != nil {
				close(gone)
				return
			}
		}
	}()
	return gone, nil
}

func hostOS() string { return runtime.GOOS }
