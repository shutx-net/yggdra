package corecheck

import "core:fmt"
import "core:odin/ast"
import "core:strings"

// The import rules of docs/core.md#packages. They compare the imports in the source of core/
// with the rows of the table of packages. What a key means and what a finding says are defined
// here, and the per-package data (Imports, Window libraries) only in the table.
//
// Imports and foreign imports give keys the same way. The collection of a path with `:` is
// split off: base: and core: packages are always allowed and ignored by every rule, and any
// other path is its own key ("vendor:raylib", "system:raylib"). A path without `:` is relative
// to the directory of the file, and is resolved by segments to a path below the repository root
// ("core/graph", "third_party/odin-imgui"). The alias of an import does not matter.

// The import that does not link under nixpkgs' Odin.
RLGL_KEY :: "vendor:raylib/rlgl"

// The key of the Dear ImGui bindings, the only key that is the window library Dear ImGui.
DEAR_IMGUI :: "third_party/odin-imgui"

// What an import path gave.
Import_Kind :: enum {
	Key, // a key, which the rules compare with the table
	Outside, // a path that leads outside the repository
	Not_Literal, // a foreign import whose path is not a string literal
}

Import_Ref :: struct {
	kind: Import_Kind,
	line: int,
	path: string, // as written, without its quotes (for Outside)
	key:  string, // for Key
}

// What the rules share: the sources, the packages, the rows, and the findings so far.
@(private = "file")
Rules :: struct {
	parsed:         []Parsed,
	packages:       []Package,
	rows:           []Package_Row,
	findings:       ^[dynamic]Finding,
	row_of_dir:     map[string]int,
	package_of_dir: map[string]int,
	reach:          []map[string]struct{}, // per row: every key that its imports lead to
}

// Runs every import rule on the parsed sources of the packages and the rows of the table.
check_imports :: proc(
	parsed: []Parsed,
	packages: []Package,
	rows: []Package_Row,
	findings: ^[dynamic]Finding,
) {
	r := Rules {
		parsed   = parsed,
		packages = packages,
		rows     = rows,
		findings = findings,
	}
	for row, i in rows {
		r.row_of_dir[row.dir] = i
	}
	for pkg, i in packages {
		r.package_of_dir[pkg.dir] = i
	}
	r.reach = make([]map[string]struct{}, len(rows))
	for i in 0 ..< len(rows) {
		r.reach[i] = reach_of(rows, r.row_of_dir, i)
	}

	for row, i in rows {
		if row.dir in r.package_of_dir {
			check_row(&r, i)
		} else {
			add_finding(
				findings,
				CORE_MD,
				row.line,
				"row-without-package",
				"%s has no .odin file",
				row.dir,
			)
		}
	}
	for pkg in packages {
		check_package(&r, pkg)
	}
}

// The rules about a row of a package that exists: its window libraries, the main package, and
// rlgl. A row without a package has only the row-without-package finding.
@(private = "file")
check_row :: proc(r: ^Rules, index: int) {
	row := r.rows[index]
	computed: Window_Set
	for key in r.reach[index] {
		computed += windows_of_key(key)
	}
	if computed != row.windows {
		add_finding(
			r.findings,
			CORE_MD,
			row.line,
			"window-libraries",
			"the row of %s gives %s as its window libraries, but its imports reach %s",
			row.dir,
			window_set_text(row.windows),
			window_set_text(computed),
		)
	}
	for key in row.imports {
		if at, is_package := r.package_of_dir[key]; is_package && r.packages[at].main {
			add_finding(
				r.findings,
				CORE_MD,
				row.line,
				"main-imported",
				"the row of %s lists %s, the main package, which nothing may import",
				row.dir,
				show_key(key),
			)
		}
		if key == RLGL_KEY {
			add_finding(
				r.findings,
				CORE_MD,
				row.line,
				"rlgl",
				"the row of %s lists %s, which does not link under nixpkgs' Odin (development.md#raylib-under-nix)",
				row.dir,
				RLGL_KEY,
			)
		}
	}
}

// The rules about a package: that it has a row, each import of each of its files, and that
// every entry of its row is imported.
@(private = "file")
check_package :: proc(r: ^Rules, pkg: Package) {
	row_index, has_row := r.row_of_dir[pkg.dir]
	if !has_row {
		add_finding(
			r.findings,
			pkg.dir,
			0,
			"package-without-row",
			"%s has no row in the table of packages of %s",
			pkg.dir,
			CORE_MD,
		)
	}

	used: map[string]struct{} // the keys that a file other than a test imports
	for source_index in pkg.sources {
		source := r.parsed[source_index]
		if source.file == nil {
			continue
		}
		for ref in file_imports(source.file, source.dir) {
			switch ref.kind {
			case .Outside:
				add_finding(
					r.findings,
					source.path,
					ref.line,
					"import-path",
					"%s leads outside the repository",
					ref.path,
				)
			case .Not_Literal:
				add_finding(
					r.findings,
					source.path,
					ref.line,
					"import-path",
					"a foreign import that is not a string literal",
				)
			case .Key:
				if !source.test {
					used[ref.key] = {}
				}
				if ref.key == RLGL_KEY {
					add_finding(
						r.findings,
						source.path,
						ref.line,
						"rlgl",
						"%s imports %s, which does not link under nixpkgs' Odin; declare the procedures as core/renderer/rlgl.odin does (development.md#raylib-under-nix)",
						pkg.dir,
						RLGL_KEY,
					)
				} else if has_row {
					check_listed(r, pkg.dir, row_index, source, ref)
				}
			}
		}
	}

	// A file that did not parse may have imported what the row lists, so a package with one is
	// not checked for unused entries.
	if has_row && pkg.complete {
		row := r.rows[row_index]
		for key in row.imports {
			if key not_in used {
				add_finding(
					r.findings,
					CORE_MD,
					row.line,
					"import-not-used",
					"the row of %s lists %s under Imports, but no file of %s other than its tests imports it",
					pkg.dir,
					show_key(key),
					pkg.dir,
				)
			}
		}
	}
}

// The rule about one import of a package that has a row: a file that is not a test imports only
// what the row lists, and a test also what those packages reach.
@(private = "file")
check_listed :: proc(r: ^Rules, dir: string, row_index: int, source: Parsed, ref: Import_Ref) {
	if source.test {
		if ref.key not_in r.reach[row_index] {
			add_finding(
				r.findings,
				source.path,
				ref.line,
				"import-not-listed",
				"a test of %s imports %s, which neither the Imports of %s in docs/core.md list nor those packages reach",
				dir,
				show_key(ref.key),
				dir,
			)
		}
		return
	}
	for key in r.rows[row_index].imports {
		if key == ref.key {
			return
		}
	}
	add_finding(
		r.findings,
		source.path,
		ref.line,
		"import-not-listed",
		"%s imports %s, which its row in docs/core.md does not list under Imports",
		dir,
		show_key(ref.key),
	)
}

@(private = "file")
add_finding :: proc(
	findings: ^[dynamic]Finding,
	file: string,
	line: int,
	rule: string,
	format: string,
	args: ..any,
) {
	append(
		findings,
		Finding{file = file, line = line, rule = rule, message = fmt.aprintf(format, ..args)},
	)
}

// Every key that the imports of a row lead to: its Imports, and for a key that is the directory
// of another row, that row's reach in turn. A work list and a visited set, no recursion, so a
// table that lists packages in a cycle ends.
@(private = "file")
reach_of :: proc(
	rows: []Package_Row,
	row_of_dir: map[string]int,
	start: int,
) -> map[string]struct{} {
	reached: map[string]struct{}
	work: [dynamic]string
	append(&work, ..rows[start].imports)
	for len(work) > 0 {
		key := pop(&work)
		if key in reached {
			continue
		}
		reached[key] = {}
		if at, is_row := row_of_dir[key]; is_row {
			append(&work, ..rows[at].imports)
		}
	}
	return reached
}

// The window libraries that a key is: raylib for vendor:raylib, system:raylib, and everything
// below vendor:raylib/, and Dear ImGui for its bindings.
@(private = "file")
windows_of_key :: proc(key: string) -> Window_Set {
	if key == "vendor:raylib" ||
	   key == "system:raylib" ||
	   strings.has_prefix(key, "vendor:raylib/") {
		return {.Raylib}
	}
	if key == DEAR_IMGUI {
		return {.Dear_ImGui}
	}
	return {}
}

// none, raylib, Dear ImGui, or raylib, Dear ImGui.
@(private = "file")
window_set_text :: proc(set: Window_Set) -> string {
	if set == {} {
		return "none"
	}
	if set == {.Raylib} {
		return "raylib"
	}
	if set == {.Dear_ImGui} {
		return "Dear ImGui"
	}
	return "raylib, Dear ImGui"
}

// The imports and the foreign imports of a file, in the order of the file within each kind.
// Imports of base: and core: packages are left out. A path that cannot be resolved below the
// repository root is an Outside import with no key.
@(private = "file")
file_imports :: proc(file: ^ast.File, dir: string) -> []Import_Ref {
	refs: [dynamic]Import_Ref
	for decl in file.imports {
		add_import(&refs, dir, decl.pos.line, strip_quotes(decl.fullpath))
	}

	// Foreign imports are file-scope declarations, also inside `when` statements.
	work: [dynamic]^ast.Stmt
	append(&work, ..file.decls[:])
	for len(work) > 0 {
		stmt := pop(&work)
		if stmt == nil {
			continue
		}
		#partial switch s in stmt.derived {
		case ^ast.Foreign_Import_Decl:
			for path in s.fullpaths {
				literal, is_literal := path.derived.(^ast.Basic_Lit)
				if !is_literal || literal.tok.kind != .String {
					append(&refs, Import_Ref{kind = .Not_Literal, line = path.pos.line})
					continue
				}
				add_import(&refs, dir, path.pos.line, strip_quotes(literal.tok.text))
			}
		case ^ast.When_Stmt:
			append(&work, s.body)
			if s.else_stmt != nil {
				append(&work, s.else_stmt)
			}
		case ^ast.Block_Stmt:
			append(&work, ..s.stmts)
		}
	}
	return refs[:]
}

@(private = "file")
add_import :: proc(refs: ^[dynamic]Import_Ref, dir: string, line: int, path: string) {
	if colon := strings.index_byte(path, ':'); colon >= 0 {
		collection := path[:colon]
		if collection != "base" && collection != "core" {
			append(refs, Import_Ref{kind = .Key, line = line, path = path, key = path})
		}
		return
	}
	key, inside := resolve_relative(dir, path)
	if !inside {
		append(refs, Import_Ref{kind = .Outside, line = line, path = path})
		return
	}
	append(refs, Import_Ref{kind = .Key, line = line, path = path, key = key})
}

// A relative path resolved against a directory of the repository by segments: `.` and empty
// segments are dropped, and `..` pops one. A path that starts with `/` or pops above the root is
// not inside. The root itself is ".".
resolve_relative :: proc(dir, path: string) -> (key: string, inside: bool) {
	if strings.has_prefix(path, "/") {
		return "", false
	}
	segments: [dynamic]string
	for segment in strings.split(dir, "/") {
		if segment != "" && segment != "." {
			append(&segments, segment)
		}
	}
	for segment in strings.split(path, "/") {
		switch segment {
		case "", ".":
		case "..":
			if len(segments) == 0 {
				return "", false
			}
			pop(&segments)
		case:
			append(&segments, segment)
		}
	}
	if len(segments) == 0 {
		return ".", true
	}
	return strings.join(segments[:], "/"), true
}

// The text of a string literal token between its quotes, which are `"` or a backtick.
strip_quotes :: proc(text: string) -> string {
	if len(text) >= 2 {
		return text[1:len(text) - 1]
	}
	return text
}
