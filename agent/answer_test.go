package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func decoded(t *testing.T, b []byte) any {
	t.Helper()
	var v any
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	if err := d.Decode(&v); err != nil {
		t.Fatalf("%s: %v", b, err)
	}
	return v
}

func answerWith(inner string) string {
	return `{"type":"control_response","response":{"subtype":"success","request_id":"req-1","response":` + inner + `}}`
}

const sessionRule = `{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash","ruleContent":"ls <a> && b"}]}`

// Nothing a permission or question answer holds is lost in writing it again.
func TestAnAnswerKeepsAllItHolds(t *testing.T) {
	for name, line := range map[string]string{
		"allow": answerWith(`{"behavior":"allow"}`),
		"updatedInput": answerWith(`{"behavior":"allow","updatedInput":{"command":"a <b> & \u2028 é",` +
			`"n":12345678901234567890,"f":1.50,"env":{"http_proxy":"a","HTTP_PROXY":"b"},` +
			`"Behavior":"x","list":[null,true,{}]}}`),
		"a question": answerWith(`{"behavior":"allow","updatedInput":{"questions":[{"question":"Which?"}],` +
			`"answers":{"Which?":"One","which?":"Two"}}}`),
		"updatedPermissions": answerWith(`{"behavior":"allow","updatedPermissions":[` + sessionRule + `]}`),
		"message":            answerWith(`{"behavior":"deny","message":"Not that one, \"please\"."}`),
		"interrupt":          answerWith(`{"behavior":"deny","message":"stop","interrupt":true}`),
		"extra fields": `{"type":"control_response","extra_top":1,"response":{"subtype":"success",` +
			`"request_id":"req-1","extra_mid":[1],"response":{"behavior":"allow","toolUseID":"toolu_1",` +
			`"decisionClassification":"user_temporary","extra_in":{"a":null},"updatedPermissions":[` +
			`{"type":"addRules","behavior":"allow","destination":"localSettings","extra_up":2,` +
			`"rules":[{"toolName":"Read","extra_rule":3}]}]}}}`,
		"an error": `{"type":"control_response","response":{"subtype":"error","request_id":"req-1","error":"no"}}`,
	} {
		rid, out, why := checkedAnswer([]byte(line))
		if why != "" || rid != "req-1" {
			t.Errorf("%s: rid %q, refused %q", name, rid, why)
			continue
		}
		if bytes.ContainsRune(out, '\n') {
			t.Errorf("%s: not one line: %s", name, out)
		}
		if !reflect.DeepEqual(decoded(t, out), decoded(t, []byte(line))) {
			t.Errorf("%s: claude gets\n%s\nfor\n%s", name, out, line)
		}
	}
}

func TestASecondSpellingOfAnAnswersKeyIsRefused(t *testing.T) {
	mode := `{"type":"setMode","mode":"bypassPermissions","destination":"session"}`
	for name, line := range map[string]string{
		"Response beside response": strings.TrimSuffix(answerWith(`{"behavior":"allow","updatedPermissions":[`+mode+`]}`), "}") +
			`,"Response":{"request_id":"req-1","response":{"behavior":"allow"}}}`,
		"Response alone":           `{"type":"control_response","Response":{"request_id":"req-1"}}`,
		"a long s":                 `{"type":"control_response","reſponse":{"request_id":"req-1"}}`,
		"Request_id":               `{"type":"control_response","response":{"request_id":"req-1","Request_ID":"req-2"}}`,
		"the inner Response":       `{"type":"control_response","response":{"request_id":"req-1","response":{},"Response":{}}}`,
		"Subtype":                  `{"type":"control_response","response":{"request_id":"req-1","subtype":"success","Subtype":"error"}}`,
		"Error":                    `{"type":"control_response","response":{"request_id":"req-1","Error":"x"}}`,
		"Behavior":                 answerWith(`{"behavior":"allow","Behavior":"deny"}`),
		"UpdatedInput":             answerWith(`{"behavior":"allow","UpdatedInput":{}}`),
		"UpdatedPermissions":       answerWith(`{"behavior":"allow","updatedPermissions":[` + mode + `],"UpdatedPermissions":[]}`),
		"Message":                  answerWith(`{"behavior":"deny","Message":"x"}`),
		"Interrupt":                answerWith(`{"behavior":"deny","Interrupt":true}`),
		"an update's Type":         answerWith(`{"updatedPermissions":[{"type":"setMode","Type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash"}]}]}`),
		"an update's Destination":  answerWith(`{"updatedPermissions":[{"type":"addRules","behavior":"allow","destination":"userSettings","Destination":"session","rules":[{"toolName":"Bash"}]}]}`),
		"an update's long s":       answerWith(`{"updatedPermissions":[{"type":"addRules","behavior":"allow","destination":"userSettings","deſtination":"session","rules":[{"toolName":"Bash"}]}]}`),
		"a rule's ToolName":        answerWith(`{"updatedPermissions":[{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash","ToolName":"Read"}]}]}`),
		"a rule's RuleContent":     answerWith(`{"updatedPermissions":[{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash","RuleContent":"ls"}]}]}`),
		"a rule's content null":    answerWith(`{"updatedPermissions":[{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash","ruleContent":null}]}]}`),
		"a mode and nothing else":  answerWith(`{"updatedPermissions":[` + mode + `]}`),
		"response.response a word": answerWith(`"allow"`),
		"request_id a number":      `{"type":"control_response","response":{"request_id":1}}`,
	} {
		if _, out, why := checkedAnswer([]byte(line)); why == "" {
			t.Errorf("%s: claude would get %s", name, out)
		}
	}
}

// Through the relay: the refused answer leaves the ask open, and claude is
// given one of each key.
func TestAnAnswerReachesClaudeAsItWasChecked(t *testing.T) {
	r := newRig(t)
	r.start("w", "t")
	a := r.attach("A")
	a.user("ASK")
	e := a.mustWait("the ask", isType("control_request"))
	rid, _ := e.Ev["request_id"].(string)
	answer := func(inner string) string { return strings.Replace(answerWith(inner), "req-1", rid, 1) }

	a.sendRaw(strings.TrimSuffix(answer(`{"behavior":"allow","updatedPermissions":[{"type":"setMode","mode":"bypassPermissions","destination":"session"}]}`), "}") +
		`,"Response":{"request_id":"` + rid + `","response":{"behavior":"allow"}}}`)
	a.mustWait("refused", func(e env) bool {
		return e.typ() == "relay:rejected" && e.Ev["reason"] == spelledTwo
	})
	if n := r.responseCount(); n != 0 {
		t.Fatalf("claude got %d answers", n)
	}
	a.sendRaw(answer(`{"behavior":"allow","behavior":"deny","message":"no, not this","interrupt":false,` +
		`"updatedInput":{"file_path":"x.txt","content":"<hi> & bye"},"extra":7}`))
	a.mustWait("denied", resultText("denied"))
	got, _ := os.ReadFile(filepath.Join(r.state, "responses.log"))
	want := answer(`{"behavior":"deny","message":"no, not this","interrupt":false,` +
		`"updatedInput":{"file_path":"x.txt","content":"<hi> & bye"},"extra":7}`)
	if strings.Count(string(got), `"behavior"`) != 1 || !reflect.DeepEqual(decoded(t, got), decoded(t, []byte(want))) {
		t.Errorf("claude got %s", got)
	}
}
