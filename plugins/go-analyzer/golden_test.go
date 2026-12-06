package main

import (
	"bytes"
	"cmp"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"unicode"
)

var update = flag.Bool("update", false, "rewrite the golden snapshots in fixtures/snapshots/golden")

const (
	fixturesDir = "../../fixtures/go"
	goldenDir   = "../../fixtures/snapshots/golden"
)

var (
	linuxAMD64 = []string{"-goos", "linux", "-goarch", "amd64"}

	// goldenCases are the golden snapshots: each runs the analyzer on a module
	// of fixtures/go with explicit flags, so the result does not depend on the
	// machine.
	goldenCases = []struct {
		name   string // the file in goldenDir, without .jsonl
		module string // the directory in fixturesDir
		args   []string
	}{
		{"basic", "basic", linuxAMD64},
		{"basic-windows", "basic", []string{"-goos", "windows", "-goarch", "arm64", "-tags", "zeta,alpha"}},
		{"broken", "broken", linuxAMD64},
		{"calls", "calls", linuxAMD64},
		{"toonew", "toonew", linuxAMD64},
		{"vendored", "vendored", linuxAMD64},
	}
)

// fixtureDir returns the absolute directory of a fixture module.
func fixtureDir(t *testing.T, module string) string {
	t.Helper()
	dir, err := filepath.Abs(filepath.Join(fixturesDir, module))
	if err != nil {
		t.Fatal(err)
	}
	return dir
}

// analyzeDir runs the analyzer on dir and requires exit status 0, which every
// source problem must give.
func analyzeDir(t *testing.T, dir string, args []string) string {
	t.Helper()
	code, stdout, stderr := runCLI(append(slices.Clone(args), dir)...)
	if code != 0 {
		t.Fatalf("exit = %d, stderr = %q", code, stderr)
	}
	return stdout
}

func TestGolden(t *testing.T) {
	for _, tt := range goldenCases {
		t.Run(tt.name, func(t *testing.T) {
			dir := fixtureDir(t, tt.module)
			got := analyzeDir(t, dir, tt.args)
			checkSnapshot(t, got, dir)
			if t.Failed() {
				return
			}

			file := filepath.Join(goldenDir, tt.name+".jsonl")
			if *update {
				if err := os.MkdirAll(goldenDir, 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(file, []byte(got), 0o644); err != nil {
					t.Fatal(err)
				}
				return
			}
			want, err := os.ReadFile(file)
			if err != nil {
				t.Fatalf("%v; create it with `go test -run TestGolden -update .`", err)
			}
			if got != string(want) {
				t.Errorf("the output differs from %s: %s", file, firstDifference(got, string(want)))
			}
		})
	}
}

// TestSubdirectory checks that a directory inside the module gives the stream of
// the whole module.
func TestSubdirectory(t *testing.T) {
	want, err := os.ReadFile(filepath.Join(goldenDir, "basic.jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	got := analyzeDir(t, filepath.Join(fixtureDir(t, "basic"), "shapes"), linuxAMD64)
	if got != string(want) {
		t.Errorf("a subdirectory gave a different stream than the module: %s", firstDifference(got, string(want)))
	}
}

// TestStandardLibrary analyzes the standard library as the module std, which
// is $(go env GOROOT)/src of the go command that the tests run. The go command
// reports its packages without a module, which once gave an empty graph and no
// diagnostic. It loads, parses, and type-checks the whole standard library, so
// it takes about 3 s and 800 MiB, with an empty build cache too. The tools,
// module cmd, take about 4 s and 1.6 GiB, so no test analyzes them;
// TestAnalyzed covers their rule.
//
// The release of Go changes what the standard library holds, so the test checks
// lower bounds and named packages only.
func TestStandardLibrary(t *testing.T) {
	goroot, _ := goDirs(t)
	checkStandardLibrary(t, goroot)
}

// checkStandardLibrary analyzes goroot/src with the go command on PATH and
// checks the stream as TestStandardLibrary says. It returns the header.
func checkStandardLibrary(t *testing.T, goroot string) header {
	t.Helper()
	dir := filepath.Join(goroot, "src")
	got := analyzeDir(t, dir, linuxAMD64)
	checkSnapshot(t, got, dir)
	var head header
	if t.Failed() {
		return head
	}

	if err := json.Unmarshal([]byte(got[:strings.IndexByte(got, '\n')]), &head); err != nil {
		t.Fatal(err)
	}
	if head.Context.Module != "std" {
		t.Errorf("module = %q, want std", head.Context.Module)
	}
	nodes, _, diags := decodeStream(t, got)

	for _, d := range diags {
		if d.Severity == severityError {
			t.Errorf("error diagnostic: %s", d.Message)
		}
	}
	byID := make(map[string]node, len(nodes))
	inModule, vendored := 0, 0
	for _, n := range nodes {
		byID[n.ID] = n
		if n.Kind != kindPackage {
			continue
		}
		if !n.External {
			inModule++
		}
		if strings.HasPrefix(n.ID, "go:vendor/") {
			vendored++
			if !n.External {
				t.Errorf("the vendored package %s is not external", n.ID)
			}
		}
	}
	if inModule <= 300 {
		t.Errorf("%d package nodes of the module, want more than 300", inModule)
	}
	if vendored == 0 {
		t.Errorf("no package node whose import path starts with vendor/, but net/http imports some")
	}
	for id, wantDir := range map[string]string{
		"go:fmt":      "fmt",
		"go:net/http": "net/http",
		"go:unsafe":   "unsafe",
		"go:os/exec":  "os/exec",
	} {
		n, ok := byID[id]
		switch {
		case !ok:
			t.Errorf("no node %s", id)
		case n.Kind != kindPackage || n.External || n.Dir != wantDir:
			t.Errorf("%s = %+v, want a package of the module with dir %q", id, n, wantDir)
		}
	}
	for _, id := range []string{"go:fmt#Println", "go:net/http#Client", "go:net/http#Client.Do"} {
		if n, ok := byID[id]; !ok || n.External || n.Loc == nil {
			t.Errorf("%s = %+v, want a declaration of the module", id, n)
		}
	}
	return head
}

func TestDeterministic(t *testing.T) {
	for _, module := range []string{"basic", "calls"} {
		t.Run(module, func(t *testing.T) {
			dir := fixtureDir(t, module)
			first := analyzeDir(t, dir, linuxAMD64)
			for i := 0; i < 2; i++ {
				if again := analyzeDir(t, dir, linuxAMD64); again != first {
					t.Fatalf("run %d differs from the first: %s", i+2, firstDifference(again, first))
				}
			}
		})
	}
}

// firstDifference describes the first line in which got and want differ.
func firstDifference(got, want string) string {
	gotLines, wantLines := strings.Split(got, "\n"), strings.Split(want, "\n")
	for i := 0; i < max(len(gotLines), len(wantLines)); i++ {
		var g, w string
		if i < len(gotLines) {
			g = gotLines[i]
		}
		if i < len(wantLines) {
			w = wantLines[i]
		}
		if g != w {
			return fmt.Sprintf("line %d\n got: %s\nwant: %s", i+1, g, w)
		}
	}
	return "no difference"
}

// goDirs returns GOROOT and GOMODCACHE of the go command on PATH.
func goDirs(t *testing.T) (goroot, gomodcache string) {
	t.Helper()
	cmd := exec.Command("go", "env", "-json", "GOROOT", "GOMODCACHE")
	cmd.Dir = t.TempDir()
	cmd.Env = append(os.Environ(), "GOTOOLCHAIN=local")
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("go env: %v", err)
	}
	var values map[string]string
	if err := json.Unmarshal(out, &values); err != nil {
		t.Fatal(err)
	}
	return values["GOROOT"], values["GOMODCACHE"]
}

// checkSnapshot checks a stream for the rules that the golden tests own: every
// line decodes into the record of its type and encodes back to the same bytes,
// the records are in canonical order without duplicates, and no string tells
// where the analysis ran.
func checkSnapshot(t *testing.T, stream, dir string) {
	t.Helper()
	if !strings.HasSuffix(stream, "\n") {
		t.Fatalf("the stream does not end with a line feed")
	}
	lines := strings.Split(strings.TrimSuffix(stream, "\n"), "\n")

	var (
		phase   int // 0 header, 1 nodes, 2 edges, 3 diagnostics, 4 complete
		nodes   []node
		edges   []edge
		diags   []diagnostic
		counts  complete
		prevID  string
		prevKey string
	)
	for i, line := range lines {
		var head struct {
			Type string `json:"type"`
		}
		if err := json.Unmarshal([]byte(line), &head); err != nil {
			t.Fatalf("line %d: %v", i+1, err)
		}
		var record any
		var recordPhase int
		switch head.Type {
		case "header":
			record, recordPhase = new(header), 0
		case "node":
			record, recordPhase = new(node), 1
		case "edge":
			record, recordPhase = new(edge), 2
		case "diagnostic":
			record, recordPhase = new(diagnostic), 3
		case "complete":
			record, recordPhase = new(complete), 4
		default:
			t.Fatalf("line %d: unknown record type %q", i+1, head.Type)
		}
		if (i == 0) != (head.Type == "header") {
			t.Fatalf("line %d: a %s record where the header must be, and only there", i+1, head.Type)
		}
		if recordPhase < phase {
			t.Fatalf("line %d: a %s record after a record of a later type", i+1, head.Type)
		}
		phase = recordPhase
		dec := json.NewDecoder(strings.NewReader(line))
		dec.DisallowUnknownFields()
		if err := dec.Decode(record); err != nil {
			t.Fatalf("line %d: %v", i+1, err)
		}
		var again bytes.Buffer
		enc := json.NewEncoder(&again)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(record); err != nil {
			t.Fatal(err)
		}
		if again.String() != line+"\n" {
			t.Fatalf("line %d does not encode back to itself:\n%s\n%s", i+1, line, again.String())
		}

		switch r := record.(type) {
		case *node:
			if prevID != "" && r.ID <= prevID {
				t.Errorf("line %d: node %q does not come after %q", i+1, r.ID, prevID)
			}
			prevID = r.ID
			nodes = append(nodes, *r)
		case *edge:
			key := r.Source + "\x00" + r.Kind + "\x00" + r.Target
			if prevKey != "" && key <= prevKey {
				t.Errorf("line %d: edge %s %s -> %s is out of order or repeated", i+1, r.Kind, r.Source, r.Target)
			}
			prevKey = key
			for j := 1; j < len(r.Sites); j++ {
				if compareLocations(r.Sites[j-1], r.Sites[j]) >= 0 {
					t.Errorf("line %d: the sites of edge %s %s -> %s are out of order or repeated", i+1, r.Kind, r.Source, r.Target)
				}
			}
			edges = append(edges, *r)
		case *diagnostic:
			if n := len(diags); n > 0 && compareDiagnostics(diags[n-1], *r) >= 0 {
				t.Errorf("line %d: the diagnostic is out of order or repeated", i+1)
			}
			diags = append(diags, *r)
		case *complete:
			counts = *r
		}
	}
	if phase != 4 {
		t.Fatalf("the stream does not end with complete")
	}
	if counts.Nodes != len(nodes) || counts.Edges != len(edges) || counts.Diagnostics != len(diags) {
		t.Errorf("complete = %+v, but the stream has %d nodes, %d edges, %d diagnostics", counts, len(nodes), len(edges), len(diags))
	}

	// No string tells where the analysis ran or which toolchain it used.
	goroot, gomodcache := goDirs(t)
	forbidden := []string{dir, goroot, gomodcache, os.Getenv("HOME")}
	for _, p := range []string{dir, "../.."} {
		if abs, err := filepath.Abs(p); err == nil {
			forbidden = append(forbidden, abs)
			if real, err := filepath.EvalSymlinks(abs); err == nil {
				forbidden = append(forbidden, real)
			}
		}
	}
	for _, s := range forbidden {
		// A value that is empty or the file system root is in every path.
		if s == "" || s == "/" {
			continue
		}
		if strings.Contains(stream, s) {
			t.Errorf("the stream contains %q", s)
		}
	}
	for _, d := range diags {
		if path := absolutePath(d.Message); path != "" {
			t.Errorf("the message %q contains the absolute path %q", d.Message, path)
		}
	}
}

func compareDiagnostics(a, b diagnostic) int {
	locOf := func(d diagnostic) location {
		if d.Loc == nil {
			return location{}
		}
		return *d.Loc
	}
	return cmp.Or(
		compareLocations(locOf(a), locOf(b)),
		strings.Compare(a.Severity, b.Severity),
		strings.Compare(a.Message, b.Message),
	)
}

// absolutePath returns the start of an absolute path in s, or "" when there is
// none. A path starts with a '/' at the start of s or after white space or one
// of "'`([{<=,; and the next character is not another '/'.
func absolutePath(s string) string {
	for i := 0; i < len(s); i++ {
		if s[i] != '/' || i+1 == len(s) || s[i+1] == '/' {
			continue
		}
		if i == 0 {
			return s[i:]
		}
		if c := rune(s[i-1]); unicode.IsSpace(c) || strings.ContainsRune("\"'`([{<=,;", c) {
			return s[i:]
		}
	}
	return ""
}

func TestAbsolutePath(t *testing.T) {
	for s, want := range map[string]string{
		"":                                   "",
		"undefined: x":                       "",
		"a/b and c/d":                        "",
		"https://example.com/x":              "",
		"collide.go:11:10":                   "",
		"$OUTSIDE:3:9: undefined: x":         "",
		"see /abs/x.go":                      "/abs/x.go",
		"/abs/x.go:3:4: bad":                 "/abs/x.go:3:4: bad",
		`cannot find "/abs/x" in (/abs/y)`:   "/abs/x\" in (/abs/y)",
		"a //b":                              "",
		"to add it:\n\tgo get example.com/x": "",
		"x=/etc":                             "/etc",
	} {
		if got := absolutePath(s); got != want {
			t.Errorf("absolutePath(%q) = %q, want %q", s, got, want)
		}
	}
}
