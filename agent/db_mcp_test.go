package main

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"testing"
)

func TestDBMCPNullIDAndUnknownMethods(t *testing.T) {
	var out bytes.Buffer
	srv := &mcpServer{
		ws:    "w",
		tab:   "t",
		out:   &out,
		calls: map[string]context.CancelFunc{},
	}

	readLines := func() []map[string]any {
		raw := strings.TrimSpace(out.String())
		out.Reset()
		if raw == "" {
			return nil
		}
		var msgs []map[string]any
		for _, line := range strings.Split(raw, "\n") {
			var m map[string]any
			if err := json.Unmarshal([]byte(line), &m); err != nil {
				t.Fatalf("unmarshal response %q: %v", line, err)
			}
			msgs = append(msgs, m)
		}
		return msgs
	}

	// Missing-ID and null-ID notifications must produce ZERO output.
	for _, msg := range []string{
		`{"jsonrpc":"2.0","method":"server/discover","params":{}}`,
		`{"jsonrpc":"2.0","id":null,"method":"server/discover","params":{}}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","id":null,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}`,
		`{"jsonrpc":"2.0","id":null,"method":"ping"}`,
		`{"jsonrpc":"2.0","id":null,"method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":null,"method":"tools/call","params":{"name":"list_connections","arguments":{}}}`,
	} {
		srv.handle([]byte(msg))
	}
	if got := readLines(); len(got) != 0 {
		t.Fatalf("expected zero responses for missing/null-ID messages, got %#v", got)
	}

	// Unknown method with string or numeric ID returns -32601 without terminating.
	srv.handle([]byte(`{"jsonrpc":"2.0","id":"disc-1","method":"server/discover","params":{}}`))
	srv.handle([]byte(`{"jsonrpc":"2.0","id":99,"method":"resources/list"}`))
	errs := readLines()
	if len(errs) != 2 {
		t.Fatalf("expected 2 -32601 responses, got %#v", errs)
	}
	if errs[0]["id"] != "disc-1" || errs[0]["error"].(map[string]any)["code"] != float64(-32601) {
		t.Fatalf("server/discover response = %#v; want id disc-1 code -32601", errs[0])
	}
	if errs[1]["id"] != float64(99) || errs[1]["error"].(map[string]any)["code"] != float64(-32601) {
		t.Fatalf("resources/list response = %#v; want id 99 code -32601", errs[1])
	}

	// Server continues handling initialize + ping + tools/list normally.
	srv.handle([]byte(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}`))
	srv.handle([]byte(`{"jsonrpc":"2.0","id":2,"method":"ping"}`))
	srv.handle([]byte(`{"jsonrpc":"2.0","id":3,"method":"tools/list"}`))
	ok := readLines()
	if len(ok) != 3 {
		t.Fatalf("expected 3 responses after unknown methods, got %#v", ok)
	}
	initRes := ok[0]["result"].(map[string]any)
	instr, _ := initRes["instructions"].(string)
	if !strings.Contains(instr, "sent to the model") || strings.Contains(instr, "Anthropic") {
		t.Fatalf("dbInstructions should be provider-neutral, got %q", instr)
	}
	if ok[1]["id"] != float64(2) || ok[1]["result"] == nil {
		t.Fatalf("unexpected ping response: %#v", ok[1])
	}
	tools := ok[2]["result"].(map[string]any)["tools"].([]any)
	if len(tools) != 3 {
		t.Fatalf("expected 3 db tools, got %#v", tools)
	}
}
