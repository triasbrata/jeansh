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

// The environment of child processes this relay starts (Claude, ACP/agy, and
// HTTP backend commands). A relay started by an SSH exec channel or LaunchAgent
// inherits a bare environment: often no USER or LOGNAME, a minimal PATH, no
// TMPDIR, and none of the exports from ~/.zshrc. The child therefore gets what
// the user's login and interactive login shells would give: HOME, USER and
// LOGNAME from the system; TMPDIR and locale from the login shell; PATH merged
// from the interactive login shell ($SHELL -lic), the login shell ($SHELL -lc),
// the inherited environment, and $HOME/.local/bin (when that directory exists);
// and any non-session variables exported by $SHELL -lic that the relay lacks.
// Inherited values win for non-PATH variables, and explicit Wren overrides
// (such as claude-api:<id> credentials) are applied on top.

var (
	loginOnce sync.Once
	loginEnv  map[string]string
	loginBin  string
)

func loginInfo() (map[string]string, string) {
	if os.Getenv("SHELL") == "" {
		return nil, ""
	}
	loginOnce.Do(func() { loginEnv, loginBin = loginProbe() })
	return loginEnv, loginBin
}

// mergePathLists joins PATH strings in priority order, deduplicating entries
// while preserving first-seen order and dropping empty segments.
func mergePathLists(lists ...string) string {
	seen := map[string]bool{}
	var parts []string
	for _, list := range lists {
		if list == "" {
			continue
		}
		for _, p := range filepath.SplitList(list) {
			if p != "" && !seen[p] {
				seen[p] = true
				parts = append(parts, p)
			}
		}
	}
	return strings.Join(parts, string(os.PathListSeparator))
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
	var pathLists []string
	if lp := login["PATH"]; lp != "" {
		pathLists = append(pathLists, lp)
	}
	if hp := have["PATH"]; hp != "" {
		pathLists = append(pathLists, hp)
	}
	if runtime.GOOS != "windows" {
		effectiveHome := have["HOME"]
		if effectiveHome == "" {
			effectiveHome = homeDir
		}
		if effectiveHome != "" {
			localBin := filepath.Join(effectiveHome, ".local", "bin")
			if st, err := os.Stat(localBin); err == nil && st.IsDir() {
				pathLists = append(pathLists, localBin)
			}
		}
	}
	if merged := mergePathLists(pathLists...); merged != "" {
		set("PATH", merged)
	}
	out := make([]string, 0, len(order))
	for _, k := range order {
		out = append(out, k+"="+have[k])
	}
	return out
}

// childEnv is the shared environment for agent child processes (ClaudeBackend,
// ACPBackend, HTTPBackend run_command, and login): the relay's environment,
// completed from the login shell and then from the user's interactive login
// shell.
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
	interactiveMu    sync.Mutex
	interactiveAdded []string
)

func interactiveInfo() map[string]string {
	if os.Getenv("SHELL") == "" || os.Getenv("JEANSH_AGENT_LOGIN_ENV") == "off" {
		return nil
	}
	interactiveOnce.Do(func() { interactiveVars = interactiveProbe() })
	return interactiveVars
}

// interactiveNames are the names mergeInteractiveEnv added in this process.
func interactiveNames() []string {
	interactiveMu.Lock()
	defer interactiveMu.Unlock()
	return append([]string(nil), interactiveAdded...)
}

// resetShellEnvCache clears the cached login and interactive shell probes.
// Intended for tests that swap SHELL or JEANSH_AGENT_LOGIN_ENV via t.Setenv.
func resetShellEnvCache() {
	loginOnce = sync.Once{}
	loginEnv = nil
	loginBin = ""
	interactiveOnce = sync.Once{}
	interactiveVars = nil
	interactiveMu.Lock()
	interactiveAdded = nil
	interactiveMu.Unlock()
}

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

// mergeInteractiveEnv merges PATH from extra ahead of env's PATH (deduplicated)
// and adds to env each non-session variable of extra that env lacks.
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
	if ip := extra["PATH"]; ip != "" {
		pathIdx := -1
		var curPath string
		for i, kv := range out {
			if k, v, ok := strings.Cut(kv, "="); ok && k == "PATH" {
				pathIdx = i
				curPath = v
			}
		}
		if merged := mergePathLists(ip, curPath); merged != "" {
			if pathIdx >= 0 {
				out[pathIdx] = "PATH=" + merged
			} else {
				out = append(out, "PATH="+merged)
			}
		}
	}
	for _, k := range added {
		out = append(out, k+"="+extra[k])
	}
	interactiveMu.Lock()
	interactiveAdded = append([]string(nil), added...)
	interactiveMu.Unlock()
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
