package main

import imgui "../../third_party/odin-imgui"
import "core:fmt"
import "core:strings"

// The panel: one Dear ImGui window fixed to the left edge of the window, over the full window
// height. It holds a text input that filters a tree of the demo scene, a 2d/3d switch, and the
// frame time. The docking feature of Dear ImGui is not used.

PANEL_WIDTH :: 260
FILTER_CAPACITY :: 64 // Bytes of the filter, with its terminating zero
BOX_COUNT :: SCENE_ROWS * SCENE_COLUMNS

// A rectangle in window coordinates (pixels from the top left corner).
Rect :: struct {
	min: [2]f32,
	max: [2]f32,
}

rect_center :: proc(rect: Rect) -> [2]f32 {
	return (rect.min + rect.max) * 0.5
}

// What the panel remembers, and what the script reads: the state of the widgets, and the screen
// rectangles that the panel recorded in the last frame for the items a script clicks.
Ui_State :: struct {
	filter:        [FILTER_CAPACITY]u8, // Zero-terminated
	filter_active: bool, // The text input has the keyboard
	filter_rect:   Rect,
	selected:      int, // Index of the selected box, or -1
	root_open:     bool,
	root_rect:     Rect,
	row_open:      [SCENE_ROWS]bool, // Set whenever the row is on screen
	row_shown:     [SCENE_ROWS]bool, // Drawn in the last frame
	row_rect:      [SCENE_ROWS]Rect,
	leaf_shown:    [BOX_COUNT]bool, // Drawn in the last frame
	leaf_rect:     [BOX_COUNT]Rect,
	panel_rect:    Rect,
	show_demo:     bool, // Also show Dear ImGui's demo window
}

ui_make :: proc(show_demo: bool) -> Ui_State {
	return {selected = -1, show_demo = show_demo}
}

// The text of the filter.
ui_filter :: proc(ui: ^Ui_State) -> string {
	return string(cstring(raw_data(ui.filter[:])))
}

item_rect :: proc() -> Rect {
	return {imgui.GetItemRectMin(), imgui.GetItemRectMax()}
}

// Whether name contains filter, ignoring case. An empty filter matches everything.
name_matches :: proc(name, filter: string) -> bool {
	if filter == "" {
		return true
	}
	lower_name := strings.to_lower(name, context.temp_allocator)
	lower_filter := strings.to_lower(filter, context.temp_allocator)
	return strings.contains(lower_name, lower_filter)
}

// Build the panel for this frame. Call it between imgui.NewFrame and imgui.Render. Clicking a
// leaf selects its box, and the 2d/3d switch changes the camera's preset.
ui_draw :: proc(ui: ^Ui_State, camera: ^Camera_State, scene: Scene, delta_time: f32) {
	io := imgui.GetIO()
	ui.row_shown = {}
	ui.leaf_shown = {}

	imgui.SetNextWindowPos({0, 0})
	imgui.SetNextWindowSize({PANEL_WIDTH, io.DisplaySize.y})
	window_flags := imgui.WindowFlags{.NoMove, .NoResize, .NoCollapse, .NoSavedSettings}
	if imgui.Begin("yggdra spike", nil, window_flags) {
		imgui.SetNextItemWidth(-1)
		imgui.InputTextWithHint(
			"##filter",
			"filter by name",
			cstring(raw_data(ui.filter[:])),
			len(ui.filter),
		)
		ui.filter_rect = item_rect()
		ui.filter_active = imgui.IsItemActive()

		if imgui.RadioButton("2d", camera.preset == .Top_Down) {
			camera.preset = .Top_Down
		}
		imgui.SameLine()
		if imgui.RadioButton("3d", camera.preset == .Orbit) {
			camera.preset = .Orbit
		}
		imgui.SameLine()
		imgui.TextUnformatted(fmt.ctprintf("frame %.1f ms", delta_time * 1000))
		imgui.Separator()

		ui_draw_tree(ui, scene)
	}
	pos, size := imgui.GetWindowPos(), imgui.GetWindowSize()
	ui.panel_rect = {pos, pos + size}
	imgui.End()

	if ui.show_demo {
		imgui.ShowDemoWindow(&ui.show_demo)
	}
}

// The tree: a root, one node per row r1 to r6, one leaf per box. A non-empty filter keeps the
// leaves whose name contains it (or all leaves of a row whose name does) and the rows that still
// have a leaf, and opens those rows.
ui_draw_tree :: proc(ui: ^Ui_State, scene: Scene) {
	filter := ui_filter(ui)

	imgui.SetNextItemOpen(true, .Once)
	ui.root_open = imgui.TreeNodeEx("scene")
	ui.root_rect = item_rect()
	if !ui.root_open {
		return
	}
	defer imgui.TreePop()

	for row in 0 ..< SCENE_ROWS {
		row_name := fmt.tprintf("r%d", row + 1)
		row_matches := name_matches(row_name, filter)
		leaf_wanted: [SCENE_COLUMNS]bool
		any_leaf := false
		for column in 0 ..< SCENE_COLUMNS {
			box := scene.boxes[row * SCENE_COLUMNS + column]
			leaf_wanted[column] = row_matches || name_matches(box.name, filter)
			any_leaf ||= leaf_wanted[column]
		}
		if !any_leaf {
			continue
		}

		if filter != "" {
			imgui.SetNextItemOpen(true, .Always)
		}
		row_open := imgui.TreeNodeEx(fmt.ctprintf("%s", row_name))
		ui.row_shown[row] = true
		ui.row_open[row] = row_open
		ui.row_rect[row] = item_rect()
		if !row_open {
			continue
		}
		for column in 0 ..< SCENE_COLUMNS {
			if !leaf_wanted[column] {
				continue
			}
			index := row * SCENE_COLUMNS + column
			leaf_flags := imgui.TreeNodeFlags{.Leaf, .NoTreePushOnOpen, .SpanAvailWidth}
			if ui.selected == index {
				leaf_flags += {.Selected}
			}
			imgui.TreeNodeEx(fmt.ctprintf("%s", scene.boxes[index].name), leaf_flags)
			ui.leaf_shown[index] = true
			ui.leaf_rect[index] = item_rect()
			if imgui.IsItemClicked() {
				ui.selected = index
			}
		}
		imgui.TreePop()
	}
}
