package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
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

// `login` is what the app's sign-in card runs: `claude auth login` (or
// `agy login --no-browser` when `--backend agy` is given) on this host, so
// nobody has to open a terminal for it. What the CLI says goes out as it is,
// and what the person types comes in on stdin: through the pty the app opened,
// which the CLI then reads itself, or passed on where there is none (Windows).
// Nothing that comes in is looked at, logged or kept. The last line printed
// says how it ended: {"jeansh_login":{"ok":…}}.
//
// After a Claude sign-in that `claude auth status` confirms, a stamp is left
// that every Claude relay of this host looks at, and each starts its claude
// again when it next safely can (claude_reload.go). An Antigravity sign-in
// confirmed by `agy login --status` writes a separate stamp so Claude relays
// are not restarted.

// loginLimit ends a sign-in nobody finishes.
func loginLimit() time.Duration { return envDuration("JEANSH_AGENT_LOGIN_LIMIT", 10*time.Minute) }

const loginStatusLimit = 20 * time.Second

func signInPath() string { return filepath.Join(stateRoot(), "signin") }

func agySignInPath() string { return filepath.Join(stateRoot(), "signin-agy") }

// signInStamp is what the last sign-in from the app left, "" before the first.
func signInStamp() string {
	b, _ := os.ReadFile(signInPath())
	return string(b)
}

func markSignIn() error {
	return writeSignInStamp(signInPath())
}

func markAgySignIn() error {
	return writeSignInStamp(agySignInPath())
}

func writeSignInStamp(path string) error {
	if err := os.MkdirAll(stateRoot(), 0o700); err != nil {
		return err
	}
	return writeFileAtomic(path, []byte(strconv.FormatInt(time.Now().UnixNano(), 10)))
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
	fs := flag.NewFlagSet("login", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	backend := fs.String("backend", BackendClaude, "backend to sign in (claude or agy)")
	if err := fs.Parse(args); err != nil || fs.NArg() != 0 {
		return fail(2, "usage: login [--backend claude|agy]")
	}
	switch normalizeBackend(*backend) {
	case BackendClaude:
		return cmdLoginClaude()
	case BackendAgy:
		return cmdLoginAgy()
	default:
		return fail(2, "login --backend must be claude or agy")
	}
}

func runLoginProcess(bin string, args, env []string) (cancelled, timedOut bool, err error) {
	cmd := exec.Command(bin, args...)
	cmd.Env = env
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stdout
	cmd.WaitDelay = 2 * time.Second

	var pipe io.WriteCloser
	if st, statErr := os.Stdin.Stat(); statErr == nil && st.Mode()&os.ModeCharDevice != 0 {
		// A terminal: the CLI reads it itself, in this process's group, so a
		// hang-up reaches both.
		cmd.Stdin = os.Stdin
	} else {
		if pipe, err = cmd.StdinPipe(); err != nil {
			return false, false, err
		}
		cmd.SysProcAttr = childAttr()
	}
	hangup := make(chan os.Signal, 1)
	signal.Notify(hangup, syscall.SIGHUP, syscall.SIGINT, syscall.SIGTERM)
	defer signal.Stop(hangup)
	if err = cmd.Start(); err != nil {
		return false, false, err
	}
	var cancelledFlag, timedOutFlag atomic.Bool
	kill := func(why *atomic.Bool) {
		why.Store(true)
		if pipe != nil {
			killGroup(cmd.Process.Pid, true)
		}
		cmd.Process.Kill()
	}
	go func() {
		if _, ok := <-hangup; ok {
			kill(&cancelledFlag)
		}
	}()
	if pipe != nil {
		// The app closing its channel is how Cancel arrives here.
		go func() {
			if _, copyErr := io.Copy(pipe, os.Stdin); copyErr == nil {
				kill(&cancelledFlag)
			}
		}()
	}
	limit := time.AfterFunc(loginLimit(), func() { kill(&timedOutFlag) })
	err = cmd.Wait()
	limit.Stop()
	return cancelledFlag.Load(), timedOutFlag.Load(), err
}

func cmdLoginClaude() int {
	claude, err := findClaude()
	if err != nil {
		return loginSaid(map[string]any{"ok": false, "reason": err.Error()})
	}
	// Without the saved token (claudeEnv): this is about the sign-in itself.
	env := childEnv()
	cancelled, timedOut, err := runLoginProcess(claude, []string{"auth", "login"}, env)
	switch {
	case cancelled:
		return 1
	case timedOut:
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

func cmdLoginAgy() int {
	agy, _, err := findAgySource()
	if err != nil {
		return loginSaid(map[string]any{"ok": false, "reason": err.Error()})
	}
	env := childEnv()
	cancelled, timedOut, err := runLoginProcess(agy, []string{"login", "--no-browser"}, env)
	switch {
	case cancelled:
		return 1
	case timedOut:
		return loginSaid(map[string]any{"ok": false, "reason": "The sign-in took too long and was stopped."})
	case err != nil:
		return loginSaid(map[string]any{
			"ok":     false,
			"reason": "agy login --no-browser failed. Try running 'agy login' in the terminal.",
		})
	}

	in, asked := agySignedIn(agy, env)
	if !asked {
		return loginSaid(map[string]any{"ok": false, "reason": "agy would not say whether it is signed in (agy login --status)."})
	}
	if !in {
		return loginSaid(map[string]any{
			"ok":               false,
			"still_signed_out": true,
			"reason":           "Antigravity still says it is signed out.",
		})
	}
	if err := markAgySignIn(); err != nil {
		return loginSaid(map[string]any{"ok": false, "reason": "Signed in, but the stamp could not be saved: " + err.Error()})
	}
	return loginSaid(map[string]any{"ok": true, "backend": BackendAgy})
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

// agySignedIn asks `agy login --status`: exit 0 means signed in, exit 1 means
// signed out; anything else (timeout, exec failure, unexpected exit code)
// leaves asked false.
func agySignedIn(agy string, env []string) (in, asked bool) {
	ctx, cancel := context.WithTimeout(context.Background(), loginStatusLimit)
	defer cancel()
	cmd := exec.CommandContext(ctx, agy, "login", "--status")
	cmd.Env = env
	cmd.WaitDelay = 2 * time.Second
	err := cmd.Run()
	if err == nil {
		return true, true
	}
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) && exitErr.ExitCode() == 1 {
		return false, true
	}
	return false, false
}
