package corecheck

import "core:fmt"
import "core:strings"
import "core:testing"

// The tests of the reference rules, on trees written out in memory. A source is written in a raw
// string (the sources hold no backtick), and a document in a double-quoted string. Line 1 of a
// source is its package clause, and line 3 usually its first import.
//
// The fixture bindings are third_party/odin-imgui/imgui.odin: package imgui, one procedure with
// a #c_vararg parameter (Text), and procedures that only have a parameter named fmt or format.
// The files that use them are in core/ui, whose row lists the bindings. The files that use
// core:os and the like are in core/x, whose row lists nothing.

BINDINGS :: `package imgui

foreign import lib "system:imgui"

foreign lib {
	Text :: proc(fmt: cstring, #c_vararg args: ..any) ---
	TextUnformatted :: proc(text: cstring) ---
	SliderFloat :: proc(label: cstring, v: ^f32, v_min, v_max: f32, format: cstring = "%.3f") -> bool ---
	TextureData_Create :: proc(format: i32) ---
}
`

// The table of packages of the fixtures: core/ui imports the bindings, core/x nothing.
UI_TABLE :: TABLE_START + "| `core/ui` | R | `third_party/odin-imgui` | Dear ImGui |\n"
X_TABLE :: TABLE_START + "| `core/x` | R | none | none |\n"

// What follows "<file>:<line>: format-call: <alias>.<name>", up to the alias of the procedure to
// call instead.
TAKES_A_FORMAT :: " takes a format string, and text must never be one; call a procedure without a format, such as "

// What follows "<file>:<line>: process-state: <alias>.<name> changes <what>".
OF_THE_PROCESS :: " of the whole process; odin test runs tests in parallel, and nothing in core/ changes process-wide state"

// The tree of core/ui with these sources and the given bindings.
ui_tree :: proc(bindings: string, sources: ..Source) -> Tree {
	all := make([]Source, len(sources) + 1, context.temp_allocator)
	copy(all, sources)
	all[len(sources)] = src("third_party/odin-imgui/imgui.odin", bindings)
	return fixture(UI_TABLE, ..all)
}

// The finding that a use of <alias>.<name> in a file has, as finding_text renders it.
format_line :: proc(file: string, line: int, alias, name: string) -> string {
	return fmt.tprintf(
		"%s:%d: format-call: %s.%s%s%s.TextUnformatted",
		file,
		line,
		alias,
		name,
		TAKES_A_FORMAT,
		alias,
	)
}

process_line :: proc(file: string, line: int, alias, name, what: string) -> string {
	return fmt.tprintf(
		"%s:%d: process-state: %s.%s changes %s%s",
		file,
		line,
		alias,
		name,
		what,
		OF_THE_PROCESS,
	)
}

// A source of core/x that imports the path as imp and calls imp.<name> on line 6.
calls_through_imp :: proc(path, name: string) -> string {
	return strings.concatenate(
		{"package x\n\nimport imp \"", path, "\"\n\nf :: proc() {\n\timp.", name, "()\n}\n"},
		context.temp_allocator,
	)
}

// Checks that these are the names, in this order.
expect_names :: proc(t: ^testing.T, got: []string, expected: []string, loc := #caller_location) {
	same := len(got) == len(expected)
	if same {
		for name, i in got {
			if name != expected[i] {
				same = false
				break
			}
		}
	}
	if !same {
		testing.expectf(
			t,
			false,
			"the format procedures differ\n  want %d:\n%s\n  got %d:\n%s",
			len(expected),
			list_text(expected),
			len(got),
			list_text(got),
			loc = loc,
		)
	}
}

@(test)
test_the_format_procedures_are_the_ones_with_a_c_vararg_parameter :: proc(t: ^testing.T) {
	// SliderFloat has a parameter named format, TextureData_Create a format that is an integer,
	// and Text has a #c_vararg parameter: only Text takes a format string.
	tree := ui_tree(BINDINGS)
	expect_names(t, format_procedures(tree, context.temp_allocator), {"Text"})
}

@(test)
test_the_format_procedures_are_found_in_every_scope_sorted_and_once :: proc(t: ^testing.T) {
	tree := fixture(
		"",
		src(
			"third_party/odin-imgui/imgui.odin",
			`package imgui

foreign import lib "system:imgui"

Printf :: proc(fmt: cstring, #c_vararg args: ..any) {}

Callback :: proc(fmt: cstring, #c_vararg args: ..any)

Plain :: proc(fmt: cstring, format: i32) {}

hook: proc(fmt: cstring, #c_vararg args: ..any)

Hook := proc(fmt: cstring, #c_vararg args: ..any) {}

foreign lib {
	zed :: proc(fmt: cstring, #c_vararg args: ..any) ---
	Text :: proc(fmt: cstring, #c_vararg args: ..any) ---
	TextUnformatted :: proc(text: cstring) ---
}

when ODIN_OS == .Linux {
	foreign lib {
		Wrapped :: proc(fmt: cstring, #c_vararg args: ..any) ---
	}
} else {
	foreign lib {
		WrappedElse :: proc(fmt: cstring, #c_vararg args: ..any) ---
	}
}
`,
		),
		// The same name in a second file is one name.
		src(
			"third_party/odin-imgui/internal.odin",
			`package imgui

foreign lib {
	Alpha :: proc(a: i32, #c_vararg args: ..any) ---
	Text :: proc(fmt: cstring, #c_vararg args: ..any) ---
}
`,
		),
		// A subdirectory of the bindings and a package of core/ are not the bindings.
		src(
			"third_party/odin-imgui/sub/sub.odin",
			"package sub\n\nSub :: proc(fmt: cstring, #c_vararg args: ..any) {}\n",
		),
		src(
			"core/ui/ui.odin",
			"package ui\n\nOther :: proc(fmt: cstring, #c_vararg args: ..any) {}\n",
		),
	)
	// Bytewise: the capital letters come before zed. Hook is a variable that holds a procedure,
	// which takes a format all the same, while hook has a procedure type and no value, and
	// Callback is a type.
	expect_names(
		t,
		format_procedures(tree, context.temp_allocator),
		{"Alpha", "Hook", "Printf", "Text", "Wrapped", "WrappedElse", "zed"},
	)
}

@(test)
test_only_the_bindings_say_which_procedures_take_a_format :: proc(t: ^testing.T) {
	// Custom has a #c_vararg parameter, but it is a procedure of core/ and not of the bindings,
	// which have no Custom.
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

Custom :: proc(fmt: cstring, #c_vararg args: ..any) {}

draw :: proc() {
	imgui.Custom("a")
	Custom("a")
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_tree_without_bindings_has_no_format_procedures :: proc(t: ^testing.T) {
	tree := fixture(X_TABLE, src("core/x/x.odin", "package x\n"))
	expect_names(t, format_procedures(tree, context.temp_allocator), {})
}

@(test)
test_a_binding_source_that_does_not_parse_is_a_finding_and_gives_no_names :: proc(t: ^testing.T) {
	tree := fixture(
		TABLE_START,
		src("third_party/odin-imgui/imgui.odin", BINDINGS),
		src(
			"third_party/odin-imgui/broken.odin",
			"package imgui\n\nBroken :: proc(fmt: cstring, #c_vararg args: ..any) {\nx := := 1\n",
		),
	)
	expect_names(t, format_procedures(tree, context.temp_allocator), {"Text"})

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
	testing.expect_value(t, findings[0].file, "third_party/odin-imgui/broken.odin")
	testing.expect_value(t, findings[0].rule, "parse")
}

@(test)
test_a_call_of_a_format_procedure_is_a_finding :: proc(t: ^testing.T) {
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

draw :: proc(s: cstring) {
	imgui.Text("%s", s)
}
`,
		),
	)
	// The whole template, written out.
	expect_findings(
		t,
		tree,
		{
			"core/ui/ui.odin:6: format-call: imgui.Text takes a format string, and text must never be one; call a procedure without a format, such as imgui.TextUnformatted",
		},
	)
}

@(test)
test_the_alias_of_the_import_is_the_name_in_the_finding :: proc(t: ^testing.T) {
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import ig "../../third_party/odin-imgui"

draw :: proc(s: cstring) {
	ig.Text("%s", s)
}
`,
		),
	)
	expect_findings(t, tree, {format_line("core/ui/ui.odin", 6, "ig", "Text")})
}

@(test)
test_an_unaliased_import_is_named_by_the_package_of_the_bindings :: proc(t: ^testing.T) {
	// The directory is odin-imgui and the package clause says imgui.
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import "../../third_party/odin-imgui"

draw :: proc(s: cstring) {
	imgui.Text("%s", s)
}
`,
		),
	)
	expect_findings(t, tree, {format_line("core/ui/ui.odin", 6, "imgui", "Text")})

	// Another package clause in the bindings gives another name. imgui is then no import.
	other := ui_tree(
		"package gui\n\nforeign lib {\n\tText :: proc(fmt: cstring, #c_vararg args: ..any) ---\n}\n",
		src(
			"core/ui/ui.odin",
			`package ui

import "../../third_party/odin-imgui"

draw :: proc(s: cstring) {
	gui.Text("%s", s)
	imgui.Text("%s", s)
}
`,
		),
	)
	expect_findings(t, other, {format_line("core/ui/ui.odin", 6, "gui", "Text")})
}

@(test)
test_a_reference_without_a_call_is_a_finding :: proc(t: ^testing.T) {
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

show :: imgui.Text

draw :: proc() {
	f := imgui.Text
	_ = f
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			format_line("core/ui/ui.odin", 5, "imgui", "Text"),
			format_line("core/ui/ui.odin", 8, "imgui", "Text"),
		},
	)
}

@(test)
test_a_reference_is_found_wherever_it_is_and_in_tests :: proc(t: ^testing.T) {
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

Style :: struct {
	show: proc "c" (fmt: cstring, #c_vararg args: ..any),
}

outer :: proc(on: bool) {
	inner :: proc() {
		imgui.Text("nested")
	}
	if on {
		style := Style{show = imgui.Text}
		_ = style
	}
	when ODIN_DEBUG {
		imgui.Text("debug")
	}
	defer imgui.Text("done")
	for i in 0 ..< 3 {
		imgui.Text("%d", i)
	}
}
`,
		),
		src(
			"core/ui/ui_test.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

draw :: proc() {
	imgui.Text("test")
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			format_line("core/ui/ui.odin", 11, "imgui", "Text"),
			format_line("core/ui/ui.odin", 14, "imgui", "Text"),
			format_line("core/ui/ui.odin", 18, "imgui", "Text"),
			format_line("core/ui/ui.odin", 20, "imgui", "Text"),
			format_line("core/ui/ui.odin", 22, "imgui", "Text"),
			format_line("core/ui/ui_test.odin", 6, "imgui", "Text"),
		},
	)
}

@(test)
test_a_path_from_a_deeper_directory_names_the_bindings :: proc(t: ^testing.T) {
	text := UI_TABLE + "| `core/ui/sub` | R | `third_party/odin-imgui` | Dear ImGui |\n"
	tree := fixture(
		text,
		src("third_party/odin-imgui/imgui.odin", BINDINGS),
		src(
			"core/ui/ui.odin",
			"package ui\n\nimport imgui \"../../third_party/odin-imgui/\"\n\nf :: proc() {\n\timgui.Text(\"a\")\n}\n",
		),
		src(
			"core/ui/sub/sub.odin",
			"package sub\n\nimport g \"./../../../third_party/odin-imgui\"\n\nf :: proc() {\n\tg.Text(\"a\")\n}\n",
		),
	)
	expect_findings(
		t,
		tree,
		{
			format_line("core/ui/sub/sub.odin", 6, "g", "Text"),
			format_line("core/ui/ui.odin", 6, "imgui", "Text"),
		},
	)
}

@(test)
test_a_procedure_without_a_format_is_no_finding :: proc(t: ^testing.T) {
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

draw :: proc(s: cstring, v: ^f32) {
	imgui.TextUnformatted(s)
	imgui.SliderFloat("label", v, 0, 1)
	imgui.SliderFloat("label", v, 0, 1, "%.1f")
	imgui.TextureData_Create(1)
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_selector_that_is_not_an_import_of_the_bindings_is_no_finding :: proc(t: ^testing.T) {
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`package ui

import imgui "../../third_party/odin-imgui"
import fmt "core:fmt"

Panel :: struct {
	Text: int,
}

draw :: proc(panel: Panel) -> int {
	imgui.TextUnformatted("a")
	fmt.Text("a")
	other.Text("a")
	return panel.Text
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_test_file_that_sets_the_environment_is_a_finding :: proc(t: ^testing.T) {
	tree := fixture(
		X_TABLE,
		src("core/x/x.odin", "package x\n"),
		src(
			"core/x/x_test.odin",
			`package x

import "core:os"

test_it :: proc() {
	os.set_env("A", "B")
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/x/x_test.odin:6: process-state: os.set_env changes the environment of the whole process; odin test runs tests in parallel, and nothing in core/ changes process-wide state",
		},
	)
}

@(test)
test_a_posix_call_through_an_alias_is_a_finding :: proc(t: ^testing.T) {
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`package x

import p "core:sys/posix"

f :: proc() {
	p.chdir("/")
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{process_line("core/x/x.odin", 6, "p", "chdir", "the working directory")},
	)
}

@(test)
test_the_locale_and_the_signal_handlers_are_process_state :: proc(t: ^testing.T) {
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`package x

import "core:c/libc"
import "core:sys/linux"

f :: proc() {
	libc.setlocale(libc.Locale_Category.ALL, "")
	linux.rt_sigaction(linux.Signal.SIGINT, nil, nil)
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			process_line("core/x/x.odin", 7, "libc", "setlocale", "the locale"),
			process_line("core/x/x.odin", 8, "linux", "rt_sigaction", "the signal handlers"),
		},
	)
}

@(test)
test_the_posix_locale_is_process_state :: proc(t: ^testing.T) {
	// core:sys/posix re-exports setlocale of libc under its own name.
	tree := fixture(
		X_TABLE,
		src("core/x/x.odin", "package x\n"),
		src(
			"core/x/x_test.odin",
			`package x

import "core:sys/posix"

test_it :: proc() {
	posix.setlocale(.ALL, "")
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/x/x_test.odin:6: process-state: posix.setlocale changes the locale of the whole process; odin test runs tests in parallel, and nothing in core/ changes process-wide state",
		},
	)
}

@(test)
test_a_using_of_an_import_is_a_finding :: proc(t: ^testing.T) {
	// With using os, set_env is a name of the procedure and no selector, so the rules would not see
	// the call. The finding is at the name that is used, and the call that follows is no finding.
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`#+feature using-stmt
package x

import "core:os"

f :: proc() {
	using os
	_ = set_env("A", "B")
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/x/x.odin:7: using-import: using os brings the declarations of core:os into scope, where the rules cannot see a reference to them; write os.<procedure> instead",
		},
	)

	// The name is the alias of the import, and the key is the path of the import.
	aliased := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`#+feature using-stmt
package x

import o "core:os"

f :: proc() {
	using o
	_ = set_env("A", "B")
}
`,
		),
	)
	expect_findings(
		t,
		aliased,
		{
			"core/x/x.odin:7: using-import: using o brings the declarations of core:os into scope, where the rules cannot see a reference to them; write o.<procedure> instead",
		},
	)
}

@(test)
test_a_using_of_an_import_is_a_finding_in_every_source_of_core_and_for_every_import :: proc(
	t: ^testing.T,
) {
	// Every import, not only those whose procedures a rule refuses: fmt, and the bindings by the
	// path that the import rules key them by. A test file is a source of core/ too.
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/ui.odin",
			`#+feature using-stmt
package ui

import "../../third_party/odin-imgui"

f :: proc() {
	using imgui
	TextUnformatted("a")
}
`,
		),
		src(
			"core/ui/ui_test.odin",
			`#+feature using-stmt
package ui

import "core:fmt"

test_it :: proc() {
	using fmt
	println("a")
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			"core/ui/ui.odin:7: using-import: using imgui brings the declarations of third_party/odin-imgui into scope, where the rules cannot see a reference to them; write imgui.<procedure> instead",
			"core/ui/ui_test.odin:7: using-import: using fmt brings the declarations of core:fmt into scope, where the rules cannot see a reference to them; write fmt.<procedure> instead",
		},
	)
}

@(test)
test_a_using_that_is_not_of_an_import_is_no_finding :: proc(t: ^testing.T) {
	// A struct value, which the vet governs, and a name that no import has.
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`#+feature using-stmt
package x

import "core:os"

S :: struct {
	n: int,
}

f :: proc(s: S) -> int {
	using s
	using other
	_ = os.lookup_env("A")
	return n
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_local_that_has_the_name_of_an_import_is_read_as_the_import :: proc(t: ^testing.T) {
	// The documented false positive: the rules follow names, not scopes, and the parameter os has
	// the name of the import. A file that does not compile is no problem for a check that parses.
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`package x

import "core:os"

S :: struct {
	set_env: proc(),
}

f :: proc(os: S) {
	os.set_env()
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{process_line("core/x/x.odin", 10, "os", "set_env", "the environment")},
	)
}

@(test)
test_every_procedure_of_the_list_is_a_finding_with_what_it_changes :: proc(t: ^testing.T) {
	Case :: struct {
		path, name, what: string,
	}
	cases := [?]Case {
		{"core:os", "set_working_directory", "the working directory"},
		{"core:os", "setwd", "the working directory"},
		{"core:os", "change_directory", "the working directory"},
		{"core:os", "chdir", "the working directory"},
		{"core:os", "fchange_directory", "the working directory"},
		{"core:os", "fchdir", "the working directory"},
		{"core:os", "set_env", "the environment"},
		{"core:os", "unset_env", "the environment"},
		{"core:os", "clear_env", "the environment"},
		{"core:sys/posix", "chdir", "the working directory"},
		{"core:sys/posix", "fchdir", "the working directory"},
		{"core:sys/posix", "setenv", "the environment"},
		{"core:sys/posix", "unsetenv", "the environment"},
		{"core:sys/posix", "putenv", "the environment"},
		{"core:sys/posix", "signal", "the signal handlers"},
		{"core:sys/posix", "sigaction", "the signal handlers"},
		{"core:sys/posix", "umask", "the file mode mask"},
		{"core:sys/posix", "setlocale", "the locale"},
		{"core:sys/linux", "chdir", "the working directory"},
		{"core:sys/linux", "fchdir", "the working directory"},
		{"core:sys/linux", "rt_sigaction", "the signal handlers"},
		{"core:sys/linux", "umask", "the file mode mask"},
		{"core:c/libc", "signal", "the signal handlers"},
		{"core:c/libc", "setlocale", "the locale"},
	}
	for c in cases {
		expect_findings(
			t,
			fixture(X_TABLE, src("core/x/x.odin", calls_through_imp(c.path, c.name))),
			{process_line("core/x/x.odin", 6, "imp", c.name, c.what)},
		)
	}
}

@(test)
test_a_procedure_that_only_reads_process_state_is_no_finding :: proc(t: ^testing.T) {
	Case :: struct {
		path, name: string,
	}
	// Each name is in the list under another package, or reads the state.
	cases := [?]Case {
		{"core:os", "lookup_env"},
		{"core:os", "get_env"},
		{"core:os", "setenv"},
		{"core:os", "umask"},
		{"core:os", "signal"},
		{"core:sys/posix", "set_env"},
		{"core:sys/posix", "getenv"},
		{"core:sys/posix", "getcwd"},
		{"core:sys/linux", "getcwd"},
		{"core:sys/linux", "setenv"},
		{"core:sys/linux", "signal"},
		{"core:c/libc", "chdir"},
		{"core:c/libc", "getenv"},
		{"core:c/libc", "umask"},
	}
	for c in cases {
		expect_findings(
			t,
			fixture(X_TABLE, src("core/x/x.odin", calls_through_imp(c.path, c.name))),
			{},
		)
	}
}

@(test)
test_a_selector_on_a_value_that_is_not_an_import_is_no_finding :: proc(t: ^testing.T) {
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`package x

import "core:os"

Dir :: struct {
	chdir: int,
}

f :: proc(dir: Dir) -> int {
	x := dir
	os.lookup_env("HOME")
	return x.chdir
}
`,
		),
	)
	expect_findings(t, tree, {})
}

@(test)
test_the_import_decides_and_not_the_name_of_the_alias :: proc(t: ^testing.T) {
	// os is the alias of core:sys/posix, and posix of core:os.
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			`package x

import os "core:sys/posix"
import posix "core:os"

f :: proc() {
	os.set_env("A", "B")
	os.setenv(nil, nil, false)
	posix.set_env("A", "B")
	posix.setenv(nil, nil, false)
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			process_line("core/x/x.odin", 8, "os", "setenv", "the environment"),
			process_line("core/x/x.odin", 9, "posix", "set_env", "the environment"),
		},
	)
}

@(test)
test_the_findings_of_both_rules_are_sorted_by_file_line_and_rule :: proc(t: ^testing.T) {
	// The sources are given in the opposite order.
	tree := ui_tree(
		BINDINGS,
		src(
			"core/ui/b.odin",
			`package ui

import imgui "../../third_party/odin-imgui"

f :: proc() {
	imgui.Text("b")
}
`,
		),
		src(
			"core/ui/a.odin",
			`package ui

import imgui "../../third_party/odin-imgui"
import "core:os"

f :: proc() {
	imgui.Text(os.set_env("A", "B"))
	os.clear_env()
}
`,
		),
	)
	expect_findings(
		t,
		tree,
		{
			format_line("core/ui/a.odin", 7, "imgui", "Text"),
			process_line("core/ui/a.odin", 7, "os", "set_env", "the environment"),
			process_line("core/ui/a.odin", 8, "os", "clear_env", "the environment"),
			format_line("core/ui/b.odin", 6, "imgui", "Text"),
		},
	)
}

@(test)
test_a_source_outside_core_is_no_package_and_takes_no_part :: proc(t: ^testing.T) {
	uses := "package imgui\n\nimport \"core:os\"\n\nf :: proc() {\n\tos.set_env(\"A\", \"B\")\n}\n"
	tree := fixture(
		X_TABLE,
		src("core/x/x.odin", "package x\n"),
		src("third_party/odin-imgui/imgui.odin", BINDINGS),
		// The bindings' own files and a file elsewhere are read, not checked.
		src("third_party/odin-imgui/other.odin", uses),
		src("tools/zz/zz.odin", uses),
		// A directory whose name only starts with core is not core/.
		src("core2/zz/zz.odin", uses),
	)
	expect_findings(t, tree, {})
}

@(test)
test_a_core_file_that_does_not_parse_has_only_its_parse_finding :: proc(t: ^testing.T) {
	tree := fixture(
		X_TABLE,
		src(
			"core/x/x.odin",
			"package x\n\nimport \"core:os\"\n\nf :: proc() {\n\tos.set_env(\"A\", \"B\"\n}\n",
		),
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
	testing.expect_value(t, findings[0].file, "core/x/x.odin")
	testing.expect_value(t, findings[0].rule, "parse")
}
