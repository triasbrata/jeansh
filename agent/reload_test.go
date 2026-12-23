//go:build !windows

package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

var (
	releaseMu   sync.Mutex
	releaseBins = map[string]string{}
)

// release is this code built as the helper of version v.
func release(t *testing.T, v string) string {
	t.Helper()
	releaseMu.Lock()
	defer releaseMu.Unlock()
	if p := releaseBins[v]; p != "" {
		return p
	}
	p := filepath.Join(filepath.Dir(fakeDir), "releases", v, "jeansh-agent")
	if out, err := exec.Command("go", "build", "-ldflags", "-X main.Version="+v, "-o", p, ".").CombinedOutput(); err != nil {
		t.Fatalf("build %s: %v\n%s", v, err, out)
	}
	releaseBins[v] = p
	return p
}

// install puts version v where the rig's helper is, as the app does: a new
// file renamed over the old one.
func (r *rig) install(v string) {
	r.t.Helper()
	b, err := os.ReadFile(release(r.t, v))
	if err != nil {
		r.t.Fatal(err)
	}
	if err := os.WriteFile(r.bin+".new", b, 0o700); err != nil {
		r.t.Fatal(err)
	}
	if err := os.Rename(r.bin+".new", r.bin); err != nil {
		r.t.Fatal(err)
	}
}

func versionRig(t *testing.T, v string, extra ...string) *rig {
	t.Helper()
	r := newRig(t, append([]string{"JEANSH_AGENT_RELOAD_EVERY=200ms"}, extra...)...)
	r.bin = filepath.Join(r.home, "jeansh-agent")
	r.install(v)
	return r
}

func (r *rig) meta() meta {
	m, err := readMetaFor(r, "w", "t")
	if err != nil {
		return meta{}
	}
	return *m
}

func (r *rig) listed() map[string]any {
	out, _ := r.run(nil, "list")
	var l struct{ Agents []map[string]any }
	json.Unmarshal([]byte(out), &l)
	if len(l.Agents) != 1 {
		r.t.Fatalf("list: %s", out)
	}
	return l.Agents[0]
}

func (r *rig) idleReply(v string) (map[string]any, int) {
	out, code := r.run(nil, "idle", "--ws", "w", "--tab", "t", "--set", v)
	var j map[string]any
	lines := strings.Split(out, "\n")
	json.Unmarshal([]byte(lines[len(lines)-1]), &j)
	return j, code
}

// The helper on disk gets newer while the agent runs: the relay becomes it at
// a safe moment, and a setting the app then makes applies. A relay from before
// reloads says it is too old instead, and a stop and a start bring it up.
func TestReloadMatrix(t *testing.T) {
	for _, asleep := range []bool{true, false} {
		for _, old := range []bool{false, true} {
			name := fmt.Sprintf("%s, %s", map[bool]string{true: "asleep", false: "awake idle"}[asleep],
				map[bool]string{true: "relay too old", false: "setting applies"}[old])
			t.Run(name, func(t *testing.T) {
				t.Parallel()
				var extra []string
				if old {
					extra = []string{oldRelayEnv + "=1"}
				}
				r := versionRig(t, "1.0.0", extra...)
				sid := r.start("w", "t")
				a := r.attach("A")
				a.user("first words")
				a.mustWait("first answer", resultText("echo: first words"))
				if asleep {
					if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
						t.Fatalf("sleep: %s", out)
					}
					a.mustWait("sleeping", relayIs("sleeping"))
				}
				before := r.meta()
				r.install("2.0.0")
				if old {
					time.Sleep(time.Second) // five looks at the file
					j, code := r.idleReply("never")
					if code == 0 || j["code"] != codeHelperTooOld {
						t.Fatalf("idle on an old relay: %d %v", code, j)
					}
					if m := r.meta(); m.IdleOverride != "" || m.HelperVersion != "" || m.ClaudePid != before.ClaudePid {
						t.Errorf("meta changed: %+v", m)
					}
					if r.listed()["needs_reload"] != true {
						t.Errorf("list does not say it needs a reload: %v", r.listed())
					}
					// What the app's Reload agent does.
					if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
						t.Fatalf("stop: %s", out)
					}
					r.env = withoutEnv(r.env, oldRelayEnv)
					r.start("w", "t", "--resume", sid)
					if m := r.meta(); m.HelperVersion != "2.0.0" {
						t.Fatalf("after the reload it runs %q", m.HelperVersion)
					}
					if r.listed()["needs_reload"] == true {
						t.Error("still needs a reload")
					}
				} else {
					a.mustWait("reloading", relayIs("reloading"))
					waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
					m := r.meta()
					if m.Pid != before.Pid || m.SessionID != sid {
						t.Errorf("relay %d session %s, was %d %s", m.Pid, m.SessionID, before.Pid, sid)
					}
					if asleep {
						if st := r.agentState("w", "t"); st != "sleeping" || m.ClaudePid != 0 {
							t.Errorf("after the reload: %s, claude %d", st, m.ClaudePid)
						}
					} else {
						waitFor(t, "claude back", 15*time.Second, func() bool {
							m := r.meta()
							return r.agentState("w", "t") == "running" && m.ClaudePid != 0 && m.ClaudePid != before.ClaudePid
						})
						if pidAlive(before.ClaudePid) {
							t.Error("the old claude still runs")
						}
					}
					select { // the old attach ends; a device comes again
					case <-a.done:
					case <-time.After(10 * time.Second):
						t.Fatal("the old attach stayed")
					}
				}
				b := r.attach("B")
				j, code := r.idleReply("never")
				if code != 0 || j["idle_secs"] != float64(0) {
					t.Fatalf("idle: %d %v", code, j)
				}
				b.mustWait("settings_changed", relayIs("settings_changed"))
				b.user("second words")
				b.mustWait("second answer", resultText("echo: second words"))
				if got := r.memory(sid); !strings.Contains(got, "first words") || !strings.Contains(got, "second words") {
					t.Errorf("not the same conversation: %q", got)
				}
				if l := r.listed(); l["idle_set"] != "0s" || l["idle_secs"] != float64(0) {
					t.Errorf("list: %v", l)
				}
			})
		}
	}
}

func withoutEnv(env []string, name string) []string {
	var o []string
	for _, kv := range env {
		if !strings.HasPrefix(kv, name+"=") {
			o = append(o, kv)
		}
	}
	return o
}

// Never sleep, set before the helper changed, is still set after it.
func TestReloadKeepsTheAgentsSettings(t *testing.T) {
	r := versionRig(t, "1.0.0")
	r.start("w", "t", "--model", "haiku", "--permission-mode", "plan")
	a := r.attach("A")
	a.user("hi")
	a.mustWait("answer", resultText("echo: hi"))
	if j, code := r.idleReply("never"); code != 0 {
		t.Fatalf("idle: %v", j)
	}
	r.install("2.0.0")
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	waitFor(t, "claude back", 15*time.Second, func() bool { return r.agentState("w", "t") == "running" })
	if m := r.meta(); m.IdleOverride != "0s" || m.Model != "haiku" || m.PermMode != "plan" {
		t.Errorf("meta after the reload: %+v", m)
	}
}

// An agent nobody has spoken to yet has no session to resume: it comes back
// with the same session id all the same.
func TestReloadBeforeTheFirstMessage(t *testing.T) {
	r := versionRig(t, "1.0.0")
	sid := r.start("w", "t")
	r.install("2.0.0")
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	waitFor(t, "claude back", 15*time.Second, func() bool { return r.agentState("w", "t") == "running" })
	a := r.attach("A")
	a.user("hi")
	a.mustWait("answer", resultText("echo: hi"))
	for _, e := range a.snapshot() {
		if e.typ() == "relay:started" && e.Ev["resumed"] == true {
			t.Errorf("resumed a session with nothing in it: %v", e.Ev)
		}
	}
	if m := r.meta(); m.SessionID != sid {
		t.Errorf("session %s, was %s", m.SessionID, sid)
	}
}

// Nothing is cut short: a turn, an ask, a background task or a scheduled job
// holds the reload, and so does a helper that is not newer.
func TestReloadWaits(t *testing.T) {
	for name, c := range map[string]struct {
		first  string
		finish func(t *testing.T, a *attached)
	}{
		"an ask": {"ASK please", func(t *testing.T, a *attached) {
			e := a.mustWait("ask", isType("control_request"))
			time.Sleep(time.Second)
			a.send(allowMsg(e.Ev["request_id"].(string)))
		}},
		"a background task": {"BG 2 job", func(t *testing.T, a *attached) {
			a.mustWait("turn over", isType("result"))
		}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			r := versionRig(t, "1.0.0")
			r.start("w", "t")
			a := r.attach("A")
			a.user(c.first)
			switch name {
			case "an ask":
				a.mustWait("ask", isType("control_request"))
			default:
				a.mustWait("turn over", isType("result"))
			}
			r.install("2.0.0")
			time.Sleep(time.Second)
			if v := r.meta().HelperVersion; v != "1.0.0" {
				t.Fatalf("reloaded while held: %s", v)
			}
			c.finish(t, a)
			waitFor(t, "the newer helper", 30*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
		})
	}
	t.Run("an older helper on disk", func(t *testing.T) {
		t.Parallel()
		r := versionRig(t, "2.0.0")
		r.start("w", "t")
		r.install("1.0.0")
		time.Sleep(time.Second)
		if v := r.meta().HelperVersion; v != "2.0.0" {
			t.Fatalf("went back to %s", v)
		}
	})
}

// A command the relay does not know is refused, never taken for a device.
func TestUnknownCommandIsRefused(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	cwd, _ := os.Getwd()
	if err := os.Chdir(r.agentDir("w", "t")); err != nil {
		t.Fatal(err)
	}
	conn, err := net.Dial("unix", "sock")
	os.Chdir(cwd)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprintln(conn, `{"hello":1,"cmd":"frobnicate"}`)
	br := bufio.NewReader(conn)
	line, err := br.ReadBytes('\n')
	var j map[string]any
	if json.Unmarshal(line, &j) != nil || j["code"] != codeUnknownCommand || j["ok"] != false {
		t.Fatalf("answer %s %v", line, err)
	}
	if _, err := br.ReadBytes('\n'); err == nil {
		t.Error("the connection stayed, as a device's")
	}
	for _, reply := range []string{string(line), `{"seq":0,"ev":{"relay":"attached"}}`} {
		if got := parseReply([]byte(reply)); got["code"] != codeHelperTooOld {
			t.Errorf("parseReply(%s) = %v", reply, got)
		}
	}
	if got := parseReply([]byte(`{"ok":true}`)); got["ok"] != true {
		t.Errorf("a good answer: %v", got)
	}
}

func TestNewerVersion(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"1.0.165", "1.0.9", true}, {"1.1.0", "1.0.200", true}, {"1.0.165", "1.0.165", false},
		{"1.0.9", "1.0.165", false}, {"1.0.165", "dev", false}, {"dev", "1.0.165", false}, {"", "1.0.1", false},
	} {
		if got := newerVersion(c.a, c.b); got != c.want {
			t.Errorf("newerVersion(%q, %q) = %v", c.a, c.b, got)
		}
	}
}
