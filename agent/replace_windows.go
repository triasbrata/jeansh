//go:build windows

package main

// Relays do not take each other's place on Windows (yet).
func replaceOldRelay(ws, tab string) {}
