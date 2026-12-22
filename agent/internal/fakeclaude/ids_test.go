package main

import "testing"

// Windows' clock moves in steps far longer than two tool calls take, so an id
// made from the time alone was given twice, and the relay paired the first
// call's answer with the second call's input.
func TestIDsNeverRepeat(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < 10000; i++ {
		id := uniqueID("toolu_")
		if seen[id] {
			t.Fatalf("%s given twice, at %d", id, i)
		}
		seen[id] = true
	}
}
