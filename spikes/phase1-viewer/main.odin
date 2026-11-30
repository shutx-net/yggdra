// The Phase 1 spike of docs/initial-plan.md, section 9: a raylib window with a 3D demo scene or a
// loaded snapshot, a camera with a 2d and a 3d preset, a Dear ImGui panel, scripted screenshots,
// and frame-time measurements. Throwaway code: imported by nothing, and not part of core/. See
// docs/development.md, "Viewer Spike".
package main

import imgui "../../third_party/odin-imgui"
import "core:flags"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"
import "model"
import rl "vendor:raylib"

EXIT_OK :: 0
EXIT_FAILURE :: 1 // The window, a snapshot, a screenshot, or the output directory failed
EXIT_USAGE :: 2
EXIT_SCRIPT :: 3
EXIT_WATCHDOG :: 4

WINDOW_TITLE :: "yggdra phase 1 spike"
FIXED_FRAME_TIME :: f32(1.0 / 60.0) // The frame time of -frames, -script, and -measure runs
DEFAULT_MAX_SECONDS :: 60.0 // The watchdog of -frames and -script runs
WINDOW_SIZE_MIN :: 64
WINDOW_SIZE_MAX :: 16384

Options :: struct {
	frames:      int `usage:"Render this many frames, then exit 0."`,
	screenshot:  string `usage:"Only with -frames: write the last frame to this PNG file."`,
	script:      string `usage:"Run a built-in script, then exit 0. Needs -out-dir. Scripts: smoke, ui (the demo scene), tasks, overview, pick (need -snapshot; tasks needs the x/tools one)."`,
	out_dir:     string `usage:"Only with -script: the directory for its screenshots, created if missing."`,
	width:       int `usage:"Window width in pixels. Default 1280."`,
	height:      int `usage:"Window height in pixels. Default 800."`,
	max_seconds: f64 `usage:"Stop a -frames, -script, or -measure run that takes longer than this, with status 4. Default 60 (not for -measure)."`,
	imgui_demo:  bool `usage:"Also show Dear ImGui's demo window."`,
	snapshot:    string `usage:"Load this snapshot and draw its containment layout instead of the demo scene. A snapshot that fails to load exits 1."`,
	view:        string `usage:"Only with -snapshot: 2d (default) or 3d."`,
	z:           string `usage:"Only with -snapshot: the meaning of the third axis in the 3d view, layer (default) or containment."`,
	select:      string `usage:"Only with -snapshot: select this node ID and frame the camera on it."`,
	task_mode:   bool `usage:"Only with -snapshot: start in task mode (the tree stops at packages, and search leaves out methods)."`,
	stats:       bool `usage:"Only with -snapshot: print the snapshot's statistics and layout hashes as JSON on stdout, open no window, exit 0."`,
	measure:     int `usage:"Only with -snapshot: time this many frames of the fitted overview of each view (after 60 warm-up frames), without vsync, write the report to -report, exit 0."`,
	report:      string `usage:"Only with -measure: the file for the JSON report."`,
}

// What a valid command line asks for.
Config :: struct {
	frames:      int, // 0 when the run is not limited by a frame count
	screenshot:  string, // Absolute, or ""
	script_name: string, // "" for none
	out_dir:     string, // Absolute, or ""
	width:       i32,
	height:      i32,
	max_seconds: f64, // 0 for no limit
	imgui_demo:  bool,
	snapshot:    string, // As given, or ""
	preset:      Camera_Preset,
	meaning:     model.Z_Meaning,
	select_id:   string, // "" for none
	task_mode:   bool,
	stats:       bool,
	measure:     int, // Frames per view, or 0
	report:      string, // Absolute, or ""
}

main :: proc() {
	os.exit(run(config_from_command_line()))
}

// A flag of the command line and whether it was given, for the checks of what goes together.
Given_Flag :: struct {
	given: bool,
	flag:  string,
}

// Parse and check the command line. A bad one prints the usage on stderr and exits with 2,
// before any window exists.
config_from_command_line :: proc() -> Config {
	program := os.base(os.args[0])
	// Sentinels for "not given", since a flag's value cannot say whether it was set.
	options := Options {
		frames      = min(int),
		measure     = min(int),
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
	if options.measure != min(int) {
		if options.measure < 1 {
			usage_exit(program, "-measure must be at least 1")
		}
		config.measure = options.measure
	}
	if options.screenshot != "" {
		if config.frames == 0 {
			usage_exit(program, "-screenshot needs -frames")
		}
		config.screenshot = absolute_path_or_exit(program, "-screenshot", options.screenshot)
	}
	if options.script != "" {
		if options.out_dir == "" {
			usage_exit(program, "-script needs -out-dir")
		}
		if config.frames != 0 {
			usage_exit(program, "-script and -frames cannot be combined")
		}
		config.script_name = options.script
	}
	if options.out_dir != "" {
		if config.script_name == "" {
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

	config.snapshot = options.snapshot
	config.preset = .Top_Down
	config.meaning = .Import_Layer
	switch options.view {
	case "", "2d":
	case "3d":
		config.preset = .Orbit
	case:
		usage_exit(program, fmt.tprintf("-view must be 2d or 3d, not %q", options.view))
	}
	switch options.z {
	case "", "layer":
	case "containment":
		config.meaning = .Containment_Depth
	case:
		usage_exit(program, fmt.tprintf("-z must be layer or containment, not %q", options.z))
	}
	config.select_id = options.select
	config.task_mode = options.task_mode
	config.stats = options.stats
	if config.snapshot == "" {
		needing_snapshot := [?]Given_Flag {
			{options.view != "", "-view"},
			{options.z != "", "-z"},
			{options.select != "", "-select"},
			{options.task_mode, "-task-mode"},
			{options.stats, "-stats"},
			{config.measure != 0, "-measure"},
		}
		for entry in needing_snapshot {
			if entry.given {
				usage_exit(program, fmt.tprintf("%s needs -snapshot", entry.flag))
			}
		}
		if config.script_name == "tasks" ||
		   config.script_name == "overview" ||
		   config.script_name == "pick" {
			usage_exit(program, fmt.tprintf("-script:%s needs -snapshot", config.script_name))
		}
	} else if config.script_name == "smoke" || config.script_name == "ui" {
		usage_exit(
			program,
			fmt.tprintf(
				"-script:%s runs on the demo scene, not with -snapshot",
				config.script_name,
			),
		)
	}
	if options.report != "" {
		if config.measure == 0 {
			usage_exit(program, "-report needs -measure")
		}
		config.report = absolute_path_or_exit(program, "-report", options.report)
	} else if config.measure != 0 {
		usage_exit(program, "-measure needs -report")
	}
	if config.stats || config.measure != 0 {
		mode := "-stats" if config.stats else "-measure"
		if config.stats && config.measure != 0 {
			usage_exit(program, "-stats and -measure cannot be combined")
		}
		excluded := [?]Given_Flag {
			{config.frames != 0, "-frames"},
			{config.script_name != "", "-script"},
			{options.view != "", "-view"},
			{options.z != "", "-z"},
			{options.select != "", "-select"},
			{options.task_mode, "-task-mode"},
			{options.imgui_demo, "-imgui-demo"},
		}
		for entry in excluded {
			if entry.given {
				usage_exit(program, fmt.tprintf("%s cannot be combined with %s", mode, entry.flag))
			}
		}
	}
	if !math.is_nan(options.max_seconds) {
		if !(options.max_seconds > 0) {
			usage_exit(program, "-max-seconds must be greater than 0")
		}
		config.max_seconds = options.max_seconds
	} else if config.frames != 0 || config.script_name != "" {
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

// Everything that one frame needs. view is nil while the demo scene is shown.
App :: struct {
	camera: Camera_State,
	scene:  Scene,
	ui:     Ui_State,
	view:   ^Graph_View,
	io:     ^imgui.IO,
}

Capture_Result :: enum {
	None, // No capture was asked for
	Written,
	Failed,
}

// Open the window, run until done, and return the exit status.
run :: proc(config: Config) -> int {
	program := os.base(os.args[0])
	config := config
	interactive := config.frames == 0 && config.script_name == "" && config.measure == 0

	// The snapshot is read before any window opens, so that every failure that does not need
	// the window ends the run first.
	graph: model.Graph
	layouts: [model.Z_Meaning]model.Layout
	if config.snapshot != "" {
		load_start := time.tick_now()
		loaded, load_error, load_ok := model.load_snapshot(config.snapshot)
		load_time := time.tick_since(load_start)
		if !load_ok {
			fmt.eprintfln("viewer: %s:%d: %s", config.snapshot, load_error.line, load_error.reason)
			return EXIT_FAILURE
		}
		graph = loaded
		if config.stats {
			defer model.destroy_graph(&graph)
			return stats_print(&graph, config.snapshot, load_time)
		}
		layouts, _ = compute_layouts(&graph)
	}
	defer if config.snapshot != "" {
		model.destroy_graph(&graph)
	}
	selected_node := i32(-1)
	if config.select_id != "" {
		found: bool
		selected_node, found = model.find_node(&graph, config.select_id)
		if !found {
			usage_exit(program, fmt.tprintf("-select: no node has the ID %q", config.select_id))
		}
	}
	script: Script
	has_script := config.script_name != ""
	if has_script {
		script_error: string
		script, script_error = script_make(
			config.script_name,
			&graph if config.snapshot != "" else nil,
		)
		if script_error != "" {
			usage_exit(program, script_error)
		}
	}

	if has_script {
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

	app := App {
		io = io,
	}
	window := [2]f32{f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}
	if config.snapshot != "" {
		app.view = view_make(&graph, layouts)
		defer view_destroy(app.view)
		view_measure_labels(app.view)
		app.camera = camera_for_graph()
		app.camera.preset = config.preset
		app.view.meaning = config.meaning
		app.ui = ui_make(config.imgui_demo)
		app.ui.graph = graph_ui_make(app.view, config.task_mode)
		defer graph_ui_destroy(app.ui.graph)
		if selected_node >= 0 {
			view_select_node(app.view, selected_node)
		}
		view_refit(app.view, &app.camera, window)
		return run_frames(&app, config, script, has_script, interactive)
	}
	app.scene = scene_make()
	defer scene_destroy(&app.scene)
	app.camera = camera_default()
	camera_fit(&app.camera, app.scene.bounds_min, app.scene.bounds_max, window)
	app.ui = ui_make(config.imgui_demo)
	return run_frames(&app, config, script, has_script, interactive)
}

// The frame loop of every mode but -measure, which has its own.
run_frames :: proc(
	app: ^App,
	config: Config,
	script: Script,
	has_script: bool,
	interactive: bool,
) -> int {
	if config.measure != 0 {
		return measure_run(app, config)
	}
	env := Script_Env {
		camera = &app.camera,
		scene  = &app.scene,
		ui     = &app.ui,
		view   = app.view,
	}
	runner := runner_make(script, config.out_dir)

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
		case has_script:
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

		switch app_frame(app, input, capture_path) {
		case .None:
		case .Written:
			if has_script {
				runner_end_frame(&runner)
			}
		case .Failed:
			fmt.eprintfln("viewer: the screenshot %s was not written", capture_path)
			status = EXIT_FAILURE
		}

		frames += 1
		frame_time_total += time.tick_since(frame_start)
		free_all(context.temp_allocator)
		if status != EXIT_OK {
			break
		}
	}
	return finish(status, frames, frame_time_total)
}

// One frame: Dear ImGui sees the input first, the camera gets what Dear ImGui leaves, then the
// scene (the demo scene or the graph), the overlay, and the panel are drawn, and a capture is
// written when asked for.
app_frame :: proc(app: ^App, input: Input_Frame, capture_path: string) -> Capture_Result {
	io := app.io
	camera := &app.camera
	view := app.view

	impl_new_frame(input, input.delta_time)
	imgui.NewFrame()
	if view != nil {
		ui_draw_graph(&app.ui, view, camera)
	} else {
		ui_draw(&app.ui, camera, app.scene, input.delta_time)
	}
	imgui.Render()

	// While Dear ImGui wants the pointer or the keyboard, the camera does not.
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

	window := [2]f32{f32(input.window_size.x), f32(input.window_size.y)}
	camera_update(camera, camera_input, window)
	raylib_camera: rl.Camera3D
	if view != nil {
		// A change of the preset or of the 3d meaning changes the layout the view shows, so the
		// camera is fitted to the selection, or to the whole layout, again.
		if camera.preset != view.fit_preset || view.meaning != view.fit_meaning {
			view_refit(view, camera, window)
		}
		raylib_camera = camera_to_raylib(camera^, window.y)
		view_pointer(view, camera_input, camera.preset, raylib_camera)
		near, far := camera_clip_planes(camera^)
		SetClipPlanes(near, far)
	} else {
		raylib_camera = camera_to_raylib(camera^)
	}

	rl.BeginDrawing()
	rl.ClearBackground(BACKGROUND_COLOR)
	rl.BeginMode3D(raylib_camera)
	if view != nil {
		view_draw(view, camera.preset)
	} else {
		scene_draw(app.scene, app.ui.selected)
	}
	rl.EndMode3D()
	name := camera_preset_name(camera.preset)
	if view != nil {
		view_draw_labels(view, camera.preset, raylib_camera, window)
		name = view_name(camera.preset, view.meaning)
	} else {
		scene_draw_labels(app.scene, raylib_camera)
	}
	draw_overlay(name, input.delta_time)
	impl_render(imgui.GetDrawData())
	result := Capture_Result.None
	if capture_path != "" {
		result = .Written if capture_screenshot(capture_path) else .Failed
	}
	rl.EndDrawing()
	return result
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
draw_overlay :: proc(label: string, delta_time: f32) {
	left :: PANEL_WIDTH + 10
	line := fmt.ctprintf("%s   %.1f ms", label, delta_time * 1000)
	rl.DrawText(line, left + 1, 11, 20, rl.BLACK)
	rl.DrawText(line, left, 10, 20, rl.RAYWHITE)
	hint: cstring = "F2 2d/3d   left drag orbit (3d) or pan (2d)   right drag pan   wheel zoom   click selects"
	bottom := rl.GetScreenHeight() - 16
	rl.DrawText(hint, left + 1, bottom + 1, 10, rl.BLACK)
	rl.DrawText(hint, left, bottom, 10, rl.LIGHTGRAY)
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
