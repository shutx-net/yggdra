package main

import (
	"bytes"
	"errors"
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func testHeader() header {
	return header{
		Analyzer: analyzerInfo{Name: "go", Version: "0.0.0"},
		Context: goContext{
			GoVersion: "go1.27.1",
			GOARCH:    "amd64",
			GOOS:      "linux",
			Module:    "example.com/app",
		},
	}
}

const testHeaderLine = `{"type":"header","schema_version":0,"analyzer":{"name":"go","version":"0.0.0"},` +
	`"context":{"build_tags":[],"cgo_enabled":false,"downloads":false,"go_version":"go1.27.1",` +
	`"goarch":"amd64","goos":"linux","module":"example.com/app"}}` + "\n"

func mustWrite(t *testing.T, h header, g graph) string {
	t.Helper()
	var buf bytes.Buffer
	if err := writeStream(&buf, h, g); err != nil {
		t.Fatalf("writeStream: %v", err)
	}
	return buf.String()
}

func loc(file string, line, col int) *location { return &location{File: file, Line: line, Col: col} }

func pkgNode(id, name, dir string) node {
	return node{ID: id, Kind: kindPackage, Name: name, Dir: dir}
}

func declNode(id, kind, name, parent, file string, line, col int) node {
	return node{ID: id, Kind: kind, Name: name, Parent: parent, Loc: loc(file, line, col)}
}

func TestWriteStreamContractExample(t *testing.T) {
	// The example of docs/contract.md, with its records shuffled.
	g := graph{
		Nodes: []node{
			{ID: "go:fmt", Kind: kindPackage, Name: "fmt", External: true},
			declNode("go:example.com/app/service#Store.Find", kindMethod, "Find", "go:example.com/app/service#Store", "service/store.go", 10, 2),
			pkgNode("go:example.com/app/service", "service", "service"),
			declNode("go:example.com/app/handler#GetUser", kindFunction, "GetUser", "go:example.com/app/handler", "handler/user.go", 42, 6),
			declNode("go:example.com/app/service#Store", kindInterface, "Store", "go:example.com/app/service", "service/store.go", 9, 6),
			pkgNode("go:example.com/app/handler", "handler", "handler"),
		},
		Edges: []edge{
			{Kind: edgeCalls, Source: "go:example.com/app/handler#GetUser", Target: "go:example.com/app/service#Store.Find",
				Certainty: certaintyEstablished, Sites: []location{*loc("handler/user.go", 43, 18)}},
			{Kind: edgeImports, Source: "go:example.com/app/handler", Target: "go:fmt",
				Certainty: certaintyEstablished, Sites: []location{*loc("handler/user.go", 4, 2)}},
			{Kind: edgeCalls, Source: "go:example.com/app/handler#GetUser",
				Certainty: certaintyUnresolved, Sites: []location{*loc("handler/user.go", 51, 20)}},
			{Kind: edgeImports, Source: "go:example.com/app/handler", Target: "go:example.com/app/service",
				Certainty: certaintyEstablished, Sites: []location{*loc("handler/user.go", 6, 2)}},
		},
		Diagnostics: []diagnostic{
			{Severity: severityError, Message: "undefined: Cache", Loc: loc("service/store.go", 20, 9)},
		},
	}
	want := testHeaderLine +
		`{"type":"node","id":"go:example.com/app/handler","kind":"package","name":"handler","dir":"handler"}` + "\n" +
		`{"type":"node","id":"go:example.com/app/handler#GetUser","kind":"function","name":"GetUser","parent":"go:example.com/app/handler","loc":{"file":"handler/user.go","line":42,"col":6}}` + "\n" +
		`{"type":"node","id":"go:example.com/app/service","kind":"package","name":"service","dir":"service"}` + "\n" +
		`{"type":"node","id":"go:example.com/app/service#Store","kind":"interface","name":"Store","parent":"go:example.com/app/service","loc":{"file":"service/store.go","line":9,"col":6}}` + "\n" +
		`{"type":"node","id":"go:example.com/app/service#Store.Find","kind":"method","name":"Find","parent":"go:example.com/app/service#Store","loc":{"file":"service/store.go","line":10,"col":2}}` + "\n" +
		`{"type":"node","id":"go:fmt","kind":"package","name":"fmt","external":true}` + "\n" +
		`{"type":"edge","kind":"imports","source":"go:example.com/app/handler","target":"go:example.com/app/service","certainty":"established","sites":[{"file":"handler/user.go","line":6,"col":2}]}` + "\n" +
		`{"type":"edge","kind":"imports","source":"go:example.com/app/handler","target":"go:fmt","certainty":"established","sites":[{"file":"handler/user.go","line":4,"col":2}]}` + "\n" +
		`{"type":"edge","kind":"calls","source":"go:example.com/app/handler#GetUser","certainty":"unresolved","sites":[{"file":"handler/user.go","line":51,"col":20}]}` + "\n" +
		`{"type":"edge","kind":"calls","source":"go:example.com/app/handler#GetUser","target":"go:example.com/app/service#Store.Find","certainty":"established","sites":[{"file":"handler/user.go","line":43,"col":18}]}` + "\n" +
		`{"type":"diagnostic","severity":"error","message":"undefined: Cache","loc":{"file":"service/store.go","line":20,"col":9}}` + "\n" +
		`{"type":"complete","nodes":6,"edges":4,"diagnostics":1}` + "\n"
	if got := mustWrite(t, testHeader(), g); got != want {
		t.Errorf("stream =\n%s\nwant\n%s", got, want)
	}
}

func TestWriteStreamEmpty(t *testing.T) {
	want := testHeaderLine + `{"type":"complete","nodes":0,"edges":0,"diagnostics":0}` + "\n"
	if got := mustWrite(t, testHeader(), graph{}); got != want {
		t.Errorf("stream =\n%s\nwant\n%s", got, want)
	}
}

func TestWriteStreamHeader(t *testing.T) {
	h := testHeader()
	h.Context.BuildTags = []string{"a", "b"}
	h.Context.CgoEnabled = true
	h.Context.Downloads = true
	want := `{"type":"header","schema_version":0,"analyzer":{"name":"go","version":"0.0.0"},` +
		`"context":{"build_tags":["a","b"],"cgo_enabled":true,"downloads":true,"go_version":"go1.27.1",` +
		`"goarch":"amd64","goos":"linux","module":"example.com/app"}}` + "\n" +
		`{"type":"complete","nodes":0,"edges":0,"diagnostics":0}` + "\n"
	if got := mustWrite(t, h, graph{}); got != want {
		t.Errorf("stream =\n%s\nwant\n%s", got, want)
	}

	// A non-nil, empty slice is the same as nil: [] and never null.
	h = testHeader()
	h.Context.BuildTags = []string{}
	if got := mustWrite(t, h, graph{}); !strings.HasPrefix(got, testHeaderLine) {
		t.Errorf("an empty build_tags gave %s", got)
	}
}

func TestWriteStreamExternalAndEscaping(t *testing.T) {
	g := graph{Nodes: []node{
		{ID: "go:<a&b>", Kind: kindPackage, Name: "<a&b>", External: true},
		{ID: "go:p", Kind: kindPackage, Name: "p", Dir: ".", External: false},
		{ID: "go:p#F", Kind: kindFunction, Name: `"F"`, Parent: "go:p", Loc: loc("p.go", 1, 1), External: false},
	}}
	want := testHeaderLine +
		`{"type":"node","id":"go:<a&b>","kind":"package","name":"<a&b>","external":true}` + "\n" +
		`{"type":"node","id":"go:p","kind":"package","name":"p","dir":"."}` + "\n" +
		`{"type":"node","id":"go:p#F","kind":"function","name":"\"F\"","parent":"go:p","loc":{"file":"p.go","line":1,"col":1}}` + "\n" +
		`{"type":"complete","nodes":3,"edges":0,"diagnostics":0}` + "\n"
	if got := mustWrite(t, testHeader(), g); got != want {
		t.Errorf("stream =\n%s\nwant\n%s", got, want)
	}
}

func TestWriteStreamSortsNodes(t *testing.T) {
	g := graph{Nodes: []node{
		pkgNode("go:b", "b", "b"),
		pkgNode("go:a", "a", "a"),
		pkgNode("go:B", "B", "B"),
		pkgNode("go:a/b", "b", "a/b"),
		declNode("go:a#X", kindFunction, "X", "go:a", "a/x.go", 1, 6),
	}}
	var ids []string
	for _, line := range strings.Split(mustWrite(t, testHeader(), g), "\n") {
		if strings.HasPrefix(line, `{"type":"node"`) {
			ids = append(ids, line[strings.Index(line, `"id":"`)+6:strings.Index(line, `","kind"`)])
		}
	}
	// Bytewise: '#' (0x23) < '/' (0x2f) < 'a'.
	want := []string{"go:B", "go:a", "go:a#X", "go:a/b", "go:b"}
	if !reflect.DeepEqual(ids, want) {
		t.Errorf("node order = %q, want %q", ids, want)
	}
}

func TestWriteStreamEdges(t *testing.T) {
	g := graph{
		Nodes: []node{
			pkgNode("go:a", "a", "a"),
			pkgNode("go:b", "b", "b"),
			declNode("go:a#f", kindFunction, "f", "go:a", "a/a.go", 3, 6),
			declNode("go:a#g", kindFunction, "g", "go:a", "a/a.go", 7, 6),
			declNode("go:b#h", kindFunction, "h", "go:b", "b/b.go", 3, 6),
		},
		Edges: []edge{
			{Kind: edgeCalls, Source: "go:a#g", Target: "go:b#h", Certainty: certaintyEstablished, Sites: []location{*loc("a/a.go", 8, 3)}},
			{Kind: edgeImports, Source: "go:a", Target: "go:b", Certainty: certaintyEstablished, Sites: []location{*loc("a/a.go", 1, 8)}},
			{Kind: edgeCalls, Source: "go:a#f", Target: "go:b#h", Certainty: certaintyEstablished,
				Sites: []location{*loc("a/a.go", 5, 2), *loc("a/a.go", 4, 9), *loc("a/a.go", 10, 1)}},
			{Kind: edgeCalls, Source: "go:a#f", Certainty: certaintyUnresolved, Sites: []location{*loc("a/a.go", 6, 2)}},
			{Kind: edgeCalls, Source: "go:a", Certainty: certaintyUnresolved, Sites: []location{*loc("a/init.go", 2, 2)}},
			// The same edge again: merged, with its sites deduplicated and sorted
			// by (file, line, col), numerically.
			{Kind: edgeCalls, Source: "go:a#f", Target: "go:b#h", Certainty: certaintyEstablished,
				Sites: []location{*loc("a/a.go", 9, 1), *loc("a/a.go", 4, 9), *loc("a/a.go", 4, 1), *loc("a/a.go", 4, 9), *loc("a/0.go", 99, 9)}},
			{Kind: edgeCalls, Source: "go:a#f", Certainty: certaintyUnresolved, Sites: []location{*loc("a/a.go", 6, 2), *loc("a/a.go", 6, 12)}},
		},
	}
	const prefix = `{"type":"edge",`
	want := testHeaderLine +
		`{"type":"node","id":"go:a","kind":"package","name":"a","dir":"a"}` + "\n" +
		`{"type":"node","id":"go:a#f","kind":"function","name":"f","parent":"go:a","loc":{"file":"a/a.go","line":3,"col":6}}` + "\n" +
		`{"type":"node","id":"go:a#g","kind":"function","name":"g","parent":"go:a","loc":{"file":"a/a.go","line":7,"col":6}}` + "\n" +
		`{"type":"node","id":"go:b","kind":"package","name":"b","dir":"b"}` + "\n" +
		`{"type":"node","id":"go:b#h","kind":"function","name":"h","parent":"go:b","loc":{"file":"b/b.go","line":3,"col":6}}` + "\n" +
		// Source go:a: calls before imports.
		prefix + `"kind":"calls","source":"go:a","certainty":"unresolved","sites":[{"file":"a/init.go","line":2,"col":2}]}` + "\n" +
		prefix + `"kind":"imports","source":"go:a","target":"go:b","certainty":"established","sites":[{"file":"a/a.go","line":1,"col":8}]}` + "\n" +
		// Source go:a#f: the edge without a target first.
		prefix + `"kind":"calls","source":"go:a#f","certainty":"unresolved","sites":[{"file":"a/a.go","line":6,"col":2},{"file":"a/a.go","line":6,"col":12}]}` + "\n" +
		prefix + `"kind":"calls","source":"go:a#f","target":"go:b#h","certainty":"established","sites":[` +
		`{"file":"a/0.go","line":99,"col":9},{"file":"a/a.go","line":4,"col":1},{"file":"a/a.go","line":4,"col":9},` +
		`{"file":"a/a.go","line":5,"col":2},{"file":"a/a.go","line":9,"col":1},{"file":"a/a.go","line":10,"col":1}]}` + "\n" +
		prefix + `"kind":"calls","source":"go:a#g","target":"go:b#h","certainty":"established","sites":[{"file":"a/a.go","line":8,"col":3}]}` + "\n" +
		`{"type":"complete","nodes":5,"edges":5,"diagnostics":0}` + "\n"
	if got := mustWrite(t, testHeader(), g); got != want {
		t.Errorf("stream =\n%s\nwant\n%s", got, want)
	}
}

func TestWriteStreamDiagnostics(t *testing.T) {
	g := graph{Diagnostics: []diagnostic{
		{Severity: severityWarning, Message: "w", Loc: loc("x.go", 0, 0)},
		{Severity: severityError, Message: "z"},
		{Severity: severityError, Message: "m", Loc: loc("a.go", 10, 1)},
		{Severity: severityError, Message: "m", Loc: loc("a.go", 9, 5)},
		{Severity: severityError, Message: "m", Loc: loc("a.go", 9, 5)}, // exact duplicate
		{Severity: severityWarning, Message: "m", Loc: loc("a.go", 9, 5)},
		{Severity: severityError, Message: "k", Loc: loc("a.go", 0, 0)},
		{Severity: severityError, Message: "n", Loc: loc("a.go", 9, 0)},
		{Severity: severityError, Message: "a"},
		{Severity: severityError, Message: "z"}, // exact duplicate without a loc
	}}
	want := testHeaderLine +
		`{"type":"diagnostic","severity":"error","message":"a"}` + "\n" +
		`{"type":"diagnostic","severity":"error","message":"z"}` + "\n" +
		`{"type":"diagnostic","severity":"error","message":"k","loc":{"file":"a.go"}}` + "\n" +
		`{"type":"diagnostic","severity":"error","message":"n","loc":{"file":"a.go","line":9}}` + "\n" +
		`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"a.go","line":9,"col":5}}` + "\n" +
		`{"type":"diagnostic","severity":"warning","message":"m","loc":{"file":"a.go","line":9,"col":5}}` + "\n" +
		`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"a.go","line":10,"col":1}}` + "\n" +
		`{"type":"diagnostic","severity":"warning","message":"w","loc":{"file":"x.go"}}` + "\n" +
		`{"type":"complete","nodes":0,"edges":0,"diagnostics":8}` + "\n"
	if got := mustWrite(t, testHeader(), g); got != want {
		t.Errorf("stream =\n%s\nwant\n%s", got, want)
	}
}

func TestWriteStreamReplacesInvalidStrings(t *testing.T) {
	h := testHeader()
	h.Context.Module = "example.com/\xffapp\x00"
	g := graph{
		Nodes: []node{
			// After cleaning, these two IDs are equal and must collide.
			pkgNode("go:a\xff", "n\x00ame", "d\xc3"),
		},
		Diagnostics: []diagnostic{
			{Severity: severityError, Message: "bad \xe2\x82 byte, NUL \x00, and a good \u00e9", Loc: loc("a\xffb.go", 1, 2)},
		},
	}
	got := mustWrite(t, h, g)
	if strings.ContainsRune(got, 0) || strings.ToValidUTF8(got, "") != got {
		t.Errorf("the stream is not clean: %q", got)
	}
	for _, want := range []string{
		`"module":"example.com/\uFFFDapp\uFFFD"`,
		`"id":"go:a\uFFFD"`,
		`"name":"n\uFFFDame"`,
		`"dir":"d\uFFFD"`,
		`"message":"bad \uFFFD byte, NUL \uFFFD, and a good é"`,
		`"file":"a\uFFFDb.go"`,
	} {
		// The JSON encoder writes a valid U+FFFD as the character itself.
		want = strings.ReplaceAll(want, `\uFFFD`, "\uFFFD")
		if !strings.Contains(got, want) {
			t.Errorf("stream lacks %s:\n%s", want, got)
		}
	}

	dup := graph{Nodes: []node{pkgNode("go:a\xff", "a", "a"), pkgNode("go:a\x00", "a", "b")}}
	var buf bytes.Buffer
	if err := writeStream(&buf, testHeader(), dup); err == nil || buf.Len() != 0 {
		t.Errorf("IDs that collide after cleaning gave err = %v and %d bytes", err, buf.Len())
	}
}

func TestWriteStreamDoesNotModifyItsInput(t *testing.T) {
	build := func() graph {
		return graph{
			Nodes: []node{
				pkgNode("go:b", "b\xff", "b"),
				pkgNode("go:a", "a", "a"),
				declNode("go:a#f", kindFunction, "f", "go:a", "a/a.go", 3, 6),
			},
			Edges: []edge{
				{Kind: edgeCalls, Source: "go:a#f", Certainty: certaintyUnresolved, Sites: []location{*loc("a/a.go", 9, 1), *loc("a/a.go", 4, 1)}},
				{Kind: edgeCalls, Source: "go:a#f", Certainty: certaintyUnresolved, Sites: []location{*loc("a/a.go", 5, 1)}},
			},
			Diagnostics: []diagnostic{
				{Severity: severityWarning, Message: "y"},
				{Severity: severityError, Message: "x"},
			},
		}
	}
	g, want := build(), build()
	mustWrite(t, testHeader(), g)
	if !reflect.DeepEqual(g, want) {
		t.Errorf("writeStream changed its input:\n%+v\nwant\n%+v", g, want)
	}
}

func TestWriteStreamIsDeterministic(t *testing.T) {
	g := graph{
		Nodes: []node{pkgNode("go:b", "b", "b"), pkgNode("go:a", "a", "a")},
		Edges: []edge{
			{Kind: edgeImports, Source: "go:b", Target: "go:a", Certainty: certaintyEstablished, Sites: []location{*loc("b/b.go", 3, 8)}},
			{Kind: edgeImports, Source: "go:a", Target: "go:b", Certainty: certaintyEstablished, Sites: []location{*loc("a/a.go", 3, 8)}},
		},
	}
	first := mustWrite(t, testHeader(), g)
	for i := 0; i < 5; i++ {
		if got := mustWrite(t, testHeader(), g); got != first {
			t.Fatalf("run %d differs:\n%s\n%s", i, got, first)
		}
	}
}

// validGraph is a graph that passes the self-check and uses every kind of
// record.
func validGraph() graph {
	return graph{
		Nodes: []node{
			pkgNode("go:p", "p", "."),
			declNode("go:p#F", kindFunction, "F", "go:p", "p.go", 3, 6),
			declNode("go:p#T", kindType, "T", "go:p", "p.go", 5, 6),
			declNode("go:p#I", kindInterface, "I", "go:p", "p.go", 6, 6),
			declNode("go:p#T.M", kindMethod, "M", "go:p#T", "p.go", 7, 12),
			declNode("go:p#I.M", kindMethod, "M", "go:p#I", "p.go", 8, 2),
			pkgNode("go:q", "q", "q"),
			{ID: "go:ext", Kind: kindPackage, Name: "ext", External: true},
			{ID: "go:ext#G", Kind: kindFunction, Name: "G", Parent: "go:ext", External: true},
		},
		Edges: []edge{
			{Kind: edgeImports, Source: "go:p", Target: "go:q", Certainty: certaintyEstablished, Sites: []location{*loc("p.go", 1, 8)}},
			{Kind: edgeImports, Source: "go:p", Target: "go:ext", Certainty: certaintyEstablished, Sites: []location{*loc("p.go", 2, 8)}},
			{Kind: edgeCalls, Source: "go:p#F", Target: "go:p#T.M", Certainty: certaintyEstablished, Sites: []location{*loc("p.go", 10, 5)}},
			{Kind: edgeCalls, Source: "go:p#F", Target: "go:ext#G", Certainty: certaintyEstablished, Sites: []location{*loc("p.go", 11, 5)}},
			{Kind: edgeCalls, Source: "go:p#F", Certainty: certaintyUnresolved, Sites: []location{*loc("p.go", 12, 5)}},
			{Kind: edgeCalls, Source: "go:p", Target: "go:p#F", Certainty: certaintyEstablished, Sites: []location{*loc("p.go", 14, 12)}},
		},
		Diagnostics: []diagnostic{
			{Severity: severityError, Message: "boom", Loc: loc("p.go", 3, 1)},
			{Severity: severityWarning, Message: "file ignored", Loc: loc("q/q.go", 0, 0)},
			{Severity: severityError, Message: "somewhere else"},
		},
	}
}

func TestWriteStreamAcceptsValidGraph(t *testing.T) {
	got := mustWrite(t, testHeader(), validGraph())
	if !strings.HasSuffix(got, `{"type":"complete","nodes":9,"edges":6,"diagnostics":3}`+"\n") {
		t.Errorf("unexpected stream:\n%s", got)
	}
}

func TestWriteStreamRejectsContractViolations(t *testing.T) {
	const maxInt = 2147483647
	nodeByID := func(g *graph, id string) *node {
		for i := range g.Nodes {
			if g.Nodes[i].ID == id {
				return &g.Nodes[i]
			}
		}
		panic("no node " + id)
	}
	edgeAt := func(g *graph, i int) *edge { return &g.Edges[i] }

	tests := []struct {
		name   string
		mutate func(g *graph, h *header)
		want   string // part of the error
	}{
		// Header.
		{"schema version", func(g *graph, h *header) { h.SchemaVersion = 1 }, "schema_version"},
		{"empty analyzer name", func(g *graph, h *header) { h.Analyzer.Name = "" }, "analyzer"},
		{"empty analyzer version", func(g *graph, h *header) { h.Analyzer.Version = "" }, "analyzer"},

		// Nodes.
		{"duplicate node id", func(g *graph, h *header) { g.Nodes = append(g.Nodes, pkgNode("go:q", "q2", "q2")) }, "duplicate node id"},
		{"empty id", func(g *graph, h *header) { g.Nodes = append(g.Nodes, pkgNode("", "x", "x")) }, "empty id"},
		{"empty name", func(g *graph, h *header) { nodeByID(g, "go:p#F").Name = "" }, "empty name"},
		{"unknown kind", func(g *graph, h *header) { nodeByID(g, "go:p#F").Kind = "func" }, "invalid kind"},
		{"parent names no node", func(g *graph, h *header) { nodeByID(g, "go:p#F").Parent = "go:nowhere" }, "names no node"},
		{"missing parent", func(g *graph, h *header) { nodeByID(g, "go:p#F").Parent = "" }, "missing parent"},
		{"package with a parent", func(g *graph, h *header) { nodeByID(g, "go:q").Parent = "go:p" }, "no parent"},
		{"method in a package", func(g *graph, h *header) { nodeByID(g, "go:p#T.M").Parent = "go:p" }, "method"},
		{"function in a type", func(g *graph, h *header) { nodeByID(g, "go:p#F").Parent = "go:p#T" }, "must be a package"},
		{"external node in an analyzed package", func(g *graph, h *header) { nodeByID(g, "go:p#F").External = true; nodeByID(g, "go:p#F").Loc = nil }, "external"},
		{"analyzed node in an external package", func(g *graph, h *header) {
			nodeByID(g, "go:ext#G").External = false
			nodeByID(g, "go:ext#G").Loc = loc("p.go", 1, 1)
		}, "external"},
		{"package without dir", func(g *graph, h *header) { nodeByID(g, "go:q").Dir = "" }, "invalid dir"},
		{"package dir with a dot dot", func(g *graph, h *header) { nodeByID(g, "go:q").Dir = "../q" }, "invalid dir"},
		{"external package with a dir", func(g *graph, h *header) { nodeByID(g, "go:ext").Dir = "ext" }, "no dir"},
		{"package with a loc", func(g *graph, h *header) { nodeByID(g, "go:q").Loc = loc("q/q.go", 1, 1) }, "no loc"},
		{"function with a dir", func(g *graph, h *header) { nodeByID(g, "go:p#F").Dir = "p" }, "dir"},
		{"function without a loc", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc = nil }, "missing loc"},
		{"external node with a loc", func(g *graph, h *header) { nodeByID(g, "go:ext#G").Loc = loc("g.go", 1, 1) }, "no loc"},
		{"node loc line 0", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.Line = 0 }, "at least 1"},
		{"node loc col 0", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.Col = 0 }, "at least 1"},
		{"node loc line below 0", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.Line = -1 }, "out of range"},
		{"node loc col too large", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.Col = maxInt + 1 }, "out of range"},
		{"node loc without a file", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "" }, "invalid path"},

		// Paths.
		{"absolute path", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "/p.go" }, "invalid path"},
		{"dot dot segment", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "../p.go" }, "invalid path"},
		{"dot segment", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "./p.go" }, "invalid path"},
		{"empty segment", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "a//p.go" }, "invalid path"},
		{"trailing slash", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "a/" }, "invalid path"},
		{"file named dot", func(g *graph, h *header) { nodeByID(g, "go:p#F").Loc.File = "." }, "invalid path"},
		{"dir with an empty segment", func(g *graph, h *header) { nodeByID(g, "go:q").Dir = "q//r" }, "invalid dir"},

		// Edges.
		{"edge kind", func(g *graph, h *header) { edgeAt(g, 0).Kind = "uses" }, "invalid kind"},
		{"source names no node", func(g *graph, h *header) { edgeAt(g, 0).Source = "go:nowhere" }, "source"},
		{"target names no node", func(g *graph, h *header) { edgeAt(g, 0).Target = "go:nowhere" }, "target"},
		{"edge from an external node", func(g *graph, h *header) { edgeAt(g, 0).Source = "go:ext" }, "external"},
		{"import from a function", func(g *graph, h *header) { edgeAt(g, 0).Source = "go:p#F" }, "two packages"},
		{"import of a function", func(g *graph, h *header) { edgeAt(g, 0).Target = "go:p#F" }, "two packages"},
		{"call from a type", func(g *graph, h *header) { edgeAt(g, 2).Source = "go:p#T" }, "cannot start"},
		{"call to a type", func(g *graph, h *header) { edgeAt(g, 2).Target = "go:p#T" }, "cannot target"},
		{"call to a package", func(g *graph, h *header) { edgeAt(g, 5).Target = "go:q" }, "cannot target"},
		{"established without a target", func(g *graph, h *header) { edgeAt(g, 5).Target = "" }, "needs a target"},
		{"unresolved with a target", func(g *graph, h *header) { edgeAt(g, 4).Target = "go:p#F" }, "no target"},
		{"inferred", func(g *graph, h *header) { edgeAt(g, 2).Certainty = "inferred" }, "certainty"},
		{"unresolved import", func(g *graph, h *header) { edgeAt(g, 0).Certainty = certaintyUnresolved; edgeAt(g, 0).Target = "" }, "established"},
		{"no sites", func(g *graph, h *header) { edgeAt(g, 0).Sites = nil }, "no sites"},
		{"site line 0", func(g *graph, h *header) { edgeAt(g, 0).Sites[0].Line = 0 }, "at least 1"},
		{"site col 0", func(g *graph, h *header) { edgeAt(g, 0).Sites[0].Col = 0 }, "at least 1"},
		{"site without a line", func(g *graph, h *header) { edgeAt(g, 0).Sites[0].Line = 0; edgeAt(g, 0).Sites[0].Col = 3 }, "at least 1"},
		{"site path", func(g *graph, h *header) { edgeAt(g, 0).Sites[0].File = "a/../p.go" }, "invalid path"},
		{"duplicate edges with different certainties", func(g *graph, h *header) {
			g.Edges = append(g.Edges, ex(edgeAt(g, 2)))
			g.Edges[len(g.Edges)-1].Certainty = certaintyUnresolved
		}, "two certainties"},

		// Diagnostics.
		{"empty message", func(g *graph, h *header) { g.Diagnostics[0].Message = "" }, "empty message"},
		{"severity", func(g *graph, h *header) { g.Diagnostics[0].Severity = "info" }, "severity"},
		{"diagnostic col without a line", func(g *graph, h *header) { g.Diagnostics[0].Loc.Line = 0 }, "without a line"},
		{"diagnostic line below 0", func(g *graph, h *header) { g.Diagnostics[0].Loc.Line = -2 }, "out of range"},
		{"diagnostic col too large", func(g *graph, h *header) { g.Diagnostics[0].Loc.Col = maxInt + 1 }, "out of range"},
		{"diagnostic path", func(g *graph, h *header) { g.Diagnostics[0].Loc.File = "/abs/p.go" }, "invalid path"},
		{"diagnostic loc without a file", func(g *graph, h *header) { g.Diagnostics[1].Loc.File = "" }, "invalid path"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			g, h := validGraph(), testHeader()
			tt.mutate(&g, &h)
			var buf bytes.Buffer
			err := writeStream(&buf, h, g)
			if err == nil {
				t.Fatalf("writeStream accepted the graph:\n%s", buf.String())
			}
			if !strings.Contains(err.Error(), tt.want) {
				t.Errorf("error = %q, want it to contain %q", err, tt.want)
			}
			if !strings.HasPrefix(err.Error(), "internal error: ") {
				t.Errorf("error = %q, want an internal error", err)
			}
			if buf.Len() != 0 {
				t.Errorf("writeStream wrote %d bytes before failing", buf.Len())
			}
		})
	}
}

// ex returns a copy of an edge with its own sites.
func ex(e *edge) edge {
	c := *e
	c.Sites = append([]location(nil), e.Sites...)
	return c
}

// failingWriter accepts limit bytes and then fails.
type failingWriter struct {
	limit, written int
}

func (w *failingWriter) Write(p []byte) (int, error) {
	if w.written+len(p) > w.limit {
		n := w.limit - w.written
		w.written = w.limit
		return n, errors.New("disk full")
	}
	w.written += len(p)
	return len(p), nil
}

func TestWriteStreamWriteErrors(t *testing.T) {
	large := graph{}
	for i := 0; i < 500; i++ {
		large.Nodes = append(large.Nodes, pkgNode(fmt.Sprintf("go:example.com/app/p%03d", i), fmt.Sprintf("p%03d", i), fmt.Sprintf("p%03d", i)))
	}
	for _, limit := range []int{0, 10, 5000} {
		err := writeStream(&failingWriter{limit: limit}, testHeader(), large)
		if err == nil || !strings.Contains(err.Error(), "cannot write the stream") {
			t.Errorf("limit %d: err = %v, want a write error", limit, err)
		}
	}
}
