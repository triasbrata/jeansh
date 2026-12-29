package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync/atomic"
	"time"
)

// Who an agent talks with, derived from its session's transcript, which is
// where claude keeps both directions (no hook is needed, and it covers every
// sender and every agent, awake or woken):
//
//	in   a user line whose origin is {"kind":"peer","from":<sender>}: a message
//	     another Claude session sent to this one, with its `name` and `body`
//	     where claude writes them
//	out  an assistant tool_use of SendMessage whose `to` names a session, whose
//	     answer was not an error: a message this one sent
//
// `from` is what a reply is addressed to (a socket address for a session of the
// same machine), so a send to it belongs to the name it was seen with here.
//
// A message that claude holds or refuses (`crossSessionInbound`) is never
// written to the transcript and so is never listed.

const (
	peersTail       = 512 << 10
	peersCap        = 50
	peersPreviewMax = 200
	// What a session known only by its address is called.
	peersUnnamed = "Unnamed session"
)

type peerView struct {
	Name        string `json:"name"`
	Direction   string `json:"direction"` // in, out or both
	LastAt      int64  `json:"last_at"`   // unix ms of the newest message, either way
	Count       int    `json:"count"`     // messages seen, both ways
	LastPreview string `json:"last_preview"`
	UUID        string `json:"uuid,omitempty"` // the transcript line of the newest
	// The jeansh agent on this host that goes by that name, when exactly one
	// does: a name alone does not survive two agents sharing it.
	Ws  string `json:"ws,omitempty"`
	Tab string `json:"tab,omitempty"`
}

type peerMsg struct {
	name, from    string // name: who a send was to, or signed a message
	preview, uuid string
	at            int64
	in            bool
}

func peerPreview(s string) string {
	s = strings.NewReplacer("\r", " ", "\n", " ", "\t", " ").Replace(s)
	s = strings.Map(func(r rune) rune {
		if r < 0x20 || (r >= 0x7f && r < 0xa0) {
			return -1
		}
		return r
	}, s)
	s = strings.TrimSpace(s)
	if r := []rune(s); len(r) > peersPreviewMax {
		s = string(r[:peersPreviewMax])
	}
	return s
}

// unwrapPeer is a received message without what claude puts round it: a
// lead-in, a tag, and its own advice after the closing one.
func unwrapPeer(s string) string {
	for _, tag := range []string{"cross-session-message", "agent-message"} {
		_, rest, ok := strings.Cut(s, "<"+tag)
		if !ok {
			continue
		}
		if _, rest, ok = strings.Cut(rest, ">"); !ok {
			continue
		}
		if end := strings.LastIndex(rest, "</"+tag+">"); end >= 0 {
			rest = rest[:end]
		}
		return rest
	}
	return s
}

func isPeerAddress(s string) bool {
	return strings.HasPrefix(s, "uds:") || strings.HasPrefix(s, "bridge:")
}

// sendTarget is the receiver a SendMessage names: "name" or "name [ref]".
func sendTarget(to string) string {
	to = strings.TrimSpace(to)
	if i := strings.Index(to, " ["); i > 0 {
		to = strings.TrimSpace(to[:i])
	}
	if to == "*" || strings.ContainsAny(to, "\r\n") {
		return ""
	}
	return peerPreview(to)
}

func contentText(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var bl []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &bl) != nil {
		return ""
	}
	var out []string
	for _, b := range bl {
		if b.Type == "text" || b.Type == "" {
			out = append(out, b.Text)
		}
	}
	return strings.Join(out, "\n")
}

// scanPeers reads the tail of a transcript and lists the sessions this one
// exchanged messages with, newest first.
func scanPeers(transcript string) []peerView {
	f, err := os.Open(transcript)
	if err != nil {
		return nil
	}
	defer f.Close()
	b, err := readTail(f, peersTail)
	if err != nil {
		return nil
	}
	type call struct {
		msg peerMsg
	}
	calls := map[string]*call{} // tool_use id → the send, until its answer
	var msgs []*peerMsg
	var order []string
	for _, l := range bytes.Split(b, []byte("\n")) {
		isIn := bytes.Contains(l, []byte(`"peer"`)) && bytes.Contains(l, []byte(`"origin"`))
		isOut := bytes.Contains(l, []byte(`"SendMessage"`))
		isRes := len(calls) > 0 && bytes.Contains(l, []byte(`"tool_result"`))
		if !isIn && !isOut && !isRes {
			continue
		}
		var ev struct {
			Type      string `json:"type"`
			UUID      string `json:"uuid"`
			Timestamp string `json:"timestamp"`
			Origin    struct {
				Kind string `json:"kind"`
				From string `json:"from"`
				Name string `json:"name"`
				Body string `json:"body"`
			} `json:"origin"`
			Message struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(l, &ev) != nil {
			continue
		}
		at := int64(0)
		if t, err := time.Parse(time.RFC3339Nano, ev.Timestamp); err == nil {
			at = t.UnixMilli()
		}
		switch {
		case ev.Type == "user" && ev.Origin.Kind == "peer":
			m := &peerMsg{name: peerPreview(ev.Origin.Name), from: peerPreview(ev.Origin.From),
				preview: peerPreview(ev.Origin.Body), uuid: ev.UUID, at: at, in: true}
			if m.preview == "" {
				m.preview = peerPreview(unwrapPeer(contentText(ev.Message.Content)))
			}
			if m.name != "" || m.from != "" {
				msgs = append(msgs, m)
			}
		case ev.Type == "assistant":
			var blocks []struct {
				Type  string `json:"type"`
				ID    string `json:"id"`
				Name  string `json:"name"`
				Input struct {
					To      string          `json:"to"`
					Summary string          `json:"summary"`
					Message json.RawMessage `json:"message"`
				} `json:"input"`
			}
			if json.Unmarshal(ev.Message.Content, &blocks) != nil {
				continue
			}
			for _, bl := range blocks {
				if bl.Type != "tool_use" || bl.Name != "SendMessage" {
					continue
				}
				name := sendTarget(bl.Input.To)
				if name == "" {
					continue
				}
				text := contentText(bl.Input.Message)
				if text == "" {
					text = bl.Input.Summary
				}
				m := &peerMsg{name: name, preview: peerPreview(text), uuid: ev.UUID, at: at}
				calls[bl.ID] = &call{*m}
				order = append(order, bl.ID)
			}
		case ev.Type == "user" && isRes:
			var blocks []struct {
				Type      string `json:"type"`
				ToolUseID string `json:"tool_use_id"`
				IsError   bool   `json:"is_error"`
			}
			if json.Unmarshal(ev.Message.Content, &blocks) != nil {
				continue
			}
			for _, bl := range blocks {
				if bl.Type != "tool_result" {
					continue
				}
				if c, ok := calls[bl.ToolUseID]; ok {
					delete(calls, bl.ToolUseID)
					if !bl.IsError {
						m := c.msg
						msgs = append(msgs, &m)
					}
				}
			}
		}
	}
	// A send whose answer is beyond the tail still counts (its answer is
	// unknown, not an error).
	for _, id := range order {
		if c, ok := calls[id]; ok {
			m := c.msg
			msgs = append(msgs, &m)
		}
	}
	// The name each address was last seen with, wherever in the tail that is:
	// a reply is usually sent after it, but not always.
	named := map[string]string{}
	for _, m := range msgs {
		if m.from != "" && m.name != "" {
			named[m.from] = m.name
		}
	}
	agg := map[string]*peerView{}
	for _, m := range msgs {
		// A send has only what it was addressed to; an older claude's message
		// only where it came from.
		who := m.name
		if who == "" {
			who = m.from
		}
		if m.name == "" || !m.in {
			if n, ok := named[who]; ok {
				who = n
			}
		}
		key := strings.ToLower(who)
		p := agg[key]
		if p == nil {
			p = &peerView{Name: who}
			agg[key] = p
		}
		dir := "out"
		if m.in {
			dir = "in"
		}
		if p.Count == 0 {
			p.Direction = dir
		} else if p.Direction != dir {
			p.Direction = "both"
		}
		p.Count++
		if m.at >= p.LastAt {
			p.LastAt, p.LastPreview, p.UUID, p.Name = m.at, m.preview, m.uuid, who
		}
	}
	out := make([]peerView, 0, len(agg))
	for _, p := range agg {
		out = append(out, *p)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].LastAt != out[j].LastAt {
			return out[i].LastAt > out[j].LastAt
		}
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	if len(out) > peersCap {
		out = out[:peersCap]
	}
	// Last, so that several of them stay apart and keep their order.
	for i := range out {
		if isPeerAddress(out[i].Name) {
			out[i].Name = peersUnnamed
		}
	}
	return out
}

// peersOf reads an agent's session transcript for its peers.
func peersOf(session string) []peerView {
	if !validSession(session) {
		return []peerView{}
	}
	p := findTranscriptBySession(session)
	if p == "" {
		return []peerView{}
	}
	out := scanPeers(p)
	if out == nil {
		out = []peerView{}
	}
	nameAgents(out, session)
	return out
}

// nameAgents puts on each peer the workspace and tab of the jeansh agent of
// this host that was started under its name, never the reader's own. Where two
// share a name, the one still running is meant, if only one is.
func nameAgents(peers []peerView, own string) {
	if len(peers) == 0 {
		return
	}
	type agent struct{ ws, tab string }
	named := map[string][]agent{}
	wss, _ := os.ReadDir(agentsRoot())
	for _, w := range wss {
		tabs, _ := os.ReadDir(filepath.Join(agentsRoot(), w.Name()))
		for _, t := range tabs {
			m, err := readMeta(agentDir(w.Name(), t.Name()))
			if err != nil || m.Name == "" || m.SessionID == own || !validID(w.Name()) || !validID(t.Name()) {
				continue
			}
			key := strings.ToLower(peerPreview(m.Name))
			named[key] = append(named[key], agent{w.Name(), t.Name()})
		}
	}
	for i := range peers {
		all := named[strings.ToLower(peers[i].Name)]
		if len(all) > 1 {
			var live []agent
			for _, a := range all {
				if agentRunning(agentDir(a.ws, a.tab)) {
					live = append(live, a)
				}
			}
			all = live
		}
		if len(all) == 1 {
			peers[i].Ws, peers[i].Tab = all[0].ws, all[0].tab
		}
	}
}

// cmdPeers prints {"peers":[…]} for one agent: who messaged it and whom it
// messaged, newest first.
func cmdPeers(args []string) int {
	fs := newFlags("peers")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	limit := fs.Int("limit", 0, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "peers: %v", err)
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "peers: --ws and --tab required")
	}
	m, err := readMeta(agentDir(*ws, *tab))
	if err != nil {
		return fail(1, "peers: no such agent")
	}
	out := peersOf(m.SessionID)
	if *limit > 0 && len(out) > *limit {
		out = out[:*limit]
	}
	return printJSON(map[string]any{"peers": out})
}

// ---- the relay's side ----------------------------------------------------------

type peerState struct {
	busy    atomic.Bool
	again   atomic.Bool  // a kick came while one was running
	lastRun atomic.Int64 // unix ms of the last scan
	sig     string       // under the server's mu
	list    []peerView   // under the server's mu
}

func peersEvent(list []peerView) map[string]any {
	if list == nil {
		list = []peerView{}
	}
	return map[string]any{"relay": "peers", "peers": list}
}

// kickPeers rereads the transcript in the background, one read at a time and
// not more than twice a second (a kick that comes meanwhile is served by the
// next read, never dropped), and says `peers` to the devices when the list
// changed. It never holds the server's lock while it reads.
func (s *server) kickPeers() {
	if !s.peers.busy.CompareAndSwap(false, true) {
		s.peers.again.Store(true)
		return
	}
	go func() {
		if wait := 500*time.Millisecond - time.Since(time.UnixMilli(s.peers.lastRun.Load())); wait > 0 {
			time.Sleep(wait)
		}
		s.peers.again.Store(false)
		s.mu.Lock()
		session := s.meta.SessionID
		s.mu.Unlock()
		list := peersOf(session)
		s.peers.lastRun.Store(time.Now().UnixMilli())
		b, _ := json.Marshal(list)
		s.mu.Lock()
		if string(b) != s.peers.sig && !(s.peers.sig == "" && len(list) == 0) {
			s.peers.sig, s.peers.list = string(b), list
			s.emitRelayLocked(peersEvent(list))
		}
		s.mu.Unlock()
		s.peers.busy.Store(false)
		if s.peers.again.Load() {
			s.kickPeers()
		}
	}()
}
