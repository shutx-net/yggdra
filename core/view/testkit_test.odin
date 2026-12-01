package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Helpers that the test files of this package share. Odin compiles a package's _test.odin files
// into the package itself, so these are visible to every test file and to nothing else: the
// files are not part of a build of the program.

// The repository's snapshot fixtures. #directory is the absolute directory of
// this file, so the tests find them from any working directory.
FIXTURES :: #directory + "../../fixtures/snapshots/"

// The fixtures that the oracle tests run on: all have module and external
// packages, imports edges, and declarations. all-features and calls also have
// calls edges, calls with every class of them.
FIXTURE_FILES :: [?]string{"golden/basic.jsonl", "valid/all-features.jsonl", "golden/calls.jsonl"}

// Reads and validates a fixture and builds its graph. The graph owns the
// snapshot, so graph.destroy(&g) frees both.
load_fixture :: proc(
	t: ^testing.T,
	rel: string,
	loc := #caller_location,
) -> (
	g: graph.Graph,
	ok: bool,
) {
	path := strings.concatenate({FIXTURES, rel})
	defer delete(path)
	s, err, file_err, read_ok := snapshot.load_file(path)
	if !read_ok {
		testing.expectf(
			t,
			false,
			"%s: line %d: %s: %s (file error %v)",
			rel,
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			file_err,
			loc = loc,
		)
		return
	}
	return graph.build(s), true
}

// A stream written out in the test: the header, the lines given, and the
// complete record with the counts that the caller states.
read_stream :: proc(
	t: ^testing.T,
	lines: string,
	nodes, edges: int,
	loc := #caller_location,
) -> (
	g: graph.Graph,
	ok: bool,
) {
	text := fmt.aprintf(
		"%s\n%s" + `{{"type":"complete","nodes":%d,"edges":%d,"diagnostics":0}}` + "\n",
		`{"type":"header","schema_version":0,"analyzer":{"name":"test","version":"0"},"context":{"module":"m"}}`,
		lines,
		nodes,
		edges,
	)
	defer delete(text)
	s, err, read_ok := snapshot.read(transmute([]byte)text)
	if !read_ok {
		testing.expectf(
			t,
			false,
			"the stream was rejected at line %d: %s: %s",
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			loc = loc,
		)
		return
	}
	return graph.build(s), true
}

node_of :: proc(t: ^testing.T, g: ^graph.Graph, id: string, loc := #caller_location) -> i32 {
	node, found := graph.find_node(g, id)
	testing.expectf(t, found, "the graph has no node %q", id, loc = loc)
	return node
}

group_of_path :: proc(
	t: ^testing.T,
	g: ^graph.Graph,
	path: string,
	loc := #caller_location,
) -> i32 {
	for group, i in g.groups {
		if group.path == path {
			return i32(i)
		}
	}
	testing.expectf(t, false, "the graph has no group %q", path, loc = loc)
	return -1
}

// The box of the node with this ID, and of the group with this path.
box_of_id :: proc(t: ^testing.T, g: ^graph.Graph, id: string, loc := #caller_location) -> i32 {
	return graph.box_of_node(g, node_of(t, g, id, loc))
}

box_of_path :: proc(t: ^testing.T, g: ^graph.Graph, path: string, loc := #caller_location) -> i32 {
	return graph.box_of_group(g, group_of_path(t, g, path, loc))
}

// What the box is called in a message: a group's path or a node's ID.
box_name :: proc(g: ^graph.Graph, box: i32) -> string {
	if group, ok := graph.box_group(g, box); ok {
		return fmt.tprintf("group %q", g.groups[group].path)
	}
	if node, ok := graph.box_node(g, box); ok {
		return g.snap.nodes[node].id
	}
	return fmt.tprintf("box %d", box)
}

// The lines of a list that a test expects, compared as they are.
expect_lines :: proc(t: ^testing.T, got, want: []string, what: string, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%s:\ngot  %q\nwant %q", what, got, want, loc = loc)
}

// The aggregates of a state, one line each, in the order of the state: `<source> -> <target>
// <class> x<edges> <flags>`, the flags being `d` (drawn), `h` (highlighted), and `o` (out), or a
// dot where one is not set. The target of an aggregate that has none is `(none)`.
aggregate_lines :: proc(s: ^State) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	for a, i in s.aggregates {
		target := "(none)" if a.target < 0 else box_name(s.g, a.target)
		append(
			&lines,
			fmt.tprintf(
				"%s -> %s %v x%d %s%s%s",
				box_name(s.g, a.source),
				target,
				a.class,
				len(a.edges),
				"d" if s.aggregate_drawn[i] else ".",
				"h" if s.aggregate_highlighted[i] else ".",
				"o" if s.aggregate_out[i] else ".",
			),
		)
	}
	return lines[:]
}

// The roles of a state that are not None, as `<box>=<role>`: the groups first, in order, then the
// nodes, in order.
role_lines :: proc(s: ^State) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	for role, i in s.group_role {
		if role != .None {
			append(
				&lines,
				fmt.tprintf("%s=%v", box_name(s.g, graph.box_of_group(s.g, i32(i))), role),
			)
		}
	}
	for role, i in s.node_role {
		if role != .None {
			append(
				&lines,
				fmt.tprintf("%s=%v", box_name(s.g, graph.box_of_node(s.g, i32(i))), role),
			)
		}
	}
	return lines[:]
}

// The flags of the aggregates as flags of edges: the oracle of Phase 2 speaks of
// the edges of the snapshot, and under the default expansion of the kind
// imports every aggregate holds exactly one edge, so each flag is the flag of
// that edge. An edge that no aggregate holds (a calls edge while the kind is
// imports) has no flag, which is false. The slices live in the temporary
// allocator.
@(private = "file")
edge_flags_of :: proc(t: ^testing.T, s: ^State, flags: []bool, loc := #caller_location) -> []bool {
	per_edge := make([]bool, len(s.g.snap.edges), context.temp_allocator)
	for a, i in s.aggregates {
		if !testing.expectf(
			t,
			len(a.edges) == 1,
			"the aggregate %d holds %d edges, want 1 (the default expansion of the kind imports)",
			i,
			len(a.edges),
			loc = loc,
		) {
			continue
		}
		per_edge[a.edges[0]] = flags[i]
	}
	return per_edge
}

edge_drawn :: proc(t: ^testing.T, s: ^State, loc := #caller_location) -> []bool {
	return edge_flags_of(t, s, s.aggregate_drawn, loc)
}

edge_highlighted :: proc(t: ^testing.T, s: ^State, loc := #caller_location) -> []bool {
	return edge_flags_of(t, s, s.aggregate_highlighted, loc)
}

edge_out :: proc(t: ^testing.T, s: ^State, loc := #caller_location) -> []bool {
	return edge_flags_of(t, s, s.aggregate_out, loc)
}
