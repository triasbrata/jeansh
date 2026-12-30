package main

// The search index: the words of the conversations, so that a search need not
// read every transcript.
//
// ~/.local/state/jeansh/search/words.db (0600, on this host only) is an SQLite
// FTS5 table that keeps no text of its own: a message's place in its
// transcript is kept beside it, and the snippet is read back from there. It is
// never the source of truth: old, damaged or missing, it is made again, and
// what it does not have yet a search reads from the transcripts. `_index` is
// its only writer, a process of its own at low priority, one at a time a host.

import (
	"bufio"
	"database/sql"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"modernc.org/sqlite"
)

const (
	indexVersion = 1
	indexBatch   = 4 << 20 // bytes of transcript a commit covers, about
	indexPause   = 20 * time.Millisecond
	indexMinFree = 1 << 30 // nothing more is written with less disk left
	humpMaxRunes = 64      // a longer "word" is a blob, its parts not kept
)

const indexSchema = `
CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE,
  dev INTEGER, ino INTEGER, covered INTEGER, hash BLOB);
CREATE TABLE IF NOT EXISTS msgs(id INTEGER PRIMARY KEY, file INTEGER NOT NULL,
  off INTEGER, len INTEGER, at TEXT);
CREATE INDEX IF NOT EXISTS msgs_file ON msgs(file);
CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(body, content='',
  contentless_delete=1, tokenize="unicode61 remove_diacritics 2");
`

var (
	errNoRoom       = errors.New("the disk is nearly full")
	errOtherVersion = errors.New("an index of another version")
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
	if errors.Is(err, errOtherVersion) {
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

func removeIndex() {
	for _, end := range []string{"-wal", "-shm", ""} {
		os.Remove(searchPath() + end)
	}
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
	err := syncIndex()
	if damaged(err) {
		removeIndex()
		err = syncIndex()
	}
	if err != nil && !errors.Is(err, errNoRoom) {
		return fail(1, "index: %v", err)
	}
	return 0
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
	db, err := openSearchDB("&_txlock=immediate&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)")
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
	paths := transcripts(searchTabs(""))
	for path, f := range have {
		if paths[path] == nil {
			if err := dropFile(db, f.id); err != nil {
				return err
			}
		}
	}
	for path := range paths {
		f, known := have[path]
		if err := indexTranscript(db, path, f, known); err != nil {
			return err
		}
	}
	return nil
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
		min := uint64(indexMinFree)
		if v, err := strconv.ParseUint(os.Getenv("JEANSH_AGENT_INDEX_MIN_FREE"), 10, 64); err == nil {
			min = v // for tests
		}
		if free, ok := freeBytes(searchDir()); !ok || free < min {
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
	for read := 0; more && read < indexBatch; {
		line, err := br.ReadBytes('\n')
		if err != nil {
			more = false
			break
		}
		if l, text, ok := saidLine(line); ok {
			res, err := tx.Exec(`INSERT INTO msgs(file, off, len, at) VALUES(?, ?, ?, ?)`, have.id, have.covered, len(line), l.Timestamp)
			if err != nil {
				return false, err
			}
			id, _ := res.LastInsertId()
			if _, err := tx.Exec(`INSERT INTO words(rowid, body) VALUES(?, ?)`, id, text+humps([]rune(text))); err != nil {
				return false, err
			}
		}
		have.covered += int64(len(line))
		read += len(line)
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

// humps are the later parts of the camelCase words of rs, each to the end of
// its word, so that "pane" finds TerminalPaneView in the index too.
func humps(rs []rune) string {
	var b strings.Builder
	for i := 0; i < len(rs); {
		end := i + 1
		for wordRune(rs[i]) && end < len(rs) && wordRune(rs[end]) {
			end++
		}
		for j := i + 1; end-i <= humpMaxRunes && j < end; j++ {
			if wordStart(rs, j) {
				b.WriteByte(' ')
				b.WriteString(string(rs[j:end]))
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

// indexQuery asks the index for every message that may hold words: each run of
// letters and digits as a beginning. "" when there is none, the index keeping
// nothing else.
func indexQuery(words []string) string {
	var terms []string
	for _, w := range words {
		for _, t := range strings.FieldsFunc(w, func(r rune) bool { return !wordRune(r) }) {
			terms = append(terms, `"`+t+`"*`)
		}
	}
	return strings.Join(terms, " ")
}

// searchIndex adds the hits the index has for the transcripts of byPath to col
// and says how far into each it answered for: the rest is to be read. Nil, and
// nothing added, when the index is of no use.
func searchIndex(byPath map[string][]searchTab, words []string, col *collector) map[string]int64 {
	query := indexQuery(words)
	if _, err := os.Stat(searchPath()); query == "" || err != nil {
		return nil
	}
	found := &collector{limit: col.limit}
	from, err := queryIndex(byPath, words, query, found)
	if err != nil {
		if damaged(err) {
			if lock, ok := lockIndex(); ok { // never under the writer
				removeIndex()
				lock.Close()
			}
		}
		return nil
	}
	hits, truncated := found.result()
	for _, h := range hits {
		col.add(h)
	}
	col.truncated = col.truncated || truncated
	return from
}

func queryIndex(byPath map[string][]searchTab, words []string, query string, col *collector) (map[string]int64, error) {
	db, err := openSearchDB("")
	if err != nil {
		return nil, err
	}
	defer db.Close()
	tx, err := db.Begin() // one view of what is covered and what matches
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	var version int
	if err := tx.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil || version == 0 {
		return nil, err // 0: being made
	}
	if version != indexVersion {
		return nil, errOtherVersion
	}
	files, err := indexedFiles(tx)
	if err != nil {
		return nil, err
	}
	from, names := map[string]int64{}, map[int64]string{}
	for path, file := range files {
		if byPath[path] == nil {
			continue
		}
		if f, err := os.Open(path); err == nil {
			if st, err := f.Stat(); err == nil && file.covers(f, st) {
				from[path], names[file.id] = file.covered, path
			}
			f.Close()
		}
	}
	rows, err := tx.Query(`SELECT m.file, m.off, m.len FROM words JOIN msgs m ON m.id = words.rowid
		WHERE words MATCH ? ORDER BY m.at DESC`, query)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	// Newest first, so one more than the limit is all there is to read.
	for col.added <= col.limit && rows.Next() {
		var id, off int64
		var n int
		if err := rows.Scan(&id, &off, &n); err != nil {
			return nil, err
		}
		path, ok := names[id]
		if !ok || n < 0 || n > searchMaxLine {
			continue
		}
		f, err := os.Open(path)
		if err != nil {
			continue
		}
		line := make([]byte, n)
		_, err = f.ReadAt(line, off)
		f.Close()
		if err == nil {
			for _, t := range byPath[path] {
				searchLine(line, t, words, col)
			}
		}
	}
	return from, rows.Err()
}
