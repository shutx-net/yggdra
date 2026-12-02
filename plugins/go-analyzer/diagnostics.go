package main

import (
	"os"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"golang.org/x/mod/modfile"
	"golang.org/x/mod/module"
	"golang.org/x/tools/go/packages"
)

// excludedMessage is the message of the warning for a Go file that the build
// configuration leaves out. Every non-test Go file that ./... covers and that
// the configuration excludes has one, whether or not its directory is a node,
// and whether or not the go command reports its directory.
const excludedMessage = "excluded by the build configuration"

// diagnostics returns the diagnostics of a load (docs/go-analyzer.md,
// "Diagnostics"): an error for each problem that the go command, the parser, or
// the type checker reported in any loaded package, and a warning for each
// non-test Go file that ./... covers and that the build configuration leaves
// out. The go command lists the excluded files of the packages that it
// reports. The directories that it does not report (every Go file excluded, and
// no loaded package imports it) are found by walking the root, with the
// ignore rules of its go.mod.
//
// The walk's warnings are left out when what ./... covered is not known: when
// the go command's own walk stopped at a directory that it cannot read, below
// a directory named vendor too, which it reports as an error of the pattern
// (see patternFailed), and when the walk could not read the root or a
// directory that it entered (see unreportedGoFiles). Either signal is enough.
// The warnings of the files that the go command lists stay, and so does the
// error of the pattern, an error diagnostic without a loc, which says why the
// others are gone. The writer sorts the diagnostics and drops exact
// duplicates.
func diagnostics(rw rewriter, s scope, ignore ignoreRules, all []*packages.Package) []diagnostic {
	var out []diagnostic
	for _, p := range all {
		for _, e := range p.Errors {
			// go/packages renders type errors with //line directives applied, so
			// they come from TypeErrors instead.
			if e.Kind == packages.TypeError {
				continue
			}
			file, line, col := parsePos(e.Pos)
			out = append(out, errorDiagnostic(rw, file, line, col, e.Msg))
		}
		for _, e := range p.TypeErrors {
			pos := e.Fset.PositionFor(e.Pos, false)
			out = append(out, errorDiagnostic(rw, pos.Filename, pos.Line, pos.Column, e.Msg))
		}
	}
	var excluded []string
	for _, p := range all {
		// Every analyzed package, a node or not: a directory that has only test
		// files besides an excluded file is reported but is no node.
		if !s.analyzed(p) {
			continue
		}
		// IgnoredFiles also lists ignored files that are not Go source, and
		// ignored test files. Test files never produce a warning.
		for _, file := range p.IgnoredFiles {
			if isGoSource(filepath.Base(file)) {
				excluded = append(excluded, file)
			}
		}
	}
	if !patternFailed(all) {
		walked, complete := unreportedGoFiles(rw.root, reportedDirs(all), ignore)
		if !complete {
			walked = nil
		}
		for _, file := range walked {
			// The go command reports a directory whose import path is malformed
			// (a directory named `my dir`) with an error and no Dir, and
			// go/packages cuts the path of the package at the space, so the load
			// cannot say which directory it reported. The walk gives such a
			// directory no warning, whatever its files are.
			if module.CheckImportPath(path.Join(s.modulePath, path.Dir(file))) != nil {
				continue
			}
			excluded = append(excluded, filepath.Join(rw.root, filepath.FromSlash(file)))
		}
	}
	for _, file := range excluded {
		if loc, _ := rw.position(file, 0, 0); loc != nil {
			out = append(out, diagnostic{Severity: severityWarning, Message: excludedMessage, Loc: loc})
		}
	}
	return out
}

// isGoSource reports whether a file name is that of a Go source file that can
// be excluded: it ends in .go, and it is neither a test file nor one that the
// go command never reads, a name that starts with . or _.
func isGoSource(name string) bool {
	return strings.HasSuffix(name, ".go") && !strings.HasSuffix(name, "_test.go") &&
		!strings.HasPrefix(name, ".") && !strings.HasPrefix(name, "_")
}

// patternFailed reports whether the loaded packages include the go command's
// record of a failed match of the pattern that load passes: the package whose
// import path is loadPattern, with no directory and at least one error. The go
// command's walk of ./... stops at the first directory that it cannot read, and
// below a directory named vendor too, and then reports the error of the pattern
// (`pattern ./...: open b: permission denied`) as that package. Packages that it
// listed before the stop are reported, but what the walk would have covered
// after it is not known.
func patternFailed(all []*packages.Package) bool {
	return slices.ContainsFunc(all, func(p *packages.Package) bool {
		return p.PkgPath == loadPattern && p.Dir == "" && len(p.Errors) > 0
	})
}

// reportedDirs returns the directories that the load reported: the Dir of every
// package that it returned, whatever module the go command assigns to the
// package. Packages of the standard library have no module, and a package of
// another module can lie inside the root, as one below a vendor directory
// does.
func reportedDirs(all []*packages.Package) map[string]bool {
	dirs := make(map[string]bool, len(all))
	for _, p := range all {
		if p.Dir != "" {
			dirs[filepath.Clean(p.Dir)] = true
		}
	}
	return dirs
}

// unreportedGoFiles walks root as the pattern ./... does and returns, sorted,
// the slash-separated paths relative to the root of the non-test Go files of
// every directory that it covers and that is not in reported. The root itself
// is covered. A Go file here is a name that isGoSource accepts, so the file
// that the walk lists is excluded when the directory is one that the go command
// does not report, because it has no Go file under the configuration.
//
// ./... leaves out, with everything below it, a directory whose name starts
// with . or _ or is testdata, a directory that the ignore rules name, and a
// directory that holds a go.mod (another module). The root is exempt from the
// rules by name and from the go.mod rule. A directory named vendor is itself
// covered, but what lies below it is not. A symbolic link to a directory is
// not followed. The walk only lists directory entries: it opens no file and
// starts no process.
//
// complete is false when the walk could not read the root or a directory that
// it entered. What ./... covers there is not known, so the files are not
// to be trusted: diagnostics gives no warning for them. A directory that the
// walk does not enter is never read, so it does not make the walk incomplete.
// The files are the same on every run either way.
func unreportedGoFiles(root string, reported map[string]bool, ignore ignoreRules) (files []string, complete bool) {
	complete = true
	var walk func(dir, rel string)
	walk = func(dir, rel string) {
		entries, err := os.ReadDir(dir)
		if err != nil {
			complete = false
			return
		}
		top := rel == ""
		if !top {
			for _, e := range entries {
				if e.Name() == "go.mod" && !e.IsDir() {
					return
				}
			}
		}
		if !reported[dir] {
			for _, e := range entries {
				if !e.IsDir() && isGoSource(e.Name()) {
					files = append(files, path.Join(rel, e.Name()))
				}
			}
		}
		if !top && path.Base(rel) == "vendor" {
			return
		}
		for _, e := range entries {
			name := e.Name()
			if !e.IsDir() || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_") || name == "testdata" {
				continue
			}
			if child := path.Join(rel, name); !ignore.ignores(child) {
				walk(filepath.Join(dir, name), child)
			}
		}
	}
	if !ignore.ignores(".") {
		walk(filepath.Clean(root), "")
	}
	slices.Sort(files)
	return files, complete
}

// ignoreRules are the ignore directives of a go.mod, read as the go command
// reads them for ./... (cmd/go/internal/search, IgnorePatterns). A pattern that
// starts with ./ names a directory at the root and everything below it. Any
// other pattern names every directory with that path, at any depth, and
// everything below it. Wildcards are not supported.
type ignoreRules struct {
	relative []string // normalized: a slash at both ends
	anywhere []string
}

func newIgnoreRules(patterns []string) ignoreRules {
	var r ignoreRules
	for _, pattern := range patterns {
		rest, isRelative := strings.CutPrefix(pattern, "./")
		if isRelative {
			r.relative = append(r.relative, slashed(rest))
		} else {
			r.anywhere = append(r.anywhere, slashed(rest))
		}
	}
	return r
}

// ignores reports whether the directory rel, a slash-separated path relative to
// the root ("." for the root itself), is named by a rule. The go command asks
// this of each directory that it enters, so a rule reaches the subtree of the
// directory that it names.
func (r ignoreRules) ignores(rel string) bool {
	if rel == "" {
		return false
	}
	rel = slashed(rel)
	for _, p := range r.relative {
		if strings.HasPrefix(rel, p) {
			return true
		}
	}
	for _, p := range r.anywhere {
		if strings.Contains(rel, p) {
			return true
		}
	}
	return false
}

// slashed adds a slash to the front and to the end of a path, as the go
// command does before it compares paths with ignore patterns, so that a
// pattern matches whole path elements only.
func slashed(p string) string {
	p = filepath.ToSlash(p)
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	if !strings.HasSuffix(p, "/") {
		p += "/"
	}
	return p
}

// readIgnore returns the paths of the ignore directives of the go.mod in root.
// A go.mod that cannot be read or parsed gives none: the go command fails on
// such a module before it lists a package, and nothing here is reached.
func readIgnore(root string) []string {
	data, err := os.ReadFile(filepath.Join(root, "go.mod"))
	if err != nil {
		return nil
	}
	f, err := modfile.ParseLax("go.mod", data, nil)
	if err != nil {
		return nil
	}
	var paths []string
	for _, i := range f.Ignore {
		paths = append(paths, i.Path)
	}
	return paths
}

// loadFailure is the only diagnostic of a load that failed before it listed any
// package, as when go.mod requires a newer Go than the go command provides.
func loadFailure(rw rewriter, err error) diagnostic {
	return diagnostic{Severity: severityError, Message: diagnosticMessage(rw, err.Error())}
}

// errorDiagnostic makes the error diagnostic of one problem. A position inside
// the root becomes its loc. A position outside it is written into the message,
// because the contract has no loc for it.
func errorDiagnostic(rw rewriter, file string, line, col int, msg string) diagnostic {
	loc, prefix := rw.position(file, line, col)
	return diagnostic{Severity: severityError, Message: prefix + diagnosticMessage(rw, msg), Loc: loc}
}

// diagnosticMessage trims s and keeps absolute paths out of it.
func diagnosticMessage(rw rewriter, s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return "(no message)"
	}
	return rw.message(s)
}

// parsePos splits the position of a go/packages Error, which is "" or "-" when
// unknown, and otherwise a file followed by at most two numbers: file:line:col
// or file:line. The numbers are stripped from the right, so a file name may
// contain colons.
func parsePos(s string) (file string, line, col int) {
	if s == "" || s == "-" {
		return "", 0, 0
	}
	var numbers []int
	for len(numbers) < 2 {
		i := strings.LastIndexByte(s, ':')
		if i < 0 {
			break
		}
		digits := s[i+1:]
		if digits == "" || strings.Trim(digits, "0123456789") != "" {
			break
		}
		n, err := strconv.Atoi(digits)
		if err != nil {
			break
		}
		numbers = append(numbers, n)
		s = s[:i]
	}
	switch len(numbers) {
	case 2:
		line, col = numbers[1], numbers[0]
	case 1:
		line = numbers[0]
	}
	return s, line, col
}
