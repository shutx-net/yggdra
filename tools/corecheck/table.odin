package corecheck

import "core:fmt"
import "core:slice"
import "core:strings"

// Reads the table of packages in docs/core.md, which holds the data of the import rules: what
// each package of core/ imports, and which window libraries it reaches. The rules themselves
// (what a key means, what a finding says) are in imports.odin.

// The header of the table of packages.
PACKAGES_HEADER :: "| Package | Responsibility | Imports | Window libraries |"

// The window libraries that a package can reach.
Window :: enum {
	Raylib,
	Dear_ImGui,
}

Window_Set :: bit_set[Window]

// One row of the table of packages. line is the 1-based line in docs/core.md, dir the package
// directory ("core/graph"), and imports the keys of its Imports cell. A key is a collection
// path ("vendor:raylib"), a repository path ("third_party/odin-imgui"), or the directory of a
// package of core/ ("core/graph").
Package_Row :: struct {
	line:    int,
	dir:     string,
	imports: []string,
	windows: Window_Set,
}

// The rows of the table in core_md, and whether the table could be read. When it could not (no
// line reads PACKAGES_HEADER, or the line after it is not a separator), rows is nil and the one
// finding says why. A row that has a finding about its shape or its package cell is dropped, and
// a row with a bad item keeps its other items.
//
// Everything is allocated with context.allocator.
parse_packages_table :: proc(
	core_md: string,
	findings: ^[dynamic]Finding,
) -> (
	rows: []Package_Row,
	readable: bool,
) {
	lines := strings.split(core_md, "\n")
	header := find_header(lines, PACKAGES_HEADER)
	if header < 0 {
		table_finding(
			findings,
			0,
			"the table of packages is missing: no line reads %s",
			PACKAGES_HEADER,
		)
		return nil, false
	}
	if header + 1 >= len(lines) || !is_separator(strings.trim_suffix(lines[header + 1], "\r")) {
		table_finding(
			findings,
			header + 2,
			"the line after the header of the table of packages is not its separator",
		)
		return nil, false
	}

	list: [dynamic]Package_Row
	first_line_of: map[string]int
	for i := header + 2; i < len(lines); i += 1 {
		text := strings.trim_suffix(lines[i], "\r")
		if !strings.has_prefix(text, "|") {
			break
		}
		if row, ok := parse_row(text, i + 1, &first_line_of, findings); ok {
			append(&list, row)
		}
	}
	return list[:], true
}

// The index of the first line that reads header, trailing spaces and a carriage return aside, or
// -1.
@(private = "file")
find_header :: proc(lines: []string, header: string) -> int {
	for text, i in lines {
		if strings.trim_right(strings.trim_suffix(text, "\r"), " ") == header {
			return i
		}
	}
	return -1
}

// The trimmed cells of a row: the text between its pipes, without the one at each end. A pipe
// that follows a backslash is part of its cell, written as it is in the document (Markdown's
// escape for a pipe in a cell), so it is no end of a cell, and no closing pipe of the row.
@(private = "file")
split_cells :: proc(row: string) -> []string {
	body := strings.trim_right_space(row)
	body = strings.trim_prefix(body, "|")
	if strings.has_suffix(body, "|") && !strings.has_suffix(body, "\\|") {
		body = body[:len(body) - 1]
	}
	cells: [dynamic]string
	start := 0
	for i in 0 ..< len(body) {
		if body[i] == '|' && (i == 0 || body[i - 1] != '\\') {
			append(&cells, strings.trim_space(body[start:i]))
			start = i + 1
		}
	}
	append(&cells, strings.trim_space(body[start:]))
	return cells[:]
}

@(private = "file")
table_finding :: proc(findings: ^[dynamic]Finding, line: int, format: string, args: ..any) {
	append(
		findings,
		Finding {
			file = CORE_MD,
			line = line,
			rule = "table",
			message = fmt.aprintf(format, ..args),
		},
	)
}

// A separator line starts with | and holds only |, -, :, and spaces.
@(private = "file")
is_separator :: proc(text: string) -> bool {
	if !strings.has_prefix(text, "|") {
		return false
	}
	for c in transmute([]byte)text {
		switch c {
		case '|', '-', ':', ' ':
		case:
			return false
		}
	}
	return true
}

@(private = "file")
parse_row :: proc(
	text: string,
	line: int,
	first_line_of: ^map[string]int,
	findings: ^[dynamic]Finding,
) -> (
	row: Package_Row,
	ok: bool,
) {
	cells := split_cells(text)
	if len(cells) != 4 {
		table_finding(findings, line, "the row has %d cells, not 4", len(cells))
		return {}, false
	}

	dir, is_name := backticked(cells[0])
	if !is_name || !is_core_directory(dir) {
		table_finding(
			findings,
			line,
			"the package cell %s is not one backticked directory under core/",
			cells[0],
		)
		return {}, false
	}
	if first, repeated := first_line_of[dir]; repeated {
		table_finding(findings, line, "%s has a row already, on line %d", dir, first)
		return {}, false
	}
	first_line_of[dir] = line

	row.line = line
	row.dir = dir
	row.imports = parse_imports_cell(cells[2], dir, line, findings)
	row.windows = parse_windows_cell(cells[3], dir, line, findings)
	return row, true
}

// The Imports cell: none, or backticked names separated by commas.
@(private = "file")
parse_imports_cell :: proc(cell, dir: string, line: int, findings: ^[dynamic]Finding) -> []string {
	if cell == "none" {
		return nil
	}
	keys: [dynamic]string
	for part in strings.split(cell, ",") {
		item := strings.trim_space(part)
		token, is_name := backticked(item)
		if !is_name {
			table_finding(
				findings,
				line,
				"the Imports of %s: %s is not one backticked name",
				dir,
				item,
			)
			continue
		}
		if strings.has_prefix(token, "base:") || strings.has_prefix(token, "core:") {
			table_finding(
				findings,
				line,
				"the Imports of %s list %s, a base: or core: package, which every package may import",
				dir,
				token,
			)
			continue
		}
		key := key_of_token(token)
		if slice.contains(keys[:], key) {
			table_finding(findings, line, "the Imports of %s list %s twice", dir, show_key(key))
			continue
		}
		append(&keys, key)
	}
	return keys[:]
}

// The Window libraries cell: none, or the names raylib and Dear ImGui separated by commas.
@(private = "file")
parse_windows_cell :: proc(
	cell, dir: string,
	line: int,
	findings: ^[dynamic]Finding,
) -> Window_Set {
	set: Window_Set
	if cell == "none" {
		return set
	}
	for part in strings.split(cell, ",") {
		item := strings.trim_space(part)
		window: Window
		switch item {
		case "raylib":
			window = .Raylib
		case "Dear ImGui":
			window = .Dear_ImGui
		case:
			table_finding(
				findings,
				line,
				"the Window libraries of %s: %s is not raylib or Dear ImGui",
				dir,
				item,
			)
			continue
		}
		if window in set {
			table_finding(findings, line, "the Window libraries of %s list %s twice", dir, item)
			continue
		}
		set += {window}
	}
	return set
}

// The text between the backticks of a cell that is one backticked token with no space or
// backtick inside.
@(private = "file")
backticked :: proc(cell: string) -> (token: string, ok: bool) {
	if len(cell) < 3 || cell[0] != '`' || cell[len(cell) - 1] != '`' {
		return "", false
	}
	token = cell[1:len(cell) - 1]
	for c in transmute([]byte)token {
		switch c {
		case '`', ' ', '\t':
			return "", false
		}
	}
	return token, true
}

// A directory under core/: core/ and then segments that are not empty, `.`, or `..`.
@(private = "file")
is_core_directory :: proc(token: string) -> bool {
	if !strings.has_prefix(token, "core/") {
		return false
	}
	for segment in strings.split(token[len("core/"):], "/") {
		if segment == "" || segment == "." || segment == ".." {
			return false
		}
	}
	return true
}

// The key of a token of the table: a token with `:` is a collection path and a token with `/` a
// repository path, and each is its own key. Any other token names a package of core/.
key_of_token :: proc(token: string) -> string {
	if strings.contains_rune(token, ':') || strings.contains_rune(token, '/') {
		return token
	}
	return strings.concatenate({"core/", token})
}

// A key as the table writes it: core/<x> with one segment after core/ shows as <x>, and every
// other key as it is.
show_key :: proc(key: string) -> string {
	rest := strings.trim_prefix(key, "core/")
	if rest != key && rest != "" && !strings.contains_rune(rest, '/') {
		return rest
	}
	return key
}

// The header of the recursion table.
RECURSION_HEADER :: "| Package | Procedures | What bounds the depth |"

// One row of the recursion table. line is the 1-based line in docs/core.md, dir the package
// directory ("core/snapshot"), procedures the display names of its Procedures cell, and bound
// what the Bound cell says.
Recursion_Row :: struct {
	line:       int,
	dir:        string,
	procedures: []string,
	bound:      string,
}

// The rows of the recursion table in core_md. A document without one has no rows and no finding.
// The table is read like the table of packages: it ends at the first line that does not start
// with |, and a row that has a finding about its shape or its package cell is dropped, while a row
// with a bad item keeps its other items. When the line after the header is not a separator, the
// one finding says so and there are no rows.
//
// Everything is allocated with context.allocator.
parse_recursion_table :: proc(core_md: string, findings: ^[dynamic]Finding) -> []Recursion_Row {
	lines := strings.split(core_md, "\n")
	header := find_header(lines, RECURSION_HEADER)
	if header < 0 {
		return nil
	}
	if header + 1 >= len(lines) || !is_separator(strings.trim_suffix(lines[header + 1], "\r")) {
		table_finding(
			findings,
			header + 2,
			"the line after the header of the recursion table is not its separator",
		)
		return nil
	}

	list: [dynamic]Recursion_Row
	for i := header + 2; i < len(lines); i += 1 {
		text := strings.trim_suffix(lines[i], "\r")
		if !strings.has_prefix(text, "|") {
			break
		}
		if row, ok := parse_recursion_row(text, i + 1, findings); ok {
			append(&list, row)
		}
	}
	return list[:]
}

@(private = "file")
parse_recursion_row :: proc(
	text: string,
	line: int,
	findings: ^[dynamic]Finding,
) -> (
	row: Recursion_Row,
	ok: bool,
) {
	cells := split_cells(text)
	if len(cells) != 3 {
		table_finding(findings, line, "the row has %d cells, not 3", len(cells))
		return {}, false
	}

	dir, is_name := backticked(cells[0])
	if !is_name || !is_core_directory(dir) {
		table_finding(
			findings,
			line,
			"the package cell %s is not one backticked directory under core/",
			cells[0],
		)
		return {}, false
	}

	row.line = line
	row.dir = dir
	row.procedures = parse_procedures_cell(cells[1], dir, line, findings)
	row.bound = cells[2]
	if row.bound == "" {
		table_finding(
			findings,
			line,
			"the row of %s says nothing about what bounds the depth",
			dir,
		)
	}
	return row, true
}

// The Procedures cell: backticked display names separated by commas.
@(private = "file")
parse_procedures_cell :: proc(
	cell, dir: string,
	line: int,
	findings: ^[dynamic]Finding,
) -> []string {
	names: [dynamic]string
	for part in strings.split(cell, ",") {
		item := strings.trim_space(part)
		name, is_name := backticked(item)
		if !is_name || !is_display_name(name) {
			table_finding(
				findings,
				line,
				"the Procedures of %s: %s is not one backticked name",
				dir,
				item,
			)
			continue
		}
		if slice.contains(names[:], name) {
			table_finding(findings, line, "the Procedures of %s list %s twice", dir, name)
			continue
		}
		append(&names, name)
	}
	return names[:]
}

// A display name of a procedure holds letters, digits, `_`, and `.`.
@(private = "file")
is_display_name :: proc(name: string) -> bool {
	for c in transmute([]byte)name {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '.':
		case:
			return false
		}
	}
	return true
}
