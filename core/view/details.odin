package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

// What the details panel says about the selection, as rows that need no window: the facts of the
// selection, its edges grouped in sections (what it imports, what imports it, what it calls, what
// calls it), each edge with its other end, its certainty, and its sites, and what lies inside it.
//
// The panel shows the facts first, then a list of rows that it clips to what is visible. The rows
// are built when the selection changes or an entry opens or closes, never in a frame that changes
// nothing. The text of the names and the paths is the snapshot's, unchanged.

// A line about the selection, and what a click on it selects, if anything.
Fact :: struct {
	text:   string, // owned by the fact
	target: Selection,
}

// An edge of the selection, seen from it.
Entry :: struct {
	edge:      i32, // the index into the snapshot's edges
	other:     i32, // the node at the other end; -1 for an unresolved edge, which has none
	certainty: snapshot.Certainty,
	sites:     []snapshot.Location, // the edge's sites, in the snapshot's order
	open:      bool, // the site rows are shown
}

// The edges of one direction and one kind. `direction` says whether the selection is the source
// (Out) or the target (In) of the edges.
Section :: struct {
	title:     string, // "Imports", "Imported by", "Calls", or "Called by"
	direction: graph.Direction,
	kind:      snapshot.Edge_Kind,
	entries:   []Entry,
}

Detail_Row_Kind :: enum u8 {
	Title, // the title of a section or of a list of members, with the count
	Entry, // an edge of a section
	Site, // a site of the entry above
	Member, // a node or a group inside the selection
}

// A row of the list that the panel clips.
Detail_Row :: struct {
	kind:    Detail_Row_Kind,
	section: i32, // Title of a section, Entry, Site: the section; -1 for the rest
	entry:   i32, // Entry, Site: the entry of the section
	site:    i32, // Site: the site of the entry
	target:  Selection, // what a click on an Entry or a Member selects
	text:    string, // Title: owned by the row
}

// The details of one selection. Free it with details_destroy. It points into the graph.
Details :: struct {
	g:         ^graph.Graph,
	selection: Selection, // what the facts, sections, and rows are for
	facts:     [dynamic]Fact,
	sections:  [dynamic]Section,
	rows:      [dynamic]Detail_Row,
	builds:    int, // how many times the selection was built
	allocator: mem.Allocator,
}

// What a click selects when it selects nothing.
NO_SELECTION :: Selection{.None, -1}

details_make :: proc(g: ^graph.Graph, allocator := context.allocator) -> (d: Details) {
	d.g = g
	d.allocator = allocator
	d.selection = NO_SELECTION
	d.facts = make([dynamic]Fact, allocator)
	d.sections = make([dynamic]Section, allocator)
	d.rows = make([dynamic]Detail_Row, allocator)
	return
}

details_destroy :: proc(d: ^Details) {
	details_clear(d)
	delete(d.facts)
	delete(d.sections)
	delete(d.rows)
	d^ = {}
}

@(private)
details_clear :: proc(d: ^Details) {
	for section in d.sections {
		delete(section.entries, d.allocator)
	}
	clear(&d.sections)
	for fact in d.facts {
		delete(fact.text, d.allocator)
	}
	clear(&d.facts)
	rows_clear(d)
}

@(private)
rows_clear :: proc(d: ^Details) {
	for row in d.rows {
		delete(row.text, d.allocator)
	}
	clear(&d.rows)
}

// Builds the details of a selection, with every entry closed. A selection that the graph lacks has
// no details.
details_set :: proc(d: ^Details, selection: Selection) {
	details_clear(d)
	d.selection = selection
	d.builds += 1
	g := d.g
	switch selection.kind {
	case .None:
	case .Node:
		if selection.index >= 0 && int(selection.index) < len(g.snap.nodes) {
			add_node_facts(d, selection.index)
			add_node_sections(d, selection.index)
		}
	case .Group:
		if selection.index >= 0 && int(selection.index) < len(g.groups) {
			add_group_facts(d, selection.index)
		}
	}
	details_rebuild(d)
}

// Builds the details again when the selection is not the one they are for. Returns whether it did.
details_follow :: proc(d: ^Details, selection: Selection) -> bool {
	if selection == d.selection {
		return false
	}
	details_set(d, selection)
	return true
}

// Opens or closes the site rows of an entry. Returns whether the row was an entry.
details_toggle :: proc(d: ^Details, row: int) -> bool {
	if row < 0 || row >= len(d.rows) || d.rows[row].kind != .Entry {
		return false
	}
	entry := &d.sections[d.rows[row].section].entries[d.rows[row].entry]
	entry.open = !entry.open
	details_rebuild(d)
	return true
}

@(private)
add_fact :: proc(d: ^Details, text: string, target := NO_SELECTION) {
	append(&d.facts, Fact{text = text, target = target})
}

// The facts of a node: what it is, its name and ID, where it is, and the container it lies in.
@(private)
add_node_facts :: proc(d: ^Details, index: i32) {
	g := d.g
	node := g.snap.nodes[index]
	allocator := d.allocator
	add_fact(d, fmt.aprintf("kind: %s", kind_name(node), allocator = allocator))
	add_fact(d, fmt.aprintf("name: %s", node.name, allocator = allocator))
	add_fact(d, fmt.aprintf("ID: %s", node.id, allocator = allocator))
	if node.kind == .Package && !node.external {
		add_fact(d, fmt.aprintf("dir: %s", node.dir, allocator = allocator))
	}
	if node.external {
		add_fact(d, strings.clone("external: not in the analyzed module", allocator))
	}
	if node.has_loc {
		add_fact(d, fmt.aprintf("at: %s", location_text(node.loc), allocator = allocator))
	}
	if node.parent >= 0 {
		parent := g.snap.nodes[node.parent]
		add_fact(
			d,
			fmt.aprintf("in %s %s", kind_name(parent), parent.name, allocator = allocator),
			{.Node, node.parent},
		)
	} else if group := g.group_of[index]; group >= 0 {
		if g.groups[group].external {
			add_fact(d, strings.clone("in the external packages", allocator), {.Group, group})
		} else {
			add_fact(
				d,
				fmt.aprintf("in directory %s", g.groups[group].label, allocator = allocator),
				{.Group, group},
			)
		}
	}
}

@(private)
add_group_facts :: proc(d: ^Details, index: i32) {
	g := d.g
	group := g.groups[index]
	allocator := d.allocator
	add_fact(d, strings.clone("kind: directory", allocator))
	add_fact(d, fmt.aprintf("name: %s", group.label, allocator = allocator))
	path := group.path if !group.external else "(the external packages)"
	add_fact(d, fmt.aprintf("path: %s", path, allocator = allocator))
	add_fact(
		d,
		fmt.aprintf("packages: %d directly in it", len(group.packages), allocator = allocator),
	)
	add_fact(
		d,
		fmt.aprintf("directories: %d directly below it", len(group.groups), allocator = allocator),
	)
	if group.parent >= 0 {
		add_fact(
			d,
			fmt.aprintf("in directory %s", g.groups[group.parent].label, allocator = allocator),
			{.Group, group.parent},
		)
	}
}

// The edge sections of a node. A package always has what it imports and what imports it, and a
// declaration what it calls and what calls it; the other lists are there when they have an edge.
@(private)
add_node_sections :: proc(d: ^Details, index: i32) {
	is_package := d.g.snap.nodes[index].kind == .Package
	add_section(d, index, "Imports", .Out, .Imports, is_package)
	add_section(d, index, "Imported by", .In, .Imports, is_package)
	add_section(d, index, "Calls", .Out, .Calls, !is_package)
	add_section(d, index, "Called by", .In, .Calls, !is_package)
}

@(private)
add_section :: proc(
	d: ^Details,
	node: i32,
	title: string,
	direction: graph.Direction,
	kind: snapshot.Edge_Kind,
	always: bool,
) {
	g := d.g
	edges := g.out_edges[node] if direction == .Out else g.in_edges[node]
	list := make([dynamic]Entry, 0, len(edges), context.temp_allocator)
	for e in edges {
		edge := g.snap.edges[e]
		if edge.kind != kind {
			continue
		}
		// The other end of an unresolved edge is none.
		other := edge.target if direction == .Out else edge.source
		append(
			&list,
			Entry{edge = e, other = other, certainty = edge.certainty, sites = edge.sites},
		)
	}
	if len(list) == 0 && !always {
		return
	}
	append(
		&d.sections,
		Section {
			title = title,
			direction = direction,
			kind = kind,
			entries = slice.clone(list[:], d.allocator),
		},
	)
}

// Builds the list of rows: each section with its entries and the sites of the open ones, then
// what lies inside the selection.
@(private)
details_rebuild :: proc(d: ^Details) {
	rows_clear(d)
	g := d.g
	for section, s in d.sections {
		append(
			&d.rows,
			Detail_Row {
				kind = .Title,
				section = i32(s),
				target = NO_SELECTION,
				text = fmt.aprintf(
					"%s (%d)",
					section.title,
					len(section.entries),
					allocator = d.allocator,
				),
			},
		)
		for entry, e in section.entries {
			target := NO_SELECTION
			if entry.other >= 0 {
				target = {.Node, entry.other}
			}
			append(
				&d.rows,
				Detail_Row{kind = .Entry, section = i32(s), entry = i32(e), target = target},
			)
			if entry.open {
				for _, k in entry.sites {
					append(
						&d.rows,
						Detail_Row {
							kind = .Site,
							section = i32(s),
							entry = i32(e),
							site = i32(k),
							target = NO_SELECTION,
						},
					)
				}
			}
		}
	}
	switch d.selection.kind {
	case .None:
	case .Node:
		if d.selection.index < 0 || int(d.selection.index) >= len(g.snap.nodes) {
			return
		}
		title := ""
		switch g.snap.nodes[d.selection.index].kind {
		case .Package:
			title = "Declarations"
		case .Type, .Interface:
			title = "Methods"
		case .Function, .Method:
		}
		if title != "" {
			children := g.children[d.selection.index]
			add_members_title(d, title, len(children))
			for child in children {
				add_member(d, {.Node, child})
			}
		}
	case .Group:
		if d.selection.index < 0 || int(d.selection.index) >= len(g.groups) {
			return
		}
		group := g.groups[d.selection.index]
		add_members_title(d, "Directories", len(group.groups))
		for child in group.groups {
			add_member(d, {.Group, child})
		}
		add_members_title(d, "Packages", len(group.packages))
		for package_node in group.packages {
			add_member(d, {.Node, package_node})
		}
	}
}

@(private)
add_members_title :: proc(d: ^Details, title: string, count: int) {
	append(
		&d.rows,
		Detail_Row {
			kind = .Title,
			section = -1,
			target = NO_SELECTION,
			text = fmt.aprintf("%s (%d)", title, count, allocator = d.allocator),
		},
	)
}

@(private)
add_member :: proc(d: ^Details, target: Selection) {
	append(&d.rows, Detail_Row{kind = .Member, section = -1, target = target})
}

// The text of a row: a title as it is, an entry as its other end, its certainty, and its site
// count, a site as `file:line:col`, a member as its kind and name. A title's text is the row's own
// and lasts until the rows are built again; the others are made in the allocator given, which is
// the temporary one by default, because the panel asks for the rows that it shows.
detail_row_text :: proc(d: ^Details, row: int, allocator := context.temp_allocator) -> string {
	if row < 0 || row >= len(d.rows) {
		return ""
	}
	g := d.g
	entry := d.rows[row]
	switch entry.kind {
	case .Title:
		return entry.text
	case .Entry:
		edge := d.sections[entry.section].entries[entry.entry]
		name := "(no target)"
		if edge.other >= 0 {
			name = g.snap.nodes[edge.other].name
		}
		return fmt.aprintf(
			"%s  %s, %d %s",
			name,
			certainty_name(edge.certainty),
			len(edge.sites),
			"site" if len(edge.sites) == 1 else "sites",
			allocator = allocator,
		)
	case .Site:
		sites := d.sections[entry.section].entries[entry.entry].sites
		return location_text(sites[entry.site], allocator)
	case .Member:
		if entry.target.kind == .Group {
			return fmt.aprintf(
				"directory %s",
				g.groups[entry.target.index].label,
				allocator = allocator,
			)
		}
		node := g.snap.nodes[entry.target.index]
		return fmt.aprintf("%s %s", kind_name(node), node.name, allocator = allocator)
	}
	return ""
}

// `file:line:col`; `file:line` when the column is absent, `file` when the line is.
location_text :: proc(loc: snapshot.Location, allocator := context.temp_allocator) -> string {
	switch {
	case loc.line <= 0:
		return strings.clone(loc.file, allocator)
	case loc.col <= 0:
		return fmt.aprintf("%s:%d", loc.file, loc.line, allocator = allocator)
	}
	return fmt.aprintf("%s:%d:%d", loc.file, loc.line, loc.col, allocator = allocator)
}

// `established` or `unresolved`.
certainty_name :: proc(certainty: snapshot.Certainty) -> string {
	switch certainty {
	case .Established:
		return "established"
	case .Unresolved:
		return "unresolved"
	}
	return ""
}

// What a node is, for the panels: `package`, `external package`, `type`, `interface`, `function`,
// or `method`.
kind_name :: proc(node: snapshot.Node) -> string {
	switch node.kind {
	case .Package:
		return "external package" if node.external else "package"
	case .Type:
		return "type"
	case .Interface:
		return "interface"
	case .Function:
		return "function"
	case .Method:
		return "method"
	}
	return ""
}
