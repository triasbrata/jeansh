package main

import (
	"bufio"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// signIn runs `login` and hands back what writes to it, what reads its output
// up to the address, and what waits for the rest of it and its exit code.
func (r *rig) signIn() (in io.WriteCloser, wait func() (string, int)) {
	r.t.Helper()
	c := r.cmd("login")
	in, err := c.StdinPipe()
	if err != nil {
		r.t.Fatal(err)
	}
	stdout, err := c.StdoutPipe()
	if err != nil {
		r.t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		r.t.Fatal(err)
	}
	r.t.Cleanup(func() { c.Process.Kill() })
	out := bufio.NewReader(stdout)
	var head strings.Builder
	for !strings.Contains(head.String(), "https://") {
		line, err := out.ReadString('\n')
		head.WriteString(line)
		if err != nil {
			r.t.Fatalf("no address: %q %v", head.String(), err)
		}
	}
	return in, func() (string, int) {
		rest, _ := io.ReadAll(out)
		c.Wait()
		return head.String() + string(rest), c.ProcessState.ExitCode()
	}
}

// stampPath is where the relays of this rig look for a sign-in.
func (r *rig) stampPath() string {
	return filepath.Join(filepath.Dir(r.agentsRoot()), "signin")
}

func (r *rig) signInStampFile() string {
	b, _ := os.ReadFile(r.stampPath())
	return string(b)
}

// keepToken leaves a saved token, as the app's card does.
func (r *rig) keepToken() {
	dir := filepath.Join(r.home, ".config", "jeansh")
	os.MkdirAll(dir, 0o700)
	if err := os.WriteFile(filepath.Join(dir, "claude.env"), []byte("CLAUDE_CODE_OAUTH_TOKEN=old-token\n"), 0o600); err != nil {
		r.t.Fatal(err)
	}
}

func (r *rig) tokenKept() bool {
	_, err := os.Stat(filepath.Join(r.home, ".config", "jeansh", "claude.env"))
	return err == nil
}

// The address goes out, the code comes in, and a sign-in the status confirms
// leaves the stamp for the relays and takes the saved token out of its way.
func TestLoginPassesTheCodeToClaude(t *testing.T) {
	r := newRig(t)
	r.keepToken()
	in, wait := r.signIn()
	if _, err := io.WriteString(in, "good-code\n"); err != nil {
		t.Fatal(err)
	}
	out, code := wait()
	if code != 0 || !strings.Contains(out, `{"jeansh_login":{"ok":true,`) {
		t.Fatalf("%d %q", code, out)
	}
	if !strings.Contains(out, "https://claude.example/oauth/authorize") || !strings.Contains(out, "Paste code here") {
		t.Errorf("what claude asked is not passed on: %q", out)
	}
	if strings.Contains(out, "good-code") {
		t.Errorf("the code came back out: %q", out)
	}
	if r.signInStampFile() == "" {
		t.Error("the relays were not told")
	}
	// Windows cannot check who owns the file, so it is never used there.
	if claudeEnvSupported && (r.tokenKept() || !strings.Contains(out, `"token_removed":true`)) {
		t.Error("the old token stays and would be used instead")
	}
}

// What did not sign in says why, tells no relay, and keeps the saved token.
func TestLoginThatFailsChangesNothing(t *testing.T) {
	for _, c := range []struct{ typed, want string }{
		{"wrong", "Login failed: Invalid code"},
		{"no-keychain", `"still_signed_out":true`},
	} {
		t.Run(c.typed, func(t *testing.T) {
			r := newRig(t)
			r.keepToken()
			in, wait := r.signIn()
			io.WriteString(in, c.typed+"\n")
			out, code := wait()
			if code == 0 || !strings.Contains(out, c.want) || !strings.Contains(out, `"ok":false`) {
				t.Errorf("%d %q", code, out)
			}
			if r.signInStampFile() != "" || !r.tokenKept() {
				t.Error("something changed")
			}
		})
	}
}

// Cancel is the app closing its channel: claude's sign-in ends with it.
func TestLoginCancelStopsClaude(t *testing.T) {
	r := newRig(t)
	in, wait := r.signIn()
	b, err := os.ReadFile(filepath.Join(r.state, "login.pid"))
	if err != nil {
		t.Fatal(err)
	}
	pid, _ := strconv.Atoi(string(b))
	if !pidAlive(pid) {
		t.Fatal("no claude waiting")
	}
	in.Close()
	done := make(chan string, 1)
	go func() { out, _ := wait(); done <- out }()
	select {
	case out := <-done:
		if strings.Contains(out, "jeansh_login") {
			t.Errorf("a cancelled sign-in has nothing to say: %q", out)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("login went on")
	}
	waitFor(t, "claude to end", 10*time.Second, func() bool { return !pidAlive(pid) })
}

// signedInNow stands for `login` having succeeded on the host.
func (r *rig) signedInNow() {
	r.t.Helper()
	os.WriteFile(filepath.Join(r.state, "signed-in"), nil, 0o600)
	in, wait := r.signIn()
	io.WriteString(in, "good-code\n")
	if out, code := wait(); code != 0 {
		r.t.Fatal(out)
	}
}

// Every agent starts its claude again after a sign-in: an idle one at once,
// on the same conversation, one nobody has spoken to as well, and a sleeping
// one is left asleep.
func TestSignInRestartsTheIdleAgents(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t")
	r.start("w", "quiet")
	r.start("w", "asleep")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "asleep"); code != 0 {
		t.Fatal(out)
	}
	waitFor(t, "asleep", 10*time.Second, func() bool { return r.claudePid("w", "asleep") == 0 })
	spoken, quiet := r.claudePid("w", "t"), r.claudePid("w", "quiet")

	r.signedInNow()
	for tab, was := range map[string]int{"t": spoken, "quiet": quiet} {
		waitFor(t, tab+" to start claude again", 30*time.Second, func() bool {
			now := r.claudePid("w", tab)
			return now != 0 && now != was && r.agentState("w", tab) == "running"
		})
	}
	a.user("NOLOGIN")
	res := a.mustWait("signed in", resultText("signed in"))
	if res.Ev["session_id"] != sid || !strings.Contains(r.memory(sid), "hello") {
		t.Errorf("not the same conversation: %v", res.Ev["session_id"])
	}
	if r.agentState("w", "asleep") != "sleeping" {
		t.Error("woken for a sign-in")
	}
	again := r.claudePid("w", "t")
	time.Sleep(1500 * time.Millisecond)
	if r.claudePid("w", "t") != again {
		t.Error("restarted twice for one sign-in")
	}
}

// A busy agent is left to end its turn, and is started again then.
func TestSignInWaitsForTheTurn(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("RUN ls")
	ask := a.mustWait("ask", isType("control_request"))
	cpid := r.claudePid("w", "t")
	r.signedInNow()
	time.Sleep(1500 * time.Millisecond)
	if r.claudePid("w", "t") != cpid {
		t.Fatal("restarted in the middle of a turn")
	}
	a.send(map[string]any{"type": "control_response", "response": map[string]any{"subtype": "success",
		"request_id": ask.Ev["request_id"], "response": map[string]any{"behavior": "allow", "updatedInput": map[string]any{}}}})
	waitFor(t, "claude to start again after the turn", 30*time.Second, func() bool {
		now := r.claudePid("w", "t")
		return now != 0 && now != cpid
	})
}

// A message sent the moment a sign-in is done goes to a claude that reads it,
// not to the one still running from before.
func TestMessageAfterSignInReachesTheNewClaude(t *testing.T) {
	// The message follows the stamp at once, before the relay's own next look.
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("NOLOGIN")
	a.mustWait("signed out", func(e env) bool { return e.typ() == "result" && e.Ev["is_error"] == true })
	os.WriteFile(filepath.Join(r.state, "signed-in"), nil, 0o600)
	os.WriteFile(r.stampPath(), []byte("1"), 0o600)
	a.user("NOLOGIN")
	a.mustWait("signed in", resultText("signed in"))
}

func (r *rig) signInBackend(backend string) (in io.WriteCloser, wait func() (string, int)) {
	r.t.Helper()
	c := r.cmd("login", "--backend", backend)
	in, err := c.StdinPipe()
	if err != nil {
		r.t.Fatal(err)
	}
	stdout, err := c.StdoutPipe()
	if err != nil {
		r.t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		r.t.Fatal(err)
	}
	r.t.Cleanup(func() { c.Process.Kill() })
	out := bufio.NewReader(stdout)
	var head strings.Builder
	for !strings.Contains(head.String(), "https://") {
		line, err := out.ReadString('\n')
		head.WriteString(line)
		if err != nil {
			r.t.Fatalf("no address: %q %v", head.String(), err)
		}
	}
	return in, func() (string, int) {
		rest, _ := io.ReadAll(out)
		c.Wait()
		return head.String() + string(rest), c.ProcessState.ExitCode()
	}
}

func (r *rig) agyStampPath() string {
	return filepath.Join(filepath.Dir(r.agentsRoot()), "signin-agy")
}

func (r *rig) agySignInStampFile() string {
	b, _ := os.ReadFile(r.agyStampPath())
	return string(b)
}

func TestLoginAgyPassesTheCode(t *testing.T) {
	r, _ := newAgyRig(t)
	r.keepToken()
	in, wait := r.signInBackend("agy")
	if _, err := io.WriteString(in, "good-code\n"); err != nil {
		t.Fatal(err)
	}
	out, code := wait()
	if code != 0 || !strings.Contains(out, `{"jeansh_login":{"backend":"agy","ok":true}}`) {
		t.Fatalf("%d %q", code, out)
	}
	if !strings.Contains(out, "https://agy.example/oauth/login") || !strings.Contains(out, "Paste authorization code") {
		t.Errorf("what agy asked is not passed on: %q", out)
	}
	if strings.Contains(out, "good-code") {
		t.Errorf("the code came back out: %q", out)
	}
	if r.agySignInStampFile() == "" {
		t.Error("agy sign-in stamp was not written")
	}
	if r.signInStampFile() != "" {
		t.Error("claude sign-in stamp should not be written for agy login")
	}
	if !r.tokenKept() {
		t.Error("claude.env should not be removed by agy login")
	}
}

func TestLoginAgyFailsChangesNothing(t *testing.T) {
	for _, c := range []struct{ typed, want string }{
		{"wrong", "agy login --no-browser failed"},
		{"no-status", `"still_signed_out":true`},
	} {
		t.Run(c.typed, func(t *testing.T) {
			r, _ := newAgyRig(t)
			r.keepToken()
			in, wait := r.signInBackend("agy")
			io.WriteString(in, c.typed+"\n")
			out, code := wait()
			if code == 0 || !strings.Contains(out, c.want) || !strings.Contains(out, `"ok":false`) {
				t.Errorf("%d %q", code, out)
			}
			if r.agySignInStampFile() != "" || r.signInStampFile() != "" || !r.tokenKept() {
				t.Error("something changed")
			}
		})
	}
}

func TestLoginAgyCancelStopsAgy(t *testing.T) {
	r, acpState := newAgyRig(t)
	in, wait := r.signInBackend("agy")
	b, err := os.ReadFile(filepath.Join(acpState, "login.pid"))
	if err != nil {
		t.Fatal(err)
	}
	pid, _ := strconv.Atoi(strings.TrimSpace(string(b)))
	if !pidAlive(pid) {
		t.Fatal("no agy waiting")
	}
	in.Close()
	done := make(chan string, 1)
	go func() { out, _ := wait(); done <- out }()
	select {
	case out := <-done:
		if strings.Contains(out, "jeansh_login") {
			t.Errorf("a cancelled sign-in has nothing to say: %q", out)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("login went on")
	}
	waitFor(t, "agy to end", 10*time.Second, func() bool { return !pidAlive(pid) })
}

func TestLoginRejectsInvalidBackendAndArgs(t *testing.T) {
	r := newRig(t)
	if _, code := r.run(nil, "login", "--backend", "bogus"); code != 2 {
		t.Errorf("invalid backend exit code = %d; want 2", code)
	}
	if _, code := r.run(nil, "login", "extra"); code != 2 {
		t.Errorf("extra arg exit code = %d; want 2", code)
	}
}

func TestLoginAgyMissingBinary(t *testing.T) {
	r := newRig(t, "JEANSH_AGY_BIN="+filepath.Join(t.TempDir(), "missing-agy"))
	out, code := r.run(nil, "login", "--backend", "agy")
	if code != 1 || !strings.Contains(out, `"ok":false`) || !strings.Contains(out, "not an executable") {
		t.Errorf("missing agy login = (%d, %q)", code, out)
	}
}
