package main

import (
	"context"
	"go/ast"
	"go/parser"
	"go/scanner"
	"go/token"

	"golang.org/x/tools/go/packages"
)

// loadMode is the go/packages mode of the analyzer (docs/go-analyzer.md,
// "Loading"). NeedDeps makes go/packages parse and type-check every package
// from source, the standard library included. Without it, NeedTypes would make
// go/packages ask `go list` for export data (-export=true), which builds the
// dependencies. NeedModule supplies Module.Main, NeedFiles supplies GoFiles and
// IgnoredFiles. NeedTypesInfo supplies TypesInfo (Types, Uses, Selections,
// Instances), which resolves the callee of each call. It is filled for every
// package that NeedDeps type-checks from source, the standard library included,
// so it raises the memory of a large load.
//
// load leaves packages.Config.Fset nil, so go/packages gives every package one
// shared file set. The extraction relies on it: it finds the node of a
// declaration by its token.Pos, which is unique only within one file set.
const loadMode = packages.NeedName | packages.NeedFiles | packages.NeedImports | packages.NeedDeps |
	packages.NeedTypes | packages.NeedTypesInfo | packages.NeedSyntax | packages.NeedModule

// loadPattern is the pattern that load passes to go/packages. It is also the
// import path (ID and PkgPath) of the package by which the go command reports
// that its match of the pattern failed, as it does when it cannot read a
// directory that the pattern covers: that package has the error and no Dir
// (docs/go-analyzer.md, "Diagnostics").
const loadPattern = "./..."

// load loads every package of the module that cfg names, with the pattern ./...
// from the module's root. A problem in one package is an error of that package;
// the returned error means that the go command failed before it listed any.
//
// When ctx ends, go/packages interrupts its go command, kills it if it is still
// there after 5 seconds, and returns an error. Loading does not stop while it
// parses and type-checks, which takes no go command.
func load(ctx context.Context, cfg config) ([]*packages.Package, error) {
	return packages.Load(&packages.Config{
		Mode:       loadMode,
		Context:    ctx,
		Dir:        cfg.root,
		Env:        cfg.env,
		BuildFlags: buildFlags(cfg.tags),
		Tests:      false,
		ParseFile:  parseFile,
	}, loadPattern)
}

// parseFile parses one source file for go/packages. go/parser adjusts the
// position of an error by the //line directives of the file, but the offset of
// the position stays the real one, so each error is moved back to its position
// on disk. The function keeps no state, so concurrent calls are safe.
func parseFile(fset *token.FileSet, filename string, src []byte) (*ast.File, error) {
	f, err := parser.ParseFile(fset, filename, src, parser.AllErrors|parser.SkipObjectResolution)
	list, ok := err.(scanner.ErrorList)
	if !ok || f == nil {
		return f, err
	}
	tf := fset.File(f.FileStart)
	if tf == nil {
		return f, err
	}
	for _, e := range list {
		if e.Pos.Offset >= 0 && e.Pos.Offset <= tf.Size() {
			e.Pos = tf.PositionFor(tf.Pos(e.Pos.Offset), false)
		}
	}
	return f, list
}
