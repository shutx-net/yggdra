package ui

import imgui "../../third_party/odin-imgui"
import "../graph"
import "../renderer"
import "../view"
import "core:fmt"
import "core:strings"
import rl "vendor:raylib"

// The right panel: the Selection tab with the details of what is selected, and the Snapshot tab
// with what the analysis was and what it found. core/view holds the rows; this draws the ones that
// are visible, in colors, and reports clicks.

@(private)
COLOR_LINK :: rl.Color{130, 190, 255, 255}
@(private)
COLOR_DIM :: rl.Color{175, 175, 175, 255}
@(private)
COLOR_UNRESOLVED :: rl.Color{255, 170, 60, 255}
// An entry for a call of a method of an interface, whose code the analysis cannot name.
@(private)
COLOR_INTERFACE :: rl.Color{190, 150, 255, 255}
@(private)
COLOR_ERROR :: rl.Color{255, 120, 100, 255}
@(private)
COLOR_WARNING :: rl.Color{235, 205, 110, 255}
@(private)
COLOR_COMPLETE :: rl.Color{110, 220, 130, 255}

// The two tabs. A tab's rectangle is recorded right after it is submitted, whether or not it is the
// one shown.
@(private)
draw_right_panel :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State, rect: renderer.Rect) {
	place_window(rect)
	if imgui.Begin("Details", nil, PANEL_FLAGS) {
		u.diagnostic_rows = 0
		u.status_drawn = false
		clear(&u.fact_rows)
		clear(&u.detail_rows)
		if imgui.BeginTabBar("tabs") {
			selection_shown := imgui.BeginTabItem("Selection")
			u.tab_selection = item_rect()
			if selection_shown {
				u.tab = .Selection
				draw_selection_tab(u, g, s)
				imgui.EndTabItem()
			}
			snapshot_shown := imgui.BeginTabItem("Snapshot")
			u.tab_snapshot = item_rect()
			if snapshot_shown {
				u.tab = .Snapshot
				draw_snapshot_tab(u, g)
				imgui.EndTabItem()
			}
			imgui.EndTabBar()
		}
	}
	u.right = {imgui.GetWindowPos(), imgui.GetWindowPos() + imgui.GetWindowSize()}
	imgui.End()
}

// A line of text that can be longer than the panel: it wraps.
@(private)
wrapped :: proc(text: string) {
	imgui.TextWrappedUnformatted(strings.clone_to_cstring(text, context.temp_allocator))
}

@(private)
draw_selection_tab :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State) {
	d := &u.details
	view.details_follow(d, s)
	if s.selection.kind == .None {
		imgui.TextDisabledUnformatted("nothing selected")
		imgui.TextWrappedUnformatted(
			"Click a package or a directory in the view, the tree, or the search to select it.",
		)
		return
	}
	// The facts, then the lists, in one panel that scrolls: only the rows that are visible are drawn.
	if imgui.BeginChild("details", {0, 0}, {}) {
		clip := window_clip()
		linking := 0
		for fact, i in d.facts {
			if fact.target.kind == .None {
				wrapped(fact.text)
				continue
			}
			hit := node_row({3, i32(i)}, fact.text, {.Leaf}, COLOR_LINK)
			record_row(&u.fact_rows, clip, i32(linking), hit)
			linking += 1
			if hit.clicked {
				select_target(u, s, fact.target)
			}
		}
		imgui.Separator()

		toggle := -1
		clipper: imgui.ListClipper
		imgui.ListClipper_Begin(&clipper, i32(len(d.rows)))
		for imgui.ListClipper_Step(&clipper) {
			for i in clipper.DisplayStart ..< clipper.DisplayEnd {
				hit := draw_detail_row(u, g, s, int(i))
				record_row(&u.detail_rows, clip, i, hit)
				if hit.toggled {
					toggle = int(i)
				}
			}
		}
		// Opening an entry changes the rows, so it waits for the end of the list.
		if toggle >= 0 {
			view.details_toggle(d, toggle)
		}
	}
	imgui.EndChild()
}

// One row of the details. A title is coloured by the side of its edges, an entry opens to its sites
// on its arrow and selects its other end on its label, a site is the text of a location, and a
// member selects what it names.
@(private)
draw_detail_row :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State, i: int) -> (hit: Row_Hit) {
	d := &u.details
	row := d.rows[i]
	text := view.detail_row_text(d, i)
	switch row.kind {
	case .Title:
		color := rl.WHITE
		// The relationships inside a box have no direction, and a title of theirs stays white.
		if row.section >= 0 && d.sections[row.section].form != .Aggregated_Inside {
			color =
				renderer.COLOR_OUT if d.sections[row.section].direction == .Out else renderer.COLOR_IN
		}
		hit = node_row({4, i32(i)}, text, {.Leaf}, color, interactive = false)
	case .Entry:
		entry := d.sections[row.section].entries[row.entry]
		color := rl.WHITE
		switch {
		case entry.class == .Unresolved || entry.certainty == .Unresolved:
			color = COLOR_UNRESOLVED
		case entry.class == .Interface:
			color = COLOR_INTERFACE
		}
		hit = node_row({5, i32(i)}, text, {.OpenOnArrow}, color, entry.open)
		if hit.hovered && entry.other >= 0 {
			tooltip(g.snap.nodes[entry.other].id)
		}
		if hit.clicked {
			select_target(u, s, row.target)
		}
	case .Site:
		imgui.Indent(TREE_INDENT * 2)
		hit = node_row({6, i32(i)}, text, {.Leaf}, COLOR_DIM, interactive = false)
		imgui.Unindent(TREE_INDENT * 2)
	case .Member:
		color := group_text_color()
		id := ""
		if row.target.kind == .Node {
			color = node_text_color(g.snap.nodes[row.target.index])
			id = g.snap.nodes[row.target.index].id
		}
		hit = node_row({7, i32(i)}, text, {.Leaf}, color)
		if hit.hovered && id != "" {
			tooltip(id)
		}
		if hit.clicked {
			select_target(u, s, row.target)
		}
	}
	return
}

// What the analysis was: the analyzer, whether it was complete, the counts, the context, and the
// diagnostics, an error in a colour of its own.
@(private)
draw_snapshot_tab :: proc(u: ^Ui, g: ^graph.Graph) {
	info := &u.info
	if imgui.BeginChild("snapshot", {0, 0}, {}) {
		clip := window_clip()
		wrapped(fmt.tprintf("analyzer: %s", info.analyzer))
		colored_text(
			COLOR_COMPLETE if info.complete else COLOR_UNRESOLVED,
			strings.clone_to_cstring(
				fmt.tprintf("status: %s", info.status),
				context.temp_allocator,
			),
		)
		u.status_drawn = true
		imgui.SeparatorText("counts")
		for row in info.counts {
			wrapped(fmt.tprintf("%s: %s", row.label, row.text))
		}
		imgui.SeparatorText("context")
		for row in info.context_rows {
			wrapped(fmt.tprintf("%s: %s", row.label, row.text))
		}
		imgui.SeparatorText(
			strings.clone_to_cstring(
				fmt.tprintf("diagnostics (%d)", len(info.diagnostics)),
				context.temp_allocator,
			),
		)

		clipper: imgui.ListClipper
		imgui.ListClipper_Begin(&clipper, i32(len(info.diagnostics)))
		for imgui.ListClipper_Step(&clipper) {
			for i in clipper.DisplayStart ..< clipper.DisplayEnd {
				diagnostic := info.diagnostics[i]
				color := COLOR_ERROR if diagnostic.severity == .Error else COLOR_WARNING
				hit := node_row(
					{8, i},
					view.diagnostic_text(diagnostic),
					{.Leaf},
					color,
					interactive = false,
				)
				if _, visible := visible_part(hit.rect, clip); visible {
					u.diagnostic_rows += 1
				}
				if hit.hovered {
					diagnostic_tooltip(diagnostic)
				}
			}
		}
	}
	imgui.EndChild()
}

// The whole message of a diagnostic, with its line breaks, in a tooltip.
@(private)
diagnostic_tooltip :: proc(diagnostic: view.Diagnostic_Row) {
	if imgui.BeginTooltip() {
		imgui.PushTextWrapPos(imgui.GetFontSize() * 28)
		if diagnostic.location != "" {
			imgui.TextUnformatted(
				strings.clone_to_cstring(diagnostic.location, context.temp_allocator),
			)
		}
		imgui.TextUnformatted(strings.clone_to_cstring(diagnostic.message, context.temp_allocator))
		imgui.PopTextWrapPos()
		imgui.EndTooltip()
	}
}
