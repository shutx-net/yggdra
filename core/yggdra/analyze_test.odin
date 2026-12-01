package main

import "../plugin"
import "../snapshot"
import "core:bytes"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// These tests open no window. The first ones start no analyzer: they map what a run left behind to the
// lines and statuses of the program, on results that are written out by hand and on the repository's
// snapshot fixtures. The scan procedure is tested at the end of this file, against stand-ins and
// against the real analyzer.

// The repository's snapshot fixtures. #directory is the absolute directory of this file, so the
// tests find them from any working directory.
@(private = "file")
FIXTURES :: #directory + "../../fixtures/snapshots/"

// ---- the lines that say how a run ended ----

@(private = "file")
Run :: struct {
	name:     string,
	result:   plugin.Result,
	timeout:  int,
	contains: []string, // what the message must say
}

@(test)
test_a_run_that_did_not_succeed_is_reported_in_one_line_with_status_1 :: proc(t: ^testing.T) {
	runs := [?]Run {
		{
			"start failed",
			{outcome = .Start_Failed, start_error = os.General_Error.Not_Exist},
			5,
			{"/opt/analyzer", "cannot start", "file does not exist"},
		},
		{
			"timed out and stopped",
			{outcome = .Timed_Out, stopped = .Terminated},
			5,
			{"did not finish within 5 seconds", "was stopped"},
		},
		{
			"timed out after one second",
			{outcome = .Timed_Out, stopped = .Terminated},
			1,
			{"did not finish within 1 second and"},
		},
		{
			"timed out and killed",
			{outcome = .Timed_Out, stopped = .Killed},
			600,
			{"did not finish within 600 seconds", "had to be killed"},
		},
		{
			"output too large",
			{outcome = .Output_Too_Large, stopped = .Terminated},
			5,
			{"output exceeded the limit of 1000 bytes", "was stopped"},
		},
		{
			"output too large and killed",
			{outcome = .Output_Too_Large, stopped = .Killed},
			5,
			{"output exceeded the limit of 1000 bytes", "had to be killed"},
		},
		{"output left open", {outcome = .Output_Left_Open}, 5, {"output stayed open"}},
		{"read failed", {outcome = .Read_Failed}, 5, {"output could not be read"}},
		{
			"exit status 3",
			{outcome = .Exited, exit_code = 3, success = false},
			5,
			{"exited with status 3"},
		},
		{
			// A process that died of a signal reads as its number; the core does not interpret it.
			"killed by a signal",
			{outcome = .Exited, exit_code = 11, success = false},
			5,
			{"exited with status 11"},
		},
	}
	for run in runs {
		message, status := report("/opt/analyzer", run.result, nil, run.timeout, 1000)
		testing.expectf(t, status == 1, "%s: the status is %d, want 1", run.name, status)
		testing.expectf(
			t,
			strings.has_prefix(message, "yggdra: "),
			"%s: %q does not start with the program's name",
			run.name,
			message,
		)
		testing.expectf(
			t,
			len(message) > 0 && !strings.contains(message, "\n"),
			"%s: %q is not one line",
			run.name,
			message,
		)
		for want in run.contains {
			testing.expectf(
				t,
				strings.contains(message, want),
				"%s: %q does not contain %q",
				run.name,
				message,
				want,
			)
		}
	}
}

@(test)
test_a_run_that_succeeded_is_not_reported_unless_its_stream_is_invalid :: proc(t: ^testing.T) {
	good := plugin.Result {
		outcome = .Exited,
		success = true,
	}
	message, status := report("/opt/analyzer", good, nil, 5, 1000)
	testing.expect_value(t, message, "")
	testing.expect_value(t, status, 0)

	// The reader's verdict on a real invalid stream: the line, the rule, and the reader's message.
	path := strings.concatenate({FIXTURES, "invalid/duplicate-edge.jsonl"})
	defer delete(path)
	data, read_error := os.read_entire_file(path, context.allocator)
	defer delete(data)
	testing.expectf(t, read_error == nil, "cannot read %s: %v", path, read_error)
	_, err, ok := snapshot.read(data)
	testing.expect(t, !ok, "the sample is invalid")
	message, status = report("/opt/analyzer", good, err, 5, 1000)
	testing.expect_value(
		t,
		message,
		"yggdra: the analyzer's output is invalid: line 6: duplicate-edge: edge: kind, source, and target",
	)
	testing.expect_value(t, status, 1)

	truncated := snapshot.Error {
		line    = 7,
		rule    = .Truncated,
		message = "the stream ends before complete",
	}
	message, status = report("/opt/analyzer", good, truncated, 5, 1000)
	testing.expect_value(
		t,
		message,
		"yggdra: the analyzer's output is invalid: line 7: truncated: the stream ends before complete",
	)
	testing.expect_value(t, status, 1)
}

@(test)
test_the_way_the_run_ended_comes_before_the_stream :: proc(t: ^testing.T) {
	// A stream that was cut off by a stop is invalid too, but the cause is the stop.
	cut := snapshot.Error {
		line    = 3,
		rule    = .Truncated,
		message = "the stream ends before complete",
	}
	message, status := report(
		"/opt/analyzer",
		{outcome = .Timed_Out, stopped = .Terminated},
		cut,
		5,
		1000,
	)
	testing.expect(t, strings.contains(message, "did not finish within 5 seconds"), message)
	testing.expect_value(t, status, 1)

	// A failed analyzer's partial output is not looked at.
	message, status = report(
		"/opt/analyzer",
		{outcome = .Exited, exit_code = 1, success = false},
		cut,
		5,
		1000,
	)
	testing.expect(t, strings.contains(message, "exited with status 1"), message)
	testing.expect_value(t, status, 1)
}

// ---- the summary ----

// Counts the lines of the stream that start with `prefix`: a count that does not use the reader.
@(private = "file")
count_lines :: proc(text: string, prefix: string) -> int {
	count := 0
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, prefix) {
			count += 1
		}
	}
	return count
}

// `1 error`, `2 errors`, `0 errors`: the test's own, so that it does not rely on the code it checks.
@(private = "file")
counted :: proc(count: int, noun: string) -> string {
	return fmt.tprintf("%d %s%s", count, noun, "" if count == 1 else "s")
}

@(test)
test_the_summary_counts_what_the_snapshot_holds :: proc(t: ^testing.T) {
	names := [?]string{"basic", "basic-windows", "broken", "calls", "toonew", "vendored"}
	incomplete_seen := 0
	for name in names {
		path := strings.concatenate({FIXTURES, "golden/", name, ".jsonl"})
		defer delete(path)
		data, read_error := os.read_entire_file(path, context.allocator)
		defer delete(data)
		testing.expectf(t, read_error == nil, "cannot read %s: %v", path, read_error)
		s, err, ok := snapshot.read(data)
		defer snapshot.destroy(&s)
		testing.expectf(t, ok, "%s: %v", name, err)

		text := string(data)
		nodes := count_lines(text, `{"type":"node",`)
		edges := count_lines(text, `{"type":"edge",`)
		errors := count_lines(text, `{"type":"diagnostic","severity":"error"`)
		warnings := count_lines(text, `{"type":"diagnostic","severity":"warning"`)
		want := fmt.tprintf(
			"yggdra: %s, %s, %s, %s",
			counted(nodes, "node"),
			counted(edges, "edge"),
			counted(errors, "error"),
			counted(warnings, "warning"),
		)
		if errors > 0 {
			incomplete_seen += 1
			want = fmt.tprintf("%s; the analysis is incomplete", want)
		}
		got := summary(s)
		testing.expectf(t, got == want, "%s: got %q, want %q", name, got, want)
	}
	// The fixtures cover both kinds of summary: broken and toonew have errors, the others have none.
	testing.expect_value(t, incomplete_seen, 2)

	testing.expect_value(
		t,
		summary(snapshot.Snapshot{}),
		"yggdra: 0 nodes, 0 edges, 0 errors, 0 warnings",
	)
}

@(test)
test_the_summary_says_one_in_the_singular :: proc(t: ^testing.T) {
	// Only the number of records and the severities are read, so the records are empty.
	one_error := snapshot.Diagnostic {
		severity = .Error,
	}
	one_warning := snapshot.Diagnostic {
		severity = .Warning,
	}
	Case :: struct {
		name:        string,
		nodes:       []snapshot.Node,
		edges:       []snapshot.Edge,
		diagnostics: []snapshot.Diagnostic,
		want:        string,
	}
	cases := [?]Case {
		{
			"one of each",
			{{}},
			{{}},
			{one_error, one_warning},
			"yggdra: 1 node, 1 edge, 1 error, 1 warning; the analysis is incomplete",
		},
		{
			"two of each",
			{{}, {}},
			{{}, {}},
			{one_error, one_error, one_warning, one_warning},
			"yggdra: 2 nodes, 2 edges, 2 errors, 2 warnings; the analysis is incomplete",
		},
		{
			"one warning only",
			{{}},
			nil,
			{one_warning},
			"yggdra: 1 node, 0 edges, 0 errors, 1 warning",
		},
		{
			"one error only",
			nil,
			{{}},
			{one_error},
			"yggdra: 0 nodes, 1 edge, 1 error, 0 warnings; the analysis is incomplete",
		},
	}
	for entry in cases {
		s := snapshot.Snapshot {
			nodes       = entry.nodes,
			edges       = entry.edges,
			diagnostics = entry.diagnostics,
		}
		got := summary(s)
		testing.expectf(t, got == entry.want, "%s: got %q, want %q", entry.name, got, entry.want)
	}
}

// ---- what the analyzer wrote on stderr ----

@(test)
test_the_stderr_of_the_analyzer_is_shown_as_text_that_ends_in_a_line :: proc(t: ^testing.T) {
	Case :: struct {
		stderr:  string,
		dropped: int,
		want:    string,
	}
	cases := [?]Case {
		{"", 0, ""},
		{"one\ntwo\n", 0, "one\ntwo\n"},
		{"no line feed", 0, "no line feed\n"},
		{"tab\there\n", 0, "tab\there\n"},
		{"日本語 é\n", 0, "日本語 é\n"},
		// The analyzer's stderr may carry text of the analyzed code, and a terminal obeys what it is
		// sent: control characters, the C1 controls, and bytes that are no UTF-8 become `?`.
		{"a\x1b[31mred\x1b[0m\n", 0, "a?[31mred?[0m\n"},
		{"x\ry\n", 0, "x?y\n"},
		{"bell\x07 nul\x00 del\x7f bs\x08\n", 0, "bell? nul? del? bs?\n"},
		{"csi\u009b31m\n", 0, "csi?31m\n"},
		{"bad\xff\xfebytes\n", 0, "bad??bytes\n"},
		// Earlier bytes that were dropped are said first.
		{
			"last\n",
			100,
			"yggdra: the first 100 bytes of the analyzer's stderr are not shown\nlast\n",
		},
		{"", 5, "yggdra: the first 5 bytes of the analyzer's stderr are not shown\n"},
	}
	for entry in cases {
		got := stderr_text(transmute([]byte)entry.stderr, entry.dropped)
		testing.expectf(
			t,
			got == entry.want,
			"%q (dropped %d): got %q, want %q",
			entry.stderr,
			entry.dropped,
			got,
			entry.want,
		)
	}
}

// ---- the analyzer itself ----

@(test)
test_an_analyzer_that_is_missing_or_cannot_be_run_is_named :: proc(t: ^testing.T) {
	// One that can be run is no problem.
	testing.expect_value(t, analyzer_problem("/bin/sh"), "")

	Case :: struct {
		analyzer: string,
		contains: []string,
	}
	golden := strings.concatenate({FIXTURES, "golden/basic.jsonl"})
	defer delete(golden)
	directory := strings.concatenate({FIXTURES, "golden"})
	defer delete(directory)
	cases := [?]Case {
		// Each says where an analyzer comes from: bin/ next to yggdra, or the flag.
		{"/no/such/analyzer", {"/no/such/analyzer", "does not exist", "bin/ next to yggdra"}},
		{golden, {golden, "is not executable", "bin/ next to yggdra"}},
		{directory, {directory, "is not a file", "bin/ next to yggdra"}},
		{"", {"no analyzer was given", "executable is unknown"}},
	}
	for entry in cases {
		message := analyzer_problem(entry.analyzer)
		testing.expectf(
			t,
			strings.has_prefix(message, "yggdra: ") && !strings.contains(message, "\n"),
			"%q: %q is not one line of the program",
			entry.analyzer,
			message,
		)
		testing.expectf(
			t,
			strings.contains(message, "--analyzer"),
			"%q: %q does not name the flag",
			entry.analyzer,
			message,
		)
		for want in entry.contains {
			testing.expectf(
				t,
				strings.contains(message, want),
				"%q: %q does not contain %q",
				entry.analyzer,
				message,
				want,
			)
		}
	}
}

// ---- the scan procedure ----
//
// scan_command runs in these tests as the program runs it: the analyzer is started, its output is
// read and checked, and the stream is written to the output file, or not. Its lines go to this
// process's stderr. Most tests use /bin/sh with the fake analyzers of core/plugin/testdata, which
// print a fixture or fail in some way, so they need nothing built. The two tests of the real Go
// analyzer need a build of it, which the environment variable YGGDRA_ANALYZER names by its
// absolute path, and are skipped without it:
//
//	go -C plugins/go-analyzer build -o <path> .
//	env YGGDRA_ANALYZER=<path> odin test core/yggdra -vet -strict-style
//
// The tests give absolute paths only and change nothing of the process.

@(private = "file")
ANALYZER_VARIABLE :: "YGGDRA_ANALYZER"

@(private = "file")
GO_FIXTURES :: #directory + "../../fixtures/go/"

@(private = "file")
TESTDATA :: #directory + "../plugin/testdata/"

// The path of the analyzer build, or false after saying that the test is skipped.
@(private = "file")
analyzer_build :: proc(t: ^testing.T, test: string) -> (path: string, ok: bool) {
	path, ok = os.lookup_env(ANALYZER_VARIABLE, context.allocator)
	if !ok || path == "" {
		delete(path)
		log.infof(
			"%s is not set: skipped the test of %s, it needs a build of the Go analyzer",
			ANALYZER_VARIABLE,
			test,
		)
		return "", false
	}
	testing.expectf(
		t,
		os.is_absolute_path(path),
		"%s must be an absolute path, got %q",
		ANALYZER_VARIABLE,
		path,
	)
	return path, true
}

// A fresh directory for the output files of a test. The caller removes it with remove_scan_dir.
@(private = "file")
make_scan_dir :: proc(t: ^testing.T) -> (path: string, ok: bool) {
	err: os.Error
	path, err = os.make_directory_temp("", "yggdra-scan-test-*", context.allocator)
	if !testing.expectf(t, err == nil, "cannot make a temporary directory: %v", err) {
		return "", false
	}
	return path, true
}

@(private = "file")
remove_scan_dir :: proc(path: string) {
	os.remove_all(path)
	delete(path)
}

// The names in a directory, in the order they are listed in: every test that uses it puts at most
// one file there.
@(private = "file")
names_in :: proc(path: string) -> (names: [dynamic]string) {
	infos, err := os.read_all_directory_by_path(path, context.allocator)
	if err != nil {
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	for info in infos {
		append(&names, strings.clone(info.name))
	}
	return
}

@(private = "file")
delete_names :: proc(names: [dynamic]string) {
	for name in names {
		delete(name)
	}
	delete(names)
}

// Runs the scan command on the Go fixture module `module`, with `analyzer` and `analyzer_args`.
// Returns its status, or -1 when the command line could not be planned.
@(private = "file")
scan :: proc(
	t: ^testing.T,
	analyzer: string,
	analyzer_args: []string,
	module, output: string,
	timeout_seconds := 120,
) -> int {
	options := Options {
		dir             = strings.concatenate({GO_FIXTURES, module}, context.temp_allocator),
		analyzer        = analyzer,
		analyzer_args   = analyzer_args,
		timeout_seconds = timeout_seconds,
		output          = output,
	}
	request, err := plan_analysis(options, "", "/")
	defer destroy_request(&request)
	if !testing.expectf(t, err == nil, "unexpected error %v", err) {
		return -1
	}
	return scan_command(options, request)
}

// `fake` is a script of core/plugin/testdata that /bin/sh runs, so that it needs no execute bit.
@(private = "file")
fake :: proc(name: string) -> string {
	return strings.concatenate({TESTDATA, name}, context.temp_allocator)
}

@(private = "file")
fixture :: proc(name: string) -> string {
	return strings.concatenate({FIXTURES, name}, context.temp_allocator)
}

@(test)
test_scan_writes_the_stream_of_a_valid_analysis_unchanged :: proc(t: ^testing.T) {
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)

	// A stream with error diagnostics is valid: scan exits 0 and saves it. A stream that is valid but
	// not in the canonical form is saved as it is: scan never re-encodes.
	samples := [?]string{"golden/basic.jsonl", "golden/broken.jsonl", "valid/noncanonical.jsonl"}
	for sample, i in samples {
		output := fmt.tprintf("%s/out-%d.jsonl", dir, i)
		// An existing file is replaced.
		testing.expectf(t, os.write_entire_file(output, "old\n") == nil, "cannot write %s", output)

		status := scan(t, "/bin/sh", {fake("stream.sh"), fixture(sample)}, "basic", output)
		testing.expectf(t, status == 0, "%s: the status is %d, want 0", sample, status)

		want, want_err := os.read_entire_file(fixture(sample), context.allocator)
		defer delete(want)
		testing.expectf(t, want_err == nil, "cannot read %s", sample)
		got, got_err := os.read_entire_file(output, context.allocator)
		defer delete(got)
		testing.expectf(t, got_err == nil, "%s: cannot read the output: %v", sample, got_err)
		testing.expectf(
			t,
			bytes.equal(got, want),
			"%s: the output has %d bytes and differs from the %d bytes of the stream",
			sample,
			len(got),
			len(want),
		)
	}

	// Nothing but the files of the test is in the directory: no temporary file is left.
	names := names_in(dir)
	defer delete_names(names)
	testing.expect_value(t, len(names), len(samples))
}

@(test)
test_scan_refuses_an_invalid_stream_and_leaves_the_output_as_it_was :: proc(t: ^testing.T) {
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)

	samples := [?]string {
		"invalid/duplicate-edge.jsonl",
		"invalid/truncated-no-complete.jsonl",
		"invalid/invalid-utf8.jsonl",
	}
	for sample, i in samples {
		fresh := fmt.tprintf("%s/fresh-%d.jsonl", dir, i)
		status := scan(t, "/bin/sh", {fake("stream.sh"), fixture(sample)}, "basic", fresh)
		testing.expectf(t, status == 1, "%s: the status is %d, want 1", sample, status)
		testing.expectf(t, !os.exists(fresh), "%s: %s was written", sample, fresh)

		old := fmt.tprintf("%s/old-%d.jsonl", dir, i)
		testing.expectf(t, os.write_entire_file(old, "old\n") == nil, "cannot write %s", old)
		status = scan(t, "/bin/sh", {fake("stream.sh"), fixture(sample)}, "basic", old)
		testing.expectf(t, status == 1, "%s: the status is %d, want 1", sample, status)
		kept, kept_err := os.read_entire_file(old, context.allocator)
		defer delete(kept)
		testing.expectf(t, kept_err == nil, "%s: cannot read %s", sample, old)
		testing.expectf(t, string(kept) == "old\n", "%s: %s was changed", sample, old)
	}
	names := names_in(dir)
	defer delete_names(names)
	testing.expect_value(t, len(names), len(samples))
}

@(test)
test_scan_fails_when_the_analyzer_fails_or_cannot_be_started :: proc(t: ^testing.T) {
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)
	output := fmt.tprintf("%s/out.jsonl", dir)

	// An analyzer that exits with status 3 after half a line, and one that is not there, and one that
	// is no program, and one that is a directory.
	Case :: struct {
		name:     string,
		analyzer: string,
		args:     []string,
	}
	cases := [?]Case {
		{"exit status 3", "/bin/sh", {fake("fail.sh")}},
		{"missing", "/no/such/analyzer", {}},
		{"not executable", fixture("golden/basic.jsonl"), {}},
		{"a directory", fixture("golden"), {}},
		{"no analyzer", "", {}},
	}
	for entry in cases {
		status := scan(t, entry.analyzer, entry.args, "basic", output)
		testing.expectf(t, status == 1, "%s: the status is %d, want 1", entry.name, status)
		testing.expectf(t, !os.exists(output), "%s: %s was written", entry.name, output)
	}
	names := names_in(dir)
	defer delete_names(names)
	testing.expect_value(t, len(names), 0)
}

@(test)
test_scan_fails_when_the_output_cannot_be_written :: proc(t: ^testing.T) {
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)

	// The analysis is fine; the directory of the output file is not there.
	output := fmt.tprintf("%s/no/such/directory/out.jsonl", dir)
	status := scan(
		t,
		"/bin/sh",
		{fake("stream.sh"), fixture("golden/basic.jsonl")},
		"basic",
		output,
	)
	testing.expectf(t, status == 1, "the status is %d, want 1", status)
	testing.expect(t, !os.exists(output), "the output was written")
}

// ---- --select, which names a node of the analysis ----

@(test)
test_a_node_is_found_by_its_id :: proc(t: ^testing.T) {
	data, read_error := os.read_entire_file(fixture("golden/basic.jsonl"), context.allocator)
	defer delete(data)
	if !testing.expectf(t, read_error == nil, "cannot read the fixture: %v", read_error) {
		return
	}
	s, err, ok := snapshot.read(data)
	defer snapshot.destroy(&s)
	if !testing.expectf(t, ok, "%v", err) {
		return
	}
	testing.expect(t, len(s.nodes) > 10, "the fixture should have more than ten nodes")

	// A linear scan is the oracle for the search of has_node, for every ID and for IDs around it.
	probes := make([dynamic]string, context.temp_allocator)
	for node in s.nodes {
		append(&probes, node.id)
		append(&probes, strings.concatenate({node.id, "x"}, context.temp_allocator))
		append(&probes, node.id[:len(node.id) - 1])
	}
	append(&probes, "", "go:", "~", "\x00", "go:example.com/basic#NoSuch")
	found := 0
	for probe in probes {
		want := false
		for node in s.nodes {
			want ||= node.id == probe
		}
		found += 1 if want else 0
		testing.expectf(
			t,
			has_node(s, probe) == want,
			"has_node(%q) is %v, want %v",
			probe,
			!want,
			want,
		)
	}
	testing.expect_value(t, found, len(s.nodes))
	testing.expect(t, !has_node(snapshot.Snapshot{}, "go:example.com/basic"), "an empty snapshot")
}

@(test)
test_the_message_for_an_unknown_select_names_the_id :: proc(t: ^testing.T) {
	testing.expect_value(
		t,
		select_message("go:example.com/basic#NoSuch"),
		`--select: no node has the ID "go:example.com/basic#NoSuch"`,
	)
	testing.expect_value(t, select_message("a\"b"), `--select: no node has the ID "a\"b"`)
}

// Runs the open command with a --select, on the Go fixture module `module`. It is only used for
// selections that no node has, which end the command before a window opens. Returns its status, or
// -1 when the command line could not be planned.
@(private = "file")
open_selecting :: proc(
	t: ^testing.T,
	analyzer: string,
	analyzer_args: []string,
	module, output, select: string,
) -> int {
	options := Options {
		dir             = strings.concatenate({GO_FIXTURES, module}, context.temp_allocator),
		analyzer        = analyzer,
		analyzer_args   = analyzer_args,
		timeout_seconds = 120,
		output          = output,
		select          = select,
		width           = WINDOW_WIDTH_DEFAULT,
		height          = WINDOW_HEIGHT_DEFAULT,
	}
	request, err := plan_analysis(options, "", "/")
	defer destroy_request(&request)
	if !testing.expectf(t, err == nil, "unexpected error %v", err) {
		return -1
	}
	return open_command(options, request)
}

@(test)
test_open_refuses_an_unknown_select_before_it_writes_the_output :: proc(t: ^testing.T) {
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)

	args := []string{fake("stream.sh"), fixture("golden/basic.jsonl")}
	missing := "go:example.com/basic#NoSuch"

	// No file yet: none is written.
	fresh := fmt.tprintf("%s/fresh.jsonl", dir)
	status := open_selecting(t, "/bin/sh", args, "basic", fresh, missing)
	testing.expect_value(t, status, EXIT_USAGE)
	testing.expectf(t, !os.exists(fresh), "%s was written", fresh)

	// A file that was there stays as it was.
	old := fmt.tprintf("%s/old.jsonl", dir)
	testing.expectf(t, os.write_entire_file(old, "old\n") == nil, "cannot write %s", old)
	status = open_selecting(t, "/bin/sh", args, "basic", old, missing)
	testing.expect_value(t, status, EXIT_USAGE)
	kept, kept_err := os.read_entire_file(old, context.allocator)
	defer delete(kept)
	testing.expectf(t, kept_err == nil, "cannot read %s", old)
	testing.expectf(t, string(kept) == "old\n", "%s was changed", old)

	names := names_in(dir)
	defer delete_names(names)
	testing.expect_value(t, len(names), 1)
}

@(private = "file")
Golden_Case :: struct {
	name:   string, // the file in fixtures/snapshots/golden, without .jsonl
	module: string, // the directory in fixtures/go
	args:   []string,
}

// The cases of plugins/go-analyzer/golden_test.go (goldenCases): each runs the analyzer on a fixture
// module with explicit flags, so the output does not depend on the machine.
@(private = "file")
LINUX_AMD64 :: []string{"-goos", "linux", "-goarch", "amd64"}

@(test)
test_scan_with_the_go_analyzer_writes_the_golden_snapshots :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 300 * time.Second)
	analyzer, found := analyzer_build(t, "the golden snapshots")
	if !found {
		return
	}
	defer delete(analyzer)
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)

	cases := [?]Golden_Case {
		{"basic", "basic", LINUX_AMD64},
		{
			"basic-windows",
			"basic",
			{"-goos", "windows", "-goarch", "arm64", "-tags", "zeta,alpha"},
		},
		{"broken", "broken", LINUX_AMD64},
		{"calls", "calls", LINUX_AMD64},
		{"toonew", "toonew", LINUX_AMD64},
		{"vendored", "vendored", LINUX_AMD64},
	}
	for entry in cases {
		output := fmt.tprintf("%s/%s.jsonl", dir, entry.name)
		status := scan(t, analyzer, entry.args, entry.module, output)
		// broken and toonew have error diagnostics, and scan still exits 0.
		testing.expectf(t, status == 0, "%s: the status is %d, want 0", entry.name, status)

		golden := fixture(fmt.tprintf("golden/%s.jsonl", entry.name))
		want, want_err := os.read_entire_file(golden, context.allocator)
		defer delete(want)
		testing.expectf(t, want_err == nil, "cannot read %s", golden)
		got, got_err := os.read_entire_file(output, context.allocator)
		defer delete(got)
		testing.expectf(t, got_err == nil, "%s: cannot read the output: %v", entry.name, got_err)
		testing.expectf(
			t,
			bytes.equal(got, want),
			"%s: the output has %d bytes and differs from the %d bytes of %s",
			entry.name,
			len(got),
			len(want),
			golden,
		)
	}
}

@(test)
test_scan_stops_an_analyzer_that_does_not_finish_within_the_timeout :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 120 * time.Second)
	// The sleeper is a script run by /bin/sh, but the test is part of the checks of the analyzer's
	// stop protocol, so it is skipped with the others.
	analyzer, found := analyzer_build(t, "the timeout")
	if !found {
		return
	}
	delete(analyzer)
	dir, dir_ok := make_scan_dir(t)
	if !dir_ok {
		return
	}
	defer remove_scan_dir(dir)
	output := fmt.tprintf("%s/out.jsonl", dir)

	start := time.tick_now()
	status := scan(t, "/bin/sh", {fake("sleep_cooperative.sh")}, "basic", output, 1)
	elapsed := time.tick_since(start)
	testing.expectf(t, status == 1, "the status is %d, want 1", status)
	testing.expectf(t, !os.exists(output), "%s was written", output)
	// 1 second of timeout, and the sleeper stops at SIGTERM; the grace period of 10 seconds is not used.
	testing.expectf(t, elapsed < 8 * time.Second, "the scan took %v", elapsed)
	testing.expectf(t, elapsed >= 1 * time.Second, "the scan took only %v", elapsed)
}
