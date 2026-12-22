package main

import (
	"fmt"
	"sync/atomic"
	"time"
)

var idN atomic.Uint64

// uniqueID is prefix, the time (so ids differ between runs of the fake) and a
// count (so they differ within one, however coarse the clock).
func uniqueID(prefix string) string {
	return fmt.Sprintf("%s%d_%d", prefix, time.Now().UnixNano(), idN.Add(1))
}
