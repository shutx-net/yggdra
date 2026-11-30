package main

import "core:fmt"
import "core:os"
import rl "vendor:raylib"

// A script drives the program without a user: it feeds synthetic Input_Frame values to the camera
// controller, runs a few actions, and names the frames to write to disk as PNG files. A script
// is data, a list of steps. Later phases add scripts by registering them in script_make, and
// actions through a Script_Proc, without changing the runner.

// How many frames a window resize may take to show up in GetScreenWidth and GetScreenHeight.
RESIZE_WAIT_FRAMES :: 120

// What an action can reach. Phases 4 and 5 add fields.
Script_Env :: struct {
	camera: ^Camera_State,
	scene:  ^Scene,
}

// A custom action: it runs once, at the start of its step, and says whether it worked.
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

// A step runs its phases in this order: the action (and the wait for its effect), the input
// frames one per frame, settle frames with empty input, and the capture frame.
Script_Step :: struct {
	name:       string, // Reported on stderr as "script: <name> ok"
	action:     Script_Action,
	input:      []Input_Frame,
	settle:     int, // Frames with empty input before the capture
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
		input      = key_frames(.F2, allocator), // F2 switches from 3d to 2d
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

// Press the button, move the pointer by delta for count frames, and release the button.
drag_frames :: proc(
	start, delta: [2]f32,
	count: int,
	button: Mouse_Button,
	allocator := context.allocator,
) -> []Input_Frame {
	frames := make([]Input_Frame, count + 2, allocator)
	position := start
	frames[0] = {
		mouse_pos       = position,
		buttons_down    = {button},
		buttons_pressed = {button},
	}
	for i in 1 ..= count {
		position += delta
		frames[i] = {
			mouse_pos    = position,
			mouse_delta  = delta,
			buttons_down = {button},
		}
	}
	frames[count + 1] = {
		mouse_pos        = position,
		buttons_released = {button},
	}
	return frames
}

// Press the key in one frame and release it in the next.
key_frames :: proc(key: Key, allocator := context.allocator) -> []Input_Frame {
	frames := make([]Input_Frame, 2, allocator)
	frames[0] = {
		keys_pressed = {key},
	}
	frames[1] = {
		keys_released = {key},
	}
	return frames
}

// Turn the wheel by amount steps for count frames with the pointer at position.
wheel_frames :: proc(
	position: [2]f32,
	count: int,
	amount: f32,
	allocator := context.allocator,
) -> []Input_Frame {
	frames := make([]Input_Frame, count, allocator)
	for &frame in frames {
		frame = {
			mouse_pos = position,
			wheel     = {0, amount},
		}
	}
	return frames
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
	Capture,
}

Script_Runner :: struct {
	script:  Script,
	out_dir: string, // Absolute
	step:    int,
	phase:   Runner_Phase,
	counter: int, // Frames spent in the current phase
}

runner_make :: proc(script: Script, out_dir: string) -> Script_Runner {
	return {script = script, out_dir = out_dir}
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
				return {}, "", .Running
			case .Failed:
				return {}, "", runner_fail(runner, message)
			case .Finished:
				runner.phase = .Input
				runner.counter = 0
			}
		case .Input:
			if runner.counter < len(step.input) {
				runner.counter += 1
				return step.input[runner.counter - 1], "", .Running
			}
			runner.phase = .Settle
			runner.counter = 0
		case .Settle:
			if runner.counter < step.settle {
				runner.counter += 1
				return {}, "", .Running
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
			return {}, path, .Running
		}
	}
	return {}, "", .Finished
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
