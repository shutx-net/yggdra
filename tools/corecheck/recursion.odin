package corecheck

import "core:fmt"
import "core:odin/ast"
import "core:slice"
import "core:strings"

// The recursion rule of docs/core.md#packages. It builds the procedure reference graph of each
// package from the sources that are not tests, and reports every cycle in it unless the recursion
// table of docs/core.md lists all the procedures of the cycle. The rule follows names, not types:
// a use of a name is an edge to the procedure that the name resolves to by Odin's scopes, however
// the name is used, so a call, a procedure group's member, and a procedure that is only passed on
// all count. So does the procedure that a deferred attribute of a procedure names, which runs when
// a call of the procedure ends. The list of procedures that may recurse is only in the table.

// A procedure the rule follows: a constant declaration of a procedure literal or of a procedure
// group, at the scope of a file or in the own region of another such declaration.
@(private = "file")
Proc_Node :: struct {
	name:         string, // as declared
	display:      string, // the name, after the names of its parents and a `.` each
	source:       int, // the index of its file among the parsed sources
	line:         int, // of its name
	value:        ^ast.Expr, // a Proc_Lit or a Proc_Group
	parent:       int, // -1 at the scope of a file
	file_private: bool, // at the scope of a file only
	children:     [dynamic]int, // the nodes declared in its own region
	uses:         []string, // the names of its own region that it does not declare, once each
	deferred:     []string, // the names that its deferred attributes give, once each
	callees:      [dynamic]int,
}

@(private = "file")
Graph :: struct {
	parsed:     []Parsed,
	nodes:      [dynamic]Proc_Node,
	file_scope: map[string][dynamic]int, // name -> the nodes at the scope of a file, in every file
}

// What the walk over the own region of a node collects.
@(private = "file")
Region :: struct {
	declared: map[string]struct{}, // the names that the region declares itself
	used:     [dynamic]string, // every name in a position that is a use, in order, with repeats
	nested:   [dynamic]Nested,
	not_uses: map[rawptr]struct{}, // identifiers that are no use: labels, fields, enum members
}

// A constant procedure declaration in the own region of a node.
@(private = "file")
Nested :: struct {
	name:       ^ast.Ident,
	value:      ^ast.Expr,
	attributes: []^ast.Attribute, // of the declaration
}

// Runs the recursion rule on the parsed sources of the packages and the rows of the recursion
// table. A source that did not parse takes no part.
check_recursion :: proc(
	parsed: []Parsed,
	packages: []Package,
	rows: []Recursion_Row,
	findings: ^[dynamic]Finding,
) {
	package_dirs: map[string]struct{}
	for pkg in packages {
		package_dirs[pkg.dir] = {}
		check_package_recursion(parsed, pkg, rows, findings)
	}
	// A row of a directory without a source lists nothing that is in a cycle.
	for row in rows {
		if row.dir not_in package_dirs {
			for name in row.procedures {
				add_not_found(findings, row, name)
			}
		}
	}
}

@(private = "file")
check_package_recursion :: proc(
	parsed: []Parsed,
	pkg: Package,
	rows: []Recursion_Row,
	findings: ^[dynamic]Finding,
) {
	graph := build_graph(parsed, pkg)

	listed: map[string]struct{}
	for row in rows {
		if row.dir == pkg.dir {
			for name in row.procedures {
				listed[name] = {}
			}
		}
	}

	in_cycle: map[string]struct{}
	for members in cycles_of(graph.nodes[:]) {
		names := make([dynamic]string, 0, len(members))
		for member in members {
			append(&names, graph.nodes[member].display)
		}
		slice.sort(names[:])
		unique := slice.unique(names[:])

		all_listed := true
		for name in unique {
			in_cycle[name] = {}
			if name not_in listed {
				all_listed = false
			}
		}
		if all_listed {
			continue
		}

		// The cycle is reported at its member with the smallest file and line.
		at := members[0]
		for member in members[1:] {
			if node_before(&graph, member, at) {
				at = member
			}
		}
		message: string
		if len(unique) == 1 {
			message = fmt.aprintf(
				"%s: %s calls itself; use a work list, or list it in the recursion table of %s with what bounds its depth",
				pkg.dir,
				unique[0],
				CORE_MD,
			)
		} else {
			message = fmt.aprintf(
				"%s: %s call each other; use a work list, or list them in the recursion table of %s with what bounds their depth",
				pkg.dir,
				strings.join(unique, ", "),
				CORE_MD,
			)
		}
		append(
			findings,
			Finding {
				file = parsed[graph.nodes[at].source].path,
				line = graph.nodes[at].line,
				rule = "recursion",
				message = message,
			},
		)
	}

	// A source that did not parse may declare what a row lists, so its package is not checked for
	// names that are in no cycle.
	for source_index in pkg.sources {
		if !parsed[source_index].test && parsed[source_index].file == nil {
			return
		}
	}
	for row in rows {
		if row.dir == pkg.dir {
			for name in row.procedures {
				if name not_in in_cycle {
					add_not_found(findings, row, name)
				}
			}
		}
	}
}

@(private = "file")
add_not_found :: proc(findings: ^[dynamic]Finding, row: Recursion_Row, name: string) {
	append(
		findings,
		Finding {
			file = CORE_MD,
			line = row.line,
			rule = "recursion-not-found",
			message = fmt.aprintf(
				"the row of %s lists %s, which is in no cycle of %s",
				row.dir,
				name,
				row.dir,
			),
		},
	)
}

// Whether node a is declared before node b: by file path, then by line.
@(private = "file")
node_before :: proc(graph: ^Graph, a, b: int) -> bool {
	path_a := graph.parsed[graph.nodes[a].source].path
	path_b := graph.parsed[graph.nodes[b].source].path
	if path_a != path_b {
		return path_a < path_b
	}
	return graph.nodes[a].line < graph.nodes[b].line
}

// The graph of a package: its nodes, and an edge from each node to what the names of its own
// region resolve to.
@(private = "file")
build_graph :: proc(parsed: []Parsed, pkg: Package) -> Graph {
	graph := Graph {
		parsed = parsed,
	}
	for source_index in pkg.sources {
		if !parsed[source_index].test && parsed[source_index].file != nil {
			collect_file_scope(&graph, source_index)
		}
	}
	// Scanning a node adds the nodes declared in it, which the loop then scans in turn.
	for i := 0; i < len(graph.nodes); i += 1 {
		scan_region(&graph, i)
	}
	for i in 0 ..< len(graph.nodes) {
		resolve_uses(&graph, i)
	}
	return graph
}

// The nodes at the scope of a file: its constant declarations, those in the body of a foreign
// block, and those in a `when` statement, which is a declaration of the file too.
@(private = "file")
collect_file_scope :: proc(graph: ^Graph, source_index: int) {
	file := graph.parsed[source_index].file
	private := has_file_private_tag(file)

	work: [dynamic]^ast.Stmt
	append(&work, ..file.decls[:])
	for head := 0; head < len(work); head += 1 {
		stmt := work[head]
		if stmt == nil {
			continue
		}
		#partial switch s in stmt.derived {
		case ^ast.Value_Decl:
			private_decl := private || has_file_private_attribute(s.attributes[:])
			for i in 0 ..< len(s.names) {
				if name, is_node := node_of(s, i); is_node {
					index := add_node(
						graph,
						Proc_Node {
							name = name.name,
							display = name.name,
							source = source_index,
							line = name.pos.line,
							value = s.values[i],
							parent = -1,
							file_private = private_decl,
							deferred = deferred_names(s.attributes[:]),
						},
					)
					same_name := graph.file_scope[name.name]
					append(&same_name, index)
					graph.file_scope[name.name] = same_name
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

@(private = "file")
add_node :: proc(graph: ^Graph, node: Proc_Node) -> int {
	append(&graph.nodes, node)
	return len(graph.nodes) - 1
}

// The name of the i-th pair of a declaration if the pair is a node: a constant whose value is a
// procedure literal or a procedure group.
@(private = "file")
node_of :: proc(decl: ^ast.Value_Decl, i: int) -> (name: ^ast.Ident, ok: bool) {
	if decl.is_mutable || i >= len(decl.names) || i >= len(decl.values) {
		return nil, false
	}
	#partial switch _ in decl.values[i].derived {
	case ^ast.Proc_Lit, ^ast.Proc_Group:
		name, ok = decl.names[i].derived.(^ast.Ident)
		return
	}
	return nil, false
}

// Whether the file has the tag `#+private file`. The tag `#+private`, with no argument, makes the
// declarations private to the package, which every file of the package sees.
@(private = "file")
has_file_private_tag :: proc(file: ^ast.File) -> bool {
	for tag in file.tags {
		words := strings.fields(strings.trim_prefix(tag.text, "#+"))
		if len(words) >= 2 && words[0] == "private" && words[1] == "file" {
			return true
		}
	}
	return false
}

// The names that the deferred attributes of a declaration give, once each, in order: the value of
// each `deferred_in`, `deferred_out`, `deferred_in_out`, `deferred_none`, or other key that starts
// with `deferred_`, when the value is a plain name. A value that is a selector into another
// package names a procedure that cannot lead back, since Odin refuses import cycles.
@(private = "file")
deferred_names :: proc(attributes: []^ast.Attribute) -> []string {
	names: [dynamic]string
	for attribute in attributes {
		for element in attribute.elems {
			pair, is_pair := element.derived.(^ast.Field_Value)
			if !is_pair {
				continue
			}
			key, key_is_ident := pair.field.derived.(^ast.Ident)
			if !key_is_ident || !strings.has_prefix(key.name, "deferred_") {
				continue
			}
			value, value_is_ident := pair.value.derived.(^ast.Ident)
			if value_is_ident && !slice.contains(names[:], value.name) {
				append(&names, value.name)
			}
		}
	}
	return names[:]
}

// Whether the attributes hold `private = "file"`. `@(private)` makes a declaration private to the
// package.
@(private = "file")
has_file_private_attribute :: proc(attributes: []^ast.Attribute) -> bool {
	for attribute in attributes {
		for element in attribute.elems {
			pair, is_pair := element.derived.(^ast.Field_Value)
			if !is_pair {
				continue
			}
			field, is_ident := pair.field.derived.(^ast.Ident)
			if !is_ident || field.name != "private" {
				continue
			}
			value, is_literal := pair.value.derived.(^ast.Basic_Lit)
			if !is_literal {
				continue
			}
			text := value.tok.text
			if len(text) >= 2 &&
			   (text[0] == '"' || text[0] == '`') &&
			   text[len(text) - 1] == text[0] &&
			   text[1:len(text) - 1] == "file" {
				return true
			}
		}
	}
	return false
}

// Walks the own region of a node: its value without the pairs that are nodes of their own. It adds
// those nodes as children, and keeps the names that the region uses and does not declare.
@(private = "file")
scan_region :: proc(graph: ^Graph, index: int) {
	value := graph.nodes[index].value
	// A procedure of a foreign block has no body, so it has no edge.
	if literal, is_literal := value.derived.(^ast.Proc_Lit); is_literal && literal.body == nil {
		return
	}

	region: Region
	visitor := ast.Visitor {
		visit = visit_region,
		data  = &region,
	}
	ast.walk(&visitor, value)

	for nested in region.nested {
		parent := graph.nodes[index]
		child := add_node(
			graph,
			Proc_Node {
				name = nested.name.name,
				display = strings.concatenate({parent.display, ".", nested.name.name}),
				source = parent.source,
				line = nested.name.pos.line,
				value = nested.value,
				parent = index,
				deferred = deferred_names(nested.attributes),
			},
		)
		append(&graph.nodes[index].children, child)
	}

	uses: [dynamic]string
	seen: map[string]struct{}
	for name in region.used {
		if name in region.declared || name in seen {
			continue
		}
		seen[name] = {}
		append(&uses, name)
	}
	graph.nodes[index].uses = uses[:]
}

@(private = "file")
visit_region :: proc(visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return visitor
	}
	region := (^Region)(visitor.data)
	#partial switch n in node.derived {
	case ^ast.Ident:
		if rawptr(n) not_in region.not_uses {
			append(&region.used, n.name)
		}
	case ^ast.Selector_Expr:
		// The field is looked up in what the expression is, not in the scope.
		ast.walk(visitor, n.expr)
		return nil
	case ^ast.Implicit_Selector_Expr, ^ast.Branch_Stmt, ^ast.Attribute:
		return nil
	case ^ast.Field_Value:
		// The key of a field value is a field, or a name that the other side of the language
		// resolves, and its value is an expression of the region.
		if _, is_ident := n.field.derived.(^ast.Ident); !is_ident {
			ast.walk(visitor, n.field)
		}
		ast.walk(visitor, n.value)
		return nil
	case ^ast.Value_Decl:
		return visit_value_decl(visitor, region, n)
	case ^ast.Proc_Lit:
		// The parameters and the results of a literal are declared in its body. The fields of a
		// procedure type, a struct, a union, and a bit field are neither declarations nor uses.
		if n.type != nil {
			declare_fields(region, n.type.params)
			declare_fields(region, n.type.results)
		}
	case ^ast.Field:
		for name in n.names {
			not_a_use(region, name)
		}
	case ^ast.Poly_Type:
		if n.type != nil {
			region.declared[n.type.name] = {}
		}
	case ^ast.Range_Stmt:
		for value in n.vals {
			declare(region, value)
		}
		not_a_use(region, n.label)
	case ^ast.Unroll_Range_Stmt:
		declare(region, n.val0)
		declare(region, n.val1)
		not_a_use(region, n.label)
	case ^ast.Type_Switch_Stmt:
		if n.tag != nil {
			if assign, is_assign := n.tag.derived.(^ast.Assign_Stmt); is_assign {
				for value in assign.lhs {
					declare(region, value)
				}
			}
		}
		not_a_use(region, n.label)
	case ^ast.For_Stmt:
		not_a_use(region, n.label)
	case ^ast.Switch_Stmt:
		not_a_use(region, n.label)
	case ^ast.If_Stmt:
		not_a_use(region, n.label)
	case ^ast.Block_Stmt:
		not_a_use(region, n.label)
	case ^ast.Enum_Type:
		for member in n.fields {
			not_a_use(region, member)
		}
	case ^ast.Bit_Field_Field:
		not_a_use(region, n.name)
	}
	return visitor
}

// Declares the names of the fields of a parameter list or a result list, which may be nil.
@(private = "file")
declare_fields :: proc(region: ^Region, fields: ^ast.Field_List) {
	if fields == nil {
		return
	}
	for field in fields.list {
		for name in field.names {
			declare(region, name)
		}
	}
}

// A declaration of the region. A constant whose value is a procedure literal or a procedure group
// is a node of its own, so its pair is not part of the region. Every other pair is, and the names
// of the pairs that are part of it are declared.
@(private = "file")
visit_value_decl :: proc(
	visitor: ^ast.Visitor,
	region: ^Region,
	decl: ^ast.Value_Decl,
) -> ^ast.Visitor {
	has_node := false
	for i in 0 ..< len(decl.names) {
		if _, is_node := node_of(decl, i); is_node {
			has_node = true
		}
	}
	if !has_node {
		for name in decl.names {
			declare(region, name)
		}
		return visitor
	}

	for name, i in decl.names {
		if ident, is_node := node_of(decl, i); is_node {
			append(
				&region.nested,
				Nested{name = ident, value = decl.values[i], attributes = decl.attributes[:]},
			)
		} else {
			declare(region, name)
		}
	}
	if decl.type != nil {
		ast.walk(visitor, decl.type)
	}
	for value, i in decl.values {
		if _, is_node := node_of(decl, i); !is_node {
			ast.walk(visitor, value)
		}
	}
	return nil
}

// Declares the name of an identifier.
@(private = "file")
declare :: proc(region: ^Region, expr: ^ast.Expr) {
	if expr == nil {
		return
	}
	if name, is_ident := expr.derived.(^ast.Ident); is_ident {
		region.declared[name.name] = {}
	}
}

// Marks an identifier that is a label, or the name of a field or of an enum's member, which no scope
// resolves.
@(private = "file")
not_a_use :: proc(region: ^Region, expr: ^ast.Expr) {
	if expr == nil {
		return
	}
	if name, is_ident := expr.derived.(^ast.Ident); is_ident {
		region.not_uses[rawptr(name)] = {}
	}
}

// Gives a node an edge to what each name of its own region resolves to, and to what each name of
// its deferred attributes resolves to. Odin resolves an attribute where the declaration is, so
// the names of the region do not hide a deferred name, and the search for it starts in the node's
// parent.
@(private = "file")
resolve_uses :: proc(graph: ^Graph, index: int) {
	for name in graph.nodes[index].uses {
		resolve_name(graph, index, index, name)
	}
	for name in graph.nodes[index].deferred {
		resolve_name(graph, index, graph.nodes[index].parent, name)
	}
}

// Gives the node `from` an edge to what the name resolves to when the search starts in the node
// `scope` (-1 for the scope of the file): the nodes of that name declared in the scope or in the
// nearest of its parents that declares one, else those at the scope of the file of `from`, else
// those of the other files that are not private to their file.
@(private = "file")
resolve_name :: proc(graph: ^Graph, from, scope: int, name: string) {
	found := false
	for current := scope; current >= 0 && !found; current = graph.nodes[current].parent {
		for child in graph.nodes[current].children {
			if graph.nodes[child].name == name {
				add_edge(graph, from, child)
				found = true
			}
		}
	}
	if found {
		return
	}

	candidates := graph.file_scope[name]
	for candidate in candidates {
		if graph.nodes[candidate].source == graph.nodes[from].source {
			add_edge(graph, from, candidate)
			found = true
		}
	}
	if found {
		return
	}
	for candidate in candidates {
		if !graph.nodes[candidate].file_private {
			add_edge(graph, from, candidate)
		}
	}
}

@(private = "file")
add_edge :: proc(graph: ^Graph, from, to: int) {
	if !slice.contains(graph.nodes[from].callees[:], to) {
		append(&graph.nodes[from].callees, to)
	}
}

// The cycles of the graph: its strongly connected components that have two or more nodes, or one
// node with an edge to itself. Tarjan's algorithm over an explicit stack of frames, so that no
// graph can overflow the stack.
@(private = "file")
cycles_of :: proc(nodes: []Proc_Node) -> [][]int {
	Frame :: struct {
		node: int, // being visited
		next: int, // the index of its next edge
	}

	order := make([]int, len(nodes)) // the order of discovery, -1 for a node not found yet
	low := make([]int, len(nodes)) // the lowest order that the node's subtree reaches
	on_stack := make([]bool, len(nodes))
	for i in 0 ..< len(nodes) {
		order[i] = -1
	}
	stack: [dynamic]int // the nodes of components that are not complete
	frames: [dynamic]Frame
	cycles: [dynamic][]int
	counter := 0

	for root in 0 ..< len(nodes) {
		if order[root] >= 0 {
			continue
		}
		order[root], low[root] = counter, counter
		counter += 1
		append(&stack, root)
		on_stack[root] = true
		append(&frames, Frame{node = root})

		for len(frames) > 0 {
			frame := &frames[len(frames) - 1]
			node := frame.node
			if frame.next < len(nodes[node].callees) {
				callee := nodes[node].callees[frame.next]
				frame.next += 1
				if order[callee] < 0 {
					order[callee], low[callee] = counter, counter
					counter += 1
					append(&stack, callee)
					on_stack[callee] = true
					append(&frames, Frame{node = callee})
				} else if on_stack[callee] {
					low[node] = min(low[node], order[callee])
				}
				continue
			}

			if low[node] == order[node] {
				first := len(stack) - 1
				for stack[first] != node {
					first -= 1
				}
				members := slice.clone(stack[first:])
				for member in members {
					on_stack[member] = false
				}
				resize(&stack, first)
				if len(members) > 1 || slice.contains(nodes[node].callees[:], node) {
					append(&cycles, members)
				}
			}
			pop(&frames)
			if len(frames) > 0 {
				caller := frames[len(frames) - 1].node
				low[caller] = min(low[caller], low[node])
			}
		}
	}
	return cycles[:]
}
