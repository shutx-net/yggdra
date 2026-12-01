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

// The drawing mode of Begin that the Dear ImGui backend uses (RL_TRIANGLES in rlgl.h).
RL_TRIANGLES :: 0x0004

@(default_calling_convention = "c", link_prefix = "rl")
foreign raylib_system {
	// Draw everything that is still queued in the active render batch.
	DrawRenderBatchActive :: proc() ---
	// Start a list of vertices of the given mode (RL_TRIANGLES) in the active render batch.
	Begin :: proc(mode: i32) ---
	// End the list of vertices that Begin started.
	End :: proc() ---
	// The next vertex gets this position, texture coordinate, or color.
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
}
