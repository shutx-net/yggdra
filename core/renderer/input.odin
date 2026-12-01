package renderer

import rl "vendor:raylib"

// How many typed characters one frame can carry. Further characters are dropped.
MAX_TYPED_RUNES :: 16

// The pointer position of a frame without a pointer: Dear ImGui reads it as "no pointer", and no
// box lies under it, so nothing is hovered.
NO_POINTER :: [2]f32{-max(f32), -max(f32)}

// The keys the viewer reads: F2 for the camera, and the keys that Dear ImGui needs for text
// input and for the modifiers.
Key :: enum {
	F2,
	Tab,
	Left,
	Right,
	Up,
	Down,
	Page_Up,
	Page_Down,
	Home,
	End,
	Insert,
	Delete,
	Backspace,
	Space,
	Enter,
	Keypad_Enter,
	Escape,
	A,
	C,
	V,
	X,
	Y,
	Z,
	Left_Ctrl,
	Right_Ctrl,
	Left_Shift,
	Right_Shift,
	Left_Alt,
	Right_Alt,
	Left_Super,
	Right_Super,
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
	keys_pressed:     Key_Set, // Went down in this frame, without the repeats of a held key
	keys_released:    Key_Set,
	typed:            [MAX_TYPED_RUNES]rune, // Characters typed in this frame, in order
	typed_count:      int, // How many entries of typed are set
	window_size:      [2]i32, // In screen coordinates
	delta_time:       f32, // Seconds; fixed at 1/60 outside the interactive mode
}

@(rodata)
RAYLIB_KEYS := [Key]rl.KeyboardKey {
	.F2           = .F2,
	.Tab          = .TAB,
	.Left         = .LEFT,
	.Right        = .RIGHT,
	.Up           = .UP,
	.Down         = .DOWN,
	.Page_Up      = .PAGE_UP,
	.Page_Down    = .PAGE_DOWN,
	.Home         = .HOME,
	.End          = .END,
	.Insert       = .INSERT,
	.Delete       = .DELETE,
	.Backspace    = .BACKSPACE,
	.Space        = .SPACE,
	.Enter        = .ENTER,
	.Keypad_Enter = .KP_ENTER,
	.Escape       = .ESCAPE,
	.A            = .A,
	.C            = .C,
	.V            = .V,
	.X            = .X,
	.Y            = .Y,
	.Z            = .Z,
	.Left_Ctrl    = .LEFT_CONTROL,
	.Right_Ctrl   = .RIGHT_CONTROL,
	.Left_Shift   = .LEFT_SHIFT,
	.Right_Shift  = .RIGHT_SHIFT,
	.Left_Alt     = .LEFT_ALT,
	.Right_Alt    = .RIGHT_ALT,
	.Left_Super   = .LEFT_SUPER,
	.Right_Super  = .RIGHT_SUPER,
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
