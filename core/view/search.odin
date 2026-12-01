package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:mem"
import "core:strings"

// The most results the search gives.
MAX_SEARCH_RESULTS :: 50

// The kinds the search looks at: all of them.
SEARCH_KINDS :: bit_set[snapshot.Node_Kind]{.Package, .Type, .Interface, .Function, .Method}

// The search of the left panel: the nodes whose name or ID contains the text, of every kind. The
// results are made again only when the text changes. Free it with search_destroy.
Search_State :: struct {
	g:         ^graph.Graph,
	text:      string, // the text that the results are for; owned
	results:   []i32, // node indices, best first; owned
	runs:      int, // how many times graph.search ran
	allocator: mem.Allocator,
}

search_make :: proc(g: ^graph.Graph, allocator := context.allocator) -> (s: Search_State) {
	s.g = g
	s.allocator = allocator
	return
}

search_destroy :: proc(s: ^Search_State) {
	delete(s.text, s.allocator)
	delete(s.results, s.allocator)
	s^ = {}
}

// Gives the search the text of the input. Returns true when the text is not the one the results
// are for, and then the results are made again: graph.search for a text, none for the empty one.
search_update :: proc(s: ^Search_State, text: string) -> bool {
	if text == s.text {
		return false
	}
	delete(s.text, s.allocator)
	s.text = strings.clone(text, s.allocator)
	delete(s.results, s.allocator)
	s.results = nil
	if text != "" {
		s.results = graph.search(s.g, text, MAX_SEARCH_RESULTS, SEARCH_KINDS, s.allocator)
		s.runs += 1
	}
	return true
}

// What a result says: the kind of the node and its name.
search_row_text :: proc(
	g: ^graph.Graph,
	node: i32,
	allocator := context.temp_allocator,
) -> string {
	entry := g.snap.nodes[node]
	return fmt.aprintf("%s %s", kind_name(entry), entry.name, allocator = allocator)
}
