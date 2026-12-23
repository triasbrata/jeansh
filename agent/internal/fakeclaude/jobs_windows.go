//go:build windows

package main

// JOB and FG (jobs_unix.go) need a shell and process groups.

func handleJob([]string, func(string)) bool { return false }
func jobStop(string) bool                   { return false }
func killJobs()                             {}
func resumed([]string, string)              {}
