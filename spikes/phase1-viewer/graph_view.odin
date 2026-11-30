package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "model"
import rl "vendor:raylib"

// A loaded snapshot as the spike shows it: the layouts of every meaning as raylib boxes, the
// selection and its highlighting, the labels, hovering, and picking. The model package knows
// nothing of raylib; this file maps the model's coordinates onto raylib's: the model's x and y
// are raylib's X and Z, and the model's z is raylib's Y. The 2d view is the Flat layout seen
// through the Top_Down preset, the 3d view is the chosen meaning seen through the Orbit preset,
// and both go through the same drawing code.

// The kinds of box, for the color.
Box_Class :: enum u8 {
	Group,
	Package,
	External,
	Type,
	Interface,
	Function,
	Method,
}

@(rodata)
BASE_COLORS := [Box_Class]rl.Color {
	.Group     = {58, 70, 92, 255},
	.Package   = {52, 140, 108, 255},
	.External  = {140, 120, 88, 255},
	.Type      = {120, 104, 190, 255},
	.Interface = {170, 104, 176, 255},
	.Function  = {86, 150, 196, 255},
	.Method    = {196, 140, 96, 255},
}

@(rodata)
CLASS_NAMES := [Box_Class]string {
	.Group     = "group",
	.Package   = "package",
	.External  = "external package",
	.Type      = "type",
	.Interface = "interface",
	.Function  = "function",
	.Method    = "method",
}

// The three highlight colors: the selection, what it imports, and what imports it.
COLOR_SELECTION :: rl.Color{255, 64, 220, 255}
COLOR_OUT :: rl.Color{255, 160, 0, 255}
COLOR_IN :: rl.Color{0, 220, 255, 255}
// What a box that is neither selected nor highlighted turns into while there is a selection.
DIM_AMOUNT :: f32(0.62)
// How much of the highlight color the declarations and methods inside a highlighted box take.
TINT_AMOUNT :: f32(0.6)
COLOR_EDGE :: rl.Color{175, 185, 205, 70}
COLOR_EDGE_DIM :: rl.Color{175, 185, 205, 28}
COLOR_HOVER :: rl.Color{255, 255, 255, 255}
// How far the lines of the import edges lie above the highest box they start at, in units.
EDGE_LIFT :: f32(0.05)
// How far the outline of the hovered box lies outside the box, in units.
HOVER_MARGIN :: f32(0.4)

// A click is a press and a release that moved the pointer by at most this many pixels.
CLICK_SLOP :: f32(4)
// The default font is 10 pixels high.
NAME_FONT_SIZE :: 10
LABEL_PAD :: 6 // Pixels of room around a label inside its box
MAX_LABELS :: 400

Edge_Mode :: enum {
	Module, // Between module packages
	All, // Also to external packages
	Selection, // Only the selection's own edges
}

// What a box is to the selection.
Role :: enum u8 {
	None,
	Home, // The package of a selected declaration
	Selected,
	Out, // Imported by the selection
	In, // Importing the selection
}

Selection_Kind :: enum {
	None,
	Node,
	Group,
}

Selection :: struct {
	kind:  Selection_Kind,
	index: i32,
}

// A box in raylib coordinates. The groups come first, in the order of the graph's groups, and
// then the nodes, so a box's index is the group's index or len(groups) + the node's index.
Draw_Box :: struct {
	min, max:     [3]f32,
	center, size: [3]f32,
	index:        i32, // The group or node
	is_group:     bool,
	class:        Box_Class,
	has_children: bool,
	depth:        i32, // Containment depth
}

// An import edge between two packages (node indices).
Edge :: struct {
	src, dst: i32,
}

// The boxes of one layout, and where its import edges start and end.
Layout_Draw :: struct {
	layout: model.Layout,
	boxes:  []Draw_Box,
	anchor: []rl.Vector3, // Per node (packages): the point that edges attach to
	// Flat: the top of the whole layout, so that no box hides a line. Else 0.
	extent: model.Box,
}

Graph_View :: struct {
	graph:         ^model.Graph,
	draws:         [model.Z_Meaning]Layout_Draw,
	edges:         []Edge, // Every imports edge, in the order of the graph's adjacency
	package_of:    []i32, // Per node: its package (a package's own index)
	largest:       i32, // The package with the most children, or -1
	meaning:       model.Z_Meaning, // The meaning of the 3d view: Import_Layer or Containment_Depth
	edge_mode:     Edge_Mode,
	applied_mode:  Edge_Mode, // The edge mode that the roles were made for
	selection:     Selection,
	home:          i32, // The package whose edges are shown, or -1
	role:          []Role, // Per box
	strong:        []bool, // Per box: the root of a highlighted subtree, drawn in the full color
	fill:          []rl.Color, // Per box, for the current selection
	line:          []rl.Color,
	labels:        []cstring, // Per box
	label_width:   []f32, // Per box, in pixels; set by view_measure_labels
	hovered:       i32, // A box, or -1
	pressing:      bool, // The left button went down in the view
	press_pos:     [2]f32,
	fit_preset:    Camera_Preset, // What the camera was last fitted for
	fit_meaning:   model.Z_Meaning,
	placed:        [dynamic]Label_Rect, // The rectangles of the labels drawn in this frame
	candidates:    [dynamic]Label_Candidate,
	module_prefix: string, // "go:" + module + "/", for the slug of a node
}

Label_Rect :: struct {
	x0, y0, x1, y1: f32,
}

Label_Candidate :: struct {
	box:    i32,
	key:    f32, // Smaller first
	x, y:   f32, // Where the text starts
	inside: bool, // The box holds the name
	strong: bool,
}

// The meaning whose layout the view shows for a preset.
view_meaning :: proc(v: ^Graph_View, preset: Camera_Preset) -> model.Z_Meaning {
	return .Flat if preset == .Top_Down else v.meaning
}

// "2d", "3d-layer", or "3d-containment".
view_name :: proc(preset: Camera_Preset, meaning: model.Z_Meaning) -> string {
	if preset == .Top_Down {
		return "2d"
	}
	return "3d-containment" if meaning == .Containment_Depth else "3d-layer"
}

// The flag and file-name word of a 3d meaning.
meaning_name :: proc(meaning: model.Z_Meaning) -> string {
	switch meaning {
	case .Flat:
		return "flat"
	case .Import_Layer:
		return "layer"
	case .Containment_Depth:
		return "containment"
	}
	return ""
}

box_of_node :: proc(v: ^Graph_View, node: i32) -> i32 {
	return i32(len(v.graph.groups)) + node
}

// The raylib position of a model position.
to_raylib :: proc(x, y, z: f32) -> [3]f32 {
	return {x, z, y}
}

// The package with the most children (the first in ID order among equals), or -1 without one.
largest_package :: proc(graph: ^model.Graph) -> i32 {
	largest := i32(-1)
	for entry, i in graph.nodes {
		if entry.kind == .Package &&
		   (largest < 0 || len(graph.children[i]) > len(graph.children[largest])) {
			largest = i32(i)
		}
	}
	return largest
}

// Build the view of a graph from its layouts, which it takes over. Free it with view_destroy.
view_make :: proc(graph: ^model.Graph, layouts: [model.Z_Meaning]model.Layout) -> ^Graph_View {
	v := new(Graph_View)
	v.graph = graph
	v.meaning = .Import_Layer
	v.home = -1
	v.hovered = -1
	v.largest = -1
	v.fit_preset = .Top_Down
	v.fit_meaning = .Import_Layer
	v.selection = {.None, -1}

	groups := len(graph.groups)
	nodes := len(graph.nodes)
	total := groups + nodes

	v.package_of = make([]i32, nodes)
	for i in 0 ..< nodes {
		package_node := i32(i)
		for graph.nodes[package_node].parent >= 0 {
			package_node = graph.nodes[package_node].parent
		}
		v.package_of[i] = package_node
	}
	v.largest = largest_package(graph)
	if len(graph.module) > 0 {
		v.module_prefix = fmt.aprintf("go:%s/", graph.module)
	}

	edges := make([dynamic]Edge, 0, graph.imports_edges)
	for outs, src in graph.imports_out {
		for dst in outs {
			append(&edges, Edge{i32(src), dst})
		}
	}
	v.edges = edges[:]

	for meaning in model.Z_Meaning {
		v.draws[meaning] = layout_draw_make(graph, layouts[meaning])
	}

	v.role = make([]Role, total)
	v.strong = make([]bool, total)
	v.fill = make([]rl.Color, total)
	v.line = make([]rl.Color, total)
	v.labels = make([]cstring, total)
	v.label_width = make([]f32, total)
	for gi in 0 ..< groups {
		v.labels[gi] = group_label(graph, i32(gi))
	}
	for i in 0 ..< nodes {
		v.labels[groups + i] = strings.clone_to_cstring(graph.nodes[i].name)
	}
	v.placed = make([dynamic]Label_Rect, 0, MAX_LABELS)
	v.candidates = make([dynamic]Label_Candidate, 0, 1024)
	view_apply_selection(v)
	return v
}

view_destroy :: proc(v: ^Graph_View) {
	for &draw in v.draws {
		delete(draw.boxes)
		delete(draw.anchor)
		model.destroy_layout(&draw.layout)
	}
	delete(v.edges)
	delete(v.package_of)
	delete(v.role)
	delete(v.strong)
	delete(v.fill)
	delete(v.line)
	for label in v.labels {
		delete(label)
	}
	delete(v.labels)
	delete(v.label_width)
	delete(v.placed)
	delete(v.candidates)
	delete(v.module_prefix)
	free(v)
}

// The label of a group: its path below its parent's path, or the module name for the module root.
group_label :: proc(graph: ^model.Graph, group: i32) -> cstring {
	entry := graph.groups[group]
	text := entry.path
	if entry.parent >= 0 {
		parent_path := graph.groups[entry.parent].path
		if parent_path != "." && strings.has_prefix(text, parent_path) {
			text = strings.trim_prefix(text[len(parent_path):], "/")
		}
	} else if text == "." && graph.module != "" {
		text = graph.module
	}
	return strings.clone_to_cstring(text)
}

box_class :: proc(graph: ^model.Graph, node: i32) -> Box_Class {
	entry := graph.nodes[node]
	switch entry.kind {
	case .Package:
		return .External if entry.external else .Package
	case .Type:
		return .Type
	case .Interface:
		return .Interface
	case .Function:
		return .Function
	case .Method:
		return .Method
	}
	return .Function
}

layout_draw_make :: proc(graph: ^model.Graph, layout: model.Layout) -> Layout_Draw {
	draw: Layout_Draw
	draw.layout = layout
	groups := len(graph.groups)
	draw.boxes = make([]Draw_Box, groups + len(graph.nodes))
	make_box :: proc(box: model.Box) -> Draw_Box {
		low := to_raylib(box.min.x, box.min.y, box.min.z)
		high := to_raylib(box.max.x, box.max.y, box.max.z)
		return {min = low, max = high, center = (low + high) * 0.5, size = high - low}
	}
	for gi in 0 ..< groups {
		entry := make_box(layout.groups[gi])
		entry.index = i32(gi)
		entry.is_group = true
		entry.class = .Group
		entry.has_children = len(graph.groups[gi].groups) + len(graph.groups[gi].packages) > 0
		entry.depth = layout.group_depth[gi]
		draw.boxes[gi] = entry
	}
	for i in 0 ..< len(graph.nodes) {
		entry := make_box(layout.nodes[i])
		entry.index = i32(i)
		entry.class = box_class(graph, i32(i))
		entry.has_children = len(graph.children[i]) > 0
		entry.depth = layout.node_depth[i]
		draw.boxes[groups + i] = entry
	}

	// An edge attaches to the center of the top of the highest box of its package, so that the
	// package's own declarations do not hide it. In the Flat layout all of them lie at the top
	// of the whole layout.
	top := layout.extent.max.z + EDGE_LIFT
	draw.anchor = make([]rl.Vector3, len(graph.nodes))
	for i in 0 ..< len(graph.nodes) {
		if graph.nodes[i].kind != .Package {
			continue
		}
		package_box := draw.boxes[groups + i]
		height := package_box.max.y
		for child in graph.children[i] {
			height = max(height, draw.boxes[groups + int(child)].max.y)
			for grandchild in graph.children[child] {
				height = max(height, draw.boxes[groups + int(grandchild)].max.y)
			}
		}
		if layout.meaning == .Flat {
			height = top
		} else {
			height += EDGE_LIFT
		}
		draw.anchor[i] = {package_box.center.x, height, package_box.center.z}
	}
	return draw
}

//
// Selection and highlighting
//

view_clear_selection :: proc(v: ^Graph_View) {
	v.selection = {.None, -1}
	view_apply_selection(v)
}

view_select_node :: proc(v: ^Graph_View, node: i32) {
	v.selection = {.Node, node}
	view_apply_selection(v)
}

view_select_group :: proc(v: ^Graph_View, group: i32) {
	v.selection = {.Group, group}
	view_apply_selection(v)
}

// Select the node or group that a box shows.
view_select_box :: proc(v: ^Graph_View, box: i32) {
	entry := v.draws[.Flat].boxes[box]
	if entry.is_group {
		view_select_group(v, entry.index)
	} else {
		view_select_node(v, entry.index)
	}
}

selection_box :: proc(v: ^Graph_View) -> i32 {
	switch v.selection.kind {
	case .None:
		return -1
	case .Node:
		return box_of_node(v, v.selection.index)
	case .Group:
		return v.selection.index
	}
	return -1
}

// Give the node, its children, and theirs a role. The root of the subtree is the strong one.
mark_node_subtree :: proc(v: ^Graph_View, node: i32, role: Role, strong: bool) {
	box := box_of_node(v, node)
	v.role[box] = role
	v.strong[box] = strong
	for child in v.graph.children[node] {
		mark_node_subtree(v, child, role, false)
	}
}

mark_group_subtree :: proc(v: ^Graph_View, group: i32, role: Role, strong: bool) {
	v.role[group] = role
	v.strong[group] = strong
	entry := v.graph.groups[group]
	for child in entry.groups {
		mark_group_subtree(v, child, role, false)
	}
	for package_node in entry.packages {
		mark_node_subtree(v, package_node, role, false)
	}
}

// Whether a package that the selection imports is highlighted (and framed). The edge mode
// "module" draws only edges between module packages, so it leaves the external ones out.
neighbour_shown :: proc(v: ^Graph_View, node: i32) -> bool {
	return !(v.edge_mode == .Module && v.graph.nodes[node].external)
}

// Recompute the roles, the colors, and the package whose edges are shown, for the selection.
view_apply_selection :: proc(v: ^Graph_View) {
	graph := v.graph
	groups := len(graph.groups)
	for i in 0 ..< len(v.role) {
		v.role[i] = .None
		v.strong[i] = false
	}
	v.home = -1
	v.applied_mode = v.edge_mode
	switch v.selection.kind {
	case .None:
	case .Node:
		node := v.selection.index
		package_node := v.package_of[node]
		v.home = package_node
		mark_node_subtree(v, package_node, .Home, false)
		mark_node_subtree(v, node, .Selected, true)
		for target in graph.imports_out[package_node] {
			if neighbour_shown(v, target) {
				mark_node_subtree(v, target, .Out, true)
			}
		}
		for source in graph.imports_in[package_node] {
			mark_node_subtree(v, source, .In, true)
		}
	case .Group:
		mark_group_subtree(v, v.selection.index, .Selected, true)
	}

	has_selection := v.selection.kind != .None
	for i in 0 ..< len(v.fill) {
		base: rl.Color
		if i < groups {
			base = BASE_COLORS[.Group]
		} else {
			base = BASE_COLORS[box_class(graph, i32(i - groups))]
		}
		color := base
		if has_selection {
			color = role_color(base, v.role[i], v.strong[i])
		}
		v.fill[i] = color
		switch {
		case v.strong[i] && v.role[i] == .Selected:
			v.line[i] = rl.WHITE
		case:
			v.line[i] = mix(color, rl.BLACK, 0.55)
		}
	}
}

role_color :: proc(base: rl.Color, role: Role, strong: bool) -> rl.Color {
	highlight: rl.Color
	switch role {
	case .None:
		return mix(base, BACKGROUND_COLOR, DIM_AMOUNT)
	case .Home:
		return base
	case .Selected:
		highlight = COLOR_SELECTION
	case .Out:
		highlight = COLOR_OUT
	case .In:
		highlight = COLOR_IN
	}
	return highlight if strong else mix(base, highlight, TINT_AMOUNT)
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

//
// Drawing
//

// Draw the boxes, their outlines, and the import edges. Call it between BeginMode3D and
// EndMode3D. It draws in passes (all the solid boxes, then all the outlines, then the edges),
// because rlgl ends a draw call at every change of the primitive.
view_draw :: proc(v: ^Graph_View, preset: Camera_Preset) {
	if v.edge_mode != v.applied_mode {
		view_apply_selection(v)
	}
	draw := &v.draws[view_meaning(v, preset)]
	for entry, i in draw.boxes {
		rl.DrawCubeV(entry.center, entry.size, v.fill[i])
	}
	for entry, i in draw.boxes {
		rl.DrawCubeWiresV(entry.center, entry.size, v.line[i])
	}
	view_draw_edges(v, draw)
	if v.hovered >= 0 {
		entry := draw.boxes[v.hovered]
		rl.DrawCubeWiresV(entry.center, entry.size + HOVER_MARGIN, COLOR_HOVER)
	}
}

view_draw_edges :: proc(v: ^Graph_View, draw: ^Layout_Draw) {
	graph := v.graph
	has_selection := v.home >= 0
	switch v.edge_mode {
	case .Module, .All:
		colour := COLOR_EDGE_DIM if has_selection else COLOR_EDGE
		for edge in v.edges {
			if has_selection && (edge.src == v.home || edge.dst == v.home) {
				continue
			}
			if v.edge_mode == .Module && graph.nodes[edge.dst].external {
				continue
			}
			rl.DrawLine3D(draw.anchor[edge.src], draw.anchor[edge.dst], colour)
		}
	case .Selection:
	}
	if !has_selection {
		return
	}
	for target in graph.imports_out[v.home] {
		if v.edge_mode == .Module && graph.nodes[target].external {
			continue
		}
		rl.DrawLine3D(draw.anchor[v.home], draw.anchor[target], COLOR_OUT)
	}
	for source in graph.imports_in[v.home] {
		rl.DrawLine3D(draw.anchor[source], draw.anchor[v.home], COLOR_IN)
	}
}

//
// Projection, hovering, and picking
//

// The camera as the screen sees it, for the labels and for turning a pixel into a ray.
Projector :: struct {
	eye, right, up, forward: [3]f32,
	ortho:                   bool,
	half_height:             f32, // Ortho: half the visible height in units. Else tan(fovy / 2)
	aspect:                  f32,
	size:                    [2]f32, // Window size in pixels
}

projector_make :: proc(camera: rl.Camera3D, size: [2]f32) -> Projector {
	p: Projector
	p.eye = camera.position
	p.forward = normalize3(camera.target - camera.position)
	p.right = normalize3(cross3(p.forward, camera.up))
	p.up = cross3(p.right, p.forward)
	p.ortho = camera.projection == .ORTHOGRAPHIC
	if p.ortho {
		p.half_height = 0.5 * camera.fovy
	} else {
		p.half_height = math.tan(0.5 * camera.fovy * math.RAD_PER_DEG)
	}
	p.aspect = size.x / max(size.y, 1)
	p.size = size
	return p
}

dot3 :: proc(a, b: [3]f32) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

cross3 :: proc(a, b: [3]f32) -> [3]f32 {
	return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

normalize3 :: proc(a: [3]f32) -> [3]f32 {
	length := math.sqrt(dot3(a, a))
	if length == 0 {
		return a
	}
	return a / length
}

// The pixel of a point, its depth along the view direction, and whether it lies in front.
project :: proc(p: ^Projector, point: [3]f32) -> (screen: [2]f32, depth: f32, ok: bool) {
	offset := point - p.eye
	depth = dot3(offset, p.forward)
	x, y := dot3(offset, p.right), dot3(offset, p.up)
	if p.ortho {
		x /= p.half_height * p.aspect
		y /= p.half_height
	} else {
		if depth <= 0.001 {
			return {}, depth, false
		}
		x /= depth * p.half_height * p.aspect
		y /= depth * p.half_height
	}
	return {(x + 1) * 0.5 * p.size.x, (1 - y) * 0.5 * p.size.y}, depth, true
}

// The ray through a pixel.
screen_ray :: proc(p: ^Projector, pixel: [2]f32) -> (origin, direction: [3]f32) {
	x := pixel.x / p.size.x * 2 - 1
	y := 1 - pixel.y / p.size.y * 2
	if p.ortho {
		origin = p.eye + p.right * (x * p.half_height * p.aspect) + p.up * (y * p.half_height)
		return origin, p.forward
	}
	direction = normalize3(
		p.forward + p.right * (x * p.half_height * p.aspect) + p.up * (y * p.half_height),
	)
	return p.eye, direction
}

// The distance along the ray at which it enters the box (the slab method), if it does.
ray_box :: proc(origin, direction, low, high: [3]f32) -> (distance: f32, hit: bool) {
	t_near, t_far := f32(-math.F32_MAX), f32(math.F32_MAX)
	for axis in 0 ..< 3 {
		if abs(direction[axis]) < 1e-9 {
			if origin[axis] < low[axis] || origin[axis] > high[axis] {
				return 0, false
			}
			continue
		}
		inverse := 1 / direction[axis]
		t0 := (low[axis] - origin[axis]) * inverse
		t1 := (high[axis] - origin[axis]) * inverse
		if t0 > t1 {
			t0, t1 = t1, t0
		}
		t_near = max(t_near, t0)
		t_far = min(t_far, t1)
		if t_near > t_far {
			return 0, false
		}
	}
	if t_far < 0 {
		return 0, false
	}
	return max(t_near, 0), true
}

// The nearest box under a pixel, or -1. At equal distance the deeper box wins.
view_pick :: proc(v: ^Graph_View, preset: Camera_Preset, p: ^Projector, pixel: [2]f32) -> i32 {
	draw := &v.draws[view_meaning(v, preset)]
	origin, direction := screen_ray(p, pixel)
	best := i32(-1)
	best_distance := f32(math.F32_MAX)
	best_depth := i32(-1)
	for entry, i in draw.boxes {
		distance, hit := ray_box(origin, direction, entry.min, entry.max)
		if !hit {
			continue
		}
		tolerance := 1e-4 * max(best_distance, 1) if best >= 0 else 0
		if distance < best_distance - tolerance ||
		   (abs(distance - best_distance) <= tolerance && entry.depth > best_depth) {
			best = i32(i)
			best_distance = distance
			best_depth = entry.depth
		}
	}
	return best
}

// Hovering and clicking in the view. input is what the camera got, so a press over the panel
// is not in it. Call it once per frame with the camera that the frame draws.
view_pointer :: proc(
	v: ^Graph_View,
	input: Input_Frame,
	preset: Camera_Preset,
	camera: rl.Camera3D,
) {
	v.hovered = -1
	size := [2]f32{f32(input.window_size.x), f32(input.window_size.y)}
	pointer := input.mouse_pos
	pointer_valid := pointer.x > -1e20 && input.buttons_down == {}
	projector := projector_make(camera, size)

	if .Left in input.buttons_pressed {
		v.pressing = true
		v.press_pos = pointer
	}
	if .Left in input.buttons_released && v.pressing {
		v.pressing = false
		moved := pointer - v.press_pos
		if math.sqrt(moved.x * moved.x + moved.y * moved.y) <= CLICK_SLOP {
			if box := view_pick(v, preset, &projector, pointer); box >= 0 {
				view_select_box(v, box)
			} else {
				view_clear_selection(v)
			}
		}
	}
	if pointer_valid {
		v.hovered = view_pick(v, preset, &projector, pointer)
	}
}

//
// Framing the camera
//

scene_viewport :: proc(window: [2]f32) -> [2]f32 {
	return {max(window.x - PANEL_WIDTH, 1), max(window.y, 1)}
}

// The effective layout of a camera.
view_draw_of :: proc(v: ^Graph_View, preset: Camera_Preset) -> ^Layout_Draw {
	return &v.draws[view_meaning(v, preset)]
}

// Record what the camera is fitted for, so that a change of preset or meaning refits it.
view_note_fit :: proc(v: ^Graph_View, camera: Camera_State) {
	v.fit_preset = camera.preset
	v.fit_meaning = v.meaning
}

// Fit the camera to a set of boxes: the target moves to the middle of what the boxes cover on
// the screen, and the preset is zoomed so that all of it is visible in the viewport. Yaw and
// pitch stay as they are. In the 2d preset the boxes are seen from above; in the 3d preset the
// distance is the smallest at which every corner of every box lies inside the viewport, so a
// layout that is tall in only a few places does not shrink the whole picture. pad is extra room
// around the boxes in units.
fit_camera_to_boxes :: proc(state: ^Camera_State, boxes: []Draw_Box, viewport: [2]f32, pad: f32) {
	if len(boxes) == 0 {
		return
	}
	aspect := viewport.x / max(viewport.y, 1)
	low, high := boxes[0].min, boxes[0].max
	for entry in boxes {
		low = {min(low.x, entry.min.x), min(low.y, entry.min.y), min(low.z, entry.min.z)}
		high = {max(high.x, entry.max.x), max(high.y, entry.max.y), max(high.z, entry.max.z)}
	}
	extent := high - low
	middle := (low + high) * 0.5
	state.ortho_height = clamp(
		(max(extent.z, extent.x / aspect) + 2 * pad) * FIT_MARGIN,
		ORTHO_HEIGHT_MIN,
		ORTHO_HEIGHT_MAX,
	)

	// The 3d preset: the basis of the camera, from its yaw and pitch.
	sin_yaw, cos_yaw := math.sin(state.yaw), math.cos(state.yaw)
	sin_pitch, cos_pitch := math.sin(state.pitch), math.cos(state.pitch)
	forward := [3]f32{-cos_pitch * sin_yaw, -sin_pitch, -cos_pitch * cos_yaw}
	right := [3]f32{cos_yaw, 0, -sin_yaw}
	up := cross3(right, forward)

	// The range that the corners cover across the view, to put the target in the middle of it.
	across_low, across_high := f32(math.F32_MAX), f32(-math.F32_MAX)
	up_low, up_high := f32(math.F32_MAX), f32(-math.F32_MAX)
	for entry in boxes {
		for corner in 0 ..< 8 {
			point := [3]f32 {
				entry.min.x if corner & 1 == 0 else entry.max.x,
				entry.min.y if corner & 2 == 0 else entry.max.y,
				entry.min.z if corner & 4 == 0 else entry.max.z,
			}
			across_low = min(across_low, dot3(point, right))
			across_high = max(across_high, dot3(point, right))
			up_low = min(up_low, dot3(point, up))
			up_high = max(up_high, dot3(point, up))
		}
	}
	target :=
		middle +
		right * (0.5 * (across_low + across_high) - dot3(middle, right)) +
		up * (0.5 * (up_low + up_high) - dot3(middle, up))

	tan_vertical := math.tan(0.5 * f32(CAMERA_FOVY_RADIANS))
	tan_horizontal := tan_vertical * aspect
	needed := f32(0)
	for entry in boxes {
		for corner in 0 ..< 8 {
			point := [3]f32 {
				entry.min.x if corner & 1 == 0 else entry.max.x,
				entry.min.y if corner & 2 == 0 else entry.max.y,
				entry.min.z if corner & 4 == 0 else entry.max.z,
			}
			offset := point - target
			across := (abs(dot3(offset, right)) + pad) * FIT_MARGIN / tan_horizontal
			vertical := (abs(dot3(offset, up)) + pad) * FIT_MARGIN / tan_vertical
			needed = max(needed, max(across, vertical) - dot3(offset, forward))
		}
	}
	// The eye stays outside the sphere around the boxes.
	needed = max(needed, 0.5 * math.sqrt(dot3(extent, extent)) * FIT_MARGIN)
	state.distance = clamp(needed, DISTANCE_MIN, DISTANCE_MAX)
	if state.preset == .Top_Down {
		state.target = middle
	} else {
		state.target = target
	}
}

// Fit the camera to the whole layout.
view_fit_overview :: proc(v: ^Graph_View, camera: ^Camera_State, window: [2]f32) {
	draw := view_draw_of(v, camera.preset)
	fit_camera_to_boxes(camera, draw.boxes, scene_viewport(window), 0)
	view_note_fit(v, camera^)
}

// Fit the camera to the selection: a package with the packages it imports and that import it,
// a declaration or method alone, a group alone. Without a selection, to the whole layout.
view_frame_selection :: proc(
	v: ^Graph_View,
	camera: ^Camera_State,
	window: [2]f32,
	with_neighbours: bool,
) {
	if v.selection.kind == .None {
		view_fit_overview(v, camera, window)
		return
	}
	draw := view_draw_of(v, camera.preset)
	boxes := make([dynamic]Draw_Box, 0, 32, context.temp_allocator)
	append(&boxes, draw.boxes[selection_box(v)])
	if v.selection.kind == .Node {
		// What stands on the selection (its declarations, their methods) belongs to the picture:
		// in the 3d views it rises above the box.
		for child in v.graph.children[v.selection.index] {
			append(&boxes, draw.boxes[box_of_node(v, child)])
			for grandchild in v.graph.children[child] {
				append(&boxes, draw.boxes[box_of_node(v, grandchild)])
			}
		}
	}
	if with_neighbours && v.selection.kind == .Node && v.home == v.selection.index {
		for target in v.graph.imports_out[v.home] {
			if neighbour_shown(v, target) {
				append(&boxes, draw.boxes[box_of_node(v, target)])
			}
		}
		for source in v.graph.imports_in[v.home] {
			append(&boxes, draw.boxes[box_of_node(v, source)])
		}
	}
	// A box a few units wide must not zoom in until it fills the screen with one outline.
	extent := boxes[0].size
	pad := max(0.05 * max(extent.x, extent.z), 1.5)
	fit_camera_to_boxes(camera, boxes[:], scene_viewport(window), pad)
	view_note_fit(v, camera^)
}

// Frame the selection (with its neighbours), or the whole layout when nothing is selected.
view_refit :: proc(v: ^Graph_View, camera: ^Camera_State, window: [2]f32) {
	view_frame_selection(v, camera, window, true)
}

//
// Labels
//

// Measure the labels with the default font. Call it once the window exists.
view_measure_labels :: proc(v: ^Graph_View) {
	for label, i in v.labels {
		v.label_width[i] = f32(rl.MeasureText(label, NAME_FONT_SIZE))
	}
}

rect_overlaps :: proc(a, b: Label_Rect) -> bool {
	return a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1
}

// Draw the names of the boxes that are large enough on the screen to hold them, and always those
// of the selection and of the highlighted packages. Call it after EndMode3D with the camera that
// drew the boxes. A label that would overlap one drawn before it is left out (a highlighted one
// is moved up or down instead); the selection and the highlighted packages come first, then the
// packages, the groups, the declarations, and the methods, each larger box first.
//
// A box holds its name when its top face is large enough on the screen. Seen from above that is
// its width and height. Seen at an angle the top face is a parallelogram, and it holds the name
// when its area is that of a square wide enough, and its shorter side is as high as the text. A
// box with children shows its name at the top of its face (the header band of the layout), a box
// without at its middle.
view_draw_labels :: proc(
	v: ^Graph_View,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	window: [2]f32,
) {
	draw := view_draw_of(v, preset)
	projector := projector_make(camera, window)
	clear(&v.candidates)
	clear(&v.placed)
	line_height := f32(NAME_FONT_SIZE + 2)
	for entry, i in draw.boxes {
		strong := v.strong[i]
		top := [3]f32{entry.center.x, entry.max.y, entry.center.z}
		centre, depth, in_front := project(&projector, top)
		if !in_front {
			continue
		}
		scale := window.y / (2 * projector.half_height)
		if !projector.ortho {
			scale /= depth
		}
		if !strong && max(entry.size.x, entry.size.z) * scale * 1.5 < NAME_FONT_SIZE + LABEL_PAD {
			continue
		}
		if centre.x < -200 ||
		   centre.y < -200 ||
		   centre.x > window.x + 200 ||
		   centre.y > window.y + 200 {
			continue
		}
		// The corners of the top face: p[0] is (min x, min z), p[1] (max x, min z), p[2] (min x,
		// max z), p[3] (max x, max z).
		corners: [4][2]f32
		aabb := Label_Rect{math.F32_MAX, math.F32_MAX, -math.F32_MAX, -math.F32_MAX}
		visible := true
		for corner in 0 ..< 4 {
			point := [3]f32 {
				entry.min.x if corner & 1 == 0 else entry.max.x,
				entry.max.y,
				entry.min.z if corner & 2 == 0 else entry.max.z,
			}
			screen, _, ok := project(&projector, point)
			if !ok {
				visible = false
				break
			}
			corners[corner] = screen
			aabb.x0 = min(aabb.x0, screen.x)
			aabb.y0 = min(aabb.y0, screen.y)
			aabb.x1 = max(aabb.x1, screen.x)
			aabb.y1 = max(aabb.y1, screen.y)
		}
		if !visible {
			continue
		}
		text_width := v.label_width[i]
		fits: bool
		size: f32 // For the order: the more of the screen a box covers, the sooner it is labelled
		x, y: f32 // Where the text starts
		if projector.ortho {
			width, height := aabb.x1 - aabb.x0, aabb.y1 - aabb.y0
			size = width * height
			fits = width >= text_width + LABEL_PAD && height >= line_height
			if entry.has_children {
				x, y = aabb.x0 + 3, aabb.y0 + 1
			} else {
				x, y =
					0.5 * (aabb.x0 + aabb.x1) -
					0.5 * text_width,
					0.5 * (aabb.y0 + aabb.y1) -
					0.5 * NAME_FONT_SIZE
			}
		} else {
			along := corners[1] - corners[0]
			across := corners[2] - corners[0]
			size = abs(along.x * across.y - along.y * across.x)
			thin := min(
				math.sqrt(along.x * along.x + along.y * along.y),
				math.sqrt(across.x * across.x + across.y * across.y),
			)
			fits = math.sqrt(size) >= text_width + LABEL_PAD && thin >= line_height
			if entry.has_children {
				edge := 0.5 * (corners[0] + corners[1])
				x, y = edge.x - 0.5 * text_width, edge.y + 1
			} else {
				middle := 0.25 * (corners[0] + corners[1] + corners[2] + corners[3])
				x, y = middle.x - 0.5 * text_width, middle.y - 0.5 * NAME_FONT_SIZE
			}
		}
		if !fits {
			if !strong {
				continue
			}
			// A highlighted box that is too small for its name: the name above it.
			x, y = 0.5 * (aabb.x0 + aabb.x1) - 0.5 * text_width, aabb.y0 - NAME_FONT_SIZE - 3
		}
		tier: f32
		switch entry.class {
		case .Package, .External:
			tier = 1
		case .Group:
			tier = 2
		case .Type, .Interface, .Function:
			tier = 3
		case .Method:
			tier = 4
		}
		if strong {
			tier = 0
		}
		append(&v.candidates, Label_Candidate{i32(i), tier * 1e9 - size, x, y, fits, strong})
	}
	slice.sort_by(v.candidates[:], proc(a, b: Label_Candidate) -> bool {
		if a.key != b.key {
			return a.key < b.key
		}
		return a.box < b.box
	})

	for candidate in v.candidates {
		if len(v.placed) >= MAX_LABELS {
			break
		}
		entry := draw.boxes[candidate.box]
		text_width := v.label_width[candidate.box]
		attempts := 1
		if candidate.strong {
			attempts = 7
		}
		for attempt in 0 ..< attempts {
			// The offsets: 0, then one line up and down, then two, then three.
			step := f32((attempt + 1) / 2) * line_height
			shift := -step if attempt % 2 == 1 else step
			x, y := candidate.x, candidate.y + shift
			rect := Label_Rect{x - 1, y - 1, x + text_width + 1, y + NAME_FONT_SIZE + 1}
			clash := false
			for other in v.placed {
				if rect_overlaps(rect, other) {
					clash = true
					break
				}
			}
			if clash {
				continue
			}
			append(&v.placed, rect)
			if candidate.strong || !candidate.inside {
				rl.DrawRectangle(
					i32(rect.x0),
					i32(rect.y0),
					i32(rect.x1 - rect.x0),
					i32(rect.y1 - rect.y0),
					rl.Fade(rl.BLACK, 0.65),
				)
			}
			text_colour := rl.RAYWHITE
			if entry.class == .Group {
				text_colour = {200, 215, 240, 255}
			}
			if v.selection.kind != .None && v.role[candidate.box] == .None {
				// Names of what is not highlighted recede with their boxes.
				text_colour = mix(text_colour, BACKGROUND_COLOR, 0.55)
			}
			label := v.labels[candidate.box]
			rl.DrawText(label, i32(x) + 1, i32(y) + 1, NAME_FONT_SIZE, rl.BLACK)
			rl.DrawText(label, i32(x), i32(y), NAME_FONT_SIZE, text_colour)
			break
		}
	}
}

//
// What the panel shows about a box or the selection
//

// The ID of a node, or the path of a group.
box_id :: proc(v: ^Graph_View, box: i32) -> string {
	entry := v.draws[.Flat].boxes[box]
	if entry.is_group {
		return v.graph.groups[entry.index].path
	}
	return v.graph.nodes[entry.index].id
}

box_name :: proc(v: ^Graph_View, box: i32) -> string {
	entry := v.draws[.Flat].boxes[box]
	if entry.is_group {
		return string(v.labels[box])
	}
	return v.graph.nodes[entry.index].name
}

// Where a box comes from: a package's directory, a declaration's file and line, else "".
box_where :: proc(v: ^Graph_View, box: i32) -> string {
	entry := v.draws[.Flat].boxes[box]
	if entry.is_group {
		return ""
	}
	node := v.graph.nodes[entry.index]
	switch {
	case node.kind == .Package && node.external:
		return "external"
	case node.kind == .Package:
		return node.dir
	case node.file != "":
		return fmt.tprintf("%s:%d", node.file, node.line)
	}
	return ""
}

// The ID of a node without "go:" and the module path (module_prefix is "go:<module>/"), with "/"
// and "#" replaced by "-": the word of a node in a file name.
id_slug :: proc(id, module_prefix: string, allocator := context.allocator) -> string {
	short := id
	if module_prefix != "" {
		short = strings.trim_prefix(short, module_prefix)
	}
	short = strings.trim_prefix(short, "go:")
	replaced, _ := strings.replace_all(short, "/", "-", context.temp_allocator)
	slug, _ := strings.replace_all(replaced, "#", "-", allocator)
	return slug
}
