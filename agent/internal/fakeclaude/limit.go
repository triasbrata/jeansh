package main

import (
	"os"
	"strconv"
	"strings"
	"time"
)

// refusedForLimit answers as Claude Code 2.1.358 does a turn the plan's usage
// limit refuses (measured against a stub API). `LIMIT n` resets in n seconds,
// `LIMIT none` names no reset; with the file `limited` in the state folder,
// holding the same word, every message is refused.
func refusedForLimit(f []string) bool {
	spec := ""
	if len(f) == 2 && f[0] == "LIMIT" {
		spec = f[1]
	}
	if state := os.Getenv("FAKE_CLAUDE_STATE"); state != "" {
		if b, err := os.ReadFile(state + "/limited"); err == nil {
			spec = strings.TrimSpace(string(b))
		}
	}
	if spec == "" {
		return false
	}
	info := map[string]any{"status": "rejected", "rateLimitType": "five_hour", "isUsingOverage": false}
	if n, err := strconv.Atoi(spec); err == nil {
		info["resetsAt"] = time.Now().Unix() + int64(n)
	}
	const words = "You've hit your 5-hour limit"
	emit(map[string]any{"type": "rate_limit_event", "rate_limit_info": info, "session_id": sid})
	emit(map[string]any{"type": "assistant", "session_id": sid, "error": "rate_limit",
		"api_error": "usage_limit_reached", "api_error_status": 429,
		"api_error_params": map[string]any{"rate_limit_info": info},
		"message": map[string]any{"role": "assistant", "model": "<synthetic>",
			"content": []any{map[string]any{"type": "text", "text": words}}}})
	emit(map[string]any{"type": "result", "subtype": "success", "is_error": true, "session_id": sid,
		"api_error": "usage_limit_reached", "api_error_status": 429, "result": words})
	return true
}
