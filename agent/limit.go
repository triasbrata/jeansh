package main

import (
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// The plan's usage limit (#1270): a turn that ended because of it is kept on
// the host, and once the limit has reset the relay says so to claude, which
// goes on where it stopped. It is kept apart from a held wakeup of claude's
// own (jobs_relay.go): neither replaces the other.
//
// Measured on Claude Code 2.1.358 against a stub API, with no account: a
// refused turn gives a `rate_limit_event` with status "rejected", an assistant
// line with error "rate_limit" and api_error_params.rate_limit_info, and a
// `result` with is_error and api_error "usage_limit_reached". `resetsAt` is in
// seconds and can be missing. Under stream-json claude neither waits nor goes
// on by itself, whatever `autoContinueAtUsageLimit` says.
//
// The line is never queued for a claude that is not running: a sleeping one is
// woken first and given it once it runs, so a Stop, "off" or the user's own
// message can still take it back while it wakes.

const (
	limitFile = "limit.json"
	// limitDue is the line claude is given, with relayNote; the app tells the
	// message by it (relayRows).
	limitDue = "[jeansh] the usage limit has reset. Go on where you stopped."
	// limitAsked is the line a device's "now" gives: nothing says the limit has
	// reset, and the app says it was not by itself.
	limitAsked = "[jeansh] continue after the usage limit. Go on where you stopped."
	// limitTries is how often in a row it goes on with no turn finished.
	limitTries = 3
	// limitFar: a reset further off than this, or longer past than this, is
	// not gone on with unasked.
	limitFar = 24 * time.Hour
	// limitAway between two looks is more than a tick: the machine slept.
	limitAway = 10 * time.Second
	// limitAgain is the wait after a reset time that is already past.
	limitAgain = time.Minute
)

// limitDelay is how long after the reset the line goes, a random part so the
// agents of one host do not start together. JEANSH_AGENT_LIMIT_DELAY is the
// most of it.
func limitDelay() time.Duration {
	most := time.Minute
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_LIMIT_DELAY")); err == nil && d >= 0 {
		most = d
	}
	least := most / 12
	if most <= least {
		return most
	}
	return least + rand.N(most-least)
}

type rateInfo struct {
	Status string  `json:"status"`
	Resets float64 `json:"resetsAt"` // unix seconds
	Window string  `json:"rateLimitType"`
}

// heldLimit is the turn the limit cut off, and the tries made since a turn
// last finished.
type heldLimit struct {
	Session string `json:"session"`
	Backend string `json:"backend,omitempty"`
	Waiting bool   `json:"waiting,omitempty"` // work is cut off
	Reset   int64  `json:"reset,omitempty"`   // unix ms, 0: none was given
	Due     int64  `json:"due,omitempty"`     // unix ms to go on
	Window  string `json:"window,omitempty"`
	Tries   int    `json:"tries,omitempty"`
	Far     bool   `json:"far,omitempty"`       // the reset was over limitFar away
	Asked   bool   `json:"confirmed,omitempty"` // a device asked for this reset
	Passed  bool   `json:"passed,omitempty"`    // too old to go on unasked
	ByHand  bool   `json:"-"`                   // "now", while claude wakes for it
}

func (s *server) timeNow() time.Time {
	if s.clock != nil {
		return s.clock()
	}
	return time.Now()
}

// limitSeenLocked reads what a line of claude's says of the limit and of the
// turn. A sub-agent's lines say nothing: it goes on through its parent.
func (s *server) limitSeenLocked(line []byte, p *evProbe) {
	if p.ParentToolUseID != "" || s.asOld {
		return
	}
	switch p.Type {
	case "rate_limit_event":
		var e struct {
			Info rateInfo `json:"rate_limit_info"`
		}
		if json.Unmarshal(line, &e) == nil {
			s.rate = e.Info
		}
	case "assistant":
		var e struct {
			Error  string `json:"error"`
			Params struct {
				Info rateInfo `json:"rate_limit_info"`
			} `json:"api_error_params"`
			Message struct {
				Model string `json:"model"`
			} `json:"message"`
		}
		json.Unmarshal(line, &e)
		switch {
		case e.Error == "rate_limit":
			s.turnRate = e.Params.Info
		case e.Error == "" && !strings.HasPrefix(e.Message.Model, "<"):
			// Claude's own words; "<synthetic>" is Claude Code's.
			s.answered = true
		}
	case "result":
		var e struct {
			IsError bool   `json:"is_error"`
			APIErr  string `json:"api_error"`
			Status  int    `json:"api_error_status"`
		}
		json.Unmarshal(line, &e)
		// A claude from before `api_error`: a 429 of a turn whose limit event
		// named the window. A busy server's 429 names none.
		cut := e.IsError && (e.APIErr == "usage_limit_reached" ||
			e.APIErr == "" && e.Status == 429 && s.rateStandsLocked() && s.rate.Window != "")
		switch {
		case cut:
			s.limitHitLocked()
		// An answer, and not a command claude Code ran itself: the limit is
		// over, and a turn has finished.
		case !e.IsError && s.answered:
			s.dropLimitLocked("answered")
		}
		s.answered, s.turnRate = false, rateInfo{}
	}
}

// rateStandsLocked: claude's last limit event says "rejected", for a reset
// that has not passed. A busy server's 429 after it is not that limit again.
func (s *server) rateStandsLocked() bool {
	return s.rate.Status == "rejected" &&
		(s.rate.Resets <= 0 || int64(s.rate.Resets) > s.timeNow().Unix())
}

func (s *server) limitHitLocked() {
	// A Stop was on its way when the turn was refused: it stands.
	if s.intr != nil && !s.intr.sendNow {
		return
	}
	info := s.turnRate
	if info.Status == "" && s.rateStandsLocked() {
		info = s.rate
	}
	now, was := s.timeNow().UnixMilli(), s.limit
	l := heldLimit{Session: s.meta.SessionID, Backend: s.backendIDLocked(), Waiting: true, Window: info.Window, Tries: was.Tries}
	if info.Resets > 0 && info.Resets < 1e11 {
		l.Reset = int64(info.Resets * 1000)
		due := l.Reset
		if due <= now {
			due = now + limitAgain.Milliseconds()
		}
		l.Due = due + limitDelay().Milliseconds()
		l.Asked = was.Asked && was.Reset == l.Reset
		l.Far = l.Reset-now > limitFar.Milliseconds() && !l.Asked
	}
	s.limit = l
	s.limitSyncedLocked("")
}

// limitOffLocked: this agent was told not to, or the host's setting says so
// and the agent has none of its own.
func (s *server) limitOffLocked() bool {
	return s.meta.LimitContinue == "off" || s.meta.LimitContinue == "" && !hostLimitOn()
}

// limitStateLocked is "" with nothing cut off, "waiting" while it will go on
// by itself at Due, else why it will not.
func (s *server) limitStateLocked() string {
	l := s.limit
	switch {
	case !l.Waiting:
		return ""
	case s.limitOffLocked():
		return "off"
	case l.Passed:
		return "passed"
	case l.Tries >= limitTries:
		return "tries"
	case l.Reset == 0:
		return "no_reset"
	case l.Far:
		return "far"
	}
	return "waiting"
}

// limitOwedLocked keeps a sleeping relay: it will go on, or it was turned off
// and the reset it must see go by (passed) has not come.
func (s *server) limitOwedLocked() bool {
	return s.limitStateLocked() == "waiting" ||
		s.limit.Waiting && !s.limit.Passed && s.limit.Due > s.timeNow().UnixMilli()
}

// limitEventLocked is the state as the devices are told it.
func (s *server) limitEventLocked(why string) map[string]any {
	ev := map[string]any{"relay": "limit", "state": "none"}
	switch st := s.limitStateLocked(); st {
	case "":
		if why != "" {
			ev["why"] = why
		}
		return ev
	case "waiting":
		ev["state"], ev["at"] = st, s.limit.Due
	default:
		ev["state"], ev["why"] = "held", st
	}
	if s.limit.Reset > 0 {
		ev["reset"] = s.limit.Reset
	}
	if s.limit.Window != "" {
		ev["window"] = s.limit.Window
	}
	return ev
}

// limitSyncedLocked tells the devices when the state has changed and keeps the
// file that brings it through a relay's restart. why is for a "none".
func (s *server) limitSyncedLocked(why string) {
	ev := s.limitEventLocked(why)
	sig := fmt.Sprintf("%v %v %v", ev["state"], ev["at"], ev["reset"])
	if ev["state"] == "held" {
		sig += fmt.Sprint(ev["why"])
	}
	if sig != s.limitSig && (s.limitSig != "" || s.limit.Waiting) {
		s.limitSig = sig
		s.emitRelayLocked(ev)
	}
	b := ""
	if s.limit.Waiting || s.limit.Tries > 0 {
		raw, _ := json.Marshal(s.limit)
		b = string(raw)
	}
	if b != s.limitSaved {
		s.limitSaved = b
		if b == "" {
			os.Remove(filepath.Join(s.dir, limitFile))
		} else {
			writeFileAtomic(filepath.Join(s.dir, limitFile), []byte(b))
		}
	}
}

// dropLimitLocked forgets the limit and the tries.
func (s *server) dropLimitLocked(why string) {
	s.limit = heldLimit{}
	s.limitSyncedLocked(why)
}

// cancelLimitForSwitchLocked cancels any armed usage-limit retry timer and
// clears backend-specific transient control state when switching backends
// (#1419 / #1421).
func (s *server) cancelLimitForSwitchLocked() {
	s.dropLimitLocked("switched")
	s.outboxInFlight = ""
	s.outboxDraining = false
	s.rate, s.turnRate, s.answered = rateInfo{}, rateInfo{}, false
	s.restartPend = nil
	for id, p := range s.picks {
		delete(s.picks, id)
		if p.done != nil {
			close(p.done)
		}
	}
	s.pickSent = map[string]string{}
	s.pickTimedOut = map[string]string{}
	s.ultraPick = ""
	s.reqs = map[string]settingReq{}
	s.readBacks = map[string]string{}
	if s.meta != nil {
		s.meta.PickedFrom = nil
	}
}

// loadLimit takes up what an earlier relay kept of this session. An overdue one
// goes on after a new random part, so that a user who started the agent to type
// can be first (a day old, the tick holds it).
func (s *server) loadLimit() {
	var l heldLimit
	b, err := readFileRetry(filepath.Join(s.dir, limitFile))
	if err != nil || json.Unmarshal(b, &l) != nil {
		return
	}
	if l.Session != s.meta.SessionID || (l.Backend != "" && l.Backend != s.backendIDLocked()) {
		os.Remove(filepath.Join(s.dir, limitFile))
		return
	}
	s.limit, s.limitSaved = l, string(b)
	now := s.timeNow().UnixMilli()
	s.limitLooked = now
	if l.Waiting && l.Due > 0 && l.Due <= now {
		s.limit.Due = now + limitDelay().Milliseconds()
	}
}

// limitStaleLocked: the reset is a day old by the wall clock.
func (s *server) limitStaleLocked() bool {
	return s.limit.Reset > 0 && s.timeNow().UnixMilli()-s.limit.Reset > limitFar.Milliseconds()
}

// limitTickLocked goes on when it is time. It returns what is to be written.
func (s *server) limitTickLocked() (write []byte) {
	now := s.timeNow().UnixMilli()
	looked := s.limitLooked
	s.limitLooked = now
	l := &s.limit
	if !l.Waiting {
		return nil
	}
	if l.Session != s.meta.SessionID || (l.Backend != "" && l.Backend != s.backendIDLocked()) {
		s.dropLimitLocked("switched")
		return nil
	}
	// Slept past the reset: every agent of the host is late at the same
	// moment, so each takes a new random part.
	if looked > 0 && now-looked > limitAway.Milliseconds() && l.Due > looked && l.Due <= now {
		l.Due = now + limitDelay().Milliseconds()
	}
	due := l.Due > 0 && now >= l.Due
	// A day after the reset nothing goes unasked, whether a new relay found it
	// on disk or this one slept past it.
	if !l.ByHand && s.limitStaleLocked() || due && s.limitOffLocked() {
		l.Passed = true
	}
	// Never into a turn that runs or past a question nobody has answered.
	if (l.ByHand || due && s.limitStateLocked() == "waiting") && s.limitFreeLocked() {
		if s.state == "running" {
			return s.limitGoLocked(!l.ByHand)
		}
		s.limitWakeLocked()
	}
	s.limitSyncedLocked("")
	return nil
}

// limitFreeLocked: claude can be given the line now, or be woken for it.
func (s *server) limitFreeLocked() bool {
	asleep := s.state == "sleeping" && !s.childAlive && len(s.queue) == 0
	return !s.stopping.Load() && !s.switching && (s.state == "running" || asleep) &&
		!s.turnActive && len(s.pending) == 0 && len(s.dbAsks) == 0
}

func (s *server) limitWakeLocked() {
	s.lastActive = time.Now()
	s.setStateLocked("waking")
	s.emitRelayLocked(map[string]any{"relay": "waking", "by": "jeansh"})
	go s.wake()
}

// limitGoLocked gives a running claude the line. It changes no mode, model or
// account: only a message goes. When the persistent outbox has queued prompts,
// it drains them sequentially (FIFO, one item per turn) instead of sending the
// generic resume prompt (#1402).
func (s *server) limitGoLocked(auto bool) []byte {
	tries, line := 0, limitAsked
	if auto {
		tries, line = s.limit.Tries+1, limitDue
	}
	s.limit = heldLimit{Session: s.meta.SessionID, Backend: s.backendIDLocked(), Tries: tries}
	s.limitSyncedLocked("continued")
	if len(s.outbox) > 0 {
		s.outboxDraining = true
		return s.deliverOutboxHeadLocked()
	}
	return s.injectLocked(line + relayNote)
}

// limitUserLocked: the user's message goes first. A line that is due, or that
// claude is being woken for, is not sent after it.
func (s *server) limitUserLocked() {
	if s.limit.ByHand || s.limitStateLocked() == "waiting" && s.timeNow().UnixMilli() >= s.limit.Due {
		s.dropLimitLocked("answered")
	}
}

// limitInput is a device's choice for this agent: "off", "on" (also "continue
// when it resets", for a reset far off) or "now".
func (s *server) limitInput(c *client, action string) {
	reject := func(why string) {
		s.sendTo(c, map[string]any{"relay": "rejected", "reason": why})
	}
	s.mu.Lock()
	var write []byte
	switch action {
	case "off":
		s.meta.LimitContinue = "off"
		s.limit.ByHand = false
	case "on":
		s.meta.LimitContinue = ""
		if !hostLimitOn() {
			s.meta.LimitContinue = "on"
		}
		if s.limit.Waiting {
			s.limit.Far, s.limit.Passed, s.limit.Asked = false, false, true
			// Asked for a day after the reset: it goes, as with "now".
			if s.limitStaleLocked() && s.limitStateLocked() == "waiting" {
				s.limit.ByHand = true
			}
		}
	case "now":
		if !s.limit.Waiting || !s.limitFreeLocked() {
			s.mu.Unlock()
			reject("there is nothing to continue now")
			return
		}
		if s.state == "running" {
			write = s.limitGoLocked(false)
		} else {
			s.limit.ByHand = true
			s.limitWakeLocked()
		}
	default:
		s.mu.Unlock()
		reject("unknown limit choice")
		return
	}
	writeMeta(s.dir, s.meta)
	s.limitSyncedLocked("")
	s.statusLocked(true)
	s.mu.Unlock()
	if write != nil {
		s.writeClaude(write)
	}
}

// cmdLimit shows or sets the host's "continue when the usage limit resets":
//
//	limit                   {"on":true}
//	limit --default on|off
func cmdLimit(args []string) int {
	fs := newFlags("limit")
	def := fs.String("default", "", "")
	if err := fs.Parse(args); err != nil || *def != "" && *def != "on" && *def != "off" {
		return fail(exitUsage, "limit: --default on|off")
	}
	if *def != "" {
		v := ""
		if *def == "off" {
			v = "off"
		}
		if err := writeHostSetting(limitSetting, v); err != nil {
			return fail(1, "limit: %v", err)
		}
	}
	return printJSON(map[string]any{"on": hostLimitOn()})
}
