package main

// What Claude itself says about its models and what it applies (#1174): the
// relay asks it (`initialize`, `get_settings`) with request ids of its own and
// hands the devices a cleaned event. The answers themselves name the account
// and hold the host's whole settings, so they are never logged or sent on.

import (
	"bytes"
	"encoding/json"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
)

const (
	relayAskPrefix = "jeansh-relay-"
	// The last cleaned answers, for a device that attaches to an agent asleep
	// after its relay was started again.
	infoFile         = "claude_info.json"
	maxModels        = 32
	maxSlashCommands = 512
	// How much of claude.err is read for the lines its exit is said with.
	stderrScanSize = 1 << 20
)

var (
	allEfforts  = []string{"low", "medium", "high", "xhigh", "max"}
	slashNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9:._-]{0,63}$`)
)

type claudeModel struct {
	Value         string   `json:"value"`
	ResolvedModel string   `json:"resolvedModel,omitempty"`
	DisplayName   string   `json:"displayName,omitempty"`
	EffortLevels  []string `json:"effortLevels"` // empty: the model takes no effort
}

type claudeApplied struct {
	Model              string `json:"model,omitempty"`
	Effort             string `json:"effort,omitempty"`
	Recommended        string `json:"recommended,omitempty"`
	Ultracode          bool   `json:"ultracode"`
	UltracodeAvailable bool   `json:"ultracode_available"`
}

type claudeInfo struct {
	Models  []claudeModel  `json:"models,omitempty"`
	Applied *claudeApplied `json:"applied,omitempty"`
	// The effort each model was seen to use with no level picked.
	Defaults map[string]string `json:"defaults,omitempty"`
}

func modelsEvent(m []claudeModel) map[string]any {
	return map[string]any{"relay": "claude_models", "models": m}
}

func commandsEvent(cmds []slashCommandInfo) map[string]any {
	if cmds == nil {
		cmds = []slashCommandInfo{}
	}
	return map[string]any{"relay": "available_commands", "commands": cmds}
}

func acpToSlashCommands(cmds []acpSlashCommand) []slashCommandInfo {
	out := make([]slashCommandInfo, 0, len(cmds))
	seen := map[string]bool{}
	for _, c := range cmds {
		if !slashNameRe.MatchString(c.Name) || seen[c.Name] || len(out) >= maxSlashCommands {
			continue
		}
		seen[c.Name] = true
		out = append(out, slashCommandInfo{
			Name:        c.Name,
			Description: cleanSlashText(c.Description, 256),
		})
	}
	return out
}

func (s *server) setSlashCommands(cmds []slashCommandInfo) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.setSlashCommandsLocked(cmds)
}

func (s *server) setSlashCommandsLocked(cmds []slashCommandInfo) {
	s.wakeCmdAsked = false
	if len(cmds) > 0 {
		s.meta.SlashCommands = append([]slashCommandInfo(nil), cmds...)
		s.meta.syncActiveBackendState()
		writeMeta(s.dir, s.meta)
	}
	s.emitRelayLocked(commandsEvent(cmds))
}

// appliedEvent is the claude_applied event; rid, when not empty, is the
// device's change that was read back.
func appliedEvent(a claudeApplied, rid string) map[string]any {
	ev := map[string]any{}
	b, _ := json.Marshal(a)
	json.Unmarshal(b, &ev)
	ev["relay"] = "claude_applied"
	if rid != "" {
		ev["request_id"] = rid
	}
	return ev
}

// askLineLocked is a control request of the relay's own, of a kind that its id
// keeps, so the answer is known for what it is.
func (s *server) askLineLocked(kind string, request map[string]any) (id string, line []byte) {
	s.asks++
	id = relayAskPrefix + kind + "-" + strconv.Itoa(s.asks)
	line, _ = json.Marshal(map[string]any{"type": "control_request", "request_id": id, "request": request})
	return id, line
}

// firstAsks is what a claude just started is asked, before anything else is
// written to it: its models, Ultracode again where it was on, and what it
// applies.
func (s *server) firstAsks() [][]byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.asOld {
		return nil
	}
	s.readBacks = map[string]string{}
	s.info.Applied = nil
	_, models := s.askLineLocked("init", map[string]any{"subtype": "initialize"})
	lines := [][]byte{models}
	// One picked while claude could not be told is asked for as a pick.
	if _, kept := s.meta.PickedFrom["ultracode"]; s.meta.Ultracode && !kept {
		_, on := s.askLineLocked("set", map[string]any{"subtype": "apply_flag_settings", "settings": map[string]any{"ultracode": true}})
		lines = append(lines, on)
	}
	_, get := s.askLineLocked("get", map[string]any{"subtype": "get_settings"})
	return append(lines, get)
}

// readBackLocked asks what Claude applies after a device's change rid: success
// alone says nothing about it.
func (s *server) readBackLocked(rid string) []byte {
	id, line := s.askLineLocked("get", map[string]any{"subtype": "get_settings"})
	if s.readBacks == nil {
		s.readBacks = map[string]string{}
	}
	s.readBacks[id] = rid
	return line
}

// relayAnswerLocked takes Claude's answer to one of the relay's own requests.
// An older Claude Code answers an error, or leaves fields out: then less is
// said, and nothing for the models when it lists none.
func (s *server) relayAnswerLocked(id string, body json.RawMessage) {
	rid := s.readBacks[id]
	delete(s.readBacks, id)
	var a struct {
		Commands []struct {
			Name         string   `json:"name"`
			Description  string   `json:"description"`
			ArgumentHint string   `json:"argumentHint"`
			Aliases      []string `json:"aliases"`
			Builtin      bool     `json:"builtin"`
		} `json:"commands"`
		Models []struct {
			Value                 string   `json:"value"`
			ResolvedModel         string   `json:"resolvedModel"`
			DisplayName           string   `json:"displayName"`
			SupportsEffort        bool     `json:"supportsEffort"`
			SupportedEffortLevels []string `json:"supportedEffortLevels"`
		} `json:"models"`
		Applied *struct {
			Model              string `json:"model"`
			Effort             string `json:"effort"`
			Ultracode          bool   `json:"ultracode"`
			UltracodeRequested *bool  `json:"ultracodeRequested"`
			UltracodeAvailable bool   `json:"ultracodeAvailable"`
		} `json:"applied"`
	}
	// A field of another type is left at its zero; the rest is still read.
	json.Unmarshal(body, &a)
	switch {
	case strings.HasPrefix(id, relayAskPrefix+"init-"):
		var models []claudeModel
		seen := map[string]bool{}
		for _, m := range a.Models {
			if !modelRe.MatchString(m.Value) || seen[m.Value] || len(models) == maxModels {
				continue
			}
			seen[m.Value] = true
			c := claudeModel{Value: m.Value, DisplayName: plainName(m.DisplayName), EffortLevels: []string{}}
			if modelRe.MatchString(m.ResolvedModel) {
				c.ResolvedModel = m.ResolvedModel
			}
			if m.SupportsEffort {
				levels := m.SupportedEffortLevels
				if len(levels) == 0 {
					levels = allEfforts
				}
				for _, l := range levels {
					if effortOK[l] && !slices.Contains(c.EffortLevels, l) {
						c.EffortLevels = append(c.EffortLevels, l)
					}
				}
			}
			models = append(models, c)
		}
		s.info.Models = models
		if len(models) > 0 {
			s.emitRelayLocked(modelsEvent(models))
		}
		var cmds []slashCommandInfo
		seenCmds := map[string]bool{}
		for _, cmd := range a.Commands {
			if !slashNameRe.MatchString(cmd.Name) || seenCmds[cmd.Name] || len(cmds) >= maxSlashCommands {
				continue
			}
			seenCmds[cmd.Name] = true
			c := slashCommandInfo{
				Name:         cmd.Name,
				Description:  cleanSlashText(cmd.Description, 256),
				ArgumentHint: cleanSlashText(cmd.ArgumentHint, 128),
				Builtin:      cmd.Builtin,
			}
			for _, al := range cmd.Aliases {
				if slashNameRe.MatchString(al) && !slices.Contains(c.Aliases, al) {
					c.Aliases = append(c.Aliases, al)
				}
			}
			cmds = append(cmds, c)
		}
		if len(cmds) > 0 {
			s.setSlashCommandsLocked(cmds)
		} else if s.wakeCmdAsked {
			s.wakeCmdAsked = false
			s.emitRelayLocked(commandsEvent(nil))
		}
	case strings.HasPrefix(id, relayAskPrefix+"get-") && a.Applied != nil:
		got := a.Applied
		c := claudeApplied{Ultracode: got.Ultracode, UltracodeAvailable: got.UltracodeAvailable}
		if s.modelAllowedLocked(got.Model) {
			c.Model = got.Model
		}
		if effortOK[got.Effort] {
			c.Effort = got.Effort
		}
		// With no level picked, what is applied is the model's own default.
		if s.meta.Effort == "" && s.childEffort == "" && !hasFlag(s.extra, "--effort") && c.Model != "" && c.Effort != "" {
			if s.info.Defaults == nil || len(s.info.Defaults) >= maxModels {
				s.info.Defaults = map[string]string{}
			}
			s.info.Defaults[c.Model] = c.Effort
		}
		c.Recommended = s.info.Defaults[c.Model]
		// A change can turn Ultracode off by itself, as another effort does;
		// one picked since, and not yet asked for, stands.
		if _, kept := s.meta.PickedFrom["ultracode"]; !kept && rid != "" && got.UltracodeRequested != nil && s.meta.Ultracode != *got.UltracodeRequested {
			s.meta.Ultracode = *got.UltracodeRequested
			writeMeta(s.dir, s.meta)
		}
		s.info.Applied = &c
		s.emitRelayLocked(appliedEvent(c, rid))
		if rid != "" && rid == s.ultraPick {
			s.ultraPick = ""
			if !c.Ultracode {
				s.emitRelayLocked(map[string]any{"relay": "rejected",
					"reason": "Ultracode did not turn on: Claude Code accepted it, and says it is not in effect."})
			}
		}
	default:
		return
	}
	s.saveInfoLocked()
}

// setBackendInfo updates s.info (models and/or applied) from a non-Claude
// backend (such as ACP/agy), emits the corresponding relay events, and
// persists claude_info.json so attaching clients receive them as banners.
func (s *server) setBackendInfo(models []claudeModel, applied *claudeApplied, rid string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	changed := false
	if len(models) > 0 {
		s.info.Models = models
		s.emitRelayLocked(modelsEvent(models))
		changed = true
	}
	if applied != nil {
		c := *applied
		s.info.Applied = &c
		s.emitRelayLocked(appliedEvent(c, rid))
		changed = true
	}
	if changed {
		s.saveInfoLocked()
	}
}

func infoFileForBackend(backend string) string {
	b := normalizeBackend(backend)
	if b == BackendClaude {
		return infoFile
	}
	return "backend_info_" + strings.ReplaceAll(b, ":", "_") + ".json"
}

func (s *server) saveInfoLocked() {
	b, _ := json.Marshal(s.info)
	writeFileAtomic(filepath.Join(s.dir, infoFileForBackend(s.backendIDLocked())), append(b, '\n'))
}

func (s *server) loadInfoLocked() {
	s.info = claudeInfo{}
	if b, err := readFileRetry(filepath.Join(s.dir, infoFileForBackend(s.backendIDLocked()))); err == nil {
		json.Unmarshal(b, &s.info)
	}
}

func (s *server) loadInfo() {
	s.mu.Lock()
	s.loadInfoLocked()
	s.mu.Unlock()
}

// infoEvents are the cleaned events as they stand, for a device that attaches
// after they were logged, or from a tail that leaves them out.
func (s *server) infoEvents() []map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []map[string]any
	if len(s.info.Models) > 0 {
		out = append(out, modelsEvent(s.info.Models))
	}
	if s.info.Applied != nil {
		out = append(out, appliedEvent(*s.info.Applied, ""))
	}
	if len(s.meta.SlashCommands) > 0 {
		out = append(out, commandsEvent(s.meta.SlashCommands))
	}
	return out
}

func cleanSlashText(v string, maxRunes int) string {
	r := []rune(strings.TrimSpace(strings.Map(func(r rune) rune {
		if r == '\t' {
			return ' '
		}
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, v)))
	if len(r) > maxRunes {
		r = r[:maxRunes]
	}
	return string(r)
}

func plainName(v string) string {
	r := []rune(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, v))
	if len(r) > 64 {
		r = r[:64]
	}
	return string(r)
}

// controlWords marks a line of the control protocol.
var controlWords = regexp.MustCompile(`"control_(response|request)"`)

// controlPiece says that a line, not one whole event, holds a piece of one.
func controlPiece(line []byte) bool {
	if controlWords.Match(line) || bytes.Contains(line, []byte(relayAskPrefix)) || bytes.HasPrefix(line, []byte(`{"`)) {
		return true
	}
	at := bytes.Index(line, []byte(`{"type":`))
	return at >= 0 && !json.Valid(line[at:])
}

// privateAnswer says that a control response carries what must stay on this
// host: the account, or its Claude settings. However it was asked for.
func privateAnswer(body json.RawMessage) bool {
	var m map[string]json.RawMessage
	if json.Unmarshal(body, &m) != nil {
		return false
	}
	for _, k := range []string{"account", "effective", "sources"} {
		if _, has := m[k]; has {
			return true
		}
	}
	return false
}
