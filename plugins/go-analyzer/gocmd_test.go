package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestIsolatedEnv(t *testing.T) {
	got := isolatedEnv("/bin:/usr/bin", "/m", "/c", "linux", "amd64")
	want := []string{
		"PATH=/bin:/usr/bin",
		"GOMODCACHE=/m",
		"GOCACHE=/c",
		"GOENV=off",
		"GOOS=linux",
		"GOARCH=amd64",
		"GOWORK=off",
		"GOPROXY=off",
		"GOTOOLCHAIN=local",
		"CGO_ENABLED=0",
		"GOPACKAGESDRIVER=off",
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("isolatedEnv =\n%q\nwant\n%q", got, want)
	}

	got = isolatedEnv("", "", "", "js", "wasm")
	want = []string{
		"GOENV=off",
		"GOOS=js",
		"GOARCH=wasm",
		"GOWORK=off",
		"GOPROXY=off",
		"GOTOOLCHAIN=local",
		"CGO_ENABLED=0",
		"GOPACKAGESDRIVER=off",
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("isolatedEnv without locations =\n%q\nwant\n%q", got, want)
	}

	got = isolatedEnv("/bin", "", "/c", "linux", "amd64")
	want = []string{"PATH=/bin", "GOCACHE=/c"}
	if !reflect.DeepEqual(got[:2], want) || len(got) != 10 {
		t.Errorf("isolatedEnv with an empty GOMODCACHE = %q", got)
	}
}

func TestLookGo(t *testing.T) {
	if _, err := lookGo(); err != nil {
		t.Fatalf("lookGo with the test's PATH: %v", err)
	}

	t.Run("not on PATH", func(t *testing.T) {
		t.Setenv("PATH", t.TempDir())
		if path, err := lookGo(); err == nil {
			t.Errorf("lookGo = %q, nil; want an error", path)
		}
	})

	t.Run("relative PATH entry", func(t *testing.T) {
		dir := t.TempDir()
		writeFile(t, filepath.Join(dir, "go"), "#!/bin/sh\n")
		if err := os.Chmod(filepath.Join(dir, "go"), 0o755); err != nil {
			t.Fatal(err)
		}
		t.Chdir(dir)
		t.Setenv("PATH", ".")
		if path, err := lookGo(); err == nil {
			t.Errorf("lookGo = %q, nil; want an error", path)
		}
	})
}

func TestRunGoErrors(t *testing.T) {
	goPath, err := lookGo()
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	env := isolatedEnv(os.Getenv("PATH"), "", "", "linux", "amd64")

	_, err = runGo(context.Background(), goPath, dir, env, "env", "-no-such-flag")
	var exitErr *goExitError
	if !errors.As(err, &exitErr) || exitErr.code == 0 || exitErr.stderr == "" {
		t.Errorf("a failing go command gave %#v; want a *goExitError with a code and stderr", err)
	}

	_, err = runGo(context.Background(), filepath.Join(dir, "no-such-go"), dir, env, "env")
	if err == nil || errors.As(err, &exitErr) {
		t.Errorf("a go command that cannot start gave %#v; want a plain error", err)
	}
}

// realGoEnv returns the real go command, the module directory, and the
// isolated environment of the host platform for the tests of this file.
func realGoEnv(t *testing.T, goos, goarch string) (goPath, root string, env []string) {
	t.Helper()
	root = newModule(t, "module example.com/m\n\ngo 1.27.0\n")
	goPath, env = realGoEnvIn(t, root, goos, goarch)
	return goPath, root, env
}

// realGoEnvIn returns the real go command and the isolated environment of a
// platform for the module in root, whose go.mod the go command must accept.
func realGoEnvIn(t *testing.T, root, goos, goarch string) (goPath string, env []string) {
	t.Helper()
	goPath, err := lookGo()
	if err != nil {
		t.Fatal(err)
	}
	gomodcache, gocache, err := userLocations(context.Background(), goPath, root)
	if err != nil {
		t.Fatal(err)
	}
	return goPath, isolatedEnv(os.Getenv("PATH"), gomodcache, gocache, goos, goarch)
}

func TestUserLocationsAndIsolatedInfo(t *testing.T) {
	goPath, root, env := realGoEnv(t, "linux", "amd64")
	gomodcache, gocache, err := userLocations(context.Background(), goPath, root)
	if err != nil {
		t.Fatal(err)
	}
	if !filepath.IsAbs(gomodcache) || !filepath.IsAbs(gocache) {
		t.Errorf("userLocations = %q, %q; want absolute paths", gomodcache, gocache)
	}

	goroot, goVersion, err := isolatedInfo(context.Background(), goPath, root, env)
	if err != nil {
		t.Fatal(err)
	}
	if !filepath.IsAbs(goroot) || goVersion == "" {
		t.Errorf("isolatedInfo = %q, %q; want an absolute GOROOT and a version", goroot, goVersion)
	}
	if _, err := os.Stat(filepath.Join(goroot, "src")); err != nil {
		t.Errorf("GOROOT has no src: %v", err)
	}
}

func TestIsolatedInfoFailure(t *testing.T) {
	goPath, root, env := realGoEnv(t, "linux", "amd64")
	// A directory that does not exist keeps the go command from starting.
	if _, _, err := isolatedInfo(context.Background(), goPath, filepath.Join(root, "no-such-dir"), env); err == nil {
		t.Error("isolatedInfo in a directory that does not exist succeeded")
	}
}

func TestCheckPlatform(t *testing.T) {
	goPath, root, env := realGoEnv(t, "linux", "amd64")
	goroot, _, err := isolatedInfo(context.Background(), goPath, root, env)
	if err != nil {
		t.Fatal(err)
	}

	for _, p := range []struct{ goos, goarch string }{
		{"linux", "amd64"},
		{"js", "wasm"},
	} {
		env := isolatedEnv(os.Getenv("PATH"), "", "", p.goos, p.goarch)
		if err := checkPlatform(context.Background(), goPath, goroot, env); err != nil {
			t.Errorf("checkPlatform(%s/%s) = %v; want nil", p.goos, p.goarch, err)
		}
	}
	for _, p := range []struct{ goos, goarch string }{
		{"windows", "riscv64"},
		{"foo", "amd64"},
	} {
		env := isolatedEnv(os.Getenv("PATH"), "", "", p.goos, p.goarch)
		err := checkPlatform(context.Background(), goPath, goroot, env)
		var perr *platformError
		if !errors.As(err, &perr) {
			t.Errorf("checkPlatform(%s/%s) = %v; want a *platformError", p.goos, p.goarch, err)
		}
	}

	// A GOROOT without a src directory is not a statement about the platform.
	err = checkPlatform(context.Background(), goPath, filepath.Join(root, "no-goroot"), env)
	var perr *platformError
	if err == nil || errors.As(err, &perr) {
		t.Errorf("checkPlatform with a missing GOROOT = %v; want a plain error", err)
	}

	// Neither is a build cache that cannot be created, where go list exits
	// with status 1.
	notADir := filepath.Join(t.TempDir(), "file")
	writeFile(t, notADir, "")
	env = isolatedEnv(os.Getenv("PATH"), "", notADir, "linux", "amd64")
	err = checkPlatform(context.Background(), goPath, goroot, env)
	if err == nil || errors.As(err, &perr) {
		t.Errorf("checkPlatform with an unusable GOCACHE = %v; want a plain error", err)
	}
}

func TestCheckGoRelease(t *testing.T) {
	const built = "go1.27.3"
	const devel = "devel go1.28-abcdef Tue Nov 3 2026"

	accepted := []string{
		"go1.27.3", "go1.27.0", "go1.27.9", "go1.27rc1", "go1.27.3 X:nodwarf5",
		"go1.26.5", "go1.21.0",
	}
	for _, v := range accepted {
		if err := checkGoRelease(v, built); err != nil {
			t.Errorf("checkGoRelease(%q, %q) = %v; want nil", v, built, err)
		}
	}

	for _, v := range []string{"go1.28.0", "go1.28rc1", "go1.30", "go1.99.0"} {
		err := checkGoRelease(v, built)
		var newer *newerReleaseError
		if !errors.As(err, &newer) {
			t.Errorf("checkGoRelease(%q, %q) = %v; want a *newerReleaseError", v, built, err)
			continue
		}
		for _, want := range []string{v, built, "newer Go release", "type checker", "Go 1.27 or older", "PATH"} {
			if !strings.Contains(err.Error(), want) {
				t.Errorf("checkGoRelease(%q, %q) = %q; want it to contain %q", v, built, err, want)
			}
		}
	}

	for _, v := range []string{devel, "bad", ""} {
		err := checkGoRelease(v, built)
		var unknown *unknownReleaseError
		if !errors.As(err, &unknown) {
			t.Errorf("checkGoRelease(%q, %q) = %v; want a *unknownReleaseError", v, built, err)
			continue
		}
		if !strings.Contains(err.Error(), "cannot tell the Go release of the go command from its version") ||
			!strings.Contains(err.Error(), fmt.Sprintf("%q", v)) {
			t.Errorf("checkGoRelease(%q, %q) = %q", v, built, err)
		}
	}

	// An analyzer from a development build has no release to compare with.
	for _, v := range append([]string{"go1.28.0", "go1.99.0", "bad", ""}, accepted...) {
		if err := checkGoRelease(v, devel); err != nil {
			t.Errorf("checkGoRelease(%q, %q) = %v; want nil", v, devel, err)
		}
	}
}
