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
	"golden/calls.jsonl",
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

			what := fmt.tprintf("%s, %v", rel, meaning)
			// A box for every group and every node, in the graph's numbering of boxes.
			if !testing.expectf(
				t,
				len(boxes) == graph.box_count(&g),
				"%s: %d boxes for %d groups and %d nodes",
				what,
				len(boxes),
				len(g.groups),
				len(g.snap.nodes),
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
			for node, i in g.snap.nodes {
				// The box of a node is the one after the groups' boxes at the node's index.
				box := boxes[int(graph.box_of_node(&g, i32(i)))]
				testing.expect(t, !box.is_group && box.index == i32(i), what)
				want_class: Box_Class
				switch node.kind {
				case .Package:
					want_class = .External if node.external else .Package
				case .Type:
					want_class = .External_Declaration if node.external else .Type
				case .Interface:
					want_class = .External_Declaration if node.external else .Interface
				case .Function:
					want_class = .External_Declaration if node.external else .Function
				case .Method:
					want_class = .External_Declaration if node.external else .Method
				}
				testing.expectf(
					t,
					box.class == want_class,
					"%s: %s is a %v and was given the class %v, want %v",
					what,
					node.id,
					node.kind,
					box.class,
					want_class,
				)
				testing.expect_value(t, box.depth, l.node_depth[i])
				expect_mapped(t, box, l.nodes[i], what)
				if node.kind != .Package {
					// A declaration stands on its package and a method on its type: in the plane
					// inside the container, and in the 3d view on its top.
					container := boxes[int(graph.container_box(&g, graph.box_of_node(&g, i32(i))))]
					testing.expectf(
						t,
						box.min.x >= container.min.x &&
						box.max.x <= container.max.x &&
						box.min.z >= container.min.z &&
						box.max.z <= container.max.z,
						"%s: %s lies outside its container in the plane",
						what,
						node.id,
					)
					if meaning == .Import_Layer {
						expect_near(
							t,
							box.min.y,
							container.max.y,
							1e-3,
							"it stands on its container",
						)
						expect_near(
							t,
							box.size.y,
							layout.DECL_THICKNESS * layout.LEVEL,
							1e-3,
							"its thickness",
						)
					} else {
						expect_near(
							t,
							box.min.y,
							f32(box.depth) * 0.2,
							1e-4,
							"the level of a declaration",
						)
					}
					continue
				}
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
			// The plane is the square 0 to 1000 in X and Z, and the heights of the groups and the
			// packages are the extent's. A declaration or a method stands above its package, and
			// the extent leaves it out.
			for box in boxes {
				testing.expect(
					t,
					box.min.x >= 0 && box.max.x <= 1000 && box.min.z >= 0 && box.max.z <= 1000,
					what,
				)
				if box.is_group || box.class == .Package || box.class == .External {
					testing.expect(
						t,
						box.min.y >= l.extent.min.z && box.max.y <= l.extent.max.z + 1e-4,
						what,
					)
				}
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
test_node_box_finds_the_box_of_every_node_after_the_groups :: proc(t: ^testing.T) {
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
			want := len(g.groups) + i
			testing.expectf(
				t,
				int(found) == want,
				"%s: %s (%v) has the box %d, want %d",
				rel,
				node.id,
				node.kind,
				found,
				want,
			)
			if found >= 0 && int(found) < len(boxes) {
				testing.expect_value(t, boxes[found].index, i32(i))
				testing.expect(t, !boxes[found].is_group, "a node's box is no group's")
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
				// Every group and package lies inside it. A declaration stands above them and the
				// extent leaves it out.
				for box in boxes {
					if !box.is_group && box.class != .Package && box.class != .External {
						continue
					}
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
			if pick_box(boxes, origin, direction, e.s.shown.visible) == i32(box_index) {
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

// A click: the frame of the press, then the frame of the release, at one pixel. Each frame takes
// `dt` seconds, a second by default, so that two clicks one after the other are not a double-click.
@(private = "file")
pointer_click :: proc(
	e: ^Pointer_Env,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	pixel: [2]f32,
	dt: f32 = 1,
) {
	pointer_frame(
		e,
		preset,
		camera,
		{mouse_pos = pixel, buttons_down = {.Left}, buttons_pressed = {.Left}, delta_time = dt},
	)
	pointer_frame(
		e,
		preset,
		camera,
		{mouse_pos = pixel, buttons_released = {.Left}, delta_time = dt},
	)
}

// The last box that the view shows, in the order of the boxes: a hidden box has no top to point at.
@(private = "file")
last_shown_box :: proc(e: ^Pointer_Env) -> int {
	for i := len(e.s.shown.visible) - 1; i >= 0; i -= 1 {
		if e.s.shown.visible[i] {
			return i
		}
	}
	return -1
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
			pixel, _ := visible_top(e, preset, camera, last_shown_box(e))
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
		pixel, visible := visible_top(e, preset, camera, last_shown_box(e))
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
		if pick_box(boxes, origin, direction, e.s.shown.visible) != i32(gi) {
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
		pixel, visible := visible_top(e, preset, camera, last_shown_box(e))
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
			e.s.selection == view.Selection{.Node, boxes[last_shown_box(e)].index},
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

	// A declaration has a box, so an aggregate from a declaration is a line from its box: Run calls
	// the closed types Server and Store (by their methods), the package dir (by Load), and
	// nothing it calls is hidden except what a closed type or package holds. The unresolved calls
	// of Run have no line.
	testing.expect(
		t,
		view.set_expanded(&e.s, graph.box_of_node(&e.g, node_index(t, &e.g, "app")), true),
		"app expands",
	)
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	expect_texts(
		t,
		line_texts(&e.r, &e.g, lines),
		{
			"app -> app/sub/dir ..",
			"app#Run -> app#Server ..",
			"app#Run -> app#Store ..",
			"app#Run -> app/sub/dir ..",
			"app#Server -> ext ..",
		},
		"calls, all, app expanded: the lines of the package and of its declarations",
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
		anchors := anchor_points(&e.r, &e.s, meaning, context.temp_allocator)
		for line in lines {
			for end in ([?]i32{line.from, line.to}) {
				box, anchor := e.r.boxes[meaning][end], anchors[end]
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

// ---------------------------------------------------------------------------
// Phase 3, phase 6: a box for every group and node, of which the visible ones are drawn, picked,
// named, and framed.

@(test)
test_the_colors_of_the_classes_differ_from_each_other_and_from_the_role_colors :: proc(
	t: ^testing.T,
) {
	distance :: proc(a, b: rl.Color) -> f32 {
		dr, dg, db := f32(a.r) - f32(b.r), f32(a.g) - f32(b.g), f32(a.b) - f32(b.b)
		return math.sqrt(dr * dr + dg * dg + db * db)
	}
	// Far enough apart to tell on a screen, dimmed or not: the distance in the 255-cube.
	MIN_DISTANCE :: 50
	for a in Box_Class {
		for b in Box_Class {
			if int(a) < int(b) {
				testing.expectf(
					t,
					distance(BASE_COLORS[a], BASE_COLORS[b]) >= MIN_DISTANCE,
					"the colors of %v %v and %v %v are %.1f apart",
					a,
					BASE_COLORS[a],
					b,
					BASE_COLORS[b],
					distance(BASE_COLORS[a], BASE_COLORS[b]),
				)
			}
		}
		for color, i in ([?]rl.Color{COLOR_SELECTION, COLOR_OUT, COLOR_IN, COLOR_UNRESOLVED_MARK}) {
			testing.expectf(
				t,
				distance(BASE_COLORS[a], color) >= MIN_DISTANCE,
				"the color of %v %v is %.1f from the role color %d %v",
				a,
				BASE_COLORS[a],
				distance(BASE_COLORS[a], color),
				i,
				color,
			)
		}
		testing.expectf(
			t,
			distance(BASE_COLORS[a], BACKGROUND_COLOR) >= MIN_DISTANCE,
			"the color of %v is %.1f from the background",
			a,
			distance(BASE_COLORS[a], BACKGROUND_COLOR),
		)
		testing.expect_value(t, BASE_COLORS[a].a, u8(255))
	}
	// The mark of an unresolved call is a red that no role has.
	testing.expect(
		t,
		COLOR_UNRESOLVED_MARK.r > 200 &&
		COLOR_UNRESOLVED_MARK.g < 90 &&
		COLOR_UNRESOLVED_MARK.b < 90,
		"the mark of an unresolved call is red",
	)
}

// The calls fixture with a pointer environment, and the boxes of the package `calls` and of its
// function `Mixed`.
@(private = "file")
hidden_box_env :: proc(t: ^testing.T) -> (e: ^Pointer_Env, app, mixed: i32, ok: bool) {
	env, made := pointer_env_make(t, "golden/calls.jsonl")
	if !made {
		return nil, 0, 0, false
	}
	app = graph.box_of_node(&env.g, node_index(t, &env.g, "go:example.com/calls"))
	mixed = graph.box_of_node(&env.g, node_index(t, &env.g, "go:example.com/calls#Mixed"))
	return env, app, mixed, true
}

@(test)
test_a_hidden_box_is_not_picked_and_the_box_that_stands_for_it_is :: proc(t: ^testing.T) {
	e, app, mixed, ok := hidden_box_env(t)
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	camera := pointer_camera(e, .Top_Down)
	boxes := e.r.boxes[.Flat]
	projector := projector_make(camera, e.window)
	// A ray down through the middle of the top of the declaration.
	top := [3]f32{boxes[mixed].center.x, boxes[mixed].max.y, boxes[mixed].center.z}
	pixel, _, in_front := project(&projector, top)
	testing.expect(t, in_front, "the declaration is in front of the camera")
	origin, direction := screen_ray(&projector, pixel)

	// The package is collapsed: the declaration is not a box that can be picked, and the package is.
	testing.expect(t, !view.box_visible(&e.s, mixed), "the declaration has no box in the view")
	testing.expect_value(t, pick_box(boxes, origin, direction, e.s.shown.visible), app)
	// Without the flags every box is a candidate, and the declaration lies above its package.
	testing.expect_value(t, pick_box(boxes, origin, direction), mixed)
	// Flags that show no box show none.
	nothing := make([]bool, len(boxes), context.temp_allocator)
	testing.expect_value(t, pick_box(boxes, origin, direction, nothing), -1)

	// Expanded: the declaration is visible and is picked, as the pointer hovers and clicks it.
	testing.expect(t, view.set_expanded(&e.s, app, true), "the package expands")
	testing.expect_value(t, pick_box(boxes, origin, direction, e.s.shown.visible), mixed)
	pointer_frame(e, .Top_Down, camera, {mouse_pos = pixel})
	testing.expect_value(t, e.r.hovered, mixed)
	view.clear_selection(&e.s)
	pointer_click(e, .Top_Down, camera, pixel)
	testing.expect_value(
		t,
		e.s.selection,
		view.Selection{.Node, node_index(t, &e.g, "go:example.com/calls#Mixed")},
	)

	// Collapsed again: the same point hovers the package.
	testing.expect(t, view.set_expanded(&e.s, app, false), "the package collapses")
	pointer_frame(e, .Top_Down, camera, {mouse_pos = pixel})
	testing.expect_value(t, e.r.hovered, app)
}

@(test)
test_a_box_that_is_hidden_has_no_name_even_when_it_is_forced :: proc(t: ^testing.T) {
	window := [2]f32{1280, 800}
	camera := fitted_camera(.Top_Down, window, {GRAPH_YAW, GRAPH_PITCH})
	projector := projector_make(camera, window)
	boxes := [?]Draw_Box {
		draw_box({100, 0, 100}, {400, 0.2, 300}, 1, 0),
		draw_box({500, 0, 500}, {800, 0.2, 800}, 1, 1),
	}
	texts := [?]string{"shown", "hidden"}
	forced := [?]bool{false, true}
	visible := [?]bool{true, false}
	candidates := collect_label_candidates(
		boxes[:],
		texts[:],
		forced[:],
		&projector,
		fixed_width,
		visible = visible[:],
	)
	defer delete(candidates)
	testing.expectf(
		t,
		len(candidates) == 1 && candidates[0].box == 0,
		"only the box that is shown has a name: %v",
		candidates,
	)
	// Without flags both are named.
	both := collect_label_candidates(boxes[:], texts[:], forced[:], &projector, fixed_width)
	defer delete(both)
	testing.expect_value(t, len(both), 2)
}

@(test)
test_the_name_of_an_expanded_container_is_in_its_header_band_like_a_directory :: proc(
	t: ^testing.T,
) {
	window := [2]f32{1280, 800}
	camera := fitted_camera(.Top_Down, window, {GRAPH_YAW, GRAPH_PITCH})
	projector := projector_make(camera, window)
	texts := [?]string{"pkg", "type"}
	forced := [?]bool{false, false}
	// A package that is expanded, and a type that is not, of the same size.
	boxes := [?]Draw_Box {
		draw_box({100, 0, 100}, {400, 0.2, 300}, 1, 0),
		draw_box({500, 0, 500}, {800, 0.2, 700}, 1, 1, .Type),
	}
	header := [?]bool{true, false}
	candidates := collect_label_candidates(
		boxes[:],
		texts[:],
		forced[:],
		&projector,
		fixed_width,
		header = header[:],
	)
	defer delete(candidates)
	if !testing.expectf(t, len(candidates) == 2, "candidates %v", candidates) {
		return
	}
	for candidate in candidates {
		face := face_on_screen(&projector, boxes[candidate.box])
		if candidate.box == 0 {
			// Along the header band, at the min-z edge, and placed after the packages (tier 2).
			expect_near(t, candidate.x, face.x0 + 3, 0.01, "the left of the name of the container")
			expect_near(t, candidate.y, face.y0 + 1, 0.01, "the top of the name of the container")
			testing.expect_value(t, candidate.tier, u8(2))
		} else {
			// A declaration that is not expanded is named in its face, like a package.
			expect_near(
				t,
				candidate.x + 12,
				(face.x0 + face.x1) * 0.5,
				0.6,
				"the middle of the name of the type",
			)
			testing.expect_value(t, candidate.tier, u8(1))
		}
	}
}

@(test)
test_the_bounds_to_frame_leave_out_the_boxes_that_are_hidden :: proc(t: ^testing.T) {
	e, app, mixed, ok := hidden_box_env(t)
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	boxes := e.r.boxes[.Flat]
	extent := e.r.extents[.Flat]
	mixed_node := node_index(t, &e.g, "go:example.com/calls#Mixed")

	// A hidden node has no bounds, and a node that is shown has its box.
	none := frame_bounds(&e.g, boxes, extent, {mixed_node}, nil, e.s.shown.visible)
	testing.expectf(t, len(none) == 0, "the hidden declaration is framed as %v", none)
	delete(none)
	view.set_expanded(&e.s, app, true)
	shown := frame_bounds(&e.g, boxes, extent, {mixed_node}, nil, e.s.shown.visible)
	if testing.expect_value(t, len(shown), 1) {
		testing.expect_value(t, shown[0], Bounds{min = boxes[mixed].min, max = boxes[mixed].max})
	}
	delete(shown)

	// A directory that is collapsed is framed as its own box: the packages below it are hidden.
	view.set_expanded(&e.s, graph.box_of_group(&e.g, 0), false)
	collapsed := frame_bounds(&e.g, boxes, extent, nil, {0}, e.s.shown.visible)
	if testing.expect_value(t, len(collapsed), 1) {
		testing.expect_value(t, collapsed[0], Bounds{min = boxes[0].min, max = boxes[0].max})
	}
	delete(collapsed)
	// Expanded, it is framed with the packages below it, as it always was; and without flags too.
	view.set_expanded(&e.s, graph.box_of_group(&e.g, 0), true)
	open := frame_bounds(&e.g, boxes, extent, nil, {0}, e.s.shown.visible)
	all := frame_bounds(&e.g, boxes, extent, nil, {0})
	testing.expect(t, len(open) > 1, "an expanded directory is framed with its packages")
	testing.expect_value(t, len(open), len(all))
	delete(open)
	delete(all)
}

// ---------------------------------------------------------------------------
// Phase 3, phase 6: the dashes of an interface call, its shift sideways, the cross of an
// unresolved call, the class of a line, and the anchors over expanded containers.

// The distance of a point from the infinite line through a and b.
@(private = "file")
distance_to_line :: proc(point, a, b: [3]f32) -> f32 {
	d := b - a
	t := linalg.dot(point - a, d) / linalg.dot(d, d)
	return linalg.length(point - (a + d * t))
}

@(test)
test_a_dashed_line_is_a_bounded_number_of_segments_on_the_line :: proc(t: ^testing.T) {
	// Lines of every length from a hair to farther than the layout is wide, in every direction
	// that matters: along each axis, slanted, and straight up.
	ends := [?][2][3]f32 {
		{{0, 0, 0}, {1e-3, 0, 0}},
		{{0, 0, 0}, {1, 0, 0}},
		{{10, 0.2, 10}, {40, 0.2, 10}},
		{{10, 0.2, 10}, {10, 0.2, 90}},
		{{100, 0.4, 100}, {700, 1.4, 300}},
		{{0, 0, 0}, {1000, 0, 1000}},
		{{0, 410, 0}, {1000, 0, 1000}},
		{{500, 0, 500}, {500, 400, 500}},
		{{0, 0, 0}, {1e5, 3e4, -2e5}},
		{{0, 0, 0}, {1e9, 0, 0}},
		{{1000, 5, 1000}, {0, 5, 0}},
	}
	for line in ends {
		a, b := line[0], line[1]
		segments := dash_segments(a, b, context.temp_allocator)
		length := linalg.length(b - a)
		what := fmt.tprintf("%v to %v", a, b)
		testing.expectf(
			t,
			len(segments) >= DASH_MIN && len(segments) <= MAX_DASHES,
			"%s: %d dashes, want %d to %d",
			what,
			len(segments),
			DASH_MIN,
			MAX_DASHES,
		)
		if len(segments) == 0 {
			continue
		}
		slack := 1e-4 * length + 1e-4
		// The first dash starts where the line does, and the last ends where it ends.
		last := segments[len(segments) - 1]
		testing.expectf(
			t,
			linalg.length(segments[0].from - a) <= slack && linalg.length(last.to - b) <= slack,
			"%s: the dashes run from %v to %v",
			what,
			segments[0].from,
			last.to,
		)
		direction := (b - a) / length
		previous_end := -f32(1)
		dash := linalg.length(segments[0].to - segments[0].from)
		for segment, i in segments {
			testing.expectf(
				t,
				distance_to_line(segment.from, a, b) <= slack &&
				distance_to_line(segment.to, a, b) <= slack,
				"%s: the dash %d is off the line",
				what,
				i,
			)
			start := linalg.dot(segment.from - a, direction)
			end := linalg.dot(segment.to - a, direction)
			testing.expectf(
				t,
				end > start && (i == 0 || start > previous_end),
				"%s: the dash %d (%v to %v) does not come after a gap that follows the one before (%v)",
				what,
				i,
				start,
				end,
				previous_end,
			)
			// Every dash is as long as the first, and every gap as long as its share of it.
			expect_near(
				t,
				linalg.length(segment.to - segment.from),
				dash,
				1e-3 * length + 1e-4,
				"the length of a dash",
			)
			if i > 0 {
				expect_near(
					t,
					start - previous_end,
					dash * DASH_GAP / DASH_LENGTH,
					1e-3 * length + 1e-4,
					"the length of a gap",
				)
			}
			previous_end = end
		}
	}
	// A line of no length has no dash, and a long line has the most that there may be.
	testing.expect_value(t, len(dash_segments({3, 4, 5}, {3, 4, 5}, context.temp_allocator)), 0)
	testing.expect_value(
		t,
		len(dash_segments({0, 0, 0}, {1e6, 0, 0}, context.temp_allocator)),
		MAX_DASHES,
	)
	// On a line of the layout the dashes are several pixels long at the overview, where a unit is
	// about a pixel: neither specks nor strokes.
	overview := dash_segments({0, 0, 0}, {400, 0, 0}, context.temp_allocator)
	dash_length := linalg.length(overview[0].to - overview[0].from)
	testing.expectf(
		t,
		dash_length >= 6 && dash_length <= 30,
		"a dash of a line of 400 units is %v long",
		dash_length,
	)
	free_all(context.temp_allocator)
}

@(test)
test_a_shifted_line_is_parallel_to_the_line_and_never_on_it :: proc(t: ^testing.T) {
	ends := [?][2][3]f32 {
		{{0, 1, 0}, {100, 1, 0}},
		{{0, 1, 0}, {0, 1, 100}},
		{{10, 2, 30}, {90, 5, 70}},
		{{500, 0.5, 500}, {200, 0.5, 900}},
		{{5, 1, 5}, {5.001, 1, 5}},
	}
	flat :: proc(v: [3]f32) -> [3]f32 {
		return {v.x, 0, v.z}
	}
	for line in ends {
		a, b := line[0], line[1]
		for amount in ([?]f32{SHIFT_AMOUNT, 1, 7.5, -SHIFT_AMOUNT}) {
			from, to := shifted_line(a, b, amount)
			what := fmt.tprintf("%v to %v by %v", a, b, amount)
			// The same length and direction, and the heights as they were.
			expect_near_vec(t, to - from, b - a, 1e-3, what)
			expect_near(t, from.y, a.y, 0, "the height of the start")
			expect_near(t, to.y, b.y, 0, "the height of the end")
			// Seen from above it is |amount| away from the line, at both ends: it never lies on it.
			expect_near(t, distance_to_line(flat(from), flat(a), flat(b)), abs(amount), 1e-3, what)
			expect_near(t, distance_to_line(flat(to), flat(a), flat(b)), abs(amount), 1e-3, what)
		}
		// The other way along the same line the shift goes to the other side: the shifted lines of
		// the two directions do not coincide either.
		right_from, _ := shifted_line(a, b, SHIFT_AMOUNT)
		back_from, _ := shifted_line(b, a, SHIFT_AMOUNT)
		testing.expectf(
			t,
			abs(right_from.x - back_from.x) > 1e-3 || abs(right_from.z - back_from.z) > 1e-3,
			"%v to %v: the shifts of the two directions are on the same side",
			a,
			b,
		)
	}
	// A line straight up has no side seen from above: it is moved all the same.
	from, to := shifted_line({50, 0, 50}, {50, 100, 50}, SHIFT_AMOUNT)
	testing.expect(t, from.x != 50 || from.z != 50, "a vertical line is shifted too")
	expect_near(t, from.y, 0, 0, "the start of a vertical line keeps its height")
	expect_near(t, to.y, 100, 0, "and so does its end")
	// No shift is no change.
	from, to = shifted_line({1, 2, 3}, {4, 5, 6}, 0)
	testing.expect_value(t, from, [3]f32{1, 2, 3})
	testing.expect_value(t, to, [3]f32{4, 5, 6})
}

@(test)
test_the_cross_of_an_unresolved_call_is_two_segments_that_meet_at_the_anchor :: proc(
	t: ^testing.T,
) {
	for anchor in ([?][3]f32{{0, 0, 0}, {500, 1.4, 250}, {900, 130, 40}}) {
		for half in ([?]f32{0.5, 3, 9}) {
			cross := marker_lines(anchor, half)
			what := fmt.tprintf("the cross of half %v at %v", half, anchor)
			// Two segments of the same length, flat in the plane of the anchor.
			for segment in cross {
				expect_near(t, segment.from.y, anchor.y, 0, what)
				expect_near(t, segment.to.y, anchor.y, 0, what)
				expect_near(
					t,
					linalg.length(segment.to - segment.from),
					2 * math.SQRT_TWO * half,
					1e-4,
					what,
				)
				// Both are centred on the anchor.
				expect_near_vec(t, (segment.from + segment.to) * 0.5, anchor, 1e-3, what)
			}
			// They are not one segment drawn twice: they are at a right angle.
			one, two := cross[0].to - cross[0].from, cross[1].to - cross[1].from
			expect_near(t, linalg.dot(one, two), 0, 1e-3, what)
		}
	}
}

@(test)
test_a_marker_has_a_size_that_follows_the_box_within_bounds :: proc(t: ^testing.T) {
	small := draw_box({0, 0, 0}, {1, 1, 1})
	medium := draw_box({0, 0, 0}, {20, 1, 30})
	large := draw_box({0, 0, 0}, {600, 1, 400})
	testing.expect_value(t, marker_half(small), MARKER_MIN)
	testing.expect_value(t, marker_half(large), MARKER_MAX)
	got := marker_half(medium)
	testing.expectf(
		t,
		got > MARKER_MIN && got < MARKER_MAX,
		"the half of the cross on a medium box is %v",
		got,
	)
	// It follows the smaller side of the face, not the height.
	expect_near(t, got, MARKER_SHARE * 20, 1e-4, "the half of the cross of a box 20 by 30")
}

@(test)
test_the_cross_lies_in_a_corner_of_the_top_of_its_box_clear_of_the_name :: proc(t: ^testing.T) {
	boxes := [?]Draw_Box {
		draw_box({100, 0, 200}, {700, 1, 500}),
		draw_box({10, 0, 20}, {30, 1, 60}),
		draw_box({5, 0, 5}, {6, 1, 6}),
	}
	for box in boxes {
		for height in ([?]f32{0.25, 130.05}) {
			point := marker_point(box, height)
			testing.expect_value(t, point.y, height)
			testing.expectf(
				t,
				point.x >= box.min.x &&
				point.x <= box.max.x &&
				point.z >= box.min.z &&
				point.z <= box.max.z,
				"the cross at %v is off the box %v to %v",
				point,
				box.min,
				box.max,
			)
			// In the corner at the greatest x and z, which neither the name in the middle of the face nor
			// the name in the header band at the least z reaches: nearer the corner than the middle,
			// and with the whole cross on the face when the box is large enough for it.
			testing.expect(
				t,
				point.x >= box.center.x && point.z >= box.center.z,
				"the cross is not in the corner of the face",
			)
			half := marker_half(box)
			if min(box.size.x, box.size.z) >= 4 * half {
				testing.expect(
					t,
					point.x > box.center.x &&
					point.z > box.center.z &&
					point.x + half <= box.max.x &&
					point.z + half <= box.max.z,
					"the cross is not in a corner of the face, whole",
				)
			}
		}
	}
}

@(test)
test_a_line_carries_the_class_of_its_aggregate_and_an_unresolved_aggregate_is_a_marker :: proc(
	t: ^testing.T,
) {
	e, ok := line_env_make(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	defer free_all(context.temp_allocator)

	// The calls of the module: the package calls calls into other, by a concrete call and by a call
	// of a method of an interface. The package is collapsed, so the lines start at it.
	view.set_edge_kind(&e.s, .Calls)
	calls_box := graph.box_of_node(&e.g, node_index(t, &e.g, "go:example.com/calls"))
	other_box := graph.box_of_node(&e.g, node_index(t, &e.g, "go:example.com/calls/other"))
	lines := collect_lines(&e.r, &e.s, context.temp_allocator)
	concrete, interface_calls := 0, 0
	for line in lines {
		testing.expect_value(t, line.class, e.s.aggregates[line.aggregate].class)
		testing.expect_value(t, line.from, calls_box)
		testing.expect_value(t, line.to, other_box)
		switch line.class {
		case .Concrete:
			concrete += 1
		case .Interface:
			interface_calls += 1
		case .Unresolved:
			testing.expect(t, false, "an unresolved aggregate has no line")
		}
	}
	testing.expect_value(t, concrete, 1)
	testing.expect_value(t, interface_calls, 1)

	// The unresolved calls of the package are a cross on its box, one for the aggregate.
	markers := collect_markers(&e.r, &e.s, context.temp_allocator)
	if testing.expect_value(t, len(markers), 1) {
		testing.expect_value(t, markers[0].box, calls_box)
		testing.expect(t, e.s.aggregates[markers[0].aggregate].target < 0, "it has no target")
		testing.expect(t, !markers[0].highlighted, "nothing is selected")
	}

	// Mixed is selected after its package expands: its unresolved aggregate is highlighted.
	view.set_edge_mode(&e.s, .All)
	view.set_expanded(&e.s, calls_box, true)
	mixed_node := node_index(t, &e.g, "go:example.com/calls#Mixed")
	view.select_node(&e.s, mixed_node)
	markers = collect_markers(&e.r, &e.s, context.temp_allocator)
	mixed_box := graph.box_of_node(&e.g, mixed_node)
	found := false
	for marker in markers {
		if marker.box == mixed_box {
			found = true
			testing.expect(
				t,
				marker.highlighted,
				"the selection's own unresolved calls are highlighted",
			)
		} else {
			testing.expect(t, !marker.highlighted, "the unresolved calls of other boxes are not")
		}
	}
	testing.expect(t, found, "Mixed has a cross")
	lines = collect_lines(&e.r, &e.s, context.temp_allocator)
	interface_from_mixed := false
	for line in lines {
		interface_from_mixed ||=
			line.from == mixed_box && line.class == .Interface && line.highlighted
	}
	testing.expect(
		t,
		interface_from_mixed,
		"the call of Mixed to a method of an interface is a highlighted line",
	)

	// The kind imports has neither a class other than concrete nor a cross.
	view.set_edge_kind(&e.s, .Imports)
	for line in collect_lines(&e.r, &e.s, context.temp_allocator) {
		testing.expect_value(t, line.class, graph.Call_Class.Concrete)
	}
	testing.expect_value(t, len(collect_markers(&e.r, &e.s, context.temp_allocator)), 0)
}

@(test)
test_the_anchors_of_the_default_view_are_those_of_phase_2 :: proc(t: ^testing.T) {
	for rel in FIXTURE_FILES {
		e, ok := line_env_make(t, rel)
		if !ok {
			continue
		}
		defer line_env_destroy(e)
		defer free_all(context.temp_allocator)
		for meaning in layout.Meaning {
			anchors := anchor_points(&e.r, &e.s, meaning, context.temp_allocator)
			boxes := e.r.boxes[meaning]
			if !testing.expect_value(t, len(anchors), len(boxes)) {
				continue
			}
			top := e.r.extents[meaning].max.y + EDGE_LIFT
			for box, i in boxes {
				if !view.box_visible(&e.s, i32(i)) {
					continue
				}
				// Over the middle of the box, a little above its top; in the flat view above the
				// whole layout, so that no box hides a line.
				want_y := top if meaning == .Flat else box.max.y + EDGE_LIFT
				want := [3]f32{box.center.x, want_y, box.center.z}
				testing.expectf(
					t,
					anchors[i] == want,
					"%s, %v: the anchor of the box %d is %v, want %v",
					rel,
					meaning,
					i,
					anchors[i],
					want,
				)
			}
		}
	}
}

@(test)
test_the_anchor_of_an_expanded_container_is_above_its_tallest_visible_child :: proc(
	t: ^testing.T,
) {
	e, ok := line_env_make(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	defer free_all(context.temp_allocator)
	box_of :: proc(t: ^testing.T, e: ^Line_Env, id: string) -> i32 {
		return graph.box_of_node(&e.g, node_index(t, &e.g, id))
	}
	calls_box := box_of(t, e, "go:example.com/calls")
	stack_box := box_of(t, e, "go:example.com/calls#Stack")
	push_box := box_of(t, e, "go:example.com/calls#Stack.Push")
	other_box := box_of(t, e, "go:example.com/calls/other")
	target_box := box_of(t, e, "go:example.com/calls#Target")
	before: [layout.Meaning][][3]f32
	for meaning in layout.Meaning {
		before[meaning] = anchor_points(&e.r, &e.s, meaning, context.temp_allocator)
	}

	// Package and type expanded: in the 3d view the anchor of the package is above its declarations
	// and their methods, and the anchors of other boxes did not move; in the flat view every anchor
	// is above every box that is shown.
	view.set_expanded(&e.s, calls_box, true)
	view.set_expanded(&e.s, stack_box, true)
	for meaning in layout.Meaning {
		after := anchor_points(&e.r, &e.s, meaning, context.temp_allocator)
		boxes := e.r.boxes[meaning]
		highest := f32(0)
		for box, i in boxes {
			if view.box_visible(&e.s, i32(i)) {
				highest = max(highest, box.max.y)
			}
		}
		for anchor, i in after {
			if !view.box_visible(&e.s, i32(i)) {
				testing.expectf(
					t,
					anchor == {},
					"%v: a hidden box has the anchor %v",
					meaning,
					anchor,
				)
				continue
			}
			testing.expectf(
				t,
				anchor.x == boxes[i].center.x && anchor.z == boxes[i].center.z,
				"%v: the anchor of the box %d is not over its middle",
				meaning,
				i,
			)
			testing.expectf(
				t,
				anchor.y > boxes[i].max.y,
				"%v: the anchor of the box %d is %v, not above its top %v",
				meaning,
				i,
				anchor.y,
				boxes[i].max.y,
			)
			if meaning == .Flat {
				expect_near(
					t,
					anchor.y,
					highest + EDGE_LIFT,
					1e-5,
					"the height of every anchor in the flat view",
				)
			}
		}
		if meaning == .Import_Layer {
			// The method Push stands on the type Stack, which stands on the package: the anchors of
			// the package and of the type are above the top of Push.
			testing.expect(
				t,
				after[calls_box].y > boxes[push_box].max.y,
				"the package is above its method",
			)
			testing.expect(
				t,
				after[stack_box].y > boxes[push_box].max.y,
				"the type is above its method",
			)
			expect_near(
				t,
				after[calls_box].y,
				max(boxes[push_box].max.y, boxes[calls_box].max.y) + EDGE_LIFT,
				1e-3,
				"the anchor of the package is above the tallest of what it holds",
			)
			// Another package, and a declaration with nothing below it, are as they were.
			testing.expect_value(t, after[other_box], before[meaning][other_box])
			expect_near(
				t,
				after[target_box].y,
				boxes[target_box].max.y + EDGE_LIFT,
				1e-5,
				"a declaration's own top",
			)
		}
	}

	// Collapsed again, the anchors are what they were.
	view.set_expanded(&e.s, calls_box, false)
	for meaning in layout.Meaning {
		again := anchor_points(&e.r, &e.s, meaning, context.temp_allocator)
		testing.expect(
			t,
			slice.equal(again, before[meaning]),
			"the anchors are those of the start again",
		)
	}
}

// ---------------------------------------------------------------------------
// Phase 3, phase 6: a double-click on a box expands or collapses it.

@(test)
test_a_double_click_expands_a_box_and_a_second_one_collapses_it :: proc(t: ^testing.T) {
	e, app, mixed, ok := hidden_box_env(t)
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	camera := pointer_camera(e, .Top_Down)
	calls_node := node_index(t, &e.g, "go:example.com/calls")
	pixel, found := visible_top(e, .Top_Down, camera, int(app))
	testing.expect(t, found, "the package has a visible top")

	// A single click selects the package and changes nothing else.
	pointer_click(e, .Top_Down, camera, pixel)
	testing.expect_value(t, e.s.selection, view.Selection{.Node, calls_node})
	testing.expect(t, !e.s.expanded[app], "a single click does not expand")
	testing.expect(t, !view.box_visible(&e.s, mixed), "the declarations are hidden")

	// A second click at the same place within the time is a double-click: it expands the package,
	// so the declarations are boxes.
	before := e.s.structure_version
	pointer_click(e, .Top_Down, camera, pixel, 0.05)
	testing.expect(t, e.s.expanded[app], "a double-click expands the package")
	testing.expect(t, view.box_visible(&e.s, mixed), "the declaration has a box")
	testing.expect(t, e.s.structure_version > before, "the view changed")
	testing.expect_value(t, e.s.selection, view.Selection{.Node, calls_node})

	// Where the package's own face shows (the header band at its edge: its declarations lie in the
	// rest), a double-click collapses it again.
	box := e.r.boxes[.Flat][app]
	projector := projector_make(camera, e.window)
	header, _, in_front := project(&projector, {box.min.x + 2, box.max.y, box.min.z + 2})
	testing.expect(t, in_front, "the header is in front of the camera")
	origin, direction := screen_ray(&projector, header)
	testing.expect_value(t, pick_box(e.r.boxes[.Flat], origin, direction, e.s.shown.visible), app)
	pointer_click(e, .Top_Down, camera, header)
	pointer_click(e, .Top_Down, camera, header, 0.05)
	testing.expect(t, !e.s.expanded[app], "a double-click collapses the package again")
	testing.expect(t, !view.box_visible(&e.s, mixed), "the declarations are hidden again")
}

@(test)
test_a_double_click_selects_a_box_that_cannot_expand_and_expands_one_that_can :: proc(
	t: ^testing.T,
) {
	e, app, mixed, ok := hidden_box_env(t)
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	camera := pointer_camera(e, .Top_Down)
	stack := graph.box_of_node(&e.g, node_index(t, &e.g, "go:example.com/calls#Stack"))
	push := graph.box_of_node(&e.g, node_index(t, &e.g, "go:example.com/calls#Stack.Push"))
	view.set_expanded(&e.s, app, true)

	// A function has nothing to show: the double-click only selects it.
	pixel, found := visible_top(e, .Top_Down, camera, int(mixed))
	testing.expect(t, found, "Mixed has a visible top")
	before := e.s.structure_version
	pointer_click(e, .Top_Down, camera, pixel)
	pointer_click(e, .Top_Down, camera, pixel, 0.05)
	testing.expect_value(
		t,
		e.s.selection,
		view.Selection{.Node, node_index(t, &e.g, "go:example.com/calls#Mixed")},
	)
	testing.expect_value(t, e.s.structure_version, before)

	// A type has its methods: the double-click shows them as boxes.
	pixel, found = visible_top(e, .Top_Down, camera, int(stack))
	testing.expect(t, found, "Stack has a visible top")
	pointer_click(e, .Top_Down, camera, pixel)
	testing.expect(t, !view.box_visible(&e.s, push), "a single click on Stack shows no method")
	pointer_click(e, .Top_Down, camera, pixel, 0.05)
	testing.expect(t, e.s.expanded[stack], "a double-click expands Stack")
	testing.expect(t, view.box_visible(&e.s, push), "its method has a box")
}

@(test)
test_two_clicks_that_are_far_apart_or_far_between_are_no_double_click :: proc(t: ^testing.T) {
	e, app, mixed, ok := hidden_box_env(t)
	if !ok {
		return
	}
	defer pointer_env_destroy(e)
	camera := pointer_camera(e, .Top_Down)
	pixel, _ := visible_top(e, .Top_Down, camera, int(app))

	// More than 0.4 seconds apart.
	pointer_click(e, .Top_Down, camera, pixel)
	pointer_click(e, .Top_Down, camera, pixel, 0.3)
	testing.expect(t, !e.s.expanded[app], "two clicks 0.6 seconds apart expand nothing")

	// Close in time and 30 pixels apart.
	other := pixel + {30, 0}
	pointer_click(e, .Top_Down, camera, pixel)
	pointer_click(e, .Top_Down, camera, other, 0.05)
	testing.expect(t, !e.s.expanded[app], "two clicks in two places expand nothing")

	// A drag between two clicks of the same place: two single clicks.
	view.clear_selection(&e.s)
	pointer_click(e, .Top_Down, camera, pixel)
	pointer_frame(
		e,
		.Top_Down,
		camera,
		{mouse_pos = pixel, buttons_down = {.Left}, buttons_pressed = {.Left}, delta_time = 0.01},
	)
	pointer_frame(
		e,
		.Top_Down,
		camera,
		{mouse_pos = pixel + {40, 0}, buttons_released = {.Left}, delta_time = 0.01},
	)
	pointer_click(e, .Top_Down, camera, pixel, 0.05)
	testing.expect(t, !e.s.expanded[app], "a drag between two clicks makes them single clicks")
	testing.expect(t, !view.box_visible(&e.s, mixed), "nothing was expanded")

	// A double-click on nothing clears the selection and expands nothing.
	nothing := [2]f32{e.rect.min.x + 4, e.rect.max.y - 4}
	view.select_node(&e.s, node_index(t, &e.g, "go:example.com/calls"))
	before := e.s.structure_version
	pointer_click(e, .Top_Down, camera, nothing)
	pointer_click(e, .Top_Down, camera, nothing, 0.05)
	testing.expect_value(t, e.s.selection, view.Selection{.None, -1})
	testing.expect_value(t, e.s.structure_version, before)
}

// ---------------------------------------------------------------------------
// Phase 4, phase 7: the faces of the boxes from a kept vertex array, the outlines, and the lines
// from a cache. None of it needs a window: the vertices, the data of the vertex array, the segments
// of the lines, and the keys are plain data, and the GPU only draws them (vertexcheck of the plan
// directory compares them with raylib's, and the screenshots of the scripted runs with the frame
// that drew them one by one).

// A corner of a box as raylib's DrawCube and DrawCubeWires name it: -1 for center - size / 2 and
// +1 for center + size / 2 on each axis.
@(private = "file")
Corner :: [3]i8

// The vertices of DrawCube of raylib 6.2, a face after another: the 12 triangles of the front (z+),
// back (z-), top (y+), bottom (y-), right (x+), and left (x-) faces, 3 vertices each, in the order of
// the source. Written out here, apart from the code under test.
@(private = "file")
REFERENCE_FACES := [36]Corner {
	// front
	{-1, -1, +1},
	{+1, -1, +1},
	{-1, +1, +1},
	{+1, +1, +1},
	{-1, +1, +1},
	{+1, -1, +1},
	// back
	{-1, -1, -1},
	{-1, +1, -1},
	{+1, -1, -1},
	{+1, +1, -1},
	{+1, -1, -1},
	{-1, +1, -1},
	// top
	{-1, +1, -1},
	{-1, +1, +1},
	{+1, +1, +1},
	{+1, +1, -1},
	{-1, +1, -1},
	{+1, +1, +1},
	// bottom
	{-1, -1, -1},
	{+1, -1, +1},
	{-1, -1, +1},
	{+1, -1, -1},
	{+1, -1, +1},
	{-1, -1, -1},
	// right
	{+1, -1, -1},
	{+1, +1, -1},
	{+1, +1, +1},
	{+1, -1, +1},
	{+1, -1, -1},
	{+1, +1, +1},
	// left
	{-1, -1, -1},
	{-1, +1, +1},
	{-1, +1, -1},
	{-1, -1, +1},
	{-1, +1, +1},
	{-1, -1, -1},
}

// The vertices of DrawCubeWires of raylib 6.2: 12 lines of 2 vertices, the front square, the back
// square, and the four edges between them (read from the disassembly of libraylib.so).
@(private = "file")
REFERENCE_OUTLINE := [24]Corner {
	// front square
	{-1, -1, +1},
	{+1, -1, +1},
	{+1, -1, +1},
	{+1, +1, +1},
	{+1, +1, +1},
	{-1, +1, +1},
	{-1, +1, +1},
	{-1, -1, +1},
	// back square
	{-1, -1, -1},
	{+1, -1, -1},
	{+1, -1, -1},
	{+1, +1, -1},
	{+1, +1, -1},
	{-1, +1, -1},
	{-1, +1, -1},
	{-1, -1, -1},
	// the edges between them
	{-1, +1, +1},
	{-1, +1, -1},
	{+1, +1, +1},
	{+1, +1, -1},
	{-1, -1, +1},
	{-1, -1, -1},
	{+1, -1, +1},
	{+1, -1, -1},
}

// The vertex of a corner of the box at `center` with `size`, as the vertex of raylib's DrawCube is
// once its matrix has moved it: f32 arithmetic, one rounding for each axis.
@(private = "file")
reference_vertex :: proc(center, size: [3]f32, corner: Corner) -> [3]f32 {
	vertex: [3]f32
	for axis in 0 ..< 3 {
		half := size[axis] * 0.5
		if corner[axis] < 0 {
			vertex[axis] = center[axis] - half
		} else {
			vertex[axis] = center[axis] + half
		}
	}
	return vertex
}

// The bits of a vertex, so that -0 and 0 are two vertices and a difference of one bit is one.
@(private = "file")
vertex_bits :: proc(vertex: [3]f32) -> [3]u32 {
	return transmute([3]u32)vertex
}

// Centers and sizes of every kind: negative, large, small, not a power of two, a size that is
// lost in the center, and a pseudo-random run over seven orders of magnitude.
@(private = "file")
vertex_cases :: proc(allocator := context.temp_allocator) -> [][2][3]f32 {
	cases := make([dynamic][2][3]f32, allocator)
	fixed := [?][2][3]f32 {
		{{0, 0, 0}, {1, 1, 1}},
		{{10, 20, 30}, {4, 6, 8}},
		{{-5, -7, -9}, {2, 4, 6}},
		{{3, 3, 3}, {-2, -4, -6}},
		{{-3, 5, -7}, {-0.5, 0.25, -8}},
		{{1e7, -3e6, 4.5e5}, {1e6, 2e5, 3e4}},
		{{-1e12, 1e12, 5e11}, {3e9, 4e9, 5e9}},
		{{1e-5, 2e-5, -3e-5}, {1e-6, 5e-7, 2.5e-6}},
		{{0.1, 0.2, 0.3}, {0.7, 1.1, 3.3}},
		{{1000.123, 456.789, 12.345}, {33.333, 66.667, 0.001}},
		{{500, 0.1, 500}, {1000, 0.2, 1000}},
		{{1e8, 1e8, 1e8}, {1, 1, 1}},
		{{16777216, -16777216, 3}, {1, 3, 1e-3}},
		{{0, 0, 0}, {0, 0, 0}},
	}
	append(&cases, ..fixed[:])
	// splitmix64, so that the run is the same everywhere.
	state := u64(20261202)
	next :: proc(state: ^u64) -> f32 {
		state^ += 0x9E3779B97F4A7C15
		z := state^
		z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
		z = (z ~ (z >> 27)) * 0x94D049BB133111EB
		z = z ~ (z >> 31)
		return f32(z >> 40) / f32(1 << 24) // [0, 1)
	}
	value :: proc(state: ^u64, low, high: f32, signed: bool) -> f32 {
		v := math.pow(10, low + (high - low) * next(state))
		if signed && next(state) < 0.5 {
			v = -v
		}
		return v
	}
	for _ in 0 ..< 2000 {
		center := [3]f32 {
			value(&state, -3, 7, true),
			value(&state, -3, 7, true),
			value(&state, -3, 7, true),
		}
		size := [3]f32 {
			value(&state, -3, 6, false),
			value(&state, -3, 6, false),
			value(&state, -3, 6, false),
		}
		append(&cases, [2][3]f32{center, size})
	}
	return cases[:]
}

@(test)
test_the_vertices_of_a_box_are_those_of_draw_cube_and_draw_cube_wires :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, len(box_face_vertices({}, {})), 36)
	testing.expect_value(t, len(box_outline_vertices({}, {})), 24)
	bad_faces, bad_outlines := 0, 0
	cases := vertex_cases()
	for box in cases {
		center, size := box[0], box[1]
		faces := box_face_vertices(center, size)
		for corner, i in REFERENCE_FACES {
			want := reference_vertex(center, size, corner)
			if vertex_bits(faces[i]) != vertex_bits(want) {
				bad_faces += 1
				if bad_faces <= 3 {
					testing.expectf(
						t,
						false,
						"center %v size %v: the face vertex %d is %v, want %v",
						center,
						size,
						i,
						faces[i],
						want,
					)
				}
			}
		}
		outline := box_outline_vertices(center, size)
		for corner, i in REFERENCE_OUTLINE {
			want := reference_vertex(center, size, corner)
			if vertex_bits(outline[i]) != vertex_bits(want) {
				bad_outlines += 1
				if bad_outlines <= 3 {
					testing.expectf(
						t,
						false,
						"center %v size %v: the outline vertex %d is %v, want %v",
						center,
						size,
						i,
						outline[i],
						want,
					)
				}
			}
		}
	}
	testing.expectf(t, len(cases) > 2000, "%d cases", len(cases))
	testing.expect_value(t, bad_faces, 0)
	testing.expect_value(t, bad_outlines, 0)
}

// The states of the view that the drawing tests go through, each one a step on from the one
// before: the start, a package selected, the kind calls with every edge, a package expanded, one of
// its declarations selected, everything expanded, and two hops in the mode selection. A fixture that
// lacks what a step needs leaves the view as it was.
@(private = "file")
DRAW_STEPS :: 7

// Puts the view of the fixture into the state of the step, and returns what the step did.
@(private = "file")
draw_step :: proc(e: ^Line_Env, step: int) -> string {
	g := &e.g
	switch step {
	case 0:
		return "the start"
	case 1:
		for node, i in g.snap.nodes {
			if node.kind == .Package && !node.external {
				view.select_node(&e.s, i32(i))
				break
			}
		}
		return "a package selected"
	case 2:
		view.clear_selection(&e.s)
		view.set_edge_kind(&e.s, .Calls)
		view.set_edge_mode(&e.s, .All)
		return "calls, all"
	case 3:
		for node, i in g.snap.nodes {
			box := graph.box_of_node(g, i32(i))
			if node.kind == .Package && !node.external && graph.can_expand(g, box) {
				view.set_expanded(&e.s, box, true)
				break
			}
		}
		return "a package expanded"
	case 4:
		if mixed, found := graph.find_node(g, "go:example.com/calls#Mixed"); found {
			view.select_node(&e.s, mixed)
			return "Mixed selected"
		}
		for node, i in g.snap.nodes {
			box := graph.box_of_node(g, i32(i))
			if node.kind != .Package && !node.external && view.box_visible(&e.s, box) {
				view.select_node(&e.s, i32(i))
				break
			}
		}
		return "a declaration selected"
	case 5:
		all := make([]bool, graph.box_count(g), context.temp_allocator)
		slice.fill(all, true)
		view.set_expansion(&e.s, all)
		return "everything expanded"
	case 6:
		view.set_hops(&e.s, 2)
		view.set_edge_mode(&e.s, .Selection)
		return "two hops, the mode selection"
	}
	return "no such step"
}

@(test)
test_the_vertex_array_holds_36_vertices_and_the_fill_of_each_shown_box_in_box_order :: proc(
	t: ^testing.T,
) {
	shown_boxes_seen, selections_seen := 0, 0
	for rel in FIXTURE_FILES {
		e, ok := line_env_make(t, rel)
		if !ok {
			continue
		}
		defer line_env_destroy(e)
		defer free_all(context.temp_allocator)
		for step in 0 ..< DRAW_STEPS {
			name := draw_step(e, step)
			has_selection := e.s.selection.kind != .None
			for meaning in layout.Meaning {
				boxes := e.r.boxes[meaning]
				sentinel := rl.Color{1, 2, 3, 4}
				fill := make([]rl.Color, len(boxes), context.temp_allocator)
				slice.fill(fill, sentinel)
				data := faces_data_make(boxes, &e.s, fill, context.temp_allocator)

				shown := 0
				for _, i in boxes {
					if view.box_visible(&e.s, i32(i)) {
						shown += 1
					}
				}
				what := fmt.tprintf("%s, %s, %v", rel, name, meaning)
				testing.expectf(
					t,
					data.boxes == shown,
					"%s: %d boxes, want %d",
					what,
					data.boxes,
					shown,
				)
				if !testing.expectf(
					t,
					len(data.positions) == 36 * shown && len(data.colors) == 36 * shown,
					"%s: %d positions and %d colors, want %d",
					what,
					len(data.positions),
					len(data.colors),
					36 * shown,
				) {
					continue
				}
				k := 0
				mismatches := 0
				for box, i in boxes {
					if !view.box_visible(&e.s, i32(i)) {
						// What is not shown has no fill: the box's entry is left as it was.
						if fill[i] != sentinel {
							mismatches += 1
						}
						continue
					}
					want_fill := box_fill_color(box.class, box_role(&e.s, box), has_selection)
					if fill[i] != want_fill {
						mismatches += 1
					}
					for corner, j in REFERENCE_FACES {
						want := reference_vertex(box.center, box.size, corner)
						if vertex_bits(data.positions[k]) != vertex_bits(want) ||
						   data.colors[k] != want_fill {
							mismatches += 1
							if mismatches <= 3 {
								testing.expectf(
									t,
									false,
									"%s: box %d vertex %d is %v %v, want %v %v",
									what,
									i,
									j,
									data.positions[k],
									data.colors[k],
									want,
									want_fill,
								)
							}
						}
						k += 1
					}
				}
				testing.expectf(t, mismatches == 0, "%s: %d differences", what, mismatches)
				shown_boxes_seen += shown
				if has_selection {
					selections_seen += 1
				}
			}
		}
	}
	testing.expect(
		t,
		shown_boxes_seen > 0 && selections_seen > 0,
		"the test saw boxes and selections",
	)
}

// What view_draw drew of the lines at 40c0771, kept as plain data: the segments with their colors
// in the order of drawing, and what the frame record got.
@(private = "file")
Reference_Lines :: struct {
	segments: [dynamic]Cached_Segment,
	edges:    int,
	lines:    [view.Edge_Kind][graph.Call_Class]int,
	markers:  [dynamic]i32,
}

// The lines of view_draw as they were before the cache: collect_lines for the aggregates that are
// not highlighted and then those that are, dashes for the calls of an interface method (moved
// sideways), then collect_markers, a cross of two segments in three strokes for each.
@(private = "file")
reference_lines :: proc(e: ^Line_Env, meaning: layout.Meaning) -> Reference_Lines {
	reference: Reference_Lines
	reference.segments = make([dynamic]Cached_Segment, context.temp_allocator)
	reference.markers = make([dynamic]i32, context.temp_allocator)
	boxes := e.r.boxes[meaning]
	has_selection := e.s.selection.kind != .None
	anchors := anchor_points(&e.r, &e.s, meaning, context.temp_allocator)
	for line in collect_lines(&e.r, &e.s, context.temp_allocator) {
		color := COLOR_EDGE_DIM if has_selection else COLOR_EDGE
		if line.highlighted {
			color = edge_highlight_color(&e.s, int(line.aggregate))
		}
		from, to := anchors[line.from], anchors[line.to]
		if line.class == .Interface {
			from, to = shifted_line(from, to, SHIFT_AMOUNT)
			for dash in dash_segments(from, to, context.temp_allocator) {
				append(&reference.segments, Cached_Segment{dash.from, dash.to, color})
			}
		} else {
			append(&reference.segments, Cached_Segment{from, to, color})
		}
		reference.edges += 1
		reference.lines[e.s.edge_kind][line.class] += 1
	}
	for marker in collect_markers(&e.r, &e.s, context.temp_allocator) {
		box := boxes[marker.box]
		center := marker_point(box, anchors[marker.box].y)
		for segment in marker_lines(center, marker_half(box)) {
			for stroke in ([?]f32{-MARKER_STROKE, 0, MARKER_STROKE}) {
				offset := [3]f32{stroke, 0, 0}
				append(
					&reference.segments,
					Cached_Segment {
						segment.from + offset,
						segment.to + offset,
						COLOR_UNRESOLVED_MARK,
					},
				)
			}
		}
		append(&reference.markers, marker.box)
	}
	return reference
}

@(test)
test_the_lines_cache_holds_the_segments_and_counts_that_view_draw_drew_at_head :: proc(
	t: ^testing.T,
) {
	solid, dashes, crosses, highlighted, dimmed := 0, 0, 0, 0, 0
	for rel in FIXTURE_FILES {
		e, ok := line_env_make(t, rel)
		if !ok {
			continue
		}
		defer line_env_destroy(e)
		defer free_all(context.temp_allocator)
		for step in 0 ..< DRAW_STEPS {
			name := draw_step(e, step)
			for meaning in layout.Meaning {
				what := fmt.tprintf("%s, %s, %v", rel, name, meaning)
				want := reference_lines(e, meaning)
				lines_cache_update(&e.r, &e.s, meaning)
				// The frame record gets the counts of the cache, and the boxes of the crosses.
				clear(&e.r.frame.markers)
				e.r.frame.drawn_edges = -1
				lines_record(&e.r)

				c := &e.r.lines
				if !testing.expectf(
					t,
					len(c.segments) == len(want.segments),
					"%s: %d segments, want %d",
					what,
					len(c.segments),
					len(want.segments),
				) {
					continue
				}
				first := -1
				for segment, i in c.segments {
					same :=
						vertex_bits(segment.from) == vertex_bits(want.segments[i].from) &&
						vertex_bits(segment.to) == vertex_bits(want.segments[i].to) &&
						segment.color == want.segments[i].color
					if !same {
						first = i
						break
					}
				}
				testing.expectf(
					t,
					first < 0,
					"%s: the segment %d is %v, want %v",
					what,
					first,
					c.segments[first] if first >= 0 else Cached_Segment{},
					want.segments[first] if first >= 0 else Cached_Segment{},
				)
				testing.expect_value(t, e.r.frame.drawn_edges, want.edges)
				testing.expect_value(t, e.r.frame.drawn_lines, want.lines)
				testing.expect_value(t, e.r.frame.drawn_markers, len(want.markers))
				testing.expectf(
					t,
					slice.equal(e.r.frame.markers[:], want.markers[:]),
					"%s: the crosses are on the boxes %v, want %v",
					what,
					e.r.frame.markers[:],
					want.markers[:],
				)
				// The same cache in the next frame: reused, and the record is the same again.
				testing.expect(t, !lines_cache_update(&e.r, &e.s, meaning), "the cache is reused")
				clear(&e.r.frame.markers)
				lines_record(&e.r)
				testing.expect_value(t, len(e.r.frame.markers), len(want.markers))

				for kind in view.Edge_Kind {
					solid += want.lines[kind][.Concrete]
					dashes += want.lines[kind][.Interface]
				}
				crosses += len(want.markers)
				for segment in want.segments {
					switch segment.color {
					case COLOR_EDGE_DIM:
						dimmed += 1
					case COLOR_OUT, COLOR_IN:
						highlighted += 1
					}
				}
			}
		}
	}
	testing.expectf(
		t,
		solid > 0 && dashes > 0 && crosses > 0 && highlighted > 0 && dimmed > 0,
		"the states had solid lines (%d), dashed lines (%d), crosses (%d), highlighted segments (%d), and dimmed ones (%d)",
		solid,
		dashes,
		crosses,
		highlighted,
		dimmed,
	)
}

@(test)
test_a_key_names_the_state_its_versions_the_meaning_and_the_number_of_boxes :: proc(
	t: ^testing.T,
) {
	e, ok := line_env_make(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	other := view.make_state(&e.g)
	defer view.destroy_state(&other)

	boxes := len(e.r.boxes[.Flat])
	key := draw_key_make(&e.s, .Flat, boxes)
	testing.expect(
		t,
		key == draw_key_make(&e.s, .Flat, boxes),
		"the same state gives the same key",
	)
	testing.expect(t, key != draw_key_make(&e.s, .Import_Layer, boxes), "another meaning")
	testing.expect(t, key != draw_key_make(&e.s, .Flat, boxes + 1), "another number of boxes")
	// Two states of one graph with the same versions: only their addresses tell them apart.
	testing.expect_value(t, other.version, e.s.version)
	testing.expect_value(t, other.structure_version, e.s.structure_version)
	testing.expect(t, key != draw_key_make(&other, .Flat, boxes), "another state")
	// A change of the view is a new version, and one of the shown boxes a new structure version.
	view.set_edge_mode(&e.s, .All)
	after_mode := draw_key_make(&e.s, .Flat, boxes)
	testing.expect(t, key != after_mode, "another version")
	testing.expect_value(t, after_mode.structure_version, key.structure_version)
	view.set_edge_kind(&e.s, .Calls)
	after_kind := draw_key_make(&e.s, .Flat, boxes)
	testing.expect(t, after_mode != after_kind, "another kind")
	testing.expect(
		t,
		after_kind.structure_version != after_mode.structure_version,
		"the aggregates",
	)
	// A change that skipped the view's refresh is told by the structure version alone.
	e.s.structure_version += 1
	testing.expect(t, after_kind != draw_key_make(&e.s, .Flat, boxes), "a structure version")
	e.s.structure_version -= 1
	e.s.version += 1
	testing.expect(t, after_kind != draw_key_make(&e.s, .Flat, boxes), "a version")
	e.s.version -= 1
	testing.expect(t, after_kind == draw_key_make(&e.s, .Flat, boxes), "both back again")

	// The cache of the vertex array is current for its key and for nothing else.
	cache := Faces_Cache {
		valid = true,
		key   = after_kind,
	}
	testing.expect(t, faces_current(&cache, after_kind), "the vertex array is current for its key")
	testing.expect(t, !faces_current(&cache, key), "another version")
	testing.expect(t, !faces_current(&cache, draw_key_make(&other, .Flat, boxes)), "another state")
	testing.expect(
		t,
		!faces_current(&cache, draw_key_make(&e.s, .Import_Layer, boxes)),
		"another meaning",
	)
	testing.expect(
		t,
		!faces_current(&cache, draw_key_make(&e.s, .Flat, boxes - 1)),
		"another count",
	)
	cache.valid = false
	testing.expect(
		t,
		!faces_current(&cache, after_kind),
		"a vertex array that was not made is not current",
	)
}

@(test)
test_the_lines_cache_is_remade_only_when_its_key_changes :: proc(t: ^testing.T) {
	e, ok := line_env_make(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer line_env_destroy(e)
	defer free_all(context.temp_allocator)
	other := view.make_state(&e.g)
	defer view.destroy_state(&other)

	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "the first frame makes the cache")
	testing.expect(
		t,
		!lines_cache_update(&e.r, &e.s, .Flat),
		"the next frame of the same key reuses it",
	)
	testing.expect(t, !lines_cache_update(&e.r, &e.s, .Flat), "and the one after")
	// Another meaning has other anchors, and the cache holds one key: it is made again, twice.
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Import_Layer), "another meaning")
	testing.expect(t, !lines_cache_update(&e.r, &e.s, .Import_Layer), "the same meaning again")
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "back to the first meaning")
	// Another state with the same versions, and the state again.
	testing.expect_value(t, other.version, e.s.version)
	testing.expect(t, lines_cache_update(&e.r, &other, .Flat), "another State")
	testing.expect(t, !lines_cache_update(&e.r, &other, .Flat), "that State again")
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "the first State again")
	// Every change of the view that changes the lines is a new version.
	view.set_edge_kind(&e.s, .Calls)
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "the kind calls")
	testing.expect(t, e.r.lines.edges > 0, "with lines of the calls")
	view.set_edge_mode(&e.s, .All)
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "the mode all")
	calls_box := graph.box_of_node(&e.g, node_index(t, &e.g, "go:example.com/calls"))
	view.set_expanded(&e.s, calls_box, true)
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "a package expanded")
	view.select_node(&e.s, node_index(t, &e.g, "go:example.com/calls#Mixed"))
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "a selection")
	view.set_hops(&e.s, 2)
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "two hops")
	testing.expect(t, !lines_cache_update(&e.r, &e.s, .Flat), "and then no change")
	// A change that no refresh counted is still told by the structure version.
	e.s.structure_version += 1
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "a structure version")
	// Whichever way the cache came to hold the lines of a key, it holds the same.
	made := slice.clone(e.r.lines.segments[:], context.temp_allocator)
	testing.expect(t, lines_cache_update(&e.r, &other, .Flat), "another State")
	testing.expect(t, lines_cache_update(&e.r, &e.s, .Flat), "the first State, made again")
	testing.expect(
		t,
		slice.equal(made, e.r.lines.segments[:]),
		"the same segments when made again",
	)
}

@(test)
test_the_matrix_product_is_rlgls_with_the_modelview_first :: proc(t: ^testing.T) {
	// raylib's Matrix and rlgl's are the same 16 floats in the same order. rlgl's
	// rlMatrixMultiply(left, right) is the product right * left: the modelview is `left`, the
	// projection is `right`, and a vertex is multiplied by the product. Small integers, so that
	// the order of the additions does not matter.
	left := rl.Matrix{1, 2, 0, 3, 0, 1, 4, 0, 5, 0, 1, 2, 0, 3, 0, 1}
	right := rl.Matrix{2, 0, 1, 0, 3, 1, 0, 2, 0, 4, 1, 0, 1, 0, 2, 1}
	want := right * left
	got := matrix_multiply(transmute(Gl_Matrix)left, transmute(Gl_Matrix)right)
	testing.expect_value(t, transmute(rl.Matrix)got, want)
	// The order matters: the other product differs for these two.
	swapped := matrix_multiply(transmute(Gl_Matrix)right, transmute(Gl_Matrix)left)
	testing.expect(t, transmute(rl.Matrix)swapped != want, "the product is not commutative")
	// The identity is the identity.
	identity := transmute(Gl_Matrix)rl.Matrix(1)
	testing.expect_value(
		t,
		matrix_multiply(identity, transmute(Gl_Matrix)left),
		transmute(Gl_Matrix)left,
	)
	testing.expect_value(
		t,
		matrix_multiply(transmute(Gl_Matrix)right, identity),
		transmute(Gl_Matrix)right,
	)
}

// ---------------------------------------------------------------------------
// Placing the names through a grid, and measuring each name once. The oracle of these tests is
// place_labels as it was at 6a361db, kept below as a procedure of the test file.

// place_labels as it was at 6a361db: the clash test of each attempt looks at every rectangle that
// is placed.
@(private = "file")
place_labels_at_head :: proc(
	candidates: []Label_Candidate,
	max_count: int,
	allocator := context.allocator,
) -> []Placed_Label {
	if max_count <= 0 || len(candidates) == 0 {
		return nil
	}
	order := slice.clone(candidates, context.temp_allocator)
	slice.sort_by(order, proc(a, b: Label_Candidate) -> bool {
		switch {
		case a.forced != b.forced:
			return a.forced
		case a.tier != b.tier:
			return a.tier < b.tier
		case a.size != b.size:
			return a.size > b.size
		}
		return a.box < b.box
	})

	placed := make([dynamic]Placed_Label, 0, min(len(order), max_count), context.temp_allocator)
	for candidate in order {
		if len(placed) >= max_count {
			break
		}
		// The places that a forced label tries: where it is, then one line up, one line down, two
		// lines up, and so on to three. An ordinary label tries only where it is.
		attempts := 7 if candidate.forced else 1
		for attempt in 0 ..< attempts {
			step := f32((attempt + 1) / 2) * LABEL_LINE_HEIGHT
			shift := -step if attempt % 2 == 1 else step
			rect := candidate.rect
			rect.y0 += shift
			rect.y1 += shift
			clash := false
			for other in placed {
				if rect.x0 < other.rect.x1 &&
				   other.rect.x0 < rect.x1 &&
				   rect.y0 < other.rect.y1 &&
				   other.rect.y0 < rect.y1 {
					clash = true
					break
				}
			}
			if clash {
				continue
			}
			append(
				&placed,
				Placed_Label {
					box = candidate.box,
					x = candidate.x,
					y = candidate.y + shift,
					rect = rect,
					inside = candidate.inside,
					forced = candidate.forced,
				},
			)
			break
		}
	}
	return slice.clone(placed[:], allocator)
}

// The generator of these tests: splitmix64, made in each test from a seed of the test, so that a
// run is the same everywhere and no test draws from the generator of the process or of the runner.
@(private = "file")
Test_Rng :: struct {
	state: u64,
}

@(private = "file")
rng_u64 :: proc(rng: ^Test_Rng) -> u64 {
	rng.state += 0x9E3779B97F4A7C15
	z := rng.state
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

// A number in [0, 1).
@(private = "file")
rng_unit :: proc(rng: ^Test_Rng) -> f32 {
	return f32(rng_u64(rng) >> 40) / f32(1 << 24)
}

@(private = "file")
rng_range :: proc(rng: ^Test_Rng, low, high: f32) -> f32 {
	return low + (high - low) * rng_unit(rng)
}

// A whole number in [0, n), for n above 0.
@(private = "file")
rng_below :: proc(rng: ^Test_Rng, n: int) -> int {
	return int(rng_u64(rng) % u64(n))
}

// n candidates over an area of about `spread` pixels across, in the temporary allocator: some left
// of the screen and above it, some far from the others, some on top of the others. On a lattice
// the positions and widths are whole numbers on a coarse grid, so that rectangles lie exactly on
// one another, touch along an edge, and have edges on the lines between the cells of the grid, and
// sizes tie. A share of the candidates is forced.
@(private = "file")
random_label_candidates :: proc(
	rng: ^Test_Rng,
	n: int,
	spread: f32,
	lattice: bool,
	forced_share: f32,
) -> []Label_Candidate {
	candidates := make([]Label_Candidate, n, context.temp_allocator)
	for &c, i in candidates {
		x := rng_range(rng, -200, spread)
		y := rng_range(rng, -150, spread * 0.6)
		width := rng_range(rng, 8, 220)
		size := rng_range(rng, 0, 10000)
		if lattice {
			x = math.round(x / 8) * 8
			y = math.round(y / 6) * 6
			width = f32(rng_below(rng, 4) + 1) * 16
			size = math.round(size / 1000) * 1000
		}
		c = Label_Candidate {
			box    = i32(i),
			tier   = u8(rng_below(rng, 3)),
			size   = size,
			x      = x + 1,
			y      = y + 1,
			rect   = {x, y, x + width, y + LABEL_LINE_HEIGHT},
			inside = rng_below(rng, 2) == 0,
			forced = rng_unit(rng) < forced_share,
		}
	}
	return candidates
}

// The rectangle of an attempt of a forced label: moved up and down by whole lines.
@(private = "file")
attempt_rect :: proc(rect: Label_Rect, attempt: int) -> Label_Rect {
	step := f32((attempt + 1) / 2) * LABEL_LINE_HEIGHT
	shift := -step if attempt % 2 == 1 else step
	moved := rect
	moved.y0 += shift
	moved.y1 += shift
	return moved
}

@(private = "file")
overlaps_any :: proc(placed: []Label_Rect, rect: Label_Rect) -> bool {
	for other in placed {
		if rects_overlap(rect, other) {
			return true
		}
	}
	return false
}

// The same names in the same places, in the same order. (Not slice.equal: a rectangle with a NaN
// in it differs from itself.)
@(private = "file")
same_placed :: proc(a, b: []Placed_Label) -> bool {
	if len(a) != len(b) {
		return false
	}
	for entry, i in a {
		if entry != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_the_grid_finds_the_clashes_that_the_test_over_every_rectangle_finds :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rng := Test_Rng {
		state = 8_20261202,
	}
	counts := [?]int{1, 2, 10, 60, 200}
	spreads := [?]f32{60, 300, 1400, 6000}
	shares := [?]f32{0, 0.5}
	probes, clashes, inserted_total := 0, 0, 0
	for round in 0 ..< 80 {
		candidates := random_label_candidates(
			&rng,
			counts[round % len(counts)],
			spreads[(round / len(counts)) % len(spreads)],
			round % 2 == 1,
			shares[(round / 2) % len(shares)],
		)
		grid, ok := label_grid_make(candidates, context.temp_allocator)
		if !testing.expectf(t, ok, "round %d: no grid for %d candidates", round, len(candidates)) {
			continue
		}
		inserted := make([dynamic]Label_Rect, context.temp_allocator)
		// What place_labels asks of the grid: the attempts of each candidate, and the rectangle of
		// the first attempt that is free goes in.
		for c in candidates {
			for attempt in 0 ..< 7 {
				rect := attempt_rect(c.rect, attempt)
				want := overlaps_any(inserted[:], rect)
				got := label_grid_clash(&grid, rect)
				probes += 1
				if want {
					clashes += 1
				}
				testing.expectf(
					t,
					got == want,
					"round %d: the grid says %v and the test over every rectangle says %v for %v",
					round,
					got,
					want,
					rect,
				)
				if !want {
					append(&inserted, rect)
					label_grid_insert(&grid, rect)
					inserted_total += 1
					break
				}
			}
		}
		// Rectangles anywhere, far from the grid too: the grid has no cell outside itself, and its
		// answer for such a rectangle is still the answer of the test over every rectangle.
		for k in 0 ..< 60 {
			x, y: f32
			if k % 2 == 0 {
				x, y = rng_range(&rng, -100000, 100000), rng_range(&rng, -100000, 100000)
			} else {
				x, y = rng_range(&rng, -300, 1500), rng_range(&rng, -300, 900)
			}
			rect := Label_Rect{x, y, x + rng_range(&rng, 0, 400), y + rng_range(&rng, 0, 40)}
			probes += 1
			testing.expectf(
				t,
				label_grid_clash(&grid, rect) == overlaps_any(inserted[:], rect),
				"round %d: the grid and the test over every rectangle differ for %v",
				round,
				rect,
			)
		}
	}
	// Both answers are given in numbers: a grid that always says no (or yes) passes no more than
	// a handful of these probes.
	testing.expectf(
		t,
		clashes > 500 && inserted_total > 500 && probes > clashes + 500,
		"%d probes, %d clashes, %d rectangles in the grid",
		probes,
		clashes,
		inserted_total,
	)
}

@(test)
test_a_grid_is_made_for_the_rectangles_it_holds_and_not_for_the_others :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	made :: proc(candidates: []Label_Candidate) -> bool {
		_, ok := label_grid_make(candidates, context.temp_allocator)
		return ok
	}
	// What a window shows, and the rectangles that a forced name may be moved to.
	screen := [?]Label_Candidate {
		label(0, 1, 100, 0, 0, 30, 12),
		label(1, 1, 90, 700, 400, 60, 12, forced = true),
		label(2, 1, 80, 1270, 790, 40, 12),
		label(3, 1, 70, -150, -100, 40, 12),
	}
	testing.expect(t, made(screen[:]), "the rectangles of a window")
	// A rectangle that is a point or a line is held: it overlaps what covers it.
	flat := [?]Label_Candidate{label(0, 1, 1, 10, 10, 0, 0), label(1, 1, 1, 10, 10, 30, 0)}
	testing.expect(t, made(flat[:]), "rectangles with no area")
	// Nothing is placed for no candidate, so there is nothing to hold.
	testing.expect(t, !made(nil), "no candidates")

	// A coordinate that is not finite, in any of the four places of a rectangle.
	for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		for place in 0 ..< 4 {
			candidates := screen
			rect := &candidates[1].rect
			switch place {
			case 0:
				rect.x0 = bad
			case 1:
				rect.y0 = bad
			case 2:
				rect.x1 = bad
			case 3:
				rect.y1 = bad
			}
			testing.expectf(t, !made(candidates[:]), "a rectangle with %v in place %d", bad, place)
		}
	}

	// A rectangle that ends before it starts is in no cell, so the grid cannot say what it clashes
	// with: place_labels tests every rectangle then.
	backwards := screen
	backwards[0].rect = {30, 0, 0, 12}
	testing.expect(t, !made(backwards[:]), "a rectangle with x1 before x0")
	backwards = screen
	backwards[0].rect = {0, 12, 30, 0}
	testing.expect(t, !made(backwards[:]), "a rectangle with y1 before y0")

	// The cap: a strip of rectangles 24 pixels high has rows for its height and three lines above
	// and below it, and as many columns as it is wide in cells. At the cap it is held, a column
	// more and it is not.
	rows := int(f32(24 + 6 * LABEL_LINE_HEIGHT) / f32(LABEL_GRID_CELL)) + 1
	if !testing.expectf(
		t,
		LABEL_GRID_MAX_CELLS % rows == 0,
		"%d rows do not divide the cap",
		rows,
	) {
		return
	}
	columns := LABEL_GRID_MAX_CELLS / rows
	strip := [?]Label_Candidate{label(0, 1, 1, 0, 0, 10, 24), label(1, 1, 1, 0, 0, 10, 24)}
	strip[1].rect.x1 = f32(columns - 1) * f32(LABEL_GRID_CELL)
	testing.expectf(t, made(strip[:]), "%d columns of %d rows, the cap", columns, rows)
	strip[1].rect.x1 += f32(LABEL_GRID_CELL)
	testing.expectf(t, !made(strip[:]), "%d columns of %d rows, over the cap", columns + 1, rows)

	// Far away, as a camera inside a header band puts a name, and so far apart that the distance is
	// not a number of the float's range.
	far := screen
	far[1].rect.x1 = 3e9
	testing.expect(t, !made(far[:]), "a rectangle 3e9 pixels away")
	far = screen
	far[1].rect.y0 = -4e9
	testing.expect(t, !made(far[:]), "a rectangle -4e9 pixels away")
	wide := screen
	wide[0].rect.x0 = -3e38
	wide[1].rect.x1 = 3e38
	testing.expect(t, !made(wide[:]), "rectangles 6e38 pixels apart")
}

@(test)
test_place_labels_places_the_names_that_the_committed_code_placed :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rng := Test_Rng {
		state = 8_20261203,
	}
	// How many candidates, and how many sets of each: from none to what the window of a large
	// graph holds, scattered, crowded, and on a lattice, with no forced name, a quarter forced, and
	// every one forced.
	counts := [?]int{0, 1, 2, 3, 7, 30, 120, 400, 1000, 3000}
	rounds := [?]int{1, 3, 5, 5, 10, 20, 20, 12, 6, 3}
	spreads := [?]f32{100, 400, 1400, 6000}
	shares := [?]f32{0, 0.25, 1}
	limits := [?]int{0, 1, 7, 194, 400}
	compared, different, placed_total, dropped_total := 0, 0, 0, 0
	for n, k in counts {
		for round in 0 ..< rounds[k] {
			candidates := random_label_candidates(
				&rng,
				n,
				spreads[round % len(spreads)],
				round % 2 == 1,
				shares[(round / 2) % len(shares)],
			)
			for limit in limits {
				want := place_labels_at_head(candidates, limit)
				got := place_labels(candidates, limit)
				compared += 1
				placed_total += len(got)
				dropped_total += min(n, limit) - len(got)
				if !same_placed(got, want) {
					different += 1
					testing.expectf(
						t,
						false,
						"%d candidates over %v, lattice %v, limit %d: %d names placed, %d at 6a361db",
						n,
						spreads[round % len(spreads)],
						round % 2 == 1,
						limit,
						len(got),
						len(want),
					)
				}
				delete(want)
				delete(got)
			}
			free_all(context.temp_allocator)
		}
	}
	testing.expect_value(t, different, 0)
	// The sets place names and leave names out, so that both the free places and the clashes are
	// compared.
	testing.expectf(
		t,
		compared == 425 && placed_total > 10000 && dropped_total > 3000,
		"%d placings, %d names placed, %d left out",
		compared,
		placed_total,
		dropped_total,
	)
}

@(test)
test_place_labels_places_names_with_numbers_that_are_not_finite_as_the_committed_code_did :: proc(
	t: ^testing.T,
) {
	defer free_all(context.temp_allocator)
	rng := Test_Rng {
		state = 8_20261204,
	}
	compared := 0
	for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		for place in 0 ..< 4 {
			for round in 0 ..< 4 {
				candidates := random_label_candidates(&rng, 60, 600, round % 2 == 1, 0.25)
				rect := &candidates[rng_below(&rng, len(candidates))].rect
				switch place {
				case 0:
					rect.x0 = bad
				case 1:
					rect.y0 = bad
				case 2:
					rect.x1 = bad
				case 3:
					rect.y1 = bad
				}
				for limit in ([?]int{1, 7, 400}) {
					want := place_labels_at_head(candidates, limit)
					got := place_labels(candidates, limit)
					compared += 1
					// A rectangle with a NaN in it differs from itself: the names are compared by box
					// and by where the text goes.
					if testing.expectf(
						t,
						len(want) == len(got),
						"%v in place %d, limit %d: %d names placed, %d at 6a361db",
						bad,
						place,
						limit,
						len(got),
						len(want),
					) {
						for entry, i in want {
							testing.expectf(
								t,
								entry.box == got[i].box && entry.y == got[i].y,
								"%v in place %d, limit %d, name %d: box %d at y %v, box %d at y %v at 6a361db",
								bad,
								place,
								limit,
								i,
								got[i].box,
								got[i].y,
								entry.box,
								entry.y,
							)
						}
					}
					delete(want)
					delete(got)
				}
				free_all(context.temp_allocator)
			}
		}
	}
	testing.expect_value(t, compared, 144)
}

@(test)
test_place_labels_places_what_the_grid_cannot_hold_as_the_committed_code_did :: proc(
	t: ^testing.T,
) {
	defer free_all(context.temp_allocator)
	// A rectangle that ends before it starts overlaps what covers its two ends, though it covers
	// no cell of a grid when its ends lie in two cells: the large name is placed first, and neither
	// of the other two is placed.
	covered := [?]Label_Candidate {
		label(0, 1, 1000, 0, 0, 100, 60),
		{box = 1, tier = 1, size = 1, rect = {70, 10, 30, 50}, inside = true},
		{box = 2, tier = 1, size = 1, rect = {40, 40, 60, 20}, inside = true},
	}
	placed := place_labels(covered[:], 10)
	defer delete(placed)
	at_head := place_labels_at_head(covered[:], 10)
	defer delete(at_head)
	testing.expect(t, same_placed(placed, at_head), "backwards rectangles")
	testing.expectf(
		t,
		len(placed) == 1 && placed[0].box == 0,
		"the names placed: %v",
		placed_boxes(placed),
	)

	// The same on sets of candidates that a grid is not made for: one rectangle that is backwards,
	// one far away, one far and wide, one wider than the float's range, and one with no area, which
	// the grid does hold.
	rng := Test_Rng {
		state = 8_20261205,
	}
	for kind in 0 ..< 8 {
		for round in 0 ..< 12 {
			candidates := random_label_candidates(&rng, 80, 500, round % 2 == 1, 0.25)
			victim := &candidates[rng_below(&rng, len(candidates))]
			rect := &victim.rect
			mx, my := 0.5 * (rect.x0 + rect.x1), 0.5 * (rect.y0 + rect.y1)
			switch kind {
			case 0:
				rect.x0, rect.x1 = mx + 1, mx - 1
			case 1:
				rect.y0, rect.y1 = my + 1, my - 1
			case 2:
				rect.x0, rect.x1 = rect.x0 + 3e9, rect.x1 + 3e9
			case 3:
				rect.y0, rect.y1 = rect.y0 - 4e9, rect.y1 - 4e9
			case 4:
				rect.x0, rect.x1 = -1e7, 1e7
			case 5:
				rect.x0, rect.x1 = -3e38, 3e38
			case 6:
				rect.x1, rect.y1 = rect.x0, rect.y0
			case 7:
				rect.x0, rect.x1 = mx, mx
			}
			_, held := label_grid_make(candidates, context.temp_allocator)
			testing.expectf(
				t,
				held == (kind >= 6),
				"kind %d, round %d: a grid is made %v",
				kind,
				round,
				held,
			)
			for limit in ([?]int{7, 400}) {
				want := place_labels_at_head(candidates, limit)
				got := place_labels(candidates, limit)
				testing.expectf(
					t,
					same_placed(got, want),
					"kind %d, round %d, limit %d: %d names placed, %d at 6a361db",
					kind,
					round,
					limit,
					len(got),
					len(want),
				)
				delete(want)
				delete(got)
			}
			free_all(context.temp_allocator)
		}
	}
}

// The boxes that were measured, for a test: how many names of each length were measured, and how
// many in all. The width that a test's function returns differs from name to name, and the record is
// the test's own, found through the context's user pointer, so that tests that run in parallel
// share nothing.
@(private = "file")
Width_Counts :: struct {
	by_length: [32]int,
	total:     int,
}

@(private = "file")
counting_width :: proc(text: string) -> f32 {
	counts := (^Width_Counts)(context.user_ptr)
	counts.by_length[min(len(text), len(counts.by_length) - 1)] += 1
	counts.total += 1
	return f32(len(text)) * 6
}

@(test)
test_a_name_is_measured_once_for_each_box_and_its_width_is_kept :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	window := [2]f32{1280, 800}
	top_down := projector_make(fitted_camera(.Top_Down, window, {GRAPH_YAW, GRAPH_PITCH}), window)
	orbit := projector_make(fitted_camera(.Orbit, window, {GRAPH_YAW, GRAPH_PITCH}), window)
	// Twelve boxes whose names have one letter more than the one before: large boxes that hold
	// their names (0 to 5), small ones that hold none (6 to 9), a large one that the view hides (10),
	// and a large one far off the screen (11).
	boxes: [12]Draw_Box
	texts: [12]string
	for i in 0 ..< 12 {
		low := [3]f32{20 + f32(i % 4) * 240, 0, 20 + f32(i / 4) * 300}
		size := [3]f32{200, 0.2, 250}
		switch i {
		case 6, 7, 8, 9:
			size = {3, 0.2, 3}
		case 11:
			low.x = 6000
		}
		boxes[i] = draw_box(low, low + size, 1, i32(i))
		texts[i] = strings.repeat("n", i + 1, context.temp_allocator)
	}
	forced: [12]bool
	visible: [12]bool
	header: [12]bool
	widths: [12]f32
	for i in 0 ..< 12 {
		visible[i] = i != 10
		widths[i] = WIDTH_UNKNOWN
	}
	forced[9] = true

	kept, reference: Width_Counts
	for step in 0 ..< 7 {
		projector := &top_down
		switch step {
		case 2:
			forced[6], forced[7] = true, true // small boxes with a name above them
		case 3:
			visible[10] = true
		case 4:
			header[0], header[1] = true, true
		case 5:
			projector = &orbit
		case 6:
			forced[8], forced[11] = true, true // the second is off the screen all the same
		}
		context.user_ptr = &kept
		with_widths := collect_label_candidates(
			boxes[:],
			texts[:],
			forced[:],
			projector,
			counting_width,
			header = header[:],
			visible = visible[:],
			widths = widths[:],
			allocator = context.temp_allocator,
		)
		context.user_ptr = &reference
		without := collect_label_candidates(
			boxes[:],
			texts[:],
			forced[:],
			projector,
			counting_width,
			header = header[:],
			visible = visible[:],
			allocator = context.temp_allocator,
		)
		testing.expectf(
			t,
			slice.equal(with_widths, without),
			"step %d: the candidates with the kept widths differ from those without them",
			step,
		)
		testing.expectf(t, len(without) >= 5, "step %d: %d candidates", step, len(without))
	}

	// Every name that a call without the widths measured was measured once with them, and no
	// other was, and the width kept is the one that was returned.
	known := 0
	for i in 0 ..< 12 {
		length := i + 1
		reached := reference.by_length[length] > 0
		testing.expectf(
			t,
			kept.by_length[length] == (1 if reached else 0),
			"the name of box %d was measured %d times with the widths, and %d times in all without them",
			i,
			kept.by_length[length],
			reference.by_length[length],
		)
		if reached {
			known += 1
			testing.expect_value(t, widths[i], f32(length) * 6)
		} else {
			testing.expect_value(t, widths[i], WIDTH_UNKNOWN)
		}
	}
	testing.expectf(t, known >= 11, "%d of 12 names were measured", known)
	testing.expect_value(t, kept.total, known)
	testing.expectf(
		t,
		reference.total > 3 * kept.total,
		"%d measurements without the widths, %d with them",
		reference.total,
		kept.total,
	)

	// Widths for the first boxes only: the others are measured as they were, and the first are not.
	partial, partial_reference: Width_Counts
	context.user_ptr = &partial
	short := collect_label_candidates(
		boxes[:],
		texts[:],
		forced[:],
		&top_down,
		counting_width,
		header = header[:],
		visible = visible[:],
		widths = widths[:5],
		allocator = context.temp_allocator,
	)
	context.user_ptr = &partial_reference
	unkept := collect_label_candidates(
		boxes[:],
		texts[:],
		forced[:],
		&top_down,
		counting_width,
		header = header[:],
		visible = visible[:],
		allocator = context.temp_allocator,
	)
	testing.expect(
		t,
		slice.equal(short, unkept),
		"the candidates with widths for the first boxes only",
	)
	for length in 1 ..< len(partial.by_length) {
		want := 0 if length <= 5 else partial_reference.by_length[length]
		testing.expectf(
			t,
			partial.by_length[length] == want,
			"names of %d letters measured %d times, want %d",
			length,
			partial.by_length[length],
			want,
		)
	}
}

// What view_draw_labels placed at 6a361db: every name measured in every frame, and the clash test
// over every rectangle that is placed.
@(private = "file")
head_label_places :: proc(
	e: ^Pointer_Env,
	preset: Camera_Preset,
	camera: rl.Camera3D,
) -> []Placed_Label {
	boxes := e.r.boxes[meaning_of(preset)]
	has_selection := e.s.selection.kind != .None
	forced := make([]bool, len(boxes), context.temp_allocator)
	header := make([]bool, len(boxes), context.temp_allocator)
	for box, i in boxes {
		forced[i] = has_selection && box_role(&e.s, box) != .None
		header[i] = box_shown(e.s.shown.visible, i) && e.s.expanded[i]
	}
	projector := projector_make(camera, e.window)
	candidates := collect_label_candidates(
		boxes,
		e.r.texts,
		forced,
		&projector,
		fixed_width,
		header,
		e.s.shown.visible,
		allocator = context.temp_allocator,
	)
	return place_labels_at_head(candidates, MAX_LABELS, context.temp_allocator)
}

@(test)
test_a_renderer_measures_each_name_once_and_places_the_names_that_the_committed_code_placed :: proc(
	t: ^testing.T,
) {
	placed_total, known_total, frames := 0, 0, 0
	for rel in FIXTURE_FILES {
		e, ok := pointer_env_make(t, rel)
		if !ok {
			continue
		}
		defer pointer_env_destroy(e)
		defer free_all(context.temp_allocator)
		counts: Width_Counts
		context.user_ptr = &counts
		e.r.text_width = counting_width
		if testing.expectf(
			t,
			len(e.r.widths) == len(e.r.boxes[.Flat]),
			"%s: %d widths for %d boxes",
			rel,
			len(e.r.widths),
			len(e.r.boxes[.Flat]),
		) {
			for width in e.r.widths {
				testing.expect_value(t, width, WIDTH_UNKNOWN)
			}
		}
		// The view at the start, with a group selected, with every box expanded, and with a
		// declaration selected: the names that are forced and those in header bands change.
		for step in 0 ..< 4 {
			switch step {
			case 1:
				view.select_group(&e.s, 0)
			case 2:
				all := make([]bool, len(e.s.expanded), context.temp_allocator)
				for &flag in all {
					flag = true
				}
				view.set_expansion(&e.s, all)
			case 3:
				view.select_node(&e.s, i32(len(e.g.snap.nodes) - 1))
			}
			for preset in Camera_Preset {
				camera := pointer_camera(e, preset)
				got, _ := view_place_labels(&e.r, &e.s, preset, camera, e.window)
				want := head_label_places(e, preset, camera)
				testing.expectf(
					t,
					same_placed(got, want),
					"%s, step %d, %v: %d names placed, %d at 6a361db",
					rel,
					step,
					preset,
					len(got),
					len(want),
				)
				placed_total += len(got)
				frames += 1
				// The same frame again measures nothing, and places the same names.
				measured := counts.total
				again, _ := view_place_labels(&e.r, &e.s, preset, camera, e.window)
				testing.expect_value(t, counts.total, measured)
				testing.expect(t, same_placed(again, got), "the same frame places other names")
			}
		}
		known := 0
		for width in e.r.widths {
			if width != WIDTH_UNKNOWN {
				known += 1
			}
		}
		testing.expectf(
			t,
			counts.total == known,
			"%s: %d measurements for %d widths that are known",
			rel,
			counts.total,
			known,
		)
		known_total += known
	}
	testing.expectf(
		t,
		frames > 0 && placed_total > 0 && known_total > 0,
		"%d frames, %d names placed, %d widths known",
		frames,
		placed_total,
		known_total,
	)
}
