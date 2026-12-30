package main

// Which Claude session an agent's peer is (#1147). `peers` knows one by name
// alone, which another session or a sub-agent of the agent can share, so what
// takes a session over asks for more.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// peerKey is a peer's name as two spellings of it compare: as it is listed,
// cut where the app cuts it.
func peerKey(name string) string {
	r := []rune(peerPreview(name))
	return strings.ToLower(strings.TrimSpace(string(r[:min(len(r), 100)])))
}

// eachLine hands every line of the file at path to fn.
func eachLine(path string, fn func([]byte)) {
	f, err := os.Open(path)
	if err != nil {
		return
	}
	defer f.Close()
	r := bufio.NewReader(f)
	for {
		l, err := r.ReadBytes('\n')
		if len(l) > 0 {
			fn(l)
		}
		if err != nil {
			return
		}
	}
}

// peerSessions are the sessions the agent ws/tab exchanged a message with
// under name, proven by more than the name: the message's id in their own
// transcript, or the reply address of one that still runs. named is the
// listed sessions of that name. A send to a sub-agent has neither proof.
//
// A fork holds the messages of the session it was made from, so one proven by
// copied ones alone is left out, its original listed or not (renamed, or gone):
// it is not the session the agent talked with. unclear: two hold the same
// messages and which is the copy cannot be told.
func peerSessions(ws, tab, name string, named []string) (out []string, unclear bool) {
	out = []string{}
	m, err := readMeta(agentDir(ws, tab))
	key := peerKey(name)
	if err != nil || !validSession(m.SessionID) || key == "" || name == peersUnnamed {
		return out, false
	}
	var scan peerScan
	eachLine(findTranscriptBySession(m.SessionID), scan.line)
	msgs := scan.done()
	who := peerNames(msgs)
	ids := map[string]bool{}
	addrs := map[string]bool{}
	found := map[string]bool{} // proven by itself: an address or an id written to
	for _, p := range msgs {
		if peerKey(who(p)) != key {
			continue
		}
		if p.id != "" {
			ids[p.id] = true
		}
		if p.in {
			addrs[p.from] = true
		} else if validSession(p.name) {
			found[p.name] = true // sent to the session by its id
		} else {
			addrs[p.name] = true
		}
	}
	files, _ := filepath.Glob(filepath.Join(claudeConfigDir(), "sessions", "*.json"))
	var unnamed []string // at an address written to, with no name to go by
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		var e struct {
			SessionID string `json:"sessionId"`
			Name      string `json:"name"`
			Socket    string `json:"messagingSocketPath"`
		}
		if json.Unmarshal(b, &e) != nil || e.Socket == "" || !addrs["uds:"+e.Socket] {
			continue
		}
		// The name too: a socket is named by a pid, which is used again. One
		// with no name may be a stranger's: its transcript has to say so.
		switch {
		case e.Name == "":
			unnamed = append(unnamed, e.SessionID)
		case peerKey(e.Name) == key:
			found[e.SessionID] = true
		}
	}
	delete(found, m.SessionID)
	held := map[string]heldMessages{}
	if len(ids) > 0 {
		for _, session := range slices.Concat(named, unnamed, slices.Collect(maps.Keys(found))) {
			if _, done := held[session]; done || session == m.SessionID || !validSession(session) {
				continue
			}
			if h := sawMessages(findTranscriptBySession(session), ids); len(h.ids) > 0 {
				held[session] = h
			}
		}
	}
	for session := range found {
		out = append(out, session)
	}
	for session, h := range held {
		if found[session] || !h.own {
			continue
		}
		copied := false
		for other, o := range held {
			if other == session || !h.within(o) {
				continue
			}
			switch {
			case o.marked && !h.marked:
			case h.marked && !o.marked, o.since.Before(h.since):
				copied = true
			case !h.since.Before(o.since):
				unclear = true
			}
		}
		if !copied {
			out = append(out, session)
		}
	}
	slices.Sort(out)
	return out, unclear
}

// heldMessages is what a transcript holds of some messages.
type heldMessages struct {
	ids    map[string]bool // the ones it received or sent
	since  time.Time       // its first stamped line: a fork stamps its own before the copied ones
	marked bool            // a line of one says it was copied from another session
	own    bool            // one is not such a copy, by that mark or by its stamp
}

// within: o holds every message h does.
func (h heldMessages) within(o heldMessages) bool {
	for id := range h.ids {
		if !o.ids[id] {
			return false
		}
	}
	return true
}

// sawMessages is what the transcript at path holds of the messages ids.
func sawMessages(path string, ids map[string]bool) heldMessages {
	h := heldMessages{ids: map[string]bool{}}
	eachLine(path, func(l []byte) {
		said := bytes.Contains(l, []byte(`"msg_id"`))
		if !said && !h.since.IsZero() {
			return
		}
		var e struct {
			Timestamp  string          `json:"timestamp"`
			ForkedFrom json.RawMessage `json:"forkedFrom"`
			Origin     peerOrigin      `json:"origin"`
			Result     json.RawMessage `json:"toolUseResult"`
			Attachment struct {
				Origin peerOrigin `json:"origin"`
			} `json:"attachment"`
		}
		json.Unmarshal(l, &e)
		if h.since.IsZero() {
			h.since, _ = time.Parse(time.RFC3339Nano, e.Timestamp)
		}
		var sent struct {
			MsgID string `json:"msg_id"`
		}
		json.Unmarshal(e.Result, &sent)
		for _, id := range []string{e.Origin.MsgID, e.Attachment.Origin.MsgID, sent.MsgID} {
			if ids[id] {
				h.ids[id] = true
				copied := len(e.ForkedFrom) > 0
				h.marked = h.marked || copied
				at, err := time.Parse(time.RFC3339Nano, e.Timestamp)
				h.own = h.own || !copied && (err != nil || !at.Before(h.since))
			}
		}
	})
	return h
}
