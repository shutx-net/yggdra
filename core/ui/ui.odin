// Package ui is the viewer's Dear ImGui side: the backend on raylib, the panels, and the status
// bar. It decides nothing about the graph: it shows what core/view and core/renderer hold and
// passes the user's choices back to them.
package ui

import imgui "../../third_party/odin-imgui"
import "../graph"
import "../renderer"
import "../snapshot"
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

// What the panels recorded in the last frame, for the scripted runs to read.
Ui :: struct {
	left, right, status:                   renderer.Rect, // the Dear ImGui windows as they were placed
	switch_2d, switch_3d:                  renderer.Rect, // the two radio buttons of the view
	mode_module, mode_all, mode_selection: renderer.Rect, // the three radio buttons of the edge mode
	hover_line:                            [256]u8, // what the status bar says about the hovered box, zero-terminated
	selection_line:                        [256]u8, // what the status bar says about the selection
	counts_line:                           [256]u8, // the status bar's counts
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

// The name of what a node is, for the panels.
@(private)
kind_name :: proc(node: snapshot.Node) -> string {
	if node.kind == .Package && node.external {
		return "external package"
	}
	switch node.kind {
	case .Package:
		return "package"
	case .Type:
		return "type"
	case .Interface:
		return "interface"
	case .Function:
		return "function"
	case .Method:
		return "method"
	}
	return ""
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
	draw_left_panel(u, s, camera, rects.left)
	draw_right_panel(u, g, s, rects.right)
	draw_status_bar(u, g, s, camera, hover, rects.status)
}

@(private)
draw_left_panel :: proc(
	u: ^Ui,
	s: ^view.State,
	camera: ^renderer.Camera_State,
	rect: renderer.Rect,
) {
	place_window(rect)
	if imgui.Begin("View", nil, PANEL_FLAGS) {
		imgui.TextUnformatted("camera")
		if imgui.RadioButton("2D top-down", camera.preset == .Top_Down) {
			camera.preset = .Top_Down
		}
		u.switch_2d = item_rect()
		if imgui.RadioButton("3D import layers", camera.preset == .Orbit) {
			camera.preset = .Orbit
		}
		u.switch_3d = item_rect()
		imgui.Separator()

		imgui.TextUnformatted("imports edges")
		if imgui.RadioButton("between module packages", s.edge_mode == .Module) {
			view.set_edge_mode(s, .Module)
		}
		u.mode_module = item_rect()
		if imgui.RadioButton("all, with external packages", s.edge_mode == .All) {
			view.set_edge_mode(s, .All)
		}
		u.mode_all = item_rect()
		if imgui.RadioButton("of the selection only", s.edge_mode == .Selection) {
			view.set_edge_mode(s, .Selection)
		}
		u.mode_selection = item_rect()
		imgui.Separator()

		imgui.TextUnformatted("boxes")
		// The colors of the boxes, lightened to read on the panel.
		colored_text(renderer.mix(renderer.BASE_COLORS[.Group], rl.WHITE, 0.45), "directory")
		colored_text(
			renderer.mix(renderer.BASE_COLORS[.Package], rl.WHITE, 0.45),
			"module package",
		)
		colored_text(
			renderer.mix(renderer.BASE_COLORS[.External], rl.WHITE, 0.45),
			"external package",
		)
		imgui.TextUnformatted("selection")
		colored_text(renderer.COLOR_SELECTION, "selected")
		colored_text(renderer.COLOR_OUT, "what it imports, and those edges")
		colored_text(renderer.COLOR_IN, "what imports it, and those edges")
		imgui.Separator()

		imgui.TextUnformatted("controls")
		imgui.TextWrappedUnformatted(
			"F2 switches between 2D and 3D.\nLeft drag: orbit in 3D, pan in 2D.\nRight or middle drag: pan.\nWheel: zoom.\nClick a box to select it; click nothing to clear.",
		)
	}
	u.left = {imgui.GetWindowPos(), imgui.GetWindowPos() + imgui.GetWindowSize()}
	imgui.End()
}

@(private)
draw_right_panel :: proc(u: ^Ui, g: ^graph.Graph, s: ^view.State, rect: renderer.Rect) {
	place_window(rect)
	if imgui.Begin("Selection", nil, PANEL_FLAGS) {
		switch s.selection.kind {
		case .None:
			imgui.TextDisabled("nothing selected")
			imgui.TextWrappedUnformatted(
				"Click a package or a directory in the view to select it.",
			)
		case .Node:
			node := g.snap.nodes[s.selection.index]
			imgui.TextUnformatted(fmt.ctprintf("kind: %s", kind_name(node)))
			imgui.TextWrappedUnformatted(fmt.ctprintf("name: %s", node.name))
			imgui.TextWrappedUnformatted(fmt.ctprintf("ID: %s", node.id))
			switch {
			case node.kind == .Package && node.external:
				imgui.TextUnformatted("external: not in the analyzed module")
			case node.kind == .Package:
				imgui.TextWrappedUnformatted(fmt.ctprintf("dir: %s", node.dir))
			case node.has_loc:
				imgui.TextWrappedUnformatted(
					fmt.ctprintf("at: %s:%d:%d", node.loc.file, node.loc.line, node.loc.col),
				)
			}
			if node.kind == .Package {
				imgui.Separator()
				imgui.TextUnformatted(
					fmt.ctprintf("imports: %d", len(g.imports_out[s.selection.index])),
				)
				imgui.TextUnformatted(
					fmt.ctprintf("imported by: %d", len(g.imports_in[s.selection.index])),
				)
			} else if s.home >= 0 {
				imgui.Separator()
				imgui.TextWrappedUnformatted(
					fmt.ctprintf(
						"in the package %s, which is highlighted",
						g.snap.nodes[s.home].name,
					),
				)
			}
		case .Group:
			group := g.groups[s.selection.index]
			imgui.TextUnformatted("kind: directory")
			imgui.TextWrappedUnformatted(fmt.ctprintf("name: %s", group.label))
			imgui.TextWrappedUnformatted(
				fmt.ctprintf(
					"path: %s",
					group.path if group.path != "" else "(the external packages)",
				),
			)
			imgui.Separator()
			imgui.TextUnformatted(fmt.ctprintf("%d packages directly in it", len(group.packages)))
			imgui.TextUnformatted(
				fmt.ctprintf("%d directories directly below it", len(group.groups)),
			)
		}
	}
	u.right = {imgui.GetWindowPos(), imgui.GetWindowPos() + imgui.GetWindowSize()}
	imgui.End()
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
		counts := g.counts
		if g.incomplete {
			colored_text(
				{255, 170, 60, 255},
				fmt.ctprintf("incomplete (%d errors)", counts.errors),
			)
		} else {
			colored_text({110, 220, 130, 255}, "complete")
		}
		set_line(
			&u.counts_line,
			fmt.tprintf(
				"%d nodes, %d packages (%d external), %d imports, %d calls, %d warnings",
				len(g.snap.nodes),
				counts.module_packages + counts.external_packages,
				counts.external_packages,
				counts.edges[.Imports],
				counts.edges[.Calls],
				counts.warnings,
			),
		)
		imgui.SameLine()
		imgui.TextUnformatted(fmt.ctprintf("| %s", ui_line(&u.counts_line)))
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
