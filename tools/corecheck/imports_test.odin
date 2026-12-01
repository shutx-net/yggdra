package corecheck

import "core:testing"

// The tests of the import rules, on trees written out in memory. A source is written in a raw
// string (the sources hold no backtick), and a table in a double-quoted string. Line 1 of a
// source is its package clause, and line 3 usually its first import.

// What follows "<file>:<line>: import-not-listed: <dir> imports <token>".
NOT_LISTED :: ", which its row in docs/core.md does not list under Imports"

// What follows "<file>:<line>: rlgl: <dir> imports ".
RLGL_IMPORT :: "vendor:raylib/rlgl, which does not link under nixpkgs' Odin; declare the procedures as core/renderer/rlgl.odin does (development.md#raylib-under-nix)"

@(test)
test_a_tree_that_matches_its_table_has_no_finding :: proc(t: ^testing.T) {
	text :=
		TABLE_START +
		"| `core/snapshot` | R | none | none |\n" +
		"| `core/graph` | R | `snapshot` | none |\n" +
		"| `core/renderer` | R | `vendor:raylib`, `system:raylib`, `graph` | raylib |\n"
	tree := fixture(
		text,
		src(
			"core/snapshot/snapshot.odin",
			`package snapshot

import "base:runtime"
import "core:fmt"
`,
		),
		src("core/snapshot/snapshot_test.odin", `package snapshot

import "core:testing"
`),
		// An unaliased and an aliased import of the same package name the same key, and an
		// aliased import of a core: package needs no row.
		src("core/graph/graph.odin", `package graph

import "../snapshot"
import f "core:fmt"
`),
		src("core/graph/index.odin", `package graph

import snap "../snapshot"
`),
		src(
			"core/renderer/rlgl.odin",
			`package renderer

foreign import raylib_system "system:raylib"
`,
		),
		src(
			"core/renderer/draw.odin",
			`package renderer

import rl "vendor:raylib"
import "../graph"
`,
		),
		// A test may import what the Imports of its package reach: graph, and snapshot through it.
		src(
			"core/renderer/draw_test.odin",
			`package renderer

import "../graph"
import "../snapshot"
import "core:testing"
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_relative_path_names_a_directory_by_its_segments :: proc(t: ^testing.T) {
	text :=
		TABLE_START +
		"| `core/a` | R | `core/a/sub` | none |\n" +
		"| `core/a/sub` | R | none | none |\n"
	sources := [?]Source {
		src("core/a/a.odin", `package a

import "./sub"
import x "../a/./sub/"
`),
		src("core/a/sub/sub.odin", "package sub\n"),
	}
	expect_findings(t, fixture(text, ..sources[:]), {})
	// A key that is not one segment below core/ is shown as it is.
	expect_findings(
		t,
		fixture(
			TABLE_START + "| `core/a` | R | none | none |\n",
			src("core/a/a.odin", "package a\n\nimport \"./sub\"\n"),
		),
		{"core/a/a.odin:3: import-not-listed: core/a imports core/a/sub" + NOT_LISTED},
	)
}

@(test)
test_a_file_imports_a_package_that_its_row_does_not_list :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | none | none |\n"
	tree := fixture(
		text,
		src(
			"core/a/a.odin",
			`package a

import b "../b"
import "../b"
import "vendor:raylib"
import "shared:x"
import "../../third_party/odin-imgui"
import "core:fmt"
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/a/a.odin:3: import-not-listed: core/a imports b" + NOT_LISTED,
			"core/a/a.odin:4: import-not-listed: core/a imports b" + NOT_LISTED,
			"core/a/a.odin:5: import-not-listed: core/a imports vendor:raylib" + NOT_LISTED,
			"core/a/a.odin:6: import-not-listed: core/a imports shared:x" + NOT_LISTED,
			"core/a/a.odin:7: import-not-listed: core/a imports third_party/odin-imgui" +
			NOT_LISTED,
		},
	)
}

@(test)
test_a_test_may_import_what_the_imports_reach_and_nothing_else :: proc(t: ^testing.T) {
	text :=
		TABLE_START +
		"| `core/a` | R | `b` | none |\n" +
		"| `core/b` | R | `c` | none |\n" +
		"| `core/c` | R | none | none |\n"
	tree := fixture(
		text,
		src("core/a/a.odin", "package a\n\nimport \"../b\"\n"),
		src("core/b/b.odin", "package b\n\nimport \"../c\"\n"),
		src("core/c/c.odin", "package c\n"),
		// b is listed, and c is reached through b. d is neither.
		src(
			"core/a/a_test.odin",
			`package a

import "../b"
import "../c"
import "../d"
import "core:testing"
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/a/a_test.odin:5: import-not-listed: a test of core/a imports d, which neither the Imports of core/a in docs/core.md list nor those packages reach",
		},
	)
}

@(test)
test_a_listed_import_that_no_other_file_than_a_test_uses :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | `b`, `c` | none |\n"
	// c is imported by the test only, which does not count.
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n\nimport \"../b\"\n"),
			src("core/a/a_test.odin", "package a\n\nimport \"../b\"\nimport \"../c\"\n"),
		),
		{
			"docs/core.md:3: import-not-used: the row of core/a lists c under Imports, but no file of core/a other than its tests imports it",
		},
	)
	// No file imports anything, so each entry is reported.
	expect_findings(
		t,
		fixture(text, src("core/a/a.odin", "package a\n")),
		{
			"docs/core.md:3: import-not-used: the row of core/a lists b under Imports, but no file of core/a other than its tests imports it",
			"docs/core.md:3: import-not-used: the row of core/a lists c under Imports, but no file of core/a other than its tests imports it",
		},
	)
}

@(test)
test_a_relative_import_may_not_leave_the_repository :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | none | none |\n"
	tree := fixture(
		text,
		src(
			"core/a/a.odin",
			`package a

import "../../../outside"
import "/etc/passwd"
import "../../inside"
`,
		),
	)
	// The first path pops above the root, the second is absolute, and the third stops at the
	// root, which is allowed (it is only not listed).
	expect_findings(
		t,
		tree,
		{
			"core/a/a.odin:3: import-path: ../../../outside leads outside the repository",
			"core/a/a.odin:4: import-path: /etc/passwd leads outside the repository",
			"core/a/a.odin:5: import-not-listed: core/a imports inside" + NOT_LISTED,
		},
	)
}

@(test)
test_a_foreign_import_path_must_be_a_string_literal :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | `system:raylib` | raylib |\n"
	tree := fixture(
		text,
		src("core/a/a.odin", `package a

foreign import lib {
	LIB_PATH,
	"system:raylib",
}
`),
	)
	expect_findings(
		t,
		tree,
		{"core/a/a.odin:4: import-path: a foreign import that is not a string literal"},
	)
}

@(test)
test_a_foreign_import_in_a_when_block_is_read :: proc(t: ^testing.T) {
	source := src(
		"core/a/a.odin",
		`package a

when ODIN_OS == .Linux {
	foreign import lib "system:raylib"
} else {
	foreign import lib "../../third_party/libother.a"
}
`,
	)
	// Unlisted, in both branches.
	expect_findings(
		t,
		fixture(TABLE_START + "| `core/a` | R | none | none |\n", source),
		{
			"core/a/a.odin:4: import-not-listed: core/a imports system:raylib" + NOT_LISTED,
			"core/a/a.odin:6: import-not-listed: core/a imports third_party/libother.a" +
			NOT_LISTED,
		},
	)
	// Listed.
	expect_findings(
		t,
		fixture(
			TABLE_START +
			"| `core/a` | R | `system:raylib`, `third_party/libother.a` | raylib |\n",
			source,
		),
		{},
	)
}

@(test)
test_vendor_raylib_rlgl_is_refused_wherever_it_is_imported :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | `vendor:raylib` | raylib |\n"
	// In a file and in a test, although vendor:raylib is listed. The import gets no
	// import-not-listed finding.
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n\nimport \"vendor:raylib\"\n"),
			src("core/a/b.odin", "package a\n\nimport rl \"vendor:raylib/rlgl\"\n"),
			src("core/a/a_test.odin", "package a\n\nimport \"vendor:raylib/rlgl\"\n"),
		),
		{
			"core/a/a_test.odin:3: rlgl: core/a imports " + RLGL_IMPORT,
			"core/a/b.odin:3: rlgl: core/a imports " + RLGL_IMPORT,
		},
	)
	// A package without a row.
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n\nimport \"vendor:raylib\"\n"),
			src("core/z/z.odin", "package z\n\nimport \"vendor:raylib/rlgl\"\n"),
		),
		{
			"core/z: package-without-row: core/z has no row in the table of packages of docs/core.md",
			"core/z/z.odin:3: rlgl: core/z imports " + RLGL_IMPORT,
		},
	)
	// A row that lists it, and the file that imports it.
	expect_findings(
		t,
		fixture(
			TABLE_START + "| `core/a` | R | `vendor:raylib/rlgl` | raylib |\n",
			src("core/a/a.odin", "package a\n\nimport \"vendor:raylib/rlgl\"\n"),
		),
		{
			"core/a/a.odin:3: rlgl: core/a imports " + RLGL_IMPORT,
			"docs/core.md:3: rlgl: the row of core/a lists vendor:raylib/rlgl, which does not link under nixpkgs' Odin (development.md#raylib-under-nix)",
		},
	)
}

@(test)
test_a_package_without_a_row_is_one_finding_and_its_imports_are_not_checked :: proc(
	t: ^testing.T,
) {
	text := TABLE_START + "| `core/a` | R | none | none |\n"
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n"),
			src("core/b/b.odin", "package b\n\nimport \"../c\"\n"),
			src("core/b/b_test.odin", "package b\n\nimport \"../d\"\n"),
		),
		{
			"core/b: package-without-row: core/b has no row in the table of packages of docs/core.md",
		},
	)
}

@(test)
test_a_row_without_a_package_is_one_finding :: proc(t: ^testing.T) {
	// core/c has no source of its own, only core/c/sub has. core/b has a window library that
	// its Imports do not give it, which is not reported for a row that has no package.
	text :=
		TABLE_START +
		"| `core/a` | R | none | none |\n" +
		"| `core/b` | R | none | raylib |\n" +
		"| `core/c` | R | none | none |\n"
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n"),
			src("core/c/sub/s.odin", "package sub\n"),
		),
		{
			"core/c/sub: package-without-row: core/c/sub has no row in the table of packages of docs/core.md",
			"docs/core.md:4: row-without-package: core/b has no .odin file",
			"docs/core.md:5: row-without-package: core/c has no .odin file",
		},
	)
}

@(test)
test_the_window_libraries_of_a_row_are_those_its_imports_reach :: proc(t: ^testing.T) {
	// A headless row whose Imports reach a row with raylib.
	expect_findings(
		t,
		fixture(
			TABLE_START +
			"| `core/a` | R | `b` | none |\n" +
			"| `core/b` | R | `vendor:raylib` | raylib |\n",
			src("core/a/a.odin", "package a\n\nimport \"../b\"\n"),
			src("core/b/b.odin", "package b\n\nimport \"vendor:raylib\"\n"),
		),
		{
			"docs/core.md:3: window-libraries: the row of core/a gives none as its window libraries, but its imports reach raylib",
		},
	)
	// A row that declares more than it reaches.
	expect_findings(
		t,
		fixture(
			TABLE_START + "| `core/a` | R | `vendor:raylib` | raylib, Dear ImGui |\n",
			src("core/a/a.odin", "package a\n\nimport \"vendor:raylib\"\n"),
		),
		{
			"docs/core.md:3: window-libraries: the row of core/a gives raylib, Dear ImGui as its window libraries, but its imports reach raylib",
		},
	)
	// A different library from the one it reaches.
	expect_findings(
		t,
		fixture(
			TABLE_START + "| `core/a` | R | `third_party/odin-imgui` | raylib |\n",
			src("core/a/a.odin", "package a\n\nimport \"../../third_party/odin-imgui\"\n"),
		),
		{
			"docs/core.md:3: window-libraries: the row of core/a gives raylib as its window libraries, but its imports reach Dear ImGui",
		},
	)
	// Both libraries reached, none declared. A package below vendor:raylib counts as raylib.
	expect_findings(
		t,
		fixture(
			TABLE_START +
			"| `core/a` | R | `vendor:raylib/vgui`, `third_party/odin-imgui` | none |\n",
			src(
				"core/a/a.odin",
				"package a\n\nimport \"vendor:raylib/vgui\"\nimport \"../../third_party/odin-imgui\"\n",
			),
		),
		{
			"docs/core.md:3: window-libraries: the row of core/a gives none as its window libraries, but its imports reach raylib, Dear ImGui",
		},
	)
}

@(test)
test_a_table_that_lists_each_other_terminates :: proc(t: ^testing.T) {
	// Odin refuses such imports, but the reach of the table is computed without recursion and
	// ends. Both rows reach raylib through each other.
	text :=
		TABLE_START +
		"| `core/a` | R | `b` | raylib |\n" +
		"| `core/b` | R | `a`, `vendor:raylib` | raylib |\n"
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n\nimport \"../b\"\n"),
			src("core/b/b.odin", "package b\n\nimport \"../a\"\nimport \"vendor:raylib\"\n"),
		),
		{},
	)
}

@(test)
test_nothing_may_import_the_main_package :: proc(t: ^testing.T) {
	text := TABLE_START + "| `core/a` | R | `m` | none |\n" + "| `core/m` | R | none | none |\n"
	expect_findings(
		t,
		fixture(
			text,
			src("core/a/a.odin", "package a\n\nimport \"../m\"\n"),
			src("core/m/m.odin", "package main\n"),
			src("core/m/m_test.odin", "package main\n"),
		),
		{
			"docs/core.md:3: main-imported: the row of core/a lists m, the main package, which nothing may import",
		},
	)
}

@(test)
test_a_file_that_does_not_parse_has_one_finding_and_takes_part_in_no_other_rule :: proc(
	t: ^testing.T,
) {
	text := TABLE_START + "| `core/a` | R | none | none |\n" + "| `core/b` | R | `c` | none |\n"
	tree := fixture(
		text,
		// The import of b is not listed, and the file does not parse.
		src("core/a/a.odin", "package a\n\nimport \"../b\"\n\nfoo :: proc( {\n"),
		// The only file that could import c does not parse, so the row's entry is not reported
		// as unused.
		src("core/b/b.odin", "package b\n\nimport \"../c\"\nx := := 1\n"),
	)
	findings := check(tree, context.temp_allocator)
	if !testing.expectf(
		t,
		len(findings) == 2,
		"want the 2 parse findings, got %d:\n%s",
		len(findings),
		list_text(finding_lines(tree)),
	) {
		return
	}
	testing.expect_value(t, findings[0].file, "core/a/a.odin")
	testing.expect_value(t, findings[0].rule, "parse")
	testing.expect_value(t, findings[0].line, 5)
	testing.expect(t, findings[0].message != "", "the parse finding has no message")
	testing.expect_value(t, findings[1].file, "core/b/b.odin")
	testing.expect_value(t, findings[1].rule, "parse")
	testing.expect_value(t, findings[1].line, 4)
	testing.expect(t, findings[1].message != "", "the parse finding has no message")
}

@(test)
test_a_tokenizer_error_is_a_parse_finding :: proc(t: ^testing.T) {
	// An unterminated string is reported by the tokenizer, not by the parser.
	tree := fixture(
		TABLE_START + "| `core/a` | R | none | none |\n",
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
	testing.expect_value(t, findings[0].file, "core/a/a.odin")
	testing.expect_value(t, findings[0].rule, "parse")
	testing.expect_value(t, findings[0].line, 3)
}

@(test)
test_findings_are_sorted_by_file_line_rule_and_message :: proc(t: ^testing.T) {
	// The sources are given in the opposite order. The row has two findings on one line, which
	// are ordered by rule.
	text := TABLE_START + "| `core/a` | R | `b` | raylib |\n" + "| `core/c` | R | none | none |\n"
	expect_findings(
		t,
		fixture(
			text,
			src("core/c/c.odin", "package c\n\nimport \"../z\"\nimport \"../y\"\n"),
			src("core/a/a.odin", "package a\n\nimport \"../x\"\n"),
		),
		{
			"core/a/a.odin:3: import-not-listed: core/a imports x" + NOT_LISTED,
			"core/c/c.odin:3: import-not-listed: core/c imports z" + NOT_LISTED,
			"core/c/c.odin:4: import-not-listed: core/c imports y" + NOT_LISTED,
			"docs/core.md:3: import-not-used: the row of core/a lists b under Imports, but no file of core/a other than its tests imports it",
			"docs/core.md:3: window-libraries: the row of core/a gives raylib as its window libraries, but its imports reach none",
		},
	)
}

@(test)
test_a_finding_is_rendered_with_its_line_only_when_it_has_one :: proc(t: ^testing.T) {
	whole := Finding {
		file    = "core/a",
		line    = 0,
		rule    = "rule",
		message = "the message",
	}
	testing.expect_value(
		t,
		finding_text(whole, context.temp_allocator),
		"core/a: rule: the message",
	)
	at_line := Finding {
		file    = "core/a/a.odin",
		line    = 12,
		rule    = "rule",
		message = "the message",
	}
	testing.expect_value(
		t,
		finding_text(at_line, context.temp_allocator),
		"core/a/a.odin:12: rule: the message",
	)
}
