package corecheck

import "core:fmt"
import "core:mem/virtual"
import "core:odin/ast"
import "core:slice"
import "core:strings"

// The reference rules of docs/core.md#packages. They look at every source of core/, tests
// included, and at every selector `<import>.<name>` in it, whether it is called or not:
//
//   - format-call: the import is the Dear ImGui bindings, and the name is a procedure with a
//     #c_vararg parameter, which takes a printf format. The names are read from the bindings'
//     source at check time (format_procedures), never listed here.
//   - process-state: the import and the name are in PROCESS_STATE below, procedures that change
//     what the whole process shares. odin test runs tests in parallel, and the program installs
//     no signal handler.
//   - using-import: a `using` of an import, after which the names of the import are no selectors.
//
// The rules see a procedure of an import only as `<import>.<name>`, and their limits are stated
// in docs/core.md#packages.

// A procedure of a package of the standard library that changes process-wide state, and what it
// changes. The import path is the key of the import, as the import rules give it.
@(private = "file")
Process_State :: struct {
	path: string, // "core:os"
	name: string,
	what: string, // after "changes": "the working directory"
}

@(private = "file")
PROCESS_STATE :: [?]Process_State {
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

// The names of the procedures of the Dear ImGui bindings that take a printf format, sorted
// bytewise and once each: the procedures declared at the scope of a file, in a foreign block, or
// in a `when` statement, in the sources directly in third_party/odin-imgui, that have a
// parameter marked #c_vararg. A parameter that is only called fmt or format does not make a
// procedure one (a `format` is also an enum). A source of the bindings that does not parse gives
// none; check reports it.
format_procedures :: proc(tree: Tree, allocator := context.allocator) -> []string {
	arena: virtual.Arena
	init_parse_arena(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	bindings: [dynamic]Source
	for source in tree.sources {
		if directory_of(source.path) == DEAR_IMGUI {
			append(&bindings, source)
		}
	}
	reported_by_check: [dynamic]Finding
	names := format_names_of(parse_sources(bindings[:], &reported_by_check))

	result := make([]string, len(names), allocator)
	for name, i in names {
		result[i] = strings.clone(name, allocator)
	}
	return result
}

// format_procedures on sources that are already parsed: those directly in the bindings'
// directory.
@(private = "file")
format_names_of :: proc(parsed: []Parsed) -> []string {
	names: [dynamic]string
	for source in parsed {
		if source.dir != DEAR_IMGUI || source.file == nil {
			continue
		}
		work: [dynamic]^ast.Stmt
		append(&work, ..source.file.decls[:])
		for head := 0; head < len(work); head += 1 {
			stmt := work[head]
			if stmt == nil {
				continue
			}
			#partial switch s in stmt.derived {
			case ^ast.Value_Decl:
				// A variable that holds a procedure literal takes a format all the same.
				for value, i in s.values {
					literal, is_literal := value.derived.(^ast.Proc_Lit)
					if !is_literal || i >= len(s.names) || !has_c_vararg(literal) {
						continue
					}
					if name, is_ident := s.names[i].derived.(^ast.Ident); is_ident {
						append(&names, name.name)
					}
				}
			case ^ast.Foreign_Block_Decl:
				if s.body != nil {
					append(&work, s.body)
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
	}
	slice.sort(names[:])
	return slice.unique(names[:])
}

// Whether a procedure literal has a parameter marked #c_vararg.
@(private = "file")
has_c_vararg :: proc(literal: ^ast.Proc_Lit) -> bool {
	if literal.type == nil || literal.type.params == nil {
		return false
	}
	for field in literal.type.params.list {
		if .C_Vararg in field.flags {
			return true
		}
	}
	return false
}

// What the walk over one file reads and writes.
@(private = "file")
References :: struct {
	path:     string, // of the file
	imports:  map[string]string, // the local name of each import -> its key
	format:   map[string]struct{}, // the names of the procedures that take a format
	findings: ^[dynamic]Finding,
}

// Runs the reference rules on every source of core/ that parsed. The sources of the bindings
// take no part, except that they give the names of the format procedures and the package name
// that an unaliased import of them has.
check_references :: proc(parsed: []Parsed, findings: ^[dynamic]Finding) {
	format: map[string]struct{}
	for name in format_names_of(parsed) {
		format[name] = {}
	}
	// The declared package of every directory that holds a source, by its first source.
	package_names: map[string]string
	for source in parsed {
		if source.file != nil && source.dir not_in package_names {
			package_names[source.dir] = source.file.pkg_name
		}
	}

	for source in parsed {
		if !source.core || source.file == nil {
			continue
		}
		refs := References {
			path     = source.path,
			imports  = local_imports(source, package_names),
			format   = format,
			findings = findings,
		}
		if len(refs.imports) == 0 {
			continue
		}
		visitor := ast.Visitor {
			visit = visit_reference,
			data  = &refs,
		}
		for decl in source.file.decls {
			ast.walk(&visitor, decl)
		}
	}
}

// The imports of a file, by the name that the file gives them: the alias when there is one, else
// the declared package of the imported directory when a source of it is among the parsed ones
// (the bindings declare `package imgui`, though their directory is odin-imgui), else the last
// segment of the path. The value is the key that the import rules give the path: the path as
// written when it has a collection, else the directory below the repository root. An import of a
// path that leads outside the repository, and `_`, have no name to use.
@(private = "file")
local_imports :: proc(source: Parsed, package_names: map[string]string) -> map[string]string {
	imports: map[string]string
	for decl in source.file.imports {
		path := strip_quotes(decl.fullpath)
		key := path
		if strings.index_byte(path, ':') < 0 {
			resolved, inside := resolve_relative(source.dir, path)
			if !inside {
				continue
			}
			key = resolved
		}
		name := decl.name.text
		if name == "" {
			declared, is_declared := package_names[key]
			name = declared if is_declared else key[strings.last_index_any(key, "/:") + 1:]
		}
		if name != "_" {
			imports[name] = key
		}
	}
	return imports
}

// Reports each name of a `using` statement that is the local name of an import, at the line of the
// name. A `using` of a value that is not an import is for the vet to govern.
@(private = "file")
report_using_of_imports :: proc(refs: ^References, statement: ^ast.Using_Stmt) {
	for item in statement.list {
		if item == nil {
			continue
		}
		name, is_ident := item.derived.(^ast.Ident)
		if !is_ident {
			continue
		}
		if key, is_import := refs.imports[name.name]; is_import {
			append(
				refs.findings,
				Finding {
					file = refs.path,
					line = name.pos.line,
					rule = "using-import",
					message = fmt.aprintf(
						"using %s brings the declarations of %s into scope, where the rules cannot see a reference to them; write %s.<procedure> instead",
						name.name,
						key,
						name.name,
					),
				},
			)
		}
	}
}

// Reports a `using` of an import, and a selector whose left side is the local name of an import and
// whose field is a procedure that a rule refuses.
@(private = "file")
visit_reference :: proc(visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return visitor
	}
	refs := (^References)(visitor.data)
	if using_stmt, is_using := node.derived.(^ast.Using_Stmt); is_using {
		report_using_of_imports(refs, using_stmt)
		return visitor
	}
	selector, is_selector := node.derived.(^ast.Selector_Expr)
	if !is_selector || selector.expr == nil || selector.field == nil {
		return visitor
	}
	left, is_ident := selector.expr.derived.(^ast.Ident)
	if !is_ident {
		return visitor
	}
	key, is_import := refs.imports[left.name]
	if !is_import {
		return visitor
	}

	name := selector.field.name
	if key == DEAR_IMGUI && name in refs.format {
		append(
			refs.findings,
			Finding {
				file = refs.path,
				line = selector.pos.line,
				rule = "format-call",
				message = fmt.aprintf(
					"%s.%s takes a format string, and text must never be one; call a procedure without a format, such as %s.TextUnformatted",
					left.name,
					name,
					left.name,
				),
			},
		)
	}
	for entry in PROCESS_STATE {
		if entry.path == key && entry.name == name {
			append(
				refs.findings,
				Finding {
					file = refs.path,
					line = selector.pos.line,
					rule = "process-state",
					message = fmt.aprintf(
						"%s.%s changes %s of the whole process; odin test runs tests in parallel, and nothing in core/ changes process-wide state",
						left.name,
						name,
						entry.what,
					),
				},
			)
		}
	}
	return visitor
}
