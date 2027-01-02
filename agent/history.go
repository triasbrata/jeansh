package main

// The history index: where every message of a transcript starts, so a device
// can read the newest ones, or those around one, without reading it all.
//
// ~/.local/state/jeansh/index/<session>.idx is a sidecar, never the source of
// truth: deleted, stale or damaged, it is built again from the transcript,
// which is only ever read. Its records are the user and assistant lines a
// conversation is drawn from.

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	histMagic     = "JIDX"
	histVersion   = 1
	histHeaderLen = 80
	histRecLen    = 38
	histTailHash  = 4 << 10   // what says the covered part is the one indexed
	histPageBytes = 512 << 10 // a page's lines, at most (one line may be more)
	histMaxLimit  = 500       // messages a page may ask for
	histWidenMax  = 500       // how far a page reaches back for a tool's call
	histPrompts   = 100
	histChanges   = 1 << 20
)

const (
	histTyped uint8 = 1 << iota
	histToolUse
	histToolResult
)

const (
	histUser      uint8 = 1
	histAssistant uint8 = 2
)

type histRec struct {
	off         int64
	n           uint32
	role, flags uint8
	at          int64 // unix milliseconds
	uuid        [16]byte
}

type histIndex struct {
	dev, ino   uint64
	covered    int64
	hash       [32]byte
	generation uint64
	recs       []histRec
}

func indexDir() string                { return filepath.Join(stateRoot(), "index") }
func indexPath(session string) string { return filepath.Join(indexDir(), session+".idx") }

// ---- the file ----------------------------------------------------------------

func (x *histIndex) encode() []byte {
	b := make([]byte, histHeaderLen, histHeaderLen+histRecLen*len(x.recs))
	copy(b, histMagic)
	le := binary.LittleEndian
	le.PutUint32(b[4:], histVersion)
	le.PutUint64(b[8:], x.dev)
	le.PutUint64(b[16:], x.ino)
	le.PutUint64(b[24:], uint64(x.covered))
	copy(b[32:64], x.hash[:])
	le.PutUint64(b[64:], x.generation)
	le.PutUint64(b[72:], uint64(len(x.recs)))
	for _, r := range x.recs {
		var rec [histRecLen]byte
		le.PutUint64(rec[0:], uint64(r.off))
		le.PutUint32(rec[8:], r.n)
		rec[12], rec[13] = r.role, r.flags
		le.PutUint64(rec[14:], uint64(r.at))
		copy(rec[22:], r.uuid[:])
		b = append(b, rec[:]...)
	}
	return b
}

// decodeIndex reads an index file; an error for anything that is not one
// whole, whose records lie inside what it says it covers, in order.
func decodeIndex(b []byte) (*histIndex, error) {
	bad := errors.New("not an index")
	le := binary.LittleEndian
	if len(b) < histHeaderLen || string(b[:4]) != histMagic || le.Uint32(b[4:]) != histVersion {
		return nil, bad
	}
	x := &histIndex{dev: le.Uint64(b[8:]), ino: le.Uint64(b[16:]), covered: int64(le.Uint64(b[24:])), generation: le.Uint64(b[64:])}
	copy(x.hash[:], b[32:64])
	count := le.Uint64(b[72:])
	body := b[histHeaderLen:]
	if x.covered < 0 || count > uint64(len(body))/histRecLen || uint64(len(body)) != count*histRecLen {
		return nil, bad
	}
	x.recs = make([]histRec, count)
	var end int64
	for i := range x.recs {
		rec := body[i*histRecLen:]
		r := &x.recs[i]
		r.off, r.n = int64(le.Uint64(rec)), le.Uint32(rec[8:])
		r.role, r.flags = rec[12], rec[13]
		r.at = int64(le.Uint64(rec[14:]))
		copy(r.uuid[:], rec[22:38])
		if r.off < end || r.off > x.covered || int64(r.n) > x.covered-r.off {
			return nil, bad
		}
		end = r.off + int64(r.n)
	}
	return x, nil
}

func tailHash(f *os.File, covered int64) ([32]byte, error) {
	from := max(0, covered-histTailHash)
	b := make([]byte, covered-from)
	if _, err := f.ReadAt(b, from); err != nil {
		return [32]byte{}, err
	}
	return sha256.Sum256(b), nil
}

// covers says whether x still describes the start of the transcript f.
func (x *histIndex) covers(f *os.File, st os.FileInfo) bool {
	dev, ino := fileID(st)
	if dev != x.dev || ino != x.ino || x.covered > st.Size() {
		return false
	}
	h, err := tailHash(f, x.covered)
	return err == nil && h == x.hash
}

// extend indexes the whole lines written since covered. A line still being
// written is left for next time.
func (x *histIndex) extend(f *os.File) error {
	if _, err := f.Seek(x.covered, io.SeekStart); err != nil {
		return err
	}
	br := bufio.NewReaderSize(f, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		if err != nil {
			if err == io.EOF {
				break
			}
			return err
		}
		if r, ok := indexLine(bytes.TrimRight(line, "\r\n")); ok {
			r.off = x.covered
			x.recs = append(x.recs, r)
		}
		x.covered += int64(len(line))
	}
	h, err := tailHash(f, x.covered)
	x.hash = h
	return err
}

// indexLine is the record of a transcript line, false for one a conversation
// does not draw.
func indexLine(line []byte) (histRec, bool) {
	var l tline
	n := len(line)
	queued := bytes.Contains(line, []byte(`"queued_command"`))
	if !queued && !bytes.Contains(line, []byte(`"user"`)) && !bytes.Contains(line, []byte(`"assistant"`)) {
		return histRec{}, false
	}
	line = asSaid(line)
	if json.Unmarshal(line, &l) != nil || l.IsSidechain || l.IsMeta {
		return histRec{}, false
	}
	r := histRec{n: uint32(n)}
	switch l.Type {
	case "user":
		r.role = histUser
		if typedPrompt(&l) != "" {
			r.flags |= histTyped
		}
	case "assistant":
		r.role = histAssistant
	default:
		return histRec{}, false
	}
	if bytes.Contains(line, []byte(`"tool_`)) { // tool_use or tool_result
		uses, results := toolIDs(l.Message.Content)
		if len(uses) > 0 {
			r.flags |= histToolUse
		}
		if len(results) > 0 {
			r.flags |= histToolResult
		}
	}
	if t, err := time.Parse(time.RFC3339Nano, l.Timestamp); err == nil {
		r.at = t.UnixMilli()
	}
	r.uuid = parseUUID(l.UUID)
	return r, true
}

// asSaid is [line] as a conversation has it. What was said while a turn ran
// (a message, or a task's end) Claude Code keeps as an attachment where it was
// read, not as a user line; that one is made such a line. Another session's
// message is not the user's, and stays what it is.
func asSaid(line []byte) []byte {
	if !bytes.Contains(line, []byte(`"queued_command"`)) {
		return line
	}
	var l struct {
		Type       string `json:"type"`
		UUID       string `json:"uuid"`
		Timestamp  string `json:"timestamp"`
		Sidechain  bool   `json:"isSidechain"`
		Attachment struct {
			Type   string          `json:"type"`
			Mode   string          `json:"commandMode"`
			Meta   bool            `json:"isMeta"`
			Prompt json.RawMessage `json:"prompt"`
			Origin struct {
				Kind string `json:"kind"`
			} `json:"origin"`
		} `json:"attachment"`
	}
	if json.Unmarshal(line, &l) != nil || l.Type != "attachment" || l.Attachment.Type != "queued_command" {
		return line
	}
	a := l.Attachment
	said := a.Mode == "prompt" && !a.Meta && (a.Origin.Kind == "" || a.Origin.Kind == "human")
	if !said && a.Mode != "task-notification" || len(a.Prompt) == 0 {
		return line
	}
	out, err := json.Marshal(map[string]any{"type": "user", "uuid": l.UUID, "timestamp": l.Timestamp,
		"isSidechain": l.Sidechain, "message": map[string]any{"role": "user", "content": a.Prompt}})
	if err != nil {
		return line
	}
	return out
}

// toolIDs names the tool calls a message makes and those it answers.
func toolIDs(content json.RawMessage) (uses, results []string) {
	var blocks []struct {
		Type      string `json:"type"`
		ID        string `json:"id"`
		ToolUseID string `json:"tool_use_id"`
	}
	if len(content) == 0 || content[0] != '[' || json.Unmarshal(content, &blocks) != nil {
		return nil, nil
	}
	for _, b := range blocks {
		switch b.Type {
		case "tool_use":
			uses = append(uses, b.ID)
		case "tool_result":
			results = append(results, b.ToolUseID)
		}
	}
	return uses, results
}

func parseUUID(s string) (u [16]byte) {
	b, err := hex.DecodeString(strings.ReplaceAll(s, "-", ""))
	if err == nil && len(b) == 16 {
		copy(u[:], b)
	}
	return u
}

// loadIndex is the index on disk, nil with no good one.
func loadIndex(session string) *histIndex {
	b, err := os.ReadFile(indexPath(session))
	if err != nil {
		return nil
	}
	x, err := decodeIndex(b)
	if err != nil {
		return nil
	}
	return x
}

// indexKey returns the filename stem for the history index file (.idx/.lock).
func indexKey(ws, tab, session string) string {
	if validAnySession(session) {
		return session
	}
	if validID(ws) && validID(tab) {
		if m, err := readMeta(agentDir(ws, tab)); err == nil && validAnySession(m.SessionID) {
			return m.SessionID
		}
		return ws + "--" + tab
	}
	return ""
}

// updateIndex brings the session's index up to its conversation file
// (ledger.jsonl when present, else Claude's native transcript), building it
// again when the file is another one, was cut or rewritten, or the index is
// damaged (or when [rebuild] says so). The file is returned open, nil for a
// session with none yet.
func updateIndex(session string, rebuild bool) (*histIndex, *os.File, error) {
	return updateIndexFor("", "", session, rebuild)
}

func updateIndexFor(ws, tab, session string, rebuild bool) (*histIndex, *os.File, error) {
	key := indexKey(ws, tab, session)
	if key == "" {
		return &histIndex{}, nil, nil
	}
	path, _ := resolveConversationFile(ws, tab, session)
	if path == "" {
		return &histIndex{}, nil, nil
	}
	if err := mkPrivDirs(stateRoot(), indexDir()); err != nil {
		return nil, nil, err
	}
	// Two devices can ask at once.
	lock, _, err := lockFile(filepath.Join(indexDir(), key+".lock"), false)
	if err != nil {
		return nil, nil, err
	}
	defer lock.Close()
	// Re-resolve under lock in case ledger.jsonl was created while waiting.
	path, _ = resolveConversationFile(ws, tab, session)
	if path == "" {
		return &histIndex{}, nil, nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	st, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, nil, err
	}
	x := loadIndex(key)
	fresh := rebuild || x == nil || !x.covers(f, st)
	if fresh {
		var g [8]byte
		if _, err := rand.Read(g[:]); err != nil {
			f.Close()
			return nil, nil, err
		}
		x = &histIndex{generation: binary.LittleEndian.Uint64(g[:])}
		x.dev, x.ino = fileID(st)
	}
	was := x.covered
	if fresh || st.Size() > x.covered {
		if err := x.extend(f); err != nil {
			f.Close()
			return nil, nil, err
		}
	}
	if fresh || x.covered != was {
		if err := writeFileAtomic(indexPath(key), x.encode()); err != nil {
			f.Close()
			return nil, nil, err
		}
	}
	return x, f, nil
}

// indexReady says whether pages of the session can be had without first
// reading the whole conversation file.
func indexReady(session string) bool {
	return indexReadyFor("", "", session)
}

func indexReadyFor(ws, tab, session string) bool {
	key := indexKey(ws, tab, session)
	if key == "" {
		return false
	}
	path, _ := resolveConversationFile(ws, tab, session)
	x := loadIndex(key)
	if path == "" || x == nil {
		return false
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	st, err := f.Stat()
	return err == nil && x.covers(f, st)
}

// indexWait is how long an attach that asked for a tail waits for an index
// that is not there yet.
const indexWait = 3 * time.Second

// indexWithin is indexReady after making the index where it is not, waiting at
// most d for it; past that it is still made, for the next one. Once [leave]
// closes it waits no more and says yes where there is a conversation file:
// `history` makes the index for that device.
func indexWithin(session string, d time.Duration, leave <-chan struct{}) bool {
	return indexWithinFor("", "", session, d, leave)
}

func indexWithinFor(ws, tab, session string, d time.Duration, leave <-chan struct{}) bool {
	if indexReadyFor(ws, tab, session) {
		return true
	}
	select {
	case <-kickIndexFor(ws, tab, session):
		if indexReadyFor(ws, tab, session) {
			return true
		}
		// A newly created ledger.jsonl may have appeared right after indexing
		// finished; try one quick refresh.
		select {
		case <-kickIndexFor(ws, tab, session):
			return indexReadyFor(ws, tab, session)
		case <-leave:
			p, _ := resolveConversationFile(ws, tab, session)
			return p != ""
		case <-time.After(d):
			return false
		}
	case <-leave:
		p, _ := resolveConversationFile(ws, tab, session)
		return p != ""
	case <-time.After(d):
		return false
	}
}

var indexing sync.Map // key -> chan closed when this process has indexed it

// kickIndex brings the index up to date behind the caller's back; the channel
// closes when that is over, however it went.
func kickIndex(session string) <-chan struct{} {
	return kickIndexFor("", "", session)
}

func kickIndexFor(ws, tab, session string) <-chan struct{} {
	done := make(chan struct{})
	key := indexKey(ws, tab, session)
	if key == "" {
		close(done)
		return done
	}
	if running, busy := indexing.LoadOrStore(key, done); busy {
		return running.(chan struct{})
	}
	go func() {
		defer close(done)
		defer indexing.Delete(key)
		if _, f, err := updateIndexFor(ws, tab, session, false); err == nil && f != nil {
			f.Close()
		}
		// The words follow too, once a search has made their index.
		if _, err := os.Stat(searchPath()); err == nil {
			startIndexer()
		}
	}()
	return done
}

// ---- pages -------------------------------------------------------------------

var errStale = errors.New("index does not match the transcript")

type histSource struct {
	x     *histIndex
	f     *os.File
	cache map[int]*histEntry
}

type histEntry struct {
	out           []byte
	uses, results []string
}

// entry reads record [i], as it is sent: a line that is not the one indexed
// says the index is stale.
func (s *histSource) entry(i int) (*histEntry, error) {
	if e, ok := s.cache[i]; ok {
		return e, nil
	}
	r := s.x.recs[i]
	line := make([]byte, r.n)
	if _, err := s.f.ReadAt(line, r.off); err != nil {
		return nil, errStale
	}
	var l tline
	line = asSaid(line)
	if json.Unmarshal(line, &l) != nil || parseUUID(l.UUID) != r.uuid {
		return nil, errStale
	}
	e := &histEntry{out: leanLine(line)}
	e.uses, e.results = toolIDs(l.Message.Content)
	s.cache[i] = e
	return e, nil
}

// leanLine is a transcript line as a page carries it: without the second copy
// of a tool's result Claude Code keeps beside it, without pictures' bytes, and
// never so long that it alone fills the page. It stays one line, so a page's
// lines are its records.
func leanLine(line []byte) []byte {
	if lean, ok := withoutResultPictures(line); ok {
		line = lean
	}
	big := len(line) > transcriptMaxLine
	extra := bytes.Contains(line, []byte(`"toolUseResult"`))
	if !big && !extra {
		return line
	}
	if big {
		if lean, ok := withoutImageData(line); ok {
			line = lean
		}
	}
	var m map[string]json.RawMessage
	if json.Unmarshal(line, &m) != nil {
		return line
	}
	// What a question was answered with is only there.
	if res := m["toolUseResult"]; !bytes.Contains(res, []byte(`"answers"`)) {
		delete(m, "toolUseResult")
	}
	out, err := json.Marshal(m)
	if err != nil {
		return line
	}
	if len(out) <= transcriptMaxLine {
		return out
	}
	return emptiedLine(m)
}

// emptiedLine keeps a line's name and, of its content, only what ties a tool's
// call to its result.
func emptiedLine(m map[string]json.RawMessage) []byte {
	var msg struct {
		Role    string           `json:"role"`
		Content []map[string]any `json:"content"`
	}
	json.Unmarshal(m["message"], &msg)
	kept := []map[string]any{}
	for _, b := range msg.Content {
		if b["type"] == "tool_result" {
			kept = append(kept, map[string]any{"type": "tool_result", "tool_use_id": b["tool_use_id"],
				"is_error": b["is_error"] == true, "content": "(output too large to show)"})
		}
	}
	short := map[string]any{"message": map[string]any{"role": msg.Role, "content": kept}}
	for _, k := range []string{"type", "uuid", "timestamp"} {
		if v, ok := m[k]; ok {
			short[k] = v
		}
	}
	out, _ := json.Marshal(short)
	return out
}

// back is the start of the page that ends before [hi]: at most [limit]
// records and [histPageBytes], one at least.
func (s *histSource) back(hi, limit int) (int, error) {
	lo, size := hi, 0
	for lo > 0 && hi-lo < limit {
		e, err := s.entry(lo - 1)
		if err != nil {
			return 0, err
		}
		if lo < hi && size+len(e.out) > histPageBytes {
			break
		}
		lo, size = lo-1, size+len(e.out)
	}
	return lo, nil
}

// ahead is the end of the page that starts at [lo].
func (s *histSource) ahead(lo, limit int) (int, error) {
	hi, size := lo, 0
	for hi < len(s.x.recs) && hi-lo < limit {
		e, err := s.entry(hi)
		if err != nil {
			return 0, err
		}
		if hi > lo && size+len(e.out) > histPageBytes {
			break
		}
		hi, size = hi+1, size+len(e.out)
	}
	return hi, nil
}

// around is the page of [at] and up to [n] records on each side, nearest
// first, within the page's bytes.
func (s *histSource) around(at, n int) (int, int, error) {
	e, err := s.entry(at)
	if err != nil {
		return 0, 0, err
	}
	lo, hi, size := at, at+1, len(e.out)
	for {
		grew := false
		for _, next := range []int{lo - 1, hi} {
			if next < 0 || next >= len(s.x.recs) || next < at-n || next > at+n {
				continue
			}
			e, err := s.entry(next)
			if err != nil {
				return 0, 0, err
			}
			if size+len(e.out) > histPageBytes {
				continue
			}
			size, grew = size+len(e.out), true
			lo, hi = min(lo, next), max(hi, next+1)
		}
		if !grew {
			return lo, hi, nil
		}
	}
}

// widen moves [lo] back until every result in the page has its call in it.
func (s *histSource) widen(lo, hi int) (int, error) {
	calls, owed := map[string]bool{}, map[string]bool{}
	see := func(i int) error {
		e, err := s.entry(i)
		if err != nil {
			return err
		}
		for _, id := range e.results {
			if !calls[id] {
				owed[id] = true
			}
		}
		for _, id := range e.uses {
			calls[id] = true
			delete(owed, id)
		}
		return nil
	}
	for i := lo; i < hi; i++ {
		if err := see(i); err != nil {
			return 0, err
		}
	}
	for floor := max(0, lo-histWidenMax); len(owed) > 0 && lo > floor; {
		lo--
		if err := see(lo); err != nil {
			return 0, err
		}
	}
	return lo, nil
}

// find is the record of the message [id], the newest of that name, -1 without.
func (x *histIndex) find(id string) int {
	u := parseUUID(id)
	if u == ([16]byte{}) {
		return -1
	}
	for i := len(x.recs) - 1; i >= 0; i-- {
		if x.recs[i].uuid == u {
			return i
		}
	}
	return -1
}

func uuidString(u [16]byte) string {
	if u == ([16]byte{}) {
		return ""
	}
	h := hex.EncodeToString(u[:])
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:]
}

// writePage prints a page: its header, then its lines.
func (s *histSource) writePage(w io.Writer, lo, hi int) error {
	head := map[string]any{"at": lo, "n": hi - lo, "total": len(s.x.recs),
		"more_before": lo > 0, "more_after": hi < len(s.x.recs),
		"generation": strconv.FormatUint(s.x.generation, 16), "first": "", "last": ""}
	if hi > lo {
		head["first"], head["last"] = uuidString(s.x.recs[lo].uuid), uuidString(s.x.recs[hi-1].uuid)
	}
	lines := make([][]byte, 0, hi-lo)
	for i := lo; i < hi; i++ {
		e, err := s.entry(i)
		if err != nil {
			return err
		}
		lines = append(lines, e.out)
	}
	b, _ := json.Marshal(head)
	w.Write(append(b, '\n'))
	for _, l := range lines {
		w.Write(l)
		w.Write([]byte{'\n'})
	}
	return nil
}

type histQuery struct {
	verb, before, after, id string
	limit, around           int
}

var errNotFound = errors.New("not found")

// page answers one query of the index [s].
func (s *histSource) page(w io.Writer, q histQuery) error {
	total := len(s.x.recs)
	lo, hi := 0, 0
	var err error
	switch q.verb {
	case "open":
		hi = total
		lo, err = s.back(hi, q.limit)
	case "page":
		if q.before != "" {
			if hi = s.x.find(q.before); hi < 0 {
				return errNotFound
			}
			lo, err = s.back(hi, q.limit)
		} else {
			at := s.x.find(q.after)
			if at < 0 {
				return errNotFound
			}
			lo = at + 1
			hi, err = s.ahead(lo, q.limit)
		}
	case "jump":
		at := s.x.find(q.id)
		if at < 0 {
			return errNotFound
		}
		lo, hi, err = s.around(at, q.around)
	case "prompts":
		return s.prompts(w, q.limit)
	case "changes":
		return s.changes(w)
	}
	if err == nil {
		lo, err = s.widen(lo, hi)
	}
	if err != nil {
		return err
	}
	return s.writePage(w, lo, hi)
}

// prompts prints what the user typed in this session, oldest first, each with
// its message's name: {"prompts":[{"uuid","text"}]}.
func (s *histSource) prompts(w io.Writer, limit int) error {
	type prompt struct {
		UUID string `json:"uuid"`
		Text string `json:"text"`
	}
	out := []prompt{}
	for i := len(s.x.recs) - 1; i >= 0 && len(out) < limit; i-- {
		r := s.x.recs[i]
		if r.flags&histTyped == 0 {
			continue
		}
		line := make([]byte, r.n)
		var l tline
		if _, err := s.f.ReadAt(line, r.off); err != nil || json.Unmarshal(asSaid(line), &l) != nil || parseUUID(l.UUID) != r.uuid {
			return errStale
		}
		if p := typedPrompt(&l); p != "" && len(p) <= promptMaxBytes {
			out = append(out, prompt{uuidString(r.uuid), p})
		}
	}
	slices.Reverse(out)
	b, _ := json.Marshal(map[string]any{"prompts": out})
	w.Write(append(b, '\n'))
	return nil
}

// The calls an app's panel lists from the whole conversation: files written
// and read, and sub-agents.
var panelTools = map[string]bool{"Write": true, "Edit": true, "MultiEdit": true, "NotebookEdit": true,
	"Read": true, "NotebookRead": true, "Agent": true, "Task": true, "invoke_subagent": true}

// changes prints the calls of [panelTools] that succeeded, the newest within
// [histChanges] bytes, in order: what an app's panel lists without reading the
// conversation. A header, then lines.
func (s *histSource) changes(w io.Writer) error {
	results := map[string]bool{} // id -> failed
	var lines [][]byte
	size, truncated := 0, false
	for i := len(s.x.recs) - 1; i >= 0; i-- {
		r := s.x.recs[i]
		if r.flags&(histToolUse|histToolResult) == 0 {
			continue
		}
		line := make([]byte, r.n)
		if _, err := s.f.ReadAt(line, r.off); err != nil {
			return errStale
		}
		var l struct {
			UUID    string `json:"uuid"`
			Message struct {
				Content []map[string]any `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &l) != nil {
			continue
		}
		if parseUUID(l.UUID) != r.uuid {
			return errStale
		}
		var keep []map[string]any
		for _, b := range l.Message.Content {
			switch b["type"] {
			case "tool_result":
				id, _ := b["tool_use_id"].(string)
				results[id] = b["is_error"] == true
			case "tool_use":
				name, _ := b["name"].(string)
				id, _ := b["id"].(string)
				if failed, done := results[id]; panelTools[name] && done && !failed {
					keep = append(keep, b)
				}
			}
		}
		if len(keep) == 0 {
			continue
		}
		out, err := json.Marshal(map[string]any{"type": "assistant", "uuid": l.UUID,
			"message": map[string]any{"role": "assistant", "content": keep}})
		if err != nil {
			continue
		}
		if size += len(out); size > histChanges {
			truncated = true
			break
		}
		lines = append(lines, out)
	}
	b, _ := json.Marshal(map[string]any{"truncated": truncated})
	w.Write(append(b, '\n'))
	for i := len(lines) - 1; i >= 0; i-- {
		w.Write(lines[i])
		w.Write([]byte{'\n'})
	}
	return nil
}

// history runs one query, rebuilding once an index that turns out stale.
func history(w io.Writer, session string, q histQuery) error {
	return historyFor(w, "", "", session, q)
}

func historyFor(w io.Writer, ws, tab, session string, q histQuery) error {
	for attempt := 0; ; attempt++ {
		x, f, err := updateIndexFor(ws, tab, session, attempt > 0)
		if err != nil {
			return err
		}
		out := &bytes.Buffer{}
		err = (&histSource{x: x, f: f, cache: map[int]*histEntry{}}).page(out, q)
		if f != nil {
			f.Close()
		}
		if errors.Is(err, errStale) && attempt == 0 {
			continue
		}
		if err == nil {
			_, err = w.Write(out.Bytes())
		}
		return err
	}
}

// cmdHistory: history open|page|jump|prompts|changes [--ws W --tab T] [--session S] …
func cmdHistory(args []string) int {
	if len(args) == 0 {
		return fail(exitUsage, "history: open, page, jump, prompts or changes")
	}
	q := histQuery{verb: args[0]}
	if !slices.Contains([]string{"open", "page", "jump", "prompts", "changes"}, q.verb) {
		return fail(exitUsage, "history: unknown verb")
	}
	fs := newFlags("history")
	ws := fs.String("ws", "", "")
	tab := fs.String("tab", "", "")
	session := fs.String("session", "", "")
	tail := fs.Int("tail", 50, "")
	limit := fs.Int("limit", 50, "")
	fs.StringVar(&q.before, "before", "", "")
	fs.StringVar(&q.after, "after", "", "")
	fs.StringVar(&q.id, "id", "", "")
	fs.IntVar(&q.around, "around", 25, "")
	if err := fs.Parse(args[1:]); err != nil {
		return fail(exitUsage, "history: %v", err)
	}
	if (*ws != "" || *tab != "") && (!validID(*ws) || !validID(*tab)) {
		return fail(exitUsage, "history: --ws and --tab must match [a-z0-9-]{1,64}")
	}
	if *session != "" && !validAnySession(*session) {
		return fail(exitUsage, "history: --session is not a session id")
	}
	if *session == "" && (*ws == "" || *tab == "") {
		return fail(exitUsage, "history: --session or --ws/--tab is required")
	}
	q.limit = *limit
	switch {
	case q.verb == "open":
		q.limit = *tail
	case q.verb == "prompts" && q.limit > histPrompts:
		q.limit = histPrompts
	}
	if q.limit < 1 || q.limit > histMaxLimit || q.around < 0 || q.around > histMaxLimit {
		return fail(exitUsage, "history: a count must be 1..%d", histMaxLimit)
	}
	if q.verb == "page" && (q.before == "") == (q.after == "") {
		return fail(exitUsage, "history: page takes --before or --after")
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	if err := historyFor(w, *ws, *tab, *session, q); err != nil {
		return fail(1, "%v", err)
	}
	return 0
}

// pruneHistoryIndexes removes stale <key>.idx and <key>.lock files from
// indexDir() whose conversation is no longer referenced or no longer exists.
// Symlinks and non-index files are never followed or removed.
func pruneHistoryIndexes(tabs []searchTab, allRead bool) {
	dir := indexDir()
	st, err := os.Lstat(dir)
	if err != nil || st.Mode()&os.ModeSymlink != 0 || !st.IsDir() {
		return
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	live := make(map[string]bool, len(tabs)*2)
	for _, t := range tabs {
		if t.session != "" {
			live[t.session] = true
		}
		if validID(t.ws) && validID(t.tab) {
			live[t.ws+"--"+t.tab] = true
		}
	}
	conversationGone := func(key string) bool {
		if ws, tab, ok := strings.Cut(key, "--"); ok && validID(ws) && validID(tab) {
			if _, err := os.Stat(ledgerPath(agentDir(ws, tab))); errors.Is(err, os.ErrNotExist) {
				return true
			}
			return allRead
		}
		if allRead {
			return true
		}
		p, _ := resolveConversationFile("", "", key)
		return p == ""
	}
	var lockKeys []string
	for _, e := range entries {
		if e.Type()&os.ModeSymlink != 0 || !e.Type().IsRegular() {
			continue
		}
		name := e.Name()
		if strings.HasSuffix(name, ".idx") {
			key := strings.TrimSuffix(name, ".idx")
			if key == "" || live[key] || !conversationGone(key) {
				continue
			}
			lockPath := filepath.Join(dir, key+".lock")
			if lst, err := os.Lstat(lockPath); err == nil && lst.Mode()&os.ModeSymlink != 0 {
				continue
			}
			lk, ok, err := lockFile(lockPath, true)
			if err != nil || !ok {
				continue
			}
			_ = os.Remove(filepath.Join(dir, name))
			_ = os.Remove(agyTranscriptCachePath(key))
			_ = os.Remove(agyTranscriptCacheMetaPath(key))
			lk.Close()
			_ = os.Remove(lockPath)
		} else if strings.HasSuffix(name, ".lock") {
			lockKeys = append(lockKeys, strings.TrimSuffix(name, ".lock"))
		}
	}
	for _, key := range lockKeys {
		if key == "" || live[key] {
			continue
		}
		if _, err := os.Lstat(filepath.Join(dir, key+".idx")); err == nil {
			continue
		}
		lockPath := filepath.Join(dir, key+".lock")
		if lst, err := os.Lstat(lockPath); err != nil || lst.Mode()&os.ModeSymlink != 0 {
			continue
		}
		lk, ok, err := lockFile(lockPath, true)
		if err != nil || !ok {
			continue
		}
		lk.Close()
		_ = os.Remove(lockPath)
	}
}

// pruneHistoryIndexesNow prunes orphaned history index files if indexDir exists.
func pruneHistoryIndexesNow() {
	st, err := os.Lstat(indexDir())
	if err != nil || st.Mode()&os.ModeSymlink != 0 || !st.IsDir() {
		return
	}
	tabs, allRead := searchTabs("")
	pruneHistoryIndexes(tabs, allRead)
}
