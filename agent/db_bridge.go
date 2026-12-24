package main

// `db-bridge`: the app's one channel for databases (#548), open while its ADE
// window is. JSON lines on stdin and stdout; the questions come from `mcp-db`
// processes over a private socket in <data>/db/bridges. The bridge only passes
// lines and says who is connected: the routing is mcp-db's.

import (
	"bufio"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	dbProtocol = 1
	// A result is at most a few hundred rows with long values cut; this is
	// far past it and keeps a runaway line from filling memory.
	maxBridgeLine = 4 << 20
	bridgeWrite   = 10 * time.Second
)

func dbBridgeDir() string { return filepath.Join(dbRoot(), "bridges") }

// chdirMu keeps a socket's relative name (the full path can pass the 104-byte
// limit of a unix address) meaning what it meant when it was built.
var chdirMu sync.Mutex

func dialIn(dir, name string) (net.Conn, error) {
	chdirMu.Lock()
	defer chdirMu.Unlock()
	if err := os.Chdir(dir); err != nil {
		return nil, err
	}
	return net.Dial("unix", name)
}

func randomID() string {
	var b [12]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	return fmt.Sprintf("%x", b)
}

// bridgeState is what a device last said about itself.
type bridgeState struct {
	T           string   `json:"t"` // "state"
	Device      string   `json:"device"`
	Connections []dbConn `json:"connections"`
	Never       []string `json:"never"`
	Active      int64    `json:"active"` // unix ms of the last thing its user did
}

type bridgeClient struct {
	conn net.Conn
	mu   sync.Mutex
}

func (c *bridgeClient) send(line []byte) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.conn.SetWriteDeadline(time.Now().Add(bridgeWrite))
	if _, err := c.conn.Write(append(line[:len(line):len(line)], '\n')); err != nil {
		c.conn.Close()
	}
}

type bridge struct {
	mu      sync.Mutex
	state   bridgeState
	clients map[*bridgeClient]bool
	ids     map[string]*bridgeClient // who asked what
	outMu   sync.Mutex
	out     io.Writer
}

func (b *bridge) toApp(line []byte) {
	b.outMu.Lock()
	defer b.outMu.Unlock()
	b.out.Write(append(line[:len(line):len(line)], '\n'))
}

func (b *bridge) stateLine() []byte {
	b.mu.Lock()
	defer b.mu.Unlock()
	line, _ := json.Marshal(b.state)
	return line
}

func (b *bridge) pushState() {
	line := b.stateLine()
	b.mu.Lock()
	clients := make([]*bridgeClient, 0, len(b.clients))
	for c := range b.clients {
		clients = append(clients, c)
	}
	b.mu.Unlock()
	for _, c := range clients {
		c.send(line)
	}
}

// fromApp takes one line of the app's: what it has, or an answer for whoever
// asked.
func (b *bridge) fromApp(line []byte) {
	var m struct {
		T           string   `json:"t"`
		ID          string   `json:"id"`
		Connections []dbConn `json:"connections"`
		Never       []string `json:"never"`
	}
	if json.Unmarshal(line, &m) != nil {
		return
	}
	switch m.T {
	case "connections", "active":
		b.mu.Lock()
		if m.T == "connections" {
			b.state.Connections, b.state.Never = validSummaries(m.Connections), m.Never
		} else {
			b.state.Active = time.Now().UnixMilli()
		}
		b.mu.Unlock()
		b.pushState()
	default:
		b.mu.Lock()
		c := b.ids[m.ID]
		// The last word on a check or a run: nothing is open under its id.
		if m.T == "checked" || m.T == "needs_ask" || m.T == "result" {
			delete(b.ids, m.ID)
		}
		b.mu.Unlock()
		if c != nil {
			c.send(line)
		}
	}
}

func validSummaries(list []dbConn) []dbConn {
	out := []dbConn{}
	for _, c := range list {
		if checkDBConn(c) == nil {
			out = append(out, c)
		}
	}
	return out
}

// serveClient passes an mcp-db's lines to the app until it goes.
func (b *bridge) serveClient(conn net.Conn) {
	c := &bridgeClient{conn: conn}
	// State first, then the client is one that hears changes.
	c.send(b.stateLine())
	b.mu.Lock()
	b.clients[c] = true
	b.mu.Unlock()
	br := bufio.NewReaderSize(conn, 64<<10)
	for {
		line, err := readLine(br, maxBridgeLine)
		if err != nil {
			break
		}
		var m struct {
			T  string `json:"t"`
			ID string `json:"id"`
		}
		if json.Unmarshal(line, &m) != nil {
			continue
		}
		b.mu.Lock()
		switch m.T {
		case "check", "run", "ask", "pick", "setup":
			b.ids[m.ID] = c
		case "answered", "cancelled", "done":
			delete(b.ids, m.ID)
		}
		b.mu.Unlock()
		// `done` is for the bridge alone: the card is over.
		if m.T != "done" {
			b.toApp(line)
		}
	}
	conn.Close()
	// Whoever asked is gone: its cards are no longer asked.
	b.mu.Lock()
	delete(b.clients, c)
	var gone []string
	for id, owner := range b.ids {
		if owner == c {
			gone = append(gone, id)
			delete(b.ids, id)
		}
	}
	b.mu.Unlock()
	for _, id := range gone {
		line, _ := json.Marshal(map[string]any{"t": "cancelled", "id": id})
		b.toApp(line)
	}
}

func cmdDBBridge(args []string) int {
	fs := newFlags("db-bridge")
	fs.String("label", "", "") // for `ps`: which device
	if err := fs.Parse(args); err != nil {
		return fail(exitUsage, "db-bridge: %v", err)
	}
	in := bufio.NewReaderSize(os.Stdin, 64<<10)
	// Nothing listens until the app has said what it has: a device that has
	// said nothing is no device.
	var hello struct {
		T           string   `json:"t"`
		V           int      `json:"v"`
		Device      string   `json:"device"`
		Connections []dbConn `json:"connections"`
		Never       []string `json:"never"`
	}
	line, err := readLine(in, maxBridgeLine)
	if err != nil || json.Unmarshal(line, &hello) != nil || hello.T != "hello" ||
		hello.Device == "" || !plainText(hello.Device, 128) {
		return fail(exitUsage, "db-bridge: the first line must be a hello with a device")
	}
	dir := dbBridgeDir()
	if err := mkPrivDirs(dataRoot(), dir); err != nil {
		return fail(1, "db-bridge: %v", err)
	}
	name := randomID()[:12] + ".sock"
	chdirMu.Lock()
	err = os.Chdir(dir)
	var ln net.Listener
	if err == nil {
		ln, err = net.Listen("unix", name)
	}
	chdirMu.Unlock()
	if err != nil {
		return fail(1, "db-bridge: %v", err)
	}
	sock := filepath.Join(dir, name)
	os.Chmod(sock, 0o600)
	remove := func() { ln.Close(); os.Remove(sock) }
	defer remove()
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGHUP, os.Interrupt)
	go func() { <-sig; remove(); os.Exit(0) }()

	b := &bridge{out: os.Stdout, clients: map[*bridgeClient]bool{}, ids: map[string]*bridgeClient{},
		state: bridgeState{T: "state", Device: hello.Device, Connections: validSummaries(hello.Connections),
			Never: hello.Never, Active: time.Now().UnixMilli()}}
	welcome, _ := json.Marshal(map[string]any{"t": "welcome", "v": dbProtocol, "host_grants_path": dbRoot()})
	b.toApp(welcome)
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go b.serveClient(conn)
		}
	}()
	for {
		line, err := readLine(in, maxBridgeLine)
		if err != nil {
			return 0
		}
		b.fromApp(line)
	}
}

// isRefused: nothing listens on the socket any more. (Windows reports it
// differently, and there a stale socket only stays, unused.)
func isRefused(err error) bool { return errors.Is(err, syscall.ECONNREFUSED) }

func bridgeSockets() []string {
	entries, _ := os.ReadDir(dbBridgeDir())
	var out []string
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".sock") {
			out = append(out, e.Name())
		}
	}
	return out
}

// dialBridge connects to one bridge; a socket left by one that was killed is
// removed.
func dialBridge(name string) (net.Conn, error) {
	conn, err := dialIn(dbBridgeDir(), name)
	if err != nil && isRefused(err) {
		os.Remove(filepath.Join(dbBridgeDir(), name))
	}
	return conn, err
}

// notifyBridges tells every connected app something that needs no answer.
func notifyBridges(msg map[string]any) {
	line, _ := json.Marshal(msg)
	for _, name := range bridgeSockets() {
		conn, err := dialBridge(name)
		if err != nil {
			continue
		}
		conn.SetDeadline(time.Now().Add(2 * time.Second))
		// Read the state it greets with, so it is not writing as we close.
		bufio.NewReader(conn).ReadBytes('\n')
		conn.Write(append(line, '\n'))
		conn.Close()
	}
}
