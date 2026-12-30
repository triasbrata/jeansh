package main

import (
	"database/sql"
	"fmt"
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
	)
	cases := map[string][]string{
		"pane":                         {"code"}, // a part of camelCase and of a path
		"view":                         {"code"},
		"paneview":                     {"code"},
		"parser":                       {"code"},
		"term src":                     {"code"}, // beginnings, in any order
		"terminal_pane.da":             {"code"},
		"lib/src":                      {"code"},
		"ane":                          nil, // not the middle of a word
		"erminal":                      nil,
		"cafe creme BRULEE":            {"indo"},
		"CAFÉ":                         {"indo"},
		"pencari perbaiki":             {"indo"},
		"carian":                       nil,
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
	const ids = `SELECT m.id || ' at ' || m.off FROM msgs m JOIN files f ON f.id = m.file WHERE f.path LIKE '%1111%' ORDER BY m.id`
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
	if got := r.rows(`SELECT path FROM files WHERE path LIKE '%1111%'`); got != nil {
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
	if got := r.rows(`SELECT count(*) || ' ' || count(DISTINCT file || ':' || off) FROM msgs WHERE file IN (SELECT id FROM files WHERE path LIKE '%1111%')`); got[0] != "801 801" {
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
