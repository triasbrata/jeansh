//go:build !windows

package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

// A model, effort or Ultracode picked while the agent sleeps (#1212).

func modelCtl(rid, model string) map[string]any {
	return ctl(rid, "set_model", map[string]any{"model": model})
}

// turnThenSleep gives the agent one turn and puts it to sleep.
func (r *rig) turnThenSleep(a *attached, text string) {
	r.t.Helper()
	a.user(text)
	a.mustWait("answer", resultText("echo: "+text))
	n := a.count(relayIs("sleeping"))
	waitFor(r.t, "sleep", 10*time.Second, func() bool {
		_, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		return code == 0
	})
	waitFor(r.t, "sleeping said", 10*time.Second, func() bool { return a.count(relayIs("sleeping")) > n })
}

// relayAsked counts the relay's own requests to claude holding every part.
func (r *rig) relayAsked(parts ...string) int {
	n := 0
next:
	for _, l := range r.relayAsks() {
		for _, p := range parts {
			if !strings.Contains(l, p) {
				continue next
			}
		}
		n++
	}
	return n
}

// eventAt is where the first event from index from matching pred is, -1 when none.
func eventAt(events []env, from int, pred func(env) bool) int {
	for i := from; i < len(events); i++ {
		if pred(events[i]) {
			return i
		}
	}
	return -1
}

func TestAPickWhileAsleepIsToldAtOnceAndUsedAtTheWake(t *testing.T) {
	for _, c := range []struct {
		name  string
		pick  map[string]any
		told  func(env) bool // the settings_changed every device gets
		woken map[string]any // claude_applied by the woken claude
		args  []string       // what the woken claude was started with
		not   []string
		asked []string // what the woken claude was asked
		kept  func(*meta) bool
	}{
		{"model", modelCtl("p-1", "haiku"), settingsChanged("model", "haiku"),
			map[string]any{"model": "claude-haiku-fake"},
			nil, []string{"--model"}, []string{`"set_model"`, `"haiku"`},
			func(m *meta) bool { return m.Model == "haiku" }},
		{"effort", effortCtl("p-1", "high"), settingsChanged("effort", "high"),
			map[string]any{"effort": "high"},
			[]string{"--effort\nhigh"}, nil, []string{`"effortLevel":"high"`},
			func(m *meta) bool { return m.Effort == "high" }},
		{"ultracode", ultracodeCtl("p-1", true), func(e env) bool {
			return e.typ() == "relay:settings_changed" && e.Ev["ultracode"] == true
		},
			map[string]any{"ultracode": true},
			nil, nil, []string{`"ultracode":true`},
			func(m *meta) bool { return m.Ultracode }},
	} {
		t.Run(c.name, func(t *testing.T) {
			argsFile := filepath.Join(t.TempDir(), "args")
			r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
			r.start("w", "t")
			a, b := r.attach("A"), r.attach("B")
			b.mustWait("live", isType("relay:live"))
			r.turnThenSleep(a, "hello")
			b.mustWait("sleeping", relayIs("sleeping"))
			asked := r.relayAsked(c.asked...)
			from := len(b.snapshot())
			resultsBefore := a.count(isType("result"))

			a.send(c.pick)
			for _, d := range []*attached{a, b} {
				got := d.mustWait("the pick", c.told)
				if got.Ev["by"] != "A" {
					t.Errorf("by %v", got.Ev["by"])
				}
			}
			// Under #1401, a pick while asleep immediately wakes the agent and
			// applies the setting cleanly without any user message.
			waitFor(t, "waking", 10*time.Second, func() bool {
				return eventAt(b.snapshot(), from, relayIs("waking")) >= 0
			})
			waitFor(t, "what the woken claude applies", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, appliedWith(c.woken)) >= 0
			})
			waitFor(t, "running with pick cleared", 10*time.Second, func() bool {
				m, _ := readMetaFor(r, "w", "t")
				return m != nil && c.kept(m) && m.State == "running" && len(m.PickedFrom) == 0
			})
			if a.count(relayIs("rejected")) != 0 {
				t.Errorf("the pick was refused: %v", types(a.snapshot()))
			}
			if a.count(isType("result")) != resultsBefore {
				t.Errorf("the wake sent a prompt: %v", types(a.snapshot()[from:]))
			}
			if n := r.relayAsked(c.asked...) - asked; n != 1 {
				t.Errorf("the woken claude was asked %d times: %v", n, r.relayAsks())
			}
			args := lastArgs(t, argsFile)
			for _, want := range c.args {
				if !strings.Contains(args, want) {
					t.Errorf("started without %q:\n%s", want, args)
				}
			}
			for _, not := range c.not {
				if strings.Contains(args, not) {
					t.Errorf("started with %q:\n%s", not, args)
				}
			}
			// A device that attaches now is told the same.
			late := r.attach("C")
			late.mustWait("live", isType("relay:live"))
			late.mustWait("the pick", c.told)
			waitFor(t, "what stands", 10*time.Second, func() bool {
				seen := late.snapshot()
				return eventAt(seen, eventAt(seen, 0, relayIs("live")), appliedWith(c.woken)) >= 0
			})

			a.user("again")
			a.mustWait("the answer", resultText("echo: again"))
			if n := r.relayAsked(c.asked...) - asked; n != 1 {
				t.Errorf("asked again on user turn (%d times): %v", n, r.relayAsks())
			}
			r.noPrivate(t, a, b, late)
		})
	}
}

func TestTheLastPickBeforeTheWakeCounts(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "args")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
	r.start("w", "t", "--model", "opus")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	a.send(effortCtl("live-1", "high"))
	a.mustWait("effort", settingsChanged("effort", "high"))
	r.turnThenSleep(a, "hello")

	// Hold startChild on the hooks FIFO so rapid picks made while waking
	// coalesce before the child is asked.
	hooks := filepath.Join(r.dataDir(), "claude-hooks.json")
	if err := os.Remove(hooks); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(hooks, 0o600); err != nil {
		t.Fatal(err)
	}
	a.send(modelCtl("p-1", "haiku"))
	var held *os.File
	waitFor(t, "claude's arguments to be built", 10*time.Second, func() bool {
		f, err := os.OpenFile(hooks, os.O_WRONLY|syscall.O_NONBLOCK, 0)
		held = f
		return err == nil
	})
	defer held.Close()

	a.send(modelCtl("p-2", "sonnet"))
	a.send(effortCtl("p-3", "low"))
	a.send(effortCtl("p-4", nil)) // no pick
	a.mustWait("no pick", settingsChanged("effort", ""))
	if a.count(relayIs("rejected")) != 0 {
		t.Errorf("refused while waking: %v", types(a.snapshot()))
	}
	held.Close()
	waitFor(t, "coalesced picks applied", 10*time.Second, func() bool {
		m, _ := readMetaFor(r, "w", "t")
		return m != nil && m.State == "running" && m.Model == "sonnet" && m.Effort == "" && len(m.PickedFrom) == 0
	})

	if r.relayAsked(`"haiku"`) != 0 || r.relayAsked(`"set_model"`, `"sonnet"`) != 1 ||
		r.relayAsked(`"effortLevel":"low"`) != 0 || r.relayAsked(`"effortLevel":null`) != 1 {
		t.Errorf("asked %v", r.relayAsks())
	}
	// The model it had, then set_model.
	args := lastArgs(t, argsFile)
	if !strings.Contains(args, "--model\nopus") {
		t.Errorf("args:\n%s", args)
	}

	// No pick of a model, the account's default, is kept like any other.
	r.turnThenSleep(a, "once more")
	a.send(modelCtl("p-5", "default"))
	a.mustWait("default", settingsChanged("model", "default"))
	a.mustWait("applied", appliedWith(map[string]any{"model": "claude-default-fake"}))
}

func TestAPickClaudeRefusesAtTheWakeIsTakenBack(t *testing.T) {
	for _, c := range []struct {
		name, launched, back, kept string
	}{
		{"a model it was launched on", "opus", "opus", "opus"},
		{"no model", "", "default", ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			argsFile := filepath.Join(t.TempDir(), "args")
			r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
			if c.launched != "" {
				r.start("w", "t", "--model", c.launched)
			} else {
				r.start("w", "t")
			}
			a, b := r.attach("A"), r.attach("B")
			b.mustWait("live", isType("relay:live"))
			r.turnThenSleep(a, "hello")
			b.mustWait("sleeping", relayIs("sleeping"))
			from := map[*attached]int{a: len(a.snapshot()), b: len(b.snapshot())}
			a.send(modelCtl("p-1", "no-such-model"))

			for d, n := range from {
				waitFor(t, "refusal and revert", 10*time.Second, func() bool {
					seen := d.snapshot()
					refused := eventAt(seen, n, func(e env) bool {
						return e.typ() == "relay:rejected" &&
							e.Ev["reason"] == "The model was not changed: There is no such model · model not changed"
					})
					back := eventAt(seen, n, settingsChanged("model", c.back))
					return refused >= 0 && back > refused
				})
			}
			a.user("again")
			for d, n := range from {
				d.mustWait("the answer", resultText("echo: again"))
				seen := d.snapshot()
				refused := eventAt(seen, n, func(e env) bool {
					return e.typ() == "relay:rejected" &&
						e.Ev["reason"] == "The model was not changed: There is no such model · model not changed"
				})
				back := eventAt(seen, n, settingsChanged("model", c.back))
				answer := eventAt(seen, n, resultText("echo: again"))
				if refused < 0 || back < refused || answer < back {
					t.Errorf("refused %d, back %d, answer %d: %v", refused, back, answer, types(seen[n:]))
				}
			}
			applies := "fake"
			if c.launched != "" {
				applies = "claude-" + c.launched + "-fake"
			}
			a.mustWait("what claude applies", appliedWith(map[string]any{"model": applies}))
			if c.launched == "" && strings.Contains(lastArgs(t, argsFile), "--model") {
				t.Errorf("args:\n%s", lastArgs(t, argsFile))
			}
			if m, _ := readMetaFor(r, "w", "t"); m.Model != c.kept || len(m.PickedFrom) != 0 {
				t.Errorf("meta %+v", m)
			}
			// Not asked for again.
			r.turnThenSleep(a, "once more")
			a.user("third")
			a.mustWait("the answer", resultText("echo: third"))
			if n := r.relayAsked(`"set_model"`); n != 1 {
				t.Errorf("asked %d times", n)
			}
		})
	}
}

func TestUltracodeThatDoesNotTurnOnAtTheWakeIsSaid(t *testing.T) {
	r := newRig(t, "FAKE_CLAUDE_MODELS=ultracode-off")
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	r.turnThenSleep(a, "hello")
	from := len(a.snapshot())
	a.send(ultracodeCtl("p-1", true))
	a.mustWait("said", func(e env) bool {
		return e.typ() == "relay:rejected" &&
			e.Ev["reason"] == "Ultracode did not turn on: Claude Code accepted it, and says it is not in effect."
	})
	seen := a.snapshot()
	said := eventAt(seen, from, relayIs("rejected"))
	if at := eventAt(seen, from, appliedWith(map[string]any{"ultracode": false})); at < 0 || at > said {
		t.Errorf("the tick did not go back: %v", types(seen[from:]))
	}
}

// A pick made after the claude coming up got its arguments is still given to it
// before the message.
func TestAPickWhileWakingIsGivenBeforeTheMessage(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	r.turnThenSleep(a, "hello")

	// As in TestModePickedWhileWakingIsTheOneThatRuns: a pipe in the hooks
	// file's place holds startChild once the arguments are built.
	hooks := filepath.Join(r.dataDir(), "claude-hooks.json")
	if err := os.Remove(hooks); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(hooks, 0o600); err != nil {
		t.Fatal(err)
	}
	a.user("again")
	var held *os.File
	waitFor(t, "claude's arguments to be built", 10*time.Second, func() bool {
		f, err := os.OpenFile(hooks, os.O_WRONLY|syscall.O_NONBLOCK, 0)
		held = f
		return err == nil
	})
	defer held.Close()

	from := len(a.snapshot())
	a.send(modelCtl("p-1", "no-such-model"))
	a.send(effortCtl("p-2", "high"))
	a.mustWait("the pick", settingsChanged("effort", "high"))
	if a.count(relayIs("rejected")) != 0 {
		t.Errorf("refused while waking")
	}
	held.Close()
	a.mustWait("the answer", resultText("echo: again"))
	seen := a.snapshot()
	refused, answer := eventAt(seen, from, relayIs("rejected")), eventAt(seen, from, resultText("echo: again"))
	if refused < 0 || answer < refused {
		t.Errorf("refused %d, answer %d: %v", refused, answer, types(seen[from:]))
	}
	if n := r.relayAsked(`"effortLevel":"high"`); n != 1 {
		t.Errorf("effort asked %d times: %v", n, r.relayAsks())
	}
}

func TestAnOlderRelayRefusesAPickWhileAsleep(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	r.turnThenSleep(a, "hello")
	for _, pick := range []map[string]any{modelCtl("p-1", "haiku"), effortCtl("p-2", "high")} {
		n := len(a.snapshot())
		a.send(pick)
		waitFor(t, "a refusal", 10*time.Second, func() bool {
			return eventAt(a.snapshot(), n, func(e env) bool {
				return e.typ() == "relay:rejected" && e.Ev["request_id"] == pick["request_id"] &&
					e.Ev["reason"] == "claude is sleeping: change it once it is running"
			}) >= 0
		})
	}
	if m, _ := readMetaFor(r, "w", "t"); m.Model != "" || m.Effort != "" || a.count(relayIs("settings_changed")) != 0 {
		t.Errorf("meta %+v", m)
	}
}

// A newer helper takes over a sleeping agent: what was picked for it is still
// given to claude at the wake.
func TestAPickWhileAsleepStandsOverAReload(t *testing.T) {
	r := versionRig(t, "1.0.0")
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	r.turnThenSleep(a, "hello")
	a.send(modelCtl("p-1", "haiku"))
	a.send(effortCtl("p-2", "high"))
	a.mustWait("effort", settingsChanged("effort", "high"))
	r.install("2.0.0")
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })

	b := r.attach("B")
	b.mustWait("live", isType("relay:live"))
	b.user("again")
	b.mustWait("the answer", resultText("echo: again"))
	waitFor(t, "the picks taken", 10*time.Second, func() bool {
		m := r.meta()
		return m.Model == "haiku" && m.Effort == "high" && len(m.PickedFrom) == 0
	})
	if r.relayAsked(`"set_model"`, `"haiku"`) != 1 {
		t.Errorf("asked %v", r.relayAsks())
	}
}

// The last model and effort picked are what the next start uses: the app passes
// the model the agent was launched on every time.
func TestPicksStandAfterAStopAndAStart(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "args")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
	sid := r.start("w", "t", "--model", "opus")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	a.send(modelCtl("p-1", "haiku"))
	a.send(effortCtl("p-2", "high"))
	a.mustWait("model", settingsChanged("model", "haiku"))
	a.mustWait("effort", settingsChanged("effort", "high"))
	a.send(ultracodeCtl("p-3", true))
	a.mustWait("ultracode", appliedWith(map[string]any{"ultracode": true, "request_id": "p-3"}))
	a.user("hello")
	a.mustWait("answer", resultText("echo: hello"))

	restart := func(more ...string) string {
		t.Helper()
		if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
			t.Fatalf("stop: %s", out)
		}
		os.Remove(argsFile)
		os.Remove(filepath.Join(r.state, "relay.log"))
		started := r.start("w", "t", append([]string{"--model", "opus"}, more...)...)
		waitFor(t, "claude's arguments", 10*time.Second, func() bool {
			_, err := os.Stat(argsFile)
			return err == nil
		})
		return started
	}
	restart("--resume", sid)
	args := lastArgs(t, argsFile)
	for _, want := range []string{"--model\nhaiku", "--effort\nhigh"} {
		if !strings.Contains(args, want) {
			t.Errorf("started without %q:\n%s", want, args)
		}
	}
	waitFor(t, "ultracode asked for again", 10*time.Second, func() bool {
		return r.relayAsked(`"ultracode":true`) == 1
	})

	// A pick made asleep wakes and applies; after stop and start it is kept.
	b := r.attach("B")
	b.mustWait("live", isType("relay:live"))
	r.turnThenSleep(b, "again")
	b.send(modelCtl("p-4", "sonnet"))
	b.mustWait("model", settingsChanged("model", "sonnet"))
	waitFor(t, "taken", 10*time.Second, func() bool {
		m, _ := readMetaFor(r, "w", "t")
		return m != nil && m.Model == "sonnet" && len(m.PickedFrom) == 0
	})
	restart("--resume", sid)
	if args := lastArgs(t, argsFile); !strings.Contains(args, "--model\nsonnet") {
		t.Errorf("args:\n%s", args)
	}

	// Another session in the same place starts with what it is given.
	restart()
	if args := lastArgs(t, argsFile); !strings.Contains(args, "--model\nopus") || strings.Contains(args, "--effort") {
		t.Errorf("a new session's args:\n%s", args)
	}
}

// #1401: changing model, effort, Ultracode, or permission mode while sleeping
// wakes the agent, applies the setting without sending a user prompt, and lets
// the configured --idle timer put it back to sleep automatically.
func TestSettingChangeWhileSleepingWakesAppliesAndAutoSleeps(t *testing.T) {
	for _, c := range []struct {
		name    string
		ctl     map[string]any
		changed func(env) bool
		applied func(env) bool
		argWant string
		kept    func(*meta) bool
	}{
		{
			name:    "model",
			ctl:     modelCtl("s-1", "haiku"),
			changed: settingsChanged("model", "haiku"),
			applied: appliedWith(map[string]any{"model": "claude-haiku-fake"}),
			kept:    func(m *meta) bool { return m.Model == "haiku" },
		},
		{
			name:    "effort",
			ctl:     effortCtl("s-2", "high"),
			changed: settingsChanged("effort", "high"),
			applied: appliedWith(map[string]any{"effort": "high"}),
			argWant: "--effort\nhigh",
			kept:    func(m *meta) bool { return m.Effort == "high" },
		},
		{
			name: "ultracode",
			ctl:  ultracodeCtl("s-3", true),
			changed: func(e env) bool {
				return e.typ() == "relay:settings_changed" && e.Ev["ultracode"] == true
			},
			applied: appliedWith(map[string]any{"ultracode": true}),
			kept:    func(m *meta) bool { return m.Ultracode },
		},
		{
			name:    "permission_mode",
			ctl:     ctl("s-4", "set_permission_mode", map[string]any{"mode": "plan"}),
			changed: settingsChanged("permission_mode", "plan"),
			argWant: "--permission-mode\nplan",
			kept:    func(m *meta) bool { return m.PermMode == "plan" },
		},
	} {
		t.Run(c.name, func(t *testing.T) {
			argsFile := filepath.Join(t.TempDir(), "args")
			r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
			r.start("w", "t", "--idle", "800ms")
			a := r.attach("A")
			a.mustWait("live", isType("relay:live"))
			a.user("hello")
			a.mustWait("answer", resultText("echo: hello"))
			a.mustWait("initial idle sleep", relayIs("sleeping"))

			from := len(a.snapshot())
			resultsBefore := a.count(isType("result"))

			a.send(c.ctl)
			a.mustWait("settings_changed", func(e env) bool { return c.changed(e) })
			waitFor(t, "waking", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, relayIs("waking")) >= 0
			})
			waitFor(t, "started", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, relayIs("started")) >= 0
			})
			if c.applied != nil {
				waitFor(t, "applied", 10*time.Second, func() bool {
					return eventAt(a.snapshot(), from, c.applied) >= 0
				})
			}
			// Must return to sleeping automatically via --idle without any sleep command.
			waitFor(t, "auto-sleep after idle", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, relayIs("sleeping")) >= 0
			})
			waitFor(t, "meta asleep with setting kept", 10*time.Second, func() bool {
				m, _ := readMetaFor(r, "w", "t")
				return m != nil && m.State == "sleeping" && c.kept(m) && len(m.PickedFrom) == 0
			})
			if c.argWant != "" {
				if args := lastArgs(t, argsFile); !strings.Contains(args, c.argWant) {
					t.Errorf("started without %q:\n%s", c.argWant, args)
				}
			}
			if a.count(relayIs("rejected")) != 0 {
				t.Errorf("unexpected rejection: %v", types(a.snapshot()[from:]))
			}
			if a.count(isType("result")) != resultsBefore {
				t.Errorf("unexpected user turn during setting wake: %v", types(a.snapshot()[from:]))
			}
		})
	}
}

// #1401: setting changes arriving while waking coalesce and apply cleanly
// without rejecting with "claude is waking: change it once it is running".
func TestSettingChangeWhileWakingQueuesAndAppliesWithoutRejection(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "args")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
	r.start("w", "t", "--model", "opus")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	r.turnThenSleep(a, "hello")

	hooks := filepath.Join(r.dataDir(), "claude-hooks.json")
	if err := os.Remove(hooks); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(hooks, 0o600); err != nil {
		t.Fatal(err)
	}

	// First pick triggers wake; hold startChild on hooks while waking.
	a.send(modelCtl("w-1", "haiku"))
	var held *os.File
	waitFor(t, "waking child held", 10*time.Second, func() bool {
		f, err := os.OpenFile(hooks, os.O_WRONLY|syscall.O_NONBLOCK, 0)
		held = f
		return err == nil
	})
	defer held.Close()

	// Send additional model, effort, and permission_mode changes while waking.
	a.send(modelCtl("w-2", "sonnet"))
	a.send(effortCtl("w-3", "high"))
	a.send(ctl("w-4", "set_permission_mode", map[string]any{"mode": "acceptEdits"}))
	a.mustWait("mode changed", settingsChanged("permission_mode", "acceptEdits"))
	if a.count(relayIs("rejected")) != 0 {
		t.Errorf("rejected while waking: %v", types(a.snapshot()))
	}

	// Remove the FIFO so the permission_mode restart does not block again.
	os.Remove(hooks)
	held.Close()

	waitFor(t, "all settings applied", 10*time.Second, func() bool {
		m, _ := readMetaFor(r, "w", "t")
		return m != nil && m.State == "running" &&
			m.Model == "sonnet" && m.Effort == "high" && m.PermMode == "acceptEdits" &&
			len(m.PickedFrom) == 0
	})
	if a.count(relayIs("rejected")) != 0 {
		t.Errorf("unexpected rejection: %v", types(a.snapshot()))
	}
	if args := lastArgs(t, argsFile); !strings.Contains(args, "--permission-mode\nacceptEdits") {
		t.Errorf("args:\n%s", args)
	}
}

// #1401 on agy (ACPBackend + fakeacp): changing model, effort, or permission
// mode while sleeping wakes agy, applies the setting without sending any
// session/prompt, and lets the --idle timer put it back to sleep.
func TestAgySettingChangeWhileSleepingWakesAppliesAndAutoSleeps(t *testing.T) {
	for _, c := range []struct {
		name     string
		ctl      map[string]any
		changed  func(env) bool
		configID string
		wantVal  string
		kept     func(*meta) bool
	}{
		{
			name:     "model",
			ctl:      modelCtl("a-1", "Gemini Neon (High)"),
			changed:  settingsChanged("model", "Gemini Neon (High)"),
			configID: "model",
			wantVal:  "Gemini Neon (High)",
			kept:     func(m *meta) bool { return m.Model == "Gemini Neon (High)" },
		},
		{
			name:     "effort",
			ctl:      effortCtl("a-2", "low"),
			changed:  settingsChanged("effort", "low"),
			configID: "thought_level",
			wantVal:  "low",
			kept:     func(m *meta) bool { return m.Effort == "low" },
		},
		{
			name:     "permission_mode",
			ctl:      ctl("a-3", "set_permission_mode", map[string]any{"mode": "plan"}),
			changed:  settingsChanged("permission_mode", "plan"),
			configID: "mode",
			wantVal:  "plan",
			kept:     func(m *meta) bool { return m.PermMode == "plan" },
		},
	} {
		t.Run(c.name, func(t *testing.T) {
			r, acpState := newAgyRig(t)
			r.start("w", "t", "--backend", "agy", "--idle", "800ms")
			a := r.attach("A")
			a.mustWait("live", isType("relay:live"))
			a.user("hello")
			a.mustWait("answer", isType("result"))
			a.mustWait("initial idle sleep", relayIs("sleeping"))

			from := len(a.snapshot())
			resultsBefore := a.count(isType("result"))

			a.send(c.ctl)
			a.mustWait("settings_changed", func(e env) bool { return c.changed(e) })
			waitFor(t, "waking", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, relayIs("waking")) >= 0
			})
			waitFor(t, "started", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, relayIs("started")) >= 0
			})
			waitFor(t, "auto-sleep after idle", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), from, relayIs("sleeping")) >= 0
			})
			waitFor(t, "meta asleep with setting kept", 10*time.Second, func() bool {
				m, _ := readMetaFor(r, "w", "t")
				return m != nil && m.State == "sleeping" && c.kept(m) && len(m.PickedFrom) == 0
			})
			if a.count(relayIs("rejected")) != 0 {
				t.Errorf("unexpected rejection: %v", types(a.snapshot()[from:]))
			}
			if a.count(isType("result")) != resultsBefore {
				t.Errorf("unexpected prompt turn during setting wake: %v", types(a.snapshot()[from:]))
			}

			// Verify fakeacp received session/set_config_option for the setting
			// and only 1 session/prompt total (the initial "hello" turn).
			rpcs := readJSONLines(t, filepath.Join(acpState, "rpc.log"))
			prompts := 0
			appliedOpt := false
			for _, entry := range rpcs {
				if entry["method"] == "session/prompt" {
					prompts++
				}
				if entry["method"] == "session/set_config_option" {
					if params, ok := entry["params"].(map[string]any); ok {
						if params["configId"] == c.configID && params["value"] == c.wantVal {
							appliedOpt = true
						}
					}
				}
			}
			if !appliedOpt {
				t.Errorf("expected session/set_config_option %s=%s in rpc.log", c.configID, c.wantVal)
			}
			if prompts != 1 {
				t.Errorf("expected 1 session/prompt total (no prompt on setting wake), got %d", prompts)
			}
		})
	}
}

// #1247 item 1: going back after a refused effort must not clear an Ultracode
// pick made after it, and a run started with --effort must not record that
// effort as the model's recommended default.
func TestRefusedEffortKeepsUltracodeAndDoesNotSetRecommended(t *testing.T) {
	s := quiet(t)
	s.meta.Model = "opus"
	s.meta.Effort = "high"
	s.meta.Ultracode = true
	s.meta.PickedFrom = map[string]string{"effort": "", "ultracode": "false"}
	s.childAlive = true
	s.childEffort = "high"
	s.pickSent = map[string]string{}
	s.picks = map[string]pickAsk{
		"jeansh-relay-pick-1": {kind: "effort", value: "high", done: make(chan struct{})},
	}

	s.mu.Lock()
	read := s.pickAnsweredLocked("jeansh-relay-pick-1", "error", "effort refused")
	s.mu.Unlock()
	if read == nil {
		t.Fatal("expected read-back request after refused effort")
	}
	if s.meta.Effort != "" {
		t.Fatalf("meta.Effort = %q, want empty", s.meta.Effort)
	}
	if !s.meta.Ultracode {
		t.Fatal("meta.Ultracode was cleared by refused effort revert")
	}
	if _, kept := s.meta.PickedFrom["effort"]; kept {
		t.Fatalf("effort remained in PickedFrom: %v", s.meta.PickedFrom)
	}
	if s.meta.PickedFrom["ultracode"] != "false" {
		t.Fatalf("ultracode pick dropped from PickedFrom: %v", s.meta.PickedFrom)
	}

	// Read-back reports the --effort high that Claude was started with.
	var rb struct {
		RequestID string `json:"request_id"`
	}
	if err := json.Unmarshal(read, &rb); err != nil {
		t.Fatalf("unmarshal read-back: %v", err)
	}
	s.mu.Lock()
	s.relayAnswerLocked(rb.RequestID, json.RawMessage(`{
		"applied": {
			"model": "claude-opus-fake",
			"effort": "high",
			"ultracode": false,
			"ultracodeRequested": false,
			"ultracodeAvailable": true
		}
	}`))
	s.mu.Unlock()
	if got := s.info.Defaults["claude-opus-fake"]; got != "" {
		t.Fatalf("Defaults[claude-opus-fake] = %q, want empty (started with --effort)", got)
	}
	if s.info.Applied == nil || s.info.Applied.Recommended != "" {
		t.Fatalf("Applied.Recommended = %v, want empty", s.info.Applied)
	}
	if !s.meta.Ultracode {
		t.Fatal("meta.Ultracode was overwritten before kept ultracode pick was asked")
	}
	// The next pick to hand over is the kept Ultracode pick.
	s.mu.Lock()
	kind, val, line, _, _ := s.nextPickLocked()
	s.mu.Unlock()
	if line == nil || kind != "ultracode" || val != "true" {
		t.Fatalf("nextPickLocked() = (%q, %q, %v), want ultracode=true", kind, val, line != nil)
	}

	// Sanity check: a run NOT started with --effort still records recommended.
	s.childEffort = ""
	s.mu.Lock()
	s.relayAnswerLocked(relayAskPrefix+"get-99", json.RawMessage(`{
		"applied": {"model": "claude-opus-fake", "effort": "medium"}
	}`))
	s.mu.Unlock()
	if got := s.info.Defaults["claude-opus-fake"]; got != "medium" {
		t.Fatalf("Defaults[claude-opus-fake] = %q, want medium", got)
	}
}

// #1247 item 2: while a wake waits for an unanswered pick, the agent stays
// waking, Stop works and drops the queued message immediately, and once a pick
// has timed out it does not cost the wait again on later wakes.
func TestWakingWithUnansweredPickStaysWakingAllowsStopAndSkipsWaitNextWake(t *testing.T) {
	r := newRig(t, "FAKE_CLAUDE_MODELS=silent-model", "JEANSH_AGENT_PICK_WAIT=600ms")
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("live", isType("relay:live"))
	r.turnThenSleep(a, "hello")

	// Wake 1: pick triggers waking with a silent model; send a message while
	// waking, verify state remains waking, then Stop before pickWait expires.
	from := len(a.snapshot())
	a.send(modelCtl("p-1", "haiku"))
	started := a.mustWait("started while waking", func(e env) bool {
		return eventAt(a.snapshot(), from, func(x env) bool {
			return x.typ() == "relay:started" && x.Ev["waking"] == true
		}) >= 0 && e.typ() == "relay:started" && e.Ev["waking"] == true
	})
	a.user("blocked-by-stop")
	a.mustWait("queued user echoed", func(e env) bool {
		return e.Seq > started.Seq-5 && e.typ() == "relay:user"
	})
	time.Sleep(50 * time.Millisecond)
	if st := r.agentState("w", "t"); st != "waking" {
		t.Fatalf("agentState during unanswered pick = %q, want waking", st)
	}
	if eventAt(a.snapshot(), from, relayIs("running")) >= 0 {
		t.Fatalf("relay:running emitted while still waiting for pick: %v", types(a.snapshot()[from:]))
	}
	stopAt := time.Now()
	a.send(stopMsg("stop-1"))
	a.mustWait("interrupted while waking", func(e env) bool {
		return e.typ() == "relay:interrupted"
	})
	if took := time.Since(stopAt); took > 450*time.Millisecond {
		t.Errorf("Stop waited %v for pickWait instead of returning promptly", took)
	}
	waitFor(t, "running after stop", 5*time.Second, func() bool {
		return eventAt(a.snapshot(), from, relayIs("running")) >= 0
	})
	if a.count(resultText("echo: blocked-by-stop")) != 0 {
		t.Fatal("stopped message was sent to claude")
	}

	// Sleep again, then Wake 2: let pickWait expire (sets pickTimedOut).
	nSleep := a.count(relayIs("sleeping"))
	waitFor(t, "sleep before wake 2", 10*time.Second, func() bool {
		_, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		return code == 0
	})
	waitFor(t, "sleeping said before wake 2", 10*time.Second, func() bool {
		return a.count(relayIs("sleeping")) > nSleep
	})
	from2 := len(a.snapshot())
	a.user("first-wait")
	var start2 time.Time
	waitFor(t, "started wake 2", 10*time.Second, func() bool {
		if eventAt(a.snapshot(), from2, func(e env) bool {
			return e.typ() == "relay:started" && e.Ev["waking"] == true
		}) >= 0 {
			start2 = time.Now()
			return true
		}
		return false
	})
	waitFor(t, "running wake 2", 10*time.Second, func() bool {
		return eventAt(a.snapshot(), from2, relayIs("running")) >= 0
	})
	if waited := time.Since(start2); waited < 450*time.Millisecond {
		t.Errorf("wake 2 waited only %v; expected ~600ms pickWait", waited)
	}
	a.mustWait("answer wake 2", resultText("echo: first-wait"))

	// Sleep again, then Wake 3: the timed-out pick must NOT wait again.
	r.turnThenSleep(a, "settle")
	from3 := len(a.snapshot())
	a.user("second-nowait")
	var start3 time.Time
	waitFor(t, "started wake 3", 10*time.Second, func() bool {
		if eventAt(a.snapshot(), from3, relayIs("started")) >= 0 {
			start3 = time.Now()
			return true
		}
		return false
	})
	waitFor(t, "running wake 3", 10*time.Second, func() bool {
		return eventAt(a.snapshot(), from3, relayIs("running")) >= 0
	})
	if waited := time.Since(start3); waited > 450*time.Millisecond {
		t.Errorf("wake 3 waited %v; timed-out pick should not wait again", waited)
	}
	a.mustWait("answer wake 3", resultText("echo: second-nowait"))
}

// #1247 item 2: tail state keeps waking and working on started{waking:true}
// until relay:running arrives.
func TestTailStateKeepsWakingOnStartedWithWakingFlag(t *testing.T) {
	ts := newTailState()
	ts.see([]byte(`{"seq":1,"at":"2026-01-01T00:00:00Z","ev":{"relay":"waking"}}` + "\n"))
	ts.see([]byte(`{"seq":2,"at":"2026-01-01T00:00:01Z","ev":{"relay":"user","message":{"uuid":"u1","type":"user","message":{"role":"user","content":"hi"}}}}` + "\n"))
	ts.see([]byte(`{"seq":3,"at":"2026-01-01T00:00:02Z","ev":{"relay":"started","pid":2,"waking":true}}` + "\n"))
	b := ts.banner()
	if b["sleep"] != "waking" || b["working"] != true {
		t.Fatalf("banner after started{waking:true}: sleep=%v working=%v, want waking/true", b["sleep"], b["working"])
	}
	ts.see([]byte(`{"seq":4,"at":"2026-01-01T00:00:03Z","ev":{"relay":"running"}}` + "\n"))
	b = ts.banner()
	if b["sleep"] != nil || b["working"] != true {
		t.Fatalf("banner after running: sleep=%v working=%v, want nil/true", b["sleep"], b["working"])
	}
}

// #1247 item 3: resuming an earlier session of the same tab must not take the
// later session's picks.
func TestResumingEarlierSessionDoesNotTakeLaterPicks(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "args")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
	sidA := r.start("w", "t", "--model", "opus")
	a := r.attach("A")
	a.mustWait("live A", isType("relay:live"))
	a.user("in session A")
	a.mustWait("answer A", resultText("echo: in session A"))
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop A: %s", out)
	}

	// Start a later session B in the same tab and change its model/effort/ultracode.
	os.Remove(argsFile)
	os.Remove(filepath.Join(r.state, "relay.log"))
	sidB := r.start("w", "t", "--model", "opus")
	if sidB == sidA {
		t.Fatalf("expected distinct session ids, both %s", sidA)
	}
	b := r.attach("B")
	b.mustWait("live B", isType("relay:live"))
	b.send(modelCtl("p-1", "haiku"))
	b.send(effortCtl("p-2", "high"))
	b.mustWait("model B", settingsChanged("model", "haiku"))
	b.mustWait("effort B", settingsChanged("effort", "high"))
	b.send(ultracodeCtl("p-3", true))
	b.mustWait("ultracode B", appliedWith(map[string]any{"ultracode": true, "request_id": "p-3"}))
	b.user("in session B")
	b.mustWait("answer B", func(e env) bool {
		res, _ := e.Ev["result"].(string)
		return e.typ() == "result" && strings.Contains(res, "in session B")
	})
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop B: %s", out)
	}

	mBefore, err := readMetaFor(r, "w", "t")
	if err != nil {
		t.Fatalf("read meta: %v", err)
	}
	if mBefore.SessionID != sidB || !slices.Contains(mBefore.Past, sidA) {
		t.Fatalf("meta before resume A: session=%s past=%v", mBefore.SessionID, mBefore.Past)
	}

	// Now resume earlier session A: it must NOT adopt B's picks.
	os.Remove(argsFile)
	os.Remove(filepath.Join(r.state, "relay.log"))
	r.start("w", "t", "--model", "opus", "--resume", sidA)
	waitFor(t, "args for resumed A", 10*time.Second, func() bool {
		_, err := os.Stat(argsFile)
		return err == nil
	})
	args := lastArgs(t, argsFile)
	if !strings.Contains(args, "--model\nopus") {
		t.Errorf("resumed A started without --model opus:\n%s", args)
	}
	if strings.Contains(args, "--effort") {
		t.Errorf("resumed A adopted later session's --effort:\n%s", args)
	}
	mAfter, err := readMetaFor(r, "w", "t")
	if err != nil {
		t.Fatalf("read meta after: %v", err)
	}
	if mAfter.Model != "opus" || mAfter.Effort != "" || mAfter.Ultracode || len(mAfter.PickedFrom) != 0 {
		t.Errorf("resumed A adopted later session's picks: %+v", mAfter)
	}
}
