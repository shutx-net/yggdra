package renderer

import "../graph"
import "../layout"
import "../view"
import "core:math"
import rl "vendor:raylib"

// The geometry of the lines of a frame that is not a plain line between two anchors: the dashes of
// an interface call, the shift that keeps it off a concrete line of the same pair, the cross of an
// unresolved call, and where the lines start and end. Nothing here needs a window.

// A piece of a line, in raylib's coordinates.
Segment :: struct {
	from, to: [3]f32,
}

// The pattern of a dashed line, in model units: a dash and the gap after it. At the overview of a
// layout a unit is about a pixel, so a dash is about as long as a word is wide.
DASH_LENGTH :: f32(12)
DASH_GAP :: f32(8)
// A dashed line has at least this many dashes, so that even a short one reads as dashed, and at
// most this many, so that a long one costs a bounded number of draw calls.
DASH_MIN :: 3
MAX_DASHES :: 64

// How far a line of an interface call is moved to the side, so that it never lies on a line of the
// concrete calls between the same two boxes.
SHIFT_AMOUNT :: f32(7)

// The cross of an unresolved call: its half size is this share of the smaller side of the box's face,
// kept between a least and a most, so that it is small on a large box and shows on a small one.
MARKER_SHARE :: f32(0.3)
MARKER_MIN :: f32(1.5)
MARKER_MAX :: f32(12)
// A cross is drawn as three parallel strokes this far apart, because a line is a pixel wide.
MARKER_STROKE :: f32(0.8)

// The dashes of the line from a to b: at least DASH_MIN and at most MAX_DASHES of them, all as long
// as the first and with the gaps between them in the proportion of DASH_GAP to DASH_LENGTH, the
// first starting at a and the last ending at b. A line of no length has none.
dash_segments :: proc(a, b: [3]f32, allocator := context.allocator) -> []Segment {
	offset := b - a
	length := math.sqrt(offset.x * offset.x + offset.y * offset.y + offset.z * offset.z)
	if !(length > 0) || math.is_inf(length) {
		return nil
	}
	// As many dashes as the pattern fits, within the bounds; then n dashes and n - 1 gaps, in the
	// proportion of the pattern, fill the line exactly.
	fit := min((length + DASH_GAP) / (DASH_LENGTH + DASH_GAP), f32(MAX_DASHES))
	n := max(int(fit), DASH_MIN)
	dash := length / (f32(n) + f32(n - 1) * DASH_GAP / DASH_LENGTH)
	period := dash * (1 + DASH_GAP / DASH_LENGTH)
	direction := offset / length
	segments := make([]Segment, n, allocator)
	for i in 0 ..< n {
		start := f32(i) * period
		segments[i] = {a + direction * start, a + direction * (start + dash)}
	}
	// The last dash ends exactly where the line does, whatever the rounding.
	segments[n - 1].to = b
	return segments
}

// The line from a to b moved sideways by `amount` units in the ground plane (raylib's X and Z), to
// the right of the way from a to b as seen from above, which a negative amount turns to the left.
// The heights are kept. A line that goes straight up or down has no side seen from above and is
// moved along X.
shifted_line :: proc(a, b: [3]f32, amount: f32) -> (from, to: [3]f32) {
	dx, dz := b.x - a.x, b.z - a.z
	length := math.sqrt(dx * dx + dz * dz)
	// Seen from above, +X is to the right and +Z is down the screen, so (-dz, dx) is the right-hand
	// side of someone who walks from a to b.
	side := [3]f32{1, 0, 0}
	if length > 1e-6 {
		side = {-dz / length, 0, dx / length}
	}
	offset := side * amount
	return a + offset, b + offset
}

// The two segments of a cross lying flat in the plane of `anchor`, a diagonal each, meeting at the
// anchor, with `half` as the half of the side of the square that they span.
marker_lines :: proc(anchor: [3]f32, half: f32) -> [2]Segment {
	return {
		{anchor + {-half, 0, -half}, anchor + {half, 0, half}},
		{anchor + {-half, 0, half}, anchor + {half, 0, -half}},
	}
}

// The half size of the cross on a box.
marker_half :: proc(box: Draw_Box) -> f32 {
	return clamp(MARKER_SHARE * min(box.size.x, box.size.z), MARKER_MIN, MARKER_MAX)
}

// Where the cross of a box is drawn, at the height `height`: the middle of its top would be under the
// name of the box, so it lies in the corner at the greatest x and z, inset by one and a half times
// the cross's half size, which a box that is too small for it shortens to the middle.
marker_point :: proc(box: Draw_Box, height: f32) -> [3]f32 {
	inset := min(1.5 * marker_half(box), 0.5 * min(box.size.x, box.size.z))
	return {box.max.x - inset, height, box.max.z - inset}
}

// A cross: the unresolved calls of a box that is shown.
Marker :: struct {
	aggregate:   i32, // the aggregate, in view.State.aggregates
	box:         i32, // the box that the cross is drawn on
	highlighted: bool,
}

// The crosses of a frame: one for each unresolved aggregate that the view draws, in the order of the
// aggregates.
collect_markers :: proc(r: ^Renderer, s: ^view.State, allocator := context.allocator) -> []Marker {
	markers := make([dynamic]Marker, 0, 4, allocator)
	for a, i in s.aggregates {
		if !s.aggregate_drawn[i] ||
		   a.target >= 0 ||
		   a.source < 0 ||
		   int(a.source) >= len(r.boxes[.Flat]) {
			continue
		}
		append(
			&markers,
			Marker{aggregate = i32(i), box = a.source, highlighted = s.aggregate_highlighted[i]},
		)
	}
	return markers[:]
}

// Where the lines of each box that is shown start and end, in raylib's coordinates: over the
// middle of the box, a little above its top, so that a line is not hidden by the box that it leaves
// or enters. In the flat view every anchor is above every box that is shown, so that no box hides a
// line. In the 3d view the anchor of a package or a type is above the tallest box that is shown on
// it, so that its lines leave over the declarations and the methods that stand on it. A box that is
// not shown has no anchor (zero).
anchor_points :: proc(
	r: ^Renderer,
	s: ^view.State,
	meaning: layout.Meaning,
	allocator := context.allocator,
) -> [][3]f32 {
	boxes := r.boxes[meaning]
	anchors := make([][3]f32, len(boxes), allocator)
	visible := s.shown.visible
	// The top of each box that is shown: its own, and in the 3d view the tallest of the boxes that are
	// shown inside it. The boxes come deepest first, so a box is complete when it is reached, and
	// what it adds to the box that holds it is final. No recursion and no walk up the containers.
	tops := make([]f32, len(boxes), context.temp_allocator)
	highest := -max(f32)
	for box, i in boxes {
		if box_shown(visible, i) {
			tops[i] = box.max.y
			highest = max(highest, box.max.y)
		}
	}
	if meaning == .Import_Layer {
		for i in r.order {
			if !box_shown(visible, int(i)) {
				continue
			}
			// Only what stands on a package or a type raises it: a directory is a plane of its own, and
			// no line ends on one that is expanded.
			container := graph.container_box(r.g, i)
			if _, is_node := graph.box_node(r.g, container); is_node {
				tops[container] = max(tops[container], tops[i])
			}
		}
	}
	for box, i in boxes {
		if !box_shown(visible, i) {
			continue
		}
		height := highest if meaning == .Flat else tops[i]
		anchors[i] = {box.center.x, height + EDGE_LIFT, box.center.z}
	}
	return anchors
}

// A piece of a line of a frame with its color: a solid line, a dash of a line of interface calls,
// or one stroke of a cross.
Cached_Segment :: struct {
	from, to: [3]f32,
	color:    rl.Color,
}

// The lines of a frame, made once for a state of the view and a meaning of the layout: the
// segments in the order that they are drawn, and what the frame record says about them. The lines
// that are not highlighted come first, so that the highlighted ones lie over them, then the
// crosses of the unresolved calls.
Lines_Cache :: struct {
	valid:    bool,
	key:      Draw_Key,
	segments: [dynamic]Cached_Segment,
	edges:    int, // the lines, of every kind and class: the frame record's drawn_edges
	lines:    [view.Edge_Kind][graph.Call_Class]int, // the frame record's drawn_lines
	crosses:  int, // the frame record's drawn_markers
	markers:  [dynamic]i32, // the boxes that a cross is on: the frame record's markers
}

// Makes sure that the cache holds the lines of the view's state now, and returns whether it made
// them again, which it does when the key is not the one that it holds. The lines are the same
// whichever frame makes them: the colors follow the roles, the highlights, and the selection, which
// the view's counters count, and the anchors follow the boxes that are shown.
lines_cache_update :: proc(
	r: ^Renderer,
	s: ^view.State,
	meaning: layout.Meaning,
) -> (
	remade: bool,
) {
	boxes := r.boxes[meaning]
	key := draw_key_make(s, meaning, len(boxes))
	c := &r.lines
	if c.valid && c.key == key {
		return false
	}
	clear(&c.segments)
	clear(&c.markers)
	c.edges = 0
	c.lines = {}
	c.crosses = 0
	has_selection := s.selection.kind != .None

	// The lines that are not highlighted come first, so that the highlighted ones lie over them. A
	// line of the concrete calls and of the imports is solid. A line of the calls of a method of an
	// interface is dashed and moved sideways, so that it never lies on a solid line between the same
	// two boxes.
	anchors := anchor_points(r, s, meaning, context.temp_allocator)
	for line in collect_lines(r, s, context.temp_allocator) {
		color := COLOR_EDGE_DIM if has_selection else COLOR_EDGE
		if line.highlighted {
			color = edge_highlight_color(s, int(line.aggregate))
		}
		from, to := anchors[line.from], anchors[line.to]
		if line.class == .Interface {
			from, to = shifted_line(from, to, SHIFT_AMOUNT)
			for dash in dash_segments(from, to, context.temp_allocator) {
				append(&c.segments, Cached_Segment{dash.from, dash.to, color})
			}
		} else {
			append(&c.segments, Cached_Segment{from, to, color})
		}
		c.edges += 1
		c.lines[s.edge_kind][line.class] += 1
	}
	// The crosses of unresolved calls lie on the tops of the boxes that make them.
	for marker in collect_markers(r, s, context.temp_allocator) {
		box := boxes[marker.box]
		center := marker_point(box, anchors[marker.box].y)
		for segment in marker_lines(center, marker_half(box)) {
			for stroke in ([?]f32{-MARKER_STROKE, 0, MARKER_STROKE}) {
				offset := [3]f32{stroke, 0, 0}
				append(
					&c.segments,
					Cached_Segment {
						segment.from + offset,
						segment.to + offset,
						COLOR_UNRESOLVED_MARK,
					},
				)
			}
		}
		append(&c.markers, marker.box)
		c.crosses += 1
	}
	c.valid = true
	c.key = key
	return true
}

// Sets what the frame record says of the lines, from the cache: the number of lines, by kind and
// class, the number of crosses, and the boxes that they are on.
lines_record :: proc(r: ^Renderer) {
	c := &r.lines
	r.frame.drawn_edges = c.edges
	r.frame.drawn_lines = c.lines
	r.frame.drawn_markers = c.crosses
	clear(&r.frame.markers)
	for box in c.markers {
		append(&r.frame.markers, box)
	}
}

// Puts the segments of the cache into the batch: one Begin and one End for all of them, the color
// set when it changes, and two vertices for a segment.
lines_emit :: proc(c: ^Lines_Cache) {
	if len(c.segments) == 0 {
		return
	}
	Begin(RL_LINES)
	color: rl.Color
	has_color := false
	for segment in c.segments {
		if !has_color || segment.color != color {
			Color4ub(segment.color.r, segment.color.g, segment.color.b, segment.color.a)
			color, has_color = segment.color, true
		}
		emit_line(segment.from, segment.to)
	}
	End()
}
