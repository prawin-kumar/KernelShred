package shred

import (
	"crypto/rand"
	"io"
	"os"
)

const passes = 3

func Shred(path string) error {
	if err := overwritePasses(path); err != nil {
		return err
	}
	return os.Remove(path)
}

func overwritePasses(path string) error {
	f, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil {
		return err
	}

	size := info.Size()
	for i := 0; i < passes; i++ {
		if _, err := f.Seek(0, io.SeekStart); err != nil {
			return err
		}
		if size > 0 {
			if _, err := io.CopyN(f, rand.Reader, size); err != nil {
				return err
			}
		}
		if err := f.Sync(); err != nil {
			return err
		}
	}
	return nil
}
