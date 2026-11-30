package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "model"
import rl "vendor:raylib"

// -stats and -measure: the numbers that the decision step needs.

// The viewport of the small_cell_share in -stats, and the size under which a cell is small.
STATS_VIEWPORT_WIDTH :: 1280
STATS_VIEWPORT_HEIGHT :: 800
STATS_SMALL_CELL_PIXELS :: 2

// Frames drawn and thrown away before the first measured one, in each view.
MEASURE_WARMUP_FRAMES :: 60

// The layout of every meaning, and the time each took.
compute_layouts :: proc(
	graph: ^model.Graph,
) -> (
	layouts: [model.Z_Meaning]model.Layout,
	durations: [model.Z_Meaning]time.Duration,
) {
	for meaning in model.Z_Meaning {
		start := time.tick_now()
		layouts[meaning] = model.compute_layout(graph, meaning)
		durations[meaning] = time.tick_since(start)
	}
	return
}

// The time in milliseconds, rounded to this many decimals, for the report.
milliseconds :: proc(duration: time.Duration, decimals: int = 3) -> f64 {
	return round_to(time.duration_milliseconds(duration), decimals)
}

round_to :: proc(value: f64, decimals: int) -> f64 {
	scale := math.pow(10.0, f64(decimals))
	return math.round(value * scale) / scale
}

// The peak resident memory of the process in KiB, from VmHWM in /proc/self/status, or 0.
peak_rss_kib :: proc() -> int {
	data, read_error := os.read_entire_file("/proc/self/status", context.temp_allocator)
	if read_error != nil {
		return 0
	}
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if strings.has_prefix(line, "VmHWM:") {
			fields := strings.fields(line[len("VmHWM:"):], context.temp_allocator)
			if len(fields) > 0 {
				value, parsed := strconv.parse_int(fields[0])
				if parsed {
					return value
				}
			}
		}
	}
	return 0
}

Meaning_Stats :: struct {
	layout_ms:        f64,
	hash:             string,
	small_cell_share: f64,
}

Meaning_Table :: struct {
	flat:        Meaning_Stats,
	layer:       Meaning_Stats,
	containment: Meaning_Stats,
}

Stats :: struct {
	snapshot:            string,
	module:              string,
	nodes:               int,
	imports_edges:       int,
	calls_edges:         int,
	error_diagnostics:   int,
	warning_diagnostics: int,
	load_ms:             f64,
	max_import_layer:    int,
	peak_rss_kib:        int,
	meanings:            Meaning_Table,
}

// -stats: the figures of a loaded snapshot and of the layout of every meaning, as one JSON object
// on stdout. Everything in it is a function of the snapshot except the times and the memory.
stats_print :: proc(graph: ^model.Graph, path: string, load_time: time.Duration) -> int {
	layouts, durations := compute_layouts(graph)
	defer for &layout in layouts {
		model.destroy_layout(&layout)
	}
	layers, _ := model.import_layers(graph)
	defer delete(layers)

	stats := Stats {
		snapshot            = os.base(path),
		module              = graph.module,
		nodes               = model.node_count(graph),
		imports_edges       = graph.imports_edges,
		calls_edges         = graph.calls_edges,
		error_diagnostics   = graph.error_diagnostics,
		warning_diagnostics = graph.warning_diagnostics,
		load_ms             = milliseconds(load_time),
		max_import_layer    = int(model.max_layer(layers)),
	}
	table := [model.Z_Meaning]Meaning_Stats{}
	for meaning in model.Z_Meaning {
		layout := &layouts[meaning]
		table[meaning] = {
			layout_ms        = milliseconds(durations[meaning]),
			hash             = fmt.aprintf("%016x", model.layout_hash(graph, layout)),
			small_cell_share = round_to(
				f64(
					model.small_cell_share(
						graph,
						layout,
						STATS_VIEWPORT_WIDTH,
						STATS_VIEWPORT_HEIGHT,
						STATS_SMALL_CELL_PIXELS,
					),
				),
				6,
			),
		}
	}
	stats.meanings = {
		flat        = table[.Flat],
		layer       = table[.Import_Layer],
		containment = table[.Containment_Depth],
	}
	stats.peak_rss_kib = peak_rss_kib()

	data, marshal_error := json.marshal(stats, {pretty = true, use_spaces = true, spaces = 2})
	if marshal_error != nil {
		fmt.eprintfln("viewer: the statistics could not be written: %v", marshal_error)
		return EXIT_FAILURE
	}
	fmt.println(string(data))
	return EXIT_OK
}

//
// -measure
//

Measure_Pass :: struct {
	preset:      Camera_Preset,
	meaning:     model.Z_Meaning,
	expand_tree: bool, // Also open the largest package in the panel's tree
}

// The passes: 2d, and 3d with each meaning, and once more 2d with the largest package open in
// the tree (3,857 rows in sqlite), which tells whether the clipped tree stays cheap. The first
// three are the views of fragility criterion F5.
@(rodata)
MEASURE_PASSES := [?]Measure_Pass {
	{.Top_Down, .Flat, false},
	{.Orbit, .Import_Layer, false},
	{.Orbit, .Containment_Depth, false},
	{.Top_Down, .Flat, true},
}

View_Report :: struct {
	view:           string,
	frames:         int,
	first_frame_ms: f64, // The first frame after the view was set: layout switch, fit, tree rows
	camera:         string, // The fitted camera, for the record
	clip_near:      f64,
	clip_far:       f64,
	median_ms:      f64,
	p95_ms:         f64,
	max_ms:         f64,
	mean_ms:        f64,
}

Window_Report :: struct {
	width:  int,
	height: int,
}

Report :: struct {
	snapshot:      string,
	module:        string,
	nodes:         int,
	window:        Window_Report,
	platform:      string, // XDG_SESSION_TYPE, which selects the GLFW platform
	vsync:         bool,
	msaa_4x:       bool,
	warmup_frames: int,
	edge_mode:     string,
	labels:        bool,
	panel:         bool,
	views:         []View_Report,
}

// The value at a fraction of the sorted samples, the nearest-rank way: the smallest sample that
// is at least that fraction of them.
percentile :: proc(sorted: []f64, fraction: f64) -> f64 {
	if len(sorted) == 0 {
		return 0
	}
	rank := int(math.ceil(fraction * f64(len(sorted))))
	return sorted[clamp(rank - 1, 0, len(sorted) - 1)]
}

// The median of sorted samples: the middle one, or the mean of the two middle ones.
median :: proc(sorted: []f64) -> f64 {
	count := len(sorted)
	if count == 0 {
		return 0
	}
	if count % 2 == 1 {
		return sorted[count / 2]
	}
	return 0.5 * (sorted[count / 2 - 1] + sorted[count / 2])
}

// The part of the camera that the fit decided: the zoom and the target.
describe_camera :: proc(state: Camera_State) -> string {
	if state.preset == .Top_Down {
		return fmt.aprintf("ortho_height=%.1f target=%v", state.ortho_height, state.target)
	}
	return fmt.aprintf("distance=%.1f target=%v", state.distance, state.target)
}

measure_pass_name :: proc(entry: Measure_Pass) -> string {
	name := view_name(entry.preset, entry.meaning)
	if entry.expand_tree {
		return fmt.aprintf("%s-tree-expanded", name) // Not temporary: the frames free that memory
	}
	return name
}

// -measure: for each pass, draw the fitted overview of the whole layout (edge mode all, labels
// on, the panel with its tree collapsed, nothing hovered) for the warm-up frames, then time
// config.measure frames by wall clock, and write the report. The window has no vsync and there is
// no frame-rate target, so a frame takes as long as drawing it does.
measure_run :: proc(app: ^App, config: Config) -> int {
	view := app.view
	reports := make([dynamic]View_Report, 0, len(MEASURE_PASSES))
	run_start := time.tick_now()
	window_report: Window_Report
	for entry in MEASURE_PASSES {
		window := [2]f32{f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}
		window_report = {int(window.x), int(window.y)}
		app.camera.preset = entry.preset
		if entry.preset == .Orbit {
			view.meaning = entry.meaning
		}
		camera_reset_orientation(&app.camera)
		view_clear_selection(view)
		view.edge_mode = .All
		view_fit_overview(view, &app.camera, window)
		if entry.expand_tree {
			gui := app.ui.graph
			gui.open_node[view.largest] = true
			graph_ui_reveal(gui, view, Selection{.Node, view.largest})
		}

		samples := make([]f64, config.measure)
		defer delete(samples)
		first_frame_ms := 0.0
		last := time.tick_now()
		for frame in 0 ..< MEASURE_WARMUP_FRAMES + config.measure {
			if rl.WindowShouldClose() {
				fmt.eprintln("viewer: the window was closed before the measurement ended")
				return EXIT_FAILURE
			}
			if config.max_seconds > 0 &&
			   time.duration_seconds(time.tick_since(run_start)) > config.max_seconds {
				fmt.eprintfln(
					"viewer: stopped after the %v seconds that -max-seconds allows",
					config.max_seconds,
				)
				return EXIT_WATCHDOG
			}
			input := Input_Frame {
				mouse_pos   = NO_POINTER,
				window_size = {rl.GetScreenWidth(), rl.GetScreenHeight()},
				delta_time  = FIXED_FRAME_TIME,
			}
			app_frame(app, input, "")
			free_all(context.temp_allocator)
			now := time.tick_now()
			if frame == 0 {
				first_frame_ms = time.duration_milliseconds(time.tick_diff(last, now))
			}
			if frame >= MEASURE_WARMUP_FRAMES {
				samples[frame - MEASURE_WARMUP_FRAMES] = time.duration_milliseconds(
					time.tick_diff(last, now),
				)
			}
			last = now
		}

		near, far := camera_clip_planes(app.camera)
		total := 0.0
		for sample in samples {
			total += sample
		}
		slice.sort(samples)
		append(
			&reports,
			View_Report {
				view = measure_pass_name(entry),
				frames = len(samples),
				first_frame_ms = round_to(first_frame_ms, 3),
				camera = describe_camera(app.camera),
				clip_near = near,
				clip_far = far,
				median_ms = round_to(median(samples), 3),
				p95_ms = round_to(percentile(samples, 0.95), 3),
				max_ms = round_to(samples[len(samples) - 1], 3),
				mean_ms = round_to(total / f64(len(samples)), 3),
			},
		)
		last_report := reports[len(reports) - 1]
		fmt.eprintfln(
			"measure: view=%s median_ms=%.3f p95_ms=%.3f max_ms=%.3f",
			last_report.view,
			last_report.median_ms,
			last_report.p95_ms,
			last_report.max_ms,
		)
	}

	platform := os.get_env("XDG_SESSION_TYPE", context.temp_allocator)
	report := Report {
		snapshot      = os.base(config.snapshot),
		module        = view.graph.module,
		nodes         = len(view.graph.nodes),
		window        = window_report,
		platform      = platform,
		vsync         = false,
		msaa_4x       = true,
		warmup_frames = MEASURE_WARMUP_FRAMES,
		edge_mode     = "all",
		labels        = true,
		panel         = true,
		views         = reports[:],
	}
	data, marshal_error := json.marshal(report, {pretty = true, use_spaces = true, spaces = 2})
	if marshal_error != nil {
		fmt.eprintfln("viewer: the report could not be written: %v", marshal_error)
		return EXIT_FAILURE
	}
	defer delete(data)
	if write_error := os.write_entire_file(config.report, data); write_error != nil {
		fmt.eprintfln("viewer: cannot write %s: %v", config.report, write_error)
		return EXIT_FAILURE
	}
	return EXIT_OK
}
