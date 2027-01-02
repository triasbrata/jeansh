package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf16"
)

const (
	searchDefaultLimit = 50
	searchSnippetRunes = 160
	searchMaxMatches   = 24
)

// A transcript line longer than this is skipped (a variable for tests).
var searchMaxLine = 64 << 20

// searchTab is one agent tab with a session, with the names a hit carries.
type searchTab struct {
	ws, wsName     string
	project, pName string
	pPath          string
	tab, tabName   string
	session, model string
	updated        string
}

type searchHit struct {
	Ws          string    `json:"ws"`
	WsName      string    `json:"ws_name"`
	Project     string    `json:"project"`
	ProjectName string    `json:"project_name"`
	Tab         string    `json:"tab"`
	TabName     string    `json:"tab_name"`
	Session     string    `json:"session"`
	Model       string    `json:"model"`
	Path        string    `json:"path"`
	UUID        string    `json:"uuid"`
	Role        string    `json:"role"`
	Time        string    `json:"time"`
	Snippet     string    `json:"snippet"`
	Match       [][2]int  `json:"match"`
	at          time.Time // Time as it is ordered
}

// cmdSearch: search [--ws W] [--limit N] [--] <query>. Prints one JSON line per
// hit, newest first, then {"done":true,"scanned":n,"indexed":n,"truncated":bool}.
// What the index has is asked of it, the rest is read from the transcripts.
func cmdSearch(args []string) int {
	fs := newFlags("search")
	wsFilter := fs.String("ws", "", "")
	limit := fs.Int("limit", searchDefaultLimit, "")
	if err := fs.Parse(args); err != nil {
		return fail(exitUsage, "search: %v", err)
	}
	if *wsFilter != "" && !validID(*wsFilter) {
		return fail(exitUsage, "search: --ws must match [a-z0-9-]{1,64}")
	}
	if *limit < 1 || *limit > 1000 {
		return fail(exitUsage, "search: --limit must be 1..1000")
	}
	words := strings.Fields(foldString(strings.Join(fs.Args(), " ")))
	if len(words) == 0 {
		return fail(exitUsage, "search: a query is required")
	}

	tabs, allRead := searchTabs(*wsFilter)
	col := &collector{limit: *limit}
	var scanned int
	var smu sync.Mutex

	// metadata hits first: they need no transcript
	for _, t := range tabs {
		if h, ok := metaHit(t, words); ok {
			col.add(h)
		}
	}
	byPath := transcripts(tabs)
	direct := *wsFilter != "" && sizeOf(byPath) <= directMax
	index := searchIndex(byPath, words, col, direct)
	from := index.covered // where to read each transcript from
	if direct {
		from = nil
	}
	var indexed int
	// The index is behind when it has words still to be cleared, or lists what
	// is to leave it, judged by every workspace and not the one searched.
	behind := index.dirty
	if len(index.listed) > 0 {
		every := tabs
		if *wsFilter != "" {
			every, allRead = searchTabs("")
		}
		named := sessionsOf(every)
		behind = behind || slices.ContainsFunc(index.listed, func(p string) bool {
			return byPath[p] == nil && forgotten(p, named, allRead)
		})
	}
	jobs := make(chan string)
	var wg sync.WaitGroup
	for i := 0; i < runtime.NumCPU() && i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for p := range jobs {
				for _, t := range byPath[p] {
					if scanTranscript(p, from[p], t, words, col) {
						smu.Lock()
						scanned++
						smu.Unlock()
					}
				}
			}
		}()
	}
	var answered int // tabs the index had all of: nothing of theirs to read
	for p, ts := range byPath {
		if from[p] > 0 {
			indexed += len(ts)
		}
		if st, err := os.Stat(p); err == nil {
			if from[p] > 0 && st.Size() == from[p] {
				answered += len(ts)
				continue
			}
			behind = behind || index.covered[p] < st.Size()
		}
		jobs <- p
	}
	close(jobs)
	wg.Wait()
	scanned += answered

	hits, truncated := col.result()
	w := bufio.NewWriter(os.Stdout)
	enc := json.NewEncoder(w)
	for _, h := range hits {
		enc.Encode(h)
	}
	enc.Encode(map[string]any{"done": true, "scanned": scanned, "indexed": indexed, "truncated": truncated})
	w.Flush()
	if behind {
		startIndexer() // for the next search; this one has read what it missed
	}
	return 0
}

// sizeOf is the bytes of the transcripts of byPath.
func sizeOf(byPath map[string][]searchTab) (n int64) {
	for p := range byPath {
		if st, err := os.Stat(p); err == nil {
			n += st.Size()
		}
	}
	return n
}

// searchTabs lists every tab with a session in the workspace files, and says
// whether all of those could be read: if not, more may be named than it lists.
func searchTabs(only string) (out []searchTab, allRead bool) {
	entries, err := os.ReadDir(wsRoot())
	allRead = err == nil || errors.Is(err, fs.ErrNotExist)
	for _, e := range entries {
		n := e.Name()
		if e.IsDir() || filepath.Ext(n) != ".json" || !validID(n[:len(n)-5]) {
			continue
		}
		if only != "" && n[:len(n)-5] != only {
			continue
		}
		b, err := readFileRetry(filepath.Join(wsRoot(), n))
		if err != nil {
			allRead = allRead && errors.Is(err, fs.ErrNotExist) // removed just now
			continue
		}
		var d wsDoc
		up, ok := upgradeStored(b)
		if !ok || json.Unmarshal(up, &d) != nil {
			allRead = false
			continue
		}
		for _, p := range d.Projects {
			for _, t := range p.Tabs {
				if t.Session == nil || !validAnySession(*t.Session) {
					continue
				}
				model := ""
				if t.Model != nil {
					model = *t.Model
				}
				out = append(out, searchTab{ws: d.ID, wsName: d.Name, project: p.ID, pName: p.Name,
					pPath: p.Path, tab: t.ID, tabName: t.Name, session: *t.Session, model: model, updated: d.Updated})
			}
		}
	}
	return out, allRead
}

func claudeConfigDir() string {
	if d := os.Getenv("CLAUDE_CONFIG_DIR"); d != "" {
		return d
	}
	return filepath.Join(home(), ".claude")
}

// findTranscript locates the canonical conversation file for t: first the tab's
// ledger.jsonl when present and non-empty, then any ledger owned by t.session,
// falling back to Claude Code's ~/.claude/projects/*/<session>.jsonl for legacy
// Claude-only tabs without a ledger yet.
func findTranscript(t searchTab) string {
	if lp := resolveLedgerPath(t.ws, t.tab, t.session); lp != "" {
		return lp
	}
	if !validSession(t.session) {
		return ""
	}
	root := filepath.Join(claudeConfigDir(), "projects")
	cwd := t.pPath
	if cwd == "~" {
		cwd = home()
	} else if strings.HasPrefix(cwd, "~/") {
		cwd = filepath.Join(home(), cwd[2:])
	}
	enc := strings.Map(func(r rune) rune {
		if r < 128 && (unicode.IsLetter(r) || unicode.IsDigit(r)) {
			return r
		}
		return '-'
	}, cwd)
	for _, c := range []string{enc, strings.TrimRight(enc, "-")} {
		p := filepath.Join(root, c, t.session+".jsonl")
		if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() {
			return p
		}
	}
	m, _ := filepath.Glob(filepath.Join(root, "*", t.session+".jsonl"))
	for _, p := range m {
		if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() {
			return p
		}
	}
	return ""
}

// transcripts is the tabs by the transcript each one's conversation is in; a
// tab with none is left out.
func transcripts(tabs []searchTab) map[string][]searchTab {
	out := map[string][]searchTab{}
	for _, t := range tabs {
		if p := findTranscript(t); p != "" {
			out[p] = append(out[p], t)
		}
	}
	return out
}

// ---- matching ---------------------------------------------------------------

// unaccented is the plain letter of an accented Latin one.
var unaccented = func() map[rune]rune {
	m := map[rune]rune{}
	for _, s := range []string{"aàáâãäåāăą", "cçćĉċč", "dď", "eèéêëēĕėęě", "gĝğġģ", "hĥ", "iìíîïĩīĭį", "jĵ", "kķ",
		"lĺļľ", "nñńņň", "oòóôõöōŏő", "rŕŗř", "sśŝşš", "tţť", "uùúûüũūŭůűų", "wŵ", "yýÿŷ", "zźżž"} {
		rs := []rune(s)
		for _, r := range rs[1:] {
			m[r] = rs[0]
		}
	}
	return m
}()

// foldRune is r as a search compares it: in lower case, without its accent.
func foldRune(r rune) rune {
	r = unicode.ToLower(r)
	if b, ok := unaccented[r]; ok {
		return b
	}
	return r
}

// accentMark: an accent written as a character of its own, after its letter.
func accentMark(r rune) bool { return r >= 0x300 && r <= 0x36f }

func foldString(s string) string {
	return strings.Map(func(r rune) rune {
		if accentMark(r) {
			return -1
		}
		return foldRune(r)
	}, s)
}

func foldRunes(rs []rune) []rune {
	f := make([]rune, len(rs))
	for i, r := range rs {
		f[i] = foldRune(r)
	}
	return f
}

// metaHit: every word begins something in the names, model or folder of the tab.
func metaHit(t searchTab, words []string) (searchHit, bool) {
	hay := []rune(strings.Join([]string{t.wsName, t.pName, t.tabName, t.model, t.pPath}, "\n"))
	folded := foldRunes(hay)
	for _, w := range words {
		if i, _ := findWord(hay, folded, []rune(w), 0); i < 0 {
			return searchHit{}, false
		}
	}
	snippet := t.wsName + " › " + t.pName + " › " + t.tabName
	rs := collapse([]rune(snippet))
	h := t.base()
	h.Role, h.UUID, h.Time = "meta", "", t.updated
	h.Snippet = string(rs)
	h.Match = matchRanges(rs, foldRunes(rs), words, 0, len(rs))
	if h.Match == nil {
		h.Match = [][2]int{}
	}
	return h, true
}

func (t searchTab) base() searchHit {
	return searchHit{Ws: t.ws, WsName: t.wsName, Project: t.project, ProjectName: t.pName,
		Tab: t.tab, TabName: t.tabName, Session: t.session, Model: t.model, Path: t.pPath}
}

// collapse turns every run of whitespace into one space and trims the ends.
func collapse(rs []rune) []rune {
	out := make([]rune, 0, len(rs))
	space := true
	for _, r := range rs {
		if unicode.IsSpace(r) {
			if !space {
				out = append(out, ' ')
			}
			space = true
			continue
		}
		out = append(out, r)
		space = false
	}
	if n := len(out); n > 0 && out[n-1] == ' ' {
		out = out[:n-1]
	}
	return out
}

// wordRune: a character of a word, as the index splits text into words.
func wordRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsNumber(r) || unicode.IsMark(r) || unicode.Is(unicode.Co, r)
}

// solo: a character of a script written without spaces (Chinese, Japanese,
// Thai and their like), each taken as a word of its own, or a search would
// find such text only from the start of a run.
func solo(r rune) bool {
	if r < 0x0e00 {
		return false
	}
	// With the marks of long and voiced kana, which Unicode gives no script.
	return r == 0x30fc || r == 0xff70 || r == 0xff9e || r == 0xff9f ||
		unicode.In(r, unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Thai, unicode.Lao, unicode.Khmer, unicode.Myanmar)
}

// wordStart: a word, or a part of a camelCase one, begins at rs[i].
func wordStart(rs []rune, i int) bool {
	if i == 0 || !wordRune(rs[i-1]) || solo(rs[i-1]) || solo(rs[i]) {
		return true
	}
	// paneView at V, XMLParser at P
	return unicode.IsUpper(rs[i]) && (!unicode.IsUpper(rs[i-1]) || i+1 < len(rs) && unicode.IsLower(rs[i+1]))
}

// findWord finds the first place from 'from' where needle (already folded)
// begins a word of rs, whose folded form is folded: [start,end), or -1. A
// needle that begins with no letter or digit is found anywhere.
func findWord(rs, folded, needle []rune, from int) (int, int) {
	anywhere := !wordRune(needle[0])
	for i := from; i < len(folded); i++ {
		if folded[i] != needle[0] || !anywhere && !wordStart(rs, i) {
			continue
		}
		j, k := 1, i+1
		for ; j < len(needle) && k < len(folded); k++ {
			if accentMark(folded[k]) {
				continue
			}
			if folded[k] != needle[j] {
				break
			}
			j++
		}
		if j == len(needle) {
			for k < len(folded) && accentMark(folded[k]) {
				k++
			}
			return i, k
		}
	}
	return -1, -1
}

// matchRanges returns every occurrence of every word inside rs[lo:hi], as
// [start,end) offsets in UTF-16 code units relative to lo.
func matchRanges(rs, folded []rune, words []string, lo, hi int) [][2]int {
	// prefix[i] = UTF-16 units before rune i (relative to lo)
	units := func(i int) int {
		n := 0
		for _, r := range rs[lo:i] {
			n += len(utf16.Encode([]rune{r}))
		}
		return n
	}
	var out [][2]int
	for _, w := range words {
		wr := []rune(w)
		for from := lo; len(out) < searchMaxMatches; {
			i, j := findWord(rs[:hi], folded[:hi], wr, from)
			if i < 0 {
				break
			}
			out = append(out, [2]int{units(i), units(j)})
			from = j
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i][0] < out[j][0] })
	return out
}

// ---- transcript scan ----------------------------------------------------------

type tline struct {
	Type             string `json:"type"`
	UUID             string `json:"uuid"`
	Timestamp        string `json:"timestamp"`
	IsMeta           bool   `json:"isMeta"`
	IsSidechain      bool   `json:"isSidechain"`
	IsCompactSummary bool   `json:"isCompactSummary"`
	IsAPIError       bool   `json:"isApiErrorMessage"`
	Origin           struct {
		Kind string `json:"kind"`
	} `json:"origin"`
	Message struct {
		Role    string          `json:"role"`
		Model   string          `json:"model"`
		Content json.RawMessage `json:"content"`
	} `json:"message"`
}

// What Claude Code and the app write as a user's text. Their tags all have a -
// or a _ in the name (<task-notification>, <bash-stdout>,
// <jeansh-to-sub-agent …>); the HTML somebody pasted does not.
var (
	injectedTag = regexp.MustCompile(`^<[a-z]+([-_][a-z]+)+[\s/>]`)
	injected    = []string{"Caveat: The messages below were generated by the user while running local commands",
		"[Request interrupted by user", "Another Claude session sent a message:\n<"}
)

func isInjected(s string) bool {
	s = strings.TrimLeft(s, " \t\r\n")
	if injectedTag.MatchString(s) {
		return true
	}
	for _, p := range injected {
		if strings.HasPrefix(s, p) {
			return true
		}
	}
	return false
}

// messageText is the conversation text of a line: a user's own words or an
// assistant's text blocks, never tool results, tool calls or thinking.
func messageText(l *tline) (string, bool) {
	// Claude Code's own "answers", as for a failed request, are not the agent's.
	if l.IsMeta || l.IsSidechain || l.IsCompactSummary || l.IsAPIError || l.Message.Model == "<synthetic>" {
		return "", false
	}
	if l.Type != "user" && l.Type != "assistant" {
		return "", false
	}
	if k := l.Origin.Kind; l.Type == "user" && k != "" && k != "human" {
		return "", false
	}
	c := bytes.TrimSpace(l.Message.Content)
	if len(c) == 0 {
		return "", false
	}
	if c[0] == '"' {
		var s string
		if json.Unmarshal(c, &s) != nil || (l.Type == "user" && (isInjected(s) || relaySaid(s))) {
			return "", false
		}
		return s, s != ""
	}
	var blocks []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(c, &blocks) != nil {
		return "", false
	}
	var parts []string
	for _, b := range blocks {
		if b.Type != "text" || b.Text == "" {
			continue
		}
		if l.Type == "user" && isInjected(b.Text) {
			continue
		}
		parts = append(parts, b.Text)
	}
	text := strings.Join(parts, "\n")
	if len(parts) == 0 || l.Type == "user" && relaySaid(text) {
		return "", false
	}
	return text, true
}

// prefilter is a cheap test on the raw line: can it hold the first word?
// ASCII-only words are searched case-insensitively without allocating; words
// that JSON might escape, or non-ASCII ones, skip the filter.
func makePrefilter(words []string) func([]byte) bool {
	pick := ""
	for _, w := range words {
		ok := w != ""
		for i := 0; i < len(w); i++ {
			c := w[i]
			if c >= 0x80 || c == '"' || c == '\\' || c < 0x20 {
				ok = false
				break
			}
		}
		if ok && len(w) > len(pick) {
			pick = w
		}
	}
	if pick == "" {
		return func(line []byte) bool { return true }
	}
	lo := []byte(pick)
	up := bytes.ToUpper(lo)
	return func(line []byte) bool {
		// The first bytes of an accented letter or an accent: "cafe" is in
		// "Café" without being in its bytes.
		for _, c := range []byte{0xc3, 0xc4, 0xc5, 0xcc, 0xcd} {
			if bytes.IndexByte(line, c) >= 0 {
				return true
			}
		}
		for i := 0; i+len(lo) <= len(line); {
			j := indexByte2(line[i:], lo[0], up[0])
			if j < 0 {
				return false
			}
			i += j
			if i+len(lo) > len(line) {
				return false
			}
			k := 1
			for k < len(lo) && (line[i+k] == lo[k] || line[i+k] == up[k]) {
				k++
			}
			if k == len(lo) {
				return true
			}
			i++
		}
		return false
	}
}

func indexByte2(b []byte, c1, c2 byte) int {
	if c1 == c2 {
		return bytes.IndexByte(b, c1)
	}
	i := bytes.IndexByte(b, c1)
	if i < 0 {
		return bytes.IndexByte(b, c2)
	}
	if j := bytes.IndexByte(b[:i], c2); j >= 0 {
		return j
	}
	return i
}

var (
	typeUser      = []byte(`"type":"user"`)
	typeAssistant = []byte(`"type":"assistant"`)
)

// scanTranscript streams one transcript from byte 'from', a line's start, and
// adds its hits; false if unreadable.
func scanTranscript(path string, from int64, t searchTab, words []string, col *collector) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	if _, err := f.Seek(from, io.SeekStart); err != nil {
		return false
	}
	pre := makePrefilter(words)
	br := bufio.NewReaderSize(f, 1<<20)
	var buf, line []byte
	for {
		line, buf, _, err = transcriptLine(br, buf)
		if len(line) > 0 && pre(line) {
			searchLine(line, t, words, col)
		}
		if err != nil {
			return true
		}
	}
}

// transcriptLine is br's next line with its newline, built in buf when it is longer
// than br's own, and n its bytes; err is nil when the line is whole. A line
// over searchMaxLine is read through and not kept: nil, n counting it all.
func transcriptLine(br *bufio.Reader, buf []byte) (line, grown []byte, n int64, err error) {
	line, err = br.ReadSlice('\n')
	n = int64(len(line))
	if err != bufio.ErrBufferFull {
		return line, buf, n, err
	}
	buf = append(buf[:0], line...)
	for err == bufio.ErrBufferFull {
		line, err = br.ReadSlice('\n')
		n += int64(len(line))
		if len(buf) <= searchMaxLine {
			buf = append(buf, line...)
		}
	}
	if len(buf) > searchMaxLine {
		return nil, buf, n, err
	}
	return buf, buf, n, err
}

// saidLine is a transcript line that holds something said, and what it says.
func saidLine(line []byte) (l tline, text string, ok bool) {
	if len(line) > searchMaxLine || !(bytes.Contains(line, typeUser) || bytes.Contains(line, typeAssistant)) ||
		json.Unmarshal(line, &l) != nil {
		return l, "", false
	}
	text, ok = messageText(&l)
	return l, text, ok
}

func searchLine(line []byte, t searchTab, words []string, col *collector) {
	l, text, ok := saidLine(line)
	if !ok {
		return
	}
	rs := collapse([]rune(text))
	folded := foldRunes(rs)
	first := -1
	for i, w := range words {
		p, _ := findWord(rs, folded, []rune(w), 0)
		if p < 0 {
			return
		}
		if i == 0 {
			first = p
		}
	}
	lo := first - 50
	if lo < 0 {
		lo = 0
	}
	hi := lo + searchSnippetRunes
	if hi > len(rs) {
		hi = len(rs)
		if lo = hi - searchSnippetRunes; lo < 0 {
			lo = 0
		}
	}
	h := t.base()
	h.UUID, h.Role, h.Time = l.UUID, l.Type, l.Timestamp
	h.Snippet = string(rs[lo:hi])
	h.Match = matchRanges(rs, folded, words, lo, hi)
	if h.Match == nil {
		h.Match = [][2]int{}
	}
	col.add(h)
}

// when is a message's time as the hits are ordered and the index's ids made:
// zero, older than every other, when it cannot be read or is from before 1970.
func when(timestamp string) time.Time {
	if at, err := time.Parse(time.RFC3339Nano, timestamp); err == nil && at.Unix() > 0 {
		return at
	}
	return time.Time{}
}

// collector keeps the newest hits, up to the limit, and knows if it dropped any.
type collector struct {
	mu        sync.Mutex
	limit     int
	hits      []searchHit
	truncated bool
	added     int // hits ever added
}

func (c *collector) add(h searchHit) {
	c.mu.Lock()
	defer c.mu.Unlock()
	h.at = when(h.Time)
	c.hits = append(c.hits, h)
	c.added++
	if len(c.hits) >= 4*c.limit+16 {
		c.trimLocked()
	}
}

func (c *collector) trimLocked() {
	sort.SliceStable(c.hits, func(i, j int) bool { return c.hits[i].at.After(c.hits[j].at) })
	if len(c.hits) > c.limit {
		c.hits = c.hits[:c.limit]
		c.truncated = true
	}
}

func (c *collector) result() ([]searchHit, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.trimLocked()
	return c.hits, c.truncated
}
