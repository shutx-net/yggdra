package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

// What the details panel says about the selection, as rows that need no window: the facts of the
// selection, its edges grouped in sections (what it imports, what imports it, what it calls, what
// calls it), each edge with its other end, its call class, its certainty, and its sites, and what
// lies inside it.
//
// When the selection's box stands for nodes that are hidden (a collapsed group, or in the kind
// calls a collapsed package, type, or interface that holds something), there are three more
// sections for the aggregates of the shown kind that touch the box: those that leave it, those that
// enter it, and those that lie inside it. An entry of one is an aggregate, and its sites are the
// sites of the edges that the aggregate holds, each with the names of the edge's two ends. That is
// the evidence of a line between two boxes, and of the relationships that no line shows.
//
// The panel shows the facts first, then a list of rows that it clips to what is visible. The rows
// are built when the selection changes, when the boxes that are shown change, or an entry opens or
// closes, never in a frame that changes nothing. The text of the names and the paths is the
// snapshot's, unchanged.

// A line about the selection, and what a click on it selects, if anything.
Fact :: struct {
	text:   string, // owned by the fact
	target: Selection,
}

// A site of an edge that an aggregate holds: the edge, as an index into the snapshot's edges, and
// the position of the site among the edge's sites.
Site_Ref :: struct {
	edge: i32,
	site: i32,
}

// An edge of the selection, seen from it, or an aggregate of the box that stands for the selection.
// An entry of an edge has `edge` and `sites`; one of an aggregate has `aggregate`, `members`, and
// `site_refs`, and no `edge`.
Entry :: struct {
	edge:        i32, // the index into the snapshot's edges; -1 for an aggregate
	other:       i32, // the node at the other end; -1 when it has none, or is a group
	other_group: i32, // the group at the other end of an aggregate, else -1
	certainty:   snapshot.Certainty, // Unresolved for the class Unresolved, else Established
	class:       graph.Call_Class,
	sites:       []snapshot.Location, // the edge's sites, in the snapshot's order
	aggregate:   i32, // the index into State.aggregates when it was built; -1 for an edge
	members:     int, // the edges that an aggregate holds
	site_refs:   []Site_Ref, // one for each site of an aggregate, in the order of its edges; owned
	open:        bool, // the site rows are shown
}

// What the entries of a section are: the edges of the selection, or the aggregates of its box that
// leave it, enter it, or lie inside it.
Section_Form :: enum u8 {
	Edges,
	Aggregated_Out,
	Aggregated_In,
	Aggregated_Inside,
}

// The edges of one direction and one kind. `direction` says whether the selection is the source
// (Out) or the target (In) of the edges; the aggregates inside a box have no direction, and say Out.
Section :: struct {
	title:     string, // "Imports", "Imported by", "Calls", "Called by", or an aggregated one
	direction: graph.Direction,
	kind:      snapshot.Edge_Kind,
	form:      Section_Form,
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
	g:                 ^graph.Graph,
	selection:         Selection, // what the facts, sections, and rows are for
	structure_version: int, // the State.structure_version that the aggregated sections are of
	facts:             [dynamic]Fact,
	sections:          [dynamic]Section,
	rows:              [dynamic]Detail_Row,
	builds:            int, // how many times the selection was built
	allocator:         mem.Allocator,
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
		for entry in section.entries {
			delete(entry.site_refs, d.allocator)
		}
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
// no details. With the state of the view, the box that stands for the selection can add the
// sections of its aggregates (see the top of this file); without it there are none.
details_set :: proc(d: ^Details, selection: Selection, s: ^State = nil) {
	details_clear(d)
	d.selection = selection
	d.structure_version = s.structure_version if s != nil else 0
	d.builds += 1
	g := d.g
	switch selection.kind {
	case .None:
	case .Node:
		if selection.index >= 0 && int(selection.index) < len(g.snap.nodes) {
			add_node_facts(d, selection.index)
			add_node_sections(d, selection.index)
			if s != nil {
				add_aggregated_sections(d, s, graph.box_of_node(g, selection.index))
			}
		}
	case .Group:
		if selection.index >= 0 && int(selection.index) < len(g.groups) {
			add_group_facts(d, selection.index)
			if s != nil {
				add_aggregated_sections(d, s, graph.box_of_group(g, selection.index))
			}
		}
	}
	details_rebuild(d)
}

// Builds the details again when the selection of the state is not the one they are for, or when the
// boxes that the state shows or the kind of edge that it shows changed since they were built: the
// aggregated sections depend on those. A change of the edge mode or of the hops builds nothing,
// and an entry that is open stays open. Returns whether it built them.
details_follow :: proc(d: ^Details, s: ^State) -> bool {
	if s.selection == d.selection && s.structure_version == d.structure_version {
		return false
	}
	details_set(d, s.selection, s)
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
			Entry {
				edge = e,
				other = other,
				other_group = -1,
				certainty = edge.certainty,
				class = graph.call_class(g, e),
				sites = edge.sites,
				aggregate = -1,
			},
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

// The sections of the aggregates that touch `box`, when the box stands for nodes that are hidden: it
// is visible and collapsed and it holds something. A node does that only in the kind calls, because
// the imports of a package are its own edges, and those of a collapsed group are not.
@(private)
add_aggregated_sections :: proc(d: ^Details, s: ^State, box: i32) {
	g := d.g
	if !box_visible(s, box) || !graph.can_expand(g, box) || s.expanded[box] {
		return
	}
	if _, is_node := graph.box_node(g, box); is_node && s.edge_kind != .Calls {
		return
	}
	for form in Section_Form.Aggregated_Out ..= Section_Form.Aggregated_Inside {
		list := make([dynamic]Entry, context.temp_allocator)
		for a, i in s.aggregates {
			if aggregate_form(a, box) == form {
				append(&list, aggregated_entry(d, a, i32(i), box, form))
			}
		}
		append(
			&d.sections,
			Section {
				title = aggregated_title(s.edge_kind, form),
				direction = .In if form == .Aggregated_In else .Out,
				kind = s.edge_kind,
				form = form,
				entries = slice.clone(list[:], d.allocator),
			},
		)
	}
}

// How an aggregate stands to a box: it leaves it, enters it, or lies inside it, and `Edges` when it
// does not touch it.
@(private)
aggregate_form :: proc(a: graph.Aggregate, box: i32) -> Section_Form {
	switch {
	case a.source == box && a.target == box:
		return .Aggregated_Inside
	case a.source == box:
		return .Aggregated_Out
	case a.target == box:
		return .Aggregated_In
	}
	return .Edges
}

@(private)
aggregated_title :: proc(kind: snapshot.Edge_Kind, form: Section_Form) -> string {
	switch kind {
	case .Imports:
		switch form {
		case .Edges:
		case .Aggregated_Out:
			return "Imports out (aggregated)"
		case .Aggregated_In:
			return "Imports in (aggregated)"
		case .Aggregated_Inside:
			return "Imports inside"
		}
	case .Calls:
		switch form {
		case .Edges:
		case .Aggregated_Out:
			return "Calls out (aggregated)"
		case .Aggregated_In:
			return "Calls in (aggregated)"
		case .Aggregated_Inside:
			return "Calls inside"
		}
	}
	return ""
}

// The entry of an aggregate of `box`, which is its source, its target, or both. It owns a reference
// to each site of the edges that the aggregate holds, so that it does not depend on the state's
// aggregates, which the next change of the boxes frees.
@(private)
aggregated_entry :: proc(
	d: ^Details,
	a: graph.Aggregate,
	index: i32,
	box: i32,
	form: Section_Form,
) -> Entry {
	g := d.g
	entry := Entry {
		edge        = -1,
		other       = -1,
		other_group = -1,
		certainty   = .Unresolved if a.class == .Unresolved else .Established,
		class       = a.class,
		aggregate   = index,
		members     = len(a.edges),
	}
	// What is at the other end of the aggregate: the target of one that leaves the box, which an
	// unresolved aggregate lacks, and the source of one that enters it. An aggregate inside the
	// box has no other end, and its entry names the box.
	other := i32(-1)
	switch form {
	case .Aggregated_Out:
		other = a.target
	case .Aggregated_In:
		other = a.source
	case .Edges, .Aggregated_Inside:
	}
	if group, is_group := graph.box_group(g, other); is_group {
		entry.other_group = group
	} else if node, is_node := graph.box_node(g, other); is_node {
		entry.other = node
	}
	entry.site_refs = make([]Site_Ref, a.sites, d.allocator)
	next := 0
	for e in a.edges {
		for _, k in g.snap.edges[e].sites {
			entry.site_refs[next] = {e, i32(k)}
			next += 1
		}
	}
	return entry
}

// How many site rows an entry opens to.
@(private)
entry_site_count :: proc(entry: Entry) -> int {
	return len(entry.site_refs) if entry.aggregate >= 0 else len(entry.sites)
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
			} else if entry.other_group >= 0 {
				target = {.Group, entry.other_group}
			}
			append(
				&d.rows,
				Detail_Row{kind = .Entry, section = i32(s), entry = i32(e), target = target},
			)
			if entry.open {
				for k in 0 ..< entry_site_count(entry) {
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

// The text of a row: a title as it is, an entry as its other end, its class, and its site count (an
// entry of an aggregate also its edge count), a site as `file:line:col` (a site of an aggregate
// then the names of the ends of its edge), a member as its kind and name. A title's text is the
// row's own and lasts until the rows are built again; the others are made in the allocator given,
// which is the temporary one by default, because the panel asks for the rows that it shows.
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
		section := d.sections[entry.section]
		edge := section.entries[entry.entry]
		sites := entry_site_count(edge)
		if edge.aggregate < 0 {
			return fmt.aprintf(
				"%s  %s, %d %s",
				entry_name(d, section, edge),
				class_name(edge.class),
				sites,
				"site" if sites == 1 else "sites",
				allocator = allocator,
			)
		}
		return fmt.aprintf(
			"%s  %s, %d %s, %d %s",
			entry_name(d, section, edge),
			class_name(edge.class),
			edge.members,
			"edge" if edge.members == 1 else "edges",
			sites,
			"site" if sites == 1 else "sites",
			allocator = allocator,
		)
	case .Site:
		entry_of := d.sections[entry.section].entries[entry.entry]
		if entry_of.aggregate < 0 {
			return location_text(entry_of.sites[entry.site], allocator)
		}
		ref := entry_of.site_refs[entry.site]
		edge := g.snap.edges[ref.edge]
		target := "(no target)"
		if edge.target >= 0 {
			target = g.snap.nodes[edge.target].name
		}
		return fmt.aprintf(
			"%s  %s -> %s",
			location_text(edge.sites[ref.site], allocator),
			g.snap.nodes[edge.source].name,
			target,
			allocator = allocator,
		)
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

// What an entry calls its other end: the name of the node, the label of the group, the name of the
// selection for an aggregate inside its box, and `(no target)` for what has none.
@(private)
entry_name :: proc(d: ^Details, section: Section, entry: Entry) -> string {
	g := d.g
	switch {
	case entry.other >= 0:
		return g.snap.nodes[entry.other].name
	case entry.other_group >= 0:
		return g.groups[entry.other_group].label
	case section.form == .Aggregated_Inside:
		switch d.selection.kind {
		case .Node:
			return g.snap.nodes[d.selection.index].name
		case .Group:
			return g.groups[d.selection.index].label
		case .None:
		}
	}
	return "(no target)"
}

// What a call class says about an edge: `established`, `established, interface method` for a call
// whose target is a method of an interface, and `unresolved`.
class_name :: proc(class: graph.Call_Class) -> string {
	switch class {
	case .Concrete:
		return "established"
	case .Interface:
		return "established, interface method"
	case .Unresolved:
		return "unresolved"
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
