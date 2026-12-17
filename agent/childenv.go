package main

import (
	"bytes"
	"os"
	"path/filepath"
	"runtime"
	"sort"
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

// childEnv is the environment for claude: the relay's, completed from the
// login shell and then from the user's interactive login shell.
func childEnv() []string {
	login, _ := loginInfo()
	env := buildChildEnv(os.Environ(), login, home(), userName())
	env, _ = mergeInteractiveEnv(env, interactiveInfo())
	return env
}

// The variables of an interactive login shell (`$SHELL -lic`) that the relay's
// environment lacks. A terminal of the user's runs ~/.zshrc and the profile,
// where a token or a config folder claude needs may be exported; the relay,
// started from an SSH exec channel or a tmux server, never sees them, and its
// claude answers "Not logged in" where the same claude in the user's terminal
// is signed in. Only what is absent is added, never what the relay already
// has, and nothing that belongs to one terminal session. Values are used,
// never logged: the names go to diag.log.
var (
	interactiveOnce  sync.Once
	interactiveVars  map[string]string
	interactiveAdded []string
)

func interactiveInfo() map[string]string {
	interactiveOnce.Do(func() { interactiveVars = interactiveProbe() })
	return interactiveVars
}

// interactiveNames are the names mergeInteractiveEnv added in this process.
func interactiveNames() []string { return interactiveAdded }

// neverMerged are the variables of one terminal session or of one login, which
// the relay must not take from another.
func neverMerged(k string) bool {
	switch k {
	case "PWD", "OLDPWD", "SHLVL", "_", "COLUMNS", "LINES", "TERM", "TERMCAP",
		"SECURITYSESSIONID", "DISPLAY", "WINDOWID", "STY", "WINDOW", "TTY",
		"SHELL_SESSION_ID", "SHELL_SESSIONS_DISABLE", "OSTYPE", "MAIL", "MANPATH",
		"INFOPATH", "PATH", "HOME", "USER", "LOGNAME":
		return true
	}
	for _, p := range []string{"TMUX", "SSH_", "XPC_", "__CF", "TERM_", "ITERM_", "VSCODE_",
		"JEANSH_", "LC_SSHBOX", "KITTY_", "WEZTERM_", "ZELLIJ", "COLORTERM", "GPG_TTY",
		"DBUS_", "XDG_SESSION", "XDG_RUNTIME", "XDG_VTNR", "XDG_SEAT", "BASH_FUNC_"} {
		if strings.HasPrefix(k, p) {
			return true
		}
	}
	return false
}

func validEnvName(k string) bool {
	if k == "" {
		return false
	}
	for i, c := range k {
		switch {
		case c == '_' || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z'):
		case c >= '0' && c <= '9' && i > 0:
		default:
			return false
		}
	}
	return true
}

// interactiveMarker precedes the dump, so what a profile prints is ignored.
const interactiveMarker = "JEANSH_ENV_BEGIN"

// parseEnvDump reads what `env -0` (or, where that is not known, `env`) printed
// after the marker.
func parseEnvDump(out []byte) map[string]string {
	i := bytes.Index(out, []byte(interactiveMarker+"\n"))
	if i < 0 {
		return nil
	}
	body := out[i+len(interactiveMarker)+1:]
	sep := byte('\n')
	if bytes.IndexByte(body, 0) >= 0 {
		sep = 0
	}
	vars := map[string]string{}
	for _, rec := range bytes.Split(body, []byte{sep}) {
		k, v, ok := strings.Cut(string(rec), "=")
		if !ok || !validEnvName(k) {
			continue // a continuation line of a multi-line value, or noise
		}
		vars[k] = v
	}
	return vars
}

// mergeInteractiveEnv adds to env each variable of extra that env lacks.
func mergeInteractiveEnv(env []string, extra map[string]string) ([]string, []string) {
	have := map[string]bool{}
	for _, kv := range env {
		k, _, _ := strings.Cut(kv, "=")
		have[k] = true
	}
	var added []string
	for k, v := range extra {
		if have[k] || neverMerged(k) || v == "" {
			continue
		}
		added = append(added, k)
	}
	sort.Strings(added)
	out := append([]string(nil), env...)
	for _, k := range added {
		out = append(out, k+"="+extra[k])
	}
	interactiveAdded = added
	return out, added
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
