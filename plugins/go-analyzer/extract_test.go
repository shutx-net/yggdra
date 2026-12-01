package main

import (
	"encoding/json"
	"fmt"
	"go/parser"
	"go/scanner"
	"go/token"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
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
	}
	for _, tt := range tests {
		got, err := packageDir(tt.module, tt.pkg)
		if (err != nil) != tt.wantErr || got != tt.want {
			t.Errorf("packageDir(%q, %q) = %q, %v; want %q, error: %v", tt.module, tt.pkg, got, err, tt.want, tt.wantErr)
		}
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
	// package that has one imports it, and then it still has a warning for its
	// file. Test-only and excluded directories that nothing imports leave no
	// trace.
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
	if want := []string{"imported/x.go"}; !reflect.DeepEqual(files, want) {
		t.Errorf("warnings for %q, want %q", files, want)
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
