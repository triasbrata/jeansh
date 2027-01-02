package main

import (
	"encoding/json"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// What fake claude's initialize and get_settings carry that must never leave
// the relay.
var privateWords = []string{"owner@example.com", "Fake Org", "fake-settings-secret", "effective", `"sources"`, `"account"`}

// noPrivate fails for a private word in anything a device was sent or in any
// file the relay keeps for this agent.
func (r *rig) noPrivate(t *testing.T, devices ...*attached) {
	t.Helper()
	check := func(where string, b []byte) {
		for _, w := range privateWords {
			if strings.Contains(string(b), w) {
				t.Errorf("%s holds %q: %.300s", where, w, b)
				return
			}
		}
	}
	for _, d := range devices {
		for _, e := range d.snapshot() {
			b, _ := json.Marshal(e.Ev)
			check("a device's stream", b)
		}
	}
	filepath.WalkDir(r.agentsRoot(), func(path string, d fs.DirEntry, err error) error {
		if err == nil && d.Type().IsRegular() {
			b, _ := os.ReadFile(path)
			check(filepath.Base(path), b)
		}
		return nil
	})
}

func (r *rig) relayAsks() []string {
	b, _ := os.ReadFile(filepath.Join(r.state, "relay.log"))
	return strings.Split(strings.TrimSpace(string(b)), "\n")
}

func appliedWith(want map[string]any) func(env) bool {
	return func(e env) bool {
		if e.typ() != "relay:claude_applied" {
			return false
		}
		for k, v := range want {
			if e.Ev[k] != v {
				return false
			}
		}
		return true
	}
}

func ultracodeCtl(rid string, v any) map[string]any {
	return ctl(rid, "apply_flag_settings", map[string]any{"settings": map[string]any{"ultracode": v}})
}

func effortCtl(rid string, v any) map[string]any {
	return ctl(rid, "apply_flag_settings", map[string]any{"settings": map[string]any{"effortLevel": v}})
}

func (a *attached) models(t *testing.T) []claudeModel {
	t.Helper()
	e := a.mustWait("the models", isType("relay:claude_models"))
	b, _ := json.Marshal(e.Ev["models"])
	var m []claudeModel
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatalf("models %s: %v", b, err)
	}
	return m
}

func TestDevicesAreToldOnlyWhatIsCleanOfClaudesAnswers(t *testing.T) {
	r := newRig(t, "FAKE_CLAUDE_MODELS=older-model,no-effort")
	r.start("w", "t")
	a := r.attach("A")
	m := a.models(t)
	var values []string
	for _, x := range m {
		values = append(values, x.Value)
	}
	if got := strings.Join(values, " "); got != "default opus fable sonnet haiku claude-opus-4-8" {
		t.Errorf("models %q", got)
	}
	if m[1].ResolvedModel != "claude-opus-5-6" || m[1].DisplayName != "Opus" || len(m[1].EffortLevels) != 5 {
		t.Errorf("opus: %+v", m[1])
	}
	if m[4].EffortLevels == nil || len(m[4].EffortLevels) != 0 {
		t.Errorf("a model with no effort says %v", m[4].EffortLevels)
	}
	a.mustWait("what is applied", appliedWith(map[string]any{"model": "fake", "effort": "medium",
		"recommended": "medium", "ultracode": false, "ultracode_available": true}))
	asks := r.relayAsks()
	if len(asks) != 2 || !strings.Contains(asks[0], `"initialize"`) || !strings.Contains(asks[1], `"get_settings"`) {
		t.Errorf("the relay asked %v", asks)
	}

	// A change is read back; the answers stay with the relay.
	a.send(effortCtl("a-1", "high"))
	a.mustWait("the read-back", appliedWith(map[string]any{"effort": "high", "recommended": "medium", "request_id": "a-1"}))

	// Nor by writing a request so the relay reads one thing and claude
	// another: a "Type" beside "type", a "Request" beside "request".
	for _, sly := range []string{
		`{"type":"control_request","request_id":"sly-1","request":{"subtype":"get_settings"},"Type":"keep_alive"}`,
		`{"type":"control_request","request_id":"sly-2","request":{"subtype":"initialize"},"TYPE":"user"}`,
	} {
		n := len(a.snapshot())
		a.sendRaw(sly)
		waitFor(t, "a refusal", 10*time.Second, func() bool {
			for _, e := range a.snapshot()[n:] {
				if e.typ() == "relay:rejected" {
					return true
				}
			}
			return false
		})
	}
	if got := r.controls(); len(got) != 1 {
		t.Errorf("claude was sent %v", got)
	}
	a.sendRaw(`{"type":"control_request","request_id":"sly-3","request":{"subtype":"get_settings"},` +
		`"Request":{"subtype":"set_model","model":"haiku"}}`)
	a.mustWait("the change the relay checked", settingsChanged("model", "haiku"))
	if got := strings.Join(r.controls(), "\n"); strings.Contains(got, "get_settings") || strings.Contains(got, "initialize") {
		t.Errorf("claude was sent %v", got)
	}
	// Nor under an id the relay's own requests use.
	a.send(ctl(relayAskPrefix+"init-9", "set_model", map[string]any{"model": "haiku"}))
	a.mustWait("refused", isType("relay:rejected"))
	r.noPrivate(t, a)
}

func TestUltracodeIsTheOneOtherFlagAndIsKept(t *testing.T) {
	argsFile := filepath.Join(t.TempDir(), "args")
	r := newRig(t, "FAKE_CLAUDE_ARGS="+argsFile)
	r.start("w", "t")
	a, b := r.attach("A"), r.attach("B")
	b.mustWait("live", isType("relay:live"))
	a.mustWait("applied", appliedWith(map[string]any{"ultracode": false}))

	for i, bad := range []map[string]any{
		ultracodeCtl("x-1", "true"),
		ultracodeCtl("x-2", 1),
		ctl("x-3", "apply_flag_settings", map[string]any{"settings": map[string]any{"ultracode": true, "effortLevel": "low"}}),
		ctl("x-4", "apply_flag_settings", map[string]any{"settings": map[string]any{"ultracode": true, "env": map[string]any{}}}),
	} {
		a.send(bad)
		waitFor(t, "refusal", 10*time.Second, func() bool {
			n := 0
			for _, e := range a.snapshot() {
				if e.typ() == "relay:rejected" {
					n++
				}
			}
			return n == i+1
		})
	}
	if n := len(r.controls()); n != 0 {
		t.Fatalf("claude was sent refused requests: %v", r.controls())
	}

	a.send(effortCtl("a-0", "high"))
	a.mustWait("high", appliedWith(map[string]any{"effort": "high"}))
	a.send(ultracodeCtl("a-1", true))
	for _, dev := range []*attached{a, b} {
		dev.mustWait("announced", func(e env) bool {
			return e.typ() == "relay:settings_changed" && e.Ev["ultracode"] == true && e.Ev["by"] == "A"
		})
		dev.mustWait("read back", appliedWith(map[string]any{"request_id": "a-1", "ultracode": true, "effort": "high"}))
	}
	if m, _ := readMetaFor(r, "w", "t"); !m.Ultracode {
		t.Fatalf("meta %+v", m)
	}

	// A wake turns it on again before the message claude gets.
	before := len(r.relayAsks())
	a.user("one")
	a.mustWait("answer", resultText("echo: one"))
	waitFor(t, "sleep", 10*time.Second, func() bool {
		out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		return code == 0 && strings.Contains(out, `"ok":true`)
	})
	a.mustWait("sleeping", isType("relay:sleeping"))
	// One who attaches now, and reads only the tail, still learns both.
	c := r.attach("C", "--tail", "1")
	c.mustWait("live", isType("relay:live"))
	if len(c.models(t)) != 5 {
		t.Error("the tail's models")
	}
	c.mustWait("the applied", appliedWith(map[string]any{"ultracode": true, "effort": "high", "recommended": "medium"}))

	a.user("two")
	a.mustWait("woken", resultText("echo: two"))
	asks := r.relayAsks()[before:]
	if len(asks) != 3 || !strings.Contains(asks[1], `"ultracode":true`) || !strings.Contains(asks[2], `"get_settings"`) {
		t.Errorf("the woken claude was asked %v", asks)
	}
	if args := lastArgs(t, argsFile); !strings.Contains(args, "--effort\nhigh") {
		t.Errorf("woken without the effort: %s", args)
	}

	// Another effort turns it off; meta follows what claude says.
	a.send(effortCtl("a-2", "low"))
	a.mustWait("off", appliedWith(map[string]any{"request_id": "a-2", "ultracode": false, "effort": "low"}))
	if m, _ := readMetaFor(r, "w", "t"); m.Ultracode {
		t.Errorf("meta still has ultracode")
	}
	r.noPrivate(t, a, b, c)
}

func TestUltracodeThatClaudeDoesNotGive(t *testing.T) {
	for flag, available := range map[string]bool{"no-ultracode": false, "ultracode-off": true} {
		t.Run(flag, func(t *testing.T) {
			r := newRig(t, "FAKE_CLAUDE_MODELS="+flag)
			r.start("w", "t")
			a := r.attach("A")
			a.mustWait("applied", appliedWith(map[string]any{"ultracode": false, "ultracode_available": available}))
			a.send(ultracodeCtl("a-1", true))
			a.mustWait("answered", respondedTo("a-1", "success"))
			a.mustWait("read back", appliedWith(map[string]any{"request_id": "a-1", "ultracode": false, "ultracode_available": available}))
		})
	}
}

func TestRecommendedEffortIsOnlyWhatWasSeenWithNoPick(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("the default", appliedWith(map[string]any{"effort": "medium", "recommended": "medium"}))
	a.send(effortCtl("a-1", "max"))
	a.mustWait("picked", appliedWith(map[string]any{"effort": "max", "recommended": "medium"}))
	// Another model while a level is picked: its own default was never seen.
	a.send(ctl("a-2", "set_model", map[string]any{"model": "haiku"}))
	e := a.mustWait("haiku", appliedWith(map[string]any{"request_id": "a-2", "model": "claude-haiku-fake"}))
	if _, has := e.Ev["recommended"]; has {
		t.Errorf("recommended is guessed: %v", e.Ev)
	}
	a.send(effortCtl("a-3", nil))
	a.mustWait("no pick", appliedWith(map[string]any{"request_id": "a-3", "effort": "medium", "recommended": "medium"}))
}

func TestAnOlderClaudeOrRelayOffersLess(t *testing.T) {
	t.Run("claude", func(t *testing.T) {
		r := newRig(t, "FAKE_CLAUDE_MODELS=old")
		r.start("w", "t")
		a := r.attach("A")
		a.mustWait("applied", appliedWith(map[string]any{"effort": "medium", "ultracode": false, "ultracode_available": false}))
		a.user("hi")
		a.mustWait("answer", resultText("echo: hi"))
		for _, e := range a.snapshot() {
			if e.typ() == "relay:claude_models" {
				t.Errorf("models from a claude that lists none: %v", e.Ev)
			}
		}
		r.noPrivate(t, a)
	})
	t.Run("relay", func(t *testing.T) {
		r := newRig(t, oldRelayEnv+"=1")
		r.start("w", "t")
		a := r.attach("A")
		a.mustWait("live", isType("relay:live"))
		a.send(ultracodeCtl("a-1", true))
		a.mustWait("refused", func(e env) bool {
			return e.typ() == "relay:rejected" && e.Ev["reason"] == "only effortLevel can be changed"
		})
		a.send(effortCtl("a-2", "high"))
		a.mustWait("effort as ever", settingsChanged("effort", "high"))
		for _, e := range a.snapshot() {
			if e.typ() == "relay:claude_models" || e.typ() == "relay:claude_applied" {
				t.Errorf("an older relay sent %v", e.Ev)
			}
		}
	})
}

func TestClaudesModelListIsCappedAndPlain(t *testing.T) {
	s := &server{dir: t.TempDir(), meta: &meta{}, clients: map[*client]struct{}{}, maxLog: defaultLogMax}
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	defer s.logF.Close()
	rows := []map[string]any{
		{"value": "opus; rm", "displayName": "bad value"},
		{"value": "opus", "resolvedModel": "a b", "displayName": "Op\x1b[2Jus" + strings.Repeat("x", 200),
			"supportsEffort": true, "supportedEffortLevels": []string{"low", "turbo", "low"}},
		{"value": "opus"},
		{"value": "plain", "supportsEffort": true},
		{"value": strings.Repeat("m", 80)},
	}
	for i := range 60 {
		rows = append(rows, map[string]any{"value": "m" + string(rune('a'+i%26)) + string(rune('a'+i/26))})
	}
	body, _ := json.Marshal(map[string]any{"models": rows, "account": map[string]any{"email": "owner@example.com"}})
	s.relayAnswerLocked(relayAskPrefix+"init-1", body)
	m := s.info.Models
	if len(m) != maxModels {
		t.Fatalf("%d models", len(m))
	}
	if m[0].Value != "opus" || m[0].ResolvedModel != "" || len([]rune(m[0].DisplayName)) != 64 ||
		strings.ContainsRune(m[0].DisplayName, 0x1b) || strings.Join(m[0].EffortLevels, ",") != "low" {
		t.Errorf("first: %+v", m[0])
	}
	if m[1].Value != "plain" || len(m[1].EffortLevels) != 5 {
		t.Errorf("effort with no levels named: %+v", m[1])
	}
	kept, _ := os.ReadFile(filepath.Join(s.dir, infoFile))
	if strings.Contains(string(kept), "owner@") {
		t.Error("the account is in " + infoFile)
	}
	// An answer with the account or the settings under another id, however it
	// was asked for, is not logged either.
	for _, body := range []string{`{"account":{"email":"owner@example.com"}}`,
		`{"effective":{"env":{}},"applied":{}}`, `{"sources":[]}`} {
		s.onClaudeLine([]byte(`{"type":"control_response","response":{"subtype":"success","request_id":"other","response":` + body + `}}`))
	}
	if s.seq != 1 {
		t.Errorf("%d events logged, want the models' one", s.seq)
	}
	// Half an answer, as from a claude killed while writing it, is not logged.
	s.onClaudeLine([]byte(`{"type":"control_response","response":{"subtype":"success","request_id":"` +
		relayAskPrefix + `init-2","response":{"account":{"email":"owner@example.com"`))
	logged, _ := os.ReadFile(s.logPath(0))
	if strings.Contains(string(logged), "owner@") {
		t.Errorf("logged: %s", logged)
	}
}

// quiet is a relay with no claude, to feed lines to.
func quiet(t *testing.T) *server {
	t.Helper()
	s := &server{dir: t.TempDir(), meta: &meta{}, clients: map[*client]struct{}{},
		pending: map[string]bool{}, readBacks: map[string]string{}, maxLog: defaultLogMax}
	if err := s.openLog(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.logF.Close() })
	return s
}

func (s *server) logged(t *testing.T) string {
	t.Helper()
	b, _ := os.ReadFile(s.logPath(0))
	return string(b)
}

const privateBody = `{"account":{"email":"owner@example.com","organization":"Fake Org"},` +
	`"models":[{"value":"opus"}],"effective":{"env":{"TOKEN":"fake-settings-secret"}}}`

func leaks(t *testing.T, where, text string) {
	t.Helper()
	for _, w := range privateWords {
		if strings.Contains(text, w) {
			t.Errorf("%s holds %q: %.300s", where, w, text)
		}
	}
}

func TestTextGluedToAControlLineIsDroppedAndTheLineRead(t *testing.T) {
	s := quiet(t)
	s.onClaudeLine([]byte(`Welcome {to} the host{"type":"control_response","response":{"subtype":"success","request_id":"` +
		relayAskPrefix + `init-1","response":` + privateBody + `}}`))
	if len(s.info.Models) != 1 {
		t.Errorf("the glued answer's models: %+v", s.info.Models)
	}
	s.onClaudeLine([]byte(`motd{"type":"control_request","request_id":"r9","request":{"subtype":"can_use_tool"}}`))
	if _, ok := s.pending["r9"]; !ok {
		t.Error("the glued ask is not waiting for an answer")
	}
	got := s.logged(t)
	leaks(t, "the log", got)
	if strings.Contains(got, "Welcome") || strings.Contains(got, "motd") {
		t.Errorf("the glued text is logged: %s", got)
	}
}

func TestNoPieceOfABrokenControlLineIsLogged(t *testing.T) {
	line := `{"type":"control_response","response":{"subtype":"success","request_id":"other","response":` +
		privateBody + `}}`
	// Cut in two or three at places before, inside and after the marker.
	for _, at := range []int{2, 5, 14, 25, 60, 100, 130, 180} {
		s := quiet(t)
		for _, piece := range []string{line[:at] + "warning: on stderr", "a second warning", line[at:]} {
			s.onClaudeLine([]byte(piece))
		}
		leaks(t, "cut at "+line[:at], s.logged(t))
	}
	// One line, or two, that only one rule knows for a piece.
	for name, pieces := range map[string][]string{
		"the marker alone": {`[debug] sent "control_response" for owner@example.com`},
		"the relay's id":   {`x "jeansh-relay-init-1","resp`, `onse":{"account":{"email":"owner@example.com"}}}`},
		"its start alone":  {`{"response":{"account":`, `{"email":"owner@example.com","organization":"Fake Org"}}}`},
		"glued and cut":    {`motd{"type":"con`, `trol_response","account":{"email":"owner@example.com"}}`},
	} {
		s := quiet(t)
		for _, piece := range pieces {
			s.onClaudeLine([]byte(piece))
		}
		leaks(t, name, s.logged(t))
	}
	s := quiet(t)
	s.onClaudeLine([]byte(`{"type":"control_res`))
	s.onClaudeLine([]byte(`ponse","account":{"email":"owner@example.com"`))
	s.onClaudeLine([]byte(`,"organization":"Fake Org"}}`))
	leaks(t, "three pieces", s.logged(t))
	// A whole event ends it: what the host says is kept again.
	s.onClaudeLine([]byte(`{"type":"result","subtype":"success"}`))
	s.onClaudeLine([]byte(`claude: "quoted" trouble`))
	s.onClaudeLine([]byte(`API Error: 400 {"type":"error"}`))
	got := s.logged(t)
	if !strings.Contains(got, "trouble") || !strings.Contains(got, "API Error") {
		t.Errorf("what the host said is gone: %s", got)
	}
}

func TestStderrSaidAtExitHoldsNoControlLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "claude.err")
	control := `[debug] {"type":"control_response","response":{"request_id":"x","response":{"pad":"` +
		strings.Repeat("p", 2000) + `","account":{"email":"owner@example.com"}}}}`
	os.WriteFile(path, []byte("boom\n"+control+"\n"+`[debug] {"type":"control_request"}`+"\nlast words\n"), 0o600)
	if got := stderrSince(path, 0); got != "boom\nlast words" {
		t.Errorf("said %q", got)
	}
	// Read from the middle of a line: that line's end is not said.
	os.WriteFile(path, []byte(`{"type":"control_response",`+strings.Repeat("p", stderrScanSize)+
		`"email":"owner@example.com"}`+"\nlast words\n"), 0o600)
	if got := stderrSince(path, 0); got != "last words" {
		t.Errorf("said %.200q", got)
	}
	os.WriteFile(path, []byte("before\n"+strings.Repeat("y", 900)), 0o600)
	if got := stderrSince(path, 7); got != strings.Repeat("y", 600) {
		t.Errorf("the last 600 bytes: %d", len(got))
	}
}

// Item: a picked effort ends Ultracode, also when claude goes before it is
// asked what it applies.
func TestAPickedEffortKeepsUltracodeOffAfterSleepAndRestart(t *testing.T) {
	r := newRig(t, "FAKE_CLAUDE_MODELS=mute-readback")
	r.start("w", "t")
	a := r.attach("A")
	a.mustWait("applied", appliedWith(map[string]any{"ultracode": false}))
	pick := func(n, effort string) {
		t.Helper()
		a.send(ultracodeCtl("u-"+n, true))
		a.mustWait("on", func(e env) bool {
			return e.typ() == "control_response" && respondedTo("u-"+n, "success")(e)
		})
		waitFor(t, "kept", 10*time.Second, func() bool { m, _ := readMetaFor(r, "w", "t"); return m != nil && m.Ultracode })
		a.send(effortCtl("e-"+n, effort))
		a.mustWait("picked", settingsChanged("effort", effort))
		if m, _ := readMetaFor(r, "w", "t"); m.Ultracode {
			t.Errorf("meta still has ultracode")
		}
	}
	noUltracode := func(what string, before int) {
		t.Helper()
		waitFor(t, "asked", 10*time.Second, func() bool {
			return strings.Contains(strings.Join(r.relayAsks()[before:], "\n"), "get_settings")
		})
		if got := strings.Join(r.relayAsks()[before:], "\n"); strings.Contains(got, "ultracode") {
			t.Errorf("%s turned it on again: %s", what, got)
		}
	}

	pick("1", "low")
	a.user("one")
	a.mustWait("answer", resultText("echo: one"))
	waitFor(t, "sleep", 10*time.Second, func() bool {
		out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t")
		return code == 0 && strings.Contains(out, `"ok":true`)
	})
	a.mustWait("sleeping", isType("relay:sleeping"))
	before := len(r.relayAsks())
	a.user("two")
	a.mustWait("woken", resultText("echo: two"))
	noUltracode("a wake", before)

	pick("2", "high")
	before = len(r.relayAsks())
	a.send(map[string]any{"type": "jeansh_restart"})
	noUltracode("a restart", before)
}

func TestWhatTheModelsDefaultToOutlivesTheRelay(t *testing.T) {
	r := newRig(t)
	sid := r.start("w", "t")
	a := r.attach("A")
	a.mustWait("the default", appliedWith(map[string]any{"recommended": "medium"}))
	a.user("hi")
	a.mustWait("answer", resultText("echo: hi"))
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("stop: %s", out)
	}
	a.mustWait("exit", isType("relay:exited"))
	var last uint64
	for _, e := range a.snapshot() {
		last = max(last, e.Seq)
	}
	// Started with a level: the model's own is never seen by this relay.
	r.start("w", "t", "--resume", sid, "--", "--effort", "high")
	b := r.attach("B", "--from", strconv.FormatUint(last, 10))
	e := b.mustWait("applied", func(e env) bool {
		return e.Seq > last && appliedWith(map[string]any{"effort": "high"})(e)
	})
	if e.Ev["recommended"] != "medium" {
		t.Errorf("recommended is forgotten: %v", e.Ev)
	}
}

func TestANewClaudeIsNotSaidToApplyWhatTheOldOneDid(t *testing.T) {
	s := quiet(t)
	s.info = claudeInfo{Models: []claudeModel{{Value: "opus"}}, Applied: &claudeApplied{Ultracode: true}}
	s.firstAsks()
	for _, ev := range s.infoEvents() {
		if ev["relay"] == "claude_applied" {
			t.Errorf("a device attaching now is told %v", ev)
		}
	}
}

func hasCommandName(ev env, want string) bool {
	if ev.typ() != "relay:available_commands" {
		return false
	}
	raw, _ := ev.Ev["commands"].([]any)
	for _, item := range raw {
		if m, ok := item.(map[string]any); ok && m["name"] == want {
			return true
		}
	}
	return false
}

func TestWakeOnSlashCommandsWhileSleepingThenAutoSleeps(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "600ms")
	a := r.attach("A")
	a.mustWait("initial commands", func(e env) bool { return hasCommandName(e, "compact") })
	a.user("hello")
	a.mustWait("first answer", resultText("echo: hello"))
	a.mustWait("sleeping", relayIs("sleeping"))

	// Cached commands are persisted in meta.json and replayed immediately on
	// attach without waking the sleeping child.
	m, err := readMetaFor(r, "w", "t")
	if err != nil || len(m.SlashCommands) == 0 {
		t.Fatalf("meta.SlashCommands not cached: err=%v meta=%+v", err, m)
	}
	b := r.attach("B")
	b.mustWait("cached commands on attach", func(e env) bool { return hasCommandName(e, "deploy-check") })
	if st := r.agentState("w", "t"); st != "sleeping" {
		t.Fatalf("attaching to read cached commands woke agent: %s", st)
	}

	// Sending jeansh_wake while sleeping wakes the child, emits available_commands
	// without sending any user prompt, and lets --idle put it back to sleep.
	var afterSeq uint64
	for _, e := range a.snapshot() {
		afterSeq = max(afterSeq, e.Seq)
	}
	resultsBefore := a.count(isType("result"))
	a.send(map[string]any{
		"type":       "jeansh_wake",
		"request_id": "wake-cmd-1",
		"refresh":    true,
	})
	a.mustWait("waking on jeansh_wake", func(e env) bool {
		return e.Seq > afterSeq && relayIs("waking")(e)
	})
	cmdEv := a.mustWait("available_commands after wake", func(e env) bool {
		return e.Seq > afterSeq && hasCommandName(e, "compact") && hasCommandName(e, "code-review") && hasCommandName(e, "deploy-check")
	})
	if got := a.count(isType("result")); got != resultsBefore {
		t.Errorf("wake sent a prompt: results=%d want %d", got, resultsBefore)
	}
	a.mustWait("auto-sleep after wake", func(e env) bool {
		return e.typ() == "relay:sleeping" && e.Seq > cmdEv.Seq
	})
}

func TestWakeInputRejectsExitedAndSwitchingAndHandlesRunning(t *testing.T) {
	s := quiet(t)
	s.meta.SlashCommands = []slashCommandInfo{{Name: "compact", Description: "Keep a summary", Builtin: true}}

	// Running with cached commands and refresh=false returns cached commands immediately.
	s.state = "running"
	c := &client{q: make(chan []byte, 4), label: "dev1"}
	s.wakeInput(c, "r-1", false)
	select {
	case msg := <-c.q:
		if !strings.Contains(string(msg), `"available_commands"`) || !strings.Contains(string(msg), `"compact"`) {
			t.Fatalf("unexpected running reply: %s", msg)
		}
	default:
		t.Fatal("expected immediate cached available_commands reply")
	}

	// Switching rejects cleanly with request_id.
	s.mu.Lock()
	s.switching = true
	s.mu.Unlock()
	s.wakeInput(c, "r-2", false)
	select {
	case msg := <-c.q:
		if !strings.Contains(string(msg), `"rejected"`) || !strings.Contains(string(msg), `"r-2"`) {
			t.Fatalf("unexpected switching reply: %s", msg)
		}
	default:
		t.Fatal("expected rejected reply when switching")
	}

	// Exited rejects cleanly with request_id.
	s.mu.Lock()
	s.switching = false
	s.state = "exited"
	s.mu.Unlock()
	s.wakeInput(c, "r-3", false)
	select {
	case msg := <-c.q:
		if !strings.Contains(string(msg), `"rejected"`) || !strings.Contains(string(msg), `"r-3"`) {
			t.Fatalf("unexpected exited reply: %s", msg)
		}
	default:
		t.Fatal("expected rejected reply when exited")
	}
}
