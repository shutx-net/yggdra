package main

import "../graph"
import "../layout"
import "../renderer"
import "../view"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

// The `bench` script: it times the frames of the states that a user reaches, of a stress state, and
// of the search, split into the parts of a frame (Frame_Section), together with the changes between
// the states (the actions), the search (graph.search), and the layout. It prints one line for each
// and nothing else beyond what every script prints. It is evidence, not a test: no check of this
// script, and no test of it, compares a time with a bound (docs/initial-plan.md §9, and docs/core.md,
// Scripted Runs). It needs what the `calls` script needs, and a larger --max-seconds.
//
// The states, each in 2D and in 3D (the 3D pass follows the search): `overview-imports` (the start),
// `overview-calls` (the kind calls), `overview-calls-all` (and the mode all), `package-calls` (and the
// largest package of the module expanded), `package-selected` (and its declaration that makes the most
// calls selected and framed, as a selection made in a list is), `everything-calls` (every box that can
// expand expanded, nothing selected, the whole layout framed), and `everything-selected` (and the
// subject of the `calls` script selected and framed). After the 2D pass comes the `search`, in the
// start state: the input clicked, the name of the largest package typed one character a frame and
// erased with Backspace, then Escape.
//
// Each state is two steps. The first has the action that enters it, whose own time is measured, and 10
// frames that are not measured; the first of them, the one in which the action ran, is timed apart
// (`first_frame_ms`). The second visits the 60 centres of a 10 x 6 grid over the view with the
// pointer, one a frame, so that hovering picks every frame, and records those frames, and its check
// compares the last of them with core/view and prints the line of the state. The actions and the checks
// run in the runner's begin_frame, outside app_frame, so the time of a frame is never the time of an
// action or of a check, and the screenshot frame comes after the check has stopped the recording. The
// check that ends an enter step and the action that starts the recording both run in begin_frame of
// the first measured frame, before it is drawn, and so are in none of its section times.
//
// The choices are made from the graph and its names alone: no ID and no `header.context` key is read.

// The frames after the action that enters a state that are not measured, the first of them timed
// apart, and after an action that enters none.
BENCH_SETTLE_FRAMES :: 10
BENCH_END_SETTLE_FRAMES :: 3

// How many search queries the bench times.
BENCH_QUERIES :: 5

// The states that the bench measures.
Bench_State :: enum {
	Overview_Imports,
	Overview_Calls,
	Overview_Calls_All,
	Package_Calls,
	Package_Selected,
	Everything_Calls,
	Everything_Selected,
	Search,
}

// The changes that the bench times. Two of them are the same `reset`, one for each view.
Bench_Action :: enum {
	Reset_2d,
	Reset_3d,
	Kind_Calls,
	Mode_All,
	Expand_Package,
	Select_Declaration,
	Expand_Everything,
	Select_Subject,
	Collapse_Everything,
	Kind_Imports,
}

// The statistics of the samples of one section, in milliseconds.
Bench_Stats :: struct {
	p50, p95, max, mean: f64,
}

// What a state line says about the last frame of the state, and how many frames it measured.
Bench_Counts :: struct {
	frames, boxes, lines, markers, labels: int,
}

// What the bench works on and what it records. The choices are made when the script is made.
Bench :: struct {
	package_node:        i32, // the largest package of the module
	declaration:         i32, // its declaration that makes the most calls
	subject:             i32, // the subject of the `calls` script
	queries:             [BENCH_QUERIES]string,
	all_expanded:        []bool, // one flag for each box: every box that can expand, expanded
	start_expanded:      []bool, // the start's: the directories
	// The state that is entered or measured, and the change that entered it.
	state:               Bench_State,
	action:              Bench_Action,
	action_time:         time.Duration, // how long the action took
	first_frame:         time.Duration, // how long the first frame after it took
	first_frame_pending: bool, // an action ran, and its first frame has not been drawn
	// The frames of the measure step.
	recording:           bool,
	frames:              [dynamic]Frame_Times,
	search_runs:         int, // how many times the search ran when the recording began
}

// ---------------------------------------------------------------------------
// The statistics and the lines that the bench prints.

// The rank, from 1, of the nearest-rank percentile of `count` sorted samples: the ceiling of
// percent x count / 100, in whole numbers so that no rounding of a float moves it.
percentile_rank :: proc(count, percent: int) -> int {
	rank := (percent * count + 99) / 100
	return clamp(rank, 1, max(count, 1))
}

// The nearest-rank percentile of samples that are sorted, or 0 for none.
nearest_rank :: proc(sorted: []f64, percent: int) -> f64 {
	if len(sorted) == 0 {
		return 0
	}
	return sorted[percentile_rank(len(sorted), percent) - 1]
}

// The median, the 95th percentile, the maximum, and the mean of samples, in any order. The samples
// are not changed; a copy is sorted in the temporary allocator.
stats_of :: proc(samples: []f64) -> Bench_Stats {
	if len(samples) == 0 {
		return {}
	}
	sum := 0.0
	for sample in samples {
		sum += sample
	}
	sorted := slice.clone(samples, context.temp_allocator)
	slice.sort(sorted)
	return {
		p50 = nearest_rank(sorted, 50),
		p95 = nearest_rank(sorted, 95),
		max = sorted[len(sorted) - 1],
		mean = sum / f64(len(sorted)),
	}
}

// The statistics of every section of some frames, in milliseconds.
frame_stats :: proc(frames: []Frame_Times) -> (stats: [Frame_Section]Bench_Stats) {
	samples := make([]f64, len(frames), context.temp_allocator)
	for section in Frame_Section {
		for frame, i in frames {
			samples[i] = time.duration_milliseconds(frame[section])
		}
		stats[section] = stats_of(samples)
	}
	return
}

state_name :: proc(state: Bench_State) -> string {
	switch state {
	case .Overview_Imports:
		return "overview-imports"
	case .Overview_Calls:
		return "overview-calls"
	case .Overview_Calls_All:
		return "overview-calls-all"
	case .Package_Calls:
		return "package-calls"
	case .Package_Selected:
		return "package-selected"
	case .Everything_Calls:
		return "everything-calls"
	case .Everything_Selected:
		return "everything-selected"
	case .Search:
		return "search"
	}
	return ""
}

action_name :: proc(action: Bench_Action) -> string {
	switch action {
	case .Reset_2d, .Reset_3d:
		return "reset"
	case .Kind_Calls:
		return "kind-calls"
	case .Mode_All:
		return "mode-all"
	case .Expand_Package:
		return "expand-package"
	case .Select_Declaration:
		return "select-declaration"
	case .Expand_Everything:
		return "expand-everything"
	case .Select_Subject:
		return "select-subject"
	case .Collapse_Everything:
		return "collapse-everything"
	case .Kind_Imports:
		return "kind-imports"
	}
	return ""
}

section_name :: proc(section: Frame_Section) -> string {
	switch section {
	case .Ui:
		return "ui"
	case .Camera:
		return "camera"
	case .Pick:
		return "pick"
	case .Draw:
		return "draw"
	case .Boxes:
		return "boxes"
	case .Lines:
		return "lines"
	case .Labels:
		return "labels"
	case .Imgui:
		return "imgui"
	case .Capture:
		return "capture"
	case .Swap:
		return "swap"
	case .Total:
		return "total"
	}
	return ""
}

// The view of a camera preset, as the lines and the screenshots name it.
view_name :: proc(preset: renderer.Camera_Preset) -> string {
	return "2d" if preset == .Top_Down else "3d"
}

// The sections that a state line reports after the total, in this order.
BENCH_SECTIONS :: [?]Frame_Section {
	.Ui,
	.Camera,
	.Pick,
	.Draw,
	.Boxes,
	.Lines,
	.Labels,
	.Imgui,
	.Swap,
}

// `<p50>/<p95>/<max>`, in milliseconds with two decimals.
stats_text :: proc(stats: Bench_Stats) -> string {
	return fmt.tprintf("%.2f/%.2f/%.2f", stats.p50, stats.p95, stats.max)
}

// The line of a measured state. `boxes`, `lines`, and `labels` come twice: first how many the last
// frame of the state drew (an integer), then the time of that section (`<p50>/<p95>/<max>`).
state_line :: proc(
	state, view_text: string,
	counts: Bench_Counts,
	stats: [Frame_Section]Bench_Stats,
) -> string {
	builder := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&builder,
		"yggdra: bench state=%s view=%s frames=%d boxes=%d lines=%d markers=%d labels=%d total=%s total_mean=%.2f",
		state,
		view_text,
		counts.frames,
		counts.boxes,
		counts.lines,
		counts.markers,
		counts.labels,
		stats_text(stats[.Total]),
		stats[.Total].mean,
	)
	for section in BENCH_SECTIONS {
		fmt.sbprintf(&builder, " %s=%s", section_name(section), stats_text(stats[section]))
	}
	return strings.to_string(builder)
}

// The line of a timed change: how long it took, and how long the first frame after it took.
action_line :: proc(action, view_text: string, ms, first_frame_ms: f64) -> string {
	return fmt.tprintf(
		"yggdra: bench action=%s view=%s ms=%.2f first_frame_ms=%.2f",
		action,
		view_text,
		ms,
		first_frame_ms,
	)
}

// The line of a search query. The query is a name from the snapshot, which may hold control
// characters that a terminal would obey, so they are shown as `?`: so is a byte that is not UTF-8.
search_line :: proc(query: string, results: int, ms: f64) -> string {
	builder := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(query); {
		r, width := utf8.decode_rune_in_string(query[i:])
		switch {
		case r == utf8.RUNE_ERROR && width <= 1:
			strings.write_byte(&builder, '?')
		case r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f):
			strings.write_byte(&builder, '?')
		case:
			strings.write_string(&builder, query[i:i + width])
		}
		i += max(width, 1)
	}
	return fmt.tprintf(
		"yggdra: bench search query=%s results=%d ms=%.2f",
		strings.to_string(builder),
		results,
		ms,
	)
}

// The line of a layout that was computed again.
layout_line :: proc(meaning: layout.Meaning, ms: f64) -> string {
	name := "flat" if meaning == .Flat else "import_layer"
	return fmt.tprintf("yggdra: bench layout meaning=%s ms=%.2f", name, ms)
}

// ---------------------------------------------------------------------------
// What the bench chooses from a graph.

// The package of the module that holds the most declarations and methods, the lowest index on a tie;
// ok is false when no package of the module holds one.
bench_largest_package :: proc(g: ^graph.Graph) -> (node: i32, ok: bool) {
	held := make([]int, len(g.snap.nodes), context.temp_allocator)
	for entry, i in g.snap.nodes {
		if entry.external || entry.kind == .Package {
			continue
		}
		if package_node := g.package_of[i]; package_node >= 0 {
			held[package_node] += 1
		}
	}
	most := 0
	for entry, i in g.snap.nodes {
		if entry.kind == .Package && !entry.external && held[i] > most {
			node, most, ok = i32(i), held[i], true
		}
	}
	return
}

// The declaration or method of a package that has the most outgoing calls edges, then the most sites,
// then the lowest index. One that makes none is chosen when none does, so the package holds at
// least one for ok.
bench_busiest_declaration :: proc(g: ^graph.Graph, package_node: i32) -> (node: i32, ok: bool) {
	best_edges, best_sites := -1, -1
	for entry, i in g.snap.nodes {
		if entry.kind == .Package || g.package_of[i] != package_node {
			continue
		}
		edges, sites := 0, 0
		for e in g.out_edges[i] {
			if g.snap.edges[e].kind == .Calls {
				edges += 1
				sites += len(g.snap.edges[e].sites)
			}
		}
		if edges > best_edges || (edges == best_edges && sites > best_sites) {
			node, best_edges, best_sites, ok = i32(i), edges, sites, true
		}
	}
	return
}

// The first `count` characters of a text, or all of it when it has fewer.
prefix_runes :: proc(text: string, count: int) -> string {
	seen := 0
	for _, i in text {
		if seen == count {
			return text[:i]
		}
		seen += 1
	}
	return text
}

// ---------------------------------------------------------------------------
// The script.

script_bench :: proc(
	app: ^App,
	allocator := context.allocator,
) -> (
	script: Script,
	error: string,
) {
	g := app.g
	package_node, has_package := bench_largest_package(g)
	if !has_package {
		return {}, "--script bench needs a package of the module that holds a declaration"
	}
	subject, has_subject := calls_subject(g)
	if !has_subject {
		return {}, "--script bench needs a declaration of the module that makes a calls edge"
	}
	declaration, _ := bench_busiest_declaration(g, package_node)

	b := new(Bench, allocator)
	b.package_node, b.declaration, b.subject = package_node, declaration, subject
	boxes := graph.box_count(g)
	b.all_expanded = make([]bool, boxes, allocator)
	b.start_expanded = make([]bool, boxes, allocator)
	for box in 0 ..< boxes {
		b.all_expanded[box] = graph.can_expand(g, i32(box))
		_, is_group := graph.box_group(g, i32(box))
		b.start_expanded[box] = is_group
	}
	b.frames = make([dynamic]Frame_Times, 0, 128, allocator)
	name := g.snap.nodes[package_node].name
	b.queries = {
		prefix_runes(name, 1),
		prefix_runes(name, 2),
		name,
		g.snap.nodes[subject].name,
		"zzzzzz",
	}

	steps := make([dynamic]Script_Step, 0, 48, allocator)
	append(&steps, Script_Step{name = "layout", action = bench_layouts})
	shot := 0
	for preset in ([?]renderer.Camera_Preset{.Top_Down, .Orbit}) {
		view_text := view_name(preset)
		for state in Bench_State {
			if state == .Search {
				continue
			}
			append(
				&steps,
				Script_Step {
					name = fmt.aprintf(
						"%s-%s",
						state_name(state),
						view_text,
						allocator = allocator,
					),
					action = bench_action_of(state, preset),
					settle = BENCH_SETTLE_FRAMES,
					check = bench_check_entered,
				},
				Script_Step {
					name = fmt.aprintf(
						"%s-%s-measure",
						state_name(state),
						view_text,
						allocator = allocator,
					),
					action = bench_start_recording,
					ops = bench_grid_ops(allocator),
					check = bench_check_measured,
					screenshot = fmt.aprintf(
						"bench-%02d-%s-%s",
						shot,
						state_name(state),
						view_text,
						allocator = allocator,
					),
				},
			)
			shot += 1
		}
		// The expansion and the kind go back to the start's, so that the next pass begins as the
		// program did.
		append(
			&steps,
			Script_Step {
				name = fmt.aprintf("collapse-everything-%s", view_text, allocator = allocator),
				action = bench_collapse_everything,
				settle = BENCH_END_SETTLE_FRAMES,
				check = bench_check_entered,
			},
			Script_Step {
				name = fmt.aprintf("kind-imports-%s", view_text, allocator = allocator),
				action = bench_kind_imports,
				settle = BENCH_END_SETTLE_FRAMES,
				check = bench_check_entered,
			},
		)
		if preset == .Top_Down {
			append(&steps, ..bench_search_steps(b, shot, allocator))
			shot += 1
		}
	}
	append(&steps, Script_Step{name = "queries", action = bench_search_queries})
	return {
			name = "bench",
			steps = steps[:],
			subject = subject,
			package_node = package_node,
			declaration = declaration,
			container = -1,
			bench = b,
		},
		""
}

// The action that enters a state in a view.
bench_action_of :: proc(state: Bench_State, preset: renderer.Camera_Preset) -> Script_Proc {
	switch state {
	case .Overview_Imports:
		return bench_reset_2d if preset == .Top_Down else bench_reset_3d
	case .Overview_Calls:
		return bench_kind_calls
	case .Overview_Calls_All:
		return bench_mode_all
	case .Package_Calls:
		return bench_expand_package
	case .Package_Selected:
		return bench_select_declaration
	case .Everything_Calls:
		return bench_expand_everything
	case .Everything_Selected:
		return bench_select_subject
	case .Search:
		return bench_search_enter
	}
	return nil
}

// The 60 moves of the pointer to the centres of the grid.
bench_grid_ops :: proc(allocator := context.allocator) -> []Input_Op {
	ops := make([]Input_Op, GRID_POINTS, allocator)
	for i in 0 ..< GRID_POINTS {
		ops[i] = Move_To{Target{kind = .View_Grid, index = i}}
	}
	return ops
}

// The steps of the search: the click on the input in the start state, the typing of the name of the
// package and the erasing of it (the frames that are measured), and Escape.
bench_search_steps :: proc(b: ^Bench, shot: int, allocator := context.allocator) -> []Script_Step {
	name := b.queries[2]
	ops := make([dynamic]Input_Op, 0, 1 + utf8.rune_count_in_string(name), allocator)
	append(&ops, Type_Text{name})
	for _ in 0 ..< utf8.rune_count_in_string(name) {
		append(&ops, Press_Key{.Backspace})
	}
	steps := make([]Script_Step, 3, allocator)
	steps[0] = {
		name   = "search-2d",
		action = bench_search_enter,
		ops    = ops_of(allocator, Click{Target{kind = .Search_Input}}),
		settle = BENCH_SETTLE_FRAMES,
		check  = bench_check_search_entered,
	}
	steps[1] = {
		name       = "search-2d-measure",
		action     = bench_start_recording,
		ops        = ops[:],
		check      = bench_check_measured,
		screenshot = fmt.aprintf("bench-%02d-search-2d", shot, allocator = allocator),
	}
	steps[2] = {
		name   = "search-2d-escape",
		ops    = ops_of(allocator, Press_Key{.Escape}),
		settle = BENCH_END_SETTLE_FRAMES,
		check  = bench_check_search_left,
	}
	return steps
}

// ---------------------------------------------------------------------------
// What the frames do with the bench.

// Hands the times of the frame that app_frame drew to the bench: the first frame after an action is
// timed apart and is no sample, and the frames while the bench records are its samples, a frame that
// wrote a screenshot excepted.
bench_frame_done :: proc(b: ^Bench, times: Frame_Times, captured: bool) {
	if b.first_frame_pending {
		b.first_frame = times[.Total]
		b.first_frame_pending = false
		return
	}
	if b.recording && !captured {
		append(&b.frames, times)
	}
}

// ---------------------------------------------------------------------------
// The actions: each is one change that a user makes, done through core/view and the camera as
// reset_view does, and timed.

bench_reset_2d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Reset_2d)
}

bench_reset_3d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Reset_3d)
}

bench_kind_calls :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Kind_Calls)
}

bench_mode_all :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Mode_All)
}

bench_expand_package :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Expand_Package)
}

bench_select_declaration :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Select_Declaration)
}

bench_expand_everything :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Expand_Everything)
}

bench_select_subject :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Select_Subject)
}

bench_collapse_everything :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Collapse_Everything)
}

bench_kind_imports :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return bench_act(env, .Kind_Imports)
}

// The state that an action enters, when it enters one: the last two put the expansion and the kind
// back and enter none.
bench_state_of :: proc(action: Bench_Action) -> (state: Bench_State, enters: bool) {
	switch action {
	case .Reset_2d, .Reset_3d:
		return .Overview_Imports, true
	case .Kind_Calls:
		return .Overview_Calls, true
	case .Mode_All:
		return .Overview_Calls_All, true
	case .Expand_Package:
		return .Package_Calls, true
	case .Select_Declaration:
		return .Package_Selected, true
	case .Expand_Everything:
		return .Everything_Calls, true
	case .Select_Subject:
		return .Everything_Selected, true
	case .Collapse_Everything, .Kind_Imports:
	}
	return {}, false
}

// Does one change and times it. The time is of the change alone: the frame that shows it is the
// first frame after it, which bench_frame_done times apart.
bench_act :: proc(env: ^Script_Env, action: Bench_Action) -> (ok: bool, message: string) {
	app, b := env.app, env.script.bench
	s := &app.state
	b.action = action
	b.first_frame_pending = false
	if state, enters := bench_state_of(action); enters {
		b.state = state
	}
	start := time.tick_now()
	switch action {
	case .Reset_2d:
		reset_view(env, .Top_Down)
	case .Reset_3d:
		reset_view(env, .Orbit)
	case .Kind_Calls:
		view.set_edge_kind(s, .Calls)
	case .Mode_All:
		view.set_edge_mode(s, .All)
	case .Expand_Package:
		view.set_expanded(s, graph.box_of_node(app.g, b.package_node), true)
	case .Select_Declaration:
		view.select_revealed(s, {.Node, b.declaration})
		app_frame_selection(app)
	case .Expand_Everything:
		view.clear_selection(s)
		view.set_expansion(s, b.all_expanded)
		app_frame_selection(app)
	case .Select_Subject:
		view.select_revealed(s, {.Node, b.subject})
		app_frame_selection(app)
	case .Collapse_Everything:
		view.set_expansion(s, b.start_expanded)
	case .Kind_Imports:
		view.set_edge_kind(s, .Imports)
	}
	b.action_time = time.tick_since(start)
	b.first_frame_pending = true
	return true, ""
}

// The start state of the search: as the program starts, in 2D. It is not one of the timed changes.
bench_search_enter :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	b := env.script.bench
	b.state = .Search
	b.first_frame_pending = false
	return reset_view(env, .Top_Down)
}

bench_start_recording :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	b := env.script.bench
	clear(&b.frames)
	b.search_runs = env.app.panels.search.runs
	b.recording = true
	return true, ""
}

// The layouts of both meanings, computed again for the graph that the program shows, and thrown
// away. A step of its own, with no frame.
bench_layouts :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	for meaning in layout.Meaning {
		start := time.tick_now()
		computed := layout.compute(env.app.g, meaning)
		elapsed := time.tick_since(start)
		layout.destroy(&computed)
		fmt.eprintln(layout_line(meaning, time.duration_milliseconds(elapsed)))
	}
	return true, ""
}

// The queries, each run once with the limit and the kinds of the panel, and the results made as the
// panel makes them. A step of its own, with no frame.
bench_search_queries :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	b := env.script.bench
	for query in b.queries {
		start := time.tick_now()
		results := graph.search(
			env.app.g,
			query,
			view.MAX_SEARCH_RESULTS,
			view.SEARCH_KINDS,
			context.allocator,
		)
		elapsed := time.tick_since(start)
		fmt.eprintln(search_line(query, len(results), time.duration_milliseconds(elapsed)))
		delete(results)
	}
	return true, ""
}

// ---------------------------------------------------------------------------
// The checks. They compare what the frame drew with core/view, as the `calls` script does. None
// compares a time with a bound.

// What the state that was entered is, from the graph and what the bench chose: the expansion that
// it should have, one flag for each box.
bench_expected_expansion :: proc(g: ^graph.Graph, b: ^Bench, state: Bench_State) -> []bool {
	switch state {
	case .Overview_Imports, .Overview_Calls, .Overview_Calls_All, .Search:
		return b.start_expanded
	case .Package_Calls, .Package_Selected:
		flags := slice.clone(b.start_expanded, context.temp_allocator)
		flags[graph.box_of_node(g, b.package_node)] = true
		if state == .Package_Selected {
			// A selection made in a list expands what holds it, a type when it is a method.
			for box := graph.container_box(g, graph.box_of_node(g, b.declaration));
			    box >= 0;
			    box = graph.container_box(g, box) {
				flags[box] = true
			}
		}
		return flags
	case .Everything_Calls, .Everything_Selected:
		return b.all_expanded
	}
	return nil
}

// The view is in the state of the bench: the edge kind, the edge mode, the selection, and the
// expansion.
bench_check_state :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app, b := env.app, env.script.bench
	s := &app.state
	state := b.state
	want_kind: view.Edge_Kind =
		.Imports if state == .Overview_Imports || state == .Search else .Calls
	want_mode := view.Edge_Mode.Module
	#partial switch state {
	case .Overview_Calls_All,
	     .Package_Calls,
	     .Package_Selected,
	     .Everything_Calls,
	     .Everything_Selected:
		want_mode = .All
	}
	want_selection := view.Selection{.None, -1}
	#partial switch state {
	case .Package_Selected:
		want_selection = {.Node, b.declaration}
	case .Everything_Selected:
		want_selection = {.Node, b.subject}
	}
	if s.edge_kind != want_kind || s.edge_mode != want_mode || s.selection != want_selection {
		return false, fmt.tprintf(
			"the state %s has the kind %v, the mode %v, and the selection %v, want %v, %v, and %v",
			state_name(state),
			s.edge_kind,
			s.edge_mode,
			s.selection,
			want_kind,
			want_mode,
			want_selection,
		)
	}
	if !slice.equal(s.expanded, bench_expected_expansion(app.g, b, state)) {
		return false, fmt.tprintf("the state %s does not have its expansion", state_name(state))
	}
	// Without a selection the camera frames the whole layout, and with one what the selection needs.
	if s.selection.kind == .None {
		return check_layout_framed(env)
	}
	return check_selection_framed(env)
}

// The frame that the check sees is of the state's, and agrees with core/view.
bench_check_frame :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if passed, why := bench_check_state(env); !passed {
		return false, why
	}
	return check_calls_frame(env)
}

// The end of the step that makes a change: the frame after it was drawn, the view is as it should
// be, and the change says how long it took.
bench_check_entered :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app, b := env.app, env.script.bench
	if b.first_frame_pending {
		return false, "no frame was drawn after the change"
	}
	switch b.action {
	case .Collapse_Everything:
		if !slice.equal(app.state.expanded, b.start_expanded) {
			return false, "the expansion is not the start's after the change"
		}
		if passed, why := check_calls_frame(env); !passed {
			return false, why
		}
	case .Kind_Imports:
		if app.state.edge_kind != .Imports {
			return false, "the edge kind is not imports after the change"
		}
		if passed, why := check_calls_frame(env); !passed {
			return false, why
		}
	case .Reset_2d,
	     .Reset_3d,
	     .Kind_Calls,
	     .Mode_All,
	     .Expand_Package,
	     .Select_Declaration,
	     .Expand_Everything,
	     .Select_Subject:
		if passed, why := bench_check_frame(env); !passed {
			return false, why
		}
	}
	fmt.eprintln(
		action_line(
			action_name(b.action),
			view_name(app.camera.preset),
			time.duration_milliseconds(b.action_time),
			time.duration_milliseconds(b.first_frame),
		),
	)
	return true, ""
}

// How many frames the measure step of a state records: the 60 points of the grid, and for the search
// the frames of the typing (one for a character) and of the erasing (a press and a release for
// each).
bench_expected_frames :: proc(b: ^Bench, g: ^graph.Graph) -> int {
	if b.state == .Search {
		return 3 * utf8.rune_count_in_string(g.snap.nodes[b.package_node].name)
	}
	return GRID_POINTS
}

// The end of the measure step: the recording stops, exactly the frames that were meant were
// recorded, the last of them agrees with core/view, and the line of the state is printed.
bench_check_measured :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app, b := env.app, env.script.bench
	b.recording = false
	if want := bench_expected_frames(b, app.g); len(b.frames) != want {
		return false, fmt.tprintf(
			"%d frames of the state %s were recorded, want %d",
			len(b.frames),
			state_name(b.state),
			want,
		)
	}
	if passed, why := bench_check_frame(env); !passed {
		return false, why
	}
	if b.state == .Search {
		if passed, why := bench_check_search_erased(env); !passed {
			return false, why
		}
	}
	frame := &app.r.frame
	counts := Bench_Counts {
		frames  = len(b.frames),
		boxes   = frame.drawn_boxes,
		lines   = frame.drawn_edges,
		markers = frame.drawn_markers,
		labels  = len(frame.labels),
	}
	fmt.eprintln(
		state_line(
			state_name(b.state),
			view_name(app.camera.preset),
			counts,
			frame_stats(b.frames[:]),
		),
	)
	return true, ""
}

// The click on the input made it active, with nothing in it.
bench_check_search_entered :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_search(env, "", true)
}

// Every character that was typed and every Backspace that took one away is gone: the input is
// empty and still active, and the search ran for each text that it was given and that was not
// empty, the characters typed and all but the last Backspace.
bench_check_search_erased :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app, b := env.app, env.script.bench
	if passed, why := check_search(env, "", true); !passed {
		return false, why
	}
	characters := utf8.rune_count_in_string(app.g.snap.nodes[b.package_node].name)
	if got, want := app.panels.search.runs - b.search_runs, 2 * characters - 1; got != want {
		return false, fmt.tprintf(
			"the search ran %d times while %d characters were typed and erased, want %d",
			got,
			characters,
			want,
		)
	}
	return true, ""
}

// Escape ended the editing, and the input has nothing in it.
bench_check_search_left :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_search(env, "", false)
}
