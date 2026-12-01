package view

import "../graph"
import "core:mem"

// What a tree row shows.
Row_Kind :: enum u8 {
	Group,
	Node,
}

// A visible row of the project tree.
Row :: struct {
	kind:         Row_Kind,
	index:        i32, // the group or the node
	depth:        i32,
	has_children: bool,
}

// The project tree: the groups of the graph, below them the packages, below those the declarations,
// and below a type or an interface its methods. It is the view's expansion drawn as a list: a row
// is open when the box of its group or node is expanded in the state, and the rows are the boxes
// that the state shows, so opening or closing a row shows or hides the boxes below it, and a change
// of the expansion made anywhere else is a change of the rows. `rows` holds the visible rows in
// order and is rebuilt only when the expansion changes. Free it with tree_destroy. It points into
// the graph and the state, so both must outlive it.
Tree :: struct {
	g:         ^graph.Graph,
	s:         ^State,
	rows:      [dynamic]Row,
	built_for: int, // the State.structure_version that the rows were built for
	seen:      Selection, // the selection that tree_follow last revealed
	rebuilds:  int, // how many times the rows were built
	allocator: mem.Allocator,
}

// Makes the tree of a view: the rows are the boxes that the state shows, which at the start are
// every directory and every package, with every directory open and every package closed.
tree_make :: proc(g: ^graph.Graph, s: ^State, allocator := context.allocator) -> (t: Tree) {
	t.g = g
	t.s = s
	t.allocator = allocator
	t.rows = make([dynamic]Row, 0, 16, allocator)
	t.seen = {.None, -1}
	tree_rebuild(&t)
	return
}

tree_destroy :: proc(t: ^Tree) {
	delete(t.rows)
	t^ = {}
}

// Builds the visible rows again from the state's expansion: the root groups, and below every open
// row its children, a group's child groups before its packages. It uses a stack of rows still to be
// placed instead of recursion, because a snapshot is untrusted and its directories may nest as deep
// as they like.
@(private)
tree_rebuild :: proc(t: ^Tree) {
	g := t.g
	clear(&t.rows)
	t.rebuilds += 1
	t.built_for = t.s.structure_version
	// The rows that are still to be placed, the next one on top: so each list of children is
	// pushed last to first.
	stack := make([dynamic]Row, 0, 64, context.temp_allocator)
	for i := len(g.roots) - 1; i >= 0; i -= 1 {
		append(&stack, group_row(g, g.roots[i], 0))
	}
	for len(stack) > 0 {
		row := pop(&stack)
		append(&t.rows, row)
		if !row.has_children || !row_is_open(t, row) {
			continue
		}
		switch row.kind {
		case .Group:
			group := g.groups[row.index]
			for i := len(group.packages) - 1; i >= 0; i -= 1 {
				append(&stack, node_row(g, group.packages[i], row.depth + 1))
			}
			for i := len(group.groups) - 1; i >= 0; i -= 1 {
				append(&stack, group_row(g, group.groups[i], row.depth + 1))
			}
		case .Node:
			children := g.children[row.index]
			for i := len(children) - 1; i >= 0; i -= 1 {
				append(&stack, node_row(g, children[i], row.depth + 1))
			}
		}
	}
}

// Builds the rows again when the state's expansion changed since they were built, whoever changed
// it: a double-click on a box, a reveal, or a toggle of a row. The rows do not depend on the
// selection, the hops, or the edge mode. Returns whether it built them.
tree_sync :: proc(t: ^Tree) -> bool {
	if t.built_for == t.s.structure_version {
		return false
	}
	tree_rebuild(t)
	return true
}

@(private)
group_row :: proc(g: ^graph.Graph, group: i32, depth: i32) -> Row {
	entry := g.groups[group]
	return {.Group, group, depth, len(entry.groups) + len(entry.packages) > 0}
}

@(private)
node_row :: proc(g: ^graph.Graph, node: i32, depth: i32) -> Row {
	return {.Node, node, depth, len(g.children[node]) > 0}
}

// The box that a row is.
@(private)
row_box :: proc(g: ^graph.Graph, row: Row) -> i32 {
	return(
		graph.box_of_group(g, row.index) if row.kind == .Group else graph.box_of_node(g, row.index) \
	)
}

// Whether the row is open: the box that it is is expanded in the state.
@(private)
row_is_open :: proc(t: ^Tree, row: Row) -> bool {
	return t.s.expanded[row_box(t.g, row)]
}

// Opens or closes the row, when it has children: expands or collapses its box in the view, and
// builds the rows again. Returns whether it did.
tree_toggle :: proc(t: ^Tree, row: int) -> bool {
	if row < 0 || row >= len(t.rows) || !t.rows[row].has_children {
		return false
	}
	if !toggle_expanded(t.s, row_box(t.g, t.rows[row])) {
		return false
	}
	tree_sync(t)
	return true
}

// Whether the row's children are shown.
tree_is_open :: proc(t: ^Tree, row: int) -> bool {
	if row < 0 || row >= len(t.rows) || !t.rows[row].has_children {
		return false
	}
	return row_is_open(t, t.rows[row])
}

// Opens everything above the selection, in the view as in the tree, so that its row is visible and
// it has a box, and returns the index of its row, or -1 when nothing is selected or the graph lacks
// the selection. The selection's own row is not opened. The rows are built again only when
// something was closed.
tree_reveal :: proc(t: ^Tree, selection: Selection) -> i32 {
	g := t.g
	kind: Row_Kind
	switch selection.kind {
	case .None:
		return -1
	case .Node:
		if selection.index < 0 || int(selection.index) >= len(g.snap.nodes) {
			return -1
		}
		kind = .Node
		reveal(t.s, selection.index)
	case .Group:
		if selection.index < 0 || int(selection.index) >= len(g.groups) {
			return -1
		}
		kind = .Group
		reveal_group(t.s, selection.index)
	}
	tree_sync(t)
	return tree_row_of(t, kind, selection.index)
}

// Reveals the selection when it is not the one that the tree has revealed already, and returns
// its row to scroll to; -1 when it is the same selection, or nothing. A selection that the tree's
// own user made is set in `seen` first, so that the tree does not jump under the pointer. The rows
// are brought up to date with the state first.
tree_follow :: proc(t: ^Tree, selection: Selection) -> i32 {
	tree_sync(t)
	if selection == t.seen {
		return -1
	}
	t.seen = selection
	return tree_reveal(t, selection)
}

// The index of the row of a group or a node, or -1 when it is not visible.
tree_row_of :: proc(t: ^Tree, kind: Row_Kind, index: i32) -> i32 {
	for row, i in t.rows {
		if row.kind == kind && row.index == index {
			return i32(i)
		}
	}
	return -1
}

// What a row says: a group's label, a node's name.
row_text :: proc(g: ^graph.Graph, row: Row) -> string {
	if row.kind == .Group {
		return g.groups[row.index].label
	}
	return g.snap.nodes[row.index].name
}
