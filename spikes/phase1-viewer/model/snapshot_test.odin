package model

import "core:encoding/json"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

// Odin also compiles a package's _test.odin files into a program that imports
// the package. So everything the tests declare except the test procedures
// themselves (which cannot be private) is @(private), and importers do not see
// it.

// The repository's snapshot fixtures. This file is three levels below the
// repository root, and #directory is absolute, so the tests find the fixtures
// from any working directory.
@(private)
FIXTURES :: #directory + "../../../fixtures/snapshots/"

// A header that every hand-written stream below starts with.
@(private)
HEADER :: `{"type":"header","schema_version":0,"analyzer":{"name":"test","version":"0"},"context":{"module":"example.com/app"}}`

// A graph that exercises every part of the reader and of the groups: 20
// nodes, 7 imports edges and 2 calls edges, 3 diagnostics. The records are in
// no useful order within their sections, a package sits at the module root,
// "cmd/tool" and "deep/x/y" have ancestors that hold no package (and merge into
// them), "internal" holds two packages and stays, and three external packages
// (one with declarations) form the external group.
@(private)
HAND_WRITTEN ::
	HEADER +
	`
{"type":"node","id":"go:strings","kind":"package","name":"strings","external":true}
{"type":"node","id":"go:example.com/app/internal/b#B","kind":"function","name":"B","parent":"go:example.com/app/internal/b","loc":{"file":"internal/b/b.go","line":3,"col":6}}
{"type":"node","id":"go:example.com/app#Server.Stop","kind":"method","name":"Stop","parent":"go:example.com/app#Server","loc":{"file":"app.go","line":15,"col":18}}
{"type":"node","id":"go:example.com/app/deep/x/y","kind":"package","name":"y","dir":"deep/x/y"}
{"type":"node","id":"go:ext/lib#Client.Do","kind":"method","name":"Do","parent":"go:ext/lib#Client","external":true}
{"type":"node","id":"go:example.com/app#Store","kind":"interface","name":"Store","parent":"go:example.com/app","loc":{"file":"store.go","line":3,"col":6}}
{"type":"node","id":"go:example.com/app/cmd/tool#main","kind":"function","name":"main","parent":"go:example.com/app/cmd/tool","loc":{"file":"cmd/tool/main.go","line":5,"col":6}}
{"type":"node","id":"go:example.com/app/internal/a","kind":"package","name":"a","dir":"internal/a"}
{"type":"node","id":"go:example.com/app#Run","kind":"function","name":"Run","parent":"go:example.com/app","loc":{"file":"app.go","line":5,"col":6}}
{"type":"node","id":"go:fmt","kind":"package","name":"fmt","external":true}
{"type":"node","id":"go:example.com/app/deep/x/y#T","kind":"type","name":"T","parent":"go:example.com/app/deep/x/y","loc":{"file":"deep/x/y/t.go","line":4,"col":6}}
{"type":"node","id":"go:example.com/app","kind":"package","name":"app","dir":"."}
{"type":"node","id":"go:example.com/app#Server.Start","kind":"method","name":"Start","parent":"go:example.com/app#Server","loc":{"file":"app.go","line":12,"col":18}}
{"type":"node","id":"go:ext/lib","kind":"package","name":"lib","external":true}
{"type":"node","id":"go:example.com/app/cmd/tool","kind":"package","name":"main","dir":"cmd/tool"}
{"type":"node","id":"go:example.com/app/internal/a#A","kind":"function","name":"A","parent":"go:example.com/app/internal/a","loc":{"file":"internal/a/a.go","line":3,"col":6}}
{"type":"node","id":"go:example.com/app#Store.Get","kind":"method","name":"Get","parent":"go:example.com/app#Store","loc":{"file":"store.go","line":4,"col":2}}
{"type":"node","id":"go:example.com/app/internal/b","kind":"package","name":"b","dir":"internal/b"}
{"type":"node","id":"go:ext/lib#Client","kind":"type","name":"Client","parent":"go:ext/lib","external":true}
{"type":"node","id":"go:example.com/app#Server","kind":"type","name":"Server","parent":"go:example.com/app","loc":{"file":"app.go","line":9,"col":6}}
{"type":"edge","kind":"imports","source":"go:example.com/app/internal/a","target":"go:strings","certainty":"established","sites":[{"file":"internal/a/a.go","line":1,"col":8}]}
{"type":"edge","kind":"imports","source":"go:example.com/app/cmd/tool","target":"go:example.com/app","certainty":"established","sites":[{"file":"cmd/tool/main.go","line":3,"col":8}]}
{"type":"edge","kind":"calls","source":"go:example.com/app#Run","certainty":"unresolved","sites":[{"file":"app.go","line":6,"col":3}]}
{"type":"edge","kind":"imports","source":"go:example.com/app","target":"go:example.com/app/internal/b","certainty":"established","sites":[{"file":"app.go","line":4,"col":2}]}
{"type":"edge","kind":"imports","source":"go:example.com/app/deep/x/y","target":"go:fmt","certainty":"established","sites":[{"file":"deep/x/y/t.go","line":3,"col":8}]}
{"type":"edge","kind":"imports","source":"go:example.com/app","target":"go:example.com/app/internal/a","certainty":"established","sites":[{"file":"app.go","line":3,"col":2}]}
{"type":"edge","kind":"calls","source":"go:example.com/app#Run","target":"go:example.com/app#Server.Start","certainty":"established","sites":[{"file":"app.go","line":7,"col":9}]}
{"type":"edge","kind":"imports","source":"go:example.com/app/internal/a","target":"go:example.com/app/internal/b","certainty":"established","sites":[{"file":"internal/a/a.go","line":2,"col":8}]}
{"type":"edge","kind":"imports","source":"go:example.com/app","target":"go:fmt","certainty":"established","sites":[{"file":"app.go","line":5,"col":2}]}
{"type":"diagnostic","severity":"warning","message":"first warning"}
{"type":"diagnostic","severity":"error","message":"an error","loc":{"file":"app.go","line":20}}
{"type":"diagnostic","severity":"warning","message":"second warning"}
{"type":"complete","nodes":20,"edges":9,"diagnostics":3}
`

// Four packages that import in a ring a, b, c with a tail e, and one that
// imports itself.
@(private)
CYCLIC ::
	HEADER +
	`
{"type":"node","id":"e","kind":"package","name":"e","dir":"e"}
{"type":"node","id":"c","kind":"package","name":"c","dir":"c"}
{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}
{"type":"node","id":"d","kind":"package","name":"d","dir":"d"}
{"type":"node","id":"b","kind":"package","name":"b","dir":"b"}
{"type":"edge","kind":"imports","source":"a","target":"b","certainty":"established","sites":[{"file":"a/a.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"b","target":"c","certainty":"established","sites":[{"file":"b/b.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"c","target":"a","certainty":"established","sites":[{"file":"c/c.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"d","target":"d","certainty":"established","sites":[{"file":"d/d.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"e","target":"a","certainty":"established","sites":[{"file":"e/e.go","line":1,"col":1}]}
{"type":"complete","nodes":5,"edges":5,"diagnostics":0}
`

@(private = "file")
read_fixture :: proc(rel: string) -> (data: []byte, ok: bool) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	read_err: os.Error
	data, read_err = os.read_entire_file(path, context.allocator)
	return data, read_err == nil
}

// The counts in the `complete` record, which is the last line of a stream.
@(private = "file")
complete_counts :: proc(data: []byte) -> (nodes, edges, diagnostics: int, ok: bool) {
	text := strings.trim_right(string(data), "\n")
	last := text[strings.last_index_byte(text, '\n') + 1:]
	value, json_err := json.parse_string(last, .JSON, true)
	if json_err != .None {
		return
	}
	defer json.destroy_value(value)
	obj, is_object := value.(json.Object)
	if !is_object {
		return
	}
	n, has_n := obj["nodes"].(json.Integer)
	e, has_e := obj["edges"].(json.Integer)
	d, has_d := obj["diagnostics"].(json.Integer)
	return int(n), int(e), int(d), has_n && has_e && has_d
}

// Loads a stream from text and expects it to be accepted.
@(private)
load_text :: proc(t: ^testing.T, text: string, loc := #caller_location) -> (g: Graph, ok: bool) {
	err: Load_Error
	g, err, ok = load_snapshot_bytes(transmute([]byte)text)
	if !ok {
		testing.expectf(t, false, "rejected at line %d: %s", err.line, err.reason, loc = loc)
	}
	return
}

@(private = "file")
expect_rejected :: proc(
	t: ^testing.T,
	text: string,
	line: int,
	rule: string,
	limits := DEFAULT_LIMITS,
	loc := #caller_location,
) {
	g, err, ok := load_snapshot_bytes(transmute([]byte)text, limits)
	if ok {
		destroy_graph(&g)
		testing.expectf(t, false, "accepted, want %s at line %d", rule, line, loc = loc)
		return
	}
	testing.expect_value(t, err.line, line, loc = loc)
	testing.expectf(
		t,
		strings.has_prefix(err.reason, rule),
		"reason %q does not start with %q",
		err.reason,
		rule,
		loc = loc,
	)
}

@(private = "file")
expect_ids :: proc(t: ^testing.T, g: ^Graph, got: []i32, want: []string, loc := #caller_location) {
	testing.expect_value(t, len(got), len(want), loc = loc)
	for id, k in want {
		if k < len(got) {
			testing.expect_value(t, g.nodes[got[k]].id, id, loc = loc)
		}
	}
}

@(private)
join_lines :: proc(lines: ..string) -> string {
	b: strings.Builder
	strings.builder_init(&b)
	for line in lines {
		strings.write_string(&b, line)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// The fixtures.

@(test)
test_default_limits :: proc(t: ^testing.T) {
	testing.expect_value(t, DEFAULT_LIMITS.line_length, 16 * 1024 * 1024)
	testing.expect_value(t, DEFAULT_LIMITS.records, 4_000_000)
	testing.expect_value(t, DEFAULT_LIMITS.stream_size, 1024 * 1024 * 1024)
	testing.expect_value(t, DEFAULT_LIMITS.nesting_depth, 8)
}

@(test)
test_valid_and_golden_samples_load :: proc(t: ^testing.T) {
	visited := 0
	for dir in ([?]string{"valid/", "golden/"}) {
		dir_path := strings.concatenate({FIXTURES, dir})
		defer delete(dir_path)
		infos, dir_err := os.read_all_directory_by_path(dir_path, context.allocator)
		if !testing.expectf(t, dir_err == nil, "cannot read %s", dir_path) {
			return
		}
		defer os.file_info_slice_delete(infos, context.allocator)

		for info in infos {
			if !strings.has_suffix(info.name, ".jsonl") {
				continue
			}
			visited += 1
			rel := strings.concatenate({dir, info.name})
			defer delete(rel)
			data, read_ok := read_fixture(rel)
			if !testing.expectf(t, read_ok, "cannot read %s", rel) {
				continue
			}
			defer delete(data)
			want_nodes, want_edges, want_diagnostics, counts_ok := complete_counts(data)
			testing.expectf(t, counts_ok, "no complete record in %s", rel)

			g, err, ok := load_snapshot_bytes(data)
			if !testing.expectf(t, ok, "%s rejected at line %d: %s", rel, err.line, err.reason) {
				continue
			}
			testing.expectf(
				t,
				node_count(&g) == want_nodes,
				"%s: nodes %d, want %d",
				rel,
				node_count(&g),
				want_nodes,
			)
			testing.expectf(
				t,
				edge_count(&g) == want_edges,
				"%s: edges %d, want %d",
				rel,
				edge_count(&g),
				want_edges,
			)
			testing.expectf(
				t,
				diagnostic_count(&g) == want_diagnostics,
				"%s: diagnostics %d, want %d",
				rel,
				diagnostic_count(&g),
				want_diagnostics,
			)
			destroy_graph(&g)

			// The same file through the path, which checks the size first.
			path := strings.concatenate({FIXTURES, rel})
			defer delete(path)
			by_path, path_err, path_ok := load_snapshot(path)
			if testing.expectf(
				t,
				path_ok,
				"%s rejected by path at line %d: %s",
				rel,
				path_err.line,
				path_err.reason,
			) {
				testing.expect_value(t, node_count(&by_path), want_nodes)
				destroy_graph(&by_path)
			}
		}
	}
	testing.expectf(t, visited >= 9, "only %d samples visited", visited)
}

@(private = "file")
Sample :: struct {
	file:   string,
	rule:   string,
	line:   int,
	limits: Limits,
}

// Reads the manifest of the invalid samples. Free with delete_samples.
@(private = "file")
read_manifest :: proc(t: ^testing.T) -> (samples: [dynamic]Sample, ok: bool) {
	defer if !ok {
		delete_samples(samples)
		samples = nil
	}
	data, read_ok := read_fixture("invalid/manifest.json")
	if !testing.expect(t, read_ok, "cannot read the manifest") {
		return
	}
	defer delete(data)
	value, json_err := json.parse(data, .JSON, true)
	if !testing.expect_value(t, json_err, json.Error.None) {
		return
	}
	defer json.destroy_value(value)
	root, is_object := value.(json.Object)
	if !testing.expect(t, is_object, "the manifest is not an object") {
		return
	}
	list, is_array := root["samples"].(json.Array)
	if !testing.expect(t, is_array, "the manifest has no samples") {
		return
	}
	for entry in list {
		obj, entry_ok := entry.(json.Object)
		if !testing.expect(t, entry_ok, "a sample is not an object") {
			return
		}
		sample := Sample {
			file   = strings.clone(obj["file"].(json.String) or_else ""),
			rule   = strings.clone(obj["rule"].(json.String) or_else ""),
			line   = int(obj["line"].(json.Integer) or_else 0),
			limits = DEFAULT_LIMITS,
		}
		if limits, has_limits := obj["limits"].(json.Object); has_limits {
			sample.limits.line_length = int(
				limits["line_length"].(json.Integer) or_else i64(DEFAULT_LIMITS.line_length),
			)
			sample.limits.records = int(
				limits["records"].(json.Integer) or_else i64(DEFAULT_LIMITS.records),
			)
			sample.limits.stream_size = int(
				limits["stream_size"].(json.Integer) or_else i64(DEFAULT_LIMITS.stream_size),
			)
			sample.limits.nesting_depth = int(
				limits["nesting_depth"].(json.Integer) or_else i64(DEFAULT_LIMITS.nesting_depth),
			)
		}
		append(&samples, sample)
	}
	return samples, true
}

@(private = "file")
delete_samples :: proc(samples: [dynamic]Sample) {
	for sample in samples {
		delete(sample.file)
		delete(sample.rule)
	}
	delete(samples)
}

// The samples that the reader must reject, at the line and under the rule that
// the manifest gives.
@(private = "file")
REQUIRED_REJECTIONS :: [?]string {
	"invalid-json.jsonl",
	"invalid-json-not-object.jsonl",
	"invalid-json-two-values.jsonl",
	"missing-header.jsonl",
	"unsupported-version.jsonl",
	"unknown-record-type.jsonl",
	"unknown-record-type-missing.jsonl",
	"truncated-no-complete.jsonl",
	"duplicate-node.jsonl",
	"unknown-reference-parent.jsonl",
	"unknown-reference-source.jsonl",
	"unknown-reference-target.jsonl",
	"limit-exceeded-line-length.jsonl",
	"limit-exceeded-nesting-depth.jsonl",
	"limit-exceeded-records.jsonl",
	"limit-exceeded-stream-size.jsonl",
}

@(test)
test_required_rejections :: proc(t: ^testing.T) {
	samples, ok := read_manifest(t)
	if !ok {
		return
	}
	defer delete_samples(samples)

	for name in REQUIRED_REJECTIONS {
		found := false
		for sample in samples {
			if sample.file != name {
				continue
			}
			found = true
			rel := strings.concatenate({"invalid/", name})
			defer delete(rel)
			data, read_ok := read_fixture(rel)
			if !testing.expectf(t, read_ok, "cannot read %s", rel) {
				break
			}
			defer delete(data)
			g, err, load_ok := load_snapshot_bytes(data, sample.limits)
			if load_ok {
				destroy_graph(&g)
				testing.expectf(t, false, "%s was accepted", name)
				break
			}
			testing.expectf(
				t,
				err.line == sample.line,
				"%s: line %d, want %d (%s)",
				name,
				err.line,
				sample.line,
				err.reason,
			)
			testing.expectf(
				t,
				strings.has_prefix(err.reason, sample.rule),
				"%s: reason %q, want rule %s",
				name,
				err.reason,
				sample.rule,
			)
		}
		testing.expectf(t, found, "%s is not in the manifest", name)
	}
}

// The reader is not the validator: it may accept or reject the rest, but it
// must not crash, and a rejection names a line.
@(test)
test_every_manifest_sample_is_handled :: proc(t: ^testing.T) {
	samples, ok := read_manifest(t)
	if !ok {
		return
	}
	defer delete_samples(samples)

	accepted, rejected, same_line, same_rule := 0, 0, 0, 0
	for sample in samples {
		rel := strings.concatenate({"invalid/", sample.file})
		defer delete(rel)
		data, read_ok := read_fixture(rel)
		if !testing.expectf(t, read_ok, "cannot read %s", rel) {
			continue
		}
		defer delete(data)
		g, err, load_ok := load_snapshot_bytes(data, sample.limits)
		if load_ok {
			accepted += 1
			destroy_graph(&g)
			continue
		}
		rejected += 1
		testing.expectf(
			t,
			err.line >= 1 && err.reason != "",
			"%s: rejected without a line or a reason",
			sample.file,
		)
		if err.line == sample.line {
			same_line += 1
		}
		if strings.has_prefix(err.reason, sample.rule) {
			same_rule += 1
		}
	}
	log.infof(
		"manifest samples: %d, accepted %d, rejected %d (%d at the manifest's line, %d under the manifest's rule)",
		len(samples),
		accepted,
		rejected,
		same_line,
		same_rule,
	)
	testing.expectf(t, len(samples) >= len(REQUIRED_REJECTIONS), "only %d samples", len(samples))
}

@(test)
test_file_size_is_checked_before_reading :: proc(t: ^testing.T) {
	path := strings.concatenate({FIXTURES, "invalid/limit-exceeded-stream-size.jsonl"})
	defer delete(path)
	limits := DEFAULT_LIMITS
	limits.stream_size = 570
	g, err, ok := load_snapshot(path, limits)
	if ok {
		destroy_graph(&g)
	}
	testing.expect(t, !ok, "a file over the limit was accepted")
	testing.expect_value(t, err.line, 1)
	testing.expect(t, strings.has_prefix(err.reason, "limit-exceeded"), "wrong reason")

	missing := strings.concatenate({FIXTURES, "valid/does-not-exist.jsonl"})
	defer delete(missing)
	g, err, ok = load_snapshot(missing)
	if ok {
		destroy_graph(&g)
	}
	testing.expect(t, !ok, "a missing file was accepted")
	testing.expect_value(t, err.line, 0)
}

// ---------------------------------------------------------------------------
// Streams that the reader must not take.

@(test)
test_malformed_streams :: proc(t: ^testing.T) {
	pkg := `{"type":"node","id":"p","kind":"package","name":"p","dir":"p"}`
	done := `{"type":"complete","nodes":0,"edges":0,"diagnostics":0}`

	// Two types that are each other's parent, a type under itself, and a
	// method under a function: the parent kinds rule out every cycle.
	{
		text := join_lines(
			HEADER,
			pkg,
			`{"type":"node","id":"A","kind":"type","name":"A","parent":"B"}`,
			`{"type":"node","id":"B","kind":"type","name":"B","parent":"A"}`,
			done,
		)
		defer delete(text)
		expect_rejected(t, text, 3, "reference-kind")
	}
	{
		text := join_lines(
			HEADER,
			pkg,
			`{"type":"node","id":"A","kind":"type","name":"A","parent":"A"}`,
			done,
		)
		defer delete(text)
		expect_rejected(t, text, 3, "reference-kind")
	}
	{
		text := join_lines(
			HEADER,
			pkg,
			`{"type":"node","id":"F","kind":"function","name":"F","parent":"p"}`,
			`{"type":"node","id":"M","kind":"method","name":"M","parent":"F"}`,
			done,
		)
		defer delete(text)
		expect_rejected(t, text, 4, "reference-kind")
	}
	{
		text := join_lines(
			HEADER,
			pkg,
			`{"type":"node","id":"q","kind":"package","name":"q","dir":"q","parent":"p"}`,
			done,
		)
		defer delete(text)
		expect_rejected(t, text, 3, "forbidden-key")
	}
	// A line that the JSON tokenizer would cut short.
	{
		text := strings.concatenate({HEADER[:len(HEADER) - 1], "}\x00junk\n"})
		defer delete(text)
		expect_rejected(t, text, 1, "invalid-")
	}
	// Nesting: the context of the header holds eight arrays, the ninth level.
	{
		deep := `{"type":"header","schema_version":0,"analyzer":{"name":"t","version":"0"},"context":{"a":[[[[[[[[1]]]]]]]]}}`
		text := join_lines(deep, done)
		defer delete(text)
		expect_rejected(t, text, 1, "limit-exceeded")
	}
	// A bracket inside a string does not count.
	{
		brackets := `{"type":"header","schema_version":0,"analyzer":{"name":"t","version":"0"},"context":{"a":"[[[[[[[[[[[[\"[["}}`
		text := join_lines(brackets, done)
		defer delete(text)
		g, ok := load_text(t, text)
		if ok {
			destroy_graph(&g)
		}
	}
	{
		text := join_lines(HEADER + " x", done)
		defer delete(text)
		expect_rejected(t, text, 1, "invalid-json")
	}
	{
		text := join_lines(
			HEADER,
			done,
			`{"type":"diagnostic","severity":"error","message":"late"}`,
		)
		defer delete(text)
		expect_rejected(t, text, 3, "record-order")
	}
	{
		text := join_lines(
			HEADER,
			pkg,
			`{"type":"edge","kind":"imports","source":"p","target":"p","certainty":"established","sites":[{"file":"p/p.go","line":1,"col":1}]}`,
			pkg,
			done,
		)
		defer delete(text)
		expect_rejected(t, text, 4, "record-order")
	}
	{
		text := join_lines(HEADER, pkg, done)
		defer delete(text)
		expect_rejected(t, text, 3, "count-mismatch")
	}
	{
		edge := `{"type":"edge","kind":"imports","source":"p","target":"p","certainty":"established","sites":[{"file":"p/p.go","line":1,"col":1}]}`
		text := join_lines(
			HEADER,
			pkg,
			edge,
			edge,
			`{"type":"complete","nodes":1,"edges":2,"diagnostics":0}`,
		)
		defer delete(text)
		expect_rejected(t, text, 4, "duplicate-edge")
	}
	{
		text := join_lines(
			HEADER,
			pkg,
			`{"type":"node","id":"F","kind":"function","name":"F","parent":"p"}`,
			`{"type":"edge","kind":"imports","source":"p","target":"F","certainty":"established","sites":[{"file":"p/p.go","line":1,"col":1}]}`,
			`{"type":"complete","nodes":2,"edges":1,"diagnostics":0}`,
		)
		defer delete(text)
		expect_rejected(t, text, 4, "reference-kind")
	}
	// An empty stream ends before any record, and a stream without its last
	// line feed ends on the line that lacks it.
	expect_rejected(t, "", 1, "truncated")
	expect_rejected(t, HEADER, 1, "truncated")
	// A directory with more segments than the reader accepts.
	{
		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		for _ in 0 ..= MAX_DIR_SEGMENTS {
			strings.write_string(&sb, "d/")
		}
		node := strings.concatenate(
			{
				`{"type":"node","id":"p","kind":"package","name":"p","dir":"`,
				strings.to_string(sb),
				`x"}`,
			},
		)
		defer delete(node)
		text := join_lines(HEADER, node, `{"type":"complete","nodes":1,"edges":0,"diagnostics":0}`)
		defer delete(text)
		expect_rejected(t, text, 2, "limit-exceeded")
	}
	// A limit that is exactly met is not exceeded.
	{
		text := join_lines(HEADER, done)
		defer delete(text)
		limits := DEFAULT_LIMITS
		limits.records = 2
		limits.stream_size = len(text)
		limits.nesting_depth = 3
		limits.line_length = len(HEADER)
		g, err, ok := load_snapshot_bytes(transmute([]byte)text, limits)
		testing.expectf(t, ok, "rejected at line %d: %s", err.line, err.reason)
		if ok {
			destroy_graph(&g)
		}
	}
}

// ---------------------------------------------------------------------------
// The graph.

@(test)
test_graph_structure :: proc(t: ^testing.T) {
	g, ok := load_text(t, HAND_WRITTEN)
	if !ok {
		return
	}
	defer destroy_graph(&g)

	testing.expect_value(t, g.module, "example.com/app")
	testing.expect_value(t, node_count(&g), 20)
	testing.expect_value(t, g.imports_edges, 7)
	testing.expect_value(t, g.calls_edges, 2)
	testing.expect_value(t, g.error_diagnostics, 1)
	testing.expect_value(t, g.warning_diagnostics, 2)

	// Sorted by ID, bytewise, with the fields of the records.
	for i in 1 ..< len(g.nodes) {
		testing.expectf(
			t,
			g.nodes[i - 1].id < g.nodes[i].id,
			"%q is not before %q",
			g.nodes[i - 1].id,
			g.nodes[i].id,
		)
	}
	app, found := find_node(&g, "go:example.com/app")
	testing.expect(t, found, "no app package")
	testing.expect_value(t, g.nodes[app].kind, Kind.Package)
	testing.expect_value(t, g.nodes[app].name, "app")
	testing.expect_value(t, g.nodes[app].dir, ".")
	testing.expect_value(t, g.nodes[app].parent, i32(-1))
	start, start_found := find_node(&g, "go:example.com/app#Server.Start")
	testing.expect(t, start_found, "no Start")
	testing.expect_value(t, g.nodes[start].kind, Kind.Method)
	testing.expect_value(t, g.nodes[start].file, "app.go")
	testing.expect_value(t, g.nodes[start].line, i32(12))
	testing.expect_value(t, g.nodes[start].col, i32(18))
	client, client_found := find_node(&g, "go:ext/lib#Client")
	testing.expect(t, client_found, "no Client")
	testing.expect(t, g.nodes[client].external, "Client is not external")
	_, missing := find_node(&g, "go:nothing")
	testing.expect(t, !missing, "found a node that is not there")

	// Children, sorted by ID.
	want_children := [?]string {
		"go:example.com/app#Run",
		"go:example.com/app#Server",
		"go:example.com/app#Store",
	}
	testing.expect_value(t, len(g.children[app]), len(want_children))
	for want, k in want_children {
		if k < len(g.children[app]) {
			testing.expect_value(t, g.nodes[g.children[app][k]].id, want)
		}
	}
	server, _ := find_node(&g, "go:example.com/app#Server")
	testing.expect_value(t, len(g.children[server]), 2)
	testing.expect_value(t, g.nodes[g.children[server][0]].name, "Start")
	testing.expect_value(t, g.nodes[g.children[server][1]].name, "Stop")
	testing.expect_value(t, len(g.children[start]), 0)

	// Imports, sorted by the ID at the other end.
	expect_ids(
		t,
		&g,
		g.imports_out[app],
		{"go:example.com/app/internal/a", "go:example.com/app/internal/b", "go:fmt"},
	)
	expect_ids(t, &g, g.imports_in[app], {"go:example.com/app/cmd/tool"})
	b, _ := find_node(&g, "go:example.com/app/internal/b")
	expect_ids(t, &g, g.imports_in[b], {"go:example.com/app", "go:example.com/app/internal/a"})
	fmt_pkg, _ := find_node(&g, "go:fmt")
	expect_ids(t, &g, g.imports_in[fmt_pkg], {"go:example.com/app", "go:example.com/app/deep/x/y"})
	expect_ids(t, &g, g.imports_out[fmt_pkg], {})

	// Groups: "cmd" and "deep/x" hold nothing and merge into their only child;
	// "internal" holds two groups and stays; the external packages share one.
	WantGroup :: struct {
		path:     string,
		parent:   i32,
		groups:   []i32,
		packages: []string,
		external: bool,
	}
	want_groups := [?]WantGroup {
		{".", -1, {1, 2, 3}, {"go:example.com/app"}, false},
		{"cmd/tool", 0, {}, {"go:example.com/app/cmd/tool"}, false},
		{"deep/x/y", 0, {}, {"go:example.com/app/deep/x/y"}, false},
		{"internal", 0, {4, 5}, {}, false},
		{"internal/a", 3, {}, {"go:example.com/app/internal/a"}, false},
		{"internal/b", 3, {}, {"go:example.com/app/internal/b"}, false},
		{EXTERNAL_GROUP_PATH, -1, {}, {"go:ext/lib", "go:fmt", "go:strings"}, true},
	}
	if !testing.expect_value(t, len(g.groups), len(want_groups)) {
		return
	}
	for want, gi in want_groups {
		got := g.groups[gi]
		testing.expect_value(t, got.path, want.path)
		testing.expect_value(t, got.parent, want.parent)
		testing.expect_value(t, got.external, want.external)
		testing.expect_value(t, len(got.groups), len(want.groups))
		for child, k in want.groups {
			if k < len(got.groups) {
				testing.expect_value(t, got.groups[k], child)
			}
		}
		expect_ids(t, &g, got.packages, want.packages)
		for pk in got.packages {
			testing.expect_value(t, g.nodes[pk].group, i32(gi))
		}
	}
	testing.expect_value(t, len(g.roots), 2)
	if len(g.roots) == 2 {
		testing.expect_value(t, g.roots[0], i32(0))
		testing.expect_value(t, g.roots[1], i32(6))
	}

	// Import layers: 0 for a package that imports nothing and for every
	// external package, else 1 plus the largest layer imported.
	layers, cycle_edges := import_layers(&g)
	defer delete(layers)
	testing.expect_value(t, cycle_edges, 0)
	WantLayer :: struct {
		id:    string,
		layer: i32,
	}
	want_layers := [?]WantLayer {
		{"go:example.com/app/internal/b", 0},
		{"go:example.com/app/internal/a", 1},
		{"go:example.com/app", 2},
		{"go:example.com/app/cmd/tool", 3},
		{"go:example.com/app/deep/x/y", 1},
		{"go:fmt", 0},
		{"go:strings", 0},
		{"go:ext/lib", 0},
		{"go:example.com/app#Run", -1},
		{"go:ext/lib#Client.Do", -1},
	}
	for want in want_layers {
		index, index_found := find_node(&g, want.id)
		testing.expectf(t, index_found, "no %s", want.id)
		if index_found {
			testing.expectf(
				t,
				layers[index] == want.layer,
				"layer of %s: %d, want %d",
				want.id,
				layers[index],
				want.layer,
			)
		}
	}
	testing.expect_value(t, max_layer(layers), i32(3))
}

@(test)
test_groups_when_the_root_has_no_package :: proc(t: ^testing.T) {
	// Packages in "x/y" and "x/z" only: the root holds nothing and has one
	// child group, so it merges into "x", which stays as the root group.
	text := join_lines(
		HEADER,
		`{"type":"node","id":"y","kind":"package","name":"y","dir":"x/y"}`,
		`{"type":"node","id":"z","kind":"package","name":"z","dir":"./x//z/"}`,
		`{"type":"complete","nodes":2,"edges":0,"diagnostics":0}`,
	)
	defer delete(text)
	g, ok := load_text(t, text)
	if !ok {
		return
	}
	defer destroy_graph(&g)
	if !testing.expect_value(t, len(g.groups), 3) {
		return
	}
	testing.expect_value(t, g.groups[0].path, "x")
	testing.expect_value(t, g.groups[0].parent, i32(-1))
	testing.expect_value(t, g.groups[1].path, "x/y")
	testing.expect_value(t, g.groups[2].path, "x/z")
	testing.expect_value(t, len(g.roots), 1)
	// The directory is kept as written; the group uses the normal form.
	z, _ := find_node(&g, "z")
	testing.expect_value(t, g.nodes[z].dir, "./x//z/")
	testing.expect_value(t, g.nodes[z].group, i32(2))
}

@(test)
test_groups_with_only_external_packages :: proc(t: ^testing.T) {
	text := join_lines(
		HEADER,
		`{"type":"node","id":"fmt","kind":"package","name":"fmt","external":true}`,
		`{"type":"complete","nodes":1,"edges":0,"diagnostics":0}`,
	)
	defer delete(text)
	g, ok := load_text(t, text)
	if !ok {
		return
	}
	defer destroy_graph(&g)
	testing.expect_value(t, len(g.groups), 1)
	testing.expect_value(t, len(g.roots), 1)
	testing.expect(t, g.groups[0].external, "the group is not external")
	testing.expect_value(t, g.groups[0].path, EXTERNAL_GROUP_PATH)

	// No package at all, so no group at all.
	empty := join_lines(HEADER, `{"type":"complete","nodes":0,"edges":0,"diagnostics":0}`)
	defer delete(empty)
	nothing, nothing_ok := load_text(t, empty)
	if nothing_ok {
		testing.expect_value(t, len(nothing.groups), 0)
		testing.expect_value(t, len(nothing.roots), 0)
		destroy_graph(&nothing)
	}
}

@(test)
test_import_layers_end_on_a_cycle :: proc(t: ^testing.T) {
	g, ok := load_text(t, CYCLIC)
	if !ok {
		return
	}
	defer destroy_graph(&g)

	layers, cycle_edges := import_layers(&g)
	defer delete(layers)
	// c -> a closes the ring and d -> d closes a loop; the walk starts at a.
	testing.expect_value(t, cycle_edges, 2)
	want := [?]i32{2, 1, 0, 0, 3}
	for id, k in ([?]string{"a", "b", "c", "d", "e"}) {
		index, found := find_node(&g, id)
		testing.expectf(t, found, "no %s", id)
		if found {
			testing.expectf(
				t,
				layers[index] == want[k],
				"layer of %s: %d, want %d",
				id,
				layers[index],
				want[k],
			)
		}
	}

	// A second walk gives the same answer.
	again, again_cycles := import_layers(&g)
	defer delete(again)
	testing.expect_value(t, again_cycles, cycle_edges)
	for layer, i in layers {
		testing.expect_value(t, again[i], layer)
	}
}
