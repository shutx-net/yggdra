// Package layout places the packages of a graph, grouped by directory, and what
// they hold, as 3D boxes.
//
// The package is deterministic, decides no styling, and puts no coordinates in
// the graph or the snapshot. The result depends only on the graph's content,
// never on the order of the records of the stream, on a map's iteration order,
// or on a random number. What it may import, and that nothing in it recurses,
// are rules of docs/core.md#packages, which tools/corecheck checks.
//
// Every directory group and every node gets a box. The groups tile the root
// square, a group tiles its child groups and its packages, a package tiles its
// types, interfaces, and functions, and a type or an interface tiles its
// methods, each in the inner rectangle of its container, by a squarified
// treemap. The boxes are computed once from the graph alone: the layout knows no
// expansion state, so expanding a container shows its children inside it and
// moves no box, and collapsing hides them.
//
// A package of the module weighs 1 plus its declarations and methods, and an
// external package weighs 1 whatever it contains, so the boxes of the groups and
// the packages do not depend on the external declarations that the analyzer
// records; a type, an interface, or a function weighs 1 plus its methods, a
// method 1. The two meanings differ only in z. Flat puts a box at its
// containment depth, one step above its container, so a declaration and a method
// too. Import_Layer stands a package at its import layer, a declaration on the
// top of its package, and a method on the top of its type or interface. `extent`
// covers the groups and the packages only, so the fit of the overview does not
// change with the declarations and methods, and `hash` covers every box.
package layout

import "../graph"
import "core:mem"
import "core:slice"

// What the height (z) of a box means.
Meaning :: enum {
	// Every box is nearly flat and a box lies slightly above its container: the
	// top-down 2D view.
	Flat,
	// A package stands at the height of its import layer, and a group lies on the
	// ground: the 3D view.
	Import_Layer,
}

// An axis-aligned box in the model's coordinates: x and y span the plane and z
// is up.
Box :: struct {
	min, max: [3]f32,
}

// The boxes of one graph and one meaning. Every slice is indexed like the
// graph's: `groups` by group, the others by node (position in the graph's
// snapshot). Free it with destroy.
Layout :: struct {
	meaning:     Meaning,
	groups:      []Box, // per group
	nodes:       []Box, // per node; every node has one (has_box)
	group_depth: []i32, // per group: a root group is 0, each level of groups adds 1
	node_depth:  []i32, // per node: that of its group plus 1 for a package, 2 for a type, an interface, or a function, 3 for a method
	extent:      Box, // the root square in the plane, the boxes of the groups and the packages in z
	allocator:   mem.Allocator,
}

// ---------------------------------------------------------------------------
// Tuning values. The plane is the square [0, ROOT_SIZE] x [0, ROOT_SIZE].

// The side of the root square.
ROOT_SIZE :: 1000.0
// The unit height of the third axis.
LEVEL :: 20.0

// Flat: the step of each depth, and the thickness of a box, in LEVELs. Equal
// values make a box's floor the roof of its container.
FLAT_STEP :: 0.01
FLAT_THICKNESS :: 0.01
// Import_Layer, in LEVELs: the thickness of the ground that groups lie on, the
// height gained per import layer, the thickness of a package, and the thickness
// of a declaration or a method, which stands on the top of its package or of
// its type or interface. A declaration and a method are thin enough that a
// method on a type on a package stays below the next import layer
// (PACKAGE_THICKNESS + 2 * DECL_THICKNESS < LAYER_STRIDE).
GROUND_THICKNESS :: 0.01
LAYER_STRIDE :: 2.0
PACKAGE_THICKNESS :: 0.5
DECL_THICKNESS :: 0.25
#assert(PACKAGE_THICKNESS + 2 * DECL_THICKNESS < LAYER_STRIDE)

// The padding around the children of a group at depth 0, and the header band
// for its label, in plane units. Both shrink by their decay for each level of
// depth.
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

// Whether the node has a box in a layout of `g`: every node does, a package, a
// type, an interface, a function, and a method; a number that is no node has
// none.
has_box :: proc(g: ^graph.Graph, node: i32) -> bool {
	return node >= 0 && int(node) < len(g.snap.nodes)
}

@(private)
Rect :: struct {
	x0, y0, x1, y1: f64,
}

// One thing to place in a container: a group, or a node (a package, a type, an
// interface, a function, or a method).
@(private)
Item :: struct {
	weight:   f64,
	key:      string, // the ID of a node or the path of a group, to break ties
	index:    i32, // the group or the node
	is_group: bool,
}

@(private)
Placer :: struct {
	g:          ^graph.Graph,
	l:          ^Layout,
	layers:     []i32, // Import_Layer only: the import layer of each node
	package_w:  []f64, // per node; only packages are set
	group_w:    []f64,
	items:      [dynamic]Item,
	cells:      [dynamic]Rect,
	stack:      [dynamic]i32, // the groups whose contents are still to be placed
	containers: [dynamic]i32, // the nodes that have children, whose children are still to be placed
}

// Places every group and every node of `g`. Free the result with destroy.
compute :: proc(g: ^graph.Graph, meaning: Meaning, allocator := context.allocator) -> (l: Layout) {
	nodes, groups := len(g.snap.nodes), len(g.groups)
	l.meaning = meaning
	l.allocator = allocator
	l.groups = make([]Box, groups, allocator)
	l.nodes = make([]Box, nodes, allocator)
	l.group_depth = make([]i32, groups, allocator)
	l.node_depth = make([]i32, nodes, allocator)

	p := Placer {
		g = g,
		l = &l,
	}
	p.items.allocator = allocator
	p.cells.allocator = allocator
	p.stack.allocator = allocator
	p.containers.allocator = allocator
	defer {
		delete(p.items)
		delete(p.cells)
		delete(p.stack)
		delete(p.containers)
	}

	if meaning == .Import_Layer {
		p.layers, _ = graph.import_layers(g, allocator)
	}
	defer delete(p.layers, allocator)

	// Weights: a package of the module weighs 1 plus the number of its
	// descendants, its declarations and their methods, so that its area shows its
	// size and its children fit inside it without moving any box. An external
	// package weighs 1 whatever it contains: the declarations of such a package
	// are only those that a call reaches, and they must not take room from the
	// module, so an expanded external package shows them inside a small box. A
	// group weighs the sum of its members'. Every node adds 1 to its package, a
	// package being its own, so the order of the nodes does not matter.
	p.package_w = make([]f64, nodes, allocator)
	defer delete(p.package_w, allocator)
	for pk, node in g.package_of {
		if pk >= 0 && (i32(node) == pk || !g.snap.nodes[pk].external) {
			p.package_w[pk] += 1
		}
	}
	p.group_w = make([]f64, groups, allocator)
	defer delete(p.group_w, allocator)
	// A group's index is larger than its parent's, so the reverse order settles
	// the children before the parent.
	for gi := groups - 1; gi >= 0; gi -= 1 {
		group := g.groups[gi]
		for pk in group.packages {
			p.group_w[gi] += p.package_w[pk]
		}
		for child in group.groups {
			p.group_w[gi] += p.group_w[child]
		}
	}

	// The root square holds the root groups, with no padding and no header.
	for root in g.roots {
		append(&p.items, Item{p.group_w[root], g.groups[root].path, root, true})
	}
	place_items(&p, Rect{0, 0, ROOT_SIZE, ROOT_SIZE}, 0)

	// Each group holds its child groups and its packages in its inner
	// rectangle. A package is a leaf.
	for len(p.stack) > 0 {
		gi := pop(&p.stack)
		clear(&p.items)
		group := g.groups[gi]
		for child in group.groups {
			append(&p.items, Item{p.group_w[child], g.groups[child].path, child, true})
		}
		for pk in group.packages {
			append(&p.items, Item{p.package_w[pk], g.snap.nodes[pk].id, pk, false})
		}
		depth := int(l.group_depth[gi])
		place_items(&p, inner_rect_f64(box_rect(l.groups[gi]), depth), depth + 1)
	}

	// Each package holds its types, interfaces, and functions in its inner
	// rectangle, and each type and interface its methods, the same way at its own
	// depth. A work list of the nodes that have children, which place_items fills
	// as it places a node, takes the containment to its end: a package, a
	// declaration, a method, which the contract's rules make at most three levels.
	for len(p.containers) > 0 {
		node := pop(&p.containers)
		clear(&p.items)
		for child in g.children[node] {
			weight := 1 + f64(len(g.children[child]))
			append(&p.items, Item{weight, g.snap.nodes[child].id, child, false})
		}
		depth := int(l.node_depth[node])
		place_items(&p, inner_rect_f64(box_rect(l.nodes[node]), depth), depth + 1)
	}

	// The extent: the root square in the plane, the boxes in z.
	lo, hi := max(f32), min(f32)
	for box in l.groups {
		lo = min(lo, box.min.z)
		hi = max(hi, box.max.z)
	}
	for node, i in g.snap.nodes {
		if node.kind == .Package {
			lo = min(lo, l.nodes[i].min.z)
			hi = max(hi, l.nodes[i].max.z)
		}
	}
	if lo > hi {
		// No box at all: the extent is flat.
		lo, hi = 0, 0
	}
	l.extent = Box {
		min = {0, 0, lo},
		max = {ROOT_SIZE, ROOT_SIZE, hi},
	}
	return l
}

destroy :: proc(l: ^Layout) {
	delete(l.groups, l.allocator)
	delete(l.nodes, l.allocator)
	delete(l.group_depth, l.allocator)
	delete(l.node_depth, l.allocator)
	l^ = {}
}

// FNV-1a, 64 bits.
FNV_OFFSET :: 14695981039346656037
FNV_PRIME :: 1099511628211

// A hash of the layout, for comparing two layouts: FNV-1a 64 over the ID and
// the box of each node, packages, declarations, and methods alike, in node
// order, then over the path and the box of each group, in group order. The same
// graph and meaning give the same value in every run and for any order of the
// records of the stream. The layout must be that of the graph.
hash :: proc(g: ^graph.Graph, l: ^Layout) -> u64 {
	h := u64(FNV_OFFSET)
	for node, i in g.snap.nodes {
		h = hash_bytes(h, node.id)
		h = hash_box(h, l.nodes[i])
	}
	for group, i in g.groups {
		h = hash_bytes(h, group.path)
		h = hash_box(h, l.groups[i])
	}
	return h
}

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
	value := value
	// -0 equals 0 and is replaced by it, so both have the same bits.
	if value == 0 {
		value = 0
	}
	bits := transmute(u32)value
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

// The inner rectangle of the box of a group, a package, a type, or an
// interface, which is at `depth` (group_depth or node_depth): the box less its
// padding and its header band. Its children lie inside it. The header band is
// the strip along the min-y side, the place for the label.
inner_rect :: proc(b: Box, depth: int) -> (min_x, min_y, max_x, max_y: f32) {
	r := inner_rect_f64(box_rect(b), depth)
	return f32(r.x0), f32(r.y0), f32(r.x1), f32(r.y1)
}

// The footprint of a box in the plane, in the precision of the placement.
@(private)
box_rect :: proc(b: Box) -> Rect {
	return Rect{f64(b.min.x), f64(b.min.y), f64(b.max.x), f64(b.max.y)}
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

// Heavier first; at equal weight groups before packages, then by ID or path.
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

// Sorts `p.items`, tiles `rect` with them, stores each item's box at `depth`,
// and queues the groups, whose contents are placed next.
@(private)
place_items :: proc(p: ^Placer, rect: Rect, depth: int) {
	slice.sort_by(p.items[:], item_less)
	resize(&p.cells, len(p.items))
	squarify(p.items[:], rect, p.cells[:])

	for item, k in p.items {
		cell := p.cells[k]
		w, h := cell.x1 - cell.x0, cell.y1 - cell.y0
		inset := min(CELL_INSET, CELL_INSET_MAX_FRACTION * min(w, h))
		z0, z1 := item_z(p, item, depth)
		box := Box {
			min = {f32(cell.x0 + inset), f32(cell.y0 + inset), z0},
			max = {f32(cell.x1 - inset), f32(cell.y1 - inset), z1},
		}
		if item.is_group {
			p.l.groups[item.index] = box
			p.l.group_depth[item.index] = i32(depth)
			append(&p.stack, item.index)
		} else {
			p.l.nodes[item.index] = box
			p.l.node_depth[item.index] = i32(depth)
			if len(p.g.children[item.index]) > 0 {
				append(&p.containers, item.index)
			}
		}
	}
}

// The z range of an item at containment `depth`, as the meaning defines it.
// Under Import_Layer a type, an interface, a function, or a method stands on the
// top of the box of the node that holds it, which was placed before it.
@(private)
item_z :: proc(p: ^Placer, item: Item, depth: int) -> (z0, z1: f32) {
	bottom, top: f64
	switch p.l.meaning {
	case .Flat:
		bottom = f64(depth) * FLAT_STEP * LEVEL
		top = bottom + FLAT_THICKNESS * LEVEL
	case .Import_Layer:
		switch {
		case item.is_group:
			bottom = 0
			top = GROUND_THICKNESS * LEVEL
		case p.g.snap.nodes[item.index].kind == .Package:
			bottom = f64(p.layers[item.index]) * LAYER_STRIDE * LEVEL
			top = bottom + PACKAGE_THICKNESS * LEVEL
		case:
			bottom = f64(p.l.nodes[p.g.snap.nodes[item.index].parent].max.z)
			top = bottom + DECL_THICKNESS * LEVEL
		}
	}
	return f32(bottom), f32(top)
}

// The squarified treemap (Bruls, Huizing, and van Wijk, 2000): tiles `rect`
// with cells whose areas are in proportion to the weights of `items` (sorted by
// weight, heaviest first). Rows are laid along the shorter side of what
// remains, and a row grows while that does not worsen its worst aspect ratio.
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
	// A rectangle without area, or items without weight, leave nothing to
	// divide: every cell is the corner of the rectangle, without area. (Written
	// so that a NaN lands here too.)
	rect_area := (rect.x1 - rect.x0) * (rect.y1 - rect.y0)
	if !(rect_area > 0) || !(total > 0) {
		for k in 0 ..< n {
			cells[k] = Rect{rect.x0, rect.y0, rect.x0, rect.y0}
		}
		return
	}
	rest := rect
	scale := rect_area / total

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
