package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"go/version"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"runtime"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

const plainGoMod = "module example.com/plain\n\ngo 1.27.0\n"

// runCLI runs the analyzer with the arguments and returns the exit status and
// what it wrote to stdout and stderr.
func runCLI(args ...string) (code int, stdout, stderr string) {
	var out, errOut bytes.Buffer
	code = run(context.Background(), args, &out, &errOut)
	return code, out.String(), errOut.String()
}

// newModule returns a temporary directory with a go.mod.
func newModule(t *testing.T, gomod string) string {
	t.Helper()
	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "go.mod"), gomod)
	return dir
}

// hostGoVersion returns the GOVERSION that the go command on PATH reports.
func hostGoVersion(t *testing.T) string {
	t.Helper()
	cmd := exec.Command("go", "env", "GOVERSION")
	cmd.Dir = t.TempDir()
	cmd.Env = append(os.Environ(), "GOTOOLCHAIN=local")
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("go env GOVERSION: %v", err)
	}
	return strings.TrimSpace(string(out))
}

// emptyStream is the stream of a module without packages.
func emptyStream(module, goVersion, goos, goarch, buildTags string) string {
	return `{"type":"header","schema_version":0,"analyzer":{"name":"go","version":"` + analyzerVersion + `"},"context":{` +
		fmt.Sprintf(`"build_tags":%s,"cgo_enabled":false,"downloads":false,"go_version":%q,"goarch":%q,"goos":%q,"module":%q`,
			buildTags, goVersion, goarch, goos, module) +
		`}}` + "\n" +
		`{"type":"complete","nodes":0,"edges":0,"diagnostics":0}` + "\n"
}

// requireOneLine checks that stderr is exactly one non-empty line.
func requireOneLine(t *testing.T, stderr string) {
	t.Helper()
	if stderr == "" || strings.Count(stderr, "\n") != 1 || !strings.HasSuffix(stderr, "\n") {
		t.Errorf("stderr = %q, want exactly one line", stderr)
	}
}

// fakeGo puts a go command that runs the shell script first on PATH, and only
// it: the script can use shell built-ins only.
func fakeGo(t *testing.T, script string) {
	t.Helper()
	if _, err := os.Stat("/bin/sh"); err != nil {
		t.Skip("no /bin/sh")
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "go")
	writeFile(t, path, "#!/bin/sh\n"+script)
	if err := os.Chmod(path, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir)
}

func TestRunPlainModule(t *testing.T) {
	dir := newModule(t, plainGoMod)
	code, stdout, stderr := runCLI(dir)
	if code != 0 || stderr != "" {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}
	// The default platform is the one that this test checks.
	want := emptyStream("example.com/plain", hostGoVersion(t), runtime.GOOS, runtime.GOARCH, "[]")
	if stdout != want {
		t.Errorf("stdout =\n%s\nwant\n%s", stdout, want)
	}
}

func TestVersionFlag(t *testing.T) {
	code, stdout, stderr := runCLI("-version")
	want := "go-analyzer " + analyzerVersion + " (built with " + runtime.Version() + ")\n"
	if code != 0 || stdout != want || stderr != "" {
		t.Errorf("-version: exit = %d, stdout = %q, stderr = %q; want 0, %q, and nothing", code, stdout, stderr, want)
	}

	// -version stands alone: with a directory or any other flag it is an
	// invalid argument, and nothing reaches stdout.
	dir := newModule(t, plainGoMod)
	for _, args := range [][]string{
		{"-version", dir},
		{"-version", "-goos", "linux"},
		{"-goarch", "amd64", "-version"},
		{"-tags", "alpha", "-version"},
		{"-version", "-version", dir},
	} {
		code, stdout, stderr := runCLI(args...)
		if code != 2 || stdout != "" {
			t.Errorf("%v: exit = %d, stdout = %q; want 2 and nothing", args, code, stdout)
		}
		requireOneLine(t, stderr)
	}
}

// TestVersionMatchesRepository keeps analyzerVersion from being a second
// source of the number: go:embed cannot reach VERSION, which lies outside this
// module, so the constant is a copy, and this test compares the two.
func TestVersionMatchesRepository(t *testing.T) {
	data, err := os.ReadFile("../../VERSION")
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.TrimSpace(string(data)); got != analyzerVersion {
		t.Errorf("VERSION is %q but analyzerVersion is %q: change them together (docs/development.md, Version)", got, analyzerVersion)
	}
	if schemaVersion == 0 && !strings.HasPrefix(analyzerVersion, "0.") {
		t.Errorf("analyzerVersion is %q: while schema_version is 0 the release is of the 0.x series", analyzerVersion)
	}
}

func TestRunFlags(t *testing.T) {
	dir := newModule(t, plainGoMod)
	code, stdout, stderr := runCLI("-goos", "linux", "-goarch", "amd64", "-tags", "zeta,alpha,zeta", dir)
	if code != 0 || stderr != "" {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}
	want := emptyStream("example.com/plain", hostGoVersion(t), "linux", "amd64", `["alpha","zeta"]`)
	if stdout != want {
		t.Errorf("stdout =\n%s\nwant\n%s", stdout, want)
	}

	// The same flags in the other form, and an explicitly empty value is the
	// default.
	code, stdout2, _ := runCLI("-goos=linux", "-goarch=amd64", "-tags=alpha,zeta", dir)
	if code != 0 || stdout2 != stdout {
		t.Errorf("-flag=value gave exit %d and\n%s", code, stdout2)
	}
	code, stdout3, _ := runCLI("-goos=", "-goarch=", "-tags=", dir)
	if code != 0 || stdout3 != emptyStream("example.com/plain", hostGoVersion(t), runtime.GOOS, runtime.GOARCH, "[]") {
		t.Errorf("empty flag values gave exit %d and\n%s", code, stdout3)
	}
}

func TestRunSubdirectoryAndNestedModule(t *testing.T) {
	top := newModule(t, "module example.com/outer\n\ngo 1.27.0\n")
	writeFile(t, filepath.Join(top, "a", "b", "x.go"), "package b\n")
	writeFile(t, filepath.Join(top, "nested", "go.mod"), "module example.com/outer/nested\n\ngo 1.27.0\n")
	writeFile(t, filepath.Join(top, "nested", "sub", "y.go"), "package sub\n")
	args := []string{"-goos", "linux", "-goarch", "amd64"}

	code, atRoot, stderr := runCLI(append(args, top)...)
	if code != 0 || stderr != "" {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}
	code, atSub, stderr := runCLI(append(args, filepath.Join(top, "a", "b"))...)
	if code != 0 || stderr != "" {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}
	if atSub != atRoot {
		t.Errorf("a subdirectory gave\n%s\nthe root gave\n%s", atSub, atRoot)
	}
	if !strings.Contains(atRoot, `"module":"example.com/outer"`) {
		t.Errorf("unexpected module in\n%s", atRoot)
	}

	// A relative directory works as well as an absolute one.
	t.Chdir(filepath.Join(top, "a"))
	code, relative, stderr := runCLI(append(args, "b")...)
	if code != 0 || stderr != "" || relative != atRoot {
		t.Errorf("a relative directory gave exit %d, stderr %q, and\n%s", code, stderr, relative)
	}

	for _, dir := range []string{filepath.Join(top, "nested"), filepath.Join(top, "nested", "sub")} {
		code, nested, stderr := runCLI(append(args, dir)...)
		if code != 0 || stderr != "" {
			t.Fatalf("%s: exit = %d, stderr = %q", dir, code, stderr)
		}
		if !strings.Contains(nested, `"module":"example.com/outer/nested"`) || nested == atRoot {
			t.Errorf("%s: a nested module is its own root:\n%s", dir, nested)
		}
	}
}

func TestRunThroughSymbolicLinks(t *testing.T) {
	top := newModule(t, "module example.com/outer\n\ngo 1.27.0\n")
	writeFile(t, filepath.Join(top, "a", "x.go"), "package a\n")
	args := []string{"-goos", "linux", "-goarch", "amd64"}
	code, want, stderr := runCLI(append(args, top)...)
	if code != 0 || stderr != "" {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}

	// The go command reports the real path of the directory it runs in, so the
	// analyzer's root is the real path as well, and the module is the one that
	// the real directory is in, not the one that the link is in.
	links := t.TempDir()
	for name, target := range map[string]string{
		"to-root": top,
		"to-sub":  filepath.Join(top, "a"),
	} {
		if err := os.Symlink(target, filepath.Join(links, name)); err != nil {
			t.Skipf("no symbolic links: %v", err)
		}
		code, got, stderr := runCLI(append(args, filepath.Join(links, name))...)
		if code != 0 || stderr != "" || got != want {
			t.Errorf("%s: exit = %d, stderr = %q, stdout =\n%s\nwant\n%s", name, code, stderr, got, want)
		}
	}

	// A link to a directory with no go.mod above its real path fails, even
	// though a go.mod may lie above the link.
	skipIfGoModAbove(t, links)
	writeFile(t, filepath.Join(links, "go.mod"), plainGoMod)
	lone := t.TempDir()
	if err := os.Symlink(lone, filepath.Join(links, "to-lone")); err != nil {
		t.Skipf("no symbolic links: %v", err)
	}
	if code, stdout, _ := runCLI(append(args, filepath.Join(links, "to-lone"))...); code != 1 || stdout != "" {
		t.Errorf("a link to a directory outside every module: exit = %d, stdout = %q; want 1 and nothing", code, stdout)
	}
}

func TestRunModuleThatNeedsANewerGo(t *testing.T) {
	dir := newModule(t, "module example.com/future\n\ngo 1.999\n\nfuture-directive foo bar\n")
	code, stdout, stderr := runCLI("-goos", "linux", "-goarch", "amd64", dir)
	if code != 0 || stderr != "" {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}
	// The go command fails before it lists a package. The stream is complete,
	// has no nodes, and says what failed in one error without a loc.
	lines := strings.SplitAfter(stdout, "\n")
	if len(lines) != 4 || lines[3] != "" {
		t.Fatalf("stdout has %d lines, want 3:\n%s", len(lines)-1, stdout)
	}
	if want := emptyStream("example.com/future", hostGoVersion(t), "linux", "amd64", "[]"); lines[0] != strings.SplitAfter(want, "\n")[0] {
		t.Errorf("header = %s", lines[0])
	}
	if !strings.HasPrefix(lines[1], `{"type":"diagnostic","severity":"error","message":"`) ||
		!strings.Contains(lines[1], "go.mod requires go >= 1.999") || strings.Contains(lines[1], `"loc"`) {
		t.Errorf("diagnostic = %s", lines[1])
	}
	if want := `{"type":"complete","nodes":0,"edges":0,"diagnostics":1}` + "\n"; lines[2] != want {
		t.Errorf("complete = %s", lines[2])
	}
}

// interruptedLine is the one line that an analyzer writes to stderr when a signal
// stopped it.
const interruptedLine = "go-analyzer: interrupted\n"

// requireInterrupted checks that run ended as a stopped analysis does: status 1,
// nothing on stdout, and the one line that says why on stderr.
func requireInterrupted(t *testing.T, code int, stdout, stderr string) {
	t.Helper()
	if code != exitFailed {
		t.Errorf("exit = %d, want %d", code, exitFailed)
	}
	if stdout != "" {
		t.Errorf("stdout = %q, want nothing", stdout)
	}
	if stderr != interruptedLine {
		t.Errorf("stderr = %q, want %q", stderr, interruptedLine)
	}
}

func TestRunInterrupted(t *testing.T) {
	dir := newModule(t, plainGoMod)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var out, errOut bytes.Buffer
	code := run(ctx, []string{"-goos", "linux", "-goarch", "amd64", dir}, &out, &errOut)
	requireInterrupted(t, code, out.String(), errOut.String())
}

// slowListing puts a go command first on PATH that behaves as the real one, except
// for the listing that go/packages starts: that one creates the file whose path
// the function returns, and then takes 20 seconds, as a go list of a large
// module would, unless it is interrupted. It stops at SIGINT or SIGTERM, as the
// real go command does, and exits with status 130.
func slowListing(t *testing.T) (started string) {
	t.Helper()
	if _, err := os.Stat("/bin/sh"); err != nil {
		t.Skip("no /bin/sh")
	}
	realGo, err := exec.LookPath("go")
	if err != nil {
		t.Fatal(err)
	}
	started = filepath.Join(t.TempDir(), "listing-started")
	script := "#!/bin/sh\n" +
		"case \" $* \" in\n" +
		"*\" -e -json=\"*)\n" +
		"  : > " + shellQuote(started) + "\n" +
		"  sleep 20 &\n" +
		"  child=$!\n" +
		"  trap 'kill \"$child\" 2>/dev/null; exit 130' INT TERM\n" +
		"  wait \"$child\"\n" +
		"  exit 0\n" +
		"  ;;\n" +
		"esac\n" +
		"exec " + shellQuote(realGo) + " \"$@\"\n"
	binDir := t.TempDir()
	writeFile(t, filepath.Join(binDir, "go"), script)
	if err := os.Chmod(filepath.Join(binDir, "go"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return started
}

// cancelWhenCreated cancels when the file exists, and ends when ctx does.
func cancelWhenCreated(ctx context.Context, path string, cancel context.CancelFunc) {
	for ctx.Err() == nil {
		if _, err := os.Stat(path); err == nil {
			cancel()
			return
		}
		time.Sleep(time.Millisecond)
	}
}

// TestRunCancelledDuringLoad cancels the context while go/packages waits for its
// listing. The analyzer must interrupt the listing and end at once, with the
// status and the line of a stopped analysis, and not wait for the 20 seconds
// that the listing takes.
func TestRunCancelledDuringLoad(t *testing.T) {
	started := slowListing(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go cancelWhenCreated(ctx, started, cancel)

	begin := time.Now()
	var out, errOut bytes.Buffer
	code := run(ctx, append(slices.Clone(linuxAMD64), fixtureDir(t, "basic")), &out, &errOut)
	elapsed := time.Since(begin)

	requireInterrupted(t, code, out.String(), errOut.String())
	if _, err := os.Stat(started); err != nil {
		t.Errorf("the listing never started: %v", err)
	}
	if elapsed > 10*time.Second {
		t.Errorf("the run took %v after the cancellation; the listing takes 20 s unless it is interrupted", elapsed)
	}
}

// testMainEnv makes the test binary run as the analyzer: TestMain calls main
// and the process ends with the status that main gives it. The signal tests
// start the test binary this way, because a signal can only be sent to a
// process of its own.
const testMainEnv = "GO_ANALYZER_TEST_MAIN"

func TestMain(m *testing.M) {
	if os.Getenv(testMainEnv) == "1" {
		main()
		return
	}
	os.Exit(m.Run())
}

func TestSIGTERMStopsAnalysis(t *testing.T) { requireSignalStopsAnalysis(t, syscall.SIGTERM) }

func TestSIGINTStopsAnalysis(t *testing.T) { requireSignalStopsAnalysis(t, syscall.SIGINT) }

// requireSignalStopsAnalysis sends the signal to the analyzer as a process while
// go/packages waits for its listing. The analyzer must handle the signal: stop the
// go command, end with status 1 (not die of the signal), write nothing to stdout,
// and say why in the one line of a stopped analysis.
func requireSignalStopsAnalysis(t *testing.T, sig os.Signal) {
	started := slowListing(t)
	cmd := exec.Command(os.Args[0], append(slices.Clone(linuxAMD64), fixtureDir(t, "basic"))...)
	cmd.Env = append(os.Environ(), testMainEnv+"=1")
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}

	// The listing has started: the analyzer is waiting for its go command.
	deadline := time.Now().Add(15 * time.Second)
	for {
		if _, err := os.Stat(started); err == nil {
			break
		}
		if time.Now().After(deadline) {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
			t.Fatalf("the listing did not start in 15 s; stderr = %q", stderr.String())
		}
		time.Sleep(time.Millisecond)
	}

	begin := time.Now()
	if err := cmd.Process.Signal(sig); err != nil {
		t.Fatal(err)
	}
	err := cmd.Wait()
	elapsed := time.Since(begin)

	code := cmd.ProcessState.ExitCode() // -1 for a death by a signal
	if err != nil && code == -1 {
		t.Errorf("the analyzer died of the signal: %v", err)
	}
	requireInterrupted(t, code, stdout.String(), stderr.String())
	if elapsed > 10*time.Second {
		t.Errorf("the analyzer took %v to stop; the listing takes 20 s unless it is interrupted", elapsed)
	}
}

// TestAnalyzeCancelled checks that a load that was cancelled is an error of the
// analysis and never the error diagnostic of a complete graph. A diagnostic says
// something about the analyzed source, and a cancelled load knows nothing of it.
func TestAnalyzeCancelled(t *testing.T) {
	goPath, root, env := realGoEnv(t, "linux", "amd64")
	goroot, goVersion, err := isolatedInfo(context.Background(), goPath, root, env)
	if err != nil {
		t.Fatal(err)
	}
	cfg := config{
		root:       root,
		modulePath: "example.com/m",
		goos:       "linux",
		goarch:     "amd64",
		tags:       []string{},
		goPath:     goPath,
		env:        env,
		goroot:     goroot,
		goVersion:  goVersion,
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	g, err := analyze(ctx, cfg)
	if !errors.Is(err, context.Canceled) {
		t.Errorf("analyze with a cancelled context returned %v; want context.Canceled", err)
	}
	if len(g.Diagnostics) != 0 || len(g.Nodes) != 0 {
		t.Errorf("analyze with a cancelled context returned a graph: %+v", g)
	}
}

func TestRunInvalidArguments(t *testing.T) {
	dir := newModule(t, plainGoMod)
	file := filepath.Join(dir, "file")
	writeFile(t, file, "x")

	tests := []struct {
		name string
		args []string
	}{
		{"no arguments", nil},
		{"two directories", []string{dir, dir}},
		{"a flag after the directory", []string{dir, "-goos", "linux"}},
		{"unknown flag", []string{"-no-such-flag", dir}},
		{"flag without a value", []string{dir, "-tags"}},
		{"help", []string{"-h"}},
		{"long help", []string{"-help", dir}},
		{"empty tag", []string{"-tags", "a,,b", dir}},
		{"leading comma", []string{"-tags", ",a", dir}},
		{"trailing comma", []string{"-tags", "a,", dir}},
		{"only a comma", []string{"-tags", ",", dir}},
		{"tag with a space", []string{"-tags", "a b", dir}},
		{"tag with a dash", []string{"-tags", "a-b", dir}},
		{"tag with a newline", []string{"-tags", "a\nb", dir}},
		{"tag with a trailing newline", []string{"-tags", "a\n", dir}},
		{"tag with a non-ASCII letter", []string{"-tags", "é", dir}},
		{"uppercase goos", []string{"-goos", "Linux", dir}},
		{"goos with a slash", []string{"-goos", "linux/amd64", dir}},
		{"goos with a trailing newline", []string{"-goos", "linux\n", dir}},
		{"goos with an underscore", []string{"-goos", "li_nux", dir}},
		{"uppercase goarch", []string{"-goarch", "AMD64", dir}},
		{"goarch with a space", []string{"-goarch", "amd 64", dir}},
		{"goarch with a trailing newline", []string{"-goarch", "amd64\n", dir}},
		{"unsupported pair", []string{"-goos", "windows", "-goarch", "riscv64", dir}},
		{"unknown operating system", []string{"-goos", "foo", "-goarch", "amd64", dir}},
		{"directory that does not exist", []string{filepath.Join(dir, "no-such-dir")}},
		{"a file instead of a directory", []string{file}},
		{"empty directory name", []string{""}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			code, stdout, stderr := runCLI(tt.args...)
			if code != 2 {
				t.Errorf("exit = %d, want 2", code)
			}
			if stdout != "" {
				t.Errorf("stdout = %q, want nothing", stdout)
			}
			requireOneLine(t, stderr)
		})
	}
}

func TestRunFailures(t *testing.T) {
	tests := []struct {
		name   string
		gomod  string // "" for no go.mod
		wantIn string
	}{
		{"no go.mod", "", "no go.mod"},
		{"unparsable go.mod", "module \"unterminated\n", "go.mod"},
		{"go.mod without a module directive", "go 1.27.0\n", "module"},
		{"empty module path", "module \"\"\n", "module path"},
		{"NUL in the module path", "module \"a\\x00b\"\n", "go.mod"},
		{"absolute module path", "module /home/someone/secret\n", "invalid module path"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := t.TempDir()
			if tt.gomod != "" {
				writeFile(t, filepath.Join(dir, "go.mod"), tt.gomod)
			} else {
				skipIfGoModAbove(t, dir)
			}
			code, stdout, stderr := runCLI(dir)
			if code != 1 {
				t.Errorf("exit = %d, want 1", code)
			}
			if stdout != "" {
				t.Errorf("stdout = %q, want nothing", stdout)
			}
			requireOneLine(t, stderr)
			if !strings.Contains(stderr, tt.wantIn) {
				t.Errorf("stderr = %q, want it to mention %q", stderr, tt.wantIn)
			}
		})
	}
}

func TestRunWithoutGoCommand(t *testing.T) {
	dir := newModule(t, plainGoMod)
	t.Setenv("PATH", t.TempDir())
	// The go command is looked for before the platform is checked, so even an
	// unsupported pair is a failure of the analysis, not of the arguments.
	for _, args := range [][]string{
		{dir},
		{"-goos", "windows", "-goarch", "riscv64", dir},
	} {
		code, stdout, stderr := runCLI(args...)
		if code != 1 || stdout != "" {
			t.Errorf("%q: exit = %d, stdout = %q; want 1 and nothing", args, code, stdout)
		}
		requireOneLine(t, stderr)
		if !strings.Contains(stderr, "no go command") {
			t.Errorf("%q: stderr = %q", args, stderr)
		}
	}
}

func TestRunGoCommandFailures(t *testing.T) {
	tests := []struct {
		name   string
		script string
		wantIn string
	}{
		{"failing location query", "echo 'go: boom' >&2\nexit 3\n", "boom"},
		{"garbled location query", "echo 'not json'\n", "decode"},
		{"no GOROOT and GOVERSION", `case "$3" in
GOMODCACHE) echo '{"GOCACHE":"/c","GOMODCACHE":"/m"}' ;;
*) echo '{}' ;;
esac
`, "GOROOT"},
		{"failing query for GOROOT", `case "$3" in
GOMODCACHE) echo '{"GOCACHE":"/c","GOMODCACHE":"/m"}' ;;
*) echo 'go: bad' >&2; exit 1 ;;
esac
`, "bad"},
		{"a GOROOT without src", `case "$3" in
GOMODCACHE) echo '{"GOCACHE":"/c","GOMODCACHE":"/m"}' ;;
*) echo '{"GOROOT":"/no/such/goroot","GOVERSION":"go1.0"}' ;;
esac
`, "no/such/goroot"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := newModule(t, plainGoMod)
			fakeGo(t, tt.script)
			code, stdout, stderr := runCLI("-goos", "linux", "-goarch", "amd64", dir)
			if code != 1 {
				t.Errorf("exit = %d, want 1", code)
			}
			if stdout != "" {
				t.Errorf("stdout = %q, want nothing", stdout)
			}
			requireOneLine(t, stderr)
			if !strings.Contains(stderr, tt.wantIn) {
				t.Errorf("stderr = %q, want it to mention %q", stderr, tt.wantIn)
			}
		})
	}
}

// TestRunRefusesANewerGoCommand: a go command of a newer Go language version
// than the one that built the analyzer stops the run before `go list`. The fake
// go logs its arguments and answers the two `go env` queries; its `go list`
// fails, so a run that gets past the check fails at checkPlatform.
func TestRunRefusesANewerGoCommand(t *testing.T) {
	builtWith := runtime.Version()
	lang := version.Lang(strings.Fields(builtWith)[0])
	if lang == "" {
		t.Skipf("the analyzer was built with %q, a development build, which has no release to compare", builtWith)
	}
	patchOfSameRelease := lang + ".99" // go1.27.99 for go1.27.3

	runFake := func(t *testing.T, goVersion string) (code int, stdout, stderr string, calls []string) {
		t.Helper()
		logPath := filepath.Join(t.TempDir(), "calls")
		goroot := t.TempDir()
		if err := os.Mkdir(filepath.Join(goroot, "src"), 0o755); err != nil {
			t.Fatal(err)
		}
		fakeGo(t, `echo "$@" >> `+shellQuote(logPath)+`
if [ "$1" = list ]; then echo 'fake list refused' >&2; exit 1; fi
case "$3" in
GOMODCACHE) echo '{"GOCACHE":"/c","GOMODCACHE":"/m"}' ;;
*) echo '{"GOROOT":"`+goroot+`","GOVERSION":"`+goVersion+`"}' ;;
esac
`)
		code, stdout, stderr = runCLI("-goos", "linux", "-goarch", "amd64", newModule(t, plainGoMod))
		logged, err := os.ReadFile(logPath)
		if err != nil {
			t.Fatal(err)
		}
		return code, stdout, stderr, strings.Split(strings.TrimSpace(string(logged)), "\n")
	}

	t.Run("a newer release", func(t *testing.T) {
		code, stdout, stderr, calls := runFake(t, "go1.99.0")
		if code != 1 || stdout != "" {
			t.Errorf("exit = %d, stdout = %q; want 1 and nothing", code, stdout)
		}
		requireOneLine(t, stderr)
		for _, want := range []string{"go1.99.0", builtWith, "newer Go release"} {
			if !strings.Contains(stderr, want) {
				t.Errorf("stderr = %q, want it to contain %q", stderr, want)
			}
		}
		want := []string{"env -json GOMODCACHE GOCACHE", "env -json GOROOT GOVERSION"}
		if !slices.Equal(calls, want) {
			t.Errorf("go commands = %q, want only %q (no list)", calls, want)
		}
	})

	t.Run("a newer patch of the same release", func(t *testing.T) {
		code, stdout, stderr, calls := runFake(t, patchOfSameRelease)
		if code != 1 || stdout != "" {
			t.Errorf("exit = %d, stdout = %q; want 1 and nothing", code, stdout)
		}
		requireOneLine(t, stderr)
		if strings.Contains(stderr, "newer Go release") || !strings.Contains(stderr, "fake list refused") {
			t.Errorf("stderr = %q, want the failure of the fake's go list, not a refusal", stderr)
		}
		if len(calls) != 3 || !strings.HasPrefix(calls[2], "list ") {
			t.Errorf("go commands = %q, want the check to pass and `list` to run", calls)
		}
	})

	t.Run("a version that names no release", func(t *testing.T) {
		code, stdout, stderr, calls := runFake(t, "devel go1.99-abcdef Tue Nov 3 2026")
		if code != 1 || stdout != "" {
			t.Errorf("exit = %d, stdout = %q; want 1 and nothing", code, stdout)
		}
		requireOneLine(t, stderr)
		if !strings.Contains(stderr, "cannot tell the Go release") {
			t.Errorf("stderr = %q", stderr)
		}
		if len(calls) != 2 {
			t.Errorf("go commands = %q, want no list", calls)
		}
	})
}

func TestRunFailedWrite(t *testing.T) {
	dir := newModule(t, plainGoMod)
	for _, limit := range []int{0, 10} {
		var errOut bytes.Buffer
		w := &failingWriter{limit: limit}
		code := run(context.Background(), []string{"-goos", "linux", "-goarch", "amd64", dir}, w, &errOut)
		if code != 1 {
			t.Errorf("limit %d: exit = %d, want 1", limit, code)
		}
		requireOneLine(t, errOut.String())
		if !strings.Contains(errOut.String(), "cannot write the stream") {
			t.Errorf("limit %d: stderr = %q", limit, errOut.String())
		}
	}
}

// shellQuote quotes s for /bin/sh.
func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// TestGoCommandEnvironment records the environment of every go command that
// the analyzer starts on a fixture module, through a go script that logs what
// the kernel gave its process (/proc/$$/environ) and then runs the real go
// command.
func TestGoCommandEnvironment(t *testing.T) {
	for _, path := range []string{"/bin/sh", "/proc/self/environ"} {
		if _, err := os.Stat(path); err != nil {
			t.Skipf("no %s", path)
		}
	}
	if _, err := exec.LookPath("tr"); err != nil {
		t.Skip("no tr")
	}
	realGo, err := exec.LookPath("go")
	if err != nil {
		t.Fatal(err)
	}
	dir := fixtureDir(t, "basic")
	root, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatal(err)
	}
	gomodcache, gocache, err := userLocations(context.Background(), realGo, dir)
	if err != nil {
		t.Fatal(err)
	}

	// go/packages runs some commands concurrently, so each command writes its
	// own log file, named after its process.
	logDir := t.TempDir()
	script := "#!/bin/sh\n" +
		"{\n" +
		"  echo \"--- $*\"\n" +
		"  tr '\\0' '\\n' < /proc/$$/environ\n" +
		"} > " + shellQuote(logDir) + "/$$\n" +
		"exec " + shellQuote(realGo) + " \"$@\"\n"
	binDir := t.TempDir()
	writeFile(t, filepath.Join(binDir, "go"), script)
	if err := os.Chmod(filepath.Join(binDir, "go"), 0o755); err != nil {
		t.Fatal(err)
	}

	home := t.TempDir()
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("HOME", home)
	t.Setenv("YGGDRA_TEST_SENTINEL", "secret")
	t.Setenv("GOMODCACHE", gomodcache)
	t.Setenv("GOCACHE", gocache)
	path := os.Getenv("PATH")

	if code, _, stderr := runCLI("-goos", "linux", "-goarch", "amd64", "-tags", "zeta,alpha", dir); code != 0 {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}

	type invocation struct {
		args string
		env  []string
	}
	logs, err := os.ReadDir(logDir)
	if err != nil {
		t.Fatal(err)
	}
	var invocations []invocation
	for _, entry := range logs {
		data, err := os.ReadFile(filepath.Join(logDir, entry.Name()))
		if err != nil {
			t.Fatal(err)
		}
		lines := strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
		args, ok := strings.CutPrefix(lines[0], "--- ")
		if !ok {
			t.Fatalf("log %s starts with %q", entry.Name(), lines[0])
		}
		invocations = append(invocations, invocation{args: args, env: lines[1:]})
	}

	// Three commands are the analyzer's own and run before loading. go/packages
	// starts three more: a version query, a query for the sizes, and the
	// listing. Each kind runs exactly once.
	byKind := map[string]*invocation{}
	for i := range invocations {
		inv := &invocations[i]
		var kind string
		switch {
		case inv.args == "env -json GOMODCACHE GOCACHE":
			kind = "locations"
		case inv.args == "env -json GOROOT GOVERSION":
			kind = "goroot"
		case inv.args == "list -e -compiled=true -buildvcs=false -f {{.ImportPath}} -- unsafe":
			kind = "platform"
		case strings.HasPrefix(inv.args, "list -e -f {{context.ReleaseTags}} "):
			kind = "version"
		case strings.Contains(inv.args, " -f {{context.GOARCH}} "):
			kind = "sizes"
		case strings.Contains(inv.args, " -e -json="):
			kind = "listing"
		default:
			t.Errorf("unexpected go command: %s", inv.args)
			continue
		}
		if byKind[kind] != nil {
			t.Errorf("two %s commands", kind)
		}
		byKind[kind] = inv
	}
	for _, kind := range []string{"locations", "goroot", "platform", "version", "sizes", "listing"} {
		if byKind[kind] == nil {
			t.Fatalf("no %s command ran", kind)
		}
	}

	// The location query sees the analyzer's own environment, with
	// GOTOOLCHAIN=local.
	query := byKind["locations"].env
	for _, want := range []string{"HOME=" + home, "YGGDRA_TEST_SENTINEL=secret", "GOTOOLCHAIN=local"} {
		if !slices.Contains(query, want) {
			t.Errorf("the location query lacks %s; it saw %q", want, query)
		}
	}
	if n := countPrefix(query, "GOTOOLCHAIN="); n != 1 {
		t.Errorf("the location query saw %d GOTOOLCHAIN variables: %q", n, query)
	}

	// Every other command sees exactly the isolated environment. go/packages
	// adds PWD to the environment of each command it starts, and GO111MODULE=off
	// to the version query.
	isolated := []string{
		"PATH=" + path,
		"GOMODCACHE=" + gomodcache,
		"GOCACHE=" + gocache,
		"GOENV=off",
		"GOOS=linux",
		"GOARCH=amd64",
		"GOWORK=off",
		"GOPROXY=off",
		"GOTOOLCHAIN=local",
		"CGO_ENABLED=0",
		"GOPACKAGESDRIVER=off",
	}
	extras := map[string][]string{
		"goroot":   nil,
		"platform": nil,
		"version":  {"PWD=" + root, "GO111MODULE=off"},
		"sizes":    {"PWD=" + root},
		"listing":  {"PWD=" + root},
	}
	for kind, extra := range extras {
		want := append(slices.Clone(isolated), extra...)
		slices.Sort(want)
		got := slices.Clone(byKind[kind].env)
		slices.Sort(got)
		if !reflect.DeepEqual(got, want) {
			t.Errorf("the %s command saw\n%q\nwant\n%q", kind, got, want)
		}
	}

	// The listing reads the sources, not export data, and carries the build
	// flags.
	listing := byKind["listing"].args
	for _, want := range []string{" -export=false ", " -deps=true ", " -tags=alpha,zeta ", " -test=false ", " -- ./..."} {
		if !strings.Contains(listing+" ", want) {
			t.Errorf("the listing lacks %q: %s", want, listing)
		}
	}
	if strings.Contains(listing, "-export=true") {
		t.Errorf("the listing asks for export data: %s", listing)
	}
}

func countPrefix(list []string, prefix string) int {
	n := 0
	for _, s := range list {
		if strings.HasPrefix(s, prefix) {
			n++
		}
	}
	return n
}

func TestParseTags(t *testing.T) {
	tests := []struct {
		in      string
		want    []string
		wantErr bool
	}{
		{"", []string{}, false},
		{"a", []string{"a"}, false},
		{"zeta,alpha,zeta", []string{"alpha", "zeta"}, false},
		{"B,a,A", []string{"A", "B", "a"}, false},
		{"go1.22,my_tag", []string{"go1.22", "my_tag"}, false},
		{"a,,b", nil, true},
		{",", nil, true},
		{"a,", nil, true},
		{" a", nil, true},
		{"a b", nil, true},
		{"!a", nil, true},
		{"a-b", nil, true},
		{"a\n", nil, true},
	}
	for _, tt := range tests {
		got, err := parseTags(tt.in)
		if (err != nil) != tt.wantErr {
			t.Errorf("parseTags(%q) error = %v, want error: %v", tt.in, err, tt.wantErr)
			continue
		}
		if !tt.wantErr && (got == nil || !reflect.DeepEqual(got, tt.want)) {
			t.Errorf("parseTags(%q) = %#v, want %#v", tt.in, got, tt.want)
		}
	}
}

func TestBuildFlags(t *testing.T) {
	if got, want := buildFlags([]string{}), []string{"-buildvcs=false"}; !reflect.DeepEqual(got, want) {
		t.Errorf("buildFlags without tags = %q, want %q", got, want)
	}
	if got, want := buildFlags(nil), []string{"-buildvcs=false"}; !reflect.DeepEqual(got, want) {
		t.Errorf("buildFlags(nil) = %q, want %q", got, want)
	}
	if got, want := buildFlags([]string{"a", "b"}), []string{"-buildvcs=false", "-tags=a,b"}; !reflect.DeepEqual(got, want) {
		t.Errorf("buildFlags = %q, want %q", got, want)
	}
}

func TestOneLine(t *testing.T) {
	for in, want := range map[string]string{
		"a":                "a",
		"a\nb\n":           "a; b",
		"  a  \n\n b \r\n": "a; b",
		"":                 "",
	} {
		if got := oneLine(in); got != want {
			t.Errorf("oneLine(%q) = %q, want %q", in, got, want)
		}
	}
}
