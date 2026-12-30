package main

// A device's answer to one of Claude's asks (a permission, a question). What
// claude is given is written from what was read and checked, never the
// device's own line: Go reads a key in any case and takes either of two
// spellings, claude only the key as written.

import (
	"bytes"
	"encoding/json"
	"strings"
)

const (
	notOneLine  = "input must be one JSON object per line"
	spelledTwo  = "an answer must spell each of its keys once, as written"
	nullContent = "a rule's ruleContent is a text or is left out"
)

// protocolObject reads raw as an object in which every key that names one of
// known is spelled as it is there. Other keys are the device's to add.
func protocolObject(raw []byte, known ...string) (map[string]json.RawMessage, string) {
	var o map[string]json.RawMessage
	if json.Unmarshal(raw, &o) != nil {
		return nil, notOneLine
	}
	for k := range o {
		for _, w := range known {
			if k != w && strings.EqualFold(k, w) {
				return nil, spelledTwo
			}
		}
	}
	return o, ""
}

// checkedAnswer is the request a control_response answers and the line claude
// is given for it, or why it is refused. Every field stays. A tool's input and
// a question's answers (`updatedInput`) are the person's own and are passed on
// as they are.
func checkedAnswer(line []byte) (rid string, out []byte, why string) {
	top, why := protocolObject(line, "type", "response")
	if why != "" || top["response"] == nil {
		return "", line, why
	}
	resp, why := protocolObject(top["response"], "subtype", "request_id", "response", "error")
	if why != "" {
		return "", nil, why
	}
	if v := resp["request_id"]; v != nil && json.Unmarshal(v, &rid) != nil {
		return "", nil, notOneLine
	}
	if raw := resp["response"]; raw != nil {
		inner, why := protocolObject(raw, "behavior", "updatedInput", "updatedPermissions",
			"message", "interrupt", "toolUseID", "decisionClassification")
		if why != "" {
			return rid, nil, why
		}
		if raw := inner["updatedPermissions"]; raw != nil {
			ups, why := checkedPermissions(raw)
			if why != "" {
				return rid, nil, why
			}
			inner["updatedPermissions"] = ups
		}
		if inner != nil {
			resp["response"] = marshalPlain(inner)
		}
	}
	top["response"] = marshalPlain(resp)
	return rid, marshalPlain(top), ""
}

// checkedPermissions is checkUpdatedPermissions on what claude will read: each
// key once, and the protocol's own spelled as written.
func checkedPermissions(raw json.RawMessage) (json.RawMessage, string) {
	var v any
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	if d.Decode(&v) != nil {
		return nil, notOneLine
	}
	out := marshalPlain(v)
	var ups []json.RawMessage
	if json.Unmarshal(out, &ups) == nil {
		for _, u := range ups {
			o, why := protocolObject(u, "type", "behavior", "destination", "rules")
			if why == spelledTwo {
				return nil, why
			}
			var rules []json.RawMessage
			if json.Unmarshal(o["rules"], &rules) == nil {
				for _, r := range rules {
					o, why := protocolObject(r, "toolName", "ruleContent")
					if why == spelledTwo {
						return nil, why
					}
					// Claude refuses the whole answer for it, and reading it
					// as no content would make it the whole tool.
					if string(o["ruleContent"]) == "null" {
						return nil, nullContent
					}
				}
			}
		}
	}
	return out, checkUpdatedPermissions(out)
}

// marshalPlain is v as one line of JSON, its text as it was.
func marshalPlain(v any) []byte {
	var b bytes.Buffer
	e := json.NewEncoder(&b)
	e.SetEscapeHTML(false)
	// Read from JSON a moment ago: it writes.
	_ = e.Encode(v)
	return bytes.TrimRight(b.Bytes(), "\n")
}
