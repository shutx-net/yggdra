package main

import imgui "../../third_party/odin-imgui"
import "../graph"
import "../layout"
import "../renderer"
import "../ui"
import "../view"
import "core:fmt"
import "core:os"
import "core:time"
import rl "vendor:raylib"

// The frame time of --frames and --script runs: fixed, so that they do not depend on the machine.
FIXED_FRAME_TIME :: f32(1.0 / 60.0)

// Everything that one frame needs and the scripted runs read afterwards.
App :: struct {
	options:       Options,
	title:         string, // what the window shows: the snapshot's file, or the analyzed directory
	g:             ^graph.Graph,
	layouts:       [layout.Meaning]layout.Layout,
	r:             renderer.Renderer,
	state:         view.State,
	camera:        renderer.Camera_State,
	pointer:       view.Pointer,
	panels:        ui.Ui,
	// What the last frame used.
	window:        [2]f32,
	rects:         ui.Window_Rects,
	raylib_camera: rl.Camera3D,
	// What the camera was last fitted for: a change of the preset fits it again, and so does a
	// change of the window's size while the user has not moved the camera since the fit.
	fit_preset:    renderer.Camera_Preset,
	fit_window:    [2]f32,
	fitted:        bool,
	// How long the sections of the last frame took (set by app_frame).
	frame_times:   Frame_Times,
}

Capture_Result :: enum {
	None, // No capture was asked for
	Written,
	Failed,
}

// The parts of a frame that are timed, for the `bench` script (script_bench.odin). app_frame times
// each of them with a monotonic clock in every frame, and prints nothing: only the bench reads them.
Frame_Section :: enum {
	Ui, // Dear ImGui's new frame, the panels, and imgui.Render
	Camera, // the camera update and any framing, the camera for raylib, and the clip planes
	Pick, // hovering and clicking in the view (view_pointer)
	Draw, // from BeginDrawing to EndMode3D: the boxes and the lines and what else view_draw draws
	Boxes, // inside Draw: the faces of the shown boxes (made again when the view changed, and drawn) and their outlines
	Lines, // inside Draw: the rest of view_draw (lines, dashes, crosses, the outline of the hovered box)
	Labels, // view_draw_labels
	Imgui, // impl_render, the draw of the panels
	Capture, // the screenshot, in a frame that has one
	Swap, // EndDrawing
	Total, // the whole of app_frame
}

Frame_Times :: [Frame_Section]time.Duration

// The clock of one frame: `lap` adds the time since the last lap, or since the start of the frame,
// to a section.
Frame_Clock :: struct {
	start, last: time.Tick,
	times:       Frame_Times,
}

frame_clock_start :: proc() -> Frame_Clock {
	now := time.tick_now()
	return {start = now, last = now}
}

lap :: proc(clock: ^Frame_Clock, section: Frame_Section) {
	now := time.tick_now()
	clock.times[section] += time.tick_diff(clock.last, now)
	clock.last = now
}

// Opens the window, runs until done, and returns the exit status. The graph, the layouts, and the
// view state are made already: every failure that does not need the window ends the run before.
app_run :: proc(app: ^App, script: Script, has_script: bool) -> int {
	options := app.options
	interactive := options.frames == 0 && !has_script

	// Scripted and counted runs do not ask for vsync: a compositor may stop frame callbacks for a
	// window it does not show, and a vsynced swap would then wait for ever.
	window_flags := rl.ConfigFlags{.WINDOW_RESIZABLE, .MSAA_4X_HINT}
	if interactive {
		window_flags += {.VSYNC_HINT}
	}
	rl.SetConfigFlags(window_flags)
	rl.InitWindow(options.width, options.height, fmt.ctprintf("yggdra - %s", app.title))
	if !rl.IsWindowReady() {
		fmt.eprintln("yggdra: the window could not be created")
		return EXIT_FAILURE
	}
	defer rl.CloseWindow()
	rl.SetExitKey(.KEY_NULL) // Escape must not close the program
	if interactive {
		rl.SetTargetFPS(60)
	}

	// The context lives as long as the window. Nothing may be written to the working directory.
	imgui_context := ui.ui_init()
	defer ui.ui_shutdown(imgui_context)

	app.r = renderer.renderer_make(
		app.g,
		app.layouts[.Flat],
		app.layouts[.Import_Layer],
		renderer.measure_text_width,
	)
	defer renderer.renderer_destroy(&app.r)
	ui.panels_make(&app.panels, app.g, &app.state)
	defer ui.panels_destroy(&app.panels)
	app.camera = renderer.camera_initial()
	app.camera.preset = options.preset
	app.window = {f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}
	app.rects = ui.window_rects(app.window)
	app_frame_selection(app)
	return run_frames(app, script, has_script, interactive)
}

// The frame loop.
run_frames :: proc(app: ^App, script: Script, has_script: bool, interactive: bool) -> int {
	options := app.options
	running := script
	env := Script_Env {
		app     = app,
		script  = &running,
		subject = script.subject,
	}
	runner := runner_make(script, options.out_dir)

	status := EXIT_OK
	frames := 0
	frame_time_total: time.Duration
	run_start := time.tick_now()
	frame_loop: for {
		if rl.WindowShouldClose() {
			if !interactive {
				fmt.eprintln("yggdra: the window was closed before the run ended")
				status = EXIT_FAILURE
			}
			break
		}
		if options.max_seconds > 0 &&
		   time.duration_seconds(time.tick_since(run_start)) > options.max_seconds {
			fmt.eprintfln(
				"yggdra: stopped after the %v seconds that --max-seconds allows",
				options.max_seconds,
			)
			status = EXIT_WATCHDOG
			break
		}
		if options.frames > 0 && frames >= options.frames {
			break
		}
		frame_start := time.tick_now()

		input: renderer.Input_Frame
		capture_path := ""
		window_size := [2]i32{rl.GetScreenWidth(), rl.GetScreenHeight()}
		switch {
		case interactive:
			input = renderer.input_from_raylib()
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
				mouse_pos   = renderer.NO_POINTER, // Nothing is hovered
				window_size = window_size,
				delta_time  = FIXED_FRAME_TIME,
			}
			if frames == options.frames - 1 {
				capture_path = options.screenshot
			}
		}

		result := app_frame(app, input, capture_path)
		if running.bench != nil {
			bench_frame_done(running.bench, app.frame_times, capture_path != "")
		}
		switch result {
		case .None:
		case .Written:
			if has_script {
				runner_end_frame(&runner)
			}
		case .Failed:
			fmt.eprintfln("yggdra: the screenshot %s was not written", capture_path)
			status = EXIT_FAILURE
		}

		frames += 1
		frame_time_total += time.tick_since(frame_start)
		free_all(context.temp_allocator)
		if status != EXIT_OK {
			break
		}
	}
	finish(frames, frame_time_total)
	return status
}

// One frame: Dear ImGui sees the input first and builds the panels, the camera gets what Dear ImGui
// leaves, then the boxes, the edges, the names, and the panels are drawn, and a capture is written
// when asked for. The parts are timed into app.frame_times, in every frame, and the `bench` script
// is the only reader.
app_frame :: proc(app: ^App, input: renderer.Input_Frame, capture_path: string) -> Capture_Result {
	clock := frame_clock_start()
	window := [2]f32{f32(input.window_size.x), f32(input.window_size.y)}
	app.window = window
	app.rects = ui.window_rects(window)

	ui.impl_new_frame(input, input.delta_time)
	imgui.NewFrame()
	ui.ui_draw(&app.panels, app.g, &app.state, &app.camera, app_hover(app), window)
	imgui.Render()
	lap(&clock, .Ui)

	// While Dear ImGui wants the pointer or the keyboard, the camera does not.
	io := imgui.GetIO()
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

	before := app.camera
	renderer.camera_update(&app.camera, camera_input, window)
	if app.camera != before {
		app.fitted = false
	}
	// A change of the preset (F2 or the panel) changes the layout that the view shows, so the
	// camera frames the selection, or the whole layout, again. A resized window changes the view
	// rectangle, and a camera that the user has not moved since its fit follows it. A click in a
	// list of the panels selected something, and asks for the camera to frame it.
	if app.camera.preset != app.fit_preset ||
	   (app.fitted && window != app.fit_window) ||
	   app.panels.frame_request {
		app.panels.frame_request = false
		app_frame_selection(app)
	}
	app.raylib_camera = renderer.camera_to_raylib(app.camera, window, app.rects.view)
	lap(&clock, .Camera)
	// Hovering and clicking in the view, with what Dear ImGui left of the pointer.
	renderer.view_pointer(
		&app.r,
		&app.state,
		&app.pointer,
		camera_input,
		app.camera.preset,
		app.raylib_camera,
		window,
		app.rects.view,
	)
	lap(&clock, .Pick)
	near, far := renderer.camera_clip_planes(app.camera)
	renderer.SetClipPlanes(near, far)
	lap(&clock, .Camera)

	rl.BeginDrawing()
	rl.ClearBackground(renderer.BACKGROUND_COLOR)
	rl.BeginMode3D(app.raylib_camera)
	renderer.view_draw(&app.r, &app.state, app.camera.preset)
	rl.EndMode3D()
	lap(&clock, .Draw)
	renderer.view_draw_labels(&app.r, &app.state, app.camera.preset, app.raylib_camera, window)
	lap(&clock, .Labels)
	ui.impl_render(imgui.GetDrawData())
	lap(&clock, .Imgui)
	result := Capture_Result.None
	if capture_path != "" {
		result = .Written if renderer.capture_screenshot(capture_path) else .Failed
	}
	lap(&clock, .Capture)
	rl.EndDrawing()
	lap(&clock, .Swap)
	clock.times[.Boxes] = app.r.frame.boxes_time
	clock.times[.Lines] = app.r.frame.lines_time
	clock.times[.Total] = time.tick_diff(clock.start, clock.last)
	app.frame_times = clock.times
	return result
}

// Frames what the selection needs in the current preset: a package with its highlighted
// neighbours, a declaration's package, a group, or the whole layout without a selection.
app_frame_selection :: proc(app: ^App) {
	nodes, groups := view.frame_targets(&app.state)
	defer delete(nodes)
	defer delete(groups)
	meaning := renderer.meaning_of(app.camera.preset)
	boxes := app.r.boxes[meaning]
	bounds := renderer.frame_bounds(
		app.g,
		boxes,
		app.r.extents[meaning],
		nodes,
		groups,
		app.state.shown.visible,
	)
	defer delete(bounds)
	renderer.camera_fit_boxes(&app.camera, bounds, app.window, app.rects.view)
	app.fit_preset = app.camera.preset
	app.fit_window = app.window
	app.fitted = true
}

// What the status bar says about the box under the pointer.
app_hover :: proc(app: ^App) -> ui.Hover {
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	if app.r.hovered < 0 || int(app.r.hovered) >= len(boxes) {
		return {}
	}
	box := boxes[app.r.hovered]
	id: string
	if box.is_group {
		path := app.g.groups[box.index].path
		id = path if path != "" else "(the external packages)"
	} else {
		id = app.g.snap.nodes[box.index].id
	}
	return {
		shown = true,
		name = renderer.box_text(app.g, box),
		kind = ui.box_kind_name(box.class),
		id = id,
	}
}

// Prints the one summary line.
finish :: proc(frames: int, frame_time_total: time.Duration) {
	mean_frame_ms := 0.0
	if frames > 0 {
		mean_frame_ms = time.duration_milliseconds(frame_time_total) / f64(frames)
	}
	fmt.eprintfln("yggdra: frames=%d mean_frame_ms=%.2f", frames, mean_frame_ms)
}

// Makes the output directory of a scripted run. Returns false, after saying why, when it cannot.
make_output_directory :: proc(path: string) -> bool {
	// make_directory_all reports .Exist when the directory was there already.
	make_error := os.make_directory_all(path)
	if make_error != nil && make_error != os.General_Error.Exist {
		fmt.eprintfln("yggdra: cannot create %s: %v", path, make_error)
		return false
	}
	return true
}
