package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Odin compiles a package's _test.odin files into the package itself, so
// everything here that is not a test is private to the file, and importers do
// not see it. The helpers that every test file of the package uses are in
// testkit_test.odin.

@(private = "file")
expect_role :: proc(t: ^testing.T, s: ^State, id: string, want: Role, loc := #caller_location) {
	node, found := graph.find_node(s.g, id)
	if !testing.expectf(t, found, "the graph has no node %q", id, loc = loc) {
		return
	}
	testing.expectf(
		t,
		s.node_role[node] == want,
		"the role of %s is %v, want %v",
		id,
		s.node_role[node],
		want,
		loc = loc,
	)
}

// The module package that most module packages import (the lowest node on a
// tie, which is the first by ID), or -1.
@(private = "file")
most_imported :: proc(g: ^graph.Graph) -> i32 {
	best, best_count := i32(-1), -1
	for node, i in g.snap.nodes {
		if node.kind != .Package || node.external {
			continue
		}
		count := 0
		for importer in g.imports_in[i] {
			if !g.snap.nodes[importer].external {
				count += 1
			}
		}
		if count > best_count {
			best, best_count = i32(i), count
		}
	}
	return best
}

// What the rules say a package's role is when `selected` is a selected package,
// computed from the graph's import lists and not from the view. An external
// package is a neighbour only when the edge mode shows it. A package that
// imports the selection and is imported by it is In. The selection itself is
// Selected, even when it imports itself.
@(private = "file")
oracle_package_role :: proc(g: ^graph.Graph, selected: i32, mode: Edge_Mode, node: i32) -> Role {
	if node == selected {
		return .Selected
	}
	if mode == .Module && g.snap.nodes[node].external {
		return .None
	}
	if slice.contains(g.imports_in[selected], node) {
		return .In
	}
	if slice.contains(g.imports_out[selected], node) {
		return .Out
	}
	return .None
}

// Checks every node's role and every group's role against the oracle, for a
// selected package (or, with `declaration` >= 0, a selected declaration of it).
@(private = "file")
check_package_selection :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	s: ^State,
	selected: i32,
	declaration: i32,
	mode: Edge_Mode,
	what: string,
	loc := #caller_location,
) {
	for node, i in g.snap.nodes {
		want := Role.None
		switch {
		case declaration >= 0 && i32(i) == declaration:
			want = .Selected
		case declaration >= 0 && i32(i) == selected:
			want = .Home
		case node.kind == .Package:
			want = oracle_package_role(g, selected, mode, i32(i))
		}
		testing.expectf(
			t,
			s.node_role[i] == want,
			"%s, %v: the role of %s is %v, want %v",
			what,
			mode,
			node.id,
			s.node_role[i],
			want,
			loc = loc,
		)
	}
	for role, i in s.group_role {
		testing.expectf(
			t,
			role == .None,
			"%s, %v: the role of group %q is %v, want None",
			what,
			mode,
			g.groups[i].path,
			role,
			loc = loc,
		)
	}
	testing.expectf(
		t,
		s.home == selected,
		"%s: the home is %d, want %d",
		what,
		s.home,
		selected,
		loc = loc,
	)
}

@(test)
test_selecting_a_package_marks_what_it_imports_and_what_imports_it :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for mode in Edge_Mode {
			s := make_state(&g)
			defer destroy_state(&s)
			set_edge_mode(&s, mode)
			for node, i in g.snap.nodes {
				if node.kind != .Package {
					continue
				}
				select_node(&s, i32(i))
				testing.expect_value(t, s.selection, Selection{.Node, i32(i)})
				check_package_selection(t, &g, &s, i32(i), -1, mode, node.id)
			}
		}
	}
}

@(test)
test_the_most_imported_package_of_basic_has_the_expected_roles :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)

	app := most_imported(&g)
	testing.expect_value(t, g.snap.nodes[app].id, "go:example.com/basic")
	select_node(&s, app)

	// The edge mode Module hides the external packages.
	expect_role(t, &s, "go:example.com/basic", .Selected)
	expect_role(t, &s, "go:example.com/basic/cmd/tool", .In)
	expect_role(t, &s, "go:example.com/basic/internal/util", .Out)
	expect_role(t, &s, "go:example.com/basic/shapes", .Out)
	for external in ([?]string{"go:embed", "go:example.com/dep", "go:fmt", "go:strings", "go:unsafe"}) {
		expect_role(t, &s, external, .None)
	}
	// Not an import of the selection: no role, although its importer is one.
	expect_role(t, &s, "go:example.com/dep/sub", .None)
	// The declarations of the package have no role of their own.
	expect_role(t, &s, "go:example.com/basic#Celsius", .None)

	// The edge mode All shows them.
	set_edge_mode(&s, .All)
	for external in ([?]string{"go:embed", "go:example.com/dep", "go:fmt", "go:strings", "go:unsafe"}) {
		expect_role(t, &s, external, .Out)
	}
	expect_role(t, &s, "go:example.com/dep/sub", .None)
	expect_role(t, &s, "go:example.com/basic/internal/util", .Out)
}

@(test)
test_external_neighbours_are_marked_only_when_the_edge_mode_shows_them :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)

	// app imports app/sub/dir and ext; app/sub/dir imports ext, which is external.
	select_node(&s, node_of(t, &g, "app/sub/dir"))
	testing.expect_value(t, s.edge_mode, Edge_Mode.Module)
	expect_role(t, &s, "app/sub/dir", .Selected)
	expect_role(t, &s, "app", .In)
	expect_role(t, &s, "ext", .None)

	// Changing the edge mode changes the roles of the selection that is there.
	set_edge_mode(&s, .All)
	testing.expect_value(t, s.edge_mode, Edge_Mode.All)
	expect_role(t, &s, "ext", .Out)
	expect_role(t, &s, "app", .In)
	set_edge_mode(&s, .Selection)
	testing.expect_value(t, s.edge_mode, Edge_Mode.Selection)
	expect_role(t, &s, "ext", .Out)
	set_edge_mode(&s, .Module)
	expect_role(t, &s, "ext", .None)
	expect_role(t, &s, "app/sub/dir", .Selected)
}

@(test)
test_selecting_a_declaration_makes_its_package_the_home :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		decl_count := 0
		for mode in Edge_Mode {
			s := make_state(&g)
			defer destroy_state(&s)
			set_edge_mode(&s, mode)
			for node, i in g.snap.nodes {
				if node.kind == .Package {
					continue
				}
				decl_count += 1
				// A method's package is that of its type or interface.
				home := g.package_of[i]
				testing.expect(t, home >= 0)
				select_node(&s, i32(i))
				testing.expect_value(t, s.selection, Selection{.Node, i32(i)})
				check_package_selection(t, &g, &s, home, i32(i), mode, node.id)
			}
		}
		testing.expectf(t, decl_count > 0, "%s has no declaration", rel)
	}
}

@(test)
test_selecting_a_declaration_marks_the_imports_of_its_package :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	set_edge_mode(&s, .All)

	// A method of a type of app/sub/dir's importer.
	select_node(&s, node_of(t, &g, "app#Server.Start"))
	expect_role(t, &s, "app#Server.Start", .Selected)
	expect_role(t, &s, "app", .Home)
	expect_role(t, &s, "app/sub/dir", .Out)
	expect_role(t, &s, "ext", .Out)
	// The other declarations of the package have no role, and neither has a node of another package.
	expect_role(t, &s, "app#Run", .None)
	expect_role(t, &s, "app#Server", .None)
	expect_role(t, &s, "app/sub/dir#Load", .None)
	expect_role(t, &s, "ext#Client.Do", .None)
	testing.expect_value(t, s.home, node_of(t, &g, "app"))

	// A function of the package that is imported by app.
	select_node(&s, node_of(t, &g, "app/sub/dir#Load"))
	expect_role(t, &s, "app/sub/dir#Load", .Selected)
	expect_role(t, &s, "app/sub/dir", .Home)
	expect_role(t, &s, "app", .In)
	expect_role(t, &s, "ext", .Out)
	expect_role(t, &s, "app#Server.Start", .None)
	testing.expect_value(t, s.home, node_of(t, &g, "app/sub/dir"))
}

// Every group below `group` (itself included), by the parent links.
@(private = "file")
group_in_subtree :: proc(g: ^graph.Graph, root, group: i32) -> bool {
	for current := group; current >= 0; current = g.groups[current].parent {
		if current == root {
			return true
		}
	}
	return false
}

@(private = "file")
check_group_selection :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	s: ^State,
	group: i32,
	what: string,
	loc := #caller_location,
) {
	for entry, i in g.groups {
		want: Role = .Selected if group_in_subtree(g, group, i32(i)) else .None
		testing.expectf(
			t,
			s.group_role[i] == want,
			"%s: the role of group %q is %v, want %v",
			what,
			entry.path,
			s.group_role[i],
			want,
			loc = loc,
		)
	}
	for node, i in g.snap.nodes {
		want := Role.None
		if node.kind == .Package && group_in_subtree(g, group, g.group_of[i]) {
			want = .Selected
		}
		testing.expectf(
			t,
			s.node_role[i] == want,
			"%s: the role of %s is %v, want %v",
			what,
			node.id,
			s.node_role[i],
			want,
			loc = loc,
		)
	}
	testing.expectf(t, s.home == -1, "%s: the home is %d, want -1", what, s.home, loc = loc)
}

@(test)
test_selecting_a_group_selects_its_packages_and_groups :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for mode in Edge_Mode {
			s := make_state(&g)
			defer destroy_state(&s)
			set_edge_mode(&s, mode)
			for entry, i in g.groups {
				select_group(&s, i32(i))
				testing.expect_value(t, s.selection, Selection{.Group, i32(i)})
				check_group_selection(t, &g, &s, i32(i), entry.path)
			}
		}
	}
}

@(test)
test_selecting_the_root_group_leaves_the_external_packages_alone :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	set_edge_mode(&s, .All)

	root := group_of_path(t, &g, ".")
	select_group(&s, root)
	for module_package in ([?]string{"go:example.com/basic", "go:example.com/basic/cmd/tool", "go:example.com/basic/internal/util", "go:example.com/basic/shapes"}) {
		expect_role(t, &s, module_package, .Selected)
	}
	for external in ([?]string{"go:embed", "go:example.com/dep", "go:fmt", "go:strings", "go:unsafe"}) {
		expect_role(t, &s, external, .None)
	}
	testing.expect_value(t, s.group_role[root], Role.Selected)
	testing.expect_value(t, s.group_role[group_of_path(t, &g, "shapes")], Role.Selected)
	testing.expect_value(t, s.group_role[group_of_path(t, &g, "")], Role.None)

	// A group of one package selects that package alone.
	select_group(&s, group_of_path(t, &g, "shapes"))
	expect_role(t, &s, "go:example.com/basic/shapes", .Selected)
	expect_role(t, &s, "go:example.com/basic", .None)
	testing.expect_value(t, s.group_role[root], Role.None)
}

@(test)
test_clearing_the_selection_resets_everything :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	set_edge_mode(&s, .All)

	nothing_selected :: proc(t: ^testing.T, s: ^State, what: string, loc := #caller_location) {
		testing.expect_value(t, s.selection, Selection{.None, -1}, loc = loc)
		testing.expect_value(t, s.home, -1, loc = loc)
		for role, i in s.node_role {
			testing.expectf(
				t,
				role == .None,
				"%s: node %d has the role %v",
				what,
				i,
				role,
				loc = loc,
			)
		}
		for role, i in s.group_role {
			testing.expectf(
				t,
				role == .None,
				"%s: group %d has the role %v",
				what,
				i,
				role,
				loc = loc,
			)
		}
		for highlighted, i in s.aggregate_highlighted {
			testing.expectf(t, !highlighted, "%s: aggregate %d is highlighted", what, i, loc = loc)
		}
	}
	nothing_selected(t, &s, "at the start")

	select_node(&s, node_of(t, &g, "app"))
	testing.expect(t, s.home >= 0, "a package is selected")
	clear_selection(&s)
	nothing_selected(t, &s, "after a package")
	testing.expect_value(t, s.edge_mode, Edge_Mode.All)

	select_node(&s, node_of(t, &g, "app#Run"))
	clear_selection(&s)
	nothing_selected(t, &s, "after a declaration")

	select_group(&s, group_of_path(t, &g, "."))
	clear_selection(&s)
	nothing_selected(t, &s, "after a group")
}

@(test)
test_a_new_selection_replaces_the_old_one :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	set_edge_mode(&s, .All)

	root := node_of(t, &g, "go:example.com/basic")
	shapes := node_of(t, &g, "go:example.com/basic/shapes")
	select_node(&s, root)
	select_node(&s, shapes)
	// Nothing of the first selection is left: the shapes package imports dep/sub and is imported by root.
	expect_role(t, &s, "go:example.com/basic/shapes", .Selected)
	expect_role(t, &s, "go:example.com/basic", .In)
	expect_role(t, &s, "go:example.com/dep/sub", .Out)
	expect_role(t, &s, "go:example.com/basic/cmd/tool", .None)
	expect_role(t, &s, "go:example.com/basic/internal/util", .None)
	expect_role(t, &s, "go:fmt", .None)

	// A group after a node: the node's roles are gone, and so is the home.
	select_group(&s, group_of_path(t, &g, "cmd/tool"))
	expect_role(t, &s, "go:example.com/basic/cmd/tool", .Selected)
	expect_role(t, &s, "go:example.com/basic/shapes", .None)
	expect_role(t, &s, "go:example.com/basic", .None)
	expect_role(t, &s, "go:example.com/dep/sub", .None)
	testing.expect_value(t, s.home, -1)

	// A node after a group: the group's roles are gone.
	select_node(&s, root)
	for role, i in s.group_role {
		testing.expectf(t, role == .None, "group %q keeps the role %v", g.groups[i].path, role)
	}
	expect_role(t, &s, "go:example.com/basic/cmd/tool", .In)
}

@(test)
test_mutual_and_self_imports_resolve_to_one_role :: proc(t: ^testing.T) {
	lines := `{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}
{"type":"node","id":"b","kind":"package","name":"b","dir":"b"}
{"type":"node","id":"c","kind":"package","name":"c","dir":"c"}
{"type":"node","id":"d","kind":"package","name":"d","dir":"d"}
{"type":"edge","kind":"imports","source":"a","target":"b","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"b","target":"a","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"c","target":"c","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"c","target":"d","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
`
	g, ok := read_stream(t, lines, 4, 4)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)

	// b imports a and a imports b: the roles have one value, and In wins.
	select_node(&s, node_of(t, &g, "a"))
	expect_role(t, &s, "a", .Selected)
	expect_role(t, &s, "b", .In)
	expect_role(t, &s, "c", .None)
	expect_role(t, &s, "d", .None)

	// c imports itself: it stays Selected, and d is imported.
	select_node(&s, node_of(t, &g, "c"))
	expect_role(t, &s, "c", .Selected)
	expect_role(t, &s, "d", .Out)
	expect_role(t, &s, "a", .None)
}

@(test)
test_a_node_or_group_the_graph_lacks_clears_the_selection :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	set_edge_mode(&s, .All)

	root := node_of(t, &g, "go:example.com/basic")
	missing_nodes := [?]i32{-1, i32(len(g.snap.nodes)), i32(len(g.snap.nodes)) + 5, min(i32)}
	for missing in missing_nodes {
		select_node(&s, root)
		testing.expect_value(t, s.selection, Selection{.Node, root})
		select_node(&s, missing)
		testing.expect_value(t, s.selection, Selection{.None, -1})
		expect_role(t, &s, "go:example.com/basic", .None)
		expect_role(t, &s, "go:fmt", .None)
		testing.expect_value(t, s.home, -1)
	}
	missing_groups := [?]i32{-1, i32(len(g.groups)), i32(len(g.groups)) + 5, min(i32)}
	for missing in missing_groups {
		select_group(&s, 0)
		testing.expect_value(t, s.selection, Selection{.Group, 0})
		select_group(&s, missing)
		testing.expect_value(t, s.selection, Selection{.None, -1})
		for role, i in s.group_role {
			testing.expectf(t, role == .None, "group %d keeps the role %v", i, role)
		}
	}
}

// ---------------------------------------------------------------------------
// Cycle 2: the edges that are drawn and the edges that are highlighted.

// The packages of a selection, found by the parent links and the node's
// package, not by the view: the package of a node, the packages below a group,
// none for no selection.
@(private = "file")
oracle_selection_packages :: proc(g: ^graph.Graph, sel: Selection) -> []i32 {
	packages := make([dynamic]i32, context.temp_allocator)
	switch sel.kind {
	case .None:
	case .Node:
		append(&packages, g.package_of[sel.index])
	case .Group:
		for node, i in g.snap.nodes {
			if node.kind == .Package && group_in_subtree(g, sel.index, g.group_of[i]) {
				append(&packages, i32(i))
			}
		}
	}
	return packages[:]
}

// What the rules say about an edge: drawn when it is an imports edge that the
// edge mode shows, highlighted when it is drawn and the home package is one of
// its ends.
@(private = "file")
oracle_edge :: proc(
	g: ^graph.Graph,
	sel: Selection,
	mode: Edge_Mode,
	edge: snapshot.Edge,
) -> (
	drawn, highlighted: bool,
) {
	if edge.kind != .Imports {
		return
	}
	source, target := g.snap.nodes[edge.source], g.snap.nodes[edge.target]
	switch mode {
	case .Module:
		drawn = !source.external && !target.external
	case .All:
		drawn = true
	case .Selection:
		drawn = slice.contains(oracle_selection_packages(g, sel), edge.source)
		drawn ||= slice.contains(oracle_selection_packages(g, sel), edge.target)
	}
	if sel.kind == .Node {
		home := g.package_of[sel.index]
		highlighted = drawn && (edge.source == home || edge.target == home)
	}
	return
}

@(private = "file")
check_edges :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	s: ^State,
	what: string,
	loc := #caller_location,
) {
	if !testing.expectf(
		t,
		len(s.aggregate_drawn) == len(s.aggregates) &&
		len(s.aggregate_highlighted) == len(s.aggregates) &&
		len(s.aggregate_out) == len(s.aggregates),
		"%s: the flags of the aggregates have %d, %d, and %d entries for %d aggregates",
		what,
		len(s.aggregate_drawn),
		len(s.aggregate_highlighted),
		len(s.aggregate_out),
		len(s.aggregates),
		loc = loc,
	) {
		return
	}
	drawn_flags, highlighted_flags := edge_drawn(t, s, loc), edge_highlighted(t, s, loc)
	for edge, e in g.snap.edges {
		drawn, highlighted := oracle_edge(g, s.selection, s.edge_mode, edge)
		testing.expectf(
			t,
			drawn_flags[e] == drawn && highlighted_flags[e] == highlighted,
			"%s, %v: the %v edge %s -> %s is drawn %v and highlighted %v, want %v and %v",
			what,
			s.edge_mode,
			edge.kind,
			g.snap.nodes[edge.source].id,
			g.snap.nodes[edge.target].id if edge.target >= 0 else "(none)",
			drawn_flags[e],
			highlighted_flags[e],
			drawn,
			highlighted,
			loc = loc,
		)
	}
}

// The names "source -> target" of the edges whose flag is set, in edge order.
@(private = "file")
edge_names :: proc(g: ^graph.Graph, flags: []bool) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	for edge, e in g.snap.edges {
		if flags[e] {
			append(
				&names,
				fmt.tprintf(
					"%s -> %s",
					g.snap.nodes[edge.source].id,
					g.snap.nodes[edge.target].id,
				),
			)
		}
	}
	return names[:]
}

@(private = "file")
expect_edge_names :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	flags: []bool,
	want: []string,
	what: string,
	loc := #caller_location,
) {
	got := slice.clone(edge_names(g, flags), context.temp_allocator)
	expected := slice.clone(want, context.temp_allocator)
	slice.sort(got)
	slice.sort(expected)
	testing.expectf(
		t,
		slice.equal(got, expected),
		"%s:\ngot  %v\nwant %v",
		what,
		got,
		expected,
		loc = loc,
	)
}

@(test)
test_a_new_state_draws_the_edges_between_module_packages :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		s := make_state(&g)
		defer destroy_state(&s)
		testing.expect_value(t, s.edge_mode, Edge_Mode.Module)
		check_edges(t, &g, &s, rel)
		drawn := 0
		for flag in edge_drawn(t, &s) {
			drawn += 1 if flag else 0
		}
		testing.expectf(t, drawn > 0, "%s: no edge is drawn at the start", rel)
		for flag in edge_highlighted(t, &s) {
			testing.expectf(t, !flag, "%s: an edge is highlighted without a selection", rel)
		}
	}
}

@(test)
test_the_edge_sets_follow_the_edge_mode_and_the_selection :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for mode in Edge_Mode {
			s := make_state(&g)
			defer destroy_state(&s)
			set_edge_mode(&s, mode)
			check_edges(t, &g, &s, rel)
			for node, i in g.snap.nodes {
				select_node(&s, i32(i))
				check_edges(t, &g, &s, node.id)
			}
			for entry, i in g.groups {
				select_group(&s, i32(i))
				check_edges(t, &g, &s, entry.path)
			}
			clear_selection(&s)
			check_edges(t, &g, &s, "cleared")
			free_all(context.temp_allocator)
		}
	}
}

@(test)
test_the_edges_of_the_selected_package_basic :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	app :: "go:example.com/basic"
	to_util :: app + " -> " + app + "/internal/util"
	to_shapes :: app + " -> " + app + "/shapes"
	tool_to_app :: app + "/cmd/tool -> " + app

	// Module: the three edges between module packages, with no selection and with one.
	expect_edge_names(t, &g, edge_drawn(t, &s), {to_util, to_shapes, tool_to_app}, "module, none")
	expect_edge_names(t, &g, edge_highlighted(t, &s), {}, "module, none, highlighted")
	select_node(&s, node_of(t, &g, app + "/shapes"))
	expect_edge_names(
		t,
		&g,
		edge_drawn(t, &s),
		{to_util, to_shapes, tool_to_app},
		"module, shapes",
	)
	expect_edge_names(t, &g, edge_highlighted(t, &s), {to_shapes}, "module, shapes, highlighted")
	select_node(&s, node_of(t, &g, app))
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{to_util, to_shapes, tool_to_app},
		"module, app, highlighted",
	)

	// All: every imports edge is drawn, and the eight edges of the home package are highlighted.
	set_edge_mode(&s, .All)
	drawn_count := 0
	for flag in edge_drawn(t, &s) {
		drawn_count += 1 if flag else 0
	}
	testing.expect_value(t, drawn_count, 10)
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{
			to_util,
			to_shapes,
			tool_to_app,
			app + " -> go:embed",
			app + " -> go:example.com/dep",
			app + " -> go:fmt",
			app + " -> go:strings",
			app + " -> go:unsafe",
		},
		"all, app, highlighted",
	)
	select_node(&s, node_of(t, &g, app + "/internal/util"))
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{to_util, app + "/internal/util -> go:strings"},
		"all, util, highlighted",
	)
	// A declaration highlights the edges of its package.
	select_node(&s, node_of(t, &g, app + "/internal/util#Upper"))
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{to_util, app + "/internal/util -> go:strings"},
		"all, util#Upper, highlighted",
	)

	// Selection: only the edges of the selection, drawn and highlighted.
	set_edge_mode(&s, .Selection)
	expect_edge_names(
		t,
		&g,
		edge_drawn(t, &s),
		{to_util, app + "/internal/util -> go:strings"},
		"selection, util#Upper, drawn",
	)
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{to_util, app + "/internal/util -> go:strings"},
		"selection, util#Upper, highlighted",
	)
	clear_selection(&s)
	expect_edge_names(t, &g, edge_drawn(t, &s), {}, "selection, none, drawn")
	expect_edge_names(t, &g, edge_highlighted(t, &s), {}, "selection, none, highlighted")
	set_edge_mode(&s, .Module)
	expect_edge_names(t, &g, edge_drawn(t, &s), {to_util, to_shapes, tool_to_app}, "module again")
}

@(test)
test_a_selected_group_draws_the_edges_that_touch_its_packages :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_mode(&s, .Selection)

	app :: "go:example.com/basic"
	select_group(&s, group_of_path(t, &g, "shapes"))
	expect_edge_names(
		t,
		&g,
		edge_drawn(t, &s),
		{app + " -> " + app + "/shapes", app + "/shapes -> go:example.com/dep/sub"},
		"selection, group shapes, drawn",
	)
	// A group has no home package, so nothing is highlighted.
	expect_edge_names(t, &g, edge_highlighted(t, &s), {}, "selection, group shapes, highlighted")

	// The external group's packages are the selection: their importers' edges are drawn.
	select_group(&s, group_of_path(t, &g, ""))
	drawn_count := 0
	for flag in edge_drawn(t, &s) {
		drawn_count += 1 if flag else 0
	}
	// Every imports edge of basic ends in an external package except three.
	testing.expect_value(t, drawn_count, 7)
}

// ---------------------------------------------------------------------------
// Cycle 3: what the camera frames, and clicks.

@(private = "file")
free_targets :: proc(nodes, groups: []i32) {
	delete(nodes)
	delete(groups)
}

// The package that frame_targets returns for a selected package: the package
// and the neighbours that the oracle gives a role, sorted.
@(private = "file")
oracle_frame_nodes :: proc(g: ^graph.Graph, selected: i32, mode: Edge_Mode) -> []i32 {
	nodes := make([dynamic]i32, context.temp_allocator)
	for node, i in g.snap.nodes {
		if node.kind == .Package && oracle_package_role(g, selected, mode, i32(i)) != .None {
			append(&nodes, i32(i))
		}
	}
	return nodes[:]
}

@(private = "file")
expect_ids :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	got: []i32,
	want: []string,
	what: string,
	loc := #caller_location,
) {
	wanted := make([dynamic]i32, context.temp_allocator)
	for id in want {
		append(&wanted, node_of(t, g, id, loc))
	}
	slice.sort(wanted[:])
	testing.expectf(
		t,
		slice.equal(got, wanted[:]),
		"%s: frame_targets gives the nodes %v, want %v",
		what,
		got,
		wanted[:],
		loc = loc,
	)
}

@(test)
test_a_selected_package_is_framed_with_its_highlighted_neighbours :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	app :: "go:example.com/basic"
	select_node(&s, node_of(t, &g, app))
	nodes, groups := frame_targets(&s)
	expect_ids(
		t,
		&g,
		nodes,
		{app, app + "/cmd/tool", app + "/internal/util", app + "/shapes"},
		"module",
	)
	testing.expect_value(t, len(groups), 0)
	free_targets(nodes, groups)

	// The external packages that the package imports are neighbours when the edge mode shows them.
	set_edge_mode(&s, .All)
	nodes, groups = frame_targets(&s)
	expect_ids(
		t,
		&g,
		nodes,
		{
			app,
			app + "/cmd/tool",
			app + "/internal/util",
			app + "/shapes",
			"go:embed",
			"go:example.com/dep",
			"go:fmt",
			"go:strings",
			"go:unsafe",
		},
		"all",
	)
	free_targets(nodes, groups)

	// A leaf of the import graph: itself and its importer.
	select_node(&s, node_of(t, &g, app + "/cmd/tool"))
	nodes, groups = frame_targets(&s)
	expect_ids(t, &g, nodes, {app + "/cmd/tool", app}, "tool")
	free_targets(nodes, groups)
}

@(test)
test_every_package_is_framed_as_the_oracle_says :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for mode in Edge_Mode {
			s := make_state(&g)
			defer destroy_state(&s)
			set_edge_mode(&s, mode)
			for node, i in g.snap.nodes {
				if node.kind != .Package {
					continue
				}
				select_node(&s, i32(i))
				nodes, groups := frame_targets(&s)
				want := oracle_frame_nodes(&g, i32(i), mode)
				testing.expectf(
					t,
					slice.equal(nodes, want),
					"%s, %v: the nodes are %v, want %v",
					node.id,
					mode,
					nodes,
					want,
				)
				testing.expectf(t, len(groups) == 0, "%s: the groups are %v", node.id, groups)
				free_targets(nodes, groups)
			}
			free_all(context.temp_allocator)
		}
	}
}

@(test)
test_a_selected_declaration_is_framed_as_its_package :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	for mode in Edge_Mode {
		set_edge_mode(&s, mode)
		for entry in ([?][2]string{{"app#Run", "app"}, {"app#Server", "app"}, {"app#Server.Start", "app"}, {"app#Store.Get", "app"}, {"app/sub/dir#Load", "app/sub/dir"}, {"ext#Client.Do", "ext"}}) {
			id, want := entry[0], entry[1]
			select_node(&s, node_of(t, &g, id))
			nodes, groups := frame_targets(&s)
			expect_ids(t, &g, nodes, {want}, id)
			testing.expectf(t, len(groups) == 0, "%s: the groups are %v", id, groups)
			free_targets(nodes, groups)
		}
	}
}

@(test)
test_a_selected_group_is_framed_alone :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		s := make_state(&g)
		defer destroy_state(&s)
		for entry, i in g.groups {
			select_group(&s, i32(i))
			nodes, groups := frame_targets(&s)
			testing.expectf(t, len(nodes) == 0, "%s: the nodes are %v", entry.path, nodes)
			testing.expectf(
				t,
				len(groups) == 1 && groups[0] == i32(i),
				"%s: the groups are %v, want [%d]",
				entry.path,
				groups,
				i,
			)
			free_targets(nodes, groups)
		}
	}
}

@(test)
test_without_a_selection_the_root_groups_are_framed :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		s := make_state(&g)
		defer destroy_state(&s)
		testing.expectf(t, len(g.roots) > 0, "%s has no root group", rel)

		nodes, groups := frame_targets(&s)
		testing.expectf(t, len(nodes) == 0, "%s: the nodes are %v", rel, nodes)
		testing.expectf(
			t,
			slice.equal(groups, g.roots),
			"%s: the groups are %v, want the roots %v",
			rel,
			groups,
			g.roots,
		)
		free_targets(nodes, groups)

		// The same after a selection was cleared.
		select_node(&s, 0)
		clear_selection(&s)
		nodes, groups = frame_targets(&s)
		testing.expectf(t, len(nodes) == 0, "%s: the nodes are %v", rel, nodes)
		testing.expectf(t, slice.equal(groups, g.roots), "%s: the groups are %v", rel, groups)
		free_targets(nodes, groups)
	}
}

@(test)
test_an_empty_graph_has_nothing_to_frame :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/minimal.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	nodes, groups := frame_targets(&s)
	testing.expectf(t, len(nodes) == 0 && len(groups) == 0, "got %v and %v", nodes, groups)
	free_targets(nodes, groups)
	// Nothing can be selected in it.
	select_node(&s, 0)
	select_group(&s, 0)
	testing.expect_value(t, s.selection, Selection{.None, -1})
}

@(test)
test_a_neighbour_that_is_imported_and_importing_is_framed_once :: proc(t: ^testing.T) {
	lines := `{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}
{"type":"node","id":"b","kind":"package","name":"b","dir":"b"}
{"type":"node","id":"c","kind":"package","name":"c","dir":"c"}
{"type":"edge","kind":"imports","source":"a","target":"b","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"a","target":"a","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"b","target":"a","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"c","target":"a","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
`
	g, ok := read_stream(t, lines, 3, 4)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	select_node(&s, node_of(t, &g, "a"))
	nodes, groups := frame_targets(&s)
	expect_ids(t, &g, nodes, {"a", "b", "c"}, "a, b, and c once each")
	free_targets(nodes, groups)
}

@(test)
test_a_press_and_a_release_within_four_pixels_are_a_click :: proc(t: ^testing.T) {
	Case :: struct {
		release: [2]f32,
		click:   bool,
	}
	press := [2]f32{100, 200}
	cases := [?]Case {
		{{100, 200}, true},
		{{103, 200}, true},
		{{104, 200}, true}, // exactly four pixels
		{{105, 200}, false}, // five pixels
		{{96, 200}, true},
		{{95, 200}, false},
		{{100, 204}, true},
		{{100, 205}, false},
		{{100, 196}, true},
		{{100, 195}, false},
		{{103, 203}, false}, // the distance is 4.24, not four pixels along each axis
		{{102, 202}, true},
		{{300, 400}, false},
	}
	for entry in cases {
		p: Pointer
		testing.expect(t, !pointer_update(&p, true, false, press), "the press is not a click")
		testing.expect(t, p.pressing, "the press is remembered")
		testing.expect(
			t,
			!pointer_update(&p, false, false, entry.release),
			"holding is not a click",
		)
		testing.expectf(
			t,
			pointer_update(&p, false, true, entry.release) == entry.click,
			"press %v, release %v: click should be %v",
			press,
			entry.release,
			entry.click,
		)
		testing.expectf(
			t,
			!p.pressing,
			"press %v, release %v: the press is over",
			press,
			entry.release,
		)
	}
}

@(test)
test_a_release_without_a_press_is_not_a_click :: proc(t: ^testing.T) {
	p: Pointer
	testing.expect(t, !pointer_update(&p, false, true, {10, 10}), "a release alone is not a click")
	testing.expect(t, !pointer_update(&p, false, false, {10, 10}), "nothing is not a click")
	testing.expect(t, !p.pressing)

	// One press gives one click: a second release is not one.
	testing.expect(t, !pointer_update(&p, true, false, {10, 10}))
	testing.expect(t, pointer_update(&p, false, true, {10, 10}), "the first release is a click")
	testing.expect(t, !pointer_update(&p, false, true, {10, 10}), "the second release is not")
}

@(test)
test_a_drag_is_not_a_click_and_the_next_click_still_works :: proc(t: ^testing.T) {
	p: Pointer
	pointer_update(&p, true, false, {0, 0})
	// The pointer moves away in steps and is released far from the press.
	for step in 1 ..= 30 {
		testing.expect(t, !pointer_update(&p, false, false, {f32(step) * 10, 0}))
	}
	testing.expect(t, !pointer_update(&p, false, true, {300, 0}), "a drag is not a click")
	testing.expect(t, !p.pressing)

	pointer_update(&p, true, false, {50, 50})
	testing.expect(t, pointer_update(&p, false, true, {51, 50}), "the next click works")
}

@(test)
test_a_press_and_a_release_in_one_frame_and_a_lost_release :: proc(t: ^testing.T) {
	p: Pointer
	testing.expect(t, pointer_update(&p, true, true, {5, 5}), "a press and a release in one frame")
	testing.expect(t, !p.pressing)

	// A second press without a release replaces the first one.
	pointer_update(&p, true, false, {0, 0})
	pointer_update(&p, true, false, {100, 100})
	testing.expect(t, pointer_update(&p, false, true, {101, 100}), "the later press counts")
}

// ---------------------------------------------------------------------------
// Phase 3, phase 6: a double-click is two clicks close in time and in place.

// One frame of the left button, as the renderer feeds it: pointer_update says whether the release
// was a click, and double_click_update whether that click was the second of a double-click.
@(private = "file")
pointer_frame :: proc(
	p: ^Pointer,
	pressed, released: bool,
	pos: [2]f32,
	dt: f32,
) -> (
	clicked, double: bool,
) {
	clicked = pointer_update(p, pressed, released, pos)
	double = double_click_update(p, clicked, pos, dt)
	return
}

// A click `wait` seconds after the frame before it: one idle frame of `wait` seconds, then the
// press and the release in frames of no time, so that the time between two releases is `wait`.
@(private = "file")
click_after :: proc(p: ^Pointer, pos: [2]f32, wait: f32) -> (clicked, double: bool) {
	pointer_frame(p, false, false, pos, wait)
	pointer_frame(p, true, false, pos, 0)
	return pointer_frame(p, false, true, pos, 0)
}

@(test)
test_two_clicks_close_in_time_and_in_place_are_a_double_click :: proc(t: ^testing.T) {
	p: Pointer
	clicked, double := click_after(&p, {100, 100}, 5)
	testing.expect(t, clicked, "the first click is a click")
	testing.expect(t, !double, "the first click is not a double-click")
	clicked, double = click_after(&p, {100, 100}, 1.0 / 60.0)
	testing.expect(t, clicked, "the second click is a click")
	testing.expect(t, double, "the second click, a frame later, is a double-click")

	// A pointer that moved a pixel or two between the clicks is still the same place.
	q: Pointer
	click_after(&q, {100, 100}, 5)
	_, double = click_after(&q, {102, 101}, 0.1)
	testing.expect(t, double, "two pixels away is a double-click")

	// No click at all is no double-click, however often the frames are fed.
	r: Pointer
	for _ in 0 ..< 10 {
		clicked, double = pointer_frame(&r, false, false, {1, 1}, 1.0 / 60.0)
		testing.expect(t, !clicked && !double, "an idle frame is no click")
	}
}

@(test)
test_the_second_click_must_come_within_the_double_click_time :: proc(t: ^testing.T) {
	testing.expect_value(t, DOUBLE_CLICK_SECONDS, 0.4)
	for entry in ([?]struct {
			wait:   f32,
			double: bool,
		}{{0, true}, {0.1, true}, {0.39, true}, {0.41, false}, {1, false}, {30, false}}) {
		p: Pointer
		click_after(&p, {50, 50}, 5)
		_, double := click_after(&p, {50, 50}, entry.wait)
		testing.expectf(
			t,
			double == entry.double,
			"a second click %v seconds after the first: double-click %v, want %v",
			entry.wait,
			double,
			entry.double,
		)
	}

	// A click that comes too late is the first click of the next pair.
	p: Pointer
	click_after(&p, {50, 50}, 5)
	_, double := click_after(&p, {50, 50}, 2)
	testing.expect(t, !double, "a click after two seconds is single")
	_, double = click_after(&p, {50, 50}, 0.2)
	testing.expect(t, double, "and the click after it is its pair")
}

@(test)
test_the_time_is_the_sum_of_the_delta_times_of_the_frames_between_the_clicks :: proc(
	t: ^testing.T,
) {
	// 20 frames of 1/60 s are a third of a second: within the time.
	p: Pointer
	click_after(&p, {10, 10}, 5)
	for _ in 0 ..< 20 {
		pointer_frame(&p, false, false, {10, 10}, 1.0 / 60.0)
	}
	_, double := click_after(&p, {10, 10}, 0)
	testing.expect(t, double, "20 frames of 1/60 s are within 0.4 s")

	// 30 frames are half a second: beyond it.
	q: Pointer
	click_after(&q, {10, 10}, 5)
	for _ in 0 ..< 30 {
		pointer_frame(&q, false, false, {10, 10}, 1.0 / 60.0)
	}
	_, double = click_after(&q, {10, 10}, 0)
	testing.expect(t, !double, "30 frames of 1/60 s are beyond 0.4 s")

	// A long session does not lose the time: the clock is not a single-precision sum.
	r: Pointer
	for _ in 0 ..< 600_000 {
		double_click_update(&r, false, {0, 0}, 1.0 / 60.0)
	}
	click_after(&r, {10, 10}, 0)
	_, double = click_after(&r, {10, 10}, 0.1)
	testing.expect(t, double, "a double-click after 10,000 seconds of frames")
	_, double = click_after(&r, {10, 10}, 0.5)
	testing.expect(t, !double, "and a slow one after them is not")
}

@(test)
test_the_second_click_must_be_within_the_slop_of_the_first :: proc(t: ^testing.T) {
	for entry in ([?]struct {
			at:     [2]f32,
			double: bool,
		}{{{100, 100}, true}, {{104, 100}, true}, {{100, 96}, true}, {{105, 100}, false}, {{100, 95}, false}, {{103, 103}, false}, {{300, 300}, false}}) {
		p: Pointer
		click_after(&p, {100, 100}, 5)
		_, double := click_after(&p, entry.at, 0.1)
		testing.expectf(
			t,
			double == entry.double,
			"a second click at %v after one at (100, 100): double-click %v, want %v",
			entry.at,
			double,
			entry.double,
		)
	}
	// The place that counts is the first click's: a click that is too far away starts a new pair.
	p: Pointer
	click_after(&p, {100, 100}, 5)
	_, double := click_after(&p, {200, 100}, 0.1)
	testing.expect(t, !double, "a click 100 pixels away is single")
	_, double = click_after(&p, {200, 100}, 0.1)
	testing.expect(t, double, "and the one next to it is its pair")
}

@(test)
test_a_drag_between_two_clicks_makes_them_two_single_clicks :: proc(t: ^testing.T) {
	p: Pointer
	click_after(&p, {100, 100}, 5)
	// A press, a move of 60 pixels, and a release there: a drag, within the time.
	pointer_frame(&p, true, false, {100, 100}, 0.01)
	pointer_frame(&p, false, false, {130, 100}, 0.01)
	clicked, double := pointer_frame(&p, false, true, {160, 100}, 0.01)
	testing.expect(t, !clicked, "the drag is no click")
	testing.expect(t, !double, "and no double-click")
	_, double = click_after(&p, {100, 100}, 0.05)
	testing.expect(t, !double, "the click after the drag is single, though it is near the first")
	_, double = click_after(&p, {100, 100}, 0.05)
	testing.expect(t, double, "and the next one is its pair")
}

@(test)
test_a_third_click_starts_a_new_pair :: proc(t: ^testing.T) {
	p: Pointer
	_, double := click_after(&p, {20, 20}, 5)
	testing.expect(t, !double, "click 1")
	_, double = click_after(&p, {20, 20}, 0.1)
	testing.expect(t, double, "click 2 is the double-click")
	_, double = click_after(&p, {20, 20}, 0.1)
	testing.expect(t, !double, "click 3 is single: a triple-click is not two double-clicks")
	_, double = click_after(&p, {20, 20}, 0.1)
	testing.expect(t, double, "click 4 is the double-click of the pair that click 3 began")
}

// ---------------------------------------------------------------------------
// Phase 6, cycle 1: the roles and the highlighted edges within n hops.

// How far a walk of `hops` imports edges from `home` reaches, from graph.neighborhood: the
// distance of each node going out (what the home imports) and going in (what imports it), -1
// where the walk does not reach, and 0 at the home itself.
@(private = "file")
Walk :: struct {
	out_dist: []i32,
	in_dist:  []i32,
}

@(private = "file")
oracle_walk :: proc(g: ^graph.Graph, home: i32, hops: int) -> Walk {
	n := len(g.snap.nodes)
	w := Walk {
		out_dist = make([]i32, n, context.temp_allocator),
		in_dist  = make([]i32, n, context.temp_allocator),
	}
	for i in 0 ..< n {
		w.out_dist[i], w.in_dist[i] = -1, -1
	}
	w.out_dist[home], w.in_dist[home] = 0, 0
	for reached in graph.neighborhood(g, home, .Out, hops, {.Imports}, context.temp_allocator) {
		w.out_dist[reached.node] = reached.distance
	}
	for reached in graph.neighborhood(g, home, .In, hops, {.Imports}, context.temp_allocator) {
		w.in_dist[reached.node] = reached.distance
	}
	return w
}

// The role of a package when `home` is selected: In when the walk in reaches it, else Out when the
// walk out does, and an external package only in an edge mode that shows it.
@(private = "file")
oracle_hops_role :: proc(g: ^graph.Graph, w: Walk, home: i32, mode: Edge_Mode, node: i32) -> Role {
	switch {
	case node == home:
		return .Selected
	case mode == .Module && g.snap.nodes[node].external:
		return .None
	case w.in_dist[node] >= 0:
		return .In
	case w.out_dist[node] >= 0:
		return .Out
	}
	return .None
}

// What the rules say about an imports edge: drawn by the edge mode, highlighted when it is drawn
// and the walk out takes it (it starts less than `hops` edges from the home going out) or the walk
// in takes it (it ends less than `hops` edges from the home going in), and on the Out side when
// the walk out takes it, unless the walk in takes it too and it does not start at the home.
@(private = "file")
oracle_hops_edge :: proc(
	g: ^graph.Graph,
	w: Walk,
	home: i32,
	hops: int,
	mode: Edge_Mode,
	edge: snapshot.Edge,
) -> (
	drawn, highlighted, out: bool,
) {
	if edge.kind != .Imports {
		return
	}
	source, target := g.snap.nodes[edge.source], g.snap.nodes[edge.target]
	switch mode {
	case .Module:
		drawn = !source.external && !target.external
	case .All:
		drawn = true
	case .Selection:
		drawn = edge.source == home || edge.target == home
	}
	out_side := w.out_dist[edge.source] >= 0 && int(w.out_dist[edge.source]) < hops
	in_side := w.in_dist[edge.target] >= 0 && int(w.in_dist[edge.target]) < hops
	highlighted = drawn && (out_side || in_side)
	out = highlighted && out_side && (edge.source == home || !in_side)
	return
}

@(private = "file")
check_hops_selection :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	s: ^State,
	home: i32,
	hops: int,
	what: string,
	loc := #caller_location,
) {
	w := oracle_walk(g, home, hops)
	for node, i in g.snap.nodes {
		want := Role.None
		if node.kind == .Package {
			want = oracle_hops_role(g, w, home, s.edge_mode, i32(i))
		}
		testing.expectf(
			t,
			s.node_role[i] == want,
			"%s, %v, %d hops: the role of %s is %v, want %v",
			what,
			s.edge_mode,
			hops,
			node.id,
			s.node_role[i],
			want,
			loc = loc,
		)
	}
	drawn_flags, highlighted_flags, out_flags :=
		edge_drawn(t, s, loc), edge_highlighted(t, s, loc), edge_out(t, s, loc)
	for edge, e in g.snap.edges {
		drawn, highlighted, out := oracle_hops_edge(g, w, home, hops, s.edge_mode, edge)
		testing.expectf(
			t,
			drawn_flags[e] == drawn && highlighted_flags[e] == highlighted,
			"%s, %v, %d hops: the %v edge %s -> %s is drawn %v and highlighted %v, want %v and %v",
			what,
			s.edge_mode,
			hops,
			edge.kind,
			g.snap.nodes[edge.source].id,
			g.snap.nodes[edge.target].id if edge.target >= 0 else "(none)",
			drawn_flags[e],
			highlighted_flags[e],
			drawn,
			highlighted,
			loc = loc,
		)
		testing.expectf(
			t,
			!highlighted || out_flags[e] == out,
			"%s, %v, %d hops: the highlighted edge %s -> %s is on the Out side: %v, want %v",
			what,
			s.edge_mode,
			hops,
			g.snap.nodes[edge.source].id,
			g.snap.nodes[edge.target].id if edge.target >= 0 else "(none)",
			out_flags[e],
			out,
			loc = loc,
		)
	}
}

@(test)
test_a_new_state_has_one_hop_and_set_hops_keeps_it_between_one_and_five :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)

	testing.expect_value(t, s.hops, 1)
	testing.expect_value(t, HOPS_MIN, 1)
	testing.expect_value(t, HOPS_MAX, 5)
	wanted := [?][2]i32 {
		{2, 2},
		{5, 5},
		{3, 3},
		{0, 1},
		{-7, 1},
		{6, 5},
		{1000, 5},
		{min(i32), 1},
		{max(i32), 5},
		{1, 1},
	}
	for entry in wanted {
		set_hops(&s, entry[0])
		testing.expectf(
			t,
			s.hops == entry[1],
			"after set_hops(%d) the hops are %d, want %d",
			entry[0],
			s.hops,
			entry[1],
		)
	}
}

@(test)
test_the_roles_and_the_highlighted_edges_follow_graph_neighborhood_at_every_hop :: proc(
	t: ^testing.T,
) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for mode in Edge_Mode {
			s := make_state(&g)
			defer destroy_state(&s)
			set_edge_mode(&s, mode)
			for hops in 1 ..= 5 {
				for node, i in g.snap.nodes {
					if node.kind != .Package {
						continue
					}
					// The hops set before the selection, and after it.
					set_hops(&s, i32(hops))
					select_node(&s, i32(i))
					check_hops_selection(t, &g, &s, i32(i), hops, node.id)
					testing.expect_value(t, s.home, i32(i))
					set_hops(&s, 1)
					select_node(&s, i32(i))
					set_hops(&s, i32(hops))
					check_hops_selection(t, &g, &s, i32(i), hops, node.id)
				}
				free_all(context.temp_allocator)
			}
		}
	}
}

@(test)
test_two_hops_from_the_tool_of_basic_reach_the_packages_behind_basic :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)

	module :: "go:example.com/basic"
	tool := node_of(t, &g, module + "/cmd/tool")
	select_node(&s, tool)
	// One hop: only the package that the tool imports.
	expect_role(t, &s, module, .Out)
	expect_role(t, &s, module + "/shapes", .None)
	expect_role(t, &s, module + "/internal/util", .None)

	set_hops(&s, 2)
	expect_role(t, &s, module + "/cmd/tool", .Selected)
	expect_role(t, &s, module, .Out)
	expect_role(t, &s, module + "/shapes", .Out)
	expect_role(t, &s, module + "/internal/util", .Out)
	// The external packages are hidden in the edge mode Module, at any distance.
	for external in ([?]string{"go:embed", "go:fmt", "go:strings", "go:example.com/dep/sub"}) {
		expect_role(t, &s, external, .None)
	}
	// The highlighted edges: the tool's own, then those of the package behind it.
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{
			module + "/cmd/tool -> " + module,
			module + " -> " + module + "/internal/util",
			module + " -> " + module + "/shapes",
		},
		"two hops from the tool, module",
	)
	expect_edge_names(
		t,
		&g,
		edge_out(t, &s),
		{
			module + "/cmd/tool -> " + module,
			module + " -> " + module + "/internal/util",
			module + " -> " + module + "/shapes",
		},
		"two hops from the tool: every highlighted edge is on the Out side",
	)

	// The edge mode All shows the external packages, but a walk of two edges stops before the
	// edge from util to strings: util is two edges from the tool.
	set_edge_mode(&s, .All)
	expect_role(t, &s, "go:fmt", .Out)
	expect_role(t, &s, "go:strings", .Out)
	// dep/sub is three edges away: tool, basic, shapes, dep/sub.
	expect_role(t, &s, "go:example.com/dep/sub", .None)
	highlighted := edge_names(&g, edge_highlighted(t, &s))
	testing.expectf(
		t,
		!slice.contains(highlighted, module + "/internal/util -> go:strings"),
		"the edge from util to strings is highlighted at two hops: %v",
		highlighted,
	)
	testing.expectf(
		t,
		slice.contains(highlighted, module + " -> go:strings"),
		"the edge from basic to strings is not highlighted at two hops: %v",
		highlighted,
	)
	set_hops(&s, 3)
	expect_role(t, &s, "go:example.com/dep/sub", .Out)
	highlighted = edge_names(&g, edge_highlighted(t, &s))
	testing.expectf(
		t,
		slice.contains(highlighted, module + "/internal/util -> go:strings") &&
		slice.contains(highlighted, module + "/shapes -> go:example.com/dep/sub"),
		"the edges of the packages two edges away are not highlighted at three hops: %v",
		highlighted,
	)

	// Going in: shapes is imported by basic, which the tool imports.
	set_edge_mode(&s, .Module)
	set_hops(&s, 2)
	select_node(&s, node_of(t, &g, module + "/shapes"))
	expect_role(t, &s, module, .In)
	expect_role(t, &s, module + "/cmd/tool", .In)
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{module + " -> " + module + "/shapes", module + "/cmd/tool -> " + module},
		"two hops into shapes",
	)
	expect_edge_names(t, &g, edge_out(t, &s), {}, "two hops into shapes: none is on the Out side")
}

@(test)
test_a_package_in_both_sets_is_in_and_each_edge_has_one_side :: proc(t: ^testing.T) {
	// h imports a and x and itself, a imports b, b imports h (a triangle), x imports h (a mutual
	// import) and y.
	lines := `{"type":"node","id":"h","kind":"package","name":"h","dir":"h"}
{"type":"node","id":"a","kind":"package","name":"a","dir":"a"}
{"type":"node","id":"b","kind":"package","name":"b","dir":"b"}
{"type":"node","id":"x","kind":"package","name":"x","dir":"x"}
{"type":"node","id":"y","kind":"package","name":"y","dir":"y"}
{"type":"edge","kind":"imports","source":"h","target":"a","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"a","target":"b","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"b","target":"h","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"h","target":"x","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"x","target":"h","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"x","target":"y","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
{"type":"edge","kind":"imports","source":"h","target":"h","certainty":"established","sites":[{"file":"f.go","line":1,"col":1}]}
`
	g, ok := read_stream(t, lines, 5, 7)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	select_node(&s, node_of(t, &g, "h"))

	// One hop is the result of phase 5: x imports h and is imported by it, so it is In.
	expect_role(t, &s, "h", .Selected)
	expect_role(t, &s, "a", .Out)
	expect_role(t, &s, "b", .In)
	expect_role(t, &s, "x", .In)
	expect_role(t, &s, "y", .None)
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{"h -> a", "b -> h", "h -> x", "x -> h", "h -> h"},
		"1 hop",
	)
	expect_edge_names(t, &g, edge_out(t, &s), {"h -> a", "h -> x", "h -> h"}, "1 hop, Out side")

	// Two hops: a, b, and x are reached both ways, so they are In; y is only imported by x.
	set_hops(&s, 2)
	expect_role(t, &s, "h", .Selected)
	expect_role(t, &s, "a", .In)
	expect_role(t, &s, "b", .In)
	expect_role(t, &s, "x", .In)
	expect_role(t, &s, "y", .Out)
	expect_edge_names(
		t,
		&g,
		edge_highlighted(t, &s),
		{"h -> a", "a -> b", "b -> h", "h -> x", "x -> h", "x -> y", "h -> h"},
		"2 hops",
	)
	// An edge that both walks take is on the In side, as the roles are, unless it starts at the
	// home: h -> x and h -> h stay Out.
	expect_edge_names(
		t,
		&g,
		edge_out(t, &s),
		{"h -> a", "h -> x", "x -> y", "h -> h"},
		"2 hops, Out side",
	)
}

@(test)
test_the_hops_apply_to_the_package_of_a_declaration_and_not_to_a_group :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	module :: "go:example.com/basic"
	set_hops(&s, 2)
	// A declaration: its package is the home and has the two-hop neighbourhood.
	select_node(&s, node_of(t, &g, module + "/cmd/tool#main"))
	expect_role(t, &s, module + "/cmd/tool#main", .Selected)
	expect_role(t, &s, module + "/cmd/tool", .Home)
	expect_role(t, &s, module, .Out)
	expect_role(t, &s, module + "/shapes", .Out)
	expect_role(t, &s, module + "/internal/util", .Out)
	testing.expect_value(t, s.home, node_of(t, &g, module + "/cmd/tool"))
	nodes, groups := frame_targets(&s)
	expect_ids(t, &g, nodes, {module + "/cmd/tool"}, "a declaration is framed as its package")
	free_targets(nodes, groups)

	// A group has no home: the hops change nothing.
	select_group(&s, group_of_path(t, &g, "."))
	testing.expect_value(t, s.home, -1)
	for flag, e in edge_highlighted(t, &s) {
		testing.expectf(t, !flag, "the edge %d is highlighted with a group selected", e)
	}
	for role, i in s.node_role {
		testing.expectf(
			t,
			role == .None || g.snap.nodes[i].kind == .Package,
			"the node %s has the role %v with a group selected",
			g.snap.nodes[i].id,
			role,
		)
	}
}

@(test)
test_the_camera_frames_the_packages_within_the_hops :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	module :: "go:example.com/basic"
	select_node(&s, node_of(t, &g, module + "/cmd/tool"))
	nodes, groups := frame_targets(&s)
	expect_ids(t, &g, nodes, {module + "/cmd/tool", module}, "one hop")
	free_targets(nodes, groups)

	set_hops(&s, 2)
	nodes, groups = frame_targets(&s)
	expect_ids(
		t,
		&g,
		nodes,
		{module + "/cmd/tool", module, module + "/internal/util", module + "/shapes"},
		"two hops",
	)
	free_targets(nodes, groups)

	set_edge_mode(&s, .All)
	set_hops(&s, 3)
	nodes, groups = frame_targets(&s)
	expect_ids(
		t,
		&g,
		nodes,
		{
			module + "/cmd/tool",
			module,
			module + "/internal/util",
			module + "/shapes",
			"go:embed",
			"go:example.com/dep",
			"go:example.com/dep/sub",
			"go:fmt",
			"go:strings",
			"go:unsafe",
		},
		"three hops, all",
	)
	free_targets(nodes, groups)
}

@(test)
test_the_hops_stay_through_a_new_selection_and_a_change_of_the_edge_mode :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)

	module :: "go:example.com/basic"
	set_hops(&s, 3)
	select_node(&s, node_of(t, &g, module + "/cmd/tool"))
	testing.expect_value(t, s.hops, 3)
	set_edge_mode(&s, .All)
	testing.expect_value(t, s.hops, 3)
	expect_role(t, &s, "go:fmt", .Out)
	clear_selection(&s)
	testing.expect_value(t, s.hops, 3)
	select_node(&s, node_of(t, &g, module + "/shapes"))
	check_hops_selection(t, &g, &s, node_of(t, &g, module + "/shapes"), 3, "shapes")
	// Back to one hop: what phase 5 drew.
	set_hops(&s, 1)
	check_package_selection(t, &g, &s, node_of(t, &g, module + "/shapes"), -1, .All, "shapes")
}

// ---------------------------------------------------------------------------
// Phase 3, phase 5 cycle 1: the expansion, the shown boxes, and the aggregates
// that the view holds.

@(test)
test_a_new_state_shows_the_groups_and_the_packages_and_holds_the_imports_aggregates :: proc(
	t: ^testing.T,
) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		s := make_state(&g)
		defer destroy_state(&s)

		testing.expect_value(t, s.edge_kind, snapshot.Edge_Kind.Imports)
		boxes := graph.box_count(&g)
		if !testing.expectf(
			t,
			len(s.expanded) == boxes && len(s.shown.visible) == boxes && len(s.shown.rep) == boxes,
			"%s: the expansion has %d flags, the shown boxes %d and %d, for %d boxes",
			rel,
			len(s.expanded),
			len(s.shown.visible),
			len(s.shown.rep),
			boxes,
		) {
			continue
		}
		// Every directory is expanded, and every package, type, and interface is collapsed: the
		// groups and the packages are visible and the declarations and the methods are not.
		for box in 0 ..< boxes {
			node, is_node := graph.box_node(&g, i32(box))
			testing.expectf(
				t,
				s.expanded[box] == !is_node,
				"%s: %s is expanded %v, want %v",
				rel,
				box_name(&g, i32(box)),
				s.expanded[box],
				!is_node,
			)
			visible := !is_node || g.snap.nodes[node].kind == .Package
			testing.expectf(
				t,
				box_visible(&s, i32(box)) == visible,
				"%s: %s is visible %v, want %v",
				rel,
				box_name(&g, i32(box)),
				box_visible(&s, i32(box)),
				visible,
			)
			// A declaration stands behind its package, a method behind its type's package.
			want := i32(box)
			if !visible {
				want = graph.box_of_node(&g, g.package_of[node])
			}
			testing.expectf(
				t,
				s.shown.rep[box] == want,
				"%s: %s is shown as the box %d, want %d",
				rel,
				box_name(&g, i32(box)),
				s.shown.rep[box],
				want,
			)
		}
		testing.expect(t, !box_visible(&s, -1), "the box -1 is visible")
		testing.expect(t, !box_visible(&s, i32(boxes)), "the box after the last one is visible")
		testing.expect(t, !box_visible(&s, min(i32)), "the smallest box is visible")
		testing.expect(t, !box_visible(&s, max(i32)), "the largest box is visible")

		// The aggregates of the kind imports, under this expansion: one for each imports edge,
		// between the boxes of its packages, with the flags of the aggregates beside them.
		testing.expect_value(t, len(s.aggregates), g.counts.edges[.Imports])
		testing.expect_value(t, len(s.aggregate_drawn), len(s.aggregates))
		testing.expect_value(t, len(s.aggregate_highlighted), len(s.aggregates))
		testing.expect_value(t, len(s.aggregate_out), len(s.aggregates))
		for a in s.aggregates {
			testing.expect_value(t, a.kind, snapshot.Edge_Kind.Imports)
			if !testing.expect_value(t, len(a.edges), 1) {
				continue
			}
			edge := g.snap.edges[a.edges[0]]
			testing.expect_value(t, a.source, graph.box_of_node(&g, edge.source))
			testing.expect_value(t, a.target, graph.box_of_node(&g, edge.target))
		}
	}
}

// What counts as a change of the view: the selection, the edge mode, the hops, the edge kind, and
// the expansion. The same value again changes nothing.
@(private = "file")
version_changed :: proc(
	t: ^testing.T,
	s: ^State,
	version: ^int,
	what: string,
	loc := #caller_location,
) {
	testing.expectf(t, s.version != version^, "%s did not change the version", what, loc = loc)
	version^ = s.version
}

@(private = "file")
version_kept :: proc(
	t: ^testing.T,
	s: ^State,
	version: ^int,
	what: string,
	loc := #caller_location,
) {
	testing.expectf(
		t,
		s.version == version^,
		"%s changed the version from %d to %d",
		what,
		version^,
		s.version,
		loc = loc,
	)
}

@(test)
test_every_change_of_the_view_changes_the_version_and_a_repeat_does_not :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	version := s.version
	app, run := node_of(t, &g, "app"), node_of(t, &g, "app#Run")
	app_box, dir_box := graph.box_of_node(&g, app), box_of_path(t, &g, "sub/dir")

	select_node(&s, app)
	version_changed(t, &s, &version, "selecting a package")
	select_node(&s, app)
	version_kept(t, &s, &version, "selecting the same package again")
	select_node(&s, run)
	version_changed(t, &s, &version, "selecting a declaration")
	select_group(&s, 0)
	version_changed(t, &s, &version, "selecting a group")
	select_group(&s, 0)
	version_kept(t, &s, &version, "selecting the same group again")
	clear_selection(&s)
	version_changed(t, &s, &version, "clearing the selection")
	clear_selection(&s)
	version_kept(t, &s, &version, "clearing a cleared selection")
	select_node(&s, -1)
	version_kept(t, &s, &version, "selecting a node that the graph lacks, with nothing selected")

	set_edge_mode(&s, .All)
	version_changed(t, &s, &version, "the edge mode")
	set_edge_mode(&s, .All)
	version_kept(t, &s, &version, "the same edge mode")
	set_hops(&s, 3)
	version_changed(t, &s, &version, "the hops")
	set_hops(&s, 3)
	version_kept(t, &s, &version, "the same hops")
	set_hops(&s, 99)
	version_changed(t, &s, &version, "the hops, clamped")
	set_hops(&s, 5)
	version_kept(t, &s, &version, "the clamped hops again")
	set_edge_kind(&s, .Calls)
	version_changed(t, &s, &version, "the edge kind")
	set_edge_kind(&s, .Calls)
	version_kept(t, &s, &version, "the same edge kind")

	testing.expect(t, set_expanded(&s, dir_box, false), "collapsing an expanded group changes it")
	version_changed(t, &s, &version, "collapsing a group")
	testing.expect(t, !set_expanded(&s, dir_box, false), "collapsing a collapsed group changes it")
	version_kept(t, &s, &version, "collapsing a collapsed group")
	testing.expect(t, toggle_expanded(&s, dir_box), "a group toggles")
	version_changed(t, &s, &version, "toggling a group")
	testing.expect(t, set_expanded(&s, app_box, true), "expanding a collapsed package changes it")
	version_changed(t, &s, &version, "expanding a package")
	run_box := graph.box_of_node(&g, run)
	testing.expect(t, !toggle_expanded(&s, run_box), "a function does not toggle")
	version_kept(t, &s, &version, "toggling a function")
	testing.expect(t, !set_expanded(&s, run_box, true), "a function does not expand")
	version_kept(t, &s, &version, "expanding a function")
	testing.expect(t, !set_expanded(&s, -1, true), "no box does not expand")
	testing.expect(t, !toggle_expanded(&s, i32(graph.box_count(&g))), "no box does not toggle")
	version_kept(t, &s, &version, "expanding and toggling a box that does not exist")
}

// ---------------------------------------------------------------------------
// Phase 3, phase 5 cycle 2: the edge kind, the roles and the highlighted aggregates over the
// aggregated edges, with the boxes expanded and collapsed. The expected lines are worked out from
// the edges of valid/all-features.jsonl and golden/calls.jsonl by hand: which box stands for each
// end, and which aggregate holds each edge.

// The starts of the walks, as the names of their boxes.
@(private = "file")
start_lines :: proc(s: ^State) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	for start in s.starts {
		append(&lines, box_name(s.g, start))
	}
	return lines[:]
}

// The aggregate lines that begin with a text.
@(private = "file")
lines_from :: proc(s: ^State, prefix: string) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	for line in aggregate_lines(s) {
		if strings.has_prefix(line, prefix) {
			append(&lines, line)
		}
	}
	return lines[:]
}

@(test)
test_the_imports_kind_starts_at_the_package_and_the_calls_kind_at_the_node :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_mode(&s, .All)

	// The kind imports. app imports dir and ext, and dir imports ext.
	testing.expect_value(t, len(s.aggregates), 3)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 d..",
			"app -> ext Concrete x1 d..",
			"app/sub/dir -> ext Concrete x1 d..",
		},
		"imports, nothing selected",
	)
	// A hidden declaration: its package stands for it and is the home, and the walks start there.
	select_node(&s, node_of(t, &g, "app#Run"))
	expect_lines(t, start_lines(&s), {"app"}, "imports, starts at the package of the declaration")
	expect_lines(
		t,
		role_lines(&s),
		{"app=Home", "app#Run=Selected", "app/sub/dir=Out", "ext=Out"},
		"imports, a declaration of app",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 dho",
			"app -> ext Concrete x1 dho",
			"app/sub/dir -> ext Concrete x1 d..",
		},
		"imports, a declaration of app",
	)

	// The kind calls. Under the default expansion every declaration is part of its package, so
	// six calls edges make five aggregates: the call of app to Load and the call of Run to Load
	// make one, and the two calls of Run inside the package are two, since one is to a method of
	// an interface.
	set_edge_kind(&s, .Calls)
	testing.expect_value(t, s.edge_kind, snapshot.Edge_Kind.Calls)
	testing.expect_value(t, len(s.aggregates), 5)
	// The selection is still the declaration, which is hidden, so its package stands for it.
	expect_lines(t, start_lines(&s), {"app"}, "calls, starts at the box that stands for Run")
	expect_lines(
		t,
		role_lines(&s),
		{"app=Home", "app#Run=Selected", "app/sub/dir=Out", "ext=Out"},
		"calls, a hidden declaration",
	)
	// The aggregates of app and of Run are the same ones, since Run is part of app. The calls
	// inside the package have two ends in one box, and are flagged by the same rules as the rest.
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 dho",
			"app -> app Concrete x1 dho",
			"app -> app Interface x1 dho",
			"app -> app/sub/dir Concrete x2 dho",
			"app -> ext Concrete x1 dho",
		},
		"calls, a hidden declaration",
	)

	// The package itself.
	select_node(&s, node_of(t, &g, "app"))
	expect_lines(t, start_lines(&s), {"app"}, "calls, starts at the package")
	expect_lines(
		t,
		role_lines(&s),
		{"app=Selected", "app/sub/dir=Out", "ext=Out"},
		"calls, a package",
	)
	// What imports and what calls: the package dir is called by app, and calls nothing.
	select_node(&s, node_of(t, &g, "app/sub/dir"))
	expect_lines(t, role_lines(&s), {"app=In", "app/sub/dir=Selected"}, "calls, a package called")
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 d..",
			"app -> app Concrete x1 d..",
			"app -> app Interface x1 d..",
			"app -> app/sub/dir Concrete x2 dh.",
			"app -> ext Concrete x1 d..",
		},
		"calls, a package called",
	)

	// And back to the kind imports: the roles follow the kind that is shown.
	set_edge_kind(&s, .Imports)
	expect_lines(
		t,
		role_lines(&s),
		{"app=In", "app/sub/dir=Selected", "ext=Out"},
		"imports again, dir",
	)
}

@(test)
test_the_edge_modes_draw_the_aggregates_of_the_calls_kind :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)

	// Module draws the aggregates whose boxes are not external, and one without a target by its
	// source alone: the call of app to ext is not drawn, and the unresolved calls of app are.
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 d..",
			"app -> app Concrete x1 d..",
			"app -> app Interface x1 d..",
			"app -> app/sub/dir Concrete x2 d..",
			"app -> ext Concrete x1 ...",
		},
		"module, nothing selected",
	)
	set_edge_mode(&s, .All)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 d..",
			"app -> app Concrete x1 d..",
			"app -> app Interface x1 d..",
			"app -> app/sub/dir Concrete x2 d..",
			"app -> ext Concrete x1 d..",
		},
		"all, nothing selected",
	)
	// Selection draws nothing without a selection.
	set_edge_mode(&s, .Selection)
	for line in aggregate_lines(&s) {
		testing.expectf(
			t,
			strings.has_suffix(line, " ..."),
			"selection, nothing selected: %s",
			line,
		)
	}

	// With the package selected, every aggregate of it is drawn and highlighted on the Out side.
	select_node(&s, node_of(t, &g, "app"))
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 dho",
			"app -> app Concrete x1 dho",
			"app -> app Interface x1 dho",
			"app -> app/sub/dir Concrete x2 dho",
			"app -> ext Concrete x1 dho",
		},
		"selection, app",
	)
	set_edge_mode(&s, .Module)
	expect_lines(
		t,
		role_lines(&s),
		{"app=Selected", "app/sub/dir=Out"},
		"module, app: ext is hidden, and has no role",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 dho",
			"app -> app Concrete x1 dho",
			"app -> app Interface x1 dho",
			"app -> app/sub/dir Concrete x2 dho",
			"app -> ext Concrete x1 ...",
		},
		"module, app",
	)

	// The selection of dir: only the aggregate that ends in it is highlighted, on the In side, and
	// the unresolved calls of app are drawn but not highlighted, since app is not a start.
	set_edge_mode(&s, .Selection)
	select_node(&s, node_of(t, &g, "app/sub/dir"))
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 ...",
			"app -> app Concrete x1 ...",
			"app -> app Interface x1 ...",
			"app -> app/sub/dir Concrete x2 dh.",
			"app -> ext Concrete x1 ...",
		},
		"selection, dir",
	)
	set_edge_mode(&s, .All)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> (none) Unresolved x1 d..",
			"app -> app Concrete x1 d..",
			"app -> app Interface x1 d..",
			"app -> app/sub/dir Concrete x2 dh.",
			"app -> ext Concrete x1 d..",
		},
		"all, dir",
	)
}

@(test)
test_an_expanded_package_shows_its_declarations_as_the_ends_of_aggregates :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)
	set_edge_mode(&s, .All)

	app := box_of_id(t, &g, "app")
	testing.expect(t, set_expanded(&s, app, true), "app expands")
	// Run, Server, and Store are visible now, with Start and Get still in their types.
	Visibility :: struct {
		id:      string,
		visible: bool,
	}
	for want in ([?]Visibility{{"app#Run", true}, {"app#Server", true}, {"app#Server.Start", false}, {"app#Store", true}, {"app#Store.Get", false}}) {
		testing.expectf(
			t,
			box_visible(&s, box_of_id(t, &g, want.id)) == want.visible,
			"%s is visible: %v, want %v",
			want.id,
			box_visible(&s, box_of_id(t, &g, want.id)),
			want.visible,
		)
	}
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 d..",
			"app#Run -> (none) Unresolved x1 d..",
			"app#Run -> app#Server Concrete x1 d..",
			"app#Run -> app#Store Interface x1 d..",
			"app#Run -> app/sub/dir Concrete x1 d..",
			"app#Server -> ext Concrete x1 d..",
		},
		"app expanded",
	)

	// A function selected: what it calls, one hop away, in the three classes.
	select_node(&s, node_of(t, &g, "app#Run"))
	expect_lines(t, start_lines(&s), {"app#Run"}, "starts at Run")
	expect_lines(
		t,
		role_lines(&s),
		{"app#Run=Selected", "app#Server=Out", "app#Store=Out", "app/sub/dir=Out"},
		"one hop from Run",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 d..",
			"app#Run -> (none) Unresolved x1 dho",
			"app#Run -> app#Server Concrete x1 dho",
			"app#Run -> app#Store Interface x1 dho",
			"app#Run -> app/sub/dir Concrete x1 dho",
			"app#Server -> ext Concrete x1 d..",
		},
		"one hop from Run",
	)
	// Two hops reach what the type calls, through the aggregate from the type to ext.
	set_hops(&s, 2)
	expect_lines(
		t,
		role_lines(&s),
		{"app#Run=Selected", "app#Server=Out", "app#Store=Out", "app/sub/dir=Out", "ext=Out"},
		"two hops from Run",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 d..",
			"app#Run -> (none) Unresolved x1 dho",
			"app#Run -> app#Server Concrete x1 dho",
			"app#Run -> app#Store Interface x1 dho",
			"app#Run -> app/sub/dir Concrete x1 dho",
			"app#Server -> ext Concrete x1 dho",
		},
		"two hops from Run",
	)
	// The module mode hides ext: no role, and its aggregate is not drawn, so not highlighted.
	set_edge_mode(&s, .Module)
	expect_lines(
		t,
		role_lines(&s),
		{"app#Run=Selected", "app#Server=Out", "app#Store=Out", "app/sub/dir=Out"},
		"two hops from Run, module",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 d..",
			"app#Run -> (none) Unresolved x1 dho",
			"app#Run -> app#Server Concrete x1 dho",
			"app#Run -> app#Store Interface x1 dho",
			"app#Run -> app/sub/dir Concrete x1 dho",
			"app#Server -> ext Concrete x1 ...",
		},
		"two hops from Run, module",
	)

	// The package itself, expanded: it is a start with the declarations that are visible below it,
	// and what they call is what it calls.
	set_hops(&s, 1)
	select_node(&s, node_of(t, &g, "app"))
	expect_lines(
		t,
		start_lines(&s),
		{"app", "app#Run", "app#Server", "app#Store"},
		"starts at app and at what is below it",
	)
	expect_lines(
		t,
		role_lines(&s),
		{
			"app=Selected",
			"app#Run=Selected",
			"app#Server=Selected",
			"app#Store=Selected",
			"app/sub/dir=Out",
		},
		"app expanded, selected",
	)
	// Collapsed again, the package alone is the start.
	testing.expect(t, set_expanded(&s, app, false), "app collapses")
	expect_lines(t, start_lines(&s), {"app"}, "app collapsed, selected")
	expect_lines(t, role_lines(&s), {"app=Selected", "app/sub/dir=Out"}, "app collapsed, selected")
}

@(test)
test_an_expanded_type_is_selected_with_its_methods_and_reaches_their_neighbours :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)
	set_edge_mode(&s, .All)
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app"), true), "app expands")
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app#Server"), true), "Server expands")
	testing.expect(t, box_visible(&s, box_of_id(t, &g, "app#Server.Start")), "Start is visible")

	select_node(&s, node_of(t, &g, "app#Server"))
	expect_lines(
		t,
		start_lines(&s),
		{"app#Server", "app#Server.Start"},
		"starts at Server and Start",
	)
	// Run calls Start, and Start calls ext: one hop each way.
	expect_lines(
		t,
		role_lines(&s),
		{"app#Run=In", "app#Server=Selected", "app#Server.Start=Selected", "ext=Out"},
		"Server selected",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 d..",
			"app#Run -> (none) Unresolved x1 d..",
			"app#Run -> app#Server.Start Concrete x1 dh.",
			"app#Run -> app#Store Interface x1 d..",
			"app#Run -> app/sub/dir Concrete x1 d..",
			"app#Server.Start -> ext Concrete x1 dho",
		},
		"Server selected",
	)
	// The edge mode Selection draws what touches the selection and what stands in for it.
	set_edge_mode(&s, .Selection)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"app -> app/sub/dir Concrete x1 ...",
			"app#Run -> (none) Unresolved x1 ...",
			"app#Run -> app#Server.Start Concrete x1 dh.",
			"app#Run -> app#Store Interface x1 ...",
			"app#Run -> app/sub/dir Concrete x1 ...",
			"app#Server.Start -> ext Concrete x1 dho",
		},
		"Server selected, selection mode",
	)

	// The method alone: the type is not selected, and the method has no children.
	select_node(&s, node_of(t, &g, "app#Server.Start"))
	expect_lines(t, start_lines(&s), {"app#Server.Start"}, "starts at Start")
	expect_lines(
		t,
		role_lines(&s),
		{"app#Run=In", "app#Server.Start=Selected", "ext=Out"},
		"Start selected",
	)
}

@(test)
test_a_collapsed_group_is_a_box_with_its_own_neighbours :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_mode(&s, .All)

	// The directory sub/dir holds the package dir. Collapsed, it takes the package's place: app
	// imports it, and it imports ext.
	dir_group := box_of_path(t, &g, "sub/dir")
	testing.expect(t, set_expanded(&s, dir_group, false), "sub/dir collapses")
	testing.expect(t, !box_visible(&s, box_of_id(t, &g, "app/sub/dir")), "dir is hidden")
	testing.expect(t, box_visible(&s, dir_group), "the group is visible")
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"group \"sub/dir\" -> ext Concrete x1 d..",
			"app -> group \"sub/dir\" Concrete x1 d..",
			"app -> ext Concrete x1 d..",
		},
		"sub/dir collapsed, nothing selected",
	)

	select_group(&s, group_of_path(t, &g, "sub/dir"))
	expect_lines(t, start_lines(&s), {"group \"sub/dir\""}, "a collapsed group is its own start")
	expect_lines(
		t,
		role_lines(&s),
		{"group \"sub/dir\"=Selected", "app=In", "ext=Out"},
		"a collapsed group selected",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"group \"sub/dir\" -> ext Concrete x1 dho",
			"app -> group \"sub/dir\" Concrete x1 dh.",
			"app -> ext Concrete x1 d..",
		},
		"a collapsed group selected",
	)
	// Module hides ext, and Selection draws what touches the group.
	set_edge_mode(&s, .Module)
	expect_lines(
		t,
		role_lines(&s),
		{"group \"sub/dir\"=Selected", "app=In"},
		"a collapsed group selected, module",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"group \"sub/dir\" -> ext Concrete x1 ...",
			"app -> group \"sub/dir\" Concrete x1 dh.",
			"app -> ext Concrete x1 ...",
		},
		"a collapsed group selected, module",
	)
	set_edge_mode(&s, .Selection)
	expect_lines(
		t,
		aggregate_lines(&s),
		{
			"group \"sub/dir\" -> ext Concrete x1 dho",
			"app -> group \"sub/dir\" Concrete x1 dh.",
			"app -> ext Concrete x1 ...",
		},
		"a collapsed group selected, selection",
	)

	// A declaration of the package inside it: the package is hidden, so the group stands for it,
	// and the declaration itself is Selected although it has no box to show.
	set_edge_mode(&s, .All)
	select_node(&s, node_of(t, &g, "app/sub/dir#Load"))
	expect_lines(t, start_lines(&s), {"group \"sub/dir\""}, "the group stands for Load")
	expect_lines(
		t,
		role_lines(&s),
		{"group \"sub/dir\"=Home", "app=In", "app/sub/dir#Load=Selected", "ext=Out"},
		"Load selected, its group collapsed",
	)

	// The group expanded again is an ordinary selection of a group: it and the boxes below it are
	// Selected, and it has no neighbours.
	select_group(&s, group_of_path(t, &g, "sub/dir"))
	testing.expect(t, set_expanded(&s, dir_group, true), "sub/dir expands")
	expect_lines(t, start_lines(&s), {}, "an expanded group has no start")
	expect_lines(
		t,
		role_lines(&s),
		{"group \"sub/dir\"=Selected", "app/sub/dir=Selected"},
		"an expanded group selected",
	)
	for flag, i in s.aggregate_highlighted {
		testing.expectf(t, !flag, "the aggregate %d is highlighted by an expanded group", i)
	}
}

@(test)
test_a_collapsed_root_group_holds_the_edges_between_what_it_holds_as_one_aggregate :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_mode(&s, .All)

	root := box_of_path(t, &g, ".")
	testing.expect(t, set_expanded(&s, root, false), "the root group collapses")
	// What lies below it is hidden, and the external packages are not below it.
	testing.expect(t, !box_visible(&s, box_of_id(t, &g, "app")), "app is hidden")
	testing.expect(t, !box_visible(&s, box_of_path(t, &g, "sub/dir")), "sub/dir is hidden")
	testing.expect(t, box_visible(&s, box_of_id(t, &g, "ext")), "ext is visible")
	// app imports dir: that is inside the group. app and dir both import ext: one aggregate of
	// two edges.
	expect_lines(
		t,
		aggregate_lines(&s),
		{"group \".\" -> group \".\" Concrete x1 d..", "group \".\" -> ext Concrete x2 d.."},
		"the root group collapsed",
	)
	select_group(&s, group_of_path(t, &g, "."))
	expect_lines(
		t,
		role_lines(&s),
		{"group \".\"=Selected", "ext=Out"},
		"the root group collapsed, selected",
	)
	expect_lines(
		t,
		aggregate_lines(&s),
		{"group \".\" -> group \".\" Concrete x1 dho", "group \".\" -> ext Concrete x2 dho"},
		"the root group collapsed, selected",
	)
	// What lies inside it, and its directory below, is selected through it.
	select_group(&s, group_of_path(t, &g, "sub/dir"))
	expect_lines(t, start_lines(&s), {"group \".\""}, "the root group stands for sub/dir")
	expect_lines(
		t,
		role_lines(&s),
		{"group \".\"=Home", "group \"sub/dir\"=Selected", "ext=Out"},
		"sub/dir selected, its root group collapsed",
	)
}

@(test)
test_the_classes_of_the_calls_of_a_function_stay_apart_in_the_aggregates :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)
	set_edge_mode(&s, .All)

	module :: "go:example.com/calls"
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, module), true), "the package expands")
	// ExternalCalls calls four external packages, io through two methods of its interfaces.
	select_node(&s, node_of(t, &g, module + "#ExternalCalls"))
	expect_lines(
		t,
		lines_from(&s, module + "#ExternalCalls ->"),
		{
			module + "#ExternalCalls -> go:example.com/dep Concrete x1 dho",
			module + "#ExternalCalls -> go:fmt Concrete x1 dho",
			module + "#ExternalCalls -> go:io Interface x2 dho",
			module + "#ExternalCalls -> go:strings Concrete x1 dho",
		},
		"ExternalCalls",
	)
	expect_lines(
		t,
		role_lines(&s),
		{
			module + "#ExternalCalls=Selected",
			"go:example.com/dep=Out",
			"go:fmt=Out",
			"go:io=Out",
			"go:strings=Out",
		},
		"ExternalCalls",
	)
	// Mixed calls its own package's neighbour twice, one of them through an interface, and has
	// calls that no code is known for.
	select_node(&s, node_of(t, &g, module + "#Mixed"))
	expect_lines(
		t,
		lines_from(&s, module + "#Mixed ->"),
		{
			module + "#Mixed -> (none) Unresolved x1 dho",
			module + "#Mixed -> " + module + "/other Concrete x1 dho",
			module + "#Mixed -> " + module + "/other Interface x1 dho",
		},
		"Mixed",
	)
	set_edge_mode(&s, .Module)
	expect_lines(
		t,
		role_lines(&s),
		{module + "#Mixed=Selected", module + "/other=Out"},
		"Mixed, module",
	)
	// Who calls Target, one hop and two: four functions, and nothing calls those.
	select_node(&s, node_of(t, &g, module + "#Target"))
	expect_lines(
		t,
		role_lines(&s),
		{
			module + "#ConcreteCalls=In",
			module + "#DeferAndGo=In",
			module + "#Literals=In",
			module + "#Target=Selected",
			module + "#init@calls.go=In",
		},
		"Target",
	)
	set_hops(&s, 2)
	expect_lines(
		t,
		role_lines(&s),
		{
			module + "#ConcreteCalls=In",
			module + "#DeferAndGo=In",
			module + "#Literals=In",
			module + "#Target=Selected",
			module + "#init@calls.go=In",
		},
		"Target, two hops",
	)
}

@(private = "file")
expect_frame :: proc(
	t: ^testing.T,
	s: ^State,
	want_nodes, want_groups: []i32,
	what: string,
	loc := #caller_location,
) {
	nodes, groups := frame_targets(s)
	defer free_targets(nodes, groups)
	testing.expectf(
		t,
		slice.equal(nodes, want_nodes) && slice.equal(groups, want_groups),
		"%s: frame_targets gives the nodes %v and the groups %v, want %v and %v",
		what,
		nodes,
		groups,
		want_nodes,
		want_groups,
		loc = loc,
	)
}

@(test)
test_the_camera_frames_the_starts_and_the_boxes_with_a_role_of_the_shown_kind :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_mode(&s, .All)

	// The nodes of valid/all-features.jsonl: app 0, app#Run 1, app#Server 2, app#Server.Start 3,
	// app#Store 4, app#Store.Get 5, app/sub/dir 6, its declarations 7 to 11, ext 12.
	// The kind imports: a declaration is framed as its package, as in Phase 2.
	select_node(&s, node_of(t, &g, "app#Run"))
	expect_frame(t, &s, {0}, {}, "imports, a declaration")
	select_node(&s, node_of(t, &g, "app"))
	expect_frame(t, &s, {0, 6, 12}, {}, "imports, a package")

	// The kind calls: the start and everything that has a role, for a declaration as well. Run is
	// hidden, so app stands for it, and Run itself is not a box to frame.
	set_edge_kind(&s, .Calls)
	expect_frame(t, &s, {0, 6, 12}, {}, "calls, a package")
	select_node(&s, node_of(t, &g, "app#Run"))
	expect_frame(t, &s, {0, 6, 12}, {}, "calls, a hidden declaration")
	set_edge_mode(&s, .Module)
	expect_frame(t, &s, {0, 6}, {}, "calls, a hidden declaration, module")
	set_edge_mode(&s, .All)

	// An expanded type, with its method: both start the walks, and Run calls the method.
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app"), true), "app expands")
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app#Server"), true), "Server expands")
	select_node(&s, node_of(t, &g, "app#Server"))
	expect_frame(t, &s, {1, 2, 3, 12}, {}, "calls, an expanded type")
	select_node(&s, node_of(t, &g, "app#Run"))
	expect_frame(
		t,
		&s,
		{1, 3, 4, 6},
		{},
		"calls, a function: the boxes that it calls, Start itself",
	)
	set_edge_kind(&s, .Imports)
	expect_frame(t, &s, {0}, {}, "imports, a visible declaration is framed as its package")
	set_edge_kind(&s, .Calls)

	// A collapsed group is framed with its neighbours, in either kind.
	testing.expect(t, set_expanded(&s, box_of_path(t, &g, "sub/dir"), false), "sub/dir collapses")
	select_group(&s, group_of_path(t, &g, "sub/dir"))
	expect_frame(t, &s, {0, 1}, {1}, "calls, a collapsed group, called by app and by Run")
	set_edge_kind(&s, .Imports)
	expect_frame(t, &s, {0, 12}, {1}, "imports, a collapsed group")
	// A declaration that lies in it is framed as the group that stands for its package.
	select_node(&s, node_of(t, &g, "app/sub/dir#Load"))
	expect_frame(t, &s, {}, {1}, "imports, a declaration in a collapsed group")
	// The group expanded: it alone, as in Phase 2.
	select_group(&s, group_of_path(t, &g, "sub/dir"))
	testing.expect(t, set_expanded(&s, box_of_path(t, &g, "sub/dir"), true), "sub/dir expands")
	expect_frame(t, &s, {}, {1}, "an expanded group")
	set_edge_kind(&s, .Calls)
	expect_frame(t, &s, {}, {1}, "an expanded group, calls")
}

@(test)
test_reveal_expands_what_holds_a_node_or_a_group_and_nothing_else :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	start := box_of_id(t, &g, "app#Server.Start")
	testing.expect(t, !box_visible(&s, start), "a method is hidden at the start")
	testing.expect(t, reveal(&s, node_of(t, &g, "app#Server.Start")), "revealing a method changes")
	// Its type and its package are expanded, and it is visible. Its siblings are visible too.
	testing.expect(t, s.expanded[box_of_id(t, &g, "app#Server")], "the type is expanded")
	testing.expect(t, s.expanded[box_of_id(t, &g, "app")], "the package is expanded")
	testing.expect(t, box_visible(&s, start), "the method is visible")
	testing.expect(t, box_visible(&s, box_of_id(t, &g, "app#Run")), "a sibling of the type shows")
	testing.expect(
		t,
		!box_visible(&s, box_of_id(t, &g, "app#Store.Get")),
		"the other type stays closed",
	)
	testing.expect(t, !s.expanded[box_of_id(t, &g, "app#Store")], "another type is not expanded")
	version := s.version
	testing.expect(
		t,
		!reveal(&s, node_of(t, &g, "app#Server.Start")),
		"revealing again changes nothing",
	)
	testing.expect_value(t, s.version, version)

	// A package, which is visible already, needs nothing; a node that is not there neither.
	testing.expect(t, !reveal(&s, node_of(t, &g, "app")), "a visible package needs nothing")
	testing.expect(t, !reveal(&s, -1), "no node")
	testing.expect(t, !reveal(&s, i32(len(g.snap.nodes))), "a node after the last")
	testing.expect(t, !reveal_group(&s, -1), "no group")
	testing.expect(t, !reveal_group(&s, i32(len(g.groups))), "a group after the last")

	// The directories above are expanded too: collapse the root group, and reveal what is in it.
	root := box_of_path(t, &g, ".")
	testing.expect(t, set_expanded(&s, root, false), "the root group collapses")
	testing.expect(t, !box_visible(&s, start), "the method is hidden again")
	testing.expect(t, reveal(&s, node_of(t, &g, "app#Server.Start")), "revealing changes")
	testing.expect(t, s.expanded[root], "the root group is expanded")
	testing.expect(t, box_visible(&s, start), "the method is visible again")

	// A group: the groups above it, and not itself.
	dir_group := box_of_path(t, &g, "sub/dir")
	testing.expect(t, set_expanded(&s, dir_group, false), "sub/dir collapses")
	testing.expect(t, set_expanded(&s, root, false), "the root group collapses again")
	testing.expect(
		t,
		reveal_group(&s, group_of_path(t, &g, "sub/dir")),
		"revealing a group changes",
	)
	testing.expect(t, s.expanded[root], "the root group is expanded")
	testing.expect(t, !s.expanded[dir_group], "the group itself is as it was")
	testing.expect(t, box_visible(&s, dir_group), "the group is visible")
	testing.expect(t, !reveal_group(&s, group_of_path(t, &g, ".")), "a root group needs nothing")
}

@(test)
test_a_selection_from_a_list_is_revealed_before_it_is_framed :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)
	set_edge_mode(&s, .All)

	// Run is hidden in its collapsed package. Selected from a list, it has its own box at once, so
	// the frame is of Run and the boxes that it calls (Start stands in its collapsed type Server,
	// Get in Store), not of app and app's neighbours, which select_node alone gives.
	run := node_of(t, &g, "app#Run")
	testing.expect(t, !box_visible(&s, box_of_id(t, &g, "app#Run")), "Run is hidden at the start")
	select_revealed(&s, {.Node, run})
	testing.expect_value(t, s.selection, Selection{.Node, run})
	testing.expect(t, s.expanded[box_of_id(t, &g, "app")], "the package of Run is expanded")
	testing.expect(t, box_visible(&s, box_of_id(t, &g, "app#Run")), "Run is visible")
	expect_frame(t, &s, {1, 2, 4, 6}, {}, "Run, revealed")

	// A group in a collapsed root group: the root opens, and the group, which is expanded, is
	// framed alone.
	root := box_of_path(t, &g, ".")
	testing.expect(t, set_expanded(&s, root, false), "the root group collapses")
	dir := group_of_path(t, &g, "sub/dir")
	select_revealed(&s, {.Group, dir})
	testing.expect_value(t, s.selection, Selection{.Group, dir})
	testing.expect(t, s.expanded[root], "the root group is expanded")
	testing.expect(t, box_visible(&s, box_of_path(t, &g, "sub/dir")), "the group is visible")
	expect_frame(t, &s, {}, {dir}, "a group, revealed")

	// Nothing to select clears the selection and expands nothing.
	version := s.structure_version
	select_revealed(&s, {.None, -1})
	testing.expect_value(t, s.selection, Selection{.None, -1})
	testing.expect_value(t, s.structure_version, version)
}

// ---------------------------------------------------------------------------
// The walks over the aggregates, checked on every fixture, every kind, every edge mode, three
// expansions, and every selection against a second way to find the neighbours: a relaxation over
// the aggregates, one hop at a time.

// The distance of every box from the starts, going one way: -1 where the walk does not reach, and
// 0 at a start. Only aggregates between two different boxes lead anywhere.
@(private = "file")
oracle_box_distances :: proc(s: ^State, out: bool) -> []i32 {
	n := graph.box_count(s.g)
	distance := make([]i32, n, context.temp_allocator)
	slice.fill(distance, -1)
	for start in s.starts {
		distance[start] = 0
	}
	for round in 1 ..= int(s.hops) {
		reached := make([dynamic]i32, context.temp_allocator)
		for a in s.aggregates {
			if a.target < 0 || a.source == a.target {
				continue
			}
			from, to := a.source, a.target
			if !out {
				from, to = to, from
			}
			if distance[from] == i32(round - 1) && distance[to] < 0 {
				append(&reached, to)
			}
		}
		for box in reached {
			distance[box] = i32(round)
		}
	}
	return distance
}

@(private = "file")
check_walk :: proc(t: ^testing.T, s: ^State, what: string, loc := #caller_location) {
	g := s.g
	boxes := graph.box_count(g)
	out_distance, in_distance := oracle_box_distances(s, true), oracle_box_distances(s, false)
	selected := s.selection.kind != .None

	if !testing.expectf(
		t,
		len(s.aggregate_drawn) == len(s.aggregates) &&
		len(s.aggregate_highlighted) == len(s.aggregates) &&
		len(s.aggregate_out) == len(s.aggregates),
		"%s: the flags do not match the aggregates",
		what,
		loc = loc,
	) {
		return
	}
	for start in s.starts {
		testing.expectf(
			t,
			box_visible(s, start),
			"%s: the start %s is not visible",
			what,
			box_name(g, start),
			loc = loc,
		)
	}
	for box in 0 ..< boxes {
		role := role_of(s, i32(box))
		want := Role.None
		if !slice.contains(s.starts[:], i32(box)) {
			switch {
			case in_distance[box] >= 0 && neighbour_shown(s, i32(box)):
				want = .In
			case out_distance[box] >= 0 && neighbour_shown(s, i32(box)):
				want = .Out
			}
		}
		if want != .None || role == .Out || role == .In {
			testing.expectf(
				t,
				role == want,
				"%s: the role of %s is %v, want %v",
				what,
				box_name(g, i32(box)),
				role,
				want,
				loc = loc,
			)
		}
		if role != .None {
			testing.expectf(
				t,
				selected,
				"%s: %s has the role %v with no selection",
				what,
				box_name(g, i32(box)),
				role,
				loc = loc,
			)
		}
	}
	for a, i in s.aggregates {
		has_target := a.target >= 0
		drawn := false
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
		highlighted, out := false, false
		if drawn && len(s.starts) > 0 {
			if has_target {
				out_side := out_distance[a.source] >= 0 && out_distance[a.source] < s.hops
				in_side := in_distance[a.target] >= 0 && in_distance[a.target] < s.hops
				highlighted = out_side || in_side
				out = out_side && (out_distance[a.source] == 0 || !in_side)
			} else {
				highlighted = out_distance[a.source] == 0
				out = highlighted
			}
		}
		if s.aggregate_drawn[i] != drawn ||
		   s.aggregate_highlighted[i] != highlighted ||
		   s.aggregate_out[i] != out {
			testing.expectf(
				t,
				false,
				"%s: the aggregate %d (%s) is drawn %v, highlighted %v, out %v, want %v, %v, %v",
				what,
				i,
				aggregate_lines(s)[i],
				s.aggregate_drawn[i],
				s.aggregate_highlighted[i],
				s.aggregate_out[i],
				drawn,
				highlighted,
				out,
				loc = loc,
			)
		}
		testing.expectf(
			t,
			(!s.aggregate_out[i] || s.aggregate_highlighted[i]) &&
			(!s.aggregate_highlighted[i] || s.aggregate_drawn[i]),
			"%s: the aggregate %d is out without being highlighted, or highlighted without being drawn",
			what,
			i,
			loc = loc,
		)
	}
}

@(test)
test_the_roles_and_flags_over_the_aggregates_agree_with_a_walk_of_their_own_everywhere :: proc(
	t: ^testing.T,
) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		s := make_state(&g)
		defer destroy_state(&s)
		// The expansions: the one of the start, everything expanded, and only the root groups.
		for expansion in 0 ..< 3 {
			for box in 0 ..< graph.box_count(&g) {
				switch expansion {
				case 0:
					set_expanded(&s, i32(box), box < len(g.groups))
				case 1:
					set_expanded(&s, i32(box), true)
				case 2:
					set_expanded(&s, i32(box), false)
				}
			}
			for kind in snapshot.Edge_Kind {
				set_edge_kind(&s, kind)
				for mode in Edge_Mode {
					set_edge_mode(&s, mode)
					for hops in ([?]i32{1, 2}) {
						set_hops(&s, hops)
						what := fmt.tprintf(
							"%s, expansion %d, %v, %v, %d hops",
							rel,
							expansion,
							kind,
							mode,
							hops,
						)
						check_walk(t, &s, what)
						for node in 0 ..< len(g.snap.nodes) {
							select_node(&s, i32(node))
							check_walk(t, &s, fmt.tprintf("%s, %s", what, g.snap.nodes[node].id))
							testing.expectf(
								t,
								s.node_role[node] == .Selected,
								"%s: the selected node %s has the role %v",
								what,
								g.snap.nodes[node].id,
								s.node_role[node],
							)
						}
						for group in 0 ..< len(g.groups) {
							select_group(&s, i32(group))
							check_walk(
								t,
								&s,
								fmt.tprintf("%s, group %s", what, g.groups[group].path),
							)
							testing.expectf(
								t,
								s.group_role[group] == .Selected,
								"%s: the selected group %s has the role %v",
								what,
								g.groups[group].path,
								s.group_role[group],
							)
						}
						clear_selection(&s)
						check_walk(t, &s, what)
						free_all(context.temp_allocator)
					}
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Phase 4 (validation on real projects): the whole expansion at once.

// One flag for each box of a graph, every one set to `value`, in the temporary allocator.
@(private = "file")
flags_of :: proc(g: ^graph.Graph, value: bool) -> []bool {
	flags := make([]bool, graph.box_count(g), context.temp_allocator)
	slice.fill(flags, value)
	return flags
}

@(test)
test_set_expansion_with_every_flag_shows_every_box_and_the_aggregates_are_the_edges :: proc(
	t: ^testing.T,
) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		s := make_state(&g)
		defer destroy_state(&s)
		defer free_all(context.temp_allocator)

		testing.expectf(
			t,
			set_expansion(&s, flags_of(&g, true)),
			"%s: the full expansion changes the start",
			rel,
		)
		// Every box is visible, and the flag of a box is true exactly when the box can expand: a
		// declaration without methods and a method cannot.
		for box in 0 ..< graph.box_count(&g) {
			testing.expectf(
				t,
				box_visible(&s, i32(box)),
				"%s: %s is hidden in the full expansion",
				rel,
				box_name(&g, i32(box)),
			)
			testing.expectf(
				t,
				s.expanded[box] == graph.can_expand(&g, i32(box)),
				"%s: the flag of %s is %v, but can_expand says %v",
				rel,
				box_name(&g, i32(box)),
				s.expanded[box],
				graph.can_expand(&g, i32(box)),
			)
			testing.expectf(
				t,
				s.shown.rep[box] == i32(box),
				"%s: %s is shown as the box %d",
				rel,
				box_name(&g, i32(box)),
				s.shown.rep[box],
			)
		}

		// With every box visible, each edge of a kind is an aggregate of its own, between the boxes
		// of its two ends.
		for kind in Edge_Kind {
			set_edge_kind(&s, kind)
			testing.expect_value(t, len(s.aggregates), g.counts.edges[kind])
			held := make([]int, len(g.snap.edges), context.temp_allocator)
			for a in s.aggregates {
				testing.expect_value(t, a.kind, kind)
				if !testing.expectf(
					t,
					len(a.edges) == 1,
					"%s, %v: the aggregate from %s to %d holds %d edges",
					rel,
					kind,
					box_name(&g, a.source),
					a.target,
					len(a.edges),
				) {
					continue
				}
				edge := g.snap.edges[a.edges[0]]
				held[a.edges[0]] += 1
				testing.expect_value(t, a.source, graph.box_of_node(&g, edge.source))
				want_target := i32(-1)
				if edge.target >= 0 {
					want_target = graph.box_of_node(&g, edge.target)
				}
				testing.expect_value(t, a.target, want_target)
				testing.expect_value(t, a.sites, len(edge.sites))
			}
			for edge, i in g.snap.edges {
				testing.expectf(
					t,
					held[i] == (1 if edge.kind == kind else 0),
					"%s, %v: the edge %d is held by %d aggregates",
					rel,
					kind,
					i,
					held[i],
				)
			}
		}
	}
}

@(test)
test_set_expansion_with_a_type_collapsed_joins_the_calls_to_its_methods :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)

	// ConcreteCalls calls three methods of T: Pointer, ThroughAlias, and Value.
	source := box_of_id(t, &g, "go:example.com/calls#ConcreteCalls")
	type_box := box_of_id(t, &g, "go:example.com/calls#T")
	methods := [?]i32 {
		box_of_id(t, &g, "go:example.com/calls#T.Pointer"),
		box_of_id(t, &g, "go:example.com/calls#T.ThroughAlias"),
		box_of_id(t, &g, "go:example.com/calls#T.Value"),
	}
	calls_from_source :: proc(s: ^State, source: i32) -> []graph.Aggregate {
		list := make([dynamic]graph.Aggregate, context.temp_allocator)
		for a in s.aggregates {
			if a.source == source && a.target >= 0 {
				append(&list, a)
			}
		}
		return list[:]
	}

	// In the full expansion the methods are boxes, and each call is an aggregate of its own.
	full := flags_of(&g, true)
	testing.expect(t, set_expansion(&s, full), "the full expansion changes the start")
	split := calls_from_source(&s, source)
	for method in methods {
		count := 0
		for a in split {
			if a.target == method {
				count += 1
				testing.expect_value(t, len(a.edges), 1)
			}
		}
		testing.expectf(
			t,
			count == 1,
			"%s: %d aggregates to it, want 1",
			box_name(&g, method),
			count,
		)
	}
	for a in split {
		testing.expectf(
			t,
			a.target != type_box,
			"an aggregate ends at T while its methods are boxes",
		)
	}

	// With T collapsed in an otherwise full expansion, the three calls are one aggregate to T.
	collapsed := slice.clone(full, context.temp_allocator)
	collapsed[type_box] = false
	testing.expect(t, set_expansion(&s, collapsed), "collapsing T changes the expansion")
	testing.expect(t, !box_visible(&s, methods[0]), "the methods of T are hidden")
	joined := calls_from_source(&s, source)
	found := false
	for a in joined {
		for method in methods {
			testing.expectf(t, a.target != method, "an aggregate still ends at a hidden method")
		}
		if a.target == type_box {
			testing.expectf(t, !found, "two aggregates from ConcreteCalls to T")
			found = true
			testing.expect_value(t, len(a.edges), 3)
			sites := 0
			for edge in a.edges {
				sites += len(g.snap.edges[edge].sites)
			}
			testing.expect_value(t, a.sites, sites)
			testing.expect_value(t, a.class, graph.Call_Class.Concrete)
		}
	}
	testing.expect(t, found, "no aggregate joins the calls to the methods of T")
	testing.expect_value(t, len(joined), len(split) - 2)

	// The full expansion again splits them.
	testing.expect(t, set_expansion(&s, full), "the full expansion again changes it")
	again := calls_from_source(&s, source)
	testing.expect_value(t, len(again), len(split))
	for a in again {
		testing.expectf(t, a.target != type_box, "T is a target while it is expanded")
		testing.expect_value(t, len(a.edges), 1)
	}
}

@(test)
test_the_flags_of_a_state_give_back_its_shown_boxes_and_aggregates :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		defer free_all(context.temp_allocator)

		// A state whose expansion was made one box at a time: every package and type that holds
		// something is open, and the first directory is closed.
		reference := make_state(&g)
		defer destroy_state(&reference)
		for box in len(g.groups) ..< graph.box_count(&g) {
			set_expanded(&reference, i32(box), true)
		}
		set_expanded(&reference, 0, false)

		for kind in Edge_Kind {
			set_edge_kind(&reference, kind)
			for start in 0 ..< 2 {
				// From the start, and from the full expansion.
				s := make_state(&g)
				defer destroy_state(&s)
				set_edge_kind(&s, kind)
				if start == 1 {
					set_expansion(&s, flags_of(&g, true))
				}
				what := fmt.tprintf("%s, %v, from %d", rel, kind, start)
				testing.expectf(
					t,
					set_expansion(&s, reference.expanded),
					"%s: the flags changed nothing",
					what,
				)
				testing.expectf(
					t,
					slice.equal(s.expanded, reference.expanded),
					"%s: the flags are not the reference's",
					what,
				)
				testing.expectf(
					t,
					slice.equal(s.shown.visible, reference.shown.visible),
					"%s: the visible boxes differ",
					what,
				)
				testing.expectf(
					t,
					slice.equal(s.shown.rep, reference.shown.rep),
					"%s: the representatives differ",
					what,
				)
				expect_lines(t, aggregate_lines(&s), aggregate_lines(&reference), what)
				// The flags of a state that is already there change nothing.
				testing.expectf(
					t,
					!set_expansion(&s, reference.expanded),
					"%s: the same flags changed it",
					what,
				)
			}
		}

		// The flags of make_state give its own boxes and aggregates back.
		start_state := make_state(&g)
		defer destroy_state(&start_state)
		round := make_state(&g)
		defer destroy_state(&round)
		set_expansion(&round, flags_of(&g, true))
		testing.expect(
			t,
			set_expansion(&round, start_state.expanded),
			"the start's flags change it",
		)
		testing.expect(t, slice.equal(round.shown.visible, start_state.shown.visible), rel)
		testing.expect(t, slice.equal(round.shown.rep, start_state.shown.rep), rel)
		expect_lines(t, aggregate_lines(&round), aggregate_lines(&start_state), rel)
	}
}

@(test)
test_a_call_of_set_expansion_is_one_step_of_the_structure_version :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	start := slice.clone(s.expanded, context.temp_allocator)
	full := flags_of(&g, true)

	steps, version := s.structure_version, s.version
	testing.expect(t, set_expansion(&s, full), "the full expansion changes the start")
	testing.expect_value(t, s.structure_version, steps + 1)
	testing.expect_value(t, s.version, version + 1)

	// The same flags again change nothing, and count nothing, as set_expanded does for a box
	// that is as asked.
	testing.expect(t, !set_expansion(&s, full), "the same flags changed it")
	testing.expect_value(t, s.structure_version, steps + 1)
	testing.expect_value(t, s.version, version + 1)

	testing.expect(t, set_expansion(&s, start), "the start's flags change it")
	testing.expect_value(t, s.structure_version, steps + 2)
	testing.expect_value(t, s.version, version + 2)

	// One box at a time takes a step for each box that changes. Expanding every package and type
	// that holds something is more than one.
	changing := 0
	for box in 0 ..< graph.box_count(&g) {
		if graph.can_expand(&g, i32(box)) && !s.expanded[box] {
			changing += 1
		}
	}
	testing.expect(t, changing > 1, "the fixture has more than one box to expand")
	before := s.structure_version
	for box in 0 ..< graph.box_count(&g) {
		set_expanded(&s, i32(box), true)
	}
	testing.expect_value(t, s.structure_version, before + changing)
}

@(test)
test_set_expansion_refuses_a_slice_that_is_not_one_flag_per_box :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)
	before := slice.clone(s.expanded, context.temp_allocator)
	steps, version := s.structure_version, s.version
	boxes := graph.box_count(&g)

	for length in ([?]int{0, 1, boxes - 1, boxes + 1, 2 * boxes}) {
		flags := make([]bool, length, context.temp_allocator)
		slice.fill(flags, true)
		testing.expectf(
			t,
			!set_expansion(&s, flags),
			"%d flags were accepted for %d boxes",
			length,
			boxes,
		)
		testing.expectf(
			t,
			slice.equal(s.expanded, before),
			"%d flags changed the expansion",
			length,
		)
		testing.expect_value(t, s.structure_version, steps)
		testing.expect_value(t, s.version, version)
	}
	testing.expect(t, !set_expansion(&s, nil), "no flags were accepted")
	testing.expect(t, slice.equal(s.expanded, before), "no flags changed the expansion")
	testing.expect_value(t, s.structure_version, steps)
}

@(test)
test_set_expansion_reads_the_flag_of_a_box_that_cannot_expand_as_false :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	// A start's flags with only the boxes that cannot expand set: nothing changes.
	flags := slice.clone(s.expanded, context.temp_allocator)
	leaves := 0
	for box in 0 ..< graph.box_count(&g) {
		if !graph.can_expand(&g, i32(box)) {
			flags[box] = true
			leaves += 1
		}
	}
	testing.expect(t, leaves > 0, "the fixture has boxes that cannot expand")
	steps, version := s.structure_version, s.version
	testing.expect(
		t,
		!set_expansion(&s, flags),
		"the flags of boxes that cannot expand changed it",
	)
	testing.expect_value(t, s.structure_version, steps)
	testing.expect_value(t, s.version, version)
	for box in 0 ..< graph.box_count(&g) {
		if !graph.can_expand(&g, i32(box)) {
			testing.expectf(t, !s.expanded[box], "%s is expanded", box_name(&g, i32(box)))
		}
	}
}
