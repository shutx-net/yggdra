package corecheck

import "core:fmt"
import "core:strings"
import "core:testing"

// Helpers that the test files of this package share. Odin compiles a package's _test.odin files
// into the package itself, so these are visible to every test file and to nothing else.
//
// The trees of the tests are in memory: a Source is a path and a text, and docs/core.md is a
// string. Odin raw strings are delimited by backticks, so the table texts below are written in
// double-quoted strings, where a backtick is an ordinary character. The tests allocate only
// from context.temp_allocator, which odin test frees after each test.

// The header of the table of packages and its separator line, each with its line feed. The
// first row that follows is on line 3 of a document that starts with this.
TABLE_START :: PACKAGES_HEADER + "\n| --- | --- | --- | --- |\n"

src :: proc(path, text: string) -> Source {
	return Source{path = path, text = text}
}

// A tree of sources and the text of docs/core.md. The sources are copied.
fixture :: proc(core_md: string, sources: ..Source) -> Tree {
	copied := make([]Source, len(sources), context.temp_allocator)
	copy(copied, sources)
	return Tree{sources = copied, core_md = core_md}
}

// The findings of check on the tree, each as finding_text renders it.
finding_lines :: proc(tree: Tree) -> []string {
	findings := check(tree, context.temp_allocator)
	lines := make([]string, len(findings), context.temp_allocator)
	for f, i in findings {
		lines[i] = finding_text(f, context.temp_allocator)
	}
	return lines
}

// One line per finding, indented, for a failure message.
list_text :: proc(lines: []string) -> string {
	if len(lines) == 0 {
		return "    (none)"
	}
	b := strings.builder_make(context.temp_allocator)
	for line, i in lines {
		if i > 0 {
			strings.write_byte(&b, '\n')
		}
		fmt.sbprintf(&b, "    %s", line)
	}
	return strings.to_string(b)
}

// Checks that the tree has exactly these findings, in this order, rendered by finding_text.
expect_findings :: proc(t: ^testing.T, tree: Tree, expected: []string, loc := #caller_location) {
	got := finding_lines(tree)
	same := len(got) == len(expected)
	if same {
		for line, i in got {
			if line != expected[i] {
				same = false
				break
			}
		}
	}
	if !same {
		testing.expectf(
			t,
			false,
			"the findings differ\n  want %d:\n%s\n  got %d:\n%s",
			len(expected),
			list_text(expected),
			len(got),
			list_text(got),
			loc = loc,
		)
	}
}
