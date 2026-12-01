package main

import "../renderer"
import "../ui"
import "core:testing"

// The parts of the window: the view between the panels, above the status bar. These tests open no
// window. They live in this package because the packages that the viewer's verification runs `odin
// test` on are core/view, core/renderer, and core/yggdra.

@(private = "file")
rect :: proc(x0, y0, x1, y1: f32) -> renderer.Rect {
	return {{x0, y0}, {x1, y1}}
}

@(private = "file")
area :: proc(r: renderer.Rect) -> f32 {
	return (r.max.x - r.min.x) * (r.max.y - r.min.y)
}

@(private = "file")
overlap :: proc(a, b: renderer.Rect) -> f32 {
	width := min(a.max.x, b.max.x) - max(a.min.x, b.min.x)
	height := min(a.max.y, b.max.y) - max(a.min.y, b.min.y)
	return max(width, 0) * max(height, 0)
}

@(test)
test_the_view_lies_between_the_panels_above_the_status_bar :: proc(t: ^testing.T) {
	rects := ui.window_rects({1280, 800})
	testing.expect_value(t, rects.view, rect(280, 0, 960, 776))
	testing.expect_value(t, rects.left, rect(0, 0, 280, 776))
	testing.expect_value(t, rects.right, rect(960, 0, 1280, 776))
	testing.expect_value(t, rects.status, rect(0, 776, 1280, 800))
	testing.expect_value(t, ui.view_rect({1280, 800}), rect(280, 0, 960, 776))

	small := ui.window_rects({1024, 640})
	testing.expect_value(t, small.view, rect(280, 0, 704, 616))
	testing.expect_value(t, small.left, rect(0, 0, 280, 616))
	testing.expect_value(t, small.right, rect(704, 0, 1024, 616))
	testing.expect_value(t, small.status, rect(0, 616, 1024, 640))
	testing.expect_value(t, ui.view_rect({1024, 640}), rect(280, 0, 704, 616))
}

@(test)
test_the_parts_tile_the_window_at_every_size :: proc(t: ^testing.T) {
	sizes := [?][2]f32 {
		{64, 64},
		{100, 700},
		{300, 300},
		{599, 400},
		{600, 400},
		{601, 400},
		{602, 64},
		{800, 600},
		{1024, 640},
		{1280, 800},
		{1920, 1200},
		{5000, 64},
		{16384, 16384},
		{1000.5, 777.25},
	}
	for window in sizes {
		rects := ui.window_rects(window)
		parts := [4]renderer.Rect{rects.view, rects.left, rects.right, rects.status}
		total := f32(0)
		for part, i in parts {
			total += area(part)
			testing.expectf(
				t,
				part.min.x >= 0 &&
				part.min.y >= 0 &&
				part.max.x <= window.x &&
				part.max.y <= window.y,
				"window %v: part %d %v is not inside the window",
				window,
				i,
				part,
			)
			testing.expectf(
				t,
				part.max.x >= part.min.x && part.max.y >= part.min.y,
				"window %v: part %d %v is inverted",
				window,
				i,
				part,
			)
			for other in parts[i + 1:] {
				testing.expectf(
					t,
					overlap(part, other) <= 1e-3,
					"window %v: %v and %v overlap",
					window,
					part,
					other,
				)
			}
		}
		// Together they cover the window.
		testing.expectf(
			t,
			abs(total - window.x * window.y) <= 1e-4 * window.x * window.y,
			"window %v: the parts cover %v of %v",
			window,
			total,
			window.x * window.y,
		)
		// The view is never empty, so that the camera has something to frame.
		testing.expectf(
			t,
			rects.view.max.x - rects.view.min.x >= 0.999 &&
			rects.view.max.y - rects.view.min.y >= 0.999,
			"window %v: the view %v is empty",
			window,
			rects.view,
		)
		testing.expect_value(t, ui.view_rect(window), rects.view)
		// The panels touch the view and the window's edges.
		testing.expect_value(t, rects.left.min, [2]f32{0, 0})
		testing.expect_value(t, rects.right.max.x, window.x)
		testing.expect_value(t, rects.status.max, window)
		testing.expect_value(t, rects.status.min.x, f32(0))
		testing.expect_value(t, rects.view.min.x, rects.left.max.x)
		testing.expect_value(t, rects.view.max.x, rects.right.min.x)
		testing.expect_value(t, rects.view.max.y, rects.status.min.y)
		// A window that has room has the panels' own sizes.
		if window.x >= ui.LEFT_PANEL_WIDTH + ui.RIGHT_PANEL_WIDTH + 1 {
			testing.expect_value(t, rects.left.max.x, f32(ui.LEFT_PANEL_WIDTH))
			testing.expect_value(t, rects.right.min.x, window.x - ui.RIGHT_PANEL_WIDTH)
		}
		if window.y >= ui.STATUS_BAR_HEIGHT + 1 {
			testing.expect_value(t, rects.status.min.y, window.y - ui.STATUS_BAR_HEIGHT)
		}
	}
}
