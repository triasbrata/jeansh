//go:build windows

package main

import "os"

// Windows has no uid and no 0600: the owner and access list live in a security
// descriptor, which this program does not read. Rather than trust a file it
// cannot vouch for, the relay does not load claude.env on Windows at all (the
// app offers the token card only for macOS hosts).
func ownedBy(st os.FileInfo, uid int) bool { return false }

const claudeEnvSupported = false
