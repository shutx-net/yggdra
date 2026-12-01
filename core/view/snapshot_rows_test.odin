package view

import "../graph"
import "../snapshot"
import "core:slice"
import "core:testing"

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

	testing.expect_value(t, info.analyzer, "go 0.0.0")
	testing.expect(t, info.complete, "no error diagnostic: complete")
	testing.expect_value(t, info.status, "complete")
	testing.expect_value(t, info.errors, 0)
	testing.expect_value(t, info.warnings, 4)
	// The warnings are listed, with a file and no line.
	if !testing.expect_value(t, len(info.diagnostics), 4) ||
	   !testing.expect_value(t, len(info.context_rows), 7) ||
	   !testing.expect(t, len(info.counts) > 3, "the counts of basic") {
		return
	}
	testing.expect_value(t, info.diagnostics[0].severity, snapshot.Severity.Warning)
	testing.expect_value(t, info.diagnostics[0].location, "basic_windows.go")
	testing.expect_value(t, info.context_rows[0], Text_Row{"build_tags", ""})
	testing.expect_value(t, info.context_rows[1], Text_Row{"cgo_enabled", "false"})
	testing.expect_value(t, info.context_rows[2], Text_Row{"downloads", "false"})
	testing.expect_value(t, info.context_rows[3].label, "go_version")
	testing.expect_value(t, info.context_rows[6], Text_Row{"module", "example.com/basic"})
	expect_rows_equal(
		t,
		info.counts[:3],
		{{"nodes", "42"}, {"packages", "10 (6 external)"}, {"types", "5"}},
		"the first counts of basic",
	)
	testing.expect_value(
		t,
		info.counts[len(info.counts) - 1],
		Text_Row{"diagnostics", "4 (0 errors, 4 warnings)"},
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
