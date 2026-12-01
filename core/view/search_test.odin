package view

import "../graph"
import "../snapshot"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Phase 6, cycle 4: the search state.

// The rows of every kind that graph.search gives: what the panel's search must show.
@(private = "file")
oracle_search :: proc(g: ^graph.Graph, text: string) -> []i32 {
	all := bit_set[snapshot.Node_Kind]{.Package, .Type, .Interface, .Function, .Method}
	return graph.search(g, text, MAX_SEARCH_RESULTS, all, context.temp_allocator)
}

@(test)
test_the_search_runs_only_when_the_text_changes :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/basic.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := search_make(&g)
	defer search_destroy(&s)
	defer free_all(context.temp_allocator)

	// Nothing typed: no results and no run.
	testing.expect(t, !search_update(&s, ""), "the empty text is not a change")
	testing.expect_value(t, s.runs, 0)
	testing.expect_value(t, len(s.results), 0)

	testing.expect(t, search_update(&s, "shape"), "a new text is a change")
	testing.expect_value(t, s.runs, 1)
	testing.expect_value(t, s.text, "shape")
	testing.expect(t, slice.equal(s.results, oracle_search(&g, "shape")), "the results of shape")
	testing.expect(t, len(s.results) > 0, "shape matches something in basic")

	// The same text, again and again: nothing runs and the results stay.
	first := raw_data(s.results)
	for _ in 0 ..< 10 {
		testing.expect(t, !search_update(&s, "shape"), "the same text is no change")
	}
	testing.expect_value(t, s.runs, 1)
	testing.expect(t, raw_data(s.results) == first, "the results are not made again")

	// A different text runs once, and so does going back.
	testing.expect(t, search_update(&s, "Shape"), "another case is another text")
	testing.expect_value(t, s.runs, 2)
	testing.expect(t, slice.equal(s.results, oracle_search(&g, "Shape")), "the results of Shape")
	testing.expect(t, search_update(&s, "shape"), "back to the first text")
	testing.expect_value(t, s.runs, 3)

	// Clearing the text clears the results without a search.
	testing.expect(t, search_update(&s, ""), "clearing is a change")
	testing.expect_value(t, len(s.results), 0)
	testing.expect_value(t, s.text, "")
	testing.expect_value(t, s.runs, 3)
	testing.expect(t, !search_update(&s, ""), "clear twice is no change")
}

@(test)
test_the_search_gives_all_kinds_at_most_fifty_best_first :: proc(t: ^testing.T) {
	// 120 functions named item000 to item119 in one package, one more named exactly `item`, and a
	// package whose ID contains the text.
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	fmt.sbprintln(&text, `{"type":"node","id":"p","kind":"package","name":"p","dir":"p"}`)
	fmt.sbprintln(
		&text,
		`{"type":"node","id":"p#item","kind":"function","name":"item","parent":"p","loc":{"file":"f.go","line":1,"col":1}}`,
	)
	for i in 0 ..< 120 {
		fmt.sbprintfln(
			&text,
			`{{"type":"node","id":"p#item%03d","kind":"function","name":"item%03d","parent":"p","loc":{{"file":"f.go","line":%d,"col":1}}}}`,
			i,
			i,
			i + 2,
		)
	}
	fmt.sbprintln(&text, `{"type":"node","id":"items","kind":"package","name":"x","dir":"items"}`)
	g, ok := read_stream(t, strings.to_string(text), 123, 0)
	if !ok {
		return
	}
	defer graph.destroy(&g)
	s := search_make(&g)
	defer search_destroy(&s)
	defer free_all(context.temp_allocator)

	testing.expect(t, search_update(&s, "ITEM"), "a new text")
	testing.expect_value(t, len(s.results), MAX_SEARCH_RESULTS)
	testing.expect_value(t, MAX_SEARCH_RESULTS, 50)
	if len(s.results) == 0 {
		return
	}
	testing.expect(
		t,
		slice.equal(s.results, oracle_search(&g, "ITEM")),
		"the results of graph.search",
	)
	// The node whose name equals the text comes first, whatever its place in the ID order.
	testing.expect_value(t, g.snap.nodes[s.results[0]].name, "item")
	// Every kind is searched: a package is found by its ID.
	testing.expect(t, search_update(&s, "items"), "another text")
	if !testing.expect_value(t, len(s.results), 1) {
		return
	}
	testing.expect_value(t, g.snap.nodes[s.results[0]].kind, snapshot.Node_Kind.Package)
}

@(test)
test_a_result_row_says_the_kind_and_the_name :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer graph.destroy(&g)
	defer free_all(context.temp_allocator)

	testing.expect_value(t, search_row_text(&g, node_of(t, &g, "app")), "package app")
	testing.expect_value(t, search_row_text(&g, node_of(t, &g, "ext")), "external package ext")
	testing.expect_value(t, search_row_text(&g, node_of(t, &g, "app#Server")), "type Server")
	testing.expect_value(t, search_row_text(&g, node_of(t, &g, "app#Store")), "interface Store")
	testing.expect_value(t, search_row_text(&g, node_of(t, &g, "app#Run")), "function Run")
	testing.expect_value(
		t,
		search_row_text(&g, node_of(t, &g, "app#Server.Start")),
		"method Start",
	)
	testing.expect_value(
		t,
		search_row_text(&g, node_of(t, &g, "app/sub/dir#Nihongo")),
		"type 日本語",
	)
}
