package main

import "base:runtime"
import "core:fmt"
import "core:os"
import rl "vendor:raylib"

// A script drives the program without a user: it feeds synthetic Input_Frame values to the same
// code that real input reaches, runs a few actions, checks what the program did, and names the
// frames to write to disk as PNG files. A script is data, a list of steps. Later phases add
// scripts by registering them in script_make, and actions through a Script_Proc, without
// changing the runner.

// How many frames a window resize may take to show up in GetScreenWidth and GetScreenHeight.
RESIZE_WAIT_FRAMES :: 120

// The pointer of a script before any step has moved it: Dear ImGui reads this position as "no
// pointer", so nothing is hovered.
NO_POINTER :: [2]f32{-max(f32), -max(f32)}

// What an action or a check can reach. Phase 5 adds fields.
Script_Env :: struct {
	camera:       ^Camera_State,
	scene:        ^Scene,
	ui:           ^Ui_State,
	saved_camera: Camera_State, // What save_camera stored, for a later check to compare with
}

// A custom action or check: it runs once and says whether it worked. On failure, message is the
// reason; it may live in the temporary allocator.
Script_Proc :: #type proc(env: ^Script_Env) -> (ok: bool, message: string)

Set_Preset :: struct {
	preset: Camera_Preset,
}

// Calls SetWindowSize, then holds the step until the window reports that size.
Resize_Window :: struct {
	size: [2]i32,
}

Script_Action :: union {
	Set_Preset,
	Resize_Window,
	Script_Proc,
}

// A place for the pointer. Panel, Filter, Row, Leaf, and Scene are resolved when the step's input
// is made, from what the panel recorded in the last frame: Filter is the text input, Row and Leaf
// are tree items (index is the row 0 to 5 or the box index), Panel is the middle of the panel, and
// Scene is the middle of the window to the right of the panel.
Target_Kind :: enum {
	Point,
	Filter,
	Row,
	Leaf,
	Panel,
	Scene,
}

Target :: struct {
	kind:  Target_Kind,
	index: int, // Row or Leaf
	point: [2]f32, // Point
}

// Input that a step makes from a list of operations when its input phase begins. Every
// operation starts where the previous one left the pointer.
Move_To :: struct {
	// One frame
	target: Target,
}

Click :: struct {
	// Move, press the left button, release it: three frames
	target: Target,
}

Type_Text :: struct {
	// One frame per character
	text: string,
}

Press_Key :: struct {
	// Press in one frame, release in the next
	key: Key,
}

Wheel_At :: struct {
	// count frames of amount wheel steps each, with the pointer at target
	target: Target,
	count:  int,
	amount: f32,
}

Drag_From :: struct {
	// Press the left button at target, move by delta in each of count frames, release
	target: Target,
	delta:  [2]f32,
	count:  int,
}

Input_Op :: union {
	Move_To,
	Click,
	Type_Text,
	Press_Key,
	Wheel_At,
	Drag_From,
}

// A step runs its phases in this order: the action (and the wait for its effect), the input (the
// frames of input, then the frames of ops), settle frames with the pointer where it was, the
// check, and the capture frame.
Script_Step :: struct {
	name:       string, // Reported on stderr as "script: <name> ok"
	action:     Script_Action,
	input:      []Input_Frame,
	ops:        []Input_Op,
	settle:     int, // Frames without input before the check and the capture
	check:      Script_Proc, // Optional: a failure ends the script with status 3
	screenshot: string, // File name without extension, written to <out-dir>/<name>.png; "" for none
}

Script :: struct {
	name:  string,
	steps: []Script_Step,
}

// Build the script of that name. ok is false for a name that is not registered. A new script
// gets a case here, and its name goes into the usage text of Options.script in main.odin.
script_make :: proc(name: string, allocator := context.allocator) -> (script: Script, ok: bool) {
	switch name {
	case "smoke":
		return script_smoke(allocator), true
	case "ui":
		return script_ui(allocator), true
	}
	return {}, false
}

// Orbit in the 3d preset, switch to 2d, resize the window, zoom. Five screenshots.
script_smoke :: proc(allocator := context.allocator) -> Script {
	steps := make([]Script_Step, 5, allocator)
	steps[0] = {
		name       = "start",
		action     = Set_Preset{.Orbit},
		settle     = 2,
		screenshot = "00-start",
	}
	steps[1] = {
		name       = "orbit",
		input      = drag_frames({640, 400}, {10, 2}, 24, .Left, allocator),
		settle     = 2,
		screenshot = "01-orbit",
	}
	steps[2] = {
		name       = "topdown",
		input      = key_frames(.F2, {640, 400}, allocator), // F2 switches from 3d to 2d
		settle     = 2,
		screenshot = "02-topdown",
	}
	steps[3] = {
		name       = "resized",
		action     = Resize_Window{{1024, 640}},
		settle     = 2,
		screenshot = "03-resized",
	}
	steps[4] = {
		name       = "zoomed",
		input      = wheel_frames({512, 320}, 6, 1, allocator),
		settle     = 2,
		screenshot = "04-zoomed",
	}
	return {name = "smoke", steps = steps}
}

// Exercise the panel through Dear ImGui's input path: open a tree node, type into the filter and
// delete a character, Escape and Enter in the input, select a leaf, turn the wheel over the panel
// and over the scene, drag in the scene, and resize the window. A check after each step asserts
// what Dear ImGui and the camera did, and a failed one ends the script with status 3. Ten
// screenshots, one after each visible change.
script_ui :: proc(allocator := context.allocator) -> Script {
	row_2 := Target {
		kind  = .Row,
		index = 1,
	}
	filter := Target {
		kind = .Filter,
	}
	leaf_r2c3 := Target {
		kind  = .Leaf,
		index = 1 * SCENE_COLUMNS + 2,
	}
	panel := Target {
		kind = .Panel,
	}
	scene := Target {
		kind = .Scene,
	}

	steps := make([]Script_Step, 11, allocator)
	steps[0] = {
		name       = "start",
		action     = Set_Preset{.Orbit},
		settle     = 4,
		check      = check_start,
		screenshot = "00-start",
	}
	steps[1] = {
		name       = "open-row",
		ops        = ops_of(allocator, Click{row_2}),
		settle     = 6,
		check      = check_row_open,
		screenshot = "01-row-open",
	}
	// "x" is the one glyph of the script that no label shows, so Dear ImGui has to ask for it.
	steps[2] = {
		name       = "type-filter",
		ops        = ops_of(allocator, Click{filter}, Type_Text{"r2cx"}),
		settle     = 8,
		check      = check_filter_typed,
		screenshot = "02-filter-typed",
	}
	steps[3] = {
		name       = "backspace",
		ops        = ops_of(allocator, Press_Key{.Backspace}),
		settle     = 8,
		check      = check_backspace,
		screenshot = "03-backspace",
	}
	steps[4] = {
		name       = "escape",
		ops        = ops_of(allocator, Press_Key{.Escape}),
		settle     = 6,
		check      = check_escape,
		screenshot = "04-escape",
	}
	steps[5] = {
		name       = "enter",
		ops        = ops_of(allocator, Click{filter}, Type_Text{"r2c"}, Press_Key{.Enter}),
		settle     = 8,
		check      = check_enter,
		screenshot = "05-enter",
	}
	steps[6] = {
		name       = "select-leaf",
		ops        = ops_of(allocator, Click{leaf_r2c3}),
		settle     = 6,
		check      = check_selected,
		screenshot = "06-selected",
	}
	steps[7] = {
		name   = "wheel-panel",
		action = save_camera,
		ops    = ops_of(allocator, Wheel_At{panel, 6, 1}),
		settle = 4,
		check  = check_camera_unchanged,
	}
	steps[8] = {
		name       = "wheel-scene",
		action     = save_camera,
		ops        = ops_of(allocator, Wheel_At{scene, 6, 1}),
		settle     = 4,
		check      = check_camera_zoomed,
		screenshot = "07-wheel-scene",
	}
	steps[9] = {
		name       = "drag-scene",
		action     = save_camera,
		ops        = ops_of(allocator, Drag_From{scene, {10, 2}, 24}),
		settle     = 4,
		check      = check_camera_orbited,
		screenshot = "08-drag-scene",
	}
	steps[10] = {
		name       = "resized",
		action     = Resize_Window{{1024, 640}},
		settle     = 6,
		check      = check_resized,
		screenshot = "09-resized",
	}
	return {name = "ui", steps = steps}
}

// The operations as a slice that outlives the call.
ops_of :: proc(allocator: runtime.Allocator, items: ..Input_Op) -> []Input_Op {
	ops := make([]Input_Op, len(items), allocator)
	copy(ops, items)
	return ops
}

// Press the button, move the pointer by delta for count frames, and release the button.
drag_frames :: proc(
	start, delta: [2]f32,
	count: int,
	button: Mouse_Button,
	allocator := context.allocator,
) -> []Input_Frame {
	frames := make([dynamic]Input_Frame, allocator)
	append_drag(&frames, start, delta, count, button)
	return frames[:]
}

// Press the key in one frame and release it in the next, with the pointer at pointer.
key_frames :: proc(key: Key, pointer: [2]f32, allocator := context.allocator) -> []Input_Frame {
	frames := make([dynamic]Input_Frame, allocator)
	append_key(&frames, key, pointer)
	return frames[:]
}

// Turn the wheel by amount steps for count frames with the pointer at position.
wheel_frames :: proc(
	position: [2]f32,
	count: int,
	amount: f32,
	allocator := context.allocator,
) -> []Input_Frame {
	frames := make([dynamic]Input_Frame, allocator)
	append_wheel(&frames, position, count, amount)
	return frames[:]
}

append_drag :: proc(
	frames: ^[dynamic]Input_Frame,
	start, delta: [2]f32,
	count: int,
	button: Mouse_Button,
) {
	position := start
	append(
		frames,
		Input_Frame{mouse_pos = position, buttons_down = {button}, buttons_pressed = {button}},
	)
	for _ in 0 ..< count {
		position += delta
		append(
			frames,
			Input_Frame{mouse_pos = position, mouse_delta = delta, buttons_down = {button}},
		)
	}
	append(frames, Input_Frame{mouse_pos = position, buttons_released = {button}})
}

append_key :: proc(frames: ^[dynamic]Input_Frame, key: Key, pointer: [2]f32) {
	append(frames, Input_Frame{mouse_pos = pointer, keys_pressed = {key}})
	append(frames, Input_Frame{mouse_pos = pointer, keys_released = {key}})
}

append_wheel :: proc(frames: ^[dynamic]Input_Frame, position: [2]f32, count: int, amount: f32) {
	for _ in 0 ..< count {
		append(frames, Input_Frame{mouse_pos = position, wheel = {0, amount}})
	}
}

// Turn the operations into frames. pointer is where the pointer is, and where it ends up.
expand_ops :: proc(
	ops: []Input_Op,
	env: ^Script_Env,
	pointer: ^[2]f32,
	frames: ^[dynamic]Input_Frame,
) -> (
	ok: bool,
	message: string,
) {
	for op in ops {
		point := pointer^
		if target, has_target := op_target(op); has_target {
			resolved: bool
			point, resolved, message = resolve_target(env, target)
			if !resolved {
				return false, message
			}
		}
		switch operation in op {
		case Move_To:
			append(frames, Input_Frame{mouse_pos = point})
			pointer^ = point
		case Click:
			append(frames, Input_Frame{mouse_pos = point})
			append(
				frames,
				Input_Frame{mouse_pos = point, buttons_down = {.Left}, buttons_pressed = {.Left}},
			)
			append(frames, Input_Frame{mouse_pos = point, buttons_released = {.Left}})
			pointer^ = point
		case Type_Text:
			for character in operation.text {
				frame := Input_Frame {
					mouse_pos   = point,
					typed_count = 1,
				}
				frame.typed[0] = character
				append(frames, frame)
			}
		case Press_Key:
			append_key(frames, operation.key, point)
		case Wheel_At:
			append_wheel(frames, point, operation.count, operation.amount)
			pointer^ = point
		case Drag_From:
			append_drag(frames, point, operation.delta, operation.count, .Left)
			pointer^ = point + operation.delta * f32(operation.count)
		}
	}
	return true, ""
}

// The target of an operation that moves the pointer to one.
op_target :: proc(op: Input_Op) -> (target: Target, ok: bool) {
	switch operation in op {
	case Move_To:
		return operation.target, true
	case Click:
		return operation.target, true
	case Wheel_At:
		return operation.target, true
	case Drag_From:
		return operation.target, true
	case Type_Text, Press_Key:
	}
	return {}, false
}

// The window position of a target, from what the panel recorded in its last frame.
resolve_target :: proc(
	env: ^Script_Env,
	target: Target,
) -> (
	point: [2]f32,
	ok: bool,
	message: string,
) {
	ui := env.ui
	switch target.kind {
	case .Point:
		return target.point, true, ""
	case .Filter:
		return rect_center(ui.filter_rect), true, ""
	case .Row:
		if target.index < 0 || target.index >= SCENE_ROWS || !ui.row_shown[target.index] {
			return {}, false, fmt.tprintf("the tree shows no row %d", target.index + 1)
		}
		return rect_center(ui.row_rect[target.index]), true, ""
	case .Leaf:
		if target.index < 0 || target.index >= BOX_COUNT || !ui.leaf_shown[target.index] {
			return {}, false, fmt.tprintf("the tree shows no leaf %d", target.index)
		}
		return rect_center(ui.leaf_rect[target.index]), true, ""
	case .Panel:
		return rect_center(ui.panel_rect), true, ""
	case .Scene:
		width, height := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
		return {PANEL_WIDTH + 0.5 * (width - PANEL_WIDTH), 0.5 * height}, true, ""
	}
	return {}, false, "unknown target"
}

//
// Actions and checks of the ui script. Each runs between frames, so the panel state is that of
// the last frame drawn.
//

save_camera :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	env.saved_camera = env.camera^
	return true, ""
}

check_start :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	panel := env.ui.panel_rect
	height := f32(rl.GetScreenHeight())
	if panel.min != {0, 0} || panel.max.x != PANEL_WIDTH || abs(panel.max.y - height) > 0.5 {
		return false, fmt.tprintf(
			"the panel is %v to %v, not the left edge with width %d and height %v",
			panel.min,
			panel.max,
			PANEL_WIDTH,
			height,
		)
	}
	if ui_filter(env.ui) != "" || env.ui.filter_active || env.ui.selected != -1 {
		return false, "the panel does not start empty"
	}
	return true, ""
}

check_row_open :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if !env.ui.row_open[1] {
		return false, "the node r2 is not open after the click"
	}
	for row in 0 ..< SCENE_ROWS {
		if row != 1 && env.ui.row_open[row] {
			return false, fmt.tprintf("the node r%d opened too", row + 1)
		}
	}
	return true, ""
}

// Only the six boxes of row 2 are shown.
only_row_2_shown :: proc(ui: ^Ui_State) -> (ok: bool, message: string) {
	for row in 0 ..< SCENE_ROWS {
		if ui.row_shown[row] != (row == 1) {
			return false, fmt.tprintf("row r%d is %v in the tree", row + 1, ui.row_shown[row])
		}
	}
	for index in 0 ..< BOX_COUNT {
		if ui.leaf_shown[index] != (index / SCENE_COLUMNS == 1) {
			return false, fmt.tprintf("leaf %d is %v in the tree", index, ui.leaf_shown[index])
		}
	}
	return true, ""
}

check_filter_typed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if filter := ui_filter(env.ui); filter != "r2cx" {
		return false, fmt.tprintf("the filter is %q, not \"r2cx\"", filter)
	}
	if !env.ui.filter_active {
		return false, "the text input is not active while typing"
	}
	// No name contains "r2cx", so the tree has no row.
	for row in 0 ..< SCENE_ROWS {
		if env.ui.row_shown[row] {
			return false, fmt.tprintf(
				"row r%d is in the tree although no name contains r2cx",
				row + 1,
			)
		}
	}
	return true, ""
}

check_backspace :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if filter := ui_filter(env.ui); filter != "r2c" {
		return false, fmt.tprintf("the filter is %q after Backspace, not \"r2c\"", filter)
	}
	if !env.ui.filter_active {
		return false, "the text input is not active after Backspace"
	}
	return only_row_2_shown(env.ui)
}

check_escape :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	// Dear ImGui reverts an input to its value at activation on Escape, and that was "".
	if filter := ui_filter(env.ui); filter != "" {
		return false, fmt.tprintf(
			"the filter is %q after Escape, not the value at activation",
			filter,
		)
	}
	if env.ui.filter_active {
		return false, "the text input is still active after Escape"
	}
	for row in 0 ..< SCENE_ROWS {
		if !env.ui.row_shown[row] {
			return false, fmt.tprintf("row r%d is missing after the filter was cleared", row + 1)
		}
	}
	return true, ""
}

check_enter :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if filter := ui_filter(env.ui); filter != "r2c" {
		return false, fmt.tprintf("the filter is %q after Enter, not \"r2c\"", filter)
	}
	if env.ui.filter_active {
		return false, "the text input is still active after Enter"
	}
	return only_row_2_shown(env.ui)
}

check_selected :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	index := 1 * SCENE_COLUMNS + 2
	if env.scene.boxes[index].name != "r2c3" {
		return false, "the demo scene does not name box 8 r2c3"
	}
	if env.ui.selected != index {
		return false, fmt.tprintf("box %d is selected, not r2c3 (box %d)", env.ui.selected, index)
	}
	return true, ""
}

check_camera_unchanged :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if env.camera^ != env.saved_camera {
		return false, "the camera moved while the wheel turned over the panel"
	}
	return true, ""
}

check_camera_zoomed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if env.camera.distance >= env.saved_camera.distance {
		return false, "the camera did not zoom in while the wheel turned over the scene"
	}
	return true, ""
}

check_camera_orbited :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if env.camera.yaw == env.saved_camera.yaw || env.camera.pitch == env.saved_camera.pitch {
		return false, "the orbit did not change after a drag in the scene"
	}
	return true, ""
}

check_resized :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	width, height := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
	panel := env.ui.panel_rect
	if panel.min.x < 0 || panel.min.y < 0 || panel.max.x > width || panel.max.y > height + 0.5 {
		return false, fmt.tprintf(
			"the panel %v to %v does not lie inside the %vx%v window",
			panel.min,
			panel.max,
			width,
			height,
		)
	}
	if abs(panel.max.y - height) > 0.5 {
		return false, fmt.tprintf("the panel is %v high in a window %v high", panel.max.y, height)
	}
	return true, ""
}

Runner_Status :: enum {
	Running,
	Finished,
	Failed,
}

Runner_Phase :: enum {
	Begin,
	Action,
	Input,
	Settle,
	Check,
	Capture,
}

Script_Runner :: struct {
	script:    Script,
	out_dir:   string, // Absolute
	step:      int,
	phase:     Runner_Phase,
	counter:   int, // Frames spent in the current phase
	pointer:   [2]f32, // Where the script left the pointer
	generated: [dynamic]Input_Frame, // The frames of the current step's ops
}

runner_make :: proc(script: Script, out_dir: string) -> Script_Runner {
	return {script = script, out_dir = out_dir, pointer = NO_POINTER}
}

// Call once per frame, before the camera update. It returns the input of this frame, and in
// capture_path (absolute) the file to write at the end of this frame. With .Finished the
// script is over and no frame is to be drawn. With .Failed it has said why on stderr.
runner_begin_frame :: proc(
	runner: ^Script_Runner,
	env: ^Script_Env,
) -> (
	input: Input_Frame,
	capture_path: string,
	status: Runner_Status,
) {
	for runner.step < len(runner.script.steps) {
		step := runner.script.steps[runner.step]
		switch runner.phase {
		case .Begin:
			if started, message := runner_start_action(step, env); !started {
				return {}, "", runner_fail(runner, message)
			}
			runner.phase = .Action
			runner.counter = 0
		case .Action:
			switch action_status, message := runner_poll_action(runner, step); action_status {
			case .Running:
				return runner_idle_frame(runner), "", .Running
			case .Failed:
				return {}, "", runner_fail(runner, message)
			case .Finished:
				clear(&runner.generated)
				for frame in step.input {
					append(&runner.generated, frame)
				}
				if made, expand_message := expand_ops(
					step.ops,
					env,
					&runner.pointer,
					&runner.generated,
				); !made {
					return {}, "", runner_fail(runner, expand_message)
				}
				runner.phase = .Input
				runner.counter = 0
			}
		case .Input:
			if runner.counter < len(runner.generated) {
				runner.counter += 1
				frame := runner.generated[runner.counter - 1]
				runner.pointer = frame.mouse_pos
				return frame, "", .Running
			}
			runner.phase = .Settle
			runner.counter = 0
		case .Settle:
			if runner.counter < step.settle {
				runner.counter += 1
				return runner_idle_frame(runner), "", .Running
			}
			runner.phase = .Check
		case .Check:
			if step.check != nil {
				if passed, message := step.check(env); !passed {
					return {}, "", runner_fail(runner, message)
				}
			}
			runner.phase = .Capture
		case .Capture:
			if step.screenshot == "" {
				runner_finish_step(runner)
				continue
			}
			file := fmt.tprintf("%s.png", step.screenshot)
			path, join_error := os.join_path({runner.out_dir, file}, context.temp_allocator)
			if join_error != nil {
				return {}, "", runner_fail(runner, "the path of the screenshot could not be built")
			}
			return runner_idle_frame(runner), path, .Running
		}
	}
	return {}, "", .Finished
}

// A frame without input. The pointer stays where the script left it, so that nothing it hovers
// changes.
runner_idle_frame :: proc(runner: ^Script_Runner) -> Input_Frame {
	return {mouse_pos = runner.pointer}
}

// Call at the end of a frame in which runner_begin_frame asked for a capture, once the file is
// written. It finishes the step.
runner_end_frame :: proc(runner: ^Script_Runner) {
	if runner.phase == .Capture && runner.step < len(runner.script.steps) {
		runner_finish_step(runner)
	}
}

runner_finish_step :: proc(runner: ^Script_Runner) {
	fmt.eprintfln("script: %s ok", runner.script.steps[runner.step].name)
	runner.step += 1
	runner.phase = .Begin
	runner.counter = 0
}

runner_fail :: proc(runner: ^Script_Runner, message: string) -> Runner_Status {
	fmt.eprintfln("script: %s failed: %s", runner.script.steps[runner.step].name, message)
	return .Failed
}

runner_start_action :: proc(step: Script_Step, env: ^Script_Env) -> (ok: bool, message: string) {
	switch action in step.action {
	case nil:
	case Set_Preset:
		env.camera.preset = action.preset
	case Resize_Window:
		rl.SetWindowSize(action.size.x, action.size.y)
	case Script_Proc:
		return action(env)
	}
	return true, ""
}

// Called once per frame until it stops returning .Running.
runner_poll_action :: proc(runner: ^Script_Runner, step: Script_Step) -> (Runner_Status, string) {
	resize, is_resize := step.action.(Resize_Window)
	if !is_resize {
		return .Finished, ""
	}
	width, height := rl.GetScreenWidth(), rl.GetScreenHeight()
	if width == resize.size.x && height == resize.size.y {
		fmt.eprintfln(
			"script: %s: the window reports %dx%d after %d frames",
			step.name,
			width,
			height,
			runner.counter,
		)
		return .Finished, ""
	}
	runner.counter += 1
	if runner.counter >= RESIZE_WAIT_FRAMES {
		message := fmt.tprintf(
			"the window is %dx%d after %d frames, not the requested %dx%d",
			width,
			height,
			runner.counter,
			resize.size.x,
			resize.size.y,
		)
		return .Failed, message
	}
	return .Running, ""
}
