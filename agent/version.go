package main

import (
	"encoding/json"
	"os"
	"strconv"
	"strings"
	"time"
)

// jsonString is the string field key of one JSON object, or "".
func jsonString(b []byte, key string) string {
	var m map[string]any
	if json.Unmarshal(b, &m) != nil {
		return ""
	}
	s, _ := m[key].(string)
	return s
}

// newerVersion says a is a later X.Y.Z than b. A build with no number (`dev`)
// is neither newer nor older than anything.
func newerVersion(a, b string) bool {
	x, ok1 := versionNumbers(a)
	y, ok2 := versionNumbers(b)
	if !ok1 || !ok2 {
		return false
	}
	for i := range x {
		if x[i] != y[i] {
			return x[i] > y[i]
		}
	}
	return false
}

func versionNumbers(v string) (n [3]int, ok bool) {
	v, _, _ = strings.Cut(v, "-")
	v, _, _ = strings.Cut(v, "+")
	p := strings.Split(v, ".")
	if len(p) != 3 {
		return n, false
	}
	for i := range p {
		x, err := strconv.Atoi(p[i])
		if err != nil {
			return n, false
		}
		n[i] = x
	}
	return n, true
}

// envDuration is the duration in name, or def.
func envDuration(name string, def time.Duration) time.Duration {
	if d, err := time.ParseDuration(os.Getenv(name)); err == nil && d > 0 {
		return d
	}
	return def
}
