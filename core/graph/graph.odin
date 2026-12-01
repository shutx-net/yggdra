// Package graph indexes a validated snapshot and answers questions about it:
// containment, edges, import adjacency, directory groups, import layers,
// neighbourhoods, and search. It also derives what expanding and collapsing
// need (aggregate.odin): the class of a calls edge, a numbering of the boxes of
// a view, what is visible under an expansion, and the edges between the visible
// boxes, aggregated from the edges of what they hide.
//
// The package is deterministic. It knows nothing about analyzers, and it never
// reads an ID, a name, or the header's context: no result depends on the
// language that was analyzed, on the order of the records in the stream, or on
// the iteration order of a map. What it may import, and that nothing in it
// recurses, are rules of docs/core.md#packages, which tools/corecheck checks.
package graph

import "../snapshot"
import "core:mem"

// What a snapshot holds, counted once.
Counts :: struct {
	nodes:             [snapshot.Node_Kind]int,
	module_packages:   int, // packages that are not external
	external_packages: int,
	edges:             [snapshot.Edge_Kind]int,
	errors:            int, // diagnostics with severity error
	warnings:          int,
}

// A directory group: the packages that share one directory, and the groups of
// the directories below it.
Group :: struct {
	path:     string, // the directory as written in the stream, "." for the module root, "" for the external group
	label:    string, // the path below the parent group's path; "." for the module root; "external" for the external group
	parent:   i32, // index into Graph.groups; -1 for a root group
	groups:   []i32, // child groups in pre-order
	packages: []i32, // node indices, sorted by ID
	external: bool,
	depth:    i32, // root groups are 0, a child is one more than its parent
}

// A graph owns the snapshot it was made from and every index built on it. Free
// both with destroy. Do not copy a Graph and free both copies.
//
// Every list that holds node or edge numbers is sorted: node numbers are
// positions in snap.nodes, which is sorted by ID, so sorted node numbers are
// sorted IDs.
Graph :: struct {
	snap:        snapshot.Snapshot, // owned
	children:    [][]i32, // per node: the nodes it contains, sorted by ID
	out_edges:   [][]i32, // per node: the indices into snap.edges of the edges it is the source of, in edge order
	in_edges:    [][]i32, // per node: the indices of the edges that target it; an unresolved edge is in no list
	imports_out: [][]i32, // per node: the packages it imports, sorted by ID (empty for a node that is not a package)
	imports_in:  [][]i32, // per node: the packages that import it, sorted by ID
	package_of:  []i32, // per node: its package, a package being its own; -1 when there is none
	groups:      []Group, // in pre-order of the group tree; the external group, if any, last
	roots:       []i32, // the module root group, then the external group, each only if it exists
	group_of:    []i32, // per node: the group of a package, -1 for any other node
	counts:      Counts,
	incomplete:  bool, // there is an error diagnostic
	arena:       mem.Dynamic_Arena, // holds every index above
}

// Builds the indexes of a snapshot that snapshot.read accepted. The graph takes
// ownership of `s`: never destroy it yourself, destroy the graph. The indexes
// live in an arena that `allocator` backs.
build :: proc(s: snapshot.Snapshot, allocator := context.allocator) -> (g: Graph) {
	mem.dynamic_arena_init(&g.arena, allocator, allocator)
	g.snap = s
	keep := mem.dynamic_arena_allocator(&g.arena)

	nodes, edges := g.snap.nodes, g.snap.edges
	n := len(nodes)

	// The parent of every node, for the children.
	keys := make([]i32, max(n, len(edges)), allocator)
	defer delete(keys, allocator)
	for node, i in nodes {
		keys[i] = node.parent
	}
	g.children = bucket(n, keys[:n], nil, keep, allocator)

	// The edges are sorted by source, so each list is in edge order.
	for edge, e in edges {
		keys[e] = edge.source
	}
	g.out_edges = bucket(n, keys[:len(edges)], nil, keep, allocator)
	for edge, e in edges {
		keys[e] = edge.target
	}
	g.in_edges = bucket(n, keys[:len(edges)], nil, keep, allocator)

	// The imports edges, by source and by target. The edges are sorted by
	// (source, kind, target), so the imports of a package come out sorted by
	// target, and walking the edges in order lists the importers of a package
	// in order too.
	sources := make([dynamic]i32, 0, len(edges), allocator)
	defer delete(sources)
	targets := make([dynamic]i32, 0, len(edges), allocator)
	defer delete(targets)
	for edge in edges {
		if edge.kind == .Imports {
			append(&sources, edge.source)
			append(&targets, edge.target)
		}
	}
	g.imports_out = bucket(n, sources[:], targets[:], keep, allocator)
	g.imports_in = bucket(n, targets[:], sources[:], keep, allocator)

	g.package_of = make([]i32, n, keep)
	for i in 0 ..< n {
		g.package_of[i] = package_of(nodes, i32(i))
	}
	g.counts = count(&g.snap)
	g.incomplete = g.counts.errors > 0
	build_groups(&g, keep, allocator)
	return
}

// The package that contains a node, a package being its own, or -1. A
// declaration is contained in a package, and a method in a type or an
// interface that is contained in a package, so two parents are enough.
@(private)
package_of :: proc(nodes: []snapshot.Node, node: i32) -> i32 {
	top := node
	for _ in 0 ..< 2 {
		if nodes[top].parent >= 0 {
			top = nodes[top].parent
		}
	}
	return top if nodes[top].kind == .Package else -1
}

@(private)
count :: proc(s: ^snapshot.Snapshot) -> (counts: Counts) {
	for node in s.nodes {
		counts.nodes[node.kind] += 1
		if node.kind == .Package {
			if node.external {
				counts.external_packages += 1
			} else {
				counts.module_packages += 1
			}
		}
	}
	for edge in s.edges {
		counts.edges[edge.kind] += 1
	}
	for diagnostic in s.diagnostics {
		switch diagnostic.severity {
		case .Error:
			counts.errors += 1
		case .Warning:
			counts.warnings += 1
		}
	}
	return
}

// Makes `n` lists from `keys`: `values[i]` is listed under `keys[i]` (`i`
// itself when `values` is nil), and a negative key lists nothing. Each list
// holds its values in the order of their positions in `keys`. The lists are
// slices of one array that counting passes fill, so no list needs a sort of
// its own.
@(private)
bucket :: proc(n: int, keys: []i32, values: []i32, keep, temp: mem.Allocator) -> [][]i32 {
	start := make([]int, n + 1, temp)
	defer delete(start, temp)
	total := 0
	for key in keys {
		if key >= 0 {
			start[key + 1] += 1
			total += 1
		}
	}
	for i in 0 ..< n {
		start[i + 1] += start[i]
	}
	flat := make([]i32, total, keep)
	fill := make([]int, n, temp)
	defer delete(fill, temp)
	for key, i in keys {
		if key >= 0 {
			flat[start[key] + fill[key]] = values[i] if values != nil else i32(i)
			fill[key] += 1
		}
	}
	lists := make([][]i32, n, keep)
	for i in 0 ..< n {
		lists[i] = flat[start[i]:start[i + 1]]
	}
	return lists
}

destroy :: proc(g: ^Graph) {
	snapshot.destroy(&g.snap)
	mem.dynamic_arena_destroy(&g.arena)
	g^ = {}
}

// The index of the node with this ID, by binary search. The nodes are sorted
// by ID, bytewise, as strings compare.
find_node :: proc(g: ^Graph, id: string) -> (index: i32, found: bool) {
	lo, hi := 0, len(g.snap.nodes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if g.snap.nodes[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(g.snap.nodes) && g.snap.nodes[lo].id == id {
		return i32(lo), true
	}
	return -1, false
}
