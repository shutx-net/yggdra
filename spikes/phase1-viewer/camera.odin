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
DISTANCE_MAX :: 1500.0
ORTHO_HEIGHT_MIN :: 0.5
ORTHO_HEIGHT_MAX :: 3000.0

// The 2d preset's eye lies this far above its target. It must stay between raylib's near and
// far clip planes, so it has to exceed the height of the tallest thing in the scene.
TOP_DOWN_EYE_HEIGHT :: 100.0

// camera_fit leaves this much room around the box.
FIT_MARGIN :: 1.1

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
}

camera_default :: proc() -> Camera_State {
	return {preset = .Orbit, yaw = 0.6, pitch = 0.6, distance = 40, ortho_height = 30}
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

	// A sphere around the box fits in the narrower of the two fields of view.
	radius := 0.5 * linalg.length(extent)
	half_vertical := 0.5 * f32(CAMERA_FOVY_RADIANS)
	half_horizontal := math.atan(math.tan(half_vertical) * aspect)
	state.distance = clamp(
		radius / math.sin(min(half_vertical, half_horizontal)) * FIT_MARGIN,
		DISTANCE_MIN,
		DISTANCE_MAX,
	)
}

camera_to_raylib :: proc(state: Camera_State) -> rl.Camera3D {
	camera: rl.Camera3D
	camera.target = state.target
	switch state.preset {
	case .Top_Down:
		camera.position = state.target + {0, TOP_DOWN_EYE_HEIGHT, 0}
		// Looking straight down, (0, 1, 0) would lie along the view direction.
		camera.up = {0, 0, -1}
		camera.fovy = state.ortho_height // In an orthographic projection, fovy is the visible height
		camera.projection = .ORTHOGRAPHIC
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
	}
	return camera
}
