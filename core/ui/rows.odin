package ui

import imgui "../../third_party/odin-imgui"
import "../renderer"
import "../snapshot"
import "../view"
import "core:strings"
import rl "vendor:raylib"

// The rows of the lists: the project tree, the search results, the details, and the diagnostics.
// They are all drawn the same way, as a node of a tree, so that every row has the same height,
// which is what a ListClipper needs, and so that a name, an ID, or a path that comes from a
// snapshot is only ever the text of a row: it is never the label of a widget, where a `##` or a
// `###` in it would hide the rest of it or make two rows one. That it is never a format string is
// a rule of docs/core.md#packages, which tools/corecheck checks.

// What a row reports back to the code that drew it.
@(private)
Row_Hit :: struct {
	rect:    renderer.Rect,
	arrow:   [2]f32, // the middle of the arrow of a row that opens, else zero
	clicked: bool, // the label was clicked
	toggled: bool, // the arrow was clicked
	hovered: bool,
}

// Draws one row: a node of a tree whose text is `text` as it is. `key` tells the row from the
// others of its list: it is pushed on Dear ImGui's ID stack, and the widget's own label is the
// same for every row. A row without children is a leaf. A row that does nothing does not light up
// under the pointer. Call it between Indent and Unindent for a row that is indented.
@(private)
node_row :: proc(
	key: [2]i32,
	text: string,
	flags: imgui.TreeNodeFlags,
	color: rl.Color,
	open := false,
	interactive := true,
) -> (
	hit: Row_Hit,
) {
	imgui.PushIDInt(key[0])
	imgui.PushIDInt(key[1])
	imgui.PushStyleColorImVec4(.Text, to_vec4(color))
	if !interactive {
		imgui.PushStyleColorImVec4(.HeaderHovered, {0, 0, 0, 0})
		imgui.PushStyleColorImVec4(.HeaderActive, {0, 0, 0, 0})
	}
	if .Leaf not_in flags {
		imgui.SetNextItemOpen(open, .Always)
	}
	imgui.TreeNodeExStrUnformatted(
		"row",
		flags + {.SpanAvailWidth, .NoTreePushOnOpen},
		strings.clone_to_cstring(text, context.temp_allocator),
	)
	hit.rect = item_rect()
	hit.hovered = imgui.IsItemHovered()
	if interactive {
		hit.toggled = imgui.IsItemToggledOpen()
		hit.clicked = !hit.toggled && imgui.IsItemClicked()
	}
	if .Leaf not_in flags {
		// The hit area of the arrow is the first two paddings and a font size of the row.
		hit.arrow = {
			hit.rect.min.x + imgui.GetTreeNodeToLabelSpacing() * 0.5,
			(hit.rect.min.y + hit.rect.max.y) * 0.5,
		}
	}
	if !interactive {
		imgui.PopStyleColor(2)
	}
	imgui.PopStyleColor()
	imgui.PopID()
	imgui.PopID()
	return
}

// The visible area of the window or child window that is being drawn.
@(private)
window_clip :: proc() -> renderer.Rect {
	position := imgui.GetWindowPos()
	return {position, position + imgui.GetWindowSize()}
}

// The part of a row that lies inside `clip`, and whether the row counts as visible. A list is
// clipped to the rows that are visible, but its clipper also draws a row or two beyond the edge,
// and a click there would land on whatever lies outside the list. So a row of which less than half
// is inside has no visible part.
@(private)
visible_part :: proc(rect, clip: renderer.Rect) -> (visible: renderer.Rect, ok: bool) {
	visible = renderer.Rect {
		{max(rect.min.x, clip.min.x), max(rect.min.y, clip.min.y)},
		{min(rect.max.x, clip.max.x), min(rect.max.y, clip.max.y)},
	}
	height := rect.max.y - rect.min.y
	return visible, visible.max.x > visible.min.x && visible.max.y - visible.min.y >= height * 0.5
}

// Records where a row of a list was drawn, for the scripted runs: the visible part of the row.
// Returns whether the row is visible.
@(private)
record_row :: proc(rows: ^[dynamic]Row_Rect, clip: renderer.Rect, row: i32, hit: Row_Hit) -> bool {
	visible, ok := visible_part(hit.rect, clip)
	if !ok {
		return false
	}
	entry := Row_Rect {
		row  = row,
		rect = visible,
	}
	if hit.arrow != {} {
		entry.arrow = {hit.arrow.x, (visible.min.y + visible.max.y) * 0.5}
	}
	append(rows, entry)
	return true
}

// A tooltip with the text of a snapshot, as it is.
@(private)
tooltip :: proc(text: string) {
	imgui.SetTooltipUnformatted(strings.clone_to_cstring(text, context.temp_allocator))
}

// The color that a row of a node is written in: the color of the node's box, lightened to read on
// the panel.
@(private)
node_text_color :: proc(node: snapshot.Node) -> rl.Color {
	class: renderer.Box_Class
	switch node.kind {
	case .Package:
		class = .External if node.external else .Package
	case .Type:
		class = .External_Declaration if node.external else .Type
	case .Interface:
		class = .External_Declaration if node.external else .Interface
	case .Function:
		class = .External_Declaration if node.external else .Function
	case .Method:
		class = .External_Declaration if node.external else .Method
	}
	return renderer.mix(renderer.BASE_COLORS[class], rl.WHITE, 0.45)
}

@(private)
group_text_color :: proc() -> rl.Color {
	return renderer.mix(renderer.BASE_COLORS[.Group], rl.WHITE, 0.45)
}

// Whether the selection is this node.
@(private)
node_selected :: proc(s: ^view.State, node: i32) -> bool {
	return s.selection == view.Selection{.Node, node}
}

// What a click on a row selects, and what it asks the program to do: frame the camera on it. What
// it selects is revealed first, so that the frame of this frame is the one of its own box.
@(private)
select_target :: proc(u: ^Ui, s: ^view.State, target: view.Selection) {
	if target.kind == .None {
		return
	}
	view.select_revealed(s, target)
	u.frame_request = true
}
