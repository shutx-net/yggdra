package plugin

import "core:bytes"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// Odin also compiles a package's _test.odin files into a program that imports
// the package. So everything the tests declare except the test procedures
// themselves (which cannot be private) is @(private), and importers do not see
// it.

// The fake analyzers: POSIX shell scripts that the tests run as
// /bin/sh <absolute path of the script> <arguments>. #directory is absolute, so
// the tests find them from any working directory.
@(private)
TESTDATA :: #directory + "testdata/"

@(private)
SH :: "/bin/sh"

// A valid stream, the golden snapshot of the Go analyzer on fixtures/go/basic.
@(private)
GOLDEN_BASIC :: #directory + "../../fixtures/snapshots/golden/basic.jsonl"

// A hanging test fails after this long, so one broken run does not stall the
// whole suite.
@(private)
HANG_LIMIT :: 30 * time.Second

@(private)
read_golden :: proc(t: ^testing.T) -> []byte {
	data, err := os.read_entire_file(GOLDEN_BASIC, context.allocator)
	testing.expect_value(t, err, nil)
	return data
}

@(test)
test_a_successful_run_returns_the_stream :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	want := read_golden(t)
	defer delete(want)

	result := run({SH, TESTDATA + "stream.sh", GOLDEN_BASIC})
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expect_value(t, result.stopped, Stop.None)
	testing.expect_value(t, result.start_error, nil)
	testing.expect(t, result.success, "the process exited with status 0")
	testing.expect_value(t, result.exit_code, 0)
	testing.expect(t, succeeded(result), "succeeded(result)")
	testing.expectf(
		t,
		bytes.equal(result.stdout, want),
		"stdout has %d bytes, want the %d bytes of %s",
		len(result.stdout),
		len(want),
		GOLDEN_BASIC,
	)
	testing.expect_value(t, len(result.stderr), 0)
	testing.expect_value(t, result.stderr_dropped, 0)
}

@(test)
test_arguments_reach_the_process_verbatim :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	// An empty argument, one with a space, and "--" are three arguments each. So
	// is a directory, which only argv[0] has to be absolute for.
	result := run({SH, TESTDATA + "args.sh", "", "a b", "--", TESTDATA})
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expect(t, succeeded(result), "succeeded(result)")
	testing.expect_value(t, string(result.stdout), "[]\n[a b]\n[--]\n[" + TESTDATA + "]\n")
}

@(test)
test_standard_input_is_dev_null :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	// cat copies its standard input, so it only ends if that is /dev/null or closed.
	result := run({SH, TESTDATA + "stdin.sh"})
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expect(t, succeeded(result), "succeeded(result)")
	testing.expect_value(t, len(result.stdout), 0)
}

@(test)
test_a_relative_program_is_not_started :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	dir, dir_err := os.make_directory_temp("", "yggdra-plugin-*", context.allocator)
	testing.expect_value(t, dir_err, nil)
	defer delete(dir)
	defer os.remove_all(dir)
	marker := strings.concatenate({dir, "/ran"})
	defer delete(marker)

	// "sh" has no slash, so os.process_start would search PATH for it, and the
	// script would create the marker. The design does not search PATH for the
	// analyzer: nothing runs.
	result := run({"sh", "-c", `: > "$1"`, "sh", marker})
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Start_Failed)
	testing.expect(t, result.start_error != nil, "start_error says why")
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expect_value(t, len(result.stdout), 0)
	testing.expect(t, !os.exists(marker), "the program ran: it created the marker")
}

@(test)
test_a_failing_exit_status_is_reported :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	result := run({SH, TESTDATA + "fail.sh"})
	defer destroy_result(&result)

	// The run itself worked: the process exited. Whether that was a success is
	// for the caller to see, and the core only distinguishes 0 from the rest.
	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expect_value(t, result.stopped, Stop.None)
	testing.expect(t, !result.success, "the process exited with status 3")
	testing.expect_value(t, result.exit_code, 3)
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expect_value(t, string(result.stdout), "partial line")
	testing.expect_value(t, string(result.stderr), "go-analyzer: boom\n")
}

@(test)
test_a_process_that_dies_of_a_signal_did_not_succeed :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	result := run({SH, TESTDATA + "selfkill.sh"})
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expect_value(t, result.stopped, Stop.None)
	testing.expect(t, !result.success, "a process killed by a signal is not a success")
	testing.expect_value(t, result.exit_code, 9) // the signal number, SIGKILL
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expect_value(t, string(result.stdout), `{"type":"header"`)
}

@(test)
test_standard_error_is_read_while_waiting_and_only_its_tail_is_kept :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	want := read_golden(t)
	defer delete(want)

	// 1 MiB on standard error before the stream. If standard error were not read
	// concurrently, the process would block on its first 64 KiB.
	options := DEFAULT_OPTIONS
	options.stderr_keep = 64 * 1024
	result := run({SH, TESTDATA + "stderr_flood.sh", GOLDEN_BASIC}, options)
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expect(t, succeeded(result), "succeeded(result)")
	testing.expect(t, bytes.equal(result.stdout, want), "the stream is intact")

	// The last 65,536 bytes: all letters e, but for the END that the script wrote
	// last. The START of the first megabyte is among the bytes dropped.
	testing.expect_value(t, len(result.stderr), 64 * 1024)
	testing.expect_value(t, result.stderr_dropped, 1024 * 1024 - 64 * 1024)
	if len(result.stderr) == 64 * 1024 {
		testing.expect_value(t, string(result.stderr[64 * 1024 - 3:]), "END")
		testing.expect_value(t, result.stderr[0], 'e')
	}
}

// The limits of the stop sequence tests, short so that the file runs in seconds.
// The process that these tests start sleeps for 30 seconds, so a stop that does not
// happen shows as a test that takes that long.
@(private)
STOP_OPTIONS :: Options {
	timeout      = 300 * time.Millisecond,
	grace        = 700 * time.Millisecond,
	drain        = 200 * time.Millisecond,
	stdout_limit = DEFAULT_STDOUT_LIMIT,
	stderr_keep  = DEFAULT_STDERR_KEEP,
}

// How long a hung run may take before the test fails, much shorter than the 30
// seconds that the sleepers sleep.
@(private)
STOP_HANG_LIMIT :: 15 * time.Second

@(test)
test_a_process_that_stops_on_sigterm_is_terminated_at_the_timeout :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, STOP_HANG_LIMIT)
	result := run({SH, TESTDATA + "sleep_cooperative.sh"}, STOP_OPTIONS)
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Timed_Out)
	testing.expect_value(t, result.stopped, Stop.Terminated)
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expect(t, !result.success, "a stopped process did not succeed")
	testing.expect_value(t, result.exit_code, 1)
	testing.expectf(
		t,
		result.elapsed >= STOP_OPTIONS.timeout,
		"elapsed %v is before the timeout %v",
		result.elapsed,
		STOP_OPTIONS.timeout,
	)
	testing.expectf(
		t,
		result.elapsed < STOP_OPTIONS.timeout + STOP_OPTIONS.grace,
		"elapsed %v is not within the grace period after the timeout %v",
		result.elapsed,
		STOP_OPTIONS.timeout,
	)
}

@(test)
test_a_process_that_ignores_sigterm_is_killed_after_the_grace_period :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, STOP_HANG_LIMIT)
	result := run({SH, TESTDATA + "sleep_stubborn.sh"}, STOP_OPTIONS)
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Timed_Out)
	testing.expect_value(t, result.stopped, Stop.Killed)
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expect(t, !result.success, "a killed process did not succeed")
	testing.expect_value(t, result.exit_code, 9) // the signal number, SIGKILL
	testing.expectf(
		t,
		result.elapsed >= STOP_OPTIONS.timeout + STOP_OPTIONS.grace,
		"elapsed %v is before the grace period %v after the timeout %v",
		result.elapsed,
		STOP_OPTIONS.grace,
		STOP_OPTIONS.timeout,
	)
	testing.expectf(
		t,
		result.elapsed < STOP_OPTIONS.timeout + STOP_OPTIONS.grace + 2 * time.Second,
		"elapsed %v is far after timeout %v + grace %v",
		result.elapsed,
		STOP_OPTIONS.timeout,
		STOP_OPTIONS.grace,
	)
}

@(test)
test_an_endless_writer_is_stopped_at_the_stdout_limit :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, STOP_HANG_LIMIT)
	// The timeout is far away: a run that ends early ended because of the limit.
	options := STOP_OPTIONS
	options.timeout = 10 * time.Second
	options.stdout_limit = 1000
	result := run({SH, TESTDATA + "endless.sh"}, options)
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Output_Too_Large)
	testing.expect_value(t, result.stopped, Stop.Terminated) // the script dies of SIGTERM
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expect_value(t, len(result.stdout), 1000)
	testing.expectf(
		t,
		result.elapsed < options.timeout / 2,
		"elapsed %v: the run went on towards the timeout %v",
		result.elapsed,
		options.timeout,
	)
}

@(test)
test_a_stream_of_exactly_the_stdout_limit_is_accepted :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	want := read_golden(t)
	defer delete(want)

	options := DEFAULT_OPTIONS
	options.stdout_limit = len(want)
	at_limit := run({SH, TESTDATA + "stream.sh", GOLDEN_BASIC}, options)
	defer destroy_result(&at_limit)
	testing.expect_value(t, at_limit.outcome, Outcome.Exited)
	testing.expect(t, succeeded(at_limit), "a stream of exactly the limit succeeds")
	testing.expect(t, bytes.equal(at_limit.stdout, want), "the stream is intact")

	options.stdout_limit = len(want) - 1
	over_limit := run({SH, TESTDATA + "stream.sh", GOLDEN_BASIC}, options)
	defer destroy_result(&over_limit)
	testing.expect_value(t, over_limit.outcome, Outcome.Output_Too_Large)
	testing.expect(t, !succeeded(over_limit), "a stream one byte over the limit does not")
	testing.expect_value(t, len(over_limit.stdout), len(want) - 1)
}

@(test)
test_a_pipe_held_open_after_the_exit_is_reported_after_the_drain_period :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, STOP_HANG_LIMIT)
	options := STOP_OPTIONS
	options.timeout = 10 * time.Second
	result := run({SH, TESTDATA + "holds_pipe.sh"}, options)
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Output_Left_Open)
	testing.expect_value(t, result.stopped, Stop.None)
	testing.expect(t, result.success, "the process itself exited with status 0")
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expectf(
		t,
		result.elapsed >= options.drain,
		"elapsed %v is before the drain period %v",
		result.elapsed,
		options.drain,
	)
	// The process that holds the pipes lives for 2 seconds: the run did not wait
	// for it.
	testing.expectf(
		t,
		result.elapsed < 1500 * time.Millisecond,
		"elapsed %v: the run waited for the process that holds the pipes",
		result.elapsed,
	)
}

// The tests below run the real Go analyzer. They need a build of it, which the
// environment variable YGGDRA_ANALYZER names by its absolute path, and are skipped
// without it:
//
//	go -C plugins/go-analyzer build -o <path> .
//	env YGGDRA_ANALYZER=<path> odin test core/plugin -vet -strict-style
@(private)
ANALYZER_VARIABLE :: "YGGDRA_ANALYZER"

// The module that the golden snapshot basic.jsonl was made from.
@(private)
BASIC_MODULE :: #directory + "../../fixtures/go/basic"

@(private)
ANALYZER_FLAGS :: []string{"-goos", "linux", "-goarch", "amd64"}

// The path of the analyzer build, or false after saying that the test is skipped.
@(private)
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

@(test)
test_the_go_analyzer_writes_the_golden_stream :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 120 * time.Second)
	analyzer, found := analyzer_build(t, "the golden stream")
	if !found {
		return
	}
	defer delete(analyzer)
	want := read_golden(t)
	defer delete(want)

	argv := make([dynamic]string, context.allocator)
	defer delete(argv)
	append(&argv, analyzer)
	append(&argv, ..ANALYZER_FLAGS)
	append(&argv, BASIC_MODULE)
	result := run(argv[:])
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Exited)
	testing.expectf(
		t,
		succeeded(result),
		"the analyzer failed: exit code %d, stderr %q",
		result.exit_code,
		string(result.stderr),
	)
	testing.expectf(
		t,
		bytes.equal(result.stdout, want),
		"stdout has %d bytes and differs from the %d bytes of %s",
		len(result.stdout),
		len(want),
		GOLDEN_BASIC,
	)
	log.infof(
		"the go analyzer wrote the golden stream (%d bytes) in %v",
		len(result.stdout),
		result.elapsed,
	)
}

@(test)
test_the_go_analyzer_stops_on_sigterm :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 120 * time.Second)
	analyzer, found := analyzer_build(t, "the stop on SIGTERM")
	if !found {
		return
	}
	defer delete(analyzer)

	// The analysis takes a few hundred milliseconds at least. A timeout of 50 ms
	// stops it in the middle, with the default grace period of 10 seconds in which
	// the analyzer has to stop its go commands and exit.
	options := DEFAULT_OPTIONS
	options.timeout = 50 * time.Millisecond
	argv := make([dynamic]string, context.allocator)
	defer delete(argv)
	append(&argv, analyzer)
	append(&argv, ..ANALYZER_FLAGS)
	append(&argv, BASIC_MODULE)
	result := run(argv[:], options)
	defer destroy_result(&result)

	testing.expect_value(t, result.outcome, Outcome.Timed_Out)
	testing.expect_value(t, result.stopped, Stop.Terminated)
	testing.expect(t, !succeeded(result), "!succeeded(result)")
	testing.expectf(
		t,
		result.elapsed < 5 * time.Second,
		"elapsed %v: the analyzer did not stop within the grace period %v",
		result.elapsed,
		options.grace,
	)
	// The Go analyzer handled SIGTERM: it ended with status 1, not as a process that
	// the signal killed (which would show as 15), wrote nothing to stdout, and said
	// why.
	testing.expect_value(t, result.exit_code, 1)
	testing.expect_value(t, len(result.stdout), 0)
	testing.expect_value(t, string(result.stderr), "go-analyzer: interrupted\n")
	log.infof(
		"the go analyzer stopped on SIGTERM %v after the start (timeout %v)",
		result.elapsed,
		options.timeout,
	)
}

@(test)
test_a_program_that_does_not_start_is_a_start_failure :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, HANG_LIMIT)
	missing := run({TESTDATA + "no-such-program"})
	defer destroy_result(&missing)
	testing.expect_value(t, missing.outcome, Outcome.Start_Failed)
	testing.expect(t, missing.start_error != nil, "a missing program: start_error says why")
	testing.expect(t, !succeeded(missing), "a missing program: !succeeded")

	// A directory is not a program either.
	directory := run({TESTDATA})
	defer destroy_result(&directory)
	testing.expect_value(t, directory.outcome, Outcome.Start_Failed)
	testing.expect(t, directory.start_error != nil, "a directory: start_error says why")

	empty := run({})
	defer destroy_result(&empty)
	testing.expect_value(t, empty.outcome, Outcome.Start_Failed)
	testing.expect(t, empty.start_error != nil, "no command: start_error says why")
}
