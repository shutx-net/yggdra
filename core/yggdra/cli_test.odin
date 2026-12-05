package main

import "../renderer"
import "../snapshot"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

// Odin compiles a package's _test.odin files into the package itself, so everything here that is
// not a test is private to the file, and importers do not see it.
//
// These tests open no window. They read the command line from lists of strings and the snapshot
// fixtures from the repository; the working directory is passed in, never read or changed.

// The repository's snapshot fixtures. #directory is the absolute directory of this file, so the
// tests find them from any working directory.
@(private = "file")
FIXTURES :: #directory + "../../fixtures/snapshots/"

@(private = "file")
WORK :: "/work/dir"

@(private = "file")
parse :: proc(args: ..string) -> (Command, Options, Maybe(Usage_Error)) {
	// The options may refer to the arguments (the tail after `--`), which must outlive this call:
	// the copy lives as long as the test.
	own := slice.clone(args, context.temp_allocator)
	return parse_args(own, WORK)
}

@(private = "file")
usage_error_message :: proc(err: Maybe(Usage_Error)) -> string {
	if e, has_error := err.?; has_error {
		return e.message
	}
	return ""
}

@(test)
test_view_with_a_file_has_the_defaults :: proc(t: ^testing.T) {
	command, options, err := parse("view", "fixtures/snapshots/golden/basic.jsonl")
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, command, Command.View)
	// The file stays as given: it is named in messages as the user typed it.
	testing.expect_value(t, options.file, "fixtures/snapshots/golden/basic.jsonl")
	testing.expect_value(t, options.frames, 0)
	testing.expect_value(t, options.screenshot, "")
	testing.expect_value(t, options.script, "")
	testing.expect_value(t, options.out_dir, "")
	testing.expect_value(t, options.width, i32(1280))
	testing.expect_value(t, options.height, i32(800))
	testing.expect_value(t, options.max_seconds, 0.0)
	testing.expect_value(t, options.preset, renderer.Camera_Preset.Top_Down)
	testing.expect_value(t, options.select, "")
}

@(test)
test_frames_run_under_a_watchdog_that_the_user_may_change :: proc(t: ^testing.T) {
	for args in ([?][]string{{"view", "f.jsonl", "--frames", "300"}, {"view", "f.jsonl", "--frames=300"}, {"view", "f.jsonl", "-frames", "300"}, {"view", "--frames", "300", "f.jsonl"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
		testing.expect_value(t, command, Command.View)
		testing.expect_value(t, options.file, "f.jsonl")
		testing.expect_value(t, options.frames, 300)
		testing.expect_value(t, options.max_seconds, 60.0)
	}

	_, options, err := parse("view", "f.jsonl", "--frames", "5", "--max-seconds", "2.5")
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, options.max_seconds, 2.5)

	// An interactive run has no limit unless the user asks for one.
	_, limited, limited_err := parse("view", "f.jsonl", "--max-seconds", "7")
	defer destroy_options(&limited)
	testing.expectf(t, limited_err == nil, "unexpected error %v", limited_err)
	testing.expect_value(t, limited.frames, 0)
	testing.expect_value(t, limited.max_seconds, 7.0)
}

@(test)
test_the_paths_of_the_outputs_are_made_absolute :: proc(t: ^testing.T) {
	Case :: struct {
		given, want: string,
	}
	cases := [?]Case {
		{"shot.png", "/work/dir/shot.png"},
		{"sub/shot.png", "/work/dir/sub/shot.png"},
		{"sub/../shot.png", "/work/dir/shot.png"},
		{"./shot.png", "/work/dir/shot.png"},
		{"/tmp/x/shot.png", "/tmp/x/shot.png"},
		{"/tmp/x/../y/shot.png", "/tmp/y/shot.png"},
	}
	for entry in cases {
		_, options, err := parse("view", "f.jsonl", "--frames", "2", "--screenshot", entry.given)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%s: unexpected error %v", entry.given, err)
		testing.expect_value(t, options.screenshot, entry.want)

		_, scripted, scripted_err := parse(
			"view",
			"f.jsonl",
			"--script",
			"smoke",
			"--out-dir",
			entry.given,
		)
		defer destroy_options(&scripted)
		testing.expectf(
			t,
			scripted_err == nil,
			"%s: unexpected error %v",
			entry.given,
			scripted_err,
		)
		testing.expect_value(t, scripted.out_dir, entry.want)
	}
	// The snapshot's own path is not touched.
	_, options, _ := parse("view", "../x/f.jsonl", "--frames", "2", "--screenshot", "s.png")
	defer destroy_options(&options)
	testing.expect_value(t, options.file, "../x/f.jsonl")
}

@(test)
test_a_script_needs_an_output_directory_and_has_the_watchdog :: proc(t: ^testing.T) {
	for name in SCRIPT_NAMES {
		command, options, err := parse("view", "f.jsonl", "--script", name, "--out-dir", "out")
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%s: unexpected error %v", name, err)
		testing.expect_value(t, command, Command.View)
		testing.expect_value(t, options.script, name)
		testing.expect_value(t, options.out_dir, "/work/dir/out")
		testing.expect_value(t, options.frames, 0)
		testing.expect_value(t, options.max_seconds, 60.0)
	}
	testing.expect_value(t, len(SCRIPT_NAMES), 6)
	testing.expect_value(t, SCRIPT_NAMES[0], "smoke")
	testing.expect_value(t, SCRIPT_NAMES[1], "pick")
	testing.expect_value(t, SCRIPT_NAMES[len(SCRIPT_NAMES) - 1], "bench") // bench is last
	panel, tour, calls, bench := false, false, false, false
	for name in SCRIPT_NAMES {
		panel ||= name == "panel"
		tour ||= name == "tour"
		calls ||= name == "calls"
		bench ||= name == "bench"
	}
	testing.expect(t, panel, "panel is one of the scripts")
	testing.expect(t, tour, "tour is one of the scripts")
	testing.expect(t, calls, "calls is one of the scripts")
	testing.expect(t, bench, "bench is one of the scripts")
}

@(test)
test_the_window_size_is_in_range :: proc(t: ^testing.T) {
	_, options, err := parse("view", "f.jsonl", "--width", "640", "--height=480")
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, options.width, i32(640))
	testing.expect_value(t, options.height, i32(480))

	for edge in ([?]string{"64", "16384"}) {
		_, edge_options, edge_err := parse("view", "f.jsonl", "--width", edge, "--height", edge)
		defer destroy_options(&edge_options)
		testing.expectf(t, edge_err == nil, "%s: unexpected error %v", edge, edge_err)
	}
	for flag in ([?]string{"--width", "--height"}) {
		for value in ([?]string{"63", "16385", "0", "-1", "x"}) {
			command, bad, bad_err := parse("view", "f.jsonl", flag, value)
			defer destroy_options(&bad)
			testing.expectf(t, bad_err != nil, "%s %s was accepted", flag, value)
			testing.expect_value(t, command, Command.None)
			if flag == "--width" || flag == "--height" {
				message := usage_error_message(bad_err)
				testing.expectf(
					t,
					strings.contains(message, flag[2:]),
					"%s %s: the message %q does not name the flag",
					flag,
					value,
					message,
				)
			}
		}
	}
}

@(test)
test_the_view_flag_chooses_the_preset :: proc(t: ^testing.T) {
	_, flat, flat_err := parse("view", "f.jsonl", "--view", "2d")
	defer destroy_options(&flat)
	testing.expectf(t, flat_err == nil, "unexpected error %v", flat_err)
	testing.expect_value(t, flat.preset, renderer.Camera_Preset.Top_Down)

	_, solid, solid_err := parse("view", "f.jsonl", "--view", "3d")
	defer destroy_options(&solid)
	testing.expectf(t, solid_err == nil, "unexpected error %v", solid_err)
	testing.expect_value(t, solid.preset, renderer.Camera_Preset.Orbit)

	for bad in ([?]string{"4d", "3D", "top", "2"}) {
		command, options, err := parse("view", "f.jsonl", "--view", bad)
		defer destroy_options(&options)
		testing.expectf(t, err != nil, "--view %s was accepted", bad)
		testing.expect_value(t, command, Command.None)
		testing.expect(
			t,
			strings.contains(usage_error_message(err), "--view"),
			"the message names the flag",
		)
	}
}

@(test)
test_select_takes_a_node_id :: proc(t: ^testing.T) {
	_, options, err := parse("view", "f.jsonl", "--select", "go:example.com/basic#Pair.Swap")
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, options.select, "go:example.com/basic#Pair.Swap")
	_, joined, joined_err := parse("view", "f.jsonl", "--select=a b")
	defer destroy_options(&joined)
	testing.expectf(t, joined_err == nil, "unexpected error %v", joined_err)
	testing.expect_value(t, joined.select, "a b")
}

@(test)
test_a_bad_command_line_is_a_usage_error :: proc(t: ^testing.T) {
	Case :: struct {
		args:     []string,
		contains: string, // what the message must name
	}
	cases := [?]Case {
		{{}, "no command"},
		{{"frobnicate"}, "frobnicate"},
		{{"--frames", "3"}, "--frames"},
		{{"view"}, "snapshot file"},
		{{"view", "a.jsonl", "b.jsonl"}, "b.jsonl"},
		{{"view", "a.jsonl", "--no-such-flag"}, "no-such-flag"},
		{{"view", "a.jsonl", "--no-such-flag=1"}, "no-such-flag"},
		{{"view", "a.jsonl", "--frames", "0"}, "--frames"},
		{{"view", "a.jsonl", "--frames", "-4"}, "--frames"},
		{{"view", "a.jsonl", "--frames", "abc"}, "frames"},
		{{"view", "a.jsonl", "--frames"}, "frames"},
		{{"view", "a.jsonl", "--screenshot", "s.png"}, "--screenshot needs --frames"},
		{{"view", "a.jsonl", "--script", "smoke"}, "--script needs --out-dir"},
		{{"view", "a.jsonl", "--out-dir", "d"}, "--out-dir needs --script"},
		{
			{"view", "a.jsonl", "--script", "smoke", "--out-dir", "d", "--frames", "3"},
			"--script and --frames",
		},
		{{"view", "a.jsonl", "--script", "nope", "--out-dir", "d"}, "nope"},
		{{"view", "a.jsonl", "--max-seconds", "0"}, "--max-seconds"},
		{{"view", "a.jsonl", "--max-seconds", "-3"}, "--max-seconds"},
		{{"view", "a.jsonl", "--frames", "2", "--screenshot", "a'b.png"}, "single quote"},
		{{"view", "a.jsonl", "--script", "smoke", "--out-dir", "a'b"}, "single quote"},
	}
	for entry in cases {
		command, options, err := parse_args(entry.args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err != nil, "%v was accepted", entry.args)
		testing.expectf(t, command == .None, "%v: the command is %v", entry.args, command)
		message := usage_error_message(err)
		testing.expectf(
			t,
			strings.contains(message, entry.contains),
			"%v: the message %q does not contain %q",
			entry.args,
			message,
			entry.contains,
		)
	}
}

@(test)
test_help_is_not_an_error :: proc(t: ^testing.T) {
	for args in ([?][]string{{"help"}, {"-h"}, {"--help"}, {"-help"}, {"view", "-h"}, {"view", "--help"}, {"view", "f.jsonl", "--help"}, {"view", "f.jsonl", "--frames", "3", "-h"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
		testing.expectf(t, command == .Help, "%v: the command is %v", args, command)
	}
}

@(test)
test_version_is_not_an_error :: proc(t: ^testing.T) {
	// Like help, version reads nothing after its own word: whatever follows is not checked.
	for args in ([?][]string{{"version"}, {"--version"}, {"-version"}, {"version", "extra"}, {"--version", "view", "--frames", "x"}, {"-version", "--", "-h"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
		testing.expectf(t, command == .Version, "%v: the command is %v", args, command)
	}
}

@(test)
test_the_version_line_names_the_program_and_the_release :: proc(t: ^testing.T) {
	line := version_line()
	defer delete(line)
	testing.expect_value(
		t,
		line,
		strings.concatenate({"yggdra ", version(), "\n"}, context.temp_allocator),
	)
	testing.expect(t, strings.has_prefix(line, "yggdra 0."), "a release of the 0.x series")
	testing.expect(t, strings.has_suffix(line, "\n"), "the line ends with a line feed")
	testing.expect(
		t,
		strings.count(line, "\n") == 1,
		"one line only: the trailing white space of VERSION is cut",
	)
}

// While the reader accepts only schema_version 0, a release is of the 0.x series (docs/contract.md,
// Snapshots Kept Outside the Repository), and VERSION is `0.<n>.<n>`.
@(test)
test_the_version_is_of_the_0_x_series_while_the_schema_is_0 :: proc(t: ^testing.T) {
	if snapshot.SCHEMA_VERSION != 0 {
		return // the rule below is only for schema_version 0
	}
	number := version()
	parts := strings.split(number, ".", context.temp_allocator)
	if !testing.expectf(t, len(parts) == 3, "VERSION is %q: want 0.<n>.<n>", number) {
		return
	}
	testing.expectf(t, parts[0] == "0", "VERSION is %q: the major number is 0", number)
	for part in parts[1:] {
		digits := part != ""
		for c in part {
			digits &&= c >= '0' && c <= '9'
		}
		testing.expectf(t, digits, "VERSION is %q: %q is not a number", number, part)
	}
}

@(test)
test_the_usage_names_the_commands_and_every_flag :: proc(t: ^testing.T) {
	usage := usage_text()
	defer delete(usage)
	for want in ([?]string{"yggdra view <file>", "yggdra help", "yggdra version", "--frames", "--screenshot", "--script", "--out-dir", "--width", "--height", "--max-seconds", "--view", "--select", "smoke", "pick", "panel", "tour", "calls", "bench (needs", "exit"}) {
		testing.expectf(
			t,
			strings.contains(usage, want),
			"the usage does not contain %q:\n%s",
			want,
			usage,
		)
	}
	testing.expect(t, strings.has_suffix(usage, "\n"), "the usage ends with a line feed")
}

@(test)
test_a_rejected_snapshot_is_named_with_its_path_line_and_rule :: proc(t: ^testing.T) {
	Case :: struct {
		file, rule: string,
		line:       int,
	}
	cases := [?]Case {
		{"duplicate-edge.jsonl", "duplicate-edge", 6},
		{"invalid-utf8.jsonl", "invalid-utf8", 6},
		{"truncated-no-complete.jsonl", "truncated", 7},
	}
	for entry in cases {
		path := strings.concatenate({FIXTURES, "invalid/", entry.file})
		defer delete(path)
		_, err, file_err, ok := snapshot.load_file(path)
		testing.expectf(t, !ok && file_err == nil, "%s was accepted or unreadable", entry.file)
		text := format_snapshot_error(path, err)
		defer delete(text)
		prefix := strings.concatenate(
			{"yggdra: ", path, ":", itoa(entry.line), ": ", entry.rule, ": "},
		)
		defer delete(prefix)
		testing.expectf(
			t,
			strings.has_prefix(text, prefix),
			"got %q, want the prefix %q",
			text,
			prefix,
		)
		if len(text) >= len(prefix) {
			testing.expect_value(t, text[len(prefix):], err.message)
		}
		testing.expect(t, len(err.message) > 0, "the message is not empty")
		testing.expect(t, !strings.contains(text, "\n"), "the message is one line")
	}
}

@(private = "file")
itoa :: proc(value: int) -> string {
	buffer: [20]byte
	text := buffer[:]
	n := value
	i := len(text)
	for {
		i -= 1
		text[i] = byte('0' + n % 10)
		n /= 10
		if n == 0 {
			break
		}
	}
	return strings.clone(string(text[i:]), context.temp_allocator)
}

@(test)
test_an_unreadable_snapshot_is_named_with_its_path_and_reason :: proc(t: ^testing.T) {
	path := strings.concatenate({FIXTURES, "no-such-directory/no-such-file.jsonl"})
	defer delete(path)
	_, _, file_err, ok := snapshot.load_file(path)
	testing.expect(t, !ok && file_err != nil, "the file does not exist")
	text := format_file_error(path, file_err)
	defer delete(text)
	prefix := strings.concatenate({"yggdra: cannot read ", path, ": "})
	defer delete(prefix)
	testing.expectf(
		t,
		strings.has_prefix(text, prefix),
		"got %q, want the prefix %q",
		text,
		prefix,
	)
	testing.expectf(t, len(text) > len(prefix), "got %q, which gives no reason", text)
	testing.expect(t, !strings.contains(text, "\n"), "the message is one line")
	if len(text) >= len(prefix) {
		testing.expect_value(t, os.error_string(file_err), text[len(prefix):])
	}
}

// ---- open and scan ----

@(private = "file")
same_strings :: proc(got, want: []string) -> bool {
	if len(got) != len(want) {
		return false
	}
	for text, i in got {
		if text != want[i] {
			return false
		}
	}
	return true
}

@(test)
test_the_command_line_is_split_at_the_first_double_dash :: proc(t: ^testing.T) {
	Case :: struct {
		args:  []string,
		own:   []string,
		rest:  []string,
		found: bool,
	}
	cases := [?]Case {
		{{}, {}, {}, false},
		{{"open", "d"}, {"open", "d"}, {}, false},
		{{"open", "d", "--", "-goos", "linux"}, {"open", "d"}, {"-goos", "linux"}, true},
		// An empty tail is still a `--`: view refuses it, open and scan pass nothing on.
		{{"open", "d", "--"}, {"open", "d"}, {}, true},
		// Only the first `--` splits; later ones belong to the analyzer.
		{{"open", "d", "--", "a", "--", "b"}, {"open", "d"}, {"a", "--", "b"}, true},
		{{"open", "d", "--", "--", "--"}, {"open", "d"}, {"--", "--"}, true},
		{{"--", "open", "d"}, {}, {"open", "d"}, true},
		{{"--"}, {}, {}, true},
		// What looks like a flag of yggdra stays as it is.
		{
			{"scan", "d", "--output", "x", "--", "--output", "y", "-h"},
			{"scan", "d", "--output", "x"},
			{"--output", "y", "-h"},
			true,
		},
		// A flag that is `--` with something attached is not a separator.
		{{"open", "--=", "d", "---", "x"}, {"open", "--=", "d", "---", "x"}, {}, false},
	}
	for entry in cases {
		own, rest, found := split_at_double_dash(entry.args)
		testing.expectf(t, found == entry.found, "%v: found is %v", entry.args, found)
		testing.expectf(t, same_strings(own, entry.own), "%v: own is %v", entry.args, own)
		testing.expectf(t, same_strings(rest, entry.rest), "%v: the rest is %v", entry.args, rest)
	}
}

@(test)
test_open_with_a_directory_has_the_defaults :: proc(t: ^testing.T) {
	command, options, err := parse("open", "fixtures/go/basic")
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, command, Command.Open)
	// The directory stays as given: it is named in messages as the user typed it.
	testing.expect_value(t, options.dir, "fixtures/go/basic")
	testing.expect_value(t, options.file, "")
	testing.expect_value(t, options.analyzer, "")
	testing.expect_value(t, options.timeout_seconds, 600)
	testing.expect_value(t, options.output, "")
	testing.expect_value(t, len(options.analyzer_args), 0)
	// The flags of the viewer have the defaults of view.
	testing.expect_value(t, options.frames, 0)
	testing.expect_value(t, options.screenshot, "")
	testing.expect_value(t, options.script, "")
	testing.expect_value(t, options.out_dir, "")
	testing.expect_value(t, options.width, i32(1280))
	testing.expect_value(t, options.height, i32(800))
	testing.expect_value(t, options.max_seconds, 0.0)
	testing.expect_value(t, options.preset, renderer.Camera_Preset.Top_Down)
	testing.expect_value(t, options.select, "")
}

@(test)
test_open_takes_the_analyzer_the_timeout_and_the_output :: proc(t: ^testing.T) {
	for args in ([?][]string{{"open", "d", "--analyzer", "/x/a", "--timeout", "30", "--output", "o.jsonl"}, {"open", "d", "--analyzer=/x/a", "--timeout=30", "--output=o.jsonl"}, {"open", "d", "-analyzer", "/x/a", "-timeout", "30", "-output", "o.jsonl"}, {"open", "--timeout", "30", "--output", "o.jsonl", "d", "--analyzer", "/x/a"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
		testing.expect_value(t, command, Command.Open)
		testing.expect_value(t, options.dir, "d")
		testing.expect_value(t, options.analyzer, "/x/a")
		testing.expect_value(t, options.timeout_seconds, 30)
		// An output is made absolute against the working directory, like the other outputs.
		testing.expect_value(t, options.output, "/work/dir/o.jsonl")
	}

	// The analyzer's path stays as given: resolving it is the job of resolve_analyzer.
	_, relative, relative_err := parse("open", "d", "--analyzer", "../bin/go-analyzer")
	defer destroy_options(&relative)
	testing.expectf(t, relative_err == nil, "unexpected error %v", relative_err)
	testing.expect_value(t, relative.analyzer, "../bin/go-analyzer")

	_, absolute, absolute_err := parse("open", "d", "--output", "/tmp/x/../y.jsonl")
	defer destroy_options(&absolute)
	testing.expectf(t, absolute_err == nil, "unexpected error %v", absolute_err)
	testing.expect_value(t, absolute.output, "/tmp/y.jsonl")
}

@(test)
test_open_takes_the_flags_of_the_viewer :: proc(t: ^testing.T) {
	_, options, err := parse(
		"open",
		"d",
		"--frames",
		"5",
		"--screenshot",
		"s.png",
		"--width",
		"640",
		"--height=480",
		"--view",
		"3d",
		"--select",
		"go:x/y",
		"--max-seconds",
		"2.5",
	)
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, options.frames, 5)
	testing.expect_value(t, options.screenshot, "/work/dir/s.png")
	testing.expect_value(t, options.width, i32(640))
	testing.expect_value(t, options.height, i32(480))
	testing.expect_value(t, options.preset, renderer.Camera_Preset.Orbit)
	testing.expect_value(t, options.select, "go:x/y")
	testing.expect_value(t, options.max_seconds, 2.5)

	// A scripted run has the watchdog of view, and a counted run too.
	_, scripted, scripted_err := parse("open", "d", "--script", "pick", "--out-dir", "shots")
	defer destroy_options(&scripted)
	testing.expectf(t, scripted_err == nil, "unexpected error %v", scripted_err)
	testing.expect_value(t, scripted.script, "pick")
	testing.expect_value(t, scripted.out_dir, "/work/dir/shots")
	testing.expect_value(t, scripted.max_seconds, 60.0)
	_, counted, counted_err := parse("open", "d", "--frames", "60")
	defer destroy_options(&counted)
	testing.expectf(t, counted_err == nil, "unexpected error %v", counted_err)
	testing.expect_value(t, counted.max_seconds, 60.0)
}

@(test)
test_scan_takes_a_directory_and_an_output :: proc(t: ^testing.T) {
	command, options, err := parse("scan", "fixtures/go/basic", "--output", "out/basic.jsonl")
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, command, Command.Scan)
	testing.expect_value(t, options.dir, "fixtures/go/basic")
	testing.expect_value(t, options.output, "/work/dir/out/basic.jsonl")
	testing.expect_value(t, options.analyzer, "")
	testing.expect_value(t, options.timeout_seconds, 600)
	testing.expect_value(t, len(options.analyzer_args), 0)

	_, full, full_err := parse(
		"scan",
		"--output=/tmp/o.jsonl",
		"d",
		"--analyzer",
		"/x/a",
		"--timeout",
		"86400",
	)
	defer destroy_options(&full)
	testing.expectf(t, full_err == nil, "unexpected error %v", full_err)
	testing.expect_value(t, full.dir, "d")
	testing.expect_value(t, full.output, "/tmp/o.jsonl")
	testing.expect_value(t, full.analyzer, "/x/a")
	testing.expect_value(t, full.timeout_seconds, 86400)
}

@(test)
test_the_timeout_is_whole_seconds_from_1_to_86400 :: proc(t: ^testing.T) {
	for value in ([?]string{"1", "2", "600", "86399", "86400"}) {
		for command in ([?]string{"open", "scan"}) {
			_, options, err := parse(command, "d", "--output", "o", "--timeout", value)
			defer destroy_options(&options)
			testing.expectf(
				t,
				err == nil,
				"%s --timeout %s: unexpected error %v",
				command,
				value,
				err,
			)
		}
	}
	for value in ([?]string{"0", "-1", "86401", "1000000", "1.5", "abc", "", "1s", "-0"}) {
		for command in ([?]string{"open", "scan"}) {
			parsed, options, err := parse(command, "d", "--output", "o", "--timeout", value)
			defer destroy_options(&options)
			testing.expectf(t, err != nil, "%s --timeout %q was accepted", command, value)
			testing.expect_value(t, parsed, Command.None)
			testing.expectf(
				t,
				strings.contains(usage_error_message(err), "timeout"),
				"%s --timeout %q: the message %q does not name the flag",
				command,
				value,
				usage_error_message(err),
			)
		}
	}
}

@(test)
test_scan_takes_no_flag_of_the_viewer :: proc(t: ^testing.T) {
	Case :: struct {
		flag, value: string,
	}
	cases := [?]Case {
		{"--frames", "3"},
		{"--screenshot", "s.png"},
		{"--script", "smoke"},
		{"--out-dir", "d"},
		{"--width", "640"},
		{"--height", "480"},
		{"--max-seconds", "3"},
		{"--view", "3d"},
		{"--select", "go:x"},
	}
	for entry in cases {
		command, options, err := parse("scan", "d", "--output", "o", entry.flag, entry.value)
		defer destroy_options(&options)
		testing.expectf(t, err != nil, "scan %s %s was accepted", entry.flag, entry.value)
		testing.expect_value(t, command, Command.None)
		message := usage_error_message(err)
		testing.expectf(
			t,
			strings.contains(message, entry.flag) && strings.contains(message, "scan"),
			"scan %s: the message %q does not name the flag and the command",
			entry.flag,
			message,
		)
	}
}

@(test)
test_view_takes_no_flag_of_the_analyzer :: proc(t: ^testing.T) {
	Case :: struct {
		flag, value: string,
	}
	cases := [?]Case{{"--analyzer", "/x/a"}, {"--timeout", "5"}, {"--output", "o.jsonl"}}
	for entry in cases {
		command, options, err := parse("view", "f.jsonl", entry.flag, entry.value)
		defer destroy_options(&options)
		testing.expectf(t, err != nil, "view %s %s was accepted", entry.flag, entry.value)
		testing.expect_value(t, command, Command.None)
		message := usage_error_message(err)
		testing.expectf(
			t,
			strings.contains(message, entry.flag) && strings.contains(message, "view"),
			"view %s: the message %q does not name the flag and the command",
			entry.flag,
			message,
		)
	}
}

@(test)
test_everything_after_the_double_dash_goes_to_the_analyzer_unchanged :: proc(t: ^testing.T) {
	tails := [?][]string {
		{},
		{"-goos", "linux", "-goarch", "amd64"},
		{"-goos", "windows", "-goarch", "arm64", "-tags", "zeta,alpha"},
		// What looks like a flag of yggdra is still the analyzer's.
		{"--output", "x", "--timeout", "1", "--analyzer", "z", "--frames", "3"},
		{"-h"},
		{"--help"},
		{"--no-such-flag"},
		{"--"},
		{"a", "--", "b"},
		{"a b", "", "--=", "-", "---"},
	}
	for tail in tails {
		for command in ([?]string{"open", "scan"}) {
			args := make([dynamic]string)
			defer delete(args)
			append(&args, command, "d")
			if command == "scan" {
				append(&args, "--output", "o")
			}
			append(&args, "--")
			append(&args, ..tail)

			parsed, options, err := parse_args(args[:], WORK)
			defer destroy_options(&options)
			testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
			testing.expectf(
				t,
				parsed == .Open || parsed == .Scan,
				"%v: the command is %v",
				args,
				parsed,
			)
			testing.expectf(
				t,
				same_strings(options.analyzer_args, tail),
				"%v: the analyzer gets %v",
				args,
				options.analyzer_args,
			)
			// The flags that follow `--` set nothing of yggdra's.
			testing.expect_value(t, options.dir, "d")
			testing.expect_value(t, options.analyzer, "")
			testing.expect_value(t, options.timeout_seconds, 600)
			testing.expect_value(t, options.frames, 0)
			testing.expect_value(t, options.output, "/work/dir/o" if command == "scan" else "")
		}
	}

	// The tail is the command line's own slice: nothing is copied or changed.
	args := [?]string{"open", "d", "--", "-goos", "linux"}
	_, options, err := parse_args(args[:], WORK)
	defer destroy_options(&options)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect_value(t, len(options.analyzer_args), 2)
	if len(options.analyzer_args) == 2 {
		testing.expect(t, raw_data(options.analyzer_args) == raw_data(args[3:]), "a copy was made")
	}
}

@(test)
test_view_takes_no_double_dash :: proc(t: ^testing.T) {
	for args in ([?][]string{{"view", "f.jsonl", "--", "x"}, {"view", "f.jsonl", "--"}, {"view", "--", "f.jsonl"}, {"view", "--"}, {"view", "f.jsonl", "--frames", "3", "--", "-h"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err != nil, "%v was accepted", args)
		testing.expectf(t, command == .None, "%v: the command is %v", args, command)
		message := usage_error_message(err)
		testing.expectf(
			t,
			strings.contains(message, "view") &&
			strings.contains(message, "--") &&
			strings.contains(message, "analyzer"),
			"%v: the message %q does not say that view takes no `--`",
			args,
			message,
		)
	}
}

@(test)
test_a_bad_command_line_of_open_and_scan_is_a_usage_error :: proc(t: ^testing.T) {
	Case :: struct {
		args:     []string,
		contains: string, // what the message must name
	}
	cases := [?]Case {
		{{"open"}, "<dir>"},
		{{"scan"}, "<dir>"},
		{{"scan", "--output", "o"}, "<dir>"},
		{{"open", "--timeout", "5"}, "<dir>"},
		{{"scan", "d"}, "--output"},
		{{"scan", "d", "--analyzer", "/x/a"}, "--output"},
		{{"open", "a", "b"}, "b"},
		{{"scan", "a", "b", "--output", "o"}, "b"},
		{{"open", "d", "--no-such-flag"}, "no-such-flag"},
		{{"open", "d", "--no-such-flag=1"}, "no-such-flag"},
		{{"scan", "d", "--output", "o", "--no-such-flag"}, "no-such-flag"},
		{{"open", "d", "--analyzer"}, "analyzer"},
		{{"open", "d", "--output"}, "output"},
		{{"scan", "d", "--output"}, "output"},
		{{"open", "d", "--timeout"}, "timeout"},
		{{"open", "d", "--screenshot", "s.png"}, "--screenshot needs --frames"},
		{{"open", "d", "--script", "smoke"}, "--script needs --out-dir"},
		{{"open", "d", "--out-dir", "x"}, "--out-dir needs --script"},
		{{"open", "d", "--script", "nope", "--out-dir", "x"}, "nope"},
		{{"open", "d", "--frames", "0"}, "--frames"},
		{{"open", "d", "--width", "63"}, "width"},
		{{"open", "d", "--view", "4d"}, "--view"},
		{{"open", "d", "--max-seconds", "0"}, "--max-seconds"},
		// The usage errors come before anything is run, whatever follows `--`.
		{{"scan", "d", "--", "-goos", "linux"}, "--output"},
		{{"open", "--", "-goos", "linux"}, "<dir>"},
	}
	for entry in cases {
		command, options, err := parse_args(entry.args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err != nil, "%v was accepted", entry.args)
		testing.expectf(t, command == .None, "%v: the command is %v", entry.args, command)
		message := usage_error_message(err)
		testing.expectf(
			t,
			strings.contains(message, entry.contains),
			"%v: the message %q does not contain %q",
			entry.args,
			message,
			entry.contains,
		)
	}
}

@(test)
test_help_of_open_and_scan_is_not_an_error :: proc(t: ^testing.T) {
	for args in ([?][]string{{"open", "-h"}, {"open", "--help"}, {"scan", "--help"}, {"scan", "d", "-h"}, {"open", "d", "--timeout", "3", "--help"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
		testing.expectf(t, command == .Help, "%v: the command is %v", args, command)
	}
	// After `--` a help request belongs to the analyzer.
	for args in ([?][]string{{"open", "d", "--", "-h"}, {"open", "d", "--", "--help"}, {"scan", "d", "--output", "o", "--", "-help"}}) {
		command, options, err := parse_args(args, WORK)
		defer destroy_options(&options)
		testing.expectf(t, err == nil, "%v: unexpected error %v", args, err)
		testing.expectf(
			t,
			command == .Open || command == .Scan,
			"%v: the command is %v",
			args,
			command,
		)
	}
}

// ---- the analyzer and the directory ----

// The repository's Go fixture modules and its root, as absolute directories (with `..` in them).
@(private = "file")
GO_FIXTURES :: #directory + "../../fixtures/go/"

@(private = "file")
REPOSITORY :: #directory + "../.."

@(test)
test_the_analyzer_is_the_explicit_path_or_the_one_next_to_the_executable :: proc(t: ^testing.T) {
	Case :: struct {
		explicit, executable_dir, want: string,
	}
	cases := [?]Case {
		{"/opt/a/analyzer", "/x/bin", "/opt/a/analyzer"},
		{"/opt/a/../b/analyzer", "/x/bin", "/opt/b/analyzer"},
		{"tools/analyzer", "/x/bin", "/work/dir/tools/analyzer"},
		{"./analyzer", "/x/bin", "/work/dir/analyzer"},
		{"../bin/go-analyzer", "/x/bin", "/work/bin/go-analyzer"},
		// A bare name is a file of the working directory: PATH is never searched.
		{"go-analyzer", "/x/bin", "/work/dir/go-analyzer"},
		{"analyzer", "", "/work/dir/analyzer"},
		// Without --analyzer: the analyzer in the directory of the executable.
		{"", "/x/bin", "/x/bin/go-analyzer"},
		{"", "/x/bin/", "/x/bin/go-analyzer"},
		{"", "/x//bin/../bin", "/x/bin/go-analyzer"},
		{"", "/", "/go-analyzer"},
		// Nothing to go by.
		{"", "", ""},
	}
	for entry in cases {
		got := resolve_analyzer(entry.explicit, entry.executable_dir, WORK)
		defer delete(got)
		testing.expectf(
			t,
			got == entry.want,
			"explicit %q, executable directory %q: got %q, want %q",
			entry.explicit,
			entry.executable_dir,
			got,
			entry.want,
		)
		testing.expectf(
			t,
			got == "" || os.is_absolute_path(got),
			"explicit %q, executable directory %q: %q is not an absolute path",
			entry.explicit,
			entry.executable_dir,
			got,
		)
	}
}

@(test)
test_the_directory_is_made_absolute_and_cleaned :: proc(t: ^testing.T) {
	Case :: struct {
		given, want: string,
	}
	cases := [?]Case {
		{"fixtures/go/basic", "/work/dir/fixtures/go/basic"},
		{"./a", "/work/dir/a"},
		{"a/", "/work/dir/a"},
		{"a//b", "/work/dir/a/b"},
		{".", "/work/dir"},
		{"..", "/work"},
		{"a/../b", "/work/dir/b"},
		{"/abs/dir", "/abs/dir"},
		{"/abs/dir/", "/abs/dir"},
		{"/abs/../x", "/x"},
		{"/", "/"},
		// A name that looks like a flag is a directory of the working directory.
		{"-rf", "/work/dir/-rf"},
		{"--output", "/work/dir/--output"},
		{"", ""},
	}
	for entry in cases {
		got := resolve_dir(entry.given, WORK)
		defer delete(got)
		testing.expectf(t, got == entry.want, "%q: got %q, want %q", entry.given, got, entry.want)
	}
}

@(test)
test_the_analyzer_gets_its_arguments_unchanged_and_the_directory_last :: proc(t: ^testing.T) {
	cases := [?][]string {
		{},
		{"-goos", "linux", "-goarch", "amd64"},
		{"--output", "x", "--", "-h", "--timeout", "1"},
		{"", "a b", "--", "-"},
		{"/d"},
	}
	for args in cases {
		argv := analyzer_argv("/opt/analyzer", args, "/work/dir/project")
		defer delete(argv)
		if !testing.expectf(t, len(argv) == len(args) + 2, "%v: argv is %v", args, argv) {
			continue
		}
		testing.expect_value(t, argv[0], "/opt/analyzer")
		testing.expectf(t, same_strings(argv[1:len(argv) - 1], args), "%v: argv is %v", args, argv)
		testing.expect_value(t, argv[len(argv) - 1], "/work/dir/project")
	}

	// The list is the caller's own to change: argv does not alias the arguments.
	args := [?]string{"a", "b"}
	argv := analyzer_argv("/opt/analyzer", args[:], "/d")
	defer delete(argv)
	if testing.expect_value(t, len(argv), 4) {
		argv[1] = "changed"
		testing.expect_value(t, args[0], "a")
	}
}

@(test)
test_a_directory_that_does_not_exist_or_is_a_file_is_refused :: proc(t: ^testing.T) {
	testing.expect_value(t, check_dir(GO_FIXTURES + "basic"), "")
	testing.expect_value(t, check_dir(FIXTURES + "golden"), "")
	testing.expect_value(t, check_dir(FIXTURES + "golden/"), "")
	testing.expect_value(t, check_dir(GO_FIXTURES + "no-such-module"), "no such directory")
	testing.expect_value(t, check_dir(FIXTURES + "golden/basic.jsonl"), "not a directory")
	// Below a file: the system's own reason is given.
	reason := check_dir(FIXTURES + "golden/basic.jsonl/sub")
	testing.expectf(
		t,
		reason != "" && reason != "no such directory" && reason != "not a directory",
		"below a file: the reason is %q",
		reason,
	)
}

@(test)
test_an_analysis_is_planned_from_the_options :: proc(t: ^testing.T) {
	// A directory that is typed relative to the working directory, and the default analyzer.
	typed := Options {
		dir           = "fixtures/go/basic",
		analyzer_args = {"-goos", "linux", "-goarch", "amd64"},
	}
	request, err := plan_analysis(typed, "/x/bin", REPOSITORY)
	defer destroy_request(&request)
	testing.expectf(t, err == nil, "unexpected error %v", err)
	testing.expect(
		t,
		os.is_absolute_path(request.dir) && strings.has_suffix(request.dir, "/fixtures/go/basic"),
		"the directory is absolute and cleaned",
	)
	testing.expectf(t, !strings.contains(request.dir, ".."), "%q is not cleaned", request.dir)
	testing.expect_value(t, request.analyzer, "/x/bin/go-analyzer")
	if testing.expectf(t, len(request.argv) == 6, "argv is %v", request.argv) {
		testing.expect_value(t, request.argv[0], "/x/bin/go-analyzer")
		testing.expect_value(t, request.argv[1], "-goos")
		testing.expect_value(t, request.argv[4], "amd64")
		testing.expect_value(t, request.argv[5], request.dir)
	}

	// An explicit analyzer wins, and the directory may be absolute.
	explicit := Options {
		dir      = GO_FIXTURES + "basic",
		analyzer = "/bin/sh",
	}
	other, other_err := plan_analysis(explicit, "/x/bin", "/work/dir")
	defer destroy_request(&other)
	testing.expectf(t, other_err == nil, "unexpected error %v", other_err)
	testing.expect_value(t, other.analyzer, "/bin/sh")
	testing.expectf(t, len(other.argv) == 2, "argv is %v", other.argv)

	// A directory that cannot be analyzed is a usage error that names it as it was typed.
	Bad_Directory :: struct {
		dir, reason: string,
	}
	bad_directories := [?]Bad_Directory {
		{"no/such/dir", "no such directory"},
		{"fixtures/go/basic/go.mod", "not a directory"},
	}
	for bad in bad_directories {
		missing := Options {
			dir = bad.dir,
		}
		none, none_err := plan_analysis(missing, "/x/bin", REPOSITORY)
		defer destroy_request(&none)
		problem, has_problem := none_err.?
		testing.expectf(t, has_problem, "%s was accepted", bad.dir)
		testing.expectf(
			t,
			strings.contains(problem.message, bad.dir) &&
			strings.contains(problem.message, bad.reason),
			"%s: the message %q does not name the directory and the reason",
			bad.dir,
			problem.message,
		)
		testing.expect_value(t, len(none.argv), 0)
	}

	// No analyzer could be located: the request says so, and analyze reports it.
	lost, lost_err := plan_analysis(typed, "", REPOSITORY)
	defer destroy_request(&lost)
	testing.expectf(t, lost_err == nil, "unexpected error %v", lost_err)
	testing.expect_value(t, lost.analyzer, "")
}

@(test)
test_the_usage_describes_open_scan_and_the_double_dash :: proc(t: ^testing.T) {
	usage := usage_text()
	defer delete(usage)
	for want in ([?]string{"yggdra open <dir>", "yggdra scan <dir>", "yggdra view <file>", "--analyzer", "--timeout", "--output", "--", "unchanged", "600", "86400", "next to the yggdra executable", "PATH"}) {
		testing.expectf(
			t,
			strings.contains(usage, want),
			"the usage does not contain %q:\n%s",
			want,
			usage,
		)
	}
}
