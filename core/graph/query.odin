package graph

import "../snapshot"
import "core:mem"
import "core:slice"

// The import layer of every package: 0 when it imports nothing, else 1 plus
// the largest layer among the packages it imports. External packages import
// nothing, so they are layer 0. Other nodes get -1.
//
// The walk is iterative (a snapshot can chain packages as deep as it likes),
// visits the packages in ID order, and follows each package's imports in ID
// order. An import that leads back to a package still on the walk's stack
// would close a cycle: it is ignored and counted in `cycle_edges`, so the
// walk ends on a cyclic snapshot. Which import of a cycle is the one ignored
// follows from those orders, so the layers do not depend on the order of the
// records.
import_layers :: proc(
	g: ^Graph,
	allocator := context.allocator,
) -> (
	layers: []i32,
	cycle_edges: int,
) {
	n := len(g.snap.nodes)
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
		if g.snap.nodes[root].kind != .Package || state[root] != 0 {
			continue
		}
		state[root] = 1
		append(&stack, i32(root))
		for len(stack) > 0 {
			v := stack[len(stack) - 1]
			imports := g.imports_out[v]
			if cursor[v] < len(imports) {
				w := imports[cursor[v]]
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
			for w in imports {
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

// Which way along an edge a walk goes: from its source to its target, or back.
Direction :: enum {
	Out,
	In,
}

// A node that a walk reached, and how many edges it took to get there.
Reached :: struct {
	node:     i32,
	distance: i32,
}

// The nodes that can be reached from `start` in at most `hops` edges of the
// given kinds, all going one way, each with the number of edges of its shortest
// way, sorted by (distance, ID). The start itself is not in the result, even
// when a cycle leads back to it. An unresolved edge has no target, so it leads
// nowhere. An unknown start, or no hops, reaches nothing.
neighborhood :: proc(
	g: ^Graph,
	start: i32,
	direction: Direction,
	hops: int,
	kinds: bit_set[snapshot.Edge_Kind],
	allocator := context.allocator,
) -> []Reached {
	n := len(g.snap.nodes)
	if start < 0 || int(start) >= n || hops <= 0 || kinds == {} {
		return nil
	}
	visited := make([]bool, n, allocator)
	defer delete(visited, allocator)
	visited[start] = true
	// A breadth-first walk: the result is its queue, so it is in order of
	// distance, and the walk ends when the queue holds nothing within reach.
	reached := make([dynamic]Reached, 0, 16, allocator)
	walk_from(g, start, 0, direction, kinds, visited, &reached)
	for head := 0; head < len(reached); head += 1 {
		r := reached[head]
		if int(r.distance) >= hops {
			break
		}
		walk_from(g, r.node, r.distance, direction, kinds, visited, &reached)
	}
	if len(reached) == 0 {
		delete(reached)
		return nil
	}
	// Node numbers are in ID order, so this is the order by ID.
	slice.sort_by(reached[:], proc(a, b: Reached) -> bool {
		if a.distance != b.distance {
			return a.distance < b.distance
		}
		return a.node < b.node
	})
	return reached[:]
}

// The nodes of the given kinds whose name or ID contains `text`, ignoring the
// case of ASCII letters, at most `limit` of them: first the nodes whose name
// equals the text, then those whose name contains it, then those whose ID
// contains it, each part in ID order. Other bytes, those of multi-byte
// characters included, must match exactly. An empty text, a limit of 0 or less,
// and no kinds give nothing.
search :: proc(
	g: ^Graph,
	text: string,
	limit: int,
	kinds: bit_set[snapshot.Node_Kind],
	allocator := context.allocator,
) -> []i32 {
	if text == "" || limit <= 0 || kinds == {} {
		return nil
	}
	// No part can use more than `limit` places, and a full first part leaves
	// none for the others.
	exact := make([dynamic]i32, 0, 16, allocator)
	defer delete(exact)
	by_name := make([dynamic]i32, 0, 16, allocator)
	defer delete(by_name)
	by_id := make([dynamic]i32, 0, 16, allocator)
	defer delete(by_id)
	for node, i in g.snap.nodes {
		if node.kind not_in kinds {
			continue
		}
		switch {
		case equals_fold(node.name, text):
			append(&exact, i32(i))
			if len(exact) >= limit {
				return concatenate_places(limit, allocator, exact[:])
			}
		case contains_fold(node.name, text):
			if len(by_name) < limit {
				append(&by_name, i32(i))
			}
		case contains_fold(node.id, text):
			if len(by_id) < limit {
				append(&by_id, i32(i))
			}
		}
	}
	return concatenate_places(limit, allocator, exact[:], by_name[:], by_id[:])
}

// The first `limit` of the parts, one after the other, in a slice of their
// own; nil when they hold nothing.
@(private)
concatenate_places :: proc(limit: int, allocator: mem.Allocator, parts: ..[]i32) -> []i32 {
	total := 0
	for part in parts {
		total += len(part)
	}
	total = min(total, limit)
	if total == 0 {
		return nil
	}
	places := make([]i32, total, allocator)
	filled := 0
	for part in parts {
		filled += copy(places[filled:], part)
	}
	return places
}

// An ASCII letter in lower case; any other byte as it is.
@(private)
fold :: proc(c: u8) -> u8 {
	return c + ('a' - 'A') if c >= 'A' && c <= 'Z' else c
}

@(private)
equals_fold :: proc(text, needle: string) -> bool {
	if len(text) != len(needle) {
		return false
	}
	for k in 0 ..< len(needle) {
		if fold(text[k]) != fold(needle[k]) {
			return false
		}
	}
	return true
}

@(private)
contains_fold :: proc(text, needle: string) -> bool {
	if len(needle) > len(text) {
		return false
	}
	for start in 0 ..= len(text) - len(needle) {
		matched := true
		for k in 0 ..< len(needle) {
			if fold(text[start + k]) != fold(needle[k]) {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
	}
	return false
}

// Reaches the nodes one edge away from `node`, which is `distance` edges from
// the start, that no walk has reached yet.
@(private)
walk_from :: proc(
	g: ^Graph,
	node: i32,
	distance: i32,
	direction: Direction,
	kinds: bit_set[snapshot.Edge_Kind],
	visited: []bool,
	reached: ^[dynamic]Reached,
) {
	edges := g.out_edges[node] if direction == .Out else g.in_edges[node]
	for e in edges {
		edge := g.snap.edges[e]
		if edge.kind not_in kinds {
			continue
		}
		// An unresolved edge has no target and is in no in list.
		next := edge.target if direction == .Out else edge.source
		if next < 0 || visited[next] {
			continue
		}
		visited[next] = true
		append(reached, Reached{node = next, distance = distance + 1})
	}
}
