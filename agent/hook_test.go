package main

import (
	"bytes"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// peerRig is a rig whose fake claude registers itself under the rig's own
// home, as Claude Code does under ~/.claude/sessions, and takes peer messages.
func peerRig(t *testing.T) *rig {
	r := newRig(t)
	r.env = append(r.env,
		"FAKE_CLAUDE_REGISTRY="+filepath.Join(r.home, ".claude", "sessions"),
		"FAKE_CLAUDE_SOCKS="+filepath.Join(r.home, "socks"),
	)
	return r
}

func (r *rig) registry() string { return filepath.Join(r.home, ".claude", "sessions") }

// entryFor is the socket of the registry entry of a session, "" when none
// answers a connection.
func (r *rig) entryFor(session string) string {
	files, _ := filepath.Glob(filepath.Join(r.registry(), "*.json"))
	for _, f := range files {
		b, _ := os.ReadFile(f)
		var e struct {
			SessionID string `json:"sessionId"`
			Socket    string `json:"messagingSocketPath"`
		}
		if json.Unmarshal(b, &e) != nil || e.SessionID != session || e.Socket == "" {
			continue
		}
		if c, err := net.DialTimeout("unix", e.Socket, 200*time.Millisecond); err == nil {
			c.Close()
			return e.Socket
		}
	}
	return ""
}

// registryDump is what the registry holds, for a failure to say why.
func (r *rig) registryDump() string {
	files, _ := filepath.Glob(filepath.Join(r.registry(), "*"))
	out := "registry:"
	for _, f := range files {
		b, _ := os.ReadFile(f)
		out += " " + filepath.Base(f) + "=" + string(b)
	}
	return out
}

// sendPeer does what another Claude session does: one JSON line to the
// socket of the entry it found.
func sendPeer(t *testing.T, sock, from, text string) {
	t.Helper()
	c, err := net.DialTimeout("unix", sock, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	b, _ := json.Marshal(map[string]string{"from": from, "text": text})
	c.Write(append(b, '\n'))
	time.Sleep(200 * time.Millisecond)
}

func (r *rig) peerLog() string {
	b, _ := os.ReadFile(filepath.Join(r.state, "peer.log"))
	return string(b)
}

func sendHook(to string) []byte {
	b, _ := json.Marshal(map[string]any{"tool_name": "SendMessage", "tool_input": map[string]any{"to": to, "message": "hi"}})
	return b
}

func TestReceiverName(t *testing.T) {
	for in, want := range map[string]string{
		`{"tool_input":{"to":"bob"}}`:           "bob",
		`{"tool_input":{"to":"  bob  "}}`:       "bob",
		`{"tool_input":{"to":"bob [a1b2c3]"}}`:  "bob",
		`{"tool_input":{"to":"two words [x]"}}`: "two words",
		`{"tool_input":{"to":"*"}}`:             "",
		`{"tool_input":{"to":""}}`:              "",
		`{"tool_input":{"to":["a","b"]}}`:       "",
		`{"tool_input":{}}`:                     "",
		`not json`:                              "",
		`{"tool_input":{"to":"bob\nrm -rf /"}}`: "",
	} {
		if got := receiverName([]byte(in)); got != want {
			t.Errorf("receiverName(%s) = %q, want %q", in, got, want)
		}
	}
}

func TestHookIgnoresWhatIsNotASleepingAgent(t *testing.T) {
	r := peerRig(t)
	r.start("w", "t", "--name", "bob") // awake
	for _, to := range []string{"bob", "nobody", "*", ""} {
		start := time.Now()
		out, code := r.run(sendHook(to), "hook", "presend")
		if code != 0 || out != "" {
			t.Errorf("to %q: exit %d, output %q", to, code, out)
		}
		if d := time.Since(start); d > 2*time.Second {
			t.Errorf("to %q: took %v, want no delay", to, d)
		}
	}
	if st := r.agentState("w", "t"); st != "running" {
		t.Errorf("state %q: the hook must not touch an awake agent", st)
	}
}

func TestPresendWakesASleepingAgentAndTheMessageArrivesOnce(t *testing.T) {
	r := peerRig(t)
	sid := r.start("w", "t", "--name", "bob", "--idle", "600ms")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("first answer", resultText("echo: hello"))
	cpid := r.claudePid("w", "t")
	a.mustWait("sleeping", relayIs("sleeping"))
	waitFor(t, "claude gone", 5*time.Second, func() bool { return !pidAlive(cpid) })

	// Without the hook there is nobody to send to: the entry went with claude.
	if sock := r.entryFor(sid); sock != "" {
		t.Fatalf("a sleeping agent has a reachable entry %s", sock)
	}
	if r.peerLog() != "" {
		t.Fatal("a message arrived with nobody to take it")
	}

	out, code := r.run(sendHook("bob"), "hook", "presend")
	if code != 0 || out != "" {
		t.Fatalf("hook: exit %d, output %q", code, out)
	}
	sock := r.entryFor(sid)
	if sock == "" {
		t.Fatal("the hook returned before the agent was reachable")
	}
	a.mustWait("waking", relayIs("waking"))
	sendPeer(t, sock, "ann", "ping")
	a.mustWait("the peer's turn", func(e env) bool {
		o, _ := e.Ev["origin"].(map[string]any)
		return e.typ() == "result" && o["kind"] == "peer" && o["name"] == "ann"
	})
	time.Sleep(300 * time.Millisecond)
	if n := strings.Count(r.peerLog(), "\n"); n != 1 {
		t.Errorf("the agent got %d messages, want exactly 1:\n%s", n, r.peerLog())
	}
	if n := a.count(resultText("peer: ping")); n != 1 {
		t.Errorf("answered %d times, want once", n)
	}
	if a.count(relayIs("exited")) != 0 {
		t.Error("the wake was announced as an exit")
	}
}

func TestPresendAnswersToTheTabAndWsTabToo(t *testing.T) {
	r := peerRig(t)
	sid := r.start("w", "t", "--name", "bob", "--idle", "600ms")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	for _, to := range []string{"t", "w/t", "BOB [x1]"} {
		a.mustWait("sleeping", relayIs("sleeping"))
		waitFor(t, "claude gone", 5*time.Second, func() bool { return r.entryFor(sid) == "" })
		out, code := r.run(sendHook(to), "hook", "presend")
		if code != 0 {
			t.Fatalf("to %q: exit %d", to, code)
		}
		if r.entryFor(sid) == "" {
			t.Fatalf("to %q: not reachable after the hook, which said %q; %s", to, out, r.registryDump())
		}
		// asleep again for the next name
		for i := 0; i < 50 && r.agentState("w", "t") != "sleeping"; i++ {
			time.Sleep(100 * time.Millisecond)
		}
	}
}

func TestPresendSaysWhenTheAgentIsNotReachableAndStillExitsZero(t *testing.T) {
	// A claude that registers nothing: the wake works, the wait times out.
	r := newRig(t, "JEANSH_AGENT_HOOK_WAIT=700ms")
	r.start("w", "t", "--name", "bob", "--idle", "0")
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	r.setIdle("w", "t", "600ms")
	a.mustWait("sleeping", relayIs("sleeping"))
	out, code := r.run(sendHook("bob"), "hook", "presend")
	if code != 0 {
		t.Fatalf("exit %d: a failed wake must never block the send", code)
	}
	var j struct{ SystemMessage string }
	if json.Unmarshal([]byte(out), &j) != nil || !strings.Contains(j.SystemMessage, "could not wake bob") {
		t.Fatalf("output %q, want a systemMessage that says it could not wake bob", out)
	}
	diag, _ := os.ReadFile(filepath.Join(r.agentDir("w", "t"), "diag.log"))
	if !strings.Contains(string(diag), "peer_wake could not wake") {
		t.Errorf("diag.log lacks the failure: %s", diag)
	}
}

func TestWakeCommandOnARunningAgentIsFine(t *testing.T) {
	r := peerRig(t)
	r.start("w", "t")
	got := helloCmdIn(r, "w", "t", "wake")
	if got["ok"] != true || got["already"] != true {
		t.Errorf("wake of a running agent: %v", got)
	}
}

// helloCmdIn is helloCmd run with the rig's home, whichever variables the
// platform reads it from.
func helloCmdIn(r *rig, ws, tab, cmd string) map[string]any {
	for _, kv := range r.env {
		k, v, _ := strings.Cut(kv, "=")
		switch k {
		case "HOME", "USERPROFILE", "LOCALAPPDATA", "APPDATA":
			r.t.Setenv(k, v)
		}
	}
	return helloCmd(ws, tab, cmd)
}

func TestListAgentsHookNamesTheSleepingOnes(t *testing.T) {
	r := peerRig(t)
	r.start("w", "t", "--name", "bob", "--idle", "0")
	out, code := r.run(nil, "hook", "listagents")
	if code != 0 || out != "" {
		t.Fatalf("awake agent listed: %d %q", code, out)
	}
	a := r.attach("A")
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))
	r.setIdle("w", "t", "600ms")
	a.mustWait("sleeping", relayIs("sleeping"))
	out, _ = r.run(nil, "hook", "listagents")
	var j struct {
		HookSpecificOutput struct {
			HookEventName     string
			AdditionalContext string
		}
	}
	if json.Unmarshal([]byte(out), &j) != nil || j.HookSpecificOutput.HookEventName != "PostToolUse" ||
		!strings.Contains(j.HookSpecificOutput.AdditionalContext, "bob") {
		t.Errorf("output %q", out)
	}
}

func TestAgentsAreStartedWithTheHooksFile(t *testing.T) {
	r := peerRig(t)
	argsFile := filepath.Join(r.home, "args.txt")
	r.env = append(r.env, "FAKE_CLAUDE_ARGS="+argsFile)
	r.start("w", "t")
	waitFor(t, "args", 5*time.Second, func() bool { _, err := os.Stat(argsFile); return err == nil })
	b, _ := os.ReadFile(argsFile)
	args := strings.Split(string(b), "\n")
	file := ""
	for i, a := range args {
		if a == "--settings" && i+1 < len(args) {
			file = args[i+1]
		}
	}
	if file == "" {
		t.Fatalf("no --settings in %v", args)
	}
	if !strings.HasPrefix(file, r.home) {
		t.Errorf("settings file %q is outside the rig's home", file)
	}
	body, _ := os.ReadFile(file)
	var s struct {
		Hooks map[string][]struct {
			Matcher string
			Hooks   []struct{ Type, Command string }
		}
	}
	if err := json.Unmarshal(body, &s); err != nil {
		t.Fatal(err)
	}
	pre := s.Hooks["PreToolUse"]
	post := s.Hooks["PostToolUse"]
	if len(pre) != 1 || pre[0].Matcher != "SendMessage" || !strings.HasSuffix(pre[0].Hooks[0].Command, " hook presend") ||
		len(post) != 1 || post[0].Matcher != "ListAgents" || !strings.HasSuffix(post[0].Hooks[0].Command, " hook listagents") {
		t.Errorf("hooks %s", body)
	}
}

// ---- the hooks in settings.json ----------------------------------------------

func readJSON(t *testing.T, p string) map[string]any {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatalf("%s: %v\n%s", p, err, b)
	}
	return m
}

const userSettings = `{
  "theme": "dark",
  "permissions": {"allow": ["Bash(ls)"]},
  "hooks": {
    "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "/usr/local/bin/audit"}]}],
    "Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]
  }
}`

func TestInstallKeepsEveryOtherKeyAndBacksUp(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.json")
	os.WriteFile(p, []byte(userSettings), 0o640)
	changed, backup, err := installHooks(p, "/opt/jeansh/jeansh-agent")
	if err != nil || !changed {
		t.Fatalf("install: %v %v", changed, err)
	}
	if b, _ := os.ReadFile(backup); string(b) != userSettings {
		t.Errorf("backup %q is not the old file", backup)
	}
	m := readJSON(t, p)
	if m["theme"] != "dark" {
		t.Error("theme lost")
	}
	if perm, _ := m["permissions"].(map[string]any); perm == nil || len(perm["allow"].([]any)) != 1 {
		t.Error("permissions lost")
	}
	hooks := m["hooks"].(map[string]any)
	if _, ok := hooks["Stop"]; !ok {
		t.Error("the Stop hook is gone")
	}
	pre := hooks["PreToolUse"].([]any)
	if len(pre) != 2 {
		t.Fatalf("PreToolUse has %d groups, want the user's and ours", len(pre))
	}
	if pre[0].(map[string]any)["matcher"] != "Bash" {
		t.Error("the user's own PreToolUse hook moved or changed")
	}
	if len(hooks["PostToolUse"].([]any)) != 1 {
		t.Error("the ListAgents hook is missing")
	}
	if st, _ := os.Stat(p); runtime.GOOS != "windows" && st.Mode().Perm() != 0o640 {
		t.Errorf("mode %v, want the file's own 0640", st.Mode().Perm())
	}
	// Again: nothing to do, nothing doubled, the backup not rewritten.
	os.Remove(backup)
	changed, _, err = installHooks(p, "/opt/jeansh/jeansh-agent")
	if err != nil || changed {
		t.Errorf("second install: %v %v", changed, err)
	}
	if _, err := os.Stat(backup); err == nil {
		t.Error("an unchanged install wrote a backup")
	}
	if n := len(readJSON(t, p)["hooks"].(map[string]any)["PreToolUse"].([]any)); n != 2 {
		t.Errorf("PreToolUse has %d groups after a second install", n)
	}
}

func TestInstallMovesOurOlderPathInsteadOfDoubling(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.json")
	if _, _, err := installHooks(p, "/old/jeansh-agent"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := installHooks(p, "/new/jeansh-agent"); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	if strings.Contains(string(b), "/old/") || strings.Count(string(b), "hook presend") != 1 {
		t.Errorf("settings:\n%s", b)
	}
}

func TestInstallInANewFileMakesOneWithoutBackup(t *testing.T) {
	p := filepath.Join(t.TempDir(), "sub", "settings.json")
	changed, backup, err := installHooks(p, "/x/jeansh-agent")
	if err != nil || !changed || backup != "" {
		t.Fatalf("%v %q %v", changed, backup, err)
	}
	if st, _ := os.Stat(p); runtime.GOOS != "windows" && st.Mode().Perm() != 0o600 {
		t.Errorf("mode %v", st.Mode().Perm())
	}
}

func TestInvalidSettingsAreLeftAlone(t *testing.T) {
	for _, body := range []string{"{not json", "[1,2]", `"str"`, `{"hooks": "nope"}`, `{"hooks": {"PreToolUse": 3}}`} {
		p := filepath.Join(t.TempDir(), "settings.json")
		os.WriteFile(p, []byte(body), 0o600)
		if _, _, err := installHooks(p, "/x/jeansh-agent"); err == nil {
			t.Errorf("%q: installed into a file it could not read", body)
		}
		if b, _ := os.ReadFile(p); string(b) != body {
			t.Errorf("%q: the file was touched: %q", body, b)
		}
		if _, err := os.Stat(p + ".jeansh-bak"); err == nil {
			t.Errorf("%q: a backup of a file that was not changed", body)
		}
	}
}

func TestUninstallRemovesOnlyOurs(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.json")
	os.WriteFile(p, []byte(userSettings), 0o600)
	if _, _, err := installHooks(p, "/opt/jeansh-agent"); err != nil {
		t.Fatal(err)
	}
	changed, err := removeHooks(p)
	if err != nil || !changed {
		t.Fatalf("remove: %v %v", changed, err)
	}
	var want, got any
	json.Unmarshal([]byte(userSettings), &want)
	got = readJSON(t, p)
	wb, _ := json.Marshal(want)
	gb, _ := json.Marshal(got)
	if !bytes.Equal(wb, gb) {
		t.Errorf("after install and remove:\n got %s\nwant %s", gb, wb)
	}
	if changed, _ := removeHooks(p); changed {
		t.Error("a second remove changed something")
	}
}

func TestUninstallFromAFileWithOnlyOursLeavesNoEmptyHooks(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.json")
	os.WriteFile(p, []byte(`{"theme":"dark"}`), 0o600)
	installHooks(p, "/opt/jeansh-agent")
	removeHooks(p)
	m := readJSON(t, p)
	if _, has := m["hooks"]; has || m["theme"] != "dark" {
		t.Errorf("after: %v", m)
	}
	if changed, err := removeHooks(filepath.Join(t.TempDir(), "none.json")); changed || err != nil {
		t.Errorf("remove from a file that is not there: %v %v", changed, err)
	}
}

func TestHookInstallCommandsReportAndStatusFollows(t *testing.T) {
	r := newRig(t)
	status := func() bool {
		out, code := r.run(nil, "hook", "status")
		var j struct{ Installed bool }
		if code != 0 || json.Unmarshal([]byte(out), &j) != nil {
			t.Fatalf("status: %d %q", code, out)
		}
		return j.Installed
	}
	if status() {
		t.Fatal("installed before install")
	}
	if out, code := r.run(nil, "hook", "install"); code != 0 {
		t.Fatalf("install: %d %s", code, out)
	}
	if !status() {
		t.Fatal("not installed after install")
	}
	// It went to the rig's own home, never the machine's.
	if _, err := os.Stat(filepath.Join(r.home, ".claude", "settings.json")); err != nil {
		t.Fatal(err)
	}
	if out, code := r.run(nil, "hook", "uninstall"); code != 0 {
		t.Fatalf("uninstall: %d %s", code, out)
	}
	if status() {
		t.Fatal("still installed after uninstall")
	}
	os.WriteFile(filepath.Join(r.home, ".claude", "settings.json"), []byte("{bad"), 0o600)
	if _, code := r.run(nil, "hook", "install"); code == 0 {
		t.Error("install into invalid JSON exited 0")
	}
}
