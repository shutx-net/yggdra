package renderer

// The rlgl procedures that the renderer and the Dear ImGui backend need, declared here instead
// of imported.
//
// nixpkgs' Odin deletes the bundled raylib libraries and patches the raylib binding (its raylib.odin
// and raygui.odin) to link the system library. The binding's rlgl package (rlgl/rlgl.odin) is not
// patched: it still names ../linux/libraylib.a, so a package that imports it fails to link.
// libraylib.so exports the rl* functions, so each one that is used is declared against it;
// tools/corecheck refuses an import of raylib's rlgl package (docs/core.md#packages). The
// signatures are those of include/rlgl.h in the raylib 6.2 that the dev shell provides.

foreign import raylib_system "system:raylib"

// The drawing modes of Begin (RL_LINES and RL_TRIANGLES in rlgl.h): the Dear ImGui backend draws
// triangles, and the outlines of the boxes and the lines of a frame are lines.
RL_LINES :: 0x0001
RL_TRIANGLES :: 0x0004

// The types of a vertex attribute (RL_UNSIGNED_BYTE and RL_FLOAT in rlgl.h).
RL_UNSIGNED_BYTE :: 0x1401
RL_FLOAT :: 0x1406

// The places in the locations of rlgl's default shader that the faces of the boxes use
// (rlShaderLocationIndex in rlgl.h): the attributes of the position and of the color, and the
// uniforms of the model-view-projection matrix, of the diffuse color, and of the diffuse map.
RL_SHADER_LOC_VERTEX_POSITION :: 0
RL_SHADER_LOC_VERTEX_COLOR :: 5
RL_SHADER_LOC_MATRIX_MVP :: 6
RL_SHADER_LOC_COLOR_DIFFUSE :: 12
RL_SHADER_LOC_MAP_DIFFUSE :: 15

// The types of a shader uniform of SetUniform (rlShaderUniformDataType in rlgl.h).
RL_SHADER_UNIFORM_VEC4 :: 3
RL_SHADER_UNIFORM_INT :: 4

// raylib's Matrix as the C struct, the fields in its order, so that it is passed and returned as C
// does: m0 to m3 are the first column of the OpenGL matrix that rlgl hands to the shader.
Gl_Matrix :: struct {
	m0, m4, m8, m12:  f32,
	m1, m5, m9, m13:  f32,
	m2, m6, m10, m14: f32,
	m3, m7, m11, m15: f32,
}

@(default_calling_convention = "c", link_prefix = "rl")
foreign raylib_system {
	// Draw everything that is still queued in the active render batch.
	DrawRenderBatchActive :: proc() ---
	// Start a list of vertices of the given mode (RL_LINES or RL_TRIANGLES) in the active render
	// batch. A call with the mode of the list that is open adds to it.
	Begin :: proc(mode: i32) ---
	// End the list of vertices that Begin started.
	End :: proc() ---
	// The next vertex gets this position, texture coordinate, or color. A position goes through
	// the matrix stack only while rlPushMatrix is in effect, which it is not for the renderer.
	Vertex3f :: proc(x, y, z: f32) ---
	Vertex2f :: proc(x, y: f32) ---
	TexCoord2f :: proc(u, v: f32) ---
	Color4ub :: proc(r, g, b, a: u8) ---
	// Use this OpenGL texture id for the next vertices; 0 is raylib's white texture.
	SetTexture :: proc(id: u32) ---
	// True when the batch could not take that many more vertices, drew itself, and started over.
	CheckRenderBatchLimit :: proc(vertex_count: i32) -> bool ---
	EnableScissorTest :: proc() ---
	DisableScissorTest :: proc() ---
	// The rectangle is in framebuffer pixels from the bottom left corner.
	Scissor :: proc(x, y, width, height: i32) ---
	EnableBackfaceCulling :: proc() ---
	DisableBackfaceCulling :: proc() ---
	DisableDepthTest :: proc() ---
	// The near and far distances of the clip planes that BeginMode3D uses from then on.
	SetClipPlanes :: proc(near, far: f64) ---
	GetTextureIdDefault :: proc() -> u32 ---

	// The vertex array of the faces of the boxes (faces.odin). A vertex array object (VAO) holds
	// the vertex buffers and the layout of their attributes; 0 is no object.
	LoadVertexArray :: proc() -> u32 ---
	UnloadVertexArray :: proc(vao_id: u32) ---
	// Makes a vertex buffer of `size` bytes from `buffer`, and leaves it bound as the array buffer.
	LoadVertexBuffer :: proc(buffer: rawptr, size: i32, is_dynamic: bool) -> u32 ---
	UnloadVertexBuffer :: proc(vbo_id: u32) ---
	// True when the vertex array was enabled.
	EnableVertexArray :: proc(vao_id: u32) -> bool ---
	DisableVertexArray :: proc() ---
	// The attribute at `index` reads `comp_size` values of `type` from the buffer that is bound.
	SetVertexAttribute :: proc(index: u32, comp_size: i32, type: i32, normalized: bool, stride: i32, offset: i32) ---
	EnableVertexAttribute :: proc(index: u32) ---
	// Draws `count` vertices of the enabled vertex array as triangles, from `offset`.
	DrawVertexArray :: proc(offset, count: i32) ---

	// The state that a draw of the vertex array sets up as rlgl sets it up for a batch: its default
	// shader and the locations of its attributes and uniforms, the model-view and projection
	// matrices, the texture slot, and the texture.
	GetShaderIdDefault :: proc() -> u32 ---
	GetShaderLocsDefault :: proc() -> [^]i32 ---
	EnableShader :: proc(id: u32) ---
	DisableShader :: proc() ---
	GetMatrixModelview :: proc() -> Gl_Matrix ---
	GetMatrixProjection :: proc() -> Gl_Matrix ---
	SetUniformMatrix :: proc(loc_index: i32, mat: Gl_Matrix) ---
	SetUniform :: proc(loc_index: i32, value: rawptr, uniform_type: i32, count: i32) ---
	ActiveTextureSlot :: proc(slot: i32) ---
	EnableTexture :: proc(id: u32) ---
	DisableTexture :: proc() ---
}
