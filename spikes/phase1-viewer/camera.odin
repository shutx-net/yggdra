package main

import "core:math"
import "core:math/linalg"
import rl "vendor:raylib"

// Convention for the whole spike: the ground plane is raylib's X-Z plane, and height is raylib's Y.
// Seen from above, +X is to the right and -Z is up on the screen.

// The 3d preset's vertical field of view.
CAMERA_FOVY_DEGREES :: 45.0
CAMERA_FOVY_RADIANS :: CAMERA_FOVY_DEGREES * math.RAD_PER_DEG

// Orbit: radians of rotation per pixel of mouse movement, and the range of the pitch. The pitch
// stays clear of the poles so that the up vector (0, 1, 0) never lies along the view direction.
ORBIT_RADIANS_PER_PIXEL :: 0.005
PITCH_MIN :: 3.0 * math.RAD_PER_DEG
PITCH_MAX :: 89.0 * math.RAD_PER_DEG

// One wheel step changes the zoom by this factor.
ZOOM_FACTOR_PER_STEP :: 1.1
DISTANCE_MIN :: 0.5
// A fitted 3d overview of a snapshot's layout (1000 x 1000 units, up to about 420 high) needs a
// distance of about 1,700 (x/tools, measured by -measure).
DISTANCE_MAX :: 4000.0
ORTHO_HEIGHT_MIN :: 0.5
ORTHO_HEIGHT_MAX :: 3000.0

// The 2d preset's eye lies this far above its target. It must stay between raylib's near and
// far clip planes, so it has to exceed the height of the tallest thing in the scene.
TOP_DOWN_EYE_HEIGHT :: 100.0

// camera_fit leaves this much room around the box.
FIT_MARGIN :: 1.1

// The 3d preset's orientation for a graph, fixed so that screenshots compare between runs.
GRAPH_YAW :: 45.0 * math.RAD_PER_DEG
GRAPH_PITCH :: 35.0 * math.RAD_PER_DEG

// raylib's default clip planes, which the 2d preset keeps. Its eye is 100 above a layout that is
// about one unit high, so they are far from it.
CLIP_NEAR_DEFAULT :: 0.05
CLIP_FAR_DEFAULT :: 4000.0

Camera_Preset :: enum {
	Top_Down, // "2d": looks straight down, orthographic projection
	Orbit, // "3d": perspective projection, orbits around the target
}

Camera_State :: struct {
	preset:       Camera_Preset,
	target:       [3]f32,
	yaw:          f32, // Radians around the Y axis. 0 puts the eye on the +Z side of the target
	pitch:        f32, // Radians above the ground plane
	distance:     f32, // 3d: from the eye to the target
	ortho_height: f32, // 2d: world units across the height of the viewport
	// How many pixels to the right of the window's center the target is shown. A graph sets it to
	// half the panel's width, so that the target lies in the middle of the part the panel leaves.
	screen_shift: f32,
}

camera_default :: proc() -> Camera_State {
	return {preset = .Orbit, yaw = 0.6, pitch = 0.6, distance = 40, ortho_height = 30}
}

// The camera for a graph: the 2d preset, the fixed orientation of the 3d preset, and the target
// shifted to the middle of the area right of the panel.
camera_for_graph :: proc() -> Camera_State {
	return {
		preset = .Top_Down,
		yaw = GRAPH_YAW,
		pitch = GRAPH_PITCH,
		distance = 40,
		ortho_height = 30,
		screen_shift = 0.5 * PANEL_WIDTH,
	}
}

// Back to the fixed orientation of the 3d preset.
camera_reset_orientation :: proc(state: ^Camera_State) {
	state.yaw = GRAPH_YAW
	state.pitch = GRAPH_PITCH
}

camera_preset_name :: proc(preset: Camera_Preset) -> string {
	switch preset {
	case .Top_Down:
		return "2d"
	case .Orbit:
		return "3d"
	}
	return ""
}

camera_toggle_preset :: proc(state: ^Camera_State) {
	state.preset = .Top_Down if state.preset == .Orbit else .Orbit
}

// Apply one frame of input to the camera. It reads nothing but the Input_Frame, so a script can
// drive it. viewport is the size in pixels of the area the camera renders to.
//
//	2d: dragging with any button pans, the wheel zooms.
//	3d: dragging with the left button orbits, dragging with the right or middle button pans in
//	    the ground plane, the wheel zooms. F2 switches between the presets.
camera_update :: proc(state: ^Camera_State, input: Input_Frame, viewport: [2]f32) {
	if .F2 in input.keys_pressed {
		camera_toggle_preset(state)
	}
	if viewport.x < 1 || viewport.y < 1 {
		return
	}
	zoom := math.pow(f32(ZOOM_FACTOR_PER_STEP), -input.wheel.y)
	switch state.preset {
	case .Top_Down:
		if input.buttons_down & {.Left, .Right, .Middle} != {} {
			// The point under the cursor stays under it: the target moves against the drag.
			per_pixel := state.ortho_height / viewport.y
			state.target.x -= input.mouse_delta.x * per_pixel
			state.target.z -= input.mouse_delta.y * per_pixel
		}
		state.ortho_height = clamp(state.ortho_height * zoom, ORTHO_HEIGHT_MIN, ORTHO_HEIGHT_MAX)
	case .Orbit:
		if .Left in input.buttons_down {
			state.yaw -= input.mouse_delta.x * ORBIT_RADIANS_PER_PIXEL
			state.pitch = clamp(
				state.pitch + input.mouse_delta.y * ORBIT_RADIANS_PER_PIXEL,
				PITCH_MIN,
				PITCH_MAX,
			)
		}
		if input.buttons_down & {.Right, .Middle} != {} {
			sin_yaw, cos_yaw := math.sin(state.yaw), math.cos(state.yaw)
			right := [3]f32{cos_yaw, 0, -sin_yaw}
			forward := [3]f32{-sin_yaw, 0, -cos_yaw} // Toward the target, along the ground
			per_pixel := 2 * state.distance * math.tan(0.5 * f32(CAMERA_FOVY_RADIANS)) / viewport.y
			// Depth along the ground is foreshortened by the pitch.
			forward_per_pixel := per_pixel / max(math.sin(state.pitch), 0.2)
			state.target -= right * (input.mouse_delta.x * per_pixel)
			state.target += forward * (input.mouse_delta.y * forward_per_pixel)
		}
		state.distance = clamp(state.distance * zoom, DISTANCE_MIN, DISTANCE_MAX)
	}
}

// Frame an axis-aligned box: the target moves to its center, and both presets are zoomed so
// that the whole box is visible in a viewport of the given size. Yaw and pitch stay as they are.
camera_fit :: proc(state: ^Camera_State, box_min, box_max: [3]f32, viewport: [2]f32) {
	aspect := viewport.x / max(viewport.y, 1)
	extent := box_max - box_min
	state.target = (box_min + box_max) * 0.5

	state.ortho_height = clamp(
		max(extent.z, extent.x / aspect) * FIT_MARGIN,
		ORTHO_HEIGHT_MIN,
		ORTHO_HEIGHT_MAX,
	)

	// The smallest distance at which the eight corners of the box, seen along the preset's
	// current yaw and pitch, all lie inside the viewport. A corner at the offset o from the
	// target is at the depth distance + dot(o, forward), and it fits when its offset across the
	// view divided by that depth stays within the tangent of the half field of view.
	sin_yaw, cos_yaw := math.sin(state.yaw), math.cos(state.yaw)
	sin_pitch, cos_pitch := math.sin(state.pitch), math.cos(state.pitch)
	forward := [3]f32{-cos_pitch * sin_yaw, -sin_pitch, -cos_pitch * cos_yaw}
	right := [3]f32{cos_yaw, 0, -sin_yaw}
	up := linalg.cross(right, forward)
	tan_vertical := math.tan(0.5 * f32(CAMERA_FOVY_RADIANS))
	tan_horizontal := tan_vertical * aspect
	half := 0.5 * extent
	needed := f32(0)
	for corner in 0 ..< 8 {
		offset := [3]f32 {
			half.x if corner & 1 == 0 else -half.x,
			half.y if corner & 2 == 0 else -half.y,
			half.z if corner & 4 == 0 else -half.z,
		}
		across := abs(linalg.dot(offset, right)) * FIT_MARGIN / tan_horizontal
		high := abs(linalg.dot(offset, up)) * FIT_MARGIN / tan_vertical
		needed = max(needed, max(across, high) - linalg.dot(offset, forward))
	}
	// The eye stays outside the sphere around the box.
	needed = max(needed, 0.5 * linalg.length(extent) * FIT_MARGIN)
	state.distance = clamp(needed, DISTANCE_MIN, DISTANCE_MAX)
}

// viewport_height is the height in pixels of the window, for the shift of the target
// (screen_shift); the demo scene passes nothing and has no shift.
camera_to_raylib :: proc(state: Camera_State, viewport_height: f32 = 0) -> rl.Camera3D {
	camera: rl.Camera3D
	camera.target = state.target
	shift_right: [3]f32 // The direction that points to the right on the screen
	shift_per_pixel: f32 // World units per pixel at the target
	switch state.preset {
	case .Top_Down:
		camera.position = state.target + {0, TOP_DOWN_EYE_HEIGHT, 0}
		// Looking straight down, (0, 1, 0) would lie along the view direction.
		camera.up = {0, 0, -1}
		camera.fovy = state.ortho_height // In an orthographic projection, fovy is the visible height
		camera.projection = .ORTHOGRAPHIC
		shift_right = {1, 0, 0}
		shift_per_pixel = state.ortho_height / max(viewport_height, 1)
	case .Orbit:
		cos_pitch := math.cos(state.pitch)
		camera.position =
			state.target +
			[3]f32 {
					cos_pitch * math.sin(state.yaw),
					math.sin(state.pitch),
					cos_pitch * math.cos(state.yaw),
				} *
				state.distance
		camera.up = {0, 1, 0}
		camera.fovy = CAMERA_FOVY_DEGREES
		camera.projection = .PERSPECTIVE
		shift_right = {math.cos(state.yaw), 0, -math.sin(state.yaw)}
		shift_per_pixel =
			2 * state.distance * math.tan(0.5 * f32(CAMERA_FOVY_RADIANS)) / max(viewport_height, 1)
	}
	if state.screen_shift != 0 && viewport_height > 0 {
		// The camera moves to the left, so that the target appears to the right of the center.
		offset := shift_right * (state.screen_shift * shift_per_pixel)
		camera.position -= offset
		camera.target -= offset
	}
	return camera
}

// The clip planes for the camera. The 3d preset scales them with the distance, so that a layout
// a few thousand units away keeps its depth resolution, and one seen from a few units does not
// lose its near side. The fitted overview of x/tools is about 1,700 units away, the planes are
// then at 35 and 4,300, and a depth step is about 0.005 units; raylib's default planes (0.05 and
// 4,000) would give about 3.6 units there. The 2d preset keeps the defaults: its eye is 100 above a
// layout about one unit high.
camera_clip_planes :: proc(state: Camera_State) -> (near, far: f64) {
	switch state.preset {
	case .Top_Down:
		return CLIP_NEAR_DEFAULT, CLIP_FAR_DEFAULT
	case .Orbit:
		return clamp(f64(state.distance) * 0.02, 0.1, 40), f64(state.distance) + 2600
	}
	return CLIP_NEAR_DEFAULT, CLIP_FAR_DEFAULT
}
