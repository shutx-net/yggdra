// Package snapshot reads and validates the record stream of docs/contract.md.
//
// The stream is untrusted input. read checks it against every rule and limit
// of the contract, stops at the first violation, and names the 1-based line and
// the rule. A stream that passes comes back as sorted, index-linked data that
// does not depend on the order of the records within each section.
//
// It knows nothing about analyzers, and what it may import is a rule of
// docs/core.md#packages, which tools/corecheck checks.
package snapshot

import "core:mem"

// The only schema_version that the reader accepts (docs/contract.md).
SCHEMA_VERSION :: 0

Node_Kind :: enum u8 {
	Package,
	Type,
	Interface,
	Function,
	Method,
}

Edge_Kind :: enum u8 {
	Imports,
	Calls,
}

Certainty :: enum u8 {
	Established,
	Unresolved,
}

Severity :: enum u8 {
	Error,
	Warning,
}

// A position in a source file. `line` and `col` are 1-based, and 0 means
// absent, which only a diagnostic can have.
Location :: struct {
	file: string,
	line: i32,
	col:  i32,
}

Node :: struct {
	id:       string,
	name:     string,
	kind:     Node_Kind,
	external: bool,
	parent:   i32, // index into Snapshot.nodes, -1 for a package
	dir:      string, // "" when absent
	loc:      Location,
	has_loc:  bool,
}

Edge :: struct {
	kind:      Edge_Kind,
	source:    i32, // index into Snapshot.nodes
	target:    i32, // index into Snapshot.nodes, -1 when unresolved
	certainty: Certainty,
	sites:     []Location,
}

Diagnostic :: struct {
	severity: Severity,
	message:  string,
	loc:      Location,
	has_loc:  bool,
}

Context_Value :: union {
	string,
	bool,
	[]string,
}

Context_Entry :: struct {
	key:   string,
	value: Context_Value,
}

// `context` is a keyword in Odin, so the contract's header.context is
// `context_entries`.
Header :: struct {
	analyzer_name:    string,
	analyzer_version: string,
	context_entries:  []Context_Entry,
}

// A validated snapshot. It owns every string and slice in it: destroy frees
// them all at once, and nothing in it points into the bytes that were read.
//
// nodes are sorted by ID (bytewise); edges by (source, kind, target), with an
// unresolved target first; each edge's sites by (file, line, col); diagnostics
// by (file, line, col, severity, message) with absent values first; context
// by key.
Snapshot :: struct {
	header:      Header,
	nodes:       []Node,
	edges:       []Edge,
	diagnostics: []Diagnostic,
	arena:       mem.Dynamic_Arena,
}

destroy :: proc(s: ^Snapshot) {
	mem.dynamic_arena_destroy(&s.arena)
	s^ = {}
}

// The limits of docs/contract.md. They are parameters of the reader so that
// tests can exceed small ones without large fixtures.
Limits :: struct {
	line_length:   int, // bytes, excluding the line feed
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

// One value per rule of the Validation table of docs/contract.md, in that
// order. rule_name gives the contract's name.
Rule :: enum u8 {
	Invalid_Utf8,
	Empty_Line,
	Limit_Exceeded,
	Invalid_Json,
	Missing_Header,
	Unsupported_Version,
	Record_Order,
	Truncated,
	Unknown_Record_Type,
	Unknown_Key,
	Duplicate_Key,
	Missing_Key,
	Forbidden_Key,
	Wrong_Type,
	Invalid_String,
	Invalid_Integer,
	Invalid_Value,
	Invalid_Path,
	Duplicate_Node,
	Duplicate_Edge,
	Duplicate_Site,
	Unknown_Reference,
	Reference_Kind,
	External_Mismatch,
	Count_Mismatch,
}

@(private)
@(rodata)
RULE_NAMES := [Rule]string {
	.Invalid_Utf8        = "invalid-utf8",
	.Empty_Line          = "empty-line",
	.Limit_Exceeded      = "limit-exceeded",
	.Invalid_Json        = "invalid-json",
	.Missing_Header      = "missing-header",
	.Unsupported_Version = "unsupported-version",
	.Record_Order        = "record-order",
	.Truncated           = "truncated",
	.Unknown_Record_Type = "unknown-record-type",
	.Unknown_Key         = "unknown-key",
	.Duplicate_Key       = "duplicate-key",
	.Missing_Key         = "missing-key",
	.Forbidden_Key       = "forbidden-key",
	.Wrong_Type          = "wrong-type",
	.Invalid_String      = "invalid-string",
	.Invalid_Integer     = "invalid-integer",
	.Invalid_Value       = "invalid-value",
	.Invalid_Path        = "invalid-path",
	.Duplicate_Node      = "duplicate-node",
	.Duplicate_Edge      = "duplicate-edge",
	.Duplicate_Site      = "duplicate-site",
	.Unknown_Reference   = "unknown-reference",
	.Reference_Kind      = "reference-kind",
	.External_Mismatch   = "external-mismatch",
	.Count_Mismatch      = "count-mismatch",
}

rule_name :: proc(r: Rule) -> string {
	return RULE_NAMES[r]
}

// The first violation of a stream. `line` is 1-based. `message` is a short
// constant that names the record and the key, such as "node: loc.line", so it
// never needs freeing. An Error is printed as
// `<line>: <rule name>: <message>`.
Error :: struct {
	line:    int,
	rule:    Rule,
	message: string,
}
