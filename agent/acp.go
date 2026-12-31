package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strconv"
	"sync"
	"sync/atomic"
)

// errACPClosed is returned by in-flight or new Calls once the ACP stdio
// transport has closed (EOF or I/O error).
var errACPClosed = errors.New("acp transport closed")

// acpError represents a JSON-RPC 2.0 error object returned by an ACP server.
type acpError struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data,omitempty"`
}

func (e *acpError) Error() string {
	if e == nil {
		return ""
	}
	if len(e.Data) > 0 && string(e.Data) != "null" {
		return fmt.Sprintf("acp error %d: %s (%s)", e.Code, e.Message, string(e.Data))
	}
	return fmt.Sprintf("acp error %d: %s", e.Code, e.Message)
}

// acpEnvelope is the raw JSON-RPC 2.0 wire envelope decoded from stdout.
type acpEnvelope struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *acpError       `json:"error,omitempty"`
}

type acpCallResult struct {
	raw json.RawMessage
	err error
}

// acpNotifyHandler handles Server -> Client JSON-RPC notifications (method, no id).
type acpNotifyHandler func(method string, params json.RawMessage)

// acpRequestHandler handles Server -> Client JSON-RPC requests (method AND id).
// id is preserved verbatim as json.RawMessage (servers such as agy send string
// IDs like "1").
type acpRequestHandler func(id json.RawMessage, method string, params json.RawMessage)

// acpClient speaks line-delimited JSON-RPC 2.0 over a child process's
// stdin/stdout pipes.
type acpClient struct {
	stdin  io.WriteCloser
	stdout io.Reader

	onNotify  acpNotifyHandler
	onRequest acpRequestHandler

	nextID atomic.Int64

	writeMu     sync.Mutex
	stdinClosed bool

	pendingMu sync.Mutex
	pending   map[string]chan acpCallResult
	closed    bool
	readErr   error

	done chan struct{}
}

// newACPClient starts reading line-delimited JSON-RPC 2.0 frames from stdout
// and writing outgoing frames to stdin. Incoming notifications and requests are
// dispatched synchronously in arrival order so ordering guarantees (such as
// session/load replay notifications preceding the session/load response) hold.
func newACPClient(stdin io.WriteCloser, stdout io.Reader, onNotify acpNotifyHandler, onRequest acpRequestHandler) *acpClient {
	c := &acpClient{
		stdin:     stdin,
		stdout:    stdout,
		onNotify:  onNotify,
		onRequest: onRequest,
		pending:   map[string]chan acpCallResult{},
		done:      make(chan struct{}),
	}
	go c.readLoop()
	return c
}

// Done is closed once the stdout reader exits (EOF or error) and all pending
// calls have been released.
func (c *acpClient) Done() <-chan struct{} { return c.done }

// Close closes the underlying stdin pipe. Safe to call multiple times.
func (c *acpClient) Close() error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.stdinClosed || c.stdin == nil {
		return nil
	}
	c.stdinClosed = true
	return c.stdin.Close()
}

// Call sends a Client -> Server JSON-RPC 2.0 request with a monotonic integer
// ID and waits for the matching response, context cancellation, or transport
// closure.
func (c *acpClient) Call(ctx context.Context, method string, params any, resultOut any) error {
	id := c.nextID.Add(1)
	key := strconv.FormatInt(id, 10)
	ch := make(chan acpCallResult, 1)

	c.pendingMu.Lock()
	if c.closed {
		err := c.closedErrLocked()
		c.pendingMu.Unlock()
		return err
	}
	c.pending[key] = ch
	c.pendingMu.Unlock()

	req := struct {
		JSONRPC string `json:"jsonrpc"`
		ID      int64  `json:"id"`
		Method  string `json:"method"`
		Params  any    `json:"params,omitempty"`
	}{
		JSONRPC: "2.0",
		ID:      id,
		Method:  method,
		Params:  params,
	}
	if err := c.writeJSON(req); err != nil {
		c.removePending(key)
		return err
	}

	select {
	case res := <-ch:
		return decodeACPResult(method, res, resultOut)
	case <-ctx.Done():
		c.removePending(key)
		return ctx.Err()
	case <-c.done:
		// Prefer a response delivered right before EOF.
		select {
		case res := <-ch:
			return decodeACPResult(method, res, resultOut)
		default:
			return c.closedErr()
		}
	}
}

// Notify sends a Client -> Server JSON-RPC 2.0 notification (omitting id).
func (c *acpClient) Notify(method string, params any) error {
	msg := struct {
		JSONRPC string `json:"jsonrpc"`
		Method  string `json:"method"`
		Params  any    `json:"params,omitempty"`
	}{
		JSONRPC: "2.0",
		Method:  method,
		Params:  params,
	}
	return c.writeJSON(msg)
}

// Respond sends a JSON-RPC 2.0 success response to a Server -> Client request,
// preserving id verbatim as json.RawMessage.
func (c *acpClient) Respond(id json.RawMessage, result any) error {
	if !hasRawID(id) {
		return errors.New("acp respond: missing request id")
	}
	msg := struct {
		JSONRPC string          `json:"jsonrpc"`
		ID      json.RawMessage `json:"id"`
		Result  any             `json:"result"`
	}{
		JSONRPC: "2.0",
		ID:      id,
		Result:  result,
	}
	return c.writeJSON(msg)
}

// RespondError sends a JSON-RPC 2.0 error response to a Server -> Client
// request, preserving id verbatim as json.RawMessage.
func (c *acpClient) RespondError(id json.RawMessage, code int, message string) error {
	if !hasRawID(id) {
		return errors.New("acp respond error: missing request id")
	}
	msg := struct {
		JSONRPC string          `json:"jsonrpc"`
		ID      json.RawMessage `json:"id"`
		Error   acpError        `json:"error"`
	}{
		JSONRPC: "2.0",
		ID:      id,
		Error:   acpError{Code: code, Message: message},
	}
	return c.writeJSON(msg)
}

func (c *acpClient) writeJSON(v any) error {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return err
	}
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.stdinClosed || c.stdin == nil {
		return errACPClosed
	}
	_, err := c.stdin.Write(buf.Bytes())
	return err
}

func (c *acpClient) removePending(key string) {
	c.pendingMu.Lock()
	delete(c.pending, key)
	c.pendingMu.Unlock()
}

func (c *acpClient) closedErr() error {
	c.pendingMu.Lock()
	defer c.pendingMu.Unlock()
	return c.closedErrLocked()
}

func (c *acpClient) closedErrLocked() error {
	if c.readErr != nil && !errors.Is(c.readErr, io.EOF) {
		return c.readErr
	}
	return errACPClosed
}

func (c *acpClient) readLoop() {
	defer func() {
		c.pendingMu.Lock()
		c.closed = true
		err := c.closedErrLocked()
		for k, ch := range c.pending {
			ch <- acpCallResult{err: err}
			delete(c.pending, k)
		}
		c.pendingMu.Unlock()
		close(c.done)
	}()

	br := bufio.NewReaderSize(c.stdout, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		trimmed := bytes.TrimSpace(line)
		if len(trimmed) > 0 && trimmed[0] == '{' {
			c.dispatchLine(trimmed)
		}
		if err != nil {
			c.pendingMu.Lock()
			c.readErr = err
			c.pendingMu.Unlock()
			return
		}
	}
}

func (c *acpClient) dispatchLine(line []byte) {
	var env acpEnvelope
	if err := json.Unmarshal(line, &env); err != nil {
		return
	}
	hasID := hasRawID(env.ID)
	switch {
	case env.Method != "" && hasID:
		// Server -> Client request; copy ID and Params to decouple from line buffer.
		idCopy := append(json.RawMessage(nil), bytes.TrimSpace(env.ID)...)
		paramsCopy := append(json.RawMessage(nil), env.Params...)
		if c.onRequest != nil {
			c.onRequest(idCopy, env.Method, paramsCopy)
		} else {
			_ = c.RespondError(idCopy, -32601, "method not found")
		}
	case env.Method != "":
		// Server -> Client notification.
		paramsCopy := append(json.RawMessage(nil), env.Params...)
		if c.onNotify != nil {
			c.onNotify(env.Method, paramsCopy)
		}
	case hasID:
		// Response to a Client -> Server Call.
		key := canonicalIDKey(env.ID)
		c.pendingMu.Lock()
		ch, ok := c.pending[key]
		if ok {
			delete(c.pending, key)
		}
		c.pendingMu.Unlock()
		if !ok {
			return
		}
		if env.Error != nil {
			ch <- acpCallResult{err: env.Error}
			return
		}
		raw := append(json.RawMessage(nil), env.Result...)
		ch <- acpCallResult{raw: raw}
	}
}

func hasRawID(id json.RawMessage) bool {
	trimmed := bytes.TrimSpace(id)
	return len(trimmed) > 0 && !bytes.Equal(trimmed, []byte("null"))
}

// canonicalIDKey normalizes a JSON-RPC response ID to match our integer Call IDs
// whether the server echoes 1 or "1".
func canonicalIDKey(id json.RawMessage) string {
	trimmed := bytes.TrimSpace(id)
	var n int64
	if json.Unmarshal(trimmed, &n) == nil {
		return strconv.FormatInt(n, 10)
	}
	var s string
	if json.Unmarshal(trimmed, &s) == nil {
		return s
	}
	return string(trimmed)
}

func decodeACPResult(method string, res acpCallResult, out any) error {
	if res.err != nil {
		return res.err
	}
	if out == nil || len(res.raw) == 0 || bytes.Equal(bytes.TrimSpace(res.raw), []byte("null")) {
		return nil
	}
	if err := json.Unmarshal(res.raw, out); err != nil {
		return fmt.Errorf("acp decode %s result: %w", method, err)
	}
	return nil
}
