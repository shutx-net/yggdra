package renderer

import "../graph"
import "../layout"
import "../view"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

// What a box is, for its color and its name in the status bar.
Box_Class :: enum u8 {
	Group,
	Package,
	External, // an external package
	Type,
	Interface,
	Function,
	Method,
	External_Declaration, // a type, interface, function, or method of an external package
}

// A box in raylib's coordinates: the layout's x and y are raylib's X and Z, and its z is raylib's Y.
Draw_Box :: struct {
	min, max:     [3]f32,
	center, size: [3]f32,
	index:        i32, // the group or the node that the box shows
	is_group:     bool,
	class:        Box_Class,
	depth:        i32, // containment depth: the deeper box wins when two are at the same distance
}

// The boxes of one layout in raylib's coordinates, one for every group and every node and in the
// graph's numbering of boxes (graph.box_count): the groups first, in the order of the graph's
// groups, then the nodes, in node order. So the number of a box here is the number of the box in
// the view's state, and `view.State.shown.visible[i]` says whether boxes[i] is drawn. Which of them
// are is the view's decision (a declaration is a box that a package shows when it is expanded).
build_draw_boxes :: proc(
	g: ^graph.Graph,
	l: layout.Layout,
	allocator := context.allocator,
) -> []Draw_Box {
	boxes := make([]Draw_Box, graph.box_count(g), allocator)
	for i in 0 ..< len(g.groups) {
		boxes[i] = to_draw_box(l.groups[i])
		boxes[i].index = i32(i)
		boxes[i].is_group = true
		boxes[i].class = .Group
		boxes[i].depth = l.group_depth[i]
	}
	for node, i in g.snap.nodes {
		box := &boxes[len(g.groups) + i]
		box^ = to_draw_box(l.nodes[i])
		box.index = i32(i)
		box.depth = l.node_depth[i]
		// What a box is: a package, a type, an interface, a function, or a method, and for the
		// declarations and methods of an external package only that they are external.
		switch node.kind {
		case .Package:
			box.class = .External if node.external else .Package
		case .Type:
			box.class = .External_Declaration if node.external else .Type
		case .Interface:
			box.class = .External_Declaration if node.external else .Interface
		case .Function:
			box.class = .External_Declaration if node.external else .Function
		case .Method:
			box.class = .External_Declaration if node.external else .Method
		}
	}
	return boxes
}

// Whether box number `box` is shown by a list of flags, one for each box. No list shows every box,
// and a box that the list does not cover is not shown.
box_shown :: proc(visible: []bool, box: int) -> bool {
	return visible == nil || (box >= 0 && box < len(visible) && visible[box])
}

// The model's x and y are raylib's X and Z, and the model's z is raylib's Y.
@(private)
to_draw_box :: proc(box: layout.Box) -> Draw_Box {
	low := [3]f32{box.min.x, box.min.z, box.min.y}
	high := [3]f32{box.max.x, box.max.z, box.max.y}
	return {min = low, max = high, center = (low + high) * 0.5, size = high - low}
}

// The index in `boxes` of the box of a node, or -1 when the list has none for it. `groups` is the
// number of groups, which come first, and the nodes follow in node order.
node_box :: proc(boxes: []Draw_Box, groups: int, node: i32) -> i32 {
	if node < 0 || groups < 0 || groups + int(node) >= len(boxes) {
		return -1
	}
	return i32(groups + int(node))
}

// The text a box shows: a group's label, a node's name.
box_text :: proc(g: ^graph.Graph, box: Draw_Box) -> string {
	if box.is_group {
		return g.groups[box.index].label
	}
	return g.snap.nodes[box.index].name
}

// The extent of a layout in raylib's coordinates: the plane square and the heights of its boxes.
extent_bounds :: proc(l: layout.Layout) -> Bounds {
	return {
		min = {l.extent.min.x, l.extent.min.z, l.extent.min.y},
		max = {l.extent.max.x, l.extent.max.z, l.extent.max.y},
	}
}

// The bounds that a camera frames for a selection, from view.frame_targets: the box of each node,
// and for each group its box and the boxes of the packages in it and below it, so that in the 3d
// view what stands on a group belongs to the picture. The bounds are in raylib's coordinates.
// When the targets are all the root groups (nothing is selected), the whole layout is framed, and
// the bounds are its extent alone: that holds the plane and the highest height, which no single box
// does. A box that `visible` (one flag for each box, nil for all) does not show has no bounds, nor
// has a package below a group that is not shown.
frame_bounds :: proc(
	g: ^graph.Graph,
	boxes: []Draw_Box,
	extent: Bounds,
	nodes, groups: []i32,
	visible: []bool = nil,
	allocator := context.allocator,
) -> []Bounds {
	if len(nodes) + len(groups) == 0 {
		return nil
	}
	if len(nodes) == 0 && len(groups) > 0 && slice.equal(groups, g.roots) {
		return slice.clone([]Bounds{extent}, allocator)
	}
	list := make([dynamic]Bounds, context.temp_allocator)
	// A box that is hidden has no bounds: the box that stands for it is in the targets instead.
	add_node :: proc(
		list: ^[dynamic]Bounds,
		boxes: []Draw_Box,
		visible: []bool,
		groups: int,
		node: i32,
	) {
		if index := node_box(boxes, groups, node); index >= 0 && box_shown(visible, int(index)) {
			append(list, Bounds{min = boxes[index].min, max = boxes[index].max})
		}
	}
	for node in nodes {
		add_node(&list, boxes, visible, len(g.groups), node)
	}
	for group in groups {
		if group < 0 ||
		   int(group) >= len(g.groups) ||
		   int(group) >= len(boxes) ||
		   !box_shown(visible, int(group)) {
			continue
		}
		append(&list, Bounds{min = boxes[group].min, max = boxes[group].max})
		// The groups are in pre-order, so a group's subtree is the groups that follow it as long
		// as they are deeper.
		for i := int(group); i < len(g.groups); i += 1 {
			if i > int(group) && g.groups[i].depth <= g.groups[group].depth {
				break
			}
			for package_node in g.groups[i].packages {
				add_node(&list, boxes, visible, len(g.groups), package_node)
			}
		}
	}
	return slice.clone(list[:], allocator)
}

// The default font is 10 pixels high.
NAME_FONT_SIZE :: 10
// Pixels of room around a label inside its box.
LABEL_PAD :: 6
// At most this many labels are drawn in a frame.
MAX_LABELS :: 400
// The distance by which a forced label that overlaps another is moved.
LABEL_LINE_HEIGHT :: NAME_FONT_SIZE + 2

// A rectangle on the screen, in pixels from the top left corner of the window.
Label_Rect :: struct {
	x0, y0, x1, y1: f32,
}

// Where a label would go: x and y are where its text starts, rect is the room it takes, with one
// pixel around the text.
Label_Candidate :: struct {
	box:    i32, // the index in the boxes
	tier:   u8, // smaller first: packages, then groups
	size:   f32, // within a tier, the box that covers more of the screen first
	x, y:   f32,
	rect:   Label_Rect,
	inside: bool, // the box holds the name
	forced: bool, // the selection and the highlighted boxes always get a name, if there is room
}

// A label that has a place.
Placed_Label :: struct {
	box:    i32,
	x, y:   f32,
	rect:   Label_Rect,
	inside: bool,
	forced: bool,
}

// The width in pixels of a text in the font of the labels. The renderer measures with raylib's
// font, and a test measures with a fixed width, so that it needs no window.
Text_Width :: #type proc(text: string) -> f32

// The width of a name that was not measured yet, in the widths that a renderer keeps.
WIDTH_UNKNOWN :: f32(-1)

// The labels that the boxes can have in this view: for each box whose name fits on the screen, or
// whose name is forced, where it goes and how early it should be placed.
//
// widths holds one width for each box, which is WIDTH_UNKNOWN until the name is measured: the width
// of a name depends on the name alone, so it is measured with text_width the first time the box is
// a candidate, put in widths, and read from there after. A box that widths has no place for, and
// every box when widths is nil, is measured each time.
collect_label_candidates :: proc(
	boxes: []Draw_Box,
	texts: []string,
	forced: []bool,
	p: ^Projector,
	text_width: Text_Width,
	header: []bool = nil,
	visible: []bool = nil,
	widths: []f32 = nil,
	allocator := context.allocator,
) -> []Label_Candidate {
	list := make([dynamic]Label_Candidate, context.temp_allocator)
	line_height := f32(LABEL_LINE_HEIGHT)
	for box, i in boxes {
		if i >= len(texts) {
			break
		}
		if !box_shown(visible, i) {
			continue
		}
		is_forced := i < len(forced) && forced[i]
		// A directory, and a container that is expanded, is named along the header band that its
		// children leave, and a box of any other kind in its face.
		is_header := box.is_group || (i < len(header) && header[i])
		top := [3]f32{box.center.x, box.max.y, box.center.z}
		centre, depth, in_front := project(p, top)
		if !in_front {
			continue
		}
		// Pixels per unit at the box.
		scale := p.size.y / (2 * p.half_height)
		if !p.ortho {
			scale /= depth
		}
		if !is_forced && max(box.size.x, box.size.z) * scale * 1.5 < NAME_FONT_SIZE + LABEL_PAD {
			continue
		}
		if centre.x < -200 ||
		   centre.y < -200 ||
		   centre.x > p.size.x + 200 ||
		   centre.y > p.size.y + 200 {
			continue
		}

		// The corners of the top face: 0 is (min x, min z), 1 is (max x, min z), 2 is (min x,
		// max z), 3 is (max x, max z). The layout's header band lies along the min z side.
		corners: [4][2]f32
		face := Label_Rect{max(f32), max(f32), -max(f32), -max(f32)}
		visible := true
		for corner in 0 ..< 4 {
			point := [3]f32 {
				box.min.x if corner & 1 == 0 else box.max.x,
				box.max.y,
				box.min.z if corner & 2 == 0 else box.max.z,
			}
			screen, _, ok := project(p, point)
			if !ok {
				visible = false
				break
			}
			corners[corner] = screen
			face.x0 = min(face.x0, screen.x)
			face.y0 = min(face.y0, screen.y)
			face.x1 = max(face.x1, screen.x)
			face.y1 = max(face.y1, screen.y)
		}
		if !visible {
			continue
		}

		width: f32
		if i < len(widths) {
			if widths[i] == WIDTH_UNKNOWN {
				widths[i] = text_width(texts[i])
			}
			width = widths[i]
		} else {
			width = text_width(texts[i])
		}
		fits: bool
		size: f32 // For the order: the more of the screen a box covers, the sooner it is named
		x, y: f32 // Where the text starts
		if p.ortho {
			across, down := face.x1 - face.x0, face.y1 - face.y0
			size = across * down
			fits = across >= width + LABEL_PAD && down >= line_height
			if is_header {
				x, y = face.x0 + 3, face.y0 + 1
			} else {
				x = 0.5 * (face.x0 + face.x1) - 0.5 * width
				y = 0.5 * (face.y0 + face.y1) - 0.5 * NAME_FONT_SIZE
			}
		} else {
			along := corners[1] - corners[0]
			across := corners[2] - corners[0]
			size = abs(along.x * across.y - along.y * across.x)
			thin := min(
				math.sqrt(along.x * along.x + along.y * along.y),
				math.sqrt(across.x * across.x + across.y * across.y),
			)
			fits = math.sqrt(size) >= width + LABEL_PAD && thin >= line_height
			if is_header {
				edge := 0.5 * (corners[0] + corners[1])
				x, y = edge.x - 0.5 * width, edge.y + 1
			} else {
				middle := 0.25 * (corners[0] + corners[1] + corners[2] + corners[3])
				x, y = middle.x - 0.5 * width, middle.y - 0.5 * NAME_FONT_SIZE
			}
		}
		if !fits {
			if !is_forced {
				continue
			}
			// A name that is forced and does not fit goes above the box.
			x, y = 0.5 * (face.x0 + face.x1) - 0.5 * width, face.y0 - NAME_FONT_SIZE - 3
		}

		tier := u8(1)
		if is_header {
			tier = 2
		}
		if is_forced {
			tier = 0
		}
		append(
			&list,
			Label_Candidate {
				box = i32(i),
				tier = tier,
				size = size,
				x = x,
				y = y,
				rect = {x - 1, y - 1, x + width + 1, y + NAME_FONT_SIZE + 1},
				inside = fits,
				forced = is_forced,
			},
		)
	}
	return slice.clone(list[:], allocator)
}

// Chooses the labels to draw: the forced ones first, then the others, each group by tier, larger
// size first, and the box as the tie-break, and no label whose rectangle overlaps one that was
// chosen before. A forced label that overlaps is moved up or down by a line at a time, up to three
// lines, to a place that is free. At most max_count labels are chosen.
//
// The test for an overlap looks at the rectangles that are placed through a grid (label_grid.odin),
// which finds the same overlaps as a test over every rectangle, in the cells that the new rectangle
// touches. When a grid cannot be made for the candidates, the test looks at every rectangle.
place_labels :: proc(
	candidates: []Label_Candidate,
	max_count: int,
	allocator := context.allocator,
) -> []Placed_Label {
	if max_count <= 0 || len(candidates) == 0 {
		return nil
	}
	order := slice.clone(candidates, context.temp_allocator)
	slice.sort_by(order, proc(a, b: Label_Candidate) -> bool {
		switch {
		case a.forced != b.forced:
			return a.forced
		case a.tier != b.tier:
			return a.tier < b.tier
		case a.size != b.size:
			return a.size > b.size
		}
		return a.box < b.box
	})

	placed := make([dynamic]Placed_Label, 0, min(len(order), max_count), context.temp_allocator)
	grid, use_grid := label_grid_make(order, context.temp_allocator)
	for candidate in order {
		if len(placed) >= max_count {
			break
		}
		// The places that a forced label tries: where it is, then one line up, one line down, two
		// lines up, and so on to three. An ordinary label tries only where it is.
		attempts := 7 if candidate.forced else 1
		for attempt in 0 ..< attempts {
			step := f32((attempt + 1) / 2) * LABEL_LINE_HEIGHT
			shift := -step if attempt % 2 == 1 else step
			rect := candidate.rect
			rect.y0 += shift
			rect.y1 += shift
			clash := false
			if use_grid {
				clash = label_grid_clash(&grid, rect)
			} else {
				for other in placed {
					if rect.x0 < other.rect.x1 &&
					   other.rect.x0 < rect.x1 &&
					   rect.y0 < other.rect.y1 &&
					   other.rect.y0 < rect.y1 {
						clash = true
						break
					}
				}
			}
			if clash {
				continue
			}
			append(
				&placed,
				Placed_Label {
					box = candidate.box,
					x = candidate.x,
					y = candidate.y + shift,
					rect = rect,
					inside = candidate.inside,
					forced = candidate.forced,
				},
			)
			if use_grid {
				label_grid_insert(&grid, rect)
			}
			break
		}
	}
	return slice.clone(placed[:], allocator)
}

// The colors of the boxes. A group is slate, a package green, and an external package khaki; the
// selection is magenta, what it imports orange, and what imports it cyan; everything else dims
// while there is a selection.
@(rodata)
BASE_COLORS := [Box_Class]rl.Color {
	.Group                = {58, 70, 92, 255},
	.Package              = {52, 140, 108, 255},
	.External             = {140, 120, 88, 255},
	.Type                 = {120, 96, 196, 255}, // violet
	.Interface            = {176, 88, 140, 255}, // plum
	.Function             = {60, 120, 200, 255}, // blue
	.Method               = {90, 150, 160, 255}, // slate teal
	.External_Declaration = {190, 175, 120, 255}, // light khaki
}

BACKGROUND_COLOR :: rl.Color{22, 24, 30, 255}
COLOR_SELECTION :: rl.Color{255, 64, 220, 255}
COLOR_OUT :: rl.Color{255, 160, 0, 255}
COLOR_IN :: rl.Color{0, 220, 255, 255}
// The cross on a box whose own or hidden nodes make calls that have no target.
COLOR_UNRESOLVED_MARK :: rl.Color{230, 40, 40, 255}
// How far a box that is not highlighted turns toward the background while there is a selection.
DIM_AMOUNT :: f32(0.62)
COLOR_EDGE :: rl.Color{190, 200, 220, 150}
COLOR_EDGE_DIM :: rl.Color{190, 200, 220, 60}
COLOR_HOVER :: rl.Color{255, 255, 255, 255}
// How far the lines of the imports edges lie above the box that they start at, in units.
EDGE_LIFT :: f32(0.05)
// How far the outline of the hovered box lies outside the box, in units.
HOVER_MARGIN :: f32(0.4)

// The fill color of a box of this class that has this role. has_selection says whether anything is
// selected: without a selection every box has its own color.
box_fill_color :: proc(class: Box_Class, role: view.Role, has_selection: bool) -> rl.Color {
	base := BASE_COLORS[class]
	if !has_selection {
		return base
	}
	switch role {
	case .None:
		return mix(base, BACKGROUND_COLOR, DIM_AMOUNT)
	case .Home:
		return base
	case .Selected:
		return COLOR_SELECTION
	case .Out:
		return COLOR_OUT
	case .In:
		return COLOR_IN
	}
	return base
}

// The color a fraction of the way from one color to another.
mix :: proc(from, to: rl.Color, amount: f32) -> rl.Color {
	channel :: proc(a, b: u8, t: f32) -> u8 {
		return u8(clamp(f32(a) + (f32(b) - f32(a)) * t, 0, 255))
	}
	return {
		channel(from.r, to.r, amount),
		channel(from.g, to.g, amount),
		channel(from.b, to.b, amount),
		255,
	}
}

// The color of the outline of a box, from its fill color and its role.
box_line_color :: proc(fill: rl.Color, role: view.Role) -> rl.Color {
	if role == .Selected {
		return rl.WHITE
	}
	return mix(fill, rl.BLACK, 0.55)
}

// ---------------------------------------------------------------------------
// Drawing. Nothing below is covered by a unit test but view_place_labels: the rest needs a window,
// and the scripted runs of the viewer (`yggdra view --script`) check it. It only applies what the
// procedures above decide, and what the tests cover of it (the vertices, the data of the vertex
// array, the segments of the lines, and the keys of both caches) is in faces.odin and lines.odin.

// A line of a frame: an aggregate of the shown kind that joins two boxes that are drawn.
Line :: struct {
	aggregate:   i32, // the aggregate, in view.State.aggregates
	from, to:    i32, // the boxes at its two ends, in the renderer's boxes
	class:       graph.Call_Class, // concrete, or an interface method: unresolved calls have no line
	highlighted: bool,
	out:         bool, // highlighted, on the side of what the selection reaches
}

// What the last frame drew, for the scripted runs to check.
Frame_Record :: struct {
	meaning:       layout.Meaning, // the layout that was drawn
	drawn_boxes:   int, // the visible boxes
	drawn_edges:   int, // the lines, of every kind and class
	drawn_lines:   [view.Edge_Kind][graph.Call_Class]int, // the lines by the kind of their aggregate and its class
	drawn_markers: int, // the crosses of unresolved calls
	markers:       [dynamic]i32, // the boxes that a cross was drawn on
	fill:          []rl.Color, // per box: the color of its solid, set for the shown boxes when the faces are made
	labels:        [dynamic]Placed_Label, // the names that were drawn
	// Where view_draw spent its time in the last frame, for the bench of the scripted runs: the faces
	// (made again when the view or the meaning changed, and drawn) and the outlines of the boxes, and
	// the rest of it (the lines, the dashes, the crosses, and the outline of the hovered box). Set
	// every frame, and read by no check.
	boxes_time:    time.Duration,
	lines_time:    time.Duration,
}

// The boxes of the layouts in both meanings, the hovered box, what the last frame drew, and what the
// frames keep for the next: the vertex array of the faces and the segments of the lines, each made
// for a state of the view and a meaning of the layout and made again when either changes, and the
// width of the name of each box, measured once. The graph
// and the layouts' boxes live as long as it does. The vertex array is made on the GPU by the first
// frame that draws a box, never by renderer_make, so a renderer needs no window until then, and
// renderer_destroy gives it back, which needs the window to be open still.
Renderer :: struct {
	g:          ^graph.Graph,
	boxes:      [layout.Meaning][]Draw_Box, // the same boxes in both meanings, at other heights
	extents:    [layout.Meaning]Bounds, // the whole layout in each meaning
	order:      []i32, // the boxes, the deepest first: a box comes after the boxes inside it
	texts:      []string, // per box
	widths:     []f32, // per box: the width of its name, or WIDTH_UNKNOWN until it is measured
	text_width: Text_Width,
	hovered:    i32, // a box, or -1
	frame:      Frame_Record,
	faces:      Faces_Cache, // the faces of the shown boxes, on the GPU
	lines:      Lines_Cache, // the lines, the dashes, and the crosses of the view's state
	allocator:  mem.Allocator,
}

// Makes the renderer of a graph from its layouts. text_width measures a name in the font of the
// labels; draw_text_width is the one that needs a window.
renderer_make :: proc(
	g: ^graph.Graph,
	flat, layered: layout.Layout,
	text_width: Text_Width,
	allocator := context.allocator,
) -> (
	r: Renderer,
) {
	r.g = g
	r.allocator = allocator
	r.text_width = text_width
	r.hovered = -1
	r.boxes[.Flat] = build_draw_boxes(g, flat, allocator)
	r.boxes[.Import_Layer] = build_draw_boxes(g, layered, allocator)
	layouts := [layout.Meaning]layout.Layout {
		.Flat         = flat,
		.Import_Layer = layered,
	}
	for meaning in layout.Meaning {
		r.extents[meaning] = extent_bounds(layouts[meaning])
	}

	// The boxes by decreasing depth, for the anchors of the lines: a box is deeper than the box that
	// holds it, so every box comes after the boxes inside it.
	r.order = make([]i32, len(r.boxes[.Flat]), allocator)
	for i in 0 ..< len(r.order) {
		r.order[i] = i32(i)
	}
	flat_boxes := r.boxes[.Flat]
	slice.sort_by_with_data(r.order, proc(i, j: i32, data: rawptr) -> bool {
			boxes := (^[]Draw_Box)(data)^
			return boxes[i].depth > boxes[j].depth
		}, &flat_boxes)

	boxes := r.boxes[.Flat]
	r.texts = make([]string, len(boxes), allocator)
	r.widths = make([]f32, len(boxes), allocator)
	for box, i in boxes {
		r.texts[i] = box_text(g, box)
		r.widths[i] = WIDTH_UNKNOWN
	}
	r.frame.fill = make([]rl.Color, len(boxes), allocator)
	r.frame.labels.allocator = allocator
	r.frame.markers.allocator = allocator
	r.lines.segments.allocator = allocator
	r.lines.markers.allocator = allocator
	return
}

// Frees the renderer, and gives back the vertex array of the faces if a frame made one: call it
// before the window closes.
renderer_destroy :: proc(r: ^Renderer) {
	for meaning in layout.Meaning {
		delete(r.boxes[meaning], r.allocator)
	}
	delete(r.order, r.allocator)
	delete(r.texts, r.allocator)
	delete(r.widths, r.allocator)
	delete(r.frame.fill, r.allocator)
	delete(r.frame.labels)
	delete(r.frame.markers)
	faces_release(&r.faces)
	delete(r.lines.segments)
	delete(r.lines.markers)
	r^ = {}
}

// The layout that a camera preset shows: the flat one from above, the layered one in 3d.
meaning_of :: proc(preset: Camera_Preset) -> layout.Meaning {
	return .Flat if preset == .Top_Down else .Import_Layer
}

// The color of a highlighted aggregate: orange when it leads away from the selection (what the
// selection reaches), cyan when it leads to it. The view says which, because with more than one
// hop an aggregate need not touch the selection.
edge_highlight_color :: proc(s: ^view.State, aggregate: int) -> rl.Color {
	return COLOR_OUT if s.aggregate_out[aggregate] else COLOR_IN
}

// The lines of a frame, in the order that they are drawn: the aggregates that the view draws and
// that have a line, those that are not highlighted first, so that the highlighted ones lie over
// them. An aggregate has no line when its two ends are one box (its edges lie inside the box), when
// it has no target (unresolved calls), or when an end has no box here.
collect_lines :: proc(r: ^Renderer, s: ^view.State, allocator := context.allocator) -> []Line {
	lines := make([dynamic]Line, 0, len(s.aggregates), allocator)
	for pass in 0 ..< 2 {
		for a, i in s.aggregates {
			if !s.aggregate_drawn[i] || s.aggregate_highlighted[i] != (pass == 1) {
				continue
			}
			if a.source == a.target || a.source < 0 || a.target < 0 {
				continue
			}
			// The boxes of the renderer are the graph's, so an aggregate's ends are boxes here.
			from, to := a.source, a.target
			if int(from) >= len(r.boxes[.Flat]) || int(to) >= len(r.boxes[.Flat]) {
				continue
			}
			append(
				&lines,
				Line {
					aggregate = i32(i),
					from = from,
					to = to,
					class = a.class,
					highlighted = s.aggregate_highlighted[i],
					out = s.aggregate_out[i],
				},
			)
		}
	}
	return lines[:]
}

// The role of a box to the selection.
box_role :: proc(s: ^view.State, box: Draw_Box) -> view.Role {
	return s.group_role[box.index] if box.is_group else s.node_role[box.index]
}

// Draws the boxes that the view shows, their outlines, the lines of the aggregates, and the crosses
// of unresolved calls. Call it between BeginMode3D and EndMode3D. It draws in passes (all the faces,
// then all the outlines, then the lines, then the outline of the hovered box), because rlgl ends a
// draw call at every change of the primitive, and in that order, which the depth test of equal
// depths makes part of the picture.
//
// The faces come from a vertex array and the lines from a cache of segments, each made for a state
// of the view and a meaning of the layout and kept while neither changes (faces.odin, lines.odin).
// The outlines go into the batch every frame. The frame record is set in every frame, from the
// caches too. The time of the faces (making them again when needed, and drawing) and of the
// outlines is `boxes_time`, and that of the rest is `lines_time`.
view_draw :: proc(r: ^Renderer, s: ^view.State, preset: Camera_Preset) {
	meaning := meaning_of(preset)
	boxes := r.boxes[meaning]
	r.frame.meaning = meaning
	boxes_start := time.tick_now()
	faces_update(r, s, meaning)
	faces_draw_boxes(r, s, boxes)
	outlines_draw(r, s, boxes)
	lines_start := time.tick_now()
	r.frame.boxes_time = time.tick_diff(boxes_start, lines_start)

	// The lines that are not highlighted come first, so that the highlighted ones lie over them,
	// then the crosses of the unresolved calls.
	lines_cache_update(r, s, meaning)
	lines_record(r)
	lines_emit(&r.lines)
	if r.hovered >= 0 && int(r.hovered) < len(boxes) {
		box := boxes[r.hovered]
		rl.DrawCubeWiresV(box.center, box.size + HOVER_MARGIN, COLOR_HOVER)
	}
	r.frame.lines_time = time.tick_since(lines_start)
}

// The width of a name in raylib's default font. It needs a window.
measure_text_width :: proc(text: string) -> f32 {
	return f32(
		rl.MeasureText(strings.clone_to_cstring(text, context.temp_allocator), NAME_FONT_SIZE),
	)
}

// The names that a frame draws and where each goes, in the order they were placed, and one flag for
// each box that says whether its name goes in its header band, which the colors of the names need.
// The width of each name is measured the first time that the name is a candidate and kept in the
// renderer. Both results are in the temporary allocator. It needs no window.
view_place_labels :: proc(
	r: ^Renderer,
	s: ^view.State,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	window: [2]f32,
) -> (
	placed: []Placed_Label,
	header: []bool,
) {
	boxes := r.boxes[meaning_of(preset)]
	has_selection := s.selection.kind != .None
	forced := make([]bool, len(boxes), context.temp_allocator)
	header = make([]bool, len(boxes), context.temp_allocator)
	for box, i in boxes {
		forced[i] = has_selection && box_role(s, box) != .None
		// A container that is expanded holds its children inside it: its name goes in its header band.
		header[i] = box_shown(s.shown.visible, i) && s.expanded[i]
	}
	projector := projector_make(camera, window)
	candidates := collect_label_candidates(
		boxes,
		r.texts,
		forced,
		&projector,
		r.text_width,
		header,
		s.shown.visible,
		r.widths,
		context.temp_allocator,
	)
	return place_labels(candidates, MAX_LABELS, context.temp_allocator), header
}

// Draws the names of the boxes that are large enough on the screen to hold them, and always those
// of the selection and of the highlighted boxes. Call it after EndMode3D with the camera that
// drew the boxes.
view_draw_labels :: proc(
	r: ^Renderer,
	s: ^view.State,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	window: [2]f32,
) {
	boxes := r.boxes[meaning_of(preset)]
	has_selection := s.selection.kind != .None
	placed, header := view_place_labels(r, s, preset, camera, window)
	clear(&r.frame.labels)
	for label in placed {
		append(&r.frame.labels, label)
		box := boxes[label.box]
		if label.forced || !label.inside {
			rl.DrawRectangle(
				i32(label.rect.x0),
				i32(label.rect.y0),
				i32(label.rect.x1 - label.rect.x0),
				i32(label.rect.y1 - label.rect.y0),
				rl.Fade(rl.BLACK, 0.65),
			)
		}
		color := rl.RAYWHITE
		if box.class == .Group || header[label.box] {
			color = {200, 215, 240, 255}
		}
		if has_selection && box_role(s, box) == .None {
			// The names of what is not highlighted recede with their boxes.
			color = mix(color, BACKGROUND_COLOR, 0.55)
		}
		text := strings.clone_to_cstring(r.texts[label.box], context.temp_allocator)
		rl.DrawText(text, i32(label.x) + 1, i32(label.y) + 1, NAME_FONT_SIZE, rl.BLACK)
		rl.DrawText(text, i32(label.x), i32(label.y), NAME_FONT_SIZE, color)
	}
}
