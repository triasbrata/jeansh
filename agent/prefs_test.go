package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWorkspacePrefs(t *testing.T) {
	r := newRig(t)
	if _, code := r.run(nil, "ws", "pref", "shop", "default", "api"); code != 4 {
		t.Errorf("a workspace that is not there: %d", code)
	}
	for _, id := range []string{"shop", "blog"} {
		if out, code := r.run([]byte(wsDocJSON(id)), "ws", "put", id); code != 0 {
			t.Fatalf("put %s: %d %s", id, code, out)
		}
	}
	says := func(want string, args ...string) {
		t.Helper()
		out, code := r.run(nil, append([]string{"ws", "pref"}, args...)...)
		if code != 0 || out != `{"prefs":`+want+`}` {
			t.Errorf("ws pref %v: %d %s", args, code, out)
		}
	}
	// a default project makes its workspace the default
	says(`{"default_workspace":"shop","default":{"shop":"api"}}`, "shop", "default", "api")
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"}}`, "blog", "default", "web")
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"},"archived":{"shop":["web"]}}`, "shop", "archive", "web")
	// twice is once
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"},"archived":{"shop":["web"]}}`, "shop", "archive", "web")
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"},"archived":{"shop":["web","docs"]}}`, "shop", "archive", "docs")
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"},"archived":{"shop":["docs"]}}`, "shop", "restore", "web")
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"}}`, "shop", "restore", "docs")

	// every device reads them with the list, and the workspaces stay as they were
	says(`{"default_workspace":"blog","default":{"blog":"web","shop":"api"},"archived":{"blog":["x"]}}`, "blog", "archive", "x")
	list, _ := r.run(nil, "ws", "list")
	if !strings.Contains(list, `"prefs":{"default_workspace":"blog"`) || strings.Count(list, `"v":2`) != 2 {
		t.Errorf("list: %s", list)
	}
	// kept outside the folder an older agent lists
	if _, err := os.Stat(filepath.Join(r.dataDir(), "prefs.json")); err != nil {
		t.Errorf("prefs file: %v", err)
	}

	for _, args := range [][]string{{"shop"}, {"shop", "default"}, {"shop", "default", "../x"}, {"shop", "forget", "api"}, {"shop", "default", "api", "more"}} {
		if _, code := r.run(nil, append([]string{"ws", "pref"}, args...)...); code != 2 {
			t.Errorf("ws pref %v accepted: %d", args, code)
		}
	}

	// deleting a workspace forgets what was kept of it
	if out, _ := r.run(nil, "ws", "delete", "blog"); !strings.Contains(out, `"deleted":true`) {
		t.Errorf("delete: %s", out)
	}
	says(`{"default":{"shop":"api"},"archived":{"shop":["web"]}}`, "shop", "archive", "web")

	// an unreadable file is started over
	if err := os.WriteFile(filepath.Join(r.dataDir(), "prefs.json"), []byte("{nope"), 0o600); err != nil {
		t.Fatal(err)
	}
	says(`{"default_workspace":"shop","default":{"shop":"web"}}`, "shop", "default", "web")
}
