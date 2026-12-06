package main

import "../renderer"
import "../snapshot"
import "core:flags"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"

// The exit statuses.
EXIT_OK :: 0
// The snapshot, the window, a screenshot, an output directory, or an analysis failed, or a window
// was closed before a scripted run ended.
EXIT_FAILURE :: 1
EXIT_USAGE :: 2
EXIT_SCRIPT :: 3 // a check of a script failed
EXIT_WATCHDOG :: 4 // a run took longer than --max-seconds

// The window's size limits, and its default size.
WINDOW_SIZE_MIN :: 64
WINDOW_SIZE_MAX :: 16384
WINDOW_WIDTH_DEFAULT :: 1280
WINDOW_HEIGHT_DEFAULT :: 800

// How long a run of --frames or --script may take before the watchdog stops it, in seconds.
DEFAULT_MAX_SECONDS :: 60.0

// How long an analyzer may run before it is stopped, in whole seconds. The default is the one of
// `go test`, far above the second or two that a module of a few hundred packages takes.
DEFAULT_TIMEOUT_SECONDS :: 600
TIMEOUT_SECONDS_MIN :: 1
TIMEOUT_SECONDS_MAX :: 86400

// The scripts of `view --script`.
SCRIPT_NAMES :: [?]string{"smoke", "pick", "panel", "tour", "calls", "bench"}

Command :: enum {
	None, // nothing was asked for: a usage error
	Help,
	Version,
	View,
	Open,
	Scan,
}

// The flags of the command line, as core:flags reads them. One struct serves every command, so that
// the command line is parsed once; each flag says in its usage which commands take it, and
// validate_flags refuses the others. The defaults say "not given" where a value of the flag's type
// could be a real one.
Flags :: struct {
	path:        string `args:"pos=0" usage:"The snapshot to show (view), or the directory to analyze (open, scan). Give it as an argument without a flag name."`,
	analyzer:    string `usage:"open, scan: The analyzer to run. Default: go-analyzer in the directory of the yggdra executable. PATH is not searched."`,
	timeout:     int `usage:"open, scan: Stop the analyzer after this many seconds, 1 to 86400. Default 600."`,
	output:      string `usage:"scan: The file to write the snapshot to; required. open: Also write the snapshot to this file."`,
	frames:      int `usage:"view, open: Draw this many frames, then exit 0. No input reaches the program."`,
	screenshot:  string `usage:"view, open: Only with --frames: write the last frame to this PNG file."`,
	script:      string `usage:"view, open: Run a built-in script, then exit 0. Needs --out-dir; not with --frames. Scripts: smoke, pick, panel, tour, calls (needs a snapshot with calls edges), bench (needs the same, prints frame times, and takes a larger --max-seconds)."`,
	out_dir:     string `usage:"view, open: Only with --script: the directory for its screenshots, created if missing."`,
	width:       int `usage:"view, open: Window width in pixels, 64 to 16384. Default 1280."`,
	height:      int `usage:"view, open: Window height in pixels, 64 to 16384. Default 800."`,
	max_seconds: f64 `usage:"view, open: Stop a run that takes longer than this, with status 4. Default 60 for --frames and --script, none otherwise."`,
	view:        string `usage:"view, open: The view at the start: 2d (default) or 3d."`,
	select:      string `usage:"view, open: Select the node with this ID and frame the camera on it."`,
}

// What a valid command line asks for.
Options :: struct {
	file:            string, // view: the snapshot, as given, for messages
	frames:          int, // 0 when the run is not limited by a frame count
	screenshot:      string, // absolute, or ""
	script:          string, // "" for none
	out_dir:         string, // absolute, or ""
	width:           i32,
	height:          i32,
	max_seconds:     f64, // 0 for no limit
	preset:          renderer.Camera_Preset,
	select:          string, // a node ID, or ""
	// open and scan.
	dir:             string, // the directory to analyze, as given, for messages
	analyzer:        string, // the analyzer, as given; "" for the one next to the executable
	timeout_seconds: int,
	output:          string, // absolute, or ""
	analyzer_args:   []string, // everything after `--`, as given: a slice of the command line, not owned
}

// Why a command line was refused. The program prints it with the usage and exits with 2.
Usage_Error :: struct {
	message: string,
}

// Splits the command line at the first `--`: what yggdra reads, and what the analyzer gets. Neither
// part is copied. `found` says whether there was a `--`, because an empty tail is still one.
split_at_double_dash :: proc(
	args: []string,
) -> (
	own: []string,
	analyzer_args: []string,
	found: bool,
) {
	for arg, i in args {
		if arg == "--" {
			return args[:i], args[i + 1:], true
		}
	}
	return args, nil, false
}

// Reads the command line (without the program's name). The line is split at the first `--` before
// anything is parsed: what follows goes to the analyzer of `open` and `scan` as it is, even a word
// that looks like a flag of yggdra's, and `view` refuses it. Paths of the screenshot, the output
// directory, and the output file are made absolute against `working_directory`, in `allocator`;
// free them with destroy_options. It reads nothing else and writes nothing. The text of an error
// is in context.temp_allocator.
parse_args :: proc(
	args: []string,
	working_directory: string,
	allocator := context.allocator,
) -> (
	command: Command,
	options: Options,
	err: Maybe(Usage_Error),
) {
	own, analyzer_args, has_separator := split_at_double_dash(args)
	if len(own) == 0 {
		err = Usage_Error{"no command given"}
		return
	}
	which: Command
	switch own[0] {
	case "help", "-h", "--help", "-help":
		return .Help, {}, nil
	case "version", "--version", "-version":
		return .Version, {}, nil
	case "view":
		which = .View
	case "open":
		which = .Open
	case "scan":
		which = .Scan
	case:
		err = Usage_Error{fmt.tprintf("unknown command %q", own[0])}
		return
	}
	if which == .View && has_separator {
		err = Usage_Error {
			"view takes no `--`: what follows it goes to the analyzer, and only open and scan run one",
		}
		return
	}

	// A value that a flag of the type could not have says "not given".
	parsed := Flags {
		timeout     = min(int),
		frames      = min(int),
		width       = min(int),
		height      = min(int),
		max_seconds = math.nan_f64(),
	}
	if parse_error := flags.parse(&parsed, own[1:], .Unix, allocator = context.temp_allocator);
	   parse_error != nil {
		switch problem in parse_error {
		case flags.Help_Request:
			return .Help, {}, nil
		case flags.Parse_Error:
			err = Usage_Error{problem.message}
		case flags.Open_File_Error:
			err = Usage_Error{fmt.tprintf("cannot open %s", problem.filename)}
		case flags.Validation_Error:
			err = Usage_Error{problem.message}
		}
		return
	}

	message := validate_flags(which, parsed)
	if message != "" {
		err = Usage_Error{message}
		return
	}

	result := Options {
		script        = parsed.script,
		select        = parsed.select,
		width         = i32(parsed.width) if parsed.width != min(int) else WINDOW_WIDTH_DEFAULT,
		height        = i32(parsed.height) if parsed.height != min(int) else WINDOW_HEIGHT_DEFAULT,
		preset        = .Orbit if parsed.view == "3d" else .Top_Down,
		analyzer_args = analyzer_args,
	}
	if which == .View {
		result.file = parsed.path
	} else {
		result.dir = parsed.path
		result.analyzer = parsed.analyzer
		result.timeout_seconds =
			parsed.timeout if parsed.timeout != min(int) else DEFAULT_TIMEOUT_SECONDS
	}
	if parsed.frames != min(int) {
		result.frames = parsed.frames
	}
	if !math.is_nan(parsed.max_seconds) {
		result.max_seconds = parsed.max_seconds
	} else if result.frames != 0 || result.script != "" {
		result.max_seconds = DEFAULT_MAX_SECONDS
	}

	// The paths that the program writes to are made absolute.
	Output_Path :: struct {
		flag:     string,
		given:    string,
		absolute: ^string,
	}
	outputs := [?]Output_Path {
		{"--screenshot", parsed.screenshot, &result.screenshot},
		{"--out-dir", parsed.out_dir, &result.out_dir},
		{"--output", parsed.output, &result.output},
	}
	for entry in outputs {
		if entry.given == "" {
			continue
		}
		absolute, absolute_ok := absolute_path(entry.given, working_directory, allocator)
		if !absolute_ok {
			destroy_options(&result, allocator)
			err = Usage_Error{fmt.tprintf("%s: the path cannot be used", entry.flag)}
			return
		}
		entry.absolute^ = absolute
	}
	return which, result, nil
}

// A flag of the command line that was given, for the check of which command takes it.
@(private)
Given_Flag :: struct {
	name:  string,
	given: bool,
}

// The name of the first flag of the list that was given, or "".
@(private)
first_given :: proc(list: []Given_Flag) -> string {
	for flag in list {
		if flag.given {
			return flag.name
		}
	}
	return ""
}

// The first thing that is wrong with the flags of `command`, or "".
@(private)
validate_flags :: proc(command: Command, parsed: Flags) -> string {
	if parsed.path == "" {
		#partial switch command {
		case .Open:
			return "open needs the directory to analyze: yggdra open <dir>"
		case .Scan:
			return "scan needs the directory to analyze: yggdra scan <dir> --output <file>"
		case:
			return "view needs the snapshot file: yggdra view <file>"
		}
	}
	given_timeout := parsed.timeout != min(int)
	given_frames := parsed.frames != min(int)

	// A flag that the command does not take.
	#partial switch command {
	case .View:
		analyzer_flags := [?]Given_Flag {
			{"--analyzer", parsed.analyzer != ""},
			{"--timeout", given_timeout},
			{"--output", parsed.output != ""},
		}
		if name := first_given(analyzer_flags[:]); name != "" {
			return fmt.tprintf(
				"%s is not a flag of view: it belongs to open and scan, which run an analyzer",
				name,
			)
		}
	case .Scan:
		viewer_flags := [?]Given_Flag {
			{"--frames", given_frames},
			{"--screenshot", parsed.screenshot != ""},
			{"--script", parsed.script != ""},
			{"--out-dir", parsed.out_dir != ""},
			{"--width", parsed.width != min(int)},
			{"--height", parsed.height != min(int)},
			{"--max-seconds", !math.is_nan(parsed.max_seconds)},
			{"--view", parsed.view != ""},
			{"--select", parsed.select != ""},
		}
		if name := first_given(viewer_flags[:]); name != "" {
			return fmt.tprintf("%s is not a flag of scan: scan opens no window", name)
		}
		if parsed.output == "" {
			return "scan needs --output <file>: yggdra scan <dir> --output <file>"
		}
	}
	if given_timeout &&
	   (parsed.timeout < TIMEOUT_SECONDS_MIN || parsed.timeout > TIMEOUT_SECONDS_MAX) {
		return fmt.tprintf(
			"--timeout must be a whole number of seconds from %d to %d",
			TIMEOUT_SECONDS_MIN,
			TIMEOUT_SECONDS_MAX,
		)
	}
	if command == .Scan {
		return ""
	}

	// The flags of the viewer, for view and open.
	if given_frames && parsed.frames < 1 {
		return "--frames must be at least 1"
	}
	if parsed.screenshot != "" {
		if !given_frames {
			return "--screenshot needs --frames"
		}
		if strings.contains_rune(parsed.screenshot, '\'') {
			return "--screenshot: the path must not contain a single quote"
		}
	}
	if parsed.script != "" {
		if parsed.out_dir == "" {
			return "--script needs --out-dir"
		}
		if given_frames {
			return "--script and --frames cannot be combined"
		}
		known := false
		for name in SCRIPT_NAMES {
			known ||= name == parsed.script
		}
		if !known {
			return fmt.tprintf(
				"unknown script %q (the scripts are %v)",
				parsed.script,
				SCRIPT_NAMES,
			)
		}
	}
	if parsed.out_dir != "" {
		if parsed.script == "" {
			return "--out-dir needs --script"
		}
		if strings.contains_rune(parsed.out_dir, '\'') {
			return "--out-dir: the path must not contain a single quote"
		}
	}
	for size, i in ([2]int{parsed.width, parsed.height}) {
		if size == min(int) {
			continue
		}
		if size < WINDOW_SIZE_MIN || size > WINDOW_SIZE_MAX {
			return fmt.tprintf(
				"--%s must be %d to %d",
				"width" if i == 0 else "height",
				WINDOW_SIZE_MIN,
				WINDOW_SIZE_MAX,
			)
		}
	}
	if !math.is_nan(parsed.max_seconds) && !(parsed.max_seconds > 0) {
		return "--max-seconds must be greater than 0"
	}
	switch parsed.view {
	case "", "2d", "3d":
	case:
		return fmt.tprintf("--view must be 2d or 3d, not %q", parsed.view)
	}
	return ""
}

// The path made absolute against the working directory and cleaned, without the path having to
// exist.
@(private)
absolute_path :: proc(
	path, working_directory: string,
	allocator: mem.Allocator,
) -> (
	string,
	bool,
) {
	if os.is_absolute_path(path) {
		cleaned, clean_error := os.clean_path(path, allocator)
		return cleaned, clean_error == nil
	}
	joined, join_error := os.join_path({working_directory, path}, context.temp_allocator)
	if join_error != nil {
		return "", false
	}
	cleaned, clean_error := os.clean_path(joined, allocator)
	return cleaned, clean_error == nil
}

// Frees the paths that parse_args made. The analyzer's arguments are the command line's own and
// are not freed.
destroy_options :: proc(options: ^Options, allocator := context.allocator) {
	delete(options.screenshot, allocator)
	delete(options.out_dir, allocator)
	delete(options.output, allocator)
	options^ = {}
}

// The file name of the analyzer that yggdra looks for next to its own executable.
DEFAULT_ANALYZER_NAME :: "go-analyzer"

// What one analysis needs, resolved from the command line.
Request :: struct {
	dir:      string, // the directory to analyze: absolute and cleaned
	analyzer: string, // absolute, or "" when no analyzer could be located
	argv:     []string, // the analyzer, then its arguments, then dir
}

destroy_request :: proc(request: ^Request, allocator := context.allocator) {
	delete(request.dir, allocator)
	delete(request.analyzer, allocator)
	delete(request.argv, allocator)
	request^ = {}
}

// The analyzer to run: the path given with --analyzer, made absolute against the working directory
// (a bare name is a file there, never a program on PATH), or else go-analyzer in the directory of
// the yggdra executable. "" when neither can be told. Free the result with `allocator`.
resolve_analyzer :: proc(
	explicit, executable_dir, working_dir: string,
	allocator := context.allocator,
) -> string {
	given := explicit
	if given == "" {
		if executable_dir == "" {
			return ""
		}
		joined, join_error := os.join_path(
			{executable_dir, DEFAULT_ANALYZER_NAME},
			context.temp_allocator,
		)
		if join_error != nil {
			return ""
		}
		given = joined
	}
	return absolute_or_nothing(given, working_dir, allocator)
}

// The directory to analyze, made absolute against the working directory and cleaned: "" for none.
// The result starts with a slash, so the analyzer can never read it as a flag.
resolve_dir :: proc(dir, working_dir: string, allocator := context.allocator) -> string {
	if dir == "" {
		return ""
	}
	return absolute_or_nothing(dir, working_dir, allocator)
}

@(private)
absolute_or_nothing :: proc(path, working_directory: string, allocator: mem.Allocator) -> string {
	absolute, ok := absolute_path(path, working_directory, allocator)
	if !ok || !os.is_absolute_path(absolute) {
		delete(absolute, allocator)
		return ""
	}
	return absolute
}

// The command line of the analyzer: the analyzer, what the user gave after `--` as it is, and the
// directory last, as the contract requires. A new list that the caller frees.
analyzer_argv :: proc(
	analyzer: string,
	analyzer_args: []string,
	dir: string,
	allocator := context.allocator,
) -> []string {
	argv := make([]string, len(analyzer_args) + 2, allocator)
	argv[0] = analyzer
	copy(argv[1:], analyzer_args)
	argv[len(argv) - 1] = dir
	return argv
}

// Why the directory cannot be analyzed, or "" when it is a directory.
check_dir :: proc(dir: string) -> string {
	info, stat_error := os.stat(dir, context.temp_allocator)
	if stat_error != nil {
		if stat_error == os.General_Error.Not_Exist {
			return "no such directory"
		}
		return fmt.tprintf("cannot be read: %s", os.error_string(stat_error))
	}
	if info.type != .Directory {
		return "not a directory"
	}
	return ""
}

// Resolves what the options of `open` and `scan` name: the directory (a usage error when it cannot
// be analyzed), the analyzer (not checked here: analyze does that), and the analyzer's argv. The
// two directories are the program's own, passed in so that this reads nothing of the process.
plan_analysis :: proc(
	options: Options,
	executable_dir, working_dir: string,
	allocator := context.allocator,
) -> (
	request: Request,
	err: Maybe(Usage_Error),
) {
	dir := resolve_dir(options.dir, working_dir, allocator)
	if dir == "" {
		err = Usage_Error{fmt.tprintf("%s: the path cannot be used", options.dir)}
		return
	}
	if reason := check_dir(dir); reason != "" {
		delete(dir, allocator)
		err = Usage_Error{fmt.tprintf("%s: %s", options.dir, reason)}
		return
	}
	analyzer := resolve_analyzer(options.analyzer, executable_dir, working_dir, allocator)
	request = Request {
		dir      = dir,
		analyzer = analyzer,
		argv     = analyzer_argv(analyzer, options.analyzer_args, dir, allocator),
	}
	return
}

// The text of `yggdra help`: the commands and the flags.
usage_text :: proc(allocator := context.allocator) -> string {
	builder := strings.builder_make(allocator)
	strings.write_string(
		&builder,
		`usage: yggdra <command> [flags]

commands:
  yggdra open <dir>                  Analyze a directory and show its package import graph.
  yggdra scan <dir> --output <file>  Analyze a directory and save the snapshot. Opens no window.
  yggdra view <file>                 Show the package import graph of a saved snapshot, in 2d and in 3d.
  yggdra version                     Print the version.
  yggdra help                        Print this text.

open and scan run an analyzer: the one given with --analyzer, or else go-analyzer, which must lie
next to the yggdra executable (in its directory). PATH and configuration directories are never
searched. The analyzer gets what follows -- on the command line, unchanged, and then <dir>, made
absolute, as its last argument:

  yggdra open <dir> [flags] -- <analyzer flags>...

yggdra reads none of it, so a word after -- that looks like one of the flags below is the analyzer's.
view takes no --. The analyzer's flags are described by the analyzer. It runs with the environment of
yggdra and no standard input, and its output is checked before anything is saved or shown.

The flags (the directory or the file of the command is the argument without a flag name):

`,
	)
	flags.write_usage(strings.to_writer(&builder), Flags, "yggdra <command>", .Unix)
	strings.write_string(
		&builder,
		`
Without --frames and --script, view and open run until you close the window. Escape does not close
it. A --frames or --script run takes no input from the keyboard or the mouse.

open keeps no snapshot unless --output is given. scan writes the analyzer's output unchanged, and
exits 0 also when the snapshot has error diagnostics: it says so in the summary line it prints.

The exit status is 0 on success; 1 when the snapshot, the window, a screenshot, or the output
directory failed, when the window was closed before a --frames or --script run ended, or, for open
and scan, when the analyzer could not run, did not finish within --timeout, exited with a status
other than 0, or wrote an invalid snapshot; 2 for a bad command line; 3 when a check of a script
failed; and 4 when a run took longer than --max-seconds.
`,
	)
	return strings.to_string(builder)
}

// `yggdra: <path>:<line>: <rule>: <message>`, for a snapshot that the reader rejected.
format_snapshot_error :: proc(
	path: string,
	err: snapshot.Error,
	allocator := context.allocator,
) -> string {
	return fmt.aprintf(
		"yggdra: %s:%d: %s: %s",
		path,
		err.line,
		snapshot.rule_name(err.rule),
		err.message,
		allocator = allocator,
	)
}

// `yggdra: cannot read <path>: <reason>`, for a snapshot file that could not be read.
format_file_error :: proc(path: string, err: os.Error, allocator := context.allocator) -> string {
	return fmt.aprintf(
		"yggdra: cannot read %s: %s",
		path,
		os.error_string(err),
		allocator = allocator,
	)
}
