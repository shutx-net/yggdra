package main

import "../graph"
import "../renderer"
import "../snapshot"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

// The headless parts of the `bench` script: the statistics, the text of its lines, what it chooses
// from a graph, and the steps that script_make gives it. Nothing here opens a window, and nothing
// compares a time with a bound: the numbers of a bench are evidence, not tests (docs/core.md,
// Scripted Runs). A graph from a fixture is all that script_make needs, as script_calls does.

@(private = "file")
BENCH_FIXTURES :: #directory + "../../fixtures/snapshots/"

// Reads and validates a fixture and builds its graph. The graph owns the snapshot, so
// graph.destroy frees both.
@(private = "file")
bench_graph :: proc(
	t: ^testing.T,
	rel: string,
	loc := #caller_location,
) -> (
	g: graph.Graph,
	ok: bool,
) {
	path := strings.concatenate({BENCH_FIXTURES, rel})
	defer delete(path)
	loaded, err, file_err, read_ok := snapshot.load_file(path)
	if !read_ok {
		testing.expectf(
			t,
			false,
			"%s: line %d: %s (file error %v)",
			rel,
			err.line,
			err.message,
			file_err,
			loc = loc,
		)
		return
	}
	return graph.build(loaded), true
}

// The ID of a node, for a test to say which one a choice was.
@(private = "file")
id_of :: proc(g: ^graph.Graph, node: i32) -> string {
	if node < 0 || int(node) >= len(g.snap.nodes) {
		return "(none)"
	}
	return g.snap.nodes[node].id
}

// ---------------------------------------------------------------------------
// The statistics: nearest-rank percentiles, the values at the ranks ceil(p n / 100) of the sorted
// samples.

@(test)
test_the_nearest_rank_of_a_percentile_is_a_ceiling :: proc(t: ^testing.T) {
	Case :: struct {
		count, percent, rank: int,
	}
	cases := [?]Case {
		{1, 50, 1},
		{1, 95, 1},
		{2, 50, 1},
		{2, 95, 2},
		{3, 50, 2},
		{4, 50, 2},
		{4, 95, 4},
		{5, 50, 3},
		{5, 95, 5},
		{20, 50, 10},
		{20, 95, 19}, // 0.95 x 20 is 19 exactly, whatever floating point makes of it
		{21, 95, 20},
		{60, 50, 30},
		{60, 95, 57},
		{100, 95, 95},
		{101, 95, 96}, // 95.95, rounded up
		{1000, 95, 950},
	}
	for entry in cases {
		testing.expectf(
			t,
			percentile_rank(entry.count, entry.percent) == entry.rank,
			"the rank of the percentile %d of %d samples is %d, want %d",
			entry.percent,
			entry.count,
			percentile_rank(entry.count, entry.percent),
			entry.rank,
		)
	}
}

@(test)
test_the_statistics_of_one_sample_are_the_sample :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	stats := stats_of([]f64{2.5})
	testing.expect_value(t, stats, Bench_Stats{p50 = 2.5, p95 = 2.5, max = 2.5, mean = 2.5})
}

@(test)
test_the_statistics_of_an_even_and_an_odd_count :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Four samples: the ranks are 2 and 4.
	even := stats_of([]f64{4, 1, 3, 2})
	testing.expect_value(t, even, Bench_Stats{p50 = 2, p95 = 4, max = 4, mean = 2.5})
	// Five samples: the ranks are 3 and 5.
	odd := stats_of([]f64{5, 1, 4, 2, 3})
	testing.expect_value(t, odd, Bench_Stats{p50 = 3, p95 = 5, max = 5, mean = 3})
	// Twenty samples: the rank of the 95th percentile is 19, and the maximum is not it.
	twenty := make([]f64, 20, context.temp_allocator)
	for i in 0 ..< 20 {
		twenty[(i * 7) % 20] = f64(i + 1) // an order that is not sorted
	}
	got := stats_of(twenty)
	testing.expect_value(t, got.p50, 10)
	testing.expect_value(t, got.p95, 19)
	testing.expect_value(t, got.max, 20)
	testing.expect_value(t, got.mean, 10.5)
	// Sixty samples, as a measured state has them: the ranks are 30 and 57.
	sixty := make([]f64, 60, context.temp_allocator)
	for i in 0 ..< 60 {
		sixty[(i * 11) % 60] = f64(i + 1)
	}
	got = stats_of(sixty)
	testing.expect_value(t, got.p50, 30)
	testing.expect_value(t, got.p95, 57)
	testing.expect_value(t, got.max, 60)
	testing.expect_value(t, got.mean, 30.5)
}

@(test)
test_the_statistics_of_unsorted_input_with_ties_leave_the_input_alone :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	samples := []f64{9, 1, 1, 1}
	stats := stats_of(samples)
	// Sorted: 1, 1, 1, 9, so rank 2 is a 1, and rank 4 is the 9.
	testing.expect_value(t, stats, Bench_Stats{p50 = 1, p95 = 9, max = 9, mean = 3})
	testing.expect(t, slice.equal(samples, []f64{9, 1, 1, 1}), "the samples were sorted in place")

	same := stats_of([]f64{2, 2, 2, 2, 2})
	testing.expect_value(t, same, Bench_Stats{p50 = 2, p95 = 2, max = 2, mean = 2})
	pair := stats_of([]f64{7, 3, 7, 3, 7, 3})
	testing.expect_value(t, pair, Bench_Stats{p50 = 3, p95 = 7, max = 7, mean = 5})
	// No sample, no number.
	testing.expect_value(t, stats_of(nil), Bench_Stats{})
}

@(test)
test_the_statistics_of_the_frames_are_in_milliseconds_by_section :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	frames := make([]Frame_Times, 3, context.temp_allocator)
	for i in 0 ..< 3 {
		frames[i][.Total] = time.Duration(i + 1) * time.Millisecond
		frames[i][.Ui] = time.Duration(2 * i + 1) * 500 * time.Microsecond // 0.5, 1.5, 2.5
		frames[i][.Swap] = 2 * time.Millisecond
	}
	stats := frame_stats(frames)
	testing.expect_value(t, stats[.Total], Bench_Stats{p50 = 2, p95 = 3, max = 3, mean = 2})
	testing.expect_value(t, stats[.Ui], Bench_Stats{p50 = 1.5, p95 = 2.5, max = 2.5, mean = 1.5})
	testing.expect_value(t, stats[.Swap], Bench_Stats{p50 = 2, p95 = 2, max = 2, mean = 2})
	testing.expect_value(t, stats[.Pick], Bench_Stats{})
}

// ---------------------------------------------------------------------------
// The text of the lines: what phase 5 reads.

@(test)
test_a_state_line_has_the_counts_and_every_section :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	stats: [Frame_Section]Bench_Stats
	stats[.Total] = {1.5, 3.25, 9, 2}
	stats[.Ui] = {0.1, 0.2, 0.3, 0.15}
	stats[.Camera] = {0.01, 0.02, 0.03, 0.02}
	stats[.Pick] = {0.5, 0.75, 1, 0.6}
	stats[.Draw] = {0.4, 0.6, 5, 0.5}
	stats[.Boxes] = {0.2, 0.3, 2.5, 0.25}
	stats[.Lines] = {0.1, 0.2, 2, 0.15}
	stats[.Labels] = {0.05, 0.1, 0.15, 0.08}
	stats[.Imgui] = {0.3, 0.4, 0.5, 0.35}
	stats[.Swap] = {0.8, 1.2, 4, 1}
	stats[.Capture] = {99, 99, 99, 99} // not part of a state line: a screenshot is never measured
	line := state_line(
		"package-calls",
		"2d",
		{frames = 60, boxes = 15, lines = 7, markers = 2, labels = 9},
		stats,
	)
	want :=
		"yggdra: bench state=package-calls view=2d frames=60 boxes=15 lines=7 markers=2 labels=9 " +
		"total=1.50/3.25/9.00 total_mean=2.00 ui=0.10/0.20/0.30 camera=0.01/0.02/0.03 " +
		"pick=0.50/0.75/1.00 draw=0.40/0.60/5.00 boxes=0.20/0.30/2.50 lines=0.10/0.20/2.00 " +
		"labels=0.05/0.10/0.15 imgui=0.30/0.40/0.50 swap=0.80/1.20/4.00"
	testing.expectf(t, line == want, "got\n%s\nwant\n%s", line, want)
}

@(test)
test_an_action_a_search_and_a_layout_line_say_what_they_measured :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(
		t,
		action_line("expand-package", "3d", 1.25, 17.5),
		"yggdra: bench action=expand-package view=3d ms=1.25 first_frame_ms=17.50",
	)
	testing.expect_value(
		t,
		action_line("reset", "2d", 0, 0.004),
		"yggdra: bench action=reset view=2d ms=0.00 first_frame_ms=0.00",
	)
	testing.expect_value(
		t,
		search_line("zzzzzz", 0, 0.75),
		"yggdra: bench search query=zzzzzz results=0 ms=0.75",
	)
	testing.expect_value(
		t,
		search_line("Mixed", 3, 12),
		"yggdra: bench search query=Mixed results=3 ms=12.00",
	)
	testing.expect_value(t, layout_line(.Flat, 3.5), "yggdra: bench layout meaning=flat ms=3.50")
	testing.expect_value(
		t,
		layout_line(.Import_Layer, 12.5),
		"yggdra: bench layout meaning=import_layer ms=12.50",
	)
}

@(test)
test_the_text_of_a_query_cannot_move_the_terminal :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The query is a name from the snapshot, which a terminal would obey if it held a control
	// sequence. Control characters, the line feed and the tab among them, and bytes that are not
	// UTF-8 are shown as `?`.
	line := search_line("a\x1b[2Jb\nc\td\x7fe\x85f\xffg", 1, 2)
	testing.expect_value(t, line, "yggdra: bench search query=a?[2Jb?c?d?e?f?g results=1 ms=2.00")
	// A name that is plain text, a non-Latin one included, is as it is.
	testing.expect_value(
		t,
		search_line("Größe 名前", 1, 2),
		"yggdra: bench search query=Größe 名前 results=1 ms=2.00",
	)
}

@(test)
test_the_views_and_the_sections_have_the_names_of_the_lines :: proc(t: ^testing.T) {
	testing.expect_value(t, view_name(.Top_Down), "2d")
	testing.expect_value(t, view_name(.Orbit), "3d")
	names := [Frame_Section]string {
		.Ui      = "ui",
		.Camera  = "camera",
		.Pick    = "pick",
		.Draw    = "draw",
		.Boxes   = "boxes",
		.Lines   = "lines",
		.Labels  = "labels",
		.Imgui   = "imgui",
		.Capture = "capture",
		.Swap    = "swap",
		.Total   = "total",
	}
	for section in Frame_Section {
		testing.expect_value(t, section_name(section), names[section])
	}
}

// ---------------------------------------------------------------------------
// What the bench chooses from a graph: the largest package of the module, and in it the
// declaration that makes the most calls.

@(test)
test_the_bench_chooses_the_largest_package_and_its_busiest_declaration :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Case :: struct {
		file, package_id, declaration_id: string,
	}
	cases := [?]Case {
		// calls.go holds 35 declarations and methods against 6 of `other`, and ExternalCalls makes five
		// calls edges, more than any other: ConcreteCalls makes four, Mixed three.
		{"golden/calls.jsonl", "go:example.com/calls", "go:example.com/calls#ExternalCalls"},
		// The root package of basic holds most; Describe makes three calls edges and no other
		// declaration makes more than one.
		{"golden/basic.jsonl", "go:example.com/basic", "go:example.com/basic#Describe"},
	}
	for entry in cases {
		g, ok := bench_graph(t, entry.file)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		package_node, found := bench_largest_package(&g)
		testing.expectf(t, found, "%s: no largest package", entry.file)
		testing.expect_value(t, id_of(&g, package_node), entry.package_id)
		declaration, has_declaration := bench_busiest_declaration(&g, package_node)
		testing.expectf(t, has_declaration, "%s: no declaration", entry.file)
		testing.expect_value(t, id_of(&g, declaration), entry.declaration_id)
		testing.expectf(
			t,
			g.package_of[declaration] == package_node,
			"%s: the declaration is not in the package",
			entry.file,
		)
	}
}

@(test)
test_the_largest_package_is_a_module_package_with_the_most_declarations_and_methods :: proc(
	t: ^testing.T,
) {
	defer free_all(context.temp_allocator)
	// An external package that holds more than any package of the module is not chosen, and of two
	// packages that hold as much, the first one is.
	text := fmt.tprintf(
		"%s\n%s\n",
		`{"type":"header","schema_version":0,"analyzer":{"name":"test","version":"0"},"context":{"module":"m"}}`,
		strings.join(
			{
				`{"type":"node","id":"go:ext","kind":"package","name":"ext","external":true}`,
				`{"type":"node","id":"go:ext#A","kind":"function","name":"A","parent":"go:ext","external":true}`,
				`{"type":"node","id":"go:ext#B","kind":"function","name":"B","parent":"go:ext","external":true}`,
				`{"type":"node","id":"go:ext#C","kind":"function","name":"C","parent":"go:ext","external":true}`,
				`{"type":"node","id":"go:m/a","kind":"package","name":"a","dir":"a"}`,
				`{"type":"node","id":"go:m/a#T","kind":"type","name":"T","parent":"go:m/a","loc":{"file":"a/a.go","line":1,"col":6}}`,
				`{"type":"node","id":"go:m/a#T.M","kind":"method","name":"M","parent":"go:m/a#T","loc":{"file":"a/a.go","line":2,"col":6}}`,
				`{"type":"node","id":"go:m/b","kind":"package","name":"b","dir":"b"}`,
				`{"type":"node","id":"go:m/b#F","kind":"function","name":"F","parent":"go:m/b","loc":{"file":"b/b.go","line":1,"col":6}}`,
				`{"type":"node","id":"go:m/b#G","kind":"function","name":"G","parent":"go:m/b","loc":{"file":"b/b.go","line":2,"col":6}}`,
				`{"type":"node","id":"go:m/c","kind":"package","name":"c","dir":"c"}`,
				`{"type":"node","id":"go:m/c#F","kind":"function","name":"F","parent":"go:m/c","loc":{"file":"c/c.go","line":1,"col":6}}`,
				`{"type":"complete","nodes":12,"edges":0,"diagnostics":0}`,
			},
			"\n",
			context.temp_allocator,
		),
	)
	loaded, err, read_ok := snapshot.read(transmute([]byte)text)
	if !testing.expectf(
		t,
		read_ok,
		"the stream was rejected at line %d: %s",
		err.line,
		err.message,
	) {
		return
	}
	g := graph.build(loaded)
	defer graph.destroy(&g)
	package_node, found := bench_largest_package(&g)
	testing.expect(t, found, "no largest package")
	// a holds a type and a method, b two functions: two each, so the first by index, which is a.
	testing.expect_value(t, id_of(&g, package_node), "go:m/a")
	// Its busiest declaration, when none makes a calls edge, is the first one: the type.
	declaration, has_declaration := bench_busiest_declaration(&g, package_node)
	testing.expect(t, has_declaration, "no declaration")
	testing.expect_value(t, id_of(&g, declaration), "go:m/a#T")
}

@(test)
test_the_bench_needs_a_package_with_a_declaration_and_a_declaration_with_a_calls_edge :: proc(
	t: ^testing.T,
) {
	defer free_all(context.temp_allocator)
	// No node at all.
	minimal, minimal_ok := bench_graph(t, "valid/minimal.jsonl")
	if minimal_ok {
		defer graph.destroy(&minimal)
		_, found := bench_largest_package(&minimal)
		testing.expect(t, !found, "minimal has a largest package")
		app := App {
			g = &minimal,
		}
		_, error := script_make("bench", &app, context.temp_allocator)
		testing.expect(t, strings.contains(error, "--script bench needs"), error)
		testing.expectf(
			t,
			strings.contains(error, "package") && strings.contains(error, "declaration"),
			"the reason does not say what is missing: %q",
			error,
		)
	}

	// A package with a declaration, and no calls edge.
	text := fmt.tprintf(
		"%s\n%s\n",
		`{"type":"header","schema_version":0,"analyzer":{"name":"test","version":"0"},"context":{"module":"m"}}`,
		strings.join(
			{
				`{"type":"node","id":"go:m","kind":"package","name":"m","dir":"."}`,
				`{"type":"node","id":"go:m#F","kind":"function","name":"F","parent":"go:m","loc":{"file":"m.go","line":1,"col":6}}`,
				`{"type":"complete","nodes":2,"edges":0,"diagnostics":0}`,
			},
			"\n",
			context.temp_allocator,
		),
	)
	loaded, err, read_ok := snapshot.read(transmute([]byte)text)
	if !testing.expectf(
		t,
		read_ok,
		"the stream was rejected at line %d: %s",
		err.line,
		err.message,
	) {
		return
	}
	g := graph.build(loaded)
	defer graph.destroy(&g)
	app := App {
		g = &g,
	}
	_, error := script_make("bench", &app, context.temp_allocator)
	testing.expect(t, strings.contains(error, "--script bench needs"), error)
	testing.expectf(
		t,
		strings.contains(error, "calls"),
		"the reason does not name the calls edge: %q",
		error,
	)
}

// ---------------------------------------------------------------------------
// The script: its steps are the states, in order, and the search.

@(test)
test_the_bench_of_the_calls_fixture_has_the_states_in_two_views_and_the_search :: proc(
	t: ^testing.T,
) {
	defer free_all(context.temp_allocator)
	g, ok := bench_graph(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	app := App {
		g = &g,
	}
	script, error := script_make("bench", &app, context.temp_allocator)
	if !testing.expectf(t, error == "", "script_make: %s", error) {
		return
	}
	testing.expect_value(t, script.name, "bench")
	if !testing.expect(t, script.bench != nil, "the script has no bench") {
		return
	}
	b := script.bench
	testing.expect_value(t, id_of(&g, b.package_node), "go:example.com/calls")
	testing.expect_value(t, id_of(&g, b.declaration), "go:example.com/calls#ExternalCalls")
	testing.expect_value(t, id_of(&g, b.subject), "go:example.com/calls#Mixed")
	testing.expect_value(t, id_of(&g, script.subject), "go:example.com/calls#Mixed")

	// The screenshots, one for each state of each view, in the order of the states: the 2D states,
	// the search, then the 3D states.
	shots := make([dynamic]string, context.temp_allocator)
	for step in script.steps {
		if step.screenshot != "" {
			append(&shots, step.screenshot)
		}
	}
	want := [?]string {
		"bench-00-overview-imports-2d",
		"bench-01-overview-calls-2d",
		"bench-02-overview-calls-all-2d",
		"bench-03-package-calls-2d",
		"bench-04-package-selected-2d",
		"bench-05-everything-calls-2d",
		"bench-06-everything-selected-2d",
		"bench-07-search-2d",
		"bench-08-overview-imports-3d",
		"bench-09-overview-calls-3d",
		"bench-10-overview-calls-all-3d",
		"bench-11-package-calls-3d",
		"bench-12-package-selected-3d",
		"bench-13-everything-calls-3d",
		"bench-14-everything-selected-3d",
	}
	testing.expectf(t, slice.equal(shots[:], want[:]), "got\n%q\nwant\n%q", shots[:], want[:])

	// Each state is a step with its action and 10 frames that are not measured, and then a step
	// that visits the 60 points of the grid and writes the screenshot after them. The search
	// types the name of the package, then presses Backspace once for each of its characters.
	measured, entered, grid := 0, 0, 0
	for step in script.steps {
		if step.screenshot != "" {
			measured += 1
			testing.expect_value(t, step.settle, 0)
			testing.expect(t, step.check != nil, "a measure step has no check")
			testing.expect(t, step.action != nil, "a measure step does not start the recording")
			if len(step.ops) == GRID_POINTS {
				grid += 1
				for op, i in step.ops {
					move, is_move := op.(Move_To)
					testing.expectf(t, is_move, "%s: the operation %d is not a move", step.name, i)
					testing.expect_value(t, move.target, Target{kind = .View_Grid, index = i})
				}
			}
		}
		if step.settle == BENCH_SETTLE_FRAMES {
			entered += 1
			testing.expect(t, step.action != nil, "an enter step has no action")
			testing.expect(t, step.check != nil, "an enter step has no check")
			testing.expect_value(t, step.screenshot, "")
		}
	}
	testing.expect_value(t, measured, 15)
	testing.expect_value(t, grid, 14)
	testing.expect_value(t, entered, 15)
	// The layout, two passes of seven states in two steps each and the two steps that put the
	// expansion and the kind back, the three steps of the search, and the queries.
	testing.expect_value(t, len(script.steps), 1 + 2 * (7 * 2 + 2) + 3 + 1)
	testing.expect_value(t, len(script.steps), 37)
	testing.expect_value(t, script.steps[0].name, "layout")
	testing.expect_value(t, script.steps[len(script.steps) - 1].name, "queries")
	// The steps that put the expansion and the kind back come after the last state of a pass, and
	// before the search or the next pass.
	for view_text in ([?]string{"2d", "3d"}) {
		for name in ([?]string{"collapse-everything-", "kind-imports-"}) {
			full := strings.concatenate({name, view_text}, context.temp_allocator)
			count := 0
			for step in script.steps {
				if step.name == full {
					count += 1
					testing.expect_value(t, step.settle, BENCH_END_SETTLE_FRAMES)
					testing.expect(t, step.action != nil, "the step has no action")
					testing.expect_value(t, step.screenshot, "")
				}
			}
			testing.expectf(t, count == 1, "%d steps are named %s", count, full)
		}
	}

	// The search of the package `calls`: five characters typed, and five Backspace presses.
	found := false
	for step in script.steps {
		if step.screenshot != "bench-07-search-2d" {
			continue
		}
		found = true
		if !testing.expect_value(t, len(step.ops), 6) {
			continue
		}
		typed, is_text := step.ops[0].(Type_Text)
		testing.expect(t, is_text, "the search does not begin by typing")
		testing.expect_value(t, typed.text, "calls")
		for op in step.ops[1:] {
			press, is_press := op.(Press_Key)
			testing.expect(t, is_press, "the search does not erase with keys")
			testing.expect_value(t, press.key, renderer.Key.Backspace)
		}
	}
	testing.expect(t, found, "no step writes the screenshot of the search")

	// The queries: the first character of the name, its first two, the name, the subject's name,
	// and a text that nothing contains.
	testing.expect_value(t, len(b.queries), 5)
	for query, i in ([?]string{"c", "ca", "calls", "Mixed", "zzzzzz"}) {
		if i < len(b.queries) {
			testing.expect_value(t, b.queries[i], query)
		}
	}
}

@(test)
test_the_bench_of_the_basic_fixture_chooses_its_own_package_and_queries :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	g, ok := bench_graph(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	app := App {
		g = &g,
	}
	script, error := script_make("bench", &app, context.temp_allocator)
	if !testing.expectf(t, error == "", "script_make: %s", error) {
		return
	}
	b := script.bench
	testing.expect_value(t, id_of(&g, b.package_node), "go:example.com/basic")
	testing.expect_value(t, id_of(&g, b.declaration), "go:example.com/basic#Describe")
	// The subject is the one of the `calls` script.
	subject, _ := calls_subject(&g)
	testing.expect_value(t, b.subject, subject)
	if testing.expect_value(t, len(b.queries), 5) {
		testing.expect_value(t, b.queries[0], "b")
		testing.expect_value(t, b.queries[1], "ba")
		testing.expect_value(t, b.queries[2], "basic")
		testing.expect_value(t, b.queries[3], g.snap.nodes[subject].name)
		testing.expect_value(t, b.queries[4], "zzzzzz")
	}
}

@(test)
test_the_names_of_a_state_are_the_names_of_its_screenshots :: proc(t: ^testing.T) {
	names := [Bench_State]string {
		.Overview_Imports    = "overview-imports",
		.Overview_Calls      = "overview-calls",
		.Overview_Calls_All  = "overview-calls-all",
		.Package_Calls       = "package-calls",
		.Package_Selected    = "package-selected",
		.Everything_Calls    = "everything-calls",
		.Everything_Selected = "everything-selected",
		.Search              = "search",
	}
	for state in Bench_State {
		testing.expect_value(t, state_name(state), names[state])
	}
	actions := [Bench_Action]string {
		.Reset_2d            = "reset",
		.Reset_3d            = "reset",
		.Kind_Calls          = "kind-calls",
		.Mode_All            = "mode-all",
		.Expand_Package      = "expand-package",
		.Select_Declaration  = "select-declaration",
		.Expand_Everything   = "expand-everything",
		.Select_Subject      = "select-subject",
		.Collapse_Everything = "collapse-everything",
		.Kind_Imports        = "kind-imports",
	}
	for action in Bench_Action {
		testing.expect_value(t, action_name(action), actions[action])
	}
}

// ---------------------------------------------------------------------------
// The grid that the pointer visits, and what the recorder keeps of a frame.

@(test)
test_the_grid_is_ten_columns_and_six_rows_of_the_view_row_by_row :: proc(t: ^testing.T) {
	view_rect := renderer.Rect{{280, 0}, {960, 600}} // 680 x 600: cells of 68 x 100
	testing.expect_value(t, GRID_POINTS, 60)
	testing.expect_value(t, grid_point(view_rect, 0), [2]f32{314, 50})
	testing.expect_value(t, grid_point(view_rect, 1), [2]f32{382, 50})
	testing.expect_value(t, grid_point(view_rect, 9), [2]f32{926, 50})
	testing.expect_value(t, grid_point(view_rect, 10), [2]f32{314, 150})
	testing.expect_value(t, grid_point(view_rect, 59), [2]f32{926, 550})
	// Every point lies inside the view, and the 60 are 60 different places.
	for i in 0 ..< GRID_POINTS {
		point := grid_point(view_rect, i)
		testing.expectf(
			t,
			point.x > view_rect.min.x &&
			point.x < view_rect.max.x &&
			point.y > view_rect.min.y &&
			point.y < view_rect.max.y,
			"the point %d, %v, lies outside the view",
			i,
			point,
		)
		for j in 0 ..< i {
			testing.expectf(
				t,
				grid_point(view_rect, j) != point,
				"the points %d and %d are both %v",
				j,
				i,
				point,
			)
		}
	}
}

@(test)
test_the_recorder_keeps_the_frames_between_its_start_and_its_stop_and_no_capture :: proc(
	t: ^testing.T,
) {
	b := Bench{}
	defer delete(b.frames)
	frame_of :: proc(milliseconds: int) -> Frame_Times {
		times: Frame_Times
		times[.Total] = time.Duration(milliseconds) * time.Millisecond
		return times
	}

	// Not recording: nothing is kept.
	bench_frame_done(&b, frame_of(1), false)
	testing.expect_value(t, len(b.frames), 0)

	b.recording = true
	bench_frame_done(&b, frame_of(2), false)
	bench_frame_done(&b, frame_of(3), false)
	// A frame that wrote a screenshot is not part of the statistics.
	bench_frame_done(&b, frame_of(40), true)
	bench_frame_done(&b, frame_of(4), false)
	testing.expect_value(t, len(b.frames), 3)
	for frame, i in b.frames {
		testing.expect_value(t, frame[.Total], time.Duration(i + 2) * time.Millisecond)
	}
	b.recording = false
	bench_frame_done(&b, frame_of(5), false)
	testing.expect_value(t, len(b.frames), 3)

	// The first frame after an action is timed apart, and is no sample, whether or not the
	// recording is on.
	b.first_frame_pending = true
	bench_frame_done(&b, frame_of(50), false)
	testing.expect(t, !b.first_frame_pending, "the first frame is still pending")
	testing.expect_value(t, b.first_frame, 50 * time.Millisecond)
	testing.expect_value(t, len(b.frames), 3)
	b.recording, b.first_frame_pending = true, true
	bench_frame_done(&b, frame_of(60), false)
	testing.expect_value(t, b.first_frame, 60 * time.Millisecond)
	testing.expect_value(t, len(b.frames), 3)
	bench_frame_done(&b, frame_of(6), false)
	testing.expect_value(t, len(b.frames), 4)
	testing.expect_value(t, b.first_frame, 60 * time.Millisecond)
}
