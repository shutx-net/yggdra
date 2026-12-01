package renderer

import "../graph"
import "../layout"
import "../snapshot"
import "../view"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:testing"
import rl "vendor:raylib"

// Odin compiles a package's _test.odin files into the package itself, so everything here that is
// not a test is private to the file, and importers do not see it.
//
// These tests open no window. They call no raylib procedure that needs one: the projection that
// they check against is built from raymath's matrices, the ones raylib's BeginMode3D uses, which
// are plain Odin procedures.

@(private = "file")
expect_near :: proc(
	t: ^testing.T,
	got, want, tolerance: f32,
	what: string,
	loc := #caller_location,
) {
	testing.expectf(
		t,
		abs(got - want) <= tolerance && !math.is_nan(got),
		"%s is %v, want %v (within %v)",
		what,
		got,
		want,
		tolerance,
		loc = loc,
	)
}

@(private = "file")
expect_near_vec :: proc(
	t: ^testing.T,
	got, want: [3]f32,
	tolerance: f32,
	what: string,
	loc := #caller_location,
) {
	ok := true
	for axis in 0 ..< 3 {
		ok &&= abs(got[axis] - want[axis]) <= tolerance && !math.is_nan(got[axis])
	}
	testing.expectf(t, ok, "%s is %v, want %v (within %v)", what, got, want, tolerance, loc = loc)
}

// The pixel of a point and its depth along the view direction, as raylib's BeginMode3D would show
// it in a window of that size: raymath's look-at and projection matrices, then the divide by w.
@(private = "file")
oracle_project :: proc(
	camera: rl.Camera3D,
	window: [2]f32,
	point: [3]f32,
	near, far: f64,
) -> (
	pixel: [2]f32,
	depth: f32,
) {
	aspect := window.x / window.y
	view := rl.MatrixLookAt(camera.position, camera.target, camera.up)
	projection: rl.Matrix
	if camera.projection == .PERSPECTIVE {
		projection = rl.MatrixPerspective(
			f32(f64(camera.fovy) * math.RAD_PER_DEG),
			aspect,
			f32(near),
			f32(far),
		)
	} else {
		top := camera.fovy / 2
		right := top * aspect
		projection = rl.MatrixOrtho(-right, right, -top, top, f32(near), f32(far))
	}
	in_view := view * [4]f32{point.x, point.y, point.z, 1}
	clip := projection * in_view
	ndc := clip.xyz / clip.w
	return {(ndc.x + 1) * 0.5 * window.x, (1 - ndc.y) * 0.5 * window.y}, -in_view.z
}

// The panels of the viewer in a window of the given size: 280 on the left, 320 on the right, and a
// status bar of 24 at the bottom.
@(private = "file")
panels_rect :: proc(window: [2]f32) -> Rect {
	return {{280, 0}, {window.x - 320, window.y - 24}}
}

@(private = "file")
rect_centre :: proc(rect: Rect) -> [2]f32 {
	return (rect.min + rect.max) * 0.5
}

@(private = "file")
orbit_state :: proc() -> Camera_State {
	return {
		preset = .Orbit,
		target = {1, 2, 3},
		yaw = 0.6,
		pitch = 0.6,
		distance = 40,
		ortho_height = 30,
	}
}

@(private = "file")
top_down_state :: proc() -> Camera_State {
	return {
		preset = .Top_Down,
		target = {1, 2, 3},
		yaw = 0.6,
		pitch = 0.6,
		distance = 40,
		ortho_height = 30,
	}
}

// ---------------------------------------------------------------------------
// Cycle 4: the camera.

@(test)
test_the_initial_camera_is_the_2d_view_with_the_orientation_of_the_3d_view :: proc(t: ^testing.T) {
	state := camera_initial()
	testing.expect_value(t, state.preset, Camera_Preset.Top_Down)
	expect_near(t, state.yaw, 45 * math.RAD_PER_DEG, 1e-6, "yaw")
	expect_near(t, state.pitch, 35 * math.RAD_PER_DEG, 1e-6, "pitch")
	testing.expect(t, state.distance > 0 && state.ortho_height > 0, "the zoom is positive")
}

@(test)
test_the_left_button_orbits_in_the_3d_preset :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	state := orbit_state()
	camera_update(&state, {buttons_down = {.Left}, mouse_delta = {10, 4}}, window)
	expect_near(t, state.yaw, 0.6 - 10 * 0.005, 1e-6, "yaw after a drag to the right")
	expect_near(t, state.pitch, 0.6 + 4 * 0.005, 1e-6, "pitch after a drag down")
	testing.expect_value(t, state.target, [3]f32{1, 2, 3})
	testing.expect_value(t, state.distance, f32(40))
	testing.expect_value(t, state.preset, Camera_Preset.Orbit)

	camera_update(&state, {buttons_down = {.Left}, mouse_delta = {-30, -10}}, window)
	expect_near(t, state.yaw, 0.6 - 0.05 + 0.15, 1e-6, "yaw after a drag to the left")
	expect_near(t, state.pitch, 0.6 + 0.02 - 0.05, 1e-6, "pitch after a drag up")

	// The pitch stays between 3 and 89 degrees, however far the pointer moves.
	camera_update(&state, {buttons_down = {.Left}, mouse_delta = {0, 1e6}}, window)
	expect_near(t, state.pitch, 89 * math.RAD_PER_DEG, 1e-6, "the highest pitch")
	camera_update(&state, {buttons_down = {.Left}, mouse_delta = {0, -1e6}}, window)
	expect_near(t, state.pitch, 3 * math.RAD_PER_DEG, 1e-6, "the lowest pitch")

	// Without the left button the pointer's movement does nothing.
	before := state
	camera_update(&state, {mouse_delta = {50, 50}}, window)
	testing.expect_value(t, state, before)
}

@(test)
test_the_right_and_the_middle_button_pan_in_the_ground_plane_in_the_3d_preset :: proc(
	t: ^testing.T,
) {
	window := [2]f32{1280, 800}
	for button in ([?]Mouse_Button{.Right, .Middle}) {
		state := Camera_State {
			preset       = .Orbit,
			target       = {1, 2, 3},
			yaw          = 0,
			pitch        = 0.6,
			distance     = 100,
			ortho_height = 30,
		}
		per_pixel := 2 * f32(100) * math.tan(0.5 * f32(CAMERA_FOVY_RADIANS)) / 800

		// Yaw 0: the camera is on the +Z side, screen right is +X, and away from it is -Z.
		camera_update(&state, {buttons_down = {button}, mouse_delta = {10, 0}}, window)
		expect_near_vec(
			t,
			state.target,
			{1 - 10 * per_pixel, 2, 3},
			1e-4,
			"target after a drag to the right",
		)
		camera_update(&state, {buttons_down = {button}, mouse_delta = {0, 10}}, window)
		expect_near_vec(
			t,
			state.target,
			{1 - 10 * per_pixel, 2, 3 - 10 * per_pixel / math.sin(f32(0.6))},
			1e-4,
			"target after a drag down",
		)
		testing.expect_value(t, state.yaw, f32(0))
		testing.expect_value(t, state.pitch, f32(0.6))
		testing.expect_value(t, state.distance, f32(100))
	}

	// A quarter turn: screen right is -Z.
	state := Camera_State {
		preset       = .Orbit,
		yaw          = math.PI / 2,
		pitch        = 1.0,
		distance     = 100,
		ortho_height = 30,
	}
	per_pixel := 2 * f32(100) * math.tan(0.5 * f32(CAMERA_FOVY_RADIANS)) / 800
	camera_update(&state, {buttons_down = {.Right}, mouse_delta = {10, 0}}, window)
	expect_near_vec(t, state.target, {0, 0, 10 * per_pixel}, 1e-4, "target after a quarter turn")
}

@(test)
test_a_pan_keeps_the_point_under_the_pointer :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	whole := Rect{{0, 0}, window}
	near, far := f64(0.05), f64(4000)
	delta := [2]f32{20, -12}
	for preset in Camera_Preset {
		for button in ([?]Mouse_Button{.Right, .Middle}) {
			state := Camera_State {
				preset       = preset,
				target       = {500, 3, 400},
				yaw          = GRAPH_YAW,
				pitch        = GRAPH_PITCH,
				distance     = 100,
				ortho_height = 100,
			}
			before := camera_to_raylib(state, window, whole)
			point := state.target
			start, _ := oracle_project(before, window, point, near, far)
			camera_update(&state, {buttons_down = {button}, mouse_delta = delta}, window)
			after := camera_to_raylib(state, window, whole)
			moved, _ := oracle_project(after, window, point, near, far)
			expect_near(t, moved.x, start.x + delta.x, 0.5, "x of the dragged point")
			expect_near(t, moved.y, start.y + delta.y, 0.5, "y of the dragged point")
		}
	}
}

@(test)
test_any_button_pans_in_the_2d_preset :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	for button in Mouse_Button {
		state := top_down_state()
		camera_update(&state, {buttons_down = {button}, mouse_delta = {16, -8}}, window)
		per_pixel := f32(30) / 800
		// The point under the pointer stays under it: the target moves against the drag.
		expect_near_vec(
			t,
			state.target,
			{1 - 16 * per_pixel, 2, 3 + 8 * per_pixel},
			1e-5,
			"target after a pan",
		)
		testing.expect_value(t, state.ortho_height, f32(30))
		testing.expect_value(t, state.yaw, f32(0.6))
		testing.expect_value(t, state.pitch, f32(0.6))
	}
	// No button, no pan.
	state := top_down_state()
	camera_update(&state, {mouse_delta = {16, -8}}, window)
	testing.expect_value(t, state, top_down_state())
}

@(test)
test_the_wheel_zooms_by_1_1_per_step_within_the_clamps :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}

	state := orbit_state()
	camera_update(&state, {wheel = {0, 1}}, window)
	expect_near(t, state.distance, 40 / 1.1, 1e-4, "distance after one step in")
	camera_update(&state, {wheel = {0, -3}}, window)
	expect_near(
		t,
		state.distance,
		40 / 1.1 * 1.1 * 1.1 * 1.1,
		1e-3,
		"distance after three steps out",
	)
	camera_update(&state, {wheel = {0, 0.5}}, window)
	expect_near(
		t,
		state.distance,
		40 * 1.1 * 1.1 / math.sqrt(f32(1.1)),
		1e-3,
		"distance after half a step",
	)
	// The horizontal wheel does nothing.
	before := state
	camera_update(&state, {wheel = {5, 0}}, window)
	testing.expect_value(t, state, before)
	testing.expect_value(t, state.ortho_height, f32(30))

	state = top_down_state()
	camera_update(&state, {wheel = {0, 2}}, window)
	expect_near(t, state.ortho_height, 30 / 1.21, 1e-4, "ortho height after two steps in")
	testing.expect_value(t, state.distance, f32(40))

	// The clamps.
	state = orbit_state()
	state.distance = 1
	camera_update(&state, {wheel = {0, 100}}, window)
	testing.expect_value(t, state.distance, f32(DISTANCE_MIN))
	state.distance = DISTANCE_MAX - 1
	camera_update(&state, {wheel = {0, -5}}, window)
	testing.expect_value(t, state.distance, f32(DISTANCE_MAX))
	state = top_down_state()
	state.ortho_height = 1
	camera_update(&state, {wheel = {0, 100}}, window)
	testing.expect_value(t, state.ortho_height, f32(ORTHO_HEIGHT_MIN))
	state.ortho_height = ORTHO_HEIGHT_MAX - 1
	camera_update(&state, {wheel = {0, -5}}, window)
	testing.expect_value(t, state.ortho_height, f32(ORTHO_HEIGHT_MAX))
}

@(test)
test_f2_switches_the_preset_and_nothing_else_does :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	state := top_down_state()
	camera_update(&state, {keys_pressed = {.F2}}, window)
	testing.expect_value(t, state.preset, Camera_Preset.Orbit)
	expected := orbit_state()
	testing.expect_value(t, state, expected)
	camera_update(&state, {keys_pressed = {.F2}}, window)
	testing.expect_value(t, state.preset, Camera_Preset.Top_Down)

	// The release and other keys do not.
	camera_update(&state, {keys_released = {.F2}, keys_pressed = {.Tab, .Escape, .A}}, window)
	testing.expect_value(t, state.preset, Camera_Preset.Top_Down)
	// F2 and a wheel step in one frame: both apply.
	camera_update(&state, {keys_pressed = {.F2}, wheel = {0, 1}}, window)
	testing.expect_value(t, state.preset, Camera_Preset.Orbit)
	expect_near(t, state.distance, 40 / 1.1, 1e-4, "distance")
}

@(test)
test_a_window_without_area_changes_no_number_but_the_preset :: proc(t: ^testing.T) {
	for window in ([?][2]f32{{0, 0}, {0, 800}, {1280, 0}, {0.5, 0.5}}) {
		for preset in Camera_Preset {
			state := orbit_state()
			state.preset = preset
			camera_update(
				&state,
				{buttons_down = {.Left, .Right}, mouse_delta = {30, 30}, wheel = {0, 1}},
				window,
			)
			expected := orbit_state()
			expected.preset = preset
			testing.expectf(
				t,
				state == expected,
				"window %v: the camera changed to %v",
				window,
				state,
			)
		}
	}
	state := top_down_state()
	camera_update(&state, {keys_pressed = {.F2}}, {0, 0})
	testing.expect_value(t, state.preset, Camera_Preset.Orbit)
}

// The windows and the rectangles that a view fills: the viewer's panels in two window sizes, the
// whole window, and a narrow and a flat rectangle.
@(private = "file")
Frame_Case :: struct {
	window: [2]f32,
	rect:   Rect,
}

@(private = "file")
frame_cases :: proc() -> [5]Frame_Case {
	return {
		{{1280, 800}, panels_rect({1280, 800})},
		{{1024, 640}, panels_rect({1024, 640})},
		{{1280, 800}, {{0, 0}, {1280, 800}}},
		{{800, 600}, {{100, 50}, {280, 550}}},
		{{1280, 800}, {{280, 0}, {960, 200}}},
	}
}

// Boxes in raylib's coordinates: the whole layout seen flat and with layers, a few small ones,
// distant ones, and one box with no extent.
@(private = "file")
BOX_SETS := [?][]Bounds {
	{{min = {0, 0, 0}, max = {1000, 1.4, 1000}}},
	{{min = {0, 0, 0}, max = {1000, 410, 1000}}},
	{{min = {480, 0, 300}, max = {520, 6, 340}}},
	{{min = {0, 0, 0}, max = {10, 5, 10}}, {min = {990, 200, 990}, max = {1000, 210, 1000}}},
	{{min = {200, 0, 700}, max = {200, 0, 700}}},
}

// The orientations that the 3d preset is checked at.
@(private = "file")
ORIENTATIONS :: [?][2]f32 {
	{GRAPH_YAW, GRAPH_PITCH},
	{0, 89 * math.RAD_PER_DEG},
	{200 * math.RAD_PER_DEG, 3 * math.RAD_PER_DEG},
	{-100 * math.RAD_PER_DEG, 60 * math.RAD_PER_DEG},
}

// How far from the centre of the rectangle the farthest corner of the boxes lies, as a share of
// the half size of the rectangle (1 is on its edge). It also checks that every corner lies in
// front of the near plane and behind the far plane.
@(private = "file")
fill_of :: proc(
	t: ^testing.T,
	state: Camera_State,
	boxes: []Bounds,
	frame: Frame_Case,
	what: string,
	loc := #caller_location,
) -> f32 {
	camera := camera_to_raylib(state, frame.window, frame.rect)
	near, far := camera_clip_planes(state)
	centre := rect_centre(frame.rect)
	half := (frame.rect.max - frame.rect.min) * 0.5
	worst := f32(0)
	for box in boxes {
		for corner in 0 ..< 8 {
			point := [3]f32 {
				box.min.x if corner & 1 == 0 else box.max.x,
				box.min.y if corner & 2 == 0 else box.max.y,
				box.min.z if corner & 4 == 0 else box.max.z,
			}
			pixel, depth := oracle_project(camera, frame.window, point, near, far)
			testing.expectf(
				t,
				f64(depth) > near && f64(depth) < far,
				"%s: the corner %v is %v away, outside the clip planes %v to %v",
				what,
				point,
				depth,
				near,
				far,
				loc = loc,
			)
			share := max(abs(pixel.x - centre.x) / half.x, abs(pixel.y - centre.y) / half.y)
			testing.expectf(
				t,
				!math.is_nan(share) && share <= 1.0005,
				"%s: the corner %v is at pixel %v, outside the rectangle %v",
				what,
				point,
				pixel,
				frame.rect,
				loc = loc,
			)
			worst = max(worst, share)
		}
	}
	return worst
}

@(test)
test_fitting_boxes_puts_every_corner_inside_the_view_rectangle :: proc(t: ^testing.T) {
	for frame in frame_cases() {
		for boxes, set in BOX_SETS {
			// 2d: fits exactly up to the margin, so the boxes fill 1 / 1.1 of the tighter side.
			state := camera_initial()
			state.preset = .Top_Down
			camera_fit_boxes(&state, boxes, frame.window, frame.rect)
			worst := fill_of(t, state, boxes, frame, "2d")
			if set < 4 {
				expect_near(t, worst, 1 / FIT_MARGIN, 0.01, "2d: the fill of the tighter side")
			}
			// 3d: for each orientation.
			for orientation in ORIENTATIONS {
				state = {
					preset       = .Orbit,
					yaw          = orientation[0],
					pitch        = orientation[1],
					distance     = 40,
					ortho_height = 30,
				}
				camera_fit_boxes(&state, boxes, frame.window, frame.rect)
				worst = fill_of(t, state, boxes, frame, "3d")
				// The sphere around the boxes keeps the eye away, so in a rectangle that is small or
				// narrow, and seen from nearly level, they fill less: only the rectangles that the
				// viewer's panels leave are held to the tight fit.
				if set < 4 &&
				   frame.rect.max.x - frame.rect.min.x > 400 &&
				   frame.rect.max.y - frame.rect.min.y > 400 {
					testing.expectf(
						t,
						worst > 0.85,
						"3d, window %v, rect %v, orientation %v: the boxes fill only %v of the rectangle",
						frame.window,
						frame.rect,
						orientation,
						worst,
					)
				}
			}
		}
	}
}

@(test)
test_fitting_boxes_that_are_larger_than_the_clamps_allow :: proc(t: ^testing.T) {
	boxes := []Bounds{{min = {-1e6, 0, -1e6}, max = {1e6, 1e5, 1e6}}}
	window := [2]f32{1280, 800}
	rect := panels_rect(window)

	state := camera_initial()
	state.preset = .Top_Down
	camera_fit_boxes(&state, boxes, window, rect)
	testing.expect_value(t, state.ortho_height, f32(ORTHO_HEIGHT_MAX))
	state.preset = .Orbit
	camera_fit_boxes(&state, boxes, window, rect)
	testing.expect_value(t, state.distance, f32(DISTANCE_MAX))
	for axis in 0 ..< 3 {
		testing.expect(t, !math.is_nan(state.target[axis]) && !math.is_inf(state.target[axis]))
	}

	// A box with no extent is framed at the smallest zoom.
	point := []Bounds{{min = {200, 0, 700}, max = {200, 0, 700}}}
	state = camera_initial()
	camera_fit_boxes(&state, point, window, rect)
	testing.expect_value(t, state.ortho_height, f32(ORTHO_HEIGHT_MIN))
	state.preset = .Orbit
	camera_fit_boxes(&state, point, window, rect)
	testing.expect_value(t, state.distance, f32(DISTANCE_MIN))
	expect_near_vec(t, state.target, {200, 0, 700}, 1e-3, "the target of a point")

	// No box: nothing changes.
	state = orbit_state()
	camera_fit_boxes(&state, nil, window, rect)
	testing.expect_value(t, state, orbit_state())
}

@(test)
test_a_fit_keeps_the_orientation_and_a_window_without_area_changes_nothing :: proc(t: ^testing.T) {
	boxes := []Bounds{{min = {0, 0, 0}, max = {1000, 410, 1000}}}
	window := [2]f32{1280, 800}
	state := orbit_state()
	camera_fit_boxes(&state, boxes, window, panels_rect(window))
	testing.expect(t, state.distance > 1000, "the distance is fitted to a layout 1000 units wide")
	testing.expect_value(t, state.yaw, orbit_state().yaw)
	testing.expect_value(t, state.pitch, orbit_state().pitch)
	testing.expect_value(t, state.preset, Camera_Preset.Orbit)
	expect_near_vec(t, state.target, state.target, 0, "the target is a number")

	for case_window in ([?][2]f32{{0, 0}, {1280, 0}}) {
		state = orbit_state()
		camera_fit_boxes(&state, boxes, case_window, {{0, 0}, {10, 10}})
		testing.expect_value(t, state, orbit_state())
	}
	// A rectangle without area changes nothing either.
	state = orbit_state()
	camera_fit_boxes(&state, boxes, window, {{280, 0}, {280, 700}})
	testing.expect_value(t, state, orbit_state())
}

@(test)
test_the_target_appears_at_the_centre_of_the_view_rectangle :: proc(t: ^testing.T) {
	states := [?]Camera_State {
		{
			preset = .Orbit,
			target = {500, 100, 400},
			yaw = GRAPH_YAW,
			pitch = GRAPH_PITCH,
			distance = 1700,
			ortho_height = 30,
		},
		{
			preset = .Orbit,
			target = {-30, 0, 20},
			yaw = 2,
			pitch = 1.2,
			distance = 3,
			ortho_height = 30,
		},
		{
			preset = .Orbit,
			target = {0, 0, 0},
			yaw = -4,
			pitch = 0.1,
			distance = 4000,
			ortho_height = 30,
		},
		{
			preset = .Top_Down,
			target = {500, 0.7, 400},
			yaw = 0.6,
			pitch = 0.6,
			distance = 40,
			ortho_height = 900,
		},
		{
			preset = .Top_Down,
			target = {5, 0, 5},
			yaw = 0.6,
			pitch = 0.6,
			distance = 40,
			ortho_height = 1,
		},
	}
	for frame in frame_cases() {
		for state in states {
			camera := camera_to_raylib(state, frame.window, frame.rect)
			near, far := camera_clip_planes(state)
			pixel, depth := oracle_project(camera, frame.window, state.target, near, far)
			centre := rect_centre(frame.rect)
			what := "the pixel of the target"
			expect_near(t, pixel.x, centre.x, 0.05, what)
			expect_near(t, pixel.y, centre.y, 0.05, what)
			testing.expect(t, depth > 0, "the target lies in front of the camera")
		}
	}
}

@(test)
test_a_view_rectangle_that_fills_the_window_is_the_plain_camera :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	whole := Rect{{0, 0}, window}

	state := orbit_state()
	camera := camera_to_raylib(state, window, whole)
	testing.expect_value(t, camera.projection, rl.CameraProjection.PERSPECTIVE)
	expect_near(t, camera.fovy, 45, 1e-5, "fovy")
	expect_near_vec(t, camera.up, {0, 1, 0}, 0, "up")
	expect_near_vec(t, camera.target, state.target, 1e-5, "target")
	toward_eye := [3]f32 {
		math.cos(state.pitch) * math.sin(state.yaw),
		math.sin(state.pitch),
		math.cos(state.pitch) * math.cos(state.yaw),
	}
	expect_near_vec(
		t,
		camera.position,
		state.target + toward_eye * state.distance,
		1e-4,
		"position",
	)

	state = top_down_state()
	camera = camera_to_raylib(state, window, whole)
	testing.expect_value(t, camera.projection, rl.CameraProjection.ORTHOGRAPHIC)
	expect_near(t, camera.fovy, state.ortho_height, 1e-5, "the visible height")
	expect_near_vec(t, camera.up, {0, 0, -1}, 0, "up")
	expect_near_vec(t, camera.target, state.target, 1e-5, "target")
	expect_near_vec(t, camera.position, state.target + {0, 100, 0}, 1e-4, "position")
}

@(test)
test_a_view_rectangle_off_centre_moves_the_camera_but_not_its_direction :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	for state in ([?]Camera_State{orbit_state(), top_down_state()}) {
		plain := camera_to_raylib(state, window, {{0, 0}, window})
		shifted := camera_to_raylib(state, window, panels_rect(window))
		plain_direction := plain.target - plain.position
		shifted_direction := shifted.target - shifted.position
		expect_near_vec(t, shifted_direction, plain_direction, 1e-4, "the view direction")
		testing.expect_value(t, shifted.up, plain.up)
		testing.expect_value(t, shifted.projection, plain.projection)
		testing.expect_value(t, shifted.fovy, plain.fovy)
		testing.expectf(t, shifted.target != plain.target, "the target moved for %v", state.preset)
	}
}

@(test)
test_the_clip_planes_follow_the_distance_of_the_3d_preset :: proc(t: ^testing.T) {
	near, far := camera_clip_planes(top_down_state())
	expect_near(t, f32(near), 0.05, 1e-6, "the near plane of the 2d preset")
	expect_near(t, f32(far), 4000, 1e-3, "the far plane of the 2d preset")

	Case :: struct {
		distance:  f32,
		near, far: f32,
	}
	cases := [?]Case {
		{0.5, 0.1, 2600.5}, // the near plane stops at 0.1
		{10, 0.2, 2610},
		{1000, 20, 3600},
		{1700, 34, 4300},
		{4000, 40, 6600}, // and at 40
	}
	for entry in cases {
		state := orbit_state()
		state.distance = entry.distance
		near, far = camera_clip_planes(state)
		expect_near(t, f32(near), entry.near, 1e-4, "the near plane")
		expect_near(t, f32(far), entry.far, 1e-2, "the far plane")
	}
}

// ---------------------------------------------------------------------------
// Cycle 5: the projector, rays, and picking.

@(private = "file")
draw_box :: proc(
	low, high: [3]f32,
	depth: i32 = 0,
	index: i32 = 0,
	class: Box_Class = .Package,
	is_group := false,
) -> Draw_Box {
	return {
		min = low,
		max = high,
		center = (low + high) * 0.5,
		size = high - low,
		depth = depth,
		index = index,
		class = class,
		is_group = is_group,
	}
}

// The cameras that the picking tests look through: the fitted overview of a layout in both
// presets, in the viewer's panels, and a zoomed one that looks at a part.
@(private = "file")
CAMERA_LAYOUT := [?]Bounds{{min = {0, 0, 0}, max = {1000, 20, 1000}}}

@(private = "file")
fitted_camera :: proc(preset: Camera_Preset, window: [2]f32, orientation: [2]f32) -> rl.Camera3D {
	state := Camera_State {
		preset       = preset,
		yaw          = orientation[0],
		pitch        = orientation[1],
		distance     = 40,
		ortho_height = 30,
	}
	rect := panels_rect(window)
	camera_fit_boxes(&state, CAMERA_LAYOUT[:], window, rect)
	return camera_to_raylib(state, window, rect)
}

@(test)
test_the_projector_agrees_with_raymath_in_both_presets :: proc(t: ^testing.T) {
	for window in ([?][2]f32{{1280, 800}, {1024, 640}, {800, 600}}) {
		for preset in Camera_Preset {
			for orientation in ORIENTATIONS {
				camera := fitted_camera(preset, window, orientation)
				projector := projector_make(camera, window)
				near, far := f64(0.05), f64(100000)
				checked := 0
				for x in ([?]f32{0, 250, 500, 1000}) {
					for y in ([?]f32{0, 20, 100}) {
						for z in ([?]f32{0, 600, 1000}) {
							point := [3]f32{x, y, z}
							want, want_depth := oracle_project(camera, window, point, near, far)
							got, depth, ok := project(&projector, point)
							if want_depth <= 0.01 && preset == .Orbit {
								testing.expectf(
									t,
									!ok,
									"%v is behind the camera, project says %v",
									point,
									ok,
								)
								continue
							}
							checked += 1
							testing.expectf(t, ok, "%v is in front of the camera", point)
							expect_near(t, got.x, want.x, 0.05, "x of the pixel")
							expect_near(t, got.y, want.y, 0.05, "y of the pixel")
							expect_near(t, depth, want_depth, 0.05, "the depth")
						}
					}
				}
				testing.expectf(
					t,
					checked > 20,
					"only %d points are in front of the camera",
					checked,
				)
			}
		}
	}
}

@(test)
test_a_ray_through_the_pixel_of_a_point_passes_through_the_point :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	checked := 0
	for preset in Camera_Preset {
		for orientation in ORIENTATIONS {
			camera := fitted_camera(preset, window, orientation)
			projector := projector_make(camera, window)
			for x in ([?]f32{0, 500, 1000}) {
				for z in ([?]f32{0, 350, 1000}) {
					point := [3]f32{x, 7, z}
					pixel, _, ok := project(&projector, point)
					if !ok {
						continue
					}
					checked += 1
					origin, direction := screen_ray(&projector, pixel)
					expect_near(
						t,
						linalg.length(direction),
						1,
						1e-4,
						"the length of the direction",
					)
					// The distance from the point to the line of the ray.
					offset := point - origin
					along :=
						offset.x * direction.x + offset.y * direction.y + offset.z * direction.z
					closest := origin + direction * along
					expect_near_vec(
						t,
						closest,
						point,
						0.05,
						"the point on the ray nearest to the point",
					)
					// The ray runs from the camera toward the point, not away from it.
					testing.expectf(t, along > 0, "%v is behind the start of its ray", point)
				}
			}
		}
	}
	// Every point of the fitted layout lies in front of the camera in both presets.
	testing.expect_value(t, checked, 2 * len(ORIENTATIONS) * 9)
}

@(test)
test_the_ray_through_the_centre_of_the_window_follows_the_camera :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	whole := Rect{{0, 0}, window}
	state := camera_initial()
	state.preset = .Orbit
	state.target = {500, 0, 400}
	state.distance = 900
	camera := camera_to_raylib(state, window, whole)
	projector := projector_make(camera, window)
	origin, direction := screen_ray(&projector, window * 0.5)
	expect_near_vec(
		t,
		origin,
		camera.position,
		1e-3,
		"the start of the ray of a perspective camera",
	)
	wanted := camera.target - camera.position
	wanted = wanted / linalg.length(wanted)
	expect_near_vec(t, direction, wanted, 1e-5, "the direction toward the target")

	state.preset = .Top_Down
	state.ortho_height = 400
	camera = camera_to_raylib(state, window, whole)
	projector = projector_make(camera, window)
	origin, direction = screen_ray(&projector, window * 0.5)
	// An orthographic ray starts on the plane of the eye, straight above the pixel's point.
	expect_near_vec(t, origin, camera.position, 1e-3, "the start of the ray at the centre")
	expect_near_vec(t, direction, {0, -1, 0}, 1e-6, "the direction straight down")
	// One pixel to the right is 400 / 800 units to the right, and the same direction.
	origin, direction = screen_ray(&projector, window * 0.5 + {1, 0})
	expect_near_vec(t, origin, camera.position + {0.5, 0, 0}, 1e-3, "one pixel to the right")
	expect_near_vec(t, direction, {0, -1, 0}, 1e-6, "the direction is the same")
}

@(test)
test_a_ray_meets_a_box_where_the_slab_method_says :: proc(t: ^testing.T) {
	low, high := [3]f32{-1, 0, -1}, [3]f32{1, 2, 1}

	distance, hit := ray_box({0, 5, 0}, {0, -1, 0}, low, high)
	testing.expect(t, hit, "a ray from above hits the top")
	expect_near(t, distance, 3, 1e-5, "the distance to the top face")

	distance, hit = ray_box({-5, 1, 0}, {1, 0, 0}, low, high)
	testing.expect(t, hit, "a ray from the side hits")
	expect_near(t, distance, 4, 1e-5, "the distance to the near side")

	// From inside: the distance is 0.
	distance, hit = ray_box({0, 1, 0}, {0, 1, 0}, low, high)
	testing.expect(t, hit, "a ray from inside hits")
	expect_near(t, distance, 0, 0, "the distance from inside")

	// A box behind the start, and a ray that points away.
	_, hit = ray_box({0, 5, 0}, {0, 1, 0}, low, high)
	testing.expect(t, !hit, "a ray pointing away misses")
	_, hit = ray_box({0, -5, 0}, {0, -1, 0}, low, high)
	testing.expect(t, !hit, "a box behind the start is missed")

	// Parallel to a slab and outside it, and parallel and inside it.
	_, hit = ray_box({5, 5, 0}, {0, -1, 0}, low, high)
	testing.expect(t, !hit, "a ray parallel to the box and outside the slab misses")
	_, hit = ray_box({0.5, 5, -0.5}, {0, -1, 0}, low, high)
	testing.expect(t, hit, "a ray parallel to the sides and inside them hits")

	// A slanted ray that passes beside the box, and one that passes through a corner region.
	slanted := [3]f32{1, -1, 0} / math.sqrt(f32(2))
	steep := [3]f32{1, -2, 0} / math.sqrt(f32(5))
	_, hit = ray_box({-5, 5, 0}, slanted, low, high)
	testing.expect(t, hit, "a slanted ray hits (it reaches x = -1 at y = 1)")
	_, hit = ray_box({-5, 5, 0}, steep, low, high)
	testing.expect(t, !hit, "a steeper ray passes under the corner")
	_, hit = ray_box({-5, 5, 3}, slanted, low, high)
	testing.expect(t, !hit, "a ray beside the box in z misses")
}

@(test)
test_picking_returns_the_nearest_box_and_the_deeper_one_at_equal_distance :: proc(t: ^testing.T) {
	down := [3]f32{0, -1, 0}

	// A box with a smaller box on top of it: the one the ray meets first.
	stacked := [?]Draw_Box {
		draw_box({-5, 0, -5}, {5, 10, 5}, 1, 0),
		draw_box({-1, 10, -1}, {1, 12, 1}, 2, 1),
	}
	testing.expect_value(t, pick_box(stacked[:], {0, 100, 0}, down), 1)
	testing.expect_value(t, pick_box(stacked[:], {3, 100, 0}, down), 0)
	testing.expect_value(t, pick_box(stacked[:], {50, 100, 0}, down), -1)
	// The same boxes in the other order.
	reversed := [?]Draw_Box{stacked[1], stacked[0]}
	testing.expect_value(t, pick_box(reversed[:], {0, 100, 0}, down), 0)
	testing.expect_value(t, pick_box(reversed[:], {3, 100, 0}, down), 1)

	// Nothing to pick from.
	testing.expect_value(t, pick_box(nil, {0, 100, 0}, down), -1)

	// A child that shares the top face of its parent: at the same distance, the deeper one wins,
	// whatever the order of the list.
	nested := [?]Draw_Box {
		draw_box({-5, 0, -5}, {5, 10, 5}, 1, 0),
		draw_box({-1, 0, -1}, {1, 10, 1}, 3, 1),
	}
	testing.expect_value(t, pick_box(nested[:], {0, 100, 0}, down), 1)
	testing.expect_value(t, pick_box(nested[:], {3, 100, 0}, down), 0)
	swapped := [?]Draw_Box{nested[1], nested[0]}
	testing.expect_value(t, pick_box(swapped[:], {0, 100, 0}, down), 0)

	// Equal distance within the float noise of a layout: still a tie.
	noisy := [?]Draw_Box {
		draw_box({-5, 0, -5}, {5, 10, 5}, 1, 0),
		draw_box({-1, 0, -1}, {1, 10 - 1e-4, 1}, 3, 1),
	}
	testing.expect_value(t, pick_box(noisy[:], {0, 100, 0}, down), 1)

	// A child whose top lies clearly lower than its parent's is not on top: the parent is nearer.
	sunk := [?]Draw_Box {
		draw_box({-5, 0, -5}, {5, 10, 5}, 1, 0),
		draw_box({-1, 0, -1}, {1, 9.5, 1}, 3, 1),
	}
	testing.expect_value(t, pick_box(sunk[:], {0, 100, 0}, down), 0)

	// Equal distance and equal depth: the first of the list.
	twins := [?]Draw_Box {
		draw_box({-5, 0, -5}, {5, 10, 5}, 2, 0),
		draw_box({-5, 0, -5}, {5, 10, 5}, 2, 1),
	}
	testing.expect_value(t, pick_box(twins[:], {0, 100, 0}, down), 0)
}

@(test)
test_a_click_through_the_projector_picks_the_box_under_the_pointer_in_both_presets :: proc(
	t: ^testing.T,
) {
	window := [2]f32{1280, 800}
	// A ground box with a smaller box on it, as the layout makes groups and packages.
	boxes := [?]Draw_Box {
		draw_box({0, 0, 0}, {1000, 0.2, 1000}, 1, 0),
		draw_box({400, 0.2, 400}, {600, 12, 600}, 2, 1),
	}
	orientations := ORIENTATIONS
	for preset in Camera_Preset {
		for orientation in orientations[:2] {
			camera := fitted_camera(preset, window, orientation)
			projector := projector_make(camera, window)

			top, _, ok := project(&projector, {500, 12, 500})
			testing.expect(t, ok)
			origin, direction := screen_ray(&projector, top)
			testing.expect_value(t, pick_box(boxes[:], origin, direction), 1)

			// A point of the ground that the small box does not hide in either orientation.
			corner, _, corner_ok := project(&projector, {40, 0.2, 40})
			testing.expect(t, corner_ok)
			origin, direction = screen_ray(&projector, corner)
			testing.expect_value(t, pick_box(boxes[:], origin, direction), 0)

			// A pixel in a corner of the window, away from the layout.
			origin, direction = screen_ray(&projector, {3, 3})
			testing.expectf(
				t,
				pick_box(boxes[:], origin, direction) == -1,
				"%v, orientation %v: a pixel in the corner of the window hits a box",
				preset,
				orientation,
			)
		}
	}
}

// ---------------------------------------------------------------------------
// Cycle 6: labels, draw boxes, framing bounds, and colors.

// The repository's snapshot fixtures. #directory is the absolute directory of this file, so the
// tests find them from any working directory.
@(private = "file")
FIXTURES :: #directory + "../../fixtures/snapshots/"

@(private = "file")
FIXTURE_FILES := [?]string {
	"golden/basic.jsonl",
	"golden/vendored.jsonl",
	"valid/all-features.jsonl",
	"valid/contract-example.jsonl",
}

// Reads and validates a fixture and builds its graph. The graph owns the snapshot, so
// graph.destroy(&g) frees both.
@(private = "file")
load_fixture :: proc(
	t: ^testing.T,
	rel: string,
	loc := #caller_location,
) -> (
	g: graph.Graph,
	ok: bool,
) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	s, err, file_err, read_ok := snapshot.load_file(path)
	if !read_ok {
		testing.expectf(
			t,
			false,
			"%s: line %d: %s: %s (file error %v)",
			rel,
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			file_err,
			loc = loc,
		)
		return
	}
	return graph.build(s), true
}

@(private = "file")
node_index :: proc(t: ^testing.T, g: ^graph.Graph, id: string, loc := #caller_location) -> i32 {
	node, found := graph.find_node(g, id)
	testing.expectf(t, found, "the graph has no node %q", id, loc = loc)
	return node
}

@(test)
test_draw_boxes_map_the_layout_to_raylib_coordinates_in_both_meanings :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		layers, _ := graph.import_layers(&g)
		defer delete(layers)
		for meaning in layout.Meaning {
			l := layout.compute(&g, meaning)
			defer layout.destroy(&l)
			boxes := build_draw_boxes(&g, l)
			defer delete(boxes)

			packages := 0
			for node in g.snap.nodes {
				packages += 1 if node.kind == .Package else 0
			}
			what := fmt.tprintf("%s, %v", rel, meaning)
			if !testing.expectf(
				t,
				len(boxes) == len(g.groups) + packages,
				"%s: %d boxes for %d groups and %d packages",
				what,
				len(boxes),
				len(g.groups),
				packages,
			) {
				continue
			}

			// The model's x and y are raylib's X and Z, and its z is raylib's Y.
			expect_mapped :: proc(
				t: ^testing.T,
				box: Draw_Box,
				from: layout.Box,
				what: string,
				loc := #caller_location,
			) {
				expect_near_vec(t, box.min, {from.min.x, from.min.z, from.min.y}, 0, what, loc)
				expect_near_vec(t, box.max, {from.max.x, from.max.z, from.max.y}, 0, what, loc)
				expect_near_vec(t, box.center, (box.min + box.max) * 0.5, 1e-4, what, loc)
				expect_near_vec(t, box.size, box.max - box.min, 1e-4, what, loc)
			}
			for gi in 0 ..< len(g.groups) {
				box := boxes[gi]
				testing.expect(
					t,
					box.is_group && box.index == i32(gi) && box.class == .Group,
					what,
				)
				testing.expect_value(t, box.depth, l.group_depth[gi])
				expect_mapped(t, box, l.groups[gi], what)
				// A group lies on the ground in the 3d view, and a level above its parent in the flat view.
				if meaning == .Import_Layer {
					expect_near(t, box.min.y, 0, 1e-4, "the ground of a group")
				} else {
					expect_near(t, box.min.y, f32(box.depth) * 0.2, 1e-4, "the level of a group")
				}
			}
			previous := i32(-1)
			next := len(g.groups)
			for node, i in g.snap.nodes {
				if node.kind != .Package {
					continue
				}
				box := boxes[next]
				next += 1
				testing.expect(
					t,
					!box.is_group && box.index == i32(i) && box.index > previous,
					what,
				)
				previous = box.index
				testing.expect_value(
					t,
					box.class,
					Box_Class.External if node.external else Box_Class.Package,
				)
				testing.expect_value(t, box.depth, l.node_depth[i])
				expect_mapped(t, box, l.nodes[i], what)
				if meaning == .Import_Layer {
					// The import layer is the height: 2 levels of 20 units for each layer.
					want := f32(layers[i]) * layout.LAYER_STRIDE * layout.LEVEL
					expect_near(t, box.min.y, want, 1e-3, "the height of a package in the 3d view")
					expect_near(
						t,
						box.size.y,
						layout.PACKAGE_THICKNESS * layout.LEVEL,
						1e-3,
						"its thickness",
					)
				} else {
					expect_near(t, box.min.y, f32(box.depth) * 0.2, 1e-4, "the level of a package")
				}
			}
			// The plane is the square 0 to 1000 in X and Z, and the heights are the extent's.
			for box in boxes {
				testing.expect(
					t,
					box.min.x >= 0 && box.max.x <= 1000 && box.min.z >= 0 && box.max.z <= 1000,
					what,
				)
				testing.expect(
					t,
					box.min.y >= l.extent.min.z && box.max.y <= l.extent.max.z + 1e-4,
					what,
				)
			}
		}
	}
}

@(test)
test_a_package_with_a_layer_stands_above_the_ground_in_the_3d_view :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	l := layout.compute(&g, .Import_Layer)
	defer layout.destroy(&l)
	boxes := build_draw_boxes(&g, l)
	defer delete(boxes)
	groups := len(g.groups)

	// The root package imports packages that import nothing in the module, and cmd/tool imports it.
	app := node_box(boxes, groups, node_index(t, &g, "go:example.com/basic"))
	tool := node_box(boxes, groups, node_index(t, &g, "go:example.com/basic/cmd/tool"))
	util := node_box(boxes, groups, node_index(t, &g, "go:example.com/basic/internal/util"))
	if app < 0 || tool < 0 || util < 0 {
		testing.expect(t, false, "a package has no box")
		return
	}
	testing.expect(t, boxes[util].min.y < boxes[app].min.y, "what is imported stands lower")
	testing.expect(t, boxes[app].min.y < boxes[tool].min.y, "the importer stands higher")
}

@(test)
test_node_box_finds_the_box_of_a_package_and_nothing_else :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		l := layout.compute(&g, .Flat)
		defer layout.destroy(&l)
		boxes := build_draw_boxes(&g, l)
		defer delete(boxes)
		for node, i in g.snap.nodes {
			found := node_box(boxes, len(g.groups), i32(i))
			if node.kind == .Package {
				has_box := found >= i32(len(g.groups)) && int(found) < len(boxes)
				testing.expectf(t, has_box, "%s: the package %s has no box", rel, node.id)
				if has_box {
					testing.expect_value(t, boxes[found].index, i32(i))
				}
			} else {
				testing.expectf(
					t,
					found == -1,
					"%s: %s is not a package and has the box %d",
					rel,
					node.id,
					found,
				)
			}
		}
		testing.expect_value(t, node_box(boxes, len(g.groups), -1), -1)
		testing.expect_value(t, node_box(boxes, len(g.groups), i32(len(g.snap.nodes))), -1)
		testing.expect_value(t, node_box(nil, 0, 0), -1)
	}
}

@(test)
test_a_box_is_named_by_its_group_label_or_its_package_name :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	l := layout.compute(&g, .Flat)
	defer layout.destroy(&l)
	boxes := build_draw_boxes(&g, l)
	defer delete(boxes)
	if !testing.expect(t, len(boxes) > len(g.groups), "the layout has boxes") {
		return
	}
	for box in boxes {
		want := g.groups[box.index].label if box.is_group else g.snap.nodes[box.index].name
		testing.expect_value(t, box_text(&g, box), want)
	}
	// The module root group is named by its path, and no module name or ID is read.
	testing.expect_value(t, box_text(&g, boxes[0]), g.groups[0].label)
	testing.expect_value(t, g.groups[0].path, ".")
	testing.expect_value(t, box_text(&g, boxes[0]), ".")
}

// The smallest box that holds all of them.
@(private = "file")
union_of :: proc(bounds: []Bounds) -> Bounds {
	result := bounds[0]
	for box in bounds[1:] {
		result.min = {
			min(result.min.x, box.min.x),
			min(result.min.y, box.min.y),
			min(result.min.z, box.min.z),
		}
		result.max = {
			max(result.max.x, box.max.x),
			max(result.max.y, box.max.y),
			max(result.max.z, box.max.z),
		}
	}
	return result
}

@(test)
test_the_bounds_to_frame_are_those_of_the_targets :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for meaning in layout.Meaning {
			l := layout.compute(&g, meaning)
			defer layout.destroy(&l)
			boxes := build_draw_boxes(&g, l)
			defer delete(boxes)
			what := fmt.tprintf("%s, %v", rel, meaning)

			// Nothing to frame.
			none := frame_bounds(&g, boxes, extent_bounds(l), nil, nil)
			testing.expectf(t, len(none) == 0, "%s: nothing is framed as %v", what, none)
			delete(none)

			// A package: its box and no other.
			for node, i in g.snap.nodes {
				if node.kind != .Package {
					continue
				}
				bounds := frame_bounds(&g, boxes, extent_bounds(l), {i32(i)}, nil)
				index := node_box(boxes, len(g.groups), i32(i))
				if testing.expectf(
					t,
					index >= 0 && int(index) < len(boxes),
					"%s: %s has no box",
					what,
					node.id,
				) {
					box := boxes[index]
					if testing.expectf(
						t,
						len(bounds) == 1,
						"%s: %s gives %d bounds",
						what,
						node.id,
						len(bounds),
					) {
						testing.expect_value(t, bounds[0], Bounds{min = box.min, max = box.max})
					}
				}
				delete(bounds)
			}

			// A group: its box and the box of every package below it.
			for group, gi in g.groups {
				bounds := frame_bounds(&g, boxes, extent_bounds(l), nil, {i32(gi)})
				packages := 0
				for node, i in g.snap.nodes {
					if node.kind == .Package {
						for current := g.group_of[i];
						    current >= 0;
						    current = g.groups[current].parent {
							if current == i32(gi) {
								packages += 1
								break
							}
						}
					}
				}
				testing.expectf(
					t,
					len(bounds) == 1 + packages,
					"%s: group %q gives %d bounds for %d packages",
					what,
					group.path,
					len(bounds),
					packages,
				)
				if len(bounds) > 0 {
					testing.expect_value(
						t,
						bounds[0],
						Bounds{min = boxes[gi].min, max = boxes[gi].max},
					)
				}
				delete(bounds)
			}

			// All the root groups: the whole layout, which is its extent alone.
			bounds := frame_bounds(&g, boxes, extent_bounds(l), nil, g.roots)
			if testing.expectf(
				t,
				len(bounds) == 1,
				"%s: the roots give %d bounds, want the extent",
				what,
				len(bounds),
			) {
				expect_near(t, bounds[0].min.x, 0, 0, "the left of the layout")
				expect_near(t, bounds[0].min.z, 0, 0, "the top of the layout")
				expect_near(t, bounds[0].max.x, 1000, 0, "the right of the layout")
				expect_near(t, bounds[0].max.z, 1000, 0, "the bottom of the layout")
				expect_near(
					t,
					bounds[0].min.y,
					l.extent.min.z,
					0,
					"the lowest point of the layout",
				)
				expect_near(
					t,
					bounds[0].max.y,
					l.extent.max.z,
					0,
					"the highest point of the layout",
				)
				// Every box lies inside it.
				for box in boxes {
					testing.expectf(
						t,
						box.min.x >= bounds[0].min.x &&
						box.max.x <= bounds[0].max.x &&
						box.min.y >= bounds[0].min.y &&
						box.max.y <= bounds[0].max.y &&
						box.min.z >= bounds[0].min.z &&
						box.max.z <= bounds[0].max.z,
						"%s: the box %v lies outside the extent %v",
						what,
						box,
						bounds[0],
					)
				}
			}
			delete(bounds)
		}
	}
}

@(test)
test_the_colors_follow_the_class_and_the_role :: proc(t: ^testing.T) {
	// Without a selection every box has the color of its class, whatever its role.
	for class in Box_Class {
		testing.expect_value(t, box_fill_color(class, .None, false), BASE_COLORS[class])
		testing.expect_value(t, box_fill_color(class, .Selected, false), BASE_COLORS[class])
	}
	testing.expect(t, BASE_COLORS[.Group] != BASE_COLORS[.Package], "a group and a package differ")
	testing.expect(
		t,
		BASE_COLORS[.Package] != BASE_COLORS[.External],
		"a package and an external package differ",
	)
	testing.expect(
		t,
		BASE_COLORS[.Group] != BASE_COLORS[.External],
		"a group and an external package differ",
	)

	// With a selection the roles have their colors, whatever the class.
	for class in Box_Class {
		testing.expect_value(t, box_fill_color(class, .Selected, true), COLOR_SELECTION)
		testing.expect_value(t, box_fill_color(class, .Out, true), COLOR_OUT)
		testing.expect_value(t, box_fill_color(class, .In, true), COLOR_IN)
		// The home of a selected declaration keeps its color.
		testing.expect_value(t, box_fill_color(class, .Home, true), BASE_COLORS[class])

		// What is not highlighted turns toward the background, all of it, in each channel.
		dimmed := box_fill_color(class, .None, true)
		base := BASE_COLORS[class]
		background := BACKGROUND_COLOR
		testing.expect(t, dimmed != base, "a box that is not highlighted differs from its color")
		for channel in 0 ..< 3 {
			low, high :=
				min(base[channel], background[channel]), max(base[channel], background[channel])
			testing.expectf(
				t,
				dimmed[channel] >= low && dimmed[channel] <= high,
				"channel %d of the dimmed %v is %d, outside %d to %d",
				channel,
				class,
				dimmed[channel],
				low,
				high,
			)
		}
		testing.expect_value(t, dimmed.a, u8(255))
	}

	// The outline of the selection is white, and the others' darker than their fill.
	testing.expect_value(t, box_line_color(COLOR_SELECTION, .Selected), rl.WHITE)
	for role in ([?]view.Role{.None, .Home, .Out, .In}) {
		fill := rl.Color{200, 100, 50, 255}
		line := box_line_color(fill, role)
		testing.expectf(
			t,
			line.r < fill.r && line.g < fill.g && line.b < fill.b && line.a == 255,
			"the outline %v of a %v box is not darker than its fill %v",
			line,
			role,
			fill,
		)
	}
}

@(private = "file")
fixed_width :: proc(text: string) -> f32 {
	return f32(len(text)) * 6
}

// A candidate whose rectangle is where its text would go, with one pixel around the text.
@(private = "file")
label :: proc(
	box: i32,
	tier: u8,
	size: f32,
	x0, y0, width, height: f32,
	forced := false,
) -> Label_Candidate {
	return {
		box = box,
		tier = tier,
		size = size,
		x = x0 + 1,
		y = y0 + 1,
		rect = {x0, y0, x0 + width, y0 + height},
		inside = true,
		forced = forced,
	}
}

@(private = "file")
rects_overlap :: proc(a, b: Label_Rect) -> bool {
	return a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1
}

@(private = "file")
expect_no_overlap :: proc(
	t: ^testing.T,
	placed: []Placed_Label,
	what: string,
	loc := #caller_location,
) {
	for a, i in placed {
		for b in placed[i + 1:] {
			testing.expectf(
				t,
				!rects_overlap(a.rect, b.rect),
				"%s: the labels of boxes %d and %d overlap: %v and %v",
				what,
				a.box,
				b.box,
				a.rect,
				b.rect,
				loc = loc,
			)
		}
	}
}

@(private = "file")
placed_boxes :: proc(placed: []Placed_Label) -> []i32 {
	boxes := make([]i32, len(placed), context.temp_allocator)
	for entry, i in placed {
		boxes[i] = entry.box
	}
	return boxes
}

@(test)
test_labels_that_overlap_are_not_both_placed :: proc(t: ^testing.T) {
	// Three rectangles in a row, each overlapping the next. The larger the box, the sooner: box 1
	// first, which takes the room of both its neighbours.
	candidates := [?]Label_Candidate {
		label(0, 1, 100, 0, 0, 30, 12),
		label(1, 1, 200, 20, 0, 30, 12),
		label(2, 1, 50, 40, 0, 30, 12),
	}
	placed := place_labels(candidates[:], 10)
	defer delete(placed)
	if !testing.expect_value(t, len(placed), 1) {
		return
	}
	testing.expect_value(t, placed_boxes(placed)[0], 1)

	// A rectangle that does not reach it is placed.
	candidates[2] = label(2, 1, 50, 55, 0, 30, 12)
	placed2 := place_labels(candidates[:], 10)
	defer delete(placed2)
	if testing.expect_value(t, len(placed2), 2) {
		testing.expect_value(t, placed_boxes(placed2)[0], 1)
		testing.expect_value(t, placed_boxes(placed2)[1], 2)
	}
	free_all(context.temp_allocator)
}

@(test)
test_rectangles_that_only_touch_do_not_overlap :: proc(t: ^testing.T) {
	candidates := [?]Label_Candidate {
		label(0, 1, 90, 0, 0, 30, 12),
		label(1, 1, 80, 30, 0, 30, 12),
		label(2, 1, 70, 0, 12, 30, 12),
		label(3, 1, 60, 30, 12, 30, 12),
	}
	placed := place_labels(candidates[:], 10)
	defer delete(placed)
	testing.expectf(t, len(placed) == 4, "placed %v", placed_boxes(placed))
	free_all(context.temp_allocator)
}

@(test)
test_the_order_is_forced_then_tier_then_size_then_box :: proc(t: ^testing.T) {
	// Eight labels that do not overlap: the order of the result is the order of priority. The
	// forced ones come first, by tier (smaller first), then by size (larger first), then by box.
	candidates := [?]Label_Candidate {
		label(0, 2, 900, 0, 0, 10, 12), // a group, large
		label(1, 1, 10, 20, 0, 10, 12), // a package, small
		label(2, 1, 500, 40, 0, 10, 12), // a package, large
		label(3, 1, 500, 60, 0, 10, 12), // as large: the box decides
		label(4, 0, 1, 80, 0, 10, 12, forced = true), // forced, tier 0
		label(5, 2, 5, 100, 0, 10, 12, forced = true), // forced, a group, small
		label(6, 2, 50, 120, 0, 10, 12, forced = true), // forced, a group, larger
		label(7, 1, 500, 140, 0, 10, 12, forced = true), // forced, a package, large
	}
	placed := place_labels(candidates[:], 10)
	defer delete(placed)
	// Forced: box 4 (tier 0), box 7 (tier 1), box 6 and box 5 (tier 2, the larger first). Then the
	// others: boxes 2 and 3 (tier 1, equal size, so by box), box 1 (tier 1, small), box 0 (tier 2).
	want := [?]i32{4, 7, 6, 5, 2, 3, 1, 0}
	got := placed_boxes(placed)
	testing.expectf(t, slice.equal(got, want[:]), "placed %v, want %v", got, want)
	free_all(context.temp_allocator)
}

@(test)
test_a_forced_label_is_kept_where_an_ordinary_one_overlaps_it :: proc(t: ^testing.T) {
	candidates := [?]Label_Candidate {
		label(0, 0, 1000, 0, 0, 30, 12),
		label(1, 2, 1, 10, 0, 30, 12, forced = true),
	}
	placed := place_labels(candidates[:], 10)
	defer delete(placed)
	if testing.expectf(
		t,
		len(placed) == 1 && placed[0].box == 1,
		"placed %v",
		placed_boxes(placed),
	) {
		// The forced label has not moved.
		testing.expect_value(t, placed[0].rect, Label_Rect{10, 0, 40, 12})
	}
	free_all(context.temp_allocator)
}

@(test)
test_a_forced_label_that_overlaps_moves_by_whole_lines :: proc(t: ^testing.T) {
	// Four forced labels for one place: the first stays, the next ones go one line up, one line
	// down, and two lines up.
	candidates := [?]Label_Candidate {
		label(0, 1, 40, 0, 100, 30, 12, forced = true),
		label(1, 1, 30, 0, 100, 30, 12, forced = true),
		label(2, 1, 20, 0, 100, 30, 12, forced = true),
		label(3, 1, 10, 0, 100, 30, 12, forced = true),
	}
	placed := place_labels(candidates[:], 10)
	defer delete(placed)
	if !testing.expectf(t, len(placed) == 4, "placed %v", placed_boxes(placed)) {
		return
	}
	shifts := [?]f32{0, -LABEL_LINE_HEIGHT, LABEL_LINE_HEIGHT, -2 * LABEL_LINE_HEIGHT}
	for entry, i in placed {
		original := candidates[i]
		testing.expect_value(t, entry.box, original.box)
		expect_near(
			t,
			entry.rect.y0,
			original.rect.y0 + shifts[i],
			1e-4,
			"the top of the moved rectangle",
		)
		expect_near(
			t,
			entry.rect.y1,
			original.rect.y1 + shifts[i],
			1e-4,
			"the bottom of the moved rectangle",
		)
		expect_near(t, entry.y, original.y + shifts[i], 1e-4, "the text of the moved label")
		expect_near(t, entry.x, original.x, 1e-4, "the text has not moved across")
		testing.expect_value(t, entry.rect.x0, original.rect.x0)
		testing.expect_value(t, entry.rect.x1, original.rect.x1)
	}
	expect_no_overlap(t, placed, "four forced labels")
	free_all(context.temp_allocator)
}

@(test)
test_a_forced_label_with_no_free_place_within_three_lines_is_dropped :: proc(t: ^testing.T) {
	// Seven places (0, up and down by one, two, and three lines) hold seven labels; the eighth has
	// none, and an ordinary label never moves.
	candidates: [9]Label_Candidate
	for i in 0 ..< 8 {
		candidates[i] = label(i32(i), 1, f32(100 - i), 0, 100, 30, 12, forced = true)
	}
	candidates[8] = label(8, 1, 1, 0, 100, 30, 12)
	placed := place_labels(candidates[:], 20)
	defer delete(placed)
	testing.expectf(t, len(placed) == 7, "placed %v", placed_boxes(placed))
	expect_no_overlap(t, placed, "eight forced labels for seven places")
	for entry in placed {
		testing.expectf(t, entry.box != 7 && entry.box != 8, "box %d is placed", entry.box)
	}
	free_all(context.temp_allocator)
}

@(test)
test_the_maximum_counts_forced_labels_too :: proc(t: ^testing.T) {
	candidates: [50]Label_Candidate
	for i in 0 ..< 50 {
		// A row of rectangles that do not touch; the smaller the index, the larger the box.
		candidates[i] = label(i32(i), 1, f32(1000 - i), f32(i) * 40, 0, 30, 12)
	}
	placed := place_labels(candidates[:], 10)
	defer delete(placed)
	boxes := placed_boxes(placed)
	want := [?]i32{0, 1, 2, 3, 4, 5, 6, 7, 8, 9}
	testing.expectf(t, slice.equal(boxes, want[:]), "placed %v", boxes)

	// Five forced labels and a maximum of three: the first three forced ones, and nothing else.
	for i in 40 ..< 45 {
		candidates[i].forced = true
		candidates[i].tier = 2
	}
	placed3 := place_labels(candidates[:], 3)
	defer delete(placed3)
	boxes = placed_boxes(placed3)
	want3 := [?]i32{40, 41, 42}
	testing.expectf(t, slice.equal(boxes, want3[:]), "placed %v", boxes)

	// No room at all.
	for max_count in ([?]int{0, -1, min(int)}) {
		none := place_labels(candidates[:], max_count)
		testing.expectf(t, len(none) == 0, "a maximum of %d placed %d", max_count, len(none))
		delete(none)
	}
	none := place_labels(nil, 10)
	testing.expect_value(t, len(none), 0)
	delete(none)
	free_all(context.temp_allocator)
}

@(test)
test_placing_does_not_depend_on_the_order_of_the_candidates :: proc(t: ^testing.T) {
	// A pile of overlapping rectangles with distinct sizes, some of them forced.
	seed := u32(12345)
	next :: proc(seed: ^u32) -> f32 {
		seed^ = seed^ * 1664525 + 1013904223
		return f32(seed^ >> 8) / f32(1 << 24)
	}
	candidates: [120]Label_Candidate
	for i in 0 ..< len(candidates) {
		x, y := next(&seed) * 400, next(&seed) * 300
		candidates[i] = label(
			i32(i),
			u8(i % 3),
			f32(i) * 3 + next(&seed),
			x,
			y,
			20 + next(&seed) * 40,
			12,
			forced = i % 7 == 0,
		)
	}
	first := place_labels(candidates[:], MAX_LABELS)
	defer delete(first)
	expect_no_overlap(t, first, "a pile")
	testing.expect(
		t,
		len(first) > 10 && len(first) < len(candidates),
		"some labels are placed, and some are not",
	)

	reversed: [120]Label_Candidate
	rotated: [120]Label_Candidate
	for i in 0 ..< len(candidates) {
		reversed[i] = candidates[len(candidates) - 1 - i]
		rotated[i] = candidates[(i + 37) % len(candidates)]
	}
	for other in ([?][]Label_Candidate{reversed[:], rotated[:]}) {
		again := place_labels(other, MAX_LABELS)
		defer delete(again)
		testing.expectf(
			t,
			slice.equal(again, first),
			"the result depends on the order of the candidates",
		)
	}
	// The same input twice gives the same output.
	twice := place_labels(candidates[:], MAX_LABELS)
	defer delete(twice)
	testing.expect(t, slice.equal(twice, first), "the result is not repeatable")

	// And the maximum is respected for a pile that would place more.
	few := place_labels(candidates[:], 5)
	defer delete(few)
	testing.expect_value(t, len(few), 5)
	free_all(context.temp_allocator)
}

// The screen rectangle of the top face of a box, as the projector sees it.
@(private = "file")
face_on_screen :: proc(p: ^Projector, box: Draw_Box) -> Label_Rect {
	result := Label_Rect{max(f32), max(f32), -max(f32), -max(f32)}
	for corner in 0 ..< 4 {
		point := [3]f32 {
			box.min.x if corner & 1 == 0 else box.max.x,
			box.max.y,
			box.min.z if corner & 2 == 0 else box.max.z,
		}
		pixel, _, _ := project(p, point)
		result.x0 = min(result.x0, pixel.x)
		result.y0 = min(result.y0, pixel.y)
		result.x1 = max(result.x1, pixel.x)
		result.y1 = max(result.y1, pixel.y)
	}
	return result
}

@(test)
test_a_name_is_inside_the_box_that_holds_it_and_above_a_forced_one_that_does_not :: proc(
	t: ^testing.T,
) {
	window := [2]f32{1280, 800}
	camera := fitted_camera(.Top_Down, window, {GRAPH_YAW, GRAPH_PITCH})
	projector := projector_make(camera, window)
	boxes := [?]Draw_Box {
		draw_box({100, 0, 100}, {400, 0.2, 300}, 1, 0),
		draw_box({500, 0, 500}, {502, 0.2, 502}, 1, 1),
	}
	texts := [?]string{"big", "tiny"}
	forced := [?]bool{false, false}

	// Only the big box holds its name.
	candidates := collect_label_candidates(boxes[:], texts[:], forced[:], &projector, fixed_width)
	defer delete(candidates)
	if testing.expectf(
		t,
		len(candidates) == 1 && candidates[0].box == 0,
		"candidates %v",
		candidates,
	) {
		c := candidates[0]
		face := face_on_screen(&projector, boxes[0])
		expect_near(t, c.x + 9, (face.x0 + face.x1) * 0.5, 0.6, "the middle of the name across")
		expect_near(
			t,
			c.y + NAME_FONT_SIZE * 0.5,
			(face.y0 + face.y1) * 0.5,
			0.6,
			"the middle of the name down",
		)
		testing.expect(
			t,
			c.inside && !c.forced,
			"the name of the big box is inside and not forced",
		)
		expect_near(t, c.rect.x0, c.x - 1, 1e-4, "the room starts a pixel before the text")
		expect_near(t, c.rect.x1 - c.rect.x0, 18 + 2, 1e-4, "the width of the room")
		expect_near(t, c.rect.y1 - c.rect.y0, NAME_FONT_SIZE + 2, 1e-4, "the height of the room")
		testing.expect_value(t, c.tier, u8(1))
	}

	// When the small one is forced it has a name too, above it.
	forced[1] = true
	forced_candidates := collect_label_candidates(
		boxes[:],
		texts[:],
		forced[:],
		&projector,
		fixed_width,
	)
	defer delete(forced_candidates)
	if testing.expectf(t, len(forced_candidates) == 2, "candidates %v", forced_candidates) {
		c := forced_candidates[1]
		face := face_on_screen(&projector, boxes[1])
		testing.expect_value(t, c.box, 1)
		testing.expect(t, c.forced && !c.inside, "the forced name of the small box is above it")
		testing.expectf(
			t,
			c.rect.y1 <= face.y0,
			"the name %v is not above the box %v",
			c.rect,
			face,
		)
		expect_near(t, c.x + 12, (face.x0 + face.x1) * 0.5, 0.6, "the middle of the name across")
		testing.expect_value(t, c.tier, u8(0))
	}
}

@(test)
test_the_name_of_a_group_is_at_the_top_left_of_its_box :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	camera := fitted_camera(.Top_Down, window, {GRAPH_YAW, GRAPH_PITCH})
	projector := projector_make(camera, window)
	group := draw_box({0, 0, 0}, {1000, 0.2, 1000}, 0, 0, .Group, true)
	texts := [?]string{"."}
	forced := [?]bool{false}
	boxes := [?]Draw_Box{group}
	candidates := collect_label_candidates(boxes[:], texts[:], forced[:], &projector, fixed_width)
	defer delete(candidates)
	if testing.expectf(t, len(candidates) == 1, "candidates %v", candidates) {
		face := face_on_screen(&projector, group)
		// The header band of a group lies along its edge at the top of the 2d view.
		expect_near(t, candidates[0].x, face.x0 + 3, 0.01, "the left of the name")
		expect_near(t, candidates[0].y, face.y0 + 1, 0.01, "the top of the name")
		testing.expect_value(t, candidates[0].tier, u8(2))
	}
}

@(test)
test_a_box_behind_the_camera_has_no_name :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	camera := fitted_camera(.Orbit, window, {GRAPH_YAW, GRAPH_PITCH})
	projector := projector_make(camera, window)
	behind := projector.eye - projector.forward * 50
	boxes := [?]Draw_Box {
		draw_box(behind - {5, 5, 5}, behind + {5, 5, 5}, 1, 0),
		draw_box({100, 0, 100}, {900, 20, 900}, 1, 1),
	}
	texts := [?]string{"behind", "ahead"}
	for flag in ([?]bool{false, true}) {
		forced := [?]bool{flag, false}
		candidates := collect_label_candidates(
			boxes[:],
			texts[:],
			forced[:],
			&projector,
			fixed_width,
		)
		// Only the box in front has a name, even when the one behind is forced.
		testing.expectf(
			t,
			len(candidates) == 1 && candidates[0].box == 1,
			"forced %v: candidates %v",
			flag,
			candidates,
		)
		delete(candidates)
	}
}

@(test)
test_the_order_of_the_candidates_is_forced_then_packages_then_groups_then_size :: proc(
	t: ^testing.T,
) {
	window := [2]f32{1280, 800}
	camera := fitted_camera(.Top_Down, window, {GRAPH_YAW, GRAPH_PITCH})
	projector := projector_make(camera, window)
	boxes := [?]Draw_Box {
		draw_box({0, 0, 0}, {900, 0.2, 900}, 0, 0, .Group, true),
		draw_box({100, 0.2, 100}, {400, 0.4, 300}, 1, 1),
		draw_box({600, 0.2, 600}, {680, 0.4, 680}, 1, 2),
		draw_box({700, 0.2, 700}, {800, 0.4, 800}, 1, 3, .External),
	}
	texts := [?]string{"group", "large", "small", "ext"}
	forced := [?]bool{false, false, false, false}
	candidates := collect_label_candidates(boxes[:], texts[:], forced[:], &projector, fixed_width)
	defer delete(candidates)
	if !testing.expectf(t, len(candidates) == 4, "candidates %v", candidates) {
		return
	}
	for candidate in candidates {
		switch candidate.box {
		case 0:
			testing.expect_value(t, candidate.tier, u8(2))
		case 1, 2, 3:
			testing.expect_value(t, candidate.tier, u8(1))
		}
	}
	// The larger a box is on the screen, the larger its size.
	size := [4]f32{}
	for candidate in candidates {
		size[candidate.box] = candidate.size
	}
	testing.expect(
		t,
		size[1] > size[3] && size[3] > size[2],
		"the sizes follow the areas on the screen",
	)

	// Forcing the small package makes its tier 0.
	forced[2] = true
	again := collect_label_candidates(boxes[:], texts[:], forced[:], &projector, fixed_width)
	defer delete(again)
	for candidate in again {
		if candidate.box == 2 {
			testing.expect_value(t, candidate.tier, u8(0))
			testing.expect(t, candidate.forced, "the small package is forced")
		} else {
			testing.expect(t, !candidate.forced)
		}
	}
}

// ---------------------------------------------------------------------------
// Cycle 9: hovering and clicking in the view.

// Everything that view_pointer works on, for one fixture, in a window of the viewer's panels.
@(private = "file")
Pointer_Env :: struct {
	g:       graph.Graph,
	flat:    layout.Layout,
	layered: layout.Layout,
	r:       Renderer,
	s:       view.State,
	p:       view.Pointer,
	window:  [2]f32,
	rect:    Rect,
}

@(private = "file")
pointer_env_make :: proc(t: ^testing.T, rel: string) -> (e: ^Pointer_Env, ok: bool) {
	g, loaded := load_fixture(t, rel)
	if !loaded {
		return nil, false
	}
	e = new(Pointer_Env)
	e.g = g
	e.flat = layout.compute(&e.g, .Flat)
	e.layered = layout.compute(&e.g, .Import_Layer)
	e.r = renderer_make(&e.g, e.flat, e.layered, fixed_width)
	e.s = view.make_state(&e.g)
	e.window = {1280, 800}
	e.rect = panels_rect(e.window)
	return e, true
}

@(private = "file")
pointer_env_destroy :: proc(e: ^Pointer_Env) {
	view.destroy_state(&e.s)
	renderer_destroy(&e.r)
	layout.destroy(&e.flat)
	layout.destroy(&e.layered)
	graph.destroy(&e.g)
	free(e)
}

// The camera that frames the whole layout in the viewer's view rectangle.
@(private = "file")
pointer_camera :: proc(e: ^Pointer_Env, preset: Camera_Preset) -> rl.Camera3D {
	state := camera_initial()
	state.preset = preset
	bounds := frame_bounds(
		&e.g,
		e.r.boxes[meaning_of(preset)],
		e.r.extents[meaning_of(preset)],
		nil,
		e.g.roots,
	)
	defer delete(bounds)
	camera_fit_boxes(&state, bounds, e.window, e.rect)
	return camera_to_raylib(state, e.window, e.rect)
}

// A pixel of the top face of a box that picks that box: the middle of the face, or a point of a
// grid on it that nothing covers.
@(private = "file")
visible_top :: proc(
	e: ^Pointer_Env,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	box_index: int,
) -> (
	pixel: [2]f32,
	ok: bool,
) {
	boxes := e.r.boxes[meaning_of(preset)]
	box := boxes[box_index]
	projector := projector_make(camera, e.window)
	for fraction_x in ([?]f32{0.5, 0.2, 0.8}) {
		for fraction_z in ([?]f32{0.5, 0.2, 0.8}) {
			top := [3]f32 {
				box.min.x + fraction_x * (box.max.x - box.min.x),
				box.max.y,
				box.min.z + fraction_z * (box.max.z - box.min.z),
			}
			screen, _, in_front := project(&projector, top)
			if !in_front {
				continue
			}
			origin, direction := screen_ray(&projector, screen)
			if pick_box(boxes, origin, direction) == i32(box_index) {
				return screen, true
			}
		}
	}
	return {}, false
}

// One frame of input, as the camera gets it.
@(private = "file")
pointer_frame :: proc(
	e: ^Pointer_Env,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	input: Input_Frame,
) {
	view_pointer(&e.r, &e.s, &e.p, input, preset, camera, e.window, e.rect)
}

// A click: the frame of the press, then the frame of the release, at one pixel.
@(private = "file")
pointer_click :: proc(e: ^Pointer_Env, preset: Camera_Preset, camera: rl.Camera3D, pixel: [2]f32) {
	pointer_frame(
		e,
		preset,
		camera,
		{mouse_pos = pixel, buttons_down = {.Left}, buttons_pressed = {.Left}},
	)
	pointer_frame(e, preset, camera, {mouse_pos = pixel, buttons_released = {.Left}})
}

@(test)
test_hovering_names_the_box_under_the_pointer_in_both_presets :: proc(t: ^testing.T) {
	for rel in ([?]string{"golden/basic.jsonl", "valid/all-features.jsonl"}) {
		e, ok := pointer_env_make(t, rel)
		if !ok {
			continue
		}
		defer pointer_env_destroy(e)
		for preset in Camera_Preset {
			camera := pointer_camera(e, preset)
			boxes := e.r.boxes[meaning_of(preset)]
			checked := 0
			for box, i in boxes {
				pixel, visible := visible_top(e, preset, camera, i)
				if !visible {
					continue
				}
				checked += 1
				pointer_frame(e, preset, camera, {mouse_pos = pixel})
				testing.expectf(
					t,
					e.r.hovered == i32(i),
					"%s, %v: the pointer on the top of box %d (%v %d) hovers %d",
					rel,
					preset,
					i,
					box.class,
					box.index,
					e.r.hovered,
				)
			}
			testing.expectf(
				t,
				checked >= 3,
				"%s, %v: only %d boxes have a visible top",
				rel,
				preset,
				checked,
			)

			// Nothing under the pointer, no pointer, and a button held (a drag) hover nothing.
			pointer_frame(e, preset, camera, {mouse_pos = {e.rect.min.x + 4, e.rect.max.y - 4}})
			testing.expect_value(t, e.r.hovered, i32(-1))
			pixel, _ := visible_top(e, preset, camera, len(boxes) - 1)
			pointer_frame(e, preset, camera, {mouse_pos = pixel})
			testing.expect(t, e.r.hovered >= 0, "a box is hovered before")
			pointer_frame(e, preset, camera, {mouse_pos = NO_POINTER})
			testing.expect_value(t, e.r.hovered, i32(-1))
			pointer_frame(e, preset, camera, {mouse_pos = pixel})
			pointer_frame(e, preset, camera, {mouse_pos = pixel, buttons_down = {.Left}})
			testing.expect_value(t, e.r.hovered, i32(-1))
			pointer_frame(e, preset, camera, {mouse_pos = pixel, buttons_down = {.Right}})
			testing.expect_value(t, e.r.hovered, i32(-1))
		}
	}
}

@(test)
test_the_pointer_outside_the_view_rectangle_hovers_nothing :: proc(t: ^testing.T) {
	e, ok := pointer_env_make(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	for preset in Camera_Preset {
		camera := pointer_camera(e, preset)
		boxes := e.r.boxes[meaning_of(preset)]
		pixel, visible := visible_top(e, preset, camera, len(boxes) - 1)
		testing.expect(t, visible, "a box has a visible top")
		pointer_frame(e, preset, camera, {mouse_pos = pixel})
		testing.expect(t, e.r.hovered >= 0, "the box is hovered in the view")

		// The same pixel, with a view rectangle that does not hold it (a panel lies there).
		for outside in ([?]Rect{{{pixel.x + 1, e.rect.min.y}, {e.rect.max.x, e.rect.max.y}}, {{e.rect.min.x, pixel.y + 1}, {e.rect.max.x, e.rect.max.y}}, {{e.rect.min.x, e.rect.min.y}, {pixel.x, e.rect.max.y}}, {{e.rect.min.x, e.rect.min.y}, {e.rect.max.x, pixel.y}}}) {
			view_pointer(&e.r, &e.s, &e.p, {mouse_pos = pixel}, preset, camera, e.window, outside)
			testing.expectf(
				t,
				e.r.hovered == -1,
				"%v: hovered %d outside the view rectangle %v",
				preset,
				e.r.hovered,
				outside,
			)
		}
	}
}

@(test)
test_a_click_selects_the_package_under_the_pointer_in_both_presets :: proc(t: ^testing.T) {
	for rel in ([?]string{"golden/basic.jsonl", "valid/all-features.jsonl"}) {
		e, ok := pointer_env_make(t, rel)
		if !ok {
			continue
		}
		defer pointer_env_destroy(e)
		for preset in Camera_Preset {
			camera := pointer_camera(e, preset)
			boxes := e.r.boxes[meaning_of(preset)]
			clicked := 0
			for box, i in boxes {
				if box.is_group {
					continue
				}
				pixel, visible := visible_top(e, preset, camera, i)
				if !visible {
					continue
				}
				clicked += 1
				view.clear_selection(&e.s)
				pointer_click(e, preset, camera, pixel)
				testing.expectf(
					t,
					e.s.selection == view.Selection{.Node, box.index},
					"%s, %v: a click on package %d selects %v",
					rel,
					preset,
					box.index,
					e.s.selection,
				)
				// The roles follow: the clicked package is Selected in core/view.
				testing.expect_value(t, e.s.node_role[box.index], view.Role.Selected)
			}
			testing.expectf(
				t,
				clicked >= 3,
				"%s, %v: only %d packages were clicked",
				rel,
				preset,
				clicked,
			)
		}
	}
}

@(test)
test_a_click_on_a_group_selects_the_group :: proc(t: ^testing.T) {
	e, ok := pointer_env_make(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	camera := pointer_camera(e, .Top_Down)
	boxes := e.r.boxes[.Flat]
	projector := projector_make(camera, e.window)
	selected := 0
	for gi in 0 ..< len(e.g.groups) {
		box := boxes[gi]
		// The header band of a group, at its edge along the layout's min y (raylib's min z): only
		// the group lies there.
		top := [3]f32{box.min.x + 4, box.max.y, box.min.z + 4}
		pixel, _, in_front := project(&projector, top)
		testing.expect(t, in_front)
		origin, direction := screen_ray(&projector, pixel)
		if pick_box(boxes, origin, direction) != i32(gi) {
			continue
		}
		selected += 1
		view.clear_selection(&e.s)
		pointer_click(e, .Top_Down, camera, pixel)
		testing.expectf(
			t,
			e.s.selection == view.Selection{.Group, i32(gi)},
			"a click on the header of group %q selects %v",
			e.g.groups[gi].path,
			e.s.selection,
		)
		testing.expect_value(t, e.s.group_role[gi], view.Role.Selected)
	}
	testing.expectf(t, selected >= 3, "only %d group headers were clicked", selected)
}

@(test)
test_a_click_on_nothing_clears_the_selection :: proc(t: ^testing.T) {
	e, ok := pointer_env_make(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	for preset in Camera_Preset {
		camera := pointer_camera(e, preset)
		view.select_node(&e.s, 1)
		testing.expect_value(t, e.s.selection.kind, view.Selection_Kind.Node)
		pointer_click(e, preset, camera, {e.rect.min.x + 4, e.rect.max.y - 4})
		testing.expect_value(t, e.s.selection, view.Selection{.None, -1})
		testing.expect_value(t, e.s.home, i32(-1))

		// Selecting a group and clicking on nothing clears that too.
		view.select_group(&e.s, 0)
		pointer_click(e, preset, camera, {e.rect.min.x + 4, e.rect.max.y - 4})
		testing.expect_value(t, e.s.selection, view.Selection{.None, -1})
	}
}

@(test)
test_a_drag_and_other_presses_are_not_clicks :: proc(t: ^testing.T) {
	e, ok := pointer_env_make(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	for preset in Camera_Preset {
		camera := pointer_camera(e, preset)
		boxes := e.r.boxes[meaning_of(preset)]
		pixel, visible := visible_top(e, preset, camera, len(boxes) - 1)
		testing.expect(t, visible, "a box has a visible top")

		// A press and a release 30 pixels apart are a drag, and nothing is selected, even with a
		// box under the release.
		view.select_node(&e.s, 1)
		pointer_frame(
			e,
			preset,
			camera,
			{mouse_pos = pixel, buttons_down = {.Left}, buttons_pressed = {.Left}},
		)
		pointer_frame(
			e,
			preset,
			camera,
			{mouse_pos = pixel + {15, 0}, mouse_delta = {15, 0}, buttons_down = {.Left}},
		)
		pointer_frame(
			e,
			preset,
			camera,
			{mouse_pos = pixel + {30, 0}, mouse_delta = {15, 0}, buttons_down = {.Left}},
		)
		pointer_frame(e, preset, camera, {mouse_pos = pixel + {30, 0}, buttons_released = {.Left}})
		testing.expectf(
			t,
			e.s.selection == view.Selection{.Node, 1},
			"%v: a drag changed the selection to %v",
			preset,
			e.s.selection,
		)

		// The right and the middle button do not click.
		for button in ([?]Mouse_Button{.Right, .Middle}) {
			pointer_frame(
				e,
				preset,
				camera,
				{mouse_pos = pixel, buttons_down = {button}, buttons_pressed = {button}},
			)
			pointer_frame(e, preset, camera, {mouse_pos = pixel, buttons_released = {button}})
			testing.expectf(
				t,
				e.s.selection == view.Selection{.Node, 1},
				"%v: the %v button changed the selection",
				preset,
				button,
			)
		}

		// A press that began outside the view rectangle (on a panel) and a release over a box.
		outside := Rect{{pixel.x + 1, e.rect.min.y}, {e.rect.max.x, e.rect.max.y}}
		view_pointer(
			&e.r,
			&e.s,
			&e.p,
			{mouse_pos = pixel, buttons_down = {.Left}, buttons_pressed = {.Left}},
			preset,
			camera,
			e.window,
			outside,
		)
		pointer_frame(e, preset, camera, {mouse_pos = pixel, buttons_released = {.Left}})
		testing.expectf(
			t,
			e.s.selection == view.Selection{.Node, 1},
			"%v: a press outside the view selected %v",
			preset,
			e.s.selection,
		)

		// A release without a press (the press was taken by a panel) is not a click either.
		pointer_frame(e, preset, camera, {mouse_pos = pixel, buttons_released = {.Left}})
		testing.expectf(
			t,
			e.s.selection == view.Selection{.Node, 1},
			"%v: a release alone selected %v",
			preset,
			e.s.selection,
		)

		// The same press and release inside the view are a click.
		pointer_click(e, preset, camera, pixel)
		testing.expectf(
			t,
			e.s.selection == view.Selection{.Node, boxes[len(boxes) - 1].index},
			"%v: a click selected %v",
			preset,
			e.s.selection,
		)
	}
}

@(test)
test_the_extent_bounds_map_the_layout_to_raylib_coordinates :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer graph.destroy(&g)
		for meaning in layout.Meaning {
			l := layout.compute(&g, meaning)
			defer layout.destroy(&l)
			bounds := extent_bounds(l)
			// The plane is the square from 0 to 1000 in raylib's X and Z, and the heights are raylib's Y.
			testing.expect_value(t, bounds.min, [3]f32{0, l.extent.min.z, 0})
			testing.expect_value(t, bounds.max, [3]f32{1000, l.extent.max.z, 1000})
			testing.expect_value(
				t,
				bounds.min,
				[3]f32{l.extent.min.x, l.extent.min.z, l.extent.min.y},
			)
			testing.expect_value(
				t,
				bounds.max,
				[3]f32{l.extent.max.x, l.extent.max.z, l.extent.max.y},
			)
		}
	}
	// Seen from the layers, the extent of a layout with layers is taller than the flat one.
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if ok {
		defer graph.destroy(&g)
		flat := layout.compute(&g, .Flat)
		defer layout.destroy(&flat)
		layered := layout.compute(&g, .Import_Layer)
		defer layout.destroy(&layered)
		testing.expect(
			t,
			extent_bounds(layered).max.y > extent_bounds(flat).max.y + 10,
			"the layers are taller",
		)
	}
}

// ---------------------------------------------------------------------------
// Phase 6, cycle 1: the color of a highlighted edge follows its side, at every hop.

@(test)
test_a_highlighted_edge_has_the_color_of_its_side_at_every_hop :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := view.make_state(&g)
	defer view.destroy_state(&s)

	module :: "go:example.com/basic"
	// The tool imports basic, which imports util and shapes: every highlighted edge leads away
	// from the tool, although only one of them starts at it.
	view.select_node(&s, node_index(t, &g, module + "/cmd/tool"))
	view.set_hops(&s, 2)
	highlighted := 0
	for a, i in s.aggregates {
		if s.aggregate_highlighted[i] {
			highlighted += 1
			edge := g.snap.edges[a.edges[0]]
			testing.expectf(
				t,
				edge_highlight_color(&s, i) == COLOR_OUT,
				"%s -> %s is %v at two hops from the tool, want the Out color",
				g.snap.nodes[edge.source].id,
				g.snap.nodes[edge.target].id,
				edge_highlight_color(&s, i),
			)
		}
	}
	testing.expect_value(t, highlighted, 3)

	// Going the other way: shapes is imported by basic, which the tool imports.
	view.select_node(&s, node_index(t, &g, module + "/shapes"))
	highlighted = 0
	for a, i in s.aggregates {
		if s.aggregate_highlighted[i] {
			highlighted += 1
			edge := g.snap.edges[a.edges[0]]
			testing.expectf(
				t,
				edge_highlight_color(&s, i) == COLOR_IN,
				"%s -> %s is %v at two hops into shapes, want the In color",
				g.snap.nodes[edge.source].id,
				g.snap.nodes[edge.target].id,
				edge_highlight_color(&s, i),
			)
		}
	}
	testing.expect_value(t, highlighted, 2)

	// One hop is what it was: Out for the edges that start at the package, In for the others.
	view.set_hops(&s, 1)
	view.select_node(&s, node_index(t, &g, module))
	for a, i in s.aggregates {
		if s.aggregate_highlighted[i] {
			edge := g.snap.edges[a.edges[0]]
			want := COLOR_OUT if edge.source == s.home else COLOR_IN
			testing.expectf(
				t,
				edge_highlight_color(&s, i) == want,
				"%s -> %s is %v at one hop, want %v",
				g.snap.nodes[edge.source].id,
				g.snap.nodes[edge.target].id,
				edge_highlight_color(&s, i),
				want,
			)
		}
	}
}

// ---------------------------------------------------------------------------
// Phase 3, phase 5: the lines that a frame draws are the aggregates that core/view says are drawn,
// between the boxes of their ends.

// The text of a line: the two boxes it joins, as the ID of a package and the path of a group, and
// whether it is highlighted and on the Out side.
@(private = "file")
line_text :: proc(r: ^Renderer, g: ^graph.Graph, line: Line) -> string {
	end :: proc(r: ^Renderer, g: ^graph.Graph, box: i32) -> string {
		draw := r.boxes[.Flat][box]
		if draw.is_group {
			return fmt.tprintf("group %q", g.groups[draw.index].path)
		}
		return g.snap.nodes[draw.index].id
	}
	return fmt.tprintf(
		"%s -> %s %s%s",
		end(r, g, line.from),
		end(r, g, line.to),
		"h" if line.highlighted else ".",
		"o" if line.out else ".",
	)
}

@(private = "file")
line_texts :: proc(r: ^Renderer, g: ^graph.Graph, lines: []Line) -> []string {
	texts := make([dynamic]string, context.temp_allocator)
	for line in lines {
		append(&texts, line_text(r, g, line))
	}
	return texts[:]
}

@(private = "file")
expect_texts :: proc(t: ^testing.T, got, want: []string, what: string, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%s:\ngot  %q\nwant %q", what, got, want, loc = loc)
}

// A renderer for a fixture, with its layouts, and the state of the view.
@(private = "file")
Line_Env :: struct {
	g:       graph.Graph,
	flat:    layout.Layout,
	layered: layout.Layout,
	r:       Renderer,
	s:       view.State,
}

@(private = "file")
line_env_make :: proc(t: ^testing.T, rel: string) -> (e: ^Line_Env, ok: bool) {
	g, loaded := load_fixture(t, rel)
	if !loaded {
		return nil, false
	}
	e = new(Line_Env)
	e.g = g
	e.flat = layout.compute(&e.g, .Flat)
	e.layered = layout.compute(&e.g, .Import_Layer)
	e.r = renderer_make(&e.g, e.flat, e.layered, fixed_width)
	e.s = view.make_state(&e.g)
	return e, true
}

@(private = "file")
line_env_destroy :: proc(e: ^Line_Env) {
	view.destroy_state(&e.s)
	renderer_destroy(&e.r)
	layout.destroy(&e.flat)
	layout.destroy(&e.layered)
	graph.destroy(&e.g)
	free(e)
}

@(test)
test_the_lines_of_the_imports_kind_are_the_drawn_imports_edges_between_the_packages :: proc(
	t: ^testing.T,
) {
	for rel in FIXTURE_FILES {
		e, ok := line_env_make(t, rel)
		if !ok {
			continue
		}
		defer line_env_destroy(e)
		defer free_all(context.temp_allocator)
		for mode in view.Edge_Mode {
			view.set_edge_mode(&e.s, mode)
			lines := collect_lines(&e.r, &e.s, context.temp_allocator)
			// The edges that the mode draws, found from the snapshot's edges: no two packages are
			// joined by more than one imports edge, so one line for each.
			want := 0
			for edge in e.g.snap.edges {
				if edge.kind != .Imports || edge.source == edge.target {
					continue
				}
				source, target := e.g.snap.nodes[edge.source], e.g.snap.nodes[edge.target]
				if mode != .Module || (!source.external && !target.external) {
					want += 1
				}
			}
			if mode == .Selection {
				want = 0 // nothing is selected
			}
			testing.expectf(
				t,
				len(lines) == want,
				"%s, %v: %d lines, want %d",
				rel,
				mode,
				len(lines),
				want,
			)
			for line in lines {
				// The ends of a line are the boxes of the two packages of an imports edge.
				from, to := e.r.boxes[.Flat][line.from], e.r.boxes[.Flat][line.to]
				found := false
				for edge in e.g.snap.edges {
					found ||=
						edge.kind == .Imports &&
						edge.source == from.index &&
						edge.target == to.index
				}
				testing.expectf(
					t,
					!from.is_group && !to.is_group && found,
					"%s, %v: a line from the box %d to the box %d is no imports edge",
					rel,
					mode,
					line.from,
					line.to,
				)
			}
		}
	}
}

@(test)
test_the_highlighted_lines_come_last_and_carry_the_side_of_their_aggregate :: proc(t: ^testing.T) {
	e, ok := line_env_make(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	defer free_all(context.temp_allocator)

	app :: "go:example.com/basic"
	to_util :: app + " -> " + app + "/internal/util"
	to_shapes :: app + " -> " + app + "/shapes"
	tool_to_app :: app + "/cmd/tool -> " + app
	lines := collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{to_util + " ..", to_shapes + " ..", tool_to_app + " .."},
		"nothing selected",
	)

	// Shapes is imported by basic, which the tool imports: two hops in, so both lines highlighted, on
	// the In side, after the one that is not highlighted.
	view.select_node(&e.s, node_index(t, &e.g, app + "/shapes"))
	view.set_hops(&e.s, 2)
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{to_util + " ..", to_shapes + " h.", tool_to_app + " h."},
		"two hops into shapes",
	)
	// What the tool imports, two hops out: every line highlighted leads away.
	view.select_node(&e.s, node_index(t, &e.g, app + "/cmd/tool"))
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{to_util + " ho", to_shapes + " ho", tool_to_app + " ho"},
		"two hops out of the tool",
	)
	for line in lines {
		want := COLOR_OUT if line.out else COLOR_IN
		testing.expect_value(t, edge_highlight_color(&e.s, int(line.aggregate)), want)
	}
	// The order: the lines that are not highlighted come before every highlighted line.
	view.set_hops(&e.s, 1)
	view.select_node(&e.s, node_index(t, &e.g, app + "/shapes"))
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{to_util + " ..", tool_to_app + " ..", to_shapes + " h."},
		"one hop into shapes: the highlighted line last",
	)
}

@(test)
test_a_line_joins_the_boxes_that_the_aggregate_has_and_skips_what_has_no_line :: proc(
	t: ^testing.T,
) {
	e, ok := line_env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	defer free_all(context.temp_allocator)

	// The kind calls under the default expansion: five aggregates, of which the calls inside app and
	// the unresolved calls have no line, and the one to ext is not drawn in the mode Module.
	view.set_edge_kind(&e.s, .Calls)
	testing.expect_value(t, len(e.s.aggregates), 5)
	lines := collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(t, line_texts(&e.r, &e.g, lines), {"app -> app/sub/dir .."}, "calls, module")
	view.set_edge_mode(&e.s, .All)
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{"app -> app/sub/dir ..", "app -> ext .."},
		"calls, all",
	)
	// The calls inside a package are aggregates between a box and itself: they are flagged by the
	// view, as the imports of a package of itself are, and have no line.
	flagged_self := 0
	for a, i in e.s.aggregates {
		if a.source == a.target && e.s.aggregate_drawn[i] {
			flagged_self += 1
		}
	}
	testing.expect_value(t, flagged_self, 2)

	// An aggregate whose end has no box in the renderer yet (a declaration) has no line either.
	testing.expect(
		t,
		view.set_expanded(&e.s, graph.box_of_node(&e.g, node_index(t, &e.g, "app")), true),
		"app expands",
	)
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{"app -> app/sub/dir .."},
		"calls, all, app expanded: only the call of the package to dir joins two boxes",
	)
}

@(test)
test_a_collapsed_group_is_a_box_with_lines_and_an_anchor_above_it :: proc(t: ^testing.T) {
	e, ok := line_env_make(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	defer free_all(context.temp_allocator)

	// The directory sub/dir collapses into one box, which app imports and which imports ext.
	view.set_edge_mode(&e.s, .All)
	dir_group := graph.box_of_group(&e.g, 1)
	testing.expectf(t, e.g.groups[1].path == "sub/dir", "the group 1 is %q", e.g.groups[1].path)
	testing.expect(t, view.set_expanded(&e.s, dir_group, false), "sub/dir collapses")
	lines := collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{`group "sub/dir" -> ext ..`, `app -> group "sub/dir" ..`, "app -> ext .."},
		"sub/dir collapsed",
	)
	// The ends of a line have an anchor in both meanings: at the middle of the box, above its top.
	for meaning in layout.Meaning {
		for line in lines {
			for end in ([?]i32{line.from, line.to}) {
				box, anchor := e.r.boxes[meaning][end], e.r.anchors[meaning][end]
				testing.expectf(
					t,
					anchor.x == box.center.x && anchor.z == box.center.z && anchor.y > box.max.y,
					"%v: the anchor of the box %d is %v, over the box %v to %v",
					meaning,
					end,
					anchor,
					box.min,
					box.max,
				)
			}
		}
	}
}
