package main

// Which Claude session an agent's peer is (#1147). `peers` knows one by name
// alone, which another session or a sub-agent of the agent can share, so what
// takes a session over asks for more.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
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
func peerSessions(ws, tab, name string, named []string) []string {
	out := []string{}
	m, err := readMeta(agentDir(ws, tab))
	key := peerKey(name)
	if err != nil || !validSession(m.SessionID) || key == "" || name == peersUnnamed {
		return out
	}
	var scan peerScan
	eachLine(findTranscriptBySession(m.SessionID), scan.line)
	msgs := scan.done()
	who := peerNames(msgs)
	ids := map[string]bool{}
	addrs := map[string]bool{}
	found := map[string]bool{}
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
		// The name too: a socket is named by a pid, which is used again.
		if json.Unmarshal(b, &e) == nil && e.Socket != "" && addrs["uds:"+e.Socket] &&
			(e.Name == "" || peerKey(e.Name) == key) {
			found[e.SessionID] = true
		}
	}
	if len(ids) > 0 {
		for _, session := range named {
			if !found[session] && validSession(session) && sawMessage(findTranscriptBySession(session), ids) {
				found[session] = true
			}
		}
	}
	delete(found, m.SessionID)
	for session := range found {
		out = append(out, session)
	}
	slices.Sort(out)
	return out
}

// sawMessage: the transcript at path received or sent one of the messages.
func sawMessage(path string, ids map[string]bool) bool {
	found := false
	eachLine(path, func(l []byte) {
		if found || !bytes.Contains(l, []byte(`"msg_id"`)) {
			return
		}
		var e struct {
			Origin     peerOrigin      `json:"origin"`
			Result     json.RawMessage `json:"toolUseResult"`
			Attachment struct {
				Origin peerOrigin `json:"origin"`
			} `json:"attachment"`
		}
		json.Unmarshal(l, &e)
		var sent struct {
			MsgID string `json:"msg_id"`
		}
		json.Unmarshal(e.Result, &sent)
		found = ids[e.Origin.MsgID] || ids[e.Attachment.Origin.MsgID] || ids[sent.MsgID]
	})
	return found
}
