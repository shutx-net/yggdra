// The Phase 1 spike of docs/initial-plan.md, section 9: a raylib window with a 3D demo scene, a
// camera with a 2d and a 3d preset, a Dear ImGui panel, and scripted screenshots. Throwaway
// code: imported by nothing, and not part of core/. See docs/development.md, "Viewer Spike".
package main

import imgui "../../third_party/odin-imgui"
import "core:flags"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

EXIT_OK :: 0
EXIT_FAILURE :: 1 // The window, a screenshot, or the output directory failed
EXIT_USAGE :: 2
EXIT_SCRIPT :: 3
EXIT_WATCHDOG :: 4

WINDOW_TITLE :: "yggdra phase 1 spike"
FIXED_FRAME_TIME :: f32(1.0 / 60.0) // The frame time of -frames and -script runs
DEFAULT_MAX_SECONDS :: 60.0 // The watchdog of -frames and -script runs
WINDOW_SIZE_MIN :: 64
WINDOW_SIZE_MAX :: 16384

Options :: struct {
	frames:      int `usage:"Render this many frames, then exit 0."`,
	screenshot:  string `usage:"Only with -frames: write the last frame to this PNG file."`,
	script:      string `usage:"Run a built-in script, then exit 0. Needs -out-dir. Scripts: smoke, ui."`,
	out_dir:     string `usage:"Only with -script: the directory for its screenshots, created if missing."`,
	width:       int `usage:"Window width in pixels. Default 1280."`,
	height:      int `usage:"Window height in pixels. Default 800."`,
	max_seconds: f64 `usage:"Stop a -frames or -script run that takes longer than this, with status 4. Default 60."`,
	imgui_demo:  bool `usage:"Also show Dear ImGui's demo window."`,
}

// What a valid command line asks for.
Config :: struct {
	frames:      int, // 0 when the run is not limited by a frame count
	screenshot:  string, // Absolute, or ""
	script:      Script,
	has_script:  bool,
	out_dir:     string, // Absolute, or ""
	width:       i32,
	height:      i32,
	max_seconds: f64, // 0 for no limit
	imgui_demo:  bool,
}

main :: proc() {
	os.exit(run(config_from_command_line()))
}

// Parse and check the command line. A bad one prints the usage on stderr and exits with 2,
// before any window exists.
config_from_command_line :: proc() -> Config {
	program := os.base(os.args[0])
	// Sentinels for "not given", since a flag's value cannot say whether it was set.
	options := Options {
		frames      = min(int),
		width       = 1280,
		height      = 800,
		max_seconds = math.nan_f64(),
	}
	if parse_error := flags.parse(&options, os.args[1:], .Odin); parse_error != nil {
		if _, is_help := parse_error.(flags.Help_Request); is_help {
			flags.write_usage(os.to_stream(os.stdout), Options, program)
			os.exit(EXIT_OK)
		}
		flags.print_errors(Options, parse_error, program)
		usage_exit(program, "")
	}

	config: Config
	if options.frames != min(int) {
		if options.frames < 1 {
			usage_exit(program, "-frames must be at least 1")
		}
		config.frames = options.frames
	}
	if options.screenshot != "" {
		if config.frames == 0 {
			usage_exit(program, "-screenshot needs -frames")
		}
		config.screenshot = absolute_path_or_exit(program, "-screenshot", options.screenshot)
	}
	if options.script != "" {
		script, found := script_make(options.script)
		if !found {
			usage_exit(program, fmt.tprintf("unknown script %q", options.script))
		}
		if options.out_dir == "" {
			usage_exit(program, "-script needs -out-dir")
		}
		if config.frames != 0 {
			usage_exit(program, "-script and -frames cannot be combined")
		}
		config.script = script
		config.has_script = true
	}
	if options.out_dir != "" {
		if !config.has_script {
			usage_exit(program, "-out-dir needs -script")
		}
		config.out_dir = absolute_path_or_exit(program, "-out-dir", options.out_dir)
	}
	for size in ([2]int{options.width, options.height}) {
		if size < WINDOW_SIZE_MIN || size > WINDOW_SIZE_MAX {
			usage_exit(
				program,
				fmt.tprintf(
					"-width and -height must be %d to %d",
					WINDOW_SIZE_MIN,
					WINDOW_SIZE_MAX,
				),
			)
		}
	}
	config.width, config.height = i32(options.width), i32(options.height)
	config.imgui_demo = options.imgui_demo
	if !math.is_nan(options.max_seconds) {
		if !(options.max_seconds > 0) {
			usage_exit(program, "-max-seconds must be greater than 0")
		}
		config.max_seconds = options.max_seconds
	} else if config.frames != 0 || config.has_script {
		config.max_seconds = DEFAULT_MAX_SECONDS
	}
	return config
}

usage_exit :: proc(program: string, message: string) -> ! {
	stderr := os.to_stream(os.stderr)
	if message != "" {
		fmt.wprintfln(stderr, "%s: %s", program, message)
	}
	flags.write_usage(stderr, Options, program)
	os.exit(EXIT_USAGE)
}

// The path made absolute against the working directory, without the path having to exist.
// raylib refuses a file name with a single quote, so the program refuses it first.
absolute_path_or_exit :: proc(program, flag, path: string) -> string {
	if strings.contains_rune(path, '\'') {
		usage_exit(program, fmt.tprintf("%s: the path must not contain a single quote", flag))
	}
	if os.is_absolute_path(path) {
		cleaned, clean_error := os.clean_path(path, context.allocator)
		if clean_error != nil {
			usage_exit(program, fmt.tprintf("%s: the path cannot be used", flag))
		}
		return cleaned
	}
	working_directory, directory_error := os.get_working_directory(context.allocator)
	if directory_error != nil {
		usage_exit(program, "the working directory cannot be read")
	}
	joined, join_error := os.join_path({working_directory, path}, context.allocator)
	if join_error != nil {
		usage_exit(program, fmt.tprintf("%s: the path cannot be used", flag))
	}
	return joined
}

// Open the window, run until done, and return the exit status.
run :: proc(config: Config) -> int {
	interactive := config.frames == 0 && !config.has_script

	if config.has_script {
		// make_directory_all reports .Exist when the directory was there already.
		make_error := os.make_directory_all(config.out_dir)
		if make_error != nil && make_error != os.General_Error.Exist {
			fmt.eprintfln("viewer: cannot create %s: %v", config.out_dir, make_error)
			return EXIT_FAILURE
		}
	}

	// Scripted and counted runs do not ask for vsync: a compositor may stop frame callbacks for
	// a window it does not show, and a vsynced swap would then wait for ever.
	window_flags := rl.ConfigFlags{.WINDOW_RESIZABLE, .MSAA_4X_HINT}
	if interactive {
		window_flags += {.VSYNC_HINT}
	}
	rl.SetConfigFlags(window_flags)
	rl.InitWindow(config.width, config.height, WINDOW_TITLE)
	if !rl.IsWindowReady() {
		fmt.eprintln("viewer: the window could not be created")
		return EXIT_FAILURE
	}
	defer rl.CloseWindow()
	rl.SetExitKey(.KEY_NULL) // Escape must not close the program
	if interactive {
		rl.SetTargetFPS(60)
	}

	// The context lives as long as the window. Nothing may be written to the working directory.
	imgui_context := imgui.CreateContext()
	io := imgui.GetIO()
	io.IniFilename = nil
	io.LogFilename = nil
	imgui.CHECKVERSION() // Aborts when the bindings and the library disagree about a struct layout
	fmt.eprintfln("imgui: %s layout check passed", imgui.GetVersion())
	impl_init()
	defer {
		impl_shutdown()
		imgui.DestroyContext(imgui_context)
	}

	scene := scene_make()
	defer scene_destroy(&scene)
	camera := camera_default()
	camera_fit(
		&camera,
		scene.bounds_min,
		scene.bounds_max,
		{f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
	)
	ui := ui_make(config.imgui_demo)
	env := Script_Env {
		camera = &camera,
		scene  = &scene,
		ui     = &ui,
	}
	runner := runner_make(config.script, config.out_dir)

	status := EXIT_OK
	frames := 0
	frame_time_total: time.Duration
	run_start := time.tick_now()
	frame_loop: for {
		if rl.WindowShouldClose() {
			if !interactive {
				fmt.eprintln("viewer: the window was closed before the run ended")
				status = EXIT_FAILURE
			}
			break
		}
		if config.max_seconds > 0 &&
		   time.duration_seconds(time.tick_since(run_start)) > config.max_seconds {
			fmt.eprintfln(
				"viewer: stopped after the %v seconds that -max-seconds allows",
				config.max_seconds,
			)
			status = EXIT_WATCHDOG
			break
		}
		if config.frames > 0 && frames >= config.frames {
			break
		}
		frame_start := time.tick_now()

		input: Input_Frame
		capture_path := ""
		window_size := [2]i32{rl.GetScreenWidth(), rl.GetScreenHeight()}
		switch {
		case interactive:
			input = input_from_raylib()
		case config.has_script:
			runner_status: Runner_Status
			input, capture_path, runner_status = runner_begin_frame(&runner, &env)
			if runner_status != .Running {
				// No frame is drawn when the script ends or fails.
				if runner_status == .Failed {
					status = EXIT_SCRIPT
				}
				break frame_loop
			}
			input.window_size = window_size
			input.delta_time = FIXED_FRAME_TIME
		case:
			input = {
				mouse_pos   = NO_POINTER, // Nothing is hovered
				window_size = window_size,
				delta_time  = FIXED_FRAME_TIME,
			}
			if frames == config.frames - 1 {
				capture_path = config.screenshot
			}
		}

		// Dear ImGui sees every input first. While it wants the pointer or the keyboard, the
		// camera does not.
		impl_new_frame(input, input.delta_time)
		imgui.NewFrame()
		ui_draw(&ui, &camera, scene, input.delta_time)
		imgui.Render()
		camera_input := input
		if io.WantCaptureMouse {
			camera_input.mouse_delta = {}
			camera_input.buttons_down = {}
			camera_input.buttons_pressed = {}
			camera_input.buttons_released = {}
			camera_input.wheel = {}
		}
		if io.WantCaptureKeyboard {
			camera_input.keys_pressed = {}
			camera_input.keys_released = {}
		}

		viewport := [2]f32{f32(input.window_size.x), f32(input.window_size.y)}
		camera_update(&camera, camera_input, viewport)
		raylib_camera := camera_to_raylib(camera)

		rl.BeginDrawing()
		rl.ClearBackground(BACKGROUND_COLOR)
		rl.BeginMode3D(raylib_camera)
		scene_draw(scene, ui.selected)
		rl.EndMode3D()
		scene_draw_labels(scene, raylib_camera)
		draw_overlay(camera.preset, input.delta_time)
		impl_render(imgui.GetDrawData())
		if capture_path != "" {
			if capture_screenshot(capture_path) {
				if config.has_script {
					runner_end_frame(&runner)
				}
			} else {
				fmt.eprintfln("viewer: the screenshot %s was not written", capture_path)
				status = EXIT_FAILURE
			}
		}
		rl.EndDrawing()

		frames += 1
		frame_time_total += time.tick_since(frame_start)
		free_all(context.temp_allocator)
		if status != EXIT_OK {
			break
		}
	}
	return finish(status, frames, frame_time_total)
}

// Print the one summary line and pass the status on.
finish :: proc(status, frames: int, frame_time_total: time.Duration) -> int {
	mean_frame_ms := 0.0
	if frames > 0 {
		mean_frame_ms = time.duration_milliseconds(frame_time_total) / f64(frames)
	}
	fmt.eprintfln("viewer: frames=%d mean_frame_ms=%.2f", frames, mean_frame_ms)
	return status
}

// The overlay lies to the right of the panel.
draw_overlay :: proc(preset: Camera_Preset, delta_time: f32) {
	left :: PANEL_WIDTH + 10
	line := fmt.ctprintf("%s   %.1f ms", camera_preset_name(preset), delta_time * 1000)
	rl.DrawText(line, left + 1, 11, 20, rl.BLACK)
	rl.DrawText(line, left, 10, 20, rl.RAYWHITE)
	hint: cstring = "F2 2d/3d   left drag orbit (3d) or pan (2d)   right drag pan   wheel zoom"
	rl.DrawText(hint, left + 1, 36, 10, rl.BLACK)
	rl.DrawText(hint, left, 35, 10, rl.LIGHTGRAY)
}

// Write the frame drawn so far to path (absolute) and check that the file exists and has content.
// Call it between the last draw call and EndDrawing: under Wayland, the back buffer is undefined
// after the swap, and rlgl's batch must be flushed for the last draw calls to be in it.
capture_screenshot :: proc(path: string) -> bool {
	// A file left by an earlier run must not make a failed capture look like a success.
	_ = os.remove(path)
	DrawRenderBatchActive()
	rl.TakeScreenshot(strings.clone_to_cstring(path, context.temp_allocator))
	info, stat_error := os.stat(path, context.temp_allocator)
	return stat_error == nil && info.size > 0
}
