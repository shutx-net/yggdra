// Runs an analyzer as a child process (docs/contract.md, "Process"; docs/initial-plan.md §5).
//
// The package knows nothing of any language: it starts the command it is given,
// reads the standard output and the standard error concurrently, and stops the
// process when it must not go on. What it may import is a rule of
// docs/core.md#packages, which tools/corecheck checks.
//
// The analyzer's output is untrusted, so what is kept of it is bounded: the
// standard output by `stdout_limit`, the standard error by its last `stderr_keep`
// bytes. A run never ends without the process having been reaped, and it ends
// within the timeout, the grace period, and the drain period, plus the time that
// a killed process needs to die.
package plugin

import "base:runtime"
import "core:c"
import "core:os"
import "core:sys/posix"
import "core:time"

DEFAULT_TIMEOUT :: 600 * time.Second
// Longer than the 5 seconds that go/packages waits between interrupting `go list`
// and killing it, so that the Go analyzer stops its own children before it is
// killed.
DEFAULT_GRACE :: 10 * time.Second
DEFAULT_DRAIN :: 1 * time.Second
DEFAULT_STDERR_KEEP :: 64 * 1024
// The default stream size of the contract. Callers pass the limit of their reader.
DEFAULT_STDOUT_LIMIT :: 1 << 30

// The limits of a run. A zero value is a real value (a timeout of zero stops the
// process at once), so a caller changes a field of DEFAULT_OPTIONS.
Options :: struct {
	timeout:      time.Duration, // from the start until the stop sequence begins
	grace:        time.Duration, // from SIGTERM until SIGKILL
	drain:        time.Duration, // from the exit until the pipes must have ended
	stdout_limit: int, // bytes of standard output that are kept
	stderr_keep:  int, // bytes of standard error that are kept, the last ones
}

DEFAULT_OPTIONS :: Options {
	timeout      = DEFAULT_TIMEOUT,
	grace        = DEFAULT_GRACE,
	drain        = DEFAULT_DRAIN,
	stdout_limit = DEFAULT_STDOUT_LIMIT,
	stderr_keep  = DEFAULT_STDERR_KEEP,
}

// How a run ended. When several things went wrong, the first of Output_Too_Large
// and Timed_Out decides, then Output_Left_Open, then Read_Failed.
Outcome :: enum {
	Exited, // the process exited; Result.success and Result.exit_code say how
	Start_Failed, // nothing ran; Result.start_error says why
	Timed_Out, // the timeout passed and the process was stopped
	Output_Too_Large, // standard output passed stdout_limit and the process was stopped
	Output_Left_Open, // the process exited, but a pipe stayed open for longer than the drain period
	Read_Failed, // a pipe could not be read, or its data could not be stored
}

// The signal that ended a stop sequence.
Stop :: enum {
	None, // the process was never signalled
	Terminated, // SIGTERM was enough
	Killed, // SIGKILL was needed
}

Result :: struct {
	outcome:        Outcome,
	stopped:        Stop,
	exit_code:      int, // the exit status, or the signal number of a process that died of one
	success:        bool, // the process exited with status 0
	stdout:         []byte,
	stderr:         []byte, // the last stderr_keep bytes
	stderr_dropped: int, // the bytes of standard error before those
	start_error:    os.Error,
	elapsed:        time.Duration,
	allocator:      runtime.Allocator, // allocated stdout and stderr; destroy_result frees them with it
}

// Starts argv and waits for it. argv[0] must be an absolute path: the design does
// not search PATH for the analyzer. The arguments reach the process as given. Its
// standard input is /dev/null; its environment and working directory are the
// caller's.
run :: proc(argv: []string, options := DEFAULT_OPTIONS, allocator := context.allocator) -> Result {
	started := time.tick_now()
	result := Result {
		allocator = allocator,
	}
	if argv_error := check_argv(argv); argv_error != nil {
		start_failed(&result, argv_error)
	} else if child, start_error := start(argv); start_error != nil {
		start_failed(&result, start_error)
	} else {
		child := child
		supervise(&child, options, started, &result)
	}
	result.elapsed = time.tick_since(started)
	return result
}

// Frees what run allocated and clears the result.
destroy_result :: proc(r: ^Result) {
	delete(r.stdout, r.allocator)
	delete(r.stderr, r.allocator)
	r^ = {}
}

// Whether the process exited with status 0 and nothing else went wrong.
succeeded :: proc(r: Result) -> bool {
	return r.outcome == .Exited && r.success
}

// The longest that run waits for anything before it looks at the clock and at the
// process again. It bounds how late an exit that no pipe shows is noticed.
@(private)
POLL_SLICE :: 50 * time.Millisecond
@(private)
READ_SIZE :: 64 * 1024

// One of the child's two output pipes: the read end that the parent holds.
@(private)
Pipe :: struct {
	file: ^os.File,
	open: bool, // false once the end of the output was read or reading failed
}

// A running child and the read ends of its standard output (0) and standard error (1).
@(private)
Child :: struct {
	process: os.Process,
	pipes:   [2]Pipe,
}

// Says why argv cannot be started, before anything is. os.process_start searches
// PATH for a name without a slash. The design forbids that for the analyzer, so
// argv[0] must be an absolute path.
@(private)
check_argv :: proc(argv: []string) -> os.Error {
	if len(argv) == 0 {
		return os.General_Error.Invalid_Command
	}
	if !os.is_absolute_path(argv[0]) {
		return os.General_Error.Invalid_Path
	}
	return nil
}

@(private)
start_failed :: proc(result: ^Result, error: os.Error) {
	result.outcome = .Start_Failed
	result.start_error = error
}

// Starts argv with its standard output and standard error on two new pipes. Its
// standard input is /dev/null (os.process_start's default for none), and its
// environment and working directory are the caller's.
@(private)
start :: proc(argv: []string) -> (child: Child, error: os.Error) {
	out_r, out_w := os.pipe() or_return
	err_r, err_w, err_error := os.pipe()
	if err_error != nil {
		os.close(out_r)
		os.close(out_w)
		return {}, err_error
	}

	process, start_error := os.process_start({command = argv, stdout = out_w, stderr = err_w})
	// The child has its own copies. Whatever process_start returned, the parent
	// must not keep a write end, or the read ends never see the end of the output.
	os.close(out_w)
	os.close(err_w)
	if start_error != nil {
		os.close(out_r)
		os.close(err_r)
		return {}, start_error
	}
	child = Child {
		process = process,
		pipes   = {{file = out_r, open = true}, {file = err_r, open = true}},
	}
	return child, nil
}

// Reads the child's output until the process has exited and both pipes have ended,
// stopping the process when it must not go on, and fills the result.
@(private)
supervise :: proc(child: ^Child, options: Options, started: time.Tick, result: ^Result) {
	watch := Watch {
		child = child,
		options = options,
		started = started,
		stdout = make([dynamic]byte, result.allocator),
		stderr = Tail {
			data = make([dynamic]byte, result.allocator),
			keep = max(options.stderr_keep, 0),
		},
	}
	buffer: [READ_SIZE]byte
	for {
		wait, done := watch_plan(&watch)
		if done {
			break
		}
		if !watch.exited && !child.pipes[0].open && !child.pipes[1].open {
			// Both pipes have ended; only the exit is left to wait for.
			watch_reap(&watch, wait)
			continue
		}

		ready := poll_pipes(child.pipes, wait)
		for i in 0 ..< len(child.pipes) {
			if ready[i] {
				watch_read(&watch, i, buffer[:])
			}
		}
		if !watch.exited {
			watch_reap(&watch, 0)
		}
	}
	os.close(child.pipes[0].file)
	os.close(child.pipes[1].file)
	watch_finish(&watch, result)
}

// What supervise knows about a run.
@(private)
Watch :: struct {
	child:       ^Child,
	options:     Options,
	started:     time.Tick,
	stdout:      [dynamic]byte, // at most options.stdout_limit bytes
	stderr:      Tail,
	stop:        Stopper,
	state:       os.Process_State, // valid once exited
	exited:      bool, // the process has been reaped
	exit_time:   time.Duration, // when the exit was seen, counted from the start of the run
	left_open:   bool, // a pipe was still open when the drain period ended
	read_failed: bool,
}

// Decides what the loop waits for next. While the process runs, that is the stop
// sequence. Once it has exited, the pipes get the drain period to end: what the
// process wrote is in them, and so may be what a process of its own wrote that still
// holds them. Returns how long to wait at most, and done when nothing is left to
// wait for.
@(private)
watch_plan :: proc(watch: ^Watch) -> (wait: time.Duration, done: bool) {
	now := time.tick_since(watch.started)
	if !watch.exited {
		wait = stop_advance(&watch.stop, watch.child.process, watch.options, now)
		return min(wait, POLL_SLICE), false
	}
	if !watch.child.pipes[0].open && !watch.child.pipes[1].open {
		return 0, true
	}
	remaining := watch.options.drain - (now - watch.exit_time)
	if remaining <= 0 {
		watch.left_open = true
		return 0, true
	}
	return min(remaining, POLL_SLICE), false
}

// Looks for the exit of the process, waiting up to `timeout` for it.
@(private)
watch_reap :: proc(watch: ^Watch, timeout: time.Duration) {
	watch.state, watch.exited = reap(watch.child.process, timeout)
	if watch.exited {
		watch.exit_time = time.tick_since(watch.started)
	}
}

// Begins the stop sequence if the process is still there to be stopped.
@(private)
watch_stop :: proc(watch: ^Watch) {
	if !watch.exited {
		stop_request(&watch.stop, watch.child.process, time.tick_since(watch.started))
	}
}

// Reads what is ready on pipe `i` (0 is standard output, 1 standard error) into
// its buffer, using `buffer` as the scratch space.
@(private)
watch_read :: proc(watch: ^Watch, i: int, buffer: []byte) {
	pipe := &watch.child.pipes[i]
	n, read_error := os.read(pipe.file, buffer)
	failed := false
	if n > 0 {
		if i == 0 {
			failed = !watch_keep_stdout(watch, buffer[:n])
		} else {
			tail_append(&watch.stderr, buffer[:n])
		}
	}
	switch read_error {
	case nil:
	case .EOF, .Broken_Pipe:
		pipe.open = false
	case:
		pipe.open = false
		failed = true
	}
	if failed {
		watch.read_failed = true
		watch_stop(watch)
	}
}

// Keeps the standard output up to the limit. More than that is the end of the run:
// the rest is dropped, and the process is stopped. Returns false when the bytes
// could not be stored.
@(private)
watch_keep_stdout :: proc(watch: ^Watch, data: []byte) -> bool {
	room := max(watch.options.stdout_limit - len(watch.stdout), 0)
	_, append_error := append(&watch.stdout, ..data[:min(len(data), room)])
	if len(data) > room {
		stop_cause(&watch.stop, .Output_Too_Large)
		watch_stop(watch)
	}
	return append_error == nil
}

// Puts what the run found into the result. The first thing that went wrong decides
// the outcome: Output_Too_Large or Timed_Out, whichever came first, then
// Output_Left_Open, then Read_Failed.
@(private)
watch_finish :: proc(watch: ^Watch, result: ^Result) {
	tail_trim(&watch.stderr)
	switch {
	case watch.stop.cause != .Exited:
		result.outcome = watch.stop.cause
	case watch.left_open:
		result.outcome = .Output_Left_Open
	case watch.read_failed:
		result.outcome = .Read_Failed
	}
	result.stopped = watch.stop.stopped
	result.stdout = watch.stdout[:]
	result.stderr = watch.stderr.data[:]
	result.stderr_dropped = watch.stderr.dropped
	// The verdict is the process's own: a process that died of a signal has
	// success = false and the signal number as its exit_code.
	result.success = watch.state.success
	result.exit_code = watch.state.exit_code
}

// The stop sequence: SIGTERM, then SIGKILL when the process is still there after
// the grace period.
@(private)
Stopper :: struct {
	stopped: Stop,
	began:   time.Duration, // when SIGTERM was sent, counted from the start of the run
	cause:   Outcome, // the first of Timed_Out and Output_Too_Large; Exited while neither happened
}

// Records why the run went wrong, unless it went wrong before.
@(private)
stop_cause :: proc(stop: ^Stopper, cause: Outcome) {
	if stop.cause == .Exited {
		stop.cause = cause
	}
}

// Begins the stop sequence unless it has begun. The process must not have been
// reaped: its pid may be another process's by then.
@(private)
stop_request :: proc(stop: ^Stopper, process: os.Process, now: time.Duration) {
	if stop.stopped != .None {
		return
	}
	_ = os.process_terminate(process)
	stop.stopped = .Terminated
	stop.began = now
}

// Takes the stop sequence as far as `now` calls for: begins it when the timeout has
// passed, and kills the process when the grace period has passed. Returns how long
// it may be before the sequence has to be looked at again. The process must not
// have been reaped.
@(private)
stop_advance :: proc(
	stop: ^Stopper,
	process: os.Process,
	options: Options,
	now: time.Duration,
) -> time.Duration {
	if stop.stopped == .None && now >= options.timeout {
		stop_cause(stop, .Timed_Out)
		stop_request(stop, process, now)
	}
	switch stop.stopped {
	case .None:
		return options.timeout - now
	case .Terminated:
		if now - stop.began < options.grace {
			return stop.began + options.grace - now
		}
		_ = os.process_kill(process)
		stop.stopped = .Killed
	case .Killed:
	}
	return POLL_SLICE
}

// Waits up to `timeout` for data or the end of the data on an open pipe, and says
// which pipes have something to read. An interrupted wait reports nothing ready.
@(private)
poll_pipes :: proc(pipes: [2]Pipe, timeout: time.Duration) -> (ready: [2]bool) {
	fds: [2]posix.pollfd
	owner: [2]int
	count := 0
	for pipe, i in pipes {
		if pipe.open {
			fds[count] = {
				fd     = posix.FD(os.fd(pipe.file)),
				events = {.IN},
			}
			owner[count] = i
			count += 1
		}
	}
	// poll counts whole milliseconds. Rounding up keeps a short wait from becoming
	// a poll that returns at once.
	milliseconds := c.int((timeout + time.Millisecond - 1) / time.Millisecond)
	if count == 0 || posix.poll(&fds[0], posix.nfds_t(count), milliseconds) <= 0 {
		return
	}
	for k in 0 ..< count {
		ready[owner[k]] = fds[k].revents != {}
	}
	return
}

// The last `keep` bytes of a stream that may be far longer, and how many bytes came
// before them.
@(private)
Tail :: struct {
	data:    [dynamic]byte,
	keep:    int,
	dropped: int,
}

@(private)
tail_append :: proc(tail: ^Tail, bytes: []byte) {
	append(&tail.data, ..bytes)
	// Trimming only when twice the size to keep is held copies each byte at most
	// once more.
	if len(tail.data) > 2 * tail.keep {
		tail_trim(tail)
	}
}

// Drops everything but the last `keep` bytes.
@(private)
tail_trim :: proc(tail: ^Tail) {
	extra := len(tail.data) - tail.keep
	if extra <= 0 {
		return
	}
	copy(tail.data[:], tail.data[extra:])
	resize(&tail.data, tail.keep)
	tail.dropped += extra
}

// Looks for the exit of the process and waits up to `timeout` for it. Once it is
// seen, the process is reaped and its handle is closed, so a reaped process must
// never be waited for or signalled again: its pid may be reused.
//
// A wait that fails for another reason than the timeout leaves the state
// undetermined (the child may have been reaped by someone else). That counts as an
// exit without success, with the exit code -1, so that a broken wait cannot make
// the caller wait for ever.
@(private)
reap :: proc(
	process: os.Process,
	timeout: time.Duration,
) -> (
	state: os.Process_State,
	reaped: bool,
) {
	wait_error: os.Error
	state, wait_error = os.process_wait(process, timeout)
	if wait_error == nil {
		return state, true
	}
	if wait_error == os.General_Error.Timeout {
		return state, false
	}
	return os.Process_State{pid = process.pid, exited = true, exit_code = -1}, true
}
