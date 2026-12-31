//go:build !windows

package main

// A profiled relay, and one that replaces itself with a newer helper: Windows
// has no replacing in place (reload_windows.go).

import (
	"path/filepath"
	"slices"
	"testing"
	"time"
)

// A profiled relay sends all five kinds, labelled with the version and what it
// is and nothing about its workspace, and goes on profiling as the newer
// helper it execs over itself.
func TestProfilingARelay(t *testing.T) {
	server := newPyroscope(t)
	r := newRig(t, profileEnv127+server.URL, "JEANSH_AGENT_PYROSCOPE_EVERY=200ms",
		"JEANSH_AGENT_RELOAD_EVERY=200ms")
	r.bin = filepath.Join(r.home, "jeansh-agent")
	installProfiling(t, r, "1.0.0")
	r.start("w", "t")
	a := r.attach("A")
	a.user("first words")
	a.mustWait("first answer", resultText("echo: first words"))

	all := func(name string) {
		t.Helper()
		// The CPU profiler is started again after each push.
		waitFor(t, "all five kinds from "+name+", the CPU twice", 30*time.Second, func() bool {
			got := server.kinds(t, name)
			return len(got) == 5 && got["cpu"] >= 2
		})
	}
	all("jeansh-agent{kind=relay,version=1.0.0}")
	before := r.meta()

	installProfiling(t, r, "2.0.0")
	a.mustWait("reloading", relayIs("reloading"))
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	if m := r.meta(); m.Pid != before.Pid {
		t.Errorf("the relay is pid %d, was %d", m.Pid, before.Pid)
	}
	all("jeansh-agent{kind=relay,version=2.0.0}")

	allowed := []string{
		"jeansh-agent{kind=relay,version=1.0.0}", "jeansh-agent{kind=relay,version=2.0.0}",
		"jeansh-agent{kind=attach,version=1.0.0}",
	}
	for _, in := range server.uploads() {
		if !slices.Contains(allowed, in.name) {
			t.Fatalf("an upload named %q", in.name)
		}
	}
}

// Before it execs the newer helper over itself the relay stops the profiler,
// whose timer would outlive the exec, and so sends what it has. With a push an
// hour apart, nothing else would have sent it.
func TestProfilingStopsBeforeTheRelayIsReplaced(t *testing.T) {
	server := newPyroscope(t)
	r := newRig(t, profileEnv127+server.URL, "JEANSH_AGENT_PYROSCOPE_EVERY=1h",
		"JEANSH_AGENT_RELOAD_EVERY=200ms")
	r.bin = filepath.Join(r.home, "jeansh-agent")
	installProfiling(t, r, "1.0.0")
	r.start("w", "t")
	a := r.attach("A")
	a.user("first words")
	a.mustWait("first answer", resultText("echo: first words"))
	const old = "jeansh-agent{kind=relay,version=1.0.0}"
	if got := server.kinds(t, old); len(got) != 0 {
		t.Fatalf("sent before the hour was up: %v", got)
	}

	installProfiling(t, r, "2.0.0")
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	if got := server.kinds(t, old); got["cpu"] != 1 {
		t.Errorf("the old relay's last interval: %v", got)
	}
}
