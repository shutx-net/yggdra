// The graph of the Phase 1 viewer spike: the nodes of a snapshot sorted by ID,
// their containment, the import adjacency of the packages, and the directory
// groups that the containment layout nests the packages in.
//
// Everything here is headless (core: packages only) and deterministic: no
// result depends on the order of the records in the stream or on the
// iteration order of a map.
package model

import "core:mem"
import "core:slice"
import "core:strings"

// The path of the one group that holds every external package. The group is
// told apart from a directory group by its `external` field, not by its path.
EXTERNAL_GROUP_PATH :: "<external>"

// The most segments one package directory may have. Directory segments come
// from the stream, which is untrusted, and every distinct segment prefix
// becomes an entry of the group tree. Real modules stay far below it (the
// golang.org/x/tools snapshot reaches depth 6).
MAX_DIR_SEGMENTS :: 64

Node :: struct {
	id, name: string,
	kind:     Kind,
	external: bool,
	parent:   i32, // index of the containing node; -1 for packages
	group:    i32, // index of the directory group; packages only, else -1
	dir:      string, // packages that are not external: the directory as written in the stream
	file:     string, // declarations that carry a location
	line:     i32,
	col:      i32,
}

// A directory group: the packages that share one directory, and the groups of
// the directories below it. The path is the normalized directory ("." for the
// module root) or EXTERNAL_GROUP_PATH. The child groups are sorted by path and
// the packages by ID.
Group :: struct {
	path:     string,
	parent:   i32, // index of the parent group; -1 for a root group
	groups:   []i32,
	packages: []i32, // node indices
	external: bool,
}

// A graph owns its memory (an arena that the loader fills). Free it with
// destroy_graph. Do not copy a Graph and free both copies.
Graph :: struct {
	module:              string, // header.context.module when it is a string, else ""
	nodes:               []Node, // sorted by ID, bytewise
	children:            [][]i32, // per node: the contained nodes, sorted by ID
	imports_out:         [][]i32, // per node (packages): the imported packages, sorted by ID
	imports_in:          [][]i32, // per node (packages): the importing packages, sorted by ID
	imports_edges:       int,
	calls_edges:         int, // counted but not drawn
	error_diagnostics:   int,
	warning_diagnostics: int,
	groups:              []Group, // in pre-order of the group tree
	roots:               []i32, // the module root group, then the external group, each only if it exists
	arena:               mem.Dynamic_Arena,
}

destroy_graph :: proc(g: ^Graph) {
	mem.dynamic_arena_destroy(&g.arena)
	g^ = {}
}

node_count :: proc(g: ^Graph) -> int {
	return len(g.nodes)
}

edge_count :: proc(g: ^Graph) -> int {
	return g.imports_edges + g.calls_edges
}

diagnostic_count :: proc(g: ^Graph) -> int {
	return g.error_diagnostics + g.warning_diagnostics
}

// Binary search by ID; the nodes are sorted bytewise.
find_node :: proc(g: ^Graph, id: string) -> (index: i32, found: bool) {
	return find_in_nodes(g.nodes, id)
}

@(private)
find_in_nodes :: proc(nodes: []Node, id: string) -> (index: i32, found: bool) {
	lo, hi := 0, len(nodes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		switch {
		case nodes[mid].id < id:
			lo = mid + 1
		case nodes[mid].id > id:
			hi = mid
		case:
			return i32(mid), true
		}
	}
	return -1, false
}

// The import layer of every package: 0 when it imports nothing, else 1 plus
// the largest layer among the packages it imports. External packages import
// nothing, so they are layer 0. Other nodes get -1.
//
// The walk is iterative (a stream can chain packages as deep as it likes),
// visits the packages in ID order, and follows each package's imports in ID
// order. An import that leads back to a package still on the walk's stack
// would close a cycle: it is ignored and counted in `cycle_edges`, so the
// walk ends on a cyclic stream.
import_layers :: proc(
	g: ^Graph,
	allocator := context.allocator,
) -> (
	layers: []i32,
	cycle_edges: int,
) {
	n := len(g.nodes)
	layers = make([]i32, n, allocator)
	for i in 0 ..< n {
		layers[i] = -1
	}
	// 0: not visited, 1: on the stack, 2: done.
	state := make([]u8, n, allocator)
	defer delete(state, allocator)
	cursor := make([]int, n, allocator)
	defer delete(cursor, allocator)
	stack := make([dynamic]i32, 0, 64, allocator)
	defer delete(stack)

	for root in 0 ..< n {
		if g.nodes[root].kind != .Package || state[root] != 0 {
			continue
		}
		state[root] = 1
		append(&stack, i32(root))
		for len(stack) > 0 {
			v := stack[len(stack) - 1]
			outs := g.imports_out[v]
			if cursor[v] < len(outs) {
				w := outs[cursor[v]]
				cursor[v] += 1
				switch state[w] {
				case 0:
					state[w] = 1
					append(&stack, w)
				case 1:
					cycle_edges += 1
				}
				continue
			}
			// Every import of v is settled. A target that is still on the
			// stack closed a cycle (counted above); the others are done.
			best: i32 = 0
			for w in outs {
				if state[w] == 2 {
					best = max(best, layers[w] + 1)
				}
			}
			layers[v] = best
			state[v] = 2
			_ = pop(&stack)
		}
	}
	return
}

// The largest value of `layers`, or 0 when it is empty.
max_layer :: proc(layers: []i32) -> i32 {
	best: i32 = 0
	for layer in layers {
		best = max(best, layer)
	}
	return best
}

// ---------------------------------------------------------------------------
// Construction. The loader (snapshot.odin) calls these once the nodes are
// sorted and every reference is resolved. `keep` is the graph's arena; `temp`
// is for arrays that die with the call.

// children[i] lists the nodes whose parent is i, in node (= ID) order.
@(private)
build_children :: proc(nodes: []Node, keep, temp: mem.Allocator) -> [][]i32 {
	n := len(nodes)
	start := make([]int, n + 1, temp)
	defer delete(start, temp)
	total := 0
	for node in nodes {
		if node.parent >= 0 {
			start[node.parent + 1] += 1
			total += 1
		}
	}
	for i in 0 ..< n {
		start[i + 1] += start[i]
	}
	flat := make([]i32, total, keep)
	fill := make([]int, n, temp)
	defer delete(fill, temp)
	for node, i in nodes {
		if node.parent >= 0 {
			p := int(node.parent)
			flat[start[p] + fill[p]] = i32(i)
			fill[p] += 1
		}
	}
	children := make([][]i32, n, keep)
	for i in 0 ..< n {
		children[i] = flat[start[i]:start[i + 1]]
	}
	return children
}

@(private)
Import_Edge :: struct {
	src, dst: i32,
	line:     int,
}

@(private)
import_edge_less :: proc(a, b: Import_Edge) -> bool {
	if a.src != b.src {
		return a.src < b.src
	}
	if a.dst != b.dst {
		return a.dst < b.dst
	}
	return a.line < b.line
}

// Builds imports_out and imports_in from the import edges (sorted here). A
// package imports another at most once: when an edge repeats, nothing is
// built and `duplicate_line` is the line of the first repeated edge.
@(private)
build_imports :: proc(
	g: ^Graph,
	edges: []Import_Edge,
	keep, temp: mem.Allocator,
) -> (
	duplicate_line: int,
) {
	slice.sort_by(edges, import_edge_less)
	for k in 1 ..< len(edges) {
		a, b := edges[k - 1], edges[k]
		if a.src == b.src && a.dst == b.dst && (duplicate_line == 0 || b.line < duplicate_line) {
			duplicate_line = b.line
		}
	}
	if duplicate_line != 0 {
		return
	}

	n := len(g.nodes)
	out_start := make([]int, n + 1, temp)
	defer delete(out_start, temp)
	in_start := make([]int, n + 1, temp)
	defer delete(in_start, temp)
	for e in edges {
		out_start[e.src + 1] += 1
		in_start[e.dst + 1] += 1
	}
	for i in 0 ..< n {
		out_start[i + 1] += out_start[i]
		in_start[i + 1] += in_start[i]
	}

	// The edges are sorted by (src, dst), so each source already lists its
	// targets in order, and walking the edges in order lists each target's
	// sources in order too.
	flat_out := make([]i32, len(edges), keep)
	flat_in := make([]i32, len(edges), keep)
	in_fill := make([]int, n, temp)
	defer delete(in_fill, temp)
	for e, k in edges {
		flat_out[k] = e.dst
		flat_in[in_start[e.dst] + in_fill[e.dst]] = e.src
		in_fill[e.dst] += 1
	}
	g.imports_out = make([][]i32, n, keep)
	g.imports_in = make([][]i32, n, keep)
	for i in 0 ..< n {
		g.imports_out[i] = flat_out[out_start[i]:out_start[i + 1]]
		g.imports_in[i] = flat_in[in_start[i]:in_start[i + 1]]
	}
	g.imports_edges = len(edges)
	return
}

@(private)
Trie_Node :: struct {
	path:     string,
	kids:     [dynamic]i32,
	packages: [dynamic]i32,
}

@(private)
Emit_Frame :: struct {
	trie:   i32,
	parent: i32,
}

@(private)
new_trie_node :: proc(path: string, a: mem.Allocator) -> Trie_Node {
	return Trie_Node{path = path, kids = make([dynamic]i32, a), packages = make([dynamic]i32, a)}
}

// The effective trie node of `t`: a node that holds no package itself and has
// exactly one child is merged into that child.
@(private)
skip_single :: proc(trie: []Trie_Node, t: i32) -> i32 {
	t := t
	for len(trie[t].packages) == 0 && len(trie[t].kids) == 1 {
		t = trie[t].kids[0]
	}
	return t
}

@(private)
trie_index :: proc(index_of: map[string]i32, path: string) -> i32 {
	if path == "." {
		return 0
	}
	return index_of[path]
}

// Builds the directory groups. `norm_dirs[i]` is the normalized directory of
// node i (read for module packages only). Module packages are grouped by the
// segments of their directory into a tree. A group with no package of its own
// and exactly one child group is merged into that child. A group exists only
// when it holds at least one package. All external packages form one more
// group. The groups are numbered in the pre-order of the tree, children sorted
// by path, so the numbering does not depend on the order of the records.
@(private)
build_groups :: proc(g: ^Graph, norm_dirs: []string, keep, temp: mem.Allocator) {
	scratch: mem.Dynamic_Arena
	mem.dynamic_arena_init(&scratch, temp, temp)
	defer mem.dynamic_arena_destroy(&scratch)
	sa := mem.dynamic_arena_allocator(&scratch)

	// Every directory prefix of every module package; the value becomes the
	// trie index below.
	index_of := make(map[string]i32, sa)
	external := make([dynamic]i32, sa)
	any_module := false
	for node, i in g.nodes {
		if node.kind != .Package {
			continue
		}
		if node.external {
			append(&external, i32(i))
			continue
		}
		any_module = true
		path := norm_dirs[i]
		if path == "." {
			continue
		}
		for k in 0 ..< len(path) {
			if path[k] == '/' {
				index_of[path[:k]] = -1
			}
		}
		index_of[path] = -1
	}

	// The trie is created in bytewise path order. A path sorts after its
	// parent path, and every list of children comes out sorted.
	paths := make([dynamic]string, sa)
	for path in index_of {
		append(&paths, path)
	}
	slice.sort_by(paths[:], proc(a, b: string) -> bool {
		return a < b
	})
	trie := make([dynamic]Trie_Node, sa)
	append(&trie, new_trie_node(".", sa))
	for path in paths {
		idx := i32(len(trie))
		index_of[path] = idx
		parent: i32 = 0
		if cut := strings.last_index_byte(path, '/'); cut >= 0 {
			parent = index_of[path[:cut]]
		}
		append(&trie, new_trie_node(path, sa))
		append(&trie[parent].kids, idx)
	}
	for node, i in g.nodes {
		if node.kind == .Package && !node.external {
			append(&trie[trie_index(index_of, norm_dirs[i])].packages, i32(i))
		}
	}

	// Number the effective groups in pre-order.
	group_trie := make([dynamic]i32, sa)
	group_parent := make([dynamic]i32, sa)
	group_of := make([]i32, len(trie), sa)
	for i in 0 ..< len(group_of) {
		group_of[i] = -1
	}
	if any_module {
		stack := make([dynamic]Emit_Frame, sa)
		append(&stack, Emit_Frame{skip_single(trie[:], 0), -1})
		for len(stack) > 0 {
			frame := pop(&stack)
			gi := i32(len(group_trie))
			append(&group_trie, frame.trie)
			append(&group_parent, frame.parent)
			group_of[frame.trie] = gi
			kids := trie[frame.trie].kids
			for k := len(kids) - 1; k >= 0; k -= 1 {
				append(&stack, Emit_Frame{skip_single(trie[:], kids[k]), gi})
			}
		}
	}

	module_groups := len(group_trie)
	total := module_groups + (1 if len(external) > 0 else 0)
	groups := make([]Group, total, keep)
	child_count := make([]int, total, sa)
	package_count := make([]int, total, sa)
	for gi in 0 ..< module_groups {
		groups[gi].path = trie[group_trie[gi]].path
		groups[gi].parent = group_parent[gi]
		if group_parent[gi] >= 0 {
			child_count[group_parent[gi]] += 1
		}
	}
	for node, i in g.nodes {
		if node.kind == .Package && !node.external {
			gi := group_of[trie_index(index_of, norm_dirs[i])]
			g.nodes[i].group = gi
			package_count[gi] += 1
		}
	}
	if len(external) > 0 {
		gi := module_groups
		groups[gi].path = EXTERNAL_GROUP_PATH
		groups[gi].parent = -1
		groups[gi].external = true
		package_count[gi] = len(external)
		for i in external {
			g.nodes[i].group = i32(gi)
		}
	}
	for gi in 0 ..< total {
		groups[gi].groups = make([]i32, child_count[gi], keep)
		groups[gi].packages = make([]i32, package_count[gi], keep)
		child_count[gi] = 0
		package_count[gi] = 0
	}
	for gi in 0 ..< module_groups {
		if p := group_parent[gi]; p >= 0 {
			groups[p].groups[child_count[p]] = i32(gi)
			child_count[p] += 1
		}
	}
	for node, i in g.nodes {
		if node.kind == .Package {
			gi := node.group
			groups[gi].packages[package_count[gi]] = i32(i)
			package_count[gi] += 1
		}
	}

	g.groups = groups
	roots := make([dynamic]i32, 0, 2, sa)
	if any_module {
		append(&roots, 0)
	}
	if len(external) > 0 {
		append(&roots, i32(module_groups))
	}
	g.roots = make([]i32, len(roots), keep)
	copy(g.roots, roots[:])
}

// The normalized form of a directory: its segments joined by "/", with empty
// and "." segments dropped, or "." when nothing is left. The result is `dir`
// itself when that is already normal, else a copy in `keep`. `segments` is the
// number of segments kept. `temp` holds the working buffer.
@(private)
normalize_dir :: proc(
	dir: string,
	keep, temp: mem.Allocator,
) -> (
	normalized: string,
	segments: int,
) {
	buf := make([]u8, len(dir) + 1, temp)
	defer delete(buf, temp)
	used := 0
	rest := dir
	for segment in strings.split_iterator(&rest, "/") {
		if segment == "" || segment == "." {
			continue
		}
		if used > 0 {
			buf[used] = '/'
			used += 1
		}
		copy(buf[used:], segment)
		used += len(segment)
		segments += 1
	}
	switch {
	case used == 0:
		return ".", 0
	case string(buf[:used]) == dir:
		return dir, segments
	}
	return strings.clone(string(buf[:used]), keep), segments
}
