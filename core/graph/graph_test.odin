package graph

import "../snapshot"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

// Odin compiles a package's _test.odin files into the package itself, so
// everything here that is not a test is @(private), and importers do not see
// it.

// The repository's snapshot fixtures. #directory is the absolute directory of
// this file, so the tests find them from any working directory.
@(private)
FIXTURES :: #directory + "../../fixtures/snapshots/"

// Reads and validates a fixture and builds its graph. The graph owns the
// snapshot, so destroy(&g) frees both.
@(private)
load_fixture :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (g: Graph, ok: bool) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	s, err, file_err, read_ok := snapshot.load_file(path)
	if !read_ok {
		testing.expectf(
			t,
			false,
			"%s: line %d: %s: %s (file error %v)",
			rel,
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			file_err,
			loc = loc,
		)
		return
	}
	return build(s), true
}

// The index of the node with this ID, by a scan: the oracle that find_node is
// compared with, and the way the index tests locate a node, so that they do not
// depend on find_node.
@(private)
index_of :: proc(g: ^Graph, id: string) -> i32 {
	for node, i in g.snap.nodes {
		if node.id == id {
			return i32(i)
		}
	}
	return -1
}

// The list of a per-node table, or nil when the table is shorter than the
// graph (a graph that builds nothing), so that a test fails on its assertions
// instead of an index check.
@(private)
list_at :: proc(lists: [][]i32, i: i32) -> []i32 {
	if i < 0 || int(i) >= len(lists) {
		return nil
	}
	return lists[i]
}

// The IDs of the nodes that a list names.
@(private)
ids_of :: proc(g: ^Graph, list: []i32) -> []string {
	ids := make([]string, len(list), context.temp_allocator)
	for n, k in list {
		ids[k] = "<invalid node>"
		if n >= 0 && int(n) < len(g.snap.nodes) {
			ids[k] = g.snap.nodes[n].id
		}
	}
	return ids
}

@(private)
expect_ids :: proc(
	t: ^testing.T,
	what: string,
	got: []string,
	want: []string,
	loc := #caller_location,
) -> bool {
	return testing.expectf(
		t,
		slice.equal(got, want),
		"%s is %q, want %q",
		what,
		got,
		want,
		loc = loc,
	)
}

// `lists[node]` as IDs, for the node with this ID.
@(private)
expect_node_list :: proc(
	t: ^testing.T,
	g: ^Graph,
	lists: [][]i32,
	what: string,
	id: string,
	want: []string,
	loc := #caller_location,
) -> bool {
	n := index_of(g, id)
	if !testing.expectf(t, n >= 0, "no node %q in the snapshot", id, loc = loc) {
		return false
	}
	return expect_ids(
		t,
		fmt.tprintf("%s of %s", what, id),
		ids_of(g, list_at(lists, n)),
		want,
		loc = loc,
	)
}

// An edge as text: its kind, its source and its target ("?" when unresolved).
@(private)
edge_text :: proc(g: ^Graph, e: i32) -> string {
	if e < 0 || int(e) >= len(g.snap.edges) {
		return "<invalid edge>"
	}
	edge := g.snap.edges[e]
	kind := "imports" if edge.kind == .Imports else "calls"
	target := "?" if edge.target < 0 else g.snap.nodes[edge.target].id
	return fmt.tprintf("%s %s -> %s", kind, g.snap.nodes[edge.source].id, target)
}

@(private)
expect_edge_list :: proc(
	t: ^testing.T,
	g: ^Graph,
	lists: [][]i32,
	what: string,
	id: string,
	want: []string,
	loc := #caller_location,
) -> bool {
	n := index_of(g, id)
	if !testing.expectf(t, n >= 0, "no node %q in the snapshot", id, loc = loc) {
		return false
	}
	list := list_at(lists, n)
	got := make([]string, len(list), context.temp_allocator)
	for e, k in list {
		got[k] = edge_text(g, e)
	}
	return expect_ids(t, fmt.tprintf("%s of %s", what, id), got, want, loc = loc)
}

@(test)
test_find_node_agrees_with_a_scan :: proc(t: ^testing.T) {
	for rel in ([]string{"valid/all-features.jsonl", "golden/basic.jsonl", "valid/minimal.jsonl"}) {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer destroy(&g)

		// Every node is found at its own index.
		for node, i in g.snap.nodes {
			index, found := find_node(&g, node.id)
			if !testing.expectf(
				t,
				found && index == i32(i),
				"%s: find_node(%q) is (%d, %v), want (%d, true)",
				rel,
				node.id,
				index,
				found,
				i,
			) {
				break
			}
		}

		// An ID that no node has is reported as missing: the empty ID, IDs
		// before, between, and after the nodes' IDs, and prefixes and
		// extensions of them.
		missing := make([dynamic]string, context.temp_allocator)
		append(&missing, "", " ", "\x7f", "~", "zzz", "go:", "app#")
		for node in g.snap.nodes {
			append(&missing, node.id[:len(node.id) - 1])
			append(&missing, strings.concatenate({node.id, "\x01"}, context.temp_allocator))
			append(&missing, strings.concatenate({node.id, "~"}, context.temp_allocator))
		}
		for id in missing {
			want := index_of(&g, id)
			index, found := find_node(&g, id)
			if !testing.expectf(
				t,
				found == (want >= 0) && index == want,
				"%s: find_node(%q) is (%d, %v), want (%d, %v)",
				rel,
				id,
				index,
				found,
				want,
				want >= 0,
			) {
				break
			}
		}
	}
}

@(test)
test_children_are_sorted_by_id :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	if !testing.expect_value(t, len(g.children), len(g.snap.nodes)) {
		return
	}

	expect_node_list(t, &g, g.children, "children", "app", {"app#Run", "app#Server", "app#Store"})
	expect_node_list(t, &g, g.children, "children", "app#Server", {"app#Server.Start"})
	expect_node_list(t, &g, g.children, "children", "app#Store", {"app#Store.Get"})
	expect_node_list(
		t,
		&g,
		g.children,
		"children",
		"app/sub/dir",
		{
			"app/sub/dir#Load",
			"app/sub/dir#Nihongo",
			"app/sub/dir#Size",
			"app/sub/dir#cafe",
			"app/sub/dir#clef",
		},
	)
	expect_node_list(t, &g, g.children, "children", "ext", {"ext#Client"})
	expect_node_list(t, &g, g.children, "children", "ext#Client", {"ext#Client.Do"})
	expect_node_list(t, &g, g.children, "children", "app#Run", {})
	expect_node_list(t, &g, g.children, "children", "app#Server.Start", {})

	// Every node's children are the nodes that name it as their parent, in
	// ID order, in both fixtures.
	for rel in ([]string{"valid/all-features.jsonl", "golden/basic.jsonl"}) {
		h, loaded := load_fixture(t, rel)
		if !loaded {
			continue
		}
		defer destroy(&h)
		if !testing.expect_value(t, len(h.children), len(h.snap.nodes)) {
			continue
		}
		total := 0
		for list, i in h.children {
			for c, k in list {
				total += 1
				testing.expectf(
					t,
					h.snap.nodes[c].parent == i32(i) && (k == 0 || list[k - 1] < c),
					"%s: node %d is listed under %d out of order or without that parent",
					rel,
					c,
					i,
				)
			}
		}
		packages := 0
		for node in h.snap.nodes {
			if node.kind == .Package {
				packages += 1
			}
		}
		testing.expect_value(t, total, len(h.snap.nodes) - packages)
	}
}

@(test)
test_edge_indexes_hold_every_edge_once :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	if !testing.expect_value(t, len(g.out_edges), len(g.snap.nodes)) ||
	   !testing.expect_value(t, len(g.in_edges), len(g.snap.nodes)) {
		return
	}

	expect_edge_list(
		t,
		&g,
		g.out_edges,
		"out_edges",
		"app",
		{"calls app -> app/sub/dir#Load", "imports app -> app/sub/dir", "imports app -> ext"},
	)
	// The unresolved edge comes first (an absent target sorts first).
	expect_edge_list(
		t,
		&g,
		g.out_edges,
		"out_edges",
		"app#Run",
		{
			"calls app#Run -> ?",
			"calls app#Run -> app#Server.Start",
			"calls app#Run -> app#Store.Get",
			"calls app#Run -> app/sub/dir#Load",
		},
	)
	expect_edge_list(
		t,
		&g,
		g.out_edges,
		"out_edges",
		"app/sub/dir",
		{"imports app/sub/dir -> ext"},
	)
	expect_edge_list(t, &g, g.out_edges, "out_edges", "ext", {})
	expect_edge_list(
		t,
		&g,
		g.in_edges,
		"in_edges",
		"ext",
		{"imports app -> ext", "imports app/sub/dir -> ext"},
	)
	expect_edge_list(t, &g, g.in_edges, "in_edges", "app/sub/dir", {"imports app -> app/sub/dir"})
	expect_edge_list(
		t,
		&g,
		g.in_edges,
		"in_edges",
		"app/sub/dir#Load",
		{"calls app -> app/sub/dir#Load", "calls app#Run -> app/sub/dir#Load"},
	)
	expect_edge_list(t, &g, g.in_edges, "in_edges", "app", {})

	// Each edge is in the out list of its source, and in the in list of its
	// target unless it is unresolved; the lists are in edge order.
	out_total, in_total := 0, 0
	for list in g.out_edges {
		out_total += len(list)
	}
	for list in g.in_edges {
		in_total += len(list)
	}
	testing.expect_value(t, out_total, len(g.snap.edges))
	testing.expect_value(t, in_total, len(g.snap.edges) - 1)
	for edge, e in g.snap.edges {
		out := list_at(g.out_edges, edge.source)
		testing.expectf(
			t,
			slice.contains(out, i32(e)),
			"edge %d (%s) is not in the out list of its source",
			e,
			edge_text(&g, i32(e)),
		)
		in_list := list_at(g.in_edges, edge.target)
		testing.expectf(
			t,
			slice.contains(in_list, i32(e)) == (edge.target >= 0),
			"edge %d (%s): in the in list of its target is not %v",
			e,
			edge_text(&g, i32(e)),
			edge.target >= 0,
		)
	}
	for lists in ([][][]i32{g.out_edges, g.in_edges}) {
		for list in lists {
			testing.expect(t, slice.is_sorted(list), "an edge list is not in edge order")
		}
	}
}

@(test)
test_every_node_has_its_package :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	if !testing.expect_value(t, len(g.package_of), len(g.snap.nodes)) {
		return
	}

	want_package := [][2]string {
		{"app", "app"},
		{"app#Run", "app"},
		{"app#Server", "app"},
		{"app#Server.Start", "app"},
		{"app#Store.Get", "app"},
		{"app/sub/dir", "app/sub/dir"},
		{"app/sub/dir#Size", "app/sub/dir"},
		{"ext", "ext"},
		{"ext#Client", "ext"},
		{"ext#Client.Do", "ext"},
	}
	for pair in want_package {
		id, want := pair[0], pair[1]
		n := index_of(&g, id)
		if !testing.expectf(t, n >= 0, "no node %q", id) {
			continue
		}
		got := ids_of(&g, {g.package_of[n]})
		expect_ids(t, fmt.tprintf("package_of %s", id), got, {want})
	}

	// For every node, in both fixtures: the package at the top of the parent
	// chain, which is the node itself for a package.
	for rel in ([]string{"valid/all-features.jsonl", "golden/basic.jsonl"}) {
		h, loaded := load_fixture(t, rel)
		if !loaded {
			continue
		}
		defer destroy(&h)
		if !testing.expect_value(t, len(h.package_of), len(h.snap.nodes)) {
			continue
		}
		for _, i in h.snap.nodes {
			top := i32(i)
			for h.snap.nodes[top].parent >= 0 {
				top = h.snap.nodes[top].parent
			}
			if !testing.expectf(
				t,
				h.package_of[i] == top,
				"%s: package_of[%d] is %d, want %d",
				rel,
				i,
				h.package_of[i],
				top,
			) {
				break
			}
		}
	}
}

@(test)
test_import_adjacency_lists_packages_only :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	if !testing.expect_value(t, len(g.imports_out), len(g.snap.nodes)) ||
	   !testing.expect_value(t, len(g.imports_in), len(g.snap.nodes)) {
		return
	}

	// The calls edge from the package app to app/sub/dir#Load is not an import.
	expect_node_list(t, &g, g.imports_out, "imports_out", "app", {"app/sub/dir", "ext"})
	expect_node_list(t, &g, g.imports_out, "imports_out", "app/sub/dir", {"ext"})
	expect_node_list(t, &g, g.imports_out, "imports_out", "ext", {})
	expect_node_list(t, &g, g.imports_out, "imports_out", "app#Run", {})
	expect_node_list(t, &g, g.imports_in, "imports_in", "ext", {"app", "app/sub/dir"})
	expect_node_list(t, &g, g.imports_in, "imports_in", "app/sub/dir", {"app"})
	expect_node_list(t, &g, g.imports_in, "imports_in", "app", {})
	expect_node_list(t, &g, g.imports_in, "imports_in", "app/sub/dir#Load", {})

	b, loaded := load_fixture(t, "golden/basic.jsonl")
	if !loaded {
		return
	}
	defer destroy(&b)
	if !testing.expect_value(t, len(b.imports_out), len(b.snap.nodes)) ||
	   !testing.expect_value(t, len(b.imports_in), len(b.snap.nodes)) {
		return
	}
	expect_node_list(
		t,
		&b,
		b.imports_out,
		"imports_out",
		"go:example.com/basic",
		{
			"go:embed",
			"go:example.com/basic/internal/util",
			"go:example.com/basic/shapes",
			"go:example.com/dep",
			"go:fmt",
			"go:strings",
			"go:unsafe",
		},
	)
	expect_node_list(
		t,
		&b,
		b.imports_in,
		"imports_in",
		"go:strings",
		{"go:example.com/basic", "go:example.com/basic/internal/util"},
	)
	expect_node_list(
		t,
		&b,
		b.imports_in,
		"imports_in",
		"go:example.com/basic",
		{"go:example.com/basic/cmd/tool"},
	)
	total := 0
	for list in b.imports_out {
		total += len(list)
	}
	testing.expect_value(t, total, 10)
}

@(test)
test_destroy_leaves_a_zero_graph :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	destroy(&g)
	testing.expect_value(t, len(g.snap.nodes), 0)
	testing.expect_value(t, len(g.children), 0)
	testing.expect_value(t, len(g.groups), 0)
	testing.expect_value(t, g.counts, Counts{})
	// A zero graph, as destroy leaves it, can be destroyed again.
	destroy(&g)
	empty: Graph
	destroy(&empty)
}

@(test)
test_counts_and_incompleteness :: proc(t: ^testing.T) {
	// all-features.jsonl: three packages (two in the module, one external),
	// four types, one interface, four functions, three methods; three imports
	// edges, six calls edges (one unresolved, one from a package); five error
	// diagnostics and four warnings.
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	testing.expect_value(t, g.counts.nodes[.Package], 3)
	testing.expect_value(t, g.counts.nodes[.Type], 4)
	testing.expect_value(t, g.counts.nodes[.Interface], 1)
	testing.expect_value(t, g.counts.nodes[.Function], 4)
	testing.expect_value(t, g.counts.nodes[.Method], 3)
	testing.expect_value(t, g.counts.module_packages, 2)
	testing.expect_value(t, g.counts.external_packages, 1)
	testing.expect_value(t, g.counts.edges[.Imports], 3)
	testing.expect_value(t, g.counts.edges[.Calls], 6)
	testing.expect_value(t, g.counts.errors, 5)
	testing.expect_value(t, g.counts.warnings, 4)
	testing.expect_value(t, g.incomplete, true)

	// golden/basic.jsonl: ten packages (four in the module, six external),
	// five types, five interfaces, sixteen functions (four of them external, the
	// targets of calls), ten methods; ten imports edges and nine calls edges
	// (eight established, one unresolved); five warnings and no error.
	b, loaded := load_fixture(t, "golden/basic.jsonl")
	if !loaded {
		return
	}
	defer destroy(&b)
	testing.expect_value(t, b.counts.nodes[.Package], 10)
	testing.expect_value(t, b.counts.nodes[.Type], 5)
	testing.expect_value(t, b.counts.nodes[.Interface], 5)
	testing.expect_value(t, b.counts.nodes[.Function], 16)
	testing.expect_value(t, b.counts.nodes[.Method], 10)
	testing.expect_value(t, b.counts.module_packages, 4)
	testing.expect_value(t, b.counts.external_packages, 6)
	testing.expect_value(t, b.counts.edges[.Imports], 10)
	testing.expect_value(t, b.counts.edges[.Calls], 9)
	testing.expect_value(t, b.counts.errors, 0)
	testing.expect_value(t, b.counts.warnings, 5)
	testing.expect_value(t, b.incomplete, false)

	// An empty snapshot: all zero, complete.
	m, minimal := load_fixture(t, "valid/minimal.jsonl")
	if !minimal {
		return
	}
	defer destroy(&m)
	testing.expect_value(t, m.counts, Counts{})
	testing.expect_value(t, m.incomplete, false)
}

// ---------------------------------------------------------------------------
// Directory groups.

// One group as text: its fields and the IDs of its packages.
@(private)
describe_group :: proc(g: ^Graph, i: int) -> string {
	group := g.groups[i]
	return fmt.tprintf(
		"%d path=%q label=%q parent=%d depth=%d external=%t groups=%v packages=%q",
		i,
		group.path,
		group.label,
		group.parent,
		group.depth,
		group.external,
		group.groups,
		ids_of(g, group.packages),
	)
}

// What a group should be, in the form that describe_group prints.
@(private)
Want_Group :: struct {
	path, label:   string,
	parent, depth: i32,
	external:      bool,
	groups:        []i32,
	packages:      []string,
}

@(private)
expect_groups :: proc(
	t: ^testing.T,
	g: ^Graph,
	want: []Want_Group,
	roots: []i32,
	loc := #caller_location,
) -> bool {
	if !testing.expectf(
		t,
		len(g.groups) == len(want),
		"%d groups, want %d",
		len(g.groups),
		len(want),
		loc = loc,
	) {
		return false
	}
	ok := true
	for w, i in want {
		got := describe_group(g, i)
		expected := fmt.tprintf(
			"%d path=%q label=%q parent=%d depth=%d external=%t groups=%v packages=%q",
			i,
			w.path,
			w.label,
			w.parent,
			w.depth,
			w.external,
			w.groups,
			w.packages,
		)
		ok &= testing.expectf(t, got == expected, "group %s, want %s", got, expected, loc = loc)
	}
	ok &= testing.expectf(
		t,
		slice.equal(g.roots, roots),
		"roots are %v, want %v",
		g.roots,
		roots,
		loc = loc,
	)
	return ok
}

// The group of each node that `want` lists, and -1 for every other node.
@(private)
expect_group_of :: proc(
	t: ^testing.T,
	g: ^Graph,
	want: []Want_Node_Value,
	loc := #caller_location,
) -> bool {
	return expect_node_values(t, g, "group_of", g.group_of, want, loc)
}

// Module packages and their directories, as the directory groups tests use
// them: the root package, a directory with a package that also has a group
// below it, a chain of directories without packages that is merged, siblings
// in one directory, and external packages.
@(private)
NESTED_PACKAGES :: [][2]string {
	{"app", "."},
	{"tool", "cmd/tool"},
	{"tool2", "cmd/tool"},
	{"other", "cmd/other"},
	{"aaa", "cmd/other"},
	{"deep", "cmd/tool/deep/er"},
	{"ab", "internal/a/b"},
	{"ac", "internal/a/c"},
	{"shapes", "shapes"},
	{"sub", "shapes/sub"},
}

@(private)
nested_graph :: proc(t: ^testing.T, reversed: bool) -> (g: Graph, ok: bool) {
	s: Stream
	packages := NESTED_PACKAGES
	externals := []string{"ext/y", "ext/x"}
	for i in 0 ..< len(packages) {
		pair := packages[len(packages) - 1 - i] if reversed else packages[i]
		add_package(&s, pair[0], pair[1])
	}
	for i in 0 ..< len(externals) {
		add_external(&s, externals[len(externals) - 1 - i] if reversed else externals[i])
	}
	add_decl(&s, "app#F", "F", "function", "app")
	return stream_graph(t, &s)
}

@(test)
test_groups_nest_packages_by_directory :: proc(t: ^testing.T) {
	// The records are written in two orders, which must not matter.
	for reversed in ([]bool{false, true}) {
		g, ok := nested_graph(t, reversed)
		if !ok {
			return
		}
		defer destroy(&g)

		// "internal" and "cmd/tool/deep" hold no package and have one group
		// below them, so "internal/a" and "cmd/tool/deep/er" stand for them.
		want := []Want_Group {
			{".", ".", -1, 0, false, {1, 5, 8}, {"app"}},
			{"cmd", "cmd", 0, 1, false, {2, 3}, {}},
			{"cmd/other", "other", 1, 2, false, {}, {"aaa", "other"}},
			{"cmd/tool", "tool", 1, 2, false, {4}, {"tool", "tool2"}},
			{"cmd/tool/deep/er", "deep/er", 3, 3, false, {}, {"deep"}},
			{"internal/a", "internal/a", 0, 1, false, {6, 7}, {}},
			{"internal/a/b", "b", 5, 2, false, {}, {"ab"}},
			{"internal/a/c", "c", 5, 2, false, {}, {"ac"}},
			{"shapes", "shapes", 0, 1, false, {9}, {"shapes"}},
			{"shapes/sub", "sub", 8, 2, false, {}, {"sub"}},
			{"", "external", -1, 0, true, {}, {"ext/x", "ext/y"}},
		}
		if !expect_groups(t, &g, want, {0, 10}) {
			return
		}
		expect_group_of(
			t,
			&g,
			{
				{"app", 0},
				{"aaa", 2},
				{"other", 2},
				{"tool", 3},
				{"tool2", 3},
				{"deep", 4},
				{"ab", 6},
				{"ac", 7},
				{"shapes", 8},
				{"sub", 9},
				{"ext/x", 10},
				{"ext/y", 10},
			},
		)
	}
}

@(test)
test_groups_merge_a_directory_without_packages_that_has_one_group_below :: proc(t: ^testing.T) {
	Case :: struct {
		dirs:  []string, // the directory of package p0, p1, ...
		want:  []Want_Group,
		roots: []i32,
	}
	cases := []Case {
		// No package at the module root and two directories below it: the root
		// "." is kept, and "a" is merged into it only when it has one group.
		{
			{"a/b", "a/c"},
			{
				{"a", "a", -1, 0, false, {1, 2}, {}},
				{"a/b", "b", 0, 1, false, {}, {"p0"}},
				{"a/c", "c", 0, 1, false, {}, {"p1"}},
			},
			{0},
		},
		{{"x/y/z"}, {{"x/y/z", "x/y/z", -1, 0, false, {}, {"p0"}}}, {0}},
		{
			{"a", "b"},
			{
				{".", ".", -1, 0, false, {1, 2}, {}},
				{"a", "a", 0, 1, false, {}, {"p0"}},
				{"b", "b", 0, 1, false, {}, {"p1"}},
			},
			{0},
		},
		{{"."}, {{".", ".", -1, 0, false, {}, {"p0"}}}, {0}},
		// The root has no package and one group below it, which has a package
		// of its own.
		{
			{"a", "a/b"},
			{{"a", "a", -1, 0, false, {1}, {"p0"}}, {"a/b", "b", 0, 1, false, {}, {"p1"}}},
			{0},
		},
		// Siblings go by their segments, one at a time: "a" before "a-x" before
		// "a.y", so "a/z" (merged from "a") comes first, although '/' follows
		// '-' and '.' in the bytes.
		{
			{"a/z", "a-x", "a.y"},
			{
				{".", ".", -1, 0, false, {1, 2, 3}, {}},
				{"a/z", "a/z", 0, 1, false, {}, {"p0"}},
				{"a-x", "a-x", 0, 1, false, {}, {"p1"}},
				{"a.y", "a.y", 0, 1, false, {}, {"p2"}},
			},
			{0},
		},
		// Merging below a group that has two groups: both chains are merged, and
		// the labels are the paths below the parent group.
		{
			{"a/b/c", "a/b/c/d/e", "a/f"},
			{
				{"a", "a", -1, 0, false, {1, 3}, {}},
				{"a/b/c", "b/c", 0, 1, false, {2}, {"p0"}},
				{"a/b/c/d/e", "d/e", 1, 2, false, {}, {"p1"}},
				{"a/f", "f", 0, 1, false, {}, {"p2"}},
			},
			{0},
		},
	}
	for c, k in cases {
		s: Stream
		for dir, i in c.dirs {
			add_package(&s, fmt.tprintf("p%d", i), dir)
		}
		g, ok := stream_graph(t, &s)
		if !ok {
			continue
		}
		defer destroy(&g)
		if !testing.expectf(
			t,
			expect_groups(t, &g, c.want, c.roots),
			"case %d: dirs %q",
			k,
			c.dirs,
		) {
			continue
		}
		// Each package is in the group that its directory names, or in the
		// one that its directory was merged into.
		for dir, i in c.dirs {
			id := fmt.tprintf("p%d", i)
			n := index_of(&g, id)
			if !testing.expectf(
				t,
				n >= 0 && int(n) < len(g.group_of),
				"case %d: no node %s",
				k,
				id,
			) {
				continue
			}
			group := g.group_of[n]
			testing.expectf(
				t,
				group >= 0 && int(group) < len(g.groups) && g.groups[group].path == dir,
				"case %d: group_of %s is %d, want the group of %q",
				k,
				id,
				group,
				dir,
			)
		}
	}
}

@(test)
test_groups_of_a_module_without_packages_have_only_the_external_group :: proc(t: ^testing.T) {
	s: Stream
	add_external(&s, "y")
	add_external(&s, "x")
	add_node(&s, "x#T", "T", "type", `,"parent":"x","external":true`)
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer destroy(&g)
	expect_groups(t, &g, {{"", "external", -1, 0, true, {}, {"x", "y"}}}, {0})
	expect_group_of(t, &g, {{"x", 0}, {"y", 0}})

	// No package at all: no group, no root.
	m, loaded := load_fixture(t, "valid/minimal.jsonl")
	if !loaded {
		return
	}
	defer destroy(&m)
	testing.expect_value(t, len(m.groups), 0)
	testing.expect_value(t, len(m.roots), 0)
	testing.expect_value(t, len(m.group_of), 0)
}

@(test)
test_groups_of_the_fixtures :: proc(t: ^testing.T) {
	// all-features.jsonl: the packages "app" (the module root), "app/sub/dir",
	// and the external "ext"; the dir "sub/dir" is merged into one group.
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	expect_groups(
		t,
		&g,
		{
			{".", ".", -1, 0, false, {1}, {"app"}},
			{"sub/dir", "sub/dir", 0, 1, false, {}, {"app/sub/dir"}},
			{"", "external", -1, 0, true, {}, {"ext"}},
		},
		{0, 2},
	)
	expect_group_of(t, &g, {{"app", 0}, {"app/sub/dir", 1}, {"ext", 2}})

	// basic.jsonl: the module root, "cmd/tool" (its parent "cmd" has nothing
	// else), "internal/util", "shapes", and the six external packages.
	b, loaded := load_fixture(t, "golden/basic.jsonl")
	if !loaded {
		return
	}
	defer destroy(&b)
	expect_groups(
		t,
		&b,
		{
			{".", ".", -1, 0, false, {1, 2, 3}, {"go:example.com/basic"}},
			{"cmd/tool", "cmd/tool", 0, 1, false, {}, {"go:example.com/basic/cmd/tool"}},
			{
				"internal/util",
				"internal/util",
				0,
				1,
				false,
				{},
				{"go:example.com/basic/internal/util"},
			},
			{"shapes", "shapes", 0, 1, false, {}, {"go:example.com/basic/shapes"}},
			{
				"",
				"external",
				-1,
				0,
				true,
				{},
				{
					"go:embed",
					"go:example.com/dep",
					"go:example.com/dep/sub",
					"go:fmt",
					"go:strings",
					"go:unsafe",
				},
			},
		},
		{0, 4},
	)
}

// A time that the deep and wide group tests allow the build: generous, since
// the tests run on several threads of a loaded machine. The quadratic build of
// a map keyed by whole prefixes needs several seconds for the deep chain.
@(private)
GROUPS_TIME_LIMIT :: 2 * time.Second

@(test)
test_groups_of_a_deep_chain_of_directories :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	DEPTH :: 2000
	s: Stream
	for k in 1 ..= DEPTH {
		dir := strings.concatenate(
			{strings.repeat("d/", k - 1, context.temp_allocator), "d"},
			context.temp_allocator,
		)
		add_package(&s, fmt.tprintf("p%04d", k), dir)
	}
	snap, ok := stream_snapshot(t, &s)
	if !ok {
		return
	}
	start := time.tick_now()
	g := build(snap)
	elapsed := time.tick_since(start)
	defer destroy(&g)
	log.infof("groups of a chain of %d nested directories: %v", DEPTH, elapsed)
	testing.expectf(
		t,
		elapsed < GROUPS_TIME_LIMIT,
		"building took %v, want under %v",
		elapsed,
		GROUPS_TIME_LIMIT,
	)

	if !testing.expect_value(t, len(g.groups), DEPTH) {
		return
	}
	testing.expect(t, slice.equal(g.roots, []i32{0}), "roots is [0]")
	for group, i in g.groups {
		want_parent := i32(i - 1)
		want_label := "d"
		if i == 0 {
			want_parent = -1
		}
		if !testing.expectf(
			t,
			group.depth == i32(i) &&
			group.parent == want_parent &&
			len(group.path) == 2 * i + 1 &&
			group.label == want_label &&
			len(group.packages) == 1 &&
			len(group.groups) == (1 if i + 1 < DEPTH else 0),
			"group %d: depth %d, parent %d, path of %d bytes, label %q, %d packages, %d groups",
			i,
			group.depth,
			group.parent,
			len(group.path),
			group.label,
			len(group.packages),
			len(group.groups),
		) {
			break
		}
	}
}

@(test)
test_groups_of_many_sibling_directories :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	WIDTH :: 50_000
	s: Stream
	for k in 0 ..< WIDTH {
		add_package(&s, fmt.tprintf("p%05d", k), fmt.tprintf("w/%05d", k))
	}
	snap, ok := stream_snapshot(t, &s)
	if !ok {
		return
	}
	start := time.tick_now()
	g := build(snap)
	elapsed := time.tick_since(start)
	defer destroy(&g)
	log.infof("groups of %d sibling directories: %v", WIDTH, elapsed)
	testing.expectf(
		t,
		elapsed < GROUPS_TIME_LIMIT,
		"building took %v, want under %v",
		elapsed,
		GROUPS_TIME_LIMIT,
	)

	if !testing.expect_value(t, len(g.groups), WIDTH + 1) {
		return
	}
	testing.expect_value(t, g.groups[0].path, "w")
	testing.expect_value(t, len(g.groups[0].groups), WIDTH)
	for k in 0 ..< WIDTH {
		group := g.groups[k + 1]
		if !testing.expectf(
			t,
			group.path == fmt.tprintf("w/%05d", k) &&
			group.label == fmt.tprintf("%05d", k) &&
			group.parent == 0 &&
			group.depth == 1 &&
			g.groups[0].groups[k] == i32(k + 1),
			"group %d is %q (label %q, parent %d, depth %d)",
			k + 1,
			group.path,
			group.label,
			group.parent,
			group.depth,
		) {
			break
		}
	}
}

// ---------------------------------------------------------------------------
// Import layers.

// What a per-node table should hold for the node with this ID.
@(private)
Want_Node_Value :: struct {
	id:    string,
	value: i32,
}

// `values[node]` for every node: the value that `want` lists for its ID, or
// -1 when it lists none.
@(private)
expect_node_values :: proc(
	t: ^testing.T,
	g: ^Graph,
	what: string,
	values: []i32,
	want: []Want_Node_Value,
	loc := #caller_location,
) -> bool {
	if !testing.expectf(
		t,
		len(values) == len(g.snap.nodes),
		"%s has %d entries, want %d",
		what,
		len(values),
		len(g.snap.nodes),
		loc = loc,
	) {
		return false
	}
	ok := true
	for node, i in g.snap.nodes {
		expected := i32(-1)
		for w in want {
			if w.id == node.id {
				expected = w.value
			}
		}
		ok &= testing.expectf(
			t,
			values[i] == expected,
			"%s of %q is %d, want %d",
			what,
			node.id,
			values[i],
			expected,
			loc = loc,
		)
	}
	return ok
}

@(test)
test_import_layers_of_a_chain_and_a_diamond :: proc(t: ^testing.T) {
	// A chain that ends at an external package, which imports nothing.
	{
		s: Stream
		add_package(&s, "a", "a")
		add_package(&s, "b", "b")
		add_package(&s, "c", "c")
		add_external(&s, "x")
		add_decl(&s, "a#F", "F", "function", "a")
		add_imports(&s, "a", "b")
		add_imports(&s, "b", "c")
		add_imports(&s, "c", "x")
		add_calls(&s, "a#F", "a#F")
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer destroy(&g)
		layers, cycle_edges := import_layers(&g)
		defer delete(layers)
		expect_node_values(t, &g, "layer", layers, {{"x", 0}, {"c", 1}, {"b", 2}, {"a", 3}})
		testing.expect_value(t, cycle_edges, 0)
	}

	// A diamond, whose top also imports the bottom directly: a layer is one
	// more than the highest layer imported, not the shortest path.
	{
		s: Stream
		add_package(&s, "top", "top")
		add_package(&s, "left", "left")
		add_package(&s, "right", "right")
		add_package(&s, "bottom", "bottom")
		add_imports(&s, "top", "left")
		add_imports(&s, "top", "right")
		add_imports(&s, "top", "bottom")
		add_imports(&s, "left", "bottom")
		add_imports(&s, "right", "bottom")
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer destroy(&g)
		layers, cycle_edges := import_layers(&g)
		defer delete(layers)
		expect_node_values(
			t,
			&g,
			"layer",
			layers,
			{{"bottom", 0}, {"left", 1}, {"right", 1}, {"top", 2}},
		)
		testing.expect_value(t, cycle_edges, 0)
	}

	// A snapshot without packages.
	m, loaded := load_fixture(t, "valid/minimal.jsonl")
	if !loaded {
		return
	}
	defer destroy(&m)
	layers, cycle_edges := import_layers(&m)
	defer delete(layers)
	testing.expect_value(t, len(layers), 0)
	testing.expect_value(t, cycle_edges, 0)
}

@(test)
test_import_layers_of_the_fixtures :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	layers, cycle_edges := import_layers(&g)
	defer delete(layers)
	// The calls edge from the package app to a function is no import.
	expect_node_values(t, &g, "layer", layers, {{"ext", 0}, {"app/sub/dir", 1}, {"app", 2}})
	testing.expect_value(t, cycle_edges, 0)

	b, loaded := load_fixture(t, "golden/basic.jsonl")
	if !loaded {
		return
	}
	defer destroy(&b)
	basic_layers, basic_cycles := import_layers(&b)
	defer delete(basic_layers)
	expect_node_values(
		t,
		&b,
		"layer",
		basic_layers,
		{
			{"go:embed", 0},
			{"go:example.com/dep", 0},
			{"go:example.com/dep/sub", 0},
			{"go:fmt", 0},
			{"go:strings", 0},
			{"go:unsafe", 0},
			{"go:example.com/basic/internal/util", 1},
			{"go:example.com/basic/shapes", 1},
			{"go:example.com/basic", 2},
			{"go:example.com/basic/cmd/tool", 3},
		},
	)
	testing.expect_value(t, basic_cycles, 0)
}

@(test)
test_import_layers_ignore_the_import_that_closes_a_cycle :: proc(t: ^testing.T) {
	// The walk visits the packages in ID order and their imports in ID order:
	// a is on the stack when c imports it, so that import is the one ignored,
	// and the layers are those of the chain a -> b -> c.
	{
		s: Stream
		add_package(&s, "a", "a")
		add_package(&s, "b", "b")
		add_package(&s, "c", "c")
		add_imports(&s, "a", "b")
		add_imports(&s, "b", "c")
		add_imports(&s, "c", "a")
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer destroy(&g)
		layers, cycle_edges := import_layers(&g)
		defer delete(layers)
		expect_node_values(t, &g, "layer", layers, {{"c", 0}, {"b", 1}, {"a", 2}})
		testing.expect_value(t, cycle_edges, 1)
	}

	// A package that imports itself, and two that import each other, next to
	// a package that imports both without being in a cycle.
	{
		s: Stream
		add_package(&s, "p", "p")
		add_package(&s, "q", "q")
		add_package(&s, "r", "r")
		add_package(&s, "z", "z")
		add_imports(&s, "p", "p")
		add_imports(&s, "q", "r")
		add_imports(&s, "r", "q")
		add_imports(&s, "z", "p")
		add_imports(&s, "z", "q")
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer destroy(&g)
		layers, cycle_edges := import_layers(&g)
		defer delete(layers)
		expect_node_values(t, &g, "layer", layers, {{"p", 0}, {"r", 0}, {"q", 1}, {"z", 2}})
		testing.expect_value(t, cycle_edges, 2)
	}
}

@(test)
test_import_layers_of_a_long_chain_do_not_recurse :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	LENGTH :: 50_000
	s: Stream
	for k in 0 ..< LENGTH {
		add_package(&s, fmt.tprintf("p%05d", k), ".")
	}
	for k in 0 ..< LENGTH - 1 {
		add_imports(&s, fmt.tprintf("p%05d", k), fmt.tprintf("p%05d", k + 1))
	}
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer destroy(&g)
	layers, cycle_edges := import_layers(&g)
	defer delete(layers)
	if !testing.expect_value(t, len(layers), LENGTH) {
		return
	}
	testing.expect_value(t, cycle_edges, 0)
	for k in 0 ..< LENGTH {
		if !testing.expectf(
			t,
			layers[k] == i32(LENGTH - 1 - k),
			"layer of p%05d is %d, want %d",
			k,
			layers[k],
			LENGTH - 1 - k,
		) {
			break
		}
	}
}

// ---------------------------------------------------------------------------
// Neighbourhoods.

// The nodes of a walk as "ID@distance" texts, in the order of the walk.
@(private)
reached_text :: proc(g: ^Graph, reached: []Reached) -> []string {
	texts := make([]string, len(reached), context.temp_allocator)
	for r, i in reached {
		id := "<invalid node>"
		if r.node >= 0 && int(r.node) < len(g.snap.nodes) {
			id = g.snap.nodes[r.node].id
		}
		texts[i] = fmt.tprintf("%s@%d", id, r.distance)
	}
	return texts
}

// Walks from the node with this ID and expects the nodes `want` lists, as
// "ID@distance", in that order.
@(private)
expect_neighborhood :: proc(
	t: ^testing.T,
	g: ^Graph,
	id: string,
	direction: Direction,
	hops: int,
	kinds: bit_set[snapshot.Edge_Kind],
	want: []string,
	loc := #caller_location,
) -> bool {
	start := index_of(g, id)
	if !testing.expectf(t, start >= 0, "no node %q in the snapshot", id, loc = loc) {
		return false
	}
	reached := neighborhood(g, start, direction, hops, kinds)
	defer delete(reached)
	return expect_ids(
		t,
		fmt.tprintf("%v within %d hops of %s along %v", direction, hops, id, kinds),
		reached_text(g, reached),
		want,
		loc = loc,
	)
}

@(test)
test_neighborhood_follows_imports_in_both_directions :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	imports := bit_set[snapshot.Edge_Kind]{.Imports}
	tool :: "go:example.com/basic/cmd/tool"
	basic :: "go:example.com/basic"
	util :: "go:example.com/basic/internal/util"
	shapes :: "go:example.com/basic/shapes"

	// cmd/tool imports basic, which imports six packages; shapes imports dep/sub.
	expect_neighborhood(t, &g, tool, .Out, 0, imports, {})
	expect_neighborhood(t, &g, tool, .Out, -3, imports, {})
	expect_neighborhood(t, &g, tool, .Out, 1, imports, {"go:example.com/basic@1"})
	expect_neighborhood(
		t,
		&g,
		tool,
		.Out,
		2,
		imports,
		{
			"go:example.com/basic@1",
			"go:embed@2",
			"go:example.com/basic/internal/util@2",
			"go:example.com/basic/shapes@2",
			"go:example.com/dep@2",
			"go:fmt@2",
			"go:strings@2",
			"go:unsafe@2",
		},
	)
	three := []string {
		"go:example.com/basic@1",
		"go:embed@2",
		"go:example.com/basic/internal/util@2",
		"go:example.com/basic/shapes@2",
		"go:example.com/dep@2",
		"go:fmt@2",
		"go:strings@2",
		"go:unsafe@2",
		"go:example.com/dep/sub@3",
	}
	expect_neighborhood(t, &g, tool, .Out, 3, imports, three)
	expect_neighborhood(t, &g, tool, .Out, 1_000_000, imports, three)

	// Against the direction: who imports strings, and who imports them. The
	// order is by distance first: basic comes before shapes by ID, but shapes
	// is one hop from dep/sub and basic two.
	expect_neighborhood(t, &g, "go:strings", .In, 1, imports, {basic + "@1", util + "@1"})
	expect_neighborhood(
		t,
		&g,
		"go:strings",
		.In,
		2,
		imports,
		{basic + "@1", util + "@1", tool + "@2"},
	)
	expect_neighborhood(t, &g, "go:example.com/dep/sub", .In, 1, imports, {shapes + "@1"})
	expect_neighborhood(
		t,
		&g,
		"go:example.com/dep/sub",
		.In,
		3,
		imports,
		{shapes + "@1", basic + "@2", tool + "@3"},
	)
	expect_neighborhood(t, &g, tool, .In, 5, imports, {})

	// A package no import reaches, and no import kind at all.
	expect_neighborhood(t, &g, "go:strings", .Out, 5, imports, {})
	expect_neighborhood(t, &g, tool, .Out, 5, {}, {})
}

@(test)
test_neighborhood_follows_the_given_kinds :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	calls := bit_set[snapshot.Edge_Kind]{.Calls}
	imports := bit_set[snapshot.Edge_Kind]{.Imports}
	both := bit_set[snapshot.Edge_Kind]{.Calls, .Imports}

	// app#Run has an unresolved call, which leads nowhere, and three calls.
	expect_neighborhood(
		t,
		&g,
		"app#Run",
		.Out,
		1,
		calls,
		{"app#Server.Start@1", "app#Store.Get@1", "app/sub/dir#Load@1"},
	)
	expect_neighborhood(
		t,
		&g,
		"app#Run",
		.Out,
		2,
		calls,
		{"app#Server.Start@1", "app#Store.Get@1", "app/sub/dir#Load@1", "ext#Client.Do@2"},
	)
	expect_neighborhood(t, &g, "app#Run", .Out, 2, imports, {})
	expect_neighborhood(t, &g, "app/sub/dir#Load", .In, 1, calls, {"app@1", "app#Run@1"})
	expect_neighborhood(t, &g, "app/sub/dir#Load", .In, 4, calls, {"app@1", "app#Run@1"})
	expect_neighborhood(t, &g, "ext#Client.Do", .In, 3, calls, {"app#Server.Start@1", "app#Run@2"})

	// Both kinds: the package app calls a function and imports two packages.
	expect_neighborhood(t, &g, "app", .Out, 1, imports, {"app/sub/dir@1", "ext@1"})
	expect_neighborhood(t, &g, "app", .Out, 1, calls, {"app/sub/dir#Load@1"})
	expect_neighborhood(
		t,
		&g,
		"app",
		.Out,
		2,
		both,
		{"app/sub/dir@1", "app/sub/dir#Load@1", "ext@1"},
	)
	expect_neighborhood(t, &g, "ext", .In, 2, both, {"app@1", "app/sub/dir@1"})
	expect_neighborhood(t, &g, "ext", .In, 2, imports, {"app@1", "app/sub/dir@1"})

	// A node that is not in the graph reaches nothing.
	for start in ([]i32{-1, i32(len(g.snap.nodes)), max(i32)}) {
		reached := neighborhood(&g, start, .Out, 3, both)
		testing.expectf(t, len(reached) == 0, "node %d reached %d nodes", start, len(reached))
		delete(reached)
	}
}

@(test)
test_neighborhood_uses_shortest_distances_and_leaves_out_the_start :: proc(t: ^testing.T) {
	// a imports b and d, b imports c, d imports c, and c imports a.
	s: Stream
	for id in ([]string{"a", "b", "c", "d"}) {
		add_package(&s, id, id)
	}
	add_imports(&s, "a", "b")
	add_imports(&s, "a", "d")
	add_imports(&s, "b", "c")
	add_imports(&s, "d", "c")
	add_imports(&s, "c", "a")
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer destroy(&g)
	imports := bit_set[snapshot.Edge_Kind]{.Imports}
	expect_neighborhood(t, &g, "a", .Out, 1, imports, {"b@1", "d@1"})
	expect_neighborhood(t, &g, "a", .Out, 2, imports, {"b@1", "d@1", "c@2"})
	expect_neighborhood(t, &g, "a", .Out, 9, imports, {"b@1", "d@1", "c@2"})
	expect_neighborhood(t, &g, "a", .In, 1, imports, {"c@1"})
	expect_neighborhood(t, &g, "a", .In, 2, imports, {"c@1", "b@2", "d@2"})
	expect_neighborhood(t, &g, "c", .Out, 9, imports, {"a@1", "b@2", "d@2"})
}

// ---------------------------------------------------------------------------
// Search.

@(private)
ALL_KINDS :: bit_set[snapshot.Node_Kind]{.Package, .Type, .Interface, .Function, .Method}

// Searches and expects the nodes that `want` lists, by ID, in that order.
@(private)
expect_search :: proc(
	t: ^testing.T,
	g: ^Graph,
	text: string,
	limit: int,
	kinds: bit_set[snapshot.Node_Kind],
	want: []string,
	loc := #caller_location,
) -> bool {
	found := search(g, text, limit, kinds)
	defer delete(found)
	return expect_ids(
		t,
		fmt.tprintf("search %q (limit %d, kinds %v)", text, limit, kinds),
		ids_of(g, found),
		want,
		loc = loc,
	)
}

@(test)
test_search_ranks_names_before_ids :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// "st" is no name; it is in the names Start and Store, and in the ID of
	// Store.Get only. Each part is in ID order.
	st := []string{"app#Server.Start", "app#Store", "app#Store.Get"}
	expect_search(t, &g, "st", 10, ALL_KINDS, st)
	expect_search(t, &g, "ST", 10, ALL_KINDS, st)
	expect_search(t, &g, "sT", 10, ALL_KINDS, st)
	expect_search(t, &g, "st", 2, ALL_KINDS, st[:2])
	expect_search(t, &g, "st", 1, ALL_KINDS, st[:1])
	expect_search(t, &g, "st", 0, ALL_KINDS, {})
	expect_search(t, &g, "st", -4, ALL_KINDS, {})

	// The package dir has the name "dir", which comes first; the IDs below
	// it contain "dir" and follow in ID order, which is bytewise ('S' < 'c').
	expect_search(
		t,
		&g,
		"dir",
		10,
		ALL_KINDS,
		{
			"app/sub/dir",
			"app/sub/dir#Load",
			"app/sub/dir#Nihongo",
			"app/sub/dir#Size",
			"app/sub/dir#cafe",
			"app/sub/dir#clef",
		},
	)
	expect_search(t, &g, "load", 10, ALL_KINDS, {"app/sub/dir#Load"})

	// The kinds filter.
	expect_search(t, &g, "st", 10, {.Method}, {"app#Server.Start", "app#Store.Get"})
	expect_search(t, &g, "st", 10, {.Interface}, {"app#Store"})
	expect_search(t, &g, "st", 10, {.Package}, {})
	expect_search(t, &g, "st", 10, {}, {})
	expect_search(t, &g, "dir", 10, {.Package}, {"app/sub/dir"})
	expect_search(
		t,
		&g,
		"dir",
		10,
		{.Function, .Type},
		{
			"app/sub/dir#Load",
			"app/sub/dir#Nihongo",
			"app/sub/dir#Size",
			"app/sub/dir#cafe",
			"app/sub/dir#clef",
		},
	)

	// Nothing to look for, or nothing that long.
	expect_search(t, &g, "", 10, ALL_KINDS, {})
	expect_search(t, &g, "a text that is longer than every name and ID", 10, ALL_KINDS, {})
	expect_search(t, &g, "zzz", 10, ALL_KINDS, {})
}

@(test)
test_search_ignores_the_case_of_ascii_letters_only :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// The names Größe, 日本語, café, and clef𝄞 have multi-byte characters.
	expect_search(t, &g, "Größe", 10, ALL_KINDS, {"app/sub/dir#Size"})
	expect_search(t, &g, "größe", 10, ALL_KINDS, {"app/sub/dir#Size"})
	expect_search(t, &g, "GRößE", 10, ALL_KINDS, {"app/sub/dir#Size"})
	expect_search(t, &g, "grö", 10, ALL_KINDS, {"app/sub/dir#Size"})
	// Capital Ö (U+00D6), ẞ, and É (U+00C9) are no ASCII letters: they differ
	// from ö, ß, and é.
	expect_search(t, &g, "GRÖßE", 10, ALL_KINDS, {})
	expect_search(t, &g, "GRÖSSE", 10, ALL_KINDS, {})
	expect_search(t, &g, "CAFÉ", 10, ALL_KINDS, {})
	expect_search(t, &g, "café", 10, ALL_KINDS, {"app/sub/dir#cafe"})
	expect_search(t, &g, "CAFé", 10, ALL_KINDS, {"app/sub/dir#cafe"})
	expect_search(t, &g, "caf", 10, ALL_KINDS, {"app/sub/dir#cafe"})
	expect_search(t, &g, "日本語", 10, ALL_KINDS, {"app/sub/dir#Nihongo"})
	expect_search(t, &g, "本", 10, ALL_KINDS, {"app/sub/dir#Nihongo"})
	expect_search(t, &g, "clef𝄞", 10, ALL_KINDS, {"app/sub/dir#clef"})
	expect_search(t, &g, "CLEF", 10, ALL_KINDS, {"app/sub/dir#clef"})
}

@(test)
test_search_puts_a_name_that_equals_the_text_first :: proc(t: ^testing.T) {
	s: Stream
	add_package(&s, "p", ".")
	add_decl(&s, "p#a_get", "xGETx", "function", "p") // the name contains it
	add_decl(&s, "p#b", "get", "function", "p") // the name equals it
	add_decl(&s, "p#c", "Budget", "function", "p") // the name contains it
	add_decl(&s, "p#d_get", "other", "function", "p") // only the ID contains it
	add_decl(&s, "p#get", "get", "function", "p") // the name equals it, and so does the ID
	add_decl(&s, "p#GetAll", "Other2", "function", "p") // only the ID contains it
	add_decl(&s, "p#z", "GET", "function", "p") // the name equals it
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer destroy(&g)

	all := []string{"p#b", "p#get", "p#z", "p#a_get", "p#c", "p#GetAll", "p#d_get"}
	expect_search(t, &g, "get", 100, ALL_KINDS, all)
	expect_search(t, &g, "GET", 100, ALL_KINDS, all)
	expect_search(t, &g, "gEt", 100, ALL_KINDS, all)
	for limit in 0 ..= len(all) + 2 {
		expect_search(t, &g, "get", limit, ALL_KINDS, all[:min(limit, len(all))])
	}
	expect_search(t, &g, "get", 100, {.Function}, all)
	expect_search(t, &g, "get", 100, {.Type, .Method}, {})
	// The package p: its name equals "p", and every other ID contains "p#".
	expect_search(t, &g, "p#", 3, ALL_KINDS, {"p#GetAll", "p#a_get", "p#b"})
	expect_search(t, &g, "p", 3, ALL_KINDS, {"p", "p#GetAll", "p#a_get"})
}

// ---------------------------------------------------------------------------
// The real snapshots.

// The directory that holds the two real snapshots of design Phase 0, as design
// Phase 3 generated them again with calls. They are not in the repository. The
// test of them is skipped when this variable is not set.
@(private)
REAL_SNAPSHOTS_ENV :: "YGGDRA_REAL_SNAPSHOTS"

// What design Phase 3 measured on the real snapshots, which it generated again
// with the calls edges and the external declaration nodes of the Go analyzer
// (docs/initial-plan.md, section 9). A package that only a call reaches is an
// external package, so the counts of packages are larger than those of Phase 0.
@(private)
Real_Snapshot :: struct {
	file:                             string,
	packages, module_packages:        int,
	external_packages, imports_edges: int,
	calls_edges:                      int,
	largest_layer:                    i32,
}

@(test)
test_real_snapshots :: proc(t: ^testing.T) {
	dir, set := os.lookup_env(REAL_SNAPSHOTS_ENV, context.temp_allocator)
	if !set || dir == "" {
		log.infof("%s is not set: the test of the real snapshots is skipped", REAL_SNAPSHOTS_ENV)
		return
	}
	testing.set_fail_timeout(t, 120 * time.Second)

	real_snapshots := []Real_Snapshot {
		{"x-tools-v0.52.0.jsonl", 307, 215, 92, 2213, 15714, 10},
		{"modernc-sqlite-v1.61.1.jsonl", 49, 13, 36, 112, 26590, 3},
	}
	for want in real_snapshots {
		path := strings.concatenate({dir, "/", want.file})
		defer delete(path)
		snap, err, file_err, read_ok := snapshot.load_file(path)
		if !testing.expectf(
			t,
			read_ok,
			"%s: line %d: %s: %s (file error %v)",
			path,
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			file_err,
		) {
			continue
		}
		start := time.tick_now()
		g := build(snap)
		built := time.tick_since(start)
		defer destroy(&g)

		start = time.tick_now()
		layers, cycle_edges := import_layers(&g)
		layered := time.tick_since(start)
		defer delete(layers)
		largest := i32(0)
		for layer in layers {
			largest = max(largest, layer)
		}
		log.infof(
			"%s: %d nodes, %d groups; build %v, import_layers %v (largest layer %d)",
			want.file,
			len(g.snap.nodes),
			len(g.groups),
			built,
			layered,
			largest,
		)

		testing.expect_value(t, g.counts.nodes[.Package], want.packages)
		testing.expect_value(t, g.counts.module_packages, want.module_packages)
		testing.expect_value(t, g.counts.external_packages, want.external_packages)
		testing.expect_value(t, g.counts.edges[.Imports], want.imports_edges)
		testing.expect_value(t, g.counts.edges[.Calls], want.calls_edges)
		testing.expect_value(t, largest, want.largest_layer)
		testing.expect_value(t, cycle_edges, 0)

		// The adjacency holds each imports edge once, in each direction.
		out_total, in_total := 0, 0
		for list in g.imports_out {
			out_total += len(list)
		}
		for list in g.imports_in {
			in_total += len(list)
		}
		testing.expect_value(t, out_total, want.imports_edges)
		testing.expect_value(t, in_total, want.imports_edges)

		// Every package is in exactly one group, the external ones in the
		// external group, which is the last of the roots.
		in_groups := 0
		for group in g.groups {
			in_groups += len(group.packages)
		}
		testing.expect_value(t, in_groups, want.packages)
		if testing.expect(t, len(g.roots) == 2, "a module root group and the external group") {
			external := g.groups[g.roots[1]]
			testing.expect(t, external.external, "the last root is the external group")
			testing.expect_value(t, len(external.packages), want.external_packages)
		}

		// A walk of one hop is the adjacency, and find_node finds each node.
		imports := bit_set[snapshot.Edge_Kind]{.Imports}
		for node, i in g.snap.nodes {
			found, is_found := find_node(&g, node.id)
			if !testing.expectf(t, is_found && found == i32(i), "find_node(%q)", node.id) {
				break
			}
			if node.kind != .Package {
				continue
			}
			for direction in Direction {
				reached := neighborhood(&g, i32(i), direction, 1, imports)
				defer delete(reached)
				list := g.imports_out[i] if direction == .Out else g.imports_in[i]
				got := make([]i32, len(reached), context.temp_allocator)
				for r, k in reached {
					got[k] = r.node
				}
				if !testing.expectf(
					t,
					slice.equal(got, list),
					"%q: one hop %v reaches %v, the adjacency lists %v",
					node.id,
					direction,
					got,
					list,
				) {
					break
				}
			}
		}
	}
}
