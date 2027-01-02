package main

// The search index: the words of the conversations, so that a search need not
// read every transcript.
//
// ~/.local/state/jeansh/search/words.db (0600, on this host only) is an SQLite
// FTS5 table that keeps no text of its own: a message's place in its
// transcript is kept beside it, and the snippet is read back from there. A
// message's id begins with its time, so the newest are had without sorting.
// It is never the source of truth: old, damaged or missing, it is made again, and
// what it does not have yet a search reads from the transcripts. `_index` is
// its only writer, a process of its own at low priority, one at a time a host.

import (
	"bufio"
	"cmp"
	"database/sql"
	"errors"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"modernc.org/sqlite"
)

const (
	indexVersion = 1
	indexBatch   = 4 << 20 // bytes of transcript a commit covers, about
	indexPause   = 20 * time.Millisecond
	indexMinFree = 1 << 30  // nothing more is written with less disk left
	directMax    = 64 << 20 // a workspace's transcripts up to this are read, not asked of the index
	humpMaxRunes = 64       // a longer "word" is a blob, its parts not kept
	newestMax    = 1024     // candidates read one at a time, newest first
)

const indexSchema = `
CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE,
  dev INTEGER, ino INTEGER, covered INTEGER, hash BLOB);
CREATE TABLE IF NOT EXISTS msgs(id INTEGER PRIMARY KEY, file INTEGER NOT NULL,
  off INTEGER, len INTEGER);
CREATE INDEX IF NOT EXISTS msgs_file ON msgs(file);
CREATE TABLE IF NOT EXISTS purge(x);
CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(body, humps, content='',
  contentless_delete=1, tokenize="unicode61 remove_diacritics 2 categories 'L* M* N* Co'");
`

// candidates are the messages that may match, newest first: in the order of
// their ids, so that FTS5 gives them one at a time and a common word costs no
// more than the hits that are shown.
const candidates = `SELECT words.rowid, m.file, m.off, m.len FROM words CROSS JOIN msgs m ON m.id = words.rowid
	WHERE words MATCH ? ORDER BY words.rowid DESC`

var (
	errNoRoom       = errors.New("the disk is nearly full")
	errOtherVersion = errors.New("an index of another version")
	errNoPurge      = errors.New("no room to clear the words of what is gone")
)

func searchDir() string  { return filepath.Join(stateRoot(), "search") }
func searchPath() string { return filepath.Join(searchDir(), "words.db") }

func openSearchDB(params string) (*sql.DB, error) {
	db, err := sql.Open("sqlite", searchPath()+"?_pragma=busy_timeout(5000)"+params)
	if err == nil {
		db.SetMaxOpenConns(1)
	}
	return db, err
}

// damaged says the index itself is at fault and is to be made again: not a
// busy database, a full disk or a disk that failed.
func damaged(err error) bool {
	if errors.Is(err, errOtherVersion) || errors.Is(err, errNoPurge) {
		return true
	}
	var e *sqlite.Error
	if !errors.As(err, &e) {
		return false
	}
	switch e.Code() & 0xff {
	case 1, 11, 26: // SQLITE_ERROR (a table gone), CORRUPT, NOTADB
		return true
	}
	return false
}

// lockIndex is the writer's lock, false while another process holds it.
func lockIndex() (*os.File, bool) {
	if mkPrivDirs(stateRoot(), searchDir()) != nil {
		return nil, false
	}
	f, ok, err := lockFile(filepath.Join(searchDir(), "lock"), true)
	return f, ok && err == nil
}

// Variables for tests.
var (
	removeFile = os.Remove
	freeSpace  = freeBytes
)

// removeIndex removes the index, false when it cannot: Windows does not delete
// a file a search has open. The database goes first, so that one that stays
// stays whole.
func removeIndex() bool {
	if err := removeFile(searchPath()); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return false
	}
	for _, end := range []string{"-wal", "-shm"} {
		removeFile(searchPath() + end) // without the database they are nothing
	}
	return true
}

// indexedFile is how far into a transcript the index has read.
type indexedFile struct {
	id int64
	histIndex
}

func indexedFiles(q interface {
	Query(string, ...any) (*sql.Rows, error)
}) (map[string]indexedFile, error) {
	rows, err := q.Query(`SELECT id, path, dev, ino, covered, hash FROM files`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]indexedFile{}
	for rows.Next() {
		var f indexedFile
		var path string
		var dev, ino int64
		var hash []byte
		if err := rows.Scan(&f.id, &path, &dev, &ino, &f.covered, &hash); err != nil {
			return nil, err
		}
		f.dev, f.ino = uint64(dev), uint64(ino)
		copy(f.hash[:], hash)
		out[path] = f
	}
	return out, rows.Err()
}

// ---- writing -----------------------------------------------------------------

// cmdIndex: _index. Brings the index up to the transcripts, unless another
// process is at it.
func cmdIndex([]string) int {
	lock, ok := lockIndex()
	if !ok {
		return 0
	}
	defer lock.Close()
	lowPriority()
	if err := refreshIndex(); err != nil {
		return fail(1, "index: %v", err)
	}
	return 0
}

// refreshIndex is syncIndex, with an index that is damaged, or has words that
// cannot be cleared, made again. One that cannot be removed now, and one on a
// nearly full disk, is left as it is for the next run.
func refreshIndex() error {
	err := syncIndex()
	if damaged(err) {
		if !removeIndex() {
			return nil
		}
		err = syncIndex()
	}
	if errors.Is(err, errNoRoom) {
		return nil
	}
	return err
}

// forgotten says that an indexed conversation file is to leave the index: it is
// gone, or every workspace file was read and no tab names it. One under another
// Claude Code folder than this process's is left to whoever knows that folder.
func forgotten(path string, named map[string]bool, allRead bool) bool {
	if _, err := os.Stat(path); errors.Is(err, fs.ErrNotExist) {
		return true
	}
	if !allRead {
		return false
	}
	if strings.HasPrefix(path, agentsRoot()+string(filepath.Separator)) {
		return !named[path]
	}
	return !named[strings.TrimSuffix(filepath.Base(path), ".jsonl")] &&
		strings.HasPrefix(path, filepath.Join(claudeConfigDir(), "projects")+string(filepath.Separator))
}

func sessionsOf(tabs []searchTab) map[string]bool {
	named := map[string]bool{}
	for _, t := range tabs {
		named[t.session] = true
		if validID(t.ws) && validID(t.tab) {
			named[ledgerPath(agentDir(t.ws, t.tab))] = true
		}
	}
	return named
}

// haveRoom says that the disk has room to write more bytes of the index.
func haveRoom(more uint64) bool {
	min := uint64(indexMinFree)
	if v, err := strconv.ParseUint(os.Getenv("JEANSH_AGENT_INDEX_MIN_FREE"), 10, 64); err == nil {
		min = v // for tests
	}
	free, ok := freeSpace(searchDir())
	return ok && free >= min && free-min >= more
}

// purge leaves no byte of what was dropped. A delete only marks the words, so
// the index is written anew, the old pages zeroed (secure_delete), and the WAL
// emptied. With no room for that the whole index goes, to be made again.
func purge(db *sql.DB) error {
	var n int
	if err := db.QueryRow(`SELECT count(*) FROM purge`).Scan(&n); err != nil || n == 0 {
		return err
	}
	// Written anew, the index takes about as much disk again, in the WAL.
	var size uint64
	if st, err := os.Stat(searchPath()); err == nil {
		size = uint64(st.Size())
	}
	if !haveRoom(size) {
		return errNoPurge
	}
	if _, err := db.Exec(`INSERT INTO words(words) VALUES('optimize')`); err != nil {
		return err
	}
	var busy, frames, done int
	if err := db.QueryRow(`PRAGMA wal_checkpoint(TRUNCATE)`).Scan(&busy, &frames, &done); err != nil || busy != 0 {
		return err // still marked: the next run does it
	}
	_, err := db.Exec(`DELETE FROM purge`)
	return err
}

// syncIndex brings the index to the transcripts of the agents there are now:
// what was written since, and nothing of one that is gone.
func syncIndex() error {
	// Made here, so that it and SQLite's files beside it are the user's alone.
	made, err := os.OpenFile(searchPath(), os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	made.Close()
	db, err := openSearchDB("&_txlock=immediate&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)&_pragma=secure_delete(1)")
	if err != nil {
		return err
	}
	defer db.Close()
	var version int
	if err := db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version != indexVersion {
		if version != 0 {
			return errOtherVersion
		}
		if _, err := db.Exec(indexSchema + "PRAGMA user_version = " + strconv.Itoa(indexVersion)); err != nil {
			return err
		}
	}
	have, err := indexedFiles(db)
	if err != nil {
		return err
	}
	tabs, allRead := searchTabs("")
	paths, named := transcripts(tabs), sessionsOf(tabs)
	for path, f := range have {
		if paths[path] == nil && forgotten(path, named, allRead) {
			if err := dropFile(db, f.id); err != nil {
				return err
			}
		}
	}
	pruneHistoryIndexes(tabs, allRead)
	// Before the reading, which can take minutes, and after it: a transcript
	// that was cut or rewritten is dropped there.
	if err := purge(db); err != nil {
		return err
	}
	for path := range paths {
		f, known := have[path]
		if err = indexTranscript(db, path, f, known); err != nil {
			break
		}
	}
	return errors.Join(purge(db), err)
}

func dropFile(db *sql.DB, id int64) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, q := range []string{
		`DELETE FROM words WHERE rowid IN (SELECT id FROM msgs WHERE file = ?)`,
		`DELETE FROM msgs WHERE file = ?`,
		`DELETE FROM files WHERE id = ?`,
		`INSERT INTO purge VALUES(?)`,
	} {
		if _, err := tx.Exec(q, id); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// indexTranscript reads what a transcript has gained, a batch at a time; all
// of it again when it is another file or was cut or rewritten. The error is
// the index's: a transcript that cannot be read is left for next time.
func indexTranscript(db *sql.DB, path string, have indexedFile, known bool) error {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil
	}
	if known && !have.covers(f, st) {
		if err := dropFile(db, have.id); err != nil {
			return err
		}
		have, known = indexedFile{}, false
	}
	if known && st.Size() == have.covered {
		return nil
	}
	if _, err := f.Seek(have.covered, io.SeekStart); err != nil {
		return nil
	}
	have.dev, have.ino = fileID(st)
	br := bufio.NewReaderSize(f, 1<<20)
	for more := true; more; {
		if !haveRoom(0) {
			return errNoRoom
		}
		if more, err = indexStep(db, f, br, path, &have); err != nil {
			return err
		}
		time.Sleep(indexPause) // room for the agents' own work
	}
	return nil
}

// indexStep adds one batch in one transaction, false at the end of the whole
// lines: a line still being written is left for next time.
func indexStep(db *sql.DB, f *os.File, br *bufio.Reader, path string, have *indexedFile) (more bool, err error) {
	tx, err := db.Begin()
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	if have.id == 0 {
		res, err := tx.Exec(`INSERT INTO files(path) VALUES(?)`, path)
		if err != nil {
			return false, err
		}
		have.id, _ = res.LastInsertId()
	}
	more = true
	var buf []byte
	for read := int64(0); more && read < indexBatch; {
		var line []byte
		var n int64
		line, buf, n, err = transcriptLine(br, buf)
		if err != nil {
			more = false
			break
		}
		if l, text, ok := saidLine(line); ok {
			id, err := newID(tx, l.Timestamp)
			if err != nil {
				return false, err
			}
			if _, err := tx.Exec(`INSERT INTO msgs(id, file, off, len) VALUES(?, ?, ?, ?)`, id, have.id, have.covered, n); err != nil {
				return false, err
			}
			rs := []rune(text)
			if _, err := tx.Exec(`INSERT INTO words(rowid, body, humps) VALUES(?, ?, ?)`, id, spaced(rs), humps(rs)); err != nil {
				return false, err
			}
		}
		have.covered += n
		read += n
	}
	if have.hash, err = tailHash(f, have.covered); err != nil {
		return false, nil // cut while being read: the next run starts over
	}
	if _, err := tx.Exec(`UPDATE files SET dev = ?, ino = ?, covered = ?, hash = ? WHERE id = ?`,
		int64(have.dev), int64(have.ino), have.covered, have.hash[:], have.id); err != nil {
		return false, err
	}
	return more, tx.Commit()
}

// A message's id is its time in minutes, then its place among the others of
// that minute; one with no time is below them all. Ids that go up as a
// transcript is read cost little: FTS5 writes a segment out each time one goes
// back. It keeps the difference between them too, which finer times would make
// longer (seconds: the index a third bigger).
const idSeqBits = 12

func newID(tx *sql.Tx, timestamp string) (id int64, err error) {
	// after is the next id of [from, to), from itself when there is none.
	after := func(from, to int64) (int64, error) {
		var last int64
		err := tx.QueryRow(`SELECT id FROM msgs WHERE id >= ? AND id < ? ORDER BY id DESC LIMIT 1`, from, to).Scan(&last)
		if errors.Is(err, sql.ErrNoRows) {
			return from, nil
		}
		return last + 1, err
	}
	if at := when(timestamp); !at.IsZero() {
		first := min(at.Unix()/60, 1<<40) << idSeqBits
		if id, err = after(first, first+1<<idSeqBits); err != nil || id < first+1<<idSeqBits {
			return id, err
		}
	}
	return after(-1<<50, 0)
}

// spaced is rs as the index is to split it: the characters of its words as a
// search compares them, everything else a space, so that SQLite, whose Unicode
// is older, takes no newer emoji or symbol for a letter and splits no word. Each
// character of a script written without spaces is a word of its own.
func spaced(rs []rune) string {
	var b strings.Builder
	for _, r := range rs {
		switch {
		case accentMark(r): // findWord passes over it
		case !wordRune(r):
			b.WriteByte(' ')
		case solo(r):
			b.WriteByte(' ')
			b.WriteRune(foldRune(r))
			b.WriteByte(' ')
		default:
			b.WriteRune(foldRune(r))
		}
	}
	return b.String()
}

// runRune: a character that makes a longer word with its neighbours.
func runRune(r rune) bool { return wordRune(r) && !solo(r) }

// humps are the later parts of the camelCase words of rs, each to the end of
// its word, so that "pane" finds TerminalPaneView in the index too. They have a
// column of their own: the parts that follow one are not its neighbours there.
func humps(rs []rune) string {
	var b strings.Builder
	for i := 0; i < len(rs); {
		end := i + 1
		for runRune(rs[i]) && end < len(rs) && runRune(rs[end]) {
			end++
		}
		for j := i + 1; end-i <= humpMaxRunes && j < end; j++ {
			if wordStart(rs, j) {
				b.WriteByte(' ')
				b.WriteString(spaced(rs[j:end]))
			}
		}
		i = end
	}
	return b.String()
}

// startIndexer starts `_index` apart from whoever asks, who never waits for it.
func startIndexer() {
	self, err := os.Executable()
	if err != nil || os.Getenv("JEANSH_AGENT_INDEXER") == "off" {
		return
	}
	for _, attr := range daemonAttrs() {
		cmd := exec.Command(self, "_index")
		cmd.Dir = home() // holds no agent's folder
		cmd.SysProcAttr = attr
		if cmd.Start() == nil {
			go cmd.Wait()
			return
		}
	}
}

// ---- reading -----------------------------------------------------------------

// queryParts are the words the index holds of one word of a query, split as
// the indexed text is. One with no letter or digit (a lone mark) is none.
func queryParts(w string) []string { return strings.Fields(spaced([]rune(w))) }

// indexQuery asks the index for every message that may hold words. A word of
// several parts is one phrase, its last part alone a beginning, so that "a/b"
// does not ask for every message with an a and a b. Its first part may also be
// the later part of a camelCase word, which is in the other column. "" when
// there is nothing to ask, the index keeping only letters and digits.
func indexQuery(words []string) string {
	var terms []string
	for _, w := range words {
		parts := queryParts(w)
		if len(parts) == 0 {
			continue
		}
		// What ends in "." or "/" is a whole word before it.
		star := "*"
		if last, _ := utf8.DecodeLastRuneInString(w); !wordRune(last) {
			star = ""
		}
		phrase := func(p []string) string { return `"` + strings.Join(p, " ") + `"` + star }
		if len(parts) == 1 {
			terms = append(terms, phrase(parts))
			continue
		}
		terms = append(terms, `(body:`+phrase(parts)+` OR (humps:"`+parts[0]+`" AND body:`+phrase(parts[1:])+`))`)
	}
	return strings.Join(terms, " AND ")
}

// indexAnswer is what the index said to a search, all of it empty when the
// index is of no use.
type indexAnswer struct {
	covered map[string]int64 // how far into each transcript searched it has read
	listed  []string         // every transcript it lists
	dirty   bool             // words of what is gone are still to be cleared
}

// searchIndex adds the hits the index has for the transcripts of byPath to col:
// they answer for each as far as covered says, and the rest is to be read.
// With direct the index is not asked for hits, all being to be read: it holds
// every workspace, and walking its candidates for a small one costs more.
func searchIndex(byPath map[string][]searchTab, words []string, col *collector, direct bool) indexAnswer {
	query := indexQuery(words)
	if _, err := os.Stat(searchPath()); query == "" || err != nil {
		return indexAnswer{}
	}
	if direct {
		query = ""
	}
	found := &collector{limit: col.limit}
	answer, err := queryIndex(byPath, words, query, found)
	if err != nil {
		if damaged(err) {
			if lock, ok := lockIndex(); ok { // never under the writer
				removeIndex()
				lock.Close()
			}
		}
		return indexAnswer{}
	}
	hits, truncated := found.result()
	for _, h := range hits {
		col.add(h)
	}
	col.truncated = col.truncated || truncated
	return answer
}

// span is a candidate's line in its transcript.
type span struct {
	off int64
	n   int
}

// queryIndex asks the index what query matches, "" for no hits.
func queryIndex(byPath map[string][]searchTab, words []string, query string, col *collector) (indexAnswer, error) {
	var none indexAnswer
	db, err := openSearchDB("")
	if err != nil {
		return none, err
	}
	defer db.Close()
	tx, err := db.Begin() // one view of what is covered and what matches
	if err != nil {
		return none, err
	}
	defer tx.Rollback()
	var version int
	if err := tx.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil || version == 0 {
		return none, err // 0: being made
	}
	if version != indexVersion {
		return none, errOtherVersion
	}
	files, err := indexedFiles(tx)
	if err != nil {
		return none, err
	}
	answer := indexAnswer{covered: map[string]int64{}}
	if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM purge)`).Scan(&answer.dirty); err != nil {
		return none, err
	}
	names := map[int64]string{}
	for path, file := range files {
		answer.listed = append(answer.listed, path)
		if byPath[path] == nil {
			continue
		}
		if f, err := os.Open(path); err == nil {
			if st, err := f.Stat(); err == nil && file.covers(f, st) {
				answer.covered[path], names[file.id] = file.covered, path
			}
			f.Close()
		}
	}
	if query == "" {
		return answer, nil
	}
	rows, err := tx.Query(candidates, query)
	if err != nil {
		return none, err
	}
	defer rows.Close()
	// A candidate costs a read of its line and, if the line has the letters, a
	// look at what it says.
	pre := makePrefilter(words)
	look := func(path string, at []span, to *collector) {
		f, err := os.Open(path)
		if err != nil {
			return
		}
		defer f.Close()
		var line []byte
		for _, s := range at {
			line = slices.Grow(line[:0], s.n)[:s.n]
			if _, err := f.ReadAt(line, s.off); err == nil && pre(line) {
				for _, t := range slices.Backward(byPath[path]) {
					searchLine(line, t, words, to)
				}
			}
		}
	}
	// Newest first, so one more than the limit is all there is to read, and
	// the rest of its minute, whose ids are not in the order of its times.
	// A minute's hits are given over backwards, so that those of one time end
	// as they were written, as reading the transcript gives them.
	one := &collector{limit: 1 << 30}
	give := func() {
		for _, h := range slices.Backward(one.hits) {
			col.add(h)
		}
		one.hits = one.hits[:0]
	}
	var minute int64
	// Reading one at a time goes from file to file. When that has not filled
	// the limit, the candidates are mostly no hits: the rest are read file by
	// file, each from its start on.
	rest := map[string][]span{}
	for read, most := 0, max(newestMax, 4*col.limit); rows.Next(); {
		var row, id int64
		var s span
		if err := rows.Scan(&row, &id, &s.off, &s.n); err != nil {
			return none, err
		}
		if row>>idSeqBits != minute && len(rest) == 0 {
			if give(); col.added > col.limit {
				break
			}
			minute = row >> idSeqBits
		}
		path, ok := names[id]
		if !ok || s.n < 0 || s.n > searchMaxLine {
			continue
		}
		if read++; read > most {
			rest[path] = append(rest[path], s)
			continue
		}
		look(path, []span{s}, one)
	}
	jobs := make(chan string)
	var wg sync.WaitGroup
	for range min(runtime.NumCPU(), 8) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for path := range jobs {
				slices.SortFunc(rest[path], func(a, b span) int { return cmp.Compare(a.off, b.off) })
				look(path, rest[path], col)
			}
		}()
	}
	for path := range rest {
		jobs <- path
	}
	close(jobs)
	wg.Wait()
	// Last: what was read newest first and not given yet stands after its
	// file's rest of the same time.
	give()
	return answer, rows.Err()
}
