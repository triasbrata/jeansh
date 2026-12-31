package main

import (
	"bytes"
	"compress/gzip"
	"encoding/binary"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestProfileTarget(t *testing.T) {
	for v, want := range map[string]string{
		"http://127.0.0.1:4040":  "127.0.0.1:4040",
		"http://127.0.0.1:4040/": "127.0.0.1:4040",
		"http://127.0.0.1:1":     "127.0.0.1:1",

		"":                                 "",
		"127.0.0.1:4040":                   "",
		"https://127.0.0.1:4040":           "",
		"http://127.0.0.1":                 "",
		"http://127.0.0.1:0":               "",
		"http://127.0.0.1:65536":           "",
		"http://127.0.0.1:x":               "",
		"http://127.0.0.1:4040/ingest":     "",
		"http://127.0.0.1:4040?a=b":        "",
		"http://localhost:4040":            "",
		"http://0.0.0.0:4040":              "",
		"http://127.0.0.2:4040":            "",
		"http://[::1]:4040":                "",
		"http://192.0.2.1:4040":            "",
		"http://pyroscope.example:4040":    "",
		"http://127.0.0.1.example:4040":    "",
		"http://127.0.0.1:4040@192.0.2.1":  "",
		"http://user@127.0.0.1:4040":       "",
		"http://127.0.0.1:4040.example:80": "",
	} {
		got, ok := profileTarget(v)
		if got != want || ok != (want != "") {
			t.Errorf("profileTarget(%q) = %q, %v; want %q", v, got, ok, want)
		}
	}
}

func TestSinceLast(t *testing.T) {
	a, b := pcStack{1}, pcStack{2}
	prev := map[pcStack][]int64{}
	// The first time is everything since the start.
	got := sinceLast(prev, map[pcStack][]int64{a: {5, 100}, b: {1, 7}}, 1)
	if !slices.Equal(got[a], []int64{5, 100}) || !slices.Equal(got[b], []int64{1, 7}) {
		t.Fatalf("first: %v", got)
	}
	// Then what was added to the counted value; the second is as it is now.
	got = sinceLast(prev, map[pcStack][]int64{a: {8, 40}, b: {1, 0}}, 1)
	if !slices.Equal(got[a], []int64{3, 40}) {
		t.Errorf("second: %v", got[a])
	}
	if _, ok := got[b]; ok {
		t.Errorf("a stack with nothing to say was sent: %v", got[b])
	}
}

func TestScaleHeap(t *testing.T) {
	// One object of the sampling rate's size stands for about 1.58.
	n, size := scaleHeap(100, 100*512<<10, 512<<10)
	if n != 158 || size < 158*512<<10 || size > 159*512<<10 {
		t.Errorf("scaled %d, %d", n, size)
	}
	if n, size := scaleHeap(3, 30, 1); n != 3 || size != 30 {
		t.Errorf("rate 1 changed %d, %d", n, size)
	}
}

// protoFields are the length and number fields of one protobuf message.
func protoFields(t *testing.T, b []byte, each func(field int, number uint64, data []byte)) {
	t.Helper()
	for len(b) > 0 {
		key, n := binary.Uvarint(b)
		if n <= 0 {
			t.Fatal("bad protobuf")
		}
		b = b[n:]
		v, n := binary.Uvarint(b)
		if n <= 0 {
			t.Fatal("bad protobuf")
		}
		b = b[n:]
		switch key & 7 {
		case 0:
			each(int(key>>3), v, nil)
		case 2:
			each(int(key>>3), 0, b[:v])
			b = b[v:]
		default:
			t.Fatalf("wire type %d", key&7)
		}
	}
}

// profileStrings is the string table of a pprof file, gzipped or not.
func profileStrings(t *testing.T, b []byte) []string {
	t.Helper()
	if z, err := gzip.NewReader(bytes.NewReader(b)); err == nil {
		if b, err = io.ReadAll(z); err != nil {
			t.Fatal(err)
		}
	}
	var out []string
	protoFields(t, b, func(field int, _ uint64, data []byte) {
		if field == 6 {
			out = append(out, string(data))
		}
	})
	return out
}

func TestEncodePprof(t *testing.T) {
	var stack pcStack
	runtime.Callers(1, stack[:])
	b := encodePprof([][2]string{{"contentions", "count"}, {"delay", "nanoseconds"}},
		map[pcStack][]int64{stack: {0, 7}}, time.Unix(3, 0), time.Second)
	strs := profileStrings(t, b)
	for _, want := range []string{"contentions", "delay", "nanoseconds"} {
		if !slices.Contains(strs, want) {
			t.Errorf("no %q in %v", want, strs)
		}
	}
	if !slices.ContainsFunc(strs, func(s string) bool { return strings.HasSuffix(s, ".TestEncodePprof") }) {
		t.Errorf("the function's name is not there: %v", strs)
	}
	var values []uint64
	var locations int
	protoFields(t, b, func(field int, _ uint64, data []byte) {
		if field == 2 {
			protoFields(t, data, func(f int, n uint64, _ []byte) {
				if f == 1 {
					locations++
				} else {
					values = append(values, n)
				}
			})
		}
	})
	// A zero keeps its place among the values.
	if !slices.Equal(values, []uint64{0, 7}) || locations == 0 {
		t.Errorf("values %v, %d locations", values, locations)
	}
}

// ingest is one upload a stand-in Pyroscope took.
type ingest struct {
	name, types string
	profile     []byte
}

type pyroscope struct {
	*httptest.Server
	mu  sync.Mutex
	got []ingest
}

func newPyroscope(t *testing.T) *pyroscope {
	p := &pyroscope{}
	p.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Path != "/ingest" {
			w.WriteHeader(404)
			return
		}
		// As Pyroscope 2.5.1: with format=pprof it takes the whole multipart
		// body for the profile and refuses it.
		if r.URL.Query().Get("format") != "" {
			w.WriteHeader(422)
			return
		}
		read := func(name string) []byte {
			f, _, err := r.FormFile(name)
			if err != nil {
				return nil
			}
			defer f.Close()
			b, _ := io.ReadAll(f)
			return b
		}
		in := ingest{name: r.URL.Query().Get("name"),
			profile: read("profile"), types: string(read("sample_type_config"))}
		p.mu.Lock()
		p.got = append(p.got, in)
		p.mu.Unlock()
	}))
	t.Cleanup(p.Close)
	return p
}

func (p *pyroscope) uploads() []ingest {
	p.mu.Lock()
	defer p.mu.Unlock()
	return slices.Clone(p.got)
}

// kinds counts the uploads under name of each profile type, told apart by the
// types of their values.
func (p *pyroscope) kinds(t *testing.T, name string) map[string]int {
	t.Helper()
	out := map[string]int{}
	for _, in := range p.uploads() {
		if in.name != name {
			continue
		}
		switch {
		case strings.Contains(in.types, "mutex_duration"):
			out["mutex"]++
		case strings.Contains(in.types, "block_duration"):
			out["block"]++
		case strings.Contains(in.types, "inuse_space"):
			out["memory"]++
		case strings.Contains(in.types, "goroutines"):
			out["goroutines"]++
		case in.types == "" && slices.Contains(profileStrings(t, in.profile), "cpu"):
			out["cpu"]++
		}
	}
	return out
}

var (
	profilingMu   sync.Mutex
	profilingBins = map[string]string{}
)

// profilingBuild is this code built with the profiler in, as version v.
func profilingBuild(t *testing.T, v string) string {
	t.Helper()
	profilingMu.Lock()
	defer profilingMu.Unlock()
	if p := profilingBins[v]; p != "" {
		return p
	}
	p := filepath.Join(filepath.Dir(fakeDir), "profiling", v, "jeansh-agent"+exeExt)
	if out, err := exec.Command("go", "build", "-tags", "pyroscope", "-ldflags", "-X main.Version="+v,
		"-o", p, ".").CombinedOutput(); err != nil {
		t.Fatalf("build %s: %v\n%s", v, err, out)
	}
	profilingBins[v] = p
	return p
}

// installProfiling puts the profiling build of v where the rig's helper is, as
// rig.install does with a released one.
func installProfiling(t *testing.T, r *rig, v string) {
	t.Helper()
	if err := os.Link(profilingBuild(t, v), r.bin+".new"); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(r.bin+".new", r.bin); err != nil {
		t.Fatal(err)
	}
}

// Nothing is pushed unless the build has the profiler and the variable names
// this machine. `_index` is a command that is profiled and ends by itself, so
// whatever it has to send is sent when it returns.
func TestProfilingOffUnlessAsked(t *testing.T) {
	server := newPyroscope(t)
	here := profileEnv127 + server.URL
	elsewhere := strings.Replace(here, "127.0.0.1", "localhost", 1)
	profiling := profilingBuild(t, "1.2.3")
	run := func(bin string, env ...string) {
		t.Helper()
		r := newRig(t, env...)
		r.bin = bin
		if out, code := r.run(nil, "_index"); code != 0 {
			t.Fatalf("_index: %d %s", code, out)
		}
	}
	run(profiling)            // no variable
	run(agentBin, here)       // a released build
	run(profiling, elsewhere) // not 127.0.0.1
	if got := server.uploads(); len(got) != 0 {
		t.Fatalf("%d uploads, the first for %s", len(got), got[0].name)
	}
	run(profiling, here)
	if len(server.uploads()) == 0 {
		t.Fatal("nothing was pushed with the variable set")
	}
}

const profileEnv127 = "JEANSH_AGENT_PYROSCOPE="

// A profiled relay sends all five kinds, labelled with the version and what it
// is and nothing about its workspace, and goes on profiling as the newer
// helper it execs over itself.
func TestProfilingARelay(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a relay on Windows is not replaced in place, and its stop is the same code")
	}
	server := newPyroscope(t)
	r := newRig(t, profileEnv127+server.URL, "JEANSH_AGENT_PYROSCOPE_EVERY=200ms",
		"JEANSH_AGENT_RELOAD_EVERY=200ms")
	r.bin = filepath.Join(r.home, "jeansh-agent")
	installProfiling(t, r, "1.0.0")
	r.start("w", "t")
	a := r.attach("A")
	a.user("first words")
	a.mustWait("first answer", resultText("echo: first words"))

	all := func(name string) {
		t.Helper()
		// The CPU profiler is started again after each push.
		waitFor(t, "all five kinds from "+name+", the CPU twice", 30*time.Second, func() bool {
			got := server.kinds(t, name)
			return len(got) == 5 && got["cpu"] >= 2
		})
	}
	all("jeansh-agent{kind=relay,version=1.0.0}")
	before := r.meta()

	installProfiling(t, r, "2.0.0")
	a.mustWait("reloading", relayIs("reloading"))
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	if m := r.meta(); m.Pid != before.Pid {
		t.Errorf("the relay is pid %d, was %d", m.Pid, before.Pid)
	}
	all("jeansh-agent{kind=relay,version=2.0.0}")

	allowed := []string{
		"jeansh-agent{kind=relay,version=1.0.0}", "jeansh-agent{kind=relay,version=2.0.0}",
		"jeansh-agent{kind=attach,version=1.0.0}",
	}
	for _, in := range server.uploads() {
		if !slices.Contains(allowed, in.name) {
			t.Fatalf("an upload named %q", in.name)
		}
	}
}

// Before it execs the newer helper over itself the relay stops the profiler,
// whose timer would outlive the exec, and so sends what it has. With a push an
// hour apart, nothing else would have sent it.
func TestProfilingStopsBeforeTheRelayIsReplaced(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a relay on Windows is not replaced in place")
	}
	server := newPyroscope(t)
	r := newRig(t, profileEnv127+server.URL, "JEANSH_AGENT_PYROSCOPE_EVERY=1h",
		"JEANSH_AGENT_RELOAD_EVERY=200ms")
	r.bin = filepath.Join(r.home, "jeansh-agent")
	installProfiling(t, r, "1.0.0")
	r.start("w", "t")
	a := r.attach("A")
	a.user("first words")
	a.mustWait("first answer", resultText("echo: first words"))
	const old = "jeansh-agent{kind=relay,version=1.0.0}"
	if got := server.kinds(t, old); len(got) != 0 {
		t.Fatalf("sent before the hour was up: %v", got)
	}

	installProfiling(t, r, "2.0.0")
	waitFor(t, "the newer helper", 15*time.Second, func() bool { return r.meta().HelperVersion == "2.0.0" })
	if got := server.kinds(t, old); got["cpu"] != 1 {
		t.Errorf("the old relay's last interval: %v", got)
	}
}
