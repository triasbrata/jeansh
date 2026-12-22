package main

import (
	"sync"
	"testing"
	"time"
)

// A meta rewritten by its relay is never unreadable to someone listing the
// agents: on Windows a reader can meet the file mid-replace.
func TestMetaStaysReadableWhileItIsRewritten(t *testing.T) {
	dir := t.TempDir()
	m := &meta{Ws: "w", Tab: "t", State: "running"}
	if err := writeMeta(dir, m); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	stop := make(chan struct{})
	wg.Add(1)
	go func() {
		defer wg.Done()
		for {
			select {
			case <-stop:
				return
			default:
			}
			if err := writeMeta(dir, m); err != nil {
				t.Errorf("write: %v", err)
				return
			}
		}
	}()
	reads, failed := 0, 0
	var last error
	for end := time.Now().Add(2 * time.Second); time.Now().Before(end); reads++ {
		if _, err := readMeta(dir); err != nil {
			failed, last = failed+1, err
		}
	}
	close(stop)
	wg.Wait()
	if failed > 0 {
		t.Errorf("%d of %d reads failed, last: %v", failed, reads, last)
	}
}
