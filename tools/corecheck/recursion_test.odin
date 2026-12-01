package corecheck

import "core:strings"
import "core:testing"

// The tests of the recursion rule, on trees written out in memory. A source is written in a raw
// string (the sources hold no backtick), and a document in a double-quoted string. Line 1 of a
// source is its package clause, and the first procedure is usually on line 3.
//
// Every document gives core/a (and where a test needs it core/b) a row with no imports and no
// window libraries in its table of packages, so the import rules report nothing. The rows of the
// recursion table follow the table of packages after one blank line.

// The table of packages with the row of core/a on line 3, and the one with core/a and core/b.
TABLE_A :: TABLE_START + "| `core/a` | R | none | none |\n"
TABLE_AB :: TABLE_A + "| `core/b` | R | none | none |\n"

// The blank line, the header, and the separator of the recursion table. The first row of
// WITH_RECURSION is on line 7, and the first row of WITH_RECURSION_AB on line 8.
RECURSION_START :: "\n" + RECURSION_HEADER + "\n| --- | --- | --- |\n"
WITH_RECURSION :: TABLE_A + RECURSION_START
WITH_RECURSION_AB :: TABLE_AB + RECURSION_START

// What follows "<file>:<line>: recursion: <dir>: <names>".
SELF :: " calls itself; use a work list, or list it in the recursion table of docs/core.md with what bounds its depth"
EACH_OTHER :: " call each other; use a work list, or list them in the recursion table of docs/core.md with what bounds their depth"

@(test)
test_a_procedure_that_calls_itself_is_a_finding :: proc(t: ^testing.T) {
	tree := fixture(TABLE_A, src("core/a/a.odin", `package a

f :: proc() {
	f()
}
`))
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: f" + SELF})
}

@(test)
test_procedures_of_two_files_that_call_each_other_are_one_finding :: proc(t: ^testing.T) {
	a := src("core/a/a.odin", `package a

a :: proc() {
	b()
}
`)
	b := src("core/a/b.odin", `package a

b :: proc() {
	a()
}
`)
	// The location is the member with the smallest file and line, whatever the order of the sources.
	expected := []string{"core/a/a.odin:3: recursion: core/a: a, b" + EACH_OTHER}
	expect_findings(t, fixture(TABLE_A, a, b), expected)
	expect_findings(t, fixture(TABLE_A, b, a), expected)
}

@(test)
test_a_cycle_through_a_procedure_group_is_a_finding :: proc(t: ^testing.T) {
	// g has an edge to each of its members, and a calls g. b is a member, not part of the cycle.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

a :: proc() {
	g()
}

b :: proc(x: int) {}

g :: proc{a, b}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: a, g" + EACH_OTHER})
}

@(test)
test_a_nested_procedure_that_calls_itself_is_a_finding :: proc(t: ^testing.T) {
	// The display name of a nested procedure holds the names of its parents, and its location is
	// the line of its own declaration. outer calls inner, which does not make a cycle.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

outer :: proc() {
	inner :: proc() {
		inner()
	}
	inner()
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:4: recursion: core/a: outer.inner" + SELF})
}

@(test)
test_an_anonymous_procedure_belongs_to_its_enclosing_procedure :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

f :: proc() {
	callback := proc() {
		f()
	}
	callback()
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: f" + SELF})
}

@(test)
test_a_cycle_through_a_when_block_is_a_finding :: proc(t: ^testing.T) {
	// A declaration in a `when` block is a declaration of the file. Both variants take part, so
	// the call of the first variant is a call of the second too, which is no cycle by itself.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

when ODIN_OS == .Linux {
	f :: proc() {
		f()
	}
} else {
	f :: proc() {}
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:4: recursion: core/a: f" + SELF})
}

@(test)
test_two_cycles_are_two_findings_and_the_cycles_do_not_merge :: proc(t: ^testing.T) {
	// a and b are one cycle, c and d another, and a calls c. f calls itself and g, and g does not
	// call back.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

a :: proc() {
	b()
	c()
}

b :: proc() {
	a()
}

c :: proc() {
	d()
}

d :: proc() {
	c()
}

f :: proc() {
	f()
	g()
}

g :: proc() {}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/a/a.odin:3: recursion: core/a: a, b" + EACH_OTHER,
			"core/a/a.odin:12: recursion: core/a: c, d" + EACH_OTHER,
			"core/a/a.odin:20: recursion: core/a: f" + SELF,
		},
	)
}

@(test)
test_a_cycle_of_three_names_its_members_in_byte_order :: proc(t: ^testing.T) {
	// top calls outer, which calls its nested inner, which calls top. The members are sorted by
	// their display names, and the finding is at outer, the member on the smallest line.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

top :: proc() {
	outer()
}

outer :: proc() {
	inner :: proc() {
		top()
	}
	inner()
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{"core/a/a.odin:3: recursion: core/a: outer, outer.inner, top" + EACH_OTHER},
	)
}

@(test)
test_a_fully_listed_cycle_is_no_finding :: proc(t: ^testing.T) {
	tree := fixture(
		WITH_RECURSION + "| `core/a` | `a`, `b` | The depth of the input. |\n",
		src("core/a/a.odin", `package a

a :: proc() {
	b()
}

b :: proc() {
	a()
}
`),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_partly_listed_cycle_is_one_finding_that_names_all_members :: proc(t: ^testing.T) {
	source := src("core/a/a.odin", `package a

a :: proc() {
	b()
}

b :: proc() {
	a()
}
`)
	expect_findings(
		t,
		fixture(WITH_RECURSION + "| `core/a` | `a` | The depth of the input. |\n", source),
		{"core/a/a.odin:3: recursion: core/a: a, b" + EACH_OTHER},
	)
	// A name listed by two rows of the package counts for both.
	expect_findings(
		t,
		fixture(
			WITH_RECURSION + "| `core/a` | `a` | One. |\n" + "| `core/a` | `b` | Two. |\n",
			source,
		),
		{},
	)
}

@(test)
test_the_recursion_table_of_one_package_does_not_list_the_procedures_of_another :: proc(
	t: ^testing.T,
) {
	// core/a has the cycle and core/b has the row that lists it.
	cycle := src("core/a/a.odin", `package a

a :: proc() {
	b()
}

b :: proc() {
	a()
}
`)
	tree := fixture(
		WITH_RECURSION_AB + "| `core/b` | `a`, `b` | The depth of the input. |\n",
		cycle,
		src("core/b/b.odin", "package b\n"),
	)
	expect_findings(
		t,
		tree,
		{
			"core/a/a.odin:3: recursion: core/a: a, b" + EACH_OTHER,
			"docs/core.md:8: recursion-not-found: the row of core/b lists a, which is in no cycle of core/b",
			"docs/core.md:8: recursion-not-found: the row of core/b lists b, which is in no cycle of core/b",
		},
	)
}

@(test)
test_a_listed_name_that_is_in_no_cycle_is_a_finding :: proc(t: ^testing.T) {
	// f is not recursive, unknown is no procedure, and core/zzz has no source.
	tree := fixture(
		WITH_RECURSION +
		"| `core/a` | `f`, `unknown` | The depth of the input. |\n" +
		"| `core/zzz` | `h` | The depth of the input. |\n",
		src("core/a/a.odin", "package a\n\nf :: proc() {}\n"),
	)
	expect_findings(
		t,
		tree,
		{
			"docs/core.md:7: recursion-not-found: the row of core/a lists f, which is in no cycle of core/a",
			"docs/core.md:7: recursion-not-found: the row of core/a lists unknown, which is in no cycle of core/a",
			"docs/core.md:8: recursion-not-found: the row of core/zzz lists h, which is in no cycle of core/zzz",
		},
	)
}

@(test)
test_a_package_with_a_source_that_does_not_parse_has_no_recursion_not_found :: proc(
	t: ^testing.T,
) {
	// The source that does not parse may declare what the row lists, and it takes no part.
	tree := fixture(
		WITH_RECURSION + "| `core/a` | `f` | The depth of the input. |\n",
		src("core/a/a.odin", "package a\n\nx := \"never closed\n"),
	)
	findings := check(tree, context.temp_allocator)
	if !testing.expectf(
		t,
		len(findings) == 1,
		"want 1 parse finding, got %d:\n%s",
		len(findings),
		list_text(finding_lines(tree)),
	) {
		return
	}
	testing.expect_value(t, findings[0].rule, "parse")
	testing.expect_value(t, findings[0].file, "core/a/a.odin")

	// A test file that does not parse does not hide the sources of the package.
	tree = fixture(
		WITH_RECURSION + "| `core/a` | `f` | The depth of the input. |\n",
		src("core/a/a.odin", "package a\n\nf :: proc() {}\n"),
		src("core/a/a_test.odin", "package a\n\nx := \"never closed\n"),
	)
	lines := finding_lines(tree)
	if !testing.expectf(t, len(lines) == 2, "want 2 findings, got:\n%s", list_text(lines)) {
		return
	}
	testing.expect_value(
		t,
		lines[1],
		"docs/core.md:7: recursion-not-found: the row of core/a lists f, which is in no cycle of core/a",
	)
}

@(test)
test_a_file_private_procedure_is_seen_only_in_its_own_file :: proc(t: ^testing.T) {
	// Each file declares a file-private helper. Only the one in a.odin is recursive, and the call
	// in b.odin is a call of its own helper. The line of a declaration is the line of its name,
	// not of its attribute.
	a := src("core/a/a.odin", `package a

@(private = "file")
helper :: proc() {
	helper()
}
`)
	b := src(
		"core/a/b.odin",
		`package a

@(private = "file")
helper :: proc() {}

use_helper :: proc() {
	helper()
}
`,
	)
	expected := []string{"core/a/a.odin:4: recursion: core/a: helper" + SELF}
	expect_findings(t, fixture(TABLE_A, a, b), expected)
	expect_findings(t, fixture(TABLE_A, b, a), expected)
}

@(test)
test_a_file_private_procedure_of_another_file_is_not_called :: proc(t: ^testing.T) {
	// helper of a.odin calls top, and top calls the helper of its own file. If top saw the helper
	// of a.odin there would be a cycle.
	a := src("core/a/a.odin", `package a

@(private = "file")
helper :: proc() {
	top()
}
`)
	b := src(
		"core/a/b.odin",
		`package a

@(private = "file")
helper :: proc() {}

top :: proc() {
	helper()
}
`,
	)
	expect_findings(t, fixture(TABLE_A, a, b), {})
	expect_findings(t, fixture(TABLE_A, b, a), {})
}

@(test)
test_the_file_tag_makes_every_procedure_of_the_file_private :: proc(t: ^testing.T) {
	// helper is private to a.odin by its tag, so top in b.odin does not call it.
	tagged := src("core/a/a.odin", `#+private file
package a

helper :: proc() {
	top()
}
`)
	caller := src("core/a/b.odin", `package a

top :: proc() {
	helper()
}
`)
	expect_findings(t, fixture(TABLE_A, tagged, caller), {})

	// The same by attribute, on the declaration that top does not see.
	attributed := src(
		"core/a/a.odin",
		`package a

@(private = "file")
helper :: proc() {
	top()
}
`,
	)
	expect_findings(t, fixture(TABLE_A, attributed, caller), {})

	// A package-private procedure, by attribute or by tag, is seen from every file. The name of
	// helper is on line 4 in each of them.
	package_private := []string {
		"package a\n\n@(private)\nhelper :: proc() {\n\ttop()\n}\n",
		"package a\n\n@(private = \"package\")\nhelper :: proc() {\n\ttop()\n}\n",
		"#+private\npackage a\n\nhelper :: proc() {\n\ttop()\n}\n",
	}
	for text in package_private {
		expect_findings(
			t,
			fixture(TABLE_A, src("core/a/a.odin", text), caller),
			{"core/a/a.odin:4: recursion: core/a: helper, top" + EACH_OTHER},
		)
	}
}

@(test)
test_a_nested_procedure_is_seen_only_inside_its_parent :: proc(t: ^testing.T) {
	// Both f and g have a nested helper. The helper of g calls g, so g and g.helper are a cycle,
	// and the helper of f is not part of it.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

f :: proc() {
	helper :: proc() {}
	helper()
}

g :: proc() {
	helper :: proc() {
		g()
	}
	helper()
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:8: recursion: core/a: g, g.helper" + EACH_OTHER})
}

@(test)
test_nested_procedures_of_one_parent_see_each_other :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

outer :: proc() {
	first :: proc() {
		second()
	}
	second :: proc() {
		first()
	}
	first()
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{"core/a/a.odin:4: recursion: core/a: outer.first, outer.second" + EACH_OTHER},
	)
}

@(test)
test_an_outer_procedure_calling_its_nested_procedure_is_no_finding :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_A,
		src("core/a/a.odin", `package a

outer :: proc() {
	inner :: proc() {}
	inner()
}
`),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_nested_procedure_with_the_name_of_its_parent_shadows_it :: proc(t: ^testing.T) {
	// The f of the call is the nested f, not the procedure that holds it.
	tree := fixture(
		TABLE_A,
		src("core/a/a.odin", `package a

f :: proc() {
	f :: proc() {}
	f()
}
`),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_local_declaration_with_the_name_of_a_procedure_is_no_call_of_it :: proc(t: ^testing.T) {
	// f declares and calls its own g, while the g of the file calls f.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

f :: proc() {
	g := proc() {}
	g()
}

g :: proc() {
	f()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_what_a_statement_declares_is_no_call :: proc(t: ^testing.T) {
	// Each procedure calls f, and f declares its name in another way: as a type switch's value, a
	// range's value, a loop label, a polymorphic type, an unrolled range's value, an if's
	// variable, a parameter, and a result.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

from_switch :: proc() {
	f(nil, nil, 0, 0)
}

from_range :: proc() {
	f(nil, nil, 0, 0)
}

from_label :: proc() {
	f(nil, nil, 0, 0)
}

from_poly :: proc() {
	f(nil, nil, 0, 0)
}

from_unroll :: proc() {
	f(nil, nil, 0, 0)
}

from_if :: proc() {
	f(nil, nil, 0, 0)
}

from_param :: proc() {
	f(nil, nil, 0, 0)
}

from_result :: proc() {
	f(nil, nil, 0, 0)
}

f :: proc(x: any, items: []int, from_param: int, m: $from_poly) -> (from_result: int) {
	switch from_switch in x {
	case int:
		_ = from_switch
	}
	for from_range in items {
		_ = from_range
	}
	from_label: for {
		break from_label
	}
	#unroll for from_unroll in ([2]int{1, 2}) {
	}
	if from_if := 1; from_if > 0 {
	}
	return
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_the_members_of_a_local_type_are_no_call :: proc(t: ^testing.T) {
	// f declares an enum with a member g and a bit field with a field h, and the g and the h of
	// the file call f.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

f :: proc() {
	E :: enum {
		g,
	}
	B :: bit_field u8 {
		h: u8 | 8,
	}
	e: E = .g
	_ = e
}

g :: proc() {
	f()
}

h :: proc() {
	f()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_selector_field_is_no_call :: proc(t: ^testing.T) {
	// destroy of core/a calls destroy of the package it imports, and f reads a field named f.
	text := TABLE_START + "| `core/a` | R | `b` | none |\n" + "| `core/b` | R | none | none |\n"
	tree := fixture(
		text,
		src("core/a/a.odin", `package a

import "../b"

destroy :: proc() {
	b.destroy()
}
`),
		src("core/b/b.odin", "package b\n\ndestroy :: proc() {}\n"),
	)
	expect_findings(t, tree, {})

	tree = fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

S :: struct {
	f: int,
}

f :: proc(s: S) -> int {
	return s.f
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_the_key_of_a_field_value_is_no_call :: proc(t: ^testing.T) {
	// f writes S{f = 1} and calls h(f = 1).
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

S :: struct {
	f: int,
}

h :: proc(f: int) {}

f :: proc() {
	s := S{f = 1}
	_ = s
	h(f = 1)
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_an_implicit_selector_is_no_call :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

E :: enum {
	f,
	g,
}

f :: proc() {
	e: E = .f
	_ = e
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_recursion_in_a_test_file_is_no_finding :: proc(t: ^testing.T) {
	// A test may recurse, and its procedures take no part in the graph of the package.
	tree := fixture(
		TABLE_A,
		src("core/a/a.odin", "package a\n"),
		src("core/a/a_test.odin", `package a

f :: proc() {
	f()
}
`),
	)
	expect_findings(t, tree, {})

	// A procedure of a test that a file of the package seems to call is not a node either.
	tree = fixture(
		TABLE_A,
		src("core/a/a.odin", `package a

g :: proc() {
	f()
}
`),
		src("core/a/a_test.odin", `package a

f :: proc() {
	g()
}
`),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_call_to_a_foreign_procedure_is_no_cycle :: proc(t: ^testing.T) {
	// A procedure of a foreign block has no body, so it calls nothing. The second one has a call in
	// its signature, which would make a cycle with g if it counted.
	text := TABLE_START + "| `core/a` | R | `system:c` | none |\n"
	tree := fixture(
		text,
		src(
			"core/a/a.odin",
			`package a

foreign import lib "system:c"

foreign lib {
	ext :: proc() ---
	ext_with_default :: proc(n: int = g()) ---
}

g :: proc() {
	ext()
	ext_with_default()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_local_that_shadows_the_procedure_hides_its_calls_in_that_procedure :: proc(t: ^testing.T) {
	// The documented limit of the check: it follows names, and a name that the procedure
	// declares anywhere is not a call of the procedure of that name.
	tree := fixture(
		TABLE_A,
		src("core/a/a.odin", `package a

f :: proc() {
	{
		f := 1
		_ = f
	}
	f()
}
`),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_call_through_a_procedure_value_is_not_seen :: proc(t: ^testing.T) {
	// The other documented limit: a callback, a field, or a constant that renames a procedure
	// holds the procedure, not its name.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

S :: struct {
	run: proc(),
}

f :: proc(s: S) {
	s.run()
}

g :: proc() {
	f(S{run = nil})
}
`,
		),
	)
	expect_findings(t, tree, {})

	tree = fixture(
		TABLE_A,
		src("core/a/a.odin", `package a

alias :: f

f :: proc() {
	alias()
}
`),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_field_of_a_local_type_does_not_hide_a_call :: proc(t: ^testing.T) {
	// place declares a struct with a field named place and calls place. The field is no declaration
	// of the procedure's own, so the call is a call of the procedure.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

place :: proc(n: int) -> int {
	Item :: struct {
		place: int,
	}
	item := Item{}
	if n > 0 {
		item.place = place(n - 1)
	}
	return item.place
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: place" + SELF})

	// The same for a field of a bit field and of a struct inside a union.
	tree = fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

place :: proc(n: int) {
	B :: bit_field u8 {
		place: u8 | 8,
	}
	U :: union {
		struct {
			place: int,
		},
	}
	if n > 0 {
		place(n - 1)
	}
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: place" + SELF})
}

@(test)
test_a_parameter_of_a_procedure_type_does_not_hide_a_call :: proc(t: ^testing.T) {
	// The parameter walk belongs to the type that each is, not to walk.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

walk :: proc(n: int, each: proc(walk: int)) {
	each(n)
	if n > 0 {
		walk(n - 1, each)
	}
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: walk" + SELF})

	// The same for a result of a procedure type, and for a type held by a variable.
	tree = fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

walk :: proc(n: int) {
	hook: proc() -> (walk: int)
	_ = hook
	if n > 0 {
		walk(n - 1)
	}
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: walk" + SELF})
}

@(test)
test_a_field_that_has_the_name_of_a_procedure_is_no_call_of_it :: proc(t: ^testing.T) {
	// f declares a struct with a field g, and the g of the file calls f. The field is not a use of g.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

f :: proc() {
	S :: struct {
		g: int,
	}
	s := S{}
	_ = s
}

g :: proc() {
	f()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_the_parameters_and_results_of_a_literal_still_hide_a_procedure :: proc(t: ^testing.T) {
	// The parameter and the result of the node's own literal, and those of an anonymous literal in
	// its region, are declared names of the region: neither is a call of the g or the h of the
	// file, which call f.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

f :: proc(g: int) -> (h: int) {
	_ = g
	return h
}

g :: proc() {
	f(0)
}

h :: proc() {
	f(0)
}

k :: proc() {
	callback := proc(l: int) -> (m: int) {
		_ = l
		return m
	}
	_ = callback
}

l :: proc() {
	k()
}

m :: proc() {
	k()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_deferred_procedure_is_called_by_the_procedure_that_carries_it :: proc(t: ^testing.T) {
	// finish is the deferred_out of start, so calling start calls finish, and finish calls start.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

@(deferred_out = finish)
start :: proc(n: int) -> int {
	return n
}

finish :: proc(n: int) {
	if n > 0 {
		_ = start(n - 1)
	}
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:4: recursion: core/a: finish, start" + EACH_OTHER})
}

@(test)
test_every_deferred_attribute_counts_as_a_call :: proc(t: ^testing.T) {
	keys := [?]string {
		"deferred_in",
		"deferred_out",
		"deferred_in_out",
		"deferred_none",
		"deferred_after_all",
	}
	for key in keys {
		text := strings.concatenate(
			{
				"package a\n\n@(",
				key,
				" = finish)\nstart :: proc() {}\n\nfinish :: proc() {\n\tstart()\n}\n",
			},
			context.temp_allocator,
		)
		expect_findings(
			t,
			fixture(TABLE_A, src("core/a/a.odin", text)),
			{"core/a/a.odin:4: recursion: core/a: finish, start" + EACH_OTHER},
		)
	}

	// Other attributes are no calls: a key that does not start with deferred_, and an attribute
	// that holds a name for something else.
	text := "package a\n\n@(private = \"package\", link_name = finish, require_results)\nstart :: proc() {}\n\nfinish :: proc() {\n\tstart()\n}\n"
	expect_findings(t, fixture(TABLE_A, src("core/a/a.odin", text)), {})
}

@(test)
test_a_deferred_procedure_that_does_not_lead_back_is_no_finding :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

@(deferred_out = end_frame)
begin_frame :: proc() -> int {
	return 0
}

end_frame :: proc(frame: int) {
}

draw :: proc() {
	_ = begin_frame()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_deferred_name_that_is_not_a_plain_name_is_ignored :: proc(t: ^testing.T) {
	// The value is a selector into another package, which cannot lead back. The finish of this
	// package calls start, and it is not the one that the attribute names. A number names nothing.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

@(deferred_out = other.finish)
start :: proc() {}

@(deferred_none = 1)
second :: proc() {}

finish :: proc() {
	start()
	second()
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_name_that_the_procedure_declares_does_not_hide_its_deferred_procedure :: proc(
	t: ^testing.T,
) {
	// Odin resolves the attribute where start is declared, not in start's body, so the finish that
	// start declares for itself is no finish of the attribute.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

@(deferred_none = finish)
start :: proc() {
	finish := 1
	_ = finish
}

finish :: proc() {
	start()
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:4: recursion: core/a: finish, start" + EACH_OTHER})
}

@(test)
test_a_deferred_procedure_of_a_nested_procedure_is_found_in_the_scope_of_its_parent :: proc(
	t: ^testing.T,
) {
	// inner and inner_end are both declared in outer, and inner_end calls inner.
	tree := fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

outer :: proc() {
	@(deferred_none = inner_end)
	inner :: proc() {}

	inner_end :: proc() {
		inner()
	}
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{"core/a/a.odin:5: recursion: core/a: outer.inner, outer.inner_end" + EACH_OTHER},
	)

	// The attribute is resolved in outer, where outer.end is declared, and not in inner, which
	// has an end of its own that calls nothing.
	tree = fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

outer :: proc() {
	@(deferred_none = end)
	inner :: proc() {
		end :: proc() {}
	}

	end :: proc() {
		inner()
	}
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{"core/a/a.odin:5: recursion: core/a: outer.end, outer.inner" + EACH_OTHER},
	)

	// A nested procedure whose deferred procedure is declared at the scope of the file.
	tree = fixture(
		TABLE_A,
		src(
			"core/a/a.odin",
			`package a

outer :: proc() {
	@(deferred_none = finish)
	inner :: proc() {}
	inner()
}

finish :: proc() {
	outer()
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{"core/a/a.odin:3: recursion: core/a: finish, outer, outer.inner" + EACH_OTHER},
	)
}

@(test)
test_a_deferred_name_follows_the_scope_of_the_file :: proc(t: ^testing.T) {
	// The finish of b.odin is file-private, so the attribute of start in a.odin does not name it,
	// and the finish of a.odin does not call start.
	a := src(
		"core/a/a.odin",
		`package a

@(deferred_none = finish)
start :: proc() {}

@(private = "file")
finish :: proc() {}
`,
	)
	b := src("core/a/b.odin", `package a

@(private = "file")
finish :: proc() {
	start()
}
`)
	expect_findings(t, fixture(TABLE_A, a, b), {})
	expect_findings(t, fixture(TABLE_A, b, a), {})

	// A procedure of another file that is not private is the one that the attribute names.
	c := src("core/a/c.odin", `package a

only_here :: proc() {
	start()
}
`)
	d := src("core/a/d.odin", `package a

@(deferred_none = only_here)
start :: proc() {}
`)
	expect_findings(
		t,
		fixture(TABLE_A, c, d),
		{"core/a/c.odin:3: recursion: core/a: only_here, start" + EACH_OTHER},
	)
}

@(test)
test_a_foreign_procedure_has_no_body_but_its_deferred_procedure_counts :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | `system:c` | none |\n"
	tree := fixture(
		text,
		src(
			"core/a/a.odin",
			`package a

foreign import lib "system:c"

foreign lib {
	@(deferred_none = finish)
	ext :: proc() ---
}

finish :: proc() {
	ext()
}
`,
		),
	)
	expect_findings(t, tree, {"core/a/a.odin:7: recursion: core/a: ext, finish" + EACH_OTHER})
}

@(test)
test_the_cycles_of_two_packages_are_reported_by_package :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_AB,
		src("core/b/b.odin", "package b\n\nx :: proc() {\n\tx()\n}\n"),
		src("core/a/a.odin", "package a\n\nf :: proc() {\n\tf()\n}\n"),
	)
	expect_findings(
		t,
		tree,
		{
			"core/a/a.odin:3: recursion: core/a: f" + SELF,
			"core/b/b.odin:3: recursion: core/b: x" + SELF,
		},
	)
}

@(test)
test_recursion_is_found_without_a_table_of_packages :: proc(t: ^testing.T) {
	// The table of packages is missing, which is the finding that the import rules leave. The
	// recursion rule does not depend on it.
	tree := fixture("", src("core/a/a.odin", "package a\n\nf :: proc() {\n\tf()\n}\n"))
	expect_findings(t, tree, {"core/a/a.odin:3: recursion: core/a: f" + SELF, MISSING_HEADER})
}

// The findings of a malformed recursion table. The sources have a procedure that calls itself, so
// that a row that is kept lists it and a row that is dropped leaves its finding.
SELF_RECURSIVE :: Source {
	path = "core/a/a.odin",
	text = "package a\n\nf :: proc() {\n\tf()\n}\n",
}

@(test)
test_a_recursion_table_without_its_separator_is_not_read :: proc(t: ^testing.T) {
	finding := "docs/core.md:6: table: the line after the header of the recursion table is not its separator"
	cycle := "core/a/a.odin:3: recursion: core/a: f" + SELF
	// A row in place of the separator.
	text := TABLE_A + "\n" + RECURSION_HEADER + "\n| `core/a` | `f` | The depth. |\n"
	expect_findings(t, fixture(text, SELF_RECURSIVE), {cycle, finding})
	// Nothing after the header.
	expect_findings(t, fixture(TABLE_A + "\n" + RECURSION_HEADER, SOURCE_A), {finding})
}

@(test)
test_a_recursion_row_with_the_wrong_number_of_cells_is_dropped :: proc(t: ^testing.T) {
	text := WITH_RECURSION + "| `core/a` | `f` |\n" + "| `core/a` | `f` | bound | more |\n"
	expect_findings(
		t,
		fixture(text, SOURCE_A),
		{
			"docs/core.md:7: table: the row has 2 cells, not 3",
			"docs/core.md:8: table: the row has 4 cells, not 3",
		},
	)
	// The dropped row lists nothing, so the cycle is a finding.
	expect_findings(
		t,
		fixture(WITH_RECURSION + "| `core/a` | `f` |\n", SELF_RECURSIVE),
		{
			"core/a/a.odin:3: recursion: core/a: f" + SELF,
			"docs/core.md:7: table: the row has 2 cells, not 3",
		},
	)
}

@(test)
test_a_recursion_package_cell_must_be_one_backticked_directory_under_core :: proc(t: ^testing.T) {
	text :=
		WITH_RECURSION +
		"| `snapshot` | `f` | bound |\n" +
		"| core/b | `f` | bound |\n" +
		"| `core/` | `f` | bound |\n" +
		"| `core/c` and `core/d` | `f` | bound |\n" +
		"| `core/../e` | `f` | bound |\n" +
		"|  | `f` | bound |\n"
	expect_findings(
		t,
		fixture(text, SOURCE_A),
		{
			"docs/core.md:7: table: the package cell `snapshot` is not one backticked directory under core/",
			"docs/core.md:8: table: the package cell core/b is not one backticked directory under core/",
			"docs/core.md:9: table: the package cell `core/` is not one backticked directory under core/",
			"docs/core.md:10: table: the package cell `core/c` and `core/d` is not one backticked directory under core/",
			"docs/core.md:11: table: the package cell `core/../e` is not one backticked directory under core/",
			"docs/core.md:12: table: the package cell  is not one backticked directory under core/",
		},
	)
}

@(test)
test_a_procedures_item_must_be_one_backticked_name :: proc(t: ^testing.T) {
	// The valid item of the cell is kept, so f is listed and its cycle is no finding.
	text := WITH_RECURSION + "| `core/a` | `f`, g, `a b`, `x-y`, `p.q_1` | bound |\n"
	expect_findings(
		t,
		fixture(text, SELF_RECURSIVE),
		{
			"docs/core.md:7: recursion-not-found: the row of core/a lists p.q_1, which is in no cycle of core/a",
			"docs/core.md:7: table: the Procedures of core/a: `a b` is not one backticked name",
			"docs/core.md:7: table: the Procedures of core/a: `x-y` is not one backticked name",
			"docs/core.md:7: table: the Procedures of core/a: g is not one backticked name",
		},
	)
	// An empty cell, and an empty item as a trailing comma leaves it.
	expect_findings(
		t,
		fixture(WITH_RECURSION + "| `core/a` |  | bound |\n", SELF_RECURSIVE),
		{
			"core/a/a.odin:3: recursion: core/a: f" + SELF,
			"docs/core.md:7: table: the Procedures of core/a:  is not one backticked name",
		},
	)
	expect_findings(
		t,
		fixture(WITH_RECURSION + "| `core/a` | `f`, | bound |\n", SELF_RECURSIVE),
		{"docs/core.md:7: table: the Procedures of core/a:  is not one backticked name"},
	)
}

@(test)
test_a_procedure_listed_twice_is_one_finding_per_repeat :: proc(t: ^testing.T) {
	text := WITH_RECURSION + "| `core/a` | `f`, `f`, `f` | bound |\n"
	expect_findings(
		t,
		fixture(text, SELF_RECURSIVE),
		{
			"docs/core.md:7: table: the Procedures of core/a list f twice",
			"docs/core.md:7: table: the Procedures of core/a list f twice",
		},
	)
}

@(test)
test_a_row_must_say_what_bounds_the_depth :: proc(t: ^testing.T) {
	// The row is kept, so the cycle that it lists is no finding of its own.
	expect_findings(
		t,
		fixture(WITH_RECURSION + "| `core/a` | `f` |  |\n", SELF_RECURSIVE),
		{"docs/core.md:7: table: the row of core/a says nothing about what bounds the depth"},
	)
}

@(test)
test_a_document_without_a_recursion_table_allows_no_cycle :: proc(t: ^testing.T) {
	// Even a table of packages that is followed by other tables.
	text := TABLE_A + "\n| Name | Value |\n| --- | --- |\n| `f` | 1 |\n"
	expect_findings(
		t,
		fixture(text, SELF_RECURSIVE),
		{"core/a/a.odin:3: recursion: core/a: f" + SELF},
	)
}
