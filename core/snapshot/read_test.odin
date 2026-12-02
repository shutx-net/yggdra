package snapshot

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

// Odin compiles a package's _test.odin files into the package itself, so
// everything here is @(private).

// The repository's snapshot fixtures. #directory is the absolute directory of
// this file, so the tests find them from any working directory.
@(private)
FIXTURES :: #directory + "../../fixtures/snapshots/"

// A header that the hand-written streams of the tests start with.
@(private)
HEADER :: `{"type":"header","schema_version":0,"analyzer":{"name":"test","version":"0"},"context":{"module":"example.com/app"}}`

@(private)
read_fixture :: proc(rel: string) -> (data: []byte, ok: bool) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	read_err: os.Error
	data, read_err = os.read_entire_file(path, context.allocator)
	return data, read_err == nil
}

// The names of the .jsonl files in a directory of the fixtures, sorted.
@(private)
list_samples :: proc(rel_dir: string) -> (names: []string, ok: bool) {
	path := strings.concatenate({FIXTURES, rel_dir})
	defer delete(path)
	infos, err := os.read_all_directory_by_path(path, context.allocator)
	if err != nil {
		return nil, false
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	list := make([dynamic]string)
	for info in infos {
		if strings.has_suffix(info.name, ".jsonl") {
			append(&list, strings.clone(info.name))
		}
	}
	slice.sort(list[:])
	return list[:], true
}

@(private)
delete_names :: proc(names: []string) {
	for name in names {
		delete(name)
	}
	delete(names)
}

// The counts in the `complete` record, which is the last line of a stream. The
// fixtures are trusted, so core:encoding/json reads them.
@(private)
complete_counts :: proc(data: []byte) -> (nodes, edges, diagnostics: int, ok: bool) {
	text := strings.trim_right(string(data), "\n")
	last := text[strings.last_index_byte(text, '\n') + 1:]
	value, json_err := json.parse_string(last, .JSON, true)
	if json_err != .None {
		return
	}
	defer json.destroy_value(value)
	object, is_object := value.(json.Object)
	if !is_object {
		return
	}
	n, has_n := object["nodes"].(json.Integer)
	e, has_e := object["edges"].(json.Integer)
	d, has_d := object["diagnostics"].(json.Integer)
	return int(n), int(e), int(d), has_n && has_e && has_d
}

// Reads a stream and expects it to be accepted.
@(private)
read_text :: proc(
	t: ^testing.T,
	text: string,
	limits := DEFAULT_LIMITS,
	loc := #caller_location,
) -> (
	s: Snapshot,
	ok: bool,
) {
	err: Error
	s, err, ok = read(transmute([]byte)text, limits)
	if !ok {
		testing.expectf(
			t,
			false,
			"rejected at line %d: %s: %s",
			err.line,
			rule_name(err.rule),
			err.message,
			loc = loc,
		)
	}
	return
}

@(private)
node_index :: proc(s: ^Snapshot, id: string) -> int {
	for node, i in s.nodes {
		if node.id == id {
			return i
		}
	}
	return -1
}

@(private)
context_entry :: proc(s: ^Snapshot, key: string) -> (value: Context_Value, found: bool) {
	for entry in s.header.context_entries {
		if entry.key == key {
			return entry.value, true
		}
	}
	return nil, false
}

@(test)
test_read_accepts_the_valid_and_golden_samples :: proc(t: ^testing.T) {
	for dir in ([]string{"valid/", "golden/"}) {
		names, listed := list_samples(dir)
		if !testing.expectf(t, listed && len(names) > 0, "no samples in %s", dir) {
			continue
		}
		defer delete_names(names)
		for name in names {
			rel := strings.concatenate({dir, name})
			defer delete(rel)
			data, read_ok := read_fixture(rel)
			defer delete(data)
			if !testing.expectf(t, read_ok, "cannot read %s", rel) {
				continue
			}
			nodes, edges, diagnostics, counts_ok := complete_counts(data)
			if !testing.expectf(t, counts_ok, "%s has no complete record", rel) {
				continue
			}
			s, err, ok := read(data)
			if !testing.expectf(
				t,
				ok,
				"%s was rejected at line %d: %s: %s",
				rel,
				err.line,
				rule_name(err.rule),
				err.message,
			) {
				continue
			}
			defer destroy(&s)
			testing.expectf(
				t,
				len(s.nodes) == nodes,
				"%s: %d nodes, want %d",
				rel,
				len(s.nodes),
				nodes,
			)
			testing.expectf(
				t,
				len(s.edges) == edges,
				"%s: %d edges, want %d",
				rel,
				len(s.edges),
				edges,
			)
			testing.expectf(
				t,
				len(s.diagnostics) == diagnostics,
				"%s: %d diagnostics, want %d",
				rel,
				len(s.diagnostics),
				diagnostics,
			)
		}
	}
}

@(test)
test_read_decodes_all_features :: proc(t: ^testing.T) {
	data, read_ok := read_fixture("valid/all-features.jsonl")
	defer delete(data)
	if !testing.expect(t, read_ok) {
		return
	}
	s, err, ok := read(data)
	if !testing.expectf(t, ok, "rejected at line %d: %s", err.line, rule_name(err.rule)) {
		return
	}
	defer destroy(&s)

	testing.expect_value(t, s.header.analyzer_name, "example")
	testing.expect_value(t, s.header.analyzer_version, "0.1.0")
	testing.expect_value(t, len(s.header.context_entries), 4)
	tags, has_tags := context_entry(&s, "build_tags")
	testing.expect(t, has_tags)
	if list, is_list := tags.([]string); testing.expect(t, is_list) {
		testing.expect_value(t, len(list), 2)
		testing.expect_value(t, list[0], "integration")
		testing.expect_value(t, list[1], "linux")
	}
	cgo, has_cgo := context_entry(&s, "cgo_enabled")
	testing.expect(t, has_cgo)
	if flag, is_bool := cgo.(bool); testing.expect(t, is_bool) {
		testing.expect(t, !flag)
	}
	excluded, has_excluded := context_entry(&s, "excluded_dirs")
	testing.expect(t, has_excluded)
	if list, is_list := excluded.([]string); testing.expect(t, is_list) {
		testing.expect_value(t, len(list), 0)
	}
	mode, has_mode := context_entry(&s, "mode")
	testing.expect(t, has_mode)
	if text, is_string := mode.(string); testing.expect(t, is_string) {
		testing.expect_value(t, text, "full")
	}

	// A package: no parent, a directory, no location.
	app := node_index(&s, "app")
	if testing.expect(t, app >= 0) {
		node := s.nodes[app]
		testing.expect_value(t, node.kind, Node_Kind.Package)
		testing.expect_value(t, node.name, "app")
		testing.expect_value(t, node.parent, i32(-1))
		testing.expect_value(t, node.dir, ".")
		testing.expect(t, !node.has_loc)
		testing.expect(t, !node.external)
	}
	// A method: the parent is the index of its type, and it has a location.
	start := node_index(&s, "app#Server.Start")
	server := node_index(&s, "app#Server")
	if testing.expect(t, start >= 0 && server >= 0) {
		node := s.nodes[start]
		testing.expect_value(t, node.kind, Node_Kind.Method)
		testing.expect_value(t, int(node.parent), server)
		testing.expect(t, node.has_loc)
		testing.expect_value(t, node.loc, Location{"server.go", 14, 18})
		testing.expect_value(t, s.nodes[server].kind, Node_Kind.Type)
		testing.expect_value(t, int(s.nodes[server].parent), app)
	}
	// An external package and its members.
	ext := node_index(&s, "ext")
	client_do := node_index(&s, "ext#Client.Do")
	if testing.expect(t, ext >= 0 && client_do >= 0) {
		testing.expect(t, s.nodes[ext].external)
		testing.expect_value(t, s.nodes[ext].dir, "")
		testing.expect(t, !s.nodes[ext].has_loc)
		testing.expect(t, s.nodes[client_do].external)
	}
	// Non-ASCII names come through unescaped.
	clef := node_index(&s, "app/sub/dir#clef")
	if testing.expect(t, clef >= 0) {
		testing.expect_value(t, s.nodes[clef].name, "clef\U0001D11E")
	}

	// An unresolved calls edge has no target and keeps both sites.
	run := node_index(&s, "app#Run")
	found_unresolved := false
	for edge in s.edges {
		if edge.kind == .Calls && int(edge.source) == run && edge.certainty == .Unresolved {
			found_unresolved = true
			testing.expect_value(t, edge.target, i32(-1))
			testing.expect_value(t, len(edge.sites), 2)
		}
	}
	testing.expect(t, found_unresolved, "no unresolved calls edge")
	// An established imports edge points at an index.
	found_import := false
	for edge in s.edges {
		if edge.kind == .Imports && int(edge.source) == app && edge.target >= 0 {
			if s.nodes[edge.target].id == "app/sub/dir" {
				found_import = true
				testing.expect_value(t, edge.certainty, Certainty.Established)
				testing.expect_value(t, len(edge.sites), 3)
			}
		}
	}
	testing.expect(t, found_import, "no imports edge app -> app/sub/dir")

	// A diagnostic without a location, one with a file only, and one with a line and a column.
	found_bare, found_file_only, found_full := false, false, false
	for diagnostic in s.diagnostics {
		switch diagnostic.message {
		case "analysis is incomplete":
			found_bare = true
			testing.expect_value(t, diagnostic.severity, Severity.Error)
			testing.expect(t, !diagnostic.has_loc)
			testing.expect_value(t, diagnostic.loc, Location{})
		case "bad escape \"\\q\" in string\nexpected \\n or \\t":
			found_file_only = true
			testing.expect(t, diagnostic.has_loc)
			testing.expect_value(t, diagnostic.loc, Location{"broken.go", 0, 0})
		case "line is too long":
			found_full = true
			testing.expect_value(t, diagnostic.loc, Location{"sub/dir/load.go", 1, 2147483647})
		}
	}
	testing.expect(t, found_bare && found_file_only && found_full)
}

// ---------------------------------------------------------------------------
// The manifest of the invalid samples.

@(private)
Manifest_Limits :: struct {
	line_length:   int,
	records:       int,
	stream_size:   int,
	nesting_depth: int,
}

@(private)
Manifest_Sample :: struct {
	file:   string,
	rule:   string,
	line:   int,
	limits: Manifest_Limits,
}

@(private)
Manifest :: struct {
	samples: []Manifest_Sample,
}

// Reads fixtures/snapshots/invalid/manifest.json with core:encoding/json, which
// is fine for a trusted file. Everything it allocates comes from `arena`.
@(private)
load_manifest :: proc(arena: mem.Allocator) -> (m: Manifest, ok: bool) {
	data, read_ok := read_fixture("invalid/manifest.json")
	defer delete(data)
	if !read_ok {
		return {}, false
	}
	err := json.unmarshal(data, &m, allocator = arena)
	return m, err == nil
}

// The limits a sample is read under: the manifest's where it gives them, the
// defaults otherwise.
@(private)
sample_limits :: proc(sample: Manifest_Sample) -> Limits {
	limits := DEFAULT_LIMITS
	if sample.limits.line_length != 0 {
		limits.line_length = sample.limits.line_length
	}
	if sample.limits.records != 0 {
		limits.records = sample.limits.records
	}
	if sample.limits.stream_size != 0 {
		limits.stream_size = sample.limits.stream_size
	}
	if sample.limits.nesting_depth != 0 {
		limits.nesting_depth = sample.limits.nesting_depth
	}
	return limits
}

@(private)
rule_from_name :: proc(name: string) -> (rule: Rule, found: bool) {
	for candidate in Rule {
		if rule_name(candidate) == name {
			return candidate, true
		}
	}
	return {}, false
}

// The rules of the invalid samples by the cycle that introduces them. Every
// rule of the manifest must be in one group (test_manifest_rules_have_a_group).
@(private)
LINE_RULES := [?]Rule {
	.Empty_Line,
	.Invalid_Utf8,
	.Limit_Exceeded,
	.Truncated,
	.Invalid_Json,
	.Duplicate_Key,
}

// Reads every sample whose rule is in `group` and expects exactly the
// manifest's rule and line.
@(private)
check_manifest_group :: proc(t: ^testing.T, group: []Rule, loc := #caller_location) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
	defer mem.dynamic_arena_destroy(&arena)
	manifest, loaded := load_manifest(mem.dynamic_arena_allocator(&arena))
	if !testing.expect(t, loaded, "cannot read invalid/manifest.json", loc = loc) {
		return
	}
	checked := 0
	for sample in manifest.samples {
		want, known := rule_from_name(sample.rule)
		if !testing.expectf(
			t,
			known,
			"%s: %q is not a rule name",
			sample.file,
			sample.rule,
			loc = loc,
		) {
			continue
		}
		if !slice.contains(group, want) {
			continue
		}
		checked += 1
		rel := strings.concatenate({"invalid/", sample.file})
		defer delete(rel)
		data, read_ok := read_fixture(rel)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", rel, loc = loc) {
			continue
		}
		s, err, accepted := read(data, sample_limits(sample))
		if accepted {
			destroy(&s)
			testing.expectf(
				t,
				false,
				"%s was accepted, want %s at line %d",
				sample.file,
				sample.rule,
				sample.line,
				loc = loc,
			)
			continue
		}
		testing.expectf(
			t,
			err.rule == want && err.line == sample.line,
			"%s: got %d: %s: %s, want %d: %s",
			sample.file,
			err.line,
			rule_name(err.rule),
			err.message,
			sample.line,
			sample.rule,
			loc = loc,
		)
	}
	testing.expectf(t, checked > 0, "no sample of the manifest has one of these rules", loc = loc)
}

@(test)
test_manifest_line_rules :: proc(t: ^testing.T) {
	check_manifest_group(t, LINE_RULES[:])
}

// ---------------------------------------------------------------------------
// Hand-written streams for the line rules.

@(private)
COMPLETE_EMPTY :: `{"type":"complete","nodes":0,"edges":0,"diagnostics":0}`

// A stream of a header and a complete record.
@(private)
MINIMAL :: HEADER + "\n" + COMPLETE_EMPTY + "\n"

// Two packages and an import between them: the edge is the only line that holds
// an array of objects, so its sites are at depth 3.
@(private)
SMALL ::
	HEADER +
	`
{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}
{"type":"node","id":"x","kind":"package","name":"x","external":true}
{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"a/a.go","line":1,"col":8}]}
{"type":"complete","nodes":2,"edges":1,"diagnostics":0}
`

@(private)
expect_error :: proc(
	t: ^testing.T,
	text: string,
	line: int,
	rule: Rule,
	limits := DEFAULT_LIMITS,
	loc := #caller_location,
) {
	s, err, ok := read(transmute([]byte)text, limits)
	if ok {
		destroy(&s)
		testing.expectf(t, false, "accepted, want %d: %s", line, rule_name(rule), loc = loc)
		return
	}
	testing.expectf(
		t,
		err.line == line && err.rule == rule,
		"got %d: %s: %s, want %d: %s",
		err.line,
		rule_name(err.rule),
		err.message,
		line,
		rule_name(rule),
		loc = loc,
	)
}

// expect_error for a stream that is put together from parts at run time.
@(private)
expect_error_in :: proc(
	t: ^testing.T,
	parts: []string,
	line: int,
	rule: Rule,
	limits := DEFAULT_LIMITS,
	loc := #caller_location,
) {
	text := strings.concatenate(parts)
	defer delete(text)
	expect_error(t, text, line, rule, limits, loc)
}

@(test)
test_read_truncated_streams :: proc(t: ^testing.T) {
	// An empty stream ends before line 1.
	expect_error(t, "", 1, .Truncated)
	// A stream that ends without complete is truncated on the line after the last.
	expect_error(t, HEADER + "\n", 2, .Truncated)
	node := `{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}`
	expect_error_in(t, {HEADER, "\n", node, "\n", node, "\n"}, 4, .Truncated)
	// A last line without a line feed is truncated on that line, even when it is complete.
	expect_error(t, HEADER + "\n" + COMPLETE_EMPTY, 2, .Truncated)
	expect_error(t, HEADER, 1, .Truncated)
	expect_error_in(t, {HEADER, "\n", node}, 2, .Truncated)
	// A stream that has all its lines and every line feed is complete.
	s, ok := read_text(t, MINIMAL)
	if ok {
		destroy(&s)
	}
}

@(test)
test_read_empty_lines :: proc(t: ^testing.T) {
	expect_error(t, "\n" + MINIMAL, 1, .Empty_Line)
	expect_error(t, HEADER + "\n\n" + COMPLETE_EMPTY + "\n", 2, .Empty_Line)
	// An empty line at the end is a line, not a lack of one.
	expect_error(t, MINIMAL + "\n", 3, .Empty_Line)
}

@(test)
test_read_limits_are_exact :: proc(t: ^testing.T) {
	size := len(MINIMAL)
	header_len := len(HEADER)
	// The size counts the line feeds: the stream fits when its size equals the limit.
	if s, ok := read_text(
		t,
		MINIMAL,
		Limits{DEFAULT_LIMITS.line_length, DEFAULT_LIMITS.records, size, 8},
	); ok {
		destroy(&s)
	}
	expect_error(
		t,
		MINIMAL,
		2,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, DEFAULT_LIMITS.records, size - 1, 8},
	)
	expect_error(
		t,
		MINIMAL,
		1,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, DEFAULT_LIMITS.records, header_len, 8},
	)
	expect_error(
		t,
		MINIMAL,
		2,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, DEFAULT_LIMITS.records, header_len + 1, 8},
	)
	// The record count is the number of lines.
	if s, ok := read_text(
		t,
		MINIMAL,
		Limits{DEFAULT_LIMITS.line_length, 2, DEFAULT_LIMITS.stream_size, 8},
	); ok {
		destroy(&s)
	}
	expect_error(
		t,
		MINIMAL,
		2,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, 1, DEFAULT_LIMITS.stream_size, 8},
	)
	// The line length does not count the line feed.
	if s, ok := read_text(
		t,
		MINIMAL,
		Limits{header_len, DEFAULT_LIMITS.records, DEFAULT_LIMITS.stream_size, 8},
	); ok {
		destroy(&s)
	}
	expect_error(
		t,
		MINIMAL,
		1,
		.Limit_Exceeded,
		Limits{header_len - 1, DEFAULT_LIMITS.records, DEFAULT_LIMITS.stream_size, 8},
	)
	// A long last line without a line feed: the limit is found before the missing line feed.
	expect_error(
		t,
		MINIMAL + "  ",
		3,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, DEFAULT_LIMITS.records, size + 1, 8},
	)
}

@(test)
test_read_checks_the_nesting_depth :: proc(t: ^testing.T) {
	// The record is depth 1; the sites of an edge are at depth 3.
	if s, ok := read_text(
		t,
		SMALL,
		Limits{DEFAULT_LIMITS.line_length, 100, DEFAULT_LIMITS.stream_size, 3},
	); ok {
		destroy(&s)
	}
	expect_error(
		t,
		SMALL,
		4,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, 100, DEFAULT_LIMITS.stream_size, 2},
	)
	// Depth comes before the parse: a line that is both too deep and not JSON is too deep.
	expect_error(
		t,
		HEADER + "\n" + `{,"a":[[[[1]]]]}` + "\n",
		2,
		.Limit_Exceeded,
		Limits{DEFAULT_LIMITS.line_length, 100, DEFAULT_LIMITS.stream_size, 3},
	)
	// Brackets inside strings do not count.
	text :=
		HEADER +
		"\n" +
		`{"type":"diagnostic","severity":"error","message":"[[[[[[[[[[[{{{{{{{{{{"}` +
		"\n"
	expect_error(
		t,
		text,
		3,
		.Truncated,
		Limits{DEFAULT_LIMITS.line_length, 100, DEFAULT_LIMITS.stream_size, 3},
	)
}

@(test)
test_read_checks_utf8_before_parsing :: proc(t: ^testing.T) {
	// A byte that cannot start a sequence, an overlong sequence, a cut sequence, and an encoded surrogate.
	for bad in ([]string{"\xff", "\xc0\xaf", "\xe3\x81", "\xed\xa0\x80", "\x80"}) {
		// The line is not JSON either; the encoding is reported first.
		expect_error_in(t, {HEADER, "\n{,", bad, "}\n"}, 2, .Invalid_Utf8)
		expect_error_in(t, {bad, HEADER, "\n"}, 1, .Invalid_Utf8)
	}
	// Valid UTF-8 of one to four bytes is fine.
	text := `{"type":"diagnostic","severity":"error","message":"` + "aé日\U0001D11E" + `"}`
	expect_error_in(t, {HEADER, "\n", text, "\n"}, 3, .Truncated)
}

@(test)
test_read_takes_a_cr_as_whitespace :: proc(t: ^testing.T) {
	crlf, _ := strings.replace_all(SMALL, "\n", "\r\n")
	defer delete(crlf)
	if s, ok := read_text(t, crlf); ok {
		testing.expect_value(t, len(s.nodes), 2)
		testing.expect_value(t, len(s.edges), 1)
		destroy(&s)
	}
}

@(test)
test_read_rejects_a_raw_nul :: proc(t: ^testing.T) {
	expect_error(t, HEADER + "\n" + "{\"type\":\"node\",\"id\":\"a\x00\"}\n", 2, .Invalid_Json)
	expect_error(t, HEADER + "\n" + "\x00" + COMPLETE_EMPTY + "\n", 2, .Invalid_Json)
}

// ---------------------------------------------------------------------------
// Record rules.

@(private)
RECORD_RULES := [?]Rule {
	.Missing_Header,
	.Unsupported_Version,
	.Record_Order,
	.Unknown_Record_Type,
	.Unknown_Key,
	.Missing_Key,
	.Forbidden_Key,
	.Wrong_Type,
}

@(test)
test_manifest_record_rules :: proc(t: ^testing.T) {
	check_manifest_group(t, RECORD_RULES[:])
}

// A record and the rule that it breaks.
@(private)
Line_Case :: struct {
	line: string,
	rule: Rule,
}

// Reads each record as line 2 of a stream that starts with a valid header, and
// expects the rule on line 2.
@(private)
expect_record_rules :: proc(t: ^testing.T, cases: []Line_Case, loc := #caller_location) {
	for c in cases {
		text := strings.concatenate({HEADER, "\n", c.line, "\n"})
		defer delete(text)
		s, err, ok := read(transmute([]byte)text)
		if ok {
			destroy(&s)
			testing.expectf(
				t,
				false,
				"%s was accepted, want %s",
				c.line,
				rule_name(c.rule),
				loc = loc,
			)
			continue
		}
		testing.expectf(
			t,
			err.line == 2 && err.rule == c.rule,
			"%s: got %d: %s: %s, want 2: %s",
			c.line,
			err.line,
			rule_name(err.rule),
			err.message,
			rule_name(c.rule),
			loc = loc,
		)
		testing.expectf(t, err.message != "", "%s: the error has no message", c.line, loc = loc)
	}
}

// Reads each header as line 1 and expects the rule on line 1.
@(private)
expect_header_rules :: proc(t: ^testing.T, cases: []Line_Case, loc := #caller_location) {
	for c in cases {
		text := strings.concatenate({c.line, "\n"})
		defer delete(text)
		s, err, ok := read(transmute([]byte)text)
		if ok {
			destroy(&s)
			testing.expectf(
				t,
				false,
				"%s was accepted, want %s",
				c.line,
				rule_name(c.rule),
				loc = loc,
			)
			continue
		}
		testing.expectf(
			t,
			err.line == 1 && err.rule == c.rule,
			"%s: got %d: %s: %s, want 1: %s",
			c.line,
			err.line,
			rule_name(err.rule),
			err.message,
			rule_name(c.rule),
			loc = loc,
		)
		testing.expectf(t, err.message != "", "%s: the error has no message", c.line, loc = loc)
	}
}

@(test)
test_read_first_line_must_be_a_header :: proc(t: ^testing.T) {
	expect_header_rules(
		t,
		[]Line_Case {
			{`{}`, .Missing_Header},
			{`{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}`, .Missing_Header},
			{COMPLETE_EMPTY, .Missing_Header},
			// A type of any other JSON type, or of another spelling, is no header.
			{`{"type":5}`, .Missing_Header},
			{`{"type":null}`, .Missing_Header},
			{`{"type":true}`, .Missing_Header},
			{`{"type":["header"]}`, .Missing_Header},
			{`{"type":{"header":1}}`, .Missing_Header},
			{`{"type":"Header"}`, .Missing_Header},
			{`{"type":""}`, .Missing_Header},
			{`{"type":"comment"}`, .Missing_Header},
		},
	)
}

@(test)
test_read_unknown_record_types :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			{`{"type":"comment","text":"x"}`, .Unknown_Record_Type},
			{`{"severity":"warning","message":"no type"}`, .Unknown_Record_Type},
			{`{}`, .Unknown_Record_Type},
			{`{"type":""}`, .Unknown_Record_Type},
			{`{"type":"Node"}`, .Unknown_Record_Type},
			{`{"type":"nodes"}`, .Unknown_Record_Type},
			// A type that is not a string is not one of the five.
			{`{"type":5}`, .Unknown_Record_Type},
			{`{"type":null}`, .Unknown_Record_Type},
			{`{"type":true}`, .Unknown_Record_Type},
			{`{"type":["node"]}`, .Unknown_Record_Type},
			{`{"type":{"node":1}}`, .Unknown_Record_Type},
		},
	)
}

@(private)
NODE_A :: `{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}`
@(private)
NODE_X :: `{"type":"node","id":"x","kind":"package","name":"x","external":true}`
@(private)
NODE_F :: `{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"a/f.go","line":3,"col":6}}`
@(private)
EDGE_AX :: `{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"a/f.go","line":1,"col":8}]}`
@(private)
DIAGNOSTIC :: `{"type":"diagnostic","severity":"warning","message":"file excluded","loc":{"file":"a/g.go"}}`

@(test)
test_read_record_order :: proc(t: ^testing.T) {
	// The line is the one that is out of order.
	Case :: struct {
		lines: []string,
		line:  int,
	}
	cases := []Case {
		{{HEADER, HEADER}, 2},
		{{HEADER, NODE_A, HEADER}, 3},
		{{HEADER, NODE_A, NODE_X, EDGE_AX, DIAGNOSTIC, HEADER}, 6},
		// Sections come in the order node, edge, diagnostic, complete.
		{{HEADER, NODE_A, NODE_X, EDGE_AX, NODE_F}, 5},
		{{HEADER, NODE_A, NODE_X, DIAGNOSTIC, NODE_F}, 5},
		{{HEADER, NODE_A, NODE_X, DIAGNOSTIC, EDGE_AX}, 5},
		{{HEADER, COMPLETE_EMPTY, NODE_A}, 3},
		// Nothing follows complete.
		{{HEADER, COMPLETE_EMPTY, COMPLETE_EMPTY}, 3},
		{{HEADER, COMPLETE_EMPTY, HEADER}, 3},
		{{HEADER, COMPLETE_EMPTY, EDGE_AX}, 3},
		{{HEADER, COMPLETE_EMPTY, DIAGNOSTIC}, 3},
	}
	for c in cases {
		parts := make([dynamic]string)
		defer delete(parts)
		for line in c.lines {
			append(&parts, line, "\n")
		}
		expect_error_in(t, parts[:], c.line, .Record_Order)
	}
}

@(test)
test_read_header_rules :: proc(t: ^testing.T) {
	expect_header_rules(
		t,
		[]Line_Case {
			// schema_version is checked before anything else of the header.
			{`{"type":"header","analyzer":{"name":"a","version":"1"},"context":{}}`, .Missing_Key},
			{
				`{"type":"header","schema_version":1,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Unsupported_Version,
			},
			{
				`{"type":"header","schema_version":2,"bogus":1,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Unsupported_Version,
			},
			{`{"type":"header","schema_version":1}`, .Unsupported_Version},
			{`{"type":"header","schema_version":2,"analyzer":5}`, .Unsupported_Version},
			{
				`{"type":"header","schema_version":"0","analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":null,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":true,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":[0],"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Wrong_Type,
			},
			// Then the keys.
			{
				`{"type":"header","schema_version":0,"bogus":1,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Unknown_Key,
			},
			{`{"type":"header","schema_version":0,"context":{}}`, .Missing_Key},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"}}`,
				.Missing_Key,
			},
			{`{"type":"header","schema_version":0,"analyzer":"a","context":{}}`, .Wrong_Type},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":[]}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":null}`,
				.Wrong_Type,
			},
			{`{"type":"header","schema_version":0,"analyzer":{},"context":{}}`, .Missing_Key},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a"},"context":{}}`,
				.Missing_Key,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"version":"1"},"context":{}}`,
				.Missing_Key,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":5,"version":"1"},"context":{}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":null},"context":{}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1","build":"x"},"context":{}}`,
				.Unknown_Key,
			},
			// A context value is a string, a boolean, or an array of strings.
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"mode":1}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"a":null}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"a":{}}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"a":[1]}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"a":["x",2]}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"a":[["x"]]}}`,
				.Wrong_Type,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"a":1.5}}`,
				.Wrong_Type,
			},
		},
	)
	// Every allowed type of context value is accepted, and no key of context is an unknown key.
	text :=
		`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"s":"x","t":true,"f":false,"e":[],"l":["a","b"],"empty":"","type":"x","analyzer":"y","schema_version":"z","bogus":["q"]}}` +
		"\n" +
		COMPLETE_EMPTY +
		"\n"
	if s, ok := read_text(t, text); ok {
		testing.expect_value(t, len(s.header.context_entries), 10)
		destroy(&s)
	}
}

@(test)
test_read_node_keys :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			{
				`{"type":"node","id":"a","kind":"package","name":"a","dir":"a","color":"red"}`,
				.Unknown_Key,
			},
			// Required keys.
			{`{"type":"node","kind":"package","name":"a","dir":"a"}`, .Missing_Key},
			{`{"type":"node","id":"a","name":"a","dir":"a"}`, .Missing_Key},
			{`{"type":"node","id":"a","kind":"package","dir":"a"}`, .Missing_Key},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","loc":{"file":"f.go","line":1,"col":1}}`,
				.Missing_Key,
			},
			{`{"type":"node","id":"a","kind":"function","name":"F","parent":"p"}`, .Missing_Key},
			{`{"type":"node","id":"a","kind":"package","name":"a"}`, .Missing_Key},
			// Keys that must be absent.
			{
				`{"type":"node","id":"a","kind":"package","name":"a","dir":"a","parent":"p"}`,
				.Forbidden_Key,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"a","external":true,"dir":"a"}`,
				.Forbidden_Key,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","dir":"a","loc":{"file":"f.go","line":1,"col":1}}`,
				.Forbidden_Key,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"a","dir":"a","loc":{"file":"f.go","line":1,"col":1}}`,
				.Forbidden_Key,
			},
			{
				`{"type":"node","id":"x","kind":"package","name":"x","external":true,"loc":{"file":"x/x.go","line":1,"col":1}}`,
				.Forbidden_Key,
			},
			{
				`{"type":"node","id":"x#T","kind":"type","name":"T","parent":"x","external":true,"loc":{"file":"x/x.go","line":1,"col":1}}`,
				.Forbidden_Key,
			},
			// Types.
			{`{"type":"node","id":5,"kind":"package","name":"a","dir":"a"}`, .Wrong_Type},
			{`{"type":"node","id":"a","kind":5,"name":"a","dir":"a"}`, .Wrong_Type},
			{`{"type":"node","id":"a","kind":"package","name":true,"dir":"a"}`, .Wrong_Type},
			{`{"type":"node","id":"a","kind":"package","name":"a","dir":5}`, .Wrong_Type},
			{`{"type":"node","id":"a","kind":"package","name":"a","dir":null}`, .Wrong_Type},
			{
				`{"type":"node","id":"a","kind":"package","name":"a","external":"yes","dir":"a"}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"a","external":1,"dir":"a"}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"a","external":null,"dir":"a"}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":5,"loc":{"file":"f.go","line":1,"col":1}}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":null,"loc":{"file":"f.go","line":1,"col":1}}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":"f.go"}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":null}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":[1]}`,
				.Wrong_Type,
			},
			// The location.
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{}}`,
				.Missing_Key,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"line":1,"col":1}}`,
				.Missing_Key,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"file":"f.go","col":1}}`,
				.Missing_Key,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"file":"f.go","line":1}}`,
				.Missing_Key,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"file":"f.go","line":1,"col":1,"end":2}}`,
				.Unknown_Key,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"file":5,"line":1,"col":1}}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"file":"f.go","line":"1","col":1}}`,
				.Wrong_Type,
			},
			{
				`{"type":"node","id":"a","kind":"function","name":"F","parent":"p","loc":{"file":"f.go","line":1,"col":null}}`,
				.Wrong_Type,
			},
		},
	)
}

@(test)
test_read_edge_keys :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}],"weight":1}`,
				.Unknown_Key,
			},
			// Required keys.
			{
				`{"type":"edge","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established"}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Missing_Key,
			},
			// The target of an unresolved edge is forbidden.
			{
				`{"type":"edge","kind":"calls","source":"a","target":"x","certainty":"unresolved","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Forbidden_Key,
			},
			// Types.
			{
				`{"type":"edge","kind":5,"source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":5,"target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":5,"certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":null,"certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":true,"sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":"f.go"}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":{}}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":null}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[5]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[null]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[[{"file":"f.go","line":1,"col":1}]]}`,
				.Wrong_Type,
			},
			// The sites.
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1,"offset":1}]}`,
				.Unknown_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"line":1,"col":1}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","col":1}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{}]}`,
				.Missing_Key,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":"1","col":1}]}`,
				.Wrong_Type,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":null,"line":1,"col":1}]}`,
				.Wrong_Type,
			},
		},
	)
}

@(test)
test_read_diagnostic_and_complete_keys :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			{`{"type":"diagnostic","severity":"error","message":"m","extra":1}`, .Unknown_Key},
			{`{"type":"diagnostic","message":"m"}`, .Missing_Key},
			{`{"type":"diagnostic","severity":"error"}`, .Missing_Key},
			{`{"type":"diagnostic","severity":5,"message":"m"}`, .Wrong_Type},
			{`{"type":"diagnostic","severity":"error","message":5}`, .Wrong_Type},
			{`{"type":"diagnostic","severity":"error","message":"m","loc":null}`, .Wrong_Type},
			{`{"type":"diagnostic","severity":"error","message":"m","loc":"f.go"}`, .Wrong_Type},
			{`{"type":"diagnostic","severity":"error","message":"m","loc":[]}`, .Wrong_Type},
			// A location of a diagnostic: the file, then a line, then a column that needs the line.
			{`{"type":"diagnostic","severity":"error","message":"m","loc":{}}`, .Missing_Key},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"line":1}}`,
				.Missing_Key,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","col":3}}`,
				.Missing_Key,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":1,"end":2}}`,
				.Unknown_Key,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":"3"}}`,
				.Wrong_Type,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":3,"col":null}}`,
				.Wrong_Type,
			},
			// complete
			{`{"type":"complete","nodes":0,"edges":0,"diagnostics":0,"extra":0}`, .Unknown_Key},
			{`{"type":"complete","edges":0,"diagnostics":0}`, .Missing_Key},
			{`{"type":"complete","nodes":0,"diagnostics":0}`, .Missing_Key},
			{`{"type":"complete","nodes":0,"edges":0}`, .Missing_Key},
			{`{"type":"complete"}`, .Missing_Key},
			{`{"type":"complete","nodes":"0","edges":0,"diagnostics":0}`, .Wrong_Type},
			{`{"type":"complete","nodes":0,"edges":null,"diagnostics":0}`, .Wrong_Type},
			{`{"type":"complete","nodes":0,"edges":0,"diagnostics":[0]}`, .Wrong_Type},
		},
	)
	// A diagnostic may omit the location, the line, and the column.
	text :=
		HEADER +
		"\n" +
		`{"type":"diagnostic","severity":"error","message":"m"}` +
		"\n" +
		`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go"}}` +
		"\n" +
		`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":1}}` +
		"\n" +
		`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":1,"col":2}}` +
		"\n" +
		`{"type":"complete","nodes":0,"edges":0,"diagnostics":4}` +
		"\n"
	if s, ok := read_text(t, text); ok {
		testing.expect_value(t, len(s.diagnostics), 4)
		destroy(&s)
	}
}

// ---------------------------------------------------------------------------
// Value rules.

@(private)
VALUE_RULES := [?]Rule{.Invalid_String, .Invalid_Integer, .Invalid_Value, .Invalid_Path}

@(test)
test_manifest_value_rules :: proc(t: ^testing.T) {
	check_manifest_group(t, VALUE_RULES[:])
}

// A function of the package "a", with `loc` as its location.
@(private)
function_with_loc :: proc(loc: string) -> string {
	return strings.concatenate(
		{`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":`, loc, `}`},
	)
}

@(test)
test_read_invalid_strings :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			// Empty where a string must not be empty.
			{`{"type":"node","id":"","kind":"package","name":"a","dir":"a"}`, .Invalid_String},
			{`{"type":"node","id":"a","kind":"package","name":"","dir":"a"}`, .Invalid_String},
			{`{"type":"diagnostic","severity":"error","message":""}`, .Invalid_String},
			// U+0000, and a surrogate that is not half of a pair, after unescaping.
			{
				`{"type":"node","id":"a\u0000b","kind":"package","name":"a","dir":"a"}`,
				.Invalid_String,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"a\ud800","dir":"a"}`,
				.Invalid_String,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"\udc00","dir":"a"}`,
				.Invalid_String,
			},
			{
				`{"type":"node","id":"a","kind":"pack\u0000age","name":"a","dir":"a"}`,
				.Invalid_String,
			},
			{
				`{"type":"node","id":"a","kind":"package","name":"a","dir":"a\u0000"}`,
				.Invalid_String,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"\ud800","loc":{"file":"f.go","line":1,"col":1}}`,
				.Invalid_String,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f\u0000.go","line":1,"col":1}}`,
				.Invalid_String,
			},
			{
				`{"type":"edge","kind":"imports","source":"a\u0000","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_String,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"\ud800","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_String,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"\ud800.go","line":1,"col":1}]}`,
				.Invalid_String,
			},
			{`{"type":"diagnostic","severity":"error","message":"a\u0000b"}`, .Invalid_String},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"a\ud800b"}}`,
				.Invalid_String,
			},
			{`{"type":"diagnostic","severity":"er\u0000ror","message":"m"}`, .Invalid_String},
		},
	)
	expect_header_rules(
		t,
		[]Line_Case {
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"","version":"1"},"context":{}}`,
				.Invalid_String,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":""},"context":{}}`,
				.Invalid_String,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a\u0000","version":"1"},"context":{}}`,
				.Invalid_String,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"\ud800"},"context":{}}`,
				.Invalid_String,
			},
			// The keys and the values of context are strings too.
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"k\u0000":"v"}}`,
				.Invalid_String,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"\ud800":true}}`,
				.Invalid_String,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"k":"v\u0000"}}`,
				.Invalid_String,
			},
			{
				`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"k":["ok","\udc00"]}}`,
				.Invalid_String,
			},
		},
	)
	// Empty keys and empty values of context are fine.
	text :=
		`{"type":"header","schema_version":0,"analyzer":{"name":"a","version":"1"},"context":{"":"","k":[""]}}` +
		"\n" +
		COMPLETE_EMPTY +
		"\n"
	if s, ok := read_text(t, text); ok {
		testing.expect_value(t, len(s.header.context_entries), 2)
		destroy(&s)
	}
}

@(test)
test_read_invalid_integers :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			// line and col are at least 1.
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":0,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":1,"col":0}}`,
				.Invalid_Integer,
			},
			// Negative, over 2^31 - 1, over 64 bits (no wrap-around), with a fraction, with an exponent.
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":-1,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":2147483648,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":1,"col":4294967297}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":99999999999999999999999,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":18446744073709551617,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":1.5,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":3.0,"col":1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":1,"col":6e0}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"f.go","line":1,"col":1E1}}`,
				.Invalid_Integer,
			},
			// Sites and the locations of diagnostics.
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":0,"col":1}]}`,
				.Invalid_Integer,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":-5}]}`,
				.Invalid_Integer,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":0}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":-1}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":1,"col":0}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"f.go","line":1,"col":1.5}}`,
				.Invalid_Integer,
			},
			// The counts of complete are at least 0.
			{`{"type":"complete","nodes":-1,"edges":0,"diagnostics":0}`, .Invalid_Integer},
			{`{"type":"complete","nodes":0,"edges":1.5,"diagnostics":0}`, .Invalid_Integer},
			{`{"type":"complete","nodes":0,"edges":0,"diagnostics":2147483648}`, .Invalid_Integer},
			{`{"type":"complete","nodes":0,"edges":0,"diagnostics":1e0}`, .Invalid_Integer},
		},
	)
	// The version is an integer before it is a version.
	expect_header_rules(
		t,
		[]Line_Case {
			{
				`{"type":"header","schema_version":-1,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"header","schema_version":0.0,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"header","schema_version":0e0,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"header","schema_version":2147483648,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"header","schema_version":99999999999999999999999,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Invalid_Integer,
			},
			{
				`{"type":"header","schema_version":1,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Unsupported_Version,
			},
			{
				`{"type":"header","schema_version":2147483647,"analyzer":{"name":"a","version":"1"},"context":{}}`,
				.Unsupported_Version,
			},
		},
	)
	// The largest integer is fine.
	loc := function_with_loc(`{"file":"f.go","line":2147483647,"col":2147483647}`)
	defer delete(loc)
	text := strings.concatenate(
		{
			HEADER,
			"\n",
			NODE_A,
			"\n",
			loc,
			"\n",
			`{"type":"complete","nodes":2,"edges":0,"diagnostics":0}`,
			"\n",
		},
	)
	defer delete(text)
	if s, ok := read_text(t, text); ok {
		destroy(&s)
	}
}

@(test)
test_read_invalid_values :: proc(t: ^testing.T) {
	expect_record_rules(
		t,
		[]Line_Case {
			// Node kinds.
			{`{"type":"node","id":"a","kind":"","name":"a","dir":"a"}`, .Invalid_Value},
			{`{"type":"node","id":"a","kind":"struct","name":"a","dir":"a"}`, .Invalid_Value},
			{`{"type":"node","id":"a","kind":"Package","name":"a","dir":"a"}`, .Invalid_Value},
			{`{"type":"node","id":"a","kind":"file","name":"a","dir":"a"}`, .Invalid_Value},
			// external is true or absent.
			{
				`{"type":"node","id":"a","kind":"package","name":"a","external":false,"dir":"a"}`,
				.Invalid_Value,
			},
			// Edge kinds, certainty, and sites.
			{
				`{"type":"edge","kind":"","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"uses","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"Calls","source":"a","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"calls","source":"a","target":"x","certainty":"","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"calls","source":"a","target":"x","certainty":"inferred","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"calls","source":"a","certainty":"inferred","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"calls","source":"a","target":"x","certainty":"Established","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","certainty":"unresolved","sites":[{"file":"f.go","line":1,"col":1}]}`,
				.Invalid_Value,
			},
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[]}`,
				.Invalid_Value,
			},
			// Severity.
			{`{"type":"diagnostic","severity":"","message":"m"}`, .Invalid_Value},
			{`{"type":"diagnostic","severity":"info","message":"m"}`, .Invalid_Value},
			{`{"type":"diagnostic","severity":"Error","message":"m"}`, .Invalid_Value},
		},
	)
}

@(test)
test_read_invalid_paths :: proc(t: ^testing.T) {
	bad_paths := []string {
		"",
		"/",
		"/a",
		"/a/f.go",
		"a/",
		"a//b",
		"//a",
		"./a",
		"a/./b",
		"a/.",
		".",
		"../a",
		"a/..",
		"..",
		"a/../b",
		"./",
		"a/b/",
	}
	for path in bad_paths {
		dir := strings.concatenate(
			{`{"type":"node","id":"a","kind":"package","name":"a","dir":"`, path, `"}`},
		)
		defer delete(dir)
		// "." is the root directory, which is a valid dir but not a valid file.
		if path != "." {
			expect_record_rules(t, []Line_Case{{dir, .Invalid_Path}})
		}
		loc := strings.concatenate({`{"file":"`, path, `","line":1,"col":1}`})
		defer delete(loc)
		node := function_with_loc(loc)
		defer delete(node)
		expect_record_rules(t, []Line_Case{{node, .Invalid_Path}})
		site := strings.concatenate(
			{
				`{"type":"edge","kind":"imports","source":"a","target":"x","certainty":"established","sites":[`,
				loc,
				`]}`,
			},
		)
		defer delete(site)
		expect_record_rules(t, []Line_Case{{site, .Invalid_Path}})
		diagnostic := strings.concatenate(
			{`{"type":"diagnostic","severity":"error","message":"m","loc":{"file":"`, path, `"}}`},
		)
		defer delete(diagnostic)
		expect_record_rules(t, []Line_Case{{diagnostic, .Invalid_Path}})
	}
}

@(test)
test_read_accepts_paths_and_the_root_dir :: proc(t: ^testing.T) {
	good_paths := []string {
		"a",
		"a/b",
		".a",
		"..a",
		"a..b",
		"a.",
		"a b",
		"日本/語.go",
		"...",
		"a/.../b",
		"a/.b/c..",
	}
	for path in good_paths {
		text := strings.concatenate(
			{
				HEADER,
				"\n",
				`{"type":"node","id":"a","kind":"package","name":"a","dir":"`,
				path,
				`"}`,
				"\n",
				`{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"`,
				path,
				`","line":1,"col":1}}`,
				"\n",
				`{"type":"complete","nodes":2,"edges":0,"diagnostics":0}`,
				"\n",
			},
		)
		defer delete(text)
		if s, ok := read_text(t, text); ok {
			destroy(&s)
		}
	}
	// The root directory is ".".
	text := strings.concatenate(
		{
			HEADER,
			"\n",
			`{"type":"node","id":"a","kind":"package","name":"a","dir":"."}`,
			"\n",
			`{"type":"complete","nodes":1,"edges":0,"diagnostics":0}`,
			"\n",
		},
	)
	defer delete(text)
	if s, ok := read_text(t, text); ok {
		testing.expect_value(t, s.nodes[0].dir, ".")
		destroy(&s)
	}
}

// ---------------------------------------------------------------------------
// Reference rules.

@(private)
REFERENCE_RULES := [?]Rule {
	.Duplicate_Node,
	.Duplicate_Edge,
	.Duplicate_Site,
	.Unknown_Reference,
	.Reference_Kind,
	.External_Mismatch,
	.Count_Mismatch,
}

@(test)
test_manifest_reference_rules :: proc(t: ^testing.T) {
	check_manifest_group(t, REFERENCE_RULES[:])
}

// Builders of the records of the hand-written streams below. Their strings
// come from the temporary allocator, which the test runner frees.
@(private)
cat :: proc(parts: ..string) -> string {
	return strings.concatenate(parts, context.temp_allocator)
}

@(private)
pkg :: proc(id: string) -> string {
	return cat(
		`{"type":"node","id":"`,
		id,
		`","kind":"package","name":"`,
		id,
		`","dir":"`,
		id,
		`"}`,
	)
}

@(private)
ext_pkg :: proc(id: string) -> string {
	return cat(
		`{"type":"node","id":"`,
		id,
		`","kind":"package","name":"`,
		id,
		`","external":true}`,
	)
}

// A declaration of kind `kind` in `parent`.
@(private)
decl :: proc(id, kind, parent: string) -> string {
	return cat(
		`{"type":"node","id":"`,
		id,
		`","kind":"`,
		kind,
		`","name":"`,
		id,
		`","parent":"`,
		parent,
		`","loc":{"file":"f.go","line":1,"col":1}}`,
	)
}

@(private)
ext_decl :: proc(id, kind, parent: string) -> string {
	return cat(
		`{"type":"node","id":"`,
		id,
		`","kind":"`,
		kind,
		`","name":"`,
		id,
		`","parent":"`,
		parent,
		`","external":true}`,
	)
}

@(private)
imports_edge :: proc(source, target: string) -> string {
	return cat(
		`{"type":"edge","kind":"imports","source":"`,
		source,
		`","target":"`,
		target,
		`","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
	)
}

// A calls edge; an empty target makes it an unresolved one.
@(private)
calls_edge :: proc(source, target: string) -> string {
	if target == "" {
		return cat(
			`{"type":"edge","kind":"calls","source":"`,
			source,
			`","certainty":"unresolved","sites":[{"file":"f.go","line":1,"col":1}]}`,
		)
	}
	return cat(
		`{"type":"edge","kind":"calls","source":"`,
		source,
		`","target":"`,
		target,
		`","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
	)
}

@(private)
complete_line :: proc(nodes, edges, diagnostics: int) -> string {
	return fmt.tprintf(
		`{{"type":"complete","nodes":%d,"edges":%d,"diagnostics":%d}}`,
		nodes,
		edges,
		diagnostics,
	)
}

// A stream of a valid header and `lines`, with a line feed after each.
@(private)
stream :: proc(lines: ..string) -> string {
	parts := make([dynamic]string, context.temp_allocator)
	append(&parts, HEADER, "\n")
	for line in lines {
		append(&parts, line, "\n")
	}
	return strings.concatenate(parts[:], context.temp_allocator)
}

@(private)
expect_stream_error :: proc(
	t: ^testing.T,
	text: string,
	line: int,
	rule: Rule,
	loc := #caller_location,
) {
	expect_error(t, text, line, rule, loc = loc)
}

@(test)
test_read_duplicate_nodes :: proc(t: ^testing.T) {
	// The smallest line that repeats an earlier ID.
	expect_stream_error(
		t,
		stream(
			pkg("a"),
			decl("a#F", "function", "a"),
			decl("a#F", "function", "a"),
			complete_line(3, 0, 0),
		),
		4,
		.Duplicate_Node,
	)
	expect_stream_error(
		t,
		stream(
			pkg("a"),
			pkg("b"),
			decl("a#F", "function", "a"),
			pkg("b"),
			pkg("a"),
			complete_line(5, 0, 0),
		),
		5,
		.Duplicate_Node,
	)
	// The repeat that is sorted first is not the one that comes first.
	expect_stream_error(
		t,
		stream(pkg("z"), pkg("z"), pkg("b"), pkg("b"), complete_line(4, 0, 0)),
		3,
		.Duplicate_Node,
	)
	// Three copies: the second.
	expect_stream_error(
		t,
		stream(pkg("a"), pkg("a"), pkg("a"), complete_line(3, 0, 0)),
		3,
		.Duplicate_Node,
	)
	// A duplicate with a different kind is still a duplicate.
	expect_stream_error(
		t,
		stream(pkg("a"), decl("a", "function", "a"), complete_line(2, 0, 0)),
		3,
		.Duplicate_Node,
	)
	// IDs are compared bytewise: case matters.
	if s, ok := read_text(t, stream(pkg("a"), pkg("A"), complete_line(2, 0, 0))); ok {
		destroy(&s)
	}
}

@(test)
test_read_parents :: proc(t: ^testing.T) {
	// A parent that comes after its child is fine.
	if s, ok := read_text(
		t,
		stream(
			decl("a#T.M", "method", "a#T"),
			decl("a#T", "type", "a"),
			pkg("a"),
			complete_line(3, 0, 0),
		),
	); ok {
		a, tt, m := node_index(&s, "a"), node_index(&s, "a#T"), node_index(&s, "a#T.M")
		testing.expect_value(t, int(s.nodes[tt].parent), a)
		testing.expect_value(t, int(s.nodes[m].parent), tt)
		destroy(&s)
	}
	// An external declaration under an external package is fine, and so is a method under an interface.
	if s, ok := read_text(
		t,
		stream(
			ext_pkg("x"),
			ext_decl("x#T", "type", "x"),
			ext_decl("x#T.M", "method", "x#T"),
			pkg("a"),
			decl("a#I", "interface", "a"),
			decl("a#I.M", "method", "a#I"),
			complete_line(6, 0, 0),
		),
	); ok {
		destroy(&s)
	}
	// A parent that names no node, including the empty ID.
	expect_stream_error(
		t,
		stream(pkg("a"), decl("a#F", "function", "b"), complete_line(2, 0, 0)),
		3,
		.Unknown_Reference,
	)
	expect_stream_error(
		t,
		stream(pkg("a"), decl("a#F", "function", ""), complete_line(2, 0, 0)),
		3,
		.Unknown_Reference,
	)
	// The kind of the parent: types, interfaces, and functions belong to packages; methods to types and interfaces.
	for child in ([]string{"type", "interface", "function"}) {
		for parent_kind in ([]string{"type", "interface", "function", "method"}) {
			parent_decl := decl("a#P", parent_kind, "a")
			if parent_kind == "method" {
				parent_decl = decl("a#P", parent_kind, "a#Q")
			}
			expect_stream_error(
				t,
				stream(
					pkg("a"),
					decl("a#Q", "type", "a"),
					parent_decl,
					decl("a#C", child, "a#P"),
					complete_line(4, 0, 0),
				),
				5,
				.Reference_Kind,
			)
		}
	}
	for parent_kind in ([]string{"package", "function", "method"}) {
		parent_decl := decl("a#P", parent_kind, "a")
		parent_id := "a#P"
		if parent_kind == "package" {
			parent_id = "b"
			parent_decl = pkg("b")
		}
		if parent_kind == "method" {
			parent_decl = decl("a#P", "method", "a#Q")
		}
		expect_stream_error(
			t,
			stream(
				pkg("a"),
				decl("a#Q", "type", "a"),
				parent_decl,
				decl("a#C", "method", parent_id),
				complete_line(4, 0, 0),
			),
			5,
			.Reference_Kind,
		)
	}
	// A node cannot be its own parent.
	expect_stream_error(
		t,
		stream(pkg("a"), decl("a#F", "function", "a#F"), complete_line(2, 0, 0)),
		3,
		.Reference_Kind,
	)
	// Declarations and their parents are both external or both not.
	expect_stream_error(
		t,
		stream(pkg("a"), ext_decl("a#T", "type", "a"), complete_line(2, 0, 0)),
		3,
		.External_Mismatch,
	)
	expect_stream_error(
		t,
		stream(ext_pkg("x"), decl("x#T", "type", "x"), complete_line(2, 0, 0)),
		3,
		.External_Mismatch,
	)
	// Several problems: the smallest line first, whatever the order of the IDs.
	expect_stream_error(
		t,
		stream(
			pkg("a"),
			decl("z#F", "function", "missing"),
			decl("b#F", "function", "missing"),
			complete_line(3, 0, 0),
		),
		3,
		.Unknown_Reference,
	)
	expect_stream_error(
		t,
		stream(
			pkg("a"),
			decl("z#F", "function", "a#G"),
			decl("a#G", "function", "a"),
			decl("b#F", "function", "missing"),
			complete_line(4, 0, 0),
		),
		3,
		.Reference_Kind,
	)
}

@(test)
test_read_edge_references :: proc(t: ^testing.T) {
	nodes := []string {
		pkg("a"),
		decl("a#F", "function", "a"),
		decl("a#T", "type", "a"),
		decl("a#I", "interface", "a"),
		decl("a#T.M", "method", "a#T"),
		ext_pkg("x"),
		ext_decl("x#F", "function", "x"),
	}
	edge_stream :: proc(nodes: []string, edge: string, edges := 1) -> string {
		parts := make([dynamic]string, context.temp_allocator)
		append(&parts, HEADER, "\n")
		for node in nodes {
			append(&parts, node, "\n")
		}
		append(&parts, edge, "\n", complete_line(len(nodes), edges, 0), "\n")
		return strings.concatenate(parts[:], context.temp_allocator)
	}
	// The line of the edge is the one after the nodes.
	edge_line := len(nodes) + 2
	// Unknown nodes, and the empty ID.
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("b", "a")),
		edge_line,
		.Unknown_Reference,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("a", "b")),
		edge_line,
		.Unknown_Reference,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("", "a")),
		edge_line,
		.Unknown_Reference,
	)
	expect_stream_error(
		t,
		edge_stream(
			nodes,
			`{"type":"edge","kind":"calls","source":"a#F","target":"","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}`,
		),
		edge_line,
		.Unknown_Reference,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("nothing", "a#F")),
		edge_line,
		.Unknown_Reference,
	)
	// imports joins two packages.
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("a#F", "x")),
		edge_line,
		.Reference_Kind,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("a", "a#F")),
		edge_line,
		.Reference_Kind,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("a#T", "a")),
		edge_line,
		.Reference_Kind,
	)
	// calls starts at a package, a function, or a method, and ends at a function or a method.
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("a#T", "a#F")),
		edge_line,
		.Reference_Kind,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("a#I", "a#F")),
		edge_line,
		.Reference_Kind,
	)
	expect_stream_error(t, edge_stream(nodes, calls_edge("a#T", "")), edge_line, .Reference_Kind)
	expect_stream_error(t, edge_stream(nodes, calls_edge("a#F", "a")), edge_line, .Reference_Kind)
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("a#F", "a#T")),
		edge_line,
		.Reference_Kind,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("a#F", "a#I")),
		edge_line,
		.Reference_Kind,
	)
	// No edge starts at an external node.
	expect_stream_error(
		t,
		edge_stream(nodes, imports_edge("x", "a")),
		edge_line,
		.External_Mismatch,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("x#F", "a#F")),
		edge_line,
		.External_Mismatch,
	)
	expect_stream_error(
		t,
		edge_stream(nodes, calls_edge("x#F", "")),
		edge_line,
		.External_Mismatch,
	)
	// The accepted ones.
	for edge in ([]string{imports_edge("a", "x"), calls_edge("a", "a#F"), calls_edge("a#F", "a#T.M"), calls_edge("a#T.M", "x#F"), calls_edge("a#F", ""), calls_edge("a", "")}) {
		if s, ok := read_text(t, edge_stream(nodes, edge)); ok {
			destroy(&s)
		}
	}
}

@(test)
test_read_duplicate_edges :: proc(t: ^testing.T) {
	nodes := []string {
		pkg("a"),
		pkg("b"),
		decl("a#F", "function", "a"),
		decl("a#G", "function", "a"),
	}
	// The same kind, source, and target make one edge.
	expect_stream_error(
		t,
		stream(
			nodes[0],
			nodes[1],
			imports_edge("a", "b"),
			imports_edge("a", "b"),
			complete_line(2, 2, 0),
		),
		5,
		.Duplicate_Edge,
	)
	expect_stream_error(
		t,
		stream(
			nodes[0],
			nodes[2],
			nodes[3],
			calls_edge("a#F", "a#G"),
			calls_edge("a#F", "a#G"),
			complete_line(3, 2, 0),
		),
		6,
		.Duplicate_Edge,
	)
	// All the unresolved calls of one declaration are one edge.
	expect_stream_error(
		t,
		stream(
			nodes[0],
			nodes[2],
			calls_edge("a#F", ""),
			calls_edge("a#F", ""),
			complete_line(2, 2, 0),
		),
		5,
		.Duplicate_Edge,
	)
	// The smallest repeating line, wherever the repeated edge sorts.
	expect_stream_error(
		t,
		stream(
			nodes[0],
			nodes[1],
			nodes[2],
			imports_edge("b", "a"),
			imports_edge("a", "b"),
			imports_edge("b", "a"),
			imports_edge("a", "b"),
			complete_line(3, 4, 0),
		),
		7,
		.Duplicate_Edge,
	)
	// Edges that differ in the source, the target, or being resolved are different.
	if s, ok := read_text(
		t,
		stream(
			nodes[0],
			nodes[1],
			nodes[2],
			nodes[3],
			imports_edge("a", "b"),
			imports_edge("b", "a"),
			calls_edge("a#F", ""),
			calls_edge("a#G", ""),
			calls_edge("a#F", "a#G"),
			calls_edge("a#G", "a#F"),
			complete_line(4, 6, 0),
		),
	); ok {
		testing.expect_value(t, len(s.edges), 6)
		destroy(&s)
	}
}

@(test)
test_read_duplicate_sites :: proc(t: ^testing.T) {
	edge :: proc(sites: string) -> string {
		return cat(
			`{"type":"edge","kind":"imports","source":"a","target":"b","certainty":"established","sites":[`,
			sites,
			`]}`,
		)
	}
	nodes := []string{pkg("a"), pkg("b")}
	two_nodes :: proc(nodes: []string, edge: string) -> string {
		return stream(nodes[0], nodes[1], edge, complete_line(2, 1, 0))
	}
	// Two sites that are equal in the file, the line, and the column.
	expect_stream_error(
		t,
		two_nodes(
			nodes,
			edge(
				`{"file":"f.go","line":1,"col":1},{"file":"f.go","line":2,"col":1},{"file":"f.go","line":1,"col":1}`,
			),
		),
		4,
		.Duplicate_Site,
	)
	// Sites that differ in one part are different.
	if s, ok := read_text(
		t,
		two_nodes(
			nodes,
			edge(
				`{"file":"f.go","line":1,"col":1},{"file":"g.go","line":1,"col":1},{"file":"f.go","line":2,"col":1},{"file":"f.go","line":1,"col":2}`,
			),
		),
	); ok {
		destroy(&s)
	}
	// An edge may carry a million sites inside the line limit: the check must not compare every pair.
	SITES :: 200_000
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	for i in 0 ..< SITES {
		if i > 0 {
			strings.write_byte(&sb, ',')
		}
		fmt.sbprintf(&sb, `{{"file":"f.go","line":%d,"col":%d}}`, 1 + i / 100, 1 + i % 100)
	}
	many := strings.to_string(sb)
	start := time.tick_now()
	if s, ok := read_text(t, two_nodes(nodes, edge(many))); ok {
		testing.expect_value(t, len(s.edges), 1)
		testing.expect_value(t, len(s.edges[0].sites), SITES)
		destroy(&s)
	}
	// The same sites with the first one repeated at the end.
	with_repeat := cat(many, `,{"file":"f.go","line":1,"col":1}`)
	expect_stream_error(t, two_nodes(nodes, edge(with_repeat)), 4, .Duplicate_Site)
	elapsed := time.tick_since(start)
	testing.expectf(
		t,
		elapsed < 10 * time.Second,
		"reading 2 edges of %d sites took %v",
		SITES,
		elapsed,
	)
	log.infof("two edges of %d sites each: %v", SITES, elapsed)
}

@(test)
test_read_counts :: proc(t: ^testing.T) {
	nodes := []string{pkg("a"), pkg("b")}
	diagnostic := `{"type":"diagnostic","severity":"error","message":"m"}`
	// The line of complete is the one with the mismatch, for each count.
	expect_stream_error(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(3, 1, 1)),
		6,
		.Count_Mismatch,
	)
	expect_stream_error(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(1, 1, 1)),
		6,
		.Count_Mismatch,
	)
	expect_stream_error(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(2, 2, 1)),
		6,
		.Count_Mismatch,
	)
	expect_stream_error(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(2, 0, 1)),
		6,
		.Count_Mismatch,
	)
	expect_stream_error(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(2, 1, 0)),
		6,
		.Count_Mismatch,
	)
	expect_stream_error(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(2, 1, 2)),
		6,
		.Count_Mismatch,
	)
	expect_stream_error(t, stream(complete_line(1, 0, 0)), 2, .Count_Mismatch)
	// Equal counts are accepted.
	if s, ok := read_text(
		t,
		stream(nodes[0], nodes[1], imports_edge("a", "b"), diagnostic, complete_line(2, 1, 1)),
	); ok {
		destroy(&s)
	}
}

// ---------------------------------------------------------------------------
// The guard of the manifest.

// Every file the manifest lists exists, every .jsonl file of invalid/ is
// listed once, and the rule of every sample belongs to one group of the cycles.
// A sample that is added later is therefore read by the tests of its group.
@(test)
test_manifest_covers_the_invalid_samples :: proc(t: ^testing.T) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
	defer mem.dynamic_arena_destroy(&arena)
	manifest, loaded := load_manifest(mem.dynamic_arena_allocator(&arena))
	if !testing.expect(t, loaded, "cannot read invalid/manifest.json") {
		return
	}
	names, listed := list_samples("invalid/")
	if !testing.expect(t, listed, "cannot list invalid/") {
		return
	}
	defer delete_names(names)

	listed_files := make(map[string]int)
	defer delete(listed_files)
	for sample in manifest.samples {
		listed_files[sample.file] += 1
		// The file exists.
		if !slice.contains(names, sample.file) {
			testing.expectf(
				t,
				false,
				"the manifest names %s, which is not in invalid/",
				sample.file,
			)
		}
		// The rule is a rule of the contract, and one of the groups tests it.
		rule, known := rule_from_name(sample.rule)
		if !testing.expectf(t, known, "%s: %q is not a rule name", sample.file, sample.rule) {
			continue
		}
		in_group :=
			slice.contains(LINE_RULES[:], rule) ||
			slice.contains(RECORD_RULES[:], rule) ||
			slice.contains(VALUE_RULES[:], rule) ||
			slice.contains(REFERENCE_RULES[:], rule)
		testing.expectf(
			t,
			in_group,
			"%s: the rule %s belongs to no group of the tests",
			sample.file,
			sample.rule,
		)
		testing.expectf(t, sample.line >= 1, "%s: the line is %d", sample.file, sample.line)
	}
	for name in names {
		count := listed_files[name]
		testing.expectf(
			t,
			count == 1,
			"invalid/%s is listed %d times in the manifest, want once",
			name,
			count,
		)
	}
	testing.expect(t, len(manifest.samples) > 0)
	// The groups do not overlap, so that each rule is tested by one cycle.
	for rule in Rule {
		groups := 0
		for group in ([][]Rule{LINE_RULES[:], RECORD_RULES[:], VALUE_RULES[:], REFERENCE_RULES[:]}) {
			if slice.contains(group, rule) {
				groups += 1
			}
		}
		testing.expectf(t, groups <= 1, "%s is in %d groups", rule_name(rule), groups)
	}
}

// ---------------------------------------------------------------------------
// Sorted output that does not depend on the order of the records.

@(private)
context_value_equal :: proc(a, b: Context_Value) -> bool {
	switch x in a {
	case string:
		y, is_string := b.(string)
		return is_string && x == y
	case bool:
		y, is_bool := b.(bool)
		return is_bool && x == y
	case []string:
		y, is_list := b.([]string)
		return is_list && slice.equal(x, y)
	case nil:
		return b == nil
	}
	return false
}

// Compares two snapshots field by field and reports the first difference.
@(private)
expect_snapshots_equal :: proc(
	t: ^testing.T,
	a, b: ^Snapshot,
	label: string,
	loc := #caller_location,
) {
	testing.expect_value(t, a.header.analyzer_name, b.header.analyzer_name, loc = loc)
	testing.expect_value(t, a.header.analyzer_version, b.header.analyzer_version, loc = loc)
	if !testing.expectf(
		t,
		len(a.header.context_entries) == len(b.header.context_entries),
		"%s: %d and %d context entries",
		label,
		len(a.header.context_entries),
		len(b.header.context_entries),
		loc = loc,
	) {
		return
	}
	for entry, i in a.header.context_entries {
		other := b.header.context_entries[i]
		if !testing.expectf(
			t,
			entry.key == other.key && context_value_equal(entry.value, other.value),
			"%s: context entry %d is %q = %v and %q = %v",
			label,
			i,
			entry.key,
			entry.value,
			other.key,
			other.value,
			loc = loc,
		) {
			return
		}
	}
	if !testing.expectf(
		t,
		len(a.nodes) == len(b.nodes),
		"%s: %d and %d nodes",
		label,
		len(a.nodes),
		len(b.nodes),
		loc = loc,
	) {
		return
	}
	for node, i in a.nodes {
		if !testing.expectf(
			t,
			node == b.nodes[i],
			"%s: node %d is %v and %v",
			label,
			i,
			node,
			b.nodes[i],
			loc = loc,
		) {
			return
		}
	}
	if !testing.expectf(
		t,
		len(a.edges) == len(b.edges),
		"%s: %d and %d edges",
		label,
		len(a.edges),
		len(b.edges),
		loc = loc,
	) {
		return
	}
	for edge, i in a.edges {
		other := b.edges[i]
		same :=
			edge.kind == other.kind &&
			edge.source == other.source &&
			edge.target == other.target &&
			edge.certainty == other.certainty &&
			slice.equal(edge.sites, other.sites)
		if !testing.expectf(
			t,
			same,
			"%s: edge %d is %v and %v",
			label,
			i,
			edge,
			other,
			loc = loc,
		) {
			return
		}
	}
	if !testing.expectf(
		t,
		len(a.diagnostics) == len(b.diagnostics),
		"%s: %d and %d diagnostics",
		label,
		len(a.diagnostics),
		len(b.diagnostics),
		loc = loc,
	) {
		return
	}
	for diagnostic, i in a.diagnostics {
		if !testing.expectf(
			t,
			diagnostic == b.diagnostics[i],
			"%s: diagnostic %d is %v and %v",
			label,
			i,
			diagnostic,
			b.diagnostics[i],
			loc = loc,
		) {
			return
		}
	}
}

// The type of a record line, read with core:encoding/json (the samples are trusted).
@(private)
record_type_of_line :: proc(line: string) -> string {
	value, err := json.parse_string(line, .JSON, true, context.temp_allocator)
	if err != .None {
		return ""
	}
	object, is_object := value.(json.Object)
	if !is_object {
		return ""
	}
	type_name, _ := object["type"].(json.String)
	return type_name
}

// Puts the lines of the chosen sections of a stream in the opposite order.
// Everything it allocates comes from the temporary allocator.
@(private)
reverse_sections :: proc(text: string, nodes, edges, diagnostics: bool) -> string {
	lines := strings.split_lines(strings.trim_right(text, "\n"), context.temp_allocator)
	out := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(lines) {
		kind := record_type_of_line(lines[i])
		j := i
		for j < len(lines) && record_type_of_line(lines[j]) == kind {
			j += 1
		}
		group := lines[i:j]
		reverse :=
			(kind == "node" && nodes) ||
			(kind == "edge" && edges) ||
			(kind == "diagnostic" && diagnostics)
		if reverse {
			slice.reverse(group)
		}
		append(&out, ..group)
		i = j
	}
	append(&out, "")
	return strings.join(out[:], "\n", context.temp_allocator)
}

@(test)
test_read_output_does_not_depend_on_the_order_of_records :: proc(t: ^testing.T) {
	for name in ([]string{"valid/all-features.jsonl", "valid/noncanonical.jsonl", "valid/contract-example.jsonl", "golden/basic.jsonl", "golden/broken.jsonl"}) {
		data, read_ok := read_fixture(name)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", name) {
			continue
		}
		original, err, ok := read(data)
		if !testing.expectf(
			t,
			ok,
			"%s: rejected at line %d: %s",
			name,
			err.line,
			rule_name(err.rule),
		) {
			continue
		}
		defer destroy(&original)
		Variant :: struct {
			label:                     string,
			nodes, edges, diagnostics: bool,
		}
		variants := []Variant {
			{"nodes reversed", true, false, false},
			{"edges reversed", false, true, false},
			{"diagnostics reversed", false, false, true},
			{"all reversed", true, true, true},
		}
		for variant in variants {
			text := reverse_sections(
				string(data),
				variant.nodes,
				variant.edges,
				variant.diagnostics,
			)
			label := strings.concatenate({name, ", ", variant.label}, context.temp_allocator)
			reordered, reordered_err, reordered_ok := read(transmute([]byte)text)
			if !testing.expectf(
				t,
				reordered_ok,
				"%s: rejected at line %d: %s",
				label,
				reordered_err.line,
				rule_name(reordered_err.rule),
			) {
				continue
			}
			defer destroy(&reordered)
			expect_snapshots_equal(t, &original, &reordered, label)
		}
	}
}

@(private)
edge_kind_name :: proc(kind: Edge_Kind) -> string {
	return "imports" if kind == .Imports else "calls"
}

// Checks every order that the snapshot promises, without the reader's help.
@(private)
expect_sorted :: proc(t: ^testing.T, s: ^Snapshot, label: string, loc := #caller_location) {
	for i in 1 ..< len(s.nodes) {
		testing.expectf(
			t,
			s.nodes[i - 1].id < s.nodes[i].id,
			"%s: node %q comes before %q",
			label,
			s.nodes[i - 1].id,
			s.nodes[i].id,
			loc = loc,
		)
	}
	for i in 1 ..< len(s.edges) {
		a, b := s.edges[i - 1], s.edges[i]
		// (source, kind by name, target), an unresolved target (-1) first.
		in_order := false
		switch {
		case a.source != b.source:
			in_order = a.source < b.source
		case a.kind != b.kind:
			in_order = edge_kind_name(a.kind) < edge_kind_name(b.kind)
		case:
			in_order = a.target < b.target
		}
		testing.expectf(
			t,
			in_order,
			"%s: edge %d comes before edge %d: %v, %v",
			label,
			i - 1,
			i,
			a,
			b,
			loc = loc,
		)
	}
	for edge, k in s.edges {
		for i in 1 ..< len(edge.sites) {
			a, b := edge.sites[i - 1], edge.sites[i]
			in_order := false
			switch {
			case a.file != b.file:
				in_order = a.file < b.file
			case a.line != b.line:
				in_order = a.line < b.line
			case:
				in_order = a.col < b.col
			}
			testing.expectf(
				t,
				in_order,
				"%s: sites %d and %d of edge %d are %v and %v",
				label,
				i - 1,
				i,
				k,
				a,
				b,
				loc = loc,
			)
		}
	}
	for i in 1 ..< len(s.diagnostics) {
		a, b := s.diagnostics[i - 1], s.diagnostics[i]
		// An absent file, line, or column is first; equal diagnostics are both kept.
		in_order := true
		switch {
		case a.loc.file != b.loc.file:
			in_order = a.loc.file < b.loc.file
		case a.loc.line != b.loc.line:
			in_order = a.loc.line < b.loc.line
		case a.loc.col != b.loc.col:
			in_order = a.loc.col < b.loc.col
		case a.severity != b.severity:
			in_order = a.severity < b.severity
		case a.message != b.message:
			in_order = a.message < b.message
		}
		testing.expectf(
			t,
			in_order,
			"%s: diagnostic %d comes before %d: %v, %v",
			label,
			i - 1,
			i,
			a,
			b,
			loc = loc,
		)
	}
	for i in 1 ..< len(s.header.context_entries) {
		testing.expectf(
			t,
			s.header.context_entries[i - 1].key < s.header.context_entries[i].key,
			"%s: context key %q comes before %q",
			label,
			s.header.context_entries[i - 1].key,
			s.header.context_entries[i].key,
			loc = loc,
		)
	}
}

@(test)
test_read_output_is_sorted_for_every_sample :: proc(t: ^testing.T) {
	for dir in ([]string{"valid/", "golden/"}) {
		names, listed := list_samples(dir)
		if !testing.expectf(t, listed, "cannot list %s", dir) {
			continue
		}
		defer delete_names(names)
		for name in names {
			rel := strings.concatenate({dir, name})
			defer delete(rel)
			data, read_ok := read_fixture(rel)
			defer delete(data)
			if !read_ok {
				testing.expectf(t, false, "cannot read %s", rel)
				continue
			}
			if s, err, ok := read(data); ok {
				defer destroy(&s)
				expect_sorted(t, &s, rel)
			} else {
				testing.expectf(
					t,
					false,
					"%s: rejected at line %d: %s",
					rel,
					err.line,
					rule_name(err.rule),
				)
			}
		}
	}
}

@(test)
test_read_sorts_the_noncanonical_sample :: proc(t: ^testing.T) {
	data, read_ok := read_fixture("valid/noncanonical.jsonl")
	defer delete(data)
	if !testing.expect(t, read_ok) {
		return
	}
	s, err, ok := read(data)
	if !testing.expectf(t, ok, "rejected at line %d: %s", err.line, rule_name(err.rule)) {
		return
	}
	defer destroy(&s)

	ids := make([dynamic]string, context.temp_allocator)
	for node in s.nodes {
		append(&ids, node.id)
	}
	testing.expect(
		t,
		slice.equal(ids[:], []string{"ext", "p", "p#F", "p#T", "p#T.M"}),
		"the nodes are sorted by ID",
	)
	keys := make([dynamic]string, context.temp_allocator)
	for entry in s.header.context_entries {
		append(&keys, entry.key)
	}
	testing.expect(
		t,
		slice.equal(keys[:], []string{"build_tags", "excluded_dirs", "mode"}),
		"context is sorted by key",
	)

	// The edges: p imports ext; p#F calls something unresolved, then p#T.M.
	if testing.expect_value(t, len(s.edges), 3) {
		p, ext, f, m :=
			i32(node_index(&s, "p")),
			i32(node_index(&s, "ext")),
			i32(node_index(&s, "p#F")),
			i32(node_index(&s, "p#T.M"))
		testing.expect_value(t, s.edges[0].kind, Edge_Kind.Imports)
		testing.expect_value(t, s.edges[0].source, p)
		testing.expect_value(t, s.edges[0].target, ext)
		testing.expect_value(t, s.edges[1].source, f)
		testing.expect_value(t, s.edges[1].target, i32(-1))
		testing.expect_value(t, s.edges[2].source, f)
		testing.expect_value(t, s.edges[2].target, m)
		// The sites of each edge, in the order of file, line, and column.
		testing.expect_value(t, len(s.edges[0].sites), 2)
		testing.expect_value(t, s.edges[0].sites[0], Location{"p/f.go", 3, 2})
		testing.expect_value(t, s.edges[0].sites[1], Location{"p/t.go", 3, 2})
		testing.expect_value(t, s.edges[2].sites[0], Location{"p/f.go", 4, 2})
		testing.expect_value(t, s.edges[2].sites[1], Location{"p/f.go", 9, 4})
	}

	// The diagnostics: without a location first, then by file, line, and column; the two equal ones are both kept.
	if testing.expect_value(t, len(s.diagnostics), 4) {
		testing.expect(t, !s.diagnostics[0].has_loc)
		testing.expect_value(t, s.diagnostics[0].message, "see docs/guide")
		testing.expect_value(t, s.diagnostics[1].loc, Location{"p/f.go", 5, 3})
		testing.expect_value(t, s.diagnostics[2].loc, Location{"p/t.go", 3, 0})
		testing.expect_value(t, s.diagnostics[3].loc, Location{"p/t.go", 3, 0})
		testing.expect_value(t, s.diagnostics[2].message, "unused import a")
		testing.expect_value(t, s.diagnostics[3].message, "unused import a")
	}
}

// The analyzer's own output is in the canonical order of docs/contract.md, so
// the order of the records in a golden file is what the reader must give. This
// compares the two with core:encoding/json, which reads the lines independently.
@(test)
test_read_gives_the_canonical_order_of_the_golden_samples :: proc(t: ^testing.T) {
	names, listed := list_samples("golden/")
	if !testing.expect(t, listed) {
		return
	}
	defer delete_names(names)
	all := make([dynamic]string, context.temp_allocator)
	for name in names {
		append(&all, strings.concatenate({"golden/", name}, context.temp_allocator))
	}
	append(&all, "valid/all-features.jsonl", "valid/contract-example.jsonl")
	for rel in all {
		data, read_ok := read_fixture(rel)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", rel) {
			continue
		}
		s, err, ok := read(data)
		if !testing.expectf(
			t,
			ok,
			"%s: rejected at line %d: %s",
			rel,
			err.line,
			rule_name(err.rule),
		) {
			continue
		}
		defer destroy(&s)
		node_ids := make([dynamic]string, context.temp_allocator)
		edge_keys := make([dynamic]string, context.temp_allocator)
		diagnostic_messages := make([dynamic]string, context.temp_allocator)
		for line in strings.split_lines(strings.trim_right(string(data), "\n"), context.temp_allocator) {
			value, json_err := json.parse_string(line, .JSON, true, context.temp_allocator)
			if json_err != .None {
				continue
			}
			object, _ := value.(json.Object)
			type_name, _ := object["type"].(json.String)
			switch type_name {
			case "node":
				id, _ := object["id"].(json.String)
				append(&node_ids, id)
			case "edge":
				kind, _ := object["kind"].(json.String)
				source, _ := object["source"].(json.String)
				target, _ := object["target"].(json.String)
				sites, _ := object["sites"].(json.Array)
				parts := make([dynamic]string, context.temp_allocator)
				append(&parts, source, "|", kind, "|", target, "|")
				for site in sites {
					site_object, _ := site.(json.Object)
					file, _ := site_object["file"].(json.String)
					site_line, _ := site_object["line"].(json.Integer)
					site_col, _ := site_object["col"].(json.Integer)
					append(&parts, fmt.tprintf("%s:%d:%d;", file, site_line, site_col))
				}
				append(&edge_keys, strings.concatenate(parts[:], context.temp_allocator))
			case "diagnostic":
				message, _ := object["message"].(json.String)
				append(&diagnostic_messages, message)
			}
		}
		if !testing.expectf(
			t,
			len(node_ids) == len(s.nodes) &&
			len(edge_keys) == len(s.edges) &&
			len(diagnostic_messages) == len(s.diagnostics),
			"%s: the counts differ",
			rel,
		) {
			continue
		}
		for id, i in node_ids {
			testing.expectf(
				t,
				s.nodes[i].id == id,
				"%s: node %d is %q, the file has %q",
				rel,
				i,
				s.nodes[i].id,
				id,
			)
		}
		for key, i in edge_keys {
			edge := s.edges[i]
			parts := make([dynamic]string, context.temp_allocator)
			append(&parts, s.nodes[edge.source].id, "|", edge_kind_name(edge.kind), "|")
			if edge.target >= 0 {
				append(&parts, s.nodes[edge.target].id)
			}
			append(&parts, "|")
			for site in edge.sites {
				append(&parts, fmt.tprintf("%s:%d:%d;", site.file, site.line, site.col))
			}
			got := strings.concatenate(parts[:], context.temp_allocator)
			testing.expectf(t, got == key, "%s: edge %d is %q, the file has %q", rel, i, got, key)
		}
		for message, i in diagnostic_messages {
			testing.expectf(
				t,
				s.diagnostics[i].message == message,
				"%s: diagnostic %d is %q, the file has %q",
				rel,
				i,
				s.diagnostics[i].message,
				message,
			)
		}
	}
}

// Diagnostics with and without a location, line, and column, and both severities,
// in an order that is wrong in every way.
@(test)
test_read_sorts_diagnostics_with_absent_values_first :: proc(t: ^testing.T) {
	text := stream(
		`{"type":"diagnostic","severity":"warning","message":"b","loc":{"file":"b.go","line":2,"col":2}}`,
		`{"type":"diagnostic","severity":"error","message":"a","loc":{"file":"b.go","line":2,"col":2}}`,
		`{"type":"diagnostic","severity":"error","message":"z","loc":{"file":"b.go","line":2}}`,
		`{"type":"diagnostic","severity":"error","message":"y","loc":{"file":"b.go"}}`,
		`{"type":"diagnostic","severity":"error","message":"x","loc":{"file":"a.go","line":9,"col":9}}`,
		`{"type":"diagnostic","severity":"warning","message":"w"}`,
		`{"type":"diagnostic","severity":"error","message":"w"}`,
		`{"type":"diagnostic","severity":"error","message":"b","loc":{"file":"b.go","line":2,"col":1}}`,
		`{"type":"diagnostic","severity":"error","message":"b","loc":{"file":"b.go","line":1,"col":5}}`,
		`{"type":"diagnostic","severity":"error","message":"b","loc":{"file":"b.go","line":2,"col":2}}`,
		`{"type":"diagnostic","severity":"error","message":"b","loc":{"file":"b.go","line":2,"col":2}}`,
		complete_line(0, 0, 11),
	)
	s, ok := read_text(t, text)
	if !ok {
		return
	}
	defer destroy(&s)
	messages := make([dynamic]string, context.temp_allocator)
	for diagnostic in s.diagnostics {
		append(&messages, diagnostic.message)
	}
	// By file, line, column, severity, and message, an absent value first:
	// no file (error w, warning w); a.go 9:9 x; b.go without a line y; 1:5 b; 2 without a column z;
	// 2:1 b; 2:2 error a, error b, error b, warning b.
	expected := []string{"w", "w", "x", "y", "b", "z", "b", "a", "b", "b", "b"}
	testing.expectf(
		t,
		slice.equal(messages[:], expected),
		"the messages are %v, want %v",
		messages[:],
		expected,
	)
	if len(s.diagnostics) == 11 {
		testing.expect_value(t, s.diagnostics[0].severity, Severity.Error)
		testing.expect_value(t, s.diagnostics[1].severity, Severity.Warning)
		testing.expect_value(t, s.diagnostics[10].severity, Severity.Warning)
	}
	expect_sorted(t, &s, "diagnostics")
}

// ---------------------------------------------------------------------------
// Robustness.

// Reads `data` and expects either a snapshot or an error on a line of at least 1.
@(private)
expect_well_behaved :: proc(t: ^testing.T, data: []byte, limits: Limits, label: string) -> bool {
	s, err, ok := read(data, limits)
	if ok {
		destroy(&s)
		return true
	}
	return testing.expectf(
		t,
		err.line >= 1 && err.message != "",
		"%s: rejected with line %d, %s: %s",
		label,
		err.line,
		rule_name(err.rule),
		err.message,
	)
}

// Every sample, cut at every byte, is either accepted or rejected with a line.
// Nothing may crash, assert, or leave memory behind (the test runner prints a
// leak as a warning with "+++ leak"; the log is checked for it).
@(test)
test_read_every_prefix_of_every_sample :: proc(t: ^testing.T) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
	defer mem.dynamic_arena_destroy(&arena)
	manifest, loaded := load_manifest(mem.dynamic_arena_allocator(&arena))
	if !testing.expect(t, loaded, "cannot read invalid/manifest.json") {
		return
	}
	prefixes := 0
	for dir in ([]string{"valid/", "golden/", "invalid/"}) {
		names, listed := list_samples(dir)
		if !testing.expectf(t, listed, "cannot list %s", dir) {
			continue
		}
		defer delete_names(names)
		for name in names {
			rel := strings.concatenate({dir, name})
			defer delete(rel)
			data, read_ok := read_fixture(rel)
			defer delete(data)
			if !testing.expectf(t, read_ok, "cannot read %s", rel) {
				continue
			}
			// The samples of the manifest are read under their own limits too.
			limits_to_try := make([dynamic]Limits, context.temp_allocator)
			append(&limits_to_try, DEFAULT_LIMITS)
			for sample in manifest.samples {
				if dir == "invalid/" && sample.file == name {
					append(&limits_to_try, sample_limits(sample))
				}
			}
			for limits in limits_to_try {
				for n in 0 ..= len(data) {
					prefixes += 1
					label := fmt.tprintf("%s cut at byte %d", rel, n)
					if !expect_well_behaved(t, data[:n], limits, label) {
						return
					}
				}
			}
		}
	}
	log.infof("read %d prefixes of the samples", prefixes)
}

// The same samples with one byte replaced by a byte that a parser has to take
// care of: NUL, a quote, a backslash, brackets, a comma, a colon, a line feed,
// and a byte that is not UTF-8. At every position of the smaller samples.
@(test)
test_read_samples_with_one_byte_replaced :: proc(t: ^testing.T) {
	replacements := [?]byte{0x00, '"', '\\', '{', '}', '[', ']', ',', ':', '\n', 0xff, '0', '-'}
	mutations := 0
	for name in ([]string{"valid/minimal.jsonl", "valid/noncanonical.jsonl", "valid/contract-example.jsonl", "invalid/duplicate-site.jsonl", "invalid/limit-exceeded-nesting-depth.jsonl"}) {
		data, read_ok := read_fixture(name)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", name) {
			continue
		}
		copied := make([]byte, len(data))
		defer delete(copied)
		for position in 0 ..< len(data) {
			for replacement in replacements {
				copy(copied, data)
				copied[position] = replacement
				mutations += 1
				label := fmt.tprintf("%s with byte %d set to %d", name, position, replacement)
				if !expect_well_behaved(t, copied, DEFAULT_LIMITS, label) {
					return
				}
			}
		}
	}
	log.infof("read %d mutated samples", mutations)
}

// ---------------------------------------------------------------------------
// load_file.

@(private)
fixture_path :: proc(rel: string) -> string {
	return strings.concatenate({FIXTURES, rel}, context.temp_allocator)
}

@(test)
test_load_file_equals_read :: proc(t: ^testing.T) {
	for rel in ([]string{"valid/all-features.jsonl", "valid/noncanonical.jsonl", "valid/minimal.jsonl", "golden/basic.jsonl"}) {
		data, read_ok := read_fixture(rel)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", rel) {
			continue
		}
		from_bytes, bytes_err, bytes_ok := read(data)
		defer destroy(&from_bytes)
		from_file, file_error, file_err, file_ok := load_file(fixture_path(rel))
		defer destroy(&from_file)
		testing.expectf(
			t,
			bytes_ok && file_ok && file_err == nil,
			"%s: read %v (%v), load_file %v (%v, %v)",
			rel,
			bytes_ok,
			bytes_err,
			file_ok,
			file_error,
			file_err,
		)
		if bytes_ok && file_ok {
			expect_snapshots_equal(t, &from_bytes, &from_file, rel)
		}
	}
	// A file that is rejected is rejected like its bytes.
	for rel in ([]string{"invalid/duplicate-node.jsonl", "invalid/invalid-utf8.jsonl", "invalid/truncated-no-final-line-feed.jsonl", "invalid/wrong-type.jsonl"}) {
		data, read_ok := read_fixture(rel)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", rel) {
			continue
		}
		s, bytes_err, bytes_ok := read(data)
		if bytes_ok {
			destroy(&s)
		}
		s2, file_error, file_err, file_ok := load_file(fixture_path(rel))
		if file_ok {
			destroy(&s2)
		}
		testing.expectf(t, !bytes_ok && !file_ok && file_err == nil, "%s: accepted", rel)
		testing.expectf(
			t,
			bytes_err == file_error,
			"%s: read says %v, load_file says %v",
			rel,
			bytes_err,
			file_error,
		)
	}
}

// load_file reads one byte more than the limit allows, and no more, so a file
// over the limit is rejected on the line where the limit is crossed, exactly
// where read puts it for the whole file.
@(test)
test_load_file_reports_the_crossing_line_like_read :: proc(t: ^testing.T) {
	for rel in ([]string{"valid/minimal.jsonl", "valid/noncanonical.jsonl", "invalid/limit-exceeded-stream-size.jsonl"}) {
		data, read_ok := read_fixture(rel)
		defer delete(data)
		if !testing.expectf(t, read_ok, "cannot read %s", rel) {
			continue
		}
		path := fixture_path(rel)
		for limit in 0 ..= len(data) + 1 {
			limits := DEFAULT_LIMITS
			limits.stream_size = limit
			s, err, ok := read(data, limits)
			if ok {
				destroy(&s)
			}
			s2, file_error, file_err, file_ok := load_file(path, limits)
			if file_ok {
				destroy(&s2)
			}
			if !testing.expectf(
				t,
				ok == file_ok && file_err == nil && err == file_error,
				"%s with a limit of %d bytes: read says %v %v, load_file says %v %v %v",
				rel,
				limit,
				ok,
				err,
				file_ok,
				file_error,
				file_err,
			) {
				return
			}
		}
	}
	// The sample of the manifest: its limit of 570 bytes is crossed on line 6.
	limits := DEFAULT_LIMITS
	limits.stream_size = 570
	s, err, file_err, ok := load_file(
		fixture_path("invalid/limit-exceeded-stream-size.jsonl"),
		limits,
	)
	if ok {
		destroy(&s)
	}
	testing.expect(t, !ok && file_err == nil)
	testing.expect_value(t, err.line, 6)
	testing.expect_value(t, err.rule, Rule.Limit_Exceeded)
}

// A source that never ends is not read past the limit.
@(test)
test_load_file_stops_reading_at_the_limit :: proc(t: ^testing.T) {
	if !os.exists("/dev/zero") {
		log.info("no /dev/zero: the test of an endless file is skipped")
		return
	}
	limits := DEFAULT_LIMITS
	limits.stream_size = 100_000
	s, err, file_err, ok := load_file("/dev/zero", limits)
	if ok {
		destroy(&s)
	}
	testing.expect(t, !ok && file_err == nil)
	testing.expect_value(t, err.line, 1)
	testing.expect_value(t, err.rule, Rule.Limit_Exceeded)
	// An empty source is a stream that ends on line 1.
	s3, err3, file_err3, ok3 := load_file("/dev/null")
	if ok3 {
		destroy(&s3)
	}
	testing.expect(t, !ok3 && file_err3 == nil)
	testing.expect_value(t, err3.line, 1)
	testing.expect_value(t, err3.rule, Rule.Truncated)
	// The largest possible limit does not overflow the byte count.
	limits.stream_size = max(int)
	s2, err2, file_err2, ok2 := load_file(fixture_path("valid/minimal.jsonl"), limits)
	testing.expectf(t, ok2 && file_err2 == nil, "rejected: %v", err2)
	if ok2 {
		destroy(&s2)
	}
}

@(test)
test_load_file_reports_a_file_that_cannot_be_read :: proc(t: ^testing.T) {
	// A file that does not exist: a file error, and no line.
	s, err, file_err, ok := load_file(fixture_path("valid/no-such-file.jsonl"))
	if ok {
		destroy(&s)
	}
	testing.expect(t, !ok)
	testing.expect(t, file_err != nil, "no file error for a missing file")
	testing.expect_value(t, err, Error{})
	// A directory cannot be read as a file.
	s2, err2, file_err2, ok2 := load_file(fixture_path("valid"))
	if ok2 {
		destroy(&s2)
	}
	testing.expect(t, !ok2)
	testing.expect(t, file_err2 != nil, "no file error for a directory")
	testing.expect_value(t, err2, Error{})
}

// ---------------------------------------------------------------------------
// The snapshots of two real projects.

// The real snapshots are generated locally and not committed. With
// YGGDRA_REAL_SNAPSHOTS set to a directory that holds them, this reads both,
// pins their counts, and logs the time of each read; without it the test says
// that it is skipped. The time is logged and not asserted: how long a read
// takes is a measurement (initial-plan.md §9, Phase 4), and it depends on the
// machine and on its load, so a bound would make a test fail for the load.
@(test)
test_read_real_snapshots :: proc(t: ^testing.T) {
	dir, found := os.lookup_env("YGGDRA_REAL_SNAPSHOTS", context.allocator)
	if !found {
		log.info("YGGDRA_REAL_SNAPSHOTS is not set: the test of the real snapshots is skipped")
		return
	}
	defer delete(dir)
	Real :: struct {
		file:        string,
		nodes:       int,
		edges:       int,
		diagnostics: int,
	}
	for real in ([]Real{{"x-tools-v0.52.0.jsonl", 6622, 17927, 31}, {"modernc-sqlite-v1.61.1.jsonl", 5054, 26702, 327}}) {
		path := strings.concatenate({dir, "/", real.file})
		defer delete(path)
		start := time.tick_now()
		s, err, file_err, ok := load_file(path)
		elapsed := time.tick_since(start)
		if !testing.expectf(
			t,
			ok,
			"%s: rejected at line %d: %s: %s (file error %v)",
			real.file,
			err.line,
			rule_name(err.rule),
			err.message,
			file_err,
		) {
			continue
		}
		defer destroy(&s)
		log.infof(
			"%s: %d nodes, %d edges, %d diagnostics, read in %v",
			real.file,
			len(s.nodes),
			len(s.edges),
			len(s.diagnostics),
			elapsed,
		)
		testing.expect_value(t, len(s.nodes), real.nodes)
		testing.expect_value(t, len(s.edges), real.edges)
		testing.expect_value(t, len(s.diagnostics), real.diagnostics)
		expect_sorted(t, &s, real.file)
	}
}
