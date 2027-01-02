package main

import "fmt"

// toolResultMetaEntry builds a `tool_result_meta` entry matching Claude Code
// 2.1.358's stream-json contract so clients can distinguish genuine permission
// refusals from failed tool executions whose stdout/stderr quotes refusal text.
func toolResultMetaEntry(toolUseID string, accepted bool, source, reasonType, refusedBy string) []map[string]any {
	if toolUseID == "" {
		return nil
	}
	decision := "accept"
	if !accepted {
		decision = "reject"
	}
	pd := map[string]any{"decision": decision}
	if source != "" {
		pd["source"] = source
	}
	if reasonType != "" {
		pd["reason_type"] = reasonType
	}
	entry := map[string]any{
		"id":                  toolUseID,
		"permission_decision": pd,
	}
	if !accepted {
		entry["non_execution_kind"] = "permission-rule"
		if refusedBy != "" {
			entry["refused_by"] = refusedBy
		}
	}
	return []map[string]any{entry}
}

const (
	BackendClaude = "claude"
	BackendAgy    = "agy"
)

// normalizeBackend returns the canonical backend ID, defaulting empty to
// BackendClaude for backwards compatibility with older meta.json files.
func normalizeBackend(id string) string {
	if id == "" {
		return BackendClaude
	}
	return id
}

// parseBackend validates a --backend flag value. Empty defaults to "claude".
// Recognized backends are "claude", "agy", "claude-api:<profile-id>", and
// "openai-http:<profile-id>"; anything else is rejected.
func parseBackend(id string) (string, error) {
	id = normalizeBackend(id)
	switch {
	case id == BackendClaude, id == BackendAgy, isClaudeAPIBackend(id), isOpenAIHTTPBackend(id):
		return id, nil
	default:
		return "", fmt.Errorf("unknown backend %q (expected %q, %q, %q, or %q)", id, BackendClaude, BackendAgy, BackendClaudeAPIPrefix+"<id>", BackendOpenAIHTTPPrefix+"<id>")
	}
}

// BackendCapabilities describes what a backend supports so attaching clients
// can adapt their UI (mode picker, Bypass, Ultracode, effort levels).
type BackendCapabilities struct {
	Backend           string   `json:"backend"`
	Modes             []string `json:"modes"`
	SupportsBypass    bool     `json:"supports_bypass"`
	SupportsUltracode bool     `json:"supports_ultracode"`
	SupportsEffort    bool     `json:"supports_effort"`
}

// backendInfoEvent builds the seq-0 relay banner announcing backend capabilities.
func backendInfoEvent(caps BackendCapabilities) map[string]any {
	modes := make([]string, len(caps.Modes))
	copy(modes, caps.Modes)
	return map[string]any{
		"relay":              "backend_info",
		"backend":            caps.Backend,
		"modes":              modes,
		"supports_bypass":    caps.SupportsBypass,
		"supports_ultracode": caps.SupportsUltracode,
		"supports_effort":    caps.SupportsEffort,
	}
}

// BackendEventKind classifies events delivered from a Backend to the relay server.
type BackendEventKind int

const (
	// BackendEventStarted is emitted synchronously from Start after the child
	// process is launched and before its stdout pump starts.
	BackendEventStarted BackendEventKind = iota
	// BackendEventLine is one stdout line from the backend (for Claude,
	// stream-json NDJSON; for ACP backends, translated stream-json).
	BackendEventLine
	// BackendEventExit is emitted once after the backend process terminates and
	// its stdout has been drained, immediately before Done() is closed.
	BackendEventExit
)

// BackendStarted describes a freshly started backend child process.
type BackendStarted struct {
	PID     int
	Resumed bool
	Version string
	Path    string
	Diag    string
}

// BackendExit describes how a backend child process terminated.
type BackendExit struct {
	Code   int
	Signal string
	Stderr string
	Reason string
}

// BackendEvent is delivered to a BackendEventHandler by a running Backend.
type BackendEvent struct {
	Kind    BackendEventKind
	Started BackendStarted
	Line    []byte
	Exit    BackendExit
}

// BackendEventHandler receives lifecycle and output events from a Backend.
type BackendEventHandler func(BackendEvent)

// Backend abstracts an agent runtime (Claude Code stream-json, Antigravity ACP,
// etc.) behind a uniform interface for the relay server.
type Backend interface {
	// ID returns the canonical backend identifier (e.g. "claude", "agy").
	ID() string
	// Capabilities returns the modes and features supported by this backend.
	Capabilities() BackendCapabilities
	// Start launches the backend child process for the current session.
	Start(resume bool) error
	// SendUser delivers a user message line to the running backend.
	SendUser(line []byte) bool
	// AnswerPermission delivers a checked permission/question response line.
	AnswerPermission(line []byte) bool
	// SetModel asks the running backend to switch models.
	SetModel(rid, model string) bool
	// SetPermissionMode asks the running backend to switch permission mode.
	SetPermissionMode(rid, mode string) bool
	// SetEffort asks the running backend to change effort level (nil resets).
	SetEffort(rid string, effort any) bool
	// Interrupt asks the running backend to stop the current turn (or send_now).
	Interrupt(rid string, sendNow bool, messageUUID string) bool
	// WriteRaw sends a raw protocol line to the backend (used for backend-
	// specific control messages such as Claude's picks, rules, stop_task, etc.).
	WriteRaw(line []byte) bool
	// Close gracefully closes the backend's input stream.
	Close() error
	// Kill terminates the backend process group (hard=true sends SIGKILL).
	Kill(hard bool)
	// Done returns a channel closed once the current child process has been
	// reaped and its BackendEventExit has been delivered.
	Done() <-chan struct{}
}

// newBackend constructs the Backend for backendID.
func newBackend(backendID string, s *server, kept *meta, extra []string, onEvent BackendEventHandler) (Backend, error) {
	id, err := parseBackend(backendID)
	if err != nil {
		return nil, err
	}
	if id == BackendClaude {
		return newClaudeBackend(s, kept, extra, onEvent)
	}
	if profileID, ok := claudeAPIProfileID(id); ok {
		return newClaudeAPIBackend(s, kept, extra, onEvent, id, profileID)
	}
	if profileID, ok := openAIHTTPProfileID(id); ok {
		return newHTTPBackend(s, kept, extra, onEvent, id, profileID)
	}
	if id == BackendAgy {
		return newAgyBackend(s, kept, extra, onEvent)
	}
	return nil, fmt.Errorf("unknown backend %q", id)
}

// backendAvailability describes one supported agent backend on this host for
// `jeansh-agent backends`.
type backendAvailability struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	Available    bool   `json:"available"`
	Path         string `json:"path,omitempty"`
	BaseURL      string `json:"base_url,omitempty"`
	DefaultModel string `json:"default_model,omitempty"`
	Kind         string `json:"kind,omitempty"`
}

func probeBackends() []backendAvailability {
	out := make([]backendAvailability, 0, 4)

	claudeEntry := backendAvailability{ID: BackendClaude, Name: "Claude"}
	if p, _, err := findClaudeSource(); err == nil && p != "" {
		claudeEntry.Available = true
		claudeEntry.Path = p
	}
	out = append(out, claudeEntry)

	agyEntry := backendAvailability{ID: BackendAgy, Name: "Antigravity"}
	if p, _, err := findAgySource(); err == nil && p != "" {
		agyEntry.Available = true
		agyEntry.Path = p
	}
	out = append(out, agyEntry)

	if profiles, err := readProviderProfiles(); err == nil {
		for _, p := range profiles {
			if p.Kind == ProviderKindOpenAIHTTP {
				out = append(out, backendAvailability{
					ID:           BackendOpenAIHTTPPrefix + p.ID,
					Name:         p.Name,
					Available:    true,
					BaseURL:      p.BaseURL,
					DefaultModel: p.DefaultModel,
					Kind:         p.Kind,
				})
				continue
			}
			out = append(out, backendAvailability{
				ID:           BackendClaudeAPIPrefix + p.ID,
				Name:         p.Name,
				Available:    claudeEntry.Available,
				Path:         claudeEntry.Path,
				BaseURL:      p.BaseURL,
				DefaultModel: p.DefaultModel,
				Kind:         p.Kind,
			})
		}
	}

	return out
}

func cmdBackends(args []string) int {
	return printJSON(probeBackends())
}
