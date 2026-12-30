//go:build windows

package main

import "os"

// JOB and FG (jobs_unix.go) need a shell and process groups.

func running(pid int) bool {
	p, err := os.FindProcess(pid)
	if err != nil {
		return false
	}
	p.Release()
	return true
}

func handleJob([]string, func(string)) bool { return false }
func jobStop(string) bool                   { return false }
func killJobs()                             {}
func resumed([]string, string)              {}
