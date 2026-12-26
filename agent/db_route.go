package main

// One tool call's way to the databases (#548): which connection was meant,
// which device runs it, who is asked. The device is the judge of a statement
// and the only one that runs it; this side asks, waits and keeps the grants.
// A statement runs from a `run` only when the device said it needs no
// question, and after a question only on the device whose Allow was first.

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"sort"
	"strings"
	"time"
)

const (
	maxDBRows     = 200
	maxDBString   = 2000
	maxDBChars    = 40000 // past about 50 000 Claude Code saves the result to a file
	maxCardText   = 4000
	dbRescanEvery = 300 * time.Millisecond
)

// appName is what the app is called, as lib/src/app_name.dart has it.
const appName = "Wren"

// dbError is a sentence for Claude: the tool's error, not a failure of ours.
type dbError string

func (e dbError) Error() string { return string(e) }

const (
	errNotConnected = dbError(appName + " is not connected")
	errDenied       = dbError("Denied by the user")
	errNotAllowed   = dbError("The user did not allow it")
	errNotHere      = dbError("Not available: this database's settings aren't on any connected device")
	errNever        = dbError(appName + " refused: that database is set to Never for AI access")
	errStopped      = dbError("Cancelled by the user")
	errSilent       = dbError(appName + " did not answer")
)

func envWait(name string, def time.Duration) time.Duration {
	if d, err := time.ParseDuration(os.Getenv(name)); err == nil && d > 0 {
		return d
	}
	return def
}

// appMsg is a line from a device, through its bridge.
type appMsg struct {
	T           string          `json:"t"`
	ID          string          `json:"id"`
	Class       string          `json:"class"`
	Ask         bool            `json:"ask"`
	Impact      string          `json:"impact"`
	Safe        string          `json:"safe"`
	Danger      bool            `json:"danger"`
	Refused     string          `json:"refused"`
	Confirm     bool            `json:"confirm"`
	Allow       bool            `json:"allow"`
	Scope       string          `json:"scope"`
	OK          bool            `json:"ok"`
	Error       string          `json:"error"`
	Result      json.RawMessage `json:"result"`
	Connections []dbConn        `json:"connections"`
}

type dbLink struct {
	name  string
	conn  net.Conn
	state bridgeState
	gone  bool
}

func (l *dbLink) send(msg map[string]any) {
	line, _ := json.Marshal(msg)
	l.conn.SetWriteDeadline(time.Now().Add(bridgeWrite))
	if _, err := l.conn.Write(append(line, '\n')); err != nil {
		l.conn.Close()
	}
}

// done tells the bridge a card's id is over, so that going away afterwards
// withdraws nothing.
func (l *dbLink) done(id string) { l.send(map[string]any{"t": "done", "id": id}) }

// has is the summary this device holds for fp.
func (l *dbLink) has(fp string) (dbConn, bool) {
	for _, c := range l.state.Connections {
		if c.FP == fp {
			return c, true
		}
	}
	return dbConn{}, false
}

func (l *dbLink) never(fp string) bool {
	for _, n := range l.state.Never {
		if n == fp {
			return true
		}
	}
	return false
}

type dbEvent struct {
	link *dbLink
	line []byte
	gone bool
}

// dbCall is one tool call. Everything but the readers runs on its goroutine.
type dbCall struct {
	ctx     context.Context
	ws, tab string
	links   map[string]*dbLink
	events  chan dbEvent
	done    chan struct{}
}

func newDBCall(ctx context.Context, ws, tab string) *dbCall {
	return &dbCall{ctx: ctx, ws: ws, tab: tab, links: map[string]*dbLink{},
		events: make(chan dbEvent), done: make(chan struct{})}
}

func (c *dbCall) close() {
	close(c.done)
	for _, l := range c.links {
		l.conn.Close()
	}
}

// rescan joins the bridges that came since: a device opened while a card waits
// gets the card too.
func (c *dbCall) rescan() {
	for _, name := range bridgeSockets() {
		if l, ok := c.links[name]; ok && !l.gone {
			continue
		}
		conn, err := dialBridge(name)
		if err != nil {
			continue
		}
		br := bufio.NewReaderSize(conn, 64<<10)
		conn.SetReadDeadline(time.Now().Add(3 * time.Second))
		line, err := readLine(br, maxBridgeLine)
		l := &dbLink{name: name, conn: conn}
		if err != nil || json.Unmarshal(line, &l.state) != nil || l.state.T != "state" {
			conn.Close()
			continue
		}
		conn.SetReadDeadline(time.Time{})
		c.links[name] = l
		go c.read(l, br)
	}
}

func (c *dbCall) read(l *dbLink, br *bufio.Reader) {
	for {
		line, err := readLine(br, maxBridgeLine)
		select {
		case c.events <- dbEvent{link: l, line: line, gone: err != nil}:
		case <-c.done:
			return
		}
		if err != nil {
			return
		}
	}
}

// take applies what an event says about the device; msg is nil when there is
// nothing for the caller in it.
func (c *dbCall) take(e dbEvent) *appMsg {
	if e.gone {
		e.link.gone = true
		e.link.conn.Close()
		return nil
	}
	var m appMsg
	if json.Unmarshal(e.line, &m) != nil {
		return nil
	}
	if m.T == "state" {
		var s bridgeState
		if json.Unmarshal(e.line, &s) == nil {
			e.link.state = s
		}
		return nil
	}
	return &m
}

func (c *dbCall) live() []*dbLink {
	var out []*dbLink
	for _, l := range c.links {
		if !l.gone {
			out = append(out, l)
		}
	}
	// The device its user touched last comes first.
	sort.Slice(out, func(i, j int) bool {
		if out[i].state.Active != out[j].state.Active {
			return out[i].state.Active > out[j].state.Active
		}
		return out[i].name < out[j].name
	})
	return out
}

func (c *dbCall) candidates(fp string) []*dbLink {
	var out []*dbLink
	for _, l := range c.live() {
		if _, ok := l.has(fp); ok && !l.never(fp) {
			out = append(out, l)
		}
	}
	return out
}

func (c *dbCall) neverSomewhere(fp string) bool {
	for _, l := range c.live() {
		if l.never(fp) {
			return true
		}
	}
	return false
}

func (c *dbCall) connected() error {
	c.rescan()
	if len(c.live()) == 0 {
		return errNotConnected
	}
	return nil
}

// await waits for l's reply to id: one of types. A zero wait has no limit.
func (c *dbCall) await(l *dbLink, id string, wait time.Duration, types ...string) (*appMsg, error) {
	var deadline <-chan time.Time
	if wait > 0 {
		t := time.NewTimer(wait)
		defer t.Stop()
		deadline = t.C
	}
	for {
		if l.gone {
			return nil, errNotConnected
		}
		select {
		case <-c.ctx.Done():
			l.send(map[string]any{"t": "cancelled", "id": id})
			return nil, c.ctx.Err()
		case <-deadline:
			l.send(map[string]any{"t": "cancelled", "id": id})
			return nil, errSilent
		case e := <-c.events:
			m := c.take(e)
			if m == nil || e.link != l || m.ID != id {
				continue
			}
			if m.T == "cancel" {
				return nil, errStopped
			}
			for _, t := range types {
				if m.T == t {
					return m, nil
				}
			}
		}
	}
}

// question puts a card on every device that may answer it and waits for the
// first answer. The others are told it was answered. here, if set, ends the
// wait without an answer: a device can now do what the card asked for.
type question struct {
	msg      map[string]any // t and id included
	relay    map[string]any // what the agent's log shows
	eligible func(*dbLink) bool
	accept   func(*dbLink, *appMsg) bool
	here     func() *dbLink
	// told is given each device told that another one answered.
	told func(*dbLink)
}

func (c *dbCall) ask(q question) (winner *dbLink, reply *appMsg, err error) {
	id := q.msg["id"].(string)
	reqID := "db-" + id
	q.relay["request_id"] = reqID
	sent := map[*dbLink]bool{}
	relayDBEvent(c.ws, c.tab, q.relay)
	settle := func(by *dbLink, tell string) {
		for l := range sent {
			if l != by && !l.gone {
				l.send(map[string]any{"t": tell, "id": id})
				if by != nil && q.told != nil {
					q.told(l)
				}
			}
		}
		ev := map[string]any{"relay": "answered", "request_id": reqID}
		if by != nil {
			ev["by"] = by.state.Device
		} else {
			ev["cancelled"] = true
		}
		relayDBEvent(c.ws, c.tab, ev)
	}
	grace := envWait("JEANSH_AGENT_DB_GRACE", time.Minute)
	var emptySince time.Time
	tick := time.NewTicker(dbRescanEvery)
	defer tick.Stop()
	for {
		c.rescan()
		if q.here != nil {
			if l := q.here(); l != nil {
				// Nobody tapped an answer: every card closes, this one's too.
				settle(nil, "answered")
				return l, nil, nil
			}
		}
		for _, l := range c.live() {
			if !sent[l] && q.eligible(l) {
				sent[l] = true
				l.send(q.msg)
			}
		}
		if len(c.live()) > 0 {
			emptySince = time.Time{}
		} else if emptySince.IsZero() {
			emptySince = time.Now()
		} else if time.Since(emptySince) >= grace {
			settle(nil, "cancelled")
			return nil, nil, errNotConnected
		}
		select {
		case <-c.ctx.Done():
			settle(nil, "cancelled")
			return nil, nil, c.ctx.Err()
		case <-tick.C:
		case e := <-c.events:
			m := c.take(e)
			if m == nil || m.ID != id || !sent[e.link] || !q.accept(e.link, m) {
				continue
			}
			settle(e.link, "answered")
			return e.link, m, nil
		}
	}
}

func (c *dbCall) session() (id, mode string) {
	mode = "default"
	if m, err := readMeta(agentDir(c.ws, c.tab)); err == nil {
		id = m.SessionID
		if m.PermMode != "" {
			mode = m.PermMode
		}
	}
	return id, mode
}

// pick asks the user which databases the agent may use, on every device; with
// here set, "Allow it here too?" on every device that has that fingerprint. The
// first answer wins. What is picked is kept on this host before the device
// that allowed it hears `go`.
func (c *dbCall) pick(wanted []string, differs []map[string]any, here string) (*dbLink, []dbConn, error) {
	id := randomID()
	if wanted == nil {
		wanted = []string{}
	}
	msg := map[string]any{"t": "pick", "id": id, "ws": c.ws, "tab": c.tab, "wanted": wanted}
	card := map[string]any{"relay": "db_ask", "kind": "pick", "wanted": wanted}
	if len(differs) > 0 {
		msg["differs"], card["differs"] = differs, differs
	}
	if here != "" {
		msg["here"], card["here"] = true, true
	}
	l, m, err := c.ask(question{
		msg:   msg,
		relay: card,
		eligible: func(l *dbLink) bool {
			if here == "" {
				return true
			}
			_, has := l.has(here)
			return has && !l.never(here)
		},
		accept: func(_ *dbLink, m *appMsg) bool { return m.T == "picked" },
	})
	if err != nil {
		return nil, nil, err
	}
	if !m.Allow {
		l.done(id)
		return nil, nil, errNotAllowed
	}
	var conns []dbConn
	for _, p := range m.Connections {
		// Only what that device says it has.
		if have, ok := l.has(p.FP); ok && checkDBConn(p) == nil {
			p.Name = have.Name
			conns = append(conns, p)
		}
	}
	if len(conns) == 0 {
		l.send(map[string]any{"t": "answered", "id": id})
		return nil, nil, errNotAllowed
	}
	tab := ""
	if m.Scope == "agent" {
		tab = c.tab
	}
	if err := addDBGrants(c.ws, tab, conns); err != nil {
		l.send(map[string]any{"t": "answered", "id": id})
		return nil, nil, fmt.Errorf("cannot save what was allowed: %w", err)
	}
	l.send(map[string]any{"t": "go", "id": id})
	l.done(id)
	// Over the links the call already holds, not a new one: a device then
	// hears of the grants before anything this call asks it next.
	for _, o := range c.live() {
		o.send(map[string]any{"t": "grants", "ws": c.ws})
	}
	return l, conns, nil
}

// setup asks for a database that is allowed but that no connected device has.
func (c *dbCall) setup(g dbConn) error {
	id := randomID()
	g.Mask, g.At = nil, 0
	l, m, err := c.ask(question{
		msg:      map[string]any{"t": "setup", "id": id, "ws": c.ws, "tab": c.tab, "descriptor": g},
		relay:    map[string]any{"relay": "db_ask", "kind": "setup", "fp": g.FP, "name": g.Name, "engine": g.Engine, "env": g.Env},
		eligible: func(l *dbLink) bool { return !l.never(g.FP) },
		// "Set up now" is done once the device has it; a `ready` without that
		// is no answer.
		accept: func(_ *dbLink, m *appMsg) bool { return m.T == "answer" && !m.Allow },
		here: func() *dbLink {
			if l := c.candidates(g.FP); len(l) > 0 {
				return l[0]
			}
			return nil
		},
	})
	if err != nil {
		return err
	}
	if m != nil {
		l.done(id)
		return errNotHere
	}
	return nil
}

func dbID(fp string) string {
	if len(fp) > 16 {
		return fp[:16]
	}
	return fp
}

func meant(c dbConn, name string) bool {
	return c.FP == name || dbID(c.FP) == name || strings.EqualFold(c.Name, name)
}

// resolve is the granted connection `name` means, asking for what is missing.
func (c *dbCall) resolve(name string, asked bool) (dbConn, error) {
	grants := effectiveGrants(c.ws, c.tab)
	var found *dbConn
	for i := range grants {
		if meant(grants[i], name) && (found == nil || len(c.candidates(found.FP)) == 0) {
			found = &grants[i]
		}
	}
	if found != nil {
		g := *found
		if len(c.candidates(g.FP)) > 0 {
			return g, nil
		}
		if c.neverSomewhere(g.FP) {
			return g, errNever
		}
		// The same name with other settings is not the one that was allowed.
		var differs []map[string]any
		var other []string
		for _, l := range c.live() {
			for _, s := range l.state.Connections {
				if strings.EqualFold(s.Name, g.Name) && s.FP != g.FP && len(differs) == 0 {
					shown := g
					shown.Mask, shown.At = nil, 0
					differs = append(differs, map[string]any{"name": g.Name, "granted": shown})
					other = append(other, s.FP)
				}
			}
		}
		if len(differs) > 0 && !asked {
			_, conns, err := c.pick([]string{g.Name}, differs, "")
			if err != nil {
				return g, err
			}
			for _, p := range conns {
				for _, fp := range other {
					if p.FP == fp {
						return p, nil
					}
				}
			}
			return g, errNotAllowed
		}
		if err := c.setup(g); err != nil {
			return g, err
		}
		return g, nil
	}
	have := false
	for _, l := range c.live() {
		for _, s := range l.state.Connections {
			have = have || meant(s, name)
		}
	}
	if !have || asked {
		if asked {
			return dbConn{}, errNotAllowed
		}
		return dbConn{}, dbError(fmt.Sprintf("No database called %q can be used. Call list_connections to see the ones you may use.", name))
	}
	if _, _, err := c.pick([]string{name}, nil, ""); err != nil {
		return dbConn{}, err
	}
	return c.resolve(name, true)
}

// list is list_connections: the granted ones, without their address or login.
func (c *dbCall) list() (string, error) {
	if err := c.connected(); err != nil {
		return "", err
	}
	grants := effectiveGrants(c.ws, c.tab)
	if len(grants) == 0 {
		if _, _, err := c.pick(nil, nil, ""); err != nil {
			return "", err
		}
		grants = effectiveGrants(c.ws, c.tab)
	}
	out := []map[string]any{}
	for _, g := range grants {
		links := c.candidates(g.FP)
		readOnly := false
		for _, l := range links {
			s, _ := l.has(g.FP)
			readOnly = readOnly || s.ReadOnly
		}
		out = append(out, map[string]any{"id": dbID(g.FP), "name": g.Name, "engine": g.Engine,
			"env": g.Env, "database": g.Database, "available": len(links) > 0, "read_only": readOnly})
	}
	return plainJSON(map[string]any{"connections": out})
}

// run is `schema` and `query`: check, then run it or ask.
func (c *dbCall) run(connection, op, statement, table string) (string, error) {
	if err := c.connected(); err != nil {
		return "", err
	}
	g, err := c.resolve(connection, false)
	if err != nil {
		return "", err
	}
	session, mode := c.session()
	base := func(t, id string) map[string]any {
		m := map[string]any{"t": t, "id": id, "ws": c.ws, "tab": c.tab, "session": session,
			"mode": mode, "fp": g.FP, "op": op}
		if op == "schema" {
			m["table"] = table
		} else {
			m["statement"] = statement
		}
		return m
	}
	// A device runs a call only for a connection its own user allowed there:
	// one that says `confirm` counts as not having it. When none has it that
	// way, every device that has the connection is asked, and the first to
	// allow it runs the call.
	l, id, checked, unallowed, err := c.check(c.candidates(g.FP), base)
	if err != nil {
		return "", err
	}
	if l == nil {
		if !unallowed {
			return "", errNotHere
		}
		winner, conns, err := c.pick([]string{g.Name}, nil, g.FP)
		if err != nil {
			return "", err
		}
		allowed := false
		for _, p := range conns {
			allowed = allowed || p.FP == g.FP
		}
		if !allowed {
			return "", errNotAllowed
		}
		if l, id, checked, _, err = c.check([]*dbLink{winner}, base); err != nil {
			return "", err
		}
		if l == nil {
			return "", errNotAllowed
		}
	}
	if checked.Refused != "" {
		return "", dbError(appName + " refused: " + checked.Refused)
	}
	// Anything not said to be a read is a write, and a write always asks.
	write := checked.Class != "read"
	if !write && !checked.Ask {
		id = randomID()
		m := base("run", id)
		m["mask"], m["max_rows"] = orEmpty(g.Mask), maxDBRows
		l.send(m)
		res, err := c.await(l, id, envWait("JEANSH_AGENT_DB_RUN_WAIT", 10*time.Minute), "result", "needs_ask")
		if err != nil {
			return "", err
		}
		if res.T == "result" {
			return dbResult(res)
		}
	}
	return c.askThenRun(g, op, statement, table, session, write, checked)
}

// check asks the devices in turn, the one used last first, and stops at the
// first that may run this: l is nil when none may, with unallowed set when one
// has the connection but its user has not allowed it there.
func (c *dbCall) check(devices []*dbLink, base func(t, id string) map[string]any) (l *dbLink, id string, checked *appMsg, unallowed bool, err error) {
	var silent error
	for _, cand := range devices {
		id = randomID()
		cand.send(base("check", id))
		m, err := c.await(cand, id, envWait("JEANSH_AGENT_DB_CHECK_WAIT", 20*time.Second), "checked")
		switch {
		case errors.Is(err, errSilent) || errors.Is(err, errNotConnected):
			silent = err
		case err != nil:
			return nil, "", nil, false, err
		case m.Confirm && m.Refused == "":
			unallowed = true
		default:
			return cand, id, m, false, nil
		}
	}
	if !unallowed {
		err = silent
	}
	return nil, "", nil, unallowed, err
}

func orEmpty(s []string) []string {
	if s == nil {
		return []string{}
	}
	return s
}

func cutText(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return string(r[:max]) + "…"
}

func (c *dbCall) askThenRun(g dbConn, op, statement, table, session string, write bool, checked *appMsg) (string, error) {
	kind := "read"
	if write {
		kind = "write"
	}
	if op == "schema" {
		statement = "schema"
		if table != "" {
			statement = "schema of " + table
		}
	}
	id := randomID()
	var others []*dbLink
	// outcome tells the devices that did not answer how it ended, so their
	// card can say so.
	outcome := func(msg map[string]any) {
		msg["t"], msg["id"] = "outcome", id
		for _, o := range others {
			if !o.gone {
				o.send(msg)
			}
		}
	}
	l, m, err := c.ask(question{
		told: func(o *dbLink) { others = append(others, o) },
		msg: map[string]any{"t": "ask", "id": id, "ws": c.ws, "tab": c.tab, "session": session,
			"kind": kind, "fp": g.FP, "name": g.Name, "op": op, "statement": statement, "table": table,
			"impact": checked.Impact, "safe": checked.Safe, "danger": checked.Danger,
			"mask": orEmpty(g.Mask), "max_rows": maxDBRows},
		relay: map[string]any{"relay": "db_ask", "kind": kind, "fp": g.FP, "name": g.Name,
			"engine": g.Engine, "env": g.Env, "statement": cutText(statement, maxCardText),
			"impact": checked.Impact, "safe": checked.Safe, "danger": checked.Danger},
		// A device that has this database set to Never is not asked; one
		// without it shows the card and can only say no.
		eligible: func(l *dbLink) bool { return !l.never(g.FP) },
		accept: func(l *dbLink, m *appMsg) bool {
			if m.T != "answer" {
				return false
			}
			_, has := l.has(g.FP)
			return has || !m.Allow
		},
	})
	if err != nil {
		return "", err
	}
	if !m.Allow {
		l.done(id)
		outcome(map[string]any{"allowed": false})
		return "", errDenied
	}
	allowed := time.Now()
	l.send(map[string]any{"t": "go", "id": id})
	res, err := c.await(l, id, 0, "result")
	if errors.Is(err, errNotConnected) {
		gone := "The device that allowed it disconnected before reporting a result"
		if write {
			gone += ". The write may or may not have run: check before running it again."
		}
		err = dbError(gone)
	}
	end := map[string]any{"allowed": true, "ms": time.Since(allowed).Milliseconds()}
	switch {
	case err != nil:
		end["error"] = cutText(err.Error(), maxDBString)
	case !res.OK:
		_, failed := dbResult(res)
		end["error"] = failed.Error()
	default:
		var r struct {
			Affected *int64 `json:"affected"`
		}
		if json.Unmarshal(res.Result, &r) == nil && r.Affected != nil {
			end["affected"] = *r.Affected
		}
	}
	outcome(end)
	if err != nil {
		return "", err
	}
	return dbResult(res)
}

func dbResult(m *appMsg) (string, error) {
	if !m.OK {
		msg := m.Error
		if msg == "" {
			msg = "the statement failed"
		}
		return "", dbError(cutText(msg, maxDBString))
	}
	return capResult(m.Result)
}

func plainJSON(v any) (string, error) {
	var b strings.Builder
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return "", err
	}
	return strings.TrimRight(b.String(), "\n"), nil
}

// capResult holds a result to what may go to Claude, whatever the device sent:
// 200 rows, long values cut, 40 000 characters in all.
func capResult(raw json.RawMessage) (string, error) {
	var m map[string]any
	dec := json.NewDecoder(strings.NewReader(string(raw)))
	dec.UseNumber() // a 64-bit key must not lose its last digits
	if err := dec.Decode(&m); err != nil || m == nil {
		return "", dbError(appName + " sent no result")
	}
	cut := false
	for _, k := range []string{"rows", "docs"} {
		if list, ok := m[k].([]any); ok && len(list) > maxDBRows {
			m[k], cut = list[:maxDBRows], true
		}
	}
	var walk func(any) any
	walk = func(v any) any {
		switch x := v.(type) {
		case string:
			if s := cutText(x, maxDBString); s != x {
				cut = true
				return s
			}
		case []any:
			for i := range x {
				x[i] = walk(x[i])
			}
		case map[string]any:
			for k := range x {
				x[k] = walk(x[k])
			}
		}
		return v
	}
	walk(m)
	for {
		if cut {
			m["truncated"] = true
		}
		out, err := plainJSON(m)
		if err != nil {
			return "", err
		}
		size := len([]rune(out))
		if size <= maxDBChars {
			return out, nil
		}
		dropped := false
		for _, k := range []string{"rows", "docs"} {
			if list, ok := m[k].([]any); ok && len(list) > 1 {
				m[k], dropped, cut = list[:min(len(list)-1, len(list)*maxDBChars/size+1)], true, true
				break
			}
		}
		if !dropped {
			// One value too long by itself: its beginning, said to be that.
			return plainJSON(map[string]any{"truncated": true, "partial": cutText(out, maxDBChars/2)})
		}
	}
}

// relayDBEvent puts a card into the agent's log, so every device that attaches
// sees it and the agent shows as waiting. Best effort: the bridge is the way
// the answer comes.
func relayDBEvent(ws, tab string, ev map[string]any) {
	conn, err := dialIn(agentDir(ws, tab), "sock")
	if err != nil {
		return
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	value, _ := json.Marshal(ev)
	h, _ := json.Marshal(hello{Hello: 1, Cmd: "db_event", Value: string(value)})
	if _, err := conn.Write(append(h, '\n')); err != nil {
		return
	}
	bufio.NewReader(conn).ReadBytes('\n')
}
