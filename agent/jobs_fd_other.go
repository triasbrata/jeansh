//go:build !darwin && !windows

package main

import (
	"os"
	"syscall"
)

// stdoutPath is the file standard output goes to (/proc), an error when it is
// not a file.
func stdoutPath() (string, error) {
	st, err := os.Stdout.Stat()
	if err != nil || !st.Mode().IsRegular() {
		return "", syscall.EINVAL
	}
	return os.Readlink("/proc/self/fd/1")
}
