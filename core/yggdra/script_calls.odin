package main

import "../graph"
import "../renderer"
import "../view"
import "core:fmt"
import "core:slice"
import "core:strings"

// The `calls` script: declarations and the calls between them, driven like a user. It switches the
// edge kind to calls and the edge mode to all, expands the package of a subject declaration with a
// double-click on its box, selects the subject in the view, opens the details of an interface call
// and of an unresolved call to their sites, switches to the 3D view, collapses the package through
// its arrow in the project tree, then collapses its directory the same way, selects that directory,
// and opens an aggregated entry of its details to its sites. After each step a check compares what
// the frame drew, what the panels recorded, and what the tree shows with what core/view and the
// graph say. It needs a declaration of the module that makes calls.
//
// The subject is the declaration of the module whose outgoing calls edges cover the most classes
// (concrete, interface method, unresolved), then have the most sites, then has the lowest index. In
// golden/calls.jsonl that is `Mixed`, which makes one call of each class.

// The declaration of the module (not a package, not external) whose outgoing calls edges cover the
// most call classes, then have the most sites, then has the lowest index.
calls_subject :: proc(g: ^graph.Graph) -> (node: i32, ok: bool) {
	best_classes, best_sites := 0, 0
	for entry, i in g.snap.nodes {
		if entry.external || entry.kind == .Package {
			continue
		}
		covered: [graph.Call_Class]bool
		sites := 0
		for e in g.out_edges[i] {
			if g.snap.edges[e].kind != .Calls {
				continue
			}
			covered[graph.call_class(g, e)] = true
			sites += len(g.snap.edges[e].sites)
		}
		classes := 0
		for class in graph.Call_Class {
			classes += 1 if covered[class] else 0
		}
		if classes == 0 {
			continue
		}
		if classes > best_classes || (classes == best_classes && sites > best_sites) {
			node, best_classes, best_sites, ok = i32(i), classes, sites, true
		}
	}
	return
}

// The place among the calls that a node makes, in the order of the details, of the first one of
// this class, or -1. The details of a declaration list its outgoing calls first, one entry per
// edge, in the order of the graph's edge lists.
calls_entry_of_class :: proc(g: ^graph.Graph, node: i32, class: graph.Call_Class) -> int {
	n := 0
	for e in g.out_edges[node] {
		if g.snap.edges[e].kind != .Calls {
			continue
		}
		if graph.call_class(g, e) == class {
			return n
		}
		n += 1
	}
	return -1
}

script_calls :: proc(
	app: ^App,
	allocator := context.allocator,
) -> (
	script: Script,
	error: string,
) {
	g := app.g
	subject, found := calls_subject(g)
	if !found {
		return {}, "--script calls needs a declaration of the module that makes a calls edge"
	}
	package_node := g.package_of[subject]
	if package_node < 0 || g.group_of[package_node] < 0 {
		return {}, "--script calls needs a subject whose package is in a directory"
	}
	group := g.group_of[package_node]
	container := i32(-1)
	if parent := g.snap.nodes[subject].parent; parent >= 0 && parent != package_node {
		container = parent
	}
	// The boxes of the renderer are the graph's: the groups, then the nodes.
	box_top :: proc(g: ^graph.Graph, node: i32) -> Target {
		return {kind = .Box_Top, index = int(graph.box_of_node(g, node))}
	}
	interface_entry := calls_entry_of_class(g, subject, .Interface)
	unresolved_entry := calls_entry_of_class(g, subject, .Unresolved)

	steps := make([dynamic]Script_Step, 0, 20, allocator)
	append(
		&steps,
		Script_Step {
			name = "overview",
			settle = 3,
			check = check_calls_overview,
			screenshot = "70-overview",
		},
		Script_Step {
			name = "switch-calls",
			ops = ops_of(allocator, Click{Target{kind = .Kind_Calls}}),
			settle = 3,
			check = check_calls_kind,
			screenshot = "71-calls",
		},
		Script_Step {
			name = "edges-all",
			ops = ops_of(allocator, Click{Target{kind = .Mode_All}}),
			settle = 3,
			check = check_calls_all,
			screenshot = "72-calls-all",
		},
		Script_Step {
			name = "expand-package",
			ops = ops_of(allocator, Double_Click{box_top(g, package_node)}),
			settle = 3,
			check = check_calls_package_expanded,
			screenshot = "73-package-expanded",
		},
	)
	if container >= 0 {
		append(
			&steps,
			Script_Step {
				name = "expand-type",
				ops = ops_of(allocator, Double_Click{box_top(g, container)}),
				settle = 3,
				check = check_calls_type_expanded,
			},
		)
	}
	append(
		&steps,
		Script_Step {
			name = "select-subject",
			action = save_camera,
			ops = ops_of(allocator, Click{box_top(g, subject)}),
			settle = 3,
			check = check_calls_subject_selected,
			screenshot = "74-subject",
		},
	)
	if interface_entry >= 0 {
		append(
			&steps,
			Script_Step {
				name = "open-interface-sites",
				ops = ops_of(
					allocator,
					Click{Target{kind = .Detail_Entry_Arrow, index = interface_entry}},
					Move_To{Target{kind = .Corner}},
				),
				settle = 3,
				check = check_calls_interface_opened,
				screenshot = "75-interface-sites",
			},
		)
	}
	if unresolved_entry >= 0 {
		append(
			&steps,
			Script_Step {
				name = "open-unresolved-sites",
				ops = ops_of(
					allocator,
					Click{Target{kind = .Detail_Entry_Arrow, index = unresolved_entry}},
					Move_To{Target{kind = .Corner}},
				),
				settle = 3,
				check = check_calls_unresolved_opened,
				screenshot = "76-unresolved-sites",
			},
		)
	}
	append(
		&steps,
		Script_Step {
			name = "switch-3d",
			ops = ops_of(allocator, Click{Target{kind = .Switch_3d}}),
			settle = 3,
			check = check_calls_3d,
			screenshot = "77-3d",
		},
		// The tree scrolled to the subject when it was selected, so its package's row is above the
		// part that the panel shows. The step asks the tree to scroll to it, which works in a tree
		// of thousands of rows too.
		Script_Step {
			name = "scroll-tree",
			action = scroll_tree_to_package,
			settle = 3,
			check = check_calls_tree_scrolled,
		},
		Script_Step {
			name = "collapse-package",
			ops = ops_of(
				allocator,
				Click{Target{kind = .Tree_Node_Arrow, index = int(package_node)}},
			),
			settle = 3,
			check = check_calls_package_collapsed,
			screenshot = "78-package-collapsed",
		},
		Script_Step {
			name = "scroll-to-directory",
			action = scroll_tree_to_group,
			settle = 3,
			check = check_calls_directory_scrolled,
		},
		Script_Step {
			name = "collapse-group",
			ops = ops_of(allocator, Click{Target{kind = .Tree_Group_Arrow, index = int(group)}}),
			settle = 3,
			check = check_calls_group_collapsed,
		},
		Script_Step {
			name = "select-group",
			ops = ops_of(allocator, Click{Target{kind = .Tree_Group, index = int(group)}}),
			settle = 3,
			check = check_calls_group_selected,
		},
		Script_Step {
			name = "open-aggregated-sites",
			ops = ops_of(
				allocator,
				Click{Target{kind = .Detail_Aggregated_Arrow}},
				Move_To{Target{kind = .Corner}},
			),
			settle = 3,
			check = check_calls_aggregated_opened,
			screenshot = "79-aggregated-sites",
		},
	)
	return {
			name = "calls",
			steps = steps[:],
			subject = subject,
			package_node = package_node,
			declaration = subject,
			container = container,
		},
		""
}

// ---------------------------------------------------------------------------
// What every step checks: the frame, the tree, and the colors.

// What a frame should have drawn from the state: how many lines of each class, and how many crosses.
// A line joins the boxes of an aggregate that is drawn and has two different ends, and an aggregate
// that is drawn and has no target (unresolved calls) is a cross on its source box.
expected_lines :: proc(s: ^view.State) -> (lines: [graph.Call_Class]int, markers: [dynamic]i32) {
	markers = make([dynamic]i32, context.temp_allocator)
	for a, i in s.aggregates {
		if !s.aggregate_drawn[i] {
			continue
		}
		switch {
		case a.target < 0:
			append(&markers, a.source)
		case a.source != a.target:
			lines[a.class] += 1
		}
	}
	slice.sort(markers[:])
	return
}

// The lines and the crosses that the frame counted are the drawn aggregates of the shown kind, and
// no line of the other kind was drawn.
check_calls_lines :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	state := &app.state
	frame := &app.r.frame
	want, markers := expected_lines(state)
	total := 0
	for kind in view.Edge_Kind {
		for class in graph.Call_Class {
			got := frame.drawn_lines[kind][class]
			wanted := want[class] if kind == state.edge_kind else 0
			if got != wanted {
				return false, fmt.tprintf(
					"the frame drew %d %v lines of the class %v, want %d with the edge kind %v shown",
					got,
					kind,
					class,
					wanted,
					state.edge_kind,
				)
			}
			total += got
		}
	}
	if frame.drawn_edges != total {
		return false, fmt.tprintf(
			"the frame counted %d lines, and %d by kind and class",
			frame.drawn_edges,
			total,
		)
	}
	if frame.drawn_markers != len(markers) {
		return false, fmt.tprintf(
			"the frame drew %d crosses, want %d (the unresolved aggregates that are drawn)",
			frame.drawn_markers,
			len(markers),
		)
	}
	drawn := slice.clone(frame.markers[:], context.temp_allocator)
	slice.sort(drawn)
	if !slice.equal(drawn, markers[:]) {
		return false, fmt.tprintf("the crosses are on the boxes %v, want %v", drawn, markers[:])
	}
	return true, ""
}

// The visible boxes were drawn in the color of their class and role, and there is a box for every
// visible one.
check_calls_boxes :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	state := &app.state
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	if len(boxes) != graph.box_count(app.g) {
		return false, fmt.tprintf(
			"the renderer has %d boxes, the graph %d",
			len(boxes),
			graph.box_count(app.g),
		)
	}
	has_selection := state.selection.kind != .None
	for box, i in boxes {
		if !view.box_visible(state, i32(i)) {
			continue
		}
		role := renderer.box_role(state, box)
		want := renderer.box_fill_color(box.class, role, has_selection)
		if app.r.frame.fill[i] != want {
			return false, fmt.tprintf(
				"the box %d (%v, role %v) was drawn %v, want %v",
				i,
				box.class,
				role,
				app.r.frame.fill[i],
				want,
			)
		}
	}
	return true, ""
}

// The rows of the project tree are the visible boxes of the view, and a row is open when its box is
// expanded.
check_calls_tree :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	tree := &app.panels.tree
	state := &app.state
	if want := expected_boxes(app); len(tree.rows) != want {
		return false, fmt.tprintf(
			"the tree has %d rows, the view shows %d boxes",
			len(tree.rows),
			want,
		)
	}
	for row, i in tree.rows {
		box :=
			graph.box_of_group(app.g, row.index) if row.kind == .Group else graph.box_of_node(app.g, row.index)
		if !view.box_visible(state, box) {
			return false, fmt.tprintf(
				"the row %d is the box %d, which the view does not show",
				i,
				box,
			)
		}
		if row.has_children && view.tree_is_open(tree, i) != state.expanded[box] {
			return false, fmt.tprintf(
				"the row %d is open %v, its box is expanded %v",
				i,
				view.tree_is_open(tree, i),
				state.expanded[box],
			)
		}
	}
	return true, ""
}

// The frame, the tree, and the colors together.
check_calls_frame :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if passed, why := check_calls_boxes(env); !passed {
		return false, why
	}
	if passed, why := check_calls_lines(env); !passed {
		return false, why
	}
	return check_calls_tree(env)
}

// ---------------------------------------------------------------------------
// The checks of the steps.

// The start of every view: the overview of Phase 2, the groups and the packages, the imports edges
// of the module, and nothing expanded below a package.
check_calls_overview :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	state := &app.state
	if state.edge_kind != .Imports || state.edge_mode != .Module || state.selection.kind != .None {
		return false, fmt.tprintf(
			"the view starts with the kind %v, the mode %v, and the selection %v",
			state.edge_kind,
			state.edge_mode,
			state.selection,
		)
	}
	for expanded, box in state.expanded {
		_, is_group := graph.box_group(app.g, i32(box))
		if expanded != is_group {
			return false, fmt.tprintf(
				"the box %d starts expanded: %v, want %v",
				box,
				expanded,
				is_group,
			)
		}
	}
	if want := len(app.g.groups) + app.g.counts.module_packages + app.g.counts.external_packages;
	   expected_boxes(app) != want {
		return false, fmt.tprintf(
			"the view shows %d boxes at the start, want the %d groups and packages",
			expected_boxes(app),
			want,
		)
	}
	if passed, why := check_overview_2d(env); !passed {
		return false, why
	}
	if passed, why := check_calls_frame(env); !passed {
		return false, why
	}
	if app.r.frame.drawn_markers != 0 {
		return false, "the overview drew a cross"
	}
	return true, ""
}

// The switch drew the aggregated calls and no imports line.
check_calls_kind :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	state := &app.state
	if state.edge_kind != .Calls {
		return false, fmt.tprintf("the click on the switch left the edge kind %v", state.edge_kind)
	}
	for a in state.aggregates {
		if a.kind != .Calls {
			return false, "an aggregate of the kind calls is not a calls aggregate"
		}
	}
	for class in graph.Call_Class {
		if app.r.frame.drawn_lines[.Imports][class] != 0 {
			return false, "an imports line was drawn with the edge kind calls"
		}
	}
	return check_calls_frame(env)
}

check_calls_all :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.state.edge_mode != .All {
		return false, fmt.tprintf("the click left the edge mode %v, not All", app.state.edge_mode)
	}
	return check_calls_frame(env)
}

// The declarations of a container are boxes in the view and rows in the tree, and the frame drew
// them.
check_children_shown :: proc(env: ^Script_Env, container: i32) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	if !app.state.expanded[graph.box_of_node(g, container)] {
		return false, fmt.tprintf("the box of %s is not expanded", g.snap.nodes[container].id)
	}
	for child in g.children[container] {
		box := graph.box_of_node(g, child)
		if !view.box_visible(&app.state, box) {
			return false, fmt.tprintf("the declaration %s has no box", g.snap.nodes[child].id)
		}
		if row := view.tree_row_of(&app.panels.tree, .Node, child); row < 0 {
			return false, fmt.tprintf("the tree has no row for %s", g.snap.nodes[child].id)
		}
	}
	return check_calls_frame(env)
}

// A double-click on the box of the package expanded it: its declarations have boxes and rows.
check_calls_package_expanded :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	node := env.script.package_node
	if want := (view.Selection{.Node, node}); app.state.selection != want {
		return false, fmt.tprintf(
			"the double-click left %v selected, not %v",
			app.state.selection,
			want,
		)
	}
	if len(app.g.children[node]) == 0 {
		return false, "the package of the subject has no declaration"
	}
	return check_children_shown(env, node)
}

check_calls_type_expanded :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_children_shown(env, env.script.container)
}

// The subject is selected in the view: the roles are those of the calls edges of the subject, an
// interface call is a dashed line and an unresolved call is a cross on the subject's box.
check_calls_subject_selected :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	state := &app.state
	subject := env.subject
	if want := (view.Selection{.Node, subject}); state.selection != want {
		return false, fmt.tprintf("the click selected %v, not %v", state.selection, want)
	}
	if app.camera != env.saved_camera {
		return false, "a click in the view moved the camera"
	}
	own := graph.box_of_node(g, subject)
	if !view.box_visible(state, own) {
		return false, "the subject has no box"
	}

	// The roles, from the subject's edges and the representatives of the view: what it calls is Out,
	// what calls it is In (which wins), the subject is Selected, and nothing else has a role. One hop,
	// and the edge mode All.
	want := make([]view.Role, graph.box_count(g), context.temp_allocator)
	for e in g.out_edges[subject] {
		edge := g.snap.edges[e]
		if edge.kind == .Calls && edge.target >= 0 {
			want[state.shown.rep[graph.box_of_node(g, edge.target)]] = .Out
		}
	}
	for e in g.in_edges[subject] {
		edge := g.snap.edges[e]
		if edge.kind == .Calls {
			want[state.shown.rep[graph.box_of_node(g, edge.source)]] = .In
		}
	}
	want[own] = .Selected
	if state.hops != 1 || state.edge_mode != .All {
		return false, "the script expects one hop and the edge mode All here"
	}
	for expected, box in want {
		got := view.Role.None
		if group, is_group := graph.box_group(g, i32(box)); is_group {
			got = state.group_role[group]
		} else if node, is_node := graph.box_node(g, i32(box)); is_node {
			got = state.node_role[node]
		}
		if got != expected {
			return false, fmt.tprintf("the role of the box %d is %v, want %v", box, got, expected)
		}
	}
	if passed, why := check_calls_frame(env); !passed {
		return false, why
	}
	if fill := app.r.frame.fill[own]; fill != renderer.COLOR_SELECTION {
		return false, fmt.tprintf(
			"the subject was drawn %v, not magenta %v",
			fill,
			renderer.COLOR_SELECTION,
		)
	}
	seen_out := false
	for expected, box in want {
		seen_out ||= expected == .Out && app.r.frame.fill[box] == renderer.COLOR_OUT
	}
	if !seen_out && calls_entry_of_class(g, subject, .Concrete) >= 0 {
		return false, "no box was drawn in the color of what the subject calls"
	}

	// An interface call is a dashed line, and an unresolved call is a cross on the subject's box.
	if calls_entry_of_class(g, subject, .Interface) >= 0 &&
	   app.r.frame.drawn_lines[.Calls][.Interface] == 0 {
		return false, "the subject calls an interface method, and no dashed line was drawn"
	}
	if calls_entry_of_class(g, subject, .Unresolved) >= 0 &&
	   !slice.contains(app.r.frame.markers[:], own) {
		return false, "the subject makes an unresolved call, and no cross was drawn on its box"
	}
	return true, ""
}

// Whether the panel drew the site rows that it should: all of them, or, when the list is longer than
// the panel, as many as fit, so that the last row drawn reaches the bottom of the panel.
sites_drawn :: proc(app: ^App, drawn, total: int) -> bool {
	if drawn == total {
		return true
	}
	if drawn > total || drawn == 0 || len(app.panels.detail_rows) == 0 {
		return false
	}
	last := app.panels.detail_rows[len(app.panels.detail_rows) - 1].rect
	return last.max.y >= app.panels.right.max.y - 40
}

// The entry of this class in the details is open and the panel drew a row for each of its sites,
// with the text `file:line:col`.
check_calls_entry_opened :: proc(
	env: ^Script_Env,
	class: graph.Call_Class,
) -> (
	ok: bool,
	message: string,
) {
	app := env.app
	panels := &app.panels
	d := &panels.details
	for row, i in d.rows {
		if row.kind != .Entry {
			continue
		}
		entry := d.sections[row.section].entries[row.entry]
		if entry.class != class || !entry.open {
			continue
		}
		text := view.detail_row_text(d, i)
		switch class {
		case .Concrete:
		case .Interface:
			if !strings.contains(text, "interface method") {
				return false, fmt.tprintf("the row of an interface call says %q", text)
			}
		case .Unresolved:
			if !strings.contains(text, "unresolved") || strings.contains(text, "established") {
				return false, fmt.tprintf("the row of an unresolved call says %q", text)
			}
		}
		sites := app.g.snap.edges[entry.edge].sites
		drawn := 0
		for site_row, k in d.rows {
			if site_row.kind != .Site ||
			   site_row.section != row.section ||
			   site_row.entry != row.entry {
				continue
			}
			if _, found := recorded_row(panels.detail_rows[:], i32(k)); found {
				drawn += 1
			}
			site := sites[site_row.site]
			want := fmt.tprintf("%s:%d:%d", site.file, site.line, site.col)
			if got := view.detail_row_text(d, k); got != want {
				return false, fmt.tprintf(
					"the site row %d says %q, want %q",
					site_row.site,
					got,
					want,
				)
			}
		}
		if !sites_drawn(app, drawn, len(sites)) {
			return false, fmt.tprintf(
				"the panel drew %d site rows of the %v call, but its edge has %d sites",
				drawn,
				class,
				len(sites),
			)
		}
		return true, ""
	}
	return false, fmt.tprintf("no entry of the class %v is open in the details", class)
}

check_calls_interface_opened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_calls_entry_opened(env, .Interface)
}

check_calls_unresolved_opened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_calls_entry_opened(env, .Unresolved)
}

// The 3D view draws the same boxes and lines, and frames the subject with what it calls.
check_calls_3d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.camera.preset != .Orbit {
		return false, fmt.tprintf("the switch left the preset %v, not Orbit", app.camera.preset)
	}
	if passed, why := check_calls_frame(env); !passed {
		return false, why
	}
	return check_selection_framed(env)
}

// Asks the tree to scroll to the row of the subject's package, and then of its directory.
scroll_tree_to_package :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	row := view.tree_row_of(&env.app.panels.tree, .Node, env.script.package_node)
	if row < 0 {
		return false, "the tree has no row for the package to scroll to"
	}
	env.app.panels.scroll_request, env.app.panels.scroll_row = true, row
	return true, ""
}

scroll_tree_to_group :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	group := env.app.g.group_of[env.script.package_node]
	row := view.tree_row_of(&env.app.panels.tree, .Group, group)
	if row < 0 {
		return false, "the tree has no row for the directory to scroll to"
	}
	env.app.panels.scroll_request, env.app.panels.scroll_row = true, row
	return true, ""
}

// The tree scrolled to the row, and the panel drew it.
check_calls_row_drawn :: proc(
	env: ^Script_Env,
	kind: view.Row_Kind,
	index: i32,
) -> (
	ok: bool,
	message: string,
) {
	app := env.app
	row := view.tree_row_of(&app.panels.tree, kind, index)
	if row < 0 {
		return false, "the tree has no row to scroll to"
	}
	if _, drawn := recorded_row(app.panels.tree_rows[:], row); !drawn {
		return false, fmt.tprintf("the panel did not draw the row %d after the scroll", row)
	}
	return true, ""
}

check_calls_tree_scrolled :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_calls_row_drawn(env, .Node, env.script.package_node)
}

check_calls_directory_scrolled :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return check_calls_row_drawn(env, .Group, env.app.g.group_of[env.script.package_node])
}

// The tree's arrow collapsed the package: its declarations have no box and no row, the subject is
// still selected and its package stands for it, and the lines are those of the aggregates.
check_calls_package_collapsed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	state := &app.state
	node := env.script.package_node
	box := graph.box_of_node(g, node)
	if state.expanded[box] {
		return false, "the box of the package is still expanded"
	}
	for child in g.children[node] {
		if view.box_visible(state, graph.box_of_node(g, child)) {
			return false, fmt.tprintf("the declaration %s still has a box", g.snap.nodes[child].id)
		}
		if view.tree_row_of(&app.panels.tree, .Node, child) >= 0 {
			return false, fmt.tprintf("the tree still has a row for %s", g.snap.nodes[child].id)
		}
	}
	if want := (view.Selection{.Node, env.subject}); state.selection != want {
		return false, fmt.tprintf(
			"collapsing the package changed the selection to %v",
			state.selection,
		)
	}
	if state.node_role[node] != .Home {
		return false, fmt.tprintf(
			"the package that stands for the hidden subject has the role %v, not Home",
			state.node_role[node],
		)
	}
	// The package makes the subject's calls now: no aggregate has the hidden subject at an end.
	own := graph.box_of_node(g, env.subject)
	for a in state.aggregates {
		if a.source == own || a.target == own {
			return false, "an aggregate still has the hidden subject at one end"
		}
	}
	return check_calls_frame(env)
}

// The directory collapsed through the tree's arrow: it is one box, which stands for the subject.
check_calls_group_collapsed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	state := &app.state
	group := g.group_of[env.script.package_node]
	box := graph.box_of_group(g, group)
	if state.expanded[box] || !view.box_visible(state, box) {
		return false, "the directory is not a collapsed box"
	}
	if view.box_visible(state, graph.box_of_node(g, env.script.package_node)) {
		return false, "the package in the collapsed directory still has a box"
	}
	if state.group_role[group] != .Home {
		return false, fmt.tprintf(
			"the directory that stands for the hidden subject has the role %v, not Home",
			state.group_role[group],
		)
	}
	return check_calls_frame(env)
}

// The click on the directory's row selected it, the details list the aggregates of its box in
// three sections, and the camera frames it.
check_calls_group_selected :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	state := &app.state
	group := g.group_of[env.script.package_node]
	if want := (view.Selection{.Group, group}); state.selection != want {
		return false, fmt.tprintf("the click selected %v, not %v", state.selection, want)
	}
	if state.group_role[group] != .Selected {
		return false, fmt.tprintf(
			"the selected directory has the role %v",
			state.group_role[group],
		)
	}
	d := &app.panels.details
	if d.selection != state.selection {
		return false, "the details are for another selection"
	}
	box := graph.box_of_group(g, group)
	want: [view.Section_Form]int
	for a in state.aggregates {
		switch {
		case a.source == box && a.target == box:
			want[.Aggregated_Inside] += 1
		case a.source == box:
			want[.Aggregated_Out] += 1
		case a.target == box:
			want[.Aggregated_In] += 1
		}
	}
	seen: [view.Section_Form]int
	found: [view.Section_Form]bool
	for section in d.sections {
		if section.form != .Edges {
			seen[section.form] = len(section.entries)
			found[section.form] = true
		}
	}
	for form in view.Section_Form {
		if form == .Edges {
			continue
		}
		if !found[form] || seen[form] != want[form] {
			return false, fmt.tprintf(
				"the details have %d entries in the section %v (found %v), the aggregates say %d",
				seen[form],
				form,
				found[form],
				want[form],
			)
		}
	}
	if want[.Aggregated_Out] == 0 {
		return false, "the collapsed directory has no aggregate that leaves it"
	}
	return check_selection_framed(env)
}

// The first aggregated entry with another box at its end is open, and the panel drew a row for
// each site of the edges that it holds: `file:line:col  <source name> -> <target name>`.
check_calls_aggregated_opened :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	panels := &app.panels
	g := app.g
	d := &panels.details
	for row in d.rows {
		if row.kind != .Entry {
			continue
		}
		entry := d.sections[row.section].entries[row.entry]
		if entry.aggregate < 0 || (entry.other < 0 && entry.other_group < 0) {
			continue
		}
		if !entry.open {
			return false, "the click on the arrow did not open the first aggregated entry"
		}
		drawn := 0
		for site_row, k in d.rows {
			if site_row.kind != .Site ||
			   site_row.section != row.section ||
			   site_row.entry != row.entry {
				continue
			}
			if _, found := recorded_row(panels.detail_rows[:], i32(k)); found {
				drawn += 1
			}
			ref := entry.site_refs[site_row.site]
			edge := g.snap.edges[ref.edge]
			site := edge.sites[ref.site]
			target := "(no target)"
			if edge.target >= 0 {
				target = g.snap.nodes[edge.target].name
			}
			want := fmt.tprintf(
				"%s:%d:%d  %s -> %s",
				site.file,
				site.line,
				site.col,
				g.snap.nodes[edge.source].name,
				target,
			)
			if got := view.detail_row_text(d, k); got != want {
				return false, fmt.tprintf(
					"the site row %d says %q, want %q",
					site_row.site,
					got,
					want,
				)
			}
		}
		if !sites_drawn(app, drawn, len(entry.site_refs)) || drawn == 0 {
			return false, fmt.tprintf(
				"the panel drew %d site rows, the aggregate has %d sites",
				drawn,
				len(entry.site_refs),
			)
		}
		return true, ""
	}
	return false, "the details have no aggregated entry with another box at its end"
}
