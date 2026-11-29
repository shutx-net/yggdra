package main

import (
	"strconv"
	"strings"

	"golang.org/x/tools/go/packages"
)

// excludedMessage is the message of the warning for a Go file that the build
// configuration leaves out.
const excludedMessage = "excluded by the build configuration"

// diagnostics returns the diagnostics of a load (docs/go-analyzer.md,
// "Diagnostics"): an error for each problem that the go command, the parser, or
// the type checker reported in any loaded package, and a warning for each Go
// file that a node package leaves out under the configuration. The writer
// sorts them and drops exact duplicates.
func diagnostics(rw rewriter, all, nodePkgs []*packages.Package) []diagnostic {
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
	for _, p := range nodePkgs {
		// IgnoredFiles also lists ignored files that are not Go source, and
		// ignored test files. Test files never produce a warning.
		for _, file := range p.IgnoredFiles {
			if !strings.HasSuffix(file, ".go") || strings.HasSuffix(file, "_test.go") {
				continue
			}
			if loc, _ := rw.position(file, 0, 0); loc != nil {
				out = append(out, diagnostic{Severity: severityWarning, Message: excludedMessage, Loc: loc})
			}
		}
	}
	return out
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
