//go:build !windows

package main

import (
	"os"
	"path/filepath"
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
		shown map[string]any // claude_applied, before any wake
		woken map[string]any // claude_applied by the woken claude
		args  []string       // what the woken claude was started with
		not   []string
		asked []string // what the woken claude was asked
		kept  func(*meta) bool
	}{
		{"model", modelCtl("p-1", "haiku"), settingsChanged("model", "haiku"),
			map[string]any{"effort": nil}, map[string]any{"model": "claude-haiku-fake"},
			nil, []string{"--model"}, []string{`"set_model"`, `"haiku"`},
			func(m *meta) bool { return m.Model == "haiku" }},
		{"effort", effortCtl("p-1", "high"), settingsChanged("effort", "high"),
			map[string]any{"effort": "high"}, map[string]any{"effort": "high"},
			[]string{"--effort\nhigh"}, nil, []string{`"effortLevel":"high"`},
			func(m *meta) bool { return m.Effort == "high" }},
		{"ultracode", ultracodeCtl("p-1", true), func(e env) bool {
			return e.typ() == "relay:settings_changed" && e.Ev["ultracode"] == true
		},
			map[string]any{"ultracode": true}, map[string]any{"ultracode": true},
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

			a.send(c.pick)
			for _, d := range []*attached{a, b} {
				got := d.mustWait("the pick", c.told)
				if got.Ev["by"] != "A" {
					t.Errorf("by %v", got.Ev["by"])
				}
			}
			waitFor(t, "what is shown", 10*time.Second, func() bool {
				return eventAt(b.snapshot(), from, appliedWith(c.shown)) >= 0
			})
			if a.count(relayIs("waking")) != 0 || a.count(relayIs("rejected")) != 0 {
				t.Errorf("the pick woke the agent or was refused: %v", types(a.snapshot()))
			}
			if m, _ := readMetaFor(r, "w", "t"); !c.kept(m) || m.State != "sleeping" {
				t.Errorf("meta %+v", m)
			}
			// A device that attaches now is told the same.
			late := r.attach("C")
			late.mustWait("live", isType("relay:live"))
			late.mustWait("the pick", c.told)
			waitFor(t, "what stands", 10*time.Second, func() bool {
				seen := late.snapshot()
				return eventAt(seen, eventAt(seen, 0, relayIs("live")), appliedWith(c.shown)) >= 0
			})

			before := len(a.snapshot())
			a.user("again")
			a.mustWait("the answer", resultText("echo: again"))
			waitFor(t, "what the woken claude applies", 10*time.Second, func() bool {
				return eventAt(a.snapshot(), before, appliedWith(c.woken)) >= 0
			})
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
			if m, _ := readMetaFor(r, "w", "t"); !c.kept(m) || len(m.PickedFrom) != 0 {
				t.Errorf("meta %+v", m)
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

	a.send(modelCtl("p-1", "haiku"))
	a.send(modelCtl("p-2", "sonnet"))
	a.send(effortCtl("p-3", "low"))
	a.send(effortCtl("p-4", nil)) // no pick
	a.mustWait("no pick", settingsChanged("effort", ""))
	a.user("again")
	a.mustWait("the answer", resultText("echo: again"))

	if r.relayAsked(`"haiku"`) != 0 || r.relayAsked(`"set_model"`, `"sonnet"`) != 1 ||
		r.relayAsked(`"effortLevel":"low"`) != 0 || r.relayAsked(`"effortLevel":null`) != 1 {
		t.Errorf("asked %v", r.relayAsks())
	}
	// The model it had, then set_model; no effort at all.
	args := lastArgs(t, argsFile)
	if !strings.Contains(args, "--model\nopus") || strings.Contains(args, "--effort") {
		t.Errorf("args:\n%s", args)
	}
	if m, _ := readMetaFor(r, "w", "t"); m.Model != "sonnet" || m.Effort != "" || len(m.PickedFrom) != 0 {
		t.Errorf("meta %+v", m)
	}

	// No pick of a model, the account's default, is kept like any other.
	r.turnThenSleep(a, "once more")
	a.send(modelCtl("p-5", "default"))
	a.mustWait("default", settingsChanged("model", "default"))
	a.user("third")
	a.mustWait("the answer", resultText("echo: third"))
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
			a.send(modelCtl("p-1", "no-such-model"))
			b.mustWait("the pick", settingsChanged("model", "no-such-model"))
			from := map[*attached]int{a: len(a.snapshot()), b: len(b.snapshot())}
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
				// Claude was waited for: the message is answered after it said no.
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
	a.send(ultracodeCtl("p-1", true))
	a.mustWait("shown", appliedWith(map[string]any{"ultracode": true}))
	from := len(a.snapshot())
	a.user("again")
	a.mustWait("the answer", resultText("echo: again"))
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

	// A pick made asleep, stopped before any wake: asked for as it starts,
	// before any message.
	b := r.attach("B")
	b.mustWait("live", isType("relay:live"))
	r.turnThenSleep(b, "again")
	b.send(modelCtl("p-4", "sonnet"))
	b.mustWait("model", settingsChanged("model", "sonnet"))
	restart("--resume", sid)
	if args := lastArgs(t, argsFile); !strings.Contains(args, "--model\nhaiku") {
		t.Errorf("args:\n%s", args)
	}
	waitFor(t, "set_model", 10*time.Second, func() bool { return r.relayAsked(`"set_model"`, `"sonnet"`) == 1 })
	waitFor(t, "taken", 10*time.Second, func() bool {
		m, _ := readMetaFor(r, "w", "t")
		return m != nil && m.Model == "sonnet" && len(m.PickedFrom) == 0
	})

	// Another session in the same place starts with what it is given.
	restart()
	if args := lastArgs(t, argsFile); !strings.Contains(args, "--model\nopus") || strings.Contains(args, "--effort") {
		t.Errorf("a new session's args:\n%s", args)
	}
}
