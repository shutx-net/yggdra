// Package view holds what the viewer knows without a window: what is selected, which boxes are
// expanded and so shown, which kind of edge is shown, the role of every box to the selection, which
// aggregated edges are drawn and which are highlighted, what the camera frames, and whether a press
// and a release made a click.
//
// The package is deterministic: it decides no colors and no coordinates, and no ID, name, or
// context key is interpreted. What it may import, and that nothing in it recurses, are rules of
// docs/core.md#packages, which tools/corecheck checks.
package view

import "../graph"
import "../snapshot"
import "core:mem"
import "core:slice"

// The kind of edge that the view shows: the snapshot's, which core/renderer and core/ui name
// through the view and not through the snapshot.
Edge_Kind :: snapshot.Edge_Kind

// Which aggregated edges of the shown kind the view draws.
Edge_Mode :: enum {
	Module, // only edges between boxes of the module (external boxes are hidden)
	All, // every edge
	Selection, // only the edges of the selection
}

// What a box is to the selection. A box is a group or a node.
Role :: enum u8 {
	None,
	Home, // the box that stands for the selection's package, or for a selection that is hidden
	Selected,
	Out, // reached from the selection by following edges of the shown kind
	In, // reaching the selection
}

Selection_Kind :: enum {
	None,
	Node,
	Group,
}

Selection :: struct {
	kind:  Selection_Kind,
	index: i32, // the node or the group; -1 without a selection
}

// The state of one view of one graph. Free it with destroy_state. It points into the graph, so the
// graph must outlive it. Change it only through the procedures below: each one makes everything
// that depends on the change again.
//
// The boxes are the graph's (groups first, then nodes), and `expanded` has one flag for each of
// them. `shown` is what the expansion shows and `aggregates` are the edges of `edge_kind` between
// the visible boxes. The roles, the starts, and the flags of the aggregates follow from those and
// from the selection.
State :: struct {
	g:                     ^graph.Graph,
	selection:             Selection,
	edge_mode:             Edge_Mode,
	edge_kind:             Edge_Kind, // the kind of edge that is drawn and walked
	node_role:             []Role, // per node
	group_role:            []Role, // per group
	home:                  i32, // the package of a selected node, or -1
	starts:                [dynamic]i32, // the boxes where the walks of the roles start
	hops:                  i32, // how many aggregates the roles reach, HOPS_MIN to HOPS_MAX
	expanded:              []bool, // per box: its children are shown
	shown:                 graph.Shown, // what `expanded` shows
	aggregates:            []graph.Aggregate, // the edges of `edge_kind` between visible boxes
	aggregate_drawn:       []bool, // per aggregate: the edge mode shows it
	aggregate_highlighted: []bool, // per aggregate: drawn, and within the hops of a start
	aggregate_out:         []bool, // per aggregate: highlighted, on the side of what the selection reaches
	version:               int, // changes with every change of the view
	structure_version:     int, // changes with the shown boxes and the aggregates
	allocator:             mem.Allocator,
}

// Makes the state of a graph: nothing selected, the edge mode Module, the edge kind Imports, every
// directory expanded and every package, type, and interface collapsed, so that the groups and the
// packages are the visible boxes and the imports edges are the aggregates.
make_state :: proc(g: ^graph.Graph, allocator := context.allocator) -> (s: State) {
	s.g = g
	s.selection = {.None, -1}
	s.edge_kind = .Imports
	s.home = -1
	s.hops = HOPS_DEFAULT
	s.allocator = allocator
	s.node_role = make([]Role, len(g.snap.nodes), allocator)
	s.group_role = make([]Role, len(g.groups), allocator)
	s.starts = make([dynamic]i32, 0, 8, allocator)
	s.expanded = make([]bool, graph.box_count(g), allocator)
	for i in 0 ..< len(g.groups) {
		s.expanded[i] = true
	}
	rebuild_shown(&s)
	rebuild_aggregates(&s)
	apply(&s)
	return
}

destroy_state :: proc(s: ^State) {
	delete(s.node_role, s.allocator)
	delete(s.group_role, s.allocator)
	delete(s.starts)
	delete(s.expanded, s.allocator)
	graph.shown_destroy(&s.shown, s.allocator)
	graph.aggregates_destroy(s.aggregates, s.allocator)
	delete(s.aggregate_drawn, s.allocator)
	delete(s.aggregate_highlighted, s.allocator)
	delete(s.aggregate_out, s.allocator)
	s^ = {}
}

// Selects a node: a package, or a declaration or method, whose package becomes the home. A node
// that the graph does not have clears the selection.
select_node :: proc(s: ^State, node: i32) {
	if node < 0 || int(node) >= len(s.g.snap.nodes) {
		change_selection(s, {.None, -1})
	} else {
		change_selection(s, {.Node, node})
	}
}

// Selects a group and every package and group below it. A group that the graph does not have
// clears the selection.
select_group :: proc(s: ^State, group: i32) {
	if group < 0 || int(group) >= len(s.g.groups) {
		change_selection(s, {.None, -1})
	} else {
		change_selection(s, {.Group, group})
	}
}

clear_selection :: proc(s: ^State) {
	change_selection(s, {.None, -1})
}

@(private)
change_selection :: proc(s: ^State, selection: Selection) {
	if s.selection == selection {
		return
	}
	s.selection = selection
	refresh(s)
}

set_edge_mode :: proc(s: ^State, mode: Edge_Mode) {
	if s.edge_mode == mode {
		return
	}
	s.edge_mode = mode
	refresh(s)
}

// Shows the edges of this kind, and walks them for the roles of the selection.
set_edge_kind :: proc(s: ^State, kind: Edge_Kind) {
	if s.edge_kind == kind {
		return
	}
	s.edge_kind = kind
	rebuild_aggregates(s)
	s.structure_version += 1
	refresh(s)
}

// How many aggregates the roles reach from the selection: Out for the boxes it reaches by following
// edges of the shown kind, In for the boxes that reach it.
HOPS_MIN :: 1
HOPS_MAX :: 5
HOPS_DEFAULT :: 1

// Sets the number of hops, kept within HOPS_MIN and HOPS_MAX.
set_hops :: proc(s: ^State, hops: i32) {
	clamped := clamp(hops, HOPS_MIN, HOPS_MAX)
	if s.hops == clamped {
		return
	}
	s.hops = clamped
	refresh(s)
}

// Whether the box is drawn as a box of its own: a root group, or a box that the box holding it
// shows. A number that is no box is not.
box_visible :: proc(s: ^State, box: i32) -> bool {
	return box >= 0 && int(box) < len(s.shown.visible) && s.shown.visible[box]
}

// Expands or collapses a box: shows what it holds or hides it. A box that cannot expand (one with
// nothing in it, or no box) and a box that is as asked change nothing. Returns whether the
// expansion changed. The flag of a hidden box is kept, so what a collapsed package held stays
// expanded when the package is expanded again.
set_expanded :: proc(s: ^State, box: i32, expanded: bool) -> bool {
	if !graph.can_expand(s.g, box) || s.expanded[box] == expanded {
		return false
	}
	s.expanded[box] = expanded
	reshape(s)
	return true
}

// Sets the whole expansion at once: `expanded` has one flag for each box, in the graph's numbering,
// and the flag of a box that cannot expand counts as false, as the flags of set_expanded leave it. What
// the expansion shows and the aggregates under it are made again once, where one set_expanded for
// every box would make them again for each box that changes, and a call that changes something is
// one step of `structure_version`. A slice that is not one flag per box is refused: nothing changes
// and the result is false. The result says whether the expansion changed, and flags that are the
// expansion already change nothing and count nothing.
set_expansion :: proc(s: ^State, expanded: []bool) -> bool {
	if len(expanded) != len(s.expanded) {
		return false
	}
	changed := false
	for flag, box in expanded {
		want := flag && graph.can_expand(s.g, i32(box))
		if s.expanded[box] != want {
			s.expanded[box] = want
			changed = true
		}
	}
	if changed {
		reshape(s)
	}
	return changed
}

// Expands a collapsed box and collapses an expanded one. Returns false, and changes nothing, for a
// box that cannot expand.
toggle_expanded :: proc(s: ^State, box: i32) -> bool {
	if !graph.can_expand(s.g, box) {
		return false
	}
	return set_expanded(s, box, !s.expanded[box])
}

// Expands every box above a node, so that the node is visible. Returns whether anything changed.
// A node that the graph lacks changes nothing.
reveal :: proc(s: ^State, node: i32) -> bool {
	if node < 0 || int(node) >= len(s.g.snap.nodes) {
		return false
	}
	return reveal_box(s, graph.box_of_node(s.g, node))
}

// The same for a group: every group above it is expanded, so that the group is visible.
reveal_group :: proc(s: ^State, group: i32) -> bool {
	if group < 0 || int(group) >= len(s.g.groups) {
		return false
	}
	return reveal_box(s, graph.box_of_group(s.g, group))
}

// Selects what a row of a list names (in the search, the tree, or the details), after expanding
// every box above it, so that it has a box of its own at once: the roles, the lines, and what the
// camera frames in the same frame are its own, not those of the box that stood for it. A node or a
// group that the graph does not have clears the selection, as select_node and select_group do.
select_revealed :: proc(s: ^State, selection: Selection) {
	switch selection.kind {
	case .None:
		clear_selection(s)
	case .Node:
		reveal(s, selection.index)
		select_node(s, selection.index)
	case .Group:
		reveal_group(s, selection.index)
		select_group(s, selection.index)
	}
}

@(private)
reveal_box :: proc(s: ^State, box: i32) -> bool {
	changed := false
	for container := graph.container_box(s.g, box);
	    container >= 0;
	    container = graph.container_box(s.g, container) {
		if !s.expanded[container] {
			s.expanded[container] = true
			changed = true
		}
	}
	if changed {
		reshape(s)
	}
	return changed
}

// What an expansion shows, made again from the flags.
@(private)
rebuild_shown :: proc(s: ^State) {
	graph.shown_destroy(&s.shown, s.allocator)
	s.shown = graph.show(s.g, s.expanded, s.allocator)
}

// The aggregates of the shown kind between the visible boxes, made again, with their flags.
@(private)
rebuild_aggregates :: proc(s: ^State) {
	graph.aggregates_destroy(s.aggregates, s.allocator)
	s.aggregates = graph.aggregate(s.g, s.shown.rep, s.edge_kind, s.allocator)
	delete(s.aggregate_drawn, s.allocator)
	delete(s.aggregate_highlighted, s.allocator)
	delete(s.aggregate_out, s.allocator)
	s.aggregate_drawn = make([]bool, len(s.aggregates), s.allocator)
	s.aggregate_highlighted = make([]bool, len(s.aggregates), s.allocator)
	s.aggregate_out = make([]bool, len(s.aggregates), s.allocator)
}

// After a change of the expansion: what it shows, the aggregates under it, and everything that
// follows from them.
@(private)
reshape :: proc(s: ^State) {
	rebuild_shown(s)
	rebuild_aggregates(s)
	s.structure_version += 1
	refresh(s)
}

// Makes the roles and the flags again after a change, and counts the change.
@(private)
refresh :: proc(s: ^State) {
	apply(s)
	s.version += 1
}

// Whether the edge mode Module hides a box: an external node, or the external group.
@(private)
box_external :: proc(s: ^State, box: i32) -> bool {
	if group, is_group := graph.box_group(s.g, box); is_group {
		return s.g.groups[group].external
	}
	if node, is_node := graph.box_node(s.g, box); is_node {
		return s.g.snap.nodes[node].external
	}
	return false
}

// Whether a box is a neighbour of the selection: the edge mode Module hides the external boxes and
// their edges.
@(private)
neighbour_shown :: proc(s: ^State, box: i32) -> bool {
	return !(s.edge_mode == .Module && box_external(s, box))
}

@(private)
role_of :: proc(s: ^State, box: i32) -> Role {
	if group, is_group := graph.box_group(s.g, box); is_group {
		return s.group_role[group]
	}
	if node, is_node := graph.box_node(s.g, box); is_node {
		return s.node_role[node]
	}
	return .None
}

@(private)
set_role :: proc(s: ^State, box: i32, role: Role) {
	if group, is_group := graph.box_group(s.g, box); is_group {
		s.group_role[group] = role
	} else if node, is_node := graph.box_node(s.g, box); is_node {
		s.node_role[node] = role
	}
}

// Adds to `out` every visible box that lies below `box`, the boxes that it holds and the ones that
// those hold, without recursion: a stack of boxes still to be searched. The boxes of an expanded
// box are visible, and a collapsed box holds none, so the search ends there.
@(private)
collect_visible_below :: proc(s: ^State, box: i32, out: ^[dynamic]i32) {
	g := s.g
	stack := make([dynamic]i32, 0, 16, context.temp_allocator)
	append(&stack, box)
	for len(stack) > 0 {
		current := pop(&stack)
		if group, is_group := graph.box_group(g, current); is_group {
			for child in g.groups[group].groups {
				push_if_visible(s, out, &stack, graph.box_of_group(g, child))
			}
			for package_node in g.groups[group].packages {
				push_if_visible(s, out, &stack, graph.box_of_node(g, package_node))
			}
		} else if node, is_node := graph.box_node(g, current); is_node {
			for child in g.children[node] {
				push_if_visible(s, out, &stack, graph.box_of_node(g, child))
			}
		}
	}
}

@(private)
push_if_visible :: proc(s: ^State, out, stack: ^[dynamic]i32, box: i32) {
	if box_visible(s, box) {
		append(out, box)
		append(stack, box)
	}
}

// Recomputes everything that depends on the selection, the edge mode, the edge kind, the hops, and
// the expansion, from the shown boxes and the aggregates, which are already made.
//
// The walks start at the boxes of `starts`, and the boxes that they reach get the roles Out and In
// (In wins when a box is reached both ways). Then the roles of the selection itself are set, so
// that they win: Selected, or Home for a box that stands for a selection that has no box of its
// own, or for the package of a selected declaration.
@(private)
apply :: proc(s: ^State) {
	g := s.g
	slice.zero(s.node_role)
	slice.zero(s.group_role)
	clear(&s.starts)
	s.home = -1

	// The starts. In the kind imports, a selected node starts the walks at the box that stands for
	// its package, because imports edges are between packages; in the other kinds at the box that
	// stands for the node, and at every visible box below it when it is expanded. A selected group
	// starts them at its box when that is collapsed, and at the box that stands for it when that is
	// hidden; an expanded group is a selection without neighbours.
	own: i32 = -1
	switch s.selection.kind {
	case .None:
	case .Node:
		node := s.selection.index
		own = graph.box_of_node(g, node)
		if home := g.package_of[node]; home >= 0 {
			s.home = home
			if s.edge_kind == .Imports {
				append(&s.starts, s.shown.rep[graph.box_of_node(g, home)])
			} else {
				append(&s.starts, s.shown.rep[own])
				if s.shown.rep[own] == own && s.expanded[own] {
					collect_visible_below(s, own, &s.starts)
				}
			}
		}
	case .Group:
		own = graph.box_of_group(g, s.selection.index)
		if s.shown.rep[own] != own || !s.expanded[own] {
			append(&s.starts, s.shown.rep[own])
		}
	}

	reached_out, reached_in: []graph.Reached
	if len(s.starts) > 0 {
		boxes := graph.box_count(g)
		reached_out = graph.aggregate_neighborhood(
			s.aggregates,
			boxes,
			s.starts[:],
			.Out,
			int(s.hops),
			context.temp_allocator,
		)
		reached_in = graph.aggregate_neighborhood(
			s.aggregates,
			boxes,
			s.starts[:],
			.In,
			int(s.hops),
			context.temp_allocator,
		)
		for reached in reached_out {
			if neighbour_shown(s, reached.node) {
				set_role(s, reached.node, .Out)
			}
		}
		for reached in reached_in {
			if neighbour_shown(s, reached.node) {
				set_role(s, reached.node, .In)
			}
		}
	}

	// The roles of the selection. A start that is the selection's own box is Selected, and a start
	// that only stands for it is the home.
	switch s.selection.kind {
	case .None:
	case .Node:
		// In the kinds other than imports, the boxes below an expanded selection are the selection
		// too, and they are starts. A hidden selection is stood for by one start.
		below_is_selected := s.edge_kind != .Imports && s.shown.rep[own] == own
		for start in s.starts {
			set_role(s, start, .Selected if start == own || below_is_selected else .Home)
		}
		set_role(s, own, .Selected)
	case .Group:
		set_role(s, own, .Selected)
		if len(s.starts) > 0 {
			if s.starts[0] != own {
				set_role(s, s.starts[0], .Home)
			}
		} else {
			// An expanded group is selected with every visible box below it, and has no neighbours.
			below := make([dynamic]i32, 0, 16, context.temp_allocator)
			collect_visible_below(s, own, &below)
			for box in below {
				set_role(s, box, .Selected)
			}
		}
	}

	apply_aggregates(s, reached_out, reached_in)
}

// Decides, for every aggregate, whether it is drawn, whether it is highlighted, and on which side.
// It reads the roles, so it runs after them. `reached_out` and `reached_in` are what the walks from
// the starts reached, each with the distance of its shortest way.
//
// What the edge mode draws: Module the aggregates whose boxes are not external, All every one,
// Selection those that touch a Selected or Home box. An aggregate without a target (unresolved
// calls) is drawn by the same rules for its source alone. An aggregate whose two ends are one box
// is flagged like any other, and the renderer draws no line for it: its edges lie inside the box,
// and the details list them there.
//
// A drawn aggregate is highlighted when the walk out takes it (it starts at a start or at a box
// less than `hops` aggregates away going out) or the walk in takes it (it ends at a start or at a
// box less than `hops` aggregates away going in). With one hop these are the aggregates that touch
// a start. An aggregate that both walks take is on the In side, as a box that both reach is In,
// unless it starts at a start. An aggregate without a target is highlighted, on the Out side, when
// its source is a start.
@(private)
apply_aggregates :: proc(s: ^State, reached_out, reached_in: []graph.Reached) {
	// The distance from the starts of every box that a walk reached: -1 where it did not, 0 at the
	// starts.
	distance_out, distance_in: []i32
	if len(s.starts) > 0 {
		boxes := graph.box_count(s.g)
		distance_out = make([]i32, boxes, context.temp_allocator)
		distance_in = make([]i32, boxes, context.temp_allocator)
		slice.fill(distance_out, -1)
		slice.fill(distance_in, -1)
		for start in s.starts {
			distance_out[start], distance_in[start] = 0, 0
		}
		for reached in reached_out {
			distance_out[reached.node] = reached.distance
		}
		for reached in reached_in {
			distance_in[reached.node] = reached.distance
		}
	}
	for a, i in s.aggregates {
		drawn, highlighted, out := false, false, false
		has_target := a.target >= 0
		switch s.edge_mode {
		case .Module:
			drawn = !box_external(s, a.source) && (!has_target || !box_external(s, a.target))
		case .All:
			drawn = true
		case .Selection:
			drawn =
				is_selection(role_of(s, a.source)) ||
				(has_target && is_selection(role_of(s, a.target)))
		}
		if drawn && len(s.starts) > 0 {
			if has_target {
				out_side := distance_out[a.source] >= 0 && distance_out[a.source] < s.hops
				in_side := distance_in[a.target] >= 0 && distance_in[a.target] < s.hops
				highlighted = out_side || in_side
				out = out_side && (distance_out[a.source] == 0 || !in_side)
			} else {
				highlighted = distance_out[a.source] == 0
				out = highlighted
			}
		}
		s.aggregate_drawn[i], s.aggregate_highlighted[i], s.aggregate_out[i] =
			drawn, highlighted, out
	}
}

// Whether a role belongs to the selection itself and not to a neighbour.
@(private)
is_selection :: proc(role: Role) -> bool {
	return role == .Selected || role == .Home
}

// The nodes and groups the camera frames for the selection, each sorted by index. Without a
// selection, all the root groups. For a group that is expanded, the group alone. For a group that
// is collapsed, and for a node in any kind of edge but imports, the boxes that the walks start at
// and the boxes with the role Out or In, which are the neighbours that the aggregates reach. For a
// node in the kind imports, a package with the boxes of its neighbours, and a declaration or a
// method the box of its package alone. Free both with delete(_, allocator).
frame_targets :: proc(s: ^State, allocator := context.allocator) -> (nodes, groups: []i32) {
	g := s.g
	switch s.selection.kind {
	case .None:
		if len(g.roots) > 0 {
			groups = slice.clone(g.roots, allocator)
		}
	case .Group:
		if len(s.starts) == 0 {
			groups = make([]i32, 1, allocator)
			groups[0] = s.selection.index
			return
		}
		nodes, groups = frame_boxes(s, true, allocator)
	case .Node:
		if s.home < 0 || len(s.starts) == 0 {
			return
		}
		// A declaration or a method in the kind imports: the box of its package alone.
		alone := s.edge_kind == .Imports && s.selection.index != s.home
		nodes, groups = frame_boxes(s, !alone, allocator)
	}
	return
}

// The starts, and with `neighbours` the boxes with the role Out or In, as the nodes and the groups
// that they are, each sorted.
@(private)
frame_boxes :: proc(
	s: ^State,
	neighbours: bool,
	allocator := context.allocator,
) -> (
	nodes, groups: []i32,
) {
	g := s.g
	node_list := make([dynamic]i32, 0, 16, context.temp_allocator)
	group_list := make([dynamic]i32, 0, 4, context.temp_allocator)
	add :: proc(g: ^graph.Graph, nodes, groups: ^[dynamic]i32, box: i32) {
		if group, is_group := graph.box_group(g, box); is_group {
			append(groups, group)
		} else if node, is_node := graph.box_node(g, box); is_node {
			append(nodes, node)
		}
	}
	for start in s.starts {
		add(g, &node_list, &group_list, start)
	}
	if neighbours {
		// The neighbours are visible boxes, since the aggregates join visible boxes only.
		for role, i in s.group_role {
			if role == .Out || role == .In {
				append(&group_list, i32(i))
			}
		}
		for role, i in s.node_role {
			if role == .Out || role == .In {
				append(&node_list, i32(i))
			}
		}
	}
	slice.sort(node_list[:])
	slice.sort(group_list[:])
	if len(node_list) > 0 {
		nodes = slice.clone(node_list[:], allocator)
	}
	if len(group_list) > 0 {
		groups = slice.clone(group_list[:], allocator)
	}
	return
}

// A press and a release that end within this many pixels of where they began make a click.
CLICK_SLOP :: 4

// The left button's press, kept until its release, and the click before it.
Pointer :: struct {
	pressing:    bool,
	press_pos:   [2]f32,
	clock:       f64, // seconds: the sum of the delta times of every frame fed to double_click_update
	click_time:  f64, // the clock at the last click that may be the first of a double-click
	click_pos:   [2]f32,
	click_valid: bool,
}

// Feeds one frame's state of the left button. Returns true in the frame of the release when the
// pointer is within CLICK_SLOP pixels of the press. A press that ends in a drag forgets the click
// before it: the two clicks around a drag are not a double-click.
pointer_update :: proc(p: ^Pointer, pressed, released: bool, pos: [2]f32) -> (clicked: bool) {
	if pressed {
		p.pressing = true
		p.press_pos = pos
	}
	if released && p.pressing {
		p.pressing = false
		moved := pos - p.press_pos
		clicked = moved.x * moved.x + moved.y * moved.y <= CLICK_SLOP * CLICK_SLOP
		if !clicked {
			p.click_valid = false
		}
	}
	return
}

// Two clicks that come within this many seconds of each other, and within CLICK_SLOP pixels, are a
// double-click.
DOUBLE_CLICK_SECONDS :: 0.4

// Feeds one frame, after pointer_update: whether the frame ended a click, where the pointer is, and
// how many seconds the frame took. Call it for every frame, so that the time between two clicks is
// the sum of the frames between them. Returns true in the frame of the second click of a pair; the
// click after it begins a new pair.
double_click_update :: proc(p: ^Pointer, clicked: bool, pos: [2]f32, dt: f32) -> (double: bool) {
	p.clock += f64(dt)
	if !clicked {
		return false
	}
	if p.click_valid {
		moved := pos - p.click_pos
		double =
			p.clock - p.click_time <= DOUBLE_CLICK_SECONDS &&
			moved.x * moved.x + moved.y * moved.y <= CLICK_SLOP * CLICK_SLOP
	}
	// A double-click uses up both clicks. A click that is not one is the first of the next pair.
	p.click_valid = !double
	p.click_time, p.click_pos = p.clock, pos
	return
}
