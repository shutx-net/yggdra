package renderer

import "../layout"
import "../view"
import rl "vendor:raylib"

// The faces and the outlines of the boxes that the view shows.
//
// raylib's DrawCube and DrawCubeWires push a matrix, translate it to the center of the box, and give
// rlVertex3f the 36 vertices of the faces and the 24 of the outline at the offsets of half the size,
// which rlVertex3f turns into center - half and center + half with one rounding each. A frame of
// 20,000 boxes made more than a million such calls, most of them to say what the previous frame said. Here
// the vertices are made without the matrix, bit for bit the same ones (the test of the vertices
// checks them against a table of raylib's, and a program that compared them with what DrawCubeV,
// DrawCubeWiresV, and DrawLine3D write into a render batch, for thousands of boxes and lines of every
// magnitude, found no vertex that differs), and
//
//   - the faces are made once for a state of the view and kept in a vertex array on the GPU, which
//     one draw call draws (a vertex array draws triangles only, so it cannot hold lines);
//   - the outlines go into rlgl's batch every frame, with one Begin and one End for all of them.
//
// What is drawn does not change: the same triangles and lines, in the same order, with the same
// colors, through the same shader and the same matrices, so a screenshot is the same byte for byte.
// That relies on rlgl's default shader and default texture (what its batch draws with), and on the
// order of drawing in view_draw: the faces, the outlines, then the lines.

CUBE_FACE_VERTICES :: 36
CUBE_OUTLINE_VERTICES :: 24

// The corners of a box in the order of raylib's vertices, each as a code: bit 0 says the larger x,
// bit 1 the larger y, and bit 2 the larger z, so 0 is (min x, min y, min z) and 7 is (max x, max y,
// max z). The faces are 12 triangles, two for each of the front (z+), back (z-), top (y+), bottom
// (y-), right (x+), and left (x-) faces, in this order: 4 5 6, 7 6 5 is the front, 0 2 1, 3 1 2 the
// back, 2 6 7, 3 2 7 the top, 0 5 4, 1 5 0 the bottom, 1 3 7, 5 1 7 the right, and 0 6 2, 4 6 0 the
// left.
@(rodata)
CUBE_FACE_CORNERS := [CUBE_FACE_VERTICES]u8 {
	4,
	5,
	6,
	7,
	6,
	5,
	0,
	2,
	1,
	3,
	1,
	2,
	2,
	6,
	7,
	3,
	2,
	7,
	0,
	5,
	4,
	1,
	5,
	0,
	1,
	3,
	7,
	5,
	1,
	7,
	0,
	6,
	2,
	4,
	6,
	0,
}

// The outline is 12 lines of two corners: the square at the front (4 5, 5 7, 7 6, 6 4), the square at
// the back (0 1, 1 3, 3 2, 2 0), and the four edges between them (6 2, 7 3, 4 0, 5 1).
@(rodata)
CUBE_OUTLINE_CORNERS := [CUBE_OUTLINE_VERTICES]u8 {
	4,
	5,
	5,
	7,
	7,
	6,
	6,
	4,
	0,
	1,
	1,
	3,
	3,
	2,
	2,
	0,
	6,
	2,
	7,
	3,
	4,
	0,
	5,
	1,
}

// The low and the high corner of the box at `center` with `size`, which are the offsets of raylib's
// DrawCube once its matrix has moved them: on each axis center - half and center + half, where half
// is size * 0.5, in f32 with one rounding for each.
@(private = "file")
box_corners :: #force_inline proc(center, size: [3]f32) -> (low, high: [3]f32) {
	half := size * 0.5
	return center - half, center + half
}

// The corner that a code names.
@(private = "file")
corner_vertex :: #force_inline proc(low, high: [3]f32, code: u8) -> [3]f32 {
	return {
		high.x if code & 1 != 0 else low.x,
		high.y if code & 2 != 0 else low.y,
		high.z if code & 4 != 0 else low.z,
	}
}

// The 36 vertices of the faces of a box, as DrawCube gives them.
box_face_vertices :: proc(center, size: [3]f32) -> (vertices: [CUBE_FACE_VERTICES][3]f32) {
	low, high := box_corners(center, size)
	for code, i in CUBE_FACE_CORNERS {
		vertices[i] = corner_vertex(low, high, code)
	}
	return
}

// The 24 vertices of the outline of a box, as DrawCubeWires gives them.
box_outline_vertices :: proc(center, size: [3]f32) -> (vertices: [CUBE_OUTLINE_VERTICES][3]f32) {
	low, high := box_corners(center, size)
	for code, i in CUBE_OUTLINE_CORNERS {
		vertices[i] = corner_vertex(low, high, code)
	}
	return
}

// Puts the 24 vertices of the outline of a box into the batch, between a Begin(RL_LINES) and an End:
// the vertices of box_outline_vertices, one at a time, without the array, because a frame of a large
// graph has 150,000 and more of them.
emit_box_outline :: proc(center, size: [3]f32) {
	low, high := box_corners(center, size)
	for code in CUBE_OUTLINE_CORNERS {
		vertex := corner_vertex(low, high, code)
		Vertex3f(vertex.x, vertex.y, vertex.z)
	}
}

// Puts the two vertices of a line into the batch, between a Begin(RL_LINES) and an End.
emit_line :: proc(from, to: [3]f32) {
	Vertex3f(from.x, from.y, from.z)
	Vertex3f(to.x, to.y, to.z)
}

// What the faces and the lines of a frame are made from: the view's state (by its address, so that
// another State is another key), its two counters, the meaning of the layout, and the number of
// boxes. The counters change with every change of the view that can change a box's color or a line
// (`version`) and of the shown boxes and the aggregates (`structure_version`), and the colors and
// the lines depend on nothing else but the layout, which the meaning and the number of boxes name.
// A renderer holds one key for each cache, so a frame of another key makes the cache again. The
// state is told by its address, so a renderer is used with the states that are alive: a state that
// is destroyed and made again at the same address with the same counters would pass for the one
// before it. The viewer makes one state for the whole run.
Draw_Key :: struct {
	state:             ^view.State,
	version:           int,
	structure_version: int,
	meaning:           layout.Meaning,
	box_count:         int,
}

draw_key_make :: proc(s: ^view.State, meaning: layout.Meaning, box_count: int) -> Draw_Key {
	return {
		state = s,
		version = s.version,
		structure_version = s.structure_version,
		meaning = meaning,
		box_count = box_count,
	}
}

// The data of the vertex array of the faces: the 36 vertices of every shown box, in box order, and
// the fill color of its box at each of them.
Faces_Data :: struct {
	positions: [][3]f32,
	colors:    []rl.Color,
	boxes:     int, // the shown boxes
}

// Makes the data of the faces of the boxes that the view shows, and sets `fill` (one color for each
// box) for those boxes to the color that box_fill_color gives them, as the frame record has it. The
// fill of a box that is not shown is not touched.
faces_data_make :: proc(
	boxes: []Draw_Box,
	s: ^view.State,
	fill: []rl.Color,
	allocator := context.allocator,
) -> (
	data: Faces_Data,
) {
	for _, i in boxes {
		if box_shown(s.shown.visible, i) {
			data.boxes += 1
		}
	}
	data.positions = make([][3]f32, data.boxes * CUBE_FACE_VERTICES, allocator)
	data.colors = make([]rl.Color, data.boxes * CUBE_FACE_VERTICES, allocator)
	has_selection := s.selection.kind != .None
	next := 0
	for box, i in boxes {
		if !box_shown(s.shown.visible, i) {
			continue
		}
		color := box_fill_color(box.class, box_role(s, box), has_selection)
		fill[i] = color
		vertices := box_face_vertices(box.center, box.size)
		copy(data.positions[next:next + CUBE_FACE_VERTICES], vertices[:])
		for j in next ..< next + CUBE_FACE_VERTICES {
			data.colors[j] = color
		}
		next += CUBE_FACE_VERTICES
	}
	return
}

// The vertex array of the faces on the GPU, and what it was made for. Nothing is made before the
// first frame that draws a box, and release gives back only what was made.
Faces_Cache :: struct {
	valid:     bool, // the array is of `key`; it holds no object when `boxes` is 0 or it could not be made
	key:       Draw_Key,
	boxes:     int, // the shown boxes in the array
	vertices:  i32, // 36 for each box
	vao:       u32, // the vertex array object, 0 when there is none
	positions: u32, // its vertex buffer of the positions
	colors:    u32, // its vertex buffer of the colors
}

// Whether the cache is of this key.
faces_current :: proc(c: ^Faces_Cache, key: Draw_Key) -> bool {
	return c.valid && c.key == key
}

// Gives back the GPU objects that were made, and forgets the key.
faces_release :: proc(c: ^Faces_Cache) {
	if c.colors != 0 {
		UnloadVertexBuffer(c.colors)
	}
	if c.positions != 0 {
		UnloadVertexBuffer(c.positions)
	}
	if c.vao != 0 {
		UnloadVertexArray(c.vao)
	}
	c^ = {}
}

// Makes the vertex array of the data in the cache: a buffer of positions at the position attribute
// of rlgl's default shader and one of colors at its color attribute (four bytes, normalized, as rlgl's
// batch has them). Returns false and leaves the cache without objects when that cannot be done: no
// data, more than a vertex buffer can hold, no vertex arrays, or a shader without the attributes.
faces_upload :: proc(c: ^Faces_Cache, data: Faces_Data) -> bool {
	bytes := len(data.positions) * size_of([3]f32)
	if len(data.positions) == 0 || bytes > int(max(i32)) {
		return false
	}
	locs := GetShaderLocsDefault()
	position_attribute := locs[RL_SHADER_LOC_VERTEX_POSITION]
	color_attribute := locs[RL_SHADER_LOC_VERTEX_COLOR]
	if position_attribute < 0 || color_attribute < 0 {
		return false
	}
	vao := LoadVertexArray()
	if vao == 0 {
		return false
	}
	EnableVertexArray(vao)
	// The buffer that LoadVertexBuffer makes is the one that SetVertexAttribute then reads from.
	positions := LoadVertexBuffer(raw_data(data.positions), i32(bytes), false)
	SetVertexAttribute(u32(position_attribute), 3, RL_FLOAT, false, 0, 0)
	EnableVertexAttribute(u32(position_attribute))
	colors := LoadVertexBuffer(
		raw_data(data.colors),
		i32(len(data.colors) * size_of(rl.Color)),
		false,
	)
	SetVertexAttribute(u32(color_attribute), 4, RL_UNSIGNED_BYTE, true, 0, 0)
	EnableVertexAttribute(u32(color_attribute))
	DisableVertexArray()
	c.vao, c.positions, c.colors = vao, positions, colors
	c.vertices = i32(len(data.positions))
	if positions == 0 || colors == 0 {
		faces_release(c)
		return false
	}
	return true
}

// Makes sure that the cache holds the faces of the boxes that the view shows now, and tells the
// frame record how many boxes that is. A frame of the same key reuses the array, and a frame of
// another makes it again, with the fill of every shown box in `r.frame.fill`.
faces_update :: proc(r: ^Renderer, s: ^view.State, meaning: layout.Meaning) {
	boxes := r.boxes[meaning]
	key := draw_key_make(s, meaning, len(boxes))
	c := &r.faces
	if !faces_current(c, key) {
		data := faces_data_make(boxes, s, r.frame.fill, context.temp_allocator)
		faces_release(c)
		if data.boxes > 0 && !faces_upload(c, data) {
			rl.TraceLog(.WARNING, "the faces cannot be kept on the GPU, and are drawn one by one")
		}
		c.valid = true
		c.key = key
		c.boxes = data.boxes
	}
	r.frame.drawn_boxes = c.boxes
}

// Draws the vertex array as rlgl draws a batch of its triangles. What is pending in the batch is
// drawn first, so that the faces come after everything drawn before them, as they did in the batch.
// Then rlgl's default shader gets the model-view-projection matrix that rlDrawRenderBatch gives it
// (the product of the modelview matrix and the projection matrix, term for term as rlgl makes it),
// the white diffuse color, and the first texture slot with rlgl's default texture, the white texel
// that the batch's triangles sample. The vertex array, the texture, and the shader are disabled
// afterwards, as the batch leaves them.
faces_draw :: proc(c: ^Faces_Cache) {
	DrawRenderBatchActive()
	locs := GetShaderLocsDefault()
	EnableShader(GetShaderIdDefault())
	SetUniformMatrix(
		locs[RL_SHADER_LOC_MATRIX_MVP],
		matrix_multiply(GetMatrixModelview(), GetMatrixProjection()),
	)
	white := [4]f32{1, 1, 1, 1}
	SetUniform(locs[RL_SHADER_LOC_COLOR_DIFFUSE], &white, RL_SHADER_UNIFORM_VEC4, 1)
	texture_slot := i32(0)
	SetUniform(locs[RL_SHADER_LOC_MAP_DIFFUSE], &texture_slot, RL_SHADER_UNIFORM_INT, 1)
	ActiveTextureSlot(0)
	EnableTexture(GetTextureIdDefault())
	EnableVertexArray(c.vao)
	DrawVertexArray(0, c.vertices)
	DisableVertexArray()
	DisableTexture()
	DisableShader()
}

// Draws the faces of the shown boxes: from the vertex array, or, when there is none for boxes that
// are shown, one box at a time as raylib draws a cube.
faces_draw_boxes :: proc(r: ^Renderer, s: ^view.State, boxes: []Draw_Box) {
	if r.faces.boxes == 0 {
		return
	}
	if r.faces.vao != 0 {
		faces_draw(&r.faces)
		return
	}
	for box, i in boxes {
		if box_shown(s.shown.visible, i) {
			rl.DrawCubeV(box.center, box.size, r.frame.fill[i])
		}
	}
}

// Puts the outlines of the shown boxes into the batch: one Begin and one End for all of them, the
// color set when it changes, and the vertices of DrawCubeWires for each box.
outlines_draw :: proc(r: ^Renderer, s: ^view.State, boxes: []Draw_Box) {
	if r.faces.boxes == 0 {
		return
	}
	Begin(RL_LINES)
	color: rl.Color
	has_color := false
	for box, i in boxes {
		if !box_shown(s.shown.visible, i) {
			continue
		}
		outline := box_line_color(r.frame.fill[i], box_role(s, box))
		if !has_color || outline != color {
			Color4ub(outline.r, outline.g, outline.b, outline.a)
			color, has_color = outline, true
		}
		emit_box_outline(box.center, box.size)
	}
	End()
}

// rlgl's rlMatrixMultiply, term for term in its order: the product that rlDrawRenderBatch uploads
// as the model-view-projection matrix is rlMatrixMultiply(modelview, projection), that is
// projection * modelview as matrices.
matrix_multiply :: proc(left, right: Gl_Matrix) -> (result: Gl_Matrix) {
	result.m0 = left.m0 * right.m0 + left.m1 * right.m4 + left.m2 * right.m8 + left.m3 * right.m12
	result.m1 = left.m0 * right.m1 + left.m1 * right.m5 + left.m2 * right.m9 + left.m3 * right.m13
	result.m2 = left.m0 * right.m2 + left.m1 * right.m6 + left.m2 * right.m10 + left.m3 * right.m14
	result.m3 = left.m0 * right.m3 + left.m1 * right.m7 + left.m2 * right.m11 + left.m3 * right.m15
	result.m4 = left.m4 * right.m0 + left.m5 * right.m4 + left.m6 * right.m8 + left.m7 * right.m12
	result.m5 = left.m4 * right.m1 + left.m5 * right.m5 + left.m6 * right.m9 + left.m7 * right.m13
	result.m6 = left.m4 * right.m2 + left.m5 * right.m6 + left.m6 * right.m10 + left.m7 * right.m14
	result.m7 = left.m4 * right.m3 + left.m5 * right.m7 + left.m6 * right.m11 + left.m7 * right.m15
	result.m8 =
		left.m8 * right.m0 + left.m9 * right.m4 + left.m10 * right.m8 + left.m11 * right.m12
	result.m9 =
		left.m8 * right.m1 + left.m9 * right.m5 + left.m10 * right.m9 + left.m11 * right.m13
	result.m10 =
		left.m8 * right.m2 + left.m9 * right.m6 + left.m10 * right.m10 + left.m11 * right.m14
	result.m11 =
		left.m8 * right.m3 + left.m9 * right.m7 + left.m10 * right.m11 + left.m11 * right.m15
	result.m12 =
		left.m12 * right.m0 + left.m13 * right.m4 + left.m14 * right.m8 + left.m15 * right.m12
	result.m13 =
		left.m12 * right.m1 + left.m13 * right.m5 + left.m14 * right.m9 + left.m15 * right.m13
	result.m14 =
		left.m12 * right.m2 + left.m13 * right.m6 + left.m14 * right.m10 + left.m15 * right.m14
	result.m15 =
		left.m12 * right.m3 + left.m13 * right.m7 + left.m14 * right.m11 + left.m15 * right.m15
	return
}
