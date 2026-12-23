package main

// The relay's share of the database cards (#548): `mcp-db` tells it when one is
// put up and when it was answered, so every device that attaches sees it and
// the agent shows as waiting. The answers themselves come over `db-bridge`.

import (
	"encoding/json"
	"sort"
	"strings"
)

// dbEvent logs one card event. Only the two kinds, under a db- request id: it
// can never pass for one of claude's asks.
func (s *server) dbEvent(value string) bool {
	var ev map[string]any
	if json.Unmarshal([]byte(value), &ev) != nil {
		return false
	}
	kind, _ := ev["relay"].(string)
	id, _ := ev["request_id"].(string)
	if (kind != "db_ask" && kind != "answered") || !strings.HasPrefix(id, "db-") || len(id) > 64 {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if kind == "db_ask" {
		s.dbAsks[id] = true
	} else {
		if !s.dbAsks[id] {
			return false
		}
		delete(s.dbAsks, id)
	}
	s.emitRelayLocked(ev)
	s.statusLocked(false)
	return true
}

// dropDBAsksLocked withdraws the cards of a claude that is gone.
func (s *server) dropDBAsksLocked() {
	ids := make([]string, 0, len(s.dbAsks))
	for id := range s.dbAsks {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	for _, id := range ids {
		delete(s.dbAsks, id)
		s.emitRelayLocked(map[string]any{"relay": "answered", "request_id": id, "cancelled": true})
	}
}
