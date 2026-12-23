//go:build windows

package main

// Jobs that outlive claude (jobs.go) are not built for Windows: claude is given
// no shell prefix there, so its background tasks end with it, as before. A
// supervisor needs a job object and a way to tell a Bash call's output file,
// neither of which is done.

const jobsSupported = false

func cmdShim([]string) int     { return fail(2, "_sh: not on Windows") }
func cmdJobStart([]string) int { return fail(2, "_job: not on Windows") }
func cmdJobRun([]string) int   { return fail(2, "_jobrun: not on Windows") }
