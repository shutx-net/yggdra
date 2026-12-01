package graph

import "../snapshot"
import "core:mem"
import "core:slice"

// The label of the external group.
@(private)
EXTERNAL_LABEL :: "external"

// The directory trie behind the groups: one node per distinct directory prefix
// of a module package, keyed by one segment at a time.
@(private)
Trie_Node :: struct {
	path:        string, // the directory up to and including this node's segment, as written; "." for the root
	segment_len: i32, // the bytes of the node's own segment at the end of `path`
	parent:      i32, // -1 for the root
	kids:        i32, // child nodes
	packages:    i32, // packages whose directory ends here
}

// Builds the directory groups, `g.group_of`, and `g.roots`.
//
// The module packages are grouped by the segments of their dir into a tree. A
// group that holds no package and has exactly one child group is merged into
// that child, and a group exists only when a package lies in it or below it.
// All external packages form one more group, which comes last. The groups are
// numbered in the pre-order of the tree, with child groups sorted by path,
// segment by segment, and packages by ID, so the numbering does not depend on
// the order of the records.
//
// The packages are sorted by directory first, so that the trie grows in
// pre-order and each package only has to be compared with the directory before
// it: building the trie costs the total length of the dirs, whatever their
// depth, and nothing recurses. The sort adds one comparison per step of a
// sort, and a comparison of two dirs stops at the first byte that differs.
@(private)
build_groups :: proc(g: ^Graph, keep, temp: mem.Allocator) {
	nodes := g.snap.nodes
	n := len(nodes)

	module_packages := make([dynamic]i32, 0, g.counts.module_packages, temp)
	defer delete(module_packages)
	external_packages := 0
	for node, i in nodes {
		if node.kind == .Package {
			if node.external {
				external_packages += 1
			} else {
				append(&module_packages, i32(i))
			}
		}
	}
	slice.sort_by_with_data(module_packages[:], package_dir_less, raw_data(nodes))

	trie, trie_of := build_trie(nodes, module_packages[:], temp)
	defer delete(trie)
	defer delete(trie_of, temp)

	// The groups are the trie nodes that hold a package or branch. The trie was
	// built in pre-order, so numbering them in order is the pre-order of the
	// groups, and the nearest group above a node is known by the time the node
	// is reached.
	group_id := make([]i32, len(trie), temp)
	defer delete(group_id, temp)
	above := make([]i32, len(trie), temp) // the nearest group above each trie node: its trie node, or -1
	defer delete(above, temp)
	module_groups := 0
	for t in 0 ..< len(trie) {
		above[t] = -1
		if parent := trie[t].parent; parent >= 0 {
			above[t] = parent if group_id[parent] >= 0 else above[parent]
		}
		group_id[t] = -1
		if trie[t].packages > 0 || trie[t].kids >= 2 {
			group_id[t] = i32(module_groups)
			module_groups += 1
		}
	}

	total := module_groups + (1 if external_packages > 0 else 0)
	groups := make([]Group, total, keep)
	parents := make([]i32, total, temp)
	defer delete(parents, temp)
	for t in 0 ..< len(trie) {
		gi := group_id[t]
		if gi < 0 {
			continue
		}
		group := &groups[gi]
		group.path = trie[t].path
		group.parent = -1
		if above[t] >= 0 {
			group.parent = group_id[above[t]]
			parent := groups[group.parent]
			group.depth = parent.depth + 1
			// The path below the parent group's, which the module root has none of.
			group.label = group.path if parent.path == "." else group.path[len(parent.path) + 1:]
		} else {
			group.label = group.path
		}
		parents[gi] = group.parent
	}
	if external_packages > 0 {
		groups[module_groups] = Group {
			label    = EXTERNAL_LABEL,
			parent   = -1,
			external = true,
		}
		parents[module_groups] = -1
	}

	g.group_of = make([]i32, n, keep)
	for node, i in nodes {
		g.group_of[i] = -1
		if node.kind == .Package {
			g.group_of[i] = i32(module_groups) if node.external else group_id[trie_of[i]]
		}
	}
	child_lists := bucket(total, parents, nil, keep, temp)
	package_lists := bucket(total, g.group_of, nil, keep, temp)
	for i in 0 ..< total {
		groups[i].groups = child_lists[i]
		groups[i].packages = package_lists[i]
	}
	g.groups = groups

	roots := make([dynamic]i32, 0, 2, temp)
	defer delete(roots)
	if module_groups > 0 {
		append(&roots, 0)
	}
	if external_packages > 0 {
		append(&roots, i32(module_groups))
	}
	g.roots = slice.clone(roots[:], keep)
}

// Builds the directory trie of the module packages, which are sorted by
// directory: the trie nodes in the order of their creation, which is the
// pre-order of the trie with its children sorted, and the trie node that each
// package's directory ends at (for the node numbers of the packages only).
@(private)
build_trie :: proc(
	nodes: []snapshot.Node,
	module_packages: []i32,
	temp: mem.Allocator,
) -> (
	trie: [dynamic]Trie_Node,
	trie_of: []i32,
) {
	trie = make([dynamic]Trie_Node, 0, 16, temp)
	append(&trie, Trie_Node{path = ".", parent = -1})
	trie_of = make([]i32, len(nodes), temp)
	// The trie nodes from the root to the previous package's directory.
	stack := make([dynamic]i32, 0, 16, temp)
	defer delete(stack)
	append(&stack, 0)
	for p in module_packages {
		dir := nodes[p].dir
		if dir == "." {
			dir = ""
		}
		depth, start := 0, 0
		for start < len(dir) {
			end := start
			for end < len(dir) && dir[end] != '/' {
				end += 1
			}
			depth += 1
			segment := dir[start:end]
			if depth >= len(stack) || segment_of(trie[stack[depth]]) != segment {
				// A directory that is not below the previous one: its
				// segments are new nodes, since equal prefixes are next to
				// each other once the directories are sorted.
				resize(&stack, depth)
				parent := stack[depth - 1]
				append(
					&trie,
					Trie_Node{path = dir[:end], segment_len = i32(len(segment)), parent = parent},
				)
				trie[parent].kids += 1
				append(&stack, i32(len(trie) - 1))
			}
			start = end + 1
		}
		resize(&stack, depth + 1)
		trie_of[p] = stack[depth]
		trie[stack[depth]].packages += 1
	}
	return
}

// The segment that ends a trie node's path.
@(private)
segment_of :: proc(node: Trie_Node) -> string {
	return node.path[len(node.path) - int(node.segment_len):]
}

// Orders module packages by directory, then by node index, which is by ID.
@(private)
package_dir_less :: proc(a, b: i32, user_data: rawptr) -> bool {
	nodes := ([^]snapshot.Node)(user_data)
	dir_a, dir_b := nodes[a].dir, nodes[b].dir
	if dir_a != dir_b {
		return dir_less(dir_a, dir_b)
	}
	return a < b
}

// Whether directory a comes before b, segment by segment: bytes compare as
// usual, except that '/' is lower than any other byte (no path has a NUL), so
// "a/z" comes before "a-x" as their first segments, "a" and "a-x", do. The
// module root, ".", has no segment and comes first.
@(private)
dir_less :: proc(a, b: string) -> bool {
	a, b := a, b
	if a == "." {
		a = ""
	}
	if b == "." {
		b = ""
	}
	for i in 0 ..< min(len(a), len(b)) {
		if a[i] != b[i] {
			x, y := a[i], b[i]
			if x == '/' {
				x = 0
			}
			if y == '/' {
				y = 0
			}
			return x < y
		}
	}
	return len(a) < len(b)
}
