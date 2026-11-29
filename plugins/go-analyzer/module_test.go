package main

import (
	"os"
	"path/filepath"
	"testing"
)

// writeFile writes a file and creates its directories.
func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// skipIfGoModAbove skips the test when a go.mod above dir would be found
// instead of the absence that the test needs.
func skipIfGoModAbove(t *testing.T, dir string) {
	t.Helper()
	for d := dir; ; d = filepath.Dir(d) {
		if info, err := os.Stat(filepath.Join(d, "go.mod")); err == nil && !info.IsDir() {
			t.Skipf("%s has a go.mod", d)
		}
		if filepath.Dir(d) == d {
			return
		}
	}
}

func TestFindModule(t *testing.T) {
	top := t.TempDir()
	writeFile(t, filepath.Join(top, "go.mod"), "module example.com/outer\n\ngo 1.27.0\n")
	writeFile(t, filepath.Join(top, "a", "b", "file.go"), "package b\n")
	writeFile(t, filepath.Join(top, "nested", "go.mod"), "module example.com/outer/nested\n\ngo 1.27.0\n")
	writeFile(t, filepath.Join(top, "nested", "pkg", "file.go"), "package pkg\n")
	// A directory named go.mod is not a go.mod.
	if err := os.MkdirAll(filepath.Join(top, "dirmod", "go.mod"), 0o755); err != nil {
		t.Fatal(err)
	}
	// An unknown directive and a Go version that no go command has.
	writeFile(t, filepath.Join(top, "future", "go.mod"), "module example.com/future\n\ngo 1.999\n\nfuture-directive foo bar\n")

	tests := []struct {
		name       string
		dir        string
		wantRoot   string
		wantModule string
	}{
		{"root", top, top, "example.com/outer"},
		{"subdirectory", filepath.Join(top, "a", "b"), top, "example.com/outer"},
		{"nested module root", filepath.Join(top, "nested"), filepath.Join(top, "nested"), "example.com/outer/nested"},
		{"inside a nested module", filepath.Join(top, "nested", "pkg"), filepath.Join(top, "nested"), "example.com/outer/nested"},
		{"go.mod that is a directory is skipped", filepath.Join(top, "dirmod"), top, "example.com/outer"},
		{"unknown directive and newer Go", filepath.Join(top, "future"), filepath.Join(top, "future"), "example.com/future"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			root, modulePath, err := findModule(tt.dir)
			if err != nil {
				t.Fatal(err)
			}
			if root != tt.wantRoot || modulePath != tt.wantModule {
				t.Errorf("findModule(%q) = %q, %q; want %q, %q", tt.dir, root, modulePath, tt.wantRoot, tt.wantModule)
			}
		})
	}
}

func TestFindModuleErrors(t *testing.T) {
	tests := []struct {
		name  string
		gomod string
	}{
		{"unparsable", "module \"unterminated\n"},
		{"unbalanced block", "module example.com/a\n\nrequire (\n"},
		{"no module directive", "go 1.27.0\n"},
		{"empty", ""},
		{"empty module path", "module \"\"\n"},
		{"NUL in the module path", "module \"a\\x00b\"\n"},
		{"invalid UTF-8 in the module path", "module \"a\\xffb\"\n"},
		{"absolute module path", "module /home/someone/secret\n"},
		{"relative module path", "module ./a\n"},
		{"space in the module path", "module \"a b\"\n"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := t.TempDir()
			writeFile(t, filepath.Join(dir, "go.mod"), tt.gomod)
			if root, modulePath, err := findModule(dir); err == nil {
				t.Errorf("findModule = %q, %q, nil; want an error", root, modulePath)
			}
		})
	}

	t.Run("no go.mod", func(t *testing.T) {
		dir := t.TempDir()
		skipIfGoModAbove(t, dir)
		if root, modulePath, err := findModule(dir); err == nil {
			t.Errorf("findModule = %q, %q, nil; want an error", root, modulePath)
		}
	})
}
