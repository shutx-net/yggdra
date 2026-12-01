package ui

import imgui "../../third_party/odin-imgui"
import "../graph"
import "../view"

// The search of the left panel: the text input, and below it the list of results.

// How many rows of the results the list shows at once; it scrolls for the others.
SEARCH_LIST_ROWS :: 7

// Draws the input and the results of the text in it. Escape and Enter are Dear ImGui's: Escape
// ends the editing and gives back the text that the input had when the editing began, and Enter
// ends the editing and keeps the text. Neither reaches the program, which Escape would close
// otherwise (the window has no exit key). A click on a result selects it and asks for the camera.
@(private)
draw_search :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State) {
	imgui.SetNextItemWidth(-1)
	imgui.InputTextWithHint(
		"##search",
		"search name or ID",
		cstring(raw_data(u.search_buffer[:])),
		len(u.search_buffer),
	)
	u.search_input = item_rect()
	u.search_active = imgui.IsItemActive()
	view.search_update(&u.search, search_text(u))

	clear(&u.results)
	results := u.search.results
	switch {
	case len(results) > 0:
		height := f32(SEARCH_LIST_ROWS) * imgui.GetFrameHeightWithSpacing() + 8
		if imgui.BeginChild("results", {0, height}, {.Borders}) {
			clip := window_clip()
			clipper: imgui.ListClipper
			imgui.ListClipper_Begin(&clipper, i32(len(results)))
			for imgui.ListClipper_Step(&clipper) {
				for i in clipper.DisplayStart ..< clipper.DisplayEnd {
					node := results[i]
					flags := imgui.TreeNodeFlags{.Leaf}
					if node_selected(s, node) {
						flags += {.Selected}
					}
					hit := node_row(
						{1, node},
						view.search_row_text(g, node),
						flags,
						node_text_color(g.snap.nodes[node]),
					)
					record_row(&u.results, clip, i, hit)
					if hit.hovered {
						tooltip(g.snap.nodes[node].id)
					}
					if hit.clicked {
						select_target(u, s, {.Node, node})
					}
				}
			}
		}
		imgui.EndChild()
	case search_text(u) != "":
		imgui.TextDisabledUnformatted("no match")
	}
}
