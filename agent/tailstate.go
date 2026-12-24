package main

// attach --tail: instead of the whole log, only its end, after one banner that
// says what is still true of everything before it: what a device that had read
// it all would know. The conversation before is read with `history`.
//
// The rules here are the app's own (AgentChat), applied to the lines that are
// left out; the lines that are sent the app applies itself.

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
)

const bgEventsMax = 500 // background task events a state banner carries

type tailState struct {
	working, notSignedIn, bgRefused bool
	sleep                           string

	started, init, status, rate, context json.RawMessage
	settings                             map[string]string

	cost          *float64
	input, output int64
	window        int64
	model         string
	words         []byte // see see

	asks    map[string]json.RawMessage // open permission asks, by request id
	midTurn map[string]*heldMessage    // said while a turn ran, not yet read
	order   []string                   // both, as the log has them: a:<id>, m:<uuid>
	bg      []bgEvent
	calls   map[string]json.RawMessage // Agent calls, by tool_use id
}

type heldMessage struct {
	Message json.RawMessage `json:"message"`
	Queued  bool            `json:"queued"`
}

type bgEvent struct {
	kind, task string
	ev         json.RawMessage
}

func newTailState() *tailState {
	return &tailState{settings: map[string]string{}, asks: map[string]json.RawMessage{},
		midTurn: map[string]*heldMessage{}, calls: map[string]json.RawMessage{}}
}

var stateMarks = [][]byte{
	[]byte(`"relay":`), []byte(`"type":"system"`), []byte(`"type":"result"`), []byte(`"type":"assistant"`),
	[]byte(`"type":"control_`), []byte(`"type":"command_lifecycle"`), []byte(`"type":"rate_limit_event"`),
}

// A line of the main conversation's own words says only the model and how
// full the context is, which the next such line says anew: of a run of them
// only the last is decoded, so that a long log costs little to pass over.
var (
	wordsMark = []byte(`"ev":{"type":"assistant",`)
	moreMarks = [][]byte{ // what makes such a line say more
		[]byte(`"parent_tool_use_id":"`), []byte(`"name":"Agent"`), []byte(`"name":"Task"`),
		[]byte(`authentication_failed`), []byte(`<synthetic>`),
	}
)

func has(line []byte, marks [][]byte) bool {
	return slices.ContainsFunc(marks, func(m []byte) bool { return bytes.Contains(line, m) })
}

// see takes one line of the log that will not be sent; it is kept, so must
// not be written over.
func (t *tailState) see(line []byte) {
	if bytes.Contains(line, wordsMark) && !has(line, moreMarks) {
		t.words, t.notSignedIn = line, false
		return
	}
	if !has(line, stateMarks) {
		return
	}
	t.settle()
	t.read(line)
}

// settle decodes the line of words still held, before anything after it.
func (t *tailState) settle() {
	if t.words != nil {
		line := t.words
		t.words = nil
		t.read(line)
	}
}

func (t *tailState) read(line []byte) {
	var env struct {
		Ev json.RawMessage `json:"ev"`
		At string          `json:"ts"`
	}
	var ev struct {
		Relay  string `json:"relay"`
		Type   string `json:"type"`
		Parent string `json:"parent_tool_use_id"`
	}
	if json.Unmarshal(line, &env) != nil || json.Unmarshal(env.Ev, &ev) != nil {
		return
	}
	switch {
	case ev.Relay != "":
		t.relay(ev.Relay, env.At, env.Ev)
	case ev.Parent != "" && (ev.Type == "assistant" || ev.Type == "user"):
		// A sub-agent's own talk, read from its transcript when looked at.
	default:
		t.claude(ev.Type, env.Ev)
	}
}

func (t *tailState) relay(kind, at string, ev json.RawMessage) {
	var e struct {
		RequestID string          `json:"request_id"`
		Reason    string          `json:"reason"`
		Message   json.RawMessage `json:"message"`
		By        string          `json:"by"`
		Mode      *string         `json:"permission_mode"`
		Model     *string         `json:"model"`
		Effort    *string         `json:"effort"`
		Version   string          `json:"version"`
	}
	json.Unmarshal(ev, &e)
	switch kind {
	case "user":
		var m map[string]any
		if json.Unmarshal(e.Message, &m) == nil {
			if id, _ := m["uuid"].(string); id != "" && t.working {
				m["_by"], m["_at"] = e.By, at
				b, _ := json.Marshal(m)
				t.midTurn[id] = &heldMessage{Message: b}
				t.order = append(t.order, "m:"+id)
			}
		}
		t.working = true
	case "started":
		t.started, t.working, t.sleep, t.notSignedIn = ev, false, "", false
		clear(t.asks)
		t.endTasks()
	case "claude_reloaded":
		// The version installed now, which the start before it did not name.
		var started map[string]any
		if e.Version != "" && json.Unmarshal(t.started, &started) == nil {
			started["claude_version"] = e.Version
			t.started, _ = json.Marshal(started)
		}
	case "exited":
		t.working, t.sleep, t.bgRefused = false, "", t.bgRefused || e.Reason == "running_in_background"
		clear(t.midTurn)
		clear(t.asks)
		t.endTasks()
	case "sleeping":
		t.sleep, t.working = "sleeping", false
	case "waking":
		t.sleep = "waking"
	case "wake_failed":
		t.sleep = ""
	case "interrupted", "interrupt_idle":
		t.working = false
	case "answered":
		delete(t.asks, e.RequestID)
	case "settings_changed":
		for k, v := range map[string]*string{"permission_mode": e.Mode, "model": e.Model, "effort": e.Effort} {
			if v != nil {
				t.settings[k] = *v
			}
		}
	}
}

// notLoggedIn is the app's eventIsNotLoggedIn.
func notLoggedIn(kind string, ev json.RawMessage) bool {
	var e struct {
		Error     any    `json:"error"`
		IsError   bool   `json:"is_error"`
		APIStatus int    `json:"api_error_status"`
		Result    string `json:"result"`
	}
	json.Unmarshal(ev, &e)
	switch kind {
	case "assistant":
		return e.Error == "authentication_failed"
	case "result":
		return e.IsError && (e.APIStatus == 401 || strings.HasPrefix(strings.TrimSpace(e.Result), "Not logged in"))
	}
	return false
}

func (t *tailState) claude(kind string, ev json.RawMessage) {
	switch kind {
	case "system":
		var e struct {
			Subtype string `json:"subtype"`
			TaskID  string `json:"task_id"`
			Model   string `json:"model"`
		}
		json.Unmarshal(ev, &e)
		if e.Subtype == "init" || e.Subtype == "status" {
			t.named(e.Model)
		}
		switch e.Subtype {
		case "init":
			t.init, t.status, t.working = ev, nil, true
			delete(t.settings, "permission_mode") // what Claude says is newer
		case "status":
			t.status = ev
			delete(t.settings, "permission_mode")
		case "task_started", "task_updated", "task_notification":
			t.task(e.Subtype, e.TaskID, ev, false)
		case "task_progress", "background_tasks_changed":
			t.task(e.Subtype, e.TaskID, ev, true)
		}
	case "assistant", "result":
		if notLoggedIn(kind, ev) {
			t.notSignedIn, t.working = true, false
			return
		}
		if kind == "assistant" {
			t.notSignedIn = false
			t.assistant(ev)
			return
		}
		t.result(ev)
	case "control_request":
		var e struct {
			ID      string `json:"request_id"`
			Request struct {
				Subtype string `json:"subtype"`
			} `json:"request"`
		}
		json.Unmarshal(ev, &e)
		if e.ID != "" && e.Request.Subtype == "can_use_tool" {
			t.asks[e.ID] = ev
			t.order = append(t.order, "a:"+e.ID)
		}
	case "control_cancel_request":
		var e struct {
			ID string `json:"request_id"`
		}
		json.Unmarshal(ev, &e)
		delete(t.asks, e.ID)
	case "command_lifecycle":
		var e struct {
			ID    string `json:"command_uuid"`
			State string `json:"state"`
		}
		json.Unmarshal(ev, &e)
		if m := t.midTurn[e.ID]; m != nil && e.State == "queued" {
			m.Queued = true
		} else {
			delete(t.midTurn, e.ID)
		}
	case "rate_limit_event":
		t.rate = ev
	}
}

func (t *tailState) result(ev json.RawMessage) {
	var e struct {
		IsError bool     `json:"is_error"`
		Cost    *float64 `json:"total_cost_usd"`
		Usage   struct {
			Input   int64 `json:"input_tokens"`
			Created int64 `json:"cache_creation_input_tokens"`
			Read    int64 `json:"cache_read_input_tokens"`
			Output  int64 `json:"output_tokens"`
		} `json:"usage"`
		Models map[string]struct {
			Window int64 `json:"contextWindow"`
		} `json:"modelUsage"`
	}
	json.Unmarshal(ev, &e)
	t.working = false
	// A message said mid-turn and not left waiting was read in that turn.
	for id, m := range t.midTurn {
		if !m.Queued {
			delete(t.midTurn, id)
		}
	}
	if !e.IsError {
		t.notSignedIn = false
	}
	if e.Cost != nil && *e.Cost >= 0 {
		t.cost = e.Cost
	}
	u := e.Usage
	t.input += max(0, u.Input) + max(0, u.Created) + max(0, u.Read)
	t.output += max(0, u.Output)
	for _, m := range e.Models {
		if m.Window > 0 {
			t.window = m.Window
			break
		}
	}
}

// named keeps the model Claude last named itself; "<synthetic>" is none.
func (t *tailState) named(model string) {
	if model != "" && !strings.HasPrefix(model, "<") {
		t.model = model
	}
}

func (t *tailState) assistant(ev json.RawMessage) {
	var e struct {
		Message struct {
			Model   string          `json:"model"`
			Usage   json.RawMessage `json:"usage"`
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(ev, &e) != nil {
		return
	}
	t.named(e.Message.Model)
	// "<synthetic>" is an error Claude Code wrote itself: it says nothing of
	// the context.
	if len(e.Message.Usage) > 0 && !strings.HasPrefix(e.Message.Model, "<") {
		t.context, _ = json.Marshal(map[string]any{"model": e.Message.Model, "usage": e.Message.Usage})
	}
	var blocks []struct {
		Type string `json:"type"`
		ID   string `json:"id"`
		Name string `json:"name"`
	}
	json.Unmarshal(e.Message.Content, &blocks)
	for _, b := range blocks {
		if b.Type == "tool_use" && (b.Name == "Agent" || b.Name == "Task") {
			t.calls[b.ID] = ev
		}
	}
}

// task keeps the events a list of background tasks is made of, in order; of a
// kind that only says how things stand now ([latest]), the last one.
func (t *tailState) task(kind, id string, ev json.RawMessage, latest bool) {
	if latest {
		t.bg = slices.DeleteFunc(t.bg, func(b bgEvent) bool { return b.kind == kind && b.task == id })
	}
	t.bg = append(t.bg, bgEvent{kind, id, ev})
	if len(t.bg) > bgEventsMax {
		t.bg = t.bg[len(t.bg)-bgEventsMax:]
	}
}

// endTasks: a process that starts or goes takes its tasks with it.
func (t *tailState) endTasks() {
	t.bg = append(t.bg, bgEvent{kind: "end", ev: json.RawMessage(`{"type":"end_all"}`)})
}

// banner is the state as a relay event.
func (t *tailState) banner() map[string]any {
	t.settle()
	// The asks that wait and the messages not yet read, in the log's order:
	// an ask is its control_request, a message {"message","queued"}.
	open := []any{}
	for _, key := range t.order {
		kind, id, _ := strings.Cut(key, ":")
		if a, is := t.asks[id]; kind == "a" && is {
			open = append(open, a)
			delete(t.asks, id)
		}
		if m := t.midTurn[id]; kind == "m" && m != nil {
			open = append(open, m)
			delete(t.midTurn, id)
		}
	}
	bg, calls := []json.RawMessage{}, []json.RawMessage{}
	seen := map[string]bool{}
	for _, b := range t.bg {
		bg = append(bg, b.ev)
		if b.kind != "task_started" {
			continue
		}
		var e struct {
			Call string `json:"tool_use_id"`
		}
		json.Unmarshal(b.ev, &e)
		if c, ok := t.calls[e.Call]; ok && !seen[e.Call] {
			seen[e.Call] = true
			calls = append(calls, c)
		}
	}
	var cost any
	if t.cost != nil {
		cost = *t.cost
	}
	out := map[string]any{"relay": "state", "working": t.working, "not_signed_in": t.notSignedIn,
		"bg_refused": t.bgRefused, "settings": t.settings, "open": open, "bg": bg, "calls": calls,
		"usage": map[string]any{"cost": cost, "input": t.input, "output": t.output, "window": t.window}}
	if t.sleep != "" {
		out["sleep"] = t.sleep
	}
	if t.model != "" {
		out["model"] = t.model
	}
	for k, v := range map[string]json.RawMessage{"started": t.started, "init": t.init, "status": t.status,
		"rate": t.rate, "context": t.context} {
		if v != nil {
			out[k] = v
		}
	}
	return out
}
