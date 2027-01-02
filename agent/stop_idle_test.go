//go:build !windows

package main

import (
	"bufio"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// `stop --if-idle` is the relay's one step: it stops an agent with nothing under
// way and refuses one that works.
func TestStopIfIdleRefusesAWorkingAgent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	a := r.attach("A")
	refused := func(why string) {
		t.Helper()
		out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle")
		if code != exitBusy || !strings.Contains(out, `"code":"agent_busy"`) || !strings.Contains(out, why) {
			t.Fatalf("stop --if-idle: %d %s", code, out)
		}
		if st := r.agentState("w", "t"); st != "running" {
			t.Fatalf("refused, and %s", st)
		}
	}

	a.user("HANG")
	a.mustWait("the running tool", toolUse)
	refused("a turn is in progress")
	a.send(stopMsg("stop-1"))
	a.mustWait("the turn's end", func(e env) bool { return e.typ() == "result" })

	a.user("ASK")
	ask := a.mustWait("the ask", func(e env) bool { return e.typ() == "control_request" })
	refused("a permission ask is pending")
	rid := ask.Ev["request_id"].(string)
	a.send(allowMsg(rid))
	a.mustWait("the answer", answered(rid))
	a.mustWait("the answered turn's end", resultText("allowed"))

	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != 0 || !strings.Contains(out, `"was_alive":true`) {
		t.Fatalf("stop --if-idle on an idle agent: %d %s", code, out)
	}
	waitFor(t, "stopped", 30*time.Second, func() bool { return r.agentState("w", "t") == "exited" })
}

// A sleeping agent has nothing to cut off.
func TestStopIfIdleStopsASleepingAgent(t *testing.T) {
	r := newRig(t)
	r.start("w", "t", "--idle", "0")
	if out, code := r.run(nil, "sleep", "--ws", "w", "--tab", "t"); code != 0 {
		t.Fatalf("sleep: %d %s", code, out)
	}
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "stopped", 30*time.Second, func() bool { return r.agentState("w", "t") == "exited" })
}

// A relay older than the question is stopped as before.
func TestStopIfIdleStopsAnOldRelay(t *testing.T) {
	r := newRig(t, oldRelayEnv+"=1")
	r.start("w", "t")
	a := r.attach("A")
	a.user("HANG")
	a.mustWait("the running tool", toolUse)
	if out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle"); code != 0 {
		t.Fatalf("stop: %d %s", code, out)
	}
	waitFor(t, "stopped", 30*time.Second, func() bool { return r.agentState("w", "t") == "exited" })
}

// Any failure from `stopidle` other than `helper_too_old` (such as a silent
// relay or an unexpected error) is treated as busy so the app asks first.
func TestStopIfIdleTreatsNonOldFailureAsBusy(t *testing.T) {
	cases := []struct {
		name      string
		reply     string // empty means close without replying
		wantBusy  bool
		wantInOut string
	}{
		{name: "silent_relay", reply: "", wantBusy: true, wantInOut: "no answer from the agent"},
		{name: "relay_error", reply: `{"ok":false,"error":"relay jammed"}` + "\n", wantBusy: true, wantInOut: "relay jammed"},
		// Passes the stopidle check and proceeds to endAgent (which fails on
		// the dummy meta.json, proving it was not refused as busy).
		{name: "helper_too_old", reply: `{"ok":false,"code":"unknown_command"}` + "\n", wantBusy: false, wantInOut: "meta is unreadable"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r := newRig(t)
			dir := r.agentDir("w", "t")
			if err := os.MkdirAll(dir, 0o700); err != nil {
				t.Fatal(err)
			}
			lk, ok, err := lockFile(filepath.Join(dir, "lock"), false)
			if err != nil || !ok {
				t.Fatalf("lock: ok=%v err=%v", ok, err)
			}
			defer lk.Close()
			if err := os.WriteFile(filepath.Join(dir, "meta.json"), []byte(`{"ws":"w","tab":"t","pid":0,"claude_pid":0}`), 0o600); err != nil {
				t.Fatal(err)
			}
			// Unix socket paths are limited on macOS; chdir so we bind "sock".
			cwd, _ := os.Getwd()
			if err := os.Chdir(dir); err != nil {
				t.Fatal(err)
			}
			ln, err := net.Listen("unix", "sock")
			os.Chdir(cwd)
			if err != nil {
				t.Fatal(err)
			}
			defer ln.Close()
			done := make(chan struct{})
			go func() {
				defer close(done)
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				defer conn.Close()
				_, _ = bufio.NewReader(conn).ReadBytes('\n')
				if tc.reply != "" {
					_, _ = conn.Write([]byte(tc.reply))
				}
			}()
			out, code := r.run(nil, "stop", "--ws", "w", "--tab", "t", "--if-idle")
			<-done
			if tc.wantBusy {
				if code != exitBusy || !strings.Contains(out, `"code":"agent_busy"`) || !strings.Contains(out, tc.wantInOut) {
					t.Fatalf("got code=%d out=%s; want exitBusy with agent_busy and %q", code, out, tc.wantInOut)
				}
			} else {
				if code == exitBusy || strings.Contains(out, `"code":"agent_busy"`) || !strings.Contains(out, tc.wantInOut) {
					t.Fatalf("got code=%d out=%s; want non-busy with %q", code, out, tc.wantInOut)
				}
			}
		})
	}
}
