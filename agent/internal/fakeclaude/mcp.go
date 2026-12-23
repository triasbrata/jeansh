package main

// `MCP <server> <tool> <json>`: call a tool of an MCP server the fake was given
// with --mcp-config, as claude does: the server is its child on stdio. A tool
// whose server is not in --allowedTools is refused, as an ask nobody answers.

import (
	"bufio"
	"encoding/json"
	"os"
	"os/exec"
	"slices"
)

func flagValues(name string) []string {
	var out []string
	for i, a := range os.Args {
		if a == name && i+1 < len(os.Args) {
			out = append(out, os.Args[i+1])
		}
	}
	return out
}

func callMCP(server, tool, args string) (string, bool) {
	var def struct {
		Command string
		Args    []string
	}
	for _, file := range flagValues("--mcp-config") {
		var c struct {
			MCPServers map[string]json.RawMessage `json:"mcpServers"`
		}
		if b, err := os.ReadFile(file); err == nil && json.Unmarshal(b, &c) == nil {
			if d, ok := c.MCPServers[server]; ok {
				json.Unmarshal(d, &def)
			}
		}
	}
	if def.Command == "" {
		return "no such MCP server: " + server, true
	}
	if !slices.Contains(flagValues("--allowedTools"), "mcp__"+server) {
		return "not allowed", true
	}
	cmd := exec.Command(def.Command, def.Args...)
	in, _ := cmd.StdinPipe()
	out, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		return err.Error(), true
	}
	defer func() { in.Close(); cmd.Wait() }()
	br := bufio.NewReaderSize(out, 1<<20)
	ask := func(id int, method string, params any) map[string]any {
		b, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": id, "method": method, "params": params})
		in.Write(append(b, '\n'))
		for {
			line, err := br.ReadBytes('\n')
			var m map[string]any
			if json.Unmarshal(line, &m) == nil && m["id"] == float64(id) {
				res, _ := m["result"].(map[string]any)
				return res
			}
			if err != nil {
				return nil
			}
		}
	}
	ask(1, "initialize", map[string]any{"protocolVersion": "2025-06-18"})
	res := ask(2, "tools/call", map[string]any{"name": tool, "arguments": json.RawMessage(args)})
	if res == nil {
		return "no answer", true
	}
	text := ""
	if content, ok := res["content"].([]any); ok && len(content) > 0 {
		text, _ = content[0].(map[string]any)["text"].(string)
	}
	failed, _ := res["isError"].(bool)
	return text, failed
}
