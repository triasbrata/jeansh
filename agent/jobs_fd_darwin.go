package main

import (
	"bytes"
	"syscall"
	"unsafe"
)

// stdoutPath is the file standard output goes to (F_GETPATH), an error when it
// is not a file.
func stdoutPath() (string, error) {
	var st syscall.Stat_t
	if err := syscall.Fstat(1, &st); err != nil || st.Mode&syscall.S_IFMT != syscall.S_IFREG {
		return "", syscall.EINVAL
	}
	const fGetPath, maxPath = 50, 1024
	var buf [maxPath]byte
	if _, _, errno := syscall.Syscall(syscall.SYS_FCNTL, 1, fGetPath, uintptr(unsafe.Pointer(&buf[0]))); errno != 0 {
		return "", errno
	}
	n := bytes.IndexByte(buf[:], 0)
	if n <= 0 {
		return "", syscall.EINVAL
	}
	return string(buf[:n]), nil
}
