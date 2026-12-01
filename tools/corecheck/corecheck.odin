// Checks the rules of docs/core.md#packages on the source of core/. It reads files and parses
// them with core:odin/parser, and it compiles and runs nothing of core/. Besides core/ and the
// document, it reads the Dear ImGui bindings in third_party/odin-imgui: the rules never apply to
// them, but they say which procedures take a format string.
package corecheck

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

// A source file. path is relative to the repository root and uses / as its separator
// ("core/graph/graph.odin").
Source :: struct {
	path: string,
	text: string,
}

// What the rules read: the .odin files under core/, the .odin files directly in
// third_party/odin-imgui (the bindings), and the text of docs/core.md.
Tree :: struct {
	sources: []Source,
	core_md: string,
}

// One violation. file is relative to the root. line is 1-based, and 0 when the finding is about
// a whole file, package, or document.
Finding :: struct {
	file:    string,
	line:    int,
	rule:    string,
	message: string,
}

CORE_MD :: "docs/core.md"

// Reads every regular file whose name ends in .odin in core/ and in every directory below it,
// the same files directly in third_party/odin-imgui (not in its subdirectories), and
// docs/core.md, below the repository root. The sources are sorted by path. A directory is read
// through a work list, so no tree of directories can overflow the stack, and a symbolic link is
// not followed. A directory that cannot be read is an error, the bindings' too, because the
// rules about format strings would silently stop without them. Everything is allocated with
// allocator, which the caller frees as a whole (an arena, or the temporary allocator): on an
// error, what was read is not freed.
load :: proc(root: string, allocator := context.allocator) -> (tree: Tree, err: string) {
	sources := make([dynamic]Source, 0, 64, allocator)
	pending := make([dynamic]string, 0, 16, allocator)
	defer delete(pending)
	append(&pending, strings.clone("core", allocator))

	for len(pending) > 0 {
		dir := pop(&pending)
		defer delete(dir, allocator)
		if dir_err := read_directory(root, dir, &sources, &pending, allocator); dir_err != "" {
			return {}, dir_err
		}
	}

	// The document is read before the bindings, so that a tree without it names it first.
	core_md, md_err := read_text(root, CORE_MD, allocator)
	if md_err != "" {
		return {}, md_err
	}
	if dir_err := read_directory(root, DEAR_IMGUI, &sources, nil, allocator); dir_err != "" {
		return {}, dir_err
	}
	slice.sort_by(sources[:], proc(a, b: Source) -> bool {
		return a.path < b.path
	})
	return Tree{sources = sources[:], core_md = core_md}, ""
}

// Appends the regular files of dir whose names end in .odin to sources, and the directories in
// dir to subdirectories, unless that is nil. The result is the error message that load reports,
// or "".
@(private = "file")
read_directory :: proc(
	root, dir: string,
	sources: ^[dynamic]Source,
	subdirectories: ^[dynamic]string,
	allocator: runtime.Allocator,
) -> string {
	path := strings.concatenate({root, "/", dir}, allocator)
	entries, read_err := os.read_all_directory_by_path(path, allocator)
	delete(path, allocator)
	if read_err != nil {
		return fmt.aprintf(
			"cannot read %s: %s",
			dir,
			os.error_string(read_err),
			allocator = allocator,
		)
	}
	defer os.file_info_slice_delete(entries, allocator)
	for entry in entries {
		#partial switch entry.type {
		case .Directory:
			if subdirectories != nil {
				append(subdirectories, strings.concatenate({dir, "/", entry.name}, allocator))
			}
		case .Regular:
			if strings.has_suffix(entry.name, ".odin") {
				relative := strings.concatenate({dir, "/", entry.name}, allocator)
				text, text_err := read_text(root, relative, allocator)
				if text_err != "" {
					return text_err
				}
				append(sources, Source{path = relative, text = text})
			}
		}
	}
	return ""
}

// The text of the file at relative below root, or the error message that load reports.
@(private = "file")
read_text :: proc(root, relative: string, allocator: runtime.Allocator) -> (text, err: string) {
	path := strings.concatenate({root, "/", relative}, allocator)
	defer delete(path, allocator)
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return "", fmt.aprintf(
			"cannot read %s: %s",
			relative,
			os.error_string(read_err),
			allocator = allocator,
		)
	}
	return string(data), ""
}

// Runs every rule on the tree and returns the findings, sorted by (file, line, rule, message),
// bytewise. Everything the parser allocates lives in an arena that check destroys before it
// returns, so the findings are copied into allocator.
check :: proc(tree: Tree, allocator := context.allocator) -> []Finding {
	arena: virtual.Arena
	init_parse_arena(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	findings: [dynamic]Finding
	parsed := parse_sources(tree.sources, &findings)
	packages := group_packages(parsed)
	if rows, readable := parse_packages_table(tree.core_md, &findings); readable {
		check_imports(parsed, packages, rows, &findings)
	}
	// The recursion rule needs no table of packages, and a missing recursion table allows no cycle.
	check_recursion(parsed, packages, parse_recursion_table(tree.core_md, &findings), &findings)
	check_references(parsed, &findings)

	slice.sort_by(findings[:], finding_less)
	result := make([]Finding, len(findings), allocator)
	for f, i in findings {
		result[i] = Finding {
			file    = strings.clone(f.file, allocator),
			line    = f.line,
			rule    = strings.clone(f.rule, allocator),
			message = strings.clone(f.message, allocator),
		}
	}
	return result
}

// <file>:<line>: <rule>: <message>, or <file>: <rule>: <message> when the line is 0.
finding_text :: proc(f: Finding, allocator := context.allocator) -> string {
	if f.line == 0 {
		return fmt.aprintf("%s: %s: %s", f.file, f.rule, f.message, allocator = allocator)
	}
	return fmt.aprintf("%s:%d: %s: %s", f.file, f.line, f.rule, f.message, allocator = allocator)
}

@(private = "file")
finding_less :: proc(a, b: Finding) -> bool {
	if a.file != b.file {
		return a.file < b.file
	}
	if a.line != b.line {
		return a.line < b.line
	}
	if a.rule != b.rule {
		return a.rule < b.rule
	}
	return a.message < b.message
}

// Prepares the arena that holds what the parser allocates, which its owner destroys.
init_parse_arena :: proc(arena: ^virtual.Arena) {
	if err := virtual.arena_init_growing(arena); err != nil {
		panic("corecheck: cannot reserve memory for the parser")
	}
}

// A source after parsing.
Parsed :: struct {
	path: string,
	dir:  string, // the directory of the file: the package it belongs to
	core: bool, // the path is below core/; every other source is only read (the bindings)
	test: bool, // the file name ends in _test.odin
	file: ^ast.File, // nil when the source did not parse
}

// A package: a directory that directly holds at least one source.
Package :: struct {
	dir:      string,
	sources:  [dynamic]int, // indices into the parsed sources
	main:     bool, // a source that parsed declares package main
	complete: bool, // every source parsed
}

// Parses every source once. A source with a parse error has a `parse` finding and no file.
parse_sources :: proc(sources: []Source, findings: ^[dynamic]Finding) -> []Parsed {
	parsed := make([]Parsed, len(sources))
	for source, i in sources {
		parsed[i] = Parsed {
			path = source.path,
			dir  = directory_of(source.path),
			core = strings.has_prefix(source.path, "core/"),
			test = strings.has_suffix(source.path, "_test.odin"),
			file = parse_source(source, findings),
		}
	}
	return parsed
}

// The directory of a path, without its last slash: "core/graph" for "core/graph/graph.odin".
directory_of :: proc(path: string) -> string {
	if slash := strings.last_index_byte(path, '/'); slash >= 0 {
		return path[:slash]
	}
	return ""
}

// The packages of the sources of core/, in the order of their first source. The bindings are no
// package of the rules.
@(private = "file")
group_packages :: proc(parsed: []Parsed) -> []Package {
	packages: [dynamic]Package
	index_of: map[string]int
	for source, i in parsed {
		if !source.core {
			continue
		}
		at, found := index_of[source.dir]
		if !found {
			at = len(packages)
			index_of[source.dir] = at
			append(&packages, Package{dir = source.dir, complete = true})
		}
		pkg := &packages[at]
		append(&pkg.sources, i)
		if source.file == nil {
			pkg.complete = false
		} else if source.file.pkg_name == "main" {
			pkg.main = true
		}
	}
	return packages[:]
}

// What the error handler of the parser and of the tokenizer records about the source being
// parsed. They are thread-local, because odin test runs tests in parallel.
@(private = "file", thread_local)
parse_error_count: int
@(private = "file", thread_local)
parse_error_line: int
@(private = "file", thread_local)
parse_error_message: string

// Replaces the parser's handlers, which print to standard error. The tokenizer reports through
// this one too, and does not count its errors in the file, so they are counted here.
@(private = "file")
record_parse_error :: proc(pos: tokenizer.Pos, message: string, args: ..any) {
	if parse_error_count == 0 {
		parse_error_line = pos.line
		parse_error_message = fmt.aprintf(message, ..args)
	}
	parse_error_count += 1
}

// The syntax tree of a source, or nil with a `parse` finding about its first error.
@(private = "file")
parse_source :: proc(source: Source, findings: ^[dynamic]Finding) -> ^ast.File {
	parse_error_count = 0
	parse_error_line = 0
	parse_error_message = ""

	file := ast.new(ast.File, tokenizer.Pos{}, tokenizer.Pos{})
	file.src = source.text
	file.fullpath = source.path
	p := parser.default_parser()
	p.err = record_parse_error
	p.warn = nil
	parser.parse_file(&p, file)

	if parse_error_count > 0 {
		append(
			findings,
			Finding {
				file = source.path,
				line = parse_error_line,
				rule = "parse",
				message = parse_error_message,
			},
		)
		return nil
	}
	return file
}
