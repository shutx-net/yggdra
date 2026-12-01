package renderer

import "../view"
import "core:math"
import "core:math/linalg"
import rl "vendor:raylib"

// Two boxes at distances that differ by less than this share of the distance are at the same
// distance, because the layout stacks boxes with faces that lie on one plane.
PICK_TIE :: 1e-4

// The camera as the screen sees it, for the labels and for turning a pixel into a ray. It is made
// from the fields of an rl.Camera3D and the window's size, with its own vector math, so it needs
// no window.
Projector :: struct {
	eye, right, up, forward: [3]f32,
	ortho:                   bool,
	half_height:             f32, // Ortho: half the visible height in units. Else tan(fovy / 2)
	aspect:                  f32,
	size:                    [2]f32, // Window size in pixels
}

projector_make :: proc(camera: rl.Camera3D, size: [2]f32) -> Projector {
	p: Projector
	p.eye = camera.position
	p.forward = linalg.normalize0(camera.target - camera.position)
	p.right = linalg.normalize0(linalg.cross(p.forward, camera.up))
	p.up = linalg.cross(p.right, p.forward)
	p.ortho = camera.projection == .ORTHOGRAPHIC
	if p.ortho {
		p.half_height = 0.5 * camera.fovy
	} else {
		p.half_height = math.tan(0.5 * camera.fovy * math.RAD_PER_DEG)
	}
	p.aspect = size.x / max(size.y, 1)
	p.size = size
	return p
}

// The pixel of a point, its depth along the view direction, and whether it lies in front of the
// camera.
project :: proc(p: ^Projector, point: [3]f32) -> (screen: [2]f32, depth: f32, ok: bool) {
	offset := point - p.eye
	depth = linalg.dot(offset, p.forward)
	x, y := linalg.dot(offset, p.right), linalg.dot(offset, p.up)
	if p.ortho {
		x /= p.half_height * p.aspect
		y /= p.half_height
	} else {
		if depth <= 0.001 {
			return {}, depth, false
		}
		x /= depth * p.half_height * p.aspect
		y /= depth * p.half_height
	}
	return {(x + 1) * 0.5 * p.size.x, (1 - y) * 0.5 * p.size.y}, depth, true
}

// The ray through a pixel: where it starts and its direction (a unit vector).
screen_ray :: proc(p: ^Projector, pixel: [2]f32) -> (origin, direction: [3]f32) {
	if p.size.x <= 0 || p.size.y <= 0 {
		return p.eye, p.forward
	}
	x := pixel.x / p.size.x * 2 - 1
	y := 1 - pixel.y / p.size.y * 2
	if p.ortho {
		origin = p.eye + p.right * (x * p.half_height * p.aspect) + p.up * (y * p.half_height)
		return origin, p.forward
	}
	direction = linalg.normalize0(
		p.forward + p.right * (x * p.half_height * p.aspect) + p.up * (y * p.half_height),
	)
	return p.eye, direction
}

// The distance along the ray at which it enters the box (the slab method), if it does. A ray that
// starts inside the box enters it at distance 0.
ray_box :: proc(origin, direction, low, high: [3]f32) -> (distance: f32, hit: bool) {
	t_near, t_far := f32(-math.F32_MAX), f32(math.F32_MAX)
	for axis in 0 ..< 3 {
		if abs(direction[axis]) < 1e-9 {
			if origin[axis] < low[axis] || origin[axis] > high[axis] {
				return 0, false
			}
			continue
		}
		inverse := 1 / direction[axis]
		t0 := (low[axis] - origin[axis]) * inverse
		t1 := (high[axis] - origin[axis]) * inverse
		if t0 > t1 {
			t0, t1 = t1, t0
		}
		t_near = max(t_near, t0)
		t_far = min(t_far, t1)
		if t_near > t_far {
			return 0, false
		}
	}
	if t_far < 0 {
		return 0, false
	}
	return max(t_near, 0), true
}

// The nearest box that the ray hits, or -1. At equal distance the deeper box wins, and at equal
// depth the first. Only the boxes that `visible` shows (one flag for each box, nil for all) are
// candidates: a box that the view hides is not there to hit, and the box that stands for it is.
pick_box :: proc(boxes: []Draw_Box, origin, direction: [3]f32, visible: []bool = nil) -> i32 {
	best := i32(-1)
	best_distance := f32(math.F32_MAX)
	best_depth := i32(-1)
	for box, i in boxes {
		if !box_shown(visible, i) {
			continue
		}
		distance, hit := ray_box(origin, direction, box.min, box.max)
		if !hit {
			continue
		}
		tolerance := PICK_TIE * max(best_distance, 1) if best >= 0 else 0
		if distance < best_distance - tolerance ||
		   (abs(distance - best_distance) <= tolerance && box.depth > best_depth) {
			best = i32(i)
			best_distance = distance
			best_depth = box.depth
		}
	}
	return best
}

// Hovering and clicking in the view. `input` is what the camera got, so a press over a panel
// (which Dear ImGui took) is not in it. Call it once per frame with the camera that the frame
// draws. The pointer counts only inside view_rect. A click selects the box under the pointer, and
// the second click of a double-click on a box that holds something expands it, or collapses it when
// it is expanded. The frames' delta times measure the time between the two clicks.
view_pointer :: proc(
	r: ^Renderer,
	s: ^view.State,
	pointer: ^view.Pointer,
	input: Input_Frame,
	preset: Camera_Preset,
	camera: rl.Camera3D,
	window: [2]f32,
	view_rect: Rect,
) {
	r.hovered = -1
	pixel := input.mouse_pos
	inside :=
		pixel.x >= view_rect.min.x &&
		pixel.x < view_rect.max.x &&
		pixel.y >= view_rect.min.y &&
		pixel.y < view_rect.max.y
	boxes := r.boxes[meaning_of(preset)]
	projector := projector_make(camera, window)
	pick_at :: proc(
		boxes: []Draw_Box,
		visible: []bool,
		projector: ^Projector,
		pixel: [2]f32,
	) -> i32 {
		origin, direction := screen_ray(projector, pixel)
		return pick_box(boxes, origin, direction, visible)
	}

	// A press that begins outside the view (on a panel) is not the start of a click.
	clicked := view.pointer_update(
		pointer,
		.Left in input.buttons_pressed && inside,
		.Left in input.buttons_released,
		pixel,
	)
	// Every frame goes to the double-click, so that the time between two clicks is the frames'.
	double := view.double_click_update(pointer, clicked && inside, pixel, input.delta_time)
	if clicked && inside {
		if picked := pick_at(boxes, s.shown.visible, &projector, pixel); picked >= 0 {
			box := boxes[picked]
			if box.is_group {
				view.select_group(s, box.index)
			} else {
				view.select_node(s, box.index)
			}
			// The second click of a double-click shows or hides what the box holds. The boxes are
			// the graph's, so the box that was picked is the box to toggle, and one that holds
			// nothing is left as it is.
			if double {
				view.toggle_expanded(s, picked)
			}
		} else {
			view.clear_selection(s)
		}
	}
	// A button held is a drag of the camera: nothing is hovered.
	if inside && input.buttons_down == {} {
		r.hovered = pick_at(boxes, s.shown.visible, &projector, pixel)
	}
}
