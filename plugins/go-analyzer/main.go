// Command go-analyzer analyzes a Go module and writes its architecture graph
// as a record stream of the graph contract (docs/contract.md) to standard
// output. docs/go-analyzer.md defines what it records and how it loads code.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"syscall"
)

const (
	analyzerName = "go"

	// analyzerVersion is the release's version, written to the header of every
	// stream. VERSION at the repository root is the one source of the number.
	// go:embed cannot reach a file outside this module, so the constant is a copy,
	// and TestVersionMatchesRepository fails when the two differ
	// (docs/development.md, "Version").
	analyzerVersion = "0.1.0"

	usageLine = "usage: go-analyzer -version | go-analyzer [-goos os] [-goarch arch] [-tags tag,...] <dir>"

	// Exit statuses. Anything but zero tells the core to discard the output.
	exitFailed  = 1 // the analysis could not be done or finished
	exitInvalid = 2 // invalid arguments
)

var (
	platformWordRE = regexp.MustCompile(`^[a-z0-9]+$`)
	tagRE          = regexp.MustCompile(`^[A-Za-z0-9_.]+$`)
)

func main() {
	// The core stops an analyzer with SIGTERM, and a user with SIGINT
	// (docs/contract.md, "Process"). Either ends the context that every go
	// command runs with. The signals stay caught until run returns, so a second
	// one changes nothing; the core follows SIGTERM with SIGKILL.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	status := run(ctx, os.Args[1:], os.Stdout, os.Stderr)
	stop()
	os.Exit(status)
}

// config is everything an analysis needs after the command line, the module,
// and the go command have been checked.
type config struct {
	root       string   // the module's root directory, absolute and cleaned
	modulePath string   // the module path from go.mod
	goos       string   // target operating system
	goarch     string   // target architecture
	tags       []string // extra build tags: sorted, without duplicates, never nil
	goPath     string   // the go command
	env        []string // the isolated environment of every go command that loads code
	goroot     string   // GOROOT of the go command
	gomodcache string   // the user's module cache
	goVersion  string   // GOVERSION of the go command
}

// run is the testable entry point: it analyzes the module that args names and
// returns the exit status. Nothing reaches stdout unless the whole stream was
// built and checked.
func run(ctx context.Context, args []string, stdout, stderr io.Writer) int {
	fail := func(code int, format string, a ...any) int {
		if code == exitFailed && ctx.Err() != nil {
			// The analyzer was asked to stop (docs/contract.md, "Process"). That is
			// why the go command that it ran failed, so it is the reason, whatever
			// the failure says.
			format, a = "interrupted", nil
		}
		fmt.Fprintf(stderr, "go-analyzer: %s\n", oneLine(fmt.Sprintf(format, a...)))
		return code
	}

	fs := flag.NewFlagSet("go-analyzer", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	goos := fs.String("goos", "", "target operating system")
	goarch := fs.String("goarch", "", "target architecture")
	tagList := fs.String("tags", "", "extra build tags, separated by commas")
	showVersion := fs.Bool("version", false, "print the version and exit")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			fmt.Fprintln(stderr, usageLine)
			return exitInvalid
		}
		return fail(exitInvalid, "%v (%s)", err, usageLine)
	}
	if *showVersion {
		// -version stands alone: it takes no other flag and no directory.
		flagsGiven := 0
		fs.Visit(func(*flag.Flag) { flagsGiven++ })
		if flagsGiven != 1 || fs.NArg() != 0 {
			return fail(exitInvalid, "-version takes no other flag and no directory (%s)", usageLine)
		}
		fmt.Fprintf(stdout, "go-analyzer %s (built with %s)\n", analyzerVersion, runtime.Version())
		return 0
	}
	if fs.NArg() != 1 {
		return fail(exitInvalid, "expected exactly one directory, got %d (%s)", fs.NArg(), usageLine)
	}

	if *goos == "" {
		*goos = runtime.GOOS
	}
	if *goarch == "" {
		*goarch = runtime.GOARCH
	}
	if !platformWordRE.MatchString(*goos) {
		return fail(exitInvalid, "invalid -goos %q: lowercase letters and digits only", *goos)
	}
	if !platformWordRE.MatchString(*goarch) {
		return fail(exitInvalid, "invalid -goarch %q: lowercase letters and digits only", *goarch)
	}
	tags, err := parseTags(*tagList)
	if err != nil {
		return fail(exitInvalid, "invalid -tags: %v", err)
	}
	dir := fs.Arg(0)
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		return fail(exitInvalid, "%q does not exist or is not a directory", dir)
	}

	// The go command, run without PWD in its environment, reports the real
	// path of its working directory. The root must be the real path too, or
	// the positions that go/packages reports would lie outside of it.
	abs, err := filepath.Abs(dir)
	if err == nil {
		abs, err = filepath.EvalSymlinks(abs)
	}
	if err != nil {
		return fail(exitFailed, "cannot resolve %q: %v", dir, err)
	}
	root, modulePath, err := findModule(abs)
	if err != nil {
		return fail(exitFailed, "%v", err)
	}

	goPath, err := lookGo()
	if err != nil {
		return fail(exitFailed, "%v", err)
	}
	gomodcache, gocache, err := userLocations(ctx, goPath, root)
	if err != nil {
		return fail(exitFailed, "cannot ask the go command for its locations: %v", err)
	}
	env := isolatedEnv(os.Getenv("PATH"), gomodcache, gocache, *goos, *goarch)
	goroot, goVersion, err := isolatedInfo(ctx, goPath, root, env)
	if err != nil {
		return fail(exitFailed, "cannot ask the go command for GOROOT and GOVERSION: %v", err)
	}
	// Before checkPlatform, so that a refused run starts no go list.
	if err := checkGoRelease(goVersion, runtime.Version()); err != nil {
		return fail(exitFailed, "%v", err)
	}
	if err := checkPlatform(ctx, goPath, goroot, env); err != nil {
		var unsupported *platformError
		if errors.As(err, &unsupported) {
			return fail(exitInvalid, "the go command does not support GOOS=%s GOARCH=%s: %v", *goos, *goarch, unsupported.err)
		}
		return fail(exitFailed, "cannot check GOOS and GOARCH: %v", err)
	}

	cfg := config{
		root:       root,
		modulePath: modulePath,
		goos:       *goos,
		goarch:     *goarch,
		tags:       tags,
		goPath:     goPath,
		env:        env,
		goroot:     goroot,
		gomodcache: gomodcache,
		goVersion:  goVersion,
	}
	h := header{
		SchemaVersion: schemaVersion,
		Analyzer:      analyzerInfo{Name: analyzerName, Version: analyzerVersion},
		Context: goContext{
			BuildTags:  cfg.tags,
			CgoEnabled: false,
			Downloads:  false,
			GoVersion:  cfg.goVersion,
			GOARCH:     cfg.goarch,
			GOOS:       cfg.goos,
			Module:     cfg.modulePath,
		},
	}
	g, err := analyze(ctx, cfg)
	if err != nil {
		return fail(exitFailed, "internal error: %v", err)
	}
	if ctx.Err() != nil {
		// Stopped while it worked. Even a graph that came out complete is not
		// written: the core discards the output of an analyzer that it stopped.
		return fail(exitFailed, "interrupted")
	}
	if err := writeStream(stdout, h, g); err != nil {
		return fail(exitFailed, "%v", err)
	}
	return 0
}

// analyze loads the module and builds its graph. A problem in the analyzed
// source, even one that stops the go command before it lists any package, is a
// diagnostic of the graph; only a bug of the analyzer, or a stop that ctx asks
// for, is an error.
func analyze(ctx context.Context, cfg config) (graph, error) {
	rw := rewriter{cfg.root, cfg.goroot, cfg.gomodcache}
	roots, err := load(ctx, cfg)
	if err != nil {
		if ctx.Err() != nil {
			// The go command was stopped, not wrong: no diagnostic, because
			// nothing about the analyzed source is known.
			return graph{}, ctx.Err()
		}
		return graph{Diagnostics: []diagnostic{loadFailure(rw, err)}}, nil
	}
	all := allPackages(roots)
	s := scope{modulePath: cfg.modulePath, root: cfg.root}
	nodePkgs := nodePackages(s, all)
	g, err := extract(rw, cfg.modulePath, nodePkgs)
	if err != nil {
		return graph{}, err
	}
	g.Diagnostics = diagnostics(rw, s, newIgnoreRules(readIgnore(cfg.root)), all)
	return g, nil
}

// parseTags parses the value of -tags: elements separated by commas, each made
// of letters, digits, '_', and '.'. The result is sorted and has no
// duplicates. It is empty, and not nil, when s is empty.
func parseTags(s string) ([]string, error) {
	tags := []string{}
	if s == "" {
		return tags, nil
	}
	seen := make(map[string]bool)
	for _, tag := range strings.Split(s, ",") {
		if tag == "" {
			return nil, errors.New("empty tag")
		}
		if !tagRE.MatchString(tag) {
			return nil, fmt.Errorf("tag %q has characters other than letters, digits, '_', and '.'", tag)
		}
		if !seen[tag] {
			seen[tag] = true
			tags = append(tags, tag)
		}
	}
	sort.Strings(tags)
	return tags, nil
}

// buildFlags returns the build flags that go/packages passes to the go
// command: no version control stamping, and the extra build tags.
func buildFlags(tags []string) []string {
	flags := []string{"-buildvcs=false"}
	if len(tags) > 0 {
		flags = append(flags, "-tags="+strings.Join(tags, ","))
	}
	return flags
}

// oneLine joins the lines of s, so that a reason stays on one line of stderr.
func oneLine(s string) string {
	var lines []string
	for _, line := range strings.Split(s, "\n") {
		if line = strings.TrimSpace(line); line != "" {
			lines = append(lines, line)
		}
	}
	return strings.Join(lines, "; ")
}
