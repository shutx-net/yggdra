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
// and below a type or an interface its methods. `rows` holds the visible rows in order and is
// rebuilt only when a row opens or closes. Free it with tree_destroy. It points into the graph, so
// the graph must outlive it.
Tree :: struct {
	g:          ^graph.Graph,
	open_group: []bool, // per group
	open_node:  []bool, // per node
	rows:       [dynamic]Row,
	seen:       Selection, // the selection that tree_follow last revealed
	rebuilds:   int, // how many times the rows were built
	allocator:  mem.Allocator,
}

// Makes the tree of a graph with every row closed: the rows are the root groups.
tree_make :: proc(g: ^graph.Graph, allocator := context.allocator) -> (t: Tree) {
	t.g = g
	t.allocator = allocator
	t.open_group = make([]bool, len(g.groups), allocator)
	t.open_node = make([]bool, len(g.snap.nodes), allocator)
	t.rows = make([dynamic]Row, 0, 16, allocator)
	t.seen = {.None, -1}
	tree_rebuild(&t)
	return
}

tree_destroy :: proc(t: ^Tree) {
	delete(t.open_group, t.allocator)
	delete(t.open_node, t.allocator)
	delete(t.rows)
	t^ = {}
}

// Builds the visible rows again: the root groups, and below every open row its children, a group's
// child groups before its packages. It uses a stack of rows still to be placed instead of
// recursion, because a snapshot is untrusted and its directories may nest as deep as they like.
@(private)
tree_rebuild :: proc(t: ^Tree) {
	g := t.g
	clear(&t.rows)
	t.rebuilds += 1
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

@(private)
group_row :: proc(g: ^graph.Graph, group: i32, depth: i32) -> Row {
	entry := g.groups[group]
	return {.Group, group, depth, len(entry.groups) + len(entry.packages) > 0}
}

@(private)
node_row :: proc(g: ^graph.Graph, node: i32, depth: i32) -> Row {
	return {.Node, node, depth, len(g.children[node]) > 0}
}

@(private)
row_is_open :: proc(t: ^Tree, row: Row) -> bool {
	return t.open_group[row.index] if row.kind == .Group else t.open_node[row.index]
}

// The open bit of a row's group or node.
@(private)
row_open_bit :: proc(t: ^Tree, row: Row) -> ^bool {
	return &t.open_group[row.index] if row.kind == .Group else &t.open_node[row.index]
}

// Opens or closes the row, when it has children. Returns whether it did.
tree_toggle :: proc(t: ^Tree, row: int) -> bool {
	if row < 0 || row >= len(t.rows) || !t.rows[row].has_children {
		return false
	}
	bit := row_open_bit(t, t.rows[row])
	bit^ = !bit^
	tree_rebuild(t)
	return true
}

// Whether the row's children are shown.
tree_is_open :: proc(t: ^Tree, row: int) -> bool {
	if row < 0 || row >= len(t.rows) || !t.rows[row].has_children {
		return false
	}
	return row_is_open(t, t.rows[row])
}

// Opens everything above the selection, so that its row is visible, and returns the index of its
// row, or -1 when nothing is selected or the graph lacks the selection. The rows are built again
// only when something was closed.
tree_reveal :: proc(t: ^Tree, selection: Selection) -> i32 {
	g := t.g
	changed := false
	// Opens a group and the groups above it.
	open_groups_from :: proc(t: ^Tree, group: i32) -> (changed: bool) {
		for current := group; current >= 0; current = t.g.groups[current].parent {
			if !t.open_group[current] {
				t.open_group[current] = true
				changed = true
			}
		}
		return
	}
	kind: Row_Kind
	switch selection.kind {
	case .None:
		return -1
	case .Node:
		if selection.index < 0 || int(selection.index) >= len(g.snap.nodes) {
			return -1
		}
		kind = .Node
		// A declaration lies in a package or in a type of a package, so two steps reach the
		// package, whose group is then opened.
		current := selection.index
		for _ in 0 ..< 2 {
			parent := g.snap.nodes[current].parent
			if parent < 0 {
				break
			}
			current = parent
			if !t.open_node[current] {
				t.open_node[current] = true
				changed = true
			}
		}
		changed |= open_groups_from(t, g.group_of[current])
	case .Group:
		if selection.index < 0 || int(selection.index) >= len(g.groups) {
			return -1
		}
		kind = .Group
		changed = open_groups_from(t, g.groups[selection.index].parent)
	}
	if changed {
		tree_rebuild(t)
	}
	return tree_row_of(t, kind, selection.index)
}

// Reveals the selection when it is not the one that the tree has revealed already, and returns
// its row to scroll to; -1 when it is the same selection, or nothing. A selection that the tree's
// own user made is set in `seen` first, so that the tree does not jump under the pointer.
tree_follow :: proc(t: ^Tree, selection: Selection) -> i32 {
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
