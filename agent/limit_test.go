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

// askedLine is what "now" gives: the app says it was not by itself.
const askedLine = limitAsked + relayNote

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
	c.turnActive, c.dbAsks["d"] = false, true
	if c.tick(0) {
		t.Error("gone on past a database question")
	}
	delete(c.dbAsks, "d")
	c.state = "sleeping" // and claude is still on its way down
	if c.tick(0) || c.state != "sleeping" {
		t.Errorf("woken under a claude still alive: %s", c.state)
	}
	c.childAlive, c.queue = false, [][]byte{[]byte("{}")}
	if c.tick(0) || c.state != "sleeping" || len(c.queue) != 1 {
		t.Errorf("put beside a waiting message: %s, %d waiting", c.state, len(c.queue))
	}
	c.childAlive, c.queue = true, nil
	c.state = "exited"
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
	for _, line := range []string{limitLine, askedLine} {
		if !relaySaid(line) {
			t.Errorf("the prompt history would take it for the user's: %q", line)
		}
	}
	// Without the note they are a person's own words.
	for _, line := range []string{limitDue, limitAsked} {
		if relaySaid(line) {
			t.Errorf("typed by the user, taken for the relay's: %q", line)
		}
	}
}

// While claude wakes for the line, and in any tick before it has it, a Stop,
// "off" and the user's own message all still hold it back.
func TestLimitTakenBackWhileWaking(t *testing.T) {
	dev := func() *client { return &client{label: "A", q: make(chan []byte, 16)} }
	said := func(c *limitClock) {
		c.userInput(dev(), []byte(`{"type":"user","message":{"role":"user","content":"no, this instead"}}`))
	}
	for name, tc := range map[string]struct {
		byHand  bool // "now" woke it, not the reset
		do      func(*limitClock)
		waiting int // what is queued for claude after it
	}{
		"nothing yet": {do: func(*limitClock) {}},
		"stop":        {do: func(c *limitClock) { c.interrupt(dev(), "s1", false, "") }},
		"off":         {do: func(c *limitClock) { c.limitInput(dev(), "off") }},
		"host off":    {do: func(*limitClock) { cmdLimit([]string{"--default", "off"}) }},
		"the user":    {do: said, waiting: 1},
		"now, off":    {byHand: true, do: func(c *limitClock) { c.limitInput(dev(), "off") }},
		"now, user":   {byHand: true, do: said, waiting: 1},
	} {
		t.Run(name, func(t *testing.T) {
			c := newLimitClock(t)
			c.refuse(time.Hour)
			c.state, c.childAlive = "waking", true
			after := time.Hour
			if tc.byHand {
				after, c.limit.ByHand = 0, true
			}
			if c.tick(after) || len(c.queue) != 0 {
				t.Fatalf("queued for a claude that is waking: %q", c.queue)
			}
			tc.do(c)
			if len(c.queue) != tc.waiting {
				t.Errorf("%d waiting: %q", len(c.queue), c.queue)
			}
			c.state, c.queue, c.turnActive = "running", nil, false
			if sent := c.tick(time.Second); sent != (name == "nothing yet") {
				t.Errorf("sent once running: %v", sent)
			}
		})
	}
}

// A message before the reset is no reason to drop it: only an answer is.
func TestLimitMessageBeforeTheReset(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	c.state = "waking"
	c.userInput(&client{label: "A"}, []byte(`{"type":"user","message":{"role":"user","content":"/cost"}}`))
	c.is("waiting")
}

// claude's own wakeup, held by the relay and due in the same tick: one message.
func TestLimitOneMessageWithAWakeup(t *testing.T) {
	for _, state := range []string{"waking", "running"} {
		c := newLimitClock(t)
		c.now = time.Now()
		c.refuse(time.Hour)
		c.limit.Due = c.now.UnixMilli() - 5
		c.held = &heldWakeup{Due: c.now.UnixMilli() - 5, Prompt: "check the build"}
		c.state = state
		c.mu.Lock()
		c.wakeupSyncLocked()
		l := c.limitTickLocked()
		c.mu.Unlock()
		n := len(c.queue)
		if state == "running" {
			n = 1 // the wakeup's line, returned to be written
		}
		if n != 1 || l != nil {
			t.Errorf("%s: %d waiting, limit line %s", state, len(c.queue), l)
		}
	}
}

// The Stop came first and the refusal was on its way: the Stop stands. A Send
// now is no Stop.
func TestLimitStopBeforeTheRefusal(t *testing.T) {
	for _, sendNow := range []bool{false, true} {
		c := newLimitClock(t)
		c.turnActive, c.stdinClosed = true, true
		c.interrupt(&client{label: "A"}, "s1", sendNow, "")
		c.refuse(time.Hour)
		c.turnActive = false
		if sendNow {
			c.is("waiting")
		} else {
			c.is("")
			if c.tick(2*time.Hour) || c.kept() {
				t.Error("the Stop was forgotten")
			}
		}
		c.mu.Lock()
		c.endInterruptLocked()
		c.mu.Unlock()
	}
}

// Taken up by a new relay: overdue by less than a day it goes on after a new
// random part, longer than that it waits for the user.
func TestLimitLoadedLate(t *testing.T) {
	for _, late := range []time.Duration{23 * time.Hour, 25 * time.Hour} {
		c := newLimitClock(t)
		c.refuse(time.Hour)
		after := newLimitClock(t)
		t.Setenv("JEANSH_AGENT_LIMIT_DELAY", "1m")
		after.dir, after.now = c.dir, c.now.Add(time.Hour+late)
		after.loadLimit()
		if late > limitFar {
			if after.tick(0) || after.tick(time.Minute) {
				t.Error("a day old, and sent unasked")
			}
			after.is("passed")
			after.limitInput(nil, "on")
			if !after.tick(0) {
				t.Error("asked for, and not gone on")
			}
			continue
		}
		after.is("waiting")
		if wait := after.limit.Due - after.now.UnixMilli(); wait < 5000 || wait >= 60000 {
			t.Errorf("new delay %d ms", wait)
		}
		if after.tick(0) {
			t.Error("gone on before the user could type")
		}
		sent := 0
		for range 61 {
			if after.tick(time.Second) {
				sent++
			}
		}
		if sent != 1 {
			t.Errorf("sent %d times", sent)
		}
	}
}

// The machine slept past the reset: the agents of the host do not all go at once.
func TestLimitAfterASleep(t *testing.T) {
	c := newLimitClock(t)
	t.Setenv("JEANSH_AGENT_LIMIT_DELAY", "1m")
	c.refuse(time.Hour)
	c.tick(0)
	if c.tick(3 * time.Hour) {
		t.Fatal("sent in the first tick after the sleep")
	}
	if wait := c.limit.Due - c.now.UnixMilli(); wait < 5000 || wait >= 60000 {
		t.Errorf("new delay %d ms", wait)
	}
	sent := 0
	for range 61 {
		if c.tick(time.Second) {
			sent++
		}
	}
	if sent != 1 {
		t.Errorf("sent %d times", sent)
	}
}

// The relay lived through a sleep of days: as a day-old one read from disk, it
// waits for the user, also when "continue when it resets" was said before.
func TestLimitSleptForDays(t *testing.T) {
	for _, asked := range []bool{false, true} {
		c := newLimitClock(t)
		if asked {
			c.refuse(25 * time.Hour)
			c.limitInput(nil, "on")
		} else {
			c.refuse(time.Hour)
		}
		c.tick(0)
		if c.tick(4*24*time.Hour) || c.tick(2*time.Minute) {
			t.Errorf("asked %v: sent days late, unasked", asked)
		}
		c.is("passed")
		c.limitInput(nil, "on")
		if !c.tick(time.Second) {
			t.Errorf("asked %v: asked for again, and not gone on", asked)
		}
	}
}

// A busy server's 429 after a limit that has reset is not that limit again,
// nor is its reset read for a refusal that names none.
func TestLimitBusyAfterALimit(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	c.tick(time.Hour)
	c.feed(map[string]any{"type": "assistant", "error": "rate_limit", "message": map[string]any{"model": "<synthetic>"}})
	c.feed(map[string]any{"type": "result", "is_error": true, "api_error_status": 429})
	c.is("")
	c.feed(map[string]any{"type": "result", "is_error": true, "api_error": "usage_limit_reached"})
	c.is("no_reset")
}

// What was cut off belongs to its conversation.
func TestLimitSessionChange(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(time.Hour)
	c.onClaudeLine([]byte(`{"type":"system","subtype":"init","session_id":"5e55e55e-0000-4000-8000-000000000002"}`))
	c.is("")
	if c.kept() {
		t.Error("kept for a restart")
	}
}

// A stop that fails must not leave the record for the next relay.
func TestLimitForgottenBeforeTheStop(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	dir := t.TempDir() // no meta: the stop cannot be made
	file := filepath.Join(dir, limitFile)
	os.WriteFile(file, []byte("{}"), 0o600)
	if _, err := endAgent(dir); err == nil {
		t.Fatal("stopped with no meta")
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Error("limit.json left")
	}
}

// The host's switch never fails towards "on".
func TestLimitHostFile(t *testing.T) {
	newLimitClock(t) // its HOME
	path := hostConfigPath()
	os.MkdirAll(filepath.Dir(path), 0o700)
	write := func(v string) {
		os.WriteFile(path, []byte(v), 0o600)
		resetHostIdleCache()
	}
	if !hostLimitOn() {
		t.Error("off with no file")
	}
	for v, on := range map[string]bool{
		`{}`:                               true,
		`{"idle":"5m"}`:                    true,
		`{"continue_after_limit":true}`:    true,
		`{"continue_after_limit":"on"}`:    true,
		`{"continue_after_limit":false}`:   false,
		`{"continue_after_limit":"off"}`:   false,
		`{"continue_after_limit":"false"}`: false,
		`{"continue_after_limit":0}`:       false,
		`{"continue_after_limit":null}`:    false,
		`{"continue_after_limit":"off"`:    false,
		`[]`:                               false,
		`null`:                             false,
		``:                                 false,
	} {
		write(v)
		if hostLimitOn() != on {
			t.Errorf("%s: on = %v", v, !on)
		}
	}
	write(`{"idle":"5m","continue_after_limit":false}`)
	if got := hostIdle(); got != 5*time.Minute {
		t.Errorf("idle beside a bool: %v", got)
	}
	// Another setting written into the file does not turn it on.
	for _, v := range []string{`{"continue_after_limit":false}`, `{"continue_after_limit":`} {
		write(v)
		if err := writeHostIdle("10m"); err != nil {
			t.Fatal(err)
		}
		if hostLimitOn() || hostIdle() != 10*time.Minute {
			t.Errorf("%s: on %v idle %v after writing idle", v, hostLimitOn(), hostIdle())
		}
	}
	cmdLimit([]string{"--default", "on"})
	if !hostLimitOn() {
		t.Error("cannot be turned on again")
	}
	os.Remove(path)
	os.Mkdir(path, 0o700) // there, and not to be read
	resetHostIdleCache()
	if hostLimitOn() {
		t.Error("on with a file that cannot be read")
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
	// The log does not end on a wait.
	a.mustWait("said on the way out", limitIs("none", ""))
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
	// A refusal that lands during the attach is told twice.
	a.mustWait("attached", relayIs("live"))
	file := filepath.Join(r.agentDir("w", "t"), limitFile)
	gone := func() {
		t.Helper()
		waitFor(t, "limit.json gone", 5*time.Second, func() bool { _, err := os.Stat(file); return os.IsNotExist(err) })
	}
	a.user("LIMIT 60")
	a.nth(1, "waiting", limitIs("waiting", ""))
	a.user("SAY here I am")
	a.mustWait("queued", relayIs("outbox"))
	a.send(map[string]any{"type": "jeansh_outbox_send_now"})
	a.mustWait("answered", resultText("here I am"))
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
	b.mustWait("sent", resultText("echo: "+askedLine))
	a.limit("now")
	a.mustWait("nothing to send", relayIs("rejected"))
}

func TestLimitNoResetTime(t *testing.T) {
	r := limitRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("LIMIT none")
	a.mustWait("held", limitIs("held", "no_reset"))
	a.limit("now")
	a.mustWait("continued by hand", resultText("echo: "+askedLine))
	// A guessed reset would have sent its own, and left nothing for "now".
	if got := a.told(); len(got) != 1 || a.count(relayIs("rejected")) != 0 {
		t.Errorf("told %q", got)
	}
}

func TestLimitNoResetNeverGuesses(t *testing.T) {
	c := newLimitClock(t)
	c.refuse(0)
	c.is("no_reset")
	if c.tick(0) || c.tick(30*24*time.Hour) {
		t.Error("gone on with no reset time")
	}
}

// The agent's own "off" is read back by the next relay.
func TestLimitOffSurvivesARestart(t *testing.T) {
	r := limitRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.limit("off")
	waitFor(t, "off in meta", 10*time.Second, func() bool { return r.meta().LimitContinue == "off" })
	termDaemon(r.agentDir("w", "t"), r.meta().Pid)
	waitFor(t, "the relay to go", 20*time.Second, func() bool { return !agentRunning(r.agentDir("w", "t")) })
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	b.user("LIMIT 1")
	b.mustWait("held", limitIs("held", "off"))
}

// A claude that takes a while to come up: it is given the line only once it
// runs, and not at all after a Stop meanwhile.
func TestLimitSlowWake(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "claude"), []byte("#!/bin/sh\ncase \"$*\" in *--resume*) sleep 2;; esac\n"+
		"exec '"+filepath.Join(fakeDir, "claude")+"' \"$@\"\n"), 0o755)
	r := newRig(t, "PATH="+dir+":/usr/bin:/bin")
	r.start("w", "t")
	a := r.attach("A")
	// A refusal that lands during the attach is told twice.
	a.mustWait("attached", relayIs("live"))
	asleep := func(n int) {
		a.user("LIMIT 3600")
		a.nth(n, "waiting", limitIs("waiting", ""))
		r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		a.nth(n, "asleep", relayIs("sleeping"))
		a.limit("now")
		a.nth(n, "waking", relayIs("waking"))
		if got := a.told(); len(got) != n-1 {
			t.Errorf("told before claude is up: %q", got)
		}
	}
	asleep(1)
	a.nth(1, "gone on", resultText("echo: "+askedLine))
	asleep(2)
	a.send(map[string]any{"type": "control_request", "request_id": "s1", "request": map[string]any{"subtype": "interrupt"}})
	a.mustWait("stopped", limitIs("none", "stopped"))
	a.nth(3, "up again", relayIs("started"))
	a.user("SAY after that")
	a.mustWait("answered", resultText("after that"))
	if got := a.told(); len(got) != 1 {
		t.Errorf("told %q", got)
	}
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
