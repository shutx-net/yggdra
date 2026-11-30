// The snapshot reader of the Phase 1 viewer spike.
//
// This is NOT the contract validator of docs/contract.md. That validator,
// with every named rule, is written by design Phase 2. This reader only
// reads what the spike draws, rejects what would make the graph unsafe to
// walk (a broken line, a wrong order of records, a reference that names no
// node, a parent of the wrong kind, a limit that is exceeded), and does not
// report the rest: it ignores unknown keys, accepts a trailing comma that
// core:encoding/json accepts, does not check paths, and does not validate the
// strings of the analyzer's header. A stream that it accepts is not thereby
// valid.
//
// The input is untrusted. The stream size, the record count, the line length,
// and the nesting depth of each line are checked before the line is parsed,
// and no index that comes from the stream is used before it is checked.
package model

import "core:bytes"
import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

Kind :: enum u8 {
	Package,
	Type,
	Interface,
	Function,
	Method,
}

// The limits of docs/contract.md. They are parameters of the reader so that
// tests can exceed small ones without large fixtures.
Limits :: struct {
	line_length:   int, // excluding the line feed
	records:       int,
	stream_size:   int, // bytes
	nesting_depth: int, // arrays and objects
}

DEFAULT_LIMITS :: Limits {
	line_length   = 16 * 1024 * 1024,
	records       = 4_000_000,
	stream_size   = 1024 * 1024 * 1024,
	nesting_depth = 8,
}

// Why a stream was rejected. `line` is 1-based; it is 0 when no line is
// involved (the file could not be opened or read). `reason` is always a
// string constant that starts with the rule's name from docs/contract.md when
// there is one, so it needs no freeing.
Load_Error :: struct {
	line:   int,
	reason: string,
}

// Reads the snapshot file at `path`. The size of the file is checked against
// limits.stream_size before it is read; a file over the limit is rejected at
// line 1 without reading it (load_snapshot_bytes reports the line where the
// limit is crossed). The graph is allocated from `allocator`.
load_snapshot :: proc(
	path: string,
	limits := DEFAULT_LIMITS,
	allocator := context.allocator,
) -> (
	g: Graph,
	err: Load_Error,
	ok: bool,
) {
	file, open_err := os.open(path)
	if open_err != nil {
		return Graph{}, Load_Error{0, "cannot open the file"}, false
	}
	defer os.close(file)
	size, size_err := os.file_size(file)
	if size_err != nil {
		return Graph{}, Load_Error{0, "cannot get the size of the file"}, false
	}
	if size > i64(limits.stream_size) {
		return Graph{}, Load_Error{1, "limit-exceeded: stream size (the file was not read)"}, false
	}
	data, read_err := os.read_entire_file(file, allocator)
	if read_err != nil {
		return Graph{}, Load_Error{0, "cannot read the file"}, false
	}
	defer delete(data, allocator)
	return load_snapshot_bytes(data, limits, allocator)
}

// Reads a snapshot from memory. The graph is allocated from `allocator` and
// copies everything it keeps, so `data` can be freed once this returns.
load_snapshot_bytes :: proc(
	data: []byte,
	limits := DEFAULT_LIMITS,
	allocator := context.allocator,
) -> (
	g: Graph,
	err: Load_Error,
	ok: bool,
) {
	mem.dynamic_arena_init(&g.arena, allocator, allocator)
	ld := Loader {
		limits = limits,
		g      = &g,
		keep   = mem.dynamic_arena_allocator(&g.arena),
		temp   = allocator,
	}
	ld.raw.allocator = allocator
	ld.imports.allocator = allocator
	mem.dynamic_arena_init(&ld.scratch, allocator, allocator)
	defer {
		mem.dynamic_arena_destroy(&ld.scratch)
		delete(ld.raw)
		delete(ld.imports)
		delete(ld.norm_dirs, allocator)
	}

	err, ok = read_stream(&ld, data)
	if !ok {
		destroy_graph(&g)
		return Graph{}, err, false
	}
	return g, Load_Error{}, true
}

// ---------------------------------------------------------------------------

@(private = "file")
Record :: enum u8 {
	Header,
	Node,
	Edge,
	Diagnostic,
	Complete,
}

@(private = "file")
Raw_Node :: struct {
	node:      Node,
	parent_id: string,
	norm_dir:  string,
	line:      int,
}

@(private = "file")
Loader :: struct {
	limits:             Limits,
	g:                  ^Graph,
	keep:               mem.Allocator, // the graph's arena
	temp:               mem.Allocator, // the caller's allocator, for arrays that die with the load
	scratch:            mem.Dynamic_Arena, // the JSON of the line being read; reset for every line
	raw:                [dynamic]Raw_Node,
	imports:            [dynamic]Import_Edge,
	norm_dirs:          []string, // per sorted node
	nodes_done:         bool,
	node_records:       int,
	edge_records:       int,
	diagnostic_records: int,
}

@(private = "file")
fail :: proc(line: int, reason: string) -> (err: Load_Error, ok: bool) {
	return Load_Error{line, reason}, false
}

@(private = "file")
read_stream :: proc(ld: ^Loader, data: []byte) -> (err: Load_Error, ok: bool) {
	limits := ld.limits
	scratch := mem.dynamic_arena_allocator(&ld.scratch)
	pos, line_no := 0, 0
	rank := 0
	complete := false

	for pos < len(data) {
		line_no += 1
		start := pos
		rest := data[start:]
		lf := bytes.index_byte(rest, '\n')
		line_len := len(rest)
		pos = len(data)
		if lf >= 0 {
			line_len = lf
			pos = start + lf + 1
		}

		// Everything that bounds the work comes before the line is parsed.
		if pos > limits.stream_size {
			return fail(line_no, "limit-exceeded: stream size")
		}
		if line_no > limits.records {
			return fail(line_no, "limit-exceeded: record count")
		}
		if line_len > limits.line_length {
			return fail(line_no, "limit-exceeded: line length")
		}
		if lf < 0 {
			return fail(line_no, "truncated: the last line has no line feed")
		}
		line := data[start:start + line_len]
		if len(line) == 0 {
			return fail(line_no, "empty-line: an empty line")
		}
		// The JSON tokenizer takes a NUL byte for the end of its input.
		if bytes.index_byte(line, 0) >= 0 {
			return fail(line_no, "invalid-string: a NUL byte")
		}
		text := string(line)
		if !utf8.valid_string(text) {
			return fail(line_no, "invalid-utf8: the line is not valid UTF-8")
		}
		if exceeds_nesting(line, limits.nesting_depth) {
			return fail(line_no, "limit-exceeded: nesting depth")
		}

		mem.dynamic_arena_reset(&ld.scratch)
		obj, parse_problem := parse_line(text, scratch)
		if parse_problem != "" {
			return fail(line_no, parse_problem)
		}
		rec, type_problem := record_type(obj)

		if line_no == 1 {
			if type_problem != "" || rec != .Header {
				return fail(line_no, "missing-header: the first line is not a header")
			}
			if header_problem := parse_header(ld, obj); header_problem != "" {
				return fail(line_no, header_problem)
			}
			continue
		}
		if type_problem != "" {
			return fail(line_no, type_problem)
		}
		switch {
		case complete:
			return fail(line_no, "record-order: a line after complete")
		case rec == .Header:
			return fail(line_no, "record-order: a second header")
		case int(rec) < rank:
			return fail(line_no, "record-order: a record out of order")
		}
		rank = int(rec)

		// Edges refer to nodes, so the nodes are sorted and resolved before
		// the first record that is not a node.
		if rec >= .Edge && !ld.nodes_done {
			if err, ok = finalize_nodes(ld); !ok {
				return
			}
		}
		problem: string
		switch rec {
		case .Header:
		case .Node:
			problem = parse_node(ld, obj, line_no)
		case .Edge:
			problem = parse_edge(ld, obj, line_no)
		case .Diagnostic:
			problem = parse_diagnostic(ld, obj)
		case .Complete:
			problem = parse_complete(ld, obj)
			complete = true
		}
		if problem != "" {
			return fail(line_no, problem)
		}
	}

	if !complete {
		return fail(line_no + 1, "truncated: the stream ends before complete")
	}
	return finish(ld)
}

// Counts nested arrays and objects outside strings. The outer object of a
// record is depth 1.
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

// Parses one line as exactly one JSON object. `a` holds the result; the
// caller resets it for the next line.
@(private = "file")
parse_line :: proc(text: string, a: mem.Allocator) -> (obj: json.Object, reason: string) {
	// The parser frees what it built when it fails, through the context's
	// allocator rather than its own; point both at the line's arena.
	context.allocator = a
	parser := json.make_parser_from_string(text, .JSON, true, a)
	value, json_err := json.parse_value(&parser)
	if json_err != .None {
		return nil, "invalid-json: the line is not valid JSON"
	}
	// parse_value stops after the first value; anything but the end of the
	// line behind it is a second value or garbage.
	if parser.curr_token.kind != .EOF {
		return nil, "invalid-json: more than one value on the line"
	}
	o, is_object := value.(json.Object)
	if !is_object {
		return nil, "invalid-json: the line is not an object"
	}
	return o, ""
}

@(private = "file")
record_type :: proc(obj: json.Object) -> (rec: Record, reason: string) {
	v, found := obj["type"]
	if !found {
		return .Header, "unknown-record-type: the type is missing"
	}
	s, is_string := v.(json.String)
	if !is_string {
		return .Header, "wrong-type: type"
	}
	switch s {
	case "header":
		return .Header, ""
	case "node":
		return .Node, ""
	case "edge":
		return .Edge, ""
	case "diagnostic":
		return .Diagnostic, ""
	case "complete":
		return .Complete, ""
	}
	return .Header, "unknown-record-type: not a record type"
}

// ---------------------------------------------------------------------------
// Field access. Every function returns a reason (a constant, "" for success)
// instead of crashing on a value of the wrong type.

@(private = "file")
Field :: enum u8 {
	Absent,
	Present,
	Wrong_Type,
}

// The reasons that belong to one key of a record.
@(private = "file")
Key :: struct {
	name:    string,
	missing: string,
	wrong:   string,
	bad:     string, // an empty string, or an integer out of range
}

@(private = "file")
KEY_ID :: Key{"id", "missing-key: id", "wrong-type: id", "invalid-string: id is empty"}
@(private = "file")
KEY_KIND :: Key{"kind", "missing-key: kind", "wrong-type: kind", "invalid-string: kind is empty"}
@(private = "file")
KEY_NAME :: Key{"name", "missing-key: name", "wrong-type: name", "invalid-string: name is empty"}
@(private = "file")
KEY_PARENT :: Key {
	"parent",
	"missing-key: parent",
	"wrong-type: parent",
	"invalid-string: parent is empty",
}
@(private = "file")
KEY_DIR :: Key{"dir", "missing-key: dir", "wrong-type: dir", "invalid-string: dir is empty"}
@(private = "file")
KEY_FILE :: Key {
	"file",
	"missing-key: loc.file",
	"wrong-type: loc.file",
	"invalid-string: loc.file is empty",
}
@(private = "file")
KEY_LINE :: Key {
	"line",
	"missing-key: loc.line",
	"wrong-type: loc.line",
	"invalid-integer: loc.line out of range",
}
@(private = "file")
KEY_COL :: Key {
	"col",
	"missing-key: loc.col",
	"wrong-type: loc.col",
	"invalid-integer: loc.col out of range",
}
@(private = "file")
KEY_SOURCE :: Key {
	"source",
	"missing-key: source",
	"wrong-type: source",
	"invalid-string: source is empty",
}
@(private = "file")
KEY_TARGET :: Key {
	"target",
	"missing-key: target",
	"wrong-type: target",
	"invalid-string: target is empty",
}
@(private = "file")
KEY_CERTAINTY :: Key {
	"certainty",
	"missing-key: certainty",
	"wrong-type: certainty",
	"invalid-string: certainty is empty",
}
@(private = "file")
KEY_SEVERITY :: Key {
	"severity",
	"missing-key: severity",
	"wrong-type: severity",
	"invalid-string: severity is empty",
}
@(private = "file")
KEY_COUNT_NODES :: Key {
	"nodes",
	"missing-key: nodes",
	"wrong-type: nodes",
	"invalid-integer: nodes out of range",
}
@(private = "file")
KEY_COUNT_EDGES :: Key {
	"edges",
	"missing-key: edges",
	"wrong-type: edges",
	"invalid-integer: edges out of range",
}
@(private = "file")
KEY_COUNT_DIAGNOSTICS :: Key {
	"diagnostics",
	"missing-key: diagnostics",
	"wrong-type: diagnostics",
	"invalid-integer: diagnostics out of range",
}

@(private = "file")
field_string :: proc(obj: json.Object, name: string) -> (s: string, field: Field) {
	v, found := obj[name]
	if !found {
		return "", .Absent
	}
	str, is_string := v.(json.String)
	if !is_string {
		return "", .Wrong_Type
	}
	return str, .Present
}

@(private = "file")
field_integer :: proc(obj: json.Object, name: string) -> (n: i64, field: Field) {
	v, found := obj[name]
	if !found {
		return 0, .Absent
	}
	i, is_integer := v.(json.Integer)
	if !is_integer {
		return 0, .Wrong_Type
	}
	return i, .Present
}

// A string that must be present and non-empty.
@(private = "file")
required_string :: proc(obj: json.Object, key: Key) -> (s: string, reason: string) {
	v, field := field_string(obj, key.name)
	switch field {
	case .Absent:
		return "", key.missing
	case .Wrong_Type:
		return "", key.wrong
	case .Present:
	}
	if v == "" {
		return "", key.bad
	}
	return v, ""
}

// A string that may be absent; when present it must be non-empty.
@(private = "file")
optional_string :: proc(obj: json.Object, key: Key) -> (s: string, present: bool, reason: string) {
	v, field := field_string(obj, key.name)
	switch field {
	case .Absent:
		return "", false, ""
	case .Wrong_Type:
		return "", false, key.wrong
	case .Present:
	}
	if v == "" {
		return "", false, key.bad
	}
	return v, true, ""
}

// An integer in 0 ..= max(i32) that must be present; `min_value` is the
// smallest accepted value.
@(private = "file")
required_i32 :: proc(obj: json.Object, key: Key, min_value: i64) -> (n: i32, reason: string) {
	v, field := field_integer(obj, key.name)
	switch field {
	case .Absent:
		return 0, key.missing
	case .Wrong_Type:
		return 0, key.wrong
	case .Present:
	}
	if v < min_value || v > i64(max(i32)) {
		return 0, key.bad
	}
	return i32(v), ""
}

// ---------------------------------------------------------------------------
// Records.

@(private = "file")
parse_header :: proc(ld: ^Loader, obj: json.Object) -> (reason: string) {
	// The version comes first so that an unknown version is reported as such.
	version, field := field_integer(obj, "schema_version")
	switch field {
	case .Absent:
		return "missing-key: schema_version"
	case .Wrong_Type:
		return "wrong-type: schema_version"
	case .Present:
	}
	if version != 0 {
		return "unsupported-version: schema_version is not 0"
	}
	context_value, found := obj["context"]
	if !found {
		return "missing-key: context"
	}
	context_object, is_object := context_value.(json.Object)
	if !is_object {
		return "wrong-type: context"
	}
	if module, is_string := context_object["module"].(json.String); is_string {
		ld.g.module = strings.clone(module, ld.keep)
	}
	return ""
}

@(private = "file")
parse_kind :: proc(s: string) -> (kind: Kind, ok: bool) {
	switch s {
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
	return .Package, false
}

@(private = "file")
parse_node :: proc(ld: ^Loader, obj: json.Object, line_no: int) -> (reason: string) {
	raw := Raw_Node {
		line = line_no,
	}
	raw.node.parent = -1
	raw.node.group = -1
	problem: string

	raw.node.id, problem = required_string(obj, KEY_ID)
	if problem != "" {
		return problem
	}
	raw.node.name, problem = required_string(obj, KEY_NAME)
	if problem != "" {
		return problem
	}
	kind_text: string
	kind_text, problem = required_string(obj, KEY_KIND)
	if problem != "" {
		return problem
	}
	kind, kind_ok := parse_kind(kind_text)
	if !kind_ok {
		return "invalid-value: kind"
	}
	raw.node.kind = kind

	if v, found := obj["external"]; found {
		flag, is_bool := v.(json.Boolean)
		if !is_bool {
			return "wrong-type: external"
		}
		if !flag {
			return "invalid-value: external is false"
		}
		raw.node.external = true
	}

	has_parent: bool
	raw.parent_id, has_parent, problem = optional_string(obj, KEY_PARENT)
	if problem != "" {
		return problem
	}
	switch {
	case kind == .Package && has_parent:
		return "forbidden-key: parent on a package"
	case kind != .Package && !has_parent:
		return "missing-key: parent"
	}

	dir: string
	has_dir: bool
	dir, has_dir, problem = optional_string(obj, KEY_DIR)
	if problem != "" {
		return problem
	}
	if kind == .Package && !raw.node.external {
		if !has_dir {
			return KEY_DIR.missing
		}
		raw.node.dir = strings.clone(dir, ld.keep)
		segments: int
		raw.norm_dir, segments = normalize_dir(raw.node.dir, ld.keep, ld.temp)
		if segments > MAX_DIR_SEGMENTS {
			return "limit-exceeded: too many directory segments"
		}
	}

	if v, found := obj["loc"]; found {
		loc, is_object := v.(json.Object)
		if !is_object {
			return "wrong-type: loc"
		}
		file: string
		file, problem = required_string(loc, KEY_FILE)
		if problem != "" {
			return problem
		}
		raw.node.file = strings.clone(file, ld.keep)
		raw.node.line, problem = required_i32(loc, KEY_LINE, 1)
		if problem != "" {
			return problem
		}
		raw.node.col, problem = required_i32(loc, KEY_COL, 1)
		if problem != "" {
			return problem
		}
	}

	raw.node.id = strings.clone(raw.node.id, ld.keep)
	raw.node.name = strings.clone(raw.node.name, ld.keep)
	if has_parent {
		raw.parent_id = strings.clone(raw.parent_id, ld.keep)
	}
	append(&ld.raw, raw)
	ld.node_records += 1
	return ""
}

@(private = "file")
raw_less :: proc(a, b: i32, user_data: rawptr) -> bool {
	raw := ([^]Raw_Node)(user_data)
	if raw[a].node.id != raw[b].node.id {
		return raw[a].node.id < raw[b].node.id
	}
	return raw[a].line < raw[b].line
}

@(private = "file")
parent_kind_ok :: proc(child, parent: Kind) -> bool {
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

// Sorts the nodes by ID, rejects a duplicate ID, resolves every parent, and
// builds the containment. After this the graph's node table is final.
@(private = "file")
finalize_nodes :: proc(ld: ^Loader) -> (err: Load_Error, ok: bool) {
	g := ld.g
	n := len(ld.raw)
	order := make([]i32, n, ld.temp)
	defer delete(order, ld.temp)
	for i in 0 ..< n {
		order[i] = i32(i)
	}
	slice.sort_by_with_data(order, raw_less, raw_data(ld.raw))

	// The sort puts the records of one ID side by side, the earlier line
	// first; the first duplicate in stream order is the smallest later line.
	duplicate_line := 0
	for k in 1 ..< n {
		a, b := &ld.raw[order[k - 1]], &ld.raw[order[k]]
		if a.node.id == b.node.id && (duplicate_line == 0 || b.line < duplicate_line) {
			duplicate_line = b.line
		}
	}
	if duplicate_line != 0 {
		return fail(duplicate_line, "duplicate-node: the ID belongs to an earlier node")
	}

	nodes := make([]Node, n, ld.keep)
	ld.norm_dirs = make([]string, n, ld.temp)
	for k in 0 ..< n {
		raw := &ld.raw[order[k]]
		nodes[k] = raw.node
		ld.norm_dirs[k] = raw.norm_dir
	}

	// A parent may come later in the stream, so every parent is resolved now.
	// The kind rule bounds the containment depth at 3 and rules out cycles.
	first_problem: Load_Error
	for k in 0 ..< n {
		raw := &ld.raw[order[k]]
		if nodes[k].kind == .Package {
			continue
		}
		parent, found := find_in_nodes(nodes, raw.parent_id)
		problem := ""
		switch {
		case !found:
			problem = "unknown-reference: parent"
		case !parent_kind_ok(nodes[k].kind, nodes[parent].kind):
			problem = "reference-kind: parent"
		}
		if problem == "" {
			nodes[k].parent = parent
		} else if first_problem.line == 0 || raw.line < first_problem.line {
			first_problem = Load_Error{raw.line, problem}
		}
	}
	if first_problem.line != 0 {
		return fail(first_problem.line, first_problem.reason)
	}

	g.nodes = nodes
	g.children = build_children(nodes, ld.keep, ld.temp)
	delete(ld.raw)
	ld.raw = {}
	ld.nodes_done = true
	return Load_Error{}, true
}

@(private = "file")
parse_edge :: proc(ld: ^Loader, obj: json.Object, line_no: int) -> (reason: string) {
	g := ld.g
	kind_text, problem := required_string(obj, KEY_KIND)
	if problem != "" {
		return problem
	}
	is_imports := false
	switch kind_text {
	case "imports":
		is_imports = true
	case "calls":
	case:
		return "invalid-value: edge kind"
	}
	source_id: string
	source_id, problem = required_string(obj, KEY_SOURCE)
	if problem != "" {
		return problem
	}
	certainty: string
	certainty, problem = required_string(obj, KEY_CERTAINTY)
	if problem != "" {
		return problem
	}
	unresolved := false
	switch certainty {
	case "established":
	case "unresolved":
		unresolved = true
	case:
		return "invalid-value: certainty"
	}
	target_id: string
	has_target: bool
	target_id, has_target, problem = optional_string(obj, KEY_TARGET)
	if problem != "" {
		return problem
	}
	sites, has_sites := obj["sites"]
	if !has_sites {
		return "missing-key: sites"
	}
	site_list, is_array := sites.(json.Array)
	if !is_array {
		return "wrong-type: sites"
	}
	if len(site_list) == 0 {
		return "invalid-value: sites is empty"
	}

	switch {
	case is_imports && unresolved:
		return "invalid-value: an imports edge cannot be unresolved"
	case unresolved && has_target:
		return "forbidden-key: target on an unresolved edge"
	case !unresolved && !has_target:
		return KEY_TARGET.missing
	}

	source, source_found := find_in_nodes(g.nodes, source_id)
	if !source_found {
		return "unknown-reference: source"
	}
	target: i32 = -1
	if has_target {
		found: bool
		target, found = find_in_nodes(g.nodes, target_id)
		if !found {
			return "unknown-reference: target"
		}
	}

	if is_imports {
		if g.nodes[source].kind != .Package || g.nodes[target].kind != .Package {
			return "reference-kind: an imports edge joins two packages"
		}
		append(&ld.imports, Import_Edge{source, target, line_no})
	} else {
		source_kind := g.nodes[source].kind
		if source_kind != .Package && source_kind != .Function && source_kind != .Method {
			return "reference-kind: a calls edge starts at a function, a method, or a package"
		}
		if has_target && g.nodes[target].kind != .Function && g.nodes[target].kind != .Method {
			return "reference-kind: a calls edge ends at a function or a method"
		}
		g.calls_edges += 1
	}
	ld.edge_records += 1
	return ""
}

@(private = "file")
parse_diagnostic :: proc(ld: ^Loader, obj: json.Object) -> (reason: string) {
	severity, problem := required_string(obj, KEY_SEVERITY)
	if problem != "" {
		return problem
	}
	switch severity {
	case "error":
		ld.g.error_diagnostics += 1
	case "warning":
		ld.g.warning_diagnostics += 1
	case:
		return "invalid-value: severity"
	}
	ld.diagnostic_records += 1
	return ""
}

@(private = "file")
parse_complete :: proc(ld: ^Loader, obj: json.Object) -> (reason: string) {
	nodes, edges, diagnostics: i32
	problem: string
	nodes, problem = required_i32(obj, KEY_COUNT_NODES, 0)
	if problem != "" {
		return problem
	}
	edges, problem = required_i32(obj, KEY_COUNT_EDGES, 0)
	if problem != "" {
		return problem
	}
	diagnostics, problem = required_i32(obj, KEY_COUNT_DIAGNOSTICS, 0)
	if problem != "" {
		return problem
	}
	if int(nodes) != ld.node_records ||
	   int(edges) != ld.edge_records ||
	   int(diagnostics) != ld.diagnostic_records {
		return "count-mismatch: complete disagrees with the records"
	}
	return ""
}

// Builds what needs every edge: the import adjacency and the directory groups.
@(private = "file")
finish :: proc(ld: ^Loader) -> (err: Load_Error, ok: bool) {
	duplicate_line := build_imports(ld.g, ld.imports[:], ld.keep, ld.temp)
	if duplicate_line != 0 {
		return fail(duplicate_line, "duplicate-edge: the package already imports the other")
	}
	build_groups(ld.g, ld.norm_dirs, ld.keep, ld.temp)
	return Load_Error{}, true
}
