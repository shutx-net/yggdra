package renderer

import "core:os"
import "core:strings"
import rl "vendor:raylib"

// Writes the frame drawn so far to path (absolute) and checks that the file exists and has
// content. Call it between the last draw call and EndDrawing: under Wayland the back buffer is
// undefined after the swap, and rlgl's batch must be flushed for the last draw calls to be in it.
// raylib refuses a file name with a single quote, so the caller must not pass one.
capture_screenshot :: proc(path: string) -> bool {
	// A file left by an earlier run must not make a failed capture look like a success.
	_ = os.remove(path)
	DrawRenderBatchActive()
	rl.TakeScreenshot(strings.clone_to_cstring(path, context.temp_allocator))
	info, stat_error := os.stat(path, context.temp_allocator)
	return stat_error == nil && info.size > 0
}
