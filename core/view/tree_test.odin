package view

import "../graph"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Phase 6, cycle 2: the visible rows of the project tree.

// The rows as text, one per row: the depth as dots, then `g` or `n`, then the group's path or the
// node's ID, and `+` for a row that has children.
@(private = "file")
row_names :: proc(t: ^Tree) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	for row in t.rows {
		builder := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< row.depth {
			strings.write_byte(&builder, '.')
		}
		if row.kind == .Group {
			fmt.sbprintf(&builder, "g %s", t.g.groups[row.index].path)
			if t.g.groups[row.index].external {
				strings.write_string(&builder, "(external)")
			}
		} else {
			fmt.sbprintf(&builder, "n %s", t.g.snap.nodes[row.index].id)
		}
		if row.has_children {
			strings.write_byte(&builder, '+')
		}
		append(&names, strings.to_string(builder))
	}
	return names[:]
}

@(private = "file")
expect_rows :: proc(
	t: ^testing.T,
	tree: ^Tree,
	want: []string,
	what: string,
	loc := #caller_location,
) {
	got := row_names(tree)
	testing.expectf(t, slice.equal(got, want), "%s:\ngot  %v\nwant %v", what, got, want, loc = loc)
}

@(test)
test_a_new_tree_shows_the_root_groups_and_the_external_group_is_last :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	expect_rows(t, &tree, {"g .+", "g (external)+"}, "the initial rows")
	testing.expect_value(t, len(tree.rows), len(g.roots))
	for row, i in tree.rows {
		testing.expect_value(t, row.kind, Row_Kind.Group)
		testing.expect_value(t, row.index, g.roots[i])
		testing.expect_value(t, row.depth, 0)
	}
	testing.expect_value(t, tree.rebuilds, 1)
	testing.expect_value(t, tree.seen, Selection{.None, -1})
}

@(test)
test_opening_a_group_a_package_and_a_type_adds_their_children_in_order :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	// A group: its child groups, then its packages.
	testing.expect(t, tree_toggle(&tree, 0), "the root group has children")
	testing.expect(t, tree_is_open(&tree, 0), "the root group is open")
	expect_rows(
		t,
		&tree,
		{"g .+", ".g sub/dir+", ".n app+", "g (external)+"},
		"the root group is open",
	)

	// A package: its declarations, in the graph's order (by ID).
	testing.expect(t, tree_toggle(&tree, 2), "the package has children")
	expect_rows(
		t,
		&tree,
		{
			"g .+",
			".g sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"..n app#Store+",
			"g (external)+",
		},
		"the package is open",
	)

	// A type and an interface: their methods.
	testing.expect(t, tree_toggle(&tree, 4), "the type has children")
	testing.expect(t, tree_toggle(&tree, 6), "the interface has children")
	expect_rows(
		t,
		&tree,
		{
			"g .+",
			".g sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"...n app#Store.Get",
			"g (external)+",
		},
		"the type and the interface are open",
	)

	// The nested group.
	testing.expect(t, tree_toggle(&tree, 1), "the nested group has children")
	expect_rows(
		t,
		&tree,
		{
			"g .+",
			".g sub/dir+",
			"..n app/sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"...n app#Store.Get",
			"g (external)+",
		},
		"the nested group is open",
	)

	// The external group comes last, and its packages and their declarations follow its rules.
	last := len(tree.rows) - 1
	testing.expect(t, tree_toggle(&tree, last), "the external group has children")
	testing.expect(t, tree_toggle(&tree, last + 1), "the external package has children")
	expect_rows(
		t,
		&tree,
		{
			"g .+",
			".g sub/dir+",
			"..n app/sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"...n app#Store.Get",
			"g (external)+",
			".n ext+",
			"..n ext#Client+",
		},
		"the external group is open",
	)
}

@(test)
test_closing_a_row_removes_its_descendants_and_keeps_theirs_open :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	tree_toggle(&tree, 0) // the root group
	tree_toggle(&tree, 2) // app
	tree_toggle(&tree, 4) // app#Server
	testing.expect_value(t, len(tree.rows), 8)

	// Closing the root group hides everything below it.
	testing.expect(t, tree_toggle(&tree, 0), "the open root group closes")
	testing.expect(t, !tree_is_open(&tree, 0), "the root group is closed")
	expect_rows(t, &tree, {"g .+", "g (external)+"}, "the root group is closed")

	// What was open below stays open: opening the group shows the same rows as before.
	tree_toggle(&tree, 0)
	expect_rows(
		t,
		&tree,
		{
			"g .+",
			".g sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"g (external)+",
		},
		"the root group is open again",
	)
}

@(test)
test_a_row_without_children_does_not_toggle_and_a_bad_row_is_refused :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	tree_toggle(&tree, 0)
	tree_toggle(&tree, 2)
	before := tree.rebuilds
	// app#Run is a function: it has no children.
	testing.expect(t, !tree_toggle(&tree, 3), "a function has no children to show")
	testing.expect(t, !tree_is_open(&tree, 3), "a function is never open")
	for bad in ([?]int{-1, len(tree.rows), len(tree.rows) + 10, max(int), min(int)}) {
		testing.expect(t, !tree_toggle(&tree, bad), "a row that does not exist does not toggle")
		testing.expect(t, !tree_is_open(&tree, bad), "a row that does not exist is not open")
	}
	testing.expect_value(t, tree.rebuilds, before)
}

@(test)
test_the_rows_are_rebuilt_only_when_a_row_opens_or_closes :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	testing.expect_value(t, tree.rebuilds, 1)
	tree_toggle(&tree, 0)
	testing.expect_value(t, tree.rebuilds, 2)
	tree_toggle(&tree, 0)
	testing.expect_value(t, tree.rebuilds, 3)
	// Reading the rows, and asking for a row that is visible already, build nothing.
	for _ in 0 ..< 5 {
		_ = tree_row_of(&tree, .Group, 0)
		_ = tree_is_open(&tree, 0)
	}
	testing.expect_value(t, tree.rebuilds, 3)
}

@(test)
test_reveal_opens_the_ancestors_and_returns_the_row_of_the_selection :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	// A method: its type, its package, and its groups open; the method's own row is visible.
	start := node_of(t, &g, "app#Server.Start")
	row := tree_reveal(&tree, {.Node, start})
	expect_rows(
		t,
		&tree,
		{
			"g .+",
			".g sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"g (external)+",
		},
		"the rows after revealing a method",
	)
	testing.expect_value(t, row, 5)
	if row >= 0 && int(row) < len(tree.rows) {
		testing.expect_value(t, tree.rows[row].index, start)
	}
	testing.expect_value(t, tree.rebuilds, 2) // the one rebuild opened three rows

	// Revealing what is visible changes nothing and builds nothing.
	testing.expect_value(t, tree_reveal(&tree, {.Node, start}), 5)
	testing.expect_value(t, tree.rebuilds, 2)

	// The selection's own row is not opened: a package is shown closed.
	tree_destroy(&tree)
	tree = tree_make(&g)
	dir := node_of(t, &g, "app/sub/dir")
	row = tree_reveal(&tree, {.Node, dir})
	expect_rows(
		t,
		&tree,
		{"g .+", ".g sub/dir+", "..n app/sub/dir+", ".n app+", "g (external)+"},
		"the rows after revealing a package",
	)
	testing.expect_value(t, row, 2)

	// A group: the groups above it open, itself not.
	tree_destroy(&tree)
	tree = tree_make(&g)
	nested := group_of_path(t, &g, "sub/dir")
	row = tree_reveal(&tree, {.Group, nested})
	expect_rows(
		t,
		&tree,
		{"g .+", ".g sub/dir+", ".n app+", "g (external)+"},
		"the rows after revealing a nested group",
	)
	testing.expect_value(t, row, 1)

	// The external group's declarations.
	tree_destroy(&tree)
	tree = tree_make(&g)
	method := node_of(t, &g, "ext#Client.Do")
	row = tree_reveal(&tree, {.Node, method})
	expect_rows(
		t,
		&tree,
		{"g .+", "g (external)+", ".n ext+", "..n ext#Client+", "...n ext#Client.Do"},
		"the rows after revealing an external method",
	)
	testing.expect_value(t, row, 4)

	// Nothing selected, and a selection that the graph lacks: no row, nothing opens.
	tree_destroy(&tree)
	tree = tree_make(&g)
	testing.expect_value(t, tree_reveal(&tree, {.None, -1}), -1)
	testing.expect_value(t, tree_reveal(&tree, {.Node, -1}), -1)
	testing.expect_value(t, tree_reveal(&tree, {.Node, i32(len(g.snap.nodes))}), -1)
	testing.expect_value(t, tree_reveal(&tree, {.Group, -1}), -1)
	testing.expect_value(t, tree_reveal(&tree, {.Group, i32(len(g.groups))}), -1)
	testing.expect_value(t, len(tree.rows), 2)
	testing.expect_value(t, tree.rebuilds, 1)
}

@(test)
test_follow_reveals_a_new_selection_once :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	// Nothing selected, and nothing seen: nothing to scroll to.
	testing.expect_value(t, tree_follow(&tree, {.None, -1}), -1)
	testing.expect_value(t, tree.rebuilds, 1)

	start := Selection{.Node, node_of(t, &g, "app#Server.Start")}
	testing.expect_value(t, tree_follow(&tree, start), 5)
	testing.expect_value(t, tree.seen, start)
	// The same selection again: the tree stays where the user left it, even after a row closed.
	tree_toggle(&tree, 0)
	testing.expect_value(t, tree_follow(&tree, start), -1)
	testing.expect_value(t, len(tree.rows), 2)

	// A selection that the tree's user made: set as seen first, so that the tree does not move.
	tree.seen = {.Node, node_of(t, &g, "app/sub/dir")}
	testing.expect_value(t, tree_follow(&tree, tree.seen), -1)

	// A new selection is revealed, and clearing the selection is a change that scrolls nowhere.
	testing.expect_value(t, tree_follow(&tree, {.Group, 1}), 1)
	testing.expect_value(t, tree_follow(&tree, {.None, -1}), -1)
	testing.expect_value(t, tree.seen, Selection{.None, -1})
}

@(test)
test_the_row_of_a_group_or_a_node_is_found_only_when_it_is_visible :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	testing.expect_value(t, tree_row_of(&tree, .Group, 0), 0)
	testing.expect_value(t, tree_row_of(&tree, .Group, g.roots[1]), 1)
	testing.expect_value(t, tree_row_of(&tree, .Group, 1), -1)
	app := node_of(t, &g, "app")
	testing.expect_value(t, tree_row_of(&tree, .Node, app), -1)
	// A group and a node with the same number are different rows.
	tree_toggle(&tree, 0)
	testing.expect_value(t, tree_row_of(&tree, .Node, app), 2)
	testing.expect_value(t, tree_row_of(&tree, .Group, app), 0)
	testing.expect_value(t, tree_row_of(&tree, .Group, 1), 1)
}

@(test)
test_a_row_says_a_groups_label_or_a_nodes_name :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	testing.expect_value(t, row_text(&g, Row{.Group, 0, 0, true}), ".")
	testing.expect_value(t, row_text(&g, Row{.Group, g.roots[1], 0, true}), "external")
	testing.expect_value(t, row_text(&g, Row{.Group, 1, 1, true}), "sub/dir")
	testing.expect_value(t, row_text(&g, Row{.Node, node_of(t, &g, "app"), 1, true}), "app")
	// The names are not interpreted: a method is shown by its own name, a type by its name.
	testing.expect_value(
		t,
		row_text(&g, Row{.Node, node_of(t, &g, "app#Server.Start"), 3, false}),
		"Start",
	)
	testing.expect_value(
		t,
		row_text(&g, Row{.Node, node_of(t, &g, "app/sub/dir#Nihongo"), 2, false}),
		"日本語",
	)
}

@(test)
test_every_node_has_one_row_when_everything_is_open :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		tree := tree_make(&g)
		defer tree_destroy(&tree)

		// Open every row, one after the other, until none is closed.
		for opened := true; opened; {
			opened = false
			for row, i in tree.rows {
				if row.has_children && !tree_is_open(&tree, i) {
					tree_toggle(&tree, i)
					opened = true
					break
				}
			}
		}
		groups, nodes := 0, 0
		seen_group := make([]bool, len(g.groups), context.temp_allocator)
		seen_node := make([]bool, len(g.snap.nodes), context.temp_allocator)
		for row in tree.rows {
			switch row.kind {
			case .Group:
				groups += 1
				testing.expectf(
					t,
					!seen_group[row.index],
					"%s: the group %d comes twice",
					rel,
					row.index,
				)
				seen_group[row.index] = true
			case .Node:
				nodes += 1
				testing.expectf(
					t,
					!seen_node[row.index],
					"%s: the node %d comes twice",
					rel,
					row.index,
				)
				seen_node[row.index] = true
			}
		}
		testing.expect_value(t, groups, len(g.groups))
		// Every node of the snapshot is in a package or below one, and a package is in a group.
		testing.expect_value(t, nodes, len(g.snap.nodes))

		// The depth of a row is one more than its parent's, in the order of the rows.
		for row, i in tree.rows {
			if row.depth == 0 {
				continue
			}
			parent_depth := i32(-1)
			for j := i - 1; j >= 0; j -= 1 {
				if tree.rows[j].depth < row.depth {
					parent_depth = tree.rows[j].depth
					break
				}
			}
			testing.expectf(
				t,
				parent_depth == row.depth - 1,
				"%s: row %d has the depth %d under the depth %d",
				rel,
				i,
				row.depth,
				parent_depth,
			)
		}
		free_all(context.temp_allocator)
	}
}

@(test)
test_a_deep_chain_of_directories_opens_without_recursion :: proc(t: ^testing.T) {
	// One package in every directory of a chain: the groups nest as deep as the chain is long.
	depth :: 2000
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	dir := strings.builder_make()
	defer strings.builder_destroy(&dir)
	for i in 0 ..< depth {
		if i > 0 {
			strings.write_byte(&dir, '/')
		}
		strings.write_byte(&dir, 'd')
		id := fmt.tprintf("p%04d", i)
		fmt.sbprintfln(
			&text,
			`{{"type":"node","id":"%s","kind":"package","name":"%s","dir":"%s"}}`,
			id,
			id,
			strings.to_string(dir),
		)
	}
	g, ok := read_stream(t, strings.to_string(text), depth, 0)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	tree := tree_make(&g)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	deepest := node_of(t, &g, fmt.tprintf("p%04d", depth - 1))
	row := tree_reveal(&tree, {.Node, deepest})
	// Each level has a group and a package: the group, then its child group, then its package.
	testing.expect(t, row >= 0 && int(row) < len(tree.rows), "the deepest package has a row")
	if row >= 0 {
		testing.expect_value(t, tree.rows[row].index, deepest)
		testing.expect_value(t, tree.rows[row].depth, depth)
	}
	testing.expect_value(t, tree.rebuilds, 2)
}
