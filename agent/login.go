package main

import (
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"syscall"
	"time"
)

// `login` is what the app's sign-in card runs: `claude auth login` on this
// host, so nobody has to open a terminal for it. What claude says goes out as
// it is, and what the person types comes in on stdin: through the pty the app
// opened, which claude then reads itself, or passed on where there is none
// (Windows). Nothing that comes in is looked at, logged or kept. The last line
// printed says how it ended: {"jeansh_login":{"ok":…}}.
//
// After a sign-in that `claude auth status` confirms, a stamp is left that
// every relay of this host looks at, and each starts its claude again when it
// next safely can (claude_reload.go).

// loginLimit ends a sign-in nobody finishes.
func loginLimit() time.Duration { return envDuration("JEANSH_AGENT_LOGIN_LIMIT", 10*time.Minute) }

const loginStatusLimit = 20 * time.Second

func signInPath() string { return filepath.Join(stateRoot(), "signin") }

// signInStamp is what the last sign-in from the app left, "" before the first.
func signInStamp() string {
	b, _ := os.ReadFile(signInPath())
	return string(b)
}

func markSignIn() error {
	if err := os.MkdirAll(stateRoot(), 0o700); err != nil {
		return err
	}
	return writeFileAtomic(signInPath(), []byte(strconv.FormatInt(time.Now().UnixNano(), 10)))
}

func loginSaid(v map[string]any) int {
	// On a line of its own, whatever claude left the cursor at.
	os.Stdout.WriteString("\n")
	printJSON(map[string]any{"jeansh_login": v})
	if v["ok"] == true {
		return 0
	}
	return 1
}

func cmdLogin(args []string) int {
	if len(args) != 0 {
		return fail(2, "login takes no arguments")
	}
	claude, err := findClaude()
	if err != nil {
		return loginSaid(map[string]any{"ok": false, "reason": err.Error()})
	}
	// Without the saved token (claudeEnv): this is about the sign-in itself.
	env := childEnv()
	cmd := exec.Command(claude, "auth", "login")
	cmd.Env = env
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stdout
	cmd.WaitDelay = 2 * time.Second

	var pipe io.WriteCloser
	if st, err := os.Stdin.Stat(); err == nil && st.Mode()&os.ModeCharDevice != 0 {
		// A terminal: claude reads it itself, in this process's group, so a
		// hang-up reaches both.
		cmd.Stdin = os.Stdin
	} else {
		if pipe, err = cmd.StdinPipe(); err != nil {
			return loginSaid(map[string]any{"ok": false, "reason": err.Error()})
		}
		cmd.SysProcAttr = childAttr()
	}
	hangup := make(chan os.Signal, 1)
	signal.Notify(hangup, syscall.SIGHUP, syscall.SIGINT, syscall.SIGTERM)
	if err := cmd.Start(); err != nil {
		return loginSaid(map[string]any{"ok": false, "reason": err.Error()})
	}
	var cancelled, timedOut atomic.Bool
	kill := func(why *atomic.Bool) {
		why.Store(true)
		if pipe != nil {
			killGroup(cmd.Process.Pid, true)
		}
		cmd.Process.Kill()
	}
	go func() {
		<-hangup
		kill(&cancelled)
	}()
	if pipe != nil {
		// The app closing its channel is how Cancel arrives here.
		go func() {
			if _, err := io.Copy(pipe, os.Stdin); err == nil {
				kill(&cancelled)
			}
		}()
	}
	limit := time.AfterFunc(loginLimit(), func() { kill(&timedOut) })
	err = cmd.Wait()
	limit.Stop()
	switch {
	case cancelled.Load():
		return 1
	case timedOut.Load():
		return loginSaid(map[string]any{"ok": false, "reason": "The sign-in took too long and was stopped."})
	case err != nil:
		return loginSaid(map[string]any{"ok": false, "reason": "claude auth login failed."})
	}

	in, asked := claudeSignedIn(claude, env)
	if !asked {
		return loginSaid(map[string]any{"ok": false, "reason": "claude would not say whether it is signed in (claude auth status)."})
	}
	if !in {
		return loginSaid(map[string]any{"ok": false, "still_signed_out": true,
			"reason": "Claude still says it is signed out."})
	}
	// A saved token would be used instead of this sign-in, so it goes.
	removed := len(claudeEnv()) > 0 && os.Remove(claudeEnvPath()) == nil
	if err := markSignIn(); err != nil {
		return loginSaid(map[string]any{"ok": false, "reason": "Signed in, but the agents could not be told: " + err.Error()})
	}
	return loginSaid(map[string]any{"ok": true, "token_removed": removed})
}

// claudeSignedIn asks `claude auth status`; asked is false when it did not
// answer with a loggedIn of its own. The answer names an account, so none of
// it is printed or kept.
func claudeSignedIn(claude string, env []string) (in, asked bool) {
	ctx, cancel := context.WithTimeout(context.Background(), loginStatusLimit)
	defer cancel()
	cmd := exec.CommandContext(ctx, claude, "auth", "status")
	cmd.Env = env
	cmd.WaitDelay = 2 * time.Second
	out, _ := cmd.Output() // signed out exits non-zero and still answers
	var v struct {
		LoggedIn *bool `json:"loggedIn"`
	}
	if json.Unmarshal(out, &v) != nil || v.LoggedIn == nil {
		return false, false
	}
	return *v.LoggedIn, true
}
