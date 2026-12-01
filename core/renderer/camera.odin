package renderer

import "core:math"
import "core:math/linalg"
import rl "vendor:raylib"

// Convention for the whole renderer: the ground plane is raylib's X-Z plane, and height is
// raylib's Y. The layout's x and y are raylib's X and Z, and its z is raylib's Y. Seen from
// above, +X is to the right and -Z is up on the screen.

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
// distance of about 1,700 in a window of 1280 x 800 (x/tools, measured in the spike), and more in a
// smaller view rectangle: the maxima leave room for a window of a few hundred pixels.
DISTANCE_MAX :: 20000.0
ORTHO_HEIGHT_MIN :: 0.5
ORTHO_HEIGHT_MAX :: 20000.0

// The 2d preset's eye lies this far above its target. It must stay between raylib's near and far
// clip planes, so it has to exceed the height of the tallest thing in the layout.
TOP_DOWN_EYE_HEIGHT :: 100.0

// camera_fit_boxes leaves this much room around the boxes: they fill at most 1 / FIT_MARGIN of
// the view rectangle.
FIT_MARGIN :: 1.1

// The 3d preset's orientation, fixed so that screenshots compare between runs.
GRAPH_YAW :: 45.0 * math.RAD_PER_DEG
GRAPH_PITCH :: 35.0 * math.RAD_PER_DEG

// raylib's default clip planes, which the 2d preset keeps.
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
	ortho_height: f32, // 2d: world units across the height of the window
}

// An axis-aligned box in raylib's coordinates.
Bounds :: struct {
	min, max: [3]f32,
}

// A rectangle in window pixels, from the top left corner of the window.
Rect :: struct {
	min, max: [2]f32,
}

// The camera that a graph starts with: the 2d preset, and the fixed orientation of the 3d preset.
camera_initial :: proc() -> Camera_State {
	return {
		preset = .Top_Down,
		yaw = GRAPH_YAW,
		pitch = GRAPH_PITCH,
		distance = 40,
		ortho_height = 30,
	}
}

@(private)
camera_toggle_preset :: proc(state: ^Camera_State) {
	state.preset = .Top_Down if state.preset == .Orbit else .Orbit
}

// The directions of the 3d preset's camera: toward the target, to the right on the screen, and up
// on the screen.
@(private)
orbit_basis :: proc(yaw, pitch: f32) -> (forward, right, up: [3]f32) {
	sin_yaw, cos_yaw := math.sin(yaw), math.cos(yaw)
	sin_pitch, cos_pitch := math.sin(pitch), math.cos(pitch)
	forward = {-cos_pitch * sin_yaw, -sin_pitch, -cos_pitch * cos_yaw}
	right = {cos_yaw, 0, -sin_yaw}
	up = linalg.cross(right, forward)
	return
}

// Applies one frame of input to the camera. It reads nothing but the Input_Frame, so a script can
// drive it. window is the size in pixels of the window that the camera renders to.
//
//	2d: dragging with any button pans, the wheel zooms.
//	3d: dragging with the left button orbits, dragging with the right or middle button pans in
//	    the ground plane, the wheel zooms.
//	F2 switches between the presets.
camera_update :: proc(state: ^Camera_State, input: Input_Frame, window: [2]f32) {
	if .F2 in input.keys_pressed {
		camera_toggle_preset(state)
	}
	if window.x < 1 || window.y < 1 {
		return
	}
	zoom := math.pow(f32(ZOOM_FACTOR_PER_STEP), -input.wheel.y)
	switch state.preset {
	case .Top_Down:
		if input.buttons_down & {.Left, .Right, .Middle} != {} {
			// The point under the pointer stays under it: the target moves against the drag.
			per_pixel := state.ortho_height / window.y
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
			ahead := [3]f32{-sin_yaw, 0, -cos_yaw} // Toward the target, along the ground
			per_pixel := 2 * state.distance * math.tan(0.5 * f32(CAMERA_FOVY_RADIANS)) / window.y
			// Depth along the ground is foreshortened by the pitch.
			ahead_per_pixel := per_pixel / max(math.sin(state.pitch), 0.2)
			state.target -= right * (input.mouse_delta.x * per_pixel)
			state.target += ahead * (input.mouse_delta.y * ahead_per_pixel)
		}
		state.distance = clamp(state.distance * zoom, DISTANCE_MIN, DISTANCE_MAX)
	}
}

// Frames boxes: the target moves to the middle of what they cover, and the camera is zoomed so
// that every corner of every box lies inside view_rect once camera_to_raylib has put the target
// at its centre. Yaw and pitch stay as they are. The camera renders to the whole window, which
// the panels cover in part, so window gives the scale of a pixel and view_rect the area to fill.
// In the 2d preset the target's height is that of the highest box, so that the eye lies above all
// of them.
camera_fit_boxes :: proc(state: ^Camera_State, boxes: []Bounds, window: [2]f32, view_rect: Rect) {
	view := view_rect.max - view_rect.min
	if len(boxes) == 0 || window.x < 1 || window.y < 1 || view.x < 1 || view.y < 1 {
		return
	}
	low, high := boxes[0].min, boxes[0].max
	for box in boxes[1:] {
		low = {min(low.x, box.min.x), min(low.y, box.min.y), min(low.z, box.min.z)}
		high = {max(high.x, box.max.x), max(high.y, box.max.y), max(high.z, box.max.z)}
	}
	extent := high - low
	middle := (low + high) * 0.5

	switch state.preset {
	case .Top_Down:
		// The visible height is that of the window, so a pixel is ortho_height / window.y units.
		needed := window.y * max(extent.x / view.x, extent.z / view.y) * FIT_MARGIN
		state.ortho_height = clamp(needed, ORTHO_HEIGHT_MIN, ORTHO_HEIGHT_MAX)
		state.target = {middle.x, high.y, middle.z}
	case .Orbit:
		forward, right, up := orbit_basis(state.yaw, state.pitch)
		// The target goes to the middle of the range that the corners cover across and up.
		across_low, across_high := f32(math.F32_MAX), f32(-math.F32_MAX)
		up_low, up_high := f32(math.F32_MAX), f32(-math.F32_MAX)
		for box in boxes {
			for corner in 0 ..< 8 {
				point := box_corner(box, corner)
				across_low = min(across_low, linalg.dot(point, right))
				across_high = max(across_high, linalg.dot(point, right))
				up_low = min(up_low, linalg.dot(point, up))
				up_high = max(up_high, linalg.dot(point, up))
			}
		}
		target :=
			middle +
			right * (0.5 * (across_low + across_high) - linalg.dot(middle, right)) +
			up * (0.5 * (up_low + up_high) - linalg.dot(middle, up))

		// The smallest distance at which every corner lies inside view_rect. A corner at the offset
		// o from the target is at the depth z = distance + f, with f = dot(o, forward), and at the
		// offsets a = dot(o, right) and b = dot(o, up) across the view. A unit at depth 1 is
		// scale = window.y / (2 * tan(fovy / 2)) pixels wide. camera_to_raylib moves the camera
		// sideways by the shift of the rectangle's centre from the window's, which moves what lies
		// nearer or farther than the target by a different number of pixels, so the corner's pixel
		// from the rectangle's centre is (a * scale - shift.x * f) / z across and
		// (-b * scale - shift.y * f) / z down. It must lie within half the rectangle, less the
		// margin.
		tan_vertical := math.tan(0.5 * f32(CAMERA_FOVY_RADIANS))
		scale := window.y / (2 * tan_vertical)
		shift := (view_rect.min + view_rect.max) * 0.5 - window * 0.5
		half := view * 0.5
		needed := f32(0)
		reach := f32(0)
		for box in boxes {
			for corner in 0 ..< 8 {
				offset := box_corner(box, corner) - target
				depth := linalg.dot(offset, forward)
				across :=
					abs(linalg.dot(offset, right) * scale - shift.x * depth) * FIT_MARGIN / half.x
				vertical :=
					abs(linalg.dot(offset, up) * scale + shift.y * depth) * FIT_MARGIN / half.y
				needed = max(needed, max(across, vertical) - depth)
				reach = max(reach, linalg.length(offset))
			}
		}
		// The eye stays outside the sphere around the boxes, so every corner lies in front of it.
		needed = max(needed, reach * FIT_MARGIN)
		state.distance = clamp(needed, DISTANCE_MIN, DISTANCE_MAX)
		state.target = target
	}
}

// A corner of a box: bit 0 picks min or max x, bit 1 y, bit 2 z.
@(private)
box_corner :: proc(box: Bounds, corner: int) -> [3]f32 {
	return {
		box.min.x if corner & 1 == 0 else box.max.x,
		box.min.y if corner & 2 == 0 else box.max.y,
		box.min.z if corner & 4 == 0 else box.max.z,
	}
}

// The raylib camera for a state. The target appears at the centre of view_rect, not at the centre
// of the window.
camera_to_raylib :: proc(state: Camera_State, window: [2]f32, view_rect: Rect) -> rl.Camera3D {
	camera: rl.Camera3D
	camera.target = state.target
	right, up: [3]f32 // The directions that point right and up on the screen
	units_per_pixel: f32 // At the target
	switch state.preset {
	case .Top_Down:
		camera.position = state.target + {0, TOP_DOWN_EYE_HEIGHT, 0}
		// Looking straight down, (0, 1, 0) would lie along the view direction.
		camera.up = {0, 0, -1}
		camera.fovy = state.ortho_height // In an orthographic projection, fovy is the visible height
		camera.projection = .ORTHOGRAPHIC
		right, up = {1, 0, 0}, {0, 0, -1}
		units_per_pixel = state.ortho_height / max(window.y, 1)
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
		_, right, up = orbit_basis(state.yaw, state.pitch)
		units_per_pixel =
			2 * state.distance * math.tan(0.5 * f32(CAMERA_FOVY_RADIANS)) / max(window.y, 1)
	}
	// The camera moves against the shift, so that what it looks at appears at the shift: to the
	// left to show the target to the right of the window's centre, and up to show it below.
	shift := (view_rect.min + view_rect.max) * 0.5 - window * 0.5
	offset := (right * -shift.x + up * shift.y) * units_per_pixel
	camera.position += offset
	camera.target += offset
	return camera
}

// The clip planes for the camera. The 3d preset scales them with the distance, so that a layout a
// few thousand units away keeps its depth resolution, and one seen from a few units does not
// lose its near side. The fitted overview of x/tools is about 1,700 units away, the planes are
// then at 34 and 4,300, and a depth step is about 0.005 units, where raylib's default planes (0.05
// and 4,000) would give about 3.6 there. The 2d preset keeps the defaults: its eye is 100 above
// the highest box.
camera_clip_planes :: proc(state: Camera_State) -> (near, far: f64) {
	switch state.preset {
	case .Top_Down:
		return CLIP_NEAR_DEFAULT, CLIP_FAR_DEFAULT
	case .Orbit:
		return clamp(f64(state.distance) * 0.02, 0.1, 40), f64(state.distance) + 2600
	}
	return CLIP_NEAR_DEFAULT, CLIP_FAR_DEFAULT
}
