package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:mem"
import "core:strings"

// What the snapshot panel says about the snapshot as a whole: which analyzer made it and with what
// context, how much it holds, whether the analysis was complete, and the diagnostics. It is built
// once, when the snapshot is loaded. The texts that the snapshot has are used as they are, and
// nothing in the context is interpreted: a key is a key and a value is its text.

// A line of a list: a label and its text.
Text_Row :: struct {
	label: string,
	text:  string,
}

Diagnostic_Row :: struct {
	severity: snapshot.Severity,
	message:  string, // as the snapshot has it, newlines included
	location: string, // `file:line:col`, `file:line`, or `file`; empty for a diagnostic without one
}

// Free it with snapshot_info_destroy. It points into the graph's snapshot, which must outlive it.
// (`context` is a keyword in Odin, so the context's rows are `context_rows`.)
Snapshot_Info :: struct {
	analyzer:     string, // the analyzer's name and version
	complete:     bool, // no diagnostic has the severity error
	status:       string, // the status bar's status: `complete`, or `incomplete (<n> errors)`
	counts_line:  string, // the status bar's counts: `<n> nodes, <p> packages (<x> external), ...`
	errors:       int,
	warnings:     int,
	counts:       []Text_Row, // what the snapshot holds
	context_rows: []Text_Row, // the header's context, one row per key, in the snapshot's order
	diagnostics:  []Diagnostic_Row, // in the snapshot's order
	owned:        [dynamic]string, // the texts that this made
	allocator:    mem.Allocator,
}

snapshot_info_make :: proc(
	g: ^graph.Graph,
	allocator := context.allocator,
) -> (
	info: Snapshot_Info,
) {
	info.allocator = allocator
	info.owned = make([dynamic]string, 0, 64, allocator)
	snap := &g.snap
	counts := g.counts

	info.analyzer = own(
		&info,
		fmt.aprintf(
			"%s %s",
			snap.header.analyzer_name,
			snap.header.analyzer_version,
			allocator = allocator,
		),
	)
	info.errors, info.warnings = counts.errors, counts.warnings
	info.complete = !g.incomplete
	if info.complete {
		info.status = own(&info, strings.clone("complete", allocator))
	} else {
		info.status = own(
			&info,
			fmt.aprintf(
				"incomplete (%s)",
				plural(counts.errors, "error", context.temp_allocator),
				allocator = allocator,
			),
		)
	}

	info.counts_line = own(
		&info,
		fmt.aprintf(
			"%s, %s (%d external), %s, %s, %s",
			plural(len(snap.nodes), "node", context.temp_allocator),
			plural(
				counts.module_packages + counts.external_packages,
				"package",
				context.temp_allocator,
			),
			counts.external_packages,
			plural(counts.edges[.Imports], "import", context.temp_allocator),
			plural(counts.edges[.Calls], "call", context.temp_allocator),
			plural(counts.warnings, "warning", context.temp_allocator),
			allocator = allocator,
		),
	)

	info.counts = make([]Text_Row, 9, allocator)
	count :: proc(info: ^Snapshot_Info, label: string, format: string, args: ..any) -> Text_Row {
		return {label, own(info, fmt.aprintf(format, ..args, allocator = info.allocator))}
	}
	info.counts[0] = count(&info, "nodes", "%d", len(snap.nodes))
	info.counts[1] = count(
		&info,
		"packages",
		"%d (%d external)",
		counts.module_packages + counts.external_packages,
		counts.external_packages,
	)
	info.counts[2] = count(&info, "types", "%d", counts.nodes[.Type])
	info.counts[3] = count(&info, "interfaces", "%d", counts.nodes[.Interface])
	info.counts[4] = count(&info, "functions", "%d", counts.nodes[.Function])
	info.counts[5] = count(&info, "methods", "%d", counts.nodes[.Method])
	info.counts[6] = count(&info, "imports edges", "%d", counts.edges[.Imports])
	info.counts[7] = count(&info, "calls edges", "%d", counts.edges[.Calls])
	info.counts[8] = count(
		&info,
		"diagnostics",
		"%d (%s, %s)",
		len(snap.diagnostics),
		plural(counts.errors, "error", context.temp_allocator),
		plural(counts.warnings, "warning", context.temp_allocator),
	)

	info.context_rows = make([]Text_Row, len(snap.header.context_entries), allocator)
	for i in 0 ..< len(info.context_rows) {
		entry := &snap.header.context_entries[i]
		info.context_rows[i] = {entry.key, own(&info, context_text(entry.value, allocator))}
	}
	info.diagnostics = make([]Diagnostic_Row, len(snap.diagnostics), allocator)
	for i in 0 ..< len(info.diagnostics) {
		diagnostic := &snap.diagnostics[i]
		info.diagnostics[i] = {
			severity = diagnostic.severity,
			message  = diagnostic.message,
		}
		if diagnostic.has_loc {
			info.diagnostics[i].location = own(&info, location_text(diagnostic.loc, allocator))
		}
	}
	return
}

snapshot_info_destroy :: proc(info: ^Snapshot_Info) {
	for text in info.owned {
		delete(text, info.allocator)
	}
	delete(info.owned)
	delete(info.counts, info.allocator)
	delete(info.context_rows, info.allocator)
	delete(info.diagnostics, info.allocator)
	info^ = {}
}

// Remembers a text that the info made, to free it in snapshot_info_destroy.
@(private)
own :: proc(info: ^Snapshot_Info, text: string) -> string {
	append(&info.owned, text)
	return text
}

// `1 error`, `2 errors`, `0 errors`. Every count of exactly 1 is in the singular.
@(private)
plural :: proc(count: int, word: string, allocator: mem.Allocator) -> string {
	return fmt.aprintf("%d %s%s", count, word, "" if count == 1 else "s", allocator = allocator)
}

// The text of a context value: a string as it is, a boolean as `true` or `false`, a list of strings
// joined with `, `. In the allocator given, which is the owner of the text.
context_text :: proc(
	value: snapshot.Context_Value,
	allocator := context.temp_allocator,
) -> string {
	switch v in value {
	case string:
		return strings.clone(v, allocator)
	case bool:
		return strings.clone("true" if v else "false", allocator)
	case []string:
		return strings.join(v, ", ", allocator)
	}
	return strings.clone("", allocator)
}

// `error` or `warning`.
severity_name :: proc(severity: snapshot.Severity) -> string {
	switch severity {
	case .Error:
		return "error"
	case .Warning:
		return "warning"
	}
	return ""
}

// The text of a diagnostic on one line: the severity, the location if there is one, and the
// message with its control characters (newlines, tabs) turned into spaces, so that every row has
// the height of one line.
diagnostic_text :: proc(row: Diagnostic_Row, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(allocator)
	strings.write_string(&builder, severity_name(row.severity))
	strings.write_string(&builder, "  ")
	if row.location != "" {
		strings.write_string(&builder, row.location)
		strings.write_string(&builder, "  ")
	}
	for i in 0 ..< len(row.message) {
		strings.write_byte(&builder, ' ' if row.message[i] < ' ' else row.message[i])
	}
	return strings.to_string(builder)
}
