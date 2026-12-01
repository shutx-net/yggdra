// Package ui is the viewer's Dear ImGui side: the backend on raylib, the panels, and the status
// bar. It decides nothing about the graph: it shows what core/view and core/renderer hold and
// passes the user's choices back to them.
package ui

import imgui "../../third_party/odin-imgui"
import "../graph"
import "../renderer"
import "../view"
import "core:fmt"
import rl "vendor:raylib"

// The panels. The view lies between the left and the right panel, above the status bar.
LEFT_PANEL_WIDTH :: 280
RIGHT_PANEL_WIDTH :: 320
STATUS_BAR_HEIGHT :: 24

// The rectangles of the parts of the window, in window pixels. They tile the window.
Window_Rects :: struct {
	view:   renderer.Rect, // what the camera shows; the panels and the status bar cover the rest
	left:   renderer.Rect,
	right:  renderer.Rect,
	status: renderer.Rect,
}

// Where the parts of a window of this size lie. The view is always at least one pixel wide and
// high: in a window too narrow for both panels, they shrink in proportion.
window_rects :: proc(window: [2]f32) -> Window_Rects {
	// The panels shrink together when the window is narrower than both and one pixel of view.
	shrink := min(1, max(window.x - 1, 0) / (LEFT_PANEL_WIDTH + RIGHT_PANEL_WIDTH))
	left := LEFT_PANEL_WIDTH * shrink
	right := RIGHT_PANEL_WIDTH * shrink
	status := min(f32(STATUS_BAR_HEIGHT), max(window.y - 1, 0))
	body := window.y - status
	return {
		view = {{left, 0}, {window.x - right, body}},
		left = {{0, 0}, {left, body}},
		right = {{window.x - right, 0}, {window.x, body}},
		status = {{0, body}, window},
	}
}

// The rectangle that the camera frames the graph in.
view_rect :: proc(window: [2]f32) -> renderer.Rect {
	return window_rects(window).view
}

// Creates the Dear ImGui context, switches off its files (nothing may be written to the working
// directory), checks that the bindings and the library agree about their structs, and starts the
// backend. Call it with the window open. The check aborts the program when they disagree.
ui_init :: proc() -> ^imgui.Context {
	ctx := imgui.CreateContext()
	io := imgui.GetIO()
	io.IniFilename = nil
	io.LogFilename = nil
	imgui.CHECKVERSION()
	fmt.eprintfln("imgui: %s layout check passed", imgui.GetVersion())
	impl_init()
	return ctx
}

// Destroys what Dear ImGui still owns and the context. Call it with the window still open.
ui_shutdown :: proc(ctx: ^imgui.Context) {
	impl_shutdown()
	imgui.DestroyContext(ctx)
}

// ---------------------------------------------------------------------------
// The panels.

// The bytes of the search text, with the zero that ends it.
SEARCH_CAPACITY :: 256

// A row of a list that was drawn, and where. A list is clipped to what is visible, so only the
// visible rows have a rectangle.
Row_Rect :: struct {
	row:   i32, // the index into the list that the panel draws from
	rect:  renderer.Rect,
	arrow: [2]f32, // where the arrow of a row that opens and closes is, or zero
}

// The tabs of the right panel.
Tab :: enum {
	Selection,
	Snapshot,
}

// The panels: what they show comes from the models of core/view that `panels_make` creates, and
// what they recorded in the last frame is there for the scripted runs to read.
Ui :: struct {
	// The models. The panels draw their rows and report clicks, and decide nothing else.
	search:                                view.Search_State,
	tree:                                  view.Tree,
	details:                               view.Details,
	info:                                  view.Snapshot_Info,
	search_buffer:                         [SEARCH_CAPACITY]u8, // the text of the search input, zero-terminated
	// A request to the program: frame the camera on the selection, after a click in a list.
	frame_request:                         bool,
	// A request to the tree: scroll to this row once, as it does for a selection that was made
	// elsewhere. A scripted run sets it, because a tree of thousands of rows cannot be reached by
	// the wheel.
	scroll_request:                        bool,
	scroll_row:                            i32,
	// What the panels recorded in the last frame.
	left, right, status:                   renderer.Rect, // the Dear ImGui windows as they were placed
	switch_2d, switch_3d:                  renderer.Rect, // the two radio buttons of the view
	kind_imports, kind_calls:              renderer.Rect, // the two radio buttons of the edge kind
	mode_module, mode_all, mode_selection: renderer.Rect, // the three radio buttons of the edge mode
	hops:                                  [view.HOPS_MAX + 1]renderer.Rect, // the radio buttons of the hops, by number of hops
	search_input:                          renderer.Rect,
	search_active:                         bool, // the search input is being edited
	results:                               [dynamic]Row_Rect, // the result rows that were drawn
	tree_rows:                             [dynamic]Row_Rect, // the tree rows that were drawn
	tab:                                   Tab, // the tab that was drawn
	tab_selection, tab_snapshot:           renderer.Rect,
	fact_rows:                             [dynamic]Row_Rect, // the facts of the selection that were drawn
	detail_rows:                           [dynamic]Row_Rect, // the detail rows that were drawn
	diagnostic_rows:                       int, // how many diagnostic rows were drawn
	status_drawn:                          bool, // the Snapshot tab drew the analysis status
	hover_line:                            [256]u8, // what the status bar says about the hovered box, zero-terminated
	selection_line:                        [256]u8, // what the status bar says about the selection
}

// Makes the models of the panels for a graph and the state of its view: the project tree is the
// state's expansion. Call it once, before the first frame, and free them with panels_destroy. The
// graph and the state must outlive them, and the state must not move.
panels_make :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State) {
	u.search = view.search_make(g)
	u.tree = view.tree_make(g, s)
	u.details = view.details_make(g)
	u.info = view.snapshot_info_make(g)
}

panels_destroy :: proc(u: ^Ui) {
	view.search_destroy(&u.search)
	view.tree_destroy(&u.tree)
	view.details_destroy(&u.details)
	view.snapshot_info_destroy(&u.info)
	delete(u.results)
	delete(u.tree_rows)
	delete(u.fact_rows)
	delete(u.detail_rows)
	u^ = {}
}

// The text of the search input.
search_text :: proc(u: ^Ui) -> string {
	return string(cstring(raw_data(u.search_buffer[:])))
}

// The box under the pointer, as the status bar names it.
Hover :: struct {
	shown:          bool,
	name, kind, id: string,
}

// The text a recorded line holds.
ui_line :: proc(line: ^[256]u8) -> string {
	return string(cstring(raw_data(line[:])))
}

@(private)
set_line :: proc(line: ^[256]u8, text: string) {
	n := min(len(text), len(line) - 1)
	copy(line[:n], text[:n])
	line[n] = 0
}

@(private)
item_rect :: proc() -> renderer.Rect {
	return {imgui.GetItemRectMin(), imgui.GetItemRectMax()}
}

@(private)
place_window :: proc(rect: renderer.Rect) {
	imgui.SetNextWindowPos(rect.min)
	imgui.SetNextWindowSize(rect.max - rect.min)
}

@(private)
PANEL_FLAGS :: imgui.WindowFlags{.NoMove, .NoResize, .NoCollapse, .NoSavedSettings}

@(private)
to_vec4 :: proc(color: rl.Color) -> imgui.Vec4 {
	return {f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, 1}
}

// A line of text in a color.
@(private)
colored_text :: proc(color: rl.Color, text: cstring) {
	imgui.PushStyleColorImVec4(.Text, to_vec4(color))
	imgui.TextUnformatted(text)
	imgui.PopStyleColor()
}

// A paragraph of text in a color, which wraps at the edge of the panel.
@(private)
colored_wrapped :: proc(color: rl.Color, text: cstring) {
	imgui.PushStyleColorImVec4(.Text, to_vec4(color))
	imgui.TextWrappedUnformatted(text)
	imgui.PopStyleColor()
}

// What the status bar and the right panel call a box.
box_kind_name :: proc(class: renderer.Box_Class) -> string {
	switch class {
	case .Group:
		return "directory"
	case .Package:
		return "package"
	case .External:
		return "external package"
	case .Type:
		return "type"
	case .Interface:
		return "interface"
	case .Function:
		return "function"
	case .Method:
		return "method"
	case .External_Declaration:
		return "external declaration"
	}
	return ""
}

// Draws the three parts of the window for this frame: call it between imgui.NewFrame and
// imgui.Render. The left panel changes the camera's preset and the edge mode of the view state.
ui_draw :: proc(
	u: ^Ui,
	g: ^graph.Graph,
	s: ^view.State,
	camera: ^renderer.Camera_State,
	hover: Hover,
	window: [2]f32,
) {
	rects := window_rects(window)
	draw_left_panel(u, g, s, camera, rects.left)
	draw_right_panel(u, g, s, rects.right)
	draw_status_bar(u, g, s, camera, hover, rects.status)
}

@(private)
draw_left_panel :: proc(
	u: ^Ui,
	g: ^graph.Graph,
	s: ^view.State,
	camera: ^renderer.Camera_State,
	rect: renderer.Rect,
) {
	place_window(rect)
	if imgui.Begin("View", nil, PANEL_FLAGS) {
		draw_search(u, g, s)
		imgui.Separator()
		draw_view_controls(u, s, camera)
		imgui.Separator()
		draw_legend()
		draw_tree(u, g, s)
	}
	u.left = {imgui.GetWindowPos(), imgui.GetWindowPos() + imgui.GetWindowSize()}
	imgui.End()
}

// The view, the edges that are drawn, and how far the roles of a selection reach.
@(private)
draw_view_controls :: proc(u: ^Ui, s: ^view.State, camera: ^renderer.Camera_State) {
	imgui.TextUnformatted("view")
	imgui.SameLine()
	if imgui.RadioButton("2D", camera.preset == .Top_Down) {
		camera.preset = .Top_Down
	}
	u.switch_2d = item_rect()
	imgui.SameLine()
	if imgui.RadioButton("3D import layers", camera.preset == .Orbit) {
		camera.preset = .Orbit
	}
	u.switch_3d = item_rect()

	// The kind of edge that is drawn and walked: one at a time, so that a pair of boxes has one line
	// for what they import and none for what they call, and the roles of a selection mean one thing.
	imgui.TextUnformatted("edge kind")
	imgui.SameLine()
	if imgui.RadioButton("imports", s.edge_kind == .Imports) {
		view.set_edge_kind(s, .Imports)
	}
	u.kind_imports = item_rect()
	imgui.SetItemTooltipUnformatted("show the imports edges between packages")
	imgui.SameLine()
	if imgui.RadioButton("calls", s.edge_kind == .Calls) {
		view.set_edge_kind(s, .Calls)
	}
	u.kind_calls = item_rect()
	imgui.SetItemTooltipUnformatted(
		"show the calls between declarations, added up between the boxes that are shown",
	)

	imgui.TextUnformatted("edges")
	imgui.SameLine()
	if imgui.RadioButton("module", s.edge_mode == .Module) {
		view.set_edge_mode(s, .Module)
	}
	u.mode_module = item_rect()
	imgui.SetItemTooltipUnformatted(
		kind_tip(s, "imports edges between module packages", "calls between boxes of the module"),
	)
	imgui.SameLine()
	if imgui.RadioButton("all", s.edge_mode == .All) {
		view.set_edge_mode(s, .All)
	}
	u.mode_all = item_rect()
	imgui.SetItemTooltipUnformatted(
		kind_tip(
			s,
			"every imports edge, with the external packages",
			"every call, with the external packages",
		),
	)
	imgui.SameLine()
	if imgui.RadioButton("selection", s.edge_mode == .Selection) {
		view.set_edge_mode(s, .Selection)
	}
	u.mode_selection = item_rect()
	imgui.SetItemTooltipUnformatted(
		kind_tip(s, "only the imports edges of the selection", "only the calls of the selection"),
	)

	imgui.TextUnformatted("hops")
	labels := [?]cstring{"1", "2", "3", "4", "5"}
	for hops in view.HOPS_MIN ..= view.HOPS_MAX {
		imgui.SameLine()
		if imgui.RadioButton(labels[hops - 1], int(s.hops) == hops) {
			view.set_hops(s, i32(hops))
		}
		u.hops[hops] = item_rect()
		imgui.SetItemTooltipUnformatted(
			kind_tip(
				s,
				"how many imports edges the roles of the selection reach",
				"how many calls, added up between the boxes that are shown, the roles of the selection reach",
			),
		)
	}
}

// The text of a tooltip for the kind of edge that is shown: constants, never a snapshot's text.
@(private)
kind_tip :: proc(s: ^view.State, imports, calls: cstring) -> cstring {
	return imports if s.edge_kind == .Imports else calls
}

// What the colors, the lines, and the keys mean, closed until asked for.
@(private)
draw_legend :: proc() {
	if imgui.CollapsingHeader("legend and controls") {
		light :: proc(class: renderer.Box_Class) -> rl.Color {
			return renderer.mix(renderer.BASE_COLORS[class], rl.WHITE, 0.45)
		}
		colored_text(light(.Group), "directory")
		colored_text(light(.Package), "module package")
		colored_text(light(.External), "external package")
		colored_text(light(.Type), "type")
		colored_text(light(.Interface), "interface")
		colored_text(light(.Function), "function")
		colored_text(light(.Method), "method")
		colored_text(light(.External_Declaration), "external type, interface, function, or method")
		colored_text(renderer.COLOR_SELECTION, "selected")
		colored_wrapped(renderer.COLOR_OUT, "what it imports or calls, and those lines")
		colored_wrapped(renderer.COLOR_IN, "what imports or calls it, and those lines")
		colored_wrapped(
			renderer.COLOR_EDGE,
			"---- solid line: an import, or a call of a function or a method",
		)
		colored_wrapped(
			renderer.COLOR_EDGE,
			"-- -- dashed line: a call of a method of an interface, whose code is not known",
		)
		colored_wrapped(
			renderer.COLOR_UNRESOLVED_MARK,
			"x red cross: calls that have no target (unresolved)",
		)
		imgui.TextWrappedUnformatted(
			"F2 switches between 2D and 3D.\nLeft drag: orbit in 3D, pan in 2D.\nRight or middle drag: pan.\nWheel: zoom.\nClick a box to select it; click nothing to clear.\nDouble-click a box to expand it, or to collapse it again.\nThe tree's arrows expand and collapse too.",
		)
	}
}

@(private)
draw_status_bar :: proc(
	u: ^Ui,
	g: ^graph.Graph,
	s: ^view.State,
	camera: ^renderer.Camera_State,
	hover: Hover,
	rect: renderer.Rect,
) {
	place_window(rect)
	imgui.PushStyleVarImVec2(.WindowPadding, {8, 3})
	// A window is at least 32 pixels high by default, which would reach out of the window.
	imgui.PushStyleVarImVec2(.WindowMinSize, {1, 1})
	flags := PANEL_FLAGS + {.NoTitleBar, .NoScrollbar}
	if imgui.Begin("status", nil, flags) {
		// The status and the counts are made by core/view, once per snapshot: nothing is counted here.
		status_color := rl.Color{110, 220, 130, 255}
		if !u.info.complete {
			status_color = {255, 170, 60, 255}
		}
		colored_text(status_color, fmt.ctprintf("%s", u.info.status))
		imgui.SameLine()
		imgui.TextUnformatted(fmt.ctprintf("| %s", u.info.counts_line))
		imgui.SameLine()
		imgui.TextUnformatted(fmt.ctprintf("| view %s", "3D" if camera.preset == .Orbit else "2D"))

		switch s.selection.kind {
		case .None:
			set_line(&u.selection_line, "nothing selected")
		case .Node:
			set_line(
				&u.selection_line,
				fmt.tprintf("selected %s", g.snap.nodes[s.selection.index].id),
			)
		case .Group:
			set_line(
				&u.selection_line,
				fmt.tprintf("selected directory %s", g.groups[s.selection.index].label),
			)
		}
		imgui.SameLine()
		imgui.TextUnformatted(fmt.ctprintf("| %s", ui_line(&u.selection_line)))

		if hover.shown {
			set_line(&u.hover_line, fmt.tprintf("%s (%s) %s", hover.name, hover.kind, hover.id))
			imgui.SameLine()
			imgui.TextUnformatted(fmt.ctprintf("| pointer: %s", ui_line(&u.hover_line)))
		} else {
			set_line(&u.hover_line, "")
		}
	}
	u.status = {imgui.GetWindowPos(), imgui.GetWindowPos() + imgui.GetWindowSize()}
	imgui.End()
	imgui.PopStyleVar(2)
}
