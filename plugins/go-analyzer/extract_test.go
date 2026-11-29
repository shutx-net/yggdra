package main

import (
	"encoding/json"
	"go/parser"
	"go/scanner"
	"go/token"
	"path/filepath"
	"reflect"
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
	stream := analyzeDir(t, dir, linuxAMD64)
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
// valid.
func TestBrokenSourcesGiveAStream(t *testing.T) {
	tests := []struct {
		name  string
		files goModule
	}{
		{"no package clause", goModule{"a.go": "package plain\n\nfunc A() {}\n", "b.go": "func B() {}\n"}},
		{"empty and comment-only files", goModule{"a.go": "", "b.go": "// nothing\n"}},
		{"colliding declarations", goModule{
			"a.go": "package plain\n\ntype T struct{}\nfunc (T) M() {}\nfunc F() {}\ntype I interface{ A(); A() }\n",
			"b.go": "package plain\n\ntype T interface{ M() }\nfunc (T) M() {}\ntype F struct{}\nfunc (F) X() {}\nfunc (I) init() {}\n",
		}},
		{"two package names", goModule{"a.go": "package a\n", "b.go": "package b\n"}},
		{"invalid UTF-8 and NUL", goModule{"a.go": "package plain\n\nfunc F\xff() {}\n", "b.go": "package plain\n\nvar s = \"a\x00b\"\n"}},
		{"invalid import paths", goModule{"a.go": "package plain\n\nimport (\n\t\"a b\"\n\t\"\"\n\t\"fmt\"\n)\n"}},
		{"import cycle", goModule{
			"x/x.go": "package x\n\nimport _ \"example.com/plain/y\"\n",
			"y/y.go": "package y\n\nimport _ \"example.com/plain/x\"\n",
		}},
		{"directory names that are no import paths", goModule{"sp ace/s.go": "package s\n", "co:lon/c.go": "package c\n"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := newModule(t, plainGoMod)
			for name, content := range tt.files {
				writeFile(t, filepath.Join(dir, name), content)
			}
			checkSnapshot(t, analyzeDir(t, dir, linuxAMD64), dir)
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
