package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// The registry entry is written twice, 30 ms apart, while the presend hook
// reads it every 50 ms; Windows refuses a rename over a file that is open.
func TestReplaceFileWhileItIsRead(t *testing.T) {
	p := filepath.Join(t.TempDir(), "1.json")
	if err := os.WriteFile(p, []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(p)
	if err != nil {
		t.Fatal(err)
	}
	time.AfterFunc(50*time.Millisecond, func() { f.Close() })
	defer f.Close()
	if err := replaceFile(p, []byte("new")); err != nil {
		t.Fatalf("not replaced while read: %v", err)
	}
	if b, _ := os.ReadFile(p); string(b) != "new" {
		t.Fatalf("still %q", b)
	}
}
