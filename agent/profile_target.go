package main

import (
	"strconv"
	"strings"
)

// profileTarget is the address a profiling build (profile_on.go) pushes to,
// from JEANSH_AGENT_PYROSCOPE. Only http://127.0.0.1:PORT is taken: no name
// (`localhost` is whatever the hosts file says), no other address, no path.
func profileTarget(v string) (string, bool) {
	port, ok := strings.CutPrefix(strings.TrimSuffix(v, "/"), "http://127.0.0.1:")
	if !ok {
		return "", false
	}
	n, err := strconv.ParseUint(port, 10, 16)
	if err != nil || n == 0 {
		return "", false
	}
	return "127.0.0.1:" + strconv.FormatUint(n, 10), true
}
