//go:build !darwin

package main

import (
	"io/fs"
	"time"
)

// createdAt is only good enough for the tests. The server is for a Mac.
func createdAt(info fs.FileInfo) time.Time {
	return info.ModTime()
}
