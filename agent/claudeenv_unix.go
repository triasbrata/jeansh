//go:build !windows

package main

import (
	"os"
	"syscall"
)

// ownedBy reports whether the file belongs to uid.
func ownedBy(st os.FileInfo, uid int) bool {
	sys, ok := st.Sys().(*syscall.Stat_t)
	return ok && int(sys.Uid) == uid
}

// claudeEnvSupported: the file's owner and mode can be checked here.
const claudeEnvSupported = true
