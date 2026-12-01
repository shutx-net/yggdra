package layout

import "../graph"
import "../snapshot"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// Odin compiles a package's _test.odin files into the package itself, so
// everything here that is not a test is private to the file, and importers do
// not see it.

// The repository's snapshot fixtures. #directory is the absolute directory of
// this file, so the tests find them from any working directory.
@(private = "file")
FIXTURES :: #directory + "../../fixtures/snapshots/"

// Float tolerance for comparisons of boxes, in plane units.
@(private = "file")
EPS :: 1e-3

// A box whose smaller side is under this many plane units is left out of the
// area proportions: the gap between neighbours is no longer negligible beside
// it.
@(private = "file")
AREA_MIN_SIDE :: 20.0

// The fixtures that every layout must handle: each is a valid stream with
// packages.
@(private = "file")
FIXTURE_FILES :: [?]string {
	"golden/basic.jsonl",
	"golden/basic-windows.jsonl",
	"golden/broken.jsonl",
	"golden/calls.jsonl",
	"golden/vendored.jsonl",
	"valid/all-features.jsonl",
	"valid/contract-example.jsonl",
	"valid/noncanonical.jsonl",
}

// Reads and validates a fixture and builds its graph. The graph owns the
// snapshot, so graph.destroy(&g) frees both.
@(private = "file")
load_fixture :: proc(
	t: ^testing.T,
	rel: string,
	loc := #caller_location,
) -> (
	g: graph.Graph,
	ok: bool,
) {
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
	return graph.build(s), true
}

// ---------------------------------------------------------------------------
// The oracles: what the layout rules say, computed from the graph in another
// way than the layout computes it.

// What a package weighs: a package of the module 1 plus the number of its
// descendants, its declarations and their methods; an external package 1,
// whatever it contains.
@(private = "file")
package_weight :: proc(g: ^graph.Graph, p: i32) -> f64 {
	w := 1.0
	if g.snap.nodes[p].external {
		return w
	}
	for decl in g.children[p] {
		w += 1 + f64(len(g.children[decl]))
	}
	return w
}

// What a type, an interface, a function, or a method weighs inside its
// container: 1 plus the number of its methods.
@(private = "file")
declaration_weight :: proc(g: ^graph.Graph, node: i32) -> f64 {
	return 1 + f64(len(g.children[node]))
}

// What each group weighs: the sum of its members' weights. Each package adds
// its weight to its group and to every group above it.
@(private = "file")
group_weights :: proc(g: ^graph.Graph) -> []f64 {
	weights := make([]f64, len(g.groups), context.temp_allocator)
	for group, gi in g.groups {
		for pk in group.packages {
			w := package_weight(g, pk)
			for at := i32(gi); at >= 0; at = g.groups[at].parent {
				weights[at] += w
			}
		}
	}
	return weights
}

@(private = "file")
box_ok :: proc(b: Box) -> bool {
	return b.max.x > b.min.x && b.max.y > b.min.y && b.max.z > b.min.z
}

@(private = "file")
box_area :: proc(b: Box) -> f64 {
	return (f64(b.max.x) - f64(b.min.x)) * (f64(b.max.y) - f64(b.min.y))
}

@(private = "file")
approx :: proc(a, b: f32) -> bool {
	return abs(a - b) <= EPS
}

// Checks the children of one container: they lie inside its inner rectangle,
// do not overlap, and, when `check_areas`, have areas in proportion to their
// weights and tile the rectangle.
@(private = "file")
check_siblings :: proc(
	t: ^testing.T,
	boxes: []Box,
	weights: []f64,
	inner: [4]f32, // min x, min y, max x, max y
	check_areas: bool,
	what: string,
) {
	for b, i in boxes {
		if b.min.x < inner[0] - EPS ||
		   b.min.y < inner[1] - EPS ||
		   b.max.x > inner[2] + EPS ||
		   b.max.y > inner[3] + EPS {
			testing.expectf(t, false, "%s: child %d lies outside the inner rectangle", what, i)
		}
	}
	for i in 0 ..< len(boxes) {
		for j in i + 1 ..< len(boxes) {
			a, b := boxes[i], boxes[j]
			overlap_x := min(a.max.x, b.max.x) - max(a.min.x, b.min.x)
			overlap_y := min(a.max.y, b.max.y) - max(a.min.y, b.min.y)
			if overlap_x > EPS && overlap_y > EPS {
				testing.expectf(t, false, "%s: children %d and %d overlap", what, i, j)
			}
		}
	}
	if !check_areas || len(boxes) == 0 {
		return
	}

	// The area per unit of weight is the same for every child that is large
	// enough.
	lo, hi: f64 = 1e300, 0
	large := 0
	for b, i in boxes {
		if min(b.max.x - b.min.x, b.max.y - b.min.y) < AREA_MIN_SIDE {
			continue
		}
		large += 1
		per_weight := box_area(b) / weights[i]
		lo = min(lo, per_weight)
		hi = max(hi, per_weight)
	}
	if large > 1 {
		testing.expectf(
			t,
			hi <= lo * 1.2,
			"%s: areas are not in proportion to the weights (%g to %g per weight)",
			what,
			lo,
			hi,
		)
	}

	// The children tile the rectangle, but for the gaps between neighbours. Each
	// cell loses CELL_INSET on every side, so the boxes grown by that cover the
	// rectangle; and when every box is large, the gaps take only a few percent.
	total, grown := 0.0, 0.0
	all_large := true
	for b in boxes {
		total += box_area(b)
		grown +=
			(f64(b.max.x) - f64(b.min.x) + 2 * CELL_INSET) *
			(f64(b.max.y) - f64(b.min.y) + 2 * CELL_INSET)
		if min(b.max.x - b.min.x, b.max.y - b.min.y) < AREA_MIN_SIDE {
			all_large = false
		}
	}
	inner_area := (f64(inner[2]) - f64(inner[0])) * (f64(inner[3]) - f64(inner[1]))
	testing.expectf(
		t,
		total <= inner_area + EPS && grown >= inner_area * (1 - 1e-4),
		"%s: the children cover an area of %g (%g with their gaps) in a rectangle of %g",
		what,
		total,
		grown,
		inner_area,
	)
	if all_large {
		testing.expectf(
			t,
			total >= 0.9 * inner_area,
			"%s: the large children cover an area of %g in a rectangle of %g",
			what,
			total,
			inner_area,
		)
	}
}

// Checks that the layout has one entry per group and per node.
@(private = "file")
check_lengths :: proc(t: ^testing.T, g: ^graph.Graph, l: ^Layout) -> bool {
	nodes_ok := testing.expect_value(t, len(l.nodes), len(g.snap.nodes))
	groups_ok := testing.expect_value(t, len(l.groups), len(g.groups))
	return nodes_ok && groups_ok
}

// Checks the containment of the layout of `g`: the root groups lie in the root
// square, every group holds its child groups and its packages in its inner
// rectangle, side by side, one level deeper than itself, and every package and
// every type and interface holds its children the same way. With `check_areas`
// the areas are in proportion to the weights, but only where the cells are
// large enough that the gap between neighbours does not matter.
@(private = "file")
check_containers :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	l: ^Layout,
	check_areas: bool,
	what: string,
) {
	defer free_all(context.temp_allocator)
	group_w := group_weights(g)

	// The root groups tile the root square.
	{
		boxes := make([dynamic]Box, 0, len(g.roots), context.temp_allocator)
		weights := make([dynamic]f64, 0, len(g.roots), context.temp_allocator)
		for root in g.roots {
			append(&boxes, l.groups[root])
			append(&weights, group_w[root])
			testing.expect_value(t, l.group_depth[root], i32(0))
		}
		check_siblings(t, boxes[:], weights[:], {0, 0, ROOT_SIZE, ROOT_SIZE}, check_areas, what)
	}

	// Each group holds its child groups and its packages.
	for group, gi in g.groups {
		boxes := make(
			[dynamic]Box,
			0,
			len(group.groups) + len(group.packages),
			context.temp_allocator,
		)
		weights := make(
			[dynamic]f64,
			0,
			len(group.groups) + len(group.packages),
			context.temp_allocator,
		)
		for child in group.groups {
			append(&boxes, l.groups[child])
			append(&weights, group_w[child])
			testing.expect_value(t, l.group_depth[child], l.group_depth[gi] + 1)
		}
		for pk in group.packages {
			append(&boxes, l.nodes[pk])
			append(&weights, package_weight(g, pk))
			testing.expect_value(t, l.node_depth[pk], l.group_depth[gi] + 1)
		}
		x0, y0, x1, y1 := inner_rect(l.groups[gi], int(l.group_depth[gi]))
		check_siblings(t, boxes[:], weights[:], {x0, y0, x1, y1}, check_areas, group.path)
	}

	// Each package holds its declarations, and each type and interface its
	// methods, one level deeper than itself.
	for node, i in g.snap.nodes {
		children := g.children[i]
		if len(children) == 0 {
			continue
		}
		boxes := make([dynamic]Box, 0, len(children), context.temp_allocator)
		weights := make([dynamic]f64, 0, len(children), context.temp_allocator)
		for child in children {
			append(&boxes, l.nodes[child])
			append(&weights, declaration_weight(g, child))
			testing.expectf(
				t,
				l.node_depth[child] == l.node_depth[i] + 1,
				"%s: the depth of %s is %d, want %d",
				what,
				g.snap.nodes[child].id,
				l.node_depth[child],
				l.node_depth[i] + 1,
			)
		}
		x0, y0, x1, y1 := inner_rect(l.nodes[i], int(l.node_depth[i]))
		check_siblings(t, boxes[:], weights[:], {x0, y0, x1, y1}, check_areas, node.id)
	}
}

// The invariants of the plane layout of `g`: x and y of every box, whatever
// the meaning. Returns false when a box is missing or malformed, so that the
// caller does not pile up failures.
@(private = "file")
check_plane :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	l: ^Layout,
	check_areas: bool,
	what: string,
) -> bool {
	if !check_lengths(t, g, l) {
		return false
	}

	// Every node has a box, a real one: with a positive size in x, y, and z.
	for node, i in g.snap.nodes {
		testing.expectf(t, has_box(g, i32(i)), "%s: has_box(%s) is not true", what, node.id)
		if !testing.expectf(
			t,
			box_ok(l.nodes[i]),
			"%s: %v %s has an empty or inverted box",
			what,
			node.kind,
			node.id,
		) {
			return false
		}
	}
	for b, i in l.groups {
		if !testing.expectf(
			t,
			box_ok(b),
			"%s: group %q has an empty or inverted box",
			what,
			g.groups[i].path,
		) {
			return false
		}
	}

	check_containers(t, g, l, check_areas, what)
	return true
}

// ---------------------------------------------------------------------------
// Cycle 1: the plane layout.

@(test)
test_inner_rect_follows_the_padding_rules :: proc(t: ^testing.T) {
	Case :: struct {
		box:                        Box,
		depth:                      int,
		min_x, min_y, max_x, max_y: f32,
	}
	cases := []Case {
		// Depth 0: padding 5 and a header of 12.
		{Box{{0, 0, 0}, {1000, 1000, 0}}, 0, 5, 17, 995, 995},
		// Each depth shrinks both by 0.75: 3.75 and 9, then 2.8125 and 6.75.
		{Box{{0, 0, 0}, {1000, 1000, 0}}, 1, 3.75, 12.75, 996.25, 996.25},
		{Box{{0, 0, 0}, {1000, 1000, 0}}, 2, 2.8125, 9.5625, 997.1875, 997.1875},
		// A small box caps the padding at 8% of its smaller side (0.8) and the
		// header at 15% of its height (1.5).
		{Box{{0, 0, 0}, {10, 10, 0}}, 0, 0.8, 2.3, 9.2, 9.2},
		// The smaller side is the height here: padding 4, header 7.5, and the box
		// does not start at the origin.
		{Box{{100, 200, 0}, {300, 250, 0}}, 0, 104, 211.5, 296, 246},
		// A box without area has an inner rectangle without area.
		{Box{{7, 9, 0}, {7, 9, 0}}, 0, 7, 9, 7, 9},
	}
	for c, i in cases {
		min_x, min_y, max_x, max_y := inner_rect(c.box, c.depth)
		testing.expectf(
			t,
			approx(min_x, c.min_x) &&
			approx(min_y, c.min_y) &&
			approx(max_x, c.max_x) &&
			approx(max_y, c.max_y),
			"case %d: inner_rect(%v, %d) is (%g, %g, %g, %g), want (%g, %g, %g, %g)",
			i,
			c.box,
			c.depth,
			min_x,
			min_y,
			max_x,
			max_y,
			c.min_x,
			c.min_y,
			c.max_x,
			c.max_y,
		)
	}

	// A depth beyond 64 changes nothing more, and the rectangle stays inside the
	// box.
	box := Box{{0, 0, 0}, {1000, 1000, 0}}
	a0, a1, a2, a3 := inner_rect(box, 64)
	b0, b1, b2, b3 := inner_rect(box, 1_000_000)
	testing.expect(
		t,
		a0 == b0 && a1 == b1 && a2 == b2 && a3 == b3,
		"the inner rectangle at depth 1,000,000 is not that at depth 64",
	)
	testing.expect(
		t,
		b0 >= 0 && b1 >= 0 && b2 <= 1000 && b3 <= 1000,
		"the rectangle leaves its box",
	)
}

@(test)
test_has_box_is_true_for_every_node :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)

	packages := 0
	for node, i in g.snap.nodes {
		testing.expectf(t, has_box(&g, i32(i)), "has_box(%s) is not true", node.id)
		if node.kind == .Package {
			packages += 1
		}
	}
	// app, app/sub/dir, and ext: the fixture also has types, interfaces,
	// functions, and methods, and they have boxes too.
	testing.expect_value(t, packages, 3)
	testing.expect(t, len(g.snap.nodes) > packages, "the fixture has nodes that are not packages")

	// A number that is no node has no box.
	testing.expect(t, !has_box(&g, -1), "has_box(-1)")
	testing.expect(t, !has_box(&g, i32(len(g.snap.nodes))), "has_box(len(nodes))")
	testing.expect(t, !has_box(&g, max(i32)), "has_box(max(i32))")
}

@(test)
test_the_plane_layout_of_the_fixtures :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		l := compute(&g, .Flat)
		defer destroy(&l)
		check_plane(t, &g, &l, true, rel)
	}
}

// A graph with nested groups, packages of different sizes, imports, and
// external packages:
//
//	. (group)           app: Run, Server, Server.Start
//	  cmd               a group without a package of its own
//	    cmd/other       the package app/cmd/other
//	    cmd/tool        app/cmd/tool: main
//	  deep/x/y          app/deep/x/y (the directories above it hold no package)
//	  internal/store    app/internal/store: Store, Store.Get, Open
//	external            ext/a and ext/b
@(private = "file")
nested_stream :: proc() -> (s: Stream) {
	add_package(&s, "app", ".")
	add_decl(&s, "app#Run", "Run", "function", "app")
	add_decl(&s, "app#Server", "Server", "type", "app")
	add_decl(&s, "app#Server.Start", "Start", "method", "app#Server")
	add_package(&s, "app/cmd/other", "cmd/other")
	add_package(&s, "app/cmd/tool", "cmd/tool")
	add_decl(&s, "app/cmd/tool#main", "main", "function", "app/cmd/tool")
	add_package(&s, "app/deep/x/y", "deep/x/y")
	add_package(&s, "app/internal/store", "internal/store")
	add_decl(&s, "app/internal/store#Open", "Open", "function", "app/internal/store")
	add_decl(&s, "app/internal/store#Store", "Store", "interface", "app/internal/store")
	add_decl(&s, "app/internal/store#Store.Get", "Get", "method", "app/internal/store#Store")
	add_external(&s, "ext/a")
	add_external(&s, "ext/b")
	add_imports(&s, "app", "app/cmd/tool")
	add_imports(&s, "app", "app/deep/x/y")
	add_imports(&s, "app", "app/internal/store")
	add_imports(&s, "app", "ext/a")
	add_imports(&s, "app/cmd/tool", "app/internal/store")
	add_imports(&s, "app/internal/store", "ext/b")
	return
}

// The index of the group with this path.
@(private = "file")
group_index :: proc(t: ^testing.T, g: ^graph.Graph, path: string, loc := #caller_location) -> i32 {
	for group, i in g.groups {
		if group.path == path {
			return i32(i)
		}
	}
	testing.expectf(t, false, "no group %q", path, loc = loc)
	return -1
}

@(private = "file")
node_index :: proc(t: ^testing.T, g: ^graph.Graph, id: string, loc := #caller_location) -> i32 {
	index, found := graph.find_node(g, id)
	testing.expectf(t, found, "no node %q", id, loc = loc)
	return index
}

@(test)
test_the_plane_layout_of_a_nested_stream :: proc(t: ^testing.T) {
	s := nested_stream()
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	l := compute(&g, .Flat)
	defer destroy(&l)
	if !check_plane(t, &g, &l, true, "nested") {
		return
	}

	// The groups the graph made, with the depth of each: a root group is 0 and
	// each level of groups adds 1, and a package is one deeper than its group.
	Group_Depth :: struct {
		path:  string,
		depth: i32,
	}
	groups := []Group_Depth {
		{".", 0},
		{"cmd", 1},
		{"cmd/other", 2},
		{"cmd/tool", 2},
		{"deep/x/y", 1},
		{"internal/store", 1},
		{"", 0}, // the external group
	}
	testing.expect_value(t, len(g.groups), len(groups))
	for want in groups {
		gi := group_index(t, &g, want.path)
		if gi < 0 {
			continue
		}
		testing.expectf(
			t,
			l.group_depth[gi] == want.depth,
			"the depth of group %q is %d, want %d",
			want.path,
			l.group_depth[gi],
			want.depth,
		)
	}
	// The depth of a node is that of its group plus 1 for a package, plus 2 for a
	// type, an interface, or a function, and plus 3 for a method.
	Node_Depth :: struct {
		id:    string,
		depth: i32,
	}
	nodes := []Node_Depth {
		{"app", 1},
		{"app#Run", 2},
		{"app#Server", 2},
		{"app#Server.Start", 3},
		{"app/cmd/other", 3},
		{"app/cmd/tool", 3},
		{"app/cmd/tool#main", 4},
		{"app/deep/x/y", 2},
		{"app/internal/store", 2},
		{"app/internal/store#Open", 3},
		{"app/internal/store#Store", 3},
		{"app/internal/store#Store.Get", 4},
		{"ext/a", 1},
		{"ext/b", 1},
	}
	for want in nodes {
		n := node_index(t, &g, want.id)
		if n < 0 {
			continue
		}
		testing.expectf(
			t,
			l.node_depth[n] == want.depth,
			"the depth of %q is %d, want %d",
			want.id,
			l.node_depth[n],
			want.depth,
		)
	}
}

// Expects box `a` to be a real box that lies left of box `b`, another real
// box: it ends where `b` begins, or before.
@(private = "file")
expect_left_of :: proc(t: ^testing.T, a, b: Box, what_a, what_b: string, loc := #caller_location) {
	testing.expectf(
		t,
		box_ok(a) && box_ok(b),
		"%s (%v) or %s (%v) is an empty box",
		what_a,
		a,
		what_b,
		b,
		loc = loc,
	)
	testing.expectf(
		t,
		a.max.x <= b.min.x + EPS,
		"%s (x %g to %g) is not left of %s (x %g to %g)",
		what_a,
		a.min.x,
		a.max.x,
		what_b,
		b.min.x,
		b.max.x,
		loc = loc,
	)
}

// Equal weights are ordered groups before packages, then by path or ID, and the
// first item of a wide rectangle takes its left column.
@(test)
test_equal_weights_order_groups_before_packages_then_by_name :: proc(t: ^testing.T) {
	{
		// The module root holds the package p and the group g, each weighing 1.
		s: Stream
		add_package(&s, "p", ".")
		add_package(&s, "q", "g")
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer graph.destroy(&g)
		l := compute(&g, .Flat)
		defer destroy(&l)

		group := group_index(t, &g, "g")
		p := node_index(t, &g, "p")
		if group < 0 || p < 0 {
			return
		}
		expect_left_of(t, l.groups[group], l.nodes[p], "the group g", "the package p")
	}
	{
		// Two packages of equal weight: the smaller ID first, whatever the order
		// of the stream.
		s: Stream
		add_package(&s, "b", ".")
		add_package(&s, "a", ".")
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer graph.destroy(&g)
		l := compute(&g, .Flat)
		defer destroy(&l)

		a := node_index(t, &g, "a")
		b := node_index(t, &g, "b")
		if a < 0 || b < 0 {
			return
		}
		expect_left_of(t, l.nodes[a], l.nodes[b], "the package a", "the package b")
	}
}

// ---------------------------------------------------------------------------
// Cycle 2: weights.

// Two sibling groups of the weight 8 each:
//
//	pk     pk/a: one function (weight 2); pk/z: two types and three methods (6)
//	other  other/x: seven functions (8)
//
// The heavier package has the larger ID, so that the weight, and not the ID,
// decides who comes first.
@(private = "file")
weights_stream :: proc() -> (s: Stream) {
	add_package(&s, "pk/a", "pk")
	add_decl(&s, "pk/a#F", "F", "function", "pk/a")
	add_package(&s, "pk/z", "pk")
	add_decl(&s, "pk/z#T1", "T1", "type", "pk/z")
	add_decl(&s, "pk/z#T1.A", "A", "method", "pk/z#T1")
	add_decl(&s, "pk/z#T1.B", "B", "method", "pk/z#T1")
	add_decl(&s, "pk/z#T2", "T2", "type", "pk/z")
	add_decl(&s, "pk/z#T2.C", "C", "method", "pk/z#T2")
	add_package(&s, "other/x", "other")
	for name in ([?]string{"F1", "F2", "F3", "F4", "F5", "F6", "F7"}) {
		add_decl(&s, fmt.tprintf("other/x#%s", name), name, "function", "other/x")
	}
	return
}

@(test)
test_a_package_weighs_one_plus_its_descendants :: proc(t: ^testing.T) {
	s := weights_stream()
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	l := compute(&g, .Flat)
	defer destroy(&l)
	if !check_plane(t, &g, &l, true, "weights") {
		return
	}

	a := node_index(t, &g, "pk/a")
	z := node_index(t, &g, "pk/z")
	x := node_index(t, &g, "other/x")
	pk := group_index(t, &g, "pk")
	other := group_index(t, &g, "other")
	if a < 0 || z < 0 || x < 0 || pk < 0 || other < 0 {
		return
	}
	testing.expect_value(t, package_weight(&g, a), 2)
	testing.expect_value(t, package_weight(&g, z), 6)
	testing.expect_value(t, package_weight(&g, x), 8)

	// Weights 6 and 2: the areas are in the ratio 3 : 1.
	ratio := box_area(l.nodes[z]) / box_area(l.nodes[a])
	testing.expectf(
		t,
		abs(ratio - 3) <= 0.15,
		"the area of pk/z over that of pk/a is %g, want 3 (weights 6 and 2)",
		ratio,
	)

	// A group weighs the sum of its members: pk (2 + 6) and other (8) have the
	// same area.
	ratio = box_area(l.groups[pk]) / box_area(l.groups[other])
	testing.expectf(
		t,
		abs(ratio - 1) <= 0.05,
		"the area of the group pk over that of the group other is %g, want 1 (weights 8 and 8)",
		ratio,
	)

	// The heavier package comes first, though its ID is the larger: in the
	// portrait rectangle of the group, the first item takes the top band.
	testing.expectf(
		t,
		l.nodes[z].max.y <= l.nodes[a].min.y + EPS,
		"pk/z (y %g to %g, weight 6) is not above pk/a (y %g to %g, weight 2)",
		l.nodes[z].min.y,
		l.nodes[z].max.y,
		l.nodes[a].min.y,
		l.nodes[a].max.y,
	)
}

// A package whose declarations have the weights 3, 1, and 1, and whose IDs
// order the other way: the heavy type has the largest ID, so that the weight,
// and not the ID, decides who comes first, and the two functions of weight 1
// are ordered by their IDs.
//
//	p        the only package, so its box is the module root group's whole inner rectangle
//	  p#Z    a type with two methods: weight 3
//	    p#Z.M1, p#Z.M2   two methods of weight 1 each
//	  p#A, p#B   two functions of weight 1 each
@(private = "file")
declarations_stream :: proc() -> (s: Stream) {
	add_package(&s, "p", ".")
	add_decl(&s, "p#B", "B", "function", "p")
	add_decl(&s, "p#Z", "Z", "type", "p")
	add_decl(&s, "p#A", "A", "function", "p")
	add_decl(&s, "p#Z.M2", "M2", "method", "p#Z")
	add_decl(&s, "p#Z.M1", "M1", "method", "p#Z")
	return
}

// A package's declarations are weighed by 1 plus their methods and ordered
// like any other items: heavier first, then by ID. The inner rectangle of the
// package is wide, so the first item takes the left column and the rest are
// laid in bands from the top; the type's inner rectangle is tall, so its first
// method takes the top band.
@(test)
test_declarations_and_methods_are_weighed_and_ordered_like_packages :: proc(t: ^testing.T) {
	s := declarations_stream()
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	for meaning in MEANINGS {
		l := compute(&g, meaning)
		defer destroy(&l)
		if !check_plane(t, &g, &l, true, "declarations") {
			continue
		}
		z := node_index(t, &g, "p#Z")
		a := node_index(t, &g, "p#A")
		b := node_index(t, &g, "p#B")
		m1 := node_index(t, &g, "p#Z.M1")
		m2 := node_index(t, &g, "p#Z.M2")
		if z < 0 || a < 0 || b < 0 || m1 < 0 || m2 < 0 {
			return
		}
		testing.expect_value(t, declaration_weight(&g, z), 3)
		testing.expect_value(t, declaration_weight(&g, a), 1)

		// The type of weight 3 is first, though its ID is the largest, and takes
		// three times the area of a function.
		expect_left_of(t, l.nodes[z], l.nodes[a], "the type p#Z", "the function p#A")
		expect_left_of(t, l.nodes[z], l.nodes[b], "the type p#Z", "the function p#B")
		ratio := box_area(l.nodes[z]) / box_area(l.nodes[a])
		testing.expectf(
			t,
			abs(ratio - 3) <= 0.1,
			"the area of p#Z over that of p#A is %g, want 3 (weights 3 and 1)",
			ratio,
		)

		// Equal weights: the smaller ID comes first, here above, in the narrow
		// column that is left.
		testing.expectf(
			t,
			l.nodes[a].max.y <= l.nodes[b].min.y + EPS,
			"p#A (y %g to %g) is not above p#B (y %g to %g)",
			l.nodes[a].min.y,
			l.nodes[a].max.y,
			l.nodes[b].min.y,
			l.nodes[b].max.y,
		)
		testing.expectf(
			t,
			l.nodes[m1].max.y <= l.nodes[m2].min.y + EPS,
			"p#Z.M1 (y %g to %g) is not above p#Z.M2 (y %g to %g)",
			l.nodes[m1].min.y,
			l.nodes[m1].max.y,
			l.nodes[m2].min.y,
			l.nodes[m2].max.y,
		)
	}
}

// The nested stream with the declarations of its two external packages, as the
// analyzer records those that a call reaches: a type with two methods and a
// function in ext/a, and an interface with one method in ext/b.
@(private = "file")
nested_stream_with_external_declarations :: proc() -> (s: Stream) {
	s = nested_stream()
	add_external_decl(&s, "ext/a#Client", "Client", "type", "ext/a")
	add_external_decl(&s, "ext/a#Client.Close", "Close", "method", "ext/a#Client")
	add_external_decl(&s, "ext/a#Client.Do", "Do", "method", "ext/a#Client")
	add_external_decl(&s, "ext/a#New", "New", "function", "ext/a")
	add_external_decl(&s, "ext/b#Reader", "Reader", "interface", "ext/b")
	add_external_decl(&s, "ext/b#Reader.Read", "Read", "method", "ext/b#Reader")
	return
}

// An external package weighs 1 whatever it contains, so the declarations that
// the analyzer records for it do not change a box of any group or package: the
// overview is the one that the packages alone give, and an expanded external
// package shows its declarations inside its small box. A package of the module
// still weighs 1 plus its descendants.
@(test)
test_external_declarations_do_not_move_any_group_or_package :: proc(t: ^testing.T) {
	with_declarations := nested_stream_with_external_declarations()
	without := nested_stream()
	a, a_ok := stream_graph(t, &with_declarations)
	b, b_ok := stream_graph(t, &without)
	if !a_ok || !b_ok {
		if a_ok {
			graph.destroy(&a)
		}
		if b_ok {
			graph.destroy(&b)
		}
		return
	}
	defer graph.destroy(&a)
	defer graph.destroy(&b)
	if !testing.expectf(
		   t,
		   len(a.snap.nodes) == len(b.snap.nodes) + 6,
		   "the stream with external declarations has %d nodes, the other %d: want 6 more",
		   len(a.snap.nodes),
		   len(b.snap.nodes),
	   ) ||
	   !testing.expect_value(t, len(a.groups), len(b.groups)) {
		return
	}

	for meaning in MEANINGS {
		la := compute(&a, meaning)
		defer destroy(&la)
		lb := compute(&b, meaning)
		defer destroy(&lb)
		what := fmt.tprintf("%v", meaning)
		if !check_plane(t, &a, &la, true, what) || !check_plane(t, &b, &lb, true, what) {
			continue
		}
		for group, gi in b.groups {
			// The group trees are the same: declarations make no group.
			testing.expect_value(t, a.groups[gi].path, group.path)
			testing.expectf(
				t,
				la.groups[gi] == lb.groups[gi],
				"%v: the box of group %q is %v with the external declarations, %v without",
				meaning,
				group.path,
				la.groups[gi],
				lb.groups[gi],
			)
		}
		for node, i in b.snap.nodes {
			if node.kind != .Package {
				continue
			}
			index, found := graph.find_node(&a, node.id)
			if !testing.expectf(t, found, "%v: the package %q is missing", meaning, node.id) {
				continue
			}
			testing.expectf(
				t,
				la.nodes[index] == lb.nodes[i],
				"%v: the box of package %q is %v with the external declarations, %v without",
				meaning,
				node.id,
				la.nodes[index],
				lb.nodes[i],
			)
		}

		// The external declarations lie inside their package, which is as small as
		// any package of weight 1.
		client := node_index(t, &a, "ext/a#Client")
		package_a := node_index(t, &a, "ext/a")
		if client < 0 || package_a < 0 {
			continue
		}
		x0, y0, x1, y1 := inner_rect(la.nodes[package_a], int(la.node_depth[package_a]))
		inside := la.nodes[client]
		testing.expectf(
			t,
			inside.min.x >= x0 - EPS &&
			inside.min.y >= y0 - EPS &&
			inside.max.x <= x1 + EPS &&
			inside.max.y <= y1 + EPS,
			"%v: ext/a#Client %v lies outside the inner rectangle of ext/a (%g, %g to %g, %g)",
			meaning,
			inside,
			x0,
			y0,
			x1,
			y1,
		)
	}
}

// ---------------------------------------------------------------------------
// Cycle 3: heights.

@(private = "file")
MEANINGS :: [?]Meaning{.Flat, .Import_Layer}

// A graph of the tests with a name for the failure messages.
@(private = "file")
Named_Graph :: struct {
	name: string,
	g:    graph.Graph,
}

// The graphs that the tests of every meaning run on: the fixtures and the
// hand-written streams. Free them with destroy_graphs.
@(private = "file")
sample_graphs :: proc(t: ^testing.T) -> (graphs: [dynamic]Named_Graph) {
	for rel in FIXTURE_FILES {
		if g, ok := load_fixture(t, rel); ok {
			append(&graphs, Named_Graph{rel, g})
		}
	}
	{
		s := nested_stream()
		if g, ok := stream_graph(t, &s); ok {
			append(&graphs, Named_Graph{"nested", g})
		}
	}
	{
		s := weights_stream()
		if g, ok := stream_graph(t, &s); ok {
			append(&graphs, Named_Graph{"weights", g})
		}
	}
	{
		s := nested_stream_with_external_declarations()
		if g, ok := stream_graph(t, &s); ok {
			append(&graphs, Named_Graph{"nested with external declarations", g})
		}
	}
	return
}

@(private = "file")
destroy_graphs :: proc(graphs: ^[dynamic]Named_Graph) {
	for &named in graphs {
		graph.destroy(&named.g)
	}
	delete(graphs^)
}

@(private = "file")
expect_z :: proc(t: ^testing.T, b: Box, bottom, top: f32, what, id: string) {
	testing.expectf(
		t,
		approx(b.min.z, bottom) && approx(b.max.z, top),
		"%s: %s has z %g to %g, want %g to %g",
		what,
		id,
		b.min.z,
		b.max.z,
		bottom,
		top,
	)
}

// The z of every box, as the rules of each meaning define it, with the numbers
// written out: LEVEL is 20, so a Flat step is 0.2; a group lies on the ground
// 0.2 thick; a package stands 40 above the ground per import layer and is 10
// thick; a type, an interface, or a function stands on the top of its package
// and is 5 thick; a method stands on the top of its type or interface and is 5
// thick.
@(private = "file")
check_heights :: proc(t: ^testing.T, g: ^graph.Graph, l: ^Layout, what: string) {
	layers: []i32
	if l.meaning == .Import_Layer {
		layers, _ = graph.import_layers(g)
	}
	defer delete(layers)

	for group, gi in g.groups {
		switch l.meaning {
		case .Flat:
			bottom := f32(group.depth) * 0.2
			expect_z(t, l.groups[gi], bottom, bottom + 0.2, what, group.path)
		case .Import_Layer:
			expect_z(t, l.groups[gi], 0, 0.2, what, group.path)
		}
	}
	for node, i in g.snap.nodes {
		package_index := g.package_of[i]
		// The containment depth: a package is one level below its group, a type,
		// an interface, or a function two, and a method three.
		below_group: i32 = 2
		#partial switch node.kind {
		case .Package:
			below_group = 1
		case .Method:
			below_group = 3
		}
		switch l.meaning {
		case .Flat:
			bottom := f32(g.groups[g.group_of[package_index]].depth + below_group) * 0.2
			expect_z(t, l.nodes[i], bottom, bottom + 0.2, what, node.id)
		case .Import_Layer:
			// The package's floor, then its roof, which a declaration stands on, then
			// a declaration's roof, which a method stands on.
			floor := f32(layers[package_index]) * 40
			bottom := floor
			thickness: f32 = 10
			switch below_group {
			case 2:
				bottom, thickness = floor + 10, 5
			case 3:
				bottom, thickness = floor + 10 + 5, 5
			}
			expect_z(t, l.nodes[i], bottom, bottom + thickness, what, node.id)
		}
	}
}

@(test)
test_heights_follow_the_meaning :: proc(t: ^testing.T) {
	graphs := sample_graphs(t)
	defer destroy_graphs(&graphs)
	for &named in graphs {
		for meaning in MEANINGS {
			l := compute(&named.g, meaning)
			defer destroy(&l)
			if check_plane(t, &named.g, &l, true, named.name) {
				check_heights(t, &named.g, &l, named.name)
			}
		}
	}
}

// The heights of a few boxes, spelled out for the nested stream.
@(test)
test_heights_of_the_nested_stream :: proc(t: ^testing.T) {
	s := nested_stream()
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer graph.destroy(&g)

	Height :: struct {
		id:           string,
		is_group:     bool,
		flat:         [2]f32, // bottom and top
		import_layer: [2]f32,
	}
	// A root group is depth 0, "cmd" 1, "cmd/tool" 2, and a package one deeper
	// than its group, a function or a type another one, a method yet another.
	// The import layers: ext/a, ext/b, deep/x/y, and cmd/other 0, store 1 (it
	// imports ext/b), cmd/tool 2 (it imports store), app 3. A declaration stands
	// on its package's roof and is 5 thick, a method on its type's roof.
	heights := []Height {
		{".", true, {0, 0.2}, {0, 0.2}},
		{"cmd/tool", true, {0.4, 0.6}, {0, 0.2}},
		{"", true, {0, 0.2}, {0, 0.2}},
		{"app", false, {0.2, 0.4}, {120, 130}},
		{"app#Run", false, {0.4, 0.6}, {130, 135}},
		{"app#Server", false, {0.4, 0.6}, {130, 135}},
		{"app#Server.Start", false, {0.6, 0.8}, {135, 140}},
		{"app/cmd/tool", false, {0.6, 0.8}, {80, 90}},
		{"app/cmd/tool#main", false, {0.8, 1.0}, {90, 95}},
		{"app/cmd/other", false, {0.6, 0.8}, {0, 10}},
		{"app/internal/store", false, {0.4, 0.6}, {40, 50}},
		{"app/internal/store#Open", false, {0.6, 0.8}, {50, 55}},
		{"app/internal/store#Store", false, {0.6, 0.8}, {50, 55}},
		{"app/internal/store#Store.Get", false, {0.8, 1.0}, {55, 60}},
		{"app/deep/x/y", false, {0.4, 0.6}, {0, 10}},
		{"ext/a", false, {0.2, 0.4}, {0, 10}},
	}
	for meaning in MEANINGS {
		l := compute(&g, meaning)
		defer destroy(&l)
		if !check_plane(t, &g, &l, true, "nested") {
			continue
		}
		for want in heights {
			bottom_top := want.flat if meaning == .Flat else want.import_layer
			b: Box
			if want.is_group {
				gi := group_index(t, &g, want.id)
				if gi < 0 {
					continue
				}
				b = l.groups[gi]
			} else {
				n := node_index(t, &g, want.id)
				if n < 0 {
					continue
				}
				b = l.nodes[n]
			}
			expect_z(t, b, bottom_top[0], bottom_top[1], fmt.tprintf("%v", meaning), want.id)
		}
	}
}

// Both meanings put every box at the same place in the plane.
@(test)
test_the_plane_does_not_depend_on_the_meaning :: proc(t: ^testing.T) {
	graphs := sample_graphs(t)
	defer destroy_graphs(&graphs)
	for &named in graphs {
		flat := compute(&named.g, .Flat)
		defer destroy(&flat)
		layers := compute(&named.g, .Import_Layer)
		defer destroy(&layers)
		if !testing.expect_value(t, len(flat.nodes), len(layers.nodes)) ||
		   !testing.expect_value(t, len(flat.groups), len(layers.groups)) {
			continue
		}
		for b, i in flat.nodes {
			o := layers.nodes[i]
			testing.expectf(
				t,
				b.min.x == o.min.x &&
				b.min.y == o.min.y &&
				b.max.x == o.max.x &&
				b.max.y == o.max.y,
				"%s: the plane box of node %s differs between the meanings",
				named.name,
				named.g.snap.nodes[i].id,
			)
		}
		for b, i in flat.groups {
			o := layers.groups[i]
			testing.expectf(
				t,
				b.min.x == o.min.x &&
				b.min.y == o.min.y &&
				b.max.x == o.max.x &&
				b.max.y == o.max.y,
				"%s: the plane box of group %q differs between the meanings",
				named.name,
				named.g.groups[i].path,
			)
		}
	}
}

// The extent is the root square in the plane and the boxes of the groups and
// the packages in z: the camera's fit of the overview does not change with the
// declarations and the methods that stand on those boxes.
@(test)
test_the_extent_spans_the_root_square_and_every_box_of_a_group_or_package :: proc(t: ^testing.T) {
	graphs := sample_graphs(t)
	defer destroy_graphs(&graphs)
	for &named in graphs {
		for meaning in MEANINGS {
			l := compute(&named.g, meaning)
			defer destroy(&l)

			lo, hi: f32 = max(f32), min(f32)
			for b in l.groups {
				lo = min(lo, b.min.z)
				hi = max(hi, b.max.z)
			}
			for node, i in named.g.snap.nodes {
				if node.kind == .Package {
					lo = min(lo, l.nodes[i].min.z)
					hi = max(hi, l.nodes[i].max.z)
				}
			}
			what := fmt.tprintf("%s, %v", named.name, meaning)
			testing.expectf(
				t,
				l.extent == Box{{0, 0, lo}, {ROOT_SIZE, ROOT_SIZE, hi}},
				"%s: the extent is %v, want the root square with z %g to %g",
				what,
				l.extent,
				lo,
				hi,
			)
		}
	}
}

// A declaration or a method may reach higher than the extent, which holds the
// groups and the packages only: in the nested stream the highest package, app,
// stands at 120 to 130 in the Import_Layer layout, and the method that stands
// on its type reaches 140; in the Flat layout the deepest package ends at 0.8
// and the function that lies on it at 1.0.
@(test)
test_the_extent_leaves_out_declarations_and_methods :: proc(t: ^testing.T) {
	s := nested_stream()
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	start := node_index(t, &g, "app#Server.Start")
	main := node_index(t, &g, "app/cmd/tool#main")
	if start < 0 || main < 0 {
		return
	}

	flat := compute(&g, .Flat)
	defer destroy(&flat)
	testing.expectf(
		t,
		approx(flat.extent.max.z, 0.8) && approx(flat.nodes[main].max.z, 1.0),
		"Flat: the extent reaches %g, want 0.8, and the function lies up to %g, want 1.0",
		flat.extent.max.z,
		flat.nodes[main].max.z,
	)

	layers := compute(&g, .Import_Layer)
	defer destroy(&layers)
	testing.expectf(
		t,
		approx(layers.extent.max.z, 130) && approx(layers.nodes[start].max.z, 140),
		"Import_Layer: the extent reaches %g, want 130, and the method up to %g, want 140",
		layers.extent.max.z,
		layers.nodes[start].max.z,
	)
	testing.expect_value(t, layers.extent.min, [3]f32{0, 0, 0})
	testing.expect_value(t, flat.extent.min, [3]f32{0, 0, 0})
}

// ---------------------------------------------------------------------------
// Cycle 4: degenerate input.

@(private = "file")
finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private = "file")
box_finite :: proc(b: Box) -> bool {
	for axis in 0 ..< 3 {
		if !finite(b.min[axis]) || !finite(b.max[axis]) {
			return false
		}
	}
	return true
}

// Expects every coordinate of every box and of the extent to be finite: no NaN
// and no infinity. Reports the first box of each kind that is not, so that a
// long chain does not flood the log.
@(private = "file")
check_finite :: proc(t: ^testing.T, g: ^graph.Graph, l: ^Layout, what: string) -> bool {
	ok := true
	for b, i in l.groups {
		if !box_finite(b) {
			testing.expectf(
				t,
				false,
				"%s: group %d (%q) has a coordinate that is NaN or infinite: %v",
				what,
				i,
				g.groups[i].path,
				b,
			)
			ok = false
			break
		}
	}
	for node, i in g.snap.nodes {
		if !box_finite(l.nodes[i]) {
			testing.expectf(
				t,
				false,
				"%s: %v %q has a coordinate that is NaN or infinite: %v",
				what,
				node.kind,
				node.id,
				l.nodes[i],
			)
			ok = false
			break
		}
	}
	if !box_finite(l.extent) {
		testing.expectf(t, false, "%s: the extent is not finite: %v", what, l.extent)
		ok = false
	}
	return ok
}

// A graph without any node gives an empty layout whose extent is the root
// square, flat at height 0.
@(test)
test_an_empty_graph_has_an_empty_layout :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/minimal.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	for meaning in MEANINGS {
		l := compute(&g, meaning)
		defer destroy(&l)
		testing.expect_value(t, len(l.groups), 0)
		testing.expect_value(t, len(l.nodes), 0)
		testing.expect_value(t, len(l.group_depth), 0)
		testing.expect_value(t, len(l.node_depth), 0)
		testing.expect_value(t, l.meaning, meaning)
		testing.expectf(
			t,
			l.extent == Box{{0, 0, 0}, {ROOT_SIZE, ROOT_SIZE, 0}},
			"%v: the extent is %v, want the root square at height 0",
			meaning,
			l.extent,
		)
		check_finite(t, &g, &l, "minimal")
	}
}

// `depth` nested package directories "a", "a/a", "a/a/a", and so on, each with
// a package that has one function: every group holds a package and the next
// group, so each container has two items.
@(private = "file")
chain_stream :: proc(depth: int) -> (s: Stream) {
	for k in 0 ..< depth {
		dir := strings.repeat("a/", k + 1, context.temp_allocator)
		dir = dir[:len(dir) - 1]
		id := fmt.tprintf("p%04d", k)
		add_package(&s, id, dir)
		add_decl(&s, fmt.tprintf("%s#F", id), "F", "function", id)
		free_all(context.temp_allocator)
	}
	return
}

// Each level of a chain shrinks its box, and below some depth a box collapses
// to a point in 32-bit floats. The coordinates must stay finite, and the
// children must stay inside their container, however deep the chain is.
@(test)
test_a_deep_chain_of_groups_has_finite_coordinates :: proc(t: ^testing.T) {
	for depth in ([?]int{200, 2000}) {
		s := chain_stream(depth)
		g, ok := stream_graph(t, &s)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		if !testing.expect_value(t, len(g.groups), depth) {
			continue
		}
		for meaning in MEANINGS {
			l := compute(&g, meaning)
			defer destroy(&l)

			what := fmt.aprintf("chain of %d, %v", depth, meaning)
			defer delete(what)
			if check_lengths(t, &g, &l) && check_finite(t, &g, &l, what) {
				check_containers(t, &g, &l, false, what)
			}
			// The top of the chain is a real box.
			testing.expectf(
				t,
				box_ok(l.groups[0]),
				"%s: the first group is empty: %v",
				what,
				l.groups[0],
			)
		}
	}
}

// The treemap itself, on the rectangles and the weights that a layout of a
// valid graph does not reach (the areas follow the weights, so a box does not
// collapse in practice) but that it must survive: every cell is finite and
// inside the rectangle.
@(test)
test_squarify_survives_degenerate_rectangles_and_weights :: proc(t: ^testing.T) {
	Case :: struct {
		name:    string,
		rect:    Rect,
		weights: []f64,
	}
	cases := []Case {
		{"a point", Rect{5, 5, 5, 5}, {3, 1}},
		{"a point and one item", Rect{5, 5, 5, 5}, {3}},
		{"no width", Rect{5, 5, 5, 15}, {3, 1}},
		{"no height", Rect{5, 5, 15, 5}, {3, 1, 1}},
		{"a thin rectangle", Rect{0, 0, 1e-300, 1e-300}, {3, 1}},
		{"zero weights", Rect{0, 0, 100, 100}, {0, 0}},
		{"one item without weight", Rect{0, 0, 100, 100}, {0}},
		{"no item", Rect{0, 0, 100, 100}, {}},
	}
	for c in cases {
		items := make([]Item, len(c.weights))
		defer delete(items)
		cells := make([]Rect, len(c.weights))
		defer delete(cells)
		for weight, i in c.weights {
			items[i] = Item {
				weight = weight,
			}
		}
		squarify(items, c.rect, cells)
		for cell, i in cells {
			finite_cell :=
				!math.is_nan(cell.x0) &&
				!math.is_nan(cell.y0) &&
				!math.is_nan(cell.x1) &&
				!math.is_nan(cell.y1) &&
				!math.is_inf(cell.x0) &&
				!math.is_inf(cell.y0) &&
				!math.is_inf(cell.x1) &&
				!math.is_inf(cell.y1)
			testing.expectf(t, finite_cell, "%s: cell %d is not finite: %v", c.name, i, cell)
			testing.expectf(
				t,
				cell.x0 >= c.rect.x0 &&
				cell.y0 >= c.rect.y0 &&
				cell.x1 <= c.rect.x1 &&
				cell.y1 <= c.rect.y1 &&
				cell.x0 <= cell.x1 &&
				cell.y0 <= cell.y1,
				"%s: cell %d, %v, is not inside the rectangle %v",
				c.name,
				i,
				cell,
				c.rect,
			)
		}
	}
}

// On an ordinary rectangle the cells tile it, and each area is in proportion to
// its weight.
@(test)
test_squarify_tiles_a_rectangle_in_proportion_to_the_weights :: proc(t: ^testing.T) {
	weights := [?]f64{10, 6, 3, 3, 2, 1, 1}
	rect := Rect{10, 20, 410, 320}
	items: [len(weights)]Item
	cells: [len(weights)]Rect
	total := 0.0
	for weight, i in weights {
		items[i] = Item {
			weight = weight,
		}
		total += weight
	}
	squarify(items[:], rect, cells[:])

	area := (rect.x1 - rect.x0) * (rect.y1 - rect.y0)
	sum := 0.0
	for cell, i in cells {
		cell_area := (cell.x1 - cell.x0) * (cell.y1 - cell.y0)
		sum += cell_area
		want := area * weights[i] / total
		testing.expectf(
			t,
			abs(cell_area - want) <= 1e-6 * area,
			"cell %d has an area of %g, want %g (weight %g of %g)",
			i,
			cell_area,
			want,
			weights[i],
			total,
		)
		testing.expectf(
			t,
			cell.x0 >= rect.x0 - 1e-9 &&
			cell.y0 >= rect.y0 - 1e-9 &&
			cell.x1 <= rect.x1 + 1e-9 &&
			cell.y1 <= rect.y1 + 1e-9,
			"cell %d, %v, is not inside the rectangle %v",
			i,
			cell,
			rect,
		)
	}
	testing.expectf(t, abs(sum - area) <= 1e-6 * area, "the cells cover %g of %g", sum, area)
}

// ---------------------------------------------------------------------------
// Cycle 5: the hash, and independence of the order of the records.

// The bytes that the hash covers, written out another way than hash writes
// them: for every node in node order, its ID and its box, then for every group
// in group order, its path and its box; a box is min x, y, z and max x, y, z,
// each as the four bytes of its IEEE-754 bits, least significant first, with -0
// as 0.
@(private = "file")
hashed_bytes :: proc(g: ^graph.Graph, l: ^Layout) -> [dynamic]byte {
	bytes: [dynamic]byte
	put_box :: proc(bytes: ^[dynamic]byte, b: Box) {
		for corner in ([2][3]f32{b.min, b.max}) {
			for value in corner {
				bits := transmute(u32)value
				if bits == 0x8000_0000 {
					bits = 0
				}
				for _ in 0 ..< 4 {
					append(bytes, byte(bits & 0xff))
					bits >>= 8
				}
			}
		}
	}
	for node, i in g.snap.nodes {
		append_string(&bytes, node.id)
		put_box(&bytes, l.nodes[i])
	}
	for group, i in g.groups {
		append_string(&bytes, group.path)
		put_box(&bytes, l.groups[i])
	}
	return bytes
}

// FNV-1a, 64 bits, with its constants written out.
@(private = "file")
fnv_1a :: proc(bytes: []byte) -> u64 {
	h := u64(14695981039346656037)
	for b in bytes {
		h = (h ~ u64(b)) * 1099511628211
	}
	return h
}

@(test)
test_hash_is_fnv_1a_over_the_ids_paths_and_boxes :: proc(t: ^testing.T) {
	graphs := sample_graphs(t)
	defer destroy_graphs(&graphs)
	if g, ok := load_fixture(t, "valid/minimal.jsonl"); ok {
		append(&graphs, Named_Graph{"minimal", g})
	}
	for &named in graphs {
		for meaning in MEANINGS {
			l := compute(&named.g, meaning)
			defer destroy(&l)
			bytes := hashed_bytes(&named.g, &l)
			defer delete(bytes)
			want := fnv_1a(bytes[:])
			got := hash(&named.g, &l)
			testing.expectf(
				t,
				got == want,
				"%s, %v: hash is %016x, want %016x",
				named.name,
				meaning,
				got,
				want,
			)
		}
	}
}

// The hash of a float does not tell 0 from -0, and tells other values apart.
@(test)
test_hash_f32_counts_negative_zero_as_zero :: proc(t: ^testing.T) {
	seed := u64(14695981039346656037)
	negative_zero := transmute(f32)u32(0x8000_0000)
	testing.expect_value(t, hash_f32(seed, negative_zero), hash_f32(seed, 0))
	testing.expect(t, hash_f32(seed, 1) != hash_f32(seed, 0), "1 and 0 have the same hash")
	testing.expect(t, hash_f32(seed, 1) != hash_f32(seed, -1), "1 and -1 have the same hash")
	// The IEEE-754 bits of 1 are 0x3f800000, least significant byte first.
	bytes := [?]byte{0x00, 0x00, 0x80, 0x3f}
	testing.expect_value(t, hash_f32(seed, 1), hash_bytes_of(seed, bytes[:]))
}

// The same step as hash_bytes over raw bytes, for the test above.
@(private = "file")
hash_bytes_of :: proc(seed: u64, bytes: []byte) -> u64 {
	h := seed
	for b in bytes {
		h = (h ~ u64(b)) * 1099511628211
	}
	return h
}

@(test)
test_hash_is_stable_and_tells_the_meanings_apart :: proc(t: ^testing.T) {
	graphs := sample_graphs(t)
	defer destroy_graphs(&graphs)
	for &named in graphs {
		hashes: [Meaning]u64
		for meaning in MEANINGS {
			first := compute(&named.g, meaning)
			defer destroy(&first)
			second := compute(&named.g, meaning)
			defer destroy(&second)
			testing.expectf(
				t,
				hash(&named.g, &first) == hash(&named.g, &second),
				"%s, %v: two runs have different hashes",
				named.name,
				meaning,
			)
			hashes[meaning] = hash(&named.g, &first)
		}
		// The heights differ between the meanings, so the hashes do.
		testing.expectf(
			t,
			hashes[.Flat] != hashes[.Import_Layer],
			"%s: Flat and Import_Layer have the same hash",
			named.name,
		)
	}
}

// Two packages, a with `declarations` functions, and optionally the import of b
// by a.
@(private = "file")
sized_stream :: proc(declarations: int, imports: bool) -> (s: Stream) {
	add_package(&s, "a", "x")
	add_package(&s, "b", "y")
	for k in 0 ..< declarations {
		add_decl(&s, fmt.tprintf("a#F%d", k), fmt.tprintf("F%d", k), "function", "a")
	}
	if imports {
		add_imports(&s, "a", "b")
	}
	return
}

// The hash of the layout of a stream, for each meaning.
@(private = "file")
stream_hashes :: proc(t: ^testing.T, s: ^Stream) -> (hashes: [Meaning]u64, ok: bool) {
	g := stream_graph(t, s) or_return
	defer graph.destroy(&g)
	for meaning in MEANINGS {
		l := compute(&g, meaning)
		defer destroy(&l)
		hashes[meaning] = hash(&g, &l)
	}
	return hashes, true
}

@(test)
test_hash_changes_with_the_layout :: proc(t: ^testing.T) {
	// One more declaration makes a package larger, and moves every box.
	{
		small := sized_stream(1, false)
		large := sized_stream(2, false)
		a, a_ok := stream_hashes(t, &small)
		b, b_ok := stream_hashes(t, &large)
		if a_ok && b_ok {
			for meaning in MEANINGS {
				testing.expectf(
					t,
					a[meaning] != b[meaning],
					"%v: a larger package has the same hash",
					meaning,
				)
			}
		}
	}

	// An import changes the import layer of a, so the 3D layout, and nothing in
	// the plane: the Flat layout does not depend on the edges.
	{
		apart := sized_stream(1, false)
		imported := sized_stream(1, true)
		a, a_ok := stream_hashes(t, &apart)
		b, b_ok := stream_hashes(t, &imported)
		if a_ok && b_ok {
			testing.expect(
				t,
				a[.Import_Layer] != b[.Import_Layer],
				"an import that raises a layer has the same Import_Layer hash",
			)
			testing.expect_value(t, a[.Flat], b[.Flat])
		}
	}

	// Every coordinate of every box counts: moving one of them changes the hash.
	{
		s := nested_stream()
		g, ok := stream_graph(t, &s)
		if !ok {
			return
		}
		defer graph.destroy(&g)
		for meaning in MEANINGS {
			l := compute(&g, meaning)
			defer destroy(&l)
			base := hash(&g, &l)
			// A package, a function of a package, a method of an interface, and the last group.
			package_index := node_index(t, &g, "app/cmd/tool")
			function_index := node_index(t, &g, "app/cmd/tool#main")
			method_index := node_index(t, &g, "app/internal/store#Store.Get")
			if package_index < 0 || function_index < 0 || method_index < 0 {
				return
			}
			boxes := [4]^Box {
				&l.nodes[package_index],
				&l.nodes[function_index],
				&l.nodes[method_index],
				&l.groups[len(g.groups) - 1],
			}
			for box in boxes {
				for axis in 0 ..< 3 {
					saved := box^
					box.min[axis] += 1
					testing.expectf(
						t,
						hash(&g, &l) != base,
						"%v: moving min[%d] of a box does not change the hash",
						meaning,
						axis,
					)
					box^ = saved
					box.max[axis] += 1
					testing.expectf(
						t,
						hash(&g, &l) != base,
						"%v: moving max[%d] of a box does not change the hash",
						meaning,
						axis,
					)
					box^ = saved
				}
			}
			testing.expect_value(t, hash(&g, &l), base)
		}
	}
}

// ---------------------------------------------------------------------------
// The order of the records.

@(private = "file")
record_type_of :: proc(line: string) -> string {
	value, err := json.parse_string(line, .JSON, true)
	if err != .None {
		return ""
	}
	defer json.destroy_value(value)
	obj, is_object := value.(json.Object)
	if !is_object {
		return ""
	}
	type_name, _ := obj["type"].(json.String)
	return strings.clone(type_name, context.temp_allocator)
}

// Rewrites a stream with the records of each section in another order, which
// the contract allows: mode 1 reverses every section, mode 2 shuffles it. The
// header and the complete record stay where they are.
@(private = "file")
permute_sections :: proc(text: string, mode: int) -> string {
	lines := strings.split_lines(strings.trim_right(text, "\n"))
	defer delete(lines)

	state := u64(0x9E3779B97F4A7C15)
	start := 0
	for start < len(lines) {
		kind := record_type_of(lines[start])
		end := start
		for end < len(lines) && record_type_of(lines[end]) == kind {
			end += 1
		}
		section := lines[start:end]
		switch mode {
		case 1:
			for i in 0 ..< len(section) / 2 {
				section[i], section[len(section) - 1 - i] =
					section[len(section) - 1 - i], section[i]
			}
		case 2:
			for i := len(section) - 1; i > 0; i -= 1 {
				state = state * 6364136223846793005 + 1442695040888963407
				j := int((state >> 33) % u64(i + 1))
				section[i], section[j] = section[j], section[i]
			}
		}
		start = end
	}
	out: strings.Builder
	strings.builder_init(&out)
	for line in lines {
		strings.write_string(&out, line)
		strings.write_byte(&out, '\n')
	}
	return strings.to_string(out)
}

// Lays out the stream `text` in each meaning, with its records in the order of
// the mode (0 keeps it), and returns the hashes.
@(private = "file")
hashes_of_text :: proc(
	t: ^testing.T,
	text: string,
	mode: int,
) -> (
	hashes: [Meaning]u64,
	permuted_differs: bool,
	ok: bool,
) {
	permuted := permute_sections(text, mode)
	defer delete(permuted)
	g := graph_of_bytes(t, transmute([]byte)permuted) or_return
	defer graph.destroy(&g)
	for meaning in MEANINGS {
		l := compute(&g, meaning)
		defer destroy(&l)
		hashes[meaning] = hash(&g, &l)
	}
	return hashes, permuted != text, true
}

@(private = "file")
check_order_independence :: proc(t: ^testing.T, text: string, what: string) {
	// Mode 0 keeps the order of the records, but rewrites the stream the same
	// way as the others do.
	baseline, _, ok := hashes_of_text(t, text, 0)
	if !ok {
		return
	}
	// Equal hashes mean something only when the hash sees the layout at all.
	testing.expectf(
		t,
		baseline[.Flat] != baseline[.Import_Layer],
		"%s: Flat and Import_Layer have the same hash",
		what,
	)
	for mode in 1 ..= 2 {
		defer free_all(context.temp_allocator)
		hashes, differs, permuted_ok := hashes_of_text(t, text, mode)
		if !permuted_ok {
			continue
		}
		if mode == 1 {
			testing.expectf(t, differs, "%s: reversing the sections changed nothing", what)
		}
		for meaning in MEANINGS {
			testing.expectf(
				t,
				hashes[meaning] == baseline[meaning],
				"%s: the %v hash depends on the order of the records (mode %d)",
				what,
				meaning,
				mode,
			)
		}
	}
}

@(test)
test_hash_does_not_depend_on_the_order_of_the_records :: proc(t: ^testing.T) {
	{
		s := nested_stream()
		data := stream_bytes(&s)
		defer delete(data)
		stream_destroy(&s)
		check_order_independence(t, string(data), "nested")
	}
	{
		s := weights_stream()
		data := stream_bytes(&s)
		defer delete(data)
		stream_destroy(&s)
		check_order_independence(t, string(data), "weights")
	}
	{
		s := nested_stream_with_external_declarations()
		data := stream_bytes(&s)
		defer delete(data)
		stream_destroy(&s)
		check_order_independence(t, string(data), "nested with external declarations")
	}
	for rel in FIXTURE_FILES {
		path := strings.concatenate({FIXTURES, rel})
		defer delete(path)
		data, err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, err == nil, "cannot read %s: %v", rel, err) {
			continue
		}
		defer delete(data)
		check_order_independence(t, string(data), rel)
	}
}

// ---------------------------------------------------------------------------
// Cycle 6: the real snapshots.

// The directory that holds the two real snapshots of design Phase 0, as design
// Phase 3 generated them again with calls. They are not in the repository. The
// test of them is skipped when this variable is not set.
@(private = "file")
REAL_SNAPSHOTS_ENV :: "YGGDRA_REAL_SNAPSHOTS"

// Each layout of a real snapshot must take less than this, in the unoptimized
// test build.
@(private = "file")
REAL_LAYOUT_LIMIT :: 100 * time.Millisecond

// What design Phases 0 to 3 measured on the real snapshots, which design Phase 3
// generated again with calls edges and external declaration nodes. The calls
// reach three external packages in x/tools and one in sqlite that no module
// package imports, so the packages are more than before, and the groups are the
// same. The external group weighs 1 for each of its packages (92 of 5,364 in
// x/tools and 36 of 4,654 in sqlite, the nodes of the module and those weights
// together), which Phase 2's overview had too (89 of 5,361 and 35 of 4,653), so
// its share of the root square, the area of its box over that of the square, is
// 0.0172 and 0.0077; under the rule that every node counts, it would be 0.2033
// and 0.0857.
@(private = "file")
Real_Snapshot :: struct {
	file:             string,
	packages, groups: int,
	external_share:   f64,
}

// How far, as a fraction of the pinned share, the box of the external group may
// be from its weight's share of the root square: the group is a strip about 17
// units wide and 1,000 tall in x/tools, and the gaps between the boxes take 3
// percent of such a strip.
@(private = "file")
EXTERNAL_SHARE_TOLERANCE :: 0.1

@(test)
test_real_snapshots :: proc(t: ^testing.T) {
	dir, set := os.lookup_env(REAL_SNAPSHOTS_ENV, context.allocator)
	defer delete(dir)
	if !set || dir == "" {
		log.infof("%s is not set: the test of the real snapshots is skipped", REAL_SNAPSHOTS_ENV)
		return
	}
	testing.set_fail_timeout(t, 120 * time.Second)

	real_snapshots := []Real_Snapshot {
		{"x-tools-v0.52.0.jsonl", 307, 229, 0.0172},
		{"modernc-sqlite-v1.61.1.jsonl", 49, 15, 0.0077},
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
		g := graph.build(snap)
		defer graph.destroy(&g)
		testing.expect_value(t, g.counts.nodes[.Package], want.packages)
		testing.expect_value(t, len(g.groups), want.groups)

		for meaning in MEANINGS {
			start := time.tick_now()
			l := compute(&g, meaning)
			elapsed := time.tick_since(start)
			defer destroy(&l)
			again := compute(&g, meaning)
			defer destroy(&again)

			first, second := hash(&g, &l), hash(&g, &again)
			testing.expectf(
				t,
				first == second,
				"%s, %v: two layouts have different hashes, %016x and %016x",
				want.file,
				meaning,
				first,
				second,
			)
			testing.expectf(
				t,
				elapsed < REAL_LAYOUT_LIMIT,
				"%s, %v: the layout took %v, want less than %v",
				want.file,
				meaning,
				elapsed,
				REAL_LAYOUT_LIMIT,
			)
			if check_plane(t, &g, &l, true, want.file) {
				check_heights(t, &g, &l, want.file)
			}
			check_finite(t, &g, &l, want.file)

			// The external group takes the share of the root square that Phase 2's
			// overview gave it, though the analyzer records external declarations
			// now: an external package weighs 1.
			share := 0.0
			for group, gi in g.groups {
				if group.external {
					share = box_area(l.groups[gi]) / (ROOT_SIZE * ROOT_SIZE)
				}
			}
			testing.expectf(
				t,
				abs(share - want.external_share) <= EXTERNAL_SHARE_TOLERANCE * want.external_share,
				"%s, %v: the external group takes %g of the root square, want %g",
				want.file,
				meaning,
				share,
				want.external_share,
			)
			log.infof(
				"%s: %d nodes, %d packages, %d groups; %v layout in %v, hash %016x, extent z %g to %g, external group %g of the root square",
				want.file,
				len(g.snap.nodes),
				want.packages,
				len(g.groups),
				meaning,
				elapsed,
				first,
				l.extent.min.z,
				l.extent.max.z,
				share,
			)
		}
	}
}
