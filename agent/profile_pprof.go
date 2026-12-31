package main

import (
	"encoding/binary"
	"math"
	"runtime"
	"slices"
	"time"
)

// The pprof files a profiling build (profile_on.go) writes itself. Go's own
// heap, mutex and block profiles count from the start of the program, and
// Pyroscope adds every upload up, so what goes up is the difference since the
// last one.

// pcStack is one call stack as runtime's profile records give it.
type pcStack = [32]uintptr

// sinceLast is now less what prev holds, in the first `counted` values of each
// stack (the rest are what is so right now), and leaves now in prev. A stack
// with nothing to say is left out.
func sinceLast(prev, now map[pcStack][]int64, counted int) map[pcStack][]int64 {
	out := map[pcStack][]int64{}
	for k, v := range now {
		d := slices.Clone(v)
		if p := prev[k]; p != nil {
			for i := range counted {
				d[i] = max(0, d[i]-p[i])
			}
		}
		prev[k] = v
		if slices.ContainsFunc(d, func(x int64) bool { return x != 0 }) {
			out[k] = d
		}
	}
	return out
}

// scaleHeap makes up for the allocations the sampler did not see, as
// runtime/pprof does for its own heap profile.
func scaleHeap(count, size, rate int64) (int64, int64) {
	if count == 0 || size == 0 {
		return 0, 0
	}
	if rate <= 1 {
		return count, size
	}
	scale := 1 / (1 - math.Exp(-float64(size)/float64(count)/float64(rate)))
	return int64(float64(count) * scale), int64(float64(size) * scale)
}

// pb is as much of protobuf as a pprof file needs.
type pb []byte

func (p *pb) varint(field int, v uint64) {
	*p = binary.AppendUvarint(binary.AppendUvarint(*p, uint64(field)<<3), v)
}

func (p *pb) bytes(field int, v []byte) {
	*p = binary.AppendUvarint(binary.AppendUvarint(*p, uint64(field)<<3|2), uint64(len(v)))
	*p = append(*p, v...)
}

// encodePprof is a profile.proto of samples, whose values are of types (name
// and unit), with the function names in it. Field numbers are profile.proto's.
func encodePprof(types [][2]string, samples map[pcStack][]int64, from time.Time, took time.Duration) []byte {
	var out pb
	table := []string{""}
	index := map[string]uint64{"": 0}
	str := func(s string) uint64 {
		i, ok := index[s]
		if !ok {
			i = uint64(len(table))
			index[s] = i
			table = append(table, s)
		}
		return i
	}
	for _, t := range types {
		var v pb
		v.varint(1, str(t[0]))
		v.varint(2, str(t[1]))
		out.bytes(1, v)
	}
	functions := map[[2]string]uint64{}
	locations := map[uintptr]uint64{}
	location := func(pc uintptr) uint64 {
		if id, ok := locations[pc]; ok {
			return id
		}
		id := uint64(len(locations) + 1)
		locations[pc] = id
		var loc pb
		loc.varint(1, id)
		frames := runtime.CallersFrames([]uintptr{pc})
		for {
			f, more := frames.Next()
			key := [2]string{f.Function, f.File}
			fid, ok := functions[key]
			if !ok {
				fid = uint64(len(functions) + 1)
				functions[key] = fid
				var fn pb
				fn.varint(1, fid)
				fn.varint(2, str(f.Function))
				fn.varint(4, str(f.File))
				out.bytes(5, fn)
			}
			var line pb
			line.varint(1, fid)
			line.varint(2, uint64(f.Line))
			loc.bytes(4, line)
			if !more {
				break
			}
		}
		out.bytes(4, loc)
		return id
	}
	for stack, values := range samples {
		var s pb
		for _, pc := range stack {
			if pc == 0 {
				break
			}
			s.varint(1, location(pc))
		}
		for _, v := range values {
			s.varint(2, uint64(v))
		}
		out.bytes(2, s)
	}
	for _, s := range table {
		out.bytes(6, []byte(s))
	}
	out.varint(9, uint64(from.UnixNano()))
	out.varint(10, uint64(took))
	return out
}
