package graph

import "../snapshot"
import "core:fmt"
import "core:strings"
import "core:testing"

// Test support: hand-written streams. Odin compiles a package's _test.odin
// files into the package itself, so everything here is @(private).

// A header that the hand-written streams start with.
@(private)
HEADER :: `{"type":"header","schema_version":0,"analyzer":{"name":"test","version":"0"},"context":{"module":"example.com/app"}}`

// A hand-written stream. The records of each section are kept in the order of
// the calls, which the reader does not care about: it sorts them. The sections
// are joined in the right order at the end, so a test may add them in any
// order.
@(private)
Stream :: struct {
	nodes, edges, diagnostics:                strings.Builder,
	node_count, edge_count, diagnostic_count: int,
}

@(private)
stream_destroy :: proc(s: ^Stream) {
	strings.builder_destroy(&s.nodes)
	strings.builder_destroy(&s.edges)
	strings.builder_destroy(&s.diagnostics)
}

// A node with a name, a kind, and `extra`: raw JSON members that follow the
// kind, each starting with a comma.
@(private)
add_node :: proc(s: ^Stream, id, name, kind: string, extra := "") {
	fmt.sbprintf(
		&s.nodes,
		`{{"type":"node","id":%q,"kind":%q,"name":%q%s}}`,
		id,
		kind,
		name,
		extra,
	)
	strings.write_byte(&s.nodes, '\n')
	s.node_count += 1
}

// A package of the module; its name is its ID.
@(private)
add_package :: proc(s: ^Stream, id, dir: string) {
	add_node(s, id, id, "package", fmt.tprintf(`,"dir":%q`, dir))
}

@(private)
add_external :: proc(s: ^Stream, id: string) {
	add_node(s, id, id, "package", `,"external":true`)
}

// A declaration or a method, contained in `parent`, of a module package.
@(private)
add_decl :: proc(s: ^Stream, id, name, kind, parent: string) {
	add_node(
		s,
		id,
		name,
		kind,
		fmt.tprintf(`,"parent":%q,"loc":{{"file":"f.go","line":1,"col":1}}`, parent),
	)
}

@(private)
add_edge :: proc(s: ^Stream, kind, source, target: string) {
	fmt.sbprintf(
		&s.edges,
		`{{"type":"edge","kind":%q,"source":%q,"target":%q,"certainty":"established","sites":[{{"file":"f.go","line":1,"col":1}}]}}`,
		kind,
		source,
		target,
	)
	strings.write_byte(&s.edges, '\n')
	s.edge_count += 1
}

@(private)
add_imports :: proc(s: ^Stream, source, target: string) {
	add_edge(s, "imports", source, target)
}

@(private)
add_calls :: proc(s: ^Stream, source, target: string) {
	add_edge(s, "calls", source, target)
}

// A calls edge that has no target.
@(private)
add_unresolved_call :: proc(s: ^Stream, source: string) {
	fmt.sbprintf(
		&s.edges,
		`{{"type":"edge","kind":"calls","source":%q,"certainty":"unresolved","sites":[{{"file":"f.go","line":1,"col":1}}]}}`,
		source,
	)
	strings.write_byte(&s.edges, '\n')
	s.edge_count += 1
}

// The whole stream: the header, the records of each section, and the complete
// record with the counts. The bytes are allocated with `allocator`.
@(private)
stream_bytes :: proc(s: ^Stream, allocator := context.allocator) -> []byte {
	text := fmt.aprintf(
		"%s\n%s%s%s" + `{{"type":"complete","nodes":%d,"edges":%d,"diagnostics":%d}}` + "\n",
		HEADER,
		strings.to_string(s.nodes),
		strings.to_string(s.edges),
		strings.to_string(s.diagnostics),
		s.node_count,
		s.edge_count,
		s.diagnostic_count,
		allocator = allocator,
	)
	return transmute([]byte)text
}

// Reads the stream, which must be valid. The stream is destroyed.
@(private)
stream_snapshot :: proc(
	t: ^testing.T,
	s: ^Stream,
	loc := #caller_location,
) -> (
	snap: snapshot.Snapshot,
	ok: bool,
) {
	defer stream_destroy(s)
	data := stream_bytes(s)
	defer delete(data)
	err: snapshot.Error
	snap, err, ok = snapshot.read(data)
	if !ok {
		testing.expectf(
			t,
			false,
			"the stream was rejected at line %d: %s: %s",
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			loc = loc,
		)
	}
	return
}

// Reads the stream, which must be valid, and builds its graph. The stream is
// destroyed.
@(private)
stream_graph :: proc(t: ^testing.T, s: ^Stream, loc := #caller_location) -> (g: Graph, ok: bool) {
	snap: snapshot.Snapshot
	snap, ok = stream_snapshot(t, s, loc)
	if !ok {
		return
	}
	return build(snap), true
}
