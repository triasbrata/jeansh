package main

import (
	"bufio"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// claudeEnvKey is the one variable the env file may carry: the long-lived
// token `claude setup-token` prints, which a macOS host reached over SSH needs
// because its login Keychain is locked there.
const claudeEnvKey = "CLAUDE_CODE_OAUTH_TOKEN"

// claudeEnvPath is ~/.config/jeansh/claude.env.
func claudeEnvPath() string {
	return filepath.Join(home(), ".config", "jeansh", "claude.env")
}

// claudeEnv is what the env file adds to the environment of the claude
// processes this relay starts: nothing, unless the file is a regular file
// owned by this user and mode 600 exactly, and then only CLAUDE_CODE_OAUTH_TOKEN
// with a plain value. Any other key, an odd line or a value with a control
// character is ignored. The value is never logged.
func claudeEnv() []string { return loadClaudeEnv(claudeEnvPath(), os.Getuid()) }

func loadClaudeEnv(path string, uid int) []string {
	st, err := os.Lstat(path)
	if err != nil || !st.Mode().IsRegular() || st.Mode().Perm() != 0o600 {
		return nil
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); !ok || int(sys.Uid) != uid {
		return nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	var out []string
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 8192), 8192)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, val, ok := strings.Cut(line, "=")
		if !ok || strings.TrimSpace(key) != claudeEnvKey {
			continue
		}
		val = strings.TrimSpace(val)
		if len(val) >= 2 && (val[0] == '"' || val[0] == '\'') && val[len(val)-1] == val[0] {
			val = val[1 : len(val)-1]
		}
		if val == "" || len(val) > 4096 || strings.ContainsAny(val, "\x00\r\n") {
			continue
		}
		bad := false
		for _, r := range val {
			if r < 0x20 || r == 0x7f {
				bad = true
			}
		}
		if !bad {
			out = []string{claudeEnvKey + "=" + val}
		}
	}
	return out
}
