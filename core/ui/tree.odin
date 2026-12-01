package ui

import imgui "../../third_party/odin-imgui"
import "../graph"
import "../view"

// The project tree of the left panel: the directories, the packages in them, the declarations of
// a package, and the methods of a type. core/view holds the rows, and a row is open when its box
// is expanded in the view, so the tree is the view's expansion: this draws the rows that are
// visible, reports clicks, and passes an arrow's click on to core/view, which expands or collapses
// the box.

// How far a row is moved in for each level of depth.
TREE_INDENT :: 12

// Draws the tree in the rest of the panel. The rows are brought up to date with the view's
// expansion first, which anything else (a double-click on a box) may have changed. A selection
// that was made somewhere else, in the view or in the search, opens the tree to its row, and so
// gives it a box, and scrolls to it. A click on a row selects it and asks for the camera; a click
// on its arrow opens or closes it, which expands or collapses its box.
@(private)
draw_tree :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State) {
	scroll_row := view.tree_follow(&u.tree, s.selection)
	if u.scroll_request {
		scroll_row, u.scroll_request = u.scroll_row, false
	}
	clear(&u.tree_rows)
	// The row whose arrow was clicked: the rows change when it is applied, so it waits for the
	// end of the list.
	toggle := -1
	if imgui.BeginChild("tree", {0, 0}, {}) {
		clip := window_clip()
		clipper: imgui.ListClipper
		imgui.ListClipper_Begin(&clipper, i32(len(u.tree.rows)))
		if scroll_row >= 0 {
			imgui.ListClipper_IncludeItemByIndex(&clipper, scroll_row)
		}
		for imgui.ListClipper_Step(&clipper) {
			for i in clipper.DisplayStart ..< clipper.DisplayEnd {
				if i == scroll_row {
					imgui.SetScrollHereY(0.3)
				}
				row := u.tree.rows[i]
				indent := f32(row.depth) * TREE_INDENT
				imgui.Indent(indent)
				flags := imgui.TreeNodeFlags{.OpenOnArrow}
				if !row.has_children {
					flags += {.Leaf}
				}
				color := group_text_color()
				selected := false
				id: string
				switch row.kind {
				case .Group:
					selected = s.selection == view.Selection{.Group, row.index}
					path := g.groups[row.index].path
					id = path if path != "" else "(the external packages)"
				case .Node:
					selected = node_selected(s, row.index)
					color = node_text_color(g.snap.nodes[row.index])
					id = g.snap.nodes[row.index].id
				}
				if selected {
					flags += {.Selected}
				}
				hit := node_row(
					{i32(row.kind), row.index},
					view.row_text(g, row),
					flags,
					color,
					view.tree_is_open(&u.tree, int(i)),
				)
				imgui.Unindent(indent)
				record_row(&u.tree_rows, clip, i, hit)
				if hit.hovered {
					tooltip(id)
				}
				switch {
				case hit.toggled:
					toggle = int(i)
				case hit.clicked:
					target := view.Selection{.Group if row.kind == .Group else .Node, row.index}
					select_target(u, s, target)
					// The row is on the screen already: the tree must not scroll to it.
					u.tree.seen = target
				}
			}
		}
	}
	imgui.EndChild()
	if toggle >= 0 {
		view.tree_toggle(&u.tree, toggle)
	}
}
