package corecheck

import "core:slice"
import "core:testing"

// The tests of the table of packages: how docs/core.md is read, and each `table` finding. A row
// that has a finding about its shape or its package cell is dropped, so a test that does not want
// the package-without-row finding of the dropped row gives the tree no source.

// A source that matches the row `core/a` with no imports and no window libraries.
SOURCE_A :: Source {
	path = "core/a/a.odin",
	text = "package a\n",
}

MISSING_HEADER ::
	"docs/core.md: table: the table of packages is missing: no line reads " + PACKAGES_HEADER

expect_row :: proc(
	t: ^testing.T,
	row: Package_Row,
	line: int,
	dir: string,
	imports: []string,
	windows: Window_Set,
	loc := #caller_location,
) {
	testing.expect_value(t, row.line, line, loc = loc)
	testing.expect_value(t, row.dir, dir, loc = loc)
	testing.expectf(
		t,
		slice.equal(row.imports, imports),
		"the imports of %s are %v, want %v",
		dir,
		row.imports,
		imports,
		loc = loc,
	)
	testing.expect_value(t, row.windows, windows, loc = loc)
}

@(test)
test_a_valid_table_gives_its_rows :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text :=
		TABLE_START +
		"| `core/snapshot` | Reads | none | none |\n" +
		"| `core/graph` | Indexes | `snapshot` | none |\n" +
		"| `core/renderer` | Draws | `vendor:raylib`, `system:raylib`, `graph` | raylib |\n" +
		"| `core/ui` | Panels | `vendor:raylib`, `third_party/odin-imgui` | raylib, Dear ImGui |\n"
	findings: [dynamic]Finding
	rows, readable := parse_packages_table(text, &findings)
	testing.expect(t, readable, "the table was not found")
	testing.expect_value(t, len(findings), 0)
	if !testing.expect_value(t, len(rows), 4) {
		return
	}
	expect_row(t, rows[0], 3, "core/snapshot", {}, {})
	expect_row(t, rows[1], 4, "core/graph", {"core/snapshot"}, {})
	expect_row(
		t,
		rows[2],
		5,
		"core/renderer",
		{"vendor:raylib", "system:raylib", "core/graph"},
		{.Raylib},
	)
	expect_row(
		t,
		rows[3],
		6,
		"core/ui",
		{"vendor:raylib", "third_party/odin-imgui"},
		{.Raylib, .Dear_ImGui},
	)
}

@(test)
test_the_table_ends_at_the_first_line_that_is_not_a_row :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text :=
		"# Packages\n\nSome prose.\n\n" +
		TABLE_START +
		"| `core/a` | R | none | none |\n" +
		"\n" +
		"| `core/b` | R | none | none |\n" +
		"- A bullet.\n"
	findings: [dynamic]Finding
	rows, readable := parse_packages_table(text, &findings)
	testing.expect(t, readable, "the table was not found")
	testing.expect_value(t, len(findings), 0)
	if !testing.expect_value(t, len(rows), 1) {
		return
	}
	expect_row(t, rows[0], 7, "core/a", {}, {})
}

@(test)
test_a_table_with_carriage_returns_is_read :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text :=
		PACKAGES_HEADER + "\r\n| --- | --- | --- | --- |\r\n| `core/a` | R | `b` | raylib |\r\n"
	findings: [dynamic]Finding
	rows, readable := parse_packages_table(text, &findings)
	testing.expect(t, readable, "the table was not found")
	testing.expect_value(t, len(findings), 0)
	if !testing.expect_value(t, len(rows), 1) {
		return
	}
	expect_row(t, rows[0], 3, "core/a", {"core/b"}, {.Raylib})
}

@(test)
test_a_missing_table_is_the_only_finding :: proc(t: ^testing.T) {
	// The old header has no Window libraries column. The rules do not run, so the source that
	// has no row and the import that is not listed are not reported.
	text := "# Packages\n\n| Package | Responsibility | Imports |\n| --- | --- | --- |\n| `core/a` | R | none |\n"
	expect_findings(
		t,
		fixture(text, Source{path = "core/b/b.odin", text = "package b\n\nimport \"../c\"\n"}),
		{MISSING_HEADER},
	)
	expect_findings(t, fixture(""), {MISSING_HEADER})
}

@(test)
test_a_header_that_differs_only_in_trailing_spaces_is_found :: proc(t: ^testing.T) {
	text := PACKAGES_HEADER + "  \n| --- | --- | --- | --- |\n| `core/a` | R | none | none |\n"
	expect_findings(t, fixture(text, SOURCE_A), {})
}

@(test)
test_a_table_without_its_separator_is_not_read :: proc(t: ^testing.T) {
	separator_line := "docs/core.md:2: table: the line after the header of the table of packages is not its separator"
	// A row in place of the separator.
	text := PACKAGES_HEADER + "\n| `core/a` | R | none | none |\n"
	expect_findings(t, fixture(text, SOURCE_A), {separator_line})
	// Nothing after the header.
	expect_findings(t, fixture(PACKAGES_HEADER + "\n"), {separator_line})
	expect_findings(
		t,
		fixture("Some prose.\n\n" + PACKAGES_HEADER + "\nnot a separator\n"),
		{
			"docs/core.md:4: table: the line after the header of the table of packages is not its separator",
		},
	)
}

@(test)
test_a_row_with_the_wrong_number_of_cells_is_dropped :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | none |\n" + "| `core/b` | R | none | none | none |\n"
	expect_findings(
		t,
		fixture(text),
		{
			"docs/core.md:3: table: the row has 3 cells, not 4",
			"docs/core.md:4: table: the row has 5 cells, not 4",
		},
	)
	// The dropped row of a package that exists leaves the package without a row.
	expect_findings(
		t,
		fixture(TABLE_START + "| `core/a` | R | none |\n", SOURCE_A),
		{
			"core/a: package-without-row: core/a has no row in the table of packages of docs/core.md",
			"docs/core.md:3: table: the row has 3 cells, not 4",
		},
	)
}

@(test)
test_an_escaped_pipe_does_not_split_a_cell :: proc(t: ^testing.T) {
	// Markdown writes a pipe inside a cell as a backslash and a pipe. The cell keeps it as written.
	text := TABLE_START + "| `core/a` | reads 2d\\|3d | none | none |\n"
	expect_findings(t, fixture(text, SOURCE_A), {})

	context.allocator = context.temp_allocator
	findings: [dynamic]Finding
	rows, readable := parse_packages_table(text, &findings)
	testing.expect(t, readable, "the table was not found")
	testing.expect_value(t, len(findings), 0)
	if testing.expect_value(t, len(rows), 1) {
		expect_row(t, rows[0], 3, "core/a", {}, {})
	}

	// Several escaped pipes in one cell, and one in a cell that is not the second.
	text = TABLE_START + "| `core/a` | a\\|b\\|c | none | none |\n"
	expect_findings(t, fixture(text, SOURCE_A), {})
	text = TABLE_START + "| `core/a` | R | none | raylib\\|Dear ImGui |\n"
	expect_findings(
		t,
		fixture(text, SOURCE_A),
		{
			"docs/core.md:3: table: the Window libraries of core/a: raylib\\|Dear ImGui is not raylib or Dear ImGui",
		},
	)
}

@(test)
test_a_trailing_pipe_that_is_escaped_does_not_end_the_row :: proc(t: ^testing.T) {
	// The last pipe belongs to the last cell, so the row has four cells and no closing pipe.
	text := TABLE_START + "| `core/a` | R | none | none\\|\n"
	expect_findings(
		t,
		fixture(text, SOURCE_A),
		{
			"docs/core.md:3: table: the Window libraries of core/a: none\\| is not raylib or Dear ImGui",
		},
	)
}

@(test)
test_a_package_cell_must_be_one_backticked_directory_under_core :: proc(t: ^testing.T) {
	text :=
		TABLE_START +
		"| `graph` | R | none | none |\n" +
		"| core/b | R | none | none |\n" +
		"| `core/` | R | none | none |\n" +
		"| `core/c` and `core/d` | R | none | none |\n" +
		"| `core/../e` | R | none | none |\n" +
		"|  | R | none | none |\n"
	expect_findings(
		t,
		fixture(text),
		{
			"docs/core.md:3: table: the package cell `graph` is not one backticked directory under core/",
			"docs/core.md:4: table: the package cell core/b is not one backticked directory under core/",
			"docs/core.md:5: table: the package cell `core/` is not one backticked directory under core/",
			"docs/core.md:6: table: the package cell `core/c` and `core/d` is not one backticked directory under core/",
			"docs/core.md:7: table: the package cell `core/../e` is not one backticked directory under core/",
			"docs/core.md:8: table: the package cell  is not one backticked directory under core/",
		},
	)
}

@(test)
test_a_second_row_for_a_directory_is_dropped :: proc(t: ^testing.T) {
	text :=
		TABLE_START + "| `core/a` | R | none | none |\n" + "| `core/a` | Again | none | none |\n"
	expect_findings(
		t,
		fixture(text, SOURCE_A),
		{"docs/core.md:4: table: core/a has a row already, on line 3"},
	)
}

@(test)
test_an_imports_item_must_be_one_backticked_name :: proc(t: ^testing.T) {
	// The other item of the cell is kept, so the import of it is listed and used.
	text := TABLE_START + "| `core/a` | R | `snapshot`, the Dear ImGui bindings, `a b` | none |\n"
	source := Source {
		path = "core/a/a.odin",
		text = "package a\n\nimport \"../snapshot\"\n",
	}
	expect_findings(
		t,
		fixture(text, source),
		{
			"docs/core.md:3: table: the Imports of core/a: `a b` is not one backticked name",
			"docs/core.md:3: table: the Imports of core/a: the Dear ImGui bindings is not one backticked name",
		},
	)
	// An empty item, as a trailing comma leaves it.
	expect_findings(
		t,
		fixture(TABLE_START + "| `core/a` | R | `snapshot`, | none |\n", source),
		{"docs/core.md:3: table: the Imports of core/a:  is not one backticked name"},
	)
	// An empty cell must say none.
	expect_findings(
		t,
		fixture(TABLE_START + "| `core/a` | R |  | none |\n", SOURCE_A),
		{"docs/core.md:3: table: the Imports of core/a:  is not one backticked name"},
	)
}

@(test)
test_an_import_listed_twice_is_one_finding_per_repeat :: proc(t: ^testing.T) {
	// `core/graph` is the key of `graph`, and a key of core/ is shown without its prefix.
	text :=
		TABLE_START +
		"| `core/a` | R | `snapshot`, `snapshot`, `graph`, `core/graph`, `vendor:raylib`, `vendor:raylib` | raylib |\n"
	source := Source {
		path = "core/a/a.odin",
		text = "package a\n\nimport \"../snapshot\"\nimport \"../graph\"\nimport \"vendor:raylib\"\n",
	}
	expect_findings(
		t,
		fixture(text, source),
		{
			"docs/core.md:3: table: the Imports of core/a list graph twice",
			"docs/core.md:3: table: the Imports of core/a list snapshot twice",
			"docs/core.md:3: table: the Imports of core/a list vendor:raylib twice",
		},
	)
}

@(test)
test_a_base_or_core_package_is_not_listed :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | `core:fmt`, `base:runtime`, `snapshot` | none |\n"
	source := Source {
		path = "core/a/a.odin",
		text = "package a\n\nimport \"../snapshot\"\nimport \"core:fmt\"\n",
	}
	expect_findings(
		t,
		fixture(text, source),
		{
			"docs/core.md:3: table: the Imports of core/a list base:runtime, a base: or core: package, which every package may import",
			"docs/core.md:3: table: the Imports of core/a list core:fmt, a base: or core: package, which every package may import",
		},
	)
}

@(test)
test_a_window_library_must_be_raylib_or_dear_imgui :: proc(t: ^testing.T) {
	// none is valid only as the whole cell.
	expect_findings(
		t,
		fixture(TABLE_START + "| `core/a` | R | none | none, opengl |\n", SOURCE_A),
		{
			"docs/core.md:3: table: the Window libraries of core/a: none is not raylib or Dear ImGui",
			"docs/core.md:3: table: the Window libraries of core/a: opengl is not raylib or Dear ImGui",
		},
	)
	// An empty cell must say none.
	expect_findings(
		t,
		fixture(TABLE_START + "| `core/a` | R | none |  |\n", SOURCE_A),
		{"docs/core.md:3: table: the Window libraries of core/a:  is not raylib or Dear ImGui"},
	)
}

@(test)
test_a_window_library_listed_twice_is_one_finding_per_repeat :: proc(t: ^testing.T) {
	text :=
		TABLE_START +
		"| `core/a` | R | `vendor:raylib`, `third_party/odin-imgui` | raylib, Dear ImGui, raylib, Dear ImGui |\n"
	source := Source {
		path = "core/a/a.odin",
		text = "package a\n\nimport \"../../third_party/odin-imgui\"\nimport \"vendor:raylib\"\n",
	}
	expect_findings(
		t,
		fixture(text, source),
		{
			"docs/core.md:3: table: the Window libraries of core/a list Dear ImGui twice",
			"docs/core.md:3: table: the Window libraries of core/a list raylib twice",
		},
	)
}

expect_recursion_row :: proc(
	t: ^testing.T,
	row: Recursion_Row,
	line: int,
	dir: string,
	procedures: []string,
	bound: string,
	loc := #caller_location,
) {
	testing.expect_value(t, row.line, line, loc = loc)
	testing.expect_value(t, row.dir, dir, loc = loc)
	testing.expectf(
		t,
		slice.equal(row.procedures, procedures),
		"the procedures of %s are %v, want %v",
		dir,
		row.procedures,
		procedures,
		loc = loc,
	)
	testing.expect_value(t, row.bound, bound, loc = loc)
}

@(test)
test_a_valid_recursion_table_gives_its_rows :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	// The table of packages comes first, and the recursion table ends at the first line that is
	// not a row. A carriage return before a line feed is not part of a cell.
	text :=
		TABLE_START +
		"| `core/a` | R | none | none |\n" +
		"\n" +
		RECURSION_HEADER +
		"\r\n| --- | --- | --- |\r\n" +
		"| `core/a` | `f`, `g.h`,`p_1` | Bounded by `limit`, and by [the check](#checks). |\r\n" +
		"| `core/b` | `x` | Ends at the leaves. |\n" +
		"\n" +
		"| `core/c` | `y` | After the table. |\n"
	findings: [dynamic]Finding
	rows := parse_recursion_table(text, &findings)
	testing.expect_value(t, len(findings), 0)
	if !testing.expect_value(t, len(rows), 2) {
		return
	}
	expect_recursion_row(
		t,
		rows[0],
		7,
		"core/a",
		{"f", "g.h", "p_1"},
		"Bounded by `limit`, and by [the check](#checks).",
	)
	expect_recursion_row(t, rows[1], 8, "core/b", {"x"}, "Ends at the leaves.")
}

@(test)
test_a_document_without_a_recursion_table_has_no_rows_and_no_finding :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	findings: [dynamic]Finding
	rows := parse_recursion_table("", &findings)
	testing.expect_value(t, len(rows), 0)
	testing.expect_value(t, len(findings), 0)

	// The table of packages has a header of its own, which is not the recursion header.
	rows = parse_recursion_table(TABLE_START + "| `core/a` | R | none | none |\n", &findings)
	testing.expect_value(t, len(rows), 0)
	testing.expect_value(t, len(findings), 0)

	expect_findings(t, fixture(TABLE_START + "| `core/a` | R | none | none |\n", SOURCE_A), {})
}

@(test)
test_an_escaped_pipe_does_not_split_a_recursion_cell :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text :=
		TABLE_START +
		"| `core/a` | R | none | none |\n" +
		"\n" +
		RECURSION_HEADER +
		"\n| --- | --- | --- |\n" +
		"| `core/b` | `f` | the depth \\| the width |\n" +
		"| `core/c` | `g` | \\| |\n"
	findings: [dynamic]Finding
	rows := parse_recursion_table(text, &findings)
	testing.expect_value(t, len(findings), 0)
	if !testing.expect_value(t, len(rows), 2) {
		return
	}
	expect_recursion_row(t, rows[0], 7, "core/b", {"f"}, "the depth \\| the width")
	expect_recursion_row(t, rows[1], 8, "core/c", {"g"}, "\\|")
}

@(test)
test_a_dropped_recursion_row_leaves_the_other_rows :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text :=
		RECURSION_HEADER +
		"\n| --- | --- | --- |\n" +
		"| `core/a` | `f` |\n" +
		"| `core/b` | `g` | Bounded. |\n"
	findings: [dynamic]Finding
	rows := parse_recursion_table(text, &findings)
	testing.expect_value(t, len(findings), 1)
	if !testing.expect_value(t, len(rows), 1) {
		return
	}
	expect_recursion_row(t, rows[0], 4, "core/b", {"g"}, "Bounded.")
}
