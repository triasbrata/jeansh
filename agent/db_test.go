package main

import (
	"bufio"
	"encoding/json"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// lines runs a command of the helper and reads its JSON lines.
type lines struct {
	t    *testing.T
	cmd  *exec.Cmd
	in   io.WriteCloser
	got  chan map[string]any
	name string
}

func (r *rig) lines(name string, args ...string) *lines {
	r.t.Helper()
	c := r.cmd(args...)
	in, _ := c.StdinPipe()
	out, _ := c.StdoutPipe()
	c.Stderr = os.Stderr
	if err := c.Start(); err != nil {
		r.t.Fatal(err)
	}
	l := &lines{t: r.t, cmd: c, in: in, got: make(chan map[string]any, 256), name: name}
	go func() {
		br := bufio.NewReaderSize(out, 1<<20)
		for {
			line, err := br.ReadBytes('\n')
			var m map[string]any
			if json.Unmarshal(line, &m) == nil && m != nil {
				l.got <- m
			}
			if err != nil {
				close(l.got)
				return
			}
		}
	}()
	r.t.Cleanup(func() { in.Close(); c.Process.Kill(); c.Wait() })
	return l
}

func (l *lines) say(v map[string]any) {
	l.t.Helper()
	b, _ := json.Marshal(v)
	if _, err := l.in.Write(append(b, '\n')); err != nil {
		l.t.Fatalf("%s: %v", l.name, err)
	}
}

func (l *lines) next() map[string]any {
	l.t.Helper()
	select {
	case m, ok := <-l.got:
		if !ok {
			l.t.Fatalf("%s ended", l.name)
		}
		return m
	case <-time.After(15 * time.Second):
		l.t.Fatalf("%s said nothing", l.name)
		return nil
	}
}

// expect is the next line, which must be of kind t.
func (l *lines) expect(t string) map[string]any {
	l.t.Helper()
	m := l.next()
	if m["t"] != t {
		l.t.Fatalf("%s got %v, want %q", l.name, m, t)
	}
	return m
}

// quiet: nothing comes for a while.
func (l *lines) quiet() {
	l.t.Helper()
	select {
	case m, ok := <-l.got:
		if ok {
			l.t.Fatalf("%s got %v, want nothing", l.name, m)
		}
	case <-time.After(700 * time.Millisecond):
	}
}

const (
	fpShop = "1111111111111111aaaaaaaaaaaaaaaa"
	fpLogs = "2222222222222222bbbbbbbbbbbbbbbb"
	fpMove = "3333333333333333cccccccccccccccc"
)

func summary(fp, name string) map[string]any {
	return map[string]any{"fp": fp, "name": name, "engine": "postgres", "env": "STAGING"}
}

func descriptor(fp, name string) map[string]any {
	d := summary(fp, name)
	d["host"], d["port"], d["database"], d["user"], d["mask"] = "db.internal", 5432, "shop", "admin_login", []string{"password"}
	return d
}

// device is one app window: a bridge that has said hello.
func (r *rig) device(id string, conns []map[string]any, never ...string) *lines {
	r.t.Helper()
	l := r.lines("device "+id, "db-bridge", "--label", id)
	l.say(map[string]any{"t": "hello", "v": 1, "device": id, "connections": conns, "never": never})
	w := l.expect("welcome")
	if w["host_grants_path"] == "" {
		r.t.Fatalf("no grants path: %v", w)
	}
	// The socket is there a moment later.
	deadline := time.Now().Add(5 * time.Second)
	for {
		if out, _ := r.run(nil, "db", "grants", "--ws", "w"); out != "" && r.bridges() >= 1 {
			return l
		}
		if time.Now().After(deadline) {
			r.t.Fatal("no bridge socket")
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func (r *rig) bridges() int {
	n := 0
	filepathWalk(r.home, func(p string) {
		if strings.HasSuffix(p, ".sock") && strings.Contains(p, "bridges") {
			n++
		}
	})
	return n
}

// two starts devices one after another, so the second is the one used last.
func (r *rig) two(conns ...map[string]any) (a, b *lines) {
	r.t.Helper()
	a = r.device("mac", conns)
	time.Sleep(20 * time.Millisecond)
	b = r.device("phone", conns)
	r.waitBridges(2)
	return a, b
}

func (r *rig) waitBridges(n int) {
	r.t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for r.bridges() < n {
		if time.Now().After(deadline) {
			r.t.Fatalf("%d bridges, want %d", r.bridges(), n)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

type mcp struct {
	*lines
	n int
}

func (r *rig) mcp() *mcp {
	r.t.Helper()
	m := &mcp{lines: r.lines("mcp-db", "mcp-db", "--ws", "w", "--tab", "t")}
	m.say(map[string]any{"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": map[string]any{"protocolVersion": "2025-06-18"}})
	if res := m.next()["result"].(map[string]any); res["serverInfo"].(map[string]any)["name"] != "jeansh-db" {
		r.t.Fatalf("bad initialize: %v", res)
	}
	return m
}

func (m *mcp) call(tool string, args map[string]any) int {
	m.t.Helper()
	m.n++
	m.say(map[string]any{"jsonrpc": "2.0", "id": m.n, "method": "tools/call", "params": map[string]any{"name": tool, "arguments": args}})
	return m.n
}

func (m *mcp) query(conn, statement string) int {
	return m.call("query", map[string]any{"connection": conn, "statement": statement})
}

// result is the answer to call n: its text, and whether it is an error.
func (m *mcp) result(n int) (string, bool) {
	m.t.Helper()
	got := m.next()
	res, ok := got["result"].(map[string]any)
	if !ok || got["id"] != float64(n) {
		m.t.Fatalf("bad answer to call %d: %v", n, got)
	}
	return res["content"].([]any)[0].(map[string]any)["text"].(string), res["isError"].(bool)
}

func (m *mcp) wantError(n int, text string) {
	m.t.Helper()
	if got, failed := m.result(n); !failed || got != text {
		m.t.Fatalf("got %q (error %v), want the error %q", got, failed, text)
	}
}

func (r *rig) grant(tab, fp, name string) {
	r.t.Helper()
	b, _ := json.Marshal(descriptor(fp, name))
	args := []string{"db", "grant", "--ws", "w"}
	if tab != "" {
		args = append(args, "--tab", tab)
	}
	if out, code := r.run(b, args...); code != 0 {
		r.t.Fatalf("grant: %s", out)
	}
}

func (r *rig) grants() (out struct {
	Path      string
	Workspace []dbConn
	Agents    map[string][]dbConn
}) {
	r.t.Helper()
	s, code := r.run(nil, "db", "grants", "--ws", "w")
	if code != 0 || json.Unmarshal([]byte(s), &out) != nil {
		r.t.Fatalf("grants: %s", s)
	}
	return out
}

// answer replies to what a device was asked.
func (l *lines) reply(to map[string]any, t string, more map[string]any) {
	l.t.Helper()
	m := map[string]any{"t": t, "id": to["id"]}
	for k, v := range more {
		m[k] = v
	}
	l.say(m)
}

func read(l *lines, to map[string]any) {
	l.reply(to, "checked", map[string]any{"class": "read", "ask": false})
}

func TestDBNotConnected(t *testing.T) {
	r := newRig(t)
	m := r.mcp()
	m.wantError(m.call("list_connections", map[string]any{}), "Jeansh is not connected")
	m.wantError(m.query("shop", "select 1"), "Jeansh is not connected")
}

// With nothing allowed, the first use asks every device; the first pick wins
// and is what the host keeps.
func TestDBPickFirstAnswerWins(t *testing.T) {
	r := newRig(t)
	conns := []map[string]any{summary(fpShop, "shop"), summary(fpLogs, "logs")}
	mac, phone := r.two(conns...)
	m := r.mcp()
	n := m.call("list_connections", map[string]any{})
	onMac, onPhone := mac.expect("pick"), phone.expect("pick")
	if onMac["id"] != onPhone["id"] || onMac["tab"] != "t" {
		t.Fatalf("not the same card: %v %v", onMac, onPhone)
	}
	phone.reply(onPhone, "picked", map[string]any{"allow": true, "scope": "agent", "connections": []map[string]any{
		descriptor(fpShop, "shop"), descriptor(fpMove, "not on this device")}})
	phone.expect("go")
	mac.expect("answered")
	// A second answer to a card that is closed changes nothing.
	mac.reply(onMac, "picked", map[string]any{"allow": true, "scope": "workspace", "connections": []map[string]any{descriptor(fpLogs, "logs")}})
	phone.expect("grants")
	mac.expect("grants")
	text, failed := m.result(n)
	if failed || !strings.Contains(text, `"id":"1111111111111111"`) || !strings.Contains(text, `"available":true`) {
		t.Fatalf("list: %s", text)
	}
	for _, secret := range []string{"db.internal", "admin_login", "logs", "not on this device"} {
		if strings.Contains(text, secret) {
			t.Errorf("the list gives away %q: %s", secret, text)
		}
	}
	g := r.grants()
	if len(g.Workspace) != 0 || len(g.Agents["t"]) != 1 || g.Agents["t"][0].FP != fpShop || !strings.Contains(g.Path, "w.json") {
		t.Fatalf("kept: %+v", g)
	}
	mac.quiet()
}

func TestDBPickNotNow(t *testing.T) {
	r := newRig(t)
	mac, phone := r.two(summary(fpShop, "shop"))
	m := r.mcp()
	n := m.query("shop", "select 1")
	card := mac.expect("pick")
	phone.expect("pick")
	if w := card["wanted"].([]any); len(w) != 1 || w[0] != "shop" {
		t.Fatalf("wanted: %v", card)
	}
	mac.reply(card, "picked", map[string]any{"allow": false})
	phone.expect("answered")
	m.wantError(n, "The user did not allow it")
	if g := r.grants(); len(g.Agents) != 0 || len(g.Workspace) != 0 {
		t.Fatalf("kept after Not now: %+v", g)
	}
	m.wantError(m.query("nosuch", "select 1"), `No database called "nosuch" can be used. Call list_connections to see the ones you may use.`)
}

// A read runs on the device used last, with every mask, and what comes back is
// held to the caps whatever the device sent.
func TestDBReadOnTheDeviceUsedLast(t *testing.T) {
	r := newRig(t)
	mac, phone := r.two(summary(fpShop, "shop"))
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	phone.expect("grants")
	m := r.mcp()

	n := m.query("SHOP", "select * from users")
	check := phone.expect("check")
	if check["statement"] != "select * from users" || check["fp"] != fpShop || check["op"] != "query" || check["mode"] != "default" {
		t.Fatalf("check: %v", check)
	}
	read(phone, check)
	run := phone.expect("run")
	if run["max_rows"] != float64(200) || run["mask"].([]any)[0] != "password" || run["id"] == check["id"] {
		t.Fatalf("run: %v", run)
	}
	rows := [][]any{}
	for i := 0; i < 250; i++ {
		rows = append(rows, []any{i, "x"})
	}
	rows[0] = []any{json.Number("9223372036854775807"), strings.Repeat("y", 5000)}
	phone.reply(run, "result", map[string]any{"ok": true, "result": map[string]any{"rows": rows, "row_count": 250, "ran_on": "phone"}})
	text, failed := m.result(n)
	var got struct {
		Rows      [][]any `json:"rows"`
		RowCount  int     `json:"row_count"`
		Truncated bool    `json:"truncated"`
		RanOn     string  `json:"ran_on"`
	}
	if failed || json.Unmarshal([]byte(text), &got) != nil {
		t.Fatalf("result: %v %.200s", failed, text)
	}
	if len(got.Rows) != 200 || got.RowCount != 250 || !got.Truncated || got.RanOn != "phone" {
		t.Errorf("%d rows, count %d, truncated %v, ran on %q", len(got.Rows), got.RowCount, got.Truncated, got.RanOn)
	}
	if n := len([]rune(got.Rows[0][1].(string))); n != 2001 {
		t.Errorf("long value: %d characters", n)
	}
	if !strings.Contains(text, "9223372036854775807") {
		t.Errorf("a 64-bit number lost digits: %.100s", text)
	}
	mac.quiet()

	// Used last now: the mac.
	mac.say(map[string]any{"t": "active"})
	time.Sleep(200 * time.Millisecond)
	n = m.query("1111111111111111", "select 2")
	read(mac, mac.expect("check"))
	run = mac.expect("run")
	wide := [][]any{}
	for i := 0; i < 200; i++ {
		wide = append(wide, []any{strings.Repeat("z", 1000)})
	}
	mac.reply(run, "result", map[string]any{"ok": true, "result": map[string]any{"rows": wide, "row_count": 200}})
	text, _ = m.result(n)
	if len(text) > maxDBChars || !strings.Contains(text, `"truncated":true`) || strings.Count(text, "zzzz") == 0 {
		t.Errorf("%d characters", len(text))
	}
	phone.quiet()

	// The device's own refusal and error reach claude.
	n = m.query("shop", "delete from users")
	mac.reply(mac.expect("check"), "checked", map[string]any{"class": "write", "refused": "shop is read-only"})
	m.wantError(n, "Jeansh refused: shop is read-only")
	n = m.query("shop", "selec")
	read(mac, mac.expect("check"))
	mac.reply(mac.expect("run"), "result", map[string]any{"ok": false, "error": "syntax error at selec"})
	m.wantError(n, "syntax error at selec")
}

// A write always asks, whatever the device's `ask` says, and only the device
// whose Allow was first is told to run it.
func TestDBWriteRunsOnceOnTheFirstAllow(t *testing.T) {
	r := newRig(t)
	mac, phone := r.two(summary(fpShop, "shop"))
	r.grant("t", fpShop, "shop")
	mac.expect("grants")
	phone.expect("grants")
	m := r.mcp()
	n := m.query("shop", "update users set x=1")
	phone.reply(phone.expect("check"), "checked", map[string]any{"class": "write", "ask": false, "impact": "≈412 rows", "safe": "3 · STAGING", "danger": true})
	onMac, onPhone := mac.expect("ask"), phone.expect("ask")
	if onMac["kind"] != "write" || onMac["statement"] != "update users set x=1" || onMac["impact"] != "≈412 rows" || onMac["danger"] != true {
		t.Fatalf("ask: %v", onMac)
	}
	// Both tap Allow; the mac's arrives first.
	mac.reply(onMac, "answer", map[string]any{"allow": true})
	time.Sleep(200 * time.Millisecond)
	phone.reply(onPhone, "answer", map[string]any{"allow": true})
	mac.expect("go")
	phone.expect("answered")
	phone.quiet()
	mac.reply(onMac, "result", map[string]any{"ok": true, "result": map[string]any{"affected": 412}})
	if text, failed := m.result(n); failed || text != `{"affected":412}` {
		t.Fatalf("%v %s", failed, text)
	}
	// The one that did not answer is told how it ended.
	o := phone.expect("outcome")
	if o["id"] != onPhone["id"] || o["allowed"] != true || o["affected"] != float64(412) || o["ms"] == nil || o["error"] != nil {
		t.Fatalf("outcome: %v", o)
	}
	mac.quiet()

	// A Deny from the other device closes it too.
	n = m.query("shop", "drop table users")
	phone.reply(phone.expect("check"), "checked", map[string]any{"class": "write"})
	onPhone = phone.expect("ask")
	mac.expect("ask")
	phone.reply(onPhone, "answer", map[string]any{"allow": false})
	mac.expect("answered")
	if o := mac.expect("outcome"); o["allowed"] != false || o["affected"] != nil {
		t.Fatalf("denied outcome: %v", o)
	}
	m.wantError(n, "Denied by the user")

	// A statement that failed says why.
	n = m.query("shop", "update nowhere set x=1")
	phone.reply(phone.expect("check"), "checked", map[string]any{"class": "write"})
	onPhone = phone.expect("ask")
	mac.expect("ask")
	phone.reply(onPhone, "answer", map[string]any{"allow": true})
	mac.expect("answered")
	phone.expect("go")
	phone.reply(onPhone, "result", map[string]any{"ok": false, "error": "no such table"})
	m.wantError(n, "no such table")
	if o := mac.expect("outcome"); o["allowed"] != true || o["error"] != "no such table" || o["affected"] != nil {
		t.Fatalf("failed outcome: %v", o)
	}
}

// The device that was told to run it goes away: claude is not told it failed,
// only that nobody knows.
func TestDBWinnerGone(t *testing.T) {
	r := newRig(t)
	mac, phone := r.two(summary(fpShop, "shop"))
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	phone.expect("grants")
	m := r.mcp()
	n := m.query("shop", "delete from users")
	phone.reply(phone.expect("check"), "checked", map[string]any{"class": "write"})
	card := phone.expect("ask")
	mac.expect("ask")
	phone.reply(card, "answer", map[string]any{"allow": true})
	phone.expect("go")
	mac.expect("answered")
	phone.in.Close()
	got, failed := m.result(n)
	if !failed || !strings.Contains(got, "may or may not have run") {
		t.Fatalf("%v %s", failed, got)
	}
	if o := mac.expect("outcome"); o["allowed"] != true || !strings.Contains(o["error"].(string), "may or may not have run") {
		t.Fatalf("outcome: %v", o)
	}
}

// A read a device wants a tap for, and a `run` it then refuses to run untapped.
func TestDBNeedsAsk(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	m := r.mcp()
	n := m.call("schema", map[string]any{"connection": "shop", "table": "users"})
	read(mac, mac.expect("check"))
	mac.reply(mac.expect("run"), "needs_ask", nil)
	card := mac.expect("ask")
	if card["kind"] != "read" || card["statement"] != "schema of users" {
		t.Fatalf("%v", card)
	}
	mac.reply(card, "answer", map[string]any{"allow": true})
	mac.expect("go")
	mac.reply(card, "result", map[string]any{"ok": true, "result": map[string]any{"schema": map[string]any{"users": []string{"id"}}}})
	if text, failed := m.result(n); failed || !strings.Contains(text, `"id"`) {
		t.Fatalf("%v %s", failed, text)
	}
}

// A device whose own user has not allowed it does not count: the one that did
// runs the call, with no card.
func TestDBOwnGrantOnly(t *testing.T) {
	r := newRig(t)
	mac, phone := r.two(summary(fpShop, "shop"))
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	phone.expect("grants")
	m := r.mcp()
	n := m.query("shop", "select 1")
	phone.reply(phone.expect("check"), "checked", map[string]any{"class": "read", "confirm": true})
	read(mac, mac.expect("check"))
	mac.reply(mac.expect("run"), "result", map[string]any{"ok": true, "result": map[string]any{"rows": []any{}}})
	if _, failed := m.result(n); failed {
		t.Fatal("failed")
	}
	phone.quiet()
}

// No connected device has its own user's grant: every one that has the
// connection is asked "Allow it here too?", the first Allow records it there
// and that device runs the call.
func TestDBAllowItHereToo(t *testing.T) {
	r := newRig(t)
	mac, phone := r.two(summary(fpShop, "shop"))
	laptop := r.device("laptop", []map[string]any{summary(fpLogs, "logs")})
	r.waitBridges(3)
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	phone.expect("grants")
	laptop.expect("grants")
	m := r.mcp()
	n := m.query("shop", "select 1")
	unconfirmed := map[string]any{"class": "read", "confirm": true}
	phone.reply(phone.expect("check"), "checked", unconfirmed)
	mac.reply(mac.expect("check"), "checked", unconfirmed)
	onMac, onPhone := mac.expect("pick"), phone.expect("pick")
	if onMac["here"] != true || onMac["id"] != onPhone["id"] {
		t.Fatalf("%v", onMac)
	}
	laptop.quiet()
	// The mac, not the one used last, is the first to allow it.
	mac.reply(onMac, "picked", map[string]any{"allow": true, "scope": "workspace", "connections": []map[string]any{descriptor(fpShop, "shop")}})
	mac.expect("go")
	phone.expect("answered")
	phone.expect("grants")
	mac.expect("grants")
	read(mac, mac.expect("check"))
	mac.reply(mac.expect("run"), "result", map[string]any{"ok": true, "result": map[string]any{"rows": []any{}}})
	if _, failed := m.result(n); failed {
		t.Fatal("refused after the pick")
	}
	phone.quiet()

	// A device that still says it was not allowed there does not run it.
	n = m.query("shop", "delete from users")
	phone.reply(phone.expect("check"), "checked", unconfirmed)
	mac.reply(mac.expect("check"), "checked", unconfirmed)
	onMac = mac.expect("pick")
	mac.reply(onMac, "picked", map[string]any{"allow": true, "connections": []map[string]any{descriptor(fpShop, "shop")}})
	mac.expect("go")
	mac.expect("grants")
	mac.reply(mac.expect("check"), "checked", unconfirmed)
	m.wantError(n, "The user did not allow it")
}

// Never on a device beats the grant; another device that has it still serves.
func TestDBNever(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{}, fpShop)
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	m := r.mcp()
	m.wantError(m.query("shop", "select 1"), "Jeansh refused: that database is set to Never for AI access")
	mac.quiet()
	// Even one that lists it as well is left alone.
	both := r.device("both", []map[string]any{summary(fpShop, "shop")}, fpShop)
	r.waitBridges(2)
	m.wantError(m.query("shop", "select 1"), "Jeansh refused: that database is set to Never for AI access")
	both.quiet()
	phone := r.device("phone", []map[string]any{summary(fpShop, "shop")})
	r.waitBridges(3)
	n := m.query("shop", "delete from users")
	phone.reply(phone.expect("check"), "checked", map[string]any{"class": "write"})
	card := phone.expect("ask")
	mac.quiet()
	phone.reply(card, "answer", map[string]any{"allow": false})
	m.wantError(n, "Denied by the user")
}

// Allowed, but no connected device has it: the card asks to set it up, and the
// call goes on once one does.
func TestDBSetUpNow(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpLogs, "logs")})
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	m := r.mcp()
	n := m.query("shop", "select 1")
	card := mac.expect("setup")
	if d := card["descriptor"].(map[string]any); d["host"] != "db.internal" || d["mask"] != nil {
		t.Fatalf("descriptor: %v", d)
	}
	// Ready without having it is no answer.
	mac.reply(card, "ready", nil)
	mac.quiet()
	mac.say(map[string]any{"t": "connections", "connections": []map[string]any{summary(fpShop, "shop")}})
	mac.expect("answered")
	read(mac, mac.expect("check"))
	mac.reply(mac.expect("run"), "result", map[string]any{"ok": true, "result": map[string]any{"rows": []any{}}})
	if _, failed := m.result(n); failed {
		t.Fatal("failed after set up")
	}

	mac.say(map[string]any{"t": "connections", "connections": []map[string]any{}})
	time.Sleep(100 * time.Millisecond)
	n = m.query("shop", "select 1")
	card = mac.expect("setup")
	mac.reply(card, "answer", map[string]any{"allow": false})
	m.wantError(n, "Not available: this database's settings aren't on any connected device")
}

// The same name with other settings is not what was allowed.
func TestDBSameNameOtherSettings(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpMove, "shop")})
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	m := r.mcp()
	n := m.query("shop", "select 1")
	card := mac.expect("pick")
	d := card["differs"].([]any)[0].(map[string]any)
	if d["name"] != "shop" || d["granted"].(map[string]any)["fp"] != fpShop {
		t.Fatalf("differs: %v", card)
	}
	mac.reply(card, "picked", map[string]any{"allow": false})
	m.wantError(n, "The user did not allow it")

	n = m.query("shop", "select 1")
	card = mac.expect("pick")
	mac.reply(card, "picked", map[string]any{"allow": true, "scope": "agent", "connections": []map[string]any{descriptor(fpMove, "shop")}})
	mac.expect("go")
	mac.expect("grants")
	check := mac.expect("check")
	if check["fp"] != fpMove {
		t.Fatalf("ran on the old settings: %v", check)
	}
	mac.reply(check, "checked", map[string]any{"class": "read", "refused": "no"})
	m.wantError(n, "Jeansh refused: no")
}

// claude gives up (Stop): the card is withdrawn and no answer is written.
func TestDBCancelled(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	m := r.mcp()
	n := m.query("shop", "delete from users")
	mac.reply(mac.expect("check"), "checked", map[string]any{"class": "write"})
	card := mac.expect("ask")
	m.say(map[string]any{"jsonrpc": "2.0", "method": "notifications/cancelled", "params": map[string]any{"requestId": n}})
	if got := mac.expect("cancelled"); got["id"] != card["id"] {
		t.Fatalf("%v", got)
	}
	mac.reply(card, "answer", map[string]any{"allow": true})
	mac.quiet()
	m.quiet()
}

// A device that connects while a card waits gets it, and the card is withdrawn
// when no device has been there for a while.
func TestDBCardFollowsDevices(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_DB_GRACE=700ms")
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	m := r.mcp()
	n := m.call("list_connections", map[string]any{})
	mac.expect("pick")
	phone := r.device("phone", []map[string]any{summary(fpShop, "shop")})
	phone.expect("pick")
	mac.in.Close()
	phone.in.Close()
	m.wantError(n, "Jeansh is not connected")
}

func TestDBProgressWhileWaiting(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_DB_PROGRESS=100ms")
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	m := r.mcp()
	m.say(map[string]any{"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": map[string]any{
		"name": "list_connections", "arguments": map[string]any{}, "_meta": map[string]any{"progressToken": 3}}})
	mac.expect("pick")
	got := m.next()
	if got["method"] != "notifications/progress" || got["params"].(map[string]any)["progressToken"] != float64(3) {
		t.Fatalf("%v", got)
	}
}

// The card is in the agent's log, the agent shows as waiting, and both go when
// it is answered or claude is gone.
func TestDBCardInTheAgentLog(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	a := r.attach("tablet")
	m := r.mcp()
	n := m.query("shop", "delete from users")
	check := mac.expect("check")
	sid, _ := check["session"].(string)
	if sid == "" {
		t.Fatalf("no session: %v", check)
	}
	mac.reply(check, "checked", map[string]any{"class": "write"})
	card := mac.expect("ask")
	ev := awaitType(t, a, "relay:db_ask")
	if ev.Ev["request_id"] != "db-"+card["id"].(string) || ev.Ev["statement"] != "delete from users" || ev.Ev["kind"] != "write" {
		t.Fatalf("log: %v", ev.Ev)
	}
	if out, _ := r.run(nil, "list"); !strings.Contains(out, `"asking":1`) {
		t.Errorf("not shown as waiting: %s", out)
	}
	mac.reply(card, "answer", map[string]any{"allow": false})
	m.wantError(n, "Denied by the user")
	if ev = awaitType(t, a, "relay:answered"); ev.Ev["by"] != "mac" || ev.Ev["request_id"] != "db-"+card["id"].(string) {
		t.Fatalf("answered: %v", ev.Ev)
	}
}

// Grants go with their agent and their workspace, and only then.
func TestDBGrantsGoWithTheirAgent(t *testing.T) {
	r := newRig(t)
	put := func(tabs ...string) {
		list := []map[string]any{}
		for _, id := range tabs {
			list = append(list, map[string]any{"id": id, "name": id, "session": nil})
		}
		b, _ := json.Marshal(map[string]any{"v": 2, "id": "w", "name": "W", "by": "t",
			"projects": []map[string]any{{"id": "p", "name": "P", "path": "/tmp", "tabs": list}}})
		if out, code := r.run(b, "ws", "put", "w"); code != 0 {
			t.Fatalf("ws put: %s", out)
		}
	}
	put("t", "u")
	r.grant("", fpShop, "shop")
	r.grant("t", fpLogs, "logs")
	r.grant("u", fpMove, "move")
	r.grant("new", fpShop, "shop") // not listed yet: kept
	put("t")
	g := r.grants()
	if len(g.Agents["t"]) != 1 || len(g.Agents["u"]) != 0 || len(g.Agents["new"]) != 1 || len(g.Workspace) != 1 {
		t.Fatalf("after put: %+v", g.Agents)
	}
	if out, code := r.run(nil, "db", "revoke", "--ws", "w", "--tab", "t", "--fp", fpLogs); code != 0 {
		t.Fatal(out)
	}
	if g = r.grants(); len(g.Agents["t"]) != 0 || len(g.Workspace) != 1 {
		t.Fatalf("after revoke: %+v", g)
	}
	r.run(nil, "ws", "delete", "w")
	if g = r.grants(); len(g.Workspace) != 0 || len(g.Agents) != 0 {
		t.Fatalf("after delete: %+v", g)
	}
	// A line written into the file by hand that is not a connection is ignored.
	if _, code := r.run([]byte(`{"fp":"x","name":"a","engine":"postgres"}`), "db", "grant", "--ws", "w"); code == 0 {
		t.Error("a bad fingerprint was kept")
	}
}

func filepathWalk(root string, f func(string)) {
	filepath.WalkDir(root, func(p string, _ fs.DirEntry, err error) error {
		if err == nil {
			f(p)
		}
		return nil
	})
}

func awaitType(t *testing.T, a *attached, typ string) env {
	t.Helper()
	e, ok := a.wait(func(e env) bool { return e.typ() == typ }, 10*time.Second)
	if !ok {
		t.Fatalf("no %s in the log", typ)
	}
	return e
}

// The whole way: the relay gives its claude the server, claude calls it, the
// device answers, and the tool's result is in the conversation every device
// sees.
func TestDBThroughARealAgent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	a := r.attach("tablet")
	awaitType(t, a, "relay:live")
	a.user(`MCP jeansh-db query {"connection":"shop","statement":"select id from orders"}`)

	card := mac.expect("pick")
	awaitType(t, a, "relay:db_ask")
	mac.reply(card, "picked", map[string]any{"allow": true, "scope": "workspace", "connections": []map[string]any{descriptor(fpShop, "shop")}})
	mac.expect("go")
	mac.expect("grants")
	check := mac.expect("check")
	if check["session"] == "" || check["statement"] != "select id from orders" {
		t.Fatalf("check: %v", check)
	}
	read(mac, check)
	mac.reply(mac.expect("run"), "result", map[string]any{"ok": true, "result": map[string]any{"rows": [][]any{{1042}}}})
	res, ok := a.wait(func(e env) bool {
		b, _ := json.Marshal(e.Ev)
		return e.typ() == "user" && strings.Contains(string(b), "tool_result") && strings.Contains(string(b), "1042")
	}, 10*time.Second)
	if !ok {
		t.Fatalf("no tool result in the conversation: %v", res)
	}
}

// The server can be turned off for a host.
func TestDBOff(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_DB=off")
	r.start("w", "t")
	a := r.attach("tablet")
	awaitType(t, a, "relay:live")
	a.user(`MCP jeansh-db list_connections {}`)
	if _, ok := a.wait(func(e env) bool {
		b, _ := json.Marshal(e.Ev)
		return strings.Contains(string(b), "no such MCP server")
	}, 10*time.Second); !ok {
		t.Fatal("claude still got the server")
	}
}

// Another agent's grant is not this one's: it asks.
func TestDBAnotherAgentsGrant(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	r.grant("u", fpShop, "shop")
	mac.expect("grants")
	m := r.mcp()
	n := m.query("shop", "select 1")
	mac.reply(mac.expect("pick"), "picked", map[string]any{"allow": false})
	m.wantError(n, "The user did not allow it")
}

// A device without the database shows the card and can only say no: its Allow
// is not an answer.
func TestDBAllowFromADeviceWithoutIt(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	other := r.device("laptop", []map[string]any{summary(fpLogs, "logs")})
	r.waitBridges(2)
	r.grant("", fpShop, "shop")
	mac.expect("grants")
	other.expect("grants")
	m := r.mcp()
	n := m.query("shop", "delete from users")
	mac.reply(mac.expect("check"), "checked", map[string]any{"class": "write"})
	onMac, onOther := mac.expect("ask"), other.expect("ask")
	other.reply(onOther, "answer", map[string]any{"allow": true})
	other.quiet()
	mac.reply(onMac, "answer", map[string]any{"allow": true})
	mac.expect("go")
	other.expect("answered")
	mac.reply(onMac, "result", map[string]any{"ok": true, "result": map[string]any{"affected": 1}})
	if _, failed := m.result(n); failed {
		t.Fatal("failed")
	}
}

// An mcp-db that dies with a card up (claude killed) leaves no card behind.
func TestDBAskerDies(t *testing.T) {
	r := newRig(t)
	mac := r.device("mac", []map[string]any{summary(fpShop, "shop")})
	m := r.mcp()
	m.call("list_connections", map[string]any{})
	card := mac.expect("pick")
	m.cmd.Process.Kill()
	if got := mac.expect("cancelled"); got["id"] != card["id"] {
		t.Fatalf("%v", got)
	}
}
