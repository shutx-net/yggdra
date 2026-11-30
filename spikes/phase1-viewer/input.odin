package main

import rl "vendor:raylib"

// How many typed characters one frame can carry. Further characters are dropped.
MAX_TYPED_RUNES :: 16

// The keys the spike uses. Phase 4 adds the keys that Dear ImGui needs.
Key :: enum {
	F2,
}
Key_Set :: bit_set[Key]

Mouse_Button :: enum {
	Left,
	Right,
	Middle,
}
Mouse_Button_Set :: bit_set[Mouse_Button]

// Everything the program reads from the outside world in one frame. It is plain data, so a
// script can construct it. Outside the interactive mode no real input reaches the program.
Input_Frame :: struct {
	mouse_pos:        [2]f32, // Pixels from the top left corner of the window
	mouse_delta:      [2]f32, // Pixels moved since the previous frame
	buttons_down:     Mouse_Button_Set,
	buttons_pressed:  Mouse_Button_Set, // Went down in this frame
	buttons_released: Mouse_Button_Set, // Went up in this frame
	wheel:            [2]f32, // Wheel steps, positive is away from the user
	keys_pressed:     Key_Set,
	keys_released:    Key_Set,
	typed:            [MAX_TYPED_RUNES]rune, // Characters typed in this frame, in order
	typed_count:      int, // How many entries of typed are set
	window_size:      [2]i32, // In screen coordinates
	delta_time:       f32, // Seconds; fixed at 1/60 outside the interactive mode
}

@(rodata)
RAYLIB_KEYS := [Key]rl.KeyboardKey {
	.F2 = .F2,
}

@(rodata)
RAYLIB_BUTTONS := [Mouse_Button]rl.MouseButton {
	.Left   = .LEFT,
	.Right  = .RIGHT,
	.Middle = .MIDDLE,
}

// Read this frame's input from raylib. Call it once per frame, before BeginDrawing.
input_from_raylib :: proc() -> Input_Frame {
	input: Input_Frame
	input.mouse_pos = rl.GetMousePosition()
	input.mouse_delta = rl.GetMouseDelta()
	for button in Mouse_Button {
		raylib_button := RAYLIB_BUTTONS[button]
		if rl.IsMouseButtonDown(raylib_button) {
			input.buttons_down += {button}
		}
		if rl.IsMouseButtonPressed(raylib_button) {
			input.buttons_pressed += {button}
		}
		if rl.IsMouseButtonReleased(raylib_button) {
			input.buttons_released += {button}
		}
	}
	input.wheel = rl.GetMouseWheelMoveV()
	for key in Key {
		raylib_key := RAYLIB_KEYS[key]
		if rl.IsKeyPressed(raylib_key) {
			input.keys_pressed += {key}
		}
		if rl.IsKeyReleased(raylib_key) {
			input.keys_released += {key}
		}
	}
	// Drain raylib's queue of typed characters even when this frame's array is full.
	for {
		typed := rl.GetCharPressed()
		if typed == 0 {
			break
		}
		if input.typed_count < MAX_TYPED_RUNES {
			input.typed[input.typed_count] = typed
			input.typed_count += 1
		}
	}
	input.window_size = {rl.GetScreenWidth(), rl.GetScreenHeight()}
	input.delta_time = rl.GetFrameTime()
	return input
}
