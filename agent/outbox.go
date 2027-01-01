package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Persistent prompt outbox (#1402): prompts submitted while rate-limited (or
// explicitly added via jeansh_outbox_add) are persisted in outbox.json and
// delivered sequentially (FIFO, one item per turn) once the rate limit resets
// or when the user clicks "Send now" (including after switching backends).

const outboxFile = "outbox.json"

type outboxItem struct {
	ID          string            `json:"id"`
	Text        string            `json:"text"`
	Attachments []json.RawMessage `json:"attachments,omitempty"`
	CreatedAt   int64             `json:"created_at"` // unix ms
	By          string            `json:"by,omitempty"`
}

// loadOutbox restores queued prompts from outbox.json on relay startup.
func (s *server) loadOutbox() {
	b, err := readFileRetry(filepath.Join(s.dir, outboxFile))
	if err != nil {
		return
	}
	var items []outboxItem
	if json.Unmarshal(b, &items) != nil {
		return
	}
	clean := make([]outboxItem, 0, len(items))
	for _, it := range items {
		if it.ID == "" {
			it.ID = uuidV4()
		}
		if strings.TrimSpace(it.Text) == "" && len(it.Attachments) == 0 {
			continue
		}
		clean = append(clean, it)
	}
	s.outbox = clean
	if len(clean) == 0 {
		os.Remove(filepath.Join(s.dir, outboxFile))
		s.outboxSaved = ""
		return
	}
	raw, _ := json.Marshal(clean)
	s.outboxSaved = string(raw)
}

func (s *server) saveOutboxLocked() {
	if s.dir == "" {
		return
	}
	path := filepath.Join(s.dir, outboxFile)
	if len(s.outbox) == 0 {
		if s.outboxSaved != "" {
			s.outboxSaved = ""
			os.Remove(path)
		}
		return
	}
	raw, err := json.Marshal(s.outbox)
	if err != nil {
		return
	}
	str := string(raw)
	if str == s.outboxSaved {
		return
	}
	s.outboxSaved = str
	_ = writeFileAtomic(path, append(raw, '\n'))
}

// outboxEventLocked builds the relay broadcast for the current outbox state.
// Large inline image payloads in attachments are omitted from the broadcast
// (preserving the full bytes in outbox.json for delivery).
func (s *server) outboxEventLocked() map[string]any {
	items := make([]outboxItem, 0, len(s.outbox))
	for _, it := range s.outbox {
		cp := outboxItem{
			ID:        it.ID,
			Text:      it.Text,
			CreatedAt: it.CreatedAt,
			By:        it.By,
		}
		if len(it.Attachments) > 0 {
			cp.Attachments = compactOutboxAttachments(it.Attachments)
		}
		items = append(items, cp)
	}
	ev := map[string]any{
		"relay": "outbox",
		"items": items,
	}
	if s.outboxInFlight != "" {
		ev["sending"] = s.outboxInFlight
	}
	return ev
}

func compactOutboxAttachments(atts []json.RawMessage) []json.RawMessage {
	out := make([]json.RawMessage, 0, len(atts))
	for _, raw := range atts {
		if len(raw) <= userEchoLimit {
			out = append(out, raw)
			continue
		}
		var blk map[string]any
		if json.Unmarshal(raw, &blk) == nil && blk["type"] == "image" {
			if src, ok := blk["source"].(map[string]any); ok {
				if data, _ := src["data"].(string); data != "" {
					if ref, ok := savePicture(data); ok {
						src["ref"] = ref
					}
					src["data"] = ""
					src["omitted"] = true
				}
			}
			if b, err := json.Marshal(blk); err == nil {
				out = append(out, b)
				continue
			}
		}
		out = append(out, json.RawMessage(`{"type":"attachment","omitted":true}`))
	}
	return out
}

func (s *server) syncOutboxLocked() {
	s.saveOutboxLocked()
	s.emitRelayLocked(s.outboxEventLocked())
}

// extractUserPrompt parses a wire user message line into text, non-text
// attachment blocks, and optional uuid.
func extractUserPrompt(line []byte) (id, text string, attachments []json.RawMessage) {
	var msg struct {
		UUID    string `json:"uuid"`
		Message struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &msg) != nil {
		return "", "", nil
	}
	id = msg.UUID
	var str string
	if json.Unmarshal(msg.Message.Content, &str) == nil {
		return id, strings.TrimSpace(str), nil
	}
	var blocks []json.RawMessage
	if json.Unmarshal(msg.Message.Content, &blocks) == nil {
		var parts []string
		for _, blk := range blocks {
			var probe struct {
				Type string `json:"type"`
				Text string `json:"text"`
			}
			if json.Unmarshal(blk, &probe) == nil && probe.Type == "text" {
				if t := strings.TrimSpace(probe.Text); t != "" {
					parts = append(parts, t)
				}
			} else if len(blk) > 0 {
				attachments = append(attachments, append(json.RawMessage(nil), blk...))
			}
		}
		return id, strings.Join(parts, "\n"), attachments
	}
	return id, "", nil
}

// buildOutboxUserLine constructs the stream-json user message line for delivery.
func buildOutboxUserLine(it outboxItem) []byte {
	var content any
	if len(it.Attachments) == 0 {
		content = it.Text
	} else {
		blocks := make([]any, 0, len(it.Attachments)+1)
		for _, att := range it.Attachments {
			blocks = append(blocks, att)
		}
		if it.Text != "" {
			blocks = append(blocks, map[string]any{"type": "text", "text": it.Text})
		}
		content = blocks
	}
	b, _ := json.Marshal(map[string]any{
		"type": "user",
		"uuid": uuidV4(),
		"message": map[string]any{
			"role":    "user",
			"content": content,
		},
	})
	return b
}

// enqueueOutboxFromUserLocked parses a user wire line and appends it to the
// persistent outbox instead of sending it to a rate-limited backend.
func (s *server) enqueueOutboxFromUserLocked(by string, line []byte) bool {
	id, text, atts := extractUserPrompt(line)
	if text == "" && len(atts) == 0 {
		return false
	}
	if id == "" || s.outboxIndexLocked(id) >= 0 {
		id = uuidV4()
	}
	s.outbox = append(s.outbox, outboxItem{
		ID:          id,
		Text:        text,
		Attachments: atts,
		CreatedAt:   s.timeNow().UnixMilli(),
		By:          by,
	})
	s.syncOutboxLocked()
	return true
}

func (s *server) outboxIndexLocked(id string) int {
	for i, it := range s.outbox {
		if it.ID == id {
			return i
		}
	}
	return -1
}

// outboxAdd handles the explicit jeansh_outbox_add control command.
func (s *server) outboxAdd(c *client, id, text string, attachments []json.RawMessage) {
	reject := func(why string) {
		if c != nil {
			s.sendTo(c, map[string]any{"relay": "rejected", "reason": why})
		}
	}
	text = strings.TrimSpace(text)
	if text == "" && len(attachments) == 0 {
		reject("queued prompt cannot be empty")
		return
	}
	s.mu.Lock()
	if s.stopping.Load() || s.state == "exited" {
		s.mu.Unlock()
		reject("claude is not running; start --resume brings it back")
		return
	}
	if id == "" || !plain(id, 128) || s.outboxIndexLocked(id) >= 0 {
		id = uuidV4()
	}
	by := "client"
	if c != nil && c.label != "" {
		by = c.label
	}
	var atts []json.RawMessage
	for _, a := range attachments {
		if len(a) > 0 && json.Valid(a) {
			atts = append(atts, append(json.RawMessage(nil), a...))
		}
	}
	s.outbox = append(s.outbox, outboxItem{
		ID:          id,
		Text:        text,
		Attachments: atts,
		CreatedAt:   s.timeNow().UnixMilli(),
		By:          by,
	})
	s.syncOutboxLocked()
	s.mu.Unlock()
}

// outboxEdit handles jeansh_outbox_edit.
func (s *server) outboxEdit(c *client, id, text string) {
	reject := func(why string) {
		if c != nil {
			s.sendTo(c, map[string]any{"relay": "rejected", "reason": why})
		}
	}
	text = strings.TrimSpace(text)
	s.mu.Lock()
	idx := s.outboxIndexLocked(id)
	if idx < 0 {
		s.mu.Unlock()
		reject("outbox item not found")
		return
	}
	if s.outboxInFlight == id {
		s.mu.Unlock()
		reject("outbox item is currently being delivered")
		return
	}
	if text == "" && len(s.outbox[idx].Attachments) == 0 {
		s.mu.Unlock()
		reject("queued prompt cannot be empty")
		return
	}
	s.outbox[idx].Text = text
	s.syncOutboxLocked()
	s.mu.Unlock()
}

// outboxRemove handles jeansh_outbox_remove.
func (s *server) outboxRemove(c *client, id string) {
	reject := func(why string) {
		if c != nil {
			s.sendTo(c, map[string]any{"relay": "rejected", "reason": why})
		}
	}
	s.mu.Lock()
	idx := s.outboxIndexLocked(id)
	if idx < 0 {
		s.mu.Unlock()
		reject("outbox item not found")
		return
	}
	if s.outboxInFlight == id {
		s.mu.Unlock()
		reject("outbox item is currently being delivered")
		return
	}
	s.outbox = append(s.outbox[:idx], s.outbox[idx+1:]...)
	if len(s.outbox) == 0 {
		s.outboxDraining = false
	}
	s.syncOutboxLocked()
	s.mu.Unlock()
}

// outboxSendNow handles jeansh_outbox_send_now. When id is provided, that item
// is promoted to the head of the queue; otherwise the current head is sent.
// Remaining queued items continue draining sequentially (one per turn).
func (s *server) outboxSendNow(c *client, id string) {
	reject := func(why string) {
		if c != nil {
			s.sendTo(c, map[string]any{"relay": "rejected", "reason": why})
		}
	}
	s.mu.Lock()
	if len(s.outbox) == 0 {
		s.mu.Unlock()
		reject("outbox is empty")
		return
	}
	if s.switching {
		s.mu.Unlock()
		reject("backend switch is in progress")
		return
	}
	if s.stopping.Load() || s.state == "exited" {
		s.mu.Unlock()
		reject("claude is not running; start --resume brings it back")
		return
	}
	if s.outboxInFlight != "" || s.turnActive || len(s.pending) > 0 || len(s.dbAsks) > 0 {
		s.mu.Unlock()
		reject("a turn is in progress")
		return
	}
	if id != "" {
		idx := s.outboxIndexLocked(id)
		if idx < 0 {
			s.mu.Unlock()
			reject("outbox item not found")
			return
		}
		if idx > 0 {
			item := s.outbox[idx]
			copy(s.outbox[1:idx+1], s.outbox[0:idx])
			s.outbox[0] = item
			s.saveOutboxLocked()
		}
	}
	if s.limit.Waiting {
		s.limit = heldLimit{Session: s.meta.SessionID, Backend: s.backendIDLocked()}
		s.limitSyncedLocked("continued")
	}
	s.outboxDraining = true
	var wire []byte
	if s.state == "running" {
		wire = s.deliverOutboxHeadLocked()
	} else if s.state == "sleeping" && !s.childAlive {
		s.limitWakeLocked()
	}
	s.mu.Unlock()
	if wire != nil {
		s.writeClaude(wire)
	}
}

// deliverOutboxHeadLocked prepares the head item of s.outbox for delivery to
// the running backend. The item remains at index 0 in outbox.json until its
// non-rate-limited result arrives so no prompt is ever lost.
func (s *server) deliverOutboxHeadLocked() []byte {
	if len(s.outbox) == 0 || s.outboxInFlight != "" {
		return nil
	}
	item := s.outbox[0]
	rawLine := buildOutboxUserLine(item)
	by := item.By
	if by == "" {
		by = "jeansh"
	}
	ev := map[string]any{"relay": "user", "by": by}
	if len(rawLine) <= userEchoLimit {
		ev["message"] = json.RawMessage(rawLine)
	} else if lean, ok := withoutImageData(rawLine); ok && len(lean) <= userEchoLimit {
		ev["message"] = json.RawMessage(lean)
	} else {
		ev["truncated"] = true
	}
	s.spoken = true
	s.outboxInFlight = item.ID
	s.emitRelayLocked(s.outboxEventLocked())
	s.emitRelayLocked(ev)
	s.recordLedgerUserLocked(s.seq, rawLine)
	userSeq := int64(s.seq)
	s.lastActive = time.Now()
	s.restoreHoldLocked()

	wireLine, res := s.prepareWireUserLineLocked(rawLine, userSeq)
	if res.NeedsFreshSession {
		s.rotateFreshSessionLocked(rawLine, userSeq)
		return nil
	}
	s.turnActive = true
	return wireLine
}

// outboxTickLocked advances sequential FIFO draining when the backend is free
// between turns (or after waking from sleep to drain).
func (s *server) outboxTickLocked() []byte {
	if !s.outboxDraining || s.outboxInFlight != "" || len(s.outbox) == 0 || s.limit.Waiting {
		return nil
	}
	if !s.limitFreeLocked() {
		return nil
	}
	if s.state == "running" {
		return s.deliverOutboxHeadLocked()
	}
	s.limitWakeLocked()
	return nil
}

// outboxResultLocked reconciles an in-flight outbox item when a main-turn
// result arrives. Must be called AFTER limitSeenLocked on the same result line.
func (s *server) outboxResultLocked(p *evProbe) {
	if p.ParentToolUseID != "" || p.Type != "result" || s.outboxInFlight == "" {
		return
	}
	inFlight := s.outboxInFlight
	s.outboxInFlight = ""

	// If the backend hit a rate limit again while delivering this item, KEEP
	// it at the head of outbox.json and pause draining until the new limit resets.
	if s.limit.Waiting {
		s.outboxDraining = false
		s.emitRelayLocked(s.outboxEventLocked())
		return
	}

	// Non-rate-limited result: remove the delivered item from outbox.json.
	if idx := s.outboxIndexLocked(inFlight); idx >= 0 {
		s.outbox = append(s.outbox[:idx], s.outbox[idx+1:]...)
	}
	// If the user interrupted this turn with Stop, stop draining further items.
	if s.intr != nil && !s.intr.sendNow {
		s.outboxDraining = false
	}
	if len(s.outbox) == 0 {
		s.outboxDraining = false
	}
	s.syncOutboxLocked()
}

// outboxOwedLocked keeps a sleeping relay alive while it is actively draining
// queued prompts.
func (s *server) outboxOwedLocked() bool {
	return s.outboxDraining && len(s.outbox) > 0
}
