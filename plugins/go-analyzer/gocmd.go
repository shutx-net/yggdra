package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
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
