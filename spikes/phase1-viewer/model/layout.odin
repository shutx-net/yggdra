// The nested containment layout of the Phase 1 viewer spike.
//
// Every group, package, declaration, and method gets a 3D box. The x and y of
// the boxes span the plane; the z is the third axis, whose meaning is one of
// the Z_Meaning candidates. The plane layout does not depend on the meaning
// and is deterministic: no input order or map iteration order reaches it.
//
// Containment for the layout: a group holds its child groups and its
// packages, a package holds its types, interfaces, and functions, and a type
// or interface holds its methods. Each container places its children in its
// inner rectangle with a squarified treemap (Bruls, Huizing, and van Wijk,
// 2000).
//
// The box coordinates are the model's: x and y are the plane, z is up. The
// header band of a container is its strip along the min-y side, the place for
// the container's label.
package model

import "core:mem"
import "core:slice"

// What the height (z) of a box means.
Z_Meaning :: enum {
	// Every box is nearly flat and a child lies slightly above its parent: the
	// top-down 2D view.
	Flat,
	// A package stands at the height of its import layer, and each declaration
	// or method on top of its parent. Groups lie on the ground.
	Import_Layer,
	// Each containment level is a terrace above its parent.
	Containment_Depth,
}

Box :: struct {
	min, max: [3]f32,
}

Layout :: struct {
	meaning:     Z_Meaning,
	nodes:       []Box, // per node
	groups:      []Box, // per group
	node_depth:  []i32, // containment depth: a root group is 0, each level adds 1
	group_depth: []i32,
	extent:      Box,
	allocator:   mem.Allocator,
}

// ---------------------------------------------------------------------------
// Tuning values. The plane is the square [0, ROOT_SIZE] x [0, ROOT_SIZE].

// The side of the root square.
ROOT_SIZE :: 1000.0
// The unit height of the third axis.
LEVEL :: 20.0

// Flat: the step of each depth, and the thickness of a box, in LEVELs. Equal
// values make a child's floor the roof of its parent.
FLAT_STEP :: 0.01
FLAT_THICKNESS :: 0.01
// Import_Layer, in LEVELs: the thickness of the ground that groups lie on, the
// height gained per import layer, the thickness of a package, and the
// thickness of a declaration or method on top of its parent.
GROUND_THICKNESS :: 0.01
LAYER_STRIDE :: 2.0
PACKAGE_THICKNESS :: 0.5
DECLARATION_THICKNESS :: 0.25

// The padding around the children of a container at depth 0, and the header
// band for its label, in plane units. Both shrink by their decay for each
// level of depth.
PAD_BASE :: 5.0
PAD_DECAY :: 0.75
HEADER_BASE :: 12.0
HEADER_DECAY :: 0.75
// Caps that keep the inner rectangle positive in a small box: the padding is
// at most this fraction of the box's smaller side (on each side), and the
// header at most this fraction of its height.
PAD_MAX_FRACTION :: 0.08
HEADER_MAX_FRACTION :: 0.15
// The gap between neighbours: each cell of the treemap shrinks by this much on
// every side, at most by this fraction of its smaller side, so a cell never
// inverts however small it is.
CELL_INSET :: 0.25
CELL_INSET_MAX_FRACTION :: 0.1

@(private)
Rect :: struct {
	x0, y0, x1, y1: f64,
}

// The inner rectangle of a container's box at `depth`: the box less padding
// and the header band. Children lie inside it.
inner_rect :: proc(b: Box, depth: int) -> (min_x, min_y, max_x, max_y: f32) {
	r := inner_rect_f64(Rect{f64(b.min.x), f64(b.min.y), f64(b.max.x), f64(b.max.y)}, depth)
	return f32(r.x0), f32(r.y0), f32(r.x1), f32(r.y1)
}

@(private)
inner_rect_f64 :: proc(r: Rect, depth: int) -> Rect {
	w, h := r.x1 - r.x0, r.y1 - r.y0
	pad_scale, header_scale := 1.0, 1.0
	for _ in 0 ..< min(depth, 64) {
		pad_scale *= PAD_DECAY
		header_scale *= HEADER_DECAY
	}
	pad := min(PAD_BASE * pad_scale, PAD_MAX_FRACTION * min(w, h))
	header := min(HEADER_BASE * header_scale, HEADER_MAX_FRACTION * h)
	return Rect{r.x0 + pad, r.y0 + pad + header, r.x1 - pad, r.y1 - pad}
}

@(private)
Item :: struct {
	weight:   f64,
	key:      string, // the ID of a node or the path of a group, to break ties
	index:    i32,
	is_group: bool,
}

// Heavier first; at equal weight groups before nodes, then by ID or path.
@(private)
item_less :: proc(a, b: Item) -> bool {
	if a.weight != b.weight {
		return a.weight > b.weight
	}
	if a.is_group != b.is_group {
		return a.is_group
	}
	return a.key < b.key
}

@(private)
Frame :: struct {
	index:    i32,
	is_group: bool,
}

@(private)
Placer :: struct {
	g:       ^Graph,
	l:       ^Layout,
	layers:  []i32, // Import_Layer only
	node_w:  []f64,
	group_w: []f64,
	items:   [dynamic]Item,
	cells:   [dynamic]Rect,
	stack:   [dynamic]Frame,
}

// Places every node and group. The result does not depend on the order of the
// records of the stream; free it with destroy_layout.
compute_layout :: proc(
	g: ^Graph,
	meaning: Z_Meaning,
	allocator := context.allocator,
) -> (
	l: Layout,
) {
	n, ng := len(g.nodes), len(g.groups)
	l.meaning = meaning
	l.allocator = allocator
	l.nodes = make([]Box, n, allocator)
	l.groups = make([]Box, ng, allocator)
	l.node_depth = make([]i32, n, allocator)
	l.group_depth = make([]i32, ng, allocator)

	p := Placer {
		g = g,
		l = &l,
	}
	p.items.allocator = allocator
	p.cells.allocator = allocator
	p.stack.allocator = allocator
	defer {
		delete(p.items)
		delete(p.cells)
		delete(p.stack)
	}
	if meaning == .Import_Layer {
		p.layers, _ = import_layers(g, allocator)
	}
	defer delete(p.layers, allocator)

	// Weight: a node without children weighs 1, a node with children 1 plus
	// the sum of its children's weights, a group the sum of its members'. The
	// containment is at most three levels deep, so two passes by kind settle
	// every node: methods first, then the other declarations, then packages.
	p.node_w = make([]f64, n, allocator)
	defer delete(p.node_w, allocator)
	for i in 0 ..< n {
		p.node_w[i] = 1
	}
	for pass in 0 ..< 2 {
		for node, i in g.nodes {
			is_method := node.kind == .Method
			if node.parent >= 0 && is_method == (pass == 0) {
				p.node_w[node.parent] += p.node_w[i]
			}
		}
	}
	p.group_w = make([]f64, ng, allocator)
	defer delete(p.group_w, allocator)
	// A group's index is larger than its parent's, so the reverse order
	// settles the children before the parent.
	for gi := ng - 1; gi >= 0; gi -= 1 {
		group := g.groups[gi]
		for pk in group.packages {
			p.group_w[gi] += p.node_w[pk]
		}
		for child in group.groups {
			p.group_w[gi] += p.group_w[child]
		}
	}

	// The root square holds the root groups, with no padding and no header.
	for root in g.roots {
		append(&p.items, Item{p.group_w[root], g.groups[root].path, root, true})
	}
	place_items(&p, Rect{0, 0, ROOT_SIZE, ROOT_SIZE}, 0, 0)

	for len(p.stack) > 0 {
		frame := pop(&p.stack)
		clear(&p.items)
		box: Box
		depth: int
		if frame.is_group {
			box = l.groups[frame.index]
			depth = int(l.group_depth[frame.index])
			group := g.groups[frame.index]
			for child in group.groups {
				append(&p.items, Item{p.group_w[child], g.groups[child].path, child, true})
			}
			for pk in group.packages {
				append(&p.items, Item{p.node_w[pk], g.nodes[pk].id, pk, false})
			}
		} else {
			box = l.nodes[frame.index]
			depth = int(l.node_depth[frame.index])
			for child in g.children[frame.index] {
				append(&p.items, Item{p.node_w[child], g.nodes[child].id, child, false})
			}
		}
		inner := inner_rect_f64(
			Rect{f64(box.min.x), f64(box.min.y), f64(box.max.x), f64(box.max.y)},
			depth,
		)
		place_items(&p, inner, depth + 1, box.max.z)
	}

	// The extent: the root square in the plane, the boxes in z.
	lo, hi: f32
	seen := false
	for boxes in ([2][]Box{l.nodes, l.groups}) {
		for box in boxes {
			lo = min(lo, box.min.z) if seen else box.min.z
			hi = max(hi, box.max.z) if seen else box.max.z
			seen = true
		}
	}
	l.extent = Box {
		min = {0, 0, lo},
		max = {ROOT_SIZE, ROOT_SIZE, hi},
	}
	return l
}

destroy_layout :: proc(l: ^Layout) {
	delete(l.nodes, l.allocator)
	delete(l.groups, l.allocator)
	delete(l.node_depth, l.allocator)
	delete(l.group_depth, l.allocator)
	l^ = {}
}

// Sorts `p.items`, tiles `rect` with them, stores each item's box, and pushes
// the items that contain something. `parent_top` is the z of the roof of the
// container (for Import_Layer, where a declaration stands on its parent).
@(private)
place_items :: proc(p: ^Placer, rect: Rect, depth: int, parent_top: f32) {
	slice.sort_by(p.items[:], item_less)
	resize(&p.cells, len(p.items))
	squarify(p.items[:], rect, p.cells[:])

	for item, k in p.items {
		cell := p.cells[k]
		w, h := cell.x1 - cell.x0, cell.y1 - cell.y0
		inset := min(CELL_INSET, CELL_INSET_MAX_FRACTION * min(w, h))
		z0, z1 := item_z(p, item, depth, parent_top)
		box := Box {
			min = {f32(cell.x0 + inset), f32(cell.y0 + inset), z0},
			max = {f32(cell.x1 - inset), f32(cell.y1 - inset), z1},
		}
		if item.is_group {
			p.l.groups[item.index] = box
			p.l.group_depth[item.index] = i32(depth)
			append(&p.stack, Frame{item.index, true})
		} else {
			p.l.nodes[item.index] = box
			p.l.node_depth[item.index] = i32(depth)
			if len(p.g.children[item.index]) > 0 {
				append(&p.stack, Frame{item.index, false})
			}
		}
	}
}

@(private)
item_z :: proc(p: ^Placer, item: Item, depth: int, parent_top: f32) -> (z0, z1: f32) {
	bottom, top: f64
	switch p.l.meaning {
	case .Flat:
		bottom = f64(depth) * FLAT_STEP * LEVEL
		top = bottom + FLAT_THICKNESS * LEVEL
	case .Containment_Depth:
		bottom = f64(depth) * LEVEL
		top = bottom + LEVEL
	case .Import_Layer:
		switch {
		case item.is_group:
			bottom = 0
			top = GROUND_THICKNESS * LEVEL
		case p.g.nodes[item.index].kind == .Package:
			bottom = f64(p.layers[item.index]) * LAYER_STRIDE * LEVEL
			top = bottom + PACKAGE_THICKNESS * LEVEL
		case:
			bottom = f64(parent_top)
			top = bottom + DECLARATION_THICKNESS * LEVEL
		}
	}
	return f32(bottom), f32(top)
}

// The squarified treemap: tiles `rect` with cells whose areas are in
// proportion to the weights of `items` (sorted by weight, heaviest first).
// Rows are laid along the shorter side of what remains, and a row grows while
// that does not worsen its worst aspect ratio.
@(private)
squarify :: proc(items: []Item, rect: Rect, cells: []Rect) {
	n := len(items)
	if n == 0 {
		return
	}
	total := 0.0
	for item in items {
		total += item.weight
	}
	rest := rect
	scale := (rest.x1 - rest.x0) * (rest.y1 - rest.y0) / total

	i := 0
	for i < n {
		w, h := rest.x1 - rest.x0, rest.y1 - rest.y0
		side := min(w, h)
		first := items[i].weight * scale // the largest area of the row
		row_area, worst := 0.0, 0.0
		j := i
		for j < n {
			area := items[j].weight * scale // the smallest area of the row
			sum := row_area + area
			ratio := max(side * side * first / (sum * sum), sum * sum / (side * side * area))
			if j > i && ratio > worst {
				break
			}
			worst = ratio
			row_area = sum
			j += 1
		}

		// Lay the row along the shorter side. The last row takes whatever is
		// left, so rounding never leaves a sliver.
		last_row := j == n
		if w >= h {
			column := row_area / h
			if last_row {
				column = w
			}
			y := rest.y0
			for k in i ..< j {
				bottom := y + items[k].weight * scale / column
				if k == j - 1 {
					bottom = rest.y1
				}
				cells[k] = Rect{rest.x0, y, rest.x0 + column, bottom}
				y = bottom
			}
			rest.x0 += column
		} else {
			band := row_area / w
			if last_row {
				band = h
			}
			x := rest.x0
			for k in i ..< j {
				right := x + items[k].weight * scale / band
				if k == j - 1 {
					right = rest.x1
				}
				cells[k] = Rect{x, rest.y0, right, rest.y0 + band}
				x = right
			}
			rest.y0 += band
		}
		i = j
	}
}

// ---------------------------------------------------------------------------
// Hash and readability measure.

FNV_OFFSET :: 14695981039346656037
FNV_PRIME :: 1099511628211

@(private)
hash_bytes :: proc(h: u64, s: string) -> u64 {
	h := h
	for i in 0 ..< len(s) {
		h = (h ~ u64(s[i])) * FNV_PRIME
	}
	return h
}

// Hashes the IEEE-754 bits of a float byte by byte, least significant first,
// so the value does not depend on the machine's byte order. -0 counts as 0.
@(private)
hash_f32 :: proc(h: u64, value: f32) -> u64 {
	h := h
	bits := transmute(u32)(value + 0)
	for _ in 0 ..< 4 {
		h = (h ~ u64(bits & 0xff)) * FNV_PRIME
		bits >>= 8
	}
	return h
}

@(private)
hash_box :: proc(h: u64, b: Box) -> u64 {
	h := h
	for axis in 0 ..< 3 {
		h = hash_f32(h, b.min[axis])
	}
	for axis in 0 ..< 3 {
		h = hash_f32(h, b.max[axis])
	}
	return h
}

// FNV-1a 64 over each node's ID and box in node order, then each group's path
// and box in group order. The same graph and meaning give the same value in
// every run and for any order of the records.
layout_hash :: proc(g: ^Graph, l: ^Layout) -> u64 {
	h := u64(FNV_OFFSET)
	for node, i in g.nodes {
		h = hash_bytes(h, node.id)
		h = hash_box(h, l.nodes[i])
	}
	for group, i in g.groups {
		h = hash_bytes(h, group.path)
		h = hash_box(h, l.groups[i])
	}
	return h
}

// The share of the leaf nodes (nodes without children) that have a side under
// `min_px` pixels when the whole layout is fitted top-down into a viewport of
// viewport_w x viewport_h pixels, keeping the aspect ratio.
small_cell_share :: proc(g: ^Graph, l: ^Layout, viewport_w, viewport_h, min_px: f32) -> f32 {
	width, height := l.extent.max.x - l.extent.min.x, l.extent.max.y - l.extent.min.y
	if width <= 0 || height <= 0 {
		return 0
	}
	scale := min(viewport_w / width, viewport_h / height)
	leaves, small := 0, 0
	for children, i in g.children {
		if len(children) > 0 {
			continue
		}
		leaves += 1
		b := l.nodes[i]
		if min(b.max.x - b.min.x, b.max.y - b.min.y) * scale < min_px {
			small += 1
		}
	}
	if leaves == 0 {
		return 0
	}
	return f32(small) / f32(leaves)
}
