package shred_test

import (
	"os"
	"path/filepath"
	"testing"

	"shred"
)

func TestShred_DeletesFile(t *testing.T) {
	path := tmpFile(t, []byte("sensitive credential"))

	if err := shred.Shred(path); err != nil {
		t.Fatalf("Shred returned unexpected error: %v", err)
	}
	assertGone(t, path)
}

func TestShred_ContentOverwritten(t *testing.T) {
	original := []byte("TOP SECRET: password=hunter2")
	path := tmpFile(t, original)

	if err := shred.Shred(path); err != nil {
		t.Fatalf("Shred returned unexpected error: %v", err)
	}

	assertGone(t, path)

	if data, err := os.ReadFile(path); err == nil {
		if string(data) == string(original) {
			t.Fatal("file still contains original plaintext after Shred")
		}
	}
}

func TestShred_EmptyFile(t *testing.T) {
	path := tmpFile(t, nil)

	if err := shred.Shred(path); err != nil {
		t.Fatalf("Shred on empty file returned error: %v", err)
	}
	assertGone(t, path)
}

func TestShred_BinaryFile(t *testing.T) {
	data := make([]byte, 4096)
	for i := range data {
		data[i] = byte(i % 256)
	}
	path := tmpFile(t, data)

	if err := shred.Shred(path); err != nil {
		t.Fatalf("Shred on binary file returned error: %v", err)
	}
	assertGone(t, path)
}

func TestShred_FileNotExist(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "does_not_exist")

	err := shred.Shred(missing)
	if err == nil {
		t.Fatal("expected error for non-existent path, got nil")
	}
}

func TestShred_IsDirectory(t *testing.T) {
	dir := t.TempDir()

	err := shred.Shred(dir)
	if err == nil {
		t.Fatal("expected error when path is a directory, got nil")
	}
}

func TestShred_NoWritePermission(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("running as root — DAC permission checks are bypassed")
	}

	path := tmpFile(t, []byte("locked content"))
	if err := os.Chmod(path, 0400); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(path, 0600) })

	err := shred.Shred(path)
	if err == nil {
		t.Fatal("expected error for read-only file, got nil")
	}
}

func TestShred_MultipleFiles(t *testing.T) {
	paths := []string{
		tmpFile(t, []byte("file one")),
		tmpFile(t, []byte("file two")),
		tmpFile(t, []byte("file three")),
	}

	for _, p := range paths {
		if err := shred.Shred(p); err != nil {
			t.Fatalf("Shred(%q) returned error: %v", p, err)
		}
		assertGone(t, p)
	}
}

func tmpFile(t *testing.T, content []byte) string {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "shred_test_*")
	if err != nil {
		t.Fatal(err)
	}
	if len(content) > 0 {
		if _, err := f.Write(content); err != nil {
			t.Fatal(err)
		}
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	return f.Name()
}

func assertGone(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("expected %q to be deleted, but it still exists", path)
	}
}
