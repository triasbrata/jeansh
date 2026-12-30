package main

import (
	"bufio"
	"bytes"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func (r *rig) index() {
	r.t.Helper()
	if out, code := r.run(nil, "_index"); code != 0 {
		r.t.Fatalf("_index: %d %s", code, out)
	}
}

func (r *rig) indexPath() string {
	return filepath.Join(filepath.Dir(r.agentsRoot()), "search", "words.db")
}

// found is the uuids a query gives, sorted, meta hits left out, and the done line.
func (r *rig) found(query ...string) ([]string, sHit) {
	r.t.Helper()
	hits, done := r.search(append([]string{"--"}, query...)...)
	var out []string
	for _, h := range hits {
		if h.Role != "meta" {
			out = append(out, h.UUID)
		}
	}
	slices.Sort(out)
	return out, done
}

// The same queries, read from the transcripts and then asked of the index.
func TestSearchWordBeginnings(t *testing.T) {
	r := searchRig(t)
	at := func(i int) string { return fmt.Sprintf("2026-12-07T10:00:%02d.000Z", i) }
	r.transcript("-srv-billing", sidA,
		tl("user", "code", at(1), "open lib/src/ui/terminal_pane.dart and TerminalPaneView, XMLParser too", ""),
		tl("assistant", "indo", at(2), blocks(text("Sudah saya perbaiki pencariannya di Café, lihat Crème brûlée")), ""),
		tl("user", "nfd", at(3), "a resume\u0301 written apart", ""),
		tl("user", "camel", at(4), "see paneView.dart:12, getA/b and e.g. 1.2.3 of it", ""),
		tl("user", "apart", at(5), "a quick brown bear, each great gift, 1 or 2 or 3", ""),
		tl("user", "zh", at(6), "修复搜索索引bug在这里", ""),
		tl("user", "ja", at(7), "検索が遅い。コーヒーを飲む", ""),
		tl("user", "th", at(8), "หน้าต่างค้นหา ไม่ทำงาน", ""),
		// Symbols and capitals newer than SQLite's Unicode, and a rare accent.
		tl("user", "new", at(9), "🤖invent0 and 10🤖left0, 🟢ready", ""),
		tl("user", "caps", at(10), "ᲐᲑᲒ and getᎠᎡ of it, o\u0350dd", ""),
		// A vowel that was a mark and is a letter now, and a mark newer still.
		tl("user", "marks", at(11), "ᦂ ᦰ then ກ\u0ebaຂ", ""),
	)
	cases := map[string][]string{
		"pane":              {"camel", "code"}, // a part of camelCase and of a path
		"view":              {"camel", "code"},
		"paneview":          {"camel", "code"},
		"parser":            {"code"},
		"term src":          {"code"}, // beginnings, in any order
		"terminal_pane.da":  {"code"},
		"lib/src":           {"code"},
		"ane":               nil, // not the middle of a word
		"erminal":           nil,
		"cafe creme BRULEE": {"indo"},
		"CAFÉ":              {"indo"},
		"pencari perbaiki":  {"indo"},
		"carian":            nil,
		// A word of several parts, one of them the later part of camelCase.
		"view.dart":   {"camel"},
		"view.dart:1": {"camel"},
		"a/b":         {"camel"},
		"e.g.":        {"camel"},
		"1.2.3":       {"camel"},
		// Scripts written without spaces: from anywhere in a run.
		"搜索":                           {"zh"},
		"bug":                          {"zh"},
		"这里":                           {"zh"},
		"索引bug在":                       {"zh"},
		"索搜":                           nil,
		"遅い":                           {"ja"},
		"ヒー":                           {"ja"},
		"ー":                            {"ja"},
		"ค้นหา":                        {"th"},
		"ทำงาน":                        {"th"},
		"invent0":                      {"new"},
		"left0":                        {"new"},
		"ready":                        {"new"},
		"აბგ":                          {"caps"}, // the small letters of ᲐᲑᲒ
		"ꭰꭱ":                           {"caps"},
		"odd":                          {"caps"},
		"ᦰ":                            {"marks"},
		"ກ\u0ebaຂ":                     {"marks"},
		"resume apart":                 {"nfd"},
		"résumé":                       {"nfd"},
		"...":                          nil, // nothing the index keeps: read
		"terminal_pane brulee":         nil, // two messages
		"parser lib/src/ui/nothing_at": nil,
	}
	check := func(indexed bool) map[string][]sHit {
		all := map[string][]sHit{}
		for q, want := range cases {
			got, done := r.found(strings.Fields(q)...)
			if !slices.Equal(got, want) {
				t.Errorf("indexed %v, %q: %v, want %v", indexed, q, got, want)
			}
			if used := done.Indexed > 0; used != (indexed && q != "...") {
				t.Errorf("indexed %v, %q: the done line says %+v", indexed, q, done)
			}
			all[q], _ = r.search("--", q)
		}
		return all
	}
	read := check(false)
	r.index()
	if asked := check(true); !reflect.DeepEqual(read, asked) {
		t.Errorf("the index answers otherwise:\n read %+v\n asked %+v", read, asked)
	}
	hits, _ := r.search("cafe")
	if len(hits) != 1 || len(hits[0].Match) != 1 {
		t.Fatalf("cafe: %+v", hits)
	}
	if m, u := hits[0].Match[0], []rune(hits[0].Snippet); string(u[m[0]:m[1]]) != "Café" {
		t.Errorf("match %v in %q", m, hits[0].Snippet)
	}
	// Private: this user's alone.
	if runtime.GOOS != "windows" {
		for p, mode := range map[string]os.FileMode{r.indexPath(): 0o600, filepath.Dir(r.indexPath()): 0o700} {
			if st, err := os.Stat(p); err != nil || st.Mode().Perm() != mode {
				t.Errorf("%s: %v %v, want %v", p, st.Mode().Perm(), err, mode)
			}
		}
	}
}

func TestSearchNothingClaudeCodeWrote(t *testing.T) {
	r := searchRig(t)
	at := "2026-12-07T10:00:00.000Z"
	r.transcript("-srv-billing", sidA,
		tl("user", "note", at, "<task-notification>\n<task-id>zebra</task-id> <tool-use-id>x</tool-use-id>", ""),
		tl("user", "out", at, "<bash-stdout>zebra</bash-stdout>", ""),
		tl("user", "stop", at, blocks(text("[Request interrupted by user] zebra")), ""),
		tl("user", "peer", at, "Another Claude session sent a message:\n<agent-message from=\"a\">zebra", ""),
		tl("user", "origin", at, "zebra ended", `"origin":{"kind":"task-notification"},`),
		tl("assistant", "api", at, blocks(text("API Error: zebra")), `"isApiErrorMessage":true,`),
		strings.Replace(tl("assistant", "synth", at, blocks(text("zebra")), ""), `"role":"assistant"`, `"role":"assistant","model":"<synthetic>"`, 1),
		tl("user", "html", at, "<div>zebra</div> why is this off?", ""),
		tl("user", "typed", at, "a zebra of my own", `"origin":{"kind":"human"},`),
	)
	for _, indexed := range []bool{false, true} {
		if got, _ := r.found("zebra"); !slices.Equal(got, []string{"html", "typed"}) {
			t.Errorf("indexed %v: %v", indexed, got)
		}
		r.index()
	}
}

// rows is what the index holds, read beside the helper.
func (r *rig) rows(query string) []string {
	r.t.Helper()
	db, err := sql.Open("sqlite", r.indexPath()+"?_pragma=busy_timeout(5000)")
	if err != nil {
		r.t.Fatal(err)
	}
	defer db.Close()
	rs, err := db.Query(query)
	if err != nil {
		r.t.Fatal(err)
	}
	defer rs.Close()
	var out []string
	for rs.Next() {
		var s string
		rs.Scan(&s)
		out = append(out, s)
	}
	return out
}

func TestIndexSteps(t *testing.T) {
	r := searchRig(t)
	at := "2026-12-07T10:00:00.000Z"
	say := func(uuid, words string) string { return tl("user", uuid, at, words, "") }
	r.transcript("-srv-billing", sidA, say("one", "alpha words"), say("two", "beta words"))
	r.index()
	const ids = `SELECT m.id || ' at ' || m.off FROM msgs m JOIN files f ON f.id = m.file WHERE f.path LIKE '%` + sidA + `%' ORDER BY m.off`
	before := r.rows(ids)

	// Grown: the new part is read from the file until the index has it.
	p := filepath.Join(r.home, ".claude", "projects", "-srv-billing", sidA+".jsonl")
	f, _ := os.OpenFile(p, os.O_WRONLY|os.O_APPEND, 0o600)
	f.WriteString(say("three", "gamma words") + "\n" + `{"type":"user","uuid":"half`)
	f.Close()
	if got, done := r.found("words"); !slices.Equal(got, []string{"one", "three", "two"}) || done.Indexed == 0 {
		t.Errorf("index and file together: %v %+v", got, done)
	}
	r.index()
	after := r.rows(ids)
	if len(before) != 2 || len(after) != 3 || !slices.Equal(after[:2], before) {
		t.Errorf("only the new line is to be read: %v then %v", before, after)
	}
	r.index() // the half line stays for later, nothing twice
	if got := r.rows(ids); !slices.Equal(got, after) {
		t.Errorf("read again: %v", got)
	}

	// Cut, replaced, then deleted: what was there before is gone each time.
	for _, step := range []struct{ name, body string }{
		{"cut", say("one", "alpha words") + "\n"},
		{"replaced", say("new", "delta words, and longer than what stood here before it, by far") + "\n" + say("new2", "words") + "\n"},
	} {
		os.WriteFile(p, []byte(step.body), 0o600)
		if got, _ := r.found("beta"); got != nil {
			t.Errorf("%s: a search still has %v", step.name, got)
		}
		r.index()
		want := strings.Count(step.body, "\n")
		if got := r.rows(ids); len(got) != want {
			t.Errorf("%s: %v, want %d rows", step.name, got, want)
		}
		if got := r.rows(`SELECT count(*) FROM words WHERE words MATCH 'beta OR gamma'`); got[0] != "0" {
			t.Errorf("%s: %s old messages left", step.name, got[0])
		}
	}
	os.Remove(p)
	r.index()
	if got := r.rows(`SELECT path FROM files WHERE path LIKE '%` + sidA + `%'`); got != nil {
		t.Errorf("deleted, still listed: %v", got)
	}
	if got := r.rows(`SELECT count(*) FROM words WHERE words MATCH 'delta'`); got[0] != "0" {
		t.Errorf("deleted: %s messages left", got[0])
	}
}

func TestIndexDamagedOrNoRoom(t *testing.T) {
	r := searchRig(t)
	want, _ := r.found("invoice")
	r.index()
	path := r.indexPath()
	good, _ := os.ReadFile(path)
	broken := slices.Clone(good)
	for i := 4096; i < len(broken); i++ {
		broken[i] = 0x5a
	}
	for name, body := range map[string][]byte{"not a database": []byte("nonsense, not SQLite at all"), "bad pages": broken, "empty": {}} {
		for _, f := range []string{path + "-wal", path + "-shm"} {
			os.Remove(f)
		}
		os.WriteFile(path, body, 0o600)
		if got, _ := r.found("invoice"); !slices.Equal(got, want) {
			t.Errorf("%s: search gives %v, want %v", name, got, want)
		}
		r.index()
		if got, done := r.found("invoice"); !slices.Equal(got, want) || done.Indexed == 0 {
			t.Errorf("%s: not made again: %v %+v", name, got, done)
		}
	}
	r.rows(`PRAGMA user_version = 9`)
	r.index()
	if got := r.rows(`PRAGMA user_version`); got[0] != "1" {
		t.Errorf("another version: %v", got)
	}

	removeAll := func() { os.RemoveAll(filepath.Dir(path)) }
	removeAll()
	r.env = append(r.env, "JEANSH_AGENT_INDEX_MIN_FREE=18000000000000000000")
	r.index()
	if got := r.rows(`SELECT count(*) FROM msgs`); got[0] != "0" {
		t.Errorf("written with no room: %v", got)
	}
	if got, _ := r.found("invoice"); !slices.Equal(got, want) {
		t.Errorf("no room: %v", got)
	}
}

// Writers and searches at once, over a transcript that grows: no answer is
// short of what was there, and no message is kept twice.
func TestIndexAtOnce(t *testing.T) {
	r := searchRig(t)
	at := "2026-12-07T10:00:00.000Z"
	pad := strings.Repeat("some words to carry ", 500)
	var lines []string
	for i := range 800 { // two batches and more
		lines = append(lines, tl("user", fmt.Sprintf("m%04d", i), at, pad, ""))
	}
	lines = append(lines, tl("user", "needle", at, "needle", ""))
	r.transcript("-srv-billing", sidA, lines...)
	var wg sync.WaitGroup
	for range 3 {
		wg.Add(2)
		go func() {
			defer wg.Done()
			// One writes, the others leave it to that one.
			if out, code := r.run(nil, "_index"); code != 0 {
				t.Errorf("_index beside another: %d %s", code, out)
			}
		}()
		go func() {
			defer wg.Done()
			for range 5 {
				if out, code := r.run(nil, "search", "needle"); code != 0 || !strings.Contains(out, `"uuid":"needle"`) {
					t.Errorf("while indexing: %d %.200s", code, out)
				}
			}
		}()
	}
	wg.Wait()
	r.index()
	if got := r.rows(`SELECT count(*) || ' ' || count(DISTINCT file || ':' || off) FROM msgs WHERE file IN (SELECT id FROM files WHERE path LIKE '%` + sidA + `%')`); got[0] != "801 801" {
		t.Errorf("rows: %v", got)
	}
}

// A search that finds the index behind starts the indexer and does not wait.
func TestSearchStartsTheIndexer(t *testing.T) {
	r := searchRig(t)
	r.env = append(r.env, "JEANSH_AGENT_INDEXER=on")
	for end := time.Now().Add(20 * time.Second); ; time.Sleep(50 * time.Millisecond) {
		if _, done := r.found("invoice"); done.Indexed > 0 {
			return
		}
		if time.Now().After(end) {
			t.Fatal("never indexed")
		}
	}
}

// A word of several parts is asked as one phrase, so that the candidates, each
// of which is read, are not every message with an "a" and a "b".
func TestIndexQuery(t *testing.T) {
	for in, want := range map[string]string{
		"pane":    `"pane"*`,
		"view.":   `"view"`,
		"a/b":     `(body:"a b"* OR (humps:"a" AND body:"b"*))`,
		"1.2.3 x": `(body:"1 2 3"* OR (humps:"1" AND body:"2 3"*)) AND "x"*`,
		"搜索":      `(body:"搜 索"* OR (humps:"搜" AND body:"索"*))`,
		"->":      "",
	} {
		if got := indexQuery(strings.Fields(in)); got != want {
			t.Errorf("%q: %s, want %s", in, got, want)
		}
	}
	r := searchRig(t)
	at := "2026-12-07T10:00:00.000Z"
	var lines []string
	for i := range 50 {
		lines = append(lines, tl("user", fmt.Sprint("no", i), at, "a quick brown bear, 1 then 3 then 2", ""))
	}
	lines = append(lines, tl("user", "ab", at, "see a/b", ""), tl("user", "camel", at, "getA/b()", ""),
		tl("user", "version", at, "version 1.2.3", ""))
	r.transcript("-srv-billing", sidA, lines...)
	r.index()
	for q, want := range map[string]string{"a/b": "2", "1.2.3": "1"} {
		if got := r.rows(`SELECT count(*) FROM words WHERE words MATCH '` + indexQuery([]string{q}) + `'`); got[0] != want {
			t.Errorf("%q: %s candidates, want %s", q, got[0], want)
		}
	}
}

// Random text of every kind of letter: the index and the reading of the
// transcripts give the same messages.
func TestSearchIndexAgreesOnRandomText(t *testing.T) {
	r := searchRig(t)
	rnd := rand.New(rand.NewSource(1149))
	al := []string{"a", "b", "A", "B", "View", "1", "2", "_", ".", " ", " ", " ", "-", "/", ":", "(", "é", "\u0301", "ç", "Z", "ñ",
		"ı", "Σ", "ß", "🤖", "🟢", "₿", "⏺", "ᲐᲑ", "აბ", "Ꭰ", "ꭰ", "\u0350", "ᦰ", "\u0eba", "修", "复", "々", "の", "ア", "ー", "ｱ", "ﾞ", "ก", "ิ", "้", "า", "เ", "ລ", "ក", "မ", "한", "글", "ह", "ि", "😀", "->"}
	piece := func(n int) string {
		var b strings.Builder
		for range n {
			b.WriteString(al[rnd.Intn(len(al))])
		}
		return b.String()
	}
	var lines, said, queries []string
	for i := range 400 {
		said = append(said, piece(4+rnd.Intn(20)))
		lines = append(lines, tl("user", fmt.Sprintf("m%03d", i), "2026-12-07T10:00:00.000Z", said[i], ""))
	}
	r.transcript("-srv-billing", sidA, lines...)
	for len(queries) < 200 {
		q := piece(1 + rnd.Intn(4))
		if len(queries)%2 == 0 { // a stretch of what was said, so that there are hits
			rs := []rune(said[rnd.Intn(len(said))])
			from := rnd.Intn(len(rs))
			q = string(rs[from:min(len(rs), from+1+rnd.Intn(8))])
		}
		if len(strings.Fields(foldString(q))) > 0 {
			queries = append(queries, q)
		}
	}
	ask := func(q string) []string {
		hits, _ := r.search("--limit", "1000", "--", q)
		var out []string
		for _, h := range hits {
			if h.Role != "meta" {
				out = append(out, h.UUID)
			}
		}
		slices.Sort(out)
		return out
	}
	read := map[string][]string{}
	for _, q := range queries {
		read[q] = ask(q)
	}
	r.index()
	bad := 0
	for _, q := range queries {
		if got := ask(q); !slices.Equal(got, read[q]) {
			if bad++; bad < 10 {
				t.Errorf("%q (%s): read %v, index %v", q, indexQuery(strings.Fields(foldString(q))), read[q], got)
			}
		}
	}
	if bad > 0 {
		t.Errorf("%d of %d queries differ", bad, len(queries))
	}
}

// The candidates come newest first with no sorting, so a common word stops at
// the hits that are shown.
func TestIndexNewestFirst(t *testing.T) {
	r := searchRig(t)
	at := func(i int) string { return fmt.Sprintf("2026-12-07T10:%02d:00.000Z", i) }
	r.transcript("-srv-billing", sidA, tl("user", "old", at(1), "word", ""), tl("user", "new", at(3), "word", ""))
	r.transcript("-some-other-folder", sidB, tl("user", "mid", at(2), "word", ""), tl("user", "undated", "", "word", ""),
		tl("user", "undated2", "", "word", ""), tl("user", "twin", at(2), "word", ""))
	r.index()
	db, err := sql.Open("sqlite", r.indexPath())
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	rows, err := db.Query("EXPLAIN QUERY PLAN "+candidates, `"word"*`)
	if err != nil {
		t.Fatal(err)
	}
	for rows.Next() {
		var id, parent, unused int
		var detail string
		rows.Scan(&id, &parent, &unused, &detail)
		if strings.Contains(detail, "TEMP B-TREE") {
			t.Errorf("the candidates are sorted first: %s", detail)
		}
	}
	rows.Close()
	rows, err = db.Query(candidates, `"word"*`)
	if err != nil {
		t.Fatal(err)
	}
	var offs []string
	for rows.Next() {
		var row, file, off, n int
		rows.Scan(&row, &file, &off, &n)
		var path string
		db.QueryRow(`SELECT path FROM files WHERE id = ?`, file).Scan(&path)
		line := make([]byte, n)
		f, _ := os.Open(path)
		f.ReadAt(line, int64(off))
		f.Close()
		l, _, _ := saidLine(line)
		offs = append(offs, l.UUID)
	}
	rows.Close()
	if want := []string{"new", "twin", "mid", "old"}; len(offs) != 6 || !slices.Equal(offs[:4], want) {
		t.Errorf("order %v, want %v then the undated", offs, want)
	}
	// A search gives two of one time as they were written, as reading does.
	hits, _ := r.search("word")
	var got []string
	for _, h := range hits {
		got = append(got, h.UUID)
	}
	if want := []string{"new", "mid", "twin", "old", "undated", "undated2"}; !slices.Equal(got, want) {
		t.Errorf("search order %v, want %v", got, want)
	}
}

// The limit cuts by time, also among the messages of one minute, whose ids are
// in the order they were written and not of their times.
func TestIndexNewestOfOneMinute(t *testing.T) {
	r := searchRig(t)
	var lines []string
	for i := range 10 { // w9 the newest, written first
		lines = append(lines, tl("user", fmt.Sprint("w", 9-i), fmt.Sprintf("2026-12-07T10:00:%02d.000Z", 9-i), "word", ""))
	}
	r.transcript("-srv-billing", sidA, lines...)
	r.index()
	if got, done := r.search("--limit", "2", "word"); done.Indexed == 0 || len(got) != 2 || got[0].UUID != "w9" || got[1].UUID != "w8" {
		t.Errorf("%+v %+v", got, done)
	}
}

// More of one time than a minute has ids for, and none with a time: all are
// kept.
func TestIndexManyOfOneTime(t *testing.T) {
	r := searchRig(t)
	var lines []string
	for i := range 1<<idSeqBits + 10 {
		lines = append(lines, tl("user", fmt.Sprint("d", i), "2026-12-07T10:00:00.000Z", "word", ""),
			tl("user", fmt.Sprint("u", i), "", "word", ""))
	}
	r.transcript("-srv-billing", sidA, lines...)
	r.index()
	got := r.rows(`SELECT count(*) FROM words WHERE words MATCH 'word'`)
	if want := fmt.Sprint(len(lines)); got[0] != want {
		t.Errorf("%s indexed, want %s", got[0], want)
	}
}

// Past the candidates read one at a time, the rest are read file by file and
// nothing is missed.
func TestIndexManyCandidates(t *testing.T) {
	r := searchRig(t)
	at := func(i int) string { return fmt.Sprintf("2026-12-07T%02d:%02d:00.000Z", i/600, i/10%60) }
	var lines []string
	for i := range newestMax + 1000 { // the oldest first
		said := "the fix, not that"
		if i == 3 || i == newestMax+900 {
			said = "the-fix"
		}
		lines = append(lines, tl("user", fmt.Sprint("c", i), at(i), said, ""))
	}
	r.transcript("-srv-billing", sidA, lines...)
	r.index()
	got, done := r.search("the-fix")
	if done.Indexed == 0 || done.Truncated || len(got) != 2 || got[0].UUID != fmt.Sprint("c", newestMax+900) || got[1].UUID != "c3" {
		t.Errorf("%+v %+v", got, done)
	}
	if got, done := r.search("--limit", "1", "the-fix"); !done.Truncated || len(got) != 1 {
		t.Errorf("limit 1: %+v %+v", got, done)
	}
}

// secretIndexed is a rig whose index holds, merged, a great deal of plain talk
// and a little of a conversation to be deleted. Only a little: FTS5 writes a
// segment anew by itself when a tenth of it is deleted.
func secretIndexed(t *testing.T) (*rig, func() (words, path int)) {
	r := searchRig(t)
	at := "2026-12-07T10:00:00.000Z"
	var secret, plain []string
	for i := range 40 {
		secret = append(secret, tl("user", fmt.Sprint("s", i), at, fmt.Sprintf("zqsecretword%d of mine", i), ""))
	}
	for i := range 3000 {
		plain = append(plain, tl("user", fmt.Sprint("p", i), at, fmt.Sprintf("plain talk number %d", i), ""))
	}
	r.transcript("-srv-billing", sidA, secret...)
	r.transcript("-some-other-folder", sidB, plain...)
	r.index()
	db, err := sql.Open("sqlite", r.indexPath()+"?_pragma=secure_delete(1)") // as the indexer writes
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO words(words) VALUES('optimize')`); err != nil { // as merging does in time
		t.Fatal(err)
	}
	db.Close()
	count := func() (words, path int) {
		for _, end := range []string{"", "-wal"} {
			b, _ := os.ReadFile(r.indexPath() + end)
			words += bytes.Count(b, []byte("zqsecretword"))
			path += bytes.Count(b, []byte(sidA))
		}
		return
	}
	if w, p := count(); w == 0 || p == 0 {
		t.Fatalf("not in the index to begin with: %d %d", w, p)
	}
	return r, count
}

// A deleted conversation's words are not left in the index's files.
func TestIndexDeletedLeavesNoBytes(t *testing.T) {
	for _, room := range []bool{true, false} {
		r, count := secretIndexed(t)
		if !room {
			r.env = append(r.env, "JEANSH_AGENT_INDEX_MIN_FREE=18000000000000000000")
		}
		os.Remove(filepath.Join(r.home, ".claude", "projects", "-srv-billing", sidA+".jsonl"))
		// A reader that holds the files open: the WAL stays.
		db, err := sql.Open("sqlite", r.indexPath())
		if err != nil {
			t.Fatal(err)
		}
		var n int
		db.QueryRow(`SELECT count(*) FROM files`).Scan(&n)
		r.index()
		// With no room the index is removed, which Windows refuses while it is
		// open: it then goes at the next run.
		stays := !room && runtime.GOOS == "windows"
		if w, p := count(); !stays && (w != 0 || p != 0) {
			t.Errorf("room %v: %d words and %d paths of the deleted conversation are left", room, w, p)
		}
		db.Close()
		r.index()
		if w, p := count(); w != 0 || p != 0 {
			t.Errorf("room %v, run again: %d words and %d paths are left", room, w, p)
		}
	}
}

// here points this process, not a child, at the rig's folders, and puts the
// variables a test changes back.
func (r *rig) here() {
	r.t.Setenv("HOME", r.home)
	r.t.Setenv("USERPROFILE", r.home)
	r.t.Setenv("LOCALAPPDATA", filepath.Join(r.home, "AppData", "Local"))
	r.t.Setenv("CLAUDE_CONFIG_DIR", "")
	r.t.Cleanup(func() { removeFile, freeSpace = os.Remove, freeBytes })
}

func inUse(string) error { return errors.New("in use") }

// An index that cannot be removed, as one a search has open on Windows, is left
// as it is: the run ends well, and the next one does it.
func TestIndexThatCannotBeRemoved(t *testing.T) {
	r, count := secretIndexed(t)
	os.Remove(filepath.Join(r.home, ".claude", "projects", "-srv-billing", sidA+".jsonl"))
	r.here()
	t.Setenv("JEANSH_AGENT_INDEX_MIN_FREE", "18000000000000000000")
	removeFile = inUse
	if err := refreshIndex(); err != nil {
		t.Errorf("no room, in use: %v", err)
	}
	if got := r.rows(`SELECT count(*) FROM purge`); got[0] == "0" {
		t.Error("no longer marked")
	}
	removeFile = os.Remove
	if err := refreshIndex(); err != nil {
		t.Errorf("no room, free again: %v", err)
	}
	if w, p := count(); w != 0 || p != 0 {
		t.Errorf("%d words and %d paths are left", w, p)
	}

	// A damaged one.
	nonsense := []byte("nonsense, not SQLite at all")
	for _, end := range []string{"-wal", "-shm"} {
		os.Remove(r.indexPath() + end)
	}
	os.WriteFile(r.indexPath(), nonsense, 0o600)
	removeFile = inUse
	if err := refreshIndex(); err != nil {
		t.Errorf("damaged, in use: %v", err)
	}
	if got, _ := os.ReadFile(r.indexPath()); !bytes.Equal(got, nonsense) {
		t.Errorf("damaged, in use: %d bytes now", len(got))
	}
}

// The clean-up writes the index anew, and asks for that much room beside the
// disk that is always to stay free.
func TestIndexCleanUpNeedsRoomForTheIndex(t *testing.T) {
	r, count := secretIndexed(t)
	os.Remove(filepath.Join(r.home, ".claude", "projects", "-srv-billing", sidA+".jsonl"))
	r.here()
	st, err := os.Stat(r.indexPath())
	if err != nil {
		t.Fatal(err)
	}
	size := uint64(st.Size())
	free := func(n uint64) { freeSpace = func(string) (uint64, bool) { return n, true } }
	removeFile = inUse // so that what purge gave up on is still there to see
	free(indexMinFree + size/2)
	if err := refreshIndex(); err != nil {
		t.Fatal(err)
	}
	if got := r.rows(`SELECT count(*) FROM purge`); got[0] == "0" {
		t.Error("written anew with room for half of it")
	}
	free(indexMinFree + 4*size)
	if err := refreshIndex(); err != nil {
		t.Fatal(err)
	}
	if got := r.rows(`SELECT count(*) FROM purge`); got[0] != "0" {
		t.Error("still marked with room enough")
	}
	if w, p := count(); w != 0 || p != 0 {
		t.Errorf("%d words and %d paths are left", w, p)
	}
}

// A clean-up that was stopped, as by a kill, leaves its mark: a search that
// sees it starts the indexer, though no transcript has changed.
func TestSearchFinishesAStoppedCleanUp(t *testing.T) {
	for _, args := range [][]string{{"invoice"}, {"--ws", "legacy", "invoice"}} {
		r := searchRig(t)
		r.index()
		r.rows(`INSERT INTO purge VALUES(1)`)
		r.env = append(r.env, "JEANSH_AGENT_INDEXER=on")
		r.search(args...)
		for end := time.Now().Add(20 * time.Second); r.rows(`SELECT count(*) FROM purge`)[0] != "0"; time.Sleep(50 * time.Millisecond) {
			if time.Now().After(end) {
				t.Fatalf("%v: still marked", args)
			}
		}
	}
}

// A small workspace is read, not asked of the index, which holds every
// workspace; a big one and all of them together are asked.
func TestSearchSmallWorkspaceIsReadDirectly(t *testing.T) {
	r := searchRig(t)
	f, err := os.OpenFile(filepath.Join(r.home, ".claude", "projects", "-srv-billing", sidA+".jsonl"), os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	f.Seek(directMax, io.SeekEnd) // a hole: alpha's conversation is a big one
	f.WriteString("\n")
	f.Close()
	wss := []string{"legacy", "alpha"}
	read := map[string][]sHit{}
	for _, ws := range wss {
		read[ws], _ = r.search("--ws", ws, "invoice")
	}
	r.index()
	for _, ws := range wss {
		hits, done := r.search("--ws", ws, "invoice")
		if direct := ws == "legacy"; (done.Indexed == 0) != direct {
			t.Errorf("%s: %+v", ws, done)
		}
		if len(hits) == 0 || !reflect.DeepEqual(hits, read[ws]) {
			t.Errorf("%s: %+v, before %+v", ws, hits, read[ws])
		}
	}
	if _, done := r.search("invoice"); done.Indexed == 0 {
		t.Errorf("all workspaces: %+v", done)
	}
}

// Times that are written with an offset, or cannot be read, are ordered alike
// with the index and without it.
func TestSearchOrderOfOddTimes(t *testing.T) {
	r := searchRig(t)
	var lines []string
	for _, m := range [][2]string{{"ten", "2026-12-07T10:00:00.000Z"}, {"half past ten", "2026-12-07T17:30:00+07:00"},
		{"eleven", "2026-12-07T11:00:00Z"}, {"garbage", "garbage"}, {"none", ""}, {"before 1970", "1960-01-01T00:00:00Z"}} {
		lines = append(lines, tl("user", m[0], m[1], "word", ""))
	}
	r.transcript("-srv-billing", sidA, lines...)
	want := []string{"eleven", "half past ten", "ten", "garbage", "none", "before 1970"}
	for _, indexed := range []bool{false, true} {
		if indexed {
			r.index()
		}
		for _, limit := range []int{2, 50} {
			hits, done := r.search("--limit", fmt.Sprint(limit), "word")
			var got []string
			for _, h := range hits {
				got = append(got, h.UUID)
			}
			if n := min(limit, len(want)); !slices.Equal(got, want[:n]) || (done.Indexed > 0) != indexed {
				t.Errorf("indexed %v, limit %d: %v, want %v (%+v)", indexed, limit, got, want[:n], done)
			}
		}
	}
}

// A search that finds a listed transcript gone starts the indexer, one that
// looks in another workspace too.
func TestSearchNoticesADeletedTranscript(t *testing.T) {
	for _, args := range [][]string{{"invoice"}, {"--ws", "legacy", "invoice"}} {
		r := searchRig(t)
		r.index()
		os.Remove(filepath.Join(r.home, ".claude", "projects", "-srv-billing", sidA+".jsonl"))
		r.env = append(r.env, "JEANSH_AGENT_INDEXER=on")
		r.search(args...)
		listed := func() []string { return r.rows(`SELECT path FROM files WHERE path LIKE '%` + sidA + `%'`) }
		for end := time.Now().Add(20 * time.Second); listed() != nil; time.Sleep(50 * time.Millisecond) {
			if time.Now().After(end) {
				t.Fatalf("%v: still listed: %v", args, listed())
			}
		}
	}
}

// An entry leaves only when its transcript is gone, or when every workspace
// file was read and none names it.
func TestIndexKeepsWhatItCannotJudge(t *testing.T) {
	r := searchRig(t)
	r.index()
	listed := func() int { return len(r.rows(`SELECT path FROM files`)) }
	if listed() != 2 {
		t.Fatalf("listed: %d", listed())
	}
	other := *r
	other.env = append(slices.Clone(r.env), "CLAUDE_CONFIG_DIR="+filepath.Join(r.home, "other"))
	other.index()
	if n := listed(); n != 2 {
		t.Errorf("another Claude Code folder: %d listed", n)
	}
	alpha, legacy := filepath.Join(r.wsDir(), "alpha.json"), filepath.Join(r.wsDir(), "legacy.json")
	whole, _ := os.ReadFile(alpha)
	os.WriteFile(alpha, []byte("{"), 0o600)
	os.Remove(legacy)
	r.index()
	if n := listed(); n != 2 {
		t.Errorf("a workspace file that cannot be read: %d listed", n)
	}
	os.WriteFile(alpha, whole, 0o600)
	r.index()
	if got := r.rows(`SELECT path FROM files`); len(got) != 1 || !strings.Contains(got[0], sidA) {
		t.Errorf("no workspace names the legacy one now: %v", got)
	}
}

// A line too long to be a message is read through, not held: its bytes are
// counted and what follows is indexed.
func TestIndexLongLine(t *testing.T) {
	defer func(n int) { searchMaxLine = n }(searchMaxLine)
	searchMaxLine = 2 << 20
	dir := t.TempDir()
	path := filepath.Join(dir, "t.jsonl")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	at := "2026-12-07T10:00:00.000Z"
	f.WriteString(tl("user", "before", at, "needle", "") + "\n" + `{"type":"user","x":"`)
	f.Seek(200<<20, 1) // a hole: no disk, and no newline in it
	f.WriteString(`"}` + "\n" + tl("user", "after", at, "needle", "") + "\n")
	whole, _ := f.Seek(0, 1)
	f.WriteString(`{"type":"user","x":"`)
	f.Seek(200<<20, 1) // still being written
	f.WriteString("x")
	f.Seek(0, 0)
	db, err := sql.Open("sqlite", filepath.Join(dir, "words.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(indexSchema); err != nil {
		t.Fatal(err)
	}
	br := bufio.NewReaderSize(f, 1<<20)
	var have indexedFile
	var was, is runtime.MemStats
	runtime.ReadMemStats(&was)
	for more := true; more; {
		if more, err = indexStep(db, f, br, path, &have); err != nil {
			t.Fatal(err)
		}
	}
	runtime.ReadMemStats(&is)
	if got := (is.TotalAlloc - was.TotalAlloc) >> 20; got > 100 {
		t.Errorf("%d MB taken for two lines of 200 MB", got)
	}
	var n int
	db.QueryRow(`SELECT count(*) FROM msgs`).Scan(&n)
	if n != 2 || have.covered != whole {
		t.Errorf("%d messages, %d of %d bytes covered", n, have.covered, whole)
	}
}
