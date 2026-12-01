package main

import "../plugin"
import "../snapshot"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"

// What yggdra says about a finished run, and the status of the program when the run is not an
// analysis that can be used: "" and 0 for a run whose process exited with status 0 and whose
// stream the reader accepted (`read_err` is nil). Otherwise one line `yggdra: ...` and 1. The
// first thing that went wrong decides, in the order of the run: how it ended, then the stream. The
// core does not interpret an analyzer's exit status. The text is in context.temp_allocator.
report :: proc(
	analyzer: string,
	result: plugin.Result,
	read_err: Maybe(snapshot.Error),
	timeout_seconds: int,
	stream_limit: int,
) -> (
	message: string,
	status: int,
) {
	line := ""
	switch result.outcome {
	case .Start_Failed:
		line = fmt.tprintf(
			"yggdra: cannot start the analyzer %s: %s",
			analyzer,
			os.error_string(result.start_error),
		)
	case .Timed_Out:
		seconds := "second" if timeout_seconds == 1 else "seconds"
		line = fmt.tprintf(
			"yggdra: the analyzer did not finish within %d %s and %s",
			timeout_seconds,
			seconds,
			stop_text(result.stopped),
		)
	case .Output_Too_Large:
		line = fmt.tprintf(
			"yggdra: the analyzer's output exceeded the limit of %d bytes and it %s",
			stream_limit,
			stop_text(result.stopped),
		)
	case .Output_Left_Open:
		line = "yggdra: the analyzer's output stayed open after it exited: a process that it started still holds it"
	case .Read_Failed:
		line = "yggdra: the analyzer's output could not be read"
	case .Exited:
		if !result.success {
			line = fmt.tprintf("yggdra: the analyzer exited with status %d", result.exit_code)
		} else if problem, invalid := read_err.?; invalid {
			line = fmt.tprintf(
				"yggdra: the analyzer's output is invalid: line %d: %s: %s",
				problem.line,
				snapshot.rule_name(problem.rule),
				problem.message,
			)
		}
	}
	if line == "" {
		return "", EXIT_OK
	}
	return line, EXIT_FAILURE
}

// How the stop sequence ended, as part of a sentence about the analyzer.
@(private)
stop_text :: proc(stopped: plugin.Stop) -> string {
	if stopped == .Killed {
		return "had to be killed"
	}
	return "was stopped"
}

// `1 error`, `2 errors`, `0 errors`. The text is in context.temp_allocator.
@(private)
counted_noun :: proc(count: int, noun: string) -> string {
	return fmt.tprintf("%d %s%s", count, noun, "" if count == 1 else "s")
}

// The line that says what a snapshot holds: its counts, and that the analysis is incomplete when an
// error diagnostic says that part of the source could not be loaded. The text is in
// context.temp_allocator.
summary :: proc(s: snapshot.Snapshot) -> string {
	errors, warnings := 0, 0
	for diagnostic in s.diagnostics {
		switch diagnostic.severity {
		case .Error:
			errors += 1
		case .Warning:
			warnings += 1
		}
	}
	text := fmt.tprintf(
		"yggdra: %s, %s, %s, %s",
		counted_noun(len(s.nodes), "node"),
		counted_noun(len(s.edges), "edge"),
		counted_noun(errors, "error"),
		counted_noun(warnings, "warning"),
	)
	if errors > 0 {
		text = fmt.tprintf("%s; the analysis is incomplete", text)
	}
	return text
}

// What yggdra copies to its own stderr of the analyzer's: the last bytes that the run kept, as text
// that ends in a line. The analyzer's stderr may carry text of the analyzed code, and a terminal
// obeys the control sequences that it is sent, so control characters (the line feed and the tab
// excepted), the C1 controls, and bytes that are not UTF-8 are shown as `?`. When bytes before the
// kept ones were dropped, a first line says so. The text is in context.temp_allocator.
stderr_text :: proc(stderr: []byte, dropped: int) -> string {
	builder := strings.builder_make(context.temp_allocator)
	if dropped > 0 {
		fmt.sbprintfln(
			&builder,
			"yggdra: the first %d bytes of the analyzer's stderr are not shown",
			dropped,
		)
	}
	body_start := len(builder.buf)
	text := string(stderr)
	for i := 0; i < len(text); {
		r, width := utf8.decode_rune_in_string(text[i:])
		switch {
		case r == utf8.RUNE_ERROR && width <= 1:
			strings.write_byte(&builder, '?')
		case r == '\n' || r == '\t':
			strings.write_rune(&builder, r)
		case r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f):
			strings.write_byte(&builder, '?')
		case:
			strings.write_string(&builder, text[i:i + width])
		}
		i += max(width, 1)
	}
	if len(builder.buf) > body_start && builder.buf[len(builder.buf) - 1] != '\n' {
		strings.write_byte(&builder, '\n')
	}
	return strings.to_string(builder)
}

// The line for a request that has no analyzer: neither --analyzer nor the directory of the executable.
NO_ANALYZER_LINE :: "yggdra: no analyzer was given and the directory of the yggdra executable is unknown; pass --analyzer <path>"

// Why the analyzer cannot be started, as the line that yggdra prints, or "" when it is an
// executable file. The check is made before the run, so that the usual mistake (no analyzer built
// next to yggdra) is named with its path and what to do about it. It uses os.stat for the kind of
// file and access(2) with X_OK for the permission of the current user.
analyzer_problem :: proc(analyzer: string) -> string {
	if analyzer == "" {
		return NO_ANALYZER_LINE
	}
	reason := ""
	info, stat_error := os.stat(analyzer, context.temp_allocator)
	switch {
	case stat_error == os.General_Error.Not_Exist:
		reason = "does not exist"
	case stat_error != nil:
		reason = fmt.tprintf("cannot be read: %s", os.error_string(stat_error))
	case info.type != .Regular:
		reason = "is not a file"
	case posix.access(strings.clone_to_cstring(analyzer, context.temp_allocator), {.X_OK}) != .OK:
		reason = "is not executable"
	}
	if reason == "" {
		return ""
	}
	return fmt.tprintf(
		"yggdra: the analyzer %s %s; build it into bin/ next to yggdra, or pass --analyzer <path>",
		analyzer,
		reason,
	)
}

// What a successful analysis leaves: the analyzer's stream as it was written, and the snapshot
// that the reader made of it.
Analysis :: struct {
	stream: []byte, // allocated with context.allocator
	snap:   snapshot.Snapshot,
}

destroy_analysis :: proc(analysis: ^Analysis) {
	delete(analysis.stream)
	snapshot.destroy(&analysis.snap)
	analysis^ = {}
}

// Runs the analyzer of the request and checks what it wrote: the analysis `open` and `scan` have
// in common. It runs to the end before it returns, and nothing else runs in the meantime: the
// callers have opened no window yet. Every line for the user goes to stderr: `analyzing <dir>`,
// then what the analyzer wrote on its stderr (the last bytes of it), and then either the one line
// that says what went wrong, with status 1, or the summary of the snapshot. The environment of the
// analyzer is yggdra's own and its standard input is /dev/null.
//
// The analyzer stops only when it ends on its own, when the timeout passes, or when its output
// grows past the stream size limit: the plugin stops it then (SIGTERM, a grace period, SIGKILL).
analyze :: proc(options: Options, request: Request) -> (analysis: Analysis, status: int) {
	if problem := analyzer_problem(request.analyzer); problem != "" {
		fmt.eprintln(problem)
		return {}, EXIT_FAILURE
	}
	fmt.eprintfln("yggdra: analyzing %s", options.dir)

	run_options := plugin.DEFAULT_OPTIONS
	run_options.timeout = time.Duration(options.timeout_seconds) * time.Second
	run_options.stdout_limit = snapshot.DEFAULT_LIMITS.stream_size
	result := plugin.run(request.argv, run_options)
	defer plugin.destroy_result(&result)

	if text := stderr_text(result.stderr, result.stderr_dropped); text != "" {
		fmt.eprint(text)
	}

	// Only the stream of a process that exited with status 0 is read.
	read_err: Maybe(snapshot.Error)
	snap: snapshot.Snapshot
	if plugin.succeeded(result) {
		read_snap, err, ok := snapshot.read(result.stdout)
		if ok {
			snap = read_snap
		} else {
			read_err = err
		}
	}
	message, report_status := report(
		request.analyzer,
		result,
		read_err,
		options.timeout_seconds,
		run_options.stdout_limit,
	)
	if report_status != EXIT_OK {
		fmt.eprintln(message)
		return {}, report_status
	}
	fmt.eprintln(summary(snap))

	// The stream is the result's no more: it is kept to be saved.
	analysis = Analysis {
		stream = result.stdout,
		snap   = snap,
	}
	result.stdout = nil
	return analysis, EXIT_OK
}

// Whether a node of the snapshot has this ID: a binary search, because the reader sorts the nodes by
// ID, bytewise.
has_node :: proc(s: snapshot.Snapshot, id: string) -> bool {
	lo, hi := 0, len(s.nodes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.nodes[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo < len(s.nodes) && s.nodes[lo].id == id
}

// The usage error for a --select that names no node of the snapshot (without the `yggdra: `). The
// text is in context.temp_allocator.
select_message :: proc(id: string) -> string {
	return fmt.tprintf("--select: no node has the ID %q", id)
}

// Writes the analyzer's stream to `path` through snapshot.write_file, which never leaves a partial
// file, and says so. The stream was validated by the reader before.
save_stream :: proc(path: string, stream: []byte) -> bool {
	if write_error := snapshot.write_file(path, stream); write_error != nil {
		fmt.eprintfln("yggdra: cannot write %s: %s", path, os.error_string(write_error))
		return false
	}
	fmt.eprintfln("yggdra: wrote %s", path)
	return true
}

// The `scan` command: analyzes, and writes the analyzer's stream unchanged to the output file. It
// exits 0 also when the snapshot has error diagnostics, because such a snapshot is valid and the
// summary line says that the analysis is incomplete. Every failure writes no file.
scan_command :: proc(options: Options, request: Request) -> int {
	analysis, status := analyze(options, request)
	if status != EXIT_OK {
		return status
	}
	defer destroy_analysis(&analysis)
	if !save_stream(options.output, analysis.stream) {
		return EXIT_FAILURE
	}
	return EXIT_OK
}

// The `open` command: analyzes, writes the analyzer's stream to --output when that is given, and
// shows the snapshot from memory. The analysis ends before a window exists, and a failed analysis
// opens none. Keeps no snapshot unless --output is given: the viewer is its only user. A --select
// that no node has is refused (status 2) before the file is written, so that a bad command line
// leaves no file. Exits as `view` does once the window is open.
open_command :: proc(options: Options, request: Request) -> int {
	analysis, status := analyze(options, request)
	if status != EXIT_OK {
		return status
	}
	if options.select != "" && !has_node(analysis.snap, options.select) {
		destroy_analysis(&analysis)
		return usage_failure(select_message(options.select))
	}
	if options.output != "" && !save_stream(options.output, analysis.stream) {
		destroy_analysis(&analysis)
		return EXIT_FAILURE
	}
	// The viewer takes over the snapshot, and nothing needs the stream any more.
	delete(analysis.stream)
	return show_snapshot(analysis.snap, options, request.dir)
}
