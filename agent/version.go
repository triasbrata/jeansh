package main

import (
	"encoding/json"
	"math"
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

// newerVersion says a is a later X.Y.Z than b. A release candidate
// X.Y.Z-rc.N comes before its X.Y.Z and after rc.N-1. A build with no number
// (`dev`) is neither newer nor older than anything.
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

// versionNumbers is X, Y, Z and the N of -rc.N, which without one is the
// highest there is: the release comes after all its candidates.
func versionNumbers(v string) (n [4]int, ok bool) {
	v, _, _ = strings.Cut(v, "+")
	v, pre, _ := strings.Cut(v, "-")
	n[3] = math.MaxInt
	if rc, is := strings.CutPrefix(pre, "rc."); is {
		x, err := strconv.Atoi(rc)
		if err != nil {
			return n, false
		}
		n[3] = x
	}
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

// versionAnswer is what `jeansh-agent version` says. A release candidate's
// helper gives its rc beside `version`, not in it: an app from before 2.0
// reads `version` alone, takes anything but X.Y.Z for no helper at all, and
// would put its own over the candidate's.
func versionAnswer() map[string]any {
	v, pre, _ := strings.Cut(Version, "-")
	out := map[string]any{"version": v, "protocol": Protocol, "features": features}
	if pre != "" {
		out["pre"] = pre
	}
	return out
}

// answeredVersion is the whole version in versionAnswer's JSON.
func answeredVersion(out []byte) string {
	v := jsonString(out, "version")
	if pre := jsonString(out, "pre"); v != "" && pre != "" {
		v += "-" + pre
	}
	return v
}

// envDuration is the duration in name, or def.
func envDuration(name string, def time.Duration) time.Duration {
	if d, err := time.ParseDuration(os.Getenv(name)); err == nil && d > 0 {
		return d
	}
	return def
}
