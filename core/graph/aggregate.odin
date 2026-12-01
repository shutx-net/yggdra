package graph

import "../snapshot"
import "core:slice"

// What a calls edge says about its target, read from the contract alone: the
// edge's certainty, the kind of its target, and the kind of the target's
// parent. No ID and no name is read.
Call_Class :: enum u8 {
	Concrete, // established, and the target is not a method of an interface; every imports edge too
	Interface, // established, and the target is a method of an interface: the code that runs is not identified
	Unresolved, // the edge has no target
}

// The class of the edge with index `edge` in g.snap.edges: Unresolved when it
// has no target, Interface when its target is a method whose parent is an
// interface (in the module or outside it), and Concrete otherwise, an imports
// edge included.
call_class :: proc(g: ^Graph, edge: i32) -> Call_Class {
	e := g.snap.edges[edge]
	if e.certainty == .Unresolved || e.target < 0 {
		return .Unresolved
	}
	nodes := g.snap.nodes
	target := nodes[e.target]
	if target.kind == .Method && target.parent >= 0 && nodes[target.parent].kind == .Interface {
		return .Interface
	}
	return .Concrete
}

// The boxes. A box is a directory group or a node: the thing that the viewer
// draws as one box, or hides inside another. The boxes are numbered with the
// groups first, in the order of Graph.groups, and then the nodes, in the order
// of Graph.snap.nodes, so the box of a group is the group's index and the box of
// a node is the number of groups plus the node's index. The numbering depends
// on the graph's content only, not on the order of the records. A package is a
// node, so it has a box of its own beside its group's. The renderer's list of
// boxes (from design Phase 3's viewer) follows this numbering, and so does an
// expansion, which holds one flag per box.

// How many boxes there are: the groups and the nodes.
box_count :: proc(g: ^Graph) -> int {
	return len(g.groups) + len(g.snap.nodes)
}

// The box of a group, which is its index.
box_of_group :: proc(g: ^Graph, group: i32) -> i32 {
	return group
}

// The box of a node: after the boxes of all groups.
box_of_node :: proc(g: ^Graph, node: i32) -> i32 {
	return i32(len(g.groups)) + node
}

// The group that a box is, or (-1, false) when it is a node or no box.
box_group :: proc(g: ^Graph, box: i32) -> (group: i32, ok: bool) {
	if box >= 0 && int(box) < len(g.groups) {
		return box, true
	}
	return -1, false
}

// The node that a box is, or (-1, false) when it is a group or no box.
box_node :: proc(g: ^Graph, box: i32) -> (node: i32, ok: bool) {
	if box >= 0 && int(box) >= len(g.groups) && int(box) < box_count(g) {
		return box - i32(len(g.groups)), true
	}
	return -1, false
}

// The box that holds a box: a group's parent group, a package's group, a
// declaration's package, and a method's type or interface. A root group, and a
// number that is no box, have none: -1.
container_box :: proc(g: ^Graph, box: i32) -> i32 {
	if group, is_group := box_group(g, box); is_group {
		return g.groups[group].parent
	}
	node, is_node := box_node(g, box)
	if !is_node {
		return -1
	}
	if parent := g.snap.nodes[node].parent; parent >= 0 {
		return box_of_node(g, parent)
	}
	if group := g.group_of[node]; group >= 0 {
		return box_of_group(g, group)
	}
	return -1
}

// Whether a box can show anything inside it: a group always can, and a node
// when it has children. A number that is no box cannot.
can_expand :: proc(g: ^Graph, box: i32) -> bool {
	if _, is_group := box_group(g, box); is_group {
		return true
	}
	if node, is_node := box_node(g, box); is_node {
		return len(g.children[node]) > 0
	}
	return false
}

// What is on screen under an expansion, per box: whether the box is visible, and
// the visible box that stands for it.
Shown :: struct {
	visible: []bool, // per box: it is drawn as a box of its own
	rep:     []i32, // per box: itself when visible, else the nearest visible box that holds it
}

// What an expansion shows. `expanded` has one flag per box, in the numbering
// above, and says whether the box shows its children; a box that it does not
// cover counts as collapsed. A root group is visible. Any other box is visible
// when the box that holds it is visible and expanded, and otherwise it is
// hidden and stands behind its nearest visible container, which is its
// representative; a visible box is its own. A relationship of a hidden box
// belongs to its representative, so the aggregated edges follow from `rep`
// alone.
//
// The boxes are placed in passes, so that a box comes after the one that holds
// it, with no recursion: the groups first, which are in pre-order, then the
// packages, then the types, interfaces, and functions, then the methods. The
// result does not depend on the order of the records. Free it with
// shown_destroy and the same allocator.
show :: proc(g: ^Graph, expanded: []bool, allocator := context.allocator) -> Shown {
	n := box_count(g)
	s := Shown {
		visible = make([]bool, n, allocator),
		rep     = make([]i32, n, allocator),
	}
	for group, i in g.groups {
		place(&s, expanded, i32(i), group.parent)
	}
	levels := [?]bit_set[snapshot.Node_Kind]{{.Package}, {.Type, .Interface, .Function}, {.Method}}
	for level in levels {
		for node, i in g.snap.nodes {
			if node.kind in level {
				box := box_of_node(g, i32(i))
				place(&s, expanded, box, container_box(g, box))
			}
		}
	}
	return s
}

// Decides whether `box` is visible and what stands for it, given that the box
// that holds it, `container` (-1 for a root group), has been decided.
@(private)
place :: proc(s: ^Shown, expanded: []bool, box, container: i32) {
	if container < 0 {
		s.visible[box] = true
		s.rep[box] = box
	} else if s.visible[container] && int(container) < len(expanded) && expanded[container] {
		s.visible[box] = true
		s.rep[box] = box
	} else {
		s.rep[box] = s.rep[container]
	}
}

// Frees what `show` made, with the allocator that it used.
shown_destroy :: proc(s: ^Shown, allocator := context.allocator) {
	delete(s.visible, allocator)
	delete(s.rep, allocator)
	s^ = {}
}

// The edges of one kind that lie between two visible boxes, taken as one
// relationship: every edge of `edges` has a source that `rep` maps to `source`,
// a target that it maps to `target` (-1 when the edges have none), and the call
// class `class`. It is the evidence of the aggregated line between the boxes,
// and the member edges are the evidence of the aggregate. A relationship whose
// two ends map to one box is an aggregate with source == target: it is kept, and
// the viewer decides not to draw it.
Aggregate :: struct {
	kind:   snapshot.Edge_Kind,
	class:  Call_Class,
	source: i32, // a box
	target: i32, // a box, or -1 when class is Unresolved
	edges:  []i32, // the member edges, as indices into g.snap.edges, ascending; owned
	sites:  int, // the number of sites of the member edges together
}

// One edge on its way to an aggregate: the sort key and the edge it stands for.
@(private)
Aggregate_Key :: struct {
	source, target: i32,
	class:          Call_Class,
	edge:           i32,
}

@(private)
aggregate_key_less :: proc(a, b: Aggregate_Key) -> bool {
	if a.source != b.source {
		return a.source < b.source
	}
	if a.target != b.target {
		return a.target < b.target
	}
	if a.class != b.class {
		return a.class < b.class
	}
	return a.edge < b.edge
}

// The aggregates of the edges of one kind under what `show` made visible: `rep`
// is Shown.rep, which maps each box to the visible box that stands for it. One
// aggregate holds the edges that share a source box, a target box, and a call
// class, and every edge of the kind is in exactly one. The list is sorted by
// (source, target, class), with the aggregates that have no target (-1) before
// those of the same source that have one, and an aggregate's edges are in edge
// order. Neither depends on the order of the records, since the nodes and the
// edges are sorted already, and nothing here uses a map.
//
// Free the result with aggregates_destroy and the same allocator.
aggregate :: proc(
	g: ^Graph,
	rep: []i32,
	kind: snapshot.Edge_Kind,
	allocator := context.allocator,
) -> []Aggregate {
	keys := make([dynamic]Aggregate_Key, 0, g.counts.edges[kind], allocator)
	defer delete(keys)
	for edge, e in g.snap.edges {
		if edge.kind != kind {
			continue
		}
		target := i32(-1)
		if edge.target >= 0 {
			target = rep[box_of_node(g, edge.target)]
		}
		append(
			&keys,
			Aggregate_Key {
				source = rep[box_of_node(g, edge.source)],
				target = target,
				class = call_class(g, i32(e)),
				edge = i32(e),
			},
		)
	}
	if len(keys) == 0 {
		return nil
	}
	slice.sort_by(keys[:], aggregate_key_less)

	// The keys of one aggregate are next to each other now.
	runs := 0
	for key, k in keys {
		if k == 0 || !same_aggregate(keys[k - 1], key) {
			runs += 1
		}
	}
	aggregates := make([]Aggregate, runs, allocator)
	next := 0
	for start := 0; start < len(keys); next += 1 {
		end := start + 1
		for end < len(keys) && same_aggregate(keys[start], keys[end]) {
			end += 1
		}
		members := make([]i32, end - start, allocator)
		sites := 0
		for k in start ..< end {
			members[k - start] = keys[k].edge
			sites += len(g.snap.edges[keys[k].edge].sites)
		}
		aggregates[next] = Aggregate {
			kind   = kind,
			class  = keys[start].class,
			source = keys[start].source,
			target = keys[start].target,
			edges  = members,
			sites  = sites,
		}
		start = end
	}
	return aggregates
}

@(private)
same_aggregate :: proc(a, b: Aggregate_Key) -> bool {
	return a.source == b.source && a.target == b.target && a.class == b.class
}

// Frees what `aggregate` made, with the allocator that it used.
aggregates_destroy :: proc(aggregates: []Aggregate, allocator := context.allocator) {
	for a in aggregates {
		delete(a.edges, allocator)
	}
	delete(aggregates, allocator)
}

// The boxes that can be reached from the boxes `starts` in at most `hops`
// aggregates, all going one way, each with the number of aggregates of its
// shortest way, sorted by (distance, box). It walks aggregates as `neighborhood`
// walks edges, and the box of a `Reached` is a box, not a node. `box_count` is
// the number of boxes of the graph the aggregates are of.
//
// The starts are not in the result, even when a walk leads back to one; a start
// that is no box is ignored, and no start, no hops, and no aggregate reach
// nothing. An unresolved aggregate has no target, so it leads nowhere. An
// aggregate whose two ends are one box changes nothing. An aggregate that names
// a box outside the count is ignored. The walk is breadth first over adjacency
// lists that it builds from the aggregates, and the result does not depend on
// their order.
aggregate_neighborhood :: proc(
	aggregates: []Aggregate,
	box_count: int,
	starts: []i32,
	direction: Direction,
	hops: int,
	allocator := context.allocator,
) -> []Reached {
	if box_count <= 0 || hops <= 0 || len(starts) == 0 || len(aggregates) == 0 {
		return nil
	}

	// The adjacency lists as one array of the boxes that each box leads to, and
	// the position where the list of each box starts.
	first := make([]int, box_count + 1, allocator)
	defer delete(first, allocator)
	for a in aggregates {
		from, to := walk_ends(a, direction)
		if walkable(from, to, box_count) {
			first[from + 1] += 1
		}
	}
	for box in 0 ..< box_count {
		first[box + 1] += first[box]
	}
	leads_to := make([]i32, first[box_count], allocator)
	defer delete(leads_to, allocator)
	filled := make([]int, box_count, allocator)
	defer delete(filled, allocator)
	for a in aggregates {
		from, to := walk_ends(a, direction)
		if walkable(from, to, box_count) {
			leads_to[first[from] + filled[from]] = to
			filled[from] += 1
		}
	}

	// A breadth-first walk. The queue holds the starts and then what they
	// reach, in order of distance, so the walk ends at the first box that is
	// `hops` away. Only what is reached goes to the result.
	distance := make([]i32, box_count, allocator)
	defer delete(distance, allocator)
	for box in 0 ..< box_count {
		distance[box] = -1
	}
	queue := make([dynamic]i32, 0, 16, allocator)
	defer delete(queue)
	for start in starts {
		if start >= 0 && int(start) < box_count && distance[start] < 0 {
			distance[start] = 0
			append(&queue, start)
		}
	}
	reached := make([dynamic]Reached, 0, 16, allocator)
	for head := 0; head < len(queue); head += 1 {
		box := queue[head]
		if int(distance[box]) >= hops {
			break
		}
		for next in leads_to[first[box]:first[box + 1]] {
			if distance[next] < 0 {
				distance[next] = distance[box] + 1
				append(&queue, next)
				append(&reached, Reached{node = next, distance = distance[next]})
			}
		}
	}
	if len(reached) == 0 {
		delete(reached)
		return nil
	}
	slice.sort_by(reached[:], proc(a, b: Reached) -> bool {
		if a.distance != b.distance {
			return a.distance < b.distance
		}
		return a.node < b.node
	})
	return reached[:]
}

// The box that an aggregate leaves and the box that it enters, going one way.
@(private)
walk_ends :: proc(a: Aggregate, direction: Direction) -> (from, to: i32) {
	if direction == .Out {
		return a.source, a.target
	}
	return a.target, a.source
}

// Whether a walk can use an aggregate: both ends are boxes of the graph, and
// they differ. An unresolved aggregate has no target, which is -1.
@(private)
walkable :: proc(from, to: i32, box_count: int) -> bool {
	return from >= 0 && to >= 0 && int(from) < box_count && int(to) < box_count && from != to
}
