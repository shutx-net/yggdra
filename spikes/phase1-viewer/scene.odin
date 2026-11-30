package main

import "core:fmt"
import "core:math/linalg"
import rl "vendor:raylib"

// The demo scene: a ground grid and a 6 x 6 grid of boxes named r<row>c<column>, row and column
// counted from 1. Row 1 is the top row of the 2d view. Nothing in it is random.
SCENE_ROWS :: 6
SCENE_COLUMNS :: 6
BOX_FOOTPRINT :: 3.0 // Side of a box on the ground
BOX_PITCH :: 4.0 // Distance between the centers of neighbouring boxes
LABEL_FONT_SIZE :: 20 // The default font is 10 pixels high, so multiples of 10 stay sharp

BACKGROUND_COLOR :: rl.Color{22, 24, 30, 255}
WIRE_COLOR :: rl.Color{15, 15, 20, 255}
LINK_COLOR :: rl.Color{255, 214, 10, 255}
HIGHLIGHT_COLOR :: rl.WHITE
HIGHLIGHT_MARGIN :: f32(0.12) // How far the outline of a highlighted box lies outside it

Box :: struct {
	name:  string,
	min:   [3]f32,
	max:   [3]f32,
	color: rl.Color,
}

Scene :: struct {
	boxes:      []Box,
	bounds_min: [3]f32, // The smallest axis-aligned box that holds every box, for camera_fit
	bounds_max: [3]f32,
}

scene_make :: proc(allocator := context.allocator) -> Scene {
	scene: Scene
	scene.boxes = make([]Box, SCENE_ROWS * SCENE_COLUMNS, allocator)
	for row in 1 ..= SCENE_ROWS {
		for column in 1 ..= SCENE_COLUMNS {
			// The heights run from 1 to 5.8 and the hues from 0 to 360, both derived from row and column.
			height := 1 + f32((row * 5 + column * 3) % 7) * 0.8
			hue := f32((row * SCENE_COLUMNS + column) * 37 % 360)
			center_x := (f32(column) - 0.5 * (SCENE_COLUMNS + 1)) * BOX_PITCH
			center_z := (f32(row) - 0.5 * (SCENE_ROWS + 1)) * BOX_PITCH
			half := f32(0.5 * BOX_FOOTPRINT)
			box := Box {
				name  = fmt.aprintf("r%dc%d", row, column, allocator = allocator),
				min   = {center_x - half, 0, center_z - half},
				max   = {center_x + half, height, center_z + half},
				color = rl.ColorFromHSV(hue, 0.55, 0.9),
			}
			scene.boxes[(row - 1) * SCENE_COLUMNS + (column - 1)] = box
		}
	}
	scene.bounds_min, scene.bounds_max = scene.boxes[0].min, scene.boxes[0].max
	for box in scene.boxes {
		scene.bounds_min = linalg.min(scene.bounds_min, box.min)
		scene.bounds_max = linalg.max(scene.bounds_max, box.max)
	}
	return scene
}

scene_destroy :: proc(scene: ^Scene, allocator := context.allocator) {
	for box in scene.boxes {
		delete(box.name, allocator)
	}
	delete(scene.boxes, allocator)
	scene^ = {}
}

box_center :: proc(box: Box) -> [3]f32 {
	return (box.min + box.max) * 0.5
}

// The point on a box's top face that lines and labels attach to.
box_top :: proc(box: Box, lift: f32) -> [3]f32 {
	center := box_center(box)
	return {center.x, box.max.y + lift, center.z}
}

// Draw the 3D part. Call it between BeginMode3D and EndMode3D. The box with the index highlight,
// if any, is drawn brighter and with a white outline a little outside it.
scene_draw :: proc(scene: Scene, highlight := -1) {
	rl.DrawGrid(24, 1)
	for box, index in scene.boxes {
		size := box.max - box.min
		if index == highlight {
			rl.DrawCubeV(box_center(box), size, rl.ColorBrightness(box.color, 0.5))
			rl.DrawCubeWiresV(box_center(box), size + HIGHLIGHT_MARGIN, HIGHLIGHT_COLOR)
		} else {
			rl.DrawCubeV(box_center(box), size, box.color)
		}
		rl.DrawCubeWiresV(box_center(box), size, WIRE_COLOR)
	}
	// Lines between neighbouring box tops, slightly above the tops so that they do not z-fight.
	for row in 0 ..< SCENE_ROWS {
		for column in 0 ..< SCENE_COLUMNS {
			from := box_top(scene.boxes[row * SCENE_COLUMNS + column], 0.02)
			if column + 1 < SCENE_COLUMNS {
				rl.DrawLine3D(
					from,
					box_top(scene.boxes[row * SCENE_COLUMNS + column + 1], 0.02),
					LINK_COLOR,
				)
			}
			if row + 1 < SCENE_ROWS {
				rl.DrawLine3D(
					from,
					box_top(scene.boxes[(row + 1) * SCENE_COLUMNS + column], 0.02),
					LINK_COLOR,
				)
			}
		}
	}
}

// Draw the box names at the projected positions of their tops. Call it after EndMode3D, with
// the camera that was used for the 3D part. Boxes behind the camera get no label.
scene_draw_labels :: proc(scene: Scene, camera: rl.Camera3D) {
	view_direction := camera.target - camera.position
	for box in scene.boxes {
		anchor := box_top(box, 0.15)
		if linalg.dot(anchor - camera.position, view_direction) <= 0 {
			continue
		}
		screen := rl.GetWorldToScreen(anchor, camera)
		text := fmt.ctprintf("%s", box.name)
		x := i32(screen.x) - rl.MeasureText(text, LABEL_FONT_SIZE) / 2
		y := i32(screen.y) - LABEL_FONT_SIZE
		rl.DrawText(text, x + 1, y + 1, LABEL_FONT_SIZE, rl.BLACK)
		rl.DrawText(text, x, y, LABEL_FONT_SIZE, rl.RAYWHITE)
	}
}
