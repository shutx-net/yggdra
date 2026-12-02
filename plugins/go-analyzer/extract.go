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
	"golang.org/x/tools/go/types/typeutil"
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

// scope says which packages belong to the analyzed code of one run. It is made
// once, from the main module's path and the module's root directory.
type scope struct {
	modulePath string
	root       string // the module's root directory, absolute and cleaned
}

// analyzed reports whether p belongs to the analyzed code: it is in the
// analyzed module and the go command reports its directory. Every other
// package is external, whatever its import path.
//
// A package is in the analyzed module when go/packages assigns it to the main
// module. The go command assigns the packages of the Go distribution to no
// module at all, so for the two modules of the distribution, std (GOROOT/src)
// and cmd (GOROOT/src/cmd), a package without a module is in the analyzed
// module when it is inside the root and outside the root's vendor directory
// (see inDistribution). For every other module, a package without a module is
// external.
func (s scope) analyzed(p *packages.Package) bool {
	if p.Dir == "" {
		return false
	}
	if p.Module != nil {
		return p.Module.Main
	}
	return s.inDistribution(p)
}

// inDistribution reports whether p, which the go command assigns to no module,
// is a package of the module std or cmd that this run analyzes: its directory
// is the root or below it, but not the root's vendor directory or below it, and
// its import path is one of the module. The import path of a package of cmd
// starts with cmd/. A package of std has no common prefix, but those under
// vendor/ are the standard library's vendored copies of other modules.
//
// It reads nothing but the module path, the root, and the package, so it
// needs no environment variable and no GOROOT.
func (s scope) inDistribution(p *packages.Package) bool {
	switch s.modulePath {
	case "std":
		if strings.HasPrefix(p.PkgPath, "vendor/") {
			return false
		}
	case "cmd":
		if !strings.HasPrefix(p.PkgPath, "cmd/") {
			return false
		}
	default:
		return false
	}
	rel, err := filepath.Rel(s.root, filepath.Clean(p.Dir))
	if err != nil {
		return false
	}
	rel = filepath.ToSlash(rel)
	switch {
	case rel == ".." || strings.HasPrefix(rel, "../"):
		return false
	case rel == "vendor" || strings.HasPrefix(rel, "vendor/"):
		return false
	}
	return true
}

// nodePackages returns the packages that s.analyzed accepts and that become
// nodes, in the order of all: those with at least one Go file under the
// configuration, and those that such a package imports, which have none. A
// directory that has only test files or only excluded files, and that nothing
// imports, is not a node.
func nodePackages(s scope, all []*packages.Package) []*packages.Package {
	isNode := make(map[string]bool)
	for _, p := range all {
		if s.analyzed(p) && len(p.GoFiles) > 0 {
			isNode[p.PkgPath] = true
			for _, q := range p.Imports {
				if s.analyzed(q) {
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
// the module path, or "." for the package at the module root. The module std is
// the exception: no import path of the standard library starts with the module
// path, and its packages lie at GOROOT/src/<import path>, so the dir of a
// package of std is its import path, which is never empty. The general rule
// comes first, so a module that is merely called std, whose packages lie below
// its path, keeps it.
func packageDir(modulePath, pkgPath string) (string, error) {
	if pkgPath == modulePath {
		return ".", nil
	}
	if rest, ok := strings.CutPrefix(pkgPath, modulePath+"/"); ok && rest != "" {
		return rest, nil
	}
	if modulePath == "std" && pkgPath != "" {
		return pkgPath, nil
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

// extract builds the nodes and the imports and calls edges of the node
// packages (docs/go-analyzer.md, "Node IDs", "Packages", and "How Go Constructs
// Are Recorded"). The result passes the writer's self-check for any source:
// when a type error makes declarations collide, only the first one is a node,
// and a call is an edge only when its source and target are nodes. An error
// means a bug of the analyzer.
//
// It works in two passes. The first makes the nodes and the imports edges of
// every package and records where each declaration is (declAt). The second
// makes the calls edges: a call can target a package that sorts after the
// caller's, so every declaration must be known before the first call is
// classified.
func extract(rw rewriter, modulePath string, nodePkgs []*packages.Package) (graph, error) {
	var g graph
	isNode := make(map[string]bool, len(nodePkgs))
	for _, p := range nodePkgs {
		isNode[p.PkgPath] = true
	}
	external := make(map[string]node)
	declAt := make(map[token.Pos]string)
	filesOf := make([][]sourceFile, len(nodePkgs))

	for i, p := range nodePkgs {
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
		filesOf[i] = files
		decls, err := declarations(rw, p, pkgID, files, declAt)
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

	for i, p := range nodePkgs {
		edges, err := callEdges(rw, p, "go:"+p.PkgPath, filesOf[i], declAt, isNode, external)
		if err != nil {
			return graph{}, err
		}
		g.Edges = append(g.Edges, edges...)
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

// declaration is a node that may stand, with the position of its name in the
// file set of the load. When dedupe keeps one of several declarations with one
// id, only its position finds the node: a call resolves to the declaration that
// the type checker keeps, and the others have another position.
type declaration struct {
	node node
	pos  token.Pos
}

// candidate is a declaration that may become a node. An interface also carries
// the method nodes written in its type literal, which stand or fall with it.
type candidate struct {
	declaration
	methods []declaration
}

func compareNodes(a, b node) int {
	return compareLocations(*a.Loc, *b.Loc)
}

// declarations returns the function, type, interface, and method nodes of p.
// files must be sorted by path. When declarations of one package produce the
// same id, which only a type error allows, the one that comes first in (file,
// line, col) order is the node.
//
// It also records the id of every node in declAt, under the position of the
// declaration's name. The type checker gives the same position to the function,
// type, or method that it makes of a declaration, so declAt finds the node that
// a call targets.
func declarations(rw rewriter, p *packages.Package, pkgID string, files []sourceFile, declAt map[token.Pos]string) ([]node, error) {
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
				candidates = append(candidates, candidate{declaration: declaration{node: n, pos: d.Name.Pos()}})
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
					c := candidate{declaration: declaration{node: n, pos: ts.Name.Pos()}}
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

	var decls []declaration
	typeIDs := make(map[string]bool)
	for _, c := range kept {
		decls = append(decls, c.declaration)
		decls = append(decls, c.methods...)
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
			decls = append(decls, declaration{pos: d.Name.Pos(), node: node{
				ID:     typeID + "." + d.Name.Name,
				Kind:   kindMethod,
				Name:   d.Name.Name,
				Parent: typeID,
				Loc:    loc,
			}})
		}
	}
	decls = dedupe(decls, func(d declaration) node { return d.node })
	nodes := make([]node, len(decls))
	for i, d := range decls {
		nodes[i] = d.node
		declAt[d.pos] = d.node.ID
	}
	return nodes, nil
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
func interfaceMethods(rw rewriter, p *packages.Package, iface node, lit *ast.InterfaceType) ([]declaration, error) {
	var methods []declaration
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
		methods = append(methods, declaration{pos: name.Pos(), node: node{
			ID:     iface.ID + "." + name.Name,
			Kind:   kindMethod,
			Name:   name.Name,
			Parent: iface.ID,
			Loc:    loc,
		}})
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

// callKind says what a call is in the graph.
type callKind int

const (
	notACall        callKind = iota // no edge
	callEstablished                 // an established edge to a node
	callUnresolved                  // an unresolved edge
)

// callCollector collects the calls edges of one package.
type callCollector struct {
	rw       rewriter
	p        *packages.Package
	declAt   map[token.Pos]string
	isNode   map[string]bool
	external map[string]node
	edges    []edge
	err      error // the first error of locate, which ends the walk
}

// callEdges returns the calls edges of p. The source of a call is the function
// or method whose body holds it, function literals included, or the package
// when it is in the initializer of a package-level variable or constant. A body
// whose declaration is not a node has no edges. Each call is one edge with one
// site, and writeStream merges the edges that share their key.
//
// declAt, isNode, and external are those of extract. A call to a declaration
// outside the module adds nodes to external.
func callEdges(rw rewriter, p *packages.Package, pkgID string, files []sourceFile, declAt map[token.Pos]string, isNode map[string]bool, external map[string]node) ([]edge, error) {
	if p.TypesInfo == nil {
		return nil, nil
	}
	c := &callCollector{rw: rw, p: p, declAt: declAt, isNode: isNode, external: external}
	for _, f := range files {
		for _, decl := range f.syntax.Decls {
			switch d := decl.(type) {
			case *ast.FuncDecl:
				if source, ok := declAt[d.Name.Pos()]; ok && d.Body != nil {
					c.collect(source, d.Body)
				}
			case *ast.GenDecl:
				if d.Tok == token.VAR || d.Tok == token.CONST {
					c.collect(pkgID, d)
				}
			}
		}
	}
	return c.edges, c.err
}

// collect adds an edge for every call under root, nested calls and function
// literals included.
func (c *callCollector) collect(source string, root ast.Node) {
	ast.Inspect(root, func(n ast.Node) bool {
		call, ok := n.(*ast.CallExpr)
		if !ok || c.err != nil {
			return c.err == nil
		}
		kind, target := c.classify(call)
		if kind == notACall {
			return true
		}
		site, err := locate(c.rw, c.p, call.Lparen)
		if err != nil {
			c.err = err
			return false
		}
		e := edge{Kind: edgeCalls, Source: source, Target: target, Certainty: certaintyEstablished, Sites: []location{*site}}
		if kind == callUnresolved {
			e.Certainty = certaintyUnresolved
		}
		c.edges = append(c.edges, e)
		return true
	})
}

// classify decides what a call is: an edge to the node that the type checker
// resolves the callee to, an edge without a target, or no edge.
func (c *callCollector) classify(call *ast.CallExpr) (callKind, string) {
	info := c.p.TypesInfo
	fun := unparen(call.Fun)
	if _, ok := fun.(*ast.FuncLit); ok {
		// The literal's body belongs to the enclosing declaration, and the call
		// of the literal itself has no target to name.
		return notACall, ""
	}
	if tv := info.Types[fun]; tv.IsType() || tv.IsBuiltin() {
		return notACall, ""
	}
	switch obj := typeutil.Callee(info, call).(type) {
	case *types.Func:
		return c.function(obj)
	case *types.Var, nil:
		// A variable, a parameter, or a field holds the function, and so does the
		// result of a call, an index expression, or a type assertion. The type
		// checker records the type of every call that it accepts, and none of a
		// call of something that is no function, such as an int or a value of a
		// type parameter that is no function type.
		if _, ok := info.Types[call]; ok {
			return callUnresolved, ""
		}
	}
	return notACall, ""
}

// function classifies a call of a function or a method. typeutil.Callee has
// already replaced an instantiation with the generic declaration.
func (c *callCollector) function(f *types.Func) (callKind, string) {
	pkg := f.Pkg()
	if pkg == nil {
		return notACall, ""
	}
	var named *types.Named
	if recv := f.Signature().Recv(); recv != nil {
		if named = declaredType(recv.Type()); named == nil {
			// The method of an interface that is no node: written in place, or
			// declared inside a function.
			return callUnresolved, ""
		}
	}
	if c.isNode[pkg.Path()] {
		if id, ok := c.declAt[f.Pos()]; ok {
			return callEstablished, id
		}
		// A type error kept the declaration from being a node, so there is no
		// target to name.
		return notACall, ""
	}
	return callEstablished, c.externalTarget(pkg, named, f)
}

// declaredType returns the named type that a method's receiver type names, or
// nil when the receiver is anything else. The receiver may be a pointer, and an
// alias is the type it names. An instantiation is the generic type.
func declaredType(recv types.Type) *types.Named {
	if ptr, ok := types.Unalias(recv).(*types.Pointer); ok {
		recv = ptr.Elem()
	}
	named, ok := types.Unalias(recv).(*types.Named)
	if !ok {
		return nil
	}
	named = named.Origin()
	obj := named.Obj()
	if obj.Pkg() == nil || obj.Pkg().Scope().Lookup(obj.Name()) != obj {
		return nil
	}
	return named
}

// externalTarget returns the id of the node of a function or a method outside
// the module, and adds to external the nodes that it needs: the package, and for
// a method the type or interface that declares it. named is the type of the
// method's receiver, or nil for a function.
func (c *callCollector) externalTarget(pkg *types.Package, named *types.Named, f *types.Func) string {
	pkgID := "go:" + pkg.Path()
	if _, ok := c.external[pkgID]; !ok {
		name := pkg.Name()
		if name == "" {
			name = path.Base(pkg.Path())
		}
		c.external[pkgID] = node{ID: pkgID, Kind: kindPackage, Name: name, External: true}
	}
	if named == nil {
		id := pkgID + "#" + f.Name()
		c.external[id] = node{ID: id, Kind: kindFunction, Name: f.Name(), Parent: pkgID, External: true}
		return id
	}
	typeName := named.Obj().Name()
	typeID := pkgID + "#" + typeName
	kind := kindType
	if types.IsInterface(named.Underlying()) {
		kind = kindInterface
	}
	c.external[typeID] = node{ID: typeID, Kind: kind, Name: typeName, Parent: pkgID, External: true}
	id := typeID + "." + f.Name()
	c.external[id] = node{ID: id, Kind: kindMethod, Name: f.Name(), Parent: typeID, External: true}
	return id
}
