package main

import imgui "../../third_party/odin-imgui"
import "core:fmt"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

// The panel: one Dear ImGui window fixed to the left edge of the window, over the full window
// height. Without a graph it holds a text input that filters a tree of the demo scene, a 2d/3d
// switch, and the frame time. With a graph it holds a search, the switches, the identity of the
// selection, a task timer, and the containment tree (see ui_draw_graph). The docking feature of
// Dear ImGui is not used.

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
	graph:         ^Graph_Ui, // The state of the panel of a loaded graph; nil for the demo scene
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

//
// The panel of a loaded graph
//

MAX_SEARCH_RESULTS :: 50
SEARCH_CAPACITY :: 64 // Bytes of the search text, with its terminating zero
TREE_INDENT :: 12
SEARCH_LIST_ROWS :: 7 // The height of the result list, in rows

// A row of the flattened containment tree.
Tree_Row :: struct {
	index:      i32, // A group or a node
	depth:      i32,
	is_group:   bool,
	expandable: bool,
}

Graph_Ui :: struct {
	task_mode:          bool,
	search:             [SEARCH_CAPACITY]u8, // Zero-terminated
	searched:           [SEARCH_CAPACITY]u8, // The text that the results are for
	searched_task_mode: bool,
	searched_valid:     bool,
	results:            [dynamic]i32, // Node indices, best first
	open_group:         []bool,
	open_node:          []bool,
	rows:               [dynamic]Tree_Row,
	rows_dirty:         bool,
	seen:               Selection, // The selection that the tree has revealed
	scroll_to:          Selection, // The selection to scroll the tree to, or none
	timer_running:      bool,
	timer_start:        time.Tick,
	timer_last:         f64, // Seconds of the last stopped timer, or -1
	// Where the panel drew its items in the last frame, for the scripts to click.
	result_rects:       [MAX_SEARCH_RESULTS]Rect,
	row_rects:          [dynamic]Row_Rect,
	timer_rect:         Rect, // The Start or Stop button
}

// The rectangle of the tree row of a box.
Row_Rect :: struct {
	box:  i32,
	rect: Rect,
}

graph_ui_make :: proc(view: ^Graph_View, task_mode: bool) -> ^Graph_Ui {
	gui := new(Graph_Ui)
	gui.task_mode = task_mode
	gui.open_group = make([]bool, len(view.graph.groups))
	gui.open_node = make([]bool, len(view.graph.nodes))
	for root in view.graph.roots {
		gui.open_group[root] = true
	}
	gui.rows_dirty = true
	gui.seen = {.None, -1}
	gui.scroll_to = {.None, -1}
	gui.timer_last = -1
	return gui
}

graph_ui_destroy :: proc(gui: ^Graph_Ui) {
	delete(gui.results)
	delete(gui.open_group)
	delete(gui.open_node)
	delete(gui.rows)
	delete(gui.row_rects)
	free(gui)
}

// ASCII case folding of one byte; other bytes stay as they are.
fold :: proc(c: u8) -> u8 {
	return c + ('a' - 'A') if c >= 'A' && c <= 'Z' else c
}

// Whether text contains needle, ignoring the case of ASCII letters. needle is lower case.
contains_fold :: proc(text, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	for start in 0 ..= len(text) - len(needle) {
		matched := true
		for k in 0 ..< len(needle) {
			if fold(text[start + k]) != needle[k] {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
	}
	return false
}

equals_fold :: proc(text, needle: string) -> bool {
	if len(text) != len(needle) {
		return false
	}
	for k in 0 ..< len(needle) {
		if fold(text[k]) != needle[k] {
			return false
		}
	}
	return true
}

graph_ui_search_text :: proc(gui: ^Graph_Ui) -> string {
	return string(cstring(raw_data(gui.search[:])))
}

// Find the nodes whose name or ID contains the search text (ignoring case), the ones whose name
// equals it first, then those whose name contains it, then the rest, each group in ID order, at
// most MAX_SEARCH_RESULTS in all. In task mode methods are left out, so that the list does not
// show how many methods a type has. It runs only when the text or the mode changed.
graph_ui_search :: proc(gui: ^Graph_Ui, view: ^Graph_View) {
	query := graph_ui_search_text(gui)
	if gui.searched_valid &&
	   gui.searched_task_mode == gui.task_mode &&
	   query == string(cstring(raw_data(gui.searched[:]))) {
		return
	}
	gui.searched = gui.search
	gui.searched_task_mode = gui.task_mode
	gui.searched_valid = true
	clear(&gui.results)
	if query == "" {
		return
	}
	needle := strings.to_lower(query, context.temp_allocator)
	exact := make([dynamic]i32, 0, MAX_SEARCH_RESULTS, context.temp_allocator)
	by_name := make([dynamic]i32, 0, MAX_SEARCH_RESULTS, context.temp_allocator)
	by_id := make([dynamic]i32, 0, MAX_SEARCH_RESULTS, context.temp_allocator)
	for entry, i in view.graph.nodes {
		if gui.task_mode && entry.kind == .Method {
			continue
		}
		switch {
		case equals_fold(entry.name, needle):
			if len(exact) < MAX_SEARCH_RESULTS {
				append(&exact, i32(i))
			}
		case contains_fold(entry.name, needle):
			if len(by_name) < MAX_SEARCH_RESULTS {
				append(&by_name, i32(i))
			}
		case contains_fold(entry.id, needle):
			if len(by_id) < MAX_SEARCH_RESULTS {
				append(&by_id, i32(i))
			}
		}
	}
	for bucket in ([3][dynamic]i32{exact, by_name, by_id}) {
		for node in bucket {
			if len(gui.results) >= MAX_SEARCH_RESULTS {
				return
			}
			append(&gui.results, node)
		}
	}
}

// The text that names a node in the search results: the kind, the name, and the ID without the
// module path.
search_label :: proc(view: ^Graph_View, node: i32) -> cstring {
	entry := view.graph.nodes[node]
	kind: string
	switch entry.kind {
	case .Package:
		kind = "pkg"
	case .Type:
		kind = "type"
	case .Interface:
		kind = "iface"
	case .Function:
		kind = "func"
	case .Method:
		kind = "method"
	}
	short := strings.trim_prefix(entry.id, "go:")
	if view.module_prefix != "" {
		short = strings.trim_prefix(entry.id, view.module_prefix)
	}
	return fmt.ctprintf("%s %s  %s", kind, entry.name, short)
}

// Open the tree down to the selection, and scroll to it.
graph_ui_reveal :: proc(gui: ^Graph_Ui, view: ^Graph_View, selection: Selection) {
	graph := view.graph
	group: i32 = -1
	switch selection.kind {
	case .None:
		return
	case .Node:
		current := selection.index
		for graph.nodes[current].parent >= 0 {
			current = graph.nodes[current].parent
			if !gui.task_mode || graph.nodes[current].kind != .Package {
				gui.open_node[current] = true
			}
		}
		group = graph.nodes[current].group
	case .Group:
		group = graph.groups[selection.index].parent
	}
	for group >= 0 {
		gui.open_group[group] = true
		group = graph.groups[group].parent
	}
	gui.rows_dirty = true
	gui.scroll_to = selection
}

// Rebuild the flat list of the rows that are visible: every group, package, declaration, and
// method whose ancestors are all open. In task mode a package has no rows below it.
graph_ui_rebuild :: proc(gui: ^Graph_Ui, view: ^Graph_View) {
	clear(&gui.rows)
	for root in view.graph.roots {
		emit_group_rows(gui, view, root, 0)
	}
	gui.rows_dirty = false
}

emit_group_rows :: proc(gui: ^Graph_Ui, view: ^Graph_View, group: i32, depth: i32) {
	entry := view.graph.groups[group]
	expandable := len(entry.groups) + len(entry.packages) > 0
	append(&gui.rows, Tree_Row{group, depth, true, expandable})
	if !expandable || !gui.open_group[group] {
		return
	}
	for child in entry.groups {
		emit_group_rows(gui, view, child, depth + 1)
	}
	for package_node in entry.packages {
		emit_node_rows(gui, view, package_node, depth + 1)
	}
}

emit_node_rows :: proc(gui: ^Graph_Ui, view: ^Graph_View, node: i32, depth: i32) {
	children := view.graph.children[node]
	expandable := !gui.task_mode && len(children) > 0
	append(&gui.rows, Tree_Row{node, depth, false, expandable})
	if !expandable || !gui.open_node[node] {
		return
	}
	for child in children {
		emit_node_rows(gui, view, child, depth + 1)
	}
}

// Select what the panel's user clicked and frame the camera on it with its neighbours.
select_and_frame :: proc(
	view: ^Graph_View,
	camera: ^Camera_State,
	window: [2]f32,
	selection: Selection,
) {
	switch selection.kind {
	case .None:
		view_clear_selection(view)
	case .Node:
		view_select_node(view, selection.index)
	case .Group:
		view_select_group(view, selection.index)
	}
	view_frame_selection(view, camera, window, true)
}

row_text_color :: proc(view: ^Graph_View, row: Tree_Row) -> imgui.Vec4 {
	class := Box_Class.Group
	if !row.is_group {
		class = box_class(view.graph, row.index)
	}
	color := mix(BASE_COLORS[class], rl.WHITE, 0.4)
	return {f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, 1}
}

// Build the panel of a graph for this frame. Call it between imgui.NewFrame and imgui.Render.
// Selecting a node in the tree or in the search results frames the camera on it.
ui_draw_graph :: proc(ui: ^Ui_State, view: ^Graph_View, camera: ^Camera_State) {
	gui := ui.graph
	io := imgui.GetIO()
	window := [2]f32{io.DisplaySize.x, io.DisplaySize.y}
	if view.selection != gui.seen {
		// Selected in the view or by a script: show it in the tree. (A click in the tree
		// updates gui.seen first, so the tree does not jump under the pointer.)
		gui.seen = view.selection
		graph_ui_reveal(gui, view, view.selection)
	}

	imgui.SetNextWindowPos({0, 0})
	imgui.SetNextWindowSize({PANEL_WIDTH, io.DisplaySize.y})
	window_flags := imgui.WindowFlags{.NoMove, .NoResize, .NoCollapse, .NoSavedSettings}
	if imgui.Begin("yggdra spike", nil, window_flags) {
		imgui.SetNextItemWidth(-1)
		imgui.InputTextWithHint(
			"##search",
			"search name or ID",
			cstring(raw_data(gui.search[:])),
			len(gui.search),
		)
		ui.filter_rect = item_rect()
		ui.filter_active = imgui.IsItemActive()
		graph_ui_search(gui, view)
		if len(gui.results) > 0 {
			list_height := f32(SEARCH_LIST_ROWS) * imgui.GetTextLineHeightWithSpacing() + 4
			if imgui.BeginChild("results", {0, list_height}, {.Borders}) {
				for node, index in gui.results {
					imgui.PushIDInt(node)
					chosen := view.selection == Selection{.Node, node}
					if imgui.Selectable(search_label(view, node), chosen) {
						select_and_frame(view, camera, window, {.Node, node})
					}
					gui.result_rects[index] = item_rect()
					if imgui.IsItemHovered() {
						imgui.SetTooltipUnformatted(fmt.ctprintf("%s", view.graph.nodes[node].id))
					}
					imgui.PopID()
				}
			}
			imgui.EndChild()
		} else if graph_ui_search_text(gui) != "" {
			imgui.TextDisabled("no match")
		}

		if imgui.RadioButton("2d", camera.preset == .Top_Down) {
			camera.preset = .Top_Down
		}
		imgui.SameLine()
		if imgui.RadioButton("3d", camera.preset == .Orbit) {
			camera.preset = .Orbit
		}
		imgui.BeginDisabled(camera.preset == .Top_Down)
		imgui.TextUnformatted("z")
		imgui.SameLine()
		if imgui.RadioButton("layer", view.meaning == .Import_Layer) {
			view.meaning = .Import_Layer
		}
		imgui.SameLine()
		if imgui.RadioButton("containment", view.meaning == .Containment_Depth) {
			view.meaning = .Containment_Depth
		}
		imgui.EndDisabled()
		imgui.TextUnformatted("edges")
		imgui.SameLine()
		if imgui.RadioButton("module", view.edge_mode == .Module) {
			view.edge_mode = .Module
		}
		imgui.SameLine()
		if imgui.RadioButton("all", view.edge_mode == .All) {
			view.edge_mode = .All
		}
		imgui.SameLine()
		if imgui.RadioButton("selection", view.edge_mode == .Selection) {
			view.edge_mode = .Selection
		}
		if imgui.Checkbox("task mode", &gui.task_mode) {
			gui.rows_dirty = true
			if gui.task_mode {
				// The rows below a package are gone; keep the tree on the selection.
				graph_ui_reveal(gui, view, view.selection)
			}
		}
		ui_draw_timer(gui, camera, view)
		imgui.Separator()
		ui_draw_identity(view)
		imgui.Separator()
		ui_draw_graph_tree(ui, view, camera, window)
	}
	pos, size := imgui.GetWindowPos(), imgui.GetWindowSize()
	ui.panel_rect = {pos, pos + size}
	imgui.End()

	if view.hovered >= 0 && !io.WantCaptureMouse {
		box := view.hovered
		imgui.SetTooltipUnformatted(
			fmt.ctprintf(
				"%s\nkind: %s\nid: %s",
				box_name(view, box),
				CLASS_NAMES[view.draws[.Flat].boxes[box].class],
				box_id(view, box),
			),
		)
	}
	if ui.show_demo {
		imgui.ShowDemoWindow(&ui.show_demo)
	}
}

// The task timer: Start, then Stop, which prints the seconds with the name of the view on stdout.
ui_draw_timer :: proc(gui: ^Graph_Ui, camera: ^Camera_State, view: ^Graph_View) {
	if gui.timer_running {
		seconds := time.duration_seconds(time.tick_since(gui.timer_start))
		stop := imgui.Button("Stop timer")
		gui.timer_rect = item_rect()
		if stop {
			gui.timer_running = false
			gui.timer_last = seconds
			fmt.printfln(
				"task-timer: view=%s seconds=%.1f",
				view_name(camera.preset, view.meaning),
				seconds,
			)
		}
		imgui.SameLine()
		imgui.TextUnformatted(fmt.ctprintf("%.1f s", seconds))
	} else {
		start := imgui.Button("Start timer")
		gui.timer_rect = item_rect()
		if start {
			gui.timer_running = true
			gui.timer_start = time.tick_now()
		}
		if gui.timer_last >= 0 {
			imgui.SameLine()
			imgui.TextUnformatted(fmt.ctprintf("last %.1f s", gui.timer_last))
		}
	}
}

// The ID, kind, and directory or file and line of the selection.
ui_draw_identity :: proc(view: ^Graph_View) {
	box := selection_box(view)
	if box < 0 {
		imgui.TextDisabled("nothing selected")
		return
	}
	imgui.TextWrappedUnformatted(fmt.ctprintf("%s", box_id(view, box)))
	kind := CLASS_NAMES[view.draws[.Flat].boxes[box].class]
	imgui.TextUnformatted(fmt.ctprintf("kind: %s", kind))
	if place := box_where(view, box); place != "" {
		imgui.TextWrappedUnformatted(fmt.ctprintf("at: %s", place))
	}
}

// The containment tree, clipped to the rows on the screen.
ui_draw_graph_tree :: proc(
	ui: ^Ui_State,
	view: ^Graph_View,
	camera: ^Camera_State,
	window: [2]f32,
) {
	gui := ui.graph
	if gui.rows_dirty {
		graph_ui_rebuild(gui, view)
	}
	scroll_row := i32(-1)
	if gui.scroll_to.kind != .None {
		for row, i in gui.rows {
			if row.is_group == (gui.scroll_to.kind == .Group) && row.index == gui.scroll_to.index {
				scroll_row = i32(i)
				break
			}
		}
		gui.scroll_to = {.None, -1}
	}

	clear(&gui.row_rects)
	if imgui.BeginChild("tree", {0, 0}, {}) {
		clipper: imgui.ListClipper
		imgui.ListClipper_Begin(&clipper, i32(len(gui.rows)))
		if scroll_row >= 0 {
			imgui.ListClipper_IncludeItemByIndex(&clipper, scroll_row)
		}
		for imgui.ListClipper_Step(&clipper) {
			for i in clipper.DisplayStart ..< clipper.DisplayEnd {
				if i == scroll_row {
					imgui.SetScrollHereY(0.3)
				}
				ui_draw_tree_row(ui, view, camera, window, gui.rows[i])
			}
		}
	}
	imgui.EndChild()
}

ui_draw_tree_row :: proc(
	ui: ^Ui_State,
	view: ^Graph_View,
	camera: ^Camera_State,
	window: [2]f32,
	row: Tree_Row,
) {
	gui := ui.graph
	box := row.index if row.is_group else box_of_node(view, row.index)
	selected := selection_box(view) == box
	imgui.PushIDInt(box)
	indent := f32(row.depth) * TREE_INDENT
	imgui.Indent(indent)

	flags := imgui.TreeNodeFlags{.OpenOnArrow, .SpanAvailWidth, .NoTreePushOnOpen}
	if !row.expandable {
		flags += {.Leaf}
	}
	if selected {
		flags += {.Selected}
	}
	is_open := gui.open_group[row.index] if row.is_group else gui.open_node[row.index]
	imgui.SetNextItemOpen(is_open, .Always)
	imgui.PushStyleColorImVec4(.Text, row_text_color(view, row))
	imgui.TreeNodeEx(view.labels[box], flags)
	imgui.PopStyleColor()
	append(&gui.row_rects, Row_Rect{box, item_rect()})
	switch {
	case imgui.IsItemToggledOpen():
		if row.is_group {
			gui.open_group[row.index] = !is_open
		} else {
			gui.open_node[row.index] = !is_open
		}
		gui.rows_dirty = true
	case imgui.IsItemClicked():
		selection := Selection{.Group if row.is_group else .Node, row.index}
		gui.seen = selection // The row is on the screen already
		select_and_frame(view, camera, window, selection)
	}
	imgui.Unindent(indent)
	imgui.PopID()
}
