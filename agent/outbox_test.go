package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// outboxClock is a cross-platform unit test harness for outbox + limit logic
// with a controllable clock and no external subprocesses.
type outboxClock struct {
	*server
	t   *testing.T
	now time.Time
}

func newOutboxClock(t *testing.T) *outboxClock {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("JEANSH_AGENT_LIMIT_DELAY", "0")
	resetHostIdleCache()
	t.Cleanup(resetHostIdleCache)
	c := &outboxClock{t: t, now: time.Unix(1_800_000_000, 0)}
	c.server = &server{
		dir:        t.TempDir(),
		meta:       &meta{SessionID: "5e55e55e-0000-4000-8000-000000000099", Backend: BackendClaude},
		maxLog:     defaultLogMax,
		state:      "running",
		childAlive: true,
		pending:    map[string]bool{},
		dbAsks:     map[string]bool{},
		clients:    map[*client]struct{}{},
		clock:      func() time.Time { return c.now },
	}
	if err := c.openLog(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if c.logF != nil {
			_ = c.logF.Close()
		}
	})
	return c
}

func (c *outboxClock) feed(v map[string]any) {
	b, _ := json.Marshal(v)
	var p evProbe
	if err := json.Unmarshal(b, &p); err != nil {
		c.t.Fatal(err)
	}
	c.mu.Lock()
	c.limitSeenLocked(b, &p)
	c.outboxResultLocked(&p)
	if p.Type == "result" {
		c.turnActive = false
	}
	c.mu.Unlock()
}

func (c *outboxClock) refuse(in time.Duration) {
	info := map[string]any{"status": "rejected", "rateLimitType": "five_hour"}
	if in != 0 {
		info["resetsAt"] = c.now.Add(in).Unix()
	}
	c.feed(map[string]any{"type": "rate_limit_event", "rate_limit_info": info})
	c.feed(map[string]any{
		"type":             "assistant",
		"error":            "rate_limit",
		"api_error_params": map[string]any{"rate_limit_info": info},
		"message":          map[string]any{"model": "<synthetic>"},
	})
	c.feed(map[string]any{"type": "result", "is_error": true, "api_error": "usage_limit_reached", "api_error_status": 429})
}

func (c *outboxClock) answer() {
	c.feed(map[string]any{"type": "assistant", "message": map[string]any{"model": "claude-x"}})
	c.feed(map[string]any{"type": "result", "subtype": "success"})
}

func (c *outboxClock) tick(after time.Duration) []byte {
	c.now = c.now.Add(after)
	c.mu.Lock()
	defer c.mu.Unlock()
	if w := c.limitTickLocked(); w != nil {
		return w
	}
	return c.outboxTickLocked()
}

func readDiskOutbox(t *testing.T, dir string) []outboxItem {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, outboxFile))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	var items []outboxItem
	if err := json.Unmarshal(b, &items); err != nil {
		t.Fatalf("invalid outbox.json: %v", err)
	}
	return items
}

func TestOutboxEnqueueWhileRateLimitedPersistsAndDoesNotForward(t *testing.T) {
	c := newOutboxClock(t)
	c.refuse(time.Hour)

	dev := &client{label: "MacBook", q: make(chan []byte, 32)}
	c.userInput(dev, []byte(`{"type":"user","message":{"role":"user","content":"first queued idea"}}`))
	c.userInput(dev, []byte(`{"type":"user","message":{"role":"user","content":"second queued idea"}}`))

	if c.turnActive {
		t.Fatal("user message while rate-limited must not start a turn")
	}
	items := readDiskOutbox(t, c.dir)
	if len(items) != 2 {
		t.Fatalf("expected 2 persisted outbox items, got %d", len(items))
	}
	if items[0].Text != "first queued idea" || items[0].By != "MacBook" || items[0].ID == "" || items[0].CreatedAt == 0 {
		t.Errorf("unexpected item 0: %+v", items[0])
	}
	if items[1].Text != "second queued idea" {
		t.Errorf("unexpected item 1: %+v", items[1])
	}
}

func TestOutboxSequentialFIFODeliveryAndReHitRateLimitPreservesHead(t *testing.T) {
	c := newOutboxClock(t)
	c.refuse(time.Hour)

	dev := &client{label: "Laptop", q: make(chan []byte, 32)}
	c.userInput(dev, []byte(`{"type":"user","message":{"role":"user","content":"prompt 1"}}`))
	c.userInput(dev, []byte(`{"type":"user","message":{"role":"user","content":"prompt 2"}}`))
	c.userInput(dev, []byte(`{"type":"user","message":{"role":"user","content":"prompt 3"}}`))

	// Before reset, nothing is delivered.
	if w := c.tick(30 * time.Minute); w != nil {
		t.Fatalf("delivered before reset: %s", w)
	}

	// At reset: only item 1 is delivered; item 2 waits for item 1's result.
	w1 := c.tick(30 * time.Minute)
	if w1 == nil {
		t.Fatal("expected item 1 to be delivered at reset")
	}
	_, text1, _ := extractUserPrompt(w1)
	if text1 != "prompt 1" {
		t.Fatalf("expected prompt 1, got %q", text1)
	}
	// Item 1 stays on disk while in-flight so no data is lost on crash/re-limit.
	if got := readDiskOutbox(t, c.dir); len(got) != 3 {
		t.Fatalf("expected 3 items while item 1 in-flight, got %d", len(got))
	}
	// Another tick while turnActive must NOT send item 2.
	if w := c.tick(time.Second); w != nil {
		t.Fatalf("item 2 delivered before item 1 finished: %s", w)
	}

	// Simulate hitting rate limit AGAIN while delivering item 1!
	c.refuse(time.Hour)
	if got := readDiskOutbox(t, c.dir); len(got) != 3 || got[0].Text != "prompt 1" {
		t.Fatalf("re-hitting rate limit must keep item 1 at head: %+v", got)
	}
	if c.outboxDraining {
		t.Fatal("draining must pause when rate limit is hit again")
	}
	if w := c.tick(10 * time.Minute); w != nil {
		t.Fatalf("delivered while paused for new rate limit: %s", w)
	}

	// Next reset: item 1 is retried!
	w1Retry := c.tick(50 * time.Minute)
	if w1Retry == nil {
		t.Fatal("expected item 1 retry on second reset")
	}
	_, text1Retry, _ := extractUserPrompt(w1Retry)
	if text1Retry != "prompt 1" {
		t.Fatalf("expected prompt 1 retry, got %q", text1Retry)
	}

	// Item 1 succeeds -> removed from outbox.json!
	c.answer()
	if got := readDiskOutbox(t, c.dir); len(got) != 2 || got[0].Text != "prompt 2" {
		t.Fatalf("after item 1 result, expected [prompt 2, prompt 3], got %+v", got)
	}

	// Next tick delivers item 2!
	w2 := c.tick(0)
	if w2 == nil {
		t.Fatal("expected item 2 to be delivered after item 1 completed")
	}
	_, text2, _ := extractUserPrompt(w2)
	if text2 != "prompt 2" {
		t.Fatalf("expected prompt 2, got %q", text2)
	}
	c.answer()

	// Next tick delivers item 3!
	w3 := c.tick(0)
	if w3 == nil {
		t.Fatal("expected item 3 to be delivered after item 2 completed")
	}
	_, text3, _ := extractUserPrompt(w3)
	if text3 != "prompt 3" {
		t.Fatalf("expected prompt 3, got %q", text3)
	}
	c.answer()

	// Outbox is now empty and outbox.json removed.
	if got := readDiskOutbox(t, c.dir); len(got) != 0 {
		t.Fatalf("expected empty outbox after all delivered, got %+v", got)
	}
	if _, err := os.Stat(filepath.Join(c.dir, outboxFile)); !os.IsNotExist(err) {
		t.Errorf("expected outbox.json to be removed when empty, err=%v", err)
	}
}

func TestOutboxPreservedAcrossBackendSwitch(t *testing.T) {
	c := newOutboxClock(t)
	c.refuse(time.Hour)

	dev := &client{label: "Desktop", q: make(chan []byte, 32)}
	c.userInput(dev, []byte(`{"type":"user","message":{"role":"user","content":"run tests on new backend"}}`))

	c.mu.Lock()
	c.cancelLimitForSwitchLocked()
	c.mu.Unlock()

	if c.limit.Waiting {
		t.Fatal("limit should be cleared on backend switch")
	}
	items := readDiskOutbox(t, c.dir)
	if len(items) != 1 || items[0].Text != "run tests on new backend" {
		t.Fatalf("outbox must be preserved across backend switch, got %+v", items)
	}
}

func TestOutboxTailStateRecordsLatestSnapshot(t *testing.T) {
	ts := newTailState()
	ts.see([]byte(`{"seq":1,"ev":{"relay":"outbox","items":[{"id":"o1","text":"hello","created_at":1000,"by":"A"}]},"ts":"2026-01-01T00:00:00Z"}`))
	ts.see([]byte(`{"seq":2,"ev":{"relay":"backend_switched","from":"claude","to":"agy"},"ts":"2026-01-01T00:00:01Z"}`))
	b := ts.banner()
	raw, ok := b["outbox"].(json.RawMessage)
	if !ok || len(raw) == 0 {
		t.Fatalf("expected outbox in tailState banner after backend switch, got %v", b["outbox"])
	}
	var ev struct {
		Items []outboxItem `json:"items"`
	}
	if err := json.Unmarshal(raw, &ev); err != nil || len(ev.Items) != 1 || ev.Items[0].ID != "o1" {
		t.Fatalf("unexpected outbox banner payload: %s", string(raw))
	}
}

func outboxLen(n int) func(env) bool {
	return func(e env) bool {
		if e.typ() != "relay:outbox" {
			return false
		}
		items, _ := e.Ev["items"].([]any)
		return len(items) == n
	}
}

func outboxFirstText(want string) func(env) bool {
	return func(e env) bool {
		if e.typ() != "relay:outbox" {
			return false
		}
		items, _ := e.Ev["items"].([]any)
		if len(items) == 0 {
			return false
		}
		m, _ := items[0].(map[string]any)
		return m["text"] == want
	}
}

func TestOutboxMultiClientEditDeleteAndSendNow(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_LIMIT_DELAY=0")
	r.start("w", "t")
	a, b := r.attach("A"), r.attach("B")
	a.mustWait("A attached", relayIs("live"))
	b.mustWait("B attached", relayIs("live"))

	a.user("LIMIT 60")
	a.mustWait("waiting", func(e env) bool { return e.typ() == "relay:limit" && e.Ev["state"] == "waiting" })

	// Enqueue two items while rate-limited: neither is forwarded to fake claude.
	a.user("SAY first prompt")
	a.mustWait("outbox 1", outboxLen(1))
	b.mustWait("B sees outbox 1", outboxLen(1))

	b.user("SAY second prompt")
	a.mustWait("A sees outbox 2", outboxLen(2))
	b.mustWait("B sees outbox 2", outboxLen(2))

	items := readDiskOutbox(t, r.agentDir("w", "t"))
	if len(items) != 2 {
		t.Fatalf("expected 2 items in outbox.json, got %d", len(items))
	}

	// Edit first item from B, verify A sees the update.
	b.send(map[string]any{"type": "jeansh_outbox_edit", "id": items[0].ID, "text": "SAY edited first"})
	a.mustWait("A sees edited text", outboxFirstText("SAY edited first"))

	// Delete second item from A, verify B sees length 1.
	a.send(map[string]any{"type": "jeansh_outbox_remove", "id": items[1].ID})
	b.mustWait("B sees outbox 1 after delete", outboxLen(1))

	// Late-attaching client C immediately receives the current outbox state.
	c := r.attach("C")
	c.mustWait("C sees edited item", outboxFirstText("SAY edited first"))

	// Send now delivers the queued item and clears outbox.json.
	b.send(map[string]any{"type": "jeansh_outbox_send_now", "id": items[0].ID})
	a.mustWait("delivered edited first", resultText("edited first"))
	a.mustWait("outbox drained", outboxLen(0))
}

func TestOutboxSurvivesRelayRestartAndAutoDrainsFIFO(t *testing.T) {
	r := newRig(t, "JEANSH_AGENT_LIMIT_DELAY=0")
	sid := r.start("w", "t")
	a := r.attach("A")
	a.mustWait("live", relayIs("live"))

	a.user("LIMIT 4")
	a.mustWait("waiting", func(e env) bool { return e.typ() == "relay:limit" && e.Ev["state"] == "waiting" })

	a.user("SAY alpha")
	a.mustWait("outbox 1", outboxLen(1))
	a.user("SAY beta")
	a.mustWait("outbox 2", outboxLen(2))

	// Restart the relay daemon before the rate limit resets.
	m, err := readMeta(r.agentDir("w", "t"))
	if err != nil {
		t.Fatal(err)
	}
	termDaemon(r.agentDir("w", "t"), m.Pid)
	waitFor(t, "relay to stop", 20*time.Second, func() bool { return !agentRunning(r.agentDir("w", "t")) })

	// outbox.json must survive relay shutdown.
	if items := readDiskOutbox(t, r.agentDir("w", "t")); len(items) != 2 {
		t.Fatalf("expected 2 items preserved across restart, got %d", len(items))
	}

	// Resume relay; once the limit resets, both prompts drain sequentially FIFO!
	r.start("w", "t", "--resume", sid)
	b := r.attach("B")
	b.mustWait("alpha delivered", resultText("alpha"))
	b.mustWait("beta delivered", resultText("beta"))
	b.mustWait("outbox empty", outboxLen(0))
}
