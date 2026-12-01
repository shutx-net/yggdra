package main

import "../graph"
import "../renderer"
import "../snapshot"
import "../ui"
import "../view"
import "core:fmt"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"

// The `panel` script: the panels of the viewer, driven through Dear ImGui's input path like a user
// would. The project tree is the view's expansion: it starts with every directory open, and opening
// the package's row expands its box, so that its declarations are boxes of the view. The script
// clicks the package and a declaration of it in the tree, reads the
// details of each (the calls of the declaration with the unresolved one, the imports of the
// package opened to their sites, and the links that select the other end, a declaration, or the
// package), then types into the search, deletes a character, presses Escape and Enter, and clicks
// the first result. It sets the hops, opens the Snapshot tab, turns the wheel over each panel and
// over the view, and resizes the window. A check after each step reads what the panels recorded
// and compares it with what core/view and the graph say, and a check that fails ends the run with
// status 3.
//
// A step's targets are resolved from the last frame, so a step that changes the tree is followed
// by a step that clicks what it showed.

// The package that the script works on, and a declaration of it: the first package of the first
// directory, and its first declaration. The tree shows the package from the start, and the
// declaration after the package's row is opened.
script_panel :: proc(
	app: ^App,
	allocator := context.allocator,
) -> (
	script: Script,
	error: string,
) {
	g := app.g
	if len(g.roots) == 0 || len(g.groups[g.roots[0]].packages) == 0 {
		return {}, "--script panel needs a package in the first directory of the snapshot"
	}
	root := g.roots[0]
	package_node := g.groups[root].packages[0]
	declaration := i32(-1)
	if len(g.children[package_node]) > 0 {
		declaration = g.children[package_node][0]
	}
	query := g.snap.nodes[package_node].name
	if query == "" {
		return {}, "--script panel needs a package with a name"
	}
	typed := strings.concatenate({query, "q"}, allocator)
	search_input := Target {
		kind = .Search_Input,
	}
	// The box of the package in the flat layout, which the 2D view shows.
	flat_boxes := renderer.build_draw_boxes(g, app.layouts[.Flat], context.temp_allocator)
	package_box := renderer.node_box(flat_boxes, len(g.groups), package_node)

	steps := make([dynamic]Script_Step, 0, 32, allocator)
	append(
		&steps,
		Script_Step {
			name = "start",
			settle = 3,
			check = check_panel_start,
			screenshot = "20-start",
		},
		// The first directory is open at the start: nothing is clicked, and the step checks it.
		Script_Step {
			name = "open-root",
			settle = 3,
			check = check_root_opened,
			screenshot = "21-tree-root",
		},
		Script_Step {
			name = "tree-package",
			action = save_camera,
			ops = ops_of(allocator, Click{Target{kind = .Tree_Node, index = int(package_node)}}),
			settle = 3,
			check = check_tree_package,
			screenshot = "22-tree-package",
		},
	)
	if declaration >= 0 {
		append(
			&steps,
			Script_Step {
				name = "open-package",
				ops = ops_of(
					allocator,
					Click{Target{kind = .Tree_Node_Arrow, index = int(package_node)}},
				),
				settle = 3,
				check = check_package_opened,
				screenshot = "23-tree-package-open",
			},
			Script_Step {
				name = "tree-declaration",
				action = save_camera,
				ops = ops_of(
					allocator,
					Click{Target{kind = .Tree_Node, index = int(declaration)}},
				),
				settle = 3,
				check = check_tree_declaration,
				screenshot = "24-tree-declaration",
			},
		)
	}
	append_details_steps(&steps, g, package_node, declaration, allocator)
	append(
		&steps,
		Script_Step{name = "reset", action = reset_2d, settle = 3, check = check_reset},
		Script_Step {
			name = "type-search",
			ops = ops_of(allocator, Click{search_input}, Type_Text{typed}),
			settle = 3,
			check = check_search_typed,
			screenshot = "30-search-typed",
		},
		Script_Step {
			name = "backspace",
			ops = ops_of(allocator, Press_Key{.Backspace}),
			settle = 3,
			check = check_search_backspace,
		},
		Script_Step {
			name = "escape",
			ops = ops_of(allocator, Press_Key{.Escape}),
			settle = 3,
			check = check_search_escape,
			screenshot = "31-search-escape",
		},
		Script_Step {
			name = "enter",
			ops = ops_of(allocator, Click{search_input}, Type_Text{query}, Press_Key{.Enter}),
			settle = 3,
			check = check_search_enter,
			screenshot = "32-search-enter",
		},
		Script_Step {
			name = "escape-restores",
			ops = ops_of(allocator, Click{search_input}, Type_Text{"z"}, Press_Key{.Escape}),
			settle = 3,
			check = check_search_restored,
		},
		Script_Step {
			name = "click-result",
			action = save_camera,
			ops = ops_of(allocator, Click{Target{kind = .Result, index = 0}}),
			settle = 3,
			check = check_result_clicked,
			screenshot = "33-search-result",
		},
		Script_Step {
			name = "close-root",
			ops = ops_of(allocator, Click{Target{kind = .Tree_Group_Arrow, index = int(root)}}),
			settle = 3,
			check = check_root_closed,
		},
		// The directory's box is collapsed in the view too, with the package inside it, so the
		// directory opens again before the package is clicked in the view.
		Script_Step {
			name = "reopen-root",
			ops = ops_of(allocator, Click{Target{kind = .Tree_Group_Arrow, index = int(root)}}),
			settle = 3,
			check = check_root_reopened,
		},
		Script_Step {
			name = "clear-selection",
			ops = ops_of(allocator, Click{Target{kind = .Corner}}),
			settle = 3,
			check = check_selection_cleared,
		},
		Script_Step {
			name = "view-click",
			ops = ops_of(allocator, Click{Target{kind = .Box_Top, index = int(package_box)}}),
			settle = 3,
			check = check_view_click_revealed,
			screenshot = "34-view-click",
		},
		Script_Step {
			name = "hops-2",
			ops = ops_of(allocator, Click{Target{kind = .Hops, index = 2}}),
			settle = 3,
			check = check_hops_2,
			screenshot = "40-hops-2",
		},
		Script_Step {
			name = "hops-1",
			ops = ops_of(allocator, Click{Target{kind = .Hops, index = 1}}),
			settle = 3,
			check = check_hops_1,
		},
		Script_Step {
			name = "snapshot-tab",
			ops = ops_of(allocator, Click{Target{kind = .Tab_Snapshot}}),
			settle = 3,
			check = check_snapshot_tab,
			screenshot = "41-snapshot-tab",
		},
		Script_Step {
			name = "selection-tab",
			ops = ops_of(allocator, Click{Target{kind = .Tab_Selection}}),
			settle = 3,
			check = check_selection_tab,
		},
		Script_Step {
			name = "wheel-left-panel",
			action = save_camera,
			ops = ops_of(allocator, Wheel_At{Target{kind = .Left_Panel}, 6, 1}),
			settle = 3,
			check = check_camera_unchanged,
		},
		Script_Step {
			name = "wheel-right-panel",
			action = save_camera,
			ops = ops_of(allocator, Wheel_At{Target{kind = .Right_Panel}, 6, 1}),
			settle = 3,
			check = check_camera_unchanged,
		},
		Script_Step {
			name = "wheel-view",
			action = save_camera,
			ops = ops_of(allocator, Wheel_At{Target{kind = .View_Centre}, 6, 1}),
			settle = 3,
			check = check_zoomed_view,
		},
		Script_Step{name = "reset-view", action = reset_2d, settle = 3, check = check_reset},
		Script_Step {
			name = "resized",
			action = Resize_Window{{1024, 640}},
			settle = 6,
			check = check_panels_resized,
			screenshot = "50-resized",
		},
	)
	return {
			name = "panel",
			steps = steps[:],
			package_node = package_node,
			declaration = declaration,
			query = query,
		},
		""
}

// ---------------------------------------------------------------------------
// The checks of the tree.

// How many rows the tree has at the start: every directory is open and every package closed, so a
// row for each directory and each package, which are the boxes that the view shows.
rows_at_start :: proc(g: ^graph.Graph) -> int {
	return len(g.groups) + g.counts.module_packages + g.counts.external_packages
}

check_panel_start :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	if panels.search_input == {} {
		return false, "the panel recorded no search input"
	}
	if want := rows_at_start(app.g); len(app.panels.tree.rows) != want {
		return false, fmt.tprintf(
			"the tree starts with %d rows, not the %d directories and packages",
			len(app.panels.tree.rows),
			want,
		)
	}
	if passed, why := check_rows_drawn(env, len(app.panels.tree.rows)); !passed {
		return false, why
	}
	return check_overview_2d(env)
}

// The first directory is open from the start, as every directory is: its row is open and nothing
// was clicked, the rows are those of the start, and the boxes below it are shown.
check_root_opened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	tree := &app.panels.tree
	root := app.g.roots[0]
	if row := view.tree_row_of(tree, .Group, root); row != 0 || !view.tree_is_open(tree, 0) {
		return false, fmt.tprintf("the first directory is at the row %d and is not open", row)
	}
	want := rows_at_start(app.g)
	if len(tree.rows) != want {
		return false, fmt.tprintf(
			"the tree has %d rows with the first directory open, want %d",
			len(tree.rows),
			want,
		)
	}
	if !app.state.expanded[graph.box_of_group(app.g, root)] {
		return false, "the box of the first directory is not expanded in the view"
	}
	if passed, why := check_rows_drawn(env, want); !passed {
		return false, why
	}
	if app.state.selection.kind != .None {
		return false, "opening a row selected something"
	}
	return true, ""
}

// The arrow of the first directory opened it again: the package inside it has a row and a box, as
// before it closed.
check_root_reopened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	tree := &app.panels.tree
	if row := view.tree_row_of(tree, .Group, app.g.roots[0]);
	   row != 0 || !view.tree_is_open(tree, 0) {
		return false, fmt.tprintf("the first directory is at the row %d and is not open", row)
	}
	node := env.script.package_node
	if view.tree_row_of(tree, .Node, node) < 0 {
		return false, "the tree has no row for the package after the directory opened"
	}
	if !view.box_visible(&app.state, graph.box_of_node(app.g, node)) {
		return false, "the package has no box in the view after the directory opened"
	}
	if want := expected_boxes(app); len(tree.rows) != want {
		return false, fmt.tprintf(
			"the tree has %d rows, the view shows %d boxes",
			len(tree.rows),
			want,
		)
	}
	return check_drawn(env)
}

// The tree drew its first rows, up to what fits in the panel.
check_rows_drawn :: proc(env: ^Script_Env, rows: int) -> (ok: bool, message: string) {
	panels := &env.app.panels
	for row in 0 ..< min(rows, 8) {
		if _, found := recorded_row(panels.tree_rows[:], i32(row)); !found {
			return false, fmt.tprintf("the panel did not draw the tree row %d of %d", row, rows)
		}
	}
	return true, ""
}

// The selection is the node, the camera frames what core/view says it frames, and the panels
// agree with the click: the row of the tree is where the user left it.
check_node_selected_by_tree :: proc(
	env: ^Script_Env,
	node: i32,
	rows: int,
) -> (
	ok: bool,
	message: string,
) {
	app := env.app
	want := view.Selection{.Node, node}
	if app.state.selection != want {
		return false, fmt.tprintf("the click selected %v, not %v", app.state.selection, want)
	}
	if len(app.panels.tree.rows) != rows {
		return false, fmt.tprintf(
			"the tree has %d rows after the click, want %d: a click only selects",
			len(app.panels.tree.rows),
			rows,
		)
	}
	if app.panels.tree.seen != want {
		return false, "the tree did not take the click as seen, and would scroll to it"
	}
	return check_selection_framed(env)
}

check_tree_package :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if env.app.camera == env.saved_camera {
		return false, "the click on the package did not move the camera"
	}
	return check_node_selected_by_tree(env, env.script.package_node, rows_at_start(env.app.g))
}

check_package_opened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	node := env.script.package_node
	want := rows_at_start(app.g) + len(app.g.children[node])
	if len(app.panels.tree.rows) != want {
		return false, fmt.tprintf(
			"the tree has %d rows after the package opened, want %d",
			len(app.panels.tree.rows),
			want,
		)
	}
	if app.state.selection != (view.Selection{.Node, node}) {
		return false, fmt.tprintf(
			"opening the package changed the selection to %v",
			app.state.selection,
		)
	}
	// Opening the row expanded the package's box: its declarations are boxes of the view, and the
	// frame drew them.
	if !app.state.expanded[graph.box_of_node(app.g, node)] {
		return false, "opening the row did not expand the box of the package"
	}
	for child in app.g.children[node] {
		if !view.box_visible(&app.state, graph.box_of_node(app.g, child)) {
			return false, fmt.tprintf(
				"the declaration %s has no box after its package opened",
				app.g.snap.nodes[child].id,
			)
		}
	}
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	return check_rows_drawn(env, want)
}

check_tree_declaration :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	want := rows_at_start(app.g) + len(app.g.children[env.script.package_node])
	return check_node_selected_by_tree(env, env.script.declaration, want)
}

// The camera frames what core/view says the selection needs: every corner of the boxes that
// view.frame_targets names, projected with the camera of the last frame, lies in the view.
check_selection_framed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	nodes, groups := view.frame_targets(&app.state)
	defer delete(nodes)
	defer delete(groups)
	meaning := renderer.meaning_of(app.camera.preset)
	bounds := renderer.frame_bounds(
		app.g,
		app.r.boxes[meaning],
		app.r.extents[meaning],
		nodes,
		groups,
		app.state.shown.visible,
	)
	defer delete(bounds)
	if len(bounds) == 0 {
		return false, "the selection has nothing to frame"
	}
	projector := renderer.projector_make(app.raylib_camera, app.window)
	view_rect := app.rects.view
	centre := rect_centre(view_rect)
	half := (view_rect.max - view_rect.min) * 0.5
	for box in bounds {
		for corner in 0 ..< 8 {
			point := [3]f32 {
				box.min.x if corner & 1 == 0 else box.max.x,
				box.min.y if corner & 2 == 0 else box.max.y,
				box.min.z if corner & 4 == 0 else box.max.z,
			}
			pixel, _, in_front := renderer.project(&projector, point)
			if !in_front {
				return false, fmt.tprintf(
					"the corner %v of a framed box is behind the camera",
					point,
				)
			}
			if max(abs(pixel.x - centre.x) / half.x, abs(pixel.y - centre.y) / half.y) > 1.01 {
				return false, fmt.tprintf(
					"the corner %v of a framed box is at the pixel %v, outside the view %v to %v",
					point,
					pixel,
					view_rect.min,
					view_rect.max,
				)
			}
		}
	}
	return true, ""
}

// ---------------------------------------------------------------------------
// The checks of the search.

// The input holds `text`, is active or not, and the results are what graph.search gives for it.
check_search :: proc(env: ^Script_Env, text: string, active: bool) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	if got := ui.search_text(panels); got != text {
		return false, fmt.tprintf("the search input holds %q, want %q", got, text)
	}
	if panels.search_active != active {
		return false, fmt.tprintf(
			"the search input is active: %v, want %v",
			panels.search_active,
			active,
		)
	}
	want := graph.search(
		app.g,
		text,
		view.MAX_SEARCH_RESULTS,
		view.SEARCH_KINDS,
		context.temp_allocator,
	)
	if panels.search.text != text || !slice.equal(panels.search.results, want) {
		return false, fmt.tprintf(
			"the search holds the text %q and %d results, want %q and %d",
			panels.search.text,
			len(panels.search.results),
			text,
			len(want),
		)
	}
	if rl.WindowShouldClose() {
		return false, "the program is closing"
	}
	return true, ""
}

check_search_typed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_search(env, fmt.tprintf("%sq", env.script.query), true)
}

check_search_backspace :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	passed, why := check_search(env, env.script.query, true)
	if passed && len(env.app.panels.search.results) == 0 {
		return false, fmt.tprintf("the search for %q found nothing", env.script.query)
	}
	return passed, why
}

// Escape ends the editing and gives back the text that the input had when the editing began, which
// was nothing, and the program still runs.
check_search_escape :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_search(env, "", false)
}

// Enter ends the editing and keeps the text.
check_search_enter :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	passed, why := check_search(env, env.script.query, false)
	if passed && len(env.app.panels.search.results) == 0 {
		return false, fmt.tprintf("the search for %q found nothing", env.script.query)
	}
	return passed, why
}

// The text that the input had when this editing began was the query, so Escape gives it back.
check_search_restored :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_search(env, env.script.query, false)
}

// The click on the first result selected it and framed the camera on it, and the tree opened to
// its row and scrolled to it.
check_result_clicked :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	if len(panels.search.results) == 0 {
		return false, "the search has no result to click"
	}
	node := panels.search.results[0]
	if want := (view.Selection{.Node, node}); app.state.selection != want {
		return false, fmt.tprintf(
			"the click selected %v, not the first result %v",
			app.state.selection,
			want,
		)
	}
	if app.camera == env.saved_camera {
		return false, "the click on the result did not move the camera"
	}
	if passed, why := check_selection_framed(env); !passed {
		return false, why
	}
	row := view.tree_row_of(&panels.tree, .Node, node)
	if row < 0 {
		return false, "the tree did not open to the row of the selected result"
	}
	if _, drawn := recorded_row(panels.tree_rows[:], row); !drawn {
		return false, fmt.tprintf(
			"the tree did not scroll to the row %d of the selected result",
			row,
		)
	}
	return true, ""
}

// ---------------------------------------------------------------------------
// The details of the selection.

// The steps that read the details: the declaration's, then the package's, with the links that
// select what they name. Which of them there are depends on the snapshot: a declaration without
// calls has no entry to open, and a package without imports has none either.
append_details_steps :: proc(
	steps: ^[dynamic]Script_Step,
	g: ^graph.Graph,
	package_node, declaration: i32,
	allocator := context.allocator,
) {
	calls_out := 0
	if declaration >= 0 {
		for e in g.out_edges[declaration] {
			calls_out += 1 if g.snap.edges[e].kind == .Calls else 0
		}
	}
	imports_out := len(g.imports_out[package_node])
	package_row := Target {
		kind  = .Tree_Node,
		index = int(package_node),
	}
	if declaration >= 0 {
		append(
			steps,
			Script_Step {
				name = "details-declaration",
				settle = 3,
				check = check_details_declaration,
				screenshot = "25-details-calls",
			},
		)
		if calls_out > 0 {
			append(
				steps,
				Script_Step {
					name = "open-calls-entry",
					ops = ops_of(
						allocator,
						Click{Target{kind = .Detail_Entry_Arrow, index = 0}},
						Move_To{Target{kind = .Corner}},
					),
					settle = 3,
					check = check_entry_opened,
					screenshot = "26-details-calls-open",
				},
			)
		}
		append(
			steps,
			Script_Step {
				name = "tree-package-again",
				action = save_camera,
				ops = ops_of(allocator, Click{package_row}),
				settle = 3,
				check = check_tree_package_again,
			},
		)
	}
	if imports_out > 0 {
		append(
			steps,
			Script_Step {
				name = "open-imports-entry",
				ops = ops_of(
					allocator,
					Click{Target{kind = .Detail_Entry_Arrow, index = 0}},
					Move_To{Target{kind = .Corner}},
				),
				settle = 3,
				check = check_entry_opened,
				screenshot = "27-details-imports-open",
			},
		)
	}
	if declaration >= 0 {
		append(
			steps,
			Script_Step {
				name = "click-member",
				ops = ops_of(allocator, Click{Target{kind = .Detail_Member, index = 0}}),
				settle = 3,
				check = check_member_clicked,
				screenshot = "28-details-member",
			},
			Script_Step {
				name = "click-package-link",
				ops = ops_of(allocator, Click{Target{kind = .Detail_Fact, index = 0}}),
				settle = 3,
				check = check_package_link_clicked,
			},
		)
	}
	if imports_out > 0 {
		append(
			steps,
			Script_Step {
				name = "click-other-end",
				ops = ops_of(allocator, Click{Target{kind = .Detail_Entry, index = 0}}),
				settle = 3,
				check = check_other_end_clicked,
				screenshot = "29-details-other-end",
			},
		)
	}
}

// The edges of a node of one kind, in the order of the graph's lists: those that start at it, or
// those that end at it.
edges_of :: proc(
	g: ^graph.Graph,
	node: i32,
	direction: graph.Direction,
	kind: snapshot.Edge_Kind,
) -> []i32 {
	list := make([dynamic]i32, context.temp_allocator)
	edges := g.out_edges[node] if direction == .Out else g.in_edges[node]
	for e in edges {
		if g.snap.edges[e].kind == kind {
			append(&list, e)
		}
	}
	return list[:]
}

// The section of the details with these edges, or -1.
find_section :: proc(
	d: ^view.Details,
	direction: graph.Direction,
	kind: snapshot.Edge_Kind,
) -> int {
	for section, i in d.sections {
		if section.direction == direction && section.kind == kind {
			return i
		}
	}
	return -1
}

// The details are those of the selected declaration: the calls it makes and the calls it gets,
// each entry with the other end that the graph's edge has (none for an unresolved edge), its
// certainty, and its sites, and every row drawn. An unresolved entry is never called established.
check_details_declaration :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	g := app.g
	node := env.script.declaration
	if panels.tab_selection == {} {
		return false, "the panel recorded no Selection tab"
	}
	if panels.tab != .Selection {
		return false, fmt.tprintf("the right panel shows the tab %v", panels.tab)
	}
	if panels.details.selection != (view.Selection{.Node, node}) {
		return false, fmt.tprintf(
			"the details are for %v, not the declaration %d",
			panels.details.selection,
			node,
		)
	}
	entries := 0
	for direction in graph.Direction {
		want := edges_of(g, node, direction, .Calls)
		section := find_section(&panels.details, direction, .Calls)
		if section < 0 {
			return false, fmt.tprintf("the details have no calls section for %v", direction)
		}
		got := panels.details.sections[section].entries
		if len(got) != len(want) {
			return false, fmt.tprintf(
				"the %v calls of the declaration are %d entries, want %d",
				direction,
				len(got),
				len(want),
			)
		}
		for entry, i in got {
			edge := g.snap.edges[want[i]]
			other := edge.target if direction == .Out else edge.source
			if entry.edge != want[i] ||
			   entry.other != other ||
			   entry.certainty != edge.certainty ||
			   len(entry.sites) != len(edge.sites) {
				return false, fmt.tprintf(
					"the %v entry %d is %v, but the edge %d has the other end %d, the certainty %v, and %d sites",
					direction,
					i,
					entry,
					want[i],
					other,
					edge.certainty,
					len(edge.sites),
				)
			}
			entries += 1
		}
	}
	// Every entry row was drawn, and an unresolved one says so.
	drawn := 0
	for row, i in panels.details.rows {
		if row.kind != .Entry {
			continue
		}
		if _, found := recorded_row(panels.detail_rows[:], i32(i)); found {
			drawn += 1
		}
		entry := panels.details.sections[row.section].entries[row.entry]
		text := view.detail_row_text(&panels.details, i)
		if entry.certainty == .Unresolved &&
		   (!strings.contains(text, "unresolved") || strings.contains(text, "established")) {
			return false, fmt.tprintf("the row of an unresolved edge says %q", text)
		}
	}
	if drawn != entries {
		return false, fmt.tprintf("the panel drew %d of the %d entry rows", drawn, entries)
	}
	// The link to the package is drawn.
	if _, found := recorded_row(panels.fact_rows[:], 0); !found {
		return false, "the panel drew no fact that links to the package"
	}
	return true, ""
}

// The first entry of the details is open, and the panel drew a row for each of its sites with the
// text `file:line:col`, as the graph's edge has them.
check_entry_opened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	d := &panels.details
	first := nth_detail_row(d, .Entry, 0)
	if first < 0 {
		return false, "the details have no entry"
	}
	opened := d.rows[first]
	entry := d.sections[opened.section].entries[opened.entry]
	if !entry.open {
		return false, "the click on the arrow did not open the entry"
	}
	sites := app.g.snap.edges[entry.edge].sites
	drawn := 0
	for row, i in d.rows {
		if row.kind != .Site {
			continue
		}
		if row.section != opened.section || row.entry != opened.entry {
			return false, fmt.tprintf("the row %d is a site of another entry", i)
		}
		if _, found := recorded_row(panels.detail_rows[:], i32(i)); found {
			drawn += 1
		}
		site := sites[row.site]
		want := fmt.tprintf("%s:%d:%d", site.file, site.line, site.col)
		if text := view.detail_row_text(d, i); text != want {
			return false, fmt.tprintf("the site row %d says %q, want %q", row.site, text, want)
		}
	}
	if drawn != len(sites) {
		return false, fmt.tprintf(
			"the panel drew %d site rows, but the edge has %d sites",
			drawn,
			len(sites),
		)
	}
	return true, ""
}

check_tree_package_again :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	rows := rows_at_start(app.g) + len(app.g.children[env.script.package_node])
	return check_node_selected_by_tree(env, env.script.package_node, rows)
}

// A click on a member row selected the declaration, and the camera frames its package.
check_member_clicked :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	want := view.Selection{.Node, app.g.children[env.script.package_node][0]}
	if app.state.selection != want {
		return false, fmt.tprintf(
			"the click on a member selected %v, not %v",
			app.state.selection,
			want,
		)
	}
	return check_selection_framed(env)
}

// A click on the fact that links to the package selected the package.
check_package_link_clicked :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	want := view.Selection{.Node, env.script.package_node}
	if app.state.selection != want {
		return false, fmt.tprintf(
			"the click on the link selected %v, not %v",
			app.state.selection,
			want,
		)
	}
	return check_selection_framed(env)
}

// A click on the other end of the first import selected it.
check_other_end_clicked :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	imports := edges_of(app.g, env.script.package_node, .Out, .Imports)
	if len(imports) == 0 {
		return false, "the package has no imports edge"
	}
	want := view.Selection{.Node, app.g.snap.edges[imports[0]].target}
	if app.state.selection != want {
		return false, fmt.tprintf(
			"the click on the other end selected %v, not %v",
			app.state.selection,
			want,
		)
	}
	return check_selection_framed(env)
}

// ---------------------------------------------------------------------------
// The hops.

// The role of every node follows what graph.neighborhood reaches from the home package within
// `hops` imports edges, the packages that reach it being In when both do, and the boxes were drawn
// in the colors of those roles.
check_hops :: proc(env: ^Script_Env, hops: i32) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	state := &app.state
	if state.hops != hops {
		return false, fmt.tprintf("the click set the hops to %d, not %d", state.hops, hops)
	}
	if state.home < 0 {
		return false, "the selection has no package to reach from"
	}
	want := make([]view.Role, len(g.snap.nodes), context.temp_allocator)
	shown :: proc(state: ^view.State, node: i32) -> bool {
		return !(state.edge_mode == .Module && state.g.snap.nodes[node].external)
	}
	out := graph.neighborhood(g, state.home, .Out, int(hops), {.Imports}, context.temp_allocator)
	for reached in out {
		if shown(state, reached.node) {
			want[reached.node] = .Out
		}
	}
	into := graph.neighborhood(g, state.home, .In, int(hops), {.Imports}, context.temp_allocator)
	for reached in into {
		if shown(state, reached.node) {
			want[reached.node] = .In
		}
	}
	want[state.home] = .Home
	want[state.selection.index] = .Selected
	for role, i in want {
		if state.node_role[i] != role {
			return false, fmt.tprintf(
				"with %d hops the role of %s is %v, want %v",
				hops,
				g.snap.nodes[i].id,
				state.node_role[i],
				role,
			)
		}
	}
	// What the frame drew.
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	for box, i in boxes {
		if !view.box_visible(state, i32(i)) {
			continue
		}
		role := renderer.box_role(state, box)
		if fill := renderer.box_fill_color(box.class, role, true); app.r.frame.fill[i] != fill {
			return false, fmt.tprintf(
				"the box %d with the role %v was drawn %v, want %v",
				i,
				role,
				app.r.frame.fill[i],
				fill,
			)
		}
	}
	return true, ""
}

check_hops_2 :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_hops(env, 2)
}

check_hops_1 :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_hops(env, 1)
}

// ---------------------------------------------------------------------------
// The Snapshot tab, the wheel, and the resize.

// The Snapshot tab is open, and says whether the analysis is complete, as the diagnostics say,
// and draws a row for each diagnostic.
check_snapshot_tab :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	g := app.g
	if panels.tab_snapshot == {} {
		return false, "the panel recorded no Snapshot tab"
	}
	if panels.tab != .Snapshot {
		return false, fmt.tprintf("the right panel shows the tab %v, not Snapshot", panels.tab)
	}
	errors := 0
	for diagnostic in g.snap.diagnostics {
		errors += 1 if diagnostic.severity == .Error else 0
	}
	want := "complete"
	if errors > 0 {
		want = fmt.tprintf("incomplete (%d error%s)", errors, "" if errors == 1 else "s")
	}
	if panels.info.status != want {
		return false, fmt.tprintf("the snapshot says %q, want %q", panels.info.status, want)
	}
	if !panels.status_drawn {
		return false, "the panel did not draw the status of the analysis"
	}
	if len(g.snap.diagnostics) <= 12 && panels.diagnostic_rows != len(g.snap.diagnostics) {
		return false, fmt.tprintf(
			"the panel drew %d diagnostic rows, want %d",
			panels.diagnostic_rows,
			len(g.snap.diagnostics),
		)
	}
	return true, ""
}

check_selection_tab :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.panels.tab != .Selection {
		return false, fmt.tprintf(
			"the right panel shows the tab %v, not Selection",
			app.panels.tab,
		)
	}
	if app.panels.details.selection != app.state.selection {
		return false, "the Selection tab shows the details of another selection"
	}
	return true, ""
}

// The window has the new size, the panels and the status bar lie inside it, and the lists inside
// the panels were drawn.
check_panels_resized :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if passed, why := check_resized(env); !passed {
		return false, why
	}
	app := env.app
	if len(app.panels.tree_rows) == 0 {
		return false, "the tree drew no row in the smaller window"
	}
	return true, ""
}

// The wheel over the view zoomed the camera by 1.1 for each of the six steps: the distance of the
// 3d view, the height of the 2d view.
check_zoomed_view :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	camera, saved := env.app.camera, env.saved_camera
	if camera.preset == .Orbit {
		return check_zoomed(env)
	}
	want := saved.ortho_height / 1.771561
	if abs(camera.ortho_height - want) > 1e-3 * want {
		return false, fmt.tprintf(
			"six wheel steps changed the height of the 2d view from %v to %v, want %v",
			saved.ortho_height,
			camera.ortho_height,
			want,
		)
	}
	if camera.target != saved.target {
		return false, "the zoom moved the target"
	}
	return check_drawn(env)
}

// ---------------------------------------------------------------------------
// The `tour` script: a walk through the viewer on a real snapshot, for the screenshots that show
// that it reads. It needs no snapshot of a particular shape except an imports edge between two
// module packages. It composes what the `panel` script drives, with light checks: the overviews,
// the module package that most module packages import selected and framed in 2D and in 3D, the
// same package found through the search, its first list of edges opened to its sites, and the
// Snapshot tab.

// The longest text that the search is given: the ID of the package, or its name when the ID is
// longer than the input holds.
SEARCH_TEXT_MAX :: ui.SEARCH_CAPACITY - 1

script_tour :: proc(app: ^App, allocator := context.allocator) -> (script: Script, error: string) {
	subject, found := pick_subject(app.g)
	if !found {
		return {}, "--script tour needs an imports edge between module packages"
	}
	node := app.g.snap.nodes[subject]
	query := node.id if len(node.id) <= SEARCH_TEXT_MAX else node.name
	steps := make([dynamic]Script_Step, 0, 16, allocator)
	append(
		&steps,
		Script_Step {
			name = "overview-2d",
			settle = 3,
			check = check_overview_2d,
			screenshot = "60-overview-2d",
		},
		Script_Step {
			name = "overview-3d",
			ops = ops_of(allocator, Click{Target{kind = .Switch_3d}}),
			settle = 3,
			check = check_overview_3d,
			screenshot = "61-overview-3d",
		},
		Script_Step {
			name = "subject-2d",
			action = select_subject_2d,
			settle = 3,
			check = check_subject_selected,
			screenshot = "62-subject-2d",
		},
		Script_Step {
			name = "subject-3d",
			ops = ops_of(allocator, Click{Target{kind = .Switch_3d}}),
			settle = 3,
			check = check_subject_selected,
			screenshot = "63-subject-3d",
		},
		Script_Step{name = "clear", action = reset_2d, settle = 3, check = check_reset},
		Script_Step {
			name = "search-subject",
			ops = ops_of(allocator, Click{Target{kind = .Search_Input}}, Type_Text{query}),
			settle = 3,
			check = check_subject_found,
		},
		Script_Step {
			name = "click-subject",
			ops = ops_of(allocator, Click{Target{kind = .Result_Of_Node, index = int(subject)}}),
			settle = 3,
			check = check_subject_clicked,
			screenshot = "64-search-subject",
		},
		Script_Step {
			name = "open-entry",
			ops = ops_of(
				allocator,
				Click{Target{kind = .Detail_Entry_Arrow, index = 0}},
				Move_To{Target{kind = .Corner}},
			),
			settle = 3,
			check = check_entry_opened,
			screenshot = "65-details-entry-open",
		},
		Script_Step {
			name = "snapshot-tab",
			ops = ops_of(allocator, Click{Target{kind = .Tab_Snapshot}}),
			settle = 3,
			check = check_snapshot_tab,
			screenshot = "66-snapshot-tab",
		},
	)
	return {name = "tour", steps = steps[:], subject = subject, query = query}, ""
}

// Selects the package of the tour in the 2D view and frames the camera on it, as --select does.
select_subject_2d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	app.camera.preset = .Top_Down
	view.select_node(&app.state, env.subject)
	app_frame_selection(app)
	return true, ""
}

// The package of the tour is selected, and the camera frames it with what it highlights.
check_subject_selected :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if want := (view.Selection{.Node, env.subject}); app.state.selection != want {
		return false, fmt.tprintf("the selection is %v, not %v", app.state.selection, want)
	}
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	return check_selection_framed(env)
}

// The search was given the text, and the package is among the results.
check_subject_found :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if got := ui.search_text(&app.panels); got != env.script.query {
		return false, fmt.tprintf("the search input holds %q, want %q", got, env.script.query)
	}
	if !slice.contains(app.panels.search.results[:], env.subject) {
		return false, fmt.tprintf(
			"the package %d is not among the %d results of %q",
			env.subject,
			len(app.panels.search.results),
			env.script.query,
		)
	}
	return true, ""
}

// The click on the package's result selected it, framed it, and showed its row in the tree.
check_subject_clicked :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if passed, why := check_subject_selected(env); !passed {
		return false, why
	}
	row := view.tree_row_of(&app.panels.tree, .Node, env.subject)
	if row < 0 {
		return false, "the tree did not open to the package"
	}
	if _, drawn := recorded_row(app.panels.tree_rows[:], row); !drawn {
		return false, fmt.tprintf("the tree did not scroll to the row %d of the package", row)
	}
	return true, ""
}

// The first directory is closed again: nothing below it is in the tree, and the package is not. The
// other root group keeps whatever was open in it, which the earlier steps may have opened.
check_root_closed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	tree := &app.panels.tree
	root := app.g.roots[0]
	if row := view.tree_row_of(tree, .Group, root); row != 0 || view.tree_is_open(tree, 0) {
		return false, fmt.tprintf("the first directory is at the row %d and is still open", row)
	}
	if row := view.tree_row_of(tree, .Node, env.script.package_node); row >= 0 {
		return false, fmt.tprintf("the package is still in the tree, at the row %d", row)
	}
	return true, ""
}

check_selection_cleared :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if env.app.state.selection.kind != .None {
		return false, fmt.tprintf("a click on nothing left %v selected", env.app.state.selection)
	}
	return true, ""
}

// A click on the package's box in the view selected it, and the tree opened to its row and
// scrolled to it, as it does for a selection made in the search.
check_view_click_revealed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	want := view.Selection{.Node, env.script.package_node}
	if app.state.selection != want {
		return false, fmt.tprintf(
			"the click in the view selected %v, not %v",
			app.state.selection,
			want,
		)
	}
	row := view.tree_row_of(&panels.tree, .Node, env.script.package_node)
	if row < 0 {
		return false, "the tree did not open to the package that was selected in the view"
	}
	if _, drawn := recorded_row(panels.tree_rows[:], row); !drawn {
		return false, fmt.tprintf("the tree did not scroll to the row %d of the package", row)
	}
	return true, ""
}
