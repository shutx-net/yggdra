package main

import (
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"golang.org/x/mod/module"
	"golang.org/x/tools/go/packages"
)

// allPackages returns every package that the load reached, the roots and
// everything they import, sorted by import path. The analysis never depends on
// the order in which go/packages lists them.
func allPackages(roots []*packages.Package) []*packages.Package {
	byPath := make(map[string]*packages.Package)
	packages.Visit(roots, nil, func(p *packages.Package) { byPath[p.PkgPath] = p })
	all := make([]*packages.Package, 0, len(byPath))
	for _, p := range byPath {
		all = append(all, p)
	}
	slices.SortFunc(all, func(a, b *packages.Package) int { return strings.Compare(a.PkgPath, b.PkgPath) })
	return all
}

// analyzed reports whether p belongs to the analyzed code: it is in the
// analyzed module and the go command reports its directory. Every other
// package is external, whatever its import path.
func analyzed(p *packages.Package) bool {
	return p.Module != nil && p.Module.Main && p.Dir != ""
}

// nodePackages returns the analyzed packages that become nodes, in the order of
// all: those with at least one Go file under the configuration, and those that
// such a package imports, which have none. A directory that has only test files
// or only excluded files, and that nothing imports, is not a node.
func nodePackages(all []*packages.Package) []*packages.Package {
	isNode := make(map[string]bool)
	for _, p := range all {
		if analyzed(p) && len(p.GoFiles) > 0 {
			isNode[p.PkgPath] = true
			for _, q := range p.Imports {
				if analyzed(q) {
					isNode[q.PkgPath] = true
				}
			}
		}
	}
	var nodes []*packages.Package
	for _, p := range all {
		if isNode[p.PkgPath] {
			nodes = append(nodes, p)
		}
	}
	return nodes
}

// packageName is the name of a package node: the name in its package clause, or
// the last element of its import path when the package could not be loaded.
func packageName(p *packages.Package) string {
	if p.Name != "" {
		return p.Name
	}
	return path.Base(p.PkgPath)
}

// packageDir is the dir of a package of the module: its import path relative to
// the module path, or "." for the package at the module root.
func packageDir(modulePath, pkgPath string) (string, error) {
	if pkgPath == modulePath {
		return ".", nil
	}
	if rest, ok := strings.CutPrefix(pkgPath, modulePath+"/"); ok && rest != "" {
		return rest, nil
	}
	return "", fmt.Errorf("package %q is not below the module path %q", pkgPath, modulePath)
}

// initID is the id of an init function: the ordinal counts the init functions
// of one file from 1, and only the second and later ones carry it.
func initID(pkgID, fileBase string, ordinal int) string {
	id := pkgID + "#init@" + fileBase
	if ordinal > 1 {
		id += "#" + strconv.Itoa(ordinal)
	}
	return id
}

// receiverIdent returns the identifier of a method receiver's base type: T for
// T, *T, T[K], *T[K, V], (T), and (*T). It returns nil for anything else.
func receiverIdent(expr ast.Expr) *ast.Ident {
	for {
		switch e := expr.(type) {
		case *ast.Ident:
			return e
		case *ast.StarExpr:
			expr = e.X
		case *ast.ParenExpr:
			expr = e.X
		case *ast.IndexExpr:
			expr = e.X
		case *ast.IndexListExpr:
			expr = e.X
		default:
			return nil
		}
	}
}

func unparen(expr ast.Expr) ast.Expr {
	for {
		p, ok := expr.(*ast.ParenExpr)
		if !ok {
			return expr
		}
		expr = p.X
	}
}

// extract builds the nodes and the imports edges of the node packages
// (docs/go-analyzer.md, "Node IDs" and "Packages"). The result passes the
// writer's self-check for any source: when a type error makes declarations
// collide, only the first one is a node. An error means a bug of the analyzer.
func extract(rw rewriter, modulePath string, nodePkgs []*packages.Package) (graph, error) {
	var g graph
	isNode := make(map[string]bool, len(nodePkgs))
	for _, p := range nodePkgs {
		isNode[p.PkgPath] = true
	}
	external := make(map[string]node)

	for _, p := range nodePkgs {
		dir, err := packageDir(modulePath, p.PkgPath)
		if err != nil {
			return graph{}, err
		}
		pkgID := "go:" + p.PkgPath
		g.Nodes = append(g.Nodes, node{ID: pkgID, Kind: kindPackage, Name: packageName(p), Dir: dir})

		files, err := sortedFiles(rw, p)
		if err != nil {
			return graph{}, err
		}
		decls, err := declarations(rw, p, pkgID, files)
		if err != nil {
			return graph{}, err
		}
		g.Nodes = append(g.Nodes, decls...)

		for _, f := range files {
			for _, spec := range f.syntax.Imports {
				importPath, err := strconv.Unquote(spec.Path.Value)
				if err != nil {
					continue
				}
				// go list keeps absolute and relative import paths, which become
				// IDs otherwise. The go command reports them as errors.
				q := p.Imports[importPath]
				if q == nil || module.CheckImportPath(q.PkgPath) != nil {
					continue
				}
				site, err := locate(rw, p, spec.Path.Pos())
				if err != nil {
					return graph{}, err
				}
				target := "go:" + q.PkgPath
				if !isNode[q.PkgPath] {
					external[target] = node{ID: target, Kind: kindPackage, Name: packageName(q), External: true}
				}
				g.Edges = append(g.Edges, edge{
					Kind:      edgeImports,
					Source:    pkgID,
					Target:    target,
					Certainty: certaintyEstablished,
					Sites:     []location{*site},
				})
			}
		}
	}

	for _, id := range sortedKeys(external) {
		g.Nodes = append(g.Nodes, external[id])
	}
	return g, nil
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	return keys
}

// sourceFile is a parsed file of a package with its path relative to the root.
type sourceFile struct {
	rel    string
	syntax *ast.File
}

// sortedFiles returns the parsed files of p sorted by their root-relative path.
func sortedFiles(rw rewriter, p *packages.Package) ([]sourceFile, error) {
	files := make([]sourceFile, 0, len(p.Syntax))
	for _, f := range p.Syntax {
		// A file without a package clause has no Package position, but every file
		// has a start.
		site, err := locate(rw, p, f.FileStart)
		if err != nil {
			return nil, err
		}
		files = append(files, sourceFile{rel: site.File, syntax: f})
	}
	slices.SortFunc(files, func(a, b sourceFile) int { return strings.Compare(a.rel, b.rel) })
	return files, nil
}

// locate converts a position of p's file set into a root-relative location. It
// ignores //line directives, so the position is the one on disk. A position
// outside the root cannot occur for a package of the module.
func locate(rw rewriter, p *packages.Package, pos token.Pos) (*location, error) {
	position := p.Fset.PositionFor(pos, false)
	loc, _ := rw.position(position.Filename, position.Line, position.Column)
	if loc == nil || loc.Line < 1 || loc.Col < 1 {
		return nil, fmt.Errorf("package %s has a position outside the module root: %s", p.PkgPath, position)
	}
	return loc, nil
}

// candidate is a declaration that may become a node. An interface also carries
// the method nodes written in its type literal, which stand or fall with it.
type candidate struct {
	node    node
	methods []node
}

func compareNodes(a, b node) int {
	return compareLocations(*a.Loc, *b.Loc)
}

// declarations returns the function, type, interface, and method nodes of p.
// files must be sorted by path. When declarations of one package produce the
// same id, which only a type error allows, the one that comes first in (file,
// line, col) order is the node.
func declarations(rw rewriter, p *packages.Package, pkgID string, files []sourceFile) ([]node, error) {
	var scope *types.Scope
	if p.Types != nil {
		scope = p.Types.Scope()
	}

	// Functions, init functions, types, and interfaces.
	var candidates []candidate
	for _, f := range files {
		inits := 0
		for _, decl := range f.syntax.Decls {
			switch d := decl.(type) {
			case *ast.FuncDecl:
				if d.Recv != nil || d.Name.Name == "_" {
					continue
				}
				loc, err := locate(rw, p, d.Name.Pos())
				if err != nil {
					return nil, err
				}
				n := node{ID: pkgID + "#" + d.Name.Name, Kind: kindFunction, Name: d.Name.Name, Parent: pkgID, Loc: loc}
				if d.Name.Name == "init" {
					inits++
					n.ID = initID(pkgID, filepath.Base(f.rel), inits)
				}
				candidates = append(candidates, candidate{node: n})
			case *ast.GenDecl:
				if d.Tok != token.TYPE {
					continue
				}
				for _, spec := range d.Specs {
					ts := spec.(*ast.TypeSpec)
					if ts.Name.Name == "_" || ts.Assign.IsValid() {
						continue
					}
					loc, err := locate(rw, p, ts.Name.Pos())
					if err != nil {
						return nil, err
					}
					n := node{ID: pkgID + "#" + ts.Name.Name, Kind: kindType, Name: ts.Name.Name, Parent: pkgID, Loc: loc}
					c := candidate{node: n}
					if isInterfaceSpec(scope, ts) {
						c.node.Kind = kindInterface
						if lit, ok := unparen(ts.Type).(*ast.InterfaceType); ok {
							c.methods, err = interfaceMethods(rw, p, c.node, lit)
							if err != nil {
								return nil, err
							}
						}
					}
					candidates = append(candidates, c)
				}
			}
		}
	}
	kept := dedupe(candidates, func(c candidate) node { return c.node })

	var nodes []node
	typeIDs := make(map[string]bool)
	for _, c := range kept {
		nodes = append(nodes, c.node)
		nodes = append(nodes, c.methods...)
		if c.node.Kind == kindType {
			typeIDs[c.node.ID] = true
		}
	}

	// Methods declared with a receiver, once every type is known.
	for _, f := range files {
		for _, decl := range f.syntax.Decls {
			d, ok := decl.(*ast.FuncDecl)
			if !ok || d.Recv == nil || len(d.Recv.List) != 1 || d.Name.Name == "_" {
				continue
			}
			ident := receiverIdent(d.Recv.List[0].Type)
			if ident == nil {
				continue
			}
			typeID := pkgID + "#" + declaringType(p, scope, ident)
			if !typeIDs[typeID] {
				continue
			}
			loc, err := locate(rw, p, d.Name.Pos())
			if err != nil {
				return nil, err
			}
			nodes = append(nodes, node{
				ID:     typeID + "." + d.Name.Name,
				Kind:   kindMethod,
				Name:   d.Name.Name,
				Parent: typeID,
				Loc:    loc,
			})
		}
	}
	return dedupe(nodes, func(n node) node { return n }), nil
}

// dedupe keeps, among the items with equal node ids, the one whose loc is
// smallest, and returns the kept items in their original order.
func dedupe[T any](items []T, nodeOf func(T) node) []T {
	first := make(map[string]int, len(items))
	for i, item := range items {
		n := nodeOf(item)
		if j, seen := first[n.ID]; !seen || compareNodes(n, nodeOf(items[j])) < 0 {
			first[n.ID] = i
		}
	}
	kept := make([]T, 0, len(first))
	for i, item := range items {
		if first[nodeOf(item).ID] == i {
			kept = append(kept, item)
		}
	}
	return kept
}

// isInterfaceSpec reports whether a type declaration declares an interface. The
// type checker decides when the package scope holds the type that this
// declaration declared. Otherwise the declaration collided with another one, or
// the type checker never saw it, and the syntax decides.
func isInterfaceSpec(scope *types.Scope, ts *ast.TypeSpec) bool {
	if scope != nil {
		if tn, ok := scope.Lookup(ts.Name.Name).(*types.TypeName); ok && tn.Pos() == ts.Name.Pos() {
			return types.IsInterface(tn.Type())
		}
	}
	_, ok := unparen(ts.Type).(*ast.InterfaceType)
	return ok
}

// interfaceMethods returns the method nodes written in an interface's own type
// literal. Embedded interfaces and type unions are not methods.
func interfaceMethods(rw rewriter, p *packages.Package, iface node, lit *ast.InterfaceType) ([]node, error) {
	var methods []node
	if lit.Methods == nil {
		return nil, nil
	}
	for _, field := range lit.Methods.List {
		if len(field.Names) != 1 || field.Names[0].Name == "_" {
			continue
		}
		if _, ok := field.Type.(*ast.FuncType); !ok {
			continue
		}
		name := field.Names[0]
		loc, err := locate(rw, p, name.Pos())
		if err != nil {
			return nil, err
		}
		methods = append(methods, node{
			ID:     iface.ID + "." + name.Name,
			Kind:   kindMethod,
			Name:   name.Name,
			Parent: iface.ID,
			Loc:    loc,
		})
	}
	return methods, nil
}

// declaringType returns the name of the type that a method with this receiver
// identifier belongs to. A method declared through an alias belongs to the
// type that the alias names, when that is a type declared at package level in
// the same package. Otherwise it belongs to the identifier's own name.
func declaringType(p *packages.Package, scope *types.Scope, ident *ast.Ident) string {
	if scope == nil {
		return ident.Name
	}
	tn, ok := scope.Lookup(ident.Name).(*types.TypeName)
	if !ok || !tn.IsAlias() {
		return ident.Name
	}
	if named, ok := types.Unalias(tn.Type()).(*types.Named); ok {
		obj := named.Obj()
		if obj.Pkg() == p.Types && obj.Parent() == scope {
			return obj.Name()
		}
	}
	return ident.Name
}
