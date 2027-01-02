package main

// What Claude may use of the databases the app has saved (#548): a file per
// workspace on this host, by fingerprint, with no secret in it. Only this
// helper writes it. The app says where it is kept (`path`), so nobody thinks
// it is on a server of ours.

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode"
)

// dbConn is a connection as the app and the grants file name it. A summary has
// only fp, name, engine, env and read_only; a descriptor the other non-secret
// fields too.
type dbConn struct {
	FP       string   `json:"fp"`
	Name     string   `json:"name"`
	Engine   string   `json:"engine"`
	Env      string   `json:"env,omitempty"`
	Host     string   `json:"host,omitempty"`
	Port     int      `json:"port,omitempty"`
	Database string   `json:"database,omitempty"`
	User     string   `json:"user,omitempty"`
	Via      string   `json:"via,omitempty"`
	ReadOnly bool     `json:"read_only,omitempty"`
	Mask     []string `json:"mask,omitempty"`
	At       int64    `json:"at,omitempty"`
}

type dbGrants struct {
	V         int                 `json:"v"`
	Workspace []dbConn            `json:"workspace"`
	Agents    map[string][]dbConn `json:"agents"`
}

const (
	maxGrantsBytes = 256 << 10
	maxMasks       = 64
)

var (
	fpRe      = regexp.MustCompile(`^[0-9a-f]{16,128}$`)
	dbEngines = map[string]bool{"postgres": true, "mysql": true, "mariadb": true, "sqlite": true, "mongodb": true, "redis": true}
)

func dbRoot() string                { return filepath.Join(dataRoot(), "db") }
func dbGrantsPath(ws string) string { return filepath.Join(dbRoot(), ws+".json") }

// plainText: one line with no control characters, no longer than max.
func plainText(s string, max int) bool {
	if len(s) > max {
		return false
	}
	return strings.IndexFunc(s, unicode.IsControl) < 0
}

// checkDBConn vets what is kept: it comes from the app, but the file is read
// back into prompts and cards.
func checkDBConn(c dbConn) error {
	switch {
	case !fpRe.MatchString(c.FP):
		return errors.New("fp is not a fingerprint")
	case c.Name == "" || !plainText(c.Name, 200):
		return errors.New("name is missing or not plain")
	case !dbEngines[c.Engine]:
		return fmt.Errorf("unknown engine %q", c.Engine)
	case c.Port < 0 || c.Port > 65535:
		return errors.New("port out of range")
	case !plainText(c.Env, 64) || !plainText(c.Host, 255) || !plainText(c.Database, 1024) ||
		!plainText(c.User, 255) || !plainText(c.Via, 256):
		return errors.New("a field is not plain")
	case len(c.Mask) > maxMasks:
		return errors.New("too many masked columns")
	}
	for _, m := range c.Mask {
		if m == "" || !plainText(m, 128) {
			return errors.New("a masked column is not plain")
		}
	}
	return nil
}

func readDBGrants(ws string) dbGrants {
	g := dbGrants{V: 1}
	if b, err := readFileRetry(dbGrantsPath(ws)); err == nil && len(b) <= maxGrantsBytes {
		if json.Unmarshal(b, &g) != nil {
			g = dbGrants{V: 1}
		}
	}
	// A line someone else wrote into the file is not a grant unless it is well
	// formed.
	g.Workspace = validGrants(g.Workspace)
	for tab, list := range g.Agents {
		if g.Agents[tab] = validGrants(list); len(g.Agents[tab]) == 0 {
			delete(g.Agents, tab)
		}
	}
	if g.Agents == nil {
		g.Agents = map[string][]dbConn{}
	}
	return g
}

func validGrants(list []dbConn) []dbConn {
	out := []dbConn{}
	for _, c := range list {
		if checkDBConn(c) == nil {
			out = append(out, c)
		}
	}
	return out
}

// editDBGrants changes ws's file under a lock, so two cards answered at once
// keep both.
func editDBGrants(ws string, edit func(*dbGrants)) error {
	if err := mkPrivDirs(dataRoot(), dbRoot()); err != nil {
		return err
	}
	lk, _, err := lockFile(filepath.Join(dbRoot(), ".lock"), false)
	if err != nil {
		return err
	}
	defer lk.Close()
	g := readDBGrants(ws)
	edit(&g)
	if len(g.Workspace) == 0 && len(g.Agents) == 0 {
		if err := os.Remove(dbGrantsPath(ws)); err != nil && !os.IsNotExist(err) {
			return err
		}
		return nil
	}
	b, err := json.Marshal(g)
	if err != nil {
		return err
	}
	if len(b) > maxGrantsBytes {
		return errors.New("too many grants")
	}
	return writeFileAtomic(dbGrantsPath(ws), append(b, '\n'))
}

func without(list []dbConn, fp string) []dbConn {
	out := []dbConn{}
	for _, c := range list {
		if c.FP != fp {
			out = append(out, c)
		}
	}
	return out
}

// addDBGrants keeps conns for one agent (tab) or, with tab "", the workspace.
func addDBGrants(ws, tab string, conns []dbConn) error {
	at := time.Now().UnixMilli()
	return editDBGrants(ws, func(g *dbGrants) {
		for _, c := range conns {
			c.At, c.ReadOnly = at, false
			if tab == "" {
				g.Workspace = append(without(g.Workspace, c.FP), c)
			} else {
				g.Agents[tab] = append(without(g.Agents[tab], c.FP), c)
			}
		}
	})
}

func revokeDBGrant(ws, tab, fp string) error {
	return editDBGrants(ws, func(g *dbGrants) {
		if tab == "" {
			g.Workspace = without(g.Workspace, fp)
			return
		}
		if g.Agents[tab] = without(g.Agents[tab], fp); len(g.Agents[tab]) == 0 {
			delete(g.Agents, tab)
		}
	})
}

// effectiveGrants is what one agent may use: the workspace's and its own, one
// entry a fingerprint with every mask of both. Bus-spawned workers never
// inherit workspace or parent grants (#1416); they only receive grants made
// explicitly to their own tab id after spawn.
func effectiveGrants(ws, tab string) []dbConn {
	g := readDBGrants(ws)
	out := []dbConn{}
	at := map[string]int{}
	base := g.Workspace
	if isBusSpawnedTab(ws, tab) {
		base = nil
	}
	for _, c := range append(append([]dbConn{}, base...), g.Agents[tab]...) {
		i, seen := at[c.FP]
		if !seen {
			at[c.FP] = len(out)
			out = append(out, c)
			continue
		}
		out[i].Mask = union(out[i].Mask, c.Mask)
	}
	return out
}

func union(a, b []string) []string {
	seen := map[string]bool{}
	out := []string{}
	for _, s := range append(append([]string{}, a...), b...) {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	return out
}

// removeDBAgents drops the grants of agents that are gone; forgetDB those of a
// whole workspace.
func removeDBAgents(ws string, tabs []string) error {
	if _, err := os.Stat(dbGrantsPath(ws)); err != nil || len(tabs) == 0 {
		return nil
	}
	return editDBGrants(ws, func(g *dbGrants) {
		for _, t := range tabs {
			delete(g.Agents, t)
		}
	})
}

func forgetDB(ws string) error {
	if err := os.Remove(dbGrantsPath(ws)); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

// cmdDB is `db grants | grant | revoke`, the app's way to the file.
func cmdDB(args []string) int {
	if len(args) == 0 {
		return fail(exitUsage, "db: grants, grant or revoke")
	}
	sub, args := args[0], args[1:]
	fs := newFlags("db " + sub)
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	fp := fs.String("fp", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(exitUsage, "db %s: %v", sub, err)
	}
	if !validID(*ws) || *tab != "" && !validID(*tab) {
		return fail(exitUsage, "db %s: --ws and --tab must match [a-z0-9-]{1,64}", sub)
	}
	switch sub {
	case "grants":
		g := readDBGrants(*ws)
		return printJSON(map[string]any{"path": dbGrantsPath(*ws), "workspace": g.Workspace, "agents": g.Agents})
	case "grant":
		b, err := io.ReadAll(io.LimitReader(os.Stdin, 64<<10))
		var c dbConn
		if err != nil || json.Unmarshal(b, &c) != nil {
			return fail(exitUsage, "db grant: stdin must be one connection as JSON")
		}
		if err := checkDBConn(c); err != nil {
			return fail(exitUsage, "db grant: %v", err)
		}
		if err := addDBGrants(*ws, *tab, []dbConn{c}); err != nil {
			return fail(1, "db grant: %v", err)
		}
	case "revoke":
		if !fpRe.MatchString(*fp) {
			return fail(exitUsage, "db revoke: --fp is not a fingerprint")
		}
		if err := revokeDBGrant(*ws, *tab, *fp); err != nil {
			return fail(1, "db revoke: %v", err)
		}
	default:
		return fail(exitUsage, "db: unknown subcommand %q", sub)
	}
	notifyBridges(map[string]any{"t": "grants", "ws": *ws})
	return printJSON(map[string]any{"ok": true})
}
