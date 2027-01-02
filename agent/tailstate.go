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

const (
	bgEventsMax  = 500       // background task events a state banner carries
	rowsMax      = 512 << 10 // bytes of past rows a state banner carries
	rowStringMax = 16 << 10  // the longest string kept in a past card's input
	dbAskID      = "db-"     // what a database card's request id starts with
)

type tailState struct {
	working, notSignedIn, bgRefused bool
	sleep                           string

	commands                             json.RawMessage
	started, init, status, rate, context json.RawMessage
	restart                              json.RawMessage // one still waiting
	outbox                               json.RawMessage // latest outbox snapshot (#1402)
	settings                             map[string]string
	backend                              string
	capabilities                         json.RawMessage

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

	askAt map[string]string // when each ask was made
	// The reload being restored from, when its card first showed, and whether
	// a reload note and restore card are still waiting to pair.
	restoreID, restoreAt string
	reloadNote           bool
	restoreNeedsNote     string
	// What the left out part showed that the transcript does not hold: cards
	// answered, tasks that ended, the relay's own notes.
	rows     []tailRow
	rowBytes int
}

// tailRow is one such row: the events that make it, and when.
type tailRow struct {
	At        string            `json:"ts"`
	Ev        []json.RawMessage `json:"ev"`
	exit      bool              // gone once another claude starts
	restoreID string            // restore row still waiting for claude_reloaded
}

func (r tailRow) size() (n int) {
	for _, e := range r.Ev {
		n += len(e)
	}
	return n
}

func (t *tailState) trimRows() {
	for len(t.rows) > 1 && t.rowBytes > rowsMax {
		t.rowBytes -= t.rows[0].size()
		t.rows = t.rows[1:]
	}
}

// row keeps one, the oldest given up past [rowsMax].
func (t *tailState) row(at string, exit bool, ev ...json.RawMessage) {
	r := tailRow{At: at, Ev: ev, exit: exit}
	t.rows = append(t.rows, r)
	t.rowBytes += r.size()
	t.trimRows()
}

// resolve takes an ask off those that wait and keeps its card as a row, with
// [answer] that ended it. A question is not one: the transcript holds it.
func (t *tailState) resolve(id string, answer json.RawMessage) {
	ask, ok := t.asks[id]
	if !ok {
		return
	}
	delete(t.asks, id)
	if !bytes.Contains(ask, []byte(`"AskUserQuestion"`)) {
		t.row(t.askAt[id], false, shortened(ask), answer)
	}
}

// withdrawn ends every ask that waits: its process is gone.
func (t *tailState) withdrawn() {
	for _, key := range t.order {
		if kind, id, _ := strings.Cut(key, ":"); kind == "a" {
			end := map[string]any{"type": "control_cancel_request", "request_id": id}
			if strings.HasPrefix(id, dbAskID) {
				end = map[string]any{"relay": "answered", "request_id": id, "cancelled": true}
			}
			b, _ := json.Marshal(end)
			t.resolve(id, b)
		}
	}
	clear(t.asks)
}

// shortened is [ev] with no string so long that one card fills the rows.
func shortened(ev json.RawMessage) json.RawMessage {
	var v any
	if len(ev) <= rowStringMax || json.Unmarshal(ev, &v) != nil {
		return ev
	}
	var cut func(any) any
	cut = func(v any) any {
		switch x := v.(type) {
		case string:
			if len(x) > rowStringMax {
				return strings.ToValidUTF8(x[:rowStringMax], "") + "…"
			}
		case map[string]any:
			for k, e := range x {
				x[k] = cut(e)
			}
		case []any:
			for i, e := range x {
				x[i] = cut(e)
			}
		}
		return v
	}
	b, _ := json.Marshal(cut(v))
	return b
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
		midTurn: map[string]*heldMessage{}, calls: map[string]json.RawMessage{}, askAt: map[string]string{}}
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
		[]byte(`"name":"invoke_subagent"`),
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
		t.claude(ev.Type, env.At, env.Ev)
	}
}

func (t *tailState) relay(kind, at string, ev json.RawMessage) {
	var e struct {
		RequestID    string          `json:"request_id"`
		Reason       string          `json:"reason"`
		Message      json.RawMessage `json:"message"`
		By           string          `json:"by"`
		Mode         *string         `json:"permission_mode"`
		Model        *string         `json:"model"`
		Effort       *string         `json:"effort"`
		Version      string          `json:"version"`
		ID           string          `json:"id"`
		Phase        string          `json:"phase"`
		To           string          `json:"to"`
		Capabilities json.RawMessage `json:"capabilities"`
		Waking       bool            `json:"waking"`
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
		t.started, t.notSignedIn = ev, false
		if !e.Waking {
			t.working, t.sleep = false, ""
		}
		t.reloadNote = false
		t.withdrawn()
		t.rows = slices.DeleteFunc(t.rows, func(r tailRow) bool {
			if r.exit {
				t.rowBytes -= r.size()
			}
			return r.exit
		})
		t.endTasks()
	case "restore":
		// One row a reload, where it began, once it is over: until then the
		// banner after `live` carries the whole card.
		if e.ID != t.restoreID {
			t.restoreID, t.restoreAt = e.ID, at
			if t.reloadNote {
				t.reloadNote = false
				t.restoreNeedsNote = ""
			} else {
				t.restoreNeedsNote = e.ID
			}
		}
		if e.Phase == "done" {
			t.row(t.restoreAt, false, ev)
			if t.restoreNeedsNote == e.ID {
				t.rows[len(t.rows)-1].restoreID = e.ID
			}
		}
	case "restart_deferred":
		t.restart = ev
		t.row(at, false, ev)
	case "restarted":
		t.restart = nil
	case "outbox":
		t.outbox = ev
	case "interrupt_failed", "rejected", "rules_kept", "auto_allowed":
		t.row(at, false, ev)
	case "claude_reloaded":
		if e.Version != "" && t.restoreNeedsNote != "" {
			id := t.restoreNeedsNote
			t.restoreNeedsNote = ""
			placed := false
			for i := len(t.rows) - 1; i >= 0; i-- {
				if t.rows[i].restoreID == id {
					t.rows[i].Ev = append([]json.RawMessage{ev}, t.rows[i].Ev...)
					t.rows[i].restoreID = ""
					t.rowBytes += len(ev)
					t.trimRows()
					placed = true
					break
				}
			}
			if !placed {
				t.row(t.restoreAt, false, ev)
			}
		} else {
			if e.Version != "" {
				t.reloadNote = true
			}
			t.row(at, false, ev)
		}
		// The version installed now, which the start before it did not name.
		var started map[string]any
		if e.Version != "" && json.Unmarshal(t.started, &started) == nil {
			started["claude_version"] = e.Version
			t.started, _ = json.Marshal(started)
		}
	case "exited":
		t.working, t.sleep, t.bgRefused = false, "", t.bgRefused || e.Reason == "running_in_background"
		clear(t.midTurn)
		t.withdrawn()
		t.row(at, true, ev)
		t.restart = nil
		t.endTasks()
	case "sleeping":
		t.sleep, t.working = "sleeping", false
	case "waking":
		t.sleep = "waking"
	case "running":
		t.sleep = ""
	case "wake_failed":
		t.sleep = ""
		t.row(at, false, ev)
	case "interrupted", "interrupt_idle":
		t.working = false
	case "db_ask":
		// A database card (mcp-db): it waits and is answered as an ask.
		if _, known := t.asks[e.RequestID]; !known && strings.HasPrefix(e.RequestID, dbAskID) {
			t.asks[e.RequestID], t.askAt[e.RequestID] = ev, at
			t.order = append(t.order, "a:"+e.RequestID)
		}
	case "answered":
		t.resolve(e.RequestID, ev)
	case "settings_changed":
		for k, v := range map[string]*string{"permission_mode": e.Mode, "model": e.Model, "effort": e.Effort} {
			if v != nil {
				t.settings[k] = *v
			}
		}
		// The default names no model: the one Claude named before is not it.
		if e.Model != nil && *e.Model == "default" {
			t.model = ""
		}
	case "available_commands":
		t.commands = ev
	case "backend_switched":
		t.init, t.status, t.rate, t.context, t.commands = nil, nil, nil, nil, nil
		t.settings = map[string]string{}
		t.model = ""
		t.working = false
		t.notSignedIn = false
		t.restart = nil
		t.withdrawn()
		t.endTasks()
		if e.To != "" {
			t.backend = e.To
		}
		if len(e.Capabilities) > 0 {
			t.capabilities = e.Capabilities
		}
		if e.Mode != nil && *e.Mode != "" {
			t.settings["permission_mode"] = *e.Mode
		}
		if e.Model != nil && *e.Model != "" {
			t.settings["model"] = *e.Model
			t.model = *e.Model
		}
		if e.Effort != nil && *e.Effort != "" {
			t.settings["effort"] = *e.Effort
		}
		t.row(at, false, ev)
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

func (t *tailState) claude(kind, at string, ev json.RawMessage) {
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
			if e.Subtype == "task_notification" {
				// The row it left is made of all that was said of its task.
				var of []json.RawMessage
				for _, b := range t.bg {
					if b.task == e.TaskID {
						of = append(of, b.ev)
					}
				}
				t.row(at, false, of...)
			}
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
		t.result(at, ev)
	case "control_request":
		var e struct {
			ID      string `json:"request_id"`
			Request struct {
				Subtype string `json:"subtype"`
			} `json:"request"`
		}
		json.Unmarshal(ev, &e)
		if e.ID != "" && e.Request.Subtype == "can_use_tool" {
			t.asks[e.ID], t.askAt[e.ID] = ev, at
			t.order = append(t.order, "a:"+e.ID)
		}
	case "control_cancel_request":
		var e struct {
			ID string `json:"request_id"`
		}
		json.Unmarshal(ev, &e)
		t.resolve(e.ID, ev)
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

func (t *tailState) result(at string, ev json.RawMessage) {
	var e struct {
		Subtype string `json:"subtype"`
		Origin  struct {
			Kind string `json:"kind"`
			Name string `json:"name"`
		} `json:"origin"`
		Text     any             `json:"result"`
		IsError  bool            `json:"is_error"`
		Cost     *float64        `json:"total_cost_usd"`
		RawUsage json.RawMessage `json:"usage"`
		Models   map[string]struct {
			Window int64 `json:"contextWindow"`
		} `json:"modelUsage"`
	}
	json.Unmarshal(ev, &e)
	var u struct {
		Input   int64 `json:"input_tokens"`
		Created int64 `json:"cache_creation_input_tokens"`
		Read    int64 `json:"cache_read_input_tokens"`
		Output  int64 `json:"output_tokens"`
	}
	if len(e.RawUsage) > 0 {
		json.Unmarshal(e.RawUsage, &u)
	}
	t.working = false
	// The notes a turn's end leaves: who it answered, or how it failed.
	if peer, failed := e.Origin.Kind == "peer", e.IsError && e.Subtype != "success"; peer || failed {
		b, _ := json.Marshal(map[string]any{"type": "result", "subtype": e.Subtype, "is_error": e.IsError,
			"origin": e.Origin, "result": e.Text})
		t.row(at, false, shortened(b))
	}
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
	inTotal := max(0, u.Input) + max(0, u.Created) + max(0, u.Read)
	outTotal := max(0, u.Output)
	t.input += inTotal
	t.output += outTotal
	var usageModel string
	for name, m := range e.Models {
		if m.Window > 0 {
			t.window = m.Window
			usageModel = name
			break
		}
	}
	// Backends such as ACP/agy may report usage (and contextWindow) only on the
	// turn's result event when no earlier assistant message carried usage.
	if len(t.context) == 0 && len(e.RawUsage) > 0 && inTotal+outTotal > 0 {
		model := usageModel
		if model == "" {
			model = t.model
		}
		if !strings.HasPrefix(model, "<") {
			t.context, _ = json.Marshal(map[string]any{"model": model, "usage": e.RawUsage})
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
		if b.Type == "tool_use" && (b.Name == "Agent" || b.Name == "Task" || b.Name == "invoke_subagent") {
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
			// With when it was asked, its input's keys left in their order.
			at, _ := json.Marshal(t.askAt[id])
			open = append(open, json.RawMessage(`{"_at":`+string(at)+","+string(a[1:])))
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
		"rows":  append([]tailRow{}, t.rows...),
		"usage": map[string]any{"cost": cost, "input": t.input, "output": t.output, "window": t.window}}
	if t.sleep != "" {
		out["sleep"] = t.sleep
	}
	if t.model != "" {
		out["model"] = t.model
	}
	if t.backend != "" {
		out["backend"] = t.backend
	}
	if len(t.capabilities) > 0 {
		out["capabilities"] = t.capabilities
	}
	if t.commands != nil {
		out["available_commands"] = t.commands
	}
	for k, v := range map[string]json.RawMessage{"started": t.started, "init": t.init, "status": t.status,
		"rate": t.rate, "context": t.context, "restart": t.restart, "outbox": t.outbox} {
		if v != nil {
			out[k] = v
		}
	}
	return out
}
