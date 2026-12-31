//go:build !pyroscope

package main

// A released helper has no profiler in it (profile_on.go, docs/profiling.md).

func profileStart(string) func() { return func() {} }

func profilePause() func() { return func() {} }
