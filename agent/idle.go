package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// How long an agent may sit idle before it sleeps is the user's to set, never
// to force: a value for each agent, which wins, else one for the host, else
// JEANSH_AGENT_IDLE, else 15 minutes; "never" (0) is a value. The host's
// copy lives in ~/.config/jeansh/agent.json and each agent's in its meta, so
// every device that asks the host sees the same, and a running relay picks a
// change up within a second, with no restart.

const (
	idleMin = 100 * time.Millisecond
	idleMax = 7 * 24 * time.Hour
)

// parseIdleSetting reads a value a device may set: "never" (or "0"), "default"
// (only for an agent: follow the host again) or a duration.
func parseIdleSetting(v string) (d time.Duration, never, def bool, err error) {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "never", "0", "0s":
		return 0, true, false, nil
	case "default", "":
		return 0, false, true, nil
	}
	d, err = time.ParseDuration(strings.TrimSpace(v))
	if err != nil || d < idleMin || d > idleMax {
		return 0, false, false, fmt.Errorf("bad idle value %q: never, default, or a duration from 100ms to 168h", v)
	}
	return d, false, false, nil
}

// normIdle is the form kept in meta and the host file: "0s" for never.
func normIdle(d time.Duration, never bool) string {
	if never {
		return "0s"
	}
	return d.String()
}

func hostConfigPath() string {
	return filepath.Join(home(), ".config", "jeansh", "agent.json")
}

// limitSetting is the host file's key for "continue when the usage limit
// resets": absent is on.
const limitSetting = "continue_after_limit"

// limitSaysOff reads the host file for that switch. It never fails towards
// "on": no file and no key are on, as true and "on" are, and everything else is
// off, a file that cannot be read or parsed too.
func limitSaysOff(b []byte, err error) bool {
	if os.IsNotExist(err) {
		return false
	}
	var f map[string]json.RawMessage
	if err != nil || json.Unmarshal(b, &f) != nil || f == nil {
		return true
	}
	v, ok := f[limitSetting]
	return ok && string(v) != "true" && string(v) != `"on"`
}

var hostIdleCache struct {
	sync.Mutex
	at       time.Time
	val      time.Duration
	set      bool
	limitOff bool
}

// hostLimitOn is the host's "continue when the usage limit resets".
func hostLimitOn() bool {
	hostIdle() // reads the file, at most once a second
	hostIdleCache.Lock()
	defer hostIdleCache.Unlock()
	return !hostIdleCache.limitOff
}

// hostIdle is the host's idle time: the file's value, else the environment's,
// else 15 minutes (0 never sleeps). Read at most once a second.
func hostIdle() time.Duration {
	c := &hostIdleCache
	c.Lock()
	defer c.Unlock()
	if !c.at.IsZero() && time.Since(c.at) < time.Second {
		return c.val
	}
	c.at = time.Now()
	c.val = 15 * time.Minute
	if v := os.Getenv("JEANSH_AGENT_IDLE"); v != "" {
		if d, never, _, err := parseIdleSetting(v); err == nil && !never {
			c.val = d
		} else if err == nil && never {
			c.val = 0
		}
	}
	b, err := readFileRetry(hostConfigPath())
	c.limitOff = limitSaysOff(b, err)
	var f struct {
		Idle string `json:"idle"`
	}
	if err == nil {
		json.Unmarshal(b, &f) // a broken file fills nothing
	}
	if f.Idle != "" {
		if d, never, def, err := parseIdleSetting(f.Idle); err == nil && !def {
			c.val = d
			if never {
				c.val = 0
			}
		}
	}
	return c.val
}

// hostIdleSet says whether the host's file names an idle time at all.
func hostIdleSet() bool {
	var f struct {
		Idle string `json:"idle"`
	}
	b, err := readFileRetry(hostConfigPath())
	return err == nil && json.Unmarshal(b, &f) == nil && f.Idle != ""
}

func resetHostIdleCache() {
	hostIdleCache.Lock()
	hostIdleCache.at = time.Time{}
	hostIdleCache.Unlock()
}

// A relay older than the setting rewrites meta.json without it. So what a
// device picks for such an agent is kept in a file of its own beside meta,
// until a relay that knows the setting starts and takes it into meta.
const keptIdleFile = "idle"

// keepIdle keeps val ("" follows the host) for the agent's next relay.
func keepIdle(dir, val string) error {
	if val == "" {
		val = "default"
	}
	return writeFileAtomic(filepath.Join(dir, keptIdleFile), []byte(val))
}

// keptIdle is what keepIdle left, ok false when there is nothing.
func keptIdle(dir string) (val string, ok bool) {
	b, err := readFileRetry(filepath.Join(dir, keptIdleFile))
	if err != nil {
		return "", false
	}
	d, never, def, err := parseIdleSetting(string(b))
	if err != nil {
		return "", false
	}
	if def {
		return "", true
	}
	return normIdle(d, never), true
}

func dropKeptIdle(dir string) { os.Remove(filepath.Join(dir, keptIdleFile)) }

// ownIdle is the agent's own setting: the one waiting for its next relay,
// else the one in meta.
func ownIdle(dir string, m *meta) string {
	if v, ok := keptIdle(dir); ok {
		return v
	}
	return m.IdleOverride
}

// effectiveIdle is the idle time of an agent whose own setting is own ("" none).
func effectiveIdle(own string) time.Duration {
	if own != "" {
		if d, never, def, err := parseIdleSetting(own); err == nil && !def {
			if never {
				return 0
			}
			return d
		}
	}
	return hostIdle()
}

func writeHostIdle(v string) error {
	d, never, def, err := parseIdleSetting(v)
	if err != nil {
		return err
	}
	if def {
		return writeHostSetting("idle", "")
	}
	return writeHostSetting("idle", normIdle(d, never))
}

// writeHostSetting sets one key of the host's file, "" taking it out.
func writeHostSetting(key, val string) error {
	if err := os.MkdirAll(filepath.Dir(hostConfigPath()), 0o700); err != nil {
		return err
	}
	f := map[string]any{}
	b, err := readFileRetry(hostConfigPath())
	// A file that cannot be read counts as off, and must still once written anew.
	if !os.IsNotExist(err) && (err != nil || json.Unmarshal(b, &f) != nil || f == nil) {
		f = map[string]any{limitSetting: "off"}
	}
	if val == "" {
		delete(f, key)
	} else {
		f[key] = val
	}
	b, _ = json.MarshalIndent(f, "", " ")
	if err := writeFileAtomic(hostConfigPath(), append(b, '\n')); err != nil {
		return err
	}
	resetHostIdleCache()
	return nil
}

// cmdIdle sets or shows how long agents sleep after being idle:
//
//	idle --default VALUE            the host's, for every agent that has none of its own
//	idle --ws W --tab T --set VALUE one agent's ("default" follows the host again)
//	idle [--ws W --tab T]           show the settings, as JSON
//
// A running agent takes it at once; one that is not running has it written to
// its meta, for its next start. One whose relay is older than the setting has
// it kept for its next relay, and the answer says so (helper_too_old, saved).
func cmdIdle(args []string) int {
	fs := newFlags("idle")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	set := fs.String("set", "", "")
	def := fs.String("default", "", "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "idle: %v", err)
	}
	if *def != "" {
		if _, _, isDef, err := parseIdleSetting(*def); err != nil {
			return fail(2, "idle: %v", err)
		} else if isDef && *def == "" {
			return fail(2, "idle: --default needs a value")
		}
		if err := writeHostIdle(*def); err != nil {
			return fail(1, "idle: %v", err)
		}
		return printJSON(map[string]any{"ok": true, "default_secs": idleSecs(hostIdle())})
	}
	if *ws == "" && *tab == "" {
		return printJSON(map[string]any{"default_secs": idleSecs(hostIdle()), "default_set": hostIdleSet()})
	}
	if !validID(*ws) || !validID(*tab) {
		return fail(2, "idle: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	dir := agentDir(*ws, *tab)
	m, err := readMeta(dir)
	if err != nil {
		return fail(1, "idle: no such agent %s/%s", *ws, *tab)
	}
	if *set == "" {
		own := ownIdle(dir, m)
		return printJSON(map[string]any{"idle_set": own, "idle_secs": idleSecs(effectiveIdle(own))})
	}
	d, never, isDef, err := parseIdleSetting(*set)
	if err != nil {
		return fail(2, "idle: %v", err)
	}
	val := ""
	if !isDef {
		val = normIdle(d, never)
	}
	if agentRunning(dir) {
		r := helloCmdValue(*ws, *tab, "idle", val)
		if ok, _ := r["ok"].(bool); !ok {
			if r["code"] != codeHelperTooOld {
				return failReply("idle", r)
			}
			if err := keepIdle(dir, val); err != nil {
				return fail(1, "idle: %v", err)
			}
			printJSON(map[string]any{"error": r["error"], "code": codeHelperTooOld, "saved": true})
			fmt.Fprintln(os.Stderr, "jeansh-agent: idle: saved; takes effect after a reload")
			return 1
		}
		return printJSON(r)
	}
	m.IdleOverride = val
	if err := writeMeta(dir, m); err != nil {
		return fail(1, "idle: %v", err)
	}
	dropKeptIdle(dir)
	return printJSON(map[string]any{"ok": true, "idle_set": val, "idle_secs": idleSecs(effectiveIdle(val))})
}

// setIdle applies a device's setting to a running agent: kept in meta, said to
// every device, effective at once.
func (s *server) setIdle(by, val string) map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.meta.IdleOverride = val
	s.idleFrom = time.Time{}
	writeMeta(s.dir, s.meta)
	secs := idleSecs(effectiveIdle(val))
	s.emitRelayLocked(map[string]any{"relay": "settings_changed", "by": by, "idle_set": val, "idle_secs": secs})
	s.statusLocked(true)
	return map[string]any{"ok": true, "idle_set": val, "idle_secs": secs}
}

// idleSecs is an idle time in whole seconds, a short one rounded up so that
// only "never" is 0.
func idleSecs(d time.Duration) int64 {
	if d <= 0 {
		return 0
	}
	return int64((d + time.Second - 1) / time.Second)
}
