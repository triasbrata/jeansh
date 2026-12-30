//go:build !windows

package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// oldSleeper is an agent with a relay older than reloads that has gone to sleep,
// and a CLI that is a current helper again.
func oldSleeper(t *testing.T, extra ...string) (r *rig, sid string, a *attached) {
	t.Helper()
	r = newRig(t, append([]string{"JEANSH_AGENT_IDLE=0", oldRelayEnv + "=1"}, extra...)...)
	sid = r.start("w", "t", "--model", "haiku", "--permission-mode", "plan")
	a = r.attach("A")
	a.user("first words")
	a.mustWait("answer", resultText("echo: first words"))
	// Put to sleep on request, as its idle time would: an old relay takes no
	// new one, and one that ran from the start could end a slow host's agent
	// before the message reached it.
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("sleep: %d %s", code, out)
	}
	a.mustWait("sleeping", relayIs("sleeping"))
	// The relay that takes over runs on a host that has an idle time.
	r.env = append(withoutEnv(withoutEnv(r.env, oldRelayEnv), "JEANSH_AGENT_IDLE"), "JEANSH_AGENT_IDLE=700ms")
	return r, sid, a
}

// replaced checks that a current helper's relay now keeps the agent, asleep,
// with what was set on it.
func replaced(t *testing.T, r *rig, sid string, before meta) {
	t.Helper()
	m := r.meta()
	if m.Pid == before.Pid || m.HelperVersion == "" {
		t.Fatalf("the old relay stays: %+v", m)
	}
	if m.State != "sleeping" || m.ClaudePid != 0 || m.Exited {
		t.Errorf("it woke: %+v", m)
	}
	if m.SessionID != sid || m.Model != "haiku" || m.PermMode != "plan" {
		t.Errorf("not the same agent: %+v", m)
	}
	if pidAlive(before.Pid) {
		t.Error("the old relay still runs")
	}
}

func answersOn(t *testing.T, r *rig, sid string) {
	t.Helper()
	b := r.attach("B")
	b.user("second words")
	b.mustWait("second answer", resultText("echo: second words"))
	if got := r.memory(sid); !strings.Contains(got, "first words") || !strings.Contains(got, "second words") {
		t.Errorf("not the same conversation: %q", got)
	}
}

func TestListReplacesAnOldSleepingRelay(t *testing.T) {
	r, sid, a := oldSleeper(t)
	if j, code := r.idleReply("never"); code != 1 || j["saved"] != true {
		t.Fatalf("idle: %d %v", code, j)
	}
	before := r.meta()
	l := r.listed()
	if l["needs_reload"] == true || l["state"] != "sleeping" || l["idle_set"] != "0s" {
		t.Errorf("list: %v", l)
	}
	replaced(t, r, sid, before)
	select { // the old attach ends; a device comes again
	case <-a.done:
	case <-time.After(10 * time.Second):
		t.Fatal("the old attach stayed")
	}
	answersOn(t, r, sid)
	time.Sleep(1500 * time.Millisecond) // past the host's idle time
	if st := r.agentState("w", "t"); st != "running" {
		t.Errorf("never set, yet %s", st)
	}
}

func TestAttachReplacesAnOldSleepingRelay(t *testing.T) {
	r, sid, _ := oldSleeper(t)
	before := r.meta()
	r.attach("C").mustWait("banner", isType("relay:attached"))
	replaced(t, r, sid, before)
	answersOn(t, r, sid)
}

func TestStartReplacesAnOldSleepingRelay(t *testing.T) {
	r, sid, _ := oldSleeper(t)
	before := r.meta()
	if got := r.start("w", "t", "--resume", sid); got != sid {
		t.Errorf("start answered %s", got)
	}
	replaced(t, r, sid, before)
}

// The relay that took over is an ordinary one: a later helper takes it over
// in place, awake, and claude comes back.
func TestAReplacedRelayReloadsAwakeLater(t *testing.T) {
	r := versionRig(t, "1.0.0", "JEANSH_AGENT_IDLE=1h", oldRelayEnv+"=1")
	sid := r.start("w", "t", "--model", "haiku", "--permission-mode", "plan")
	a := r.attach("A")
	a.user("first words")
	a.mustWait("answer", resultText("echo: first words"))
	// The old relay's claude is put to sleep, as its idle time would.
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("sleep: %s", out)
	}
	a.mustWait("sleeping", relayIs("sleeping"))
	r.env = withoutEnv(r.env, oldRelayEnv)
	r.listed()
	b := r.attach("B")
	// Not answersOn's words: its attach replays this answer and would be
	// satisfied by it before claude has the new message.
	b.user("words between")
	b.mustWait("answer between", resultText("echo: words between"))
	before := r.meta()
	if before.HelperVersion != "1.0.0" {
		t.Fatalf("meta: %+v", before)
	}
	r.install("2.0.0")
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	waitFor(t, "claude back", 15*time.Second, func() bool {
		m := r.meta()
		return m.State == "running" && m.ClaudePid != 0 && m.ClaudePid != before.ClaudePid
	})
	answersOn(t, r, sid)
}

func TestAnOldAwakeRelayIsNotReplaced(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=1h", oldRelayEnv+"=1")
	r.start("w", "t")
	a := r.attach("A")
	a.user("hi")
	a.mustWait("answer", resultText("echo: hi"))
	r.env = withoutEnv(r.env, oldRelayEnv)
	before := r.meta()
	if l := r.listed(); l["needs_reload"] != true || l["state"] != "running" {
		t.Errorf("list: %v", l)
	}
	if m := r.meta(); m.Pid != before.Pid || m.ClaudePid != before.ClaudePid {
		t.Errorf("replaced: %+v", m)
	}
}

// What says an old relay is busy although it is asleep.
func TestWhatKeepsAnOldSleepingRelay(t *testing.T) {
	r, _, _ := oldSleeper(t)
	dir := r.agentDir("w", "t")
	// The relay goes first: asleep, it still writes meta.json, and over a
	// row's. The test holds its lock instead, so the agent still counts as
	// running.
	killDaemon(r.meta().Pid)
	var held *os.File
	waitFor(t, "the relay to be gone", 10*time.Second, func() bool {
		f, ok, err := lockFile(filepath.Join(dir, "lock"), true)
		if err != nil {
			t.Fatal(err)
		}
		held = f
		return ok
	})
	defer held.Close()
	before := r.meta()
	write := func(change func(m *meta)) {
		m := before
		change(&m)
		if err := writeMeta(dir, &m); err != nil {
			t.Fatal(err)
		}
	}
	job := filepath.Join(r.home, "job-1")
	ref, _ := json.Marshal([]map[string]any{{"id": "job-1", "dir": job}})
	for name, change := range map[string]func(m *meta){
		"waking":           func(m *meta) { m.State = "waking" },
		"running":          func(m *meta) { m.State = "running" },
		"claude not gone":  func(m *meta) { m.ClaudePid = os.Getpid() },
		"background tasks": func(m *meta) { m.Bg = 1 },
		"scheduled jobs":   func(m *meta) { m.Cron = 1 },
		"a current relay":  func(m *meta) { m.HelperVersion = "1.0.0" },
	} {
		write(change)
		if oldAsleep(dir) != nil {
			t.Errorf("%s: it would be replaced", name)
		}
	}
	write(func(*meta) {})
	if oldAsleep(dir) == nil {
		t.Fatal("an old sleeping relay is not seen as one")
	}
	// A command under a supervisor is something in the background too.
	if err := os.MkdirAll(job, 0o700); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(job, "meta"), []byte(`{"command":"sleep 100"}`), 0o600)
	os.WriteFile(filepath.Join(dir, jobsFile), ref, 0o600)
	lk, ok, err := lockFile(filepath.Join(job, "lock"), true)
	if err != nil || !ok {
		t.Fatal(err)
	}
	defer lk.Close()
	if oldAsleep(dir) != nil {
		t.Error("a running job: it would be replaced")
	}
}

// The app on a Mac tells a list it runs as its own child to leave an old relay:
// what took over would end with the app's background activity. Its start,
// which does not say so, takes it over.
func TestOldAsleepRelayIsKeptWhereAsked(t *testing.T) {
	r, sid, _ := oldSleeper(t)
	before := r.meta()
	env := r.env
	r.env = append(append([]string{}, env...), keepOldRelayEnv+"=1")
	if out, code := r.run(nil, "list"); code != 0 {
		t.Fatalf("list: %d %s", code, out)
	}
	if m := r.meta(); m.Pid != before.Pid {
		t.Fatalf("the old relay was replaced: %+v", m)
	}
	r.env = env
	r.start("w", "t")
	replaced(t, r, sid, before)
}
