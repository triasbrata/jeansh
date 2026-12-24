package main

// What a resumed Claude does with jeansh-agent's request to start again what a
// reload stopped, and the command that starts a monitor.
//
//	MON <secs> <name>  a Monitor task, done after secs
//
// FAKE_CLAUDE_RESTORE says how the request is taken: empty makes every call
// again, "lazy" only the first, "ask" asks before each Bash one, "list" finds
// the scheduled ones still there with CronList, "slow" takes a while.

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

const restoreAsk = "[jeansh] Claude Code was restarted"

func startMonitor(input map[string]any, d time.Duration, name string) {
	call := uniqueID("toolu_mon")
	useCall(call, "Monitor", input, nil)
	t := bgBegin("local_bash", name, "", call)
	useResult(call, "Monitor started (task "+t.id+").", nil)
	go func() {
		select {
		case <-time.After(d):
			bgEnd(t, "completed", "Monitor \""+name+"\" stream ended")
		case <-t.stop:
		}
	}()
}

func handleRestore(text string, askFor func(string, map[string]any) (string, chan string), result func(string)) bool {
	if !strings.HasPrefix(text, restoreAsk) {
		return false
	}
	mode := os.Getenv("FAKE_CLAUDE_RESTORE")
	if mode == "slow" {
		time.Sleep(2 * time.Second)
	}
	n := 0
	for _, line := range strings.Split(text, "\n")[1:] {
		f := strings.SplitN(line, " ", 3)
		var in map[string]any
		if len(f) < 3 || json.Unmarshal([]byte(f[2]), &in) != nil {
			continue
		}
		n++
		if mode == "lazy" && n > 1 {
			break
		}
		switch f[1] {
		case "Monitor":
			name, _ := in["description"].(string)
			startMonitor(in, time.Hour, name)
		case "Bash":
			call := uniqueID("toolu_bg")
			useCall(call, "Bash", in, nil)
			if mode == "ask" {
				id, ch := askFor("Bash", in)
				turn := interruptible(id)
				select {
				case got := <-ch:
					answered(turn)
					if got != "allow" {
						emit(map[string]any{"type": "user", "session_id": sid, "message": map[string]any{
							"role": "user", "content": []any{map[string]any{"type": "tool_result", "tool_use_id": call,
								"content": "The user denied this.", "is_error": true}}}})
						continue
					}
				case <-turn.abort:
					interrupted(call, " for tool use")
					return true
				}
			}
			name, _ := in["description"].(string)
			t := bgBegin("local_bash", name, "", call)
			useResult(call, "Command running in background with ID: "+t.id, nil)
		case "CronCreate":
			prompt, _ := in["prompt"].(string)
			if mode == "list" {
				call := cronCall("CronList", map[string]any{})
				useResult(call, "c001 — Every minute (recurring) [session-only], next run "+nextRunText(time.Now().Add(time.Hour))+": "+prompt, nil)
				continue
			}
			call := cronCall("CronCreate", in)
			useResult(call, "Scheduled recurring job c9"+strconv.Itoa(n)+" (Every minute). Next run: "+
				nextRunText(time.Now().Add(time.Hour))+". Session-only (not written to disk, dies when Claude exits).", nil)
		}
	}
	result(fmt.Sprintf("restarted %d", n))
	return true
}

// handleMON serves MON; false for any other message.
func handleMON(f []string, result func(string)) bool {
	if len(f) < 1 || f[0] != "MON" {
		return false
	}
	d, name := secs(f)
	startMonitor(map[string]any{"command": "tail -f " + name, "description": name}, d, name)
	result("monitoring " + name)
	return true
}
