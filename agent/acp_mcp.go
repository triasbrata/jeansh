package main

import (
	"os"
	"strings"
)

// builtinWrenMCPTools lists the exact tool names exposed by Wren's own
// internal stdio MCP servers (`jeansh-db`, `wren-history`, and `wren-bus`).
// Forbidden bus actions (`bus_resolve`, `approve_bus`, `deliver_bus`, etc.)
// are intentionally excluded so human Deliver/Deny gates can never be bypassed.
var builtinWrenMCPTools = map[string]map[string]bool{
	dbServerName: {
		"list_connections": true,
		"schema":           true,
		"query":            true,
	},
	historyServerName: {
		"tab_history_search": true,
		"tab_history_range":  true,
	},
	busServerName: {
		"bus_list":  true,
		"bus_send":  true,
		"bus_reply": true,
		"bus_spawn": true,
		"bus_stop":  true,
	},
}

// acpMCPServers returns the ACP `mcpServers` list for `session/new` and
// `session/load`, attaching Wren's built-in stdio MCP servers (`jeansh-db`,
// `wren-history`, and `wren-bus`) when ws and tab are valid IDs and each
// server is enabled.
func acpMCPServers(ws, tab string) []any {
	exe, ok := selfAgentExe()
	if !ok {
		return []any{}
	}
	return acpMCPServersForExe(exe, ws, tab)
}

func acpMCPServersForExe(exe, ws, tab string) []any {
	if exe == "" || !validID(ws) || !validID(tab) {
		return []any{}
	}
	servers := []any{}
	if os.Getenv("JEANSH_AGENT_DB") != "off" {
		servers = append(servers, map[string]any{
			"name":    dbServerName,
			"command": exe,
			"args":    []string{"mcp-db", "--ws", ws, "--tab", tab},
			"env":     []any{},
		})
	}
	if os.Getenv("JEANSH_AGENT_HISTORY_MCP") != "off" {
		servers = append(servers, map[string]any{
			"name":    historyServerName,
			"command": exe,
			"args":    []string{"mcp-history", "--ws", ws, "--tab", tab},
			"env":     []any{},
		})
	}
	servers = append(servers, acpBusMCPServersForExe(exe, ws, tab)...)
	return servers
}

// normalizeACPMCPToolName normalizes ACP tool names for Wren's built-in MCP
// servers (e.g. `jeansh-db/query`, `jeansh-db:query`, `jeansh-db.query`,
// `mcp__jeansh-db__query`, `mcp_jeansh-db_query`) to the canonical Claude
// format `mcp__<server>__<tool>`. Returns "" when raw does not refer to a known
// tool on `jeansh-db` or `wren-history`.
func normalizeACPMCPToolName(raw string) string {
	s := strings.ToLower(strings.TrimSpace(raw))
	if s == "" {
		return ""
	}
	for _, pfx := range []string{"mcp__", "mcp_", "mcp:", "mcp/", "mcp."} {
		if after, ok := strings.CutPrefix(s, pfx); ok {
			s = after
			break
		}
	}
	for server, tools := range builtinWrenMCPTools {
		rest, ok := strings.CutPrefix(s, server)
		if !ok {
			continue
		}
		for _, sep := range []string{"__", "_", "/", ":", "."} {
			tool, ok := strings.CutPrefix(rest, sep)
			if !ok {
				continue
			}
			if tools[tool] {
				return "mcp__" + server + "__" + tool
			}
		}
	}
	return ""
}

// normalizeACPMCPTitle checks a tool call title for a built-in Wren MCP tool
// reference (also tolerating a leading "Call " prefix).
func normalizeACPMCPTitle(title string) string {
	if norm := normalizeACPMCPToolName(title); norm != "" {
		return norm
	}
	s := strings.TrimSpace(title)
	if len(s) > 5 && strings.EqualFold(s[:5], "call ") {
		return normalizeACPMCPToolName(s[5:])
	}
	return ""
}

// isBuiltinWrenMCPTool reports whether toolName is a canonical tool belonging
// to one of Wren's currently enabled internal MCP servers (`jeansh-db`,
// `wren-history`, or `wren-bus`).
func isBuiltinWrenMCPTool(toolName string) bool {
	if after, ok := strings.CutPrefix(toolName, "mcp__"+dbServerName+"__"); ok {
		return os.Getenv("JEANSH_AGENT_DB") != "off" && builtinWrenMCPTools[dbServerName][after]
	}
	if after, ok := strings.CutPrefix(toolName, "mcp__"+historyServerName+"__"); ok {
		return os.Getenv("JEANSH_AGENT_HISTORY_MCP") != "off" && builtinWrenMCPTools[historyServerName][after]
	}
	if after, ok := strings.CutPrefix(toolName, "mcp__"+busServerName+"__"); ok {
		return os.Getenv("JEANSH_AGENT_BUS_MCP") != "off" && builtinWrenMCPTools[busServerName][after]
	}
	return false
}
