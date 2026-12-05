package view

import "../graph"
import "../snapshot"
import "core:slice"
import "core:strings"
import "core:testing"

@(private = "file")
VERSION :: #load("../../VERSION", string)

// Phase 6, cycle 4: the snapshot panel's rows.

@(private = "file")
expect_rows_equal :: proc(
	t: ^testing.T,
	got, want: []Text_Row,
	what: string,
	loc := #caller_location,
) {
	testing.expectf(t, slice.equal(got, want), "%s:\ngot  %v\nwant %v", what, got, want, loc = loc)
}

@(test)
test_the_snapshot_of_all_features_says_who_made_it_and_that_it_is_incomplete :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	info := snapshot_info_make(&g)
	defer snapshot_info_destroy(&info)

	testing.expect_value(t, info.analyzer, "example 0.1.0")
	testing.expect(t, !info.complete, "an analysis with errors is incomplete")
	testing.expect_value(t, info.status, "incomplete (5 errors)")
	testing.expect_value(t, info.errors, 5)
	testing.expect_value(t, info.warnings, 4)

	// The context: every entry of the header as its key and its text, in the snapshot's order (by
	// key). A list is joined, a boolean is true or false, and the keys mean nothing here.
	expect_rows_equal(
		t,
		info.context_rows,
		{
			{"build_tags", "integration, linux"},
			{"cgo_enabled", "false"},
			{"excluded_dirs", ""},
			{"mode", "full"},
		},
		"the context",
	)
	expect_rows_equal(
		t,
		info.counts,
		{
			{"nodes", "15"},
			{"packages", "3 (1 external)"},
			{"types", "4"},
			{"interfaces", "1"},
			{"functions", "4"},
			{"methods", "3"},
			{"imports edges", "3"},
			{"calls edges", "6"},
			{"diagnostics", "9 (5 errors, 4 warnings)"},
		},
		"the counts",
	)
}

@(test)
test_the_diagnostics_are_in_the_snapshots_order_with_their_locations :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	info := snapshot_info_make(&g)
	defer snapshot_info_destroy(&info)
	defer free_all(context.temp_allocator)

	want := [?]Diagnostic_Row {
		{.Error, "analysis is incomplete", ""},
		{.Warning, "2 files excluded by build constraints", ""},
		{.Error, "bad escape \"\\q\" in string\nexpected \\n or \\t", "broken.go"},
		{.Warning, "file excluded by build constraints", "main.go"},
		{.Error, "unresolved import", "main.go:3"},
		{.Warning, "unused import", "main.go:3"},
		{.Error, "undefined: Cache", "main.go:12:6"},
		{.Warning, "shadowed declaration", "main.go:12:6"},
		{.Error, "line is too long", "sub/dir/load.go:1:2147483647"},
	}
	if !testing.expect_value(t, len(info.diagnostics), len(want)) {
		return
	}
	for row, i in want {
		testing.expectf(
			t,
			info.diagnostics[i] == row,
			"diagnostic %d is %v, want %v",
			i,
			info.diagnostics[i],
			row,
		)
		// The row is the snapshot's diagnostic, in its order.
		testing.expect_value(t, info.diagnostics[i].message, g.snap.diagnostics[i].message)
	}

	// On one line: the severity, the location, and the message with its newline as a space.
	testing.expect_value(t, diagnostic_text(info.diagnostics[0]), "error  analysis is incomplete")
	testing.expect_value(
		t,
		diagnostic_text(info.diagnostics[2]),
		"error  broken.go  bad escape \"\\q\" in string expected \\n or \\t",
	)
	testing.expect_value(
		t,
		diagnostic_text(info.diagnostics[7]),
		"warning  main.go:12:6  shadowed declaration",
	)
	testing.expect_value(t, severity_name(.Error), "error")
	testing.expect_value(t, severity_name(.Warning), "warning")
	testing.expect_value(
		t,
		diagnostic_text({.Warning, "a\tb\rc\nd\x01e", "f.go:1"}),
		"warning  f.go:1  a b c d e",
	)
}

@(test)
test_a_snapshot_without_errors_is_complete :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	info := snapshot_info_make(&g)
	defer snapshot_info_destroy(&info)

	// The golden snapshots carry the release's version: VERSION at the repository root, compiled in
	// (docs/development.md, Version).
	testing.expect_value(
		t,
		info.analyzer,
		strings.concatenate({"go ", strings.trim_space(VERSION)}, context.temp_allocator),
	)
	testing.expect(t, info.complete, "no error diagnostic: complete")
	testing.expect_value(t, info.status, "complete")
	testing.expect_value(t, info.errors, 0)
	testing.expect_value(t, info.warnings, 5)
	// The warnings are listed, with a file and no line. The file of a directory
	// that the go command does not report is one of them.
	if !testing.expect_value(t, len(info.diagnostics), 5) ||
	   !testing.expect_value(t, len(info.context_rows), 7) ||
	   !testing.expect(t, len(info.counts) > 3, "the counts of basic") {
		return
	}
	testing.expect_value(t, info.diagnostics[0].severity, snapshot.Severity.Warning)
	testing.expect_value(t, info.diagnostics[0].location, "basic_windows.go")
	testing.expect_value(t, info.diagnostics[1].location, "cgo.go")
	testing.expect_value(t, info.diagnostics[2].severity, snapshot.Severity.Warning)
	testing.expect_value(t, info.diagnostics[2].location, "excluded/excluded.go")
	testing.expect_value(t, info.diagnostics[3].location, "extra.go")
	testing.expect_value(t, info.diagnostics[4].location, "gen.go")
	testing.expect_value(t, info.context_rows[0], Text_Row{"build_tags", ""})
	testing.expect_value(t, info.context_rows[1], Text_Row{"cgo_enabled", "false"})
	testing.expect_value(t, info.context_rows[2], Text_Row{"downloads", "false"})
	testing.expect_value(t, info.context_rows[3].label, "go_version")
	testing.expect_value(t, info.context_rows[6], Text_Row{"module", "example.com/basic"})
	expect_rows_equal(
		t,
		info.counts[:3],
		{{"nodes", "46"}, {"packages", "10 (6 external)"}, {"types", "5"}},
		"the first counts of basic",
	)
	testing.expect_value(
		t,
		info.counts[len(info.counts) - 1],
		Text_Row{"diagnostics", "5 (0 errors, 5 warnings)"},
	)
}

@(test)
test_a_context_value_is_its_text_without_interpretation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, context_text("linux"), "linux")
	testing.expect_value(t, context_text(""), "")
	testing.expect_value(t, context_text(true), "true")
	testing.expect_value(t, context_text(false), "false")
	testing.expect_value(t, context_text([]string{"a", "b", "c"}), "a, b, c")
	testing.expect_value(t, context_text([]string{"only"}), "only")
	testing.expect_value(t, context_text([]string{}), "")
	testing.expect_value(t, context_text([]string{"", ""}), ", ")
	testing.expect_value(t, context_text(nil), "")
	// Nothing is read into a value: a path, a number, and a key's name stay what they are.
	testing.expect_value(t, context_text("1.2.3"), "1.2.3")
	testing.expect_value(t, context_text([]string{"x##y", "###z"}), "x##y, ###z")
}

@(test)
test_a_context_of_any_keys_is_listed_by_key_and_text :: proc(t: ^testing.T) {
	// The header's context holds three keys that no part of the program knows.
	text := `{"type":"header","schema_version":0,"analyzer":{"name":"n##m","version":"v"},"context":{"flag":true,"list":["b","a"],"zz##":"x"}}
{"type":"node","id":"p","kind":"package","name":"p","dir":"p"}
{"type":"complete","nodes":1,"edges":0,"diagnostics":0}
`
	s, err, read_ok := snapshot.read(transmute([]byte)text)
	if !testing.expectf(t, read_ok, "rejected: %v", err) {
		return
	}
	g := graph.build(s)
	defer graph.destroy(&g)
	info := snapshot_info_make(&g)
	defer snapshot_info_destroy(&info)

	testing.expect_value(t, info.analyzer, "n##m v")
	expect_rows_equal(
		t,
		info.context_rows,
		{{"flag", "true"}, {"list", "b, a"}, {"zz##", "x"}},
		"an unknown context",
	)
	testing.expect_value(t, info.status, "complete")
	testing.expect_value(t, len(info.diagnostics), 0)
}

// Phase 9: the status bar's texts. core/ui draws `status` and `counts_line` as they are and
// formats no count, so what the bar says is decided and tested here.

@(private = "file")
Status_Bar_Case :: struct {
	name:        string,
	status:      string,
	counts_line: string,
}

@(private = "file")
expect_status_bar :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	want: Status_Bar_Case,
	loc := #caller_location,
) {
	info := snapshot_info_make(g)
	defer snapshot_info_destroy(&info)
	testing.expectf(
		t,
		info.status == want.status,
		"%s: the status is %q, want %q",
		want.name,
		info.status,
		want.status,
		loc = loc,
	)
	testing.expectf(
		t,
		info.counts_line == want.counts_line,
		"%s: the counts are %q, want %q",
		want.name,
		info.counts_line,
		want.counts_line,
		loc = loc,
	)
}

@(test)
test_the_status_bar_texts_of_the_fixtures_count_what_the_snapshot_holds :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	cases := [?]struct {
		file: string,
		want: Status_Bar_Case,
	} {
		{
			"valid/contract-example.jsonl",
			{
				"contract-example",
				"incomplete (1 error)",
				"6 nodes, 3 packages (1 external), 2 imports, 2 calls, 0 warnings",
			},
		},
		{
			"golden/broken.jsonl",
			{
				"broken",
				"incomplete (21 errors)",
				"16 nodes, 5 packages (2 external), 3 imports, 0 calls, 1 warning",
			},
		},
		{
			"golden/toonew.jsonl",
			{
				"toonew",
				"incomplete (1 error)",
				"0 nodes, 0 packages (0 external), 0 imports, 0 calls, 0 warnings",
			},
		},
		{
			"valid/all-features.jsonl",
			{
				"all-features",
				"incomplete (5 errors)",
				"15 nodes, 3 packages (1 external), 3 imports, 6 calls, 4 warnings",
			},
		},
		{
			"golden/basic.jsonl",
			{
				"basic",
				"complete",
				"46 nodes, 10 packages (6 external), 10 imports, 9 calls, 5 warnings",
			},
		},
	}
	for c in cases {
		g, ok := load_fixture(t, c.file)
		if !ok {
			continue
		}
		expect_status_bar(t, &g, c.want)
		graph.destroy(&g)
	}
}

@(test)
test_the_status_bar_counts_say_one_in_the_singular :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// One node, which is one package, and nothing else: every count is 0 or 1.
	one_package := `{"type":"header","schema_version":0,"analyzer":{"name":"n","version":"v"},"context":{}}
{"type":"node","id":"p","kind":"package","name":"p","dir":"p"}
{"type":"complete","nodes":1,"edges":0,"diagnostics":0}
`
	// Three nodes (two module packages and a function), one imports edge, one unresolved calls
	// edge, and one warning: the counts of 1 are in every noun, and the analysis is complete.
	one_of_each := `{"type":"header","schema_version":0,"analyzer":{"name":"n","version":"v"},"context":{}}
{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}
{"type":"node","id":"a#F","kind":"function","name":"F","parent":"a","loc":{"file":"a/a.go","line":5,"col":6}}
{"type":"node","id":"b","kind":"package","name":"b","dir":"b"}
{"type":"edge","kind":"imports","source":"a","target":"b","certainty":"established","sites":[{"file":"a/a.go","line":3,"col":8}]}
{"type":"edge","kind":"calls","source":"a#F","certainty":"unresolved","sites":[{"file":"a/a.go","line":6,"col":2}]}
{"type":"diagnostic","severity":"warning","message":"unused import","loc":{"file":"a/a.go","line":3}}
{"type":"complete","nodes":3,"edges":2,"diagnostics":1}
`
	cases := [?]struct {
		stream: string,
		want:   Status_Bar_Case,
	} {
		{
			one_package,
			{
				"one package",
				"complete",
				"1 node, 1 package (0 external), 0 imports, 0 calls, 0 warnings",
			},
		},
		{
			one_of_each,
			{
				"one of each",
				"complete",
				"3 nodes, 2 packages (0 external), 1 import, 1 call, 1 warning",
			},
		},
	}
	for c in cases {
		s, err, read_ok := snapshot.read(transmute([]byte)c.stream)
		if !testing.expectf(
			t,
			read_ok,
			"%s: rejected at line %d: %s: %s",
			c.want.name,
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
		) {
			continue
		}
		g := graph.build(s)
		expect_status_bar(t, &g, c.want)
		graph.destroy(&g)
	}
}
