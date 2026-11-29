package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"golang.org/x/mod/modfile"
	"golang.org/x/mod/module"
)

// findModule looks for the module that contains dir, which must be absolute
// and cleaned. It checks dir, then each parent up to the filesystem root, and
// stops at the first directory that holds a go.mod that exists and is not a
// directory, as the go command does. go.work files play no part, because the
// analyzer always runs the go command with GOWORK=off.
//
// The go.mod is read with modfile.ParseLax, which skips directives it does not
// know. A go.mod written for a newer Go therefore still yields its module
// path, and the go command reports the real problem as a diagnostic.
func findModule(dir string) (root, modulePath string, err error) {
	for d := dir; ; {
		path := filepath.Join(d, "go.mod")
		info, statErr := os.Stat(path)
		switch {
		case statErr == nil && !info.IsDir():
			modulePath, err := readModulePath(path)
			if err != nil {
				return "", "", err
			}
			return d, modulePath, nil
		case statErr == nil, errors.Is(statErr, fs.ErrNotExist):
			// A directory named go.mod, or no go.mod here: keep looking.
		default:
			return "", "", fmt.Errorf("cannot check for a go.mod: %w", statErr)
		}
		parent := filepath.Dir(d)
		if parent == d {
			return "", "", fmt.Errorf("no go.mod found in %s or any parent directory", dir)
		}
		d = parent
	}
}

func readModulePath(path string) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", fmt.Errorf("cannot read go.mod: %w", err)
	}
	f, err := modfile.ParseLax(path, data, nil)
	if err != nil {
		return "", fmt.Errorf("cannot parse go.mod: %w", err)
	}
	if f.Module == nil {
		return "", fmt.Errorf("%s has no module directive", path)
	}
	modulePath := f.Module.Mod.Path
	switch {
	case modulePath == "":
		return "", fmt.Errorf("%s has an empty module path", path)
	case !utf8.ValidString(modulePath):
		return "", fmt.Errorf("%s has a module path that is not valid UTF-8", path)
	case strings.ContainsRune(modulePath, 0):
		return "", fmt.Errorf("%s has a module path that contains U+0000", path)
	}
	// The go command rejects such a module path too, and the header must not
	// carry one: it could be an absolute path.
	if err := module.CheckImportPath(modulePath); err != nil {
		return "", fmt.Errorf("%s has an invalid module path: %w", path, err)
	}
	return modulePath, nil
}
