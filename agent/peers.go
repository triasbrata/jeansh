package main

import (
	"bufio"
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
//	     answer was not an error and did not say `success: false`: a message this
//	     one sent
//
// `from` is what a reply is addressed to (a socket address for a session of the
// same machine), so a send to it belongs to the name it was seen with here.
//
// One that arrives while a turn runs is kept as a queued_command attachment
// with that origin instead of a user line, and counts the same.
//
// A message that claude holds or refuses (`crossSessionInbound`) is never
// written to the transcript and so is never listed.

const (
	peersTail       = 512 << 10
	peersCap        = 50
	peersPreviewMax = 200
	// What a session known only by its address is called.
	peersUnnamed = "Unnamed session"
	// The most one session's messages are answered with: the newest, and no
	// more text than this (one message alone is always whole).
	peerMessagesCap = 500
	peerTextCap     = 1 << 20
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
	Ws      string `json:"ws,omitempty"`
	Tab     string `json:"tab,omitempty"`
	Backend string `json:"backend,omitempty"`
	Source  string `json:"source,omitempty"` // "bus", "claude", or "both" (omitted for legacy-only)
	Tainted bool   `json:"tainted,omitempty"`
}

type peerMsg struct {
	id         string // claude's msg_id, the same in both transcripts; "" for a sub-agent's
	name, from string // name: who a send was to, or signed a message
	text, uuid string // text: the message, whole
	show       string // the line the conversation shows it at
	at         int64
	in         bool
}

// peerText is a message as it is read: whole, its lines kept, nothing in it
// that steers a terminal.
func peerText(s string) string {
	s = strings.NewReplacer("\r\n", "\n", "\r", "\n").Replace(s)
	s = strings.Map(func(r rune) rune {
		if r != '\n' && r != '\t' && (r < 0x20 || (r >= 0x7f && r < 0xa0)) {
			return -1
		}
		return r
	}, s)
	return strings.TrimSpace(s)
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

type peerOrigin struct {
	Kind  string `json:"kind"`
	From  string `json:"from"`
	Name  string `json:"name"`
	Body  string `json:"body"`
	MsgID string `json:"msg_id"`
}

// peerScan gathers a transcript's messages to and from other sessions, a line
// at a time.
type peerScan struct {
	msgs  []*peerMsg
	calls map[string]peerMsg // tool_use id → the send, until its answer
	order []string
	// Set to work out where the conversation shows each received message: it
	// draws no line of theirs, so the first thing drawn after one stands for
	// it, else the last drawn before.
	anchor  bool
	waiting []*peerMsg
	before  []byte // the last assistant line that may be drawn
}

// drawnUUID is the uuid of a line a conversation draws: what the agent said or
// did, or what its user typed. "" for any other.
func drawnUUID(line []byte) string {
	if !bytes.Contains(line, []byte(`"assistant"`)) && !bytes.Contains(line, []byte(`"user"`)) {
		return ""
	}
	var l tline
	if json.Unmarshal(line, &l) != nil || l.IsMeta || l.IsSidechain {
		return ""
	}
	switch l.Type {
	case "user":
		if typedPrompt(&l) != "" {
			return l.UUID
		}
	case "assistant":
		var blocks []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		}
		if json.Unmarshal(l.Message.Content, &blocks) != nil {
			return ""
		}
		for _, b := range blocks {
			if b.Type == "tool_use" || (b.Type == "text" && strings.TrimSpace(b.Text) != "") {
				return l.UUID
			}
		}
	}
	return ""
}

func (s *peerScan) place(l []byte) {
	if len(s.waiting) > 0 {
		if u := drawnUUID(l); u != "" {
			for _, m := range s.waiting {
				m.show = u
			}
			s.waiting = nil
		}
	}
	if bytes.Contains(l, []byte(`"assistant"`)) &&
		(bytes.Contains(l, []byte(`"tool_use"`)) || bytes.Contains(l, []byte(`"text"`))) {
		s.before = l
	}
}

func (s *peerScan) line(l []byte) {
	if s.anchor {
		s.place(l)
	}
	isIn := bytes.Contains(l, []byte(`"peer"`)) && bytes.Contains(l, []byte(`"origin"`))
	isOut := bytes.Contains(l, []byte(`"SendMessage"`))
	isRes := len(s.calls) > 0 && bytes.Contains(l, []byte(`"tool_result"`))
	if !isIn && !isOut && !isRes {
		return
	}
	var ev struct {
		Type      string     `json:"type"`
		UUID      string     `json:"uuid"`
		Timestamp string     `json:"timestamp"`
		Origin    peerOrigin `json:"origin"`
		Message   struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
		// An object where a send went, a string where the call was refused.
		ToolUseResult json.RawMessage `json:"toolUseResult"`
		Attachment    struct {
			Type   string          `json:"type"`
			Prompt json.RawMessage `json:"prompt"`
			Origin peerOrigin      `json:"origin"`
		} `json:"attachment"`
	}
	if json.Unmarshal(l, &ev) != nil {
		return
	}
	at := int64(0)
	if t, err := time.Parse(time.RFC3339Nano, ev.Timestamp); err == nil {
		at = t.UnixMilli()
	}
	// What was said while a turn ran.
	if ev.Type == "attachment" && ev.Attachment.Type == "queued_command" {
		ev.Type, ev.Origin, ev.Message.Content = "user", ev.Attachment.Origin, ev.Attachment.Prompt
	}
	switch {
	case ev.Type == "user" && ev.Origin.Kind == "peer":
		m := &peerMsg{id: ev.Origin.MsgID, name: peerPreview(ev.Origin.Name), from: peerPreview(ev.Origin.From),
			text: peerText(ev.Origin.Body), uuid: ev.UUID, at: at, in: true}
		if peerPreview(m.text) == "" {
			m.text = peerText(unwrapPeer(contentText(ev.Message.Content)))
		}
		if m.name == "" && m.from == "" {
			return
		}
		s.msgs = append(s.msgs, m)
		if !s.anchor {
			return
		}
		if m.show = drawnUUID(l); m.show == "" {
			m.show = drawnUUID(s.before)
			s.waiting = append(s.waiting, m)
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
			return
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
			if s.calls == nil {
				s.calls = map[string]peerMsg{}
			}
			s.calls[bl.ID] = peerMsg{name: name, text: peerText(text), uuid: ev.UUID, show: ev.UUID, at: at}
			s.order = append(s.order, bl.ID)
		}
	case ev.Type == "user" && isRes:
		var blocks []struct {
			Type      string `json:"type"`
			ToolUseID string `json:"tool_use_id"`
			IsError   bool   `json:"is_error"`
		}
		if json.Unmarshal(ev.Message.Content, &blocks) != nil {
			return
		}
		for _, bl := range blocks {
			if bl.Type != "tool_result" {
				continue
			}
			if m, ok := s.calls[bl.ToolUseID]; ok {
				delete(s.calls, bl.ToolUseID)
				// A send that reached nobody says success: false, with no
				// is_error.
				var said struct {
					MsgID   string `json:"msg_id"`
					Success *bool  `json:"success"`
				}
				json.Unmarshal(ev.ToolUseResult, &said)
				m.id = said.MsgID
				if !bl.IsError && (said.Success == nil || *said.Success) {
					s.msgs = append(s.msgs, &m)
				}
			}
		}
	}
}

// done is every message gathered. A send whose answer was not read still
// counts (its answer is unknown, not an error).
func (s *peerScan) done() []*peerMsg {
	for _, id := range s.order {
		if m, ok := s.calls[id]; ok {
			s.msgs = append(s.msgs, &m)
		}
	}
	return s.msgs
}

// peerNames says which session each message is with: the name, or for one
// never named its address.
func peerNames(msgs []*peerMsg) func(*peerMsg) string {
	// The name each address was last seen with, wherever that is: a reply is
	// usually sent after it, but not always.
	named := map[string]string{}
	for _, m := range msgs {
		if m.from != "" && m.name != "" {
			named[m.from] = m.name
		}
	}
	return func(m *peerMsg) string {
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
		return who
	}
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
	var scan peerScan
	for _, l := range bytes.Split(b, []byte("\n")) {
		scan.line(l)
	}
	msgs := scan.done()
	name := peerNames(msgs)
	agg := map[string]*peerView{}
	for _, m := range msgs {
		who := name(m)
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
			p.LastAt, p.LastPreview, p.UUID, p.Name = m.at, peerPreview(m.text), m.uuid, who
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

// peersOfTab merges legacy Claude transcript peers with unified wren-bus peers
// from ledger.jsonl and bus_peers.json so Peers works for agy <-> agy,
// agy <-> claude, and claude <-> claude.
func peersOfTab(ws, tab, session string) []peerView {
	claudePeers := peersOf(session)
	if !validID(ws) || !validID(tab) {
		return claudePeers
	}
	dir := agentDir(ws, tab)
	busPeers := scanBusPeers(dir)
	if len(busPeers) == 0 {
		return claudePeers
	}
	if len(claudePeers) == 0 {
		sortPeerViews(busPeers)
		return busPeers
	}

	// Merge Claude and wren-bus peer rows representing the same sibling tab.
	merged := make([]peerView, 0, len(claudePeers)+len(busPeers))
	usedBus := make([]bool, len(busPeers))
	for _, cp := range claudePeers {
		matchIdx := -1
		for j, bp := range busPeers {
			if usedBus[j] {
				continue
			}
			if cp.Ws != "" && cp.Tab != "" && cp.Ws == bp.Ws && cp.Tab == bp.Tab {
				matchIdx = j
				break
			}
			if cp.Ws == "" && cp.Tab == "" && cp.Name != "" && cp.Name != peersUnnamed &&
				strings.EqualFold(cp.Name, bp.Name) {
				matchIdx = j
				break
			}
		}
		if matchIdx >= 0 {
			bp := busPeers[matchIdx]
			usedBus[matchIdx] = true
			if cp.Direction != bp.Direction {
				cp.Direction = "both"
			}
			cp.Count += bp.Count
			if bp.LastAt >= cp.LastAt {
				cp.LastAt = bp.LastAt
				cp.LastPreview = bp.LastPreview
				cp.UUID = bp.UUID
			}
			if cp.Ws == "" {
				cp.Ws = bp.Ws
			}
			if cp.Tab == "" {
				cp.Tab = bp.Tab
			}
			cp.Backend = bp.Backend
			cp.Source = "both"
			cp.Tainted = cp.Tainted || bp.Tainted
		}
		merged = append(merged, cp)
	}
	for j, bp := range busPeers {
		if !usedBus[j] {
			merged = append(merged, bp)
		}
	}
	sortPeerViews(merged)
	return merged
}

func sortPeerViews(out []peerView) {
	sort.Slice(out, func(i, j int) bool {
		if out[i].LastAt != out[j].LastAt {
			return out[i].LastAt > out[j].LastAt
		}
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	if len(out) > peersCap {
		out = out[:peersCap]
	}
}

// scanBusPeers derives peer summaries from dir/ledger.jsonl (wren_bus_message
// entries) supplemented by dir/bus_peers.json when a peer is only listed there.
func scanBusPeers(dir string) []peerView {
	msgs := readBusLedgerMessages(dir)
	agg := map[string]*peerView{}
	for _, m := range msgs {
		var peerWs, peerTab, peerName, peerBackend string
		dirStr := m.Direction
		if dirStr == "in" {
			peerWs, peerTab, peerName, peerBackend = m.FromWs, m.FromTab, m.FromName, m.FromBackend
		} else {
			dirStr = "out"
			peerWs, peerTab, peerName, peerBackend = m.ToWs, m.ToTab, m.ToName, m.ToBackend
		}
		if peerWs == "" || peerTab == "" {
			continue
		}
		key := peerWs + "/" + peerTab
		display := busPeerDisplayName(peerWs, peerTab, peerName)
		p := agg[key]
		if p == nil {
			p = &peerView{
				Name:      display,
				Direction: dirStr,
				Ws:        peerWs,
				Tab:       peerTab,
				Backend:   normalizeBackend(peerBackend),
				Source:    "bus",
			}
			agg[key] = p
		} else if p.Direction != dirStr {
			p.Direction = "both"
		}
		p.Count++
		if peerName != "" && peerName != peerTab {
			p.Name = peerPreview(peerName)
		}
		if peerBackend != "" {
			p.Backend = normalizeBackend(peerBackend)
		}
		if m.Tainted {
			p.Tainted = true
		}
		if m.At >= p.LastAt {
			p.LastAt = m.At
			p.LastPreview = peerPreview(m.Text)
			p.UUID = m.MsgID
		}
	}
	// Supplement with bus_peers.json for any peer not already present from ledger.
	for _, rec := range readBusPeersFile(dir) {
		if rec.Ws == "" || rec.Tab == "" {
			continue
		}
		key := rec.Ws + "/" + rec.Tab
		if p, ok := agg[key]; ok {
			if p.Name == "" || p.Name == rec.Tab {
				if rec.Name != "" {
					p.Name = peerPreview(rec.Name)
				}
			}
			if p.Backend == "" && rec.Backend != "" {
				p.Backend = normalizeBackend(rec.Backend)
			}
			if rec.Tainted {
				p.Tainted = true
			}
			continue
		}
		agg[key] = &peerView{
			Name:        busPeerDisplayName(rec.Ws, rec.Tab, rec.Name),
			Direction:   rec.Direction,
			LastAt:      rec.LastAt,
			Count:       rec.Count,
			LastPreview: peerPreview(rec.LastPreview),
			UUID:        rec.UUID,
			Ws:          rec.Ws,
			Tab:         rec.Tab,
			Backend:     normalizeBackend(rec.Backend),
			Source:      "bus",
			Tainted:     rec.Tainted,
		}
	}
	if len(agg) == 0 {
		return nil
	}
	out := make([]peerView, 0, len(agg))
	for _, p := range agg {
		out = append(out, *p)
	}
	sortPeerViews(out)
	return out
}

type peerMessage struct {
	Direction string `json:"direction"` // in or out
	At        int64  `json:"at"`        // unix ms
	Text      string `json:"text"`
	// The transcript line the conversation shows it at.
	Show string `json:"show,omitempty"`
}

// shownPeer is a session's name as it is listed.
func shownPeer(who string) string {
	if isPeerAddress(who) {
		return peersUnnamed
	}
	return who
}

// readPeerMessages reads a whole transcript for the messages with one session,
// oldest first: the one that the line [of] is a message with, else the one
// called [name]. It says whether older ones were left out.
func readPeerMessages(transcript, of, name string) ([]peerMessage, bool) {
	out := []peerMessage{}
	f, err := os.Open(transcript)
	if err != nil {
		return out, false
	}
	defer f.Close()
	scan := peerScan{anchor: true}
	r := bufio.NewReader(f)
	for {
		l, err := r.ReadBytes('\n')
		if len(l) > 0 {
			scan.line(l)
		}
		if err != nil {
			break
		}
	}
	msgs := scan.done()
	who := peerNames(msgs)
	key := ""
	for _, m := range msgs {
		if of != "" && m.uuid == of && (key == "" || strings.EqualFold(shownPeer(who(m)), name)) {
			key = strings.ToLower(who(m))
		}
	}
	// Sessions never named share a name, which then says nothing.
	if key == "" && name != peersUnnamed {
		key = strings.ToLower(name)
	}
	if key == "" {
		return out, false
	}
	var with []*peerMsg
	for _, m := range msgs {
		if strings.ToLower(who(m)) == key {
			with = append(with, m)
		}
	}
	// A send stands where it was asked, not where it was answered.
	sort.SliceStable(with, func(i, j int) bool { return with[i].at < with[j].at })
	from, size := len(with), 0
	for from > 0 && len(with)-from < peerMessagesCap {
		size += len(with[from-1].text)
		if size > peerTextCap && from < len(with) {
			break
		}
		from--
	}
	for _, m := range with[from:] {
		dir := "out"
		if m.in {
			dir = "in"
		}
		out = append(out, peerMessage{Direction: dir, At: m.at, Text: m.text, Show: m.show})
	}
	return out, from > 0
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

// readTabPeerMessages merges legacy Claude transcript peer messages and
// wren-bus ledger messages for one peer, oldest first, honoring caps.
func readTabPeerMessages(ws, tab, session, of, name string) ([]peerMessage, bool) {
	var claudeMsgs []peerMessage
	claudeMore := false
	if validSession(session) {
		if p := findTranscriptBySession(session); p != "" {
			claudeMsgs, claudeMore = readPeerMessages(p, of, name)
		}
	}
	if !validID(ws) || !validID(tab) {
		return claudeMsgs, claudeMore
	}
	busRaw := readBusLedgerMessages(agentDir(ws, tab))
	if len(busRaw) == 0 {
		return claudeMsgs, claudeMore
	}
	// Resolve target peer key (ws/tab or name) from `of` or `name`.
	targetKey := ""
	if of != "" {
		for _, m := range busRaw {
			if m.MsgID == of {
				if m.Direction == "in" {
					targetKey = m.FromWs + "/" + m.FromTab
				} else {
					targetKey = m.ToWs + "/" + m.ToTab
				}
				break
			}
		}
	}
	var busMsgs []peerMessage
	for _, m := range busRaw {
		peerWs, peerTab, peerName := m.ToWs, m.ToTab, m.ToName
		dir := "out"
		if m.Direction == "in" {
			peerWs, peerTab, peerName = m.FromWs, m.FromTab, m.FromName
			dir = "in"
		}
		key := peerWs + "/" + peerTab
		matched := false
		if targetKey != "" {
			matched = key == targetKey
		} else if name != "" && name != peersUnnamed {
			display := busPeerDisplayName(peerWs, peerTab, peerName)
			matched = strings.EqualFold(display, name) ||
				strings.EqualFold(peerTab, name) ||
				strings.EqualFold(key, name)
		}
		if matched {
			busMsgs = append(busMsgs, peerMessage{
				Direction: dir,
				At:        m.At,
				Text:      peerText(m.Text),
				Show:      m.MsgID,
			})
		}
	}
	if len(busMsgs) == 0 {
		return claudeMsgs, claudeMore
	}
	if len(claudeMsgs) == 0 {
		sort.SliceStable(busMsgs, func(i, j int) bool { return busMsgs[i].At < busMsgs[j].At })
		from, size := len(busMsgs), 0
		for from > 0 && len(busMsgs)-from < peerMessagesCap {
			size += len(busMsgs[from-1].Text)
			if size > peerTextCap && from < len(busMsgs) {
				break
			}
			from--
		}
		return busMsgs[from:], from > 0
	}
	combined := make([]peerMessage, 0, len(claudeMsgs)+len(busMsgs))
	combined = append(combined, claudeMsgs...)
	combined = append(combined, busMsgs...)
	sort.SliceStable(combined, func(i, j int) bool { return combined[i].At < combined[j].At })
	from, size := len(combined), 0
	for from > 0 && len(combined)-from < peerMessagesCap {
		size += len(combined[from-1].Text)
		if size > peerTextCap && from < len(combined) {
			break
		}
		from--
	}
	return combined[from:], claudeMore || from > 0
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
	out := peersOfTab(*ws, *tab, m.SessionID)
	if *limit > 0 && len(out) > *limit {
		out = out[:*limit]
	}
	return printJSON(map[string]any{"peers": out})
}

// cmdPeerMessages prints {"messages":[…],"more":bool}: what one agent and one
// session said to each other, each message whole, oldest first.
func cmdPeerMessages(args []string) int {
	fs := newFlags("peermessages")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	of := fs.String("of", "", "")
	name := fs.String("name", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "peermessages: %v", err)
	}
	if !validID(*ws) || !validID(*tab) || (*of == "" && *name == "") {
		return fail(2, "peermessages: --ws, --tab and --of or --name required")
	}
	m, err := readMeta(agentDir(*ws, *tab))
	if err != nil {
		return fail(1, "peermessages: no such agent")
	}
	out, more := readTabPeerMessages(*ws, *tab, m.SessionID, *of, *name)
	return printJSON(map[string]any{"messages": out, "more": more})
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
		ws, tab, session := s.meta.Ws, s.meta.Tab, s.meta.SessionID
		s.mu.Unlock()
		list := peersOfTab(ws, tab, session)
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
