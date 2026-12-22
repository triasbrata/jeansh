package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
)

// wsPrefs is what every device shows the same way, beside the workspaces and
// not in them, so their schema is unchanged and an older agent never reads it:
// the workspace and projects set as default, and the projects archived.
type wsPrefs struct {
	DefaultWorkspace string              `json:"default_workspace,omitempty"`
	Default          map[string]string   `json:"default,omitempty"`
	Archived         map[string][]string `json:"archived,omitempty"`
}

// Outside wsRoot: an older agent lists every *.json in there as a workspace.
func prefsPath() string { return filepath.Join(dataRoot(), "prefs.json") }

// readPrefs returns empty prefs where there are none, or they cannot be read.
func readPrefs() wsPrefs {
	var p wsPrefs
	if b, err := readFileRetry(prefsPath()); err == nil {
		if json.Unmarshal(b, &p) != nil {
			p = wsPrefs{}
		}
	}
	if p.Default == nil {
		p.Default = map[string]string{}
	}
	if p.Archived == nil {
		p.Archived = map[string][]string{}
	}
	return p
}

func writePrefs(p wsPrefs) error {
	b, _ := json.Marshal(p)
	return writeFileAtomic(prefsPath(), append(b, '\n'))
}

// wsPref changes one thing about workspace id's project, so two devices
// writing at once lose neither change: default, archive or restore.
func wsPref(id string, args []string) int {
	if len(args) != 2 || !validID(args[1]) {
		return fail(exitUsage, "ws pref: ID default|archive|restore PROJECT")
	}
	op, project := args[0], args[1]
	if _, err := os.Stat(wsPath(id)); err != nil {
		return fail(exitNotFound, "workspace %s not found", id)
	}
	lk, _, err := lockFile(filepath.Join(wsRoot(), ".lock"), false)
	if err != nil {
		return fail(1, "ws pref: %v", err)
	}
	defer lk.Close()

	p := readPrefs()
	switch op {
	case "default":
		// A default project makes its workspace the default too.
		p.DefaultWorkspace = id
		p.Default[id] = project
	case "archive":
		if !slices.Contains(p.Archived[id], project) {
			p.Archived[id] = append(p.Archived[id], project)
		}
	case "restore":
		p.Archived[id] = slices.DeleteFunc(p.Archived[id], func(s string) bool { return s == project })
		if len(p.Archived[id]) == 0 {
			delete(p.Archived, id)
		}
	default:
		return fail(exitUsage, "ws pref: unknown change %q", op)
	}
	if err := writePrefs(p); err != nil {
		return fail(1, "ws pref: %v", err)
	}
	return printJSON(map[string]any{"prefs": p})
}

// forgetPrefs drops what is kept of a deleted workspace.
func forgetPrefs(id string) error {
	p := readPrefs()
	_, hasDefault := p.Default[id]
	_, hasArchived := p.Archived[id]
	if !hasDefault && !hasArchived && p.DefaultWorkspace != id {
		return nil
	}
	delete(p.Default, id)
	delete(p.Archived, id)
	if p.DefaultWorkspace == id {
		p.DefaultWorkspace = ""
	}
	if err := writePrefs(p); err != nil {
		return fmt.Errorf("prefs: %w", err)
	}
	return nil
}
