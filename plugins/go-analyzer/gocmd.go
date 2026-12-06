package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"go/version"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// goExitError is the error of a go command that started and exited with a
// non-zero status.
type goExitError struct {
	args   []string
	code   int
	stderr string
}

func (e *goExitError) Error() string {
	if e.stderr == "" {
		return fmt.Sprintf("go %s: exit status %d", strings.Join(e.args, " "), e.code)
	}
	return fmt.Sprintf("go %s: exit status %d: %s", strings.Join(e.args, " "), e.code, e.stderr)
}

// lookGo finds the first go command on PATH. A match that PATH reaches through
// a relative directory (exec.ErrDot) counts as not found.
func lookGo() (string, error) {
	path, err := exec.LookPath("go")
	if err != nil {
		if errors.Is(err, exec.ErrDot) {
			return "", errors.New("the go command is only reachable through a relative PATH entry")
		}
		return "", errors.New("no go command found on PATH")
	}
	return path, nil
}

// runGo runs the go command in dir with exactly the environment env and
// returns its standard output. A non-zero exit returns a *goExitError that
// carries the trimmed standard error. When ctx ends, the command is killed:
// the commands that this function runs are short, so they need no chance to
// stop on their own.
func runGo(ctx context.Context, goPath, dir string, env []string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, goPath, args...)
	cmd.Dir = dir
	cmd.Env = env
	cmd.Stdin = nil
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			return nil, &goExitError{
				args:   args,
				code:   exitErr.ExitCode(),
				stderr: strings.TrimSpace(stderr.String()),
			}
		}
		return nil, fmt.Errorf("cannot run go %s: %w", strings.Join(args, " "), err)
	}
	return stdout.Bytes(), nil
}

// userLocations asks the go command where the user keeps the module cache and
// the build cache. It is the only go invocation that sees the analyzer's own
// environment, because that is where the user's settings live. GOTOOLCHAIN is
// local, so the question itself downloads nothing.
func userLocations(ctx context.Context, goPath, root string) (gomodcache, gocache string, err error) {
	env := append(os.Environ(), "GOTOOLCHAIN=local")
	out, err := runGo(ctx, goPath, root, env, "env", "-json", "GOMODCACHE", "GOCACHE")
	if err != nil {
		return "", "", err
	}
	var values map[string]string
	if err := json.Unmarshal(out, &values); err != nil {
		return "", "", fmt.Errorf("cannot decode the output of go env: %w", err)
	}
	return values["GOMODCACHE"], values["GOCACHE"], nil
}

// isolatedEnv returns the whole environment of every go command except the
// location query. HOME and every other variable of the analyzer's environment
// are absent: without HOME the go command finds no configuration directory, so
// it neither reads the user's telemetry mode nor starts a telemetry upload.
// PATH, GOMODCACHE, and GOCACHE are left out when their value is empty.
func isolatedEnv(path, gomodcache, gocache, goos, goarch string) []string {
	env := make([]string, 0, 11)
	for _, kv := range [][2]string{
		{"PATH", path},
		{"GOMODCACHE", gomodcache},
		{"GOCACHE", gocache},
	} {
		if kv[1] != "" {
			env = append(env, kv[0]+"="+kv[1])
		}
	}
	return append(env,
		"GOENV=off",
		"GOOS="+goos,
		"GOARCH="+goarch,
		"GOWORK=off",
		"GOPROXY=off",
		"GOTOOLCHAIN=local",
		"CGO_ENABLED=0",
		"GOPACKAGESDRIVER=off",
	)
}

// isolatedInfo asks the isolated go command for GOROOT and GOVERSION. The
// version recorded in the header is the one that this command reports, never
// the version of the toolchain that built the analyzer.
func isolatedInfo(ctx context.Context, goPath, root string, env []string) (goroot, goVersion string, err error) {
	out, err := runGo(ctx, goPath, root, env, "env", "-json", "GOROOT", "GOVERSION")
	if err != nil {
		return "", "", err
	}
	var values map[string]string
	if err := json.Unmarshal(out, &values); err != nil {
		return "", "", fmt.Errorf("cannot decode the output of go env: %w", err)
	}
	goroot, goVersion = values["GOROOT"], values["GOVERSION"]
	if goroot == "" || goVersion == "" {
		return "", "", errors.New("go env reported no GOROOT or GOVERSION")
	}
	return goroot, goVersion, nil
}

// newerReleaseError says that the go command is of a newer Go language version
// than the Go that built the analyzer.
type newerReleaseError struct{ goVersion, builtWith string }

func (e *newerReleaseError) Error() string {
	return fmt.Sprintf("the go command reports %s, a newer Go release than %s, which built the analyzer; "+
		"the analyzer's type checker may not read code written for that release; "+
		"put a go command of Go %s or older first on PATH",
		e.goVersion, e.builtWith, strings.TrimPrefix(version.Lang(firstField(e.builtWith)), "go"))
}

// unknownReleaseError says that the GOVERSION of the go command does not start
// with a Go version, as the version of a development build does not.
type unknownReleaseError struct{ goVersion string }

func (e *unknownReleaseError) Error() string {
	return fmt.Sprintf("cannot tell the Go release of the go command from its version %q", e.goVersion)
}

// firstField returns the first space-separated field of s. GOVERSION and
// runtime.Version() can carry more after the version: an experiment as in
// "go1.27.3 X:nodwarf5", or the commit and date of a development build.
func firstField(s string) string {
	fields := strings.Fields(s)
	if len(fields) == 0 {
		return ""
	}
	return fields[0]
}

// checkGoRelease refuses a go command of a newer Go language version than the
// Go that built the analyzer (builtWith is its runtime.Version()). Only the
// language version counts (go1.27 for go1.27.3 and go1.27rc1), never the patch
// level.
//
// The analyzer type-checks every package from source with the go/types of the
// Go that built it, while the standard library comes from the GOROOT of the
// user's go command. go/packages gives the type checker the Go version of the
// module, so a module whose go.mod names the newer release gets "package
// requires newer Go version" from go/types for each of its packages. The
// standard library packages carry no module and get no version, so a language
// feature of the newer release that they use is unknown to the older checker
// and becomes errors in them and in what depends on them. A file with a newer
// //go:build go1.N line fails the same way. The analysis would then report
// errors about the tool, not about the user's code, so the analyzer refuses
// instead of guessing which run is affected. The cost: a user of a newer Go
// release needs a go command of the analyzer's release or older first on PATH,
// or an analyzer built with the newer Go.
//
// A builtWith that is not a Go version (a development build of the analyzer)
// has nothing to compare with, so nothing is checked. A goVersion that is not
// one has no release to compare, which is an error.
func checkGoRelease(goVersion, builtWith string) error {
	built := firstField(builtWith)
	if !version.IsValid(built) {
		return nil
	}
	have := firstField(goVersion)
	if !version.IsValid(have) {
		return &unknownReleaseError{goVersion: goVersion}
	}
	if version.Compare(version.Lang(have), version.Lang(built)) > 0 {
		return &newerReleaseError{goVersion: goVersion, builtWith: builtWith}
	}
	return nil
}

// platformError says that the go command does not support the GOOS/GOARCH
// pair of its environment.
type platformError struct{ err error }

func (e *platformError) Error() string { return "unsupported platform: " + e.err.Error() }
func (e *platformError) Unwrap() error { return e.err }

// checkPlatform checks the GOOS/GOARCH pair of env. `go env` accepts any GOOS,
// so the check lists the package unsafe from GOROOT/src instead. Running it
// inside the analyzed module would turn a go.mod that needs a newer Go into a
// failure, where the contract wants a diagnostic. Exit status 2 means that
// the go command does not support the pair, and the result is a
// *platformError. Any other failure, such as a build cache that cannot be
// created (exit status 1), is returned as it is.
func checkPlatform(ctx context.Context, goPath, goroot string, env []string) error {
	_, err := runGo(ctx, goPath, filepath.Join(goroot, "src"), env,
		"list", "-e", "-compiled=true", "-buildvcs=false", "-f", "{{.ImportPath}}", "--", "unsafe")
	var exitErr *goExitError
	if errors.As(err, &exitErr) && exitErr.code == 2 {
		return &platformError{err: err}
	}
	return err
}
