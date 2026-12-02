package renderer

import "core:math"

// A uniform grid over the rectangles that place_labels has placed, so that the test for an overlap
// looks at the rectangles near the one that it tests and not at every one that was placed.
//
// A rectangle is in every cell that its closed extent touches, and a rectangle that is tested looks
// at every cell that its own extent touches. The cell of a coordinate never decreases as the
// coordinate grows, so two rectangles that overlap, which is to say that their extents share more
// than an edge, share a cell, and the exact test, the same comparisons as the test over every
// rectangle, then finds them. A rectangle that touches only along an edge may share a cell too, and
// the exact test says that it does not overlap. So the answer is the answer of the test over every
// rectangle, whatever the size of the cells.
//
// That holds for rectangles of finite numbers that do not end before they start; label_grid_make
// makes no grid for a set of candidates with another.

// The side of a cell in pixels: about a line high, and a few cells wide for a name.
LABEL_GRID_CELL :: 32
// The most cells of a grid. A set of candidates that needs more (names far from the screen, in a
// view that is zoomed far into a header band) is not given a grid.
LABEL_GRID_MAX_CELLS :: 1 << 20
// The room above and below the candidates that the grid has for the places that a forced name is
// moved to, up to three lines. A rectangle that lies outside the grid is in the cell at its edge, so
// this only keeps those rectangles apart; the answer does not depend on it.
LABEL_GRID_ROOM :: 3 * LABEL_LINE_HEIGHT

// A rectangle in one cell: the cells chain their rectangles.
Label_Grid_Entry :: struct {
	rect: i32, // the index in the grid's rectangles
	next: i32, // the entry that was put in the cell before this one, or -1
}

Label_Grid :: struct {
	x0, y0:     f32, // the top left corner of the first cell
	cols, rows: int,
	head:       []i32, // per cell, row by row: its last entry, or -1
	entries:    [dynamic]Label_Grid_Entry,
	rects:      [dynamic]Label_Rect, // the rectangles that were put in, in the order they were put in
}

// Whether a rectangle is made of finite numbers and does not end before it starts. Written so that
// a NaN fails a comparison.
@(private = "file")
label_rect_is_regular :: proc(r: Label_Rect) -> bool {
	return(
		r.x0 >= -max(f32) &&
		r.x0 <= r.x1 &&
		r.x1 <= max(f32) &&
		r.y0 >= -max(f32) &&
		r.y0 <= r.y1 &&
		r.y1 <= max(f32) \
	)
}

// The grid for the rectangles of these candidates and the places that a forced one may be moved to.
// ok is false, and there is no grid, when there is no candidate, when a rectangle is not regular
// (a coordinate is not finite, or it ends before it starts), or when the grid would have more than
// LABEL_GRID_MAX_CELLS cells: place_labels then tests every rectangle, which is the answer by
// definition. The memory comes from the allocator and is not freed by anything: pass an arena.
label_grid_make :: proc(
	candidates: []Label_Candidate,
	allocator := context.allocator,
) -> (
	grid: Label_Grid,
	ok: bool,
) {
	if len(candidates) == 0 {
		return {}, false
	}
	low := [2]f32{max(f32), max(f32)}
	high := [2]f32{-max(f32), -max(f32)}
	for c in candidates {
		if !label_rect_is_regular(c.rect) {
			return {}, false
		}
		low.x = min(low.x, c.rect.x0)
		low.y = min(low.y, c.rect.y0)
		high.x = max(high.x, c.rect.x1)
		high.y = max(high.y, c.rect.y1)
	}
	low.y -= LABEL_GRID_ROOM
	high.y += LABEL_GRID_ROOM

	// The size in cells, in a float that holds the span of any two floats, so that nothing is cast
	// before it is known to be small.
	cols := math.floor((f64(high.x) - f64(low.x)) / LABEL_GRID_CELL) + 1
	rows := math.floor((f64(high.y) - f64(low.y)) / LABEL_GRID_CELL) + 1
	if !(cols * rows <= LABEL_GRID_MAX_CELLS) {
		return {}, false
	}
	grid = Label_Grid {
		x0      = low.x,
		y0      = low.y,
		cols    = int(cols),
		rows    = int(rows),
		head    = make([]i32, int(cols) * int(rows), allocator),
		entries = make([dynamic]Label_Grid_Entry, 0, 256, allocator),
		rects   = make([dynamic]Label_Rect, 0, 64, allocator),
	}
	for &h in grid.head {
		h = -1
	}
	return grid, true
}

// The column or the row of a coordinate: the cell it lies in, or the cell at the edge of the grid
// when it lies outside, which keeps the cell from decreasing as the coordinate grows.
@(private = "file")
label_grid_index :: proc(v, origin: f32, count: int) -> int {
	return int(clamp((v - origin) / LABEL_GRID_CELL, 0, f32(count - 1)))
}

// The cells that a rectangle touches: the columns x0 to x1 and the rows y0 to y1, all inside the grid.
@(private = "file")
label_grid_cells :: proc(grid: ^Label_Grid, rect: Label_Rect) -> (x0, y0, x1, y1: int) {
	x0 = label_grid_index(rect.x0, grid.x0, grid.cols)
	x1 = label_grid_index(rect.x1, grid.x0, grid.cols)
	y0 = label_grid_index(rect.y0, grid.y0, grid.rows)
	y1 = label_grid_index(rect.y1, grid.y0, grid.rows)
	return
}

// Puts a rectangle in every cell that it touches. The rectangle is regular, and it may lie
// anywhere.
label_grid_insert :: proc(grid: ^Label_Grid, rect: Label_Rect) {
	append(&grid.rects, rect)
	index := i32(len(grid.rects) - 1)
	x0, y0, x1, y1 := label_grid_cells(grid, rect)
	for cy in y0 ..= y1 {
		for cx in x0 ..= x1 {
			cell := cy * grid.cols + cx
			append(&grid.entries, Label_Grid_Entry{rect = index, next = grid.head[cell]})
			grid.head[cell] = i32(len(grid.entries) - 1)
		}
	}
}

// Whether a rectangle overlaps one that was put in: the clash test, which compares an overlap as
// the comparisons of place_labels do, among the rectangles of the cells that this one touches. The
// rectangle is regular, and it may lie anywhere.
label_grid_clash :: proc(grid: ^Label_Grid, rect: Label_Rect) -> bool {
	x0, y0, x1, y1 := label_grid_cells(grid, rect)
	for cy in y0 ..= y1 {
		for cx in x0 ..= x1 {
			for e := grid.head[cy * grid.cols + cx]; e >= 0; e = grid.entries[e].next {
				other := grid.rects[grid.entries[e].rect]
				if rect.x0 < other.x1 &&
				   other.x0 < rect.x1 &&
				   rect.y0 < other.y1 &&
				   other.y0 < rect.y1 {
					return true
				}
			}
		}
	}
	return false
}
