package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// allowWith is an Allow that also carries permission updates.
func allowWith(rid string, ups any) map[string]any {
	return map[string]any{"type": "control_response", "response": map[string]any{
		"subtype": "success", "request_id": rid, "response": map[string]any{
			"behavior": "allow", "updatedInput": map[string]any{}, "updatedPermissions": ups}}}
}

func addRule(dest, cmd string) map[string]any {
	return map[string]any{"type": "addRules", "behavior": "allow", "destination": dest,
		"rules": []any{map[string]any{"toolName": "Bash", "ruleContent": cmd}}}
}

func (r *rig) rulesLog() string {
	b, _ := os.ReadFile(filepath.Join(r.state, "rules.log"))
	return string(b)
}

func isAsk(e env) bool { return e.typ() == "control_request" }

// An Allow's updatedPermissions reaches claude as written, claude adds the
// rule, and the same call asked for again is not asked about again.
func TestAllowWithRuleReachesClaudeAndIsNotAskedTwice(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("RUN go test ./...")
	ask := a.mustWait("ask", isAsk)
	rid := ask.Ev["request_id"].(string)
	req, _ := ask.Ev["request"].(map[string]any)
	if _, has := req["permission_suggestions"]; !has {
		t.Fatalf("the ask carries no permission_suggestions: %v", req)
	}
	a.send(allowWith(rid, []any{addRule("session", "go test ./...")}))
	a.mustWait("ran", resultText("ran go test ./..."))
	if log := r.rulesLog(); !strings.Contains(log, "session Bash(go test ./...)") {
		t.Errorf("claude did not get the rule:\n%s", log)
	}
	// The response line reached claude with updatedPermissions intact.
	b, _ := os.ReadFile(filepath.Join(r.state, "responses.log"))
	var got struct {
		Response struct {
			Response struct {
				UP []map[string]any `json:"updatedPermissions"`
			} `json:"response"`
		} `json:"response"`
	}
	if err := json.Unmarshal([]byte(strings.TrimSpace(string(b))), &got); err != nil || len(got.Response.Response.UP) != 1 {
		t.Fatalf("responses.log: %s (%v)", b, err)
	}

	a.user("RUN go test ./...")
	waitFor(t, "ran again", 5*time.Second, func() bool { return countRan(r) == 2 })
	n := 0
	for _, e := range a.snapshot() {
		if isAsk(e) {
			n++
		}
	}
	if n != 1 {
		t.Errorf("claude asked %d times for the same call, want 1", n)
	}
}

func countRan(r *rig) int { return strings.Count(r.rulesLog(), "ran ") }

// A plain Allow adds no rule: the same call asks again.
func TestPlainAllowAddsNoRule(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("RUN ls -la")
	rid := a.mustWait("ask", isAsk).Ev["request_id"].(string)
	a.send(allowMsg(rid))
	a.mustWait("ran", resultText("ran ls -la"))
	a.user("RUN ls -la")
	waitFor(t, "second ask", 5*time.Second, func() bool {
		n := 0
		for _, e := range a.snapshot() {
			if isAsk(e) {
				n++
			}
		}
		return n == 2
	})
}

// The relay refuses what an Allow may not carry, and the ask stays open for
// a proper answer.
func TestUpdatedPermissionsAreVetted(t *testing.T) {
	bad := map[string]any{
		"a mode":           []any{map[string]any{"type": "setMode", "mode": "bypassPermissions", "destination": "session"}},
		"a folder":         []any{map[string]any{"type": "addDirectories", "directories": []any{"/"}, "destination": "session"}},
		"a deny rule":      []any{map[string]any{"type": "addRules", "behavior": "deny", "destination": "session", "rules": []any{map[string]any{"toolName": "Bash"}}}},
		"user settings":    []any{addRule("userSettings", "ls")},
		"project settings": []any{addRule("projectSettings", "ls")},
		"no rules":         []any{map[string]any{"type": "addRules", "behavior": "allow", "destination": "session", "rules": []any{}}},
		"an empty list":    []any{},
		"not a list":       "yes",
		"a control byte":   []any{addRule("session", "ls\nrm -rf /")},
		"an unnamed tool":  []any{map[string]any{"type": "addRules", "behavior": "allow", "destination": "session", "rules": []any{map[string]any{"ruleContent": "x"}}}},
		"a huge rule":      []any{addRule("session", strings.Repeat("x", 3000))},
		"too many updates": manyUpdates(9),
	}
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("RUN make")
	rid := a.mustWait("ask", isAsk).Ev["request_id"].(string)
	for name, ups := range bad {
		a.send(allowWith(rid, ups))
		a.mustWait("rejected: "+name, func(e env) bool {
			return e.typ() == "relay:rejected" && e.Ev["request_id"] == rid &&
				strings.Contains(e.Ev["reason"].(string), "updatedPermissions")
		})
	}
	time.Sleep(200 * time.Millisecond)
	if n := r.responseCount(); n != 0 {
		t.Fatalf("claude got %d answers although every one was refused", n)
	}
	// The ask is still open: a good answer is taken, from a second device too.
	b := r.attach("B", "--from", "0")
	b.mustWait("replayed ask", isAsk)
	b.send(allowWith(rid, []any{addRule("localSettings", "make")}))
	a.mustWait("ran", resultText("ran make"))
	a.mustWait("answered by B", func(e env) bool {
		return e.typ() == "relay:answered" && e.Ev["request_id"] == rid && e.Ev["by"] == "B"
	})
	if log := r.rulesLog(); !strings.Contains(log, "localSettings Bash(make)") {
		t.Errorf("rule not added:\n%s", log)
	}
}

func manyUpdates(n int) []any {
	out := make([]any, n)
	for i := range out {
		out[i] = addRule("session", "ls")
	}
	return out
}

// A call refused by a rule is shown as a failed tool result; the retry
// message the app sends makes claude ask, and an Allow for this agent runs it.
func TestRetryAfterADeniedCallRuns(t *testing.T) {
	r := newRig(t, "FAKE_CLAUDE_DENY_ONCE=go vet")
	r.start("w", "t")
	a := r.attach("A")
	a.user("RUN go vet")
	a.mustWait("denied by rule", resultText("denied by rule"))
	a.user("The user now allows `Bash(go vet)` once — please retry it.")
	rid := a.mustWait("ask on retry", isAsk).Ev["request_id"].(string)
	a.send(allowWith(rid, []any{addRule("session", "go vet")}))
	a.mustWait("ran", resultText("ran go vet"))
}

func TestCheckUpdatedPermissionsAbsent(t *testing.T) {
	for _, raw := range []string{"", "null"} {
		if why := checkUpdatedPermissions(json.RawMessage(raw)); why != "" {
			t.Errorf("%q refused: %s", raw, why)
		}
	}
	if why := checkUpdatedPermissions(json.RawMessage(`[{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Edit","ruleContent":"/p/x.go"},{"toolName":"WebSearch"}]}]`)); why != "" {
		t.Errorf("a good update refused: %s", why)
	}
}

// A wake starts claude anew, and a device keeps the asks it has seen: an id
// used again is taken for the one already shown, so its card never comes and
// the retry of a refused call hangs (#1199). Claude Code gives every ask a
// UUID, also after a resume (measured on 2.1.358), and the stand-in must not
// count from 1 again.
func TestAnAskAfterAWakeHasAnIDOfItsOwn(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	a.user("RUN make x")
	first := a.mustWait("ask", isAsk).Ev["request_id"].(string)
	a.send(denyMsg(first))
	a.mustWait("denied", resultText("denied make x"))
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("sleep: %d %s", code, out)
	}
	a.mustWait("sleeping", relayIs("sleeping"))
	a.user("The user now allows `Bash(make x)` once — please retry it.")
	var asks []env
	waitFor(t, "the retry's ask", 30*time.Second, func() bool {
		asks = nil
		for _, e := range a.snapshot() {
			if isAsk(e) {
				asks = append(asks, e)
			}
		}
		return len(asks) == 2
	})
	second := asks[1].Ev["request_id"].(string)
	if second == first {
		t.Fatalf("the ask after the wake is %q again", second)
	}
	a.send(allowMsg(second))
	a.mustWait("ran", resultText("ran make x"))
}
