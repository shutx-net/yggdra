package view

import "../graph"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Phase 6, cycle 2: the project tree is the view's expansion. Its rows are the visible boxes, an
// open row is an expanded box, and opening or closing a row expands or collapses its box.

// A fixture's graph, the state of its view, and the tree over both. It is on the heap because the
// tree points to the graph and the state.
@(private = "file")
Env :: struct {
	g:    graph.Graph,
	s:    State,
	tree: Tree,
}

@(private = "file")
env_make :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (e: ^Env, ok: bool) {
	g, loaded := load_fixture(t, rel, loc)
	if !loaded {
		return nil, false
	}
	e = new(Env)
	e.g = g
	e.s = make_state(&e.g)
	e.tree = tree_make(&e.g, &e.s)
	return e, true
}

@(private = "file")
env_destroy :: proc(e: ^Env) {
	tree_destroy(&e.tree)
	destroy_state(&e.s)
	graph.destroy(&e.g)
	free(e)
}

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

// The box that a row stands for.
@(private = "file")
box_of_row :: proc(g: ^graph.Graph, row: Row) -> i32 {
	return(
		graph.box_of_group(g, row.index) if row.kind == .Group else graph.box_of_node(g, row.index) \
	)
}

// The row of a group or a node must be where the tree says, and the tree must be the view's.
@(private = "file")
expect_rows_are_the_visible_boxes :: proc(
	t: ^testing.T,
	e: ^Env,
	what: string,
	loc := #caller_location,
) {
	seen := make([]bool, graph.box_count(&e.g), context.temp_allocator)
	for row, i in e.tree.rows {
		box := box_of_row(&e.g, row)
		testing.expectf(
			t,
			!seen[box],
			"%s: the box %d has two rows (one is row %d)",
			what,
			box,
			i,
			loc = loc,
		)
		seen[box] = true
		testing.expectf(
			t,
			box_visible(&e.s, box),
			"%s: row %d is the hidden box %d",
			what,
			i,
			box,
			loc = loc,
		)
		// An open row is an expanded box, and only a row with children can be open.
		testing.expectf(
			t,
			tree_is_open(&e.tree, i) == (row.has_children && e.s.expanded[box]),
			"%s: row %d is open %v but its box is expanded %v",
			what,
			i,
			tree_is_open(&e.tree, i),
			e.s.expanded[box],
			loc = loc,
		)
		testing.expectf(
			t,
			row.has_children == graph.can_expand(&e.g, box),
			"%s: row %d has children %v, can expand %v",
			what,
			i,
			row.has_children,
			graph.can_expand(&e.g, box),
			loc = loc,
		)
	}
	for visible, box in e.s.shown.visible {
		testing.expectf(
			t,
			visible == seen[box],
			"%s: the box %d is visible %v and has a row %v",
			what,
			box,
			visible,
			seen[box],
			loc = loc,
		)
	}
}

@(test)
test_a_new_tree_starts_with_every_directory_open_and_every_package_closed :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)

	// A group lists its child groups, then its packages; the external group is last.
	expect_rows(
		t,
		&e.tree,
		{"g .+", ".g sub/dir+", "..n app/sub/dir+", ".n app+", "g (external)+", ".n ext+"},
		"the initial rows",
	)
	testing.expect_value(
		t,
		len(e.tree.rows),
		len(e.g.groups) + e.g.counts.module_packages + e.g.counts.external_packages,
	)
	for row in e.tree.rows {
		if row.kind == .Group {
			testing.expect(
				t,
				e.s.expanded[graph.box_of_group(&e.g, row.index)],
				"a directory is open",
			)
		} else {
			testing.expect(
				t,
				!e.s.expanded[graph.box_of_node(&e.g, row.index)],
				"a package is closed",
			)
		}
	}
	testing.expect_value(t, e.tree.rebuilds, 1)
	testing.expect_value(t, e.tree.seen, Selection{.None, -1})
	expect_rows_are_the_visible_boxes(t, e, "the start")
}

@(test)
test_opening_a_package_and_a_type_adds_their_children_in_order :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	// A package: its declarations, in the graph's order (by ID).
	testing.expect(t, tree_toggle(tree, 3), "the package app has children")
	testing.expect(t, tree_is_open(tree, 3), "the package is open")
	expect_rows(
		t,
		tree,
		{
			"g .+",
			".g sub/dir+",
			"..n app/sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"..n app#Store+",
			"g (external)+",
			".n ext+",
		},
		"the package is open",
	)

	// A type and an interface: their methods.
	testing.expect(t, tree_toggle(tree, 5), "the type has children")
	testing.expect(t, tree_toggle(tree, 7), "the interface has children")
	expect_rows(
		t,
		tree,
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
		},
		"the type and the interface are open",
	)

	// The external package: its declarations follow the same rules.
	testing.expect(t, tree_toggle(tree, 10), "the external package has children")
	expect_rows(
		t,
		tree,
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
		"the external package is open",
	)
	expect_rows_are_the_visible_boxes(t, e, "everything but the nested package opened")
}

@(test)
test_closing_a_row_removes_its_descendants_and_keeps_theirs_open :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	tree_toggle(tree, 3) // app
	tree_toggle(tree, 5) // app#Server
	testing.expect_value(t, len(tree.rows), 10)

	// Closing the root group hides everything below it.
	testing.expect(t, tree_toggle(tree, 0), "the open root group closes")
	testing.expect(t, !tree_is_open(tree, 0), "the root group is closed")
	expect_rows(t, tree, {"g .+", "g (external)+", ".n ext+"}, "the root group is closed")
	expect_rows_are_the_visible_boxes(t, e, "the root group is closed")

	// What was open below stays open: opening the group shows the same rows as before.
	tree_toggle(tree, 0)
	expect_rows(
		t,
		tree,
		{
			"g .+",
			".g sub/dir+",
			"..n app/sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"g (external)+",
			".n ext+",
		},
		"the root group is open again",
	)
}

@(test)
test_a_tree_toggle_expands_and_collapses_the_box_in_the_view :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)

	app := box_of_id(t, &e.g, "app")
	run := box_of_id(t, &e.g, "app#Run")
	start := box_of_id(t, &e.g, "app#Server.Start")
	testing.expect(t, !box_visible(&e.s, run), "a declaration has no box at the start")
	version, structure := e.s.version, e.s.structure_version

	// Opening the row of app shows its declarations as boxes, and counts as a change of the view.
	testing.expect(t, tree_toggle(&e.tree, 3), "the row of app opens")
	testing.expect(t, e.s.expanded[app], "the box of app is expanded")
	testing.expect(t, box_visible(&e.s, run), "the declaration has a box")
	testing.expect(t, !box_visible(&e.s, start), "a method of a closed type has none")
	testing.expect(
		t,
		e.s.version > version && e.s.structure_version > structure,
		"the view changed",
	)

	// Closing the row hides them again, and the method too, once its type is open.
	server := box_of_id(t, &e.g, "app#Server")
	testing.expect(t, tree_toggle(&e.tree, 5), "the row of the type opens")
	testing.expect(t, e.s.expanded[server] && box_visible(&e.s, start), "the method has a box")
	testing.expect(t, tree_toggle(&e.tree, 3), "the row of app closes")
	testing.expect(t, !e.s.expanded[app], "the box of app is collapsed")
	testing.expect(
		t,
		!box_visible(&e.s, run) && !box_visible(&e.s, start),
		"nothing below it is shown",
	)
	testing.expect(t, e.s.expanded[server], "the type's own flag is kept")

	// A row that cannot open changes nothing in the view.
	tree_toggle(&e.tree, 3)
	before := e.s.structure_version
	testing.expect(t, !tree_toggle(&e.tree, 4), "app#Run has no children")
	testing.expect_value(t, e.s.structure_version, before)
}

@(test)
test_a_change_of_the_views_expansion_changes_the_rows_after_a_sync :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	testing.expect(t, !tree_sync(tree), "a tree that is up to date builds nothing")
	testing.expect_value(t, tree.rebuilds, 1)

	// The view expands app (a double-click on its box would): the tree still shows its old rows
	// until it is synchronised, and then shows the declarations, as it would after a toggle.
	app := box_of_id(t, &e.g, "app")
	testing.expect(t, toggle_expanded(&e.s, app), "the box of app expands")
	testing.expect_value(t, len(tree.rows), 6)
	testing.expect(t, tree_sync(tree), "the tree follows the view")
	expect_rows(
		t,
		tree,
		{
			"g .+",
			".g sub/dir+",
			"..n app/sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"..n app#Store+",
			"g (external)+",
			".n ext+",
		},
		"app expanded in the view",
	)
	testing.expect_value(t, tree.rebuilds, 2)
	testing.expect(t, tree_is_open(tree, 3), "the row of app is open")
	testing.expect(t, !tree_sync(tree), "a second sync builds nothing")
	testing.expect_value(t, tree.rebuilds, 2)

	// Collapsing a directory in the view hides its rows too.
	testing.expect(
		t,
		toggle_expanded(&e.s, box_of_path(t, &e.g, ".")),
		"the root directory collapses",
	)
	testing.expect(t, tree_sync(tree), "the tree follows again")
	expect_rows(
		t,
		tree,
		{"g .+", "g (external)+", ".n ext+"},
		"the root directory collapsed in the view",
	)
	expect_rows_are_the_visible_boxes(t, e, "after the view collapsed the root")

	// A change that moves no box (the hops, the edge mode, a selection) builds nothing.
	rebuilds := tree.rebuilds
	set_hops(&e.s, 3)
	set_edge_mode(&e.s, .All)
	select_node(&e.s, node_of(t, &e.g, "ext"))
	testing.expect(
		t,
		!tree_sync(tree),
		"the rows do not depend on the hops, the mode, or the selection",
	)
	testing.expect_value(t, tree.rebuilds, rebuilds)
}

@(test)
test_a_row_without_children_does_not_toggle_and_a_bad_row_is_refused :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	tree_toggle(tree, 3)
	before, structure := tree.rebuilds, e.s.structure_version
	// app#Run is a function: it has no children.
	testing.expect(t, !tree_toggle(tree, 4), "a function has no children to show")
	testing.expect(t, !tree_is_open(tree, 4), "a function is never open")
	for bad in ([?]int{-1, len(tree.rows), len(tree.rows) + 10, max(int), min(int)}) {
		testing.expect(t, !tree_toggle(tree, bad), "a row that does not exist does not toggle")
		testing.expect(t, !tree_is_open(tree, bad), "a row that does not exist is not open")
	}
	testing.expect_value(t, tree.rebuilds, before)
	testing.expect_value(t, e.s.structure_version, structure)
}

@(test)
test_the_rows_are_rebuilt_only_when_the_expansion_changes :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	testing.expect_value(t, tree.rebuilds, 1)
	tree_toggle(tree, 0)
	testing.expect_value(t, tree.rebuilds, 2)
	tree_toggle(tree, 0)
	testing.expect_value(t, tree.rebuilds, 3)
	// Reading the rows, and asking for a row that is visible already, build nothing.
	for _ in 0 ..< 5 {
		_ = tree_row_of(tree, .Group, 0)
		_ = tree_is_open(tree, 0)
		_ = tree_sync(tree)
	}
	testing.expect_value(t, tree.rebuilds, 3)
}

@(test)
test_reveal_opens_the_ancestors_and_returns_the_row_of_the_selection :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	g := &e.g

	// A method: its type, its package, and its groups open; the method's own row is visible.
	start := node_of(t, g, "app#Server.Start")
	row := tree_reveal(&e.tree, {.Node, start})
	expect_rows(
		t,
		&e.tree,
		{
			"g .+",
			".g sub/dir+",
			"..n app/sub/dir+",
			".n app+",
			"..n app#Run",
			"..n app#Server+",
			"...n app#Server.Start",
			"..n app#Store+",
			"g (external)+",
			".n ext+",
		},
		"the rows after revealing a method",
	)
	testing.expect_value(t, row, 6)
	if row >= 0 && int(row) < len(e.tree.rows) {
		testing.expect_value(t, e.tree.rows[row].index, start)
	}
	// The view says the same: the method has a box, and so do the type and the package that hold it.
	testing.expect(t, box_visible(&e.s, graph.box_of_node(g, start)), "the method has a box")
	testing.expect(t, e.s.expanded[box_of_id(t, g, "app")], "the package is expanded")
	testing.expect(t, e.s.expanded[box_of_id(t, g, "app#Server")], "the type is expanded")
	testing.expect(t, !e.s.expanded[box_of_id(t, g, "app#Store")], "the other type is not")
	testing.expect_value(t, e.tree.rebuilds, 2) // the one rebuild opened two rows

	// Revealing what is visible changes nothing and builds nothing.
	testing.expect_value(t, tree_reveal(&e.tree, {.Node, start}), 6)
	testing.expect_value(t, e.tree.rebuilds, 2)

	// The selection's own row is not opened: a package, a type, and a group are shown as they are.
	app := node_of(t, g, "app")
	testing.expect_value(t, tree_reveal(&e.tree, {.Node, app}), 3)
	server := node_of(t, g, "app#Server")
	testing.expect_value(t, tree_reveal(&e.tree, {.Node, server}), 5)
	testing.expect(t, e.s.expanded[box_of_id(t, g, "app#Server")], "it was open already")

	// A node in a closed directory: the directory opens, and the package does not.
	tree_toggle(&e.tree, 0)
	expect_rows(t, &e.tree, {"g .+", "g (external)+", ".n ext+"}, "the root directory is closed")
	dir := node_of(t, g, "app/sub/dir")
	row = tree_reveal(&e.tree, {.Node, dir})
	testing.expect(t, row >= 0, "the package in the nested directory has a row")
	testing.expect(
		t,
		!e.s.expanded[box_of_id(t, g, "app/sub/dir")],
		"the package itself stays closed",
	)
	testing.expect(t, e.s.expanded[box_of_path(t, g, ".")], "the root directory is open again")

	// A group: the groups above it open, itself not.
	nested := group_of_path(t, g, "sub/dir")
	tree_toggle(&e.tree, int(tree_row_of(&e.tree, .Group, nested)))
	testing.expect(
		t,
		!e.s.expanded[graph.box_of_group(g, nested)],
		"the nested directory is closed",
	)
	tree_toggle(&e.tree, 0)
	testing.expect(t, !e.s.expanded[box_of_path(t, g, ".")], "the root directory is closed")
	row = tree_reveal(&e.tree, {.Group, nested})
	testing.expect_value(t, e.tree.rows[row].index, nested)
	testing.expect(
		t,
		!e.s.expanded[graph.box_of_group(g, nested)],
		"the nested directory itself stays closed",
	)

	// The external group's declarations.
	method := node_of(t, g, "ext#Client.Do")
	row = tree_reveal(&e.tree, {.Node, method})
	if testing.expect(t, row >= 0, "the external method has a row") {
		testing.expect_value(t, e.tree.rows[row].index, method)
		testing.expect_value(t, e.tree.rows[row].depth, 3)
	}
	expect_rows_are_the_visible_boxes(t, e, "after the reveals")

	// Nothing selected, and a selection that the graph lacks: no row, and nothing opens.
	before := e.s.structure_version
	rebuilds := e.tree.rebuilds
	testing.expect_value(t, tree_reveal(&e.tree, {.None, -1}), -1)
	testing.expect_value(t, tree_reveal(&e.tree, {.Node, -1}), -1)
	testing.expect_value(t, tree_reveal(&e.tree, {.Node, i32(len(g.snap.nodes))}), -1)
	testing.expect_value(t, tree_reveal(&e.tree, {.Group, -1}), -1)
	testing.expect_value(t, tree_reveal(&e.tree, {.Group, i32(len(g.groups))}), -1)
	testing.expect_value(t, e.s.structure_version, before)
	testing.expect_value(t, e.tree.rebuilds, rebuilds)
}

@(test)
test_a_revealed_declaration_opens_its_package_and_type_rows_and_gets_a_box :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	g := &e.g

	// A function of a package: the package opens, and no type does.
	run := node_of(t, g, "app#Run")
	testing.expect(t, !box_visible(&e.s, graph.box_of_node(g, run)), "it has no box before")
	row := tree_reveal(&e.tree, {.Node, run})
	testing.expect(t, row >= 0, "its row is visible")
	testing.expect(t, box_visible(&e.s, graph.box_of_node(g, run)), "it has a box after")
	testing.expect(
		t,
		tree_is_open(&e.tree, int(tree_row_of(&e.tree, .Node, node_of(t, g, "app")))),
		"the package row is open",
	)
	server := tree_row_of(&e.tree, .Node, node_of(t, g, "app#Server"))
	testing.expect(
		t,
		server >= 0 && !tree_is_open(&e.tree, int(server)),
		"a type next to it stays closed",
	)

	// A method of a type of an external package: the package and the type open.
	do_method := node_of(t, g, "ext#Client.Do")
	row = tree_reveal(&e.tree, {.Node, do_method})
	testing.expect(t, row >= 0, "its row is visible")
	testing.expect(t, box_visible(&e.s, graph.box_of_node(g, do_method)), "it has a box")
	client := tree_row_of(&e.tree, .Node, node_of(t, g, "ext#Client"))
	testing.expect(t, client >= 0 && tree_is_open(&e.tree, int(client)), "the type row is open")
	expect_rows_are_the_visible_boxes(t, e, "after both reveals")
}

@(test)
test_follow_reveals_a_new_selection_once :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	// Nothing selected, and nothing seen: nothing to scroll to.
	testing.expect_value(t, tree_follow(tree, {.None, -1}), -1)
	testing.expect_value(t, tree.rebuilds, 1)

	start := Selection{.Node, node_of(t, &e.g, "app#Server.Start")}
	testing.expect_value(t, tree_follow(tree, start), 6)
	testing.expect_value(t, tree.seen, start)
	// The same selection again: the tree stays where the user left it, even after a row closed.
	tree_toggle(tree, 0)
	testing.expect_value(t, tree_follow(tree, start), -1)
	testing.expect_value(t, len(tree.rows), 3)

	// A selection that the tree's user made: set as seen first, so that the tree does not move.
	tree.seen = {.Node, node_of(t, &e.g, "app/sub/dir")}
	testing.expect_value(t, tree_follow(tree, tree.seen), -1)

	// A new selection is revealed, and clearing the selection is a change that scrolls nowhere.
	testing.expect_value(t, tree_follow(tree, {.Group, 1}), 1)
	testing.expect_value(t, tree_follow(tree, {.None, -1}), -1)
	testing.expect_value(t, tree.seen, Selection{.None, -1})
}

@(test)
test_follow_builds_the_rows_that_a_change_in_the_view_made_stale :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	// The view collapsed the root directory (a double-click on it, say). The panel calls tree_follow
	// each frame, and a selection that the view made is found at its row, if it has one.
	toggle_expanded(&e.s, box_of_path(t, &e.g, "."))
	select_group(&e.s, 0)
	testing.expect_value(t, tree_follow(tree, e.s.selection), 0)
	expect_rows(t, tree, {"g .+", "g (external)+", ".n ext+"}, "the rows follow the view")
	expect_rows_are_the_visible_boxes(t, e, "after the view collapsed the root")
}

@(test)
test_the_row_of_a_group_or_a_node_is_found_only_when_it_is_visible :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	tree := &e.tree

	testing.expect_value(t, tree_row_of(tree, .Group, 0), 0)
	testing.expect_value(t, tree_row_of(tree, .Group, e.g.roots[1]), 4)
	testing.expect_value(t, tree_row_of(tree, .Group, 1), 1)
	app := node_of(t, &e.g, "app")
	testing.expect_value(t, tree_row_of(tree, .Node, app), 3)
	// A group and a node with the same number are different rows: the node app is the first node
	// and the root directory is the first group.
	testing.expect_value(t, app, 0)
	testing.expect_value(t, tree_row_of(tree, .Group, app), 0)
	// A declaration has a row only when its package is open.
	run := node_of(t, &e.g, "app#Run")
	testing.expect_value(t, tree_row_of(tree, .Node, run), -1)
	tree_toggle(tree, 3)
	testing.expect_value(t, tree_row_of(tree, .Node, run), 4)
	tree_toggle(tree, 0)
	testing.expect_value(t, tree_row_of(tree, .Node, app), -1)
	testing.expect_value(t, tree_row_of(tree, .Node, run), -1)
}

@(test)
test_a_row_says_a_groups_label_or_a_nodes_name :: proc(t: ^testing.T) {
	e, ok := env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer env_destroy(e)
	defer free_all(context.temp_allocator)
	g := &e.g

	testing.expect_value(t, row_text(g, Row{.Group, 0, 0, true}), ".")
	testing.expect_value(t, row_text(g, Row{.Group, g.roots[1], 0, true}), "external")
	testing.expect_value(t, row_text(g, Row{.Group, 1, 1, true}), "sub/dir")
	testing.expect_value(t, row_text(g, Row{.Node, node_of(t, g, "app"), 1, true}), "app")
	// The names are not interpreted: a method is shown by its own name, a type by its name.
	testing.expect_value(
		t,
		row_text(g, Row{.Node, node_of(t, g, "app#Server.Start"), 3, false}),
		"Start",
	)
	testing.expect_value(
		t,
		row_text(g, Row{.Node, node_of(t, g, "app/sub/dir#Nihongo"), 2, false}),
		"日本語",
	)
}

@(test)
test_every_node_has_one_row_when_everything_is_open :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		e, ok := env_make(t, rel)
		if !ok {
			continue
		}
		defer env_destroy(e)
		tree := &e.tree
		g := &e.g

		// Open every row, one after the other, until none is closed.
		for opened := true; opened; {
			opened = false
			for row, i in tree.rows {
				if row.has_children && !tree_is_open(tree, i) {
					tree_toggle(tree, i)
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
		// Open everywhere, every box of the view is visible, and every one has its row.
		for visible, box in e.s.shown.visible {
			testing.expectf(t, visible, "%s: the box %d is hidden with every row open", rel, box)
		}
		expect_rows_are_the_visible_boxes(t, e, rel)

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
test_the_rows_are_the_visible_boxes_after_any_run_of_toggles_and_reveals :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		e, ok := env_make(t, rel)
		if !ok {
			continue
		}
		defer env_destroy(e)
		expect_rows_are_the_visible_boxes(t, e, fmt.tprintf("%s, at the start", rel))

		// A fixed pseudo-random run of row toggles, reveals of nodes and groups, and changes of the
		// expansion made in the view itself, which the tree learns of by a sync.
		seed := u64(17)
		next :: proc(seed: ^u64, bound: int) -> int {
			seed^ = seed^ * 6364136223846793005 + 1442695040888963407
			return int((seed^ >> 33) % u64(bound))
		}
		for step in 0 ..< 120 {
			what := fmt.tprintf("%s, step %d", rel, step)
			switch next(&seed, 4) {
			case 0:
				tree_toggle(&e.tree, next(&seed, len(e.tree.rows)))
			case 1:
				tree_reveal(&e.tree, {.Node, i32(next(&seed, len(e.g.snap.nodes)))})
			case 2:
				tree_reveal(&e.tree, {.Group, i32(next(&seed, len(e.g.groups)))})
			case 3:
				toggle_expanded(&e.s, i32(next(&seed, graph.box_count(&e.g))))
				tree_sync(&e.tree)
			}
			expect_rows_are_the_visible_boxes(t, e, what)
			free_all(context.temp_allocator)
		}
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
	s := make_state(&g)
	defer destroy_state(&s)
	tree := tree_make(&g, &s)
	defer tree_destroy(&tree)
	defer free_all(context.temp_allocator)

	// Every directory is open at the start, so the chain is all there: a group and a package at
	// each level, the group first and then the package below it.
	testing.expect_value(t, len(tree.rows), 2 * depth)
	deepest := node_of(t, &g, fmt.tprintf("p%04d", depth - 1))
	row := tree_reveal(&tree, {.Node, deepest})
	testing.expect(t, row >= 0 && int(row) < len(tree.rows), "the deepest package has a row")
	if row >= 0 {
		testing.expect_value(t, tree.rows[row].index, deepest)
		testing.expect_value(t, tree.rows[row].depth, depth)
	}
	testing.expect_value(t, tree.rebuilds, 1)

	// Collapsing the top directory hides the whole chain in one rebuild.
	testing.expect(t, tree_toggle(&tree, 0), "the top directory closes")
	testing.expect_value(t, len(tree.rows), 1)
	testing.expect_value(t, tree.rebuilds, 2)
}
