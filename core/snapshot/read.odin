package snapshot

import "core:bytes"
import "core:io"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// A record type, in the order in which the records appear in a stream.
@(private = "file")
Record :: enum u8 {
	Header,
	Node,
	Edge,
	Diagnostic,
	Complete,
}

// What is wrong with a record, before the line number is known. A problem that
// is only found after the line it belongs to, such as a duplicate node, carries
// that line; 0 means the line that is being read.
@(private = "file")
Problem :: struct {
	rule:    Rule,
	message: string,
	line:    int,
}

// A node as it was read: its parent is still an ID, and its line is kept to
// report a problem that is only found after the last node.
@(private = "file")
Raw_Node :: struct {
	node:      Node,
	parent_id: string,
	line:      int,
}

@(private = "file")
Reader :: struct {
	limits:      Limits,
	snap:        ^Snapshot,
	keep:        mem.Allocator, // the snapshot's arena: everything the snapshot owns
	temp:        mem.Allocator, // the caller's allocator, for what dies with the read
	line_arena:  mem.Dynamic_Arena, // the JSON of the line being read; reset for every line
	parser:      Parser,
	raw_nodes:   [dynamic]Raw_Node,
	edges:       [dynamic]Edge,
	edge_lines:  [dynamic]int, // the line of each edge
	edge_order:  []i32, // the indices of the edges in their final order
	diagnostics: [dynamic]Diagnostic,
	problem:     Problem, // what the last failed check found
	rank:        Record, // the section of the last record
	complete:    bool, // the complete record has been read
	nodes_done:  bool, // the nodes are sorted and their parents resolved
	edges_done:  bool, // the edges are checked for repeats
}

// Reads and validates a record stream. Everything the snapshot keeps is
// copied, so `data` can be freed once this returns. On failure the snapshot
// is empty and `err` holds the first violation.
read :: proc(
	data: []byte,
	limits := DEFAULT_LIMITS,
	allocator := context.allocator,
) -> (
	s: Snapshot,
	err: Error,
	ok: bool,
) {
	mem.dynamic_arena_init(&s.arena, allocator, allocator)
	r := Reader {
		limits = limits,
		snap   = &s,
		keep   = mem.dynamic_arena_allocator(&s.arena),
		temp   = allocator,
	}
	r.raw_nodes.allocator = allocator
	r.edges.allocator = allocator
	r.edge_lines.allocator = allocator
	r.diagnostics.allocator = allocator
	mem.dynamic_arena_init(&r.line_arena, allocator, allocator)
	parser_init(&r.parser, allocator)
	defer {
		parser_destroy(&r.parser)
		mem.dynamic_arena_destroy(&r.line_arena)
		delete(r.raw_nodes)
		delete(r.edges)
		delete(r.edge_lines)
		delete(r.edge_order, allocator)
		delete(r.diagnostics)
	}

	err, ok = read_stream(&r, data)
	if !ok {
		destroy(&s)
		return {}, err, false
	}
	return s, {}, true
}

// Reads the file at `path` and validates it like read. At most
// limits.stream_size + 1 bytes are read: one byte over the limit shows that it
// is crossed, so a file over the limit is rejected on the line where the limit
// is crossed, exactly as read reports it, and a source that never ends is not
// read to its end. A file that cannot be opened or read gives `file_err` and an
// empty `err`.
load_file :: proc(
	path: string,
	limits := DEFAULT_LIMITS,
	allocator := context.allocator,
) -> (
	s: Snapshot,
	err: Error,
	file_err: os.Error,
	ok: bool,
) {
	file, open_err := os.open(path)
	if open_err != nil {
		return {}, {}, open_err, false
	}
	defer os.close(file)

	most := max(limits.stream_size, 0) + 1 if limits.stream_size < max(int) else max(int)
	// Start with the size of a regular file, and a block for anything else.
	size, _ := os.file_size(file)
	capacity := min(max(int(size) + 1, 64 * 1024), most)
	buf := make([]byte, capacity, allocator)
	defer delete(buf, allocator)
	used := 0
	for used < most {
		if used == len(buf) {
			grown := make([]byte, min(len(buf) * 2, most), allocator)
			copy(grown, buf[:used])
			delete(buf, allocator)
			buf = grown
		}
		n, read_err := os.read(file, buf[used:])
		used += n
		if read_err == io.Error.EOF || (read_err == nil && n == 0) {
			break
		}
		if read_err != nil {
			return {}, {}, read_err, false
		}
	}
	s, err, ok = read(buf[:used], limits, allocator)
	return
}

@(private = "file")
read_stream :: proc(r: ^Reader, data: []byte) -> (err: Error, ok: bool) {
	arena := mem.dynamic_arena_allocator(&r.line_arena)
	pos, line_no := 0, 0
	for pos < len(data) {
		line_no += 1
		rest := data[pos:]
		lf := bytes.index_byte(rest, '\n')
		line_len := len(rest) if lf < 0 else lf
		pos += line_len + 1 if lf >= 0 else line_len
		line := string(rest[:line_len])

		// Everything that bounds the work comes before the line is looked at.
		// The stream size counts the bytes through the end of this line, its
		// line feed included.
		if pos > r.limits.stream_size {
			return Error{line_no, .Limit_Exceeded, "stream size"}, false
		}
		if line_no > r.limits.records {
			return Error{line_no, .Limit_Exceeded, "record count"}, false
		}
		if line_len > r.limits.line_length {
			return Error{line_no, .Limit_Exceeded, "line length"}, false
		}
		if lf < 0 {
			return Error{line_no, .Truncated, "the last line has no line feed"}, false
		}
		if line_len == 0 {
			return Error{line_no, .Empty_Line, "an empty line"}, false
		}
		if !utf8.valid_string(line) {
			return Error{line_no, .Invalid_Utf8, "the line is not valid UTF-8"}, false
		}
		if exceeds_nesting(rest[:line_len], r.limits.nesting_depth) {
			return Error{line_no, .Limit_Exceeded, "nesting depth"}, false
		}

		mem.dynamic_arena_reset(&r.line_arena)
		value, rule, parsed := parse(&r.parser, line, arena, r.limits.nesting_depth)
		if !parsed {
			message := "the line is not valid JSON"
			if rule == .Duplicate_Key {
				message = "an object has the same key twice"
			} else if rule == .Limit_Exceeded {
				message = "nesting depth"
			}
			return Error{line_no, rule, message}, false
		}
		object, is_object := value.(Json_Object)
		if !is_object {
			return Error{line_no, .Invalid_Json, "the line is not a JSON object"}, false
		}
		if !decode_line(r, object, line_no) {
			problem_line := r.problem.line if r.problem.line != 0 else line_no
			return Error{problem_line, r.problem.rule, r.problem.message}, false
		}
	}
	if !r.complete {
		return Error{line_no + 1, .Truncated, "the stream ends before complete"}, false
	}
	return finish(r)
}

// Counts the nesting of arrays and objects outside strings, and reports
// whether it goes deeper than `limit`. The record's own object is depth 1.
// This runs before the line is parsed, so a deep line never reaches the parser.
@(private = "file")
exceeds_nesting :: proc(line: []byte, limit: int) -> bool {
	depth := 0
	in_string, escaped := false, false
	for c in line {
		if in_string {
			switch {
			case escaped:
				escaped = false
			case c == '\\':
				escaped = true
			case c == '"':
				in_string = false
			}
			continue
		}
		switch c {
		case '"':
			in_string = true
		case '{', '[':
			depth += 1
			if depth > limit {
				return true
			}
		case '}', ']':
			if depth > 0 {
				depth -= 1
			}
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Field access. Each of these fails with the problem that the contract names.

@(private = "file")
fail :: proc(r: ^Reader, rule: Rule, message: string) -> bool {
	r.problem = Problem{rule, message, 0}
	return false
}

// fail for a problem of an earlier line.
@(private = "file")
fail_at :: proc(r: ^Reader, line: int, rule: Rule, message: string) -> bool {
	r.problem = Problem{rule, message, line}
	return false
}

@(private = "file")
lookup :: proc(obj: Json_Object, key: string) -> (v: Value, found: bool) {
	for member in obj {
		if member.key.text == key {
			return member.value, true
		}
	}
	return nil, false
}

// Fails with unknown-key when the object has a key that is not in `allowed`.
@(private = "file")
check_keys :: proc(r: ^Reader, obj: Json_Object, allowed: []string, message: string) -> bool {
	for member in obj {
		if !slice.contains(allowed, member.key.text) {
			return fail(r, .Unknown_Key, message)
		}
	}
	return true
}

// A string that must be present: missing-key or wrong-type otherwise. It must
// be valid after unescaping, and not empty when `non_empty` says so
// (invalid-string).
@(private = "file")
required_string :: proc(
	r: ^Reader,
	obj: Json_Object,
	key: string,
	message: string,
	non_empty := false,
) -> (
	s: Json_String,
	ok: bool,
) {
	v, found := lookup(obj, key)
	if !found {
		return {}, fail(r, .Missing_Key, message)
	}
	s, ok = v.(Json_String)
	if !ok {
		return {}, fail(r, .Wrong_Type, message)
	}
	if !s.valid || (non_empty && s.text == "") {
		return {}, fail(r, .Invalid_String, message)
	}
	return s, true
}

// A string that may be absent.
@(private = "file")
optional_string :: proc(
	r: ^Reader,
	obj: Json_Object,
	key: string,
	message: string,
) -> (
	s: Json_String,
	present: bool,
	ok: bool,
) {
	v, found := lookup(obj, key)
	if !found {
		return {}, false, true
	}
	s, ok = v.(Json_String)
	if !ok {
		return {}, true, fail(r, .Wrong_Type, message)
	}
	if !s.valid {
		return {}, true, fail(r, .Invalid_String, message)
	}
	return s, true, true
}

@(private = "file")
required_object :: proc(
	r: ^Reader,
	obj: Json_Object,
	key: string,
	message: string,
) -> (
	o: Json_Object,
	ok: bool,
) {
	v, found := lookup(obj, key)
	if !found {
		return nil, fail(r, .Missing_Key, message)
	}
	o, ok = v.(Json_Object)
	if !ok {
		return nil, fail(r, .Wrong_Type, message)
	}
	return o, true
}

// An integer that must be present, at least `min` and at most 2147483647:
// invalid-integer for anything else, a fraction or an exponent included.
@(private = "file")
required_integer :: proc(
	r: ^Reader,
	obj: Json_Object,
	key: string,
	message: string,
	min: i32 = 0,
) -> (
	n: Number,
	ok: bool,
) {
	v, found := lookup(obj, key)
	if !found {
		return {}, fail(r, .Missing_Key, message)
	}
	n, ok = v.(Number)
	if !ok {
		return {}, fail(r, .Wrong_Type, message)
	}
	if n.kind != .Integer || n.value < min {
		return {}, fail(r, .Invalid_Integer, message)
	}
	return n, true
}

@(private = "file")
optional_integer :: proc(
	r: ^Reader,
	obj: Json_Object,
	key: string,
	message: string,
	min: i32 = 0,
) -> (
	n: Number,
	present: bool,
	ok: bool,
) {
	v, found := lookup(obj, key)
	if !found {
		return {}, false, true
	}
	n, ok = v.(Number)
	if !ok {
		return {}, true, fail(r, .Wrong_Type, message)
	}
	if n.kind != .Integer || n.value < min {
		return {}, true, fail(r, .Invalid_Integer, message)
	}
	return n, true, true
}

// A path of docs/contract.md: segments separated by "/", none empty, "." or
// "..", and no leading "/". With `root_ok` the path may be "." alone.
@(private = "file")
valid_path :: proc(path: string, root_ok: bool) -> bool {
	if root_ok && path == "." {
		return true
	}
	if path == "" {
		return false
	}
	start := 0
	for i in 0 ..= len(path) {
		if i == len(path) || path[i] == '/' {
			segment := path[start:i]
			if segment == "" || segment == "." || segment == ".." {
				return false
			}
			start = i + 1
		}
	}
	return true
}

@(private = "file")
keep_string :: proc(r: ^Reader, s: string) -> string {
	copied, _ := strings.clone(s, r.keep)
	return copied
}

// ---------------------------------------------------------------------------
// Records.

@(private = "file")
HEADER_KEYS := [?]string{"type", "schema_version", "analyzer", "context"}
@(private = "file")
ANALYZER_KEYS := [?]string{"name", "version"}
@(private = "file")
NODE_KEYS := [?]string{"type", "id", "kind", "name", "parent", "external", "dir", "loc"}
@(private = "file")
EDGE_KEYS := [?]string{"type", "kind", "source", "target", "certainty", "sites"}
@(private = "file")
DIAGNOSTIC_KEYS := [?]string{"type", "severity", "message", "loc"}
@(private = "file")
COMPLETE_KEYS := [?]string{"type", "nodes", "edges", "diagnostics"}
@(private = "file")
LOCATION_KEYS := [?]string{"file", "line", "col"}

@(private = "file")
record_of :: proc(obj: Json_Object) -> (record: Record, known: bool) {
	v, _ := lookup(obj, "type")
	type_name, is_string := v.(Json_String)
	if !is_string {
		return {}, false
	}
	switch type_name.text {
	case "header":
		return .Header, true
	case "node":
		return .Node, true
	case "edge":
		return .Edge, true
	case "diagnostic":
		return .Diagnostic, true
	case "complete":
		return .Complete, true
	}
	return {}, false
}

// Checks the record's place in the stream and decodes it.
@(private = "file")
decode_line :: proc(r: ^Reader, obj: Json_Object, line_no: int) -> bool {
	record, known := record_of(obj)
	if line_no == 1 {
		if !known || record != .Header {
			return fail(r, .Missing_Header, "the first line is not a header")
		}
	} else {
		if !known {
			return fail(r, .Unknown_Record_Type, "the type is missing or not a record type")
		}
		switch {
		case r.complete:
			return fail(r, .Record_Order, "a line after complete")
		case record == .Header:
			return fail(r, .Record_Order, "a second header")
		case record < r.rank:
			return fail(r, .Record_Order, "a record out of order")
		}
	}
	r.rank = record
	// Edges refer to nodes, so the nodes are sorted and resolved before the
	// first record that is not a node.
	if record >= .Edge && !r.nodes_done {
		finalize_nodes(r) or_return
	}
	// The edges are complete when the first record behind them arrives.
	if record > .Edge && !r.edges_done {
		r.edges_done = true
		if line := sort_edges(r); line != 0 {
			return fail_at(r, line, .Duplicate_Edge, "edge: kind, source, and target")
		}
	}
	switch record {
	case .Header:
		return decode_header(r, obj)
	case .Node:
		return decode_node(r, obj, line_no)
	case .Edge:
		return decode_edge(r, obj, line_no)
	case .Diagnostic:
		return decode_diagnostic(r, obj)
	case .Complete:
		return decode_complete(r, obj)
	}
	return true
}

@(private = "file")
decode_header :: proc(r: ^Reader, obj: Json_Object) -> bool {
	// The version comes first, so that an unknown version is reported as
	// such and not as a missing or unknown key.
	version := required_integer(r, obj, "schema_version", "header: schema_version") or_return
	if version.value != SCHEMA_VERSION {
		return fail(r, .Unsupported_Version, "header: schema_version")
	}
	check_keys(r, obj, HEADER_KEYS[:], "header: unknown key") or_return

	analyzer := required_object(r, obj, "analyzer", "header: analyzer") or_return
	check_keys(r, analyzer, ANALYZER_KEYS[:], "header: analyzer: unknown key") or_return
	name := required_string(
		r,
		analyzer,
		"name",
		"header: analyzer.name",
		non_empty = true,
	) or_return
	analyzer_version := required_string(
		r,
		analyzer,
		"version",
		"header: analyzer.version",
		non_empty = true,
	) or_return
	r.snap.header.analyzer_name = keep_string(r, name.text)
	r.snap.header.analyzer_version = keep_string(r, analyzer_version.text)

	context_object := required_object(r, obj, "context", "header: context") or_return
	entries := make([]Context_Entry, len(context_object), r.keep)
	for member, i in context_object {
		if !member.key.valid {
			return fail(r, .Invalid_String, "header: context key")
		}
		entries[i].key = keep_string(r, member.key.text)
		#partial switch value in member.value {
		case Json_String:
			if !value.valid {
				return fail(r, .Invalid_String, "header: context value")
			}
			entries[i].value = keep_string(r, value.text)
		case bool:
			entries[i].value = value
		case Json_Array:
			list := make([]string, len(value), r.keep)
			for item, k in value {
				text, is_string := item.(Json_String)
				if !is_string {
					return fail(r, .Wrong_Type, "header: context value")
				}
				if !text.valid {
					return fail(r, .Invalid_String, "header: context value")
				}
				list[k] = keep_string(r, text.text)
			}
			entries[i].value = list
		case:
			return fail(r, .Wrong_Type, "header: context value")
		}
	}
	slice.sort_by(entries, proc(a, b: Context_Entry) -> bool {return a.key < b.key})
	r.snap.header.context_entries = entries
	return true
}

@(private = "file")
node_kind_of :: proc(text: string) -> (kind: Node_Kind, ok: bool) {
	switch text {
	case "package":
		return .Package, true
	case "type":
		return .Type, true
	case "interface":
		return .Interface, true
	case "function":
		return .Function, true
	case "method":
		return .Method, true
	}
	return {}, false
}

// Where a location is, which decides its messages and which keys it needs.
@(private = "file")
Location_Role :: enum u8 {
	Node,
	Site,
	Diagnostic,
}

@(private = "file")
Location_Messages :: struct {
	object:      string,
	unknown_key: string,
	file:        string,
	line:        string,
	col:         string,
}

@(private = "file")
LOCATION_MESSAGES := [Location_Role]Location_Messages {
	.Node       = {
		"node: loc",
		"node: loc: unknown key",
		"node: loc.file",
		"node: loc.line",
		"node: loc.col",
	},
	.Site       = {
		"edge: sites",
		"edge: sites: unknown key",
		"edge: sites.file",
		"edge: sites.line",
		"edge: sites.col",
	},
	.Diagnostic = {
		"diagnostic: loc",
		"diagnostic: loc: unknown key",
		"diagnostic: loc.file",
		"diagnostic: loc.line",
		"diagnostic: loc.col",
	},
}

// Decodes a location. In a diagnostic the line and the column may be absent,
// and the column may appear only with the line; everywhere else all three are
// required.
@(private = "file")
decode_location :: proc(
	r: ^Reader,
	obj: Json_Object,
	role: Location_Role,
) -> (
	loc: Location,
	ok: bool,
) {
	messages := LOCATION_MESSAGES[role]
	check_keys(r, obj, LOCATION_KEYS[:], messages.unknown_key) or_return
	file := required_string(r, obj, "file", messages.file) or_return
	if !valid_path(file.text, false) {
		return {}, fail(r, .Invalid_Path, messages.file)
	}
	loc.file = keep_string(r, file.text)
	if role == .Diagnostic {
		line, has_line := optional_integer(r, obj, "line", messages.line, 1) or_return
		col, has_col := optional_integer(r, obj, "col", messages.col, 1) or_return
		if has_col && !has_line {
			return {}, fail(r, .Missing_Key, messages.line)
		}
		loc.line, loc.col = line.value, col.value
	} else {
		line := required_integer(r, obj, "line", messages.line, 1) or_return
		col := required_integer(r, obj, "col", messages.col, 1) or_return
		loc.line, loc.col = line.value, col.value
	}
	return loc, true
}

@(private = "file")
decode_node :: proc(r: ^Reader, obj: Json_Object, line: int) -> bool {
	check_keys(r, obj, NODE_KEYS[:], "node: unknown key") or_return
	raw := Raw_Node {
		line = line,
	}
	raw.node.parent = -1
	id := required_string(r, obj, "id", "node: id", non_empty = true) or_return
	kind_text := required_string(r, obj, "kind", "node: kind") or_return
	name := required_string(r, obj, "name", "node: name", non_empty = true) or_return
	raw.node.id = keep_string(r, id.text)
	raw.node.name = keep_string(r, name.text)
	kind, kind_ok := node_kind_of(kind_text.text)
	if !kind_ok {
		return fail(r, .Invalid_Value, "node: kind")
	}
	raw.node.kind = kind
	if v, found := lookup(obj, "external"); found {
		flag, is_bool := v.(bool)
		if !is_bool {
			return fail(r, .Wrong_Type, "node: external")
		}
		// The only encoding of "not external" is the absence of the key.
		if !flag {
			return fail(r, .Invalid_Value, "node: external")
		}
		raw.node.external = true
	}
	is_package := raw.node.kind == .Package

	// A package has no parent; everything else has one.
	parent, has_parent := optional_string(r, obj, "parent", "node: parent") or_return
	if is_package && has_parent {
		return fail(r, .Forbidden_Key, "node: parent")
	}
	if !is_package && !has_parent {
		return fail(r, .Missing_Key, "node: parent")
	}
	raw.parent_id = keep_string(r, parent.text)

	// Only a package that is not external has a directory.
	dir, has_dir := optional_string(r, obj, "dir", "node: dir") or_return
	wants_dir := is_package && !raw.node.external
	if wants_dir && !has_dir {
		return fail(r, .Missing_Key, "node: dir")
	}
	if !wants_dir && has_dir {
		return fail(r, .Forbidden_Key, "node: dir")
	}
	if has_dir && !valid_path(dir.text, true) {
		return fail(r, .Invalid_Path, "node: dir")
	}
	raw.node.dir = keep_string(r, dir.text)

	// Only a declaration that is not external has a location.
	loc_value, has_loc := lookup(obj, "loc")
	wants_loc := !is_package && !raw.node.external
	if wants_loc && !has_loc {
		return fail(r, .Missing_Key, "node: loc")
	}
	if !wants_loc && has_loc {
		return fail(r, .Forbidden_Key, "node: loc")
	}
	if has_loc {
		loc_object, is_object := loc_value.(Json_Object)
		if !is_object {
			return fail(r, .Wrong_Type, "node: loc")
		}
		raw.node.loc = decode_location(r, loc_object, .Node) or_return
		raw.node.has_loc = true
	}
	append(&r.raw_nodes, raw)
	return true
}

// Sorts the nodes by ID and resolves every parent to an index. A parent may
// come later in the stream, so this waits for the last node. A problem here is
// reported on the line of the node that holds it.
@(private = "file")
finalize_nodes :: proc(r: ^Reader) -> bool {
	n := len(r.raw_nodes)
	order := make([]i32, n, r.temp)
	defer delete(order, r.temp)
	for i in 0 ..< n {
		order[i] = i32(i)
	}
	slice.sort_by_with_data(order, raw_node_less, raw_data(r.raw_nodes))

	// Equal IDs are side by side with the earlier line first, so the first
	// duplicate in the stream is the smallest line that repeats an earlier ID.
	duplicate_line := 0
	for k in 1 ..< n {
		earlier, later := &r.raw_nodes[order[k - 1]], &r.raw_nodes[order[k]]
		if earlier.node.id == later.node.id &&
		   (duplicate_line == 0 || later.line < duplicate_line) {
			duplicate_line = later.line
		}
	}
	if duplicate_line != 0 {
		return fail_at(r, duplicate_line, .Duplicate_Node, "node: id")
	}

	nodes := make([]Node, n, r.keep)
	for k in 0 ..< n {
		nodes[k] = r.raw_nodes[order[k]].node
	}
	// The kind rule bounds the containment depth at 3 and rules out cycles.
	first: Problem
	for k in 0 ..< n {
		if nodes[k].kind == .Package {
			continue
		}
		raw := &r.raw_nodes[order[k]]
		parent := find_node(nodes, raw.parent_id)
		found: Problem
		switch {
		case parent < 0:
			found = Problem{.Unknown_Reference, "node: parent", raw.line}
		case !parent_kind_ok(nodes[k].kind, nodes[parent].kind):
			found = Problem{.Reference_Kind, "node: parent", raw.line}
		case nodes[k].external != nodes[parent].external:
			found = Problem{.External_Mismatch, "node: parent", raw.line}
		case:
			nodes[k].parent = i32(parent)
		}
		if found.line != 0 && (first.line == 0 || found.line < first.line) {
			first = found
		}
	}
	if first.line != 0 {
		return fail_at(r, first.line, first.rule, first.message)
	}
	r.snap.nodes = nodes
	r.nodes_done = true
	return true
}

// Whether a node of kind `child` may have a node of kind `parent` as its parent.
@(private = "file")
parent_kind_ok :: proc(child, parent: Node_Kind) -> bool {
	switch child {
	case .Package:
		return false
	case .Type, .Interface, .Function:
		return parent == .Package
	case .Method:
		return parent == .Type || parent == .Interface
	}
	return false
}

@(private = "file")
raw_node_less :: proc(a, b: i32, user_data: rawptr) -> bool {
	raw := ([^]Raw_Node)(user_data)
	if raw[a].node.id != raw[b].node.id {
		return raw[a].node.id < raw[b].node.id
	}
	return raw[a].line < raw[b].line
}

// The index of the node with this ID in `nodes`, which is sorted by ID, or -1.
@(private = "file")
find_node :: proc(nodes: []Node, id: string) -> int {
	lo, hi := 0, len(nodes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if nodes[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(nodes) && nodes[lo].id == id {
		return lo
	}
	return -1
}

@(private = "file")
decode_edge :: proc(r: ^Reader, obj: Json_Object, line: int) -> bool {
	check_keys(r, obj, EDGE_KEYS[:], "edge: unknown key") or_return
	edge: Edge
	edge.target = -1
	kind := required_string(r, obj, "kind", "edge: kind") or_return
	source := required_string(r, obj, "source", "edge: source") or_return
	certainty := required_string(r, obj, "certainty", "edge: certainty") or_return
	switch kind.text {
	case "imports":
		edge.kind = .Imports
	case "calls":
		edge.kind = .Calls
	case:
		return fail(r, .Invalid_Value, "edge: kind")
	}
	// `inferred` is reserved and rejected in v0.
	switch certainty.text {
	case "established":
		edge.certainty = .Established
	case "unresolved":
		edge.certainty = .Unresolved
	case:
		return fail(r, .Invalid_Value, "edge: certainty")
	}
	if edge.kind == .Imports && edge.certainty == .Unresolved {
		return fail(r, .Invalid_Value, "edge: certainty")
	}

	// The target of an unresolved edge is absent; every other edge has one.
	target, has_target := optional_string(r, obj, "target", "edge: target") or_return
	if edge.certainty == .Unresolved && has_target {
		return fail(r, .Forbidden_Key, "edge: target")
	}
	if edge.certainty != .Unresolved && !has_target {
		return fail(r, .Missing_Key, "edge: target")
	}

	sites_value, has_sites := lookup(obj, "sites")
	if !has_sites {
		return fail(r, .Missing_Key, "edge: sites")
	}
	list, is_array := sites_value.(Json_Array)
	if !is_array {
		return fail(r, .Wrong_Type, "edge: sites")
	}
	if len(list) == 0 {
		return fail(r, .Invalid_Value, "edge: sites")
	}
	edge.sites = make([]Location, len(list), r.keep)
	for item, i in list {
		site, is_object := item.(Json_Object)
		if !is_object {
			return fail(r, .Wrong_Type, "edge: sites")
		}
		edge.sites[i] = decode_location(r, site, .Site) or_return
	}

	// Equal sites end up side by side.
	slice.sort_by(edge.sites, location_less)
	for i in 1 ..< len(edge.sites) {
		if edge.sites[i - 1] == edge.sites[i] {
			return fail(r, .Duplicate_Site, "edge: sites")
		}
	}

	// The references: the nodes are all known by now.
	nodes := r.snap.nodes
	source_index := find_node(nodes, source.text)
	if source_index < 0 {
		return fail(r, .Unknown_Reference, "edge: source")
	}
	target_index := -1
	if has_target {
		target_index = find_node(nodes, target.text)
		if target_index < 0 {
			return fail(r, .Unknown_Reference, "edge: target")
		}
	}
	source_kind := nodes[source_index].kind
	switch edge.kind {
	case .Imports:
		// An established imports edge has a target.
		if source_kind != .Package || nodes[target_index].kind != .Package {
			return fail(r, .Reference_Kind, "edge: an imports edge joins two packages")
		}
	case .Calls:
		if source_kind != .Package && source_kind != .Function && source_kind != .Method {
			return fail(r, .Reference_Kind, "edge: source of a calls edge")
		}
		if target_index >= 0 &&
		   nodes[target_index].kind != .Function &&
		   nodes[target_index].kind != .Method {
			return fail(r, .Reference_Kind, "edge: target of a calls edge")
		}
	}
	if nodes[source_index].external {
		return fail(r, .External_Mismatch, "edge: source")
	}
	edge.source = i32(source_index)
	edge.target = i32(target_index)
	append(&r.edges, edge)
	append(&r.edge_lines, line)
	return true
}

@(private = "file")
location_less :: proc(a, b: Location) -> bool {
	if a.file != b.file {
		return a.file < b.file
	}
	if a.line != b.line {
		return a.line < b.line
	}
	return a.col < b.col
}

// What edge_less reads: the edges and the line of each.
@(private = "file")
Edge_Table :: struct {
	edges: [^]Edge,
	lines: [^]int,
}

// Orders edges by (source, kind, target, line). The kinds go by name, so
// calls comes before imports, and an absent target (-1) before any other.
@(private = "file")
edge_less :: proc(a, b: i32, user_data: rawptr) -> bool {
	table := (^Edge_Table)(user_data)
	x, y := &table.edges[a], &table.edges[b]
	if x.source != y.source {
		return x.source < y.source
	}
	if x.kind != y.kind {
		return x.kind == .Calls
	}
	if x.target != y.target {
		return x.target < y.target
	}
	return table.lines[a] < table.lines[b]
}

// Puts the edges in their final order, in r.edge_order, and returns the
// smallest line of an edge that repeats the (kind, source, target) of an
// earlier edge, or 0 when there is none.
@(private = "file")
sort_edges :: proc(r: ^Reader) -> (line: int) {
	n := len(r.edges)
	r.edge_order = make([]i32, n, r.temp)
	for i in 0 ..< n {
		r.edge_order[i] = i32(i)
	}
	table := Edge_Table{raw_data(r.edges), raw_data(r.edge_lines)}
	slice.sort_by_with_data(r.edge_order, edge_less, &table)
	for k in 1 ..< n {
		earlier, later := &r.edges[r.edge_order[k - 1]], &r.edges[r.edge_order[k]]
		same :=
			earlier.kind == later.kind &&
			earlier.source == later.source &&
			earlier.target == later.target
		if same && (line == 0 || r.edge_lines[r.edge_order[k]] < line) {
			line = r.edge_lines[r.edge_order[k]]
		}
	}
	return line
}

@(private = "file")
decode_diagnostic :: proc(r: ^Reader, obj: Json_Object) -> bool {
	check_keys(r, obj, DIAGNOSTIC_KEYS[:], "diagnostic: unknown key") or_return
	diagnostic: Diagnostic
	severity := required_string(r, obj, "severity", "diagnostic: severity") or_return
	message := required_string(
		r,
		obj,
		"message",
		"diagnostic: message",
		non_empty = true,
	) or_return
	switch severity.text {
	case "error":
		diagnostic.severity = .Error
	case "warning":
		diagnostic.severity = .Warning
	case:
		return fail(r, .Invalid_Value, "diagnostic: severity")
	}
	diagnostic.message = keep_string(r, message.text)
	if loc_value, has_loc := lookup(obj, "loc"); has_loc {
		loc_object, is_object := loc_value.(Json_Object)
		if !is_object {
			return fail(r, .Wrong_Type, "diagnostic: loc")
		}
		diagnostic.loc = decode_location(r, loc_object, .Diagnostic) or_return
		diagnostic.has_loc = true
	}
	append(&r.diagnostics, diagnostic)
	return true
}

@(private = "file")
decode_complete :: proc(r: ^Reader, obj: Json_Object) -> bool {
	check_keys(r, obj, COMPLETE_KEYS[:], "complete: unknown key") or_return
	nodes := required_integer(r, obj, "nodes", "complete: nodes") or_return
	edges := required_integer(r, obj, "edges", "complete: edges") or_return
	diagnostics := required_integer(r, obj, "diagnostics", "complete: diagnostics") or_return
	if int(nodes.value) != len(r.raw_nodes) ||
	   int(edges.value) != len(r.edges) ||
	   int(diagnostics.value) != len(r.diagnostics) {
		return fail(r, .Count_Mismatch, "complete: the counts differ from the records")
	}
	r.complete = true
	return true
}

// Orders diagnostics by (file, line, col, severity, message). A diagnostic
// without a location has an empty file and no line or column, so it comes
// first, and so does one without a line or a column among those of its file.
// Equal diagnostics are kept.
@(private = "file")
diagnostic_less :: proc(a, b: Diagnostic) -> bool {
	if a.loc.file != b.loc.file {
		return a.loc.file < b.loc.file
	}
	if a.loc.line != b.loc.line {
		return a.loc.line < b.loc.line
	}
	if a.loc.col != b.loc.col {
		return a.loc.col < b.loc.col
	}
	if a.severity != b.severity {
		return a.severity < b.severity
	}
	return a.message < b.message
}

// Moves what the reader collected into the snapshot.
@(private = "file")
finish :: proc(r: ^Reader) -> (err: Error, ok: bool) {
	r.snap.edges = make([]Edge, len(r.edges), r.keep)
	for k in 0 ..< len(r.edges) {
		r.snap.edges[k] = r.edges[r.edge_order[k]]
	}
	r.snap.diagnostics = make([]Diagnostic, len(r.diagnostics), r.keep)
	copy(r.snap.diagnostics, r.diagnostics[:])
	slice.sort_by(r.snap.diagnostics, diagnostic_less)
	return {}, true
}
