package model

import "core:encoding/json"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// Float tolerance for comparisons of boxes, in plane units.
@(private = "file")
EPS :: 1e-3

@(private = "file")
MEANINGS :: [?]Z_Meaning{.Flat, .Import_Layer, .Containment_Depth}

// A node's weight in the layout: 1 plus the weights of its children.
@(private = "file")
node_weight :: proc(g: ^Graph, i: i32) -> f64 {
	w := 1.0
	for child in g.children[i] {
		w += node_weight(g, child)
	}
	return w
}

// A group's weight: the weights of its packages and of its child groups.
@(private = "file")
group_weight :: proc(g: ^Graph, gi: i32) -> f64 {
	w := 0.0
	for pk in g.groups[gi].packages {
		w += node_weight(g, pk)
	}
	for child in g.groups[gi].groups {
		w += group_weight(g, child)
	}
	return w
}

@(private = "file")
box_ok :: proc(b: Box) -> bool {
	return b.max.x > b.min.x && b.max.y > b.min.y && b.max.z > b.min.z
}

@(private = "file")
must_find :: proc(t: ^testing.T, g: ^Graph, id: string) -> i32 {
	index, found := find_node(g, id)
	testing.expectf(t, found, "no node %s", id)
	return index
}

@(private = "file")
box_area :: proc(b: Box) -> f32 {
	return (b.max.x - b.min.x) * (b.max.y - b.min.y)
}

@(private = "file")
approx :: proc(a, b: f32) -> bool {
	return abs(a - b) <= EPS
}

// Checks one container: the children lie inside its inner rectangle (x and y
// only, z is the third axis), do not overlap, and, when `check_areas`, have
// areas in proportion to their weights.
@(private = "file")
check_siblings :: proc(
	t: ^testing.T,
	boxes: []Box,
	weights: []f64,
	inner: [4]f32, // min x, min y, max x, max y
	check_areas: bool,
	what: string,
) -> bool {
	ok := true
	for b, i in boxes {
		if b.min.x < inner[0] - EPS ||
		   b.min.y < inner[1] - EPS ||
		   b.max.x > inner[2] + EPS ||
		   b.max.y > inner[3] + EPS {
			testing.expectf(t, false, "%s: child %d lies outside the inner rectangle", what, i)
			ok = false
		}
	}
	for i in 0 ..< len(boxes) {
		for j in i + 1 ..< len(boxes) {
			a, b := boxes[i], boxes[j]
			overlap_x := min(a.max.x, b.max.x) - max(a.min.x, b.min.x)
			overlap_y := min(a.max.y, b.max.y) - max(a.min.y, b.min.y)
			if overlap_x > EPS && overlap_y > EPS {
				testing.expectf(t, false, "%s: children %d and %d overlap", what, i, j)
				ok = false
			}
		}
	}
	if check_areas && len(boxes) > 1 {
		lo, hi: f64 = 1e300, 0
		for b, i in boxes {
			ratio := f64((b.max.x - b.min.x) * (b.max.y - b.min.y)) / weights[i]
			lo = min(lo, ratio)
			hi = max(hi, ratio)
		}
		if hi > lo * 1.2 {
			testing.expectf(
				t,
				false,
				"%s: areas are not in proportion to the weights (%g to %g per weight)",
				what,
				lo,
				hi,
			)
			ok = false
		}
	}
	return ok
}

// The invariants of a layout of `g`. The areas are checked only where the
// cells are large enough that the gap between neighbours does not matter.
@(private = "file")
check_layout :: proc(t: ^testing.T, g: ^Graph, l: ^Layout, check_areas: bool, what: string) {
	if !testing.expect_value(t, len(l.nodes), len(g.nodes)) ||
	   !testing.expect_value(t, len(l.groups), len(g.groups)) {
		return
	}
	for b, i in l.nodes {
		if !testing.expectf(
			t,
			box_ok(b),
			"%s: node %s has an empty or inverted box",
			what,
			g.nodes[i].id,
		) {
			return
		}
	}
	for b, i in l.groups {
		if !testing.expectf(
			t,
			box_ok(b),
			"%s: group %s has an empty or inverted box",
			what,
			g.groups[i].path,
		) {
			return
		}
	}

	// The root groups tile the root square.
	{
		boxes := make([dynamic]Box, 0, 2)
		weights := make([dynamic]f64, 0, 2)
		defer delete(boxes)
		defer delete(weights)
		for root in g.roots {
			append(&boxes, l.groups[root])
			append(&weights, group_weight(g, root))
			testing.expect_value(t, l.group_depth[root], i32(0))
		}
		check_siblings(t, boxes[:], weights[:], {0, 0, ROOT_SIZE, ROOT_SIZE}, check_areas, what)
	}

	for group, gi in g.groups {
		boxes := make([dynamic]Box, 0, len(group.groups) + len(group.packages))
		weights := make([dynamic]f64, 0, len(group.groups) + len(group.packages))
		defer delete(boxes)
		defer delete(weights)
		for child in group.groups {
			append(&boxes, l.groups[child])
			append(&weights, group_weight(g, child))
			testing.expect_value(t, l.group_depth[child], l.group_depth[gi] + 1)
		}
		for pk in group.packages {
			append(&boxes, l.nodes[pk])
			append(&weights, node_weight(g, pk))
			testing.expect_value(t, l.node_depth[pk], l.group_depth[gi] + 1)
		}
		x0, y0, x1, y1 := inner_rect(l.groups[gi], int(l.group_depth[gi]))
		check_siblings(t, boxes[:], weights[:], {x0, y0, x1, y1}, check_areas, group.path)
	}

	for children, ni in g.children {
		if len(children) == 0 {
			continue
		}
		boxes := make([dynamic]Box, 0, len(children))
		weights := make([dynamic]f64, 0, len(children))
		defer delete(boxes)
		defer delete(weights)
		for child in children {
			append(&boxes, l.nodes[child])
			append(&weights, node_weight(g, child))
			testing.expect_value(t, l.node_depth[child], l.node_depth[ni] + 1)
		}
		x0, y0, x1, y1 := inner_rect(l.nodes[ni], int(l.node_depth[ni]))
		check_siblings(t, boxes[:], weights[:], {x0, y0, x1, y1}, check_areas, g.nodes[ni].id)
	}

	check_z(t, g, l, what)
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

// The z of every box, as the layout rules define it for each meaning.
@(private = "file")
check_z :: proc(t: ^testing.T, g: ^Graph, l: ^Layout, what: string) {
	layers: []i32
	if l.meaning == .Import_Layer {
		layers, _ = import_layers(g)
	}
	defer delete(layers)

	for b, gi in l.groups {
		depth := f32(l.group_depth[gi])
		id := g.groups[gi].path
		switch l.meaning {
		case .Flat:
			expect_z(t, b, depth * 0.2, depth * 0.2 + 0.2, what, id)
		case .Containment_Depth:
			expect_z(t, b, depth * 20, depth * 20 + 20, what, id)
		case .Import_Layer:
			expect_z(t, b, 0, 0.2, what, id)
		}
	}
	for b, i in l.nodes {
		depth := f32(l.node_depth[i])
		node := g.nodes[i]
		switch l.meaning {
		case .Flat:
			expect_z(t, b, depth * 0.2, depth * 0.2 + 0.2, what, node.id)
		case .Containment_Depth:
			expect_z(t, b, depth * 20, depth * 20 + 20, what, node.id)
		case .Import_Layer:
			if node.kind == .Package {
				bottom := f32(layers[i]) * 40
				expect_z(t, b, bottom, bottom + 10, what, node.id)
			} else {
				roof := l.nodes[node.parent].max.z
				expect_z(t, b, roof, roof + 5, what, node.id)
			}
		}
	}
}

@(private = "file")
load_fixture :: proc(t: ^testing.T, rel: string) -> (g: Graph, ok: bool) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	err: Load_Error
	g, err, ok = load_snapshot(path)
	if !ok {
		testing.expectf(t, false, "%s rejected at line %d: %s", rel, err.line, err.reason)
	}
	return
}

@(private = "file")
check_all_meanings :: proc(t: ^testing.T, g: ^Graph, check_areas: bool, what: string) {
	flat_hash: u64
	for meaning in MEANINGS {
		l := compute_layout(g, meaning)
		defer destroy_layout(&l)
		check_layout(t, g, &l, check_areas, what)

		// The same graph and meaning always give the same layout.
		again := compute_layout(g, meaning)
		defer destroy_layout(&again)
		testing.expectf(
			t,
			layout_hash(g, &l) == layout_hash(g, &again),
			"%s: two layouts differ",
			what,
		)

		// The extent spans the plane and every box.
		testing.expect_value(t, l.extent.min.x, f32(0))
		testing.expect_value(t, l.extent.max.y, f32(ROOT_SIZE))
		for b in l.nodes {
			testing.expect(
				t,
				b.min.z >= l.extent.min.z && b.max.z <= l.extent.max.z,
				"a box lies outside the extent",
			)
		}
		if meaning == .Flat {
			flat_hash = layout_hash(g, &l)
		} else if len(g.nodes) > 0 {
			testing.expectf(
				t,
				layout_hash(g, &l) != flat_hash,
				"%s: %v has the hash of Flat",
				what,
				meaning,
			)
		}
	}
}

// ---------------------------------------------------------------------------

@(test)
test_layout_of_the_fixtures :: proc(t: ^testing.T) {
	for rel in ([?]string{"golden/basic.jsonl", "valid/all-features.jsonl", "valid/minimal.jsonl", "valid/noncanonical.jsonl", "golden/vendored.jsonl"}) {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer destroy_graph(&g)
		check_all_meanings(t, &g, true, rel)
	}
}

@(test)
test_layout_of_the_hand_written_stream :: proc(t: ^testing.T) {
	g, ok := load_text(t, HAND_WRITTEN)
	if !ok {
		return
	}
	defer destroy_graph(&g)
	check_all_meanings(t, &g, true, "hand-written")

	app := must_find(t, &g, "go:example.com/app")
	server := must_find(t, &g, "go:example.com/app#Server")
	start := must_find(t, &g, "go:example.com/app#Server.Start")
	tool := must_find(t, &g, "go:example.com/app/cmd/tool")
	main_fn := must_find(t, &g, "go:example.com/app/cmd/tool#main")
	deep := must_find(t, &g, "go:example.com/app/deep/x/y")

	// The notes' rules, spelled out for a few boxes. A root group is depth 0
	// and each containment level adds 1: group, package, type, method.
	flat := compute_layout(&g, .Flat)
	defer destroy_layout(&flat)
	testing.expect_value(t, flat.node_depth[app], i32(1))
	testing.expect_value(t, flat.node_depth[server], i32(2))
	testing.expect_value(t, flat.node_depth[start], i32(3))
	// "cmd/tool" is a child group of the root group, so its package is deeper.
	testing.expect_value(t, flat.node_depth[tool], i32(2))
	testing.expect_value(t, flat.node_depth[main_fn], i32(3))
	testing.expect_value(t, flat.group_depth[g.nodes[deep].group], i32(1))
	testing.expect(
		t,
		approx(flat.nodes[start].min.z, 0.6) && approx(flat.nodes[start].max.z, 0.8),
		"Flat z of Start",
	)
	testing.expect(
		t,
		flat.nodes[start].min.z >= flat.nodes[server].max.z - EPS,
		"Start is not above Server",
	)

	terraces := compute_layout(&g, .Containment_Depth)
	defer destroy_layout(&terraces)
	testing.expect(
		t,
		approx(terraces.nodes[app].min.z, 20) && approx(terraces.nodes[app].max.z, 40),
		"terrace z of app",
	)
	testing.expect(
		t,
		approx(terraces.nodes[start].min.z, 60) && approx(terraces.nodes[start].max.z, 80),
		"terrace z of Start",
	)

	// app is import layer 2, so it stands at 2 x 2 x LEVEL; Server lies on
	// it and Start on Server.
	layers := compute_layout(&g, .Import_Layer)
	defer destroy_layout(&layers)
	testing.expect(
		t,
		approx(layers.nodes[app].min.z, 80) && approx(layers.nodes[app].max.z, 90),
		"layer z of app",
	)
	testing.expect(
		t,
		approx(layers.nodes[server].min.z, 90) && approx(layers.nodes[server].max.z, 95),
		"layer z of Server",
	)
	testing.expect(
		t,
		approx(layers.nodes[start].min.z, 95) && approx(layers.nodes[start].max.z, 100),
		"layer z of Start",
	)
	testing.expect(
		t,
		approx(layers.groups[0].min.z, 0) && approx(layers.groups[0].max.z, 0.2),
		"layer z of a group",
	)

	// The plane does not depend on the meaning.
	for b, i in flat.nodes {
		testing.expect(
			t,
			b.min.x == terraces.nodes[i].min.x &&
			b.min.y == layers.nodes[i].min.y &&
			b.max.x == layers.nodes[i].max.x &&
			b.max.y == terraces.nodes[i].max.y,
			"the plane differs between meanings",
		)
	}

	// A heavier subtree gets the larger area: app weighs 7, cmd/tool 2.
	testing.expect(
		t,
		box_area(flat.nodes[app]) > box_area(flat.nodes[tool]),
		"app is not larger than cmd/tool",
	)
}

@(test)
test_layout_of_an_empty_graph :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/minimal.jsonl")
	if !ok {
		return
	}
	defer destroy_graph(&g)
	for meaning in MEANINGS {
		l := compute_layout(&g, meaning)
		defer destroy_layout(&l)
		testing.expect_value(t, len(l.nodes), 0)
		testing.expect_value(t, len(l.groups), 0)
		testing.expect_value(t, layout_hash(&g, &l), u64(FNV_OFFSET))
		testing.expect_value(t, small_cell_share(&g, &l, 1280, 800, 2), f32(0))
	}
}

// ---------------------------------------------------------------------------
// Order independence.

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
// the contract allows: mode 1 reverses every section, mode 2 shuffles it.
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

// Whether two lists of node indices, of two graphs, name the same IDs in order.
@(private = "file")
same_ids :: proc(a, b: ^Graph, x, y: []i32) -> bool {
	if len(x) != len(y) {
		return false
	}
	for i in 0 ..< len(x) {
		if a.nodes[x[i]].id != b.nodes[y[i]].id {
			return false
		}
	}
	return true
}

@(private = "file")
expect_same_graph :: proc(t: ^testing.T, a, b: ^Graph, what: string) {
	if !testing.expectf(t, len(a.nodes) == len(b.nodes), "%s: node counts differ", what) {
		return
	}
	for node, i in a.nodes {
		other := b.nodes[i]
		testing.expectf(
			t,
			node.id == other.id && node.name == other.name && node.kind == other.kind,
			"%s: node %d differs",
			what,
			i,
		)
		testing.expectf(
			t,
			node.file == other.file && node.line == other.line && node.col == other.col,
			"%s: location of %s differs",
			what,
			node.id,
		)
		testing.expectf(
			t,
			node.dir == other.dir && node.external == other.external,
			"%s: directory of %s differs",
			what,
			node.id,
		)
		testing.expectf(
			t,
			(node.parent < 0) == (other.parent < 0) &&
			(node.parent < 0 || a.nodes[node.parent].id == b.nodes[other.parent].id),
			"%s: parent of %s differs",
			what,
			node.id,
		)
		testing.expectf(
			t,
			same_ids(a, b, a.children[i], b.children[i]),
			"%s: children of %s differ",
			what,
			node.id,
		)
		testing.expectf(
			t,
			same_ids(a, b, a.imports_out[i], b.imports_out[i]),
			"%s: imports of %s differ",
			what,
			node.id,
		)
		testing.expectf(
			t,
			same_ids(a, b, a.imports_in[i], b.imports_in[i]),
			"%s: importers of %s differ",
			what,
			node.id,
		)
	}
	testing.expectf(t, len(a.groups) == len(b.groups), "%s: group counts differ", what)
	for group, i in a.groups {
		if i < len(b.groups) {
			testing.expectf(
				t,
				group.path == b.groups[i].path && group.parent == b.groups[i].parent,
				"%s: group %d differs",
				what,
				i,
			)
		}
	}
	testing.expectf(
		t,
		a.imports_edges == b.imports_edges &&
		a.calls_edges == b.calls_edges &&
		a.error_diagnostics == b.error_diagnostics &&
		a.warning_diagnostics == b.warning_diagnostics &&
		a.module == b.module,
		"%s: the counts differ",
		what,
	)
}

@(private = "file")
check_order_independence :: proc(t: ^testing.T, text: string, what: string) {
	baseline, ok := load_text(t, text)
	if !ok {
		return
	}
	defer destroy_graph(&baseline)

	for mode in 1 ..= 2 {
		defer free_all(context.temp_allocator)
		permuted_text := permute_sections(text, mode)
		defer delete(permuted_text)
		permuted, permuted_ok := load_text(t, permuted_text)
		if !permuted_ok {
			continue
		}
		defer destroy_graph(&permuted)
		if mode == 1 && len(baseline.nodes) > 2 {
			testing.expectf(t, permuted_text != text, "%s: the permutation changed nothing", what)
		}
		expect_same_graph(t, &baseline, &permuted, what)
		for meaning in MEANINGS {
			l1 := compute_layout(&baseline, meaning)
			defer destroy_layout(&l1)
			l2 := compute_layout(&permuted, meaning)
			defer destroy_layout(&l2)
			testing.expectf(
				t,
				layout_hash(&baseline, &l1) == layout_hash(&permuted, &l2),
				"%s: the layout hash of %v depends on the order of the records (mode %d)",
				what,
				meaning,
				mode,
			)
		}
	}
}

@(test)
test_layout_does_not_depend_on_the_order_of_records :: proc(t: ^testing.T) {
	check_order_independence(t, HAND_WRITTEN, "hand-written")
	for rel in ([?]string{"golden/basic.jsonl", "valid/all-features.jsonl", "valid/noncanonical.jsonl", "golden/vendored.jsonl", "valid/contract-example.jsonl"}) {
		data, ok := read_fixture_text(rel)
		if !testing.expectf(t, ok, "cannot read %s", rel) {
			continue
		}
		defer delete(data)
		check_order_independence(t, data, rel)
	}
}

@(private = "file")
read_fixture_text :: proc(rel: string) -> (text: string, ok: bool) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	data, err := os.read_entire_file(path, context.allocator)
	return string(data), err == nil
}

// ---------------------------------------------------------------------------
// The readability measure.

@(test)
test_small_cell_share :: proc(t: ^testing.T) {
	text := join_lines(
		HEADER,
		`{"type":"node","id":"p","kind":"package","name":"p","dir":"p"}`,
		`{"type":"node","id":"p#A","kind":"function","name":"A","parent":"p","loc":{"file":"p/p.go","line":1,"col":6}}`,
		`{"type":"node","id":"p#B","kind":"function","name":"B","parent":"p","loc":{"file":"p/p.go","line":2,"col":6}}`,
		`{"type":"node","id":"p#C","kind":"function","name":"C","parent":"p","loc":{"file":"p/p.go","line":3,"col":6}}`,
		`{"type":"node","id":"p#D","kind":"function","name":"D","parent":"p","loc":{"file":"p/p.go","line":4,"col":6}}`,
		`{"type":"complete","nodes":5,"edges":0,"diagnostics":0}`,
	)
	defer delete(text)
	g, ok := load_text(t, text)
	if !ok {
		return
	}
	defer destroy_graph(&g)
	l := compute_layout(&g, .Flat)
	defer destroy_layout(&l)

	// The leaves are A to D; p holds them and is no leaf. Give them sides of
	// 1, 1.5, 2, and 10 units (the other side is 10).
	sides := [?]f32{1, 1.5, 2, 10}
	ids := [?]string{"p#A", "p#B", "p#C", "p#D"}
	for side, k in sides {
		i, found := find_node(&g, ids[k])
		testing.expect(t, found, "no leaf")
		x, y: f32 = side, 10
		if k % 2 == 1 {
			x, y = 10, side
		}
		l.nodes[i].min = {0, 0, 0}
		l.nodes[i].max = {x, y, 1}
	}
	// The whole extent is 1000 x 1000 units, so a 1000 x 1000 viewport shows
	// one pixel per unit: the leaves with a side of 1 and 1.5 are under 2.
	testing.expect_value(t, small_cell_share(&g, &l, 1000, 1000, 2), f32(0.5))
	// At 500 x 500 the scale is 0.5: 0.5, 0.75, 1, and 5 pixels.
	testing.expect_value(t, small_cell_share(&g, &l, 500, 500, 2), f32(0.75))
	// A wide viewport is limited by its height: 1280 x 800 is 0.8 per unit.
	testing.expect_value(t, small_cell_share(&g, &l, 1280, 800, 2), f32(0.75))
	// With a threshold under every side, nothing is small.
	testing.expect_value(t, small_cell_share(&g, &l, 1000, 1000, 0.5), f32(0))
	// A larger viewport makes the cells larger.
	testing.expect_value(t, small_cell_share(&g, &l, 4000, 4000, 2), f32(0))
}

// ---------------------------------------------------------------------------
// The real snapshots of Phase 0, when YGGDRA_SPIKE_SNAPSHOTS names them.

@(test)
test_real_snapshots :: proc(t: ^testing.T) {
	dir, found := os.lookup_env("YGGDRA_SPIKE_SNAPSHOTS", context.allocator)
	if !found || dir == "" {
		delete(dir)
		log.info("YGGDRA_SPIKE_SNAPSHOTS is not set: the real-snapshot test is skipped")
		return
	}
	defer delete(dir)

	Real :: struct {
		file:  string,
		nodes: int,
		edges: int,
	}
	for snap in ([?]Real{{"x-tools-v0.52.0.jsonl", 5361, 2213}, {"modernc-sqlite-v1.61.1.jsonl", 4653, 112}}) {
		path := strings.concatenate({dir, "/", snap.file})
		defer delete(path)

		started := time.tick_now()
		g, err, ok := load_snapshot(path)
		load_ms := time.duration_milliseconds(time.tick_since(started))
		if !testing.expectf(t, ok, "%s rejected at line %d: %s", path, err.line, err.reason) {
			continue
		}
		defer destroy_graph(&g)
		testing.expect_value(t, node_count(&g), snap.nodes)
		testing.expect_value(t, edge_count(&g), snap.edges)

		layers, cycle_edges := import_layers(&g)
		defer delete(layers)

		times: [3]f64
		hashes: [3]u64
		share: f32
		for meaning, k in MEANINGS {
			started = time.tick_now()
			l := compute_layout(&g, meaning)
			times[k] = time.duration_milliseconds(time.tick_since(started))
			defer destroy_layout(&l)
			hashes[k] = layout_hash(&g, &l)
			check_layout(t, &g, &l, false, snap.file)

			again := compute_layout(&g, meaning)
			defer destroy_layout(&again)
			testing.expectf(
				t,
				hashes[k] == layout_hash(&g, &again),
				"%s: two %v layouts have different hashes",
				snap.file,
				meaning,
			)
			if meaning == .Flat {
				share = small_cell_share(&g, &l, 1280, 800, 2)
			}
		}
		log.infof(
			"snapshot=%s nodes=%d edges=%d imports=%d calls=%d errors=%d warnings=%d load_ms=%.1f flat_ms=%.1f flat_hash=%016x layer_ms=%.1f layer_hash=%016x containment_ms=%.1f containment_hash=%016x max_layer=%d cycle_edges=%d small_cell_share=%.4f",
			snap.file,
			node_count(&g),
			edge_count(&g),
			g.imports_edges,
			g.calls_edges,
			g.error_diagnostics,
			g.warning_diagnostics,
			load_ms,
			times[0],
			hashes[0],
			times[1],
			hashes[1],
			times[2],
			hashes[2],
			max_layer(layers),
			cycle_edges,
			share,
		)
	}
}
