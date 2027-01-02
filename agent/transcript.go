package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
)

const (
	transcriptDefaultMax = 2 << 20   // the tail of a transcript a tab reads
	transcriptMaxLine    = 512 << 10 // a longer line (a picture, a huge result) is left out
)

// findTranscriptBySession locates <session>.jsonl under any project folder of
// Claude Code's config: an imported session need not be in a workspace yet.
func findTranscriptBySession(session string) string {
	m, _ := filepath.Glob(filepath.Join(claudeConfigDir(), "projects", "*", session+".jsonl"))
	for _, p := range m {
		if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() {
			return p
		}
	}
	return ""
}

// cmdTranscript prints the conversation of a tab or session as its user and
// assistant lines (reading canonical ledger.jsonl when present, falling back to
// Claude Code's transcript for legacy tabs), the tail of at most --max bytes
// (a line cut at the start is dropped), never a sidechain's. A session with no
// conversation file prints nothing: a new one has none, and that is no error.
func cmdTranscript(args []string) int {
	fs := newFlags("transcript")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	session := fs.String("session", "", "")
	max := fs.Int64("max", transcriptDefaultMax, "")
	if err := fs.Parse(args); err != nil {
		return fail(2, "transcript: %v", err)
	}
	if (*ws != "" || *tab != "") && (!validID(*ws) || !validID(*tab)) {
		return fail(2, "transcript: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	if *session != "" && !validAnySession(*session) {
		return fail(2, "transcript: --session is not a session id")
	}
	if *session == "" && (*ws == "" || *tab == "") {
		return fail(2, "transcript: --session or --ws/--tab is required")
	}
	path, _ := resolveConversationFile(*ws, *tab, *session)
	if path == "" {
		return 0
	}
	f, err := os.Open(path)
	if err != nil {
		return fail(1, "transcript: %v", err)
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return fail(1, "transcript: %v", err)
	}
	cut := false
	if *max > 0 && st.Size() > *max {
		if _, err := f.Seek(st.Size()-*max, io.SeekStart); err != nil {
			return fail(1, "transcript: %v", err)
		}
		cut = true
	}
	br := bufio.NewReaderSize(f, 1<<20)
	if cut { // the first line is a piece
		if _, err := br.ReadBytes('\n'); err != nil {
			return 0
		}
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	for {
		line, err := br.ReadBytes('\n')
		line = bytes.TrimRight(line, "\r\n")
		// A message with big pictures is printed without their bytes, which
		// `picture` then hands out, rather than left out whole.
		if lean, ok := withoutResultPictures(line); ok {
			line = lean
		}
		if len(line) > transcriptMaxLine {
			if lean, ok := withoutImageData(line); ok {
				line = lean
			}
		}
		if len(line) > 0 && len(line) <= transcriptMaxLine {
			var h struct {
				Type        string `json:"type"`
				IsSidechain bool   `json:"isSidechain"`
			}
			if json.Unmarshal(line, &h) == nil && !h.IsSidechain && (h.Type == "user" || h.Type == "assistant") {
				w.Write(line)
				w.WriteByte('\n')
			}
		}
		if err != nil {
			break
		}
	}
	return 0
}
