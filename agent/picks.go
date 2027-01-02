package main

// A model, effort or Ultracode picked while no claude can be told, asleep or
// waking, is kept in meta and given to the one that comes next, before any
// message (#1212). Effort and Ultracode also go with the start itself. The
// model is asked with set_model once claude is up: --model takes any name, and
// only set_model says no (measured on 2.1.358).

import (
	"os"
	"strconv"
	"time"
)

var (
	pickKinds = []string{"model", "effort", "ultracode"}
	pickNames = map[string]string{"model": "model", "effort": "effort", "ultracode": "Ultracode setting"}
)

// pickWait is how long a message is held for claude's answer to a pick; a
// later answer still counts.
const pickWait = 10 * time.Second

func pickWaitDur() time.Duration {
	if d, err := time.ParseDuration(os.Getenv("JEANSH_AGENT_PICK_WAIT")); err == nil && d > 0 {
		return d
	}
	return pickWait
}

// pickAsk is a kept pick claude has been asked for and has not answered.
type pickAsk struct {
	kind, value string
	done        chan struct{}
}

func (s *server) settingLocked(kind string) string {
	switch kind {
	case "model":
		return s.meta.Model
	case "effort":
		return s.meta.Effort
	}
	return strconv.FormatBool(s.meta.Ultracode)
}

// takeSettingLocked stores a setting claude has, or is to be given, and returns
// the event that says so.
func (s *server) takeSettingLocked(kind, value string) map[string]any {
	ev := map[string]any{"relay": "settings_changed"}
	switch kind {
	case "permission_mode":
		s.meta.PermMode = value
		ev["permission_mode"] = value
	case "model":
		s.meta.Model = value
		ev["model"] = value
	case "effort":
		s.meta.Effort = value
		ev["effort"] = value
		// Another level turns Ultracode off: a wake or a restart before the
		// read-back must not turn it on again.
		s.meta.Ultracode = false
	case "ultracode":
		s.meta.Ultracode = value == "true"
		ev["ultracode"] = s.meta.Ultracode
	}
	s.meta.syncActiveBackendState()
	return ev
}

// keepPickLocked takes a pick for the next claude and tells every device.
// It reports whether the pick changed the stored value.
func (s *server) keepPickLocked(req settingReq) bool {
	had := s.settingLocked(req.kind)
	if req.value == had {
		return false
	}
	if s.meta.PickedFrom == nil {
		s.meta.PickedFrom = map[string]string{}
	}
	// What claude last took, to go back to if it refuses this one.
	if _, kept := s.meta.PickedFrom[req.kind]; !kept {
		s.meta.PickedFrom[req.kind] = had
	}
	ev := s.takeSettingLocked(req.kind, req.value)
	delete(s.pickTimedOut, req.kind)
	if req.kind == "effort" {
		delete(s.meta.PickedFrom, "ultracode")
	}
	ev["by"] = req.by
	writeMeta(s.dir, s.meta)
	s.emitRelayLocked(ev)
	s.showPickLocked(req.kind)
	return true
}

// showPickLocked says what the next claude is to apply, as far as is known, so
// that no device goes on showing what the claude that is gone applied.
func (s *server) showPickLocked(kind string) {
	if s.info.Applied == nil {
		return
	}
	a := *s.info.Applied
	a.Ultracode = s.meta.Ultracode
	if kind != "ultracode" {
		a.Effort = s.meta.Effort
	}
	if kind == "model" { // the other model's own effort is not known here
		a.Model, a.Recommended = "", ""
	}
	s.info.Applied = &a
	s.emitRelayLocked(appliedEvent(a, ""))
	s.saveInfoLocked()
}

// nextPickLocked is the request for the next kept pick this claude has not been
// asked for, with empty line when there is none.
func (s *server) nextPickLocked() (kind, value string, line []byte, answered <-chan struct{}, noWait bool) {
	if !s.childAlive {
		return "", "", nil, nil, false
	}
	for _, kind := range pickKinds {
		if _, kept := s.meta.PickedFrom[kind]; !kept {
			continue
		}
		value := s.settingLocked(kind)
		if sent, asked := s.pickSent[kind]; asked && sent == value {
			continue
		}
		s.pickSent[kind] = value
		timed, wasTimed := s.pickTimedOut[kind]
		noWait = wasTimed && timed == value
		var request map[string]any
		switch kind {
		case "model":
			request = map[string]any{"subtype": "set_model", "model": value}
		case "effort":
			var level any // no pick: the model's own again
			if value != "" {
				level = value
			}
			request = map[string]any{"subtype": "apply_flag_settings", "settings": map[string]any{"effortLevel": level}}
		case "ultracode":
			request = map[string]any{"subtype": "apply_flag_settings", "settings": map[string]any{"ultracode": value == "true"}}
		}
		id, line := s.askLineLocked("pick", request)
		done := make(chan struct{})
		s.picks[id] = pickAsk{kind: kind, value: value, done: done}
		return kind, value, line, done, noWait
	}
	return "", "", nil, nil, false
}

// askPick writes one kept pick to claude and waits for its answer, its exit,
// a Stop while waking, or pickWaitDur(). A pick that times out is noted so
// later wakes do not wait for it again.
func (s *server) askPick(kind, value string, line []byte, answered <-chan struct{}, noWait bool) {
	gone := s.currentDone()
	if noWait {
		s.writeClaude(line)
		return
	}
	s.mu.Lock()
	if s.wakeStopped {
		s.mu.Unlock()
		s.writeClaude(line)
		return
	}
	stop := make(chan struct{})
	s.pickStop = stop
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		if s.pickStop == stop {
			s.pickStop = nil
		}
		s.mu.Unlock()
	}()
	if !s.writeClaude(line) {
		return
	}
	select {
	case <-answered:
	case <-gone:
	case <-stop:
	case <-time.After(pickWaitDur()):
		s.mu.Lock()
		if _, stillPending := s.meta.PickedFrom[kind]; stillPending && s.settingLocked(kind) == value {
			if s.pickTimedOut == nil {
				s.pickTimedOut = map[string]string{}
			}
			s.pickTimedOut[kind] = value
		}
		s.mu.Unlock()
	}
}

// pickAnsweredLocked takes claude's answer to a kept pick: taken, or refused,
// and then the devices are told and the pick goes back to what claude had. It
// returns the line that asks what is applied now.
func (s *server) pickAnsweredLocked(id, subtype, why string) []byte {
	p, ok := s.picks[id]
	if !ok {
		return nil
	}
	delete(s.picks, id)
	defer close(p.done)
	delete(s.pickTimedOut, p.kind)
	from, kept := s.meta.PickedFrom[p.kind]
	if !kept { // a live change has replaced it since
		return nil
	}
	newer := s.settingLocked(p.kind) != p.value // picked again while asked
	switch {
	case subtype == "success" && newer:
		s.meta.PickedFrom[p.kind] = p.value
	case subtype == "success":
		delete(s.meta.PickedFrom, p.kind)
	case !newer:
		delete(s.meta.PickedFrom, p.kind)
		var ev map[string]any
		if p.kind == "effort" {
			// Going back after a refused effort must not clear Ultracode (one
			// picked after the effort while asleep is still kept).
			s.meta.Effort = from
			s.meta.syncActiveBackendState()
			ev = map[string]any{"relay": "settings_changed", "effort": from}
		} else {
			ev = s.takeSettingLocked(p.kind, from)
		}
		if p.kind == "model" && from == "" {
			ev["model"] = "default" // no flag is the account's default
		}
		ev["by"] = "jeansh"
		s.emitRelayLocked(map[string]any{"relay": "rejected",
			"reason": "The " + pickNames[p.kind] + " was not changed: " + plainReason(why)})
		s.emitRelayLocked(ev)
	}
	writeMeta(s.dir, s.meta)
	s.lastActive = s.timeNow()
	read := s.readBackLocked(id)
	if subtype == "success" && p.kind == "ultracode" && p.value == "true" {
		s.ultraPick = id // success says nothing about whether it is in effect
	}
	return read
}

// plainReason is claude's own error, short and with no control characters.
func plainReason(v string) string {
	r := []rune(v)
	out := make([]rune, 0, min(len(r), 200))
	for _, c := range r {
		if c >= 0x20 && c != 0x7f && len(out) < 200 {
			out = append(out, c)
		}
	}
	if len(out) == 0 {
		return "refused"
	}
	return string(out)
}
