package main

import (
	"context"
	"encoding/json"
	"fmt"
	"go/parser"
	"go/scanner"
	"go/token"
	"os"
	"path"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/packages"
)

func TestParsePos(t *testing.T) {
	tests := []struct {
		in        string
		file      string
		line, col int
	}{
		{"", "", 0, 0},
		{"-", "", 0, 0},
		{"a.go:3", "a.go", 3, 0},
		{"a.go:3:4", "a.go", 3, 4},
		{"sub/a.go:3:4", "sub/a.go", 3, 4},
		{"/x:y/a.go:3:4", "/x:y/a.go", 3, 4},
		{"/x:y/a.go:3", "/x:y/a.go", 3, 0},
		{"a.go", "a.go", 0, 0},
		{"a.go:", "a.go:", 0, 0},
		{"a.go:x:4", "a.go:x", 4, 0},
		{"a.go:1:2:3", "a.go:1", 2, 3},
		{"a.go:99999999999999999999", "a.go:99999999999999999999", 0, 0},
		{"a.go:+3", "a.go:+3", 0, 0},
	}
	for _, tt := range tests {
		file, line, col := parsePos(tt.in)
		if file != tt.file || line != tt.line || col != tt.col {
			t.Errorf("parsePos(%q) = %q, %d, %d; want %q, %d, %d", tt.in, file, line, col, tt.file, tt.line, tt.col)
		}
	}
}

func TestReceiverIdent(t *testing.T) {
	tests := []struct {
		expr string
		want string // "" for none
	}{
		{"T", "T"},
		{"*T", "T"},
		{"T[K]", "T"},
		{"*T[K, V]", "T"},
		{"(T)", "T"},
		{"(*T)", "T"},
		{"*(T)", "T"},
		{"((*T[K]))", "T"},
		{"pkg.T", ""},
		{"*pkg.T", ""},
		{"[]T", ""},
		{"map[K]V", ""},
		{"func()", ""},
	}
	for _, tt := range tests {
		expr, err := parser.ParseExpr(tt.expr)
		if err != nil {
			t.Fatalf("%s: %v", tt.expr, err)
		}
		got := ""
		if ident := receiverIdent(expr); ident != nil {
			got = ident.Name
		}
		if got != tt.want {
			t.Errorf("receiverIdent(%s) = %q, want %q", tt.expr, got, tt.want)
		}
	}
}

func TestPackageDir(t *testing.T) {
	tests := []struct {
		module, pkg string
		want        string
		wantErr     bool
	}{
		{"example.com/app", "example.com/app", ".", false},
		{"example.com/app", "example.com/app/a", "a", false},
		{"example.com/app", "example.com/app/a/b/c", "a/b/c", false},
		{"example.com/app", "example.com/application", "", true},
		{"example.com/app", "example.com/app/", "", true},
		{"example.com/app", "example.com/other", "", true},
		{"example.com/app", "fmt", "", true},

		// The standard library, module std: the import path is the directory,
		// because no import path of it starts with the module path.
		{"std", "fmt", "fmt", false},
		{"std", "net/http", "net/http", false},
		{"std", "crypto/internal/fips140/aes", "crypto/internal/fips140/aes", false},
		{"std", "", "", true},
		// A module that is merely called std has packages below its path.
		{"std", "std", ".", false},
		{"std", "std/a/b", "a/b", false},
		// The tools, module cmd: below the module path, as for any module.
		{"cmd", "cmd/go", "go", false},
		{"cmd", "cmd/go/internal/load", "go/internal/load", false},
		{"cmd", "cmd", ".", false},
		{"cmd", "fmt", "", true},
		// Only the module std is special. Another module whose path merely
		// begins with std or cmd is not.
		{"stdlib", "fmt", "", true},
		{"example.com/std", "fmt", "", true},
	}
	for _, tt := range tests {
		got, err := packageDir(tt.module, tt.pkg)
		if (err != nil) != tt.wantErr || got != tt.want {
			t.Errorf("packageDir(%q, %q) = %q, %v; want %q, error: %v", tt.module, tt.pkg, got, err, tt.want, tt.wantErr)
		}
	}
}

// TestAnalyzed checks which packages belong to the analyzed code. The go
// command gives the packages of the Go distribution (the modules std and cmd,
// GOROOT/src and GOROOT/src/cmd) no module at all, so for those two modules the
// analyzed code is what has no module, lies inside the root and outside its
// vendor directory, and has an import path of that module. For any other
// module, a package without a module is external, as before.
func TestAnalyzed(t *testing.T) {
	join := filepath.Join
	sep := string(filepath.Separator)
	stdRoot := join(sep, "goroot", "src")
	cmdRoot := join(stdRoot, "cmd")
	appRoot := join(sep, "work", "app")
	appModule := &packages.Module{Path: "example.com/app", Main: true}
	other := &packages.Module{Path: "golang.org/x/mod"}

	tests := []struct {
		name       string
		modulePath string
		root       string
		p          *packages.Package
		want       bool
	}{
		// std: no module, inside the root, not vendored.
		{"std: fmt", "std", stdRoot, &packages.Package{PkgPath: "fmt", Dir: join(stdRoot, "fmt")}, true},
		{"std: nested", "std", stdRoot, &packages.Package{PkgPath: "net/http", Dir: join(stdRoot, "net", "http")}, true},
		{"std: unsafe", "std", stdRoot, &packages.Package{PkgPath: "unsafe", Dir: join(stdRoot, "unsafe")}, true},
		{"std: the root itself", "std", stdRoot, &packages.Package{PkgPath: "std", Dir: stdRoot}, true},
		{"std: a directory named vendor deeper down", "std", stdRoot, &packages.Package{PkgPath: "a/vendor/b", Dir: join(stdRoot, "a", "vendor", "b")}, true},
		{"std: vendored", "std", stdRoot, &packages.Package{
			PkgPath: "vendor/golang.org/x/net/dns/dnsmessage",
			Dir:     join(stdRoot, "vendor", "golang.org", "x", "net", "dns", "dnsmessage"),
		}, false},
		{"std: vendor directory with another import path", "std", stdRoot, &packages.Package{PkgPath: "golang.org/x/net", Dir: join(stdRoot, "vendor", "golang.org", "x", "net")}, false},
		{"std: import path vendor/ in another directory", "std", stdRoot, &packages.Package{PkgPath: "vendor/x", Dir: join(stdRoot, "x")}, false},
		{"std: the vendor directory itself", "std", stdRoot, &packages.Package{PkgPath: "x", Dir: join(stdRoot, "vendor")}, false},
		{"std: directory outside the root", "std", stdRoot, &packages.Package{PkgPath: "fmt", Dir: join(sep, "elsewhere", "fmt")}, false},
		{"std: a name inside the root that starts with two dots", "std", stdRoot, &packages.Package{PkgPath: "x", Dir: join(stdRoot, "..x")}, true},
		{"std: directory of a sibling with the same prefix", "std", stdRoot, &packages.Package{PkgPath: "fmt", Dir: stdRoot + "x" + sep + "fmt"}, false},
		{"std: no directory", "std", stdRoot, &packages.Package{PkgPath: "fmt"}, false},
		{"std: a package of another module", "std", stdRoot, &packages.Package{PkgPath: "example.org/dep", Dir: join(stdRoot, "dep"), Module: other}, false},
		// A module that is merely called std is analyzed like any other module.
		{"std: main module", "std", stdRoot, &packages.Package{PkgPath: "std/a", Dir: join(stdRoot, "a"), Module: &packages.Module{Path: "std", Main: true}}, true},
		{"std: main module without a directory", "std", stdRoot, &packages.Package{PkgPath: "std/a", Module: &packages.Module{Path: "std", Main: true}}, false},

		// cmd: no module, inside the root, not vendored, below cmd/.
		{"cmd: go", "cmd", cmdRoot, &packages.Package{PkgPath: "cmd/go", Dir: join(cmdRoot, "go")}, true},
		{"cmd: internal", "cmd", cmdRoot, &packages.Package{PkgPath: "cmd/internal/objabi", Dir: join(cmdRoot, "internal", "objabi")}, true},
		// The go command gives the vendored packages of cmd an import path
		// below cmd/vendor/, so only their directory keeps them out.
		{"cmd: vendored without a module", "cmd", cmdRoot, &packages.Package{
			PkgPath: "cmd/vendor/golang.org/x/mod/modfile",
			Dir:     join(cmdRoot, "vendor", "golang.org", "x", "mod", "modfile"),
		}, false},
		{"cmd: vendored with a module", "cmd", cmdRoot, &packages.Package{
			PkgPath: "cmd/vendor/golang.org/x/mod/modfile",
			Dir:     join(cmdRoot, "vendor", "golang.org", "x", "mod", "modfile"),
			Module:  other,
		}, false},
		{"cmd: vendored, with the import path of its own module", "cmd", cmdRoot, &packages.Package{
			PkgPath: "golang.org/x/mod/modfile",
			Dir:     join(cmdRoot, "vendor", "golang.org", "x", "mod", "modfile"),
		}, false},
		{"cmd: import path cmd/ under the vendor directory", "cmd", cmdRoot, &packages.Package{PkgPath: "cmd/x", Dir: join(cmdRoot, "vendor", "x")}, false},
		{"cmd: import path of another module in the root", "cmd", cmdRoot, &packages.Package{PkgPath: "golang.org/x/mod/modfile", Dir: join(cmdRoot, "x")}, false},
		{"cmd: the standard library, outside the root", "cmd", cmdRoot, &packages.Package{PkgPath: "fmt", Dir: join(stdRoot, "fmt")}, false},
		{"cmd: the vendored standard library, outside the root", "cmd", cmdRoot, &packages.Package{PkgPath: "vendor/golang.org/x/net/idna", Dir: join(stdRoot, "vendor", "golang.org", "x", "net", "idna")}, false},
		{"cmd: no directory", "cmd", cmdRoot, &packages.Package{PkgPath: "cmd/go"}, false},
		{"cmd: main module", "cmd", cmdRoot, &packages.Package{PkgPath: "cmd/a", Dir: join(cmdRoot, "a"), Module: &packages.Module{Path: "cmd", Main: true}}, true},

		// Every other module: the main module's packages with a directory.
		{"other: main module", "example.com/app", appRoot, &packages.Package{PkgPath: "example.com/app/a", Dir: join(appRoot, "a"), Module: appModule}, true},
		{"other: main module without a directory", "example.com/app", appRoot, &packages.Package{PkgPath: "example.com/app/a", Module: appModule}, false},
		{"other: no module", "example.com/app", appRoot, &packages.Package{PkgPath: "example.com/app/a", Dir: join(appRoot, "a")}, false},
		{"other: the standard library is external", "example.com/app", appRoot, &packages.Package{PkgPath: "fmt", Dir: join(stdRoot, "fmt")}, false},
		{"other: no module, even with a std-like path", "example.com/app", appRoot, &packages.Package{PkgPath: "fmt", Dir: join(appRoot, "fmt")}, false},
		{"other: another module", "example.com/app", appRoot, &packages.Package{PkgPath: "golang.org/x/mod/modfile", Dir: join(appRoot, "vendor", "golang.org", "x", "mod", "modfile"), Module: other}, false},
		{"other: path that only starts with std", "stdlib", appRoot, &packages.Package{PkgPath: "fmt", Dir: join(appRoot, "fmt")}, false},
		{"other: path that only ends with cmd", "example.com/cmd", appRoot, &packages.Package{PkgPath: "cmd/go", Dir: join(appRoot, "go")}, false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			s := scope{modulePath: tt.modulePath, root: tt.root}
			if got := s.analyzed(tt.p); got != tt.want {
				t.Errorf("scope{%q, %q}.analyzed(%q in %q, module %v) = %v, want %v", tt.modulePath, tt.root, tt.p.PkgPath, tt.p.Dir, tt.p.Module, got, tt.want)
			}
		})
	}
}

// TestModulesCalledStdAndCmd checks that a module of a user that is merely
// called std or cmd is analyzed like any other: the go command assigns its
// packages to the main module, and their dir is below the module path.
func TestModulesCalledStdAndCmd(t *testing.T) {
	for _, name := range []string{"std", "cmd"} {
		t.Run(name, func(t *testing.T) {
			dir := newModule(t, "module "+name+"\n\ngo 1.27.0\n")
			writeFile(t, filepath.Join(dir, "a", "a.go"), "package a\n\nfunc F() {}\n")
			nodes, _, diags := decodeStream(t, analyzeDir(t, dir, linuxAMD64))
			if len(diags) != 0 {
				t.Errorf("diagnostics = %v, want none", diags)
			}
			want := []node{
				{Type: "node", ID: "go:" + name + "/a", Kind: kindPackage, Name: "a", Dir: "a"},
				{Type: "node", ID: "go:" + name + "/a#F", Kind: kindFunction, Name: "F", Parent: "go:" + name + "/a", Loc: &location{File: "a/a.go", Line: 3, Col: 6}},
			}
			if !reflect.DeepEqual(nodes, want) {
				t.Errorf("nodes = %+v, want %+v", nodes, want)
			}
		})
	}
}

func TestInitID(t *testing.T) {
	for _, tt := range []struct {
		ordinal int
		want    string
	}{
		{1, "go:example.com/a#init@x.go"},
		{2, "go:example.com/a#init@x.go#2"},
		{3, "go:example.com/a#init@x.go#3"},
		{10, "go:example.com/a#init@x.go#10"},
	} {
		if got := initID("go:example.com/a", "x.go", tt.ordinal); got != tt.want {
			t.Errorf("initID(%d) = %q, want %q", tt.ordinal, got, tt.want)
		}
	}
}

func TestParseFileKeepsPositionsOnDisk(t *testing.T) {
	// The //line directive moves every later position to /nonexistent/gen.y,
	// which the parser reports. The hook reports the file and line on disk.
	src := "package p\n\nfunc a() {}\n\n//line /nonexistent/gen.y:10:1\nfunc b() { x := }\n"
	fset := token.NewFileSet()
	f, err := parseFile(fset, "/abs/p.go", []byte(src))
	if f == nil {
		t.Fatal("no file for a source with syntax errors")
	}
	list, ok := err.(scanner.ErrorList)
	if !ok || len(list) == 0 {
		t.Fatalf("err = %v, want a scanner.ErrorList", err)
	}
	for _, e := range list {
		if e.Pos.Filename != "/abs/p.go" || e.Pos.Line != 6 {
			t.Errorf("%v: want /abs/p.go on line 6", e)
		}
	}

	// A source that parses has no error to move, and a file that is not Go has
	// no syntax tree to find the positions in.
	if _, err := parseFile(token.NewFileSet(), "/abs/p.go", []byte("package p\n")); err != nil {
		t.Errorf("err = %v, want nil", err)
	}
	if _, err := parseFile(token.NewFileSet(), "/abs/p.go", []byte("")); err == nil {
		t.Errorf("an empty file parsed")
	}
}

// goModule is a module that the tests below write and analyze.
type goModule map[string]string

// analyzeModule writes the module, runs the analyzer on it for linux/amd64, and
// returns the decoded records.
func analyzeModule(t *testing.T, files goModule) (nodes []node, edges []edge, diags []diagnostic) {
	t.Helper()
	dir := newModule(t, plainGoMod)
	for name, content := range files {
		writeFile(t, filepath.Join(dir, name), content)
	}
	return decodeStream(t, analyzeDir(t, dir, linuxAMD64))
}

// decodeStream returns the nodes, edges, and diagnostics of a stream.
func decodeStream(t *testing.T, stream string) (nodes []node, edges []edge, diags []diagnostic) {
	t.Helper()
	for _, line := range strings.Split(strings.TrimSuffix(stream, "\n"), "\n") {
		var head struct {
			Type string `json:"type"`
		}
		if err := json.Unmarshal([]byte(line), &head); err != nil {
			t.Fatal(err)
		}
		switch head.Type {
		case "node":
			var n node
			if err := json.Unmarshal([]byte(line), &n); err != nil {
				t.Fatal(err)
			}
			nodes = append(nodes, n)
		case "edge":
			var e edge
			if err := json.Unmarshal([]byte(line), &e); err != nil {
				t.Fatal(err)
			}
			edges = append(edges, e)
		case "diagnostic":
			var d diagnostic
			if err := json.Unmarshal([]byte(line), &d); err != nil {
				t.Fatal(err)
			}
			diags = append(diags, d)
		}
	}
	return nodes, edges, diags
}

// nodeIDs returns the ids of the nodes without the module path, in stream order.
func nodeIDs(nodes []node) []string {
	var ids []string
	for _, n := range nodes {
		ids = append(ids, strings.TrimPrefix(n.ID, "go:example.com/plain"))
	}
	return ids
}

// shortID shortens the id of a node of the module that analyzeModule writes:
// the module path is dropped, so the package is ".", and the package sub is
// "sub", and a declaration of the package is "#F". The ids of external nodes
// stay as they are.
func shortID(id string) string {
	rest, ok := strings.CutPrefix(id, "go:example.com/plain")
	switch {
	case !ok:
		return id
	case rest == "":
		return "."
	}
	return strings.TrimPrefix(rest, "/")
}

// callLines returns the calls edges of a stream, one line each and in stream
// order: the source, "-> target" for an established call, the certainty, and
// every site as file:line:col.
func callLines(edges []edge) []string {
	var lines []string
	for _, e := range edges {
		if e.Kind != edgeCalls {
			continue
		}
		line := shortID(e.Source)
		if e.Target != "" {
			line += " -> " + shortID(e.Target)
		}
		line += " " + e.Certainty
		for _, s := range e.Sites {
			line += fmt.Sprintf(" %s:%d:%d", s.File, s.Line, s.Col)
		}
		lines = append(lines, line)
	}
	return lines
}

// checkCalls compares the calls edges of a stream with want, which lists every
// calls edge there is, so an edge that is missing or extra is a difference.
// It also checks that each site is an opening parenthesis in the source, which
// guards the positions that the tests write by hand.
func checkCalls(t *testing.T, files goModule, edges []edge, want ...string) {
	t.Helper()
	if got := callLines(edges); !slices.Equal(got, want) {
		t.Errorf("calls edges:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	for _, e := range edges {
		if e.Kind != edgeCalls {
			continue
		}
		for _, s := range e.Sites {
			lines := strings.Split(files[s.File], "\n")
			if s.Line < 1 || s.Line > len(lines) || s.Col > len(lines[s.Line-1]) || lines[s.Line-1][s.Col-1] != '(' {
				t.Errorf("the site %s:%d:%d of %s is not an opening parenthesis", s.File, s.Line, s.Col, shortID(e.Source))
			}
		}
	}
}

func TestCallsToDeclaredFunctionsAndConcreteMethods(t *testing.T) {
	files := goModule{
		"a.go": `package plain

import "example.com/plain/sub"

type T struct{}

func (T) M()  {}
func (*T) P() {}

type A = T

func (A) ViaAlias() {}

// E promotes the methods of T.
type E struct{ T }

type G[K comparable] struct{}

func (G[K]) Get() {}

func Gen[K comparable](k K) {}

func Same() {}

func Caller() {
	Same()
	var t T
	t.M()
	t.P()
	t.ViaAlias()
	var e E
	e.M()
	T.M(t)
	(*T).P(&t)
	var g G[int]
	g.Get()
	Gen(1)
	Gen[int](1)
	Same()
	sub.F()
	var s sub.S
	s.Do()
	var b sub.Box[int]
	b.Put(1)
}
`,
		// The package sub sorts after the package that calls into it.
		"sub/sub.go": "package sub\n\ntype S struct{}\n\nfunc (S) Do() {}\n\nfunc F() {}\n\ntype Box[T any] struct{}\n\nfunc (Box[T]) Put(T) {}\n",
	}
	_, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	checkCalls(t, files, edges,
		// A promoted method and a method expression target the method itself.
		"#Caller -> #G.Get established a.go:36:7",
		"#Caller -> #Gen established a.go:37:5 a.go:38:10",
		"#Caller -> #Same established a.go:26:6 a.go:39:6",
		"#Caller -> #T.M established a.go:28:5 a.go:32:5 a.go:33:5",
		"#Caller -> #T.P established a.go:29:5 a.go:34:8",
		"#Caller -> #T.ViaAlias established a.go:30:12",
		// The method of an instantiated generic type of another package.
		"#Caller -> sub#Box.Put established a.go:44:7",
		"#Caller -> sub#F established a.go:40:7",
		"#Caller -> sub#S.Do established a.go:42:6",
	)
}

// externalNodes returns the external nodes of a stream, one line each and in
// stream order: the id, the kind, the name, and the parent. It fails the test
// for an external node that has a loc, and for an id with a type argument,
// which no node has: a call of an instantiated generic targets the
// uninstantiated declaration.
func externalNodes(t *testing.T, nodes []node) []string {
	t.Helper()
	var lines []string
	for _, n := range nodes {
		if strings.Contains(n.ID, "[") {
			t.Errorf("the id %q has a type argument", n.ID)
		}
		if !n.External {
			continue
		}
		if n.Loc != nil {
			t.Errorf("the external node %s has a loc", n.ID)
		}
		line := n.ID + " " + n.Kind + " " + n.Name
		if n.Parent != "" {
			line += " in " + n.Parent
		}
		lines = append(lines, line)
	}
	return lines
}

func TestCallsToExternalDeclarations(t *testing.T) {
	files := goModule{
		"a.go": `package plain

import (
	"fmt"
	"os"
	"slices"
	"strings"
	"sync/atomic"
)

func Caller() {
	fmt.Sprint(1)
	var b strings.Builder
	b.WriteString("x")
	strings.ToUpper("x")
	slices.Sort([]int{})
	var p atomic.Pointer[int]
	p.Load()
	var m os.FileMode
	m.IsDir()
	var w W
	w.WriteString("y")
}

type W struct{ *strings.Builder }
`,
	}
	nodes, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	checkCalls(t, files, edges,
		"#Caller -> go:fmt#Sprint established a.go:12:12",
		// os.FileMode is an alias of fs.FileMode, so the method is declared in
		// io/fs, which no package of the module imports.
		"#Caller -> go:io/fs#FileMode.IsDir established a.go:20:9",
		// The instantiations target the generic declarations.
		"#Caller -> go:slices#Sort established a.go:16:13",
		// W promotes the method of the type it embeds.
		"#Caller -> go:strings#Builder.WriteString established a.go:14:15 a.go:22:15",
		"#Caller -> go:strings#ToUpper established a.go:15:17",
		"#Caller -> go:sync/atomic#Pointer.Load established a.go:18:8",
	)
	want := []string{
		"go:fmt package fmt",
		"go:fmt#Sprint function Sprint in go:fmt",
		"go:io/fs package fs",
		"go:io/fs#FileMode type FileMode in go:io/fs",
		"go:io/fs#FileMode.IsDir method IsDir in go:io/fs#FileMode",
		"go:os package os",
		"go:slices package slices",
		"go:slices#Sort function Sort in go:slices",
		"go:strings package strings",
		"go:strings#Builder type Builder in go:strings",
		"go:strings#Builder.WriteString method WriteString in go:strings#Builder",
		"go:strings#ToUpper function ToUpper in go:strings",
		"go:sync/atomic package atomic",
		"go:sync/atomic#Pointer type Pointer in go:sync/atomic",
		"go:sync/atomic#Pointer.Load method Load in go:sync/atomic#Pointer",
	}
	if got := externalNodes(t, nodes); !slices.Equal(got, want) {
		t.Errorf("external nodes:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func TestCallsToInterfaceMethods(t *testing.T) {
	files := goModule{
		"a.go": `package plain

import "io"

type I interface{ M() }

type J interface {
	I
	N()
}

type K I

type Getter[T any] interface{ Get() T }

type S struct{ I }

func Caller(i I, j J, k K, g Getter[int], s S, r io.Reader, rc io.ReadCloser, rs struct{ io.Reader }) {
	i.M()
	j.M()
	j.N()
	k.M()
	g.Get()
	s.M()
	r.Read(nil)
	rc.Close()
	rc.Read(nil)
	I.M(i)
	rs.Read(nil)
}

func Constrained[T I](x T) {
	x.M()
}
`,
	}
	nodes, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	// The target is the method of the interface that declares it: the embedded
	// interface, the interface that K is declared from, the interface that S
	// embeds, and the named constraint. The implementation that runs is not
	// identified.
	checkCalls(t, files, edges,
		"#Caller -> #Getter.Get established a.go:23:7",
		"#Caller -> #I.M established a.go:19:5 a.go:20:5 a.go:22:5 a.go:24:5 a.go:28:5",
		"#Caller -> #J.N established a.go:21:5",
		"#Caller -> go:io#Closer.Close established a.go:26:10",
		"#Caller -> go:io#Reader.Read established a.go:25:8 a.go:27:9 a.go:29:9",
		"#Constrained -> #I.M established a.go:33:5",
	)
	want := []string{
		"go:io package io",
		"go:io#Closer interface Closer in go:io",
		"go:io#Closer.Close method Close in go:io#Closer",
		"go:io#Reader interface Reader in go:io",
		"go:io#Reader.Read method Read in go:io#Reader",
	}
	if got := externalNodes(t, nodes); !slices.Equal(got, want) {
		t.Errorf("external nodes:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func TestUnresolvedCalls(t *testing.T) {
	files := goModule{
		"a.go": `package plain

type T struct{}

func (T) M() {}

type I interface{ M() }

type Holder struct{ Fn func() }

type Wrapper interface {
	interface{ Q() }
}

type AI = interface{ Z() }

var Var func()

func ret() func() { return nil }

func InPlace(p interface{ Close() error }) {
	p.Close()
	p.Close()
}

func InPlaceConstraint[X interface{ M() }](x X) {
	x.M()
}

func InFunction() {
	type I interface{ M() }
	var l I
	l.M()
}

func Embedded(w Wrapper) {
	w.Q()
}

func Alias(a AI) {
	a.Z()
}

func Values(h Holder, f func(), fs []func(), a any) {
	h.Fn()
	f()
	Var()
	fs[0]()
	a.(func())()
	ret()()
	m := T{}.M
	m()
}

func FuncTypeParam[F ~func()](f F) {
	f()
}
`,
	}
	_, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	// An in-place interface, one declared in a function (even when it takes the
	// name of one that is a node), and one embedded in a named interface are no
	// nodes, so the call of their methods cannot name a target. Neither can a
	// call through a function value. All unresolved calls of one source are one
	// edge.
	checkCalls(t, files, edges,
		"#Alias unresolved a.go:41:5",
		"#Embedded unresolved a.go:37:5",
		// A value of a type parameter whose type set is function types.
		"#FuncTypeParam unresolved a.go:56:3",
		"#InFunction unresolved a.go:33:5",
		"#InPlace unresolved a.go:22:9 a.go:23:9",
		"#InPlaceConstraint unresolved a.go:27:5",
		// The call of a function value that ret() returns, a type assertion, a
		// slice element, a field, a parameter, a variable, and a method value.
		"#Values unresolved a.go:45:6 a.go:46:3 a.go:47:5 a.go:48:7 a.go:49:12 a.go:50:7 a.go:52:3",
		"#Values -> #ret established a.go:50:5",
	)
}

func TestCallsThatAreNoEdges(t *testing.T) {
	files := goModule{
		"a.go": `package plain

import (
	"errors"
	"unsafe"
)

type T struct{}

func (T) M() {}

type MyInt int

func F() {}

func _() {
	F()
}

func (T) _() {
	F()
}

func NoEdges(x int, s []int, e error) {
	_ = MyInt(x)
	_ = []byte("x")
	_ = (*T)(nil)
	_ = len(s)
	_ = append(s, 1)
	_ = make([]int, 0)
	_ = unsafe.Sizeof(x)
	_ = e.Error()
	f := F
	m := T.M
	_, _, _ = f, m, errors.New
	func() { F() }()
}
`,
	}
	nodes, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	// Conversions, built-ins, the Error method of error, references that are
	// not called, and the call of a function literal are no calls. The literal's
	// body belongs to NoEdges, and the bodies of the declarations named _
	// belong to no node.
	checkCalls(t, files, edges, "#NoEdges -> #F established a.go:36:12")
	// What nothing calls is not a node: errors.New is only referred to.
	want := []string{"go:errors package errors", "go:unsafe package unsafe"}
	if got := externalNodes(t, nodes); !slices.Equal(got, want) {
		t.Errorf("external nodes:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func TestCallSources(t *testing.T) {
	files := goModule{
		"a.go": `package plain

func F() {}

func G() int { return 1 }

var V = G()

var W = func() int { return G() }

var X, Y = G(), func() { F() }

func init() {
	F()
}

func init() { G() }

func WithLiteral() {
	func() {
		F()
	}()
	defer F()
	go G()
	defer func() { F() }()
}
`,
	}
	_, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	checkCalls(t, files, edges,
		// A package-level initializer, and a function literal in one, are the
		// package's.
		". -> #F established a.go:11:27",
		". -> #G established a.go:7:10 a.go:9:30 a.go:11:13",
		// A function literal belongs to the declaration that holds it, and so do
		// the calls that defer and go start.
		"#WithLiteral -> #F established a.go:21:4 a.go:23:9 a.go:25:18",
		"#WithLiteral -> #G established a.go:24:6",
		// Each init function is a source of its own.
		"#init@a.go -> #F established a.go:14:3",
		"#init@a.go#2 -> #G established a.go:17:16",
	)
}

func TestCallSites(t *testing.T) {
	files := goModule{
		"a.go": `package plain

func F(int) {}

func G() int { return 0 }

var A = G()

func Sites() {
	F(1)
	F (2)
	(F)(3)
	F(
		4,
	)
	_ = "é"; F(5)
}

//line gen.y:100:10
func Generated() { F(6) }
`,
		"b.go": "package plain\n\nvar B = G()\n",
	}
	_, edges, diags := analyzeModule(t, files)
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	// The site is the opening parenthesis of the argument list, not the start of
	// the call and not a parenthesis around the callee. Columns count bytes, and
	// a //line directive changes nothing. The calls of one source and target are
	// one edge, with its sites in order, even when they are in two files.
	checkCalls(t, files, edges,
		". -> #G established a.go:7:10 b.go:3:10",
		"#Generated -> #F established a.go:20:21",
		"#Sites -> #F established a.go:10:3 a.go:11:4 a.go:12:5 a.go:13:3 a.go:16:13",
	)
}

func TestInitNumbering(t *testing.T) {
	nodes, _, diags := analyzeModule(t, goModule{
		"a.go": "package plain\n\nfunc init() {}\n\nfunc F() {}\n\nfunc init() {}\n\nfunc init() {}\n",
		"b.go": "package plain\n\nfunc init() {}\n",
		"c.go": "package plain\n\nfunc init() {}\n\nfunc init() {}\n",
		// A method named init is a method, and does not count.
		"d.go": "package plain\n\ntype T struct{}\n\nfunc (T) init() {}\n\nfunc init() {}\n",
	})
	want := []string{
		"",
		"#F",
		"#T",
		"#T.init",
		"#init@a.go",
		"#init@a.go#2",
		"#init@a.go#3",
		"#init@b.go",
		"#init@c.go",
		"#init@c.go#2",
		"#init@d.go",
	}
	if got := nodeIDs(nodes); !reflect.DeepEqual(got, want) {
		t.Errorf("nodes = %q, want %q", got, want)
	}
	if len(diags) != 0 {
		t.Errorf("diagnostics = %v, want none", diags)
	}
	for _, n := range nodes {
		if strings.Contains(n.ID, "#init@") && n.Name != "init" {
			t.Errorf("node %s has the name %q", n.ID, n.Name)
		}
	}
}

func TestMethodsBelongToDeclaringTypes(t *testing.T) {
	nodes, _, diags := analyzeModule(t, goModule{"x.go": `package plain

import "strings"

type T struct{}
type A = T
type B = A
type I interface{ M() }
type AI = I
type SB = strings.Builder
type G[K comparable, V any] struct{}

func (T) Plain() {}
func (*T) Pointer() {}
func (A) ThroughAlias() {}
func (*B) ThroughTwoAliases() {}
func (*(T)) Parenthesized() {}
func (G[K, V]) Value() {}
func (*G[K, _]) Pointer() {}
func (_) Blank() {}
func (T) _() {}

// Invalid Go: the type checker reports each of these, and none is a node.
func (I) OnInterface() {}
func (AI) OnAliasToInterface() {}
func (SB) OnForeign() {}
func (Unknown) OnUndefined() {}
`})
	want := []string{
		"",
		"#G",
		"#G.Pointer",
		"#G.Value",
		"#I",
		"#I.M",
		"#T",
		"#T.Parenthesized",
		"#T.Plain",
		"#T.Pointer",
		"#T.ThroughAlias",
		"#T.ThroughTwoAliases",
		"go:strings",
	}
	if got := nodeIDs(nodes); !reflect.DeepEqual(got, want) {
		t.Errorf("nodes = %q, want %q", got, want)
	}
	if len(diags) == 0 {
		t.Errorf("no diagnostics for the invalid receivers")
	}
}

func TestDirectoriesWithoutAGoFile(t *testing.T) {
	nodes, edges, diags := analyzeModule(t, goModule{
		"root.go":                "package plain\n\nimport _ \"example.com/plain/imported\"\n",
		"onlytests/only_test.go": "package onlytests\n",
		"excluded/x.go":          "//go:build ignore\n\npackage excluded\n",
		"imported/x.go":          "//go:build ignore\n\npackage imported\n",
	})
	// A directory with no Go file under the configuration is a node only when a
	// package that has one imports it. Its non-test Go files are warnings all
	// the same, so an excluded directory that nothing imports has no node but a
	// warning for its file. A test-only directory has neither.
	want := []string{"", "/imported"}
	if got := nodeIDs(nodes); !reflect.DeepEqual(got, want) {
		t.Errorf("nodes = %q, want %q", got, want)
	}
	if len(edges) != 1 || edges[0].Target != "go:example.com/plain/imported" {
		t.Errorf("edges = %+v", edges)
	}
	var files []string
	for _, d := range diags {
		if d.Severity == severityWarning {
			files = append(files, d.Loc.File)
		}
	}
	if want := []string{"excluded/x.go", "imported/x.go"}; !reflect.DeepEqual(files, want) {
		t.Errorf("warnings for %q, want %q", files, want)
	}
}

// excludedSource is a Go file that the build configuration leaves out. Its
// package name does not matter.
const excludedSource = "//go:build ignore\n\npackage x\n"

// ignoreGoMod is a go.mod with both forms of the ignore directive: ./ign
// names the directory at the root, and anyign names every directory of that
// name.
const ignoreGoMod = "module example.com/plain\n\ngo 1.27.0\n\nignore ./ign\nignore anyign\n"

// TestExcludedFilesOfDirectoriesTheLoadDoesNotReport checks that every
// non-test Go file that ./... covers and that the configuration excludes is one
// warning, wherever its directory is: a package node, a directory that the load
// reports but that is no node, or a directory that the go command does not
// report at all because all its Go files are excluded. Nothing that ./... does
// not cover gives a warning. TestWalkAgreesWithGoList checks the walk's rules
// against the go command itself.
func TestExcludedFilesOfDirectoriesTheLoadDoesNotReport(t *testing.T) {
	dir := newModule(t, ignoreGoMod)
	for name, content := range (goModule{
		// The root has no package, so the go command does not report it.
		"rootx.go": excludedSource,
		// A package node: the warnings come from the load.
		"sub/sub.go": "package sub\n",
		"sub/gen.go": excludedSource,
		// A directory that the load reports and that is no node, because it has
		// only test files besides the excluded one. A test-only directory
		// without one has no warning.
		"mixed/a_test.go":     "package mixed\n",
		"mixed/gen.go":        excludedSource,
		"onlytests/o_test.go": "package onlytests\n",
		// Directories that the go command does not report.
		"deep/er/x.go":         excludedSource,
		"winonly/w_windows.go": "package winonly\n",
		"excluded/x.go":        excludedSource,
		"allx/real.go":         excludedSource,
		// Files that are not Go source of the package: a name that starts with
		// . or _, and a test file.
		"excluded/.x.go":     excludedSource,
		"excluded/_x.go":     excludedSource,
		"excluded/x_test.go": excludedSource,
		// Directories that ./... leaves out, with everything below them.
		"_skip/s.go":           excludedSource,
		".skip/s.go":           excludedSource,
		"testdata/t.go":        excludedSource,
		"a/_b/c/d.go":          excludedSource,
		"a/testdata/y/z.go":    excludedSource,
		"sub/vendor/deep/d.go": excludedSource,
		"nested/go.mod":        "module example.com/nested\n\ngo 1.27.0\n",
		"nested/n.go":          excludedSource,
		"nested/deep/d.go":     excludedSource,
		"ign/i.go":             excludedSource,
		"ign/below/i.go":       excludedSource,
		"x/anyign/i.go":        excludedSource,
		"x/anyign/deeper/i.go": excludedSource,
		// Names that contain the ignore pattern, but are not the directory.
		"x/anyignx/i.go": excludedSource,
		"y/ign/i.go":     excludedSource,
		// A directory named vendor is covered itself, and what lies below it is
		// not.
		"vend/vendor/v.go":        excludedSource,
		"vend/vendor/vendor/v.go": excludedSource,
		// A directory whose import path is malformed. The go command reports
		// it with an error and no directory, and the load cannot say which
		// directory that was, so the walk gives it and what lies below it no
		// warning.
		"my dir/m.go":     "package mydir\n",
		"my dir/ex/x.go":  excludedSource,
		"my dir/ok/ok.go": "package ok\n",
	}) {
		writeFile(t, filepath.Join(dir, name), content)
	}
	// A symbolic link to a directory is never followed. One that is named like
	// a Go file is a file, as the go command takes it.
	for link, target := range map[string]string{
		"link":         "excluded",
		"linkok":       "sub",
		"sub/link.go":  "gen.go",
		"allx/link.go": "real.go",
	} {
		if err := os.Symlink(target, filepath.Join(dir, link)); err != nil {
			t.Fatal(err)
		}
	}

	_, _, diags := decodeStream(t, analyzeDir(t, dir, linuxAMD64))
	var got []string
	for _, d := range diags {
		if d.Severity != severityWarning {
			continue
		}
		if d.Message != "excluded by the build configuration" || d.Loc == nil || d.Loc.Line != 0 {
			t.Errorf("warning %+v, want the message of an excluded file at a file without a line", d)
			continue
		}
		got = append(got, d.Loc.File)
	}
	want := []string{
		"allx/link.go",
		"allx/real.go",
		"deep/er/x.go",
		"excluded/x.go",
		"mixed/gen.go",
		"rootx.go",
		"sub/gen.go",
		"sub/link.go",
		"vend/vendor/v.go",
		"winonly/w_windows.go",
		"x/anyignx/i.go",
		"y/ign/i.go",
	}
	slices.Sort(got)
	if !slices.Equal(got, want) {
		t.Errorf("warnings for\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func TestUnreportedGoFiles(t *testing.T) {
	root := t.TempDir()
	for name, content := range (goModule{
		"a/x.go":        "package a\n",
		"a/x_test.go":   "package a\n",
		"a/.h.go":       "package a\n",
		"a/_u.go":       "package a\n",
		"a/notes.txt":   "text\n",
		"a/dir.go/b.go": "package b\n",
		"b/y.go":        "package b\n",
		"b/c/z.go":      "package c\n",
		"root.go":       "package root\n",
	}) {
		writeFile(t, filepath.Join(root, name), content)
	}
	none := newIgnoreRules(nil)

	// Nothing is reported: the Go files of every directory, below a directory
	// that is a directory named like a Go file as well, and the files
	// at the root.
	got, _ := unreportedGoFiles(root, nil, none)
	want := []string{"a/dir.go/b.go", "a/x.go", "b/c/z.go", "b/y.go", "root.go"}
	if !slices.Equal(got, want) {
		t.Errorf("nothing reported: %q, want %q", got, want)
	}

	// A reported directory gives no warning, whatever module the go command
	// assigned to its package: the walk knows directories only. The directories
	// below it are still its own business.
	reported := map[string]bool{filepath.Join(root, "b"): true, filepath.Join(root, "a", "dir.go"): true, root: true}
	got, _ = unreportedGoFiles(root, reported, none)
	want = []string{"a/x.go", "b/c/z.go"}
	if !slices.Equal(got, want) {
		t.Errorf("b, a/dir.go, and the root reported: %q, want %q", got, want)
	}

	// An ignored directory and its subtree are left out, and the root is
	// never ignored by a name.
	got, _ = unreportedGoFiles(root, nil, newIgnoreRules([]string{"./b", "dir.go"}))
	want = []string{"a/x.go", "root.go"}
	if !slices.Equal(got, want) {
		t.Errorf("b and dir.go ignored: %q, want %q", got, want)
	}

	// The same result when the walk runs twice.
	again, _ := unreportedGoFiles(root, nil, none)
	if second, _ := unreportedGoFiles(root, nil, none); !slices.Equal(again, second) {
		t.Errorf("two walks differ: %q", again)
	}

	// A root that does not exist or is no directory has nothing to list, and
	// the walk of it is not complete.
	if got, complete := unreportedGoFiles(filepath.Join(root, "no-such-dir"), nil, none); len(got) != 0 || complete {
		t.Errorf("a missing root: %q, complete = %v; want none and false", got, complete)
	}

	// A complete walk says so.
	if _, complete := unreportedGoFiles(root, nil, none); !complete {
		t.Errorf("a root that was read: complete = false, want true")
	}
}

// TestUnreportedGoFilesIgnoresTheNameOfTheRoot checks that the rules about the
// names of directories apply to what lies below the root and never to the root
// or the directories above it: a module in a directory named testdata or
// .config is still the module that ./... covers.
func TestUnreportedGoFilesIgnoresTheNameOfTheRoot(t *testing.T) {
	for _, name := range []string{"testdata", ".config", "_x", "vendor"} {
		for _, root := range []string{
			filepath.Join(t.TempDir(), name),
			filepath.Join(t.TempDir(), name, "m"),
		} {
			writeFile(t, filepath.Join(root, "go.mod"), plainGoMod)
			writeFile(t, filepath.Join(root, "root.go"), "package m\n")
			writeFile(t, filepath.Join(root, "sub", "s.go"), "package sub\n")
			got, _ := unreportedGoFiles(root, nil, newIgnoreRules(nil))
			if want := []string{"root.go", "sub/s.go"}; !slices.Equal(got, want) {
				t.Errorf("root %s: %q, want %q", root, got, want)
			}
		}
	}
}

// lockDirectory makes dir unreadable and registers the restoration of its mode
// for the end of the test, so that the temporary directory can be removed. It
// skips the test when the process runs as root, which reads every directory, or
// when the mode leaves the directory readable. Call it after t.TempDir or
// newModule: cleanups run last first, so the mode is back before the removal.
func lockDirectory(t *testing.T, dir string) {
	t.Helper()
	if os.Geteuid() == 0 {
		t.Skip("root reads every directory")
	}
	if err := os.Chmod(dir, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0o755) })
	if _, err := os.ReadDir(dir); err == nil {
		t.Skip("the directory is readable")
	}
}

// TestUnreportedGoFilesReportsUnreadableDirectories checks that the walk says
// when it could not read a directory that it entered, the root included, and
// that it says nothing of a directory that it never enters: one below a name
// that ./... leaves out, one that an ignore rule names, one inside another
// module, and one below a directory named vendor. The go command enters none of
// them either, apart from the one below vendor, where only its match leaves the
// directory out and its walk fails (the pattern's record covers that one: see
// TestUnreadableDirectoryEndToEnd).
func TestUnreportedGoFilesReportsUnreadableDirectories(t *testing.T) {
	none := newIgnoreRules(nil)

	// A directory that the walk enters and cannot read, at each depth.
	for _, locked := range []string{"locked", "deep/er/locked"} {
		root := t.TempDir()
		writeFile(t, filepath.Join(root, "ok", "x.go"), "package ok\n")
		writeFile(t, filepath.Join(root, filepath.FromSlash(locked), "y.go"), "package locked\n")
		writeFile(t, filepath.Join(root, filepath.FromSlash(locked), "below", "z.go"), "package below\n")
		lockDirectory(t, filepath.Join(root, filepath.FromSlash(locked)))
		if _, complete := unreportedGoFiles(root, nil, none); complete {
			t.Errorf("%s cannot be read: complete = true, want false", locked)
		}
	}

	// The root itself: no file, and not complete.
	root := t.TempDir()
	writeFile(t, filepath.Join(root, "root.go"), "package root\n")
	lockDirectory(t, root)
	if got, complete := unreportedGoFiles(root, nil, none); len(got) != 0 || complete {
		t.Errorf("a root that cannot be read: %q, complete = %v; want no file and false", got, complete)
	}

	// Directories that the walk never enters: complete, and the rest is listed.
	root = t.TempDir()
	for name, content := range (goModule{
		"ok/x.go":              "package ok\n",
		"_skip/locked/s.go":    excludedSource,
		".skip/locked/s.go":    excludedSource,
		"testdata/locked/t.go": excludedSource,
		"ign/locked/i.go":      excludedSource,
		"nested/go.mod":        "module example.com/nested\n\ngo 1.27.0\n",
		"nested/locked/n.go":   excludedSource,
		"sub/vendor/v.go":      "package vendor\n",
		"sub/vendor/x/x.go":    "package x\n",
	}) {
		writeFile(t, filepath.Join(root, name), content)
	}
	locked := []string{"_skip/locked", ".skip/locked", "testdata/locked", "ign/locked", "nested/locked", "sub/vendor/x"}
	for _, dir := range locked {
		lockDirectory(t, filepath.Join(root, filepath.FromSlash(dir)))
	}
	got, complete := unreportedGoFiles(root, nil, newIgnoreRules([]string{"./ign"}))
	if want := []string{"ok/x.go", "sub/vendor/v.go"}; !slices.Equal(got, want) || !complete {
		t.Errorf("%q cannot be read, and the walk never enters them: %q, complete = %v; want %q and true", locked, got, complete, want)
	}
}

// walkDiagnostics calls diagnostics for a module at dir whose path is
// example.com/m, as analyze does. The rewriter has no GOROOT and no module
// cache, which it skips.
func walkDiagnostics(dir string, all []*packages.Package) []diagnostic {
	return diagnostics(rewriter{root: dir}, scope{modulePath: "example.com/m", root: dir}, newIgnoreRules(nil), all)
}

// diagnosticLines returns the severity and message of each diagnostic, and the
// file of its loc, if any, in one line each.
func diagnosticLines(diags []diagnostic) []string {
	var lines []string
	for _, d := range diags {
		line := d.Severity + ": " + d.Message
		if d.Loc != nil {
			line += " @ " + d.Loc.File
		}
		lines = append(lines, line)
	}
	return lines
}

// TestUnreadableDirectoryEndToEnd checks the warnings of a module in which the
// go command's walk of ./... stopped at a directory that it cannot read. What ./...
// covers after that is not known, so no file that only the walk finds is a
// warning (c/c.go, d/d.go, and rootx.go here are false ones, and so is z/z.go
// below). The files that the go command lists as ignored for the packages that it
// reported stay, and the go command's error for the pattern is an error
// diagnostic without a loc, which says why.
func TestUnreadableDirectoryEndToEnd(t *testing.T) {
	tests := []struct {
		name     string
		files    goModule
		locked   string   // the directory that cannot be read
		warnings []string // the files of the warnings
		wantErr  string   // the end of the error's message
	}{
		{
			name: "below the root",
			files: goModule{
				// Package a is reported before the walk stops at b, so its
				// excluded file is a warning. The files after b in the order of
				// the walk are not: nothing says that they were covered.
				"a/a.go":       "package a\n",
				"a/gen.go":     excludedSource,
				"rootx.go":     excludedSource,
				"b/inner/i.go": "package inner\n",
				"c/c.go":       "package c\n",
				"d/d.go":       excludedSource,
			},
			locked:   "b",
			warnings: []string{"a/gen.go"},
			wantErr:  "open b: permission denied",
		},
		{
			name: "below a directory named vendor",
			files: goModule{
				// The walk does not enter sub/vendor/x, but the go command's walk
				// does, and stops there.
				"a/a.go":            "package a\n",
				"sub/vendor/x/x.go": "package x\n",
				"z/z.go":            excludedSource,
			},
			locked:  "sub/vendor/x",
			wantErr: "open sub/vendor/x: permission denied",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := newModule(t, plainGoMod)
			for name, content := range tt.files {
				writeFile(t, filepath.Join(dir, name), content)
			}
			lockDirectory(t, filepath.Join(dir, filepath.FromSlash(tt.locked)))

			_, _, diags := decodeStream(t, analyzeDir(t, dir, linuxAMD64))
			var warnings, errs []string
			for _, d := range diags {
				switch {
				case d.Severity == severityWarning && d.Loc != nil:
					warnings = append(warnings, d.Loc.File)
				case d.Severity == severityError && d.Loc == nil:
					errs = append(errs, d.Message)
				default:
					t.Errorf("unexpected diagnostic %+v", d)
				}
			}
			slices.Sort(warnings)
			if !slices.Equal(warnings, tt.warnings) {
				t.Errorf("warnings for %q, want %q", warnings, tt.warnings)
			}
			if len(errs) != 1 || !strings.HasPrefix(errs[0], "pattern ./...:") || !strings.HasSuffix(errs[0], tt.wantErr) {
				t.Errorf("errors %q, want one that starts with `pattern ./...:` and ends with %q", errs, tt.wantErr)
			}
		})
	}
}

// TestUnreadableDirectoryPatternRecordLeavesOutTheWalk checks the first signal
// that the walk cannot be trusted: the loaded packages include the go command's
// record of a failed match, the package named by the pattern, with no directory
// and an error. The root is readable here, so the walk alone would list x/x.go.
func TestUnreadableDirectoryPatternRecordLeavesOutTheWalk(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "x", "x.go"), excludedSource)
	const msg = "pattern ./...: open b: permission denied"
	record := func() *packages.Package {
		return &packages.Package{ID: "./...", PkgPath: "./...", Errors: []packages.Error{{Pos: "-", Msg: msg, Kind: packages.ListError}}}
	}

	// The control: with no load error, the walk's warning is there.
	if got, want := diagnosticLines(walkDiagnostics(dir, nil)), []string{"warning: excluded by the build configuration @ x/x.go"}; !slices.Equal(got, want) {
		t.Errorf("control: %q, want %q", got, want)
	}

	// The record: its error, and no warning from the walk.
	if got, want := diagnosticLines(walkDiagnostics(dir, []*packages.Package{record()})), []string{"error: " + msg}; !slices.Equal(got, want) {
		t.Errorf("with the pattern's record: %q, want %q", got, want)
	}

	// A package is that record only when its path is the pattern, it has no
	// directory, and it has an error.
	withDir := record()
	withDir.Dir = dir
	noError := record()
	noError.Errors = nil
	other := record()
	other.ID, other.PkgPath = "example.com/m/b", "example.com/m/b"
	for name, p := range map[string]*packages.Package{"a directory": withDir, "no error": noError, "another path": other} {
		t.Run(name, func(t *testing.T) {
			warnings := 0
			for _, d := range walkDiagnostics(dir, []*packages.Package{p}) {
				if d.Severity == severityWarning && d.Loc != nil && d.Loc.File == "x/x.go" {
					warnings++
				}
			}
			if warnings != 1 {
				t.Errorf("a package with %s is not the record of a failed match: the walk's warning of x/x.go is there %d times, want 1", name, warnings)
			}
		})
	}
}

// TestUnreadableDirectoryIncompleteWalkGivesNoWarning checks the second signal:
// the walk could not read a directory that it entered, so diagnostics adds no
// warning from it, whatever the loaded packages say. The warning of a directory
// that it could read is the control.
func TestUnreadableDirectoryIncompleteWalkGivesNoWarning(t *testing.T) {
	control := t.TempDir()
	writeFile(t, filepath.Join(control, "x", "x.go"), excludedSource)
	writeFile(t, filepath.Join(control, "y", "y.go"), "package y\n")
	if got, want := diagnosticLines(walkDiagnostics(control, nil)), []string{"warning: excluded by the build configuration @ x/x.go", "warning: excluded by the build configuration @ y/y.go"}; !slices.Equal(got, want) {
		t.Errorf("control: %q, want %q", got, want)
	}

	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "x", "x.go"), excludedSource)
	writeFile(t, filepath.Join(dir, "y", "y.go"), "package y\n")
	lockDirectory(t, filepath.Join(dir, "y"))
	if got := diagnosticLines(walkDiagnostics(dir, nil)); len(got) != 0 {
		t.Errorf("a directory that the walk cannot read: %q, want no diagnostic", got)
	}
}

// TestUnreadableDirectoriesThatNothingEntersChangeNothing checks, end to end,
// that an unreadable directory that neither the go command nor the walk enters
// is no error and leaves the walk's warnings alone: one below a name that starts
// with . or _, below testdata, one that an ignore directive names, and one inside
// another module.
func TestUnreadableDirectoriesThatNothingEntersChangeNothing(t *testing.T) {
	dir := newModule(t, ignoreGoMod)
	locked := []string{"_skip/locked", ".skip/locked", "testdata/locked", "ign/locked", "nested/locked"}
	for name, content := range (goModule{
		"ok/ok.go":             "package ok\n",
		"d/d.go":               excludedSource,
		"_skip/locked/s.go":    excludedSource,
		".skip/locked/s.go":    excludedSource,
		"testdata/locked/t.go": excludedSource,
		"ign/locked/i.go":      excludedSource,
		"nested/go.mod":        "module example.com/nested\n\ngo 1.27.0\n",
		"nested/locked/n.go":   excludedSource,
	}) {
		writeFile(t, filepath.Join(dir, name), content)
	}
	for _, d := range locked {
		lockDirectory(t, filepath.Join(dir, filepath.FromSlash(d)))
	}

	_, _, diags := decodeStream(t, analyzeDir(t, dir, linuxAMD64))
	var got []string
	for _, d := range diags {
		if d.Severity != severityWarning || d.Loc == nil {
			t.Errorf("unexpected diagnostic %+v: the directories %q are entered by nothing", d, locked)
			continue
		}
		got = append(got, d.Loc.File)
	}
	if want := []string{"d/d.go"}; !slices.Equal(got, want) {
		t.Errorf("warnings for %q, want %q", got, want)
	}
}

func TestReportedDirs(t *testing.T) {
	root := filepath.Join(string(filepath.Separator), "work", "mod")
	sep := string(filepath.Separator)
	pkgs := []*packages.Package{
		// A package of the module, and one that the go command assigns to no
		// module at all.
		{PkgPath: "example.com/m", Dir: root, Module: &packages.Module{Path: "example.com/m", Main: true}},
		{PkgPath: "example.com/m/a", Dir: filepath.Join(root, "a")},
		// A package of another module that lies inside the root.
		{PkgPath: "example.org/dep", Dir: filepath.Join(root, "vendor", "example.org", "dep"), Module: &packages.Module{Path: "example.org/dep"}},
		// A dependency, whose directory is outside the root.
		{PkgPath: "example.org/far", Dir: filepath.Join(sep, "cache", "far")},
		// The standard library: GOROOT is no module.
		{PkgPath: "fmt", Dir: filepath.Join(sep, "goroot", "src", "fmt")},
		// A package that the go command reports with no directory, and no
		// package at all.
		{PkgPath: "example.com/m/missing"},
		{},
	}
	want := map[string]bool{
		root:                     true,
		filepath.Join(root, "a"): true,
		filepath.Join(root, "vendor", "example.org", "dep"): true,
		filepath.Join(sep, "cache", "far"):                  true,
		filepath.Join(sep, "goroot", "src", "fmt"):          true,
	}
	if got := reportedDirs(pkgs); !reflect.DeepEqual(got, want) {
		t.Errorf("reportedDirs = %v, want %v", got, want)
	}
}

func TestIgnoreRules(t *testing.T) {
	rules := newIgnoreRules([]string{"./ign", "anyign", "./a/b", "w/x"})
	for dir, want := range map[string]bool{
		// ./x: the directory at the root, and everything below it.
		"ign":       true,
		"ign/below": true,
		"a/b":       true,
		"a/b/c":     true,
		"a":         false,
		"a/ign":     false,
		"ignx":      false,
		"xign":      false,
		"y/ign":     false,
		// x: any directory of that name, and everything below it.
		"anyign":         true,
		"x/anyign":       true,
		"x/anyign/below": true,
		"anyignx":        false,
		"x/anyignx":      false,
		"xanyign":        false,
		// A path of several elements without ./ matches anywhere.
		"w/x":     true,
		"q/w/x":   true,
		"q/w/x/y": true,
		"w":       false,
		"x":       false,
		// The root is not ignored by a pattern that names a directory.
		".": false,
	} {
		if got := rules.ignores(dir); got != want {
			t.Errorf("ignores(%q) = %v, want %v", dir, got, want)
		}
	}
	if newIgnoreRules(nil).ignores("ign") {
		t.Errorf("no pattern ignored a directory")
	}
}

func TestReadIgnore(t *testing.T) {
	dir := newModule(t, "module example.com/m\n\ngo 1.27.0\n\nignore ./a\n\nignore (\n\t\"quoted dir\"\n\tb/c\n)\n\nfuture-directive x y\n")
	if got, want := readIgnore(dir), []string{"./a", "quoted dir", "b/c"}; !slices.Equal(got, want) {
		t.Errorf("readIgnore = %q, want %q", got, want)
	}
	if got := readIgnore(newModule(t, plainGoMod)); len(got) != 0 {
		t.Errorf("readIgnore of a go.mod without ignore = %q", got)
	}
	if got := readIgnore(t.TempDir()); len(got) != 0 {
		t.Errorf("readIgnore of a directory without go.mod = %q", got)
	}
	if got := readIgnore(newModule(t, "not a go.mod {{")); len(got) != 0 {
		t.Errorf("readIgnore of a go.mod that does not parse = %q", got)
	}
}

// TestWalkAgreesWithGoList checks the rules of the walk against the go command
// itself: with a Go file that builds in every directory, the directories that
// `go list -e ./...` reports are exactly the directories whose files the walk
// lists when nothing is reported. A release of Go that changes what ./...
// covers fails this test. It also fails when the go command reports an error
// for a package of the module, which includes the error of the pattern itself
// (it names the package ./..., with no directory, as the load sees it): the
// module has no directory that cannot be read, so the go command's walk covers
// every directory that it enters.
func TestWalkAgreesWithGoList(t *testing.T) {
	checkWalkAgreesWithGoList(t, ignoreGoMod, nestedGoMod)
}

// nestedGoMod is the go.mod of the module that TestWalkAgreesWithGoList nests
// in its own.
const nestedGoMod = "module example.com/nested\n\ngo 1.27.0\n"

// checkWalkAgreesWithGoList is TestWalkAgreesWithGoList with the go command on
// PATH and the two go.mod files given.
func checkWalkAgreesWithGoList(t *testing.T, gomod, nested string) {
	t.Helper()
	root := newModule(t, gomod)
	goPath, env := realGoEnvIn(t, root, "linux", "amd64")
	writeFile(t, filepath.Join(root, "nested", "go.mod"), nested)
	dirs := []string{
		".", "sub", "Cap", "my-dir.v2", "x/ignored", "x/anyignx", "y/ign",
		// Left out by their names, with everything below them.
		"_skip", "_skip/below", ".skip", ".skip/below", "testdata", "testdata/below",
		"sub/testdata", "a/_b/c", "a/.b/c", "a/testdata/y",
		// A directory named vendor is reported, and what lies below it is not.
		"sub/vendor", "sub/vendor/deep", "sub/deeper/vendor", "sub/deeper/vendor/vendor",
		"vend/vendor", "vend/vendor/vendor",
		// Another module, and what the go.mod ignores.
		"nested", "nested/deep", "ign", "ign/below", "x/anyign", "x/anyign/deeper",
	}
	for _, d := range dirs {
		writeFile(t, filepath.Join(root, filepath.FromSlash(d), "b.go"), "package b\n")
	}

	// One line for each package: its directory, a tab, and its error, if any.
	// A package without an error prints nothing after the tab ({{.Error}} alone
	// would print <nil>).
	out, err := runGo(context.Background(), goPath, root, env, "list", "-e", "-f", "{{.Dir}}\t{{with .Error}}{{.}}{{end}}", "./...")
	if err != nil {
		t.Fatal(err)
	}
	var covered []string
	for _, line := range strings.Split(string(out), "\n") {
		if line == "" {
			continue
		}
		dir, problem, _ := strings.Cut(line, "\t")
		if problem != "" {
			t.Errorf("go list -e ./... reports an error: %q", line)
			continue
		}
		rel, err := filepath.Rel(root, dir)
		if err != nil {
			t.Fatal(err)
		}
		covered = append(covered, filepath.ToSlash(rel))
	}
	slices.Sort(covered)

	var walked []string
	files, _ := unreportedGoFiles(root, nil, newIgnoreRules(readIgnore(root)))
	for _, file := range files {
		walked = append(walked, path.Dir(file))
	}
	slices.Sort(walked)
	if !slices.Equal(walked, covered) {
		t.Errorf("the walk covers\n%s\nbut go list -e ./... reports\n%s", strings.Join(walked, "\n"), strings.Join(covered, "\n"))
	}
	if len(covered) < 10 {
		t.Errorf("go list reported only %q: the module did not load", covered)
	}
}

// TestBrokenSourcesGiveAStream checks that no source makes the analyzer fail:
// each module below has problems of its own, and the stream stays complete and
// valid. No edge starts at or points to anything but a node, and calls is the
// list of all calls edges that the module gives.
func TestBrokenSourcesGiveAStream(t *testing.T) {
	tests := []struct {
		name  string
		files goModule
		calls []string
	}{
		{"no package clause", goModule{"a.go": "package plain\n\nfunc A() {}\n", "b.go": "func B() {}\n"}, nil},
		{"empty and comment-only files", goModule{"a.go": "", "b.go": "// nothing\n"}, nil},
		{"colliding declarations", goModule{
			"a.go": "package plain\n\ntype T struct{}\nfunc (T) M() {}\nfunc F() {}\ntype I interface{ A(); A() }\n",
			"b.go": "package plain\n\ntype T interface{ M() }\nfunc (T) M() {}\ntype F struct{}\nfunc (F) X() {}\nfunc (I) init() {}\n",
		}, nil},
		{"two package names", goModule{"a.go": "package a\n", "b.go": "package b\n"}, nil},
		{"invalid UTF-8 and NUL", goModule{"a.go": "package plain\n\nfunc F\xff() {}\n", "b.go": "package plain\n\nvar s = \"a\x00b\"\n"}, nil},
		{"invalid import paths", goModule{"a.go": "package plain\n\nimport (\n\t\"a b\"\n\t\"\"\n\t\"fmt\"\n)\n"}, nil},
		{"import cycle", goModule{
			"x/x.go": "package x\n\nimport _ \"example.com/plain/y\"\n",
			"y/y.go": "package y\n\nimport _ \"example.com/plain/x\"\n",
		}, nil},
		{"directory names that are no import paths", goModule{"sp ace/s.go": "package s\n", "co:lon/c.go": "package c\n"}, nil},
		// The call of an undefined function is no edge, and the call in its
		// argument still is one.
		{"a call of an undefined function", goModule{
			"a.go": "package plain\n\nfunc F() int { return 0 }\n\nfunc G() { undefinedFunc(F()) }\n\nfunc H() { undefinedFunc() }\n",
		}, []string{"#G -> #F established a.go:5:27"}},
		// The call of a value that cannot be called does not type-check either:
		// an int, and a value of a type parameter that is no function type.
		{"a call of a value that is no function", goModule{
			"a.go": "package plain\n\nfunc F(n int) { n() }\n\nfunc G[T any](x T) { x() }\n\nfunc H[T ~int | ~func()](x T) { x() }\n",
		}, nil},
		// A declaration named _ and a method that is no node have no source to
		// make an edge from.
		{"calls in declarations that are no nodes", goModule{
			"a.go": `package plain

import "strings"

type T struct{}

type I interface{ M() }

func F() {}

func _() { F() }

func (T) _() { F() }

func (Unknown) A() { F() }

func (I) B() { F() }

func (strings.Builder) C() { F() }
`,
		}, nil},
		// Only the first of two declarations is a node. The calls in the others
		// have no source, and a call of the declaration still has its target.
		{"calls in duplicate declarations", goModule{
			"a.go": "package plain\n\nfunc F() {}\n\ntype T struct{}\n\nfunc Twice() { F() }\n\nfunc (T) M() { F() }\n\nfunc Caller() { Twice() }\n",
			"b.go": "package plain\n\nfunc Twice() { F() }\n\nfunc (T) M() { F() }\n",
		}, []string{
			"#Caller -> #Twice established a.go:11:22",
			"#T.M -> #F established a.go:9:17",
			"#Twice -> #F established a.go:7:17",
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := newModule(t, plainGoMod)
			for name, content := range tt.files {
				writeFile(t, filepath.Join(dir, name), content)
			}
			stream := analyzeDir(t, dir, linuxAMD64)
			checkSnapshot(t, stream, dir)

			nodes, edges, _ := decodeStream(t, stream)
			ids := make(map[string]bool, len(nodes))
			for _, n := range nodes {
				ids[n.ID] = true
			}
			for _, e := range edges {
				if !ids[e.Source] || (e.Target != "" && !ids[e.Target]) {
					t.Errorf("the edge %s %s -> %q names no node", e.Kind, e.Source, e.Target)
				}
			}
			checkCalls(t, tt.files, edges, tt.calls...)
		})
	}
}

// TestImportPathsThatAreNoPackagePaths checks that absolute and relative import
// paths, which go list keeps, give no node and no edge. The go command reports
// each of them as an error.
func TestImportPathsThatAreNoPackagePaths(t *testing.T) {
	nodes, edges, diags := analyzeModule(t, goModule{
		"a.go":       "package plain\n\nimport (\n\t_ \"/nonexistent/abs\"\n\t_ \"./sub\"\n\t_ \"../outside\"\n\t_ \"fmt\"\n)\n",
		"sub/sub.go": "package sub\n",
	})
	if got, want := nodeIDs(nodes), []string{"", "/sub", "go:fmt"}; !reflect.DeepEqual(got, want) {
		t.Errorf("nodes %q, want %q", got, want)
	}
	if len(edges) != 1 || edges[0].Target != "go:fmt" {
		t.Errorf("edges %+v, want only the import of fmt", edges)
	}
	errs := 0
	for _, d := range diags {
		if d.Severity == severityError {
			errs++
		}
	}
	if errs < 3 {
		t.Errorf("%d error diagnostics, want at least one for each bad import: %+v", errs, diags)
	}
}
