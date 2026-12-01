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
// The snapshot, the window, a screenshot, or an output directory failed, or a window was closed
// before a scripted run ended.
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

// The scripts of `view --script`.
SCRIPT_NAMES :: [?]string{"smoke", "pick", "panel", "tour"}

Command :: enum {
	None, // nothing was asked for: a usage error
	Help,
	View,
}

// The flags of the command line, as core:flags reads them. The defaults say "not given" where a
// value of the flag's type could be a real one.
Flags :: struct {
	file:        string `args:"pos=0" usage:"The snapshot to show."`,
	frames:      int `usage:"Draw this many frames, then exit 0. No input reaches the program."`,
	screenshot:  string `usage:"Only with --frames: write the last frame to this PNG file."`,
	script:      string `usage:"Run a built-in script, then exit 0. Needs --out-dir; not with --frames. Scripts: smoke, pick, panel, tour."`,
	out_dir:     string `usage:"Only with --script: the directory for its screenshots, created if missing."`,
	width:       int `usage:"Window width in pixels, 64 to 16384. Default 1280."`,
	height:      int `usage:"Window height in pixels, 64 to 16384. Default 800."`,
	max_seconds: f64 `usage:"Stop a run that takes longer than this, with status 4. Default 60 for --frames and --script, none otherwise."`,
	view:        string `usage:"The view at the start: 2d (default) or 3d."`,
	select:      string `usage:"Select the node with this ID and frame the camera on it."`,
}

// What a valid `view` command line asks for.
Options :: struct {
	file:        string, // as given, for messages
	frames:      int, // 0 when the run is not limited by a frame count
	screenshot:  string, // absolute, or ""
	script:      string, // "" for none
	out_dir:     string, // absolute, or ""
	width:       i32,
	height:      i32,
	max_seconds: f64, // 0 for no limit
	preset:      renderer.Camera_Preset,
	select:      string, // a node ID, or ""
}

// Why a command line was refused. The program prints it with the usage and exits with 2.
Usage_Error :: struct {
	message: string,
}

// Reads the command line (without the program's name). Paths of the screenshot and the output
// directory are made absolute against `working_directory`, in `allocator`; free them with
// destroy_options. It reads nothing else and writes nothing. The text of an error is in
// context.temp_allocator.
parse_args :: proc(
	args: []string,
	working_directory: string,
	allocator := context.allocator,
) -> (
	command: Command,
	options: Options,
	err: Maybe(Usage_Error),
) {
	if len(args) == 0 {
		err = Usage_Error{"no command given"}
		return
	}
	switch args[0] {
	case "help", "-h", "--help", "-help":
		return .Help, {}, nil
	case "view":
	case:
		err = Usage_Error{fmt.tprintf("unknown command %q", args[0])}
		return
	}

	// A value that a flag of the type could not have says "not given".
	parsed := Flags {
		frames      = min(int),
		width       = WINDOW_WIDTH_DEFAULT,
		height      = WINDOW_HEIGHT_DEFAULT,
		max_seconds = math.nan_f64(),
	}
	if parse_error := flags.parse(&parsed, args[1:], .Unix, allocator = context.temp_allocator);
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

	message := validate_flags(parsed)
	if message != "" {
		err = Usage_Error{message}
		return
	}

	result := Options {
		file   = parsed.file,
		script = parsed.script,
		select = parsed.select,
		width  = i32(parsed.width),
		height = i32(parsed.height),
		preset = .Orbit if parsed.view == "3d" else .Top_Down,
	}
	if parsed.frames != min(int) {
		result.frames = parsed.frames
	}
	if !math.is_nan(parsed.max_seconds) {
		result.max_seconds = parsed.max_seconds
	} else if result.frames != 0 || result.script != "" {
		result.max_seconds = DEFAULT_MAX_SECONDS
	}
	if parsed.screenshot != "" {
		path, ok := absolute_path(parsed.screenshot, working_directory, allocator)
		if !ok {
			err = Usage_Error{"--screenshot: the path cannot be used"}
			return
		}
		result.screenshot = path
	}
	if parsed.out_dir != "" {
		path, ok := absolute_path(parsed.out_dir, working_directory, allocator)
		if !ok {
			delete(result.screenshot, allocator)
			err = Usage_Error{"--out-dir: the path cannot be used"}
			return
		}
		result.out_dir = path
	}
	return .View, result, nil
}

// The first thing that is wrong with the flags of `view`, or "".
@(private)
validate_flags :: proc(parsed: Flags) -> string {
	given_frames := parsed.frames != min(int)
	if parsed.file == "" {
		return "view needs the snapshot file: yggdra view <file>"
	}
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

destroy_options :: proc(options: ^Options, allocator := context.allocator) {
	delete(options.screenshot, allocator)
	delete(options.out_dir, allocator)
	options^ = {}
}

// The text of `yggdra help`: the commands and the flags of `view`.
usage_text :: proc(allocator := context.allocator) -> string {
	builder := strings.builder_make(allocator)
	strings.write_string(
		&builder,
		`usage: yggdra <command> [flags]

commands:
  yggdra view <file>   Show the package import graph of a snapshot, in 2d and in 3d.
  yggdra help          Print this text.

The flags of view:

`,
	)
	flags.write_usage(strings.to_writer(&builder), Flags, "yggdra view", .Unix)
	strings.write_string(
		&builder,
		`
Without --frames and --script, view runs until you close the window. Escape does not close it.
A --frames or --script run takes no input from the keyboard or the mouse.

The exit status is 0 on success; 1 when the snapshot, the window, a screenshot, or the output
directory failed, or when the window was closed before a --frames or --script run ended; 2 for a
bad command line; 3 when a check of a script failed; and 4 when a run took longer than --max-seconds.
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
