package main

// The conversations of agents taken off a workspace. `claude agents` forgets
// an agent's session once its process ends, so `ws put` notes here what it
// takes off, and `import list` offers it again.

import (
	"encoding/json"
	"path/filepath"
	"slices"
	"time"
)

// closedKept is how many are remembered, the newest.
const closedKept = 200

type closedSession struct {
	Session string `json:"sessionId"`
	Cwd     string `json:"cwd"`               // the project's folder, as the workspace wrote it
	Name    string `json:"name"`              // the agent's, as it was last called
	Backend string `json:"backend,omitempty"` // "claude" or "agy"
	At      int64  `json:"at"`                // unix milliseconds
}

func closedPath() string { return filepath.Join(dataRoot(), "closed.json") }

func readClosed() []closedSession {
	var list []closedSession
	if b, err := readFileRetry(closedPath()); err == nil {
		json.Unmarshal(b, &list)
	}
	return list
}

// noteClosed records the sessions of the tabs old has and d no longer does.
// The caller holds the workspaces' lock.
func noteClosed(old wsDoc, d *wsDoc) error {
	kept := map[string]bool{}
	for _, p := range d.Projects {
		for _, t := range p.Tabs {
			kept[t.ID] = true
		}
	}
	list := readClosed()
	noted := false
	for _, p := range old.Projects {
		for _, t := range p.Tabs {
			if kept[t.ID] || t.Session == nil || !validAnySession(*t.Session) {
				continue
			}
			sid := *t.Session
			list = slices.DeleteFunc(list, func(c closedSession) bool { return c.Session == sid })
			list = append(list, closedSession{sid, p.Path, t.Name, normalizeBackend(t.Backend), time.Now().UnixMilli()})
			noted = true
		}
	}
	if !noted {
		return nil
	}
	b, _ := json.Marshal(list[max(0, len(list)-closedKept):])
	return writeFileAtomic(closedPath(), append(b, '\n'))
}

// hasTranscript: an agent that was never written to has no conversation to
// come back to.
func (c closedSession) hasTranscript() bool {
	if !validAnySession(c.Session) {
		return false
	}
	if findTranscript(searchTab{pPath: c.Cwd, session: c.Session}) != "" {
		return true
	}
	return normalizeBackend(c.Backend) == BackendAgy && findAgyTranscriptBySession(c.Session) != ""
}

// findClosed is the closed conversation of session, nil with none.
func findClosed(session string) *closedSession {
	for _, c := range readClosed() {
		if c.Session == session && c.hasTranscript() {
			return &c
		}
	}
	return nil
}
