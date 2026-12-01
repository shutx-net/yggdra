package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:strings"
import "core:testing"

// Helpers that the test files of this package share. Odin compiles a package's _test.odin files
// into the package itself, so these are visible to every test file and to nothing else: the
// files are not part of a build of the program.

// The repository's snapshot fixtures. #directory is the absolute directory of
// this file, so the tests find them from any working directory.
FIXTURES :: #directory + "../../fixtures/snapshots/"

// The fixtures that the oracle tests run on: both have module and external
// packages, imports edges, and declarations. all-features also has calls edges.
FIXTURE_FILES :: [?]string{"golden/basic.jsonl", "valid/all-features.jsonl"}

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
