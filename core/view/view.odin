// Package view holds what the viewer knows about the selection, without a window: what is
// selected, the role of every package and group to that selection, which imports edges are drawn
// and which are highlighted, what the camera frames, and whether a press and a release made a
// click.
//
// The package is headless and deterministic. It reads a graph and nothing else: no window, no
// colors, no coordinates, and no ID, name, or context key is interpreted. Nothing in it recurses
// over groups, because a snapshot is untrusted and may be deep.
package view

import "../graph"
import "core:mem"
import "core:slice"

// Which imports edges the view draws.
Edge_Mode :: enum {
	Module, // only edges between module packages (external packages are hidden)
	All, // every imports edge
	Selection, // only the edges of the selection
}

// What a package, a group, or a node is to the selection.
Role :: enum u8 {
	None,
	Home, // the package of a selected declaration or method
	Selected,
	Out, // imported by the selection
	In, // importing the selection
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
// graph must outlive it.
State :: struct {
	g:                ^graph.Graph,
	selection:        Selection,
	edge_mode:        Edge_Mode,
	node_role:        []Role, // per node
	group_role:       []Role, // per group
	home:             i32, // the package whose edges are highlighted, or -1
	hops:             i32, // how many imports edges the roles reach, HOPS_MIN to HOPS_MAX
	edge_drawn:       []bool, // per edge (position in g.snap.edges); only imports edges can be true
	edge_highlighted: []bool, // per edge; a drawn imports edge of the home package
	edge_out:         []bool, // per edge; a highlighted edge on the side of what the selection imports
	allocator:        mem.Allocator,
}

// Makes the state of a graph: nothing selected, the edge mode Module.
make_state :: proc(g: ^graph.Graph, allocator := context.allocator) -> (s: State) {
	s.g = g
	s.selection = {.None, -1}
	s.home = -1
	s.hops = HOPS_DEFAULT
	s.allocator = allocator
	s.node_role = make([]Role, len(g.snap.nodes), allocator)
	s.group_role = make([]Role, len(g.groups), allocator)
	s.edge_drawn = make([]bool, len(g.snap.edges), allocator)
	s.edge_highlighted = make([]bool, len(g.snap.edges), allocator)
	s.edge_out = make([]bool, len(g.snap.edges), allocator)
	apply(&s)
	return
}

destroy_state :: proc(s: ^State) {
	delete(s.node_role, s.allocator)
	delete(s.group_role, s.allocator)
	delete(s.edge_drawn, s.allocator)
	delete(s.edge_highlighted, s.allocator)
	delete(s.edge_out, s.allocator)
	s^ = {}
}

// Selects a node: a package, or a declaration or method, whose package becomes the home. A node
// that the graph does not have clears the selection.
select_node :: proc(s: ^State, node: i32) {
	if node < 0 || int(node) >= len(s.g.snap.nodes) {
		s.selection = {.None, -1}
	} else {
		s.selection = {.Node, node}
	}
	apply(s)
}

// Selects a group and every package and group below it. A group that the graph does not have
// clears the selection.
select_group :: proc(s: ^State, group: i32) {
	if group < 0 || int(group) >= len(s.g.groups) {
		s.selection = {.None, -1}
	} else {
		s.selection = {.Group, group}
	}
	apply(s)
}

clear_selection :: proc(s: ^State) {
	s.selection = {.None, -1}
	apply(s)
}

set_edge_mode :: proc(s: ^State, mode: Edge_Mode) {
	s.edge_mode = mode
	apply(s)
}

// How many imports edges the roles reach from the selection's package: Out for the packages it
// reaches by following imports edges, In for the packages that reach it.
HOPS_MIN :: 1
HOPS_MAX :: 5
HOPS_DEFAULT :: 1

// Sets the number of hops, kept within HOPS_MIN and HOPS_MAX.
set_hops :: proc(s: ^State, hops: i32) {
	s.hops = clamp(hops, HOPS_MIN, HOPS_MAX)
	apply(s)
}

// Whether a package is a neighbour of the selection: the edge mode Module hides the external
// packages and their edges.
@(private)
neighbour_shown :: proc(s: ^State, node: i32) -> bool {
	return !(s.edge_mode == .Module && s.g.snap.nodes[node].external)
}

// Recomputes everything that depends on the selection, the edge mode, and the hops.
@(private)
apply :: proc(s: ^State) {
	g := s.g
	slice.zero(s.node_role)
	slice.zero(s.group_role)
	s.home = -1
	reached_out, reached_in: []graph.Reached
	switch s.selection.kind {
	case .None:
	case .Node:
		node := s.selection.index
		home := g.package_of[node]
		if home >= 0 {
			s.home = home
			// The home itself is never in what a walk reaches, so a package that imports itself
			// stays Selected. A package that is reached both ways is In.
			reached_out = graph.neighborhood(
				g,
				home,
				.Out,
				int(s.hops),
				{.Imports},
				context.temp_allocator,
			)
			reached_in = graph.neighborhood(
				g,
				home,
				.In,
				int(s.hops),
				{.Imports},
				context.temp_allocator,
			)
			for reached in reached_out {
				if neighbour_shown(s, reached.node) {
					s.node_role[reached.node] = .Out
				}
			}
			for reached in reached_in {
				if neighbour_shown(s, reached.node) {
					s.node_role[reached.node] = .In
				}
			}
			s.node_role[home] = .Home
		}
		s.node_role[node] = .Selected
	case .Group:
		// The groups are in pre-order, so a group's subtree is the groups that follow it as
		// long as they are deeper.
		first := s.selection.index
		for i := int(first); i < len(g.groups); i += 1 {
			if i > int(first) && g.groups[i].depth <= g.groups[first].depth {
				break
			}
			s.group_role[i] = .Selected
			for package_node in g.groups[i].packages {
				s.node_role[package_node] = .Selected
			}
		}
	}
	apply_edges(s, reached_out, reached_in)
}

// Decides, for every imports edge, whether it is drawn, whether it is highlighted, and on which
// side. It reads the roles, so it runs after them. `reached_out` and `reached_in` are what the
// walks from the home reached, each with the distance of its shortest way.
//
// A drawn edge is highlighted when the walk out takes it (it starts at the home or at a package
// less than `hops` edges away going out) or the walk in takes it (it ends at the home or at a
// package less than `hops` edges away going in). With one hop these are the edges that touch the
// home. An edge that both walks take is on the In side, as a package that both reach is In, unless
// it starts at the home.
@(private)
apply_edges :: proc(s: ^State, reached_out, reached_in: []graph.Reached) {
	g := s.g
	// The distance from the home of every package that a walk reached: -1 where it did not.
	distance_out, distance_in: []i32
	if s.home >= 0 {
		distance_out = make([]i32, len(g.snap.nodes), context.temp_allocator)
		distance_in = make([]i32, len(g.snap.nodes), context.temp_allocator)
		slice.fill(distance_out, -1)
		slice.fill(distance_in, -1)
		distance_out[s.home], distance_in[s.home] = 0, 0
		for reached in reached_out {
			distance_out[reached.node] = reached.distance
		}
		for reached in reached_in {
			distance_in[reached.node] = reached.distance
		}
	}
	for edge, e in g.snap.edges {
		drawn, highlighted, out := false, false, false
		if edge.kind == .Imports && edge.target >= 0 {
			source, target := g.snap.nodes[edge.source], g.snap.nodes[edge.target]
			switch s.edge_mode {
			case .Module:
				drawn = !source.external && !target.external
			case .All:
				drawn = true
			case .Selection:
				drawn =
					is_selection(s.node_role[edge.source]) ||
					is_selection(s.node_role[edge.target])
			}
			if drawn && s.home >= 0 {
				out_side := distance_out[edge.source] >= 0 && distance_out[edge.source] < s.hops
				in_side := distance_in[edge.target] >= 0 && distance_in[edge.target] < s.hops
				highlighted = out_side || in_side
				out = out_side && (edge.source == s.home || !in_side)
			}
		}
		s.edge_drawn[e], s.edge_highlighted[e], s.edge_out[e] = drawn, highlighted, out
	}
}

// Whether a role belongs to the selection itself and not to a neighbour.
@(private)
is_selection :: proc(role: Role) -> bool {
	return role == .Selected || role == .Home
}

// The nodes (packages) and groups the camera frames for the selection, each sorted by index:
// a selected package with the packages it highlights, a declaration's package, a group alone, or
// all the root groups without a selection. Free both with delete(_, allocator).
frame_targets :: proc(s: ^State, allocator := context.allocator) -> (nodes, groups: []i32) {
	g := s.g
	switch s.selection.kind {
	case .None:
		if len(g.roots) > 0 {
			groups = slice.clone(g.roots, allocator)
		}
	case .Group:
		groups = make([]i32, 1, allocator)
		groups[0] = s.selection.index
	case .Node:
		if s.home < 0 {
			return
		}
		if s.selection.index != s.home {
			// A declaration or a method: its package alone.
			nodes = make([]i32, 1, allocator)
			nodes[0] = s.home
			return
		}
		// The package and every package that has a role: what it reaches and what reaches it
		// within the hops. The home is Selected, so no package comes twice.
		list := make([dynamic]i32, 0, 16, context.temp_allocator)
		append(&list, s.home)
		for role, i in s.node_role {
			if role == .Out || role == .In {
				append(&list, i32(i))
			}
		}
		slice.sort(list[:])
		nodes = slice.clone(list[:], allocator)
	}
	return
}

// A press and a release that end within this many pixels of where they began make a click.
CLICK_SLOP :: 4

// The left button's press, kept until its release.
Pointer :: struct {
	pressing:  bool,
	press_pos: [2]f32,
}

// Feeds one frame's state of the left button. Returns true in the frame of the release when the
// pointer is within CLICK_SLOP pixels of the press.
pointer_update :: proc(p: ^Pointer, pressed, released: bool, pos: [2]f32) -> (clicked: bool) {
	if pressed {
		p.pressing = true
		p.press_pos = pos
	}
	if released && p.pressing {
		p.pressing = false
		moved := pos - p.press_pos
		clicked = moved.x * moved.x + moved.y * moved.y <= CLICK_SLOP * CLICK_SLOP
	}
	return
}
