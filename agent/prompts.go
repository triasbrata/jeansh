package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"os"
	"regexp"
	"slices"
	"strings"
)

const (
	pastSessionsMax = 20       // earlier sessions an agent remembers
	promptsMax      = 100      // prompts `prompts` gives
	promptMaxBytes  = 16 << 10 // a longer one is left out, never cut: it may be sent again
)

var (
	commandNameRe = regexp.MustCompile(`(?s)<command-name>(.*?)</command-name>`)
	commandArgsRe = regexp.MustCompile(`(?s)<command-args>(.*?)</command-args>`)
)

// cmdPrompts: prompts --ws W --tab T. What the user typed to this agent in the
// sessions before its current one, oldest first: {"prompts":[...]}. The current
// session's are in the event log a device has already.
func cmdPrompts(args []string) int {
	fs := newFlags("prompts")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(exitUsage, "prompts: %v", err)
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(exitUsage, "prompts: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	out := []string{}
	dir := agentDir(*ws, *tab)
	if m, err := readMeta(dir); err == nil {
		var lp string
		if ledgerExists(dir) {
			lp = ledgerPath(dir)
		}
		for i := len(m.Past) - 1; i >= 0 && len(out) < promptsMax; i-- {
			past := m.Past[i]
			if !validAnySession(past) {
				continue
			}
			var ps []string
			if lp != "" {
				ps = sessionPromptsForSession(lp, past)
			}
			if len(ps) == 0 && validSession(past) {
				ps = sessionPrompts(findTranscriptBySession(past))
			}
			out = append(ps, out...)
		}
	}
	if len(out) > promptsMax {
		out = out[len(out)-promptsMax:]
	}
	return printJSON(map[string]any{"prompts": out})
}

// sessionPromptsForSession reads typed prompts recorded for a specific session
// inside a tab's canonical ledger.jsonl.
func sessionPromptsForSession(path, session string) []string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	var out []string
	r := bufio.NewReaderSize(f, 1<<20)
	for {
		line, err := r.ReadBytes('\n')
		if bytes.Contains(line, []byte(`"user"`)) {
			var probe struct {
				SessionID string `json:"session_id"`
				tline
			}
			if json.Unmarshal(line, &probe) == nil && probe.Type == "user" && probe.SessionID == session {
				if p := typedPrompt(&probe.tline); p != "" && len(p) <= promptMaxBytes {
					out = append(out, p)
				}
			}
		}
		if err != nil {
			return out
		}
	}
}

// sessionPrompts reads what the user typed out of a transcript; none for a
// path that cannot be read.
func sessionPrompts(path string) []string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	var out []string
	r := bufio.NewReaderSize(f, 1<<20)
	for {
		line, err := r.ReadBytes('\n')
		var l tline
		if bytes.Contains(line, []byte(`"user"`)) && json.Unmarshal(line, &l) == nil && l.Type == "user" {
			if p := typedPrompt(&l); p != "" && len(p) <= promptMaxBytes {
				out = append(out, p)
			}
		}
		if err != nil {
			return out
		}
	}
}

// typedPrompt is a user line as it was typed, "" for one the user did not type.
// A slash command is recorded as tags.
func typedPrompt(l *tline) string {
	if l.IsMeta || l.IsSidechain || l.IsCompactSummary {
		return ""
	}
	var s string
	if json.Unmarshal(l.Message.Content, &s) == nil {
		if name := commandNameRe.FindStringSubmatch(s); name != nil {
			cmd := "/" + strings.TrimPrefix(strings.TrimSpace(name[1]), "/")
			if a := commandArgsRe.FindStringSubmatch(s); a != nil {
				cmd = strings.TrimSpace(cmd + " " + a[1])
			}
			return cmd
		}
	}
	text, ok := messageText(l)
	if !ok || strings.HasPrefix(text, "<") || strings.HasPrefix(text, "[Request interrupted") {
		return ""
	}
	return strings.TrimSpace(text)
}

// keepPast carries an agent's earlier session ids into the meta about to be
// written over old, adding old's own when the session changed.
func keepPast(old, m *meta) {
	if len(m.Past) == 0 {
		m.Past = old.Past
	}
	if old.SessionID == "" || old.SessionID == m.SessionID {
		return
	}
	// During a backend switch, old.SessionID remains parked in BackendSessions /
	// BackendState rather than becoming a retired past session.
	if m.ownsSession(old.SessionID) {
		return
	}
	// A session gone back to is the current one again, not an earlier one.
	past := slices.DeleteFunc(slices.Clone(m.Past), func(id string) bool {
		return id == old.SessionID || id == m.SessionID
	})
	past = append(past, old.SessionID)
	m.Past = past[max(0, len(past)-pastSessionsMax):]
}
