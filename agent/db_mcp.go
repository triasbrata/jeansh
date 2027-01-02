package main

// `mcp-db`: the MCP server "jeansh-db" each agent's claude starts (#548), on
// stdio. Its three tools ask the connected Jeansh apps (db_route.go); claude
// itself shows no permission card for them, since the app asks its own.

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"sync"
	"time"
)

const dbServerName = "jeansh-db"

const dbInstructions = "Databases the user saved in their " + appName + " app, reached through the app: " +
	"their credentials never come here. Call list_connections first. Reads may wait for the user's approval, " +
	"and a write always does. At most 200 rows come back, long values are cut and sensitive columns are masked. " +
	"Results you read are sent to the model like the rest of the conversation. " +
	"If a tool says " + appName + " is not connected, tell the user to open this workspace in the " + appName + " app."

func dbTools() []map[string]any {
	str := func(d string) map[string]any { return map[string]any{"type": "string", "description": d} }
	tool := func(name, desc string, required []string, props map[string]any) map[string]any {
		return map[string]any{"name": name, "description": desc,
			"inputSchema": map[string]any{"type": "object", "properties": props, "required": required}}
	}
	conn := str("The connection's id or name, from list_connections")
	return []map[string]any{
		tool("list_connections", "The databases the user allowed you to use here. If none is allowed yet, the user is asked to pick.",
			[]string{}, map[string]any{}),
		tool("schema", "The tables or collections of a database, or the columns of one.",
			[]string{"connection"}, map[string]any{"connection": conn, "table": str("A table or collection; without it, the list of them")}),
		tool("query", "Run one statement: SQL, a MongoDB command as JSON, or a Redis command. A write waits for the user's approval.",
			[]string{"connection", "statement"}, map[string]any{"connection": conn, "statement": str("One statement")}),
	}
}

type mcpServer struct {
	ws, tab string
	outMu   sync.Mutex
	out     io.Writer
	mu      sync.Mutex
	calls   map[string]context.CancelFunc
	wg      sync.WaitGroup
}

func (s *mcpServer) send(v map[string]any) {
	v["jsonrpc"] = "2.0"
	line, _ := json.Marshal(v)
	s.outMu.Lock()
	defer s.outMu.Unlock()
	s.out.Write(append(line, '\n'))
}

func (s *mcpServer) reply(id json.RawMessage, result any) {
	s.send(map[string]any{"id": id, "result": result})
}

type mcpCall struct {
	Name      string `json:"name"`
	Arguments struct {
		Connection string `json:"connection"`
		Statement  string `json:"statement"`
		Table      string `json:"table"`
	} `json:"arguments"`
	Meta struct {
		ProgressToken json.RawMessage `json:"progressToken"`
	} `json:"_meta"`
}

func (s *mcpServer) handle(line []byte) {
	var m struct {
		ID     json.RawMessage `json:"id"`
		Method string          `json:"method"`
		Params json.RawMessage `json:"params"`
	}
	if json.Unmarshal(line, &m) != nil || m.Method == "" {
		return
	}
	trimmedID := bytes.TrimSpace(m.ID)
	hasID := len(trimmedID) > 0 && !bytes.Equal(trimmedID, []byte("null"))

	switch m.Method {
	case "initialize":
		if !hasID {
			return
		}
		var p struct {
			ProtocolVersion string `json:"protocolVersion"`
		}
		json.Unmarshal(m.Params, &p)
		if p.ProtocolVersion == "" {
			p.ProtocolVersion = "2025-06-18"
		}
		s.reply(m.ID, map[string]any{"protocolVersion": p.ProtocolVersion, "capabilities": map[string]any{"tools": map[string]any{}},
			"serverInfo": map[string]any{"name": dbServerName, "version": Version}, "instructions": dbInstructions})
	case "ping":
		if hasID {
			s.reply(m.ID, map[string]any{})
		}
	case "tools/list":
		if hasID {
			s.reply(m.ID, map[string]any{"tools": dbTools()})
		}
	case "tools/call":
		if !hasID {
			return
		}
		var p mcpCall
		if json.Unmarshal(m.Params, &p) != nil {
			s.send(map[string]any{"id": m.ID, "error": map[string]any{"code": -32602, "message": "bad arguments"}})
			return
		}
		ctx, cancel := context.WithCancel(context.Background())
		key := string(m.ID)
		s.mu.Lock()
		s.calls[key] = cancel
		s.mu.Unlock()
		s.wg.Add(1)
		go func() {
			defer s.wg.Done()
			s.call(ctx, m.ID, p)
			s.mu.Lock()
			delete(s.calls, key)
			s.mu.Unlock()
			cancel()
		}()
	case "notifications/cancelled":
		var p struct {
			RequestID json.RawMessage `json:"requestId"`
		}
		json.Unmarshal(m.Params, &p)
		s.mu.Lock()
		if cancel := s.calls[string(p.RequestID)]; cancel != nil {
			cancel()
		}
		s.mu.Unlock()
	default:
		if hasID {
			s.send(map[string]any{"id": m.ID, "error": map[string]any{"code": -32601, "message": "Method not found"}})
		}
	}
}

func (s *mcpServer) call(ctx context.Context, id json.RawMessage, p mcpCall) {
	// Waiting for a tap takes as long as the user does: say it still runs.
	if len(p.Meta.ProgressToken) > 0 {
		stop := make(chan struct{})
		var done sync.WaitGroup
		done.Add(1)
		go func() {
			defer done.Done()
			t := time.NewTicker(envWait("JEANSH_AGENT_DB_PROGRESS", 10*time.Second))
			defer t.Stop()
			for n := 1; ; n++ {
				select {
				case <-t.C:
					s.send(map[string]any{"method": "notifications/progress", "params": map[string]any{
						"progressToken": p.Meta.ProgressToken, "progress": n, "message": "Waiting for " + appName}})
				case <-stop:
					return
				}
			}
		}()
		// Never after the answer.
		defer done.Wait()
		defer close(stop)
	}
	c := newDBCall(ctx, s.ws, s.tab)
	defer c.close()
	var text string
	var err error
	switch {
	case p.Name == "list_connections":
		text, err = c.list()
	case p.Name == "schema" && p.Arguments.Connection != "":
		text, err = c.run(p.Arguments.Connection, "schema", "", p.Arguments.Table)
	case p.Name == "query" && p.Arguments.Connection != "" && p.Arguments.Statement != "":
		text, err = c.run(p.Arguments.Connection, "query", p.Arguments.Statement, "")
	default:
		err = dbError("Unknown tool or a missing argument")
	}
	if ctx.Err() != nil || errors.Is(err, context.Canceled) {
		return // claude gave up on it: an answer would go nowhere
	}
	failed := err != nil
	if failed {
		text = err.Error()
	}
	s.reply(id, map[string]any{"content": []map[string]any{{"type": "text", "text": text}}, "isError": failed})
}

func cmdMCPDB(args []string) int {
	fs := newFlags("mcp-db")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	if err := fs.Parse(args); err != nil || !validID(*ws) || !validID(*tab) {
		return fail(exitUsage, "mcp-db: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	s := &mcpServer{ws: *ws, tab: *tab, out: os.Stdout, calls: map[string]context.CancelFunc{}}
	in := bufio.NewReaderSize(os.Stdin, 64<<10)
	for {
		line, err := readLine(in, maxBridgeLine)
		if err != nil {
			break
		}
		s.handle(line)
	}
	// claude went: what still waits is withdrawn from the devices.
	s.mu.Lock()
	for _, cancel := range s.calls {
		cancel()
	}
	s.mu.Unlock()
	done := make(chan struct{})
	go func() { s.wg.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
	}
	return 0
}

// dbMCPFile writes the agent's MCP config, naming this program.
func dbMCPFile(dir, ws, tab string) (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	b, _ := json.Marshal(map[string]any{"mcpServers": map[string]any{dbServerName: map[string]any{
		"type": "stdio", "command": exe, "args": []string{"mcp-db", "--ws", ws, "--tab", tab}}}})
	path := dir + string(os.PathSeparator) + "mcp.json"
	return path, writeFileAtomic(path, b)
}

// agentMCPFile writes the agent's per-tab stdio MCP config (`jeansh-db`,
// `wren-history`, and `wren-bus`) to dir/mcp.json and returns its path along
// with the `--allowedTools` entries to pre-allow on ClaudeBackend.
func agentMCPFile(dir, ws, tab string) (string, []string, error) {
	exe, ok := selfAgentExe()
	if !ok {
		return "", nil, nil
	}
	return agentMCPFileForExe(exe, dir, ws, tab)
}

func agentMCPFileForExe(exe, dir, ws, tab string) (string, []string, error) {
	if exe == "" || dir == "" || !validID(ws) || !validID(tab) {
		return "", nil, nil
	}
	servers := map[string]any{}
	var allowed []string
	if os.Getenv("JEANSH_AGENT_DB") != "off" {
		servers[dbServerName] = map[string]any{
			"type":    "stdio",
			"command": exe,
			"args":    []string{"mcp-db", "--ws", ws, "--tab", tab},
		}
		allowed = append(allowed, "mcp__"+dbServerName)
	}
	if os.Getenv("JEANSH_AGENT_HISTORY_MCP") != "off" {
		servers[historyServerName] = map[string]any{
			"type":    "stdio",
			"command": exe,
			"args":    []string{"mcp-history", "--ws", ws, "--tab", tab},
		}
		allowed = append(allowed, "mcp__"+historyServerName)
	}
	if os.Getenv("JEANSH_AGENT_BUS_MCP") != "off" {
		if st, err := ensureBusState(ws, tab); err == nil {
			env := map[string]string{"WREN_BUS_TOKEN": st.Token}
			if sock := os.Getenv("JEANSH_BUS_SOCK"); sock != "" {
				env["JEANSH_BUS_SOCK"] = sock
			}
			servers[busServerName] = map[string]any{
				"type":    "stdio",
				"command": exe,
				"args":    []string{"mcp-bus", "--ws", ws, "--tab", tab},
				"env":     env,
			}
			allowed = append(allowed, "mcp__"+busServerName)
		}
	}
	if len(servers) == 0 {
		return "", nil, nil
	}
	b, err := json.Marshal(map[string]any{"mcpServers": servers})
	if err != nil {
		return "", nil, err
	}
	path := dir + string(os.PathSeparator) + "mcp.json"
	if err := writeFileAtomic(path, b); err != nil {
		return "", nil, err
	}
	return path, allowed, nil
}
