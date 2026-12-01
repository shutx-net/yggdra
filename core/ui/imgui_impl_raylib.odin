package ui

import imgui "../../third_party/odin-imgui"
import "../renderer"
import "core:fmt"
import rl "vendor:raylib"

// A Dear ImGui backend on raylib, ported from the Phase 1 spike (spikes/phase1-viewer).
//
// Platform side: impl_new_frame turns one Input_Frame into Dear ImGui input events. It reads no
// raylib input itself, so a script can drive it. Renderer side: impl_render draws ImDrawData
// through rlgl's immediate-mode procedures, and answers Dear ImGui's texture requests (create,
// update, destroy) with raylib textures. Only raylib's public API and the rlgl procedures
// declared in core/renderer/rlgl.odin are used: no GLFW handle and no raylib internal.
//
// Call order: impl_init once, then every frame impl_new_frame, imgui.NewFrame, the UI code,
// imgui.Render, and impl_render where the UI is to be drawn, and finally impl_shutdown while the
// window and the Dear ImGui context still exist.

@(rodata)
IMGUI_KEYS := [renderer.Key]imgui.Key {
	.F2           = .F2,
	.Tab          = .Tab,
	.Left         = .LeftArrow,
	.Right        = .RightArrow,
	.Up           = .UpArrow,
	.Down         = .DownArrow,
	.Page_Up      = .PageUp,
	.Page_Down    = .PageDown,
	.Home         = .Home,
	.End          = .End,
	.Insert       = .Insert,
	.Delete       = .Delete,
	.Backspace    = .Backspace,
	.Space        = .Space,
	.Enter        = .Enter,
	.Keypad_Enter = .KeypadEnter,
	.Escape       = .Escape,
	.A            = .A,
	.C            = .C,
	.V            = .V,
	.X            = .X,
	.Y            = .Y,
	.Z            = .Z,
	.Left_Ctrl    = .LeftCtrl,
	.Right_Ctrl   = .RightCtrl,
	.Left_Shift   = .LeftShift,
	.Right_Shift  = .RightShift,
	.Left_Alt     = .LeftAlt,
	.Right_Alt    = .RightAlt,
	.Left_Super   = .LeftSuper,
	.Right_Super  = .RightSuper,
}

// Dear ImGui's button numbers: 0 left, 1 right, 2 middle.
@(rodata)
IMGUI_BUTTONS := [renderer.Mouse_Button]imgui.MouseButton {
	.Left   = .Left,
	.Right  = .Right,
	.Middle = .Middle,
}

// How many texture requests of each kind the backend has answered, for the line that
// impl_shutdown prints.
Impl_Stats :: struct {
	textures_created:   int,
	texture_updates:    int,
	textures_destroyed: int,
}

impl_stats: Impl_Stats

// Set the capabilities of this backend. The Dear ImGui context must exist.
impl_init :: proc() {
	io := imgui.GetIO()
	io.BackendPlatformName = "yggdra raylib"
	io.BackendRendererName = "yggdra rlgl"
	// RendererHasTextures: impl_render creates, updates, and destroys textures on request.
	// RendererHasVtxOffset: impl_render adds a command's VtxOffset to its indices, so that a
	// draw list may hold more than 64K vertices with 16-bit indices.
	io.BackendFlags += {.RendererHasTextures, .RendererHasVtxOffset}
}

// Destroy the textures that Dear ImGui still owns. Call it with the window and the context alive.
impl_shutdown :: proc() {
	for tex in texture_list(&imgui.GetPlatformIO().Textures) {
		if tex.RefCount == 1 {
			impl_destroy_texture(tex)
		}
	}
	io := imgui.GetIO()
	io.BackendFlags -= {.RendererHasTextures, .RendererHasVtxOffset}
	io.BackendPlatformName = nil
	io.BackendRendererName = nil
	fmt.eprintfln(
		"imgui: textures created=%d updates=%d destroyed=%d",
		impl_stats.textures_created,
		impl_stats.texture_updates,
		impl_stats.textures_destroyed,
	)
}

// Hand one frame's input to Dear ImGui. Call it before imgui.NewFrame. dt is the time since the
// previous frame in seconds.
impl_new_frame :: proc(input: renderer.Input_Frame, dt: f32) {
	io := imgui.GetIO()
	io.DisplaySize = {f32(input.window_size.x), f32(input.window_size.y)}
	if input.window_size.x > 0 && input.window_size.y > 0 {
		io.DisplayFramebufferScale = {
			f32(rl.GetRenderWidth()) / f32(input.window_size.x),
			f32(rl.GetRenderHeight()) / f32(input.window_size.y),
		}
	}
	// Dear ImGui asserts on a frame time of zero, which the first frame of raylib can report.
	io.DeltaTime = max(dt, 1e-5)

	// The position goes first, so that a click lands where the pointer is.
	imgui.IO_AddMousePosEvent(io, input.mouse_pos.x, input.mouse_pos.y)
	for button in renderer.Mouse_Button {
		if button in input.buttons_pressed {
			imgui.IO_AddMouseButtonEvent(io, i32(IMGUI_BUTTONS[button]), true)
		}
		if button in input.buttons_released {
			imgui.IO_AddMouseButtonEvent(io, i32(IMGUI_BUTTONS[button]), false)
		}
	}
	if input.wheel != {} {
		imgui.IO_AddMouseWheelEvent(io, input.wheel.x, input.wheel.y)
	}
	for key in renderer.Key {
		if key in input.keys_pressed {
			imgui.IO_AddKeyEvent(io, IMGUI_KEYS[key], true)
		}
		if key in input.keys_released {
			imgui.IO_AddKeyEvent(io, IMGUI_KEYS[key], false)
		}
	}
	for i in 0 ..< input.typed_count {
		imgui.IO_AddInputCharacter(io, u32(input.typed[i]))
	}
}

// Draw the frame that imgui.Render made. Call it after everything that the UI is to cover, and
// before the screenshot and EndDrawing. It flushes raylib's batch, which holds the earlier draw
// calls, and leaves the rlgl state as raylib expects it after EndMode3D.
impl_render :: proc(draw_data: ^imgui.DrawData) {
	if draw_data == nil {
		return
	}
	// Nothing to draw into a window without a framebuffer area (for example, a minimized one).
	framebuffer := draw_data.DisplaySize * draw_data.FramebufferScale
	if framebuffer.x <= 0 || framebuffer.y <= 0 {
		return
	}
	// Texture requests first: they are the only way the font atlas ever reaches the GPU.
	if draw_data.Textures != nil {
		for tex in texture_list(draw_data.Textures) {
			if tex.Status != .OK {
				impl_update_texture(tex)
			}
		}
	}

	renderer.DrawRenderBatchActive() // The scene and the overlay must not take the UI's scissor.
	renderer.DisableBackfaceCulling() // The winding of Dear ImGui's triangles is not guaranteed.
	renderer.DisableDepthTest()
	renderer.EnableScissorTest()

	last_clip: [4]i32
	has_clip := false
	lists := ([^]^imgui.DrawList)(draw_data.CmdLists.Data)[:draw_data.CmdLists.Size]
	for list in lists {
		commands := ([^]imgui.DrawCmd)(list.CmdBuffer.Data)[:list.CmdBuffer.Size]
		vertices := ([^]imgui.DrawVert)(list.VtxBuffer.Data)[:list.VtxBuffer.Size]
		indices := ([^]imgui.DrawIdx)(list.IdxBuffer.Data)[:list.IdxBuffer.Size]
		for &command in commands {
			if command.UserCallback != nil {
				renderer.DrawRenderBatchActive()
				command.UserCallback(list, &command)
				has_clip = false
				continue
			}

			// The clip rectangle is in Dear ImGui's coordinates: move it to the framebuffer, then
			// flip y, because OpenGL counts rows from the bottom.
			clip_min := [2]f32 {
				(command.ClipRect.x - draw_data.DisplayPos.x) * draw_data.FramebufferScale.x,
				(command.ClipRect.y - draw_data.DisplayPos.y) * draw_data.FramebufferScale.y,
			}
			clip_max := [2]f32 {
				(command.ClipRect.z - draw_data.DisplayPos.x) * draw_data.FramebufferScale.x,
				(command.ClipRect.w - draw_data.DisplayPos.y) * draw_data.FramebufferScale.y,
			}
			clip_min = {max(clip_min.x, 0), max(clip_min.y, 0)}
			clip_max = {min(clip_max.x, framebuffer.x), min(clip_max.y, framebuffer.y)}
			if clip_max.x <= clip_min.x || clip_max.y <= clip_min.y {
				continue
			}
			clip := [4]i32 {
				i32(clip_min.x),
				i32(framebuffer.y - clip_max.y),
				i32(clip_max.x - clip_min.x),
				i32(clip_max.y - clip_min.y),
			}
			if !has_clip || clip != last_clip {
				// The scissor applies when the batch is drawn, so the earlier commands go first.
				renderer.DrawRenderBatchActive()
				renderer.Scissor(clip[0], clip[1], clip[2], clip[3])
				last_clip = clip
				has_clip = true
			}

			texture := draw_command_texture(&command)
			renderer.Begin(renderer.RL_TRIANGLES)
			renderer.SetTexture(texture)
			first_index := int(command.IdxOffset)
			for triangle in 0 ..< int(command.ElemCount) / 3 {
				if renderer.CheckRenderBatchLimit(3) {
					// The batch drew itself and started over: say again what it draws.
					renderer.Begin(renderer.RL_TRIANGLES)
					renderer.SetTexture(texture)
				}
				for corner in 0 ..< 3 {
					index := int(indices[first_index + triangle * 3 + corner])
					vertex := vertices[index + int(command.VtxOffset)]
					// Dear ImGui packs the color as 0xAABBGGRR.
					renderer.Color4ub(
						u8(vertex.col),
						u8(vertex.col >> 8),
						u8(vertex.col >> 16),
						u8(vertex.col >> 24),
					)
					renderer.TexCoord2f(vertex.uv.x, vertex.uv.y)
					renderer.Vertex2f(vertex.pos.x, vertex.pos.y)
				}
			}
			renderer.End()
		}
	}

	renderer.DrawRenderBatchActive()
	// Workaround for an rlgl behavior (recorded in docs/development.md): after a flush the first
	// draw call of the batch keeps the texture of the last draw, which here is the font atlas. A
	// cube or a line drawn next, in raylib's shapes without a texture of their own, would sample
	// the atlas at the texture coordinate that the last Dear ImGui vertex left behind, and come
	// out transparent wherever that is. Saying "the default texture" resets it.
	renderer.SetTexture(renderer.GetTextureIdDefault())
	renderer.DisableScissorTest()
	renderer.EnableBackfaceCulling()
}

// The OpenGL texture id behind a draw command: the one the backend gave to the font atlas, or a
// texture id that the program passed to Dear ImGui itself.
draw_command_texture :: proc(command: ^imgui.DrawCmd) -> u32 {
	if command.TexRef._TexData != nil {
		return u32(command.TexRef._TexData.TexID)
	}
	return u32(command.TexRef._TexID)
}

texture_list :: proc(list: ^imgui.Vector_TextureDataPtr) -> []^imgui.TextureData {
	return ([^]^imgui.TextureData)(list.Data)[:list.Size]
}

// Do what Dear ImGui asks for one texture. Only RGBA32 is supported, which is what the font
// atlas uses.
impl_update_texture :: proc(tex: ^imgui.TextureData) {
	switch tex.Status {
	case .OK, .Destroyed:
	case .WantCreate:
		if tex.Format != .RGBA32 {
			fmt.eprintfln(
				"imgui: texture %d has an unsupported format %v",
				tex.UniqueID,
				tex.Format,
			)
			return
		}
		image := rl.Image {
			data    = tex.Pixels,
			width   = tex.Width,
			height  = tex.Height,
			mipmaps = 1,
			format  = .UNCOMPRESSED_R8G8B8A8,
		}
		texture := rl.LoadTextureFromImage(image)
		if texture.id == 0 {
			fmt.eprintfln("imgui: texture %d could not be created", tex.UniqueID)
			return
		}
		// Dear ImGui requires bilinear sampling and never samples outside its texture.
		rl.SetTextureFilter(texture, .BILINEAR)
		rl.SetTextureWrap(texture, .CLAMP)
		imgui.TextureData_SetTexID(tex, imgui.TextureID(texture.id))
		imgui.TextureData_SetStatus(tex, .OK)
		impl_stats.textures_created += 1
	case .WantUpdates:
		// Only the bounding box of the new pixels is uploaded. Its rows are not contiguous in
		// the atlas, so they are copied into a block first.
		update := tex.UpdateRect
		if update.w > 0 && update.h > 0 {
			texture := rl.Texture {
				id      = u32(tex.TexID),
				width   = tex.Width,
				height  = tex.Height,
				mipmaps = 1,
				format  = .UNCOMPRESSED_R8G8B8A8,
			}
			row_bytes := int(update.w) * int(tex.BytesPerPixel)
			block := make([]u8, row_bytes * int(update.h), context.temp_allocator)
			for row in 0 ..< int(update.h) {
				source := ([^]u8)(
					imgui.TextureData_GetPixelsAt(tex, i32(update.x), i32(update.y) + i32(row)),
				)
				copy(block[row * row_bytes:(row + 1) * row_bytes], source[:row_bytes])
			}
			rl.UpdateTextureRec(
				texture,
				{f32(update.x), f32(update.y), f32(update.w), f32(update.h)},
				raw_data(block),
			)
		}
		imgui.TextureData_SetStatus(tex, .OK)
		impl_stats.texture_updates += 1
	case .WantDestroy:
		// Dear ImGui may still draw the texture in the frame it asked to destroy it.
		if tex.UnusedFrames > 0 {
			impl_destroy_texture(tex)
		}
	}
}

impl_destroy_texture :: proc(tex: ^imgui.TextureData) {
	if tex.TexID != 0 {
		rl.UnloadTexture({id = u32(tex.TexID)})
	}
	imgui.TextureData_SetTexID(tex, 0)
	imgui.TextureData_SetStatus(tex, .Destroyed)
	impl_stats.textures_destroyed += 1
}
