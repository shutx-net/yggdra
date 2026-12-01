package view

import "../graph"
import "../snapshot"
import "core:slice"
import "core:strings"
import "core:testing"

// Phase 6, cycle 3: the details of a selection.

// The kinds of the rows in order, as one word each: T title, E entry, S site, M member.
@(private = "file")
row_kinds :: proc(d: ^Details) -> string {
	letters := "TESM"
	builder := strings.builder_make(context.temp_allocator)
	for row in d.rows {
		strings.write_byte(&builder, letters[int(row.kind)])
	}
	return strings.to_string(builder)
}

// The texts of all the rows, in order.
@(private = "file")
row_texts :: proc(d: ^Details) -> []string {
	texts := make([dynamic]string, context.temp_allocator)
	for _, i in d.rows {
		append(&texts, detail_row_text(d, i))
	}
	return texts[:]
}

@(private = "file")
fact_texts :: proc(d: ^Details) -> []string {
	texts := make([dynamic]string, context.temp_allocator)
	for fact in d.facts {
		append(&texts, fact.text)
	}
	return texts[:]
}

// The index of the row of the kind whose text is this, or -1.
@(private = "file")
row_with_text :: proc(d: ^Details, kind: Detail_Row_Kind, text: string) -> int {
	for row, i in d.rows {
		if row.kind == kind && detail_row_text(d, i) == text {
			return i
		}
	}
	return -1
}

@(private = "file")
expect_strings :: proc(t: ^testing.T, got, want: []string, what: string, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%s:\ngot  %q\nwant %q", what, got, want, loc = loc)
}

// A section of the details by its title.
@(private = "file")
section_named :: proc(
	t: ^testing.T,
	d: ^Details,
	title: string,
	loc := #caller_location,
) -> (
	section: Section,
	found: bool,
) {
	for entry in d.sections {
		if entry.title == title {
			return entry, true
		}
	}
	testing.expectf(t, false, "the details have no section %q", title, loc = loc)
	return
}

@(test)
test_the_details_of_a_package_list_its_imports_calls_and_declarations :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	app := node_of(t, &g, "app")
	details_set(&d, {.Node, app})
	testing.expect_value(t, d.selection, Selection{.Node, app})

	expect_strings(
		t,
		fact_texts(&d),
		{"kind: package", "name: app", "ID: app", "dir: .", "in directory ."},
		"the facts of app",
	)
	if !testing.expect_value(t, len(d.facts), 5) ||
	   !testing.expect_value(t, len(d.sections), 3) ||
	   !testing.expect_value(t, len(d.rows), 10) {
		return
	}
	// The directory is a link to the group.
	testing.expect_value(t, d.facts[4].target, Selection{.Group, 0})
	testing.expect_value(t, d.facts[0].target, Selection{.None, -1})

	// Sections: what it imports (two edges), what imports it (none, but listed), what it calls (the
	// call from the package to a declaration). Nothing calls the package, so that list is left out.
	testing.expect_value(t, len(d.sections), 3)
	imports, _ := section_named(t, &d, "Imports")
	testing.expect_value(t, imports.direction, graph.Direction.Out)
	testing.expect_value(t, imports.kind, snapshot.Edge_Kind.Imports)
	testing.expect_value(t, len(imports.entries), 2)
	dir, ext := node_of(t, &g, "app/sub/dir"), node_of(t, &g, "ext")
	testing.expect_value(t, imports.entries[0].other, dir)
	testing.expect_value(t, len(imports.entries[0].sites), 3)
	testing.expect_value(t, imports.entries[0].certainty, snapshot.Certainty.Established)
	testing.expect_value(t, imports.entries[1].other, ext)
	testing.expect_value(t, len(imports.entries[1].sites), 2)
	imported_by, _ := section_named(t, &d, "Imported by")
	testing.expect_value(t, imported_by.direction, graph.Direction.In)
	testing.expect_value(t, len(imported_by.entries), 0)
	calls, _ := section_named(t, &d, "Calls")
	testing.expect_value(t, len(calls.entries), 1)
	testing.expect_value(t, calls.entries[0].other, node_of(t, &g, "app/sub/dir#Load"))
	testing.expect_value(t, calls.entries[0].sites[0], snapshot.Location{"main.go", 5, 10})

	// The rows: a title and the entries of each section, then the declarations.
	testing.expect_value(t, row_kinds(&d), "TEETTETMMM")
	expect_strings(
		t,
		row_texts(&d),
		{
			"Imports (2)",
			"dir  established, 3 sites",
			"ext  established, 2 sites",
			"Imported by (0)",
			"Calls (1)",
			"Load  established, 1 site",
			"Declarations (3)",
			"function Run",
			"type Server",
			"interface Store",
		},
		"the rows of app",
	)
	// A click on an entry selects its other end; on a member, the member.
	testing.expect_value(t, d.rows[1].target, Selection{.Node, dir})
	testing.expect_value(t, d.rows[2].target, Selection{.Node, ext})
	testing.expect_value(t, d.rows[7].target, Selection{.Node, node_of(t, &g, "app#Run")})
	testing.expect_value(t, d.rows[0].target, Selection{.None, -1})
}

@(test)
test_opening_an_entry_shows_its_sites_as_file_line_and_column :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	details_set(&d, {.Node, node_of(t, &g, "app")})
	builds := d.builds
	if !testing.expect_value(t, len(d.rows), 10) {
		return
	}
	// Row 1 is the entry for app/sub/dir, which has three sites.
	testing.expect(t, details_toggle(&d, 1), "an entry toggles")
	testing.expect_value(t, row_kinds(&d), "TESSSETTETMMM")
	expect_strings(
		t,
		row_texts(&d)[:6],
		{
			"Imports (2)",
			"dir  established, 3 sites",
			"main.go:4:2",
			"server.go:5:2",
			"store.go:3:2",
			"ext  established, 2 sites",
		},
		"the rows after opening the first entry",
	)
	testing.expect_value(t, d.rows[2].kind, Detail_Row_Kind.Site)
	testing.expect_value(t, d.rows[2].entry, 0)
	testing.expect_value(t, d.rows[2].site, 0)
	testing.expect_value(t, d.rows[4].site, 2)
	testing.expect_value(t, d.builds, builds) // the selection was not built again

	// The second entry, now at row 5: both are open.
	testing.expect(t, details_toggle(&d, 5), "the second entry toggles")
	testing.expect_value(t, row_kinds(&d), "TESSSESSTTETMMM")
	testing.expect_value(t, detail_row_text(&d, 6), "main.go:3:2")
	testing.expect_value(t, detail_row_text(&d, 7), "server.go:4:2")

	// Closing hides the sites again; a title, a site, a member, and a missing row do not toggle.
	testing.expect(t, details_toggle(&d, 1), "an open entry closes")
	testing.expect_value(t, row_kinds(&d), "TEESSTTETMMM")
	for row in ([?]int{0, 4, len(d.rows) - 1, -1, len(d.rows), max(int), min(int)}) {
		testing.expectf(t, !details_toggle(&d, row), "the row %d does not toggle", row)
	}
	// Opening an entry does not change the selection or the facts.
	testing.expect_value(t, d.selection, Selection{.Node, node_of(t, &g, "app")})
	testing.expect_value(t, len(d.facts), 5)
}

@(test)
test_the_calls_of_a_function_include_the_unresolved_edge_which_has_no_other_end :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	run := node_of(t, &g, "app#Run")
	details_set(&d, {.Node, run})
	expect_strings(
		t,
		fact_texts(&d),
		{"kind: function", "name: Run", "ID: app#Run", "at: main.go:12:6", "in package app"},
		"the facts of app#Run",
	)
	if !testing.expect_value(t, len(d.facts), 5) {
		return
	}
	testing.expect_value(t, d.facts[4].target, Selection{.Node, node_of(t, &g, "app")})

	// A declaration has the lists of calls, and no list of imports.
	testing.expect_value(t, len(d.sections), 2)
	calls, _ := section_named(t, &d, "Calls")
	called_by, _ := section_named(t, &d, "Called by")
	testing.expect_value(t, len(called_by.entries), 0)
	if !testing.expect_value(t, len(calls.entries), 4) {
		return
	}
	// The unresolved edge comes first, in the order of the edges.
	unresolved := calls.entries[0]
	testing.expect_value(t, unresolved.other, -1)
	testing.expect_value(t, unresolved.certainty, snapshot.Certainty.Unresolved)
	testing.expect_value(t, len(unresolved.sites), 2)
	wanted := [?]string{"app#Server.Start", "app#Store.Get", "app/sub/dir#Load"}
	for id, i in wanted {
		entry := calls.entries[i + 1]
		testing.expect_value(t, entry.other, node_of(t, &g, id))
		testing.expect_value(t, entry.certainty, snapshot.Certainty.Established)
		testing.expect_value(t, len(entry.sites), 1)
	}
	testing.expect_value(t, row_kinds(&d), "TEEEET")
	expect_strings(
		t,
		row_texts(&d),
		{
			"Calls (4)",
			"(no target)  unresolved, 2 sites",
			"Start  established, 1 site",
			"Get  established, interface method, 1 site",
			"Load  established, 1 site",
			"Called by (0)",
		},
		"the rows of app#Run",
	)
	// Each entry has the class of its edge: Get is a method of an interface, and nothing else is.
	classes := [?]graph.Call_Class{.Unresolved, .Concrete, .Interface, .Concrete}
	for class, i in classes {
		testing.expect_value(t, calls.entries[i].class, class)
	}
	// The unresolved entry is never called established, and selecting it selects nothing.
	text := detail_row_text(&d, 1)
	testing.expect(
		t,
		!strings.contains(text, "established"),
		"the unresolved entry says established",
	)
	testing.expect_value(t, d.rows[1].target, Selection{.None, -1})
	testing.expect_value(t, d.rows[2].target, Selection{.Node, node_of(t, &g, "app#Server.Start")})

	// Its sites: file, line, and column.
	testing.expect(t, details_toggle(&d, 1), "the unresolved entry opens")
	testing.expect_value(t, detail_row_text(&d, 2), "main.go:20:3")
	testing.expect_value(t, detail_row_text(&d, 3), "main.go:22:9")
}

@(test)
test_the_callers_of_a_declaration_come_from_a_package_and_a_function :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	load := node_of(t, &g, "app/sub/dir#Load")
	details_set(&d, {.Node, load})
	called_by, _ := section_named(t, &d, "Called by")
	if !testing.expect_value(t, len(called_by.entries), 2) {
		return
	}
	// In the order of the edges, which are sorted by source: the package, then the function.
	testing.expect_value(t, called_by.entries[0].other, node_of(t, &g, "app"))
	testing.expect_value(t, called_by.entries[0].sites[0], snapshot.Location{"main.go", 5, 10})
	testing.expect_value(t, called_by.entries[1].other, node_of(t, &g, "app#Run"))
	testing.expect_value(t, called_by.entries[1].sites[0], snapshot.Location{"main.go", 16, 14})

	// A method of an external type: the callers, and the link to its type.
	details_set(&d, {.Node, node_of(t, &g, "ext#Client.Do")})
	expect_strings(
		t,
		fact_texts(&d),
		{
			"kind: method",
			"name: Do",
			"ID: ext#Client.Do",
			"external: not in the analyzed module",
			"in type Client",
		},
		"the facts of an external method",
	)
	if !testing.expect_value(t, len(d.facts), 5) {
		return
	}
	testing.expect_value(t, d.facts[4].target, Selection{.Node, node_of(t, &g, "ext#Client")})
	called_by, _ = section_named(t, &d, "Called by")
	if !testing.expect_value(t, len(called_by.entries), 1) {
		return
	}
	testing.expect_value(t, called_by.entries[0].other, node_of(t, &g, "app#Server.Start"))
}

@(test)
test_a_package_that_is_imported_lists_its_importers_and_an_external_package_says_so :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	details_set(&d, {.Node, node_of(t, &g, "ext")})
	expect_strings(
		t,
		fact_texts(&d),
		{
			"kind: external package",
			"name: ext",
			"ID: ext",
			"external: not in the analyzed module",
			"in the external packages",
		},
		"the facts of ext",
	)
	if !testing.expect_value(t, len(d.facts), 5) {
		return
	}
	testing.expect_value(t, d.facts[4].target, Selection{.Group, g.roots[1]})
	imported_by, _ := section_named(t, &d, "Imported by")
	if !testing.expect_value(t, len(imported_by.entries), 2) {
		return
	}
	testing.expect_value(t, imported_by.entries[0].other, node_of(t, &g, "app"))
	testing.expect_value(t, imported_by.entries[1].other, node_of(t, &g, "app/sub/dir"))
	imports, _ := section_named(t, &d, "Imports")
	testing.expect_value(t, len(imports.entries), 0)
	if !testing.expect(t, len(d.rows) >= 4, "the rows of ext") {
		return
	}
	expect_strings(
		t,
		row_texts(&d)[:4],
		{
			"Imports (0)",
			"Imported by (2)",
			"app  established, 2 sites",
			"dir  established, 1 site",
		},
		"the first rows of ext",
	)
}

@(test)
test_a_type_lists_its_methods_and_a_group_its_path_and_its_packages :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	details_set(&d, {.Node, node_of(t, &g, "app#Server")})
	expect_strings(
		t,
		fact_texts(&d),
		{"kind: type", "name: Server", "ID: app#Server", "at: server.go:8:6", "in package app"},
		"the facts of app#Server",
	)
	testing.expect_value(t, row_kinds(&d), "TTTM")
	expect_strings(
		t,
		row_texts(&d),
		{"Calls (0)", "Called by (0)", "Methods (1)", "method Start"},
		"the rows of app#Server",
	)
	if !testing.expect_value(t, len(d.rows), 4) {
		return
	}
	testing.expect_value(t, d.rows[3].target, Selection{.Node, node_of(t, &g, "app#Server.Start")})

	// A group: its path, how many packages are in it, and its child groups and packages as rows.
	root := group_of_path(t, &g, ".")
	details_set(&d, {.Group, root})
	expect_strings(
		t,
		fact_texts(&d),
		{
			"kind: directory",
			"name: .",
			"path: .",
			"packages: 1 directly in it",
			"directories: 1 directly below it",
		},
		"the facts of the root group",
	)
	testing.expect_value(t, len(d.sections), 0)
	testing.expect_value(t, row_kinds(&d), "TMTM")
	expect_strings(
		t,
		row_texts(&d),
		{"Directories (1)", "directory sub/dir", "Packages (1)", "package app"},
		"the rows of the root group",
	)
	if !testing.expect_value(t, len(d.rows), 4) {
		return
	}
	testing.expect_value(t, d.rows[1].target, Selection{.Group, group_of_path(t, &g, "sub/dir")})
	testing.expect_value(t, d.rows[3].target, Selection{.Node, node_of(t, &g, "app")})

	// The nested group links to the group above it. The external group has no path.
	details_set(&d, {.Group, group_of_path(t, &g, "sub/dir")})
	if !testing.expect(t, len(d.facts) > 0, "the facts of the nested group") {
		return
	}
	testing.expect_value(t, d.facts[len(d.facts) - 1].text, "in directory .")
	testing.expect_value(t, d.facts[len(d.facts) - 1].target, Selection{.Group, root})
	details_set(&d, {.Group, g.roots[1]})
	expect_strings(
		t,
		fact_texts(&d),
		{
			"kind: directory",
			"name: external",
			"path: (the external packages)",
			"packages: 1 directly in it",
			"directories: 0 directly below it",
		},
		"the facts of the external group",
	)
}

@(test)
test_the_details_are_built_again_only_for_a_new_selection :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	s := make_state(&g)
	defer destroy_state(&s)
	defer free_all(context.temp_allocator)

	// Nothing is selected: no facts, no rows, and the first call with nothing builds nothing.
	testing.expect_value(t, len(d.facts), 0)
	testing.expect_value(t, len(d.rows), 0)
	testing.expect(t, !details_follow(&d, &s), "nothing selected, nothing to build")
	testing.expect_value(t, d.builds, 0)

	app := Selection{.Node, node_of(t, &g, "app")}
	select_node(&s, app.index)
	testing.expect(t, details_follow(&d, &s), "a new selection is built")
	testing.expect_value(t, d.builds, 1)
	details_toggle(&d, 1)
	rows := len(d.rows)
	testing.expect(t, !details_follow(&d, &s), "the same selection is not built again")
	testing.expect_value(t, d.builds, 1)
	testing.expect_value(t, len(d.rows), rows) // the open entry stays open

	// What the details do not depend on does not build them again: the edge mode and the hops.
	set_edge_mode(&s, .All)
	set_hops(&s, 3)
	testing.expect(t, !details_follow(&d, &s), "the edge mode and the hops are not the details'")
	testing.expect_value(t, d.builds, 1)
	testing.expect_value(t, len(d.rows), rows)

	// Another selection starts with every entry closed.
	select_node(&s, node_of(t, &g, "ext"))
	testing.expect(t, details_follow(&d, &s), "another selection")
	select_node(&s, app.index)
	testing.expect(t, details_follow(&d, &s), "back to the first one")
	testing.expect_value(t, d.builds, 3)
	testing.expect_value(t, len(d.rows), rows - 3)

	// What the details do depend on builds them again for the same selection: the expansion, which
	// decides what a box stands for, and the edge kind, which decides what its aggregates are.
	details_toggle(&d, 1)
	rows = len(d.rows)
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app"), true), "app expands")
	testing.expect(t, details_follow(&d, &s), "the expansion changed")
	testing.expect_value(t, d.builds, 4)
	testing.expect_value(t, len(d.rows), rows - 3)
	set_edge_kind(&s, .Calls)
	testing.expect(t, details_follow(&d, &s), "the edge kind changed")
	testing.expect_value(t, d.builds, 5)
	testing.expect(t, !details_follow(&d, &s), "and then it is built")

	// Clearing the selection clears the details.
	clear_selection(&s)
	testing.expect(t, details_follow(&d, &s), "clearing is a change")
	testing.expect_value(t, len(d.facts), 0)
	testing.expect_value(t, len(d.sections), 0)
	testing.expect_value(t, len(d.rows), 0)
	// A selection that the graph lacks is the same as none.
	details_set(&d, {.Node, i32(len(g.snap.nodes))})
	testing.expect_value(t, len(d.facts), 0)
	details_set(&d, {.Group, -1})
	testing.expect_value(t, len(d.rows), 0)
}

@(test)
test_a_site_is_written_as_file_line_and_column :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, location_text({"main.go", 20, 3}), "main.go:20:3")
	testing.expect_value(
		t,
		location_text({"sub/dir/load.go", 1, 2147483647}),
		"sub/dir/load.go:1:2147483647",
	)
	// A diagnostic can lack the column, or the line as well.
	testing.expect_value(t, location_text({"main.go", 3, 0}), "main.go:3")
	testing.expect_value(t, location_text({"broken.go", 0, 0}), "broken.go")
	// The name of a file is the snapshot's: a colon or a newline in it is kept.
	testing.expect_value(t, location_text({"a:b\nc.go", 7, 8}), "a:b\nc.go:7:8")
	testing.expect_value(t, certainty_name(.Established), "established")
	testing.expect_value(t, certainty_name(.Unresolved), "unresolved")
}

@(test)
test_the_text_of_names_is_the_snapshots_and_a_double_hash_is_not_special :: proc(t: ^testing.T) {
	// A name and a file that Dear ImGui would read as an ID: the view hands them on unchanged.
	lines := `{"type":"node","id":"p","kind":"package","name":"p##x###y","dir":"p"}
{"type":"node","id":"p#F","kind":"function","name":"F##1","parent":"p","loc":{"file":"f##.go","line":1,"col":2}}
{"type":"edge","kind":"calls","source":"p#F","target":"p#F","certainty":"established","sites":[{"file":"f###.go","line":3,"col":4}]}
`
	g, ok := read_stream(t, lines, 2, 1)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	details_set(&d, {.Node, node_of(t, &g, "p#F")})
	expect_strings(
		t,
		fact_texts(&d),
		{"kind: function", "name: F##1", "ID: p#F", "at: f##.go:1:2", "in package p##x###y"},
		"the facts",
	)
	testing.expect_value(t, detail_row_text(&d, 1), "F##1  established, 1 site")
	testing.expect(t, details_toggle(&d, 1), "the entry opens")
	testing.expect_value(t, detail_row_text(&d, 2), "f###.go:3:4")
	// The same function is called by itself.
	called_by, _ := section_named(t, &d, "Called by")
	if !testing.expect_value(t, len(called_by.entries), 1) {
		return
	}
	testing.expect_value(t, called_by.entries[0].other, node_of(t, &g, "p#F"))
}

// ---------------------------------------------------------------------------
// Phase 3, phase 5: the class of every entry, and the aggregates that a box that stands for hidden
// nodes holds, as sections of the details.

@(test)
test_a_collapsed_package_in_the_calls_kind_lists_the_aggregates_that_touch_it :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	// Without a state, or with the kind imports, a package is its own edges and nothing else.
	app := node_of(t, &g, "app")
	details_set(&d, {.Node, app})
	testing.expect_value(t, len(d.sections), 3)
	select_node(&s, app)
	testing.expect(t, !details_follow(&d, &s), "the details are those of app already")
	testing.expect_value(t, len(d.sections), 3)

	// With the kind calls, app is a collapsed package with children, so the box stands for
	// declarations that are hidden: what they call, and what they are called by, is the box's.
	set_edge_kind(&s, .Calls)
	testing.expect(t, details_follow(&d, &s), "the kind changed")
	testing.expect_value(t, row_kinds(&d), "TEETTETEEETTEETMMM")
	expect_strings(
		t,
		row_texts(&d),
		{
			"Imports (2)",
			"dir  established, 3 sites",
			"ext  established, 2 sites",
			"Imported by (0)",
			"Calls (1)",
			"Load  established, 1 site",
			"Calls out (aggregated) (3)",
			"(no target)  unresolved, 1 edge, 2 sites",
			"dir  established, 2 edges, 2 sites",
			"ext  established, 1 edge, 1 site",
			"Calls in (aggregated) (0)",
			"Calls inside (2)",
			"app  established, 1 edge, 1 site",
			"app  established, interface method, 1 edge, 1 site",
			"Declarations (3)",
			"function Run",
			"type Server",
			"interface Store",
		},
		"the rows of app, collapsed, in the calls kind",
	)
	testing.expect_value(t, len(d.sections), 6)
	out, _ := section_named(t, &d, "Calls out (aggregated)")
	testing.expect_value(t, out.form, Section_Form.Aggregated_Out)
	testing.expect_value(t, out.direction, graph.Direction.Out)
	testing.expect_value(t, out.kind, snapshot.Edge_Kind.Calls)
	inside, _ := section_named(t, &d, "Calls inside")
	testing.expect_value(t, inside.form, Section_Form.Aggregated_Inside)
	in_section, _ := section_named(t, &d, "Calls in (aggregated)")
	testing.expect_value(t, in_section.form, Section_Form.Aggregated_In)
	testing.expect_value(t, in_section.direction, graph.Direction.In)
	// The first three sections are the edges of the package, as they were.
	for section in d.sections[:3] {
		testing.expect_value(t, section.form, Section_Form.Edges)
	}

	// Each entry has the class of its aggregate, and a certainty that the panel can colour: the
	// unresolved calls are unresolved, and the others established.
	if !testing.expect_value(t, len(out.entries), 3) ||
	   !testing.expect_value(t, len(inside.entries), 2) {
		return
	}
	testing.expect_value(t, out.entries[0].class, graph.Call_Class.Unresolved)
	testing.expect_value(t, out.entries[0].certainty, snapshot.Certainty.Unresolved)
	testing.expect_value(t, out.entries[1].class, graph.Call_Class.Concrete)
	testing.expect_value(t, out.entries[1].certainty, snapshot.Certainty.Established)
	testing.expect_value(t, inside.entries[0].class, graph.Call_Class.Concrete)
	testing.expect_value(t, inside.entries[1].class, graph.Call_Class.Interface)
	testing.expect_value(t, inside.entries[1].certainty, snapshot.Certainty.Established)
	// The other end of an aggregate is a node here: dir and ext link to their packages, and the
	// entries without another box do not link.
	testing.expect_value(t, out.entries[0].other, -1)
	testing.expect_value(t, out.entries[1].other, node_of(t, &g, "app/sub/dir"))
	testing.expect_value(t, out.entries[2].other, node_of(t, &g, "ext"))
	testing.expect_value(t, d.rows[7].target, Selection{.None, -1})
	testing.expect_value(t, d.rows[8].target, Selection{.Node, node_of(t, &g, "app/sub/dir")})
	testing.expect_value(t, d.rows[9].target, Selection{.Node, node_of(t, &g, "ext")})
	testing.expect_value(t, d.rows[12].target, Selection{.None, -1})

	// An entry opens to a row for each site of each edge that it holds, with the names of the
	// ends of that edge: the call of the package and the call of Run, both to Load.
	testing.expect(t, details_toggle(&d, 8), "the entry for dir opens")
	expect_strings(
		t,
		row_texts(&d)[8:11],
		{
			"dir  established, 2 edges, 2 sites",
			"main.go:5:10  app -> Load",
			"main.go:16:14  Run -> Load",
		},
		"the sites of the aggregate to dir",
	)
	testing.expect_value(t, row_kinds(&d), "TEETTETEESSETTEETMMM")
	testing.expect_value(t, d.rows[9].kind, Detail_Row_Kind.Site)
	testing.expect_value(t, d.rows[9].site, 0)
	testing.expect_value(t, d.rows[10].site, 1)
	testing.expect(t, details_toggle(&d, 7), "the entry for the unresolved calls opens")
	expect_strings(
		t,
		row_texts(&d)[7:10],
		{
			"(no target)  unresolved, 1 edge, 2 sites",
			"main.go:20:3  Run -> (no target)",
			"main.go:22:9  Run -> (no target)",
		},
		"the sites of the unresolved aggregate",
	)
	// The calls inside the package: the one through an interface is its own entry.
	inside_row := row_with_text(&d, .Entry, "app  established, interface method, 1 edge, 1 site")
	if testing.expect(t, inside_row >= 0, "the entry for the interface calls") {
		testing.expect(t, details_toggle(&d, inside_row), "it opens")
		testing.expect_value(t, detail_row_text(&d, inside_row + 1), "main.go:17:11  Run -> Get")
	}

	// A package that is expanded stands for nothing hidden: its edges are all there is.
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app"), true), "app expands")
	testing.expect(t, details_follow(&d, &s), "the expansion changed")
	testing.expect_value(t, len(d.sections), 3)
	for section in d.sections {
		testing.expect_value(t, section.form, Section_Form.Edges)
	}
}

@(test)
test_a_collapsed_group_lists_the_aggregates_in_either_kind :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	// A group that is expanded holds nothing hidden; the details are what they were.
	dir_group := group_of_path(t, &g, "sub/dir")
	select_group(&s, dir_group)
	testing.expect(t, details_follow(&d, &s), "the group is selected")
	testing.expect_value(t, len(d.sections), 0)
	testing.expect_value(t, row_kinds(&d), "TTM")

	// Collapsed, in the kind imports: dir is hidden, so the group is the box that app imports and
	// that imports ext.
	testing.expect(
		t,
		set_expanded(&s, graph.box_of_group(&g, dir_group), false),
		"sub/dir collapses",
	)
	testing.expect(t, details_follow(&d, &s), "the expansion changed")
	testing.expect_value(t, row_kinds(&d), "TETETTTM")
	expect_strings(
		t,
		row_texts(&d),
		{
			"Imports out (aggregated) (1)",
			"ext  established, 1 edge, 1 site",
			"Imports in (aggregated) (1)",
			"app  established, 1 edge, 3 sites",
			"Imports inside (0)",
			"Directories (0)",
			"Packages (1)",
			"package dir",
		},
		"the rows of the collapsed group, imports",
	)
	testing.expect_value(t, len(d.sections), 3)
	// Its links: ext is a node, and so is app.
	testing.expect_value(t, d.rows[1].target, Selection{.Node, node_of(t, &g, "ext")})
	testing.expect_value(t, d.rows[3].target, Selection{.Node, node_of(t, &g, "app")})
	testing.expect(t, details_toggle(&d, 3), "the entry for app opens")
	expect_strings(
		t,
		row_texts(&d)[3:7],
		{
			"app  established, 1 edge, 3 sites",
			"main.go:4:2  app -> dir",
			"server.go:5:2  app -> dir",
			"store.go:3:2  app -> dir",
		},
		"the sites of the import of the group",
	)

	// The same group in the kind calls: dir has no calls of its own, and app calls into it twice,
	// once by the package and once by Run, which is part of the collapsed app.
	set_edge_kind(&s, .Calls)
	testing.expect(t, details_follow(&d, &s), "the kind changed")
	expect_strings(
		t,
		row_texts(&d),
		{
			"Calls out (aggregated) (0)",
			"Calls in (aggregated) (1)",
			"app  established, 2 edges, 2 sites",
			"Calls inside (0)",
			"Directories (0)",
			"Packages (1)",
			"package dir",
		},
		"the rows of the collapsed group, calls",
	)
	// The root group, collapsed, holds app, the group below it, and every call between them: the
	// calls of the module are inside it, one aggregate for the concrete ones and one for the
	// interface ones, and what leaves it is the unresolved calls and the call of ext.
	testing.expect(
		t,
		set_expanded(&s, graph.box_of_group(&g, 0), false),
		"the root group collapses",
	)
	select_group(&s, 0)
	testing.expect(t, details_follow(&d, &s), "the root group is selected")
	if !testing.expect(t, len(d.rows) >= 7, "the rows of the root group") {
		return
	}
	expect_strings(
		t,
		row_texts(&d)[:7],
		{
			"Calls out (aggregated) (2)",
			"(no target)  unresolved, 1 edge, 2 sites",
			"ext  established, 1 edge, 1 site",
			"Calls in (aggregated) (0)",
			"Calls inside (2)",
			".  established, 3 edges, 3 sites",
			".  established, interface method, 1 edge, 1 site",
		},
		"the rows of the root group, collapsed, calls",
	)
	// What lies inside has no box to link to, and the unresolved calls have no other end.
	testing.expect_value(t, d.rows[1].target, Selection{.None, -1})
	testing.expect_value(t, d.rows[5].target, Selection{.None, -1})
}

@(test)
test_a_collapsed_type_and_the_aggregates_that_a_function_has_no_part_in :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := make_state(&g)
	defer destroy_state(&s)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)
	set_edge_kind(&s, .Calls)
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app"), true), "app expands")

	// The type Server is collapsed, with its method Start inside: Run calls the method, which
	// calls ext, so the type has one aggregate in and one out.
	select_node(&s, node_of(t, &g, "app#Server"))
	testing.expect(t, details_follow(&d, &s), "Server is selected")
	expect_strings(
		t,
		row_texts(&d),
		{
			"Calls (0)",
			"Called by (0)",
			"Calls out (aggregated) (1)",
			"ext  established, 1 edge, 1 site",
			"Calls in (aggregated) (1)",
			"Run  established, 1 edge, 1 site",
			"Calls inside (0)",
			"Methods (1)",
			"method Start",
		},
		"the rows of the collapsed type",
	)
	// The sites say which method calls which.
	testing.expect(t, details_toggle(&d, 3), "the entry for ext opens")
	testing.expect_value(t, detail_row_text(&d, 4), "server.go:16:12  Start -> Do")
	testing.expect(t, details_toggle(&d, 6), "the entry for Run opens")
	testing.expect_value(t, detail_row_text(&d, 7), "main.go:15:10  Run -> Start")

	// A function has no children, so it stands for nothing; neither does a method, and a type
	// that is expanded stands for no hidden node either.
	select_node(&s, node_of(t, &g, "app#Run"))
	testing.expect(t, details_follow(&d, &s), "Run is selected")
	for section in d.sections {
		testing.expect_value(t, section.form, Section_Form.Edges)
	}
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app#Server"), true), "Server expands")
	select_node(&s, node_of(t, &g, "app#Server"))
	testing.expect(t, details_follow(&d, &s), "Server is selected")
	for section in d.sections {
		testing.expect_value(t, section.form, Section_Form.Edges)
	}
	// A type that is hidden has children but no box to stand for them, so its details are its own.
	testing.expect(t, set_expanded(&s, box_of_id(t, &g, "app"), false), "app collapses")
	select_node(&s, node_of(t, &g, "app#Server"))
	testing.expect(t, details_follow(&d, &s), "Server is selected again")
	for section in d.sections {
		testing.expect_value(t, section.form, Section_Form.Edges)
	}
}

@(test)
test_the_text_of_an_entry_names_its_class :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	d := details_make(&g)
	defer details_destroy(&d)
	defer free_all(context.temp_allocator)

	// ExternalCalls calls two methods of external interfaces and three other things that exist.
	module :: "go:example.com/calls"
	details_set(&d, {.Node, node_of(t, &g, module + "#ExternalCalls")})
	expect_strings(
		t,
		row_texts(&d),
		{
			"Calls (5)",
			"Hello  established, 1 site",
			"Sprint  established, 1 site",
			"Close  established, interface method, 1 site",
			"Read  established, interface method, 1 site",
			"WriteString  established, 1 site",
			"Called by (0)",
		},
		"the rows of ExternalCalls",
	)
	// The unresolved calls of Unresolved, and its one call that is established.
	details_set(&d, {.Node, node_of(t, &g, module + "#Unresolved")})
	expect_strings(
		t,
		row_texts(&d),
		{
			"Calls (2)",
			"(no target)  unresolved, 6 sites",
			"returned  established, 1 site",
			"Called by (0)",
		},
		"the rows of Unresolved",
	)
}

@(test)
test_the_kind_of_every_node_has_a_name :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	names := [snapshot.Node_Kind]string {
		.Package   = "package",
		.Type      = "type",
		.Interface = "interface",
		.Function  = "function",
		.Method    = "method",
	}
	for node in g.snap.nodes {
		want := names[node.kind]
		if node.kind == .Package && node.external {
			want = "external package"
		}
		testing.expect_value(t, kind_name(node), want)
	}
}
