package main

import "../graph"
import "../renderer"
import "../ui"
import "../view"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"

// A script drives the program without a user: it feeds synthetic Input_Frame values to the same
// code that real input reaches, runs a few actions, checks what the program did, and names the
// frames to write to disk as PNG files. A script is data, a list of steps. A new script gets a
// case in script_make and a name in SCRIPT_NAMES (cli.odin), and nothing in the runner changes.
// The runner is ported from the Phase 1 spike (spikes/phase1-viewer/script.odin).

// How many frames a window resize may take to show up in GetScreenWidth and GetScreenHeight.
RESIZE_WAIT_FRAMES :: 120

// What an action or a check can reach.
Script_Env :: struct {
	app:          ^App,
	script:       ^Script, // the script that is running
	saved_camera: renderer.Camera_State, // What save_camera stored, for a later check to compare with
	subject:      i32, // The node that the `pick` script works on
}

// A custom action or check: it runs once and says whether it worked. On failure, message is the
// reason; it may live in the temporary allocator.
Script_Proc :: #type proc(env: ^Script_Env) -> (ok: bool, message: string)

// Calls SetWindowSize, then holds the step until the window reports that size.
Resize_Window :: struct {
	size: [2]i32,
}

Script_Action :: union {
	Resize_Window,
	Script_Proc,
}

// A place for the pointer. Targets are resolved when the step's input is made, from what the app
// and the panels recorded in the last frame.
Target_Kind :: enum {
	Point, // the point given
	Box_Top, // a point of the top of the box (index) that picks that box in the last frame's view
	Corner, // a point of the view, in its bottom left corner, that no box covers
	View_Centre, // the middle of the view
	View_Grid, // index: the centre of the cell i of a grid of 10 columns and 6 rows over the view, row by row
	Switch_2d, // the radio buttons of the left panel
	Switch_3d,
	Kind_Imports,
	Kind_Calls,
	Mode_All,
	Left_Panel, // the middle of the left panel
	Search_Input, // the text input of the left panel
	Result, // index: the row of the search results
	Result_Of_Node, // index: a node; the row of the search results that shows it
	Tree_Node, // index: the node; the middle of its row in the project tree
	Tree_Node_Arrow, // index: the node; the arrow of its row
	Tree_Group, // index: the group; the middle of its row
	Tree_Group_Arrow, // index: the group; the arrow of its row
	Detail_Entry, // index: n, the n-th entry row of the details; the middle of its row
	Detail_Entry_Arrow, // index: n; the arrow of that row
	Detail_Aggregated_Arrow, // the arrow of the first entry of an aggregate that has another box at its other end
	Detail_Member, // index: n, the n-th member row of the details
	Detail_Fact, // index: n, the n-th fact of the selection that links somewhere
	Tab_Selection, // the tabs of the right panel
	Tab_Snapshot,
	Hops, // index: the number of hops, 1 to 5; its radio button
	Right_Panel, // the middle of the right panel
}

Target :: struct {
	kind:  Target_Kind,
	index: int, // Box_Top: the box
	point: [2]f32, // Point
}

// Input that a step makes from a list of operations when its input phase begins. Every operation
// starts where the previous one left the pointer.
Move_To :: struct {
	target: Target, // One frame
}

Click :: struct {
	target: Target, // Move, press the left button, release it: three frames
}

// Move, then press and release the left button twice in consecutive frames: five frames, well
// within the time of a double-click.
Double_Click :: struct {
	target: Target,
}

Press_Key :: struct {
	key: renderer.Key, // Press in one frame, release in the next
}

Wheel_At :: struct {
	target: Target, // count frames of amount wheel steps each, with the pointer at target
	count:  int,
	amount: f32,
}

Drag_From :: struct {
	target: Target, // Press the button at target, move by delta in each of count frames, release
	delta:  [2]f32,
	count:  int,
	button: renderer.Mouse_Button,
}

// Characters typed at the keyboard, one frame for each, with the pointer where it is.
Type_Text :: struct {
	text: string,
}

Input_Op :: union {
	Move_To,
	Click,
	Double_Click,
	Type_Text,
	Press_Key,
	Wheel_At,
	Drag_From,
}

// A step runs its phases in this order: the action (and the wait for its effect), the input (the
// frames of ops), settle frames with the pointer where it was, the check, and the capture frame.
Script_Step :: struct {
	name:       string, // Reported on stderr as "script: <name> ok"
	action:     Script_Action,
	ops:        []Input_Op,
	settle:     int, // Frames without input before the check and the capture
	check:      Script_Proc, // Optional: a failure ends the script with status 3
	screenshot: string, // File name without extension, written to <out-dir>/<name>.png; "" for none
}

Script :: struct {
	name:         string,
	steps:        []Script_Step,
	subject:      i32, // the node that the `pick` script works on
	// What the `panel` script works on: a package and a declaration of it, which the tree opens
	// to, and the text that the search is given.
	package_node: i32,
	declaration:  i32, // -1 when the package has none
	query:        string,
	// What the `calls` script works on: `subject` is a declaration, `package_node` its package, and
	// `container` the type or interface that holds it when it is a method, else -1.
	container:    i32,
	// What the `bench` script works on, and what it records. nil for every other script.
	bench:        ^Bench,
}

// Builds the script of that name for a graph. error is "" when it worked, else the reason: the
// name is not registered, or the snapshot does not have what the script needs.
script_make :: proc(
	name: string,
	app: ^App,
	allocator := context.allocator,
) -> (
	script: Script,
	error: string,
) {
	switch name {
	case "smoke":
		return script_smoke(allocator), ""
	case "pick":
		return script_pick(app, allocator)
	case "panel":
		return script_panel(app, allocator)
	case "tour":
		return script_tour(app, allocator)
	case "calls":
		return script_calls(app, allocator)
	case "bench":
		return script_bench(app, allocator)
	}
	return {}, fmt.tprintf("unknown script %q", name)
}

// The operations as a slice that outlives the call.
ops_of :: proc(allocator: runtime.Allocator, items: ..Input_Op) -> []Input_Op {
	ops := make([]Input_Op, len(items), allocator)
	copy(ops, items)
	return ops
}

// The `smoke` script: the overview in 2D, the switch to 3D through the panel, an orbit, a pan,
// a zoom, the wheel over a panel, F2 both ways, the edge mode, and a resize. It checks what the
// frame drew and what the camera did after each, and writes a screenshot of each.
script_smoke :: proc(allocator := context.allocator) -> Script {
	steps := make([dynamic]Script_Step, 0, 12, allocator)
	view_centre := Target {
		kind = .View_Centre,
	}
	append(
		&steps,
		Script_Step {
			name = "overview-2d",
			settle = 3,
			check = check_overview_2d,
			screenshot = "00-overview-2d",
		},
		Script_Step {
			name = "switch-3d",
			ops = ops_of(allocator, Click{Target{kind = .Switch_3d}}),
			settle = 3,
			check = check_overview_3d,
			screenshot = "01-overview-3d",
		},
		Script_Step {
			name = "orbit",
			action = save_camera,
			ops = ops_of(allocator, Drag_From{view_centre, {10, 2}, 24, .Left}),
			settle = 3,
			check = check_orbited,
			screenshot = "02-orbit",
		},
		Script_Step {
			name = "pan",
			action = save_camera,
			ops = ops_of(allocator, Drag_From{view_centre, {-6, 3}, 20, .Right}),
			settle = 3,
			check = check_panned,
			screenshot = "03-pan",
		},
		Script_Step {
			name = "wheel-over-panel",
			action = save_camera,
			ops = ops_of(allocator, Wheel_At{Target{kind = .Left_Panel}, 6, 1}),
			settle = 3,
			check = check_camera_unchanged,
		},
		Script_Step {
			name = "zoom",
			action = save_camera,
			ops = ops_of(allocator, Wheel_At{view_centre, 6, 1}),
			settle = 3,
			check = check_zoomed,
			screenshot = "04-zoom",
		},
		Script_Step {
			name = "f2-to-2d",
			action = save_camera,
			ops = ops_of(allocator, Press_Key{.F2}),
			settle = 3,
			check = check_f2_to_2d,
			screenshot = "05-f2-2d",
		},
		Script_Step {
			name = "f2-to-3d",
			action = save_camera,
			ops = ops_of(allocator, Press_Key{.F2}),
			settle = 3,
			check = check_f2_to_3d,
			screenshot = "06-f2-3d",
		},
		Script_Step {
			name = "edges-all",
			ops = ops_of(allocator, Click{Target{kind = .Mode_All}}),
			settle = 3,
			check = check_edges_all,
			screenshot = "07-edges-all",
		},
		Script_Step {
			name = "resized",
			action = Resize_Window{{1024, 640}},
			settle = 6,
			check = check_resized,
			screenshot = "08-resized",
		},
	)
	return {name = "smoke", steps = steps[:]}
}

// The checks of the `smoke` script. Each runs between frames, so what it reads is what the last
// frame drew.

save_camera :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	env.saved_camera = env.app.camera
	return true, ""
}

// How many boxes a frame draws: a box for each box that the view shows. At the start those are the
// groups and the packages.
expected_boxes :: proc(app: ^App) -> int {
	count := 0
	for visible in app.state.shown.visible {
		count += 1 if visible else 0
	}
	return count
}

// The frame drew every box that the view shows, in the layout that the preset shows.
check_drawn :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.r.frame.drawn_boxes != expected_boxes(app) {
		return false, fmt.tprintf(
			"the frame drew %d boxes, want %d (the groups and the packages)",
			app.r.frame.drawn_boxes,
			expected_boxes(app),
		)
	}
	want := renderer.meaning_of(app.camera.preset)
	if app.r.frame.meaning != want {
		return false, fmt.tprintf(
			"the frame drew the layout %v, want %v",
			app.r.frame.meaning,
			want,
		)
	}
	return true, ""
}

// The whole layout (its extent) lies inside the view rectangle and fills most of it: the corners
// of the extent, projected with the camera of the last frame.
check_layout_framed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	extent := app.layouts[renderer.meaning_of(app.camera.preset)].extent
	projector := renderer.projector_make(app.raylib_camera, app.window)
	view_rect := app.rects.view
	centre := rect_centre(view_rect)
	half := (view_rect.max - view_rect.min) * 0.5
	worst := f32(0)
	for corner in 0 ..< 8 {
		// The layout's x and y are raylib's X and Z, and its z is raylib's Y.
		point := [3]f32 {
			extent.min.x if corner & 1 == 0 else extent.max.x,
			extent.min.z if corner & 4 == 0 else extent.max.z,
			extent.min.y if corner & 2 == 0 else extent.max.y,
		}
		pixel, _, in_front := renderer.project(&projector, point)
		if !in_front {
			return false, fmt.tprintf("the corner %v of the layout lies behind the camera", point)
		}
		share := max(abs(pixel.x - centre.x) / half.x, abs(pixel.y - centre.y) / half.y)
		if share > 1.01 {
			return false, fmt.tprintf(
				"the corner %v of the layout is at the pixel %v, outside the view %v to %v",
				point,
				pixel,
				view_rect.min,
				view_rect.max,
			)
		}
		worst = max(worst, share)
	}
	if worst < 0.85 {
		return false, fmt.tprintf("the layout fills only %.0f%% of the view", worst * 100)
	}
	return true, ""
}

check_overview_2d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.camera.preset != .Top_Down {
		return false, fmt.tprintf(
			"the camera starts in the preset %v, not Top_Down",
			app.camera.preset,
		)
	}
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	return check_layout_framed(env)
}

check_overview_3d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.camera.preset != .Orbit {
		return false, fmt.tprintf(
			"the switch in the panel left the preset %v, not Orbit",
			app.camera.preset,
		)
	}
	if abs(app.camera.yaw - renderer.GRAPH_YAW) > 1e-4 ||
	   abs(app.camera.pitch - renderer.GRAPH_PITCH) > 1e-4 {
		return false, fmt.tprintf(
			"the 3d view starts at yaw %v and pitch %v, not 45 and 35 degrees",
			app.camera.yaw,
			app.camera.pitch,
		)
	}
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	return check_layout_framed(env)
}

check_orbited :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	camera, saved := env.app.camera, env.saved_camera
	// 24 frames of 10 pixels to the right lower the yaw by 1.2 radians, and 24 frames of 2 pixels
	// down raise the pitch by 0.24.
	if camera.yaw > saved.yaw - 1.0 || camera.pitch < saved.pitch + 0.2 {
		return false, fmt.tprintf(
			"a drag to the right and down changed the yaw from %v to %v and the pitch from %v to %v",
			saved.yaw,
			camera.yaw,
			saved.pitch,
			camera.pitch,
		)
	}
	if camera.target != saved.target || camera.distance != saved.distance {
		return false, "the orbit moved the target or changed the distance"
	}
	if env.app.state.selection.kind != .None {
		return false, "a drag selected something"
	}
	return check_drawn(env)
}

check_panned :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	camera, saved := env.app.camera, env.saved_camera
	moved := camera.target - saved.target
	if moved.x * moved.x + moved.z * moved.z < 1 {
		return false, fmt.tprintf("a right drag moved the target by %v only", moved)
	}
	if moved.y != 0 ||
	   camera.yaw != saved.yaw ||
	   camera.pitch != saved.pitch ||
	   camera.distance != saved.distance {
		return false, "the pan changed more than the target in the ground plane"
	}
	return check_drawn(env)
}

check_camera_unchanged :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	if env.app.camera != env.saved_camera {
		return false, "the camera moved while the wheel turned over the panel"
	}
	return true, ""
}

check_zoomed :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	camera, saved := env.app.camera, env.saved_camera
	// Six steps of 1.1.
	want := saved.distance / 1.771561
	if abs(camera.distance - want) > 1e-3 * want {
		return false, fmt.tprintf(
			"six wheel steps changed the distance from %v to %v, want %v",
			saved.distance,
			camera.distance,
			want,
		)
	}
	if camera.target != saved.target || camera.yaw != saved.yaw || camera.pitch != saved.pitch {
		return false, "the zoom changed more than the distance"
	}
	return check_drawn(env)
}

check_f2_to_2d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.camera.preset != .Top_Down {
		return false, fmt.tprintf("F2 left the preset %v, not Top_Down", app.camera.preset)
	}
	if app.camera == env.saved_camera {
		return false, "F2 did not change the camera"
	}
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	// The camera is fitted again for the flat layout.
	return check_layout_framed(env)
}

check_f2_to_3d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.camera.preset != .Orbit {
		return false, fmt.tprintf("F2 left the preset %v, not Orbit", app.camera.preset)
	}
	// The orientation stays: the saved camera is the 2d one, which kept the 3d view's orientation.
	if app.camera.yaw != env.saved_camera.yaw || app.camera.pitch != env.saved_camera.pitch {
		return false, "F2 changed the orientation of the 3d view"
	}
	if passed, why := check_drawn(env); !passed {
		return false, why
	}
	return check_layout_framed(env)
}

// The frame draws a line for each imports aggregate that the view draws and whose two ends are two
// boxes. That is every imports edge of the snapshot with two packages at its ends, because the
// scripts keep the expansion of the start, where every imports edge is an aggregate of its own, but
// an edge of a package to itself is an aggregate with one box at both ends, and has no line.
// Counting the edges would count it.
check_edges_all :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.state.edge_mode != .All {
		return false, fmt.tprintf(
			"the click on the mode left the edge mode %v, not All",
			app.state.edge_mode,
		)
	}
	want := 0
	for a, i in app.state.aggregates {
		if a.kind == .Imports &&
		   app.state.aggregate_drawn[i] &&
		   a.target >= 0 &&
		   a.source != a.target {
			want += 1
		}
	}
	if app.r.frame.drawn_edges != want {
		return false, fmt.tprintf(
			"the frame drew %d lines, want the %d drawn imports aggregates with two ends",
			app.r.frame.drawn_edges,
			want,
		)
	}
	return check_drawn(env)
}

check_resized :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	window := [2]f32{f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}
	if app.window != window {
		return false, fmt.tprintf(
			"the last frame was drawn for the window %v, not %v",
			app.window,
			window,
		)
	}
	want := ui.window_rects(window)
	if app.rects != want {
		return false, fmt.tprintf("the rectangles of the window are %v, want %v", app.rects, want)
	}
	// The panels lie inside the window and fill the sides of the view.
	recorded := [3]struct {
		name:        string,
		got, wanted: renderer.Rect,
	} {
		{"left panel", app.panels.left, want.left},
		{"right panel", app.panels.right, want.right},
		{"status bar", app.panels.status, want.status},
	}
	for entry in recorded {
		got := entry.got
		if abs(got.min.x - entry.wanted.min.x) > 1 ||
		   abs(got.min.y - entry.wanted.min.y) > 1 ||
		   abs(got.max.x - entry.wanted.max.x) > 1 ||
		   abs(got.max.y - entry.wanted.max.y) > 1 {
			return false, fmt.tprintf(
				"the %s is %v to %v, want %v to %v",
				entry.name,
				got.min,
				got.max,
				entry.wanted.min,
				entry.wanted.max,
			)
		}
		if got.min.x < -1 ||
		   got.min.y < -1 ||
		   got.max.x > window.x + 1 ||
		   got.max.y > window.y + 1 {
			return false, fmt.tprintf(
				"the %s %v to %v lies outside the window %v",
				entry.name,
				got.min,
				got.max,
				window,
			)
		}
	}
	// The camera was fitted and not moved since, so it follows the window: the layout is framed in
	// the new view rectangle.
	if passed, why := check_layout_framed(env); !passed {
		return false, why
	}
	// The target is still at the centre of the view.
	projector := renderer.projector_make(app.raylib_camera, window)
	pixel, _, in_front := renderer.project(&projector, app.camera.target)
	centre := rect_centre(app.rects.view)
	if !in_front || abs(pixel.x - centre.x) > 0.5 || abs(pixel.y - centre.y) > 0.5 {
		return false, fmt.tprintf(
			"the target is at the pixel %v, not at the centre %v of the view",
			pixel,
			centre,
		)
	}
	return check_drawn(env)
}

// ---------------------------------------------------------------------------
// The `pick` script: hover, click, drag, and click on nothing, in 2D and in 3D, on the module
// package that the most module packages import (the first by ID on a tie).

// The module package that the most module packages import, and whether there is one that any
// module package imports.
pick_subject :: proc(g: ^graph.Graph) -> (node: i32, ok: bool) {
	most := 0
	for entry, i in g.snap.nodes {
		if entry.kind != .Package || entry.external {
			continue
		}
		importers := 0
		for importer in g.imports_in[i] {
			importers += 1 if !g.snap.nodes[importer].external else 0
		}
		if importers > most {
			node, most, ok = i32(i), importers, true
		}
	}
	return
}

script_pick :: proc(app: ^App, allocator := context.allocator) -> (script: Script, error: string) {
	subject, found := pick_subject(app.g)
	if !found {
		return {}, "--script pick needs an imports edge between module packages"
	}
	// The packages' boxes are the same in both layouts, so the box index is the same.
	flat_boxes := renderer.build_draw_boxes(app.g, app.layouts[.Flat], context.temp_allocator)
	box := renderer.node_box(flat_boxes, len(app.g.groups), subject)
	top := Target {
		kind  = .Box_Top,
		index = int(box),
	}
	corner := Target {
		kind = .Corner,
	}
	steps := make([dynamic]Script_Step, 0, 16, allocator)
	append(
		&steps,
		Script_Step {
			name = "reset-2d",
			action = reset_2d,
			settle = 3,
			check = check_reset,
			screenshot = "",
		},
		Script_Step {
			name = "hover-2d",
			ops = ops_of(allocator, Move_To{top}),
			settle = 3,
			check = check_hovered,
			screenshot = "10-pick-hover-2d",
		},
		Script_Step {
			name = "click-2d",
			action = save_camera,
			ops = ops_of(allocator, Click{top}),
			settle = 3,
			check = check_selected,
			screenshot = "11-pick-click-2d",
		},
		Script_Step {
			name = "click-nothing-2d",
			ops = ops_of(allocator, Click{corner}),
			settle = 3,
			check = check_cleared,
			screenshot = "12-pick-cleared-2d",
		},
		Script_Step {
			name = "drag-is-no-click-2d",
			action = save_camera,
			ops = ops_of(allocator, Drag_From{top, {6, 0}, 6, .Left}),
			settle = 3,
			check = check_dragged,
		},
		Script_Step{name = "reset-3d", action = reset_3d, settle = 3, check = check_reset},
		Script_Step {
			name = "hover-3d",
			ops = ops_of(allocator, Move_To{top}),
			settle = 3,
			check = check_hovered,
			screenshot = "13-pick-hover-3d",
		},
		Script_Step {
			name = "click-3d",
			action = save_camera,
			ops = ops_of(allocator, Click{top}),
			settle = 3,
			check = check_selected,
			screenshot = "14-pick-click-3d",
		},
		Script_Step {
			name = "click-nothing-3d",
			ops = ops_of(allocator, Click{corner}),
			settle = 3,
			check = check_cleared,
			screenshot = "15-pick-cleared-3d",
		},
	)
	return {name = "pick", steps = steps[:], subject = subject}, ""
}

// Puts the expansion back to the start's: every directory expanded and nothing else. Only the boxes
// that differ are changed, because each change makes the state's boxes and aggregates again.
reset_expansion :: proc(s: ^view.State) {
	for expanded, box in s.expanded {
		_, is_group := graph.box_group(s.g, i32(box))
		if expanded != is_group {
			view.set_expanded(s, i32(box), is_group)
		}
	}
}

// Back to the start of a view: the preset, no selection, the edge kind imports, the edge mode
// Module, nothing expanded below the directories, and the camera fitted to the whole layout.
reset_view :: proc(
	env: ^Script_Env,
	preset: renderer.Camera_Preset,
) -> (
	ok: bool,
	message: string,
) {
	app := env.app
	app.camera.preset = preset
	view.clear_selection(&app.state)
	view.set_edge_kind(&app.state, .Imports)
	view.set_edge_mode(&app.state, .Module)
	reset_expansion(&app.state)
	app.r.hovered = -1
	app.pointer = {}
	app_frame_selection(app)
	return true, ""
}

reset_2d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return reset_view(env, .Top_Down)
}

reset_3d :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	return reset_view(env, .Orbit)
}

check_reset :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.state.selection.kind != .None ||
	   app.state.edge_mode != .Module ||
	   app.state.edge_kind != .Imports {
		return false, fmt.tprintf(
			"the view is not reset: the selection is %v, the edge mode %v, and the edge kind %v",
			app.state.selection,
			app.state.edge_mode,
			app.state.edge_kind,
		)
	}
	for expanded, box in app.state.expanded {
		if _, is_group := graph.box_group(app.g, i32(box)); expanded != is_group {
			return false, fmt.tprintf(
				"the view is not reset: the box %d is expanded: %v",
				box,
				expanded,
			)
		}
	}
	return check_drawn(env)
}

// The box that the pointer is on is the subject's, and the status bar names the subject.
check_hovered :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	want := renderer.node_box(boxes, len(app.g.groups), env.subject)
	if app.r.hovered != want {
		return false, fmt.tprintf(
			"the pointer hovers the box %d, not the subject's box %d",
			app.r.hovered,
			want,
		)
	}
	id := app.g.snap.nodes[env.subject].id
	line := ui.ui_line(&app.panels.hover_line)
	if !strings.contains(line, id) || !strings.contains(line, "package") {
		return false, fmt.tprintf(
			"the status bar says %q about the hovered box, which does not name %q and its kind",
			line,
			id,
		)
	}
	return true, ""
}

// The click selected the subject, every role is what core/view says and what the graph's import
// lists say, and the frame drew the colors of the roles. A click does not move the camera.
check_selected :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	g := app.g
	state := &app.state
	if state.selection != (view.Selection{.Node, env.subject}) {
		return false, fmt.tprintf(
			"the click selected %v, not the package %d",
			state.selection,
			env.subject,
		)
	}
	if app.camera != env.saved_camera {
		return false, "a click in the view moved the camera"
	}
	// The roles, from the graph's import lists. In the edge mode Module the external packages
	// that the subject imports are not highlighted.
	for node, i in g.snap.nodes {
		if node.kind != .Package {
			continue
		}
		want := view.Role.None
		shown := !(state.edge_mode == .Module && node.external)
		switch {
		case i32(i) == env.subject:
			want = .Selected
		case shown && slice.contains(g.imports_in[env.subject], i32(i)):
			want = .In
		case shown && slice.contains(g.imports_out[env.subject], i32(i)):
			want = .Out
		}
		if state.node_role[i] != want {
			return false, fmt.tprintf(
				"the role of %s is %v, want %v",
				node.id,
				state.node_role[i],
				want,
			)
		}
	}
	// The colors that the frame drew follow the roles of core/view, and the three highlight
	// colors are on the subject and its neighbours.
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	for box, i in boxes {
		if !view.box_visible(state, i32(i)) {
			continue // a box that is not shown was not drawn
		}
		role := renderer.box_role(state, box)
		want := renderer.box_fill_color(box.class, role, true)
		if app.r.frame.fill[i] != want {
			return false, fmt.tprintf(
				"the box %d (%v) with the role %v was drawn %v, want %v",
				i,
				box.class,
				role,
				app.r.frame.fill[i],
				want,
			)
		}
	}
	subject_fill := app.r.frame.fill[renderer.node_box(boxes, len(g.groups), env.subject)]
	if subject_fill != renderer.COLOR_SELECTION {
		return false, fmt.tprintf(
			"the selected package was drawn %v, not magenta %v",
			subject_fill,
			renderer.COLOR_SELECTION,
		)
	}
	seen_out, seen_in := false, false
	for _, i in boxes {
		if !view.box_visible(state, i32(i)) {
			continue
		}
		seen_out ||= app.r.frame.fill[i] == renderer.COLOR_OUT
		seen_in ||= app.r.frame.fill[i] == renderer.COLOR_IN
	}
	if !seen_out && !seen_in {
		return false,
			"no box was drawn in the color of what the selection imports or of what imports it"
	}
	return true, ""
}

// Nothing is selected, and every box was drawn in the color of its class.
check_cleared :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.state.selection.kind != .None {
		return false, fmt.tprintf("a click on nothing left %v selected", app.state.selection)
	}
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	for box, i in boxes {
		if !view.box_visible(&app.state, i32(i)) {
			continue
		}
		if app.r.frame.fill[i] != renderer.BASE_COLORS[box.class] {
			return false, fmt.tprintf(
				"after clearing, the box %d (%v) was drawn %v, not its own color %v",
				i,
				box.class,
				app.r.frame.fill[i],
				renderer.BASE_COLORS[box.class],
			)
		}
	}
	return true, ""
}

// A press and a release more than a few pixels apart are a drag: nothing is selected, and the
// 2D camera panned.
check_dragged :: proc(env: ^Script_Env) -> (ok: bool, message: string) {
	app := env.app
	if app.state.selection.kind != .None {
		return false, fmt.tprintf("a drag selected %v", app.state.selection)
	}
	if app.camera.target == env.saved_camera.target {
		return false, "a left drag did not pan the 2d camera"
	}
	return true, ""
}

Runner_Status :: enum {
	Running,
	Finished,
	Failed,
}

Runner_Phase :: enum {
	Begin,
	Action,
	Input,
	Settle,
	Check,
	Capture,
}

Script_Runner :: struct {
	script:    Script,
	out_dir:   string, // Absolute
	step:      int,
	phase:     Runner_Phase,
	counter:   int, // Frames spent in the current phase
	pointer:   [2]f32, // Where the script left the pointer
	generated: [dynamic]renderer.Input_Frame, // The frames of the current step's ops
}

runner_make :: proc(script: Script, out_dir: string) -> Script_Runner {
	return {script = script, out_dir = out_dir, pointer = renderer.NO_POINTER}
}

// Call once per frame, before the camera update. It returns the input of this frame, and in
// capture_path (absolute) the file to write at the end of this frame. With .Finished the script
// is over and no frame is to be drawn. With .Failed it has said why on stderr.
runner_begin_frame :: proc(
	runner: ^Script_Runner,
	env: ^Script_Env,
) -> (
	input: renderer.Input_Frame,
	capture_path: string,
	status: Runner_Status,
) {
	for runner.step < len(runner.script.steps) {
		step := runner.script.steps[runner.step]
		switch runner.phase {
		case .Begin:
			if started, message := runner_start_action(step, env); !started {
				return {}, "", runner_fail(runner, message)
			}
			runner.phase = .Action
			runner.counter = 0
		case .Action:
			switch action_status, message := runner_poll_action(runner, step); action_status {
			case .Running:
				return runner_idle_frame(runner), "", .Running
			case .Failed:
				return {}, "", runner_fail(runner, message)
			case .Finished:
				clear(&runner.generated)
				if made, expand_message := expand_ops(
					step.ops,
					env,
					&runner.pointer,
					&runner.generated,
				); !made {
					return {}, "", runner_fail(runner, expand_message)
				}
				runner.phase = .Input
				runner.counter = 0
			}
		case .Input:
			if runner.counter < len(runner.generated) {
				runner.counter += 1
				frame := runner.generated[runner.counter - 1]
				runner.pointer = frame.mouse_pos
				return frame, "", .Running
			}
			runner.phase = .Settle
			runner.counter = 0
		case .Settle:
			if runner.counter < step.settle {
				runner.counter += 1
				return runner_idle_frame(runner), "", .Running
			}
			runner.phase = .Check
		case .Check:
			if step.check != nil {
				if passed, message := step.check(env); !passed {
					return {}, "", runner_fail(runner, message)
				}
			}
			runner.phase = .Capture
		case .Capture:
			if step.screenshot == "" {
				runner_finish_step(runner)
				continue
			}
			file := fmt.tprintf("%s.png", step.screenshot)
			path, join_error := os.join_path({runner.out_dir, file}, context.temp_allocator)
			if join_error != nil {
				return {}, "", runner_fail(runner, "the path of the screenshot could not be built")
			}
			return runner_idle_frame(runner), path, .Running
		}
	}
	return {}, "", .Finished
}

// A frame without input. The pointer stays where the script left it, so that nothing it hovers
// changes.
runner_idle_frame :: proc(runner: ^Script_Runner) -> renderer.Input_Frame {
	return {mouse_pos = runner.pointer}
}

// Call at the end of a frame in which runner_begin_frame asked for a capture, once the file is
// written. It finishes the step.
runner_end_frame :: proc(runner: ^Script_Runner) {
	if runner.phase == .Capture && runner.step < len(runner.script.steps) {
		runner_finish_step(runner)
	}
}

runner_finish_step :: proc(runner: ^Script_Runner) {
	fmt.eprintfln("script: %s ok", runner.script.steps[runner.step].name)
	runner.step += 1
	runner.phase = .Begin
	runner.counter = 0
}

runner_fail :: proc(runner: ^Script_Runner, message: string) -> Runner_Status {
	fmt.eprintfln("script: %s failed: %s", runner.script.steps[runner.step].name, message)
	return .Failed
}

runner_start_action :: proc(step: Script_Step, env: ^Script_Env) -> (ok: bool, message: string) {
	switch action in step.action {
	case nil:
	case Resize_Window:
		rl.SetWindowSize(action.size.x, action.size.y)
	case Script_Proc:
		return action(env)
	}
	return true, ""
}

// Called once per frame until it stops returning .Running.
runner_poll_action :: proc(runner: ^Script_Runner, step: Script_Step) -> (Runner_Status, string) {
	resize, is_resize := step.action.(Resize_Window)
	if !is_resize {
		return .Finished, ""
	}
	width, height := rl.GetScreenWidth(), rl.GetScreenHeight()
	if width == resize.size.x && height == resize.size.y {
		fmt.eprintfln(
			"script: %s: the window reports %dx%d after %d frames",
			step.name,
			width,
			height,
			runner.counter,
		)
		return .Finished, ""
	}
	runner.counter += 1
	if runner.counter >= RESIZE_WAIT_FRAMES {
		message := fmt.tprintf(
			"the window is %dx%d after %d frames, not the requested %dx%d",
			width,
			height,
			runner.counter,
			resize.size.x,
			resize.size.y,
		)
		return .Failed, message
	}
	return .Running, ""
}

// Turn the operations into frames. pointer is where the pointer is, and where it ends up.
expand_ops :: proc(
	ops: []Input_Op,
	env: ^Script_Env,
	pointer: ^[2]f32,
	frames: ^[dynamic]renderer.Input_Frame,
) -> (
	ok: bool,
	message: string,
) {
	for op in ops {
		point := pointer^
		if target, has_target := op_target(op); has_target {
			resolved: bool
			point, resolved, message = resolve_target(env, target)
			if !resolved {
				return false, message
			}
		}
		switch operation in op {
		case Move_To:
			append(frames, renderer.Input_Frame{mouse_pos = point})
			pointer^ = point
		case Click:
			append(frames, renderer.Input_Frame{mouse_pos = point})
			append(
				frames,
				renderer.Input_Frame {
					mouse_pos = point,
					buttons_down = {.Left},
					buttons_pressed = {.Left},
				},
			)
			append(frames, renderer.Input_Frame{mouse_pos = point, buttons_released = {.Left}})
			pointer^ = point
		case Double_Click:
			append(frames, renderer.Input_Frame{mouse_pos = point})
			for _ in 0 ..< 2 {
				append(
					frames,
					renderer.Input_Frame {
						mouse_pos = point,
						buttons_down = {.Left},
						buttons_pressed = {.Left},
					},
				)
				append(frames, renderer.Input_Frame{mouse_pos = point, buttons_released = {.Left}})
			}
			pointer^ = point
		case Type_Text:
			for character in operation.text {
				frame := renderer.Input_Frame {
					mouse_pos   = point,
					typed_count = 1,
				}
				frame.typed[0] = character
				append(frames, frame)
			}
		case Press_Key:
			append(frames, renderer.Input_Frame{mouse_pos = point, keys_pressed = {operation.key}})
			append(
				frames,
				renderer.Input_Frame{mouse_pos = point, keys_released = {operation.key}},
			)
		case Wheel_At:
			for _ in 0 ..< operation.count {
				append(
					frames,
					renderer.Input_Frame{mouse_pos = point, wheel = {0, operation.amount}},
				)
			}
			pointer^ = point
		case Drag_From:
			button := operation.button
			position := point
			append(
				frames,
				renderer.Input_Frame {
					mouse_pos = position,
					buttons_down = {button},
					buttons_pressed = {button},
				},
			)
			for _ in 0 ..< operation.count {
				position += operation.delta
				append(
					frames,
					renderer.Input_Frame {
						mouse_pos = position,
						mouse_delta = operation.delta,
						buttons_down = {button},
					},
				)
			}
			append(frames, renderer.Input_Frame{mouse_pos = position, buttons_released = {button}})
			pointer^ = position
		}
	}
	return true, ""
}

// The target of an operation that moves the pointer to one.
op_target :: proc(op: Input_Op) -> (target: Target, ok: bool) {
	switch operation in op {
	case Move_To:
		return operation.target, true
	case Click:
		return operation.target, true
	case Double_Click:
		return operation.target, true
	case Wheel_At:
		return operation.target, true
	case Drag_From:
		return operation.target, true
	case Type_Text, Press_Key:
	}
	return {}, false
}

// The middle of a rectangle.
rect_centre :: proc(rect: renderer.Rect) -> [2]f32 {
	return (rect.min + rect.max) * 0.5
}

// The grid that the `bench` script moves the pointer over: GRID_COLUMNS by GRID_ROWS cells.
GRID_COLUMNS :: 10
GRID_ROWS :: 6
GRID_POINTS :: GRID_COLUMNS * GRID_ROWS

// The centre of the cell `index` of the grid over a rectangle, row by row: the cells 0 to 9 are the
// first row, from the left.
grid_point :: proc(rect: renderer.Rect, index: int) -> [2]f32 {
	column, row := index % GRID_COLUMNS, index / GRID_COLUMNS
	cell := (rect.max - rect.min) / [2]f32{GRID_COLUMNS, GRID_ROWS}
	return rect.min + [2]f32{f32(column) + 0.5, f32(row) + 0.5} * cell
}

// The window position of a target, from what the app and the panels recorded in the last frame.
resolve_target :: proc(
	env: ^Script_Env,
	target: Target,
) -> (
	point: [2]f32,
	ok: bool,
	message: string,
) {
	app := env.app
	switch target.kind {
	case .Point:
		return target.point, true, ""
	case .Corner:
		return {app.rects.view.min.x + 6, app.rects.view.max.y - 6}, true, ""
	case .View_Centre:
		return rect_centre(app.rects.view), true, ""
	case .View_Grid:
		if target.index < 0 || target.index >= GRID_POINTS {
			return {}, false, fmt.tprintf("the grid of the view has no point %d", target.index)
		}
		return grid_point(app.rects.view, target.index), true, ""
	case .Switch_2d:
		return rect_centre(app.panels.switch_2d), true, ""
	case .Switch_3d:
		return rect_centre(app.panels.switch_3d), true, ""
	case .Kind_Imports:
		if app.panels.kind_imports == {} {
			return {}, false, "the panel recorded no button for the edge kind imports"
		}
		return rect_centre(app.panels.kind_imports), true, ""
	case .Kind_Calls:
		if app.panels.kind_calls == {} {
			return {}, false, "the panel recorded no button for the edge kind calls"
		}
		return rect_centre(app.panels.kind_calls), true, ""
	case .Mode_All:
		return rect_centre(app.panels.mode_all), true, ""
	case .Left_Panel:
		return rect_centre(app.panels.left), true, ""
	case .Box_Top:
		return box_top_point(app, target.index)
	case .Search_Input:
		if app.panels.search_input == {} {
			return {}, false, "the panel recorded no search input"
		}
		return rect_centre(app.panels.search_input), true, ""
	case .Result:
		row, found := recorded_row(app.panels.results[:], i32(target.index))
		if !found {
			return {}, false, fmt.tprintf("the panel drew no search result %d", target.index)
		}
		return rect_centre(row.rect), true, ""
	case .Result_Of_Node:
		results := app.panels.search.results
		for node, i in results {
			if int(node) != target.index {
				continue
			}
			row, found := recorded_row(app.panels.results[:], i32(i))
			if !found {
				return {}, false, fmt.tprintf("the panel drew no row for the result %d of the node", i)
			}
			return rect_centre(row.rect), true, ""
		}
		return {}, false, fmt.tprintf("the node %d is not among the %d search results", target.index, len(results))
	case .Tree_Node:
		return tree_target(app, .Node, i32(target.index), false)
	case .Tree_Node_Arrow:
		return tree_target(app, .Node, i32(target.index), true)
	case .Tree_Group:
		return tree_target(app, .Group, i32(target.index), false)
	case .Tree_Group_Arrow:
		return tree_target(app, .Group, i32(target.index), true)
	case .Detail_Entry:
		return detail_target(app, .Entry, target.index, false)
	case .Detail_Entry_Arrow:
		return detail_target(app, .Entry, target.index, true)
	case .Detail_Aggregated_Arrow:
		// The first entry of an aggregate with a box at its other end, which the details show for
		// a box that stands for hidden nodes.
		n := 0
		for row in app.panels.details.rows {
			if row.kind != .Entry {
				continue
			}
			entry := app.panels.details.sections[row.section].entries[row.entry]
			if entry.aggregate >= 0 && (entry.other >= 0 || entry.other_group >= 0) {
				return detail_target(app, .Entry, n, true)
			}
			n += 1
		}
		return {}, false, "the details have no entry of an aggregate with another box at its end"
	case .Detail_Member:
		return detail_target(app, .Member, target.index, false)
	case .Detail_Fact:
		row, found := recorded_row(app.panels.fact_rows[:], i32(target.index))
		if !found {
			return {}, false, fmt.tprintf("the panel drew no linking fact %d", target.index)
		}
		return rect_centre(row.rect), true, ""
	case .Tab_Selection:
		if app.panels.tab_selection == {} {
			return {}, false, "the panel recorded no Selection tab"
		}
		return rect_centre(app.panels.tab_selection), true, ""
	case .Tab_Snapshot:
		if app.panels.tab_snapshot == {} {
			return {}, false, "the panel recorded no Snapshot tab"
		}
		return rect_centre(app.panels.tab_snapshot), true, ""
	case .Hops:
		if target.index < view.HOPS_MIN ||
		   target.index > view.HOPS_MAX ||
		   app.panels.hops[target.index] == {} {
			return {}, false, fmt.tprintf("the panel recorded no button for %d hops", target.index)
		}
		return rect_centre(app.panels.hops[target.index]), true, ""
	case .Right_Panel:
		return rect_centre(app.panels.right), true, ""
	}
	return {}, false, "unknown target"
}

// The rectangle that a list recorded for a row, when that row was drawn.
recorded_row :: proc(rows: []ui.Row_Rect, row: i32) -> (found: ui.Row_Rect, ok: bool) {
	for entry in rows {
		if entry.row == row {
			return entry, true
		}
	}
	return {}, false
}

// The n-th row of a kind in the details of the selection.
nth_detail_row :: proc(d: ^view.Details, kind: view.Detail_Row_Kind, n: int) -> int {
	count := 0
	for row, i in d.rows {
		if row.kind == kind {
			if count == n {
				return i
			}
			count += 1
		}
	}
	return -1
}

// The middle of the n-th entry or member row of the details as the last frame drew it, or the
// arrow of the entry's row.
detail_target :: proc(
	app: ^App,
	kind: view.Detail_Row_Kind,
	n: int,
	arrow: bool,
) -> (
	point: [2]f32,
	ok: bool,
	message: string,
) {
	row := nth_detail_row(&app.panels.details, kind, n)
	if row < 0 {
		return {}, false, fmt.tprintf("the details have no %v row %d", kind, n)
	}
	drawn, found := recorded_row(app.panels.detail_rows[:], i32(row))
	if !found {
		return {}, false, fmt.tprintf("the panel drew no row %d of the details", row)
	}
	if arrow {
		if drawn.arrow == {} {
			return {}, false, fmt.tprintf("the row %d of the details recorded no arrow", row)
		}
		return drawn.arrow, true, ""
	}
	return rect_centre(drawn.rect), true, ""
}

// The middle of the row of a node or a group in the project tree, or its arrow, as the last frame
// drew it. The row has to be visible: its groups open, and inside the panel.
tree_target :: proc(
	app: ^App,
	kind: view.Row_Kind,
	index: i32,
	arrow: bool,
) -> (
	point: [2]f32,
	ok: bool,
	message: string,
) {
	row := view.tree_row_of(&app.panels.tree, kind, index)
	what := "node" if kind == .Node else "group"
	if row < 0 {
		return {}, false, fmt.tprintf("the tree has no row for the %s %d: a row above it is closed", what, index)
	}
	drawn, found := recorded_row(app.panels.tree_rows[:], row)
	if !found {
		return {}, false, fmt.tprintf("the panel drew no tree row for the %s %d (row %d)", what, index, row)
	}
	if arrow {
		if drawn.arrow == {} {
			return {}, false, fmt.tprintf("the tree row %d recorded no arrow", row)
		}
		return drawn.arrow, true, ""
	}
	return rect_centre(drawn.rect), true, ""
}

// A point of the top of a box that picks that box in the last frame's view: the middle of the top
// face if it is not hidden, else the first of a grid of points that is not.
box_top_point :: proc(app: ^App, box_index: int) -> (point: [2]f32, ok: bool, message: string) {
	boxes := app.r.boxes[renderer.meaning_of(app.camera.preset)]
	if box_index < 0 || box_index >= len(boxes) {
		return {}, false, fmt.tprintf("the view has no box %d", box_index)
	}
	box := boxes[box_index]
	projector := renderer.projector_make(app.raylib_camera, app.window)
	grid := [?]f32{0.5, 0.25, 0.75, 0.1, 0.9}
	for fraction_x in grid {
		for fraction_z in grid {
			top := [3]f32 {
				box.min.x + fraction_x * (box.max.x - box.min.x),
				box.max.y,
				box.min.z + fraction_z * (box.max.z - box.min.z),
			}
			screen, _, in_front := renderer.project(&projector, top)
			if !in_front {
				continue
			}
			if screen.x < app.rects.view.min.x ||
			   screen.x > app.rects.view.max.x ||
			   screen.y < app.rects.view.min.y ||
			   screen.y > app.rects.view.max.y {
				continue
			}
			origin, direction := renderer.screen_ray(&projector, screen)
			if renderer.pick_box(boxes, origin, direction, app.state.shown.visible) ==
			   i32(box_index) {
				return screen, true, ""
			}
		}
	}
	return {}, false, fmt.tprintf("no point of the top of box %d is visible in the view", box_index)
}
