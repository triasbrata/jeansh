//go:build !windows

package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

const limitLine = limitDue + relayNote

// limitClock is a relay with no claude and a clock of the test's own.
type limitClock struct {
	*server
	t   *testing.T
	now time.Time
}

func newLimitClock(t *testing.T) *limitClock {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("JEANSH_AGENT_LIMIT_DELAY", "0")
	resetHostIdleCache()
	t.Cleanup(resetHostIdleCache)
	c := &limitClock{t: t, now: time.Unix(1_800_000_000, 0)}
	c.server = &server{dir: t.TempDir(), meta: &meta{SessionID: "5e55e55e-0000-4000-8000-000000000001"}, maxLog: defaultLogMax,
		state: "running", childAlive: true, pending: map[string]bool{}, dbAsks: map[string]bool{},
		clock: func() time.Time { return c.now }}
	if err := c.openLog(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.logF.Close() })
	return c
}

func (c *limitClock) feed(v map[string]any) {
	b, _ := json.Marshal(v)
	var p evProbe
	if err := json.Unmarshal(b, &p); err != nil {
		c.t.Fatal(err)
	}
	c.mu.Lock()
	c.limitSeenLocked(b, &p)
	c.mu.Unlock()
}

// refuse is a turn the limit cuts off, resetting after in (0: none is named).
func (c *limitClock) refuse(in time.Duration) {
	info := map[string]any{"status": "rejected", "rateLimitType": "five_hour"}
	if in != 0 {
		info["resetsAt"] = c.now.Add(in).Unix()
	}
	c.feed(map[string]any{"type": "rate_limit_event", "rate_limit_info": info})
	c.feed(map[string]any{"type": "assistant", "error": "rate_limit",
		"api_error_params": map[string]any{"rate_limit_info": info},
		"message":          map[string]any{"model": "<synthetic>"}})
	c.feed(map[string]any{"type": "result", "is_error": true, "api_error": "usage_limit_reached", "api_error_status": 429})
}

func (c *limitClock) answer() {
	c.feed(map[string]any{"type": "assistant", "message": map[string]any{"model": "claude-x"}})
	c.feed(map[string]any{"type": "result"})
}

// tick lets after pass and says whether the relay gave claude the line.
func (c *limitClock) tick(after time.Duration) bool {
	c.now = c.now.Add(after)
	c.mu.Lock()
	defer c.mu.Unlock()
	l := c.limitTickLocked()
	if l != nil {
		c.turnActive = false // the turn it began is the test's to end
	}
	return l != nil
}

func (c *limitClock) is(want string) {
	c.t.Helper()
	if got := c.limitStateLocked(); got != want {
		c.t.Errorf("state %q, want %q (%+v)", got, want, c.limit)
	}
}

func (c *limitClock) kept() bool {
	_, err := os.Stat(filepath.Join(c.dir, limitFile))
	return err == nil
}

func TestLimitGoesOnAtTheReset(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	c.is("waiting")
	if !c.kept() {
		t.Error("nothing kept for a restart")
	}
	if c.tick(0) || c.tick(time.Hour-time.Second) {
		t.Error("gone on before the reset")
	}
	if !c.tick(time.Second) {
		t.Fatal("not gone on at the reset")
	}
	c.is("")
	if c.tick(time.Hour) {
		t.Error("gone on twice")
	}
}

// Still limited: the new reset is waited for, three times at most without a
// turn that finished, which starts the count over.
func TestLimitStillReachedAndThreeTries(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	for try := 1; try <= limitTries; try++ {
		if !c.tick(time.Hour) {
			t.Fatalf("try %d not made", try)
		}
		c.refuse(time.Hour)
		if c.limit.Tries != try {
			t.Errorf("tries %d after %d", c.limit.Tries, try)
		}
	}
	c.is("tries")
	if c.tick(2 * time.Hour) {
		t.Error("a fourth try")
	}
	c.answer()
	c.is("")
	if c.limit.Tries != 0 || c.kept() {
		t.Errorf("a finished turn leaves %+v", c.limit)
	}
}

func TestLimitResetAlreadyPast(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(-time.Hour)
	if c.tick(limitAgain - time.Second) {
		t.Error("gone on at once on a stale reset")
	}
	if !c.tick(time.Second) {
		t.Error("never gone on")
	}
}

func TestLimitHeldByAnAskAndATurn(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Minute)
	c.pending["a"] = true
	if c.tick(time.Hour) || len(c.pending) != 1 {
		t.Error("gone on past a question")
	}
	delete(c.pending, "a")
	c.turnActive = true
	if c.tick(0) {
		t.Error("gone on into a turn")
	}
	c.turnActive, c.state = false, "exited"
	if c.tick(0) {
		t.Error("gone on with claude exited")
	}
	c.state = "running"
	if !c.tick(0) {
		t.Error("not gone on once free")
	}
}

func TestLimitWhatIsNotOne(t *testing.T) {
	rejected := map[string]any{"type": "rate_limit_event",
		"rate_limit_info": map[string]any{"status": "rejected", "rateLimitType": "five_hour", "resetsAt": 1_800_000_100}}
	for name, lines := range map[string][]map[string]any{
		// The turn finished well: nothing was cut off.
		"after a good turn": {rejected, {"type": "result"}},
		"a sub-agent's": {
			{"type": "assistant", "error": "rate_limit", "parent_tool_use_id": "toolu_1"},
			{"type": "result", "parent_tool_use_id": "toolu_1", "is_error": true, "api_error": "usage_limit_reached"},
		},
		"a busy server's 429": {
			{"type": "rate_limit_event", "rate_limit_info": map[string]any{"status": "rejected"}},
			{"type": "result", "is_error": true, "api_error_status": 429},
		},
		"another error": {rejected, {"type": "result", "is_error": true, "api_error": "overloaded", "api_error_status": 429}},
	} {
		c := newLimitClock(t)
		for _, l := range lines {
			c.feed(l)
		}
		if c.limit.Waiting {
			t.Errorf("%s: held %+v", name, c.limit)
		}
	}
	// A claude with no api_error: the event that named the window says it.
	c := newLimitClock(t)
	c.feed(rejected)
	c.feed(map[string]any{"type": "result", "is_error": true, "api_error_status": 429})
	c.is("waiting")
	if c.limit.Reset != 1_800_000_100_000 {
		t.Errorf("reset %d", c.limit.Reset)
	}
}

// An answer drops it; a command claude Code answers itself does not.
func TestLimitOnlyAnAnswerDropsIt(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	c.feed(map[string]any{"type": "assistant", "message": map[string]any{"model": "<synthetic>"}})
	c.feed(map[string]any{"type": "result"})
	c.is("waiting")
	c.answer()
	c.is("")
}

func TestLimitMoreThanADayAway(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(25 * time.Hour)
	c.is("far")
	if c.tick(26 * time.Hour) {
		t.Error("gone on unasked")
	}
	c = newLimitClock(t)
	c.refuse(25 * time.Hour)
	c.limitInput(nil, "on")
	c.is("waiting")
	// Refused again for the same reset: the word given for it stands.
	c.refuse(25 * time.Hour)
	c.is("waiting")
	if !c.tick(25 * time.Hour) {
		t.Error("asked for and not gone on")
	}
}

func TestLimitSurvivesARestart(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	c.tick(time.Hour)
	c.refuse(time.Hour)
	after := newLimitClock(t)
	after.dir = c.dir
	after.now = c.now
	after.loadLimit()
	after.is("waiting")
	if after.limit.Tries != 1 || !after.tick(time.Hour) {
		t.Errorf("after a restart: %+v", after.limit)
	}
	c.refuse(time.Hour)
	other := newLimitClock(t)
	other.dir, other.meta.SessionID = c.dir, "another"
	other.loadLimit()
	other.is("")
	if other.kept() {
		t.Error("another session's is kept")
	}
}

func TestLimitHostSetting(t *testing.T) {
	c := newLimitClock(t)
	if code := cmdLimit([]string{"--default", "off"}); code != 0 {
		t.Fatal(code)
	}
	c.refuse(time.Hour)
	c.is("off")
	// It stays to see the reset go by, so that the switch cannot start it late.
	if !c.owesLocked() {
		t.Error("a sleeping relay would go before the reset")
	}
	if c.tick(2 * time.Hour) {
		t.Error("gone on while off")
	}
	// The reset went by while it was off: turning the host on starts nothing.
	if c.owesLocked() {
		t.Error("still held after the reset")
	}
	cmdLimit([]string{"--default", "on"})
	c.is("passed")
	if c.tick(time.Hour) {
		t.Error("old work started by the host's switch")
	}
	// The agent's own says so: it goes on.
	c.limitInput(nil, "on")
	if !c.tick(0) {
		t.Error("not gone on when asked")
	}
	cmdLimit([]string{"--default", "off"})
	c.limitInput(nil, "on") // the agent's own wins over the host's
	c.refuse(time.Hour)
	c.is("waiting")
	if c.meta.LimitContinue != "on" {
		t.Errorf("own %q", c.meta.LimitContinue)
	}
}

// A short random wait after the reset: agents of one host do not start together.
func TestLimitDelayIsRandom(t *testing.T) {
	t.Setenv("JEANSH_AGENT_LIMIT_DELAY", "")
	seen := map[time.Duration]bool{}
	for range 100 {
		d := limitDelay()
		if d < 5*time.Second || d >= time.Minute {
			t.Fatalf("delay %v", d)
		}
		seen[d] = true
	}
	if len(seen) < 2 {
		t.Error("always the same")
	}
}

func TestLimitLineIsTheRelaysOwn(t *testing.T) {
	if !relaySaid(limitLine) {
		t.Error("the prompt history would take it for the user's")
	}
}

// ---- with a relay and a fake claude -------------------------------------------

func limitRig(t *testing.T) *rig { return newRig(t, "JEANSH_AGENT_LIMIT_DELAY=0") }

func limitIs(state, why string) func(env) bool {
	return func(e env) bool {
		w, _ := e.Ev["why"].(string)
		return e.typ() == "relay:limit" && e.Ev["state"] == state && w == why
	}
}

func (a *attached) limit(action string) {
	a.send(map[string]any{"type": "jeansh_limit", "action": action})
}

func (a *attached) nth(n int, what string, pred func(env) bool) {
	a.t.Helper()
	waitFor(a.t, what, 30*time.Second, func() bool { return a.count(pred) >= n })
}

func (r *rig) limitListed() (state string, at float64) {
	out, _ := r.run(nil, "list")
	var l struct {
		Agents []struct {
			Limit   string
			LimitAt float64 `json:"limit_at"`
		}
	}
	json.Unmarshal([]byte(out), &l)
	if len(l.Agents) != 1 {
		return "", 0
	}
	return l.Agents[0].Limit, l.Agents[0].LimitAt
}

// The whole road, a sleeping agent woken for it.
func TestLimitWakesASleepingAgent(t *testing.T) {
	r := limitRig(t)
	r.start("w", "t")
	a := r.attach("A")
	if e := a.mustWait("attached", relayIs("attached")); e.Ev["limit"] != true {
		t.Errorf("attached says %v", e.Ev["limit"])
	}
	a.user("LIMIT 4")
	at := a.mustWait("waiting", limitIs("waiting", ""))
	if at.Ev["window"] != "five_hour" || at.Ev["at"] == nil || at.Ev["reset"] == nil {
		t.Errorf("waiting says %v", at.Ev)
	}
	waitFor(t, "list to say it", 5*time.Second, func() bool {
		st, when := r.limitListed()
		return st == "waiting" && when == at.Ev["at"]
	})
	if _, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != exitBusy {
		t.Errorf("stop --if-idle took it: %d", code)
	}
	r.run(nil, "sleep", "--ws", "w", "--tab", "t")
	a.mustWait("asleep", relayIs("sleeping"))
	a.mustWait("gone on", resultText("echo: "+limitLine))
	a.mustWait("said", limitIs("none", "continued"))
	if got := a.told(); len(got) != 1 || got[0] != limitLine {
		t.Errorf("told %q", got)
	}
}

func TestLimitSurvivesAStoppedRelay(t *testing.T) {
	r := limitRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.user("LIMIT 4")
	a.mustWait("waiting", limitIs("waiting", ""))
	termDaemon(r.agentDir("w", "t"), r.meta().Pid)
	waitFor(t, "the relay to go", 20*time.Second, func() bool { return !agentRunning(r.agentDir("w", "t")) })
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	b.mustWait("gone on", resultText("echo: "+limitLine))
}

// Answered first, stopped, and the agent stopped: nothing is sent.
func TestLimitDropped(t *testing.T) {
	r := limitRig(t)
	r.start("w", "t")
	a := r.attach("A")
	file := filepath.Join(r.agentDir("w", "t"), limitFile)
	gone := func() {
		t.Helper()
		waitFor(t, "limit.json gone", 5*time.Second, func() bool { _, err := os.Stat(file); return os.IsNotExist(err) })
	}
	a.user("LIMIT 60")
	a.nth(1, "waiting", limitIs("waiting", ""))
	a.user("SAY here I am")
	a.mustWait("answered", limitIs("none", "answered"))
	gone()
	a.user("LIMIT 60")
	a.nth(2, "waiting", limitIs("waiting", ""))
	a.send(map[string]any{"type": "control_request", "request_id": "s1", "request": map[string]any{"subtype": "interrupt"}})
	a.mustWait("stopped", limitIs("none", "stopped"))
	gone()
	a.user("LIMIT 60")
	a.nth(3, "waiting", limitIs("waiting", ""))
	r.run(nil, "stop", "--ws", "w", "--tab", "t")
	gone()
	if got := a.told(); len(got) != 0 {
		t.Errorf("told %q", got)
	}
}

// Every device sees what one chooses, one that comes later too.
func TestLimitTwoDevices(t *testing.T) {
	r := limitRig(t)
	r.start("w", "t")
	a, b := r.attach("A"), r.attach("B")
	a.mustWait("attached", relayIs("live"))
	b.mustWait("attached", relayIs("live"))
	a.user("LIMIT 60")
	a.nth(1, "waiting", limitIs("waiting", ""))
	b.limit("off")
	a.mustWait("off for both", limitIs("held", "off"))
	b.mustWait("off for both", limitIs("held", "off"))
	c := r.attach("C")
	c.mustWait("off for a late one", limitIs("held", "off"))
	a.limit("on")
	b.nth(2, "on again", limitIs("waiting", ""))
	a.limit("now")
	b.mustWait("sent", resultText("echo: "+limitLine))
	a.limit("now")
	a.mustWait("nothing to send", relayIs("rejected"))
}

func TestLimitNoResetTime(t *testing.T) {
	r := limitRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("LIMIT none")
	a.mustWait("held", limitIs("held", "no_reset"))
	time.Sleep(500 * time.Millisecond)
	if got := a.told(); len(got) != 0 {
		t.Errorf("guessed a reset: told %q", got)
	}
	a.limit("now")
	a.mustWait("continued by hand", resultText("echo: "+limitLine))
}

// A relay from before this takes no choice and promises nothing.
func TestLimitOldRelay(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	r.start("w", "t")
	a := r.attach("A")
	if e := a.mustWait("attached", relayIs("attached")); e.Ev["limit"] != false {
		t.Errorf("attached says %v", e.Ev["limit"])
	}
	a.user("LIMIT 1")
	a.limit("off")
	a.mustWait("refused", relayIs("rejected"))
	if n := a.count(relayIs("limit")); n != 0 {
		t.Errorf("%d limit events", n)
	}
}
