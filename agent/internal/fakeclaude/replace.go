package main

import (
	"os"
	"runtime"
	"time"
)

// replaceFile puts b at path by a rename, so that a reader never sees half.
// Windows refuses a rename over a file somebody has open for that moment, so
// it is tried again, as the helper's own writeFileAtomic does.
func replaceFile(path string, b []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	err := os.Rename(tmp, path)
	for i := 0; err != nil && runtime.GOOS == "windows" && i < 100; i++ {
		time.Sleep(10 * time.Millisecond)
		err = os.Rename(tmp, path)
	}
	return err
}
