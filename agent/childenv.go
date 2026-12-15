package main

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
)

// The environment of the claude this relay starts. A relay started by an SSH
// exec channel inherits that channel's bare environment: often no USER or
// LOGNAME, a short PATH, no TMPDIR. Claude Code keys its sign-in on the login
// name, so a child without USER can look signed out on a host where the
// person's own terminal is signed in. The child therefore gets what a login
// shell of the user would give: HOME, USER and LOGNAME from the system, and
// PATH, TMPDIR and the locale from the login shell, each only where the
// inherited environment lacks it (PATH is the login one first, then what was
// inherited). Nothing else is added and nothing is removed; CLAUDE_CONFIG_DIR,
// for one, is left exactly as it came.

var (
	loginOnce sync.Once
	loginEnv  map[string]string
	loginBin  string
)

func loginInfo() (map[string]string, string) {
	loginOnce.Do(func() { loginEnv, loginBin = loginProbe() })
	return loginEnv, loginBin
}

// buildChildEnv returns base completed from login, home and user.
func buildChildEnv(base []string, login map[string]string, homeDir, userID string) []string {
	have := map[string]string{}
	var order []string
	for _, kv := range base {
		k, v, ok := strings.Cut(kv, "=")
		if !ok {
			continue
		}
		if _, dup := have[k]; !dup {
			order = append(order, k)
		}
		have[k] = v
	}
	set := func(k, v string) {
		if v == "" {
			return
		}
		if _, ok := have[k]; !ok {
			order = append(order, k)
		}
		have[k] = v
	}
	missing := func(k string) bool { return have[k] == "" }
	if missing("HOME") && runtime.GOOS != "windows" {
		set("HOME", homeDir)
	}
	if missing("USER") {
		set("USER", userID)
	}
	if missing("LOGNAME") {
		set("LOGNAME", userID)
	}
	for _, k := range []string{"TMPDIR", "LANG", "LC_ALL"} {
		if missing(k) {
			set(k, login[k])
		}
	}
	if lp := login["PATH"]; lp != "" {
		seen := map[string]bool{}
		var parts []string
		for _, p := range append(filepath.SplitList(lp), filepath.SplitList(have["PATH"])...) {
			if p != "" && !seen[p] {
				seen[p] = true
				parts = append(parts, p)
			}
		}
		set("PATH", strings.Join(parts, string(os.PathListSeparator)))
	}
	out := make([]string, 0, len(order))
	for _, k := range order {
		out = append(out, k+"="+have[k])
	}
	return out
}

// childEnv is the environment for claude: the relay's, completed.
func childEnv() []string {
	login, _ := loginInfo()
	return buildChildEnv(os.Environ(), login, home(), userName())
}

// diagnosis is one line for the agent's details: which claude was started and
// which parts of the environment it had. Names and counts only, never a value.
func diagnosis(claude, version string, env []string) string {
	has := func(k string) string {
		for _, kv := range env {
			if strings.HasPrefix(kv, k+"=") && len(kv) > len(k)+1 {
				return "yes"
			}
		}
		return "no"
	}
	n := 0
	for _, kv := range env {
		if strings.HasPrefix(kv, "PATH=") {
			n = len(filepath.SplitList(strings.TrimPrefix(kv, "PATH=")))
		}
	}
	return "claude=" + claude + " version=" + version +
		" HOME=" + has("HOME") + " USER=" + has("USER") + " LOGNAME=" + has("LOGNAME") +
		" TMPDIR=" + has("TMPDIR") + " CLAUDE_CONFIG_DIR=" + has("CLAUDE_CONFIG_DIR") +
		" path_entries=" + itoa(n)
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for ; n > 0; n /= 10 {
		b = append([]byte{byte('0' + n%10)}, b...)
	}
	return string(b)
}
