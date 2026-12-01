package main

import "../renderer"
import "../snapshot"
import "core:os"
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
	return parse_args(args, WORK)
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
	testing.expect_value(t, len(SCRIPT_NAMES), 4)
	testing.expect_value(t, SCRIPT_NAMES[0], "smoke")
	testing.expect_value(t, SCRIPT_NAMES[1], "pick")
	panel, tour := false, false
	for name in SCRIPT_NAMES {
		panel ||= name == "panel"
		tour ||= name == "tour"
	}
	testing.expect(t, panel, "panel is one of the scripts")
	testing.expect(t, tour, "tour is one of the scripts")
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
test_the_usage_names_the_commands_and_every_flag :: proc(t: ^testing.T) {
	usage := usage_text()
	defer delete(usage)
	for want in ([?]string{"yggdra view <file>", "yggdra help", "--frames", "--screenshot", "--script", "--out-dir", "--width", "--height", "--max-seconds", "--view", "--select", "smoke", "pick", "panel", "tour", "exit"}) {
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
