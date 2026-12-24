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

// forget writes meta as a relay older than the setting does: without it.
func (r *rig) forget(t *testing.T) {
	t.Helper()
	path := filepath.Join(r.agentDir("w", "t"), "meta.json")
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	m := map[string]any{}
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	delete(m, "idle_override")
	b, _ = json.Marshal(m)
	if err := os.WriteFile(path, b, 0o600); err != nil {
		t.Fatal(err)
	}
}

// Never, picked for an agent whose relay is older than the setting, is kept and
// holds from the next relay on, however that one is started.
func TestNeverForAnOldRelayHoldsAfterAReload(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=700ms", oldRelayEnv+"=1")
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("hi")
	a.mustWait("answer", resultText("echo: hi"))

	j, code := r.idleReply("never")
	if code != 1 || j["code"] != codeHelperTooOld || j["saved"] != true {
		t.Fatalf("idle on an old relay: %d %v", code, j)
	}
	r.forget(t)
	if l := r.listed(); l["idle_set"] != "0s" || l["idle_secs"] != float64(0) || l["needs_reload"] != true {
		t.Errorf("list while the old relay runs: %v", l)
	}
	out, _ := r.run(nil, "idle", "--ws", "w", "--tab", "t")
	if !strings.Contains(out, `"idle_set":"0s"`) {
		t.Errorf("idle: %s", out)
	}

	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	r.env = withoutEnv(r.env, oldRelayEnv)
	r.start("w", "t", "--resume", sid)
	if m := r.meta(); m.IdleOverride != "0s" {
		t.Errorf("meta after the reload: %q", m.IdleOverride)
	}
	if _, ok := keptIdle(r.agentDir("w", "t")); ok {
		t.Error("the kept choice is still there")
	}
	time.Sleep(2 * time.Second) // well past the idle time
	if st := r.agentState("w", "t"); st != "running" {
		t.Fatalf("an agent set to never is %s", st)
	}
}

// What is picked later wins over what was kept.
func TestAKeptIdleChoiceIsReplacedByALaterOne(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	sid := r.start("w", "t")
	r.idleReply("never")
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	if j, code := r.idleReply("1h"); code != 0 || j["idle_secs"] != float64(3600) {
		t.Fatalf("idle on a stopped agent: %d %v", code, j)
	}
	r.env = withoutEnv(r.env, oldRelayEnv)
	r.start("w", "t", "--resume", sid)
	if m := r.meta(); m.IdleOverride != "1h0m0s" {
		t.Errorf("meta: %q", m.IdleOverride)
	}
}

// "Same as the host" for an old relay clears what meta held before it.
func TestKeptDefaultClearsTheAgentsOwnTime(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t", "--idle", "1h")
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	r.env = append(r.env, oldRelayEnv+"=1")
	r.start("w", "t", "--resume", sid)
	if j, code := r.idleReply("default"); code != 1 || j["saved"] != true {
		t.Fatalf("idle: %d %v", code, j)
	}
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	r.env = withoutEnv(r.env, oldRelayEnv)
	r.start("w", "t", "--resume", sid)
	if m := r.meta(); m.IdleOverride != "" {
		t.Errorf("meta: %q", m.IdleOverride)
	}
}

// Never holds for a running agent through a stop, a start and a new attach.
func TestNeverSurvivesAStopAndAStart(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_IDLE=700ms")
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("hi")
	a.mustWait("answer", resultText("echo: hi"))
	if j, code := r.idleReply("never"); code != 0 {
		t.Fatalf("idle: %v", j)
	}
	for range 2 {
		if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("stop: %s", out)
		}
		r.start("w", "t", "--resume", sid)
	}
	r.attach("B")
	time.Sleep(2 * time.Second)
	if st := r.agentState("w", "t"); st != "running" {
		t.Fatalf("an agent set to never is %s", st)
	}
}
