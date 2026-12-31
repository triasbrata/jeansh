//go:build pyroscope

package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/url"
	"os"
	"runtime"
	"runtime/pprof"
	"strings"
	"time"
)

// A build with `-tags pyroscope` profiles the commands that stay running and
// pushes what it sees to a Pyroscope on this machine, and only when
// JEANSH_AGENT_PYROSCOPE names one (docs/profiling.md). Never in a release.

const profileEnv = "JEANSH_AGENT_PYROSCOPE"

// profiledKinds are the commands that stay, and the `kind` label of each. A
// profile carries that and the version, never a workspace, host or folder.
var profiledKinds = map[string]string{
	"_serve": "relay", "attach": "attach", "_index": "index",
	"db-bridge": "db-bridge", "mcp-db": "mcp-db", "taskfollow": "taskfollow",
}

type profiler struct {
	addr, kind         string
	heap, mutex, block map[pcStack][]int64
	cpu                *bytes.Buffer // nil while the CPU profiler is off
	from               time.Time
	quit, done         chan struct{}
}

var profiling *profiler

// profileStart profiles the command cmd if it is one that stays and a server
// is named. What it returns sends the last of it and stops.
func profileStart(cmd string) func() {
	kind, v := profiledKinds[cmd], os.Getenv(profileEnv)
	if kind == "" || v == "" {
		return func() {}
	}
	addr, ok := profileTarget(v)
	if !ok {
		fmt.Fprintln(os.Stderr, profileEnv+": only http://127.0.0.1:PORT is taken; nothing is profiled")
		return func() {}
	}
	// Lock waits are off in Go unless asked for: one mutex wait in 5, and
	// about one block event per 10 µs spent blocked.
	runtime.SetMutexProfileFraction(5)
	runtime.SetBlockProfileRate(10_000)
	profiling = &profiler{addr: addr, kind: kind,
		heap: map[pcStack][]int64{}, mutex: map[pcStack][]int64{}, block: map[pcStack][]int64{}}
	profiling.start()
	return profiling.stop
}

// profilePause stops profiling before this program execs another over itself:
// the CPU profiler's timer would outlive the exec, and its signal ends a
// program that has not asked for it yet. What it returns starts again, for an
// exec that failed.
func profilePause() func() {
	p := profiling
	if p == nil {
		return func() {}
	}
	p.stop()
	return p.start
}

func (p *profiler) start() {
	p.quit, p.done = make(chan struct{}), make(chan struct{})
	p.from = time.Now()
	p.startCPU()
	go func() {
		defer close(p.done)
		tick := time.NewTicker(envDuration("JEANSH_AGENT_PYROSCOPE_EVERY", 10*time.Second))
		defer tick.Stop()
		for {
			select {
			case <-tick.C:
				p.push(true)
			case <-p.quit:
				p.push(false)
				return
			}
		}
	}()
}

func (p *profiler) stop() {
	close(p.quit)
	<-p.done
}

func (p *profiler) startCPU() {
	b := &bytes.Buffer{}
	if pprof.StartCPUProfile(b) == nil {
		p.cpu = b
	}
}

// upload is one profile file and what Pyroscope is to call its values: without
// that, mutex and block waits would both arrive as `contentions`.
type upload struct {
	data   []byte
	config string
}

// push sends what was seen since the last push. more says there is another
// after it, so the CPU profiler goes on.
func (p *profiler) push(more bool) {
	from, until := p.from, time.Now()
	p.from = until
	took := until.Sub(from)
	var ups []upload
	if p.cpu != nil {
		pprof.StopCPUProfile()
		ups = append(ups, upload{data: p.cpu.Bytes()})
		p.cpu = nil
	}
	var g bytes.Buffer
	if pprof.Lookup("goroutine").WriteTo(&g, 0) == nil {
		ups = append(ups, upload{g.Bytes(),
			`{"goroutine":{"display-name":"goroutines","units":"goroutines","aggregation":"average"}}`})
	}
	if s := sinceLast(p.heap, heapNow(), 2); len(s) > 0 {
		ups = append(ups, upload{
			encodePprof([][2]string{{"alloc_objects", "count"}, {"alloc_space", "bytes"},
				{"inuse_objects", "count"}, {"inuse_space", "bytes"}}, s, from, took),
			`{"alloc_objects":{"units":"objects"},"alloc_space":{"units":"bytes"},` +
				`"inuse_objects":{"units":"objects","aggregation":"average"},"inuse_space":{"units":"bytes","aggregation":"average"}}`})
	}
	for _, w := range []struct {
		name string
		read func([]runtime.BlockProfileRecord) (int, bool)
		prev map[pcStack][]int64
	}{{"mutex", runtime.MutexProfile, p.mutex}, {"block", runtime.BlockProfile, p.block}} {
		if s := sinceLast(w.prev, waitsNow(w.name, w.read), 2); len(s) > 0 {
			ups = append(ups, upload{
				encodePprof([][2]string{{"contentions", "count"}, {"delay", "nanoseconds"}}, s, from, took),
				fmt.Sprintf(`{"contentions":{"display-name":"%[1]s_count","units":"lock_samples"},`+
					`"delay":{"display-name":"%[1]s_duration","units":"lock_nanoseconds"}}`, w.name)})
		}
	}
	if more {
		p.startCPU()
	}
	for _, u := range ups {
		// A server that is not there or does not answer is not asked again
		// this round.
		if p.send(u, from, until) != nil {
			return
		}
	}
}

// send posts one upload to /ingest. It is written by hand, so no proxy is asked
// and no redirect followed: the bytes go to 127.0.0.1 and nowhere else. No
// `format` in the query: with format=pprof the server reads the whole body as
// the profile and never looks for the two parts.
func (p *profiler) send(u upload, from, until time.Time) error {
	var body bytes.Buffer
	m := multipart.NewWriter(&body)
	f, err := m.CreateFormFile("profile", "profile.pprof")
	if err != nil {
		return err
	}
	f.Write(u.data)
	if u.config != "" {
		f, err = m.CreateFormFile("sample_type_config", "sample_type_config.json")
		if err != nil {
			return err
		}
		io.WriteString(f, u.config)
	}
	m.Close()
	version := strings.Map(func(r rune) rune {
		if strings.ContainsRune("{}=,", r) {
			return -1
		}
		return r
	}, Version)
	q := url.Values{
		"name":    {"jeansh-agent{kind=" + p.kind + ",version=" + version + "}"},
		"from":    {fmt.Sprint(from.Unix())},
		"until":   {fmt.Sprint(until.Unix())},
		"spyName": {"gospy"},
	}
	conn, err := net.DialTimeout("tcp4", p.addr, time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := fmt.Fprintf(conn, "POST /ingest?%s HTTP/1.1\r\nHost: %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n",
		q.Encode(), p.addr, m.FormDataContentType(), body.Len()); err != nil {
		return err
	}
	if _, err := conn.Write(body.Bytes()); err != nil {
		return err
	}
	line, err := bufio.NewReader(conn).ReadString('\n')
	if err != nil {
		return err
	}
	if !strings.Contains(line, " 200") {
		return fmt.Errorf("ingest: %s", strings.TrimSpace(line))
	}
	return nil
}

// heapNow is, per stack, the objects and bytes allocated since the start, and
// those still held.
func heapNow() map[pcStack][]int64 {
	var records []runtime.MemProfileRecord
	n, ok := runtime.MemProfile(nil, true)
	for !ok {
		records = make([]runtime.MemProfileRecord, n+50)
		n, ok = runtime.MemProfile(records, true)
	}
	rate := int64(runtime.MemProfileRate)
	out := map[pcStack][]int64{}
	for _, r := range records[:min(n, len(records))] {
		v := out[r.Stack0]
		if v == nil {
			v = make([]int64, 4)
			out[r.Stack0] = v
		}
		ao, ab := scaleHeap(r.AllocObjects, r.AllocBytes, rate)
		io, ib := scaleHeap(r.InUseObjects(), r.InUseBytes(), rate)
		for i, x := range [4]int64{ao, ab, io, ib} {
			v[i] += x
		}
	}
	return out
}

// waitsNow is, per stack, how often it waited and for how long in ns, since the
// start. The records count in CPU ticks; how many make a second is only said
// in the profile's text form.
func waitsNow(name string, read func([]runtime.BlockProfileRecord) (int, bool)) map[pcStack][]int64 {
	var head bytes.Buffer
	pprof.Lookup(name).WriteTo(&head, 1)
	var perSecond float64
	if _, after, ok := strings.Cut(head.String(), "cycles/second="); ok {
		fmt.Sscan(after, &perSecond)
	}
	if perSecond <= 0 {
		return nil
	}
	var records []runtime.BlockProfileRecord
	n, ok := read(nil)
	for !ok || (n > 0 && records == nil) {
		records = make([]runtime.BlockProfileRecord, n+50)
		n, ok = read(records)
	}
	out := map[pcStack][]int64{}
	for _, r := range records[:min(n, len(records))] {
		v := out[r.Stack0]
		if v == nil {
			v = make([]int64, 2)
			out[r.Stack0] = v
		}
		v[0] += r.Count
		v[1] += int64(float64(r.Cycles) / perSecond * 1e9)
	}
	return out
}
