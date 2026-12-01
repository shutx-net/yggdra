package graph

import "../snapshot"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// The tests of the call classes, the boxes, `show`, `aggregate`, and
// `aggregate_neighborhood`. The helpers of graph_test.odin and stream_test.odin
// are used as they are.

// ---------------------------------------------------------------------------
// Call classes.

// The ID prefix of the fixture golden/calls.jsonl.
@(private)
CALLS :: "go:example.com/calls"

// What `call_class` should say about the edge that edge_text shows as `edge`.
@(private)
Want_Class :: struct {
	edge:  string,
	class: Call_Class,
}

// Expects the class of every edge of the graph: the one that `non_concrete`
// lists for the edge's text, and Concrete for every other edge. Also expects
// that each listed edge exists once, and that every text of `concrete` is an edge
// of the graph whose class is Concrete.
@(private)
expect_call_classes :: proc(
	t: ^testing.T,
	g: ^Graph,
	rel: string,
	non_concrete: []Want_Class,
	concrete: []string,
	loc := #caller_location,
) {
	found := make([]int, len(non_concrete), context.temp_allocator)
	concrete_found := make([]int, len(concrete), context.temp_allocator)
	for _, e in g.snap.edges {
		text := edge_text(g, i32(e))
		want := Call_Class.Concrete
		for w, k in non_concrete {
			if w.edge == text {
				want = w.class
				found[k] += 1
			}
		}
		for c, k in concrete {
			if c == text {
				concrete_found[k] += 1
			}
		}
		testing.expectf(
			t,
			call_class(g, i32(e)) == want,
			"%s: call_class of %q is %v, want %v",
			rel,
			text,
			call_class(g, i32(e)),
			want,
			loc = loc,
		)
	}
	for w, k in non_concrete {
		testing.expectf(
			t,
			found[k] == 1,
			"%s: %d edges are %q, want one",
			rel,
			found[k],
			w.edge,
			loc = loc,
		)
	}
	for c, k in concrete {
		testing.expectf(
			t,
			concrete_found[k] == 1,
			"%s: %d edges are %q, want one",
			rel,
			concrete_found[k],
			c,
			loc = loc,
		)
	}
}

@(test)
test_call_class_of_the_all_features_fixture :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	// The unresolved edge of app#Run has no target. Store is an interface, so
	// its method Get is an interface method; Server is a type, so Start is a
	// concrete method, and so is Do of the external type Client. A call from a
	// package to a function, and every imports edge, are concrete.
	expect_call_classes(
		t,
		&g,
		"all-features",
		{{"calls app#Run -> ?", .Unresolved}, {"calls app#Run -> app#Store.Get", .Interface}},
		{
			"calls app#Run -> app#Server.Start",
			"calls app#Run -> app/sub/dir#Load",
			"calls app -> app/sub/dir#Load",
			"calls app#Server.Start -> ext#Client.Do",
			"imports app -> app/sub/dir",
			"imports app -> ext",
			"imports app/sub/dir -> ext",
		},
	)
}

@(test)
test_call_class_agrees_with_the_cases_of_the_calls_fixture :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	// The class that the comment of each case in fixtures/go/calls gives. An
	// interface method is the method of an interface that is a node, in the
	// module (Shape, Named, Getter, other#Service) or outside it (io#Reader,
	// io#Closer). An unresolved call has no target.
	non_concrete := []Want_Class {
		{"calls " + CALLS + " -> ?", .Unresolved}, // viaHook: Hook()
		{"calls " + CALLS + "#InPlaceConstraint -> ?", .Unresolved},
		{"calls " + CALLS + "#LocalInterface -> ?", .Unresolved},
		{"calls " + CALLS + "#MethodValue -> ?", .Unresolved},
		{"calls " + CALLS + "#Mixed -> ?", .Unresolved},
		{"calls " + CALLS + "#Unresolved -> ?", .Unresolved},
		{"calls " + CALLS + "#Constrained -> " + CALLS + "#Shape.Area", .Interface},
		{"calls " + CALLS + "#ExternalCalls -> go:io#Closer.Close", .Interface},
		{"calls " + CALLS + "#ExternalCalls -> go:io#Reader.Read", .Interface},
		{"calls " + CALLS + "#GenericCalls -> " + CALLS + "#Getter.Get", .Interface},
		{"calls " + CALLS + "#InterfaceCalls -> " + CALLS + "#Named.Name", .Interface},
		{"calls " + CALLS + "#InterfaceCalls -> " + CALLS + "#Shape.Area", .Interface},
		{"calls " + CALLS + "#Mixed -> " + CALLS + "/other#Service.Serve", .Interface},
	}
	// Among the concrete ones: methods of types (declared through an alias, of a
	// generic type, of an external type), functions (generic, external, in
	// another package), calls from a package and from an init function, a call
	// that also has an unresolved edge at its source, and imports.
	concrete := []string {
		"calls " + CALLS + "#ConcreteCalls -> " + CALLS + "#T.Value",
		"calls " + CALLS + "#ConcreteCalls -> " + CALLS + "#T.ThroughAlias",
		"calls " + CALLS + "#GenericCalls -> " + CALLS + "#Stack.Push",
		"calls " + CALLS + "#GenericCalls -> " + CALLS + "#Generic",
		"calls " + CALLS + "#ExternalCalls -> go:strings#Builder.WriteString",
		"calls " + CALLS + "#ExternalCalls -> go:fmt#Sprint",
		"calls " + CALLS + "#Mixed -> " + CALLS + "/other#Helper",
		"calls " + CALLS + "#Unresolved -> " + CALLS + "#returned",
		"calls " + CALLS + "#init@calls.go -> " + CALLS + "#Target",
		"calls " + CALLS + " -> " + CALLS + "#compute",
		"calls " + CALLS + "/other#Helper -> " + CALLS + "/other#helped",
		"imports " + CALLS + " -> " + CALLS + "/other",
		"imports " + CALLS + " -> go:io",
	}
	expect_call_classes(t, &g, "calls", non_concrete, concrete)

	// 29 calls edges and 7 imports edges: 6 unresolved, 7 interface, 23 concrete.
	counts: [Call_Class]int
	for _, e in g.snap.edges {
		counts[call_class(&g, i32(e))] += 1
	}
	testing.expect_value(t, counts[.Concrete], 23)
	testing.expect_value(t, counts[.Interface], 7)
	testing.expect_value(t, counts[.Unresolved], 6)
}

@(test)
test_call_class_reads_the_kind_of_the_targets_parent :: proc(t: ^testing.T) {
	// A method of an interface is an interface method whether the interface is in
	// the module or outside it, and a function that has a method's name, or a
	// method of a type, is not.
	s: Stream
	add_package(&s, "a", "a")
	add_external(&s, "x")
	add_decl(&s, "a#F", "F", "function", "a")
	add_decl(&s, "a#I", "I", "interface", "a")
	add_decl(&s, "a#I.M", "M", "method", "a#I")
	add_decl(&s, "a#T", "T", "type", "a")
	add_decl(&s, "a#T.M", "M", "method", "a#T")
	add_node(&s, "x#F", "F", "function", `,"parent":"x","external":true`)
	add_node(&s, "x#J", "J", "interface", `,"parent":"x","external":true`)
	add_node(&s, "x#J.M", "M", "method", `,"parent":"x#J","external":true`)
	add_node(&s, "x#U", "U", "type", `,"parent":"x","external":true`)
	add_node(&s, "x#U.M", "M", "method", `,"parent":"x#U","external":true`)
	for target in ([]string{"a#F", "a#I.M", "a#T.M", "x#F", "x#J.M", "x#U.M"}) {
		add_calls(&s, "a#F", target)
	}
	add_unresolved_call(&s, "a#T.M")
	add_imports(&s, "a", "x")
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer destroy(&g)
	expect_call_classes(
		t,
		&g,
		"stream",
		{
			{"calls a#F -> a#I.M", .Interface},
			{"calls a#F -> x#J.M", .Interface},
			{"calls a#T.M -> ?", .Unresolved},
		},
		{
			"calls a#F -> a#F",
			"calls a#F -> a#T.M",
			"calls a#F -> x#F",
			"calls a#F -> x#U.M",
			"imports a -> x",
		},
	)
}

// ---------------------------------------------------------------------------
// Boxes.

// A box as text: "group <path>" for a directory group ("group external" for the
// external group) and the ID of a node, or "<no box>" for a number that is none.
@(private)
box_text :: proc(g: ^Graph, box: i32) -> string {
	if group, is_group := box_group(g, box); is_group {
		if g.groups[group].external {
			return "group external"
		}
		return fmt.tprintf("group %s", g.groups[group].path)
	}
	if node, is_node := box_node(g, box); is_node {
		return g.snap.nodes[node].id
	}
	return "<no box>"
}

// The box of the group with this path ("external" for the external group), or
// -1 when there is none.
@(private)
box_of_path :: proc(g: ^Graph, path: string) -> i32 {
	for group, i in g.groups {
		if group.path == path || (group.external && path == "external") {
			return box_of_group(g, i32(i))
		}
	}
	return -1
}

// The box of the node with this ID, or -1 when there is none.
@(private)
box_of_id :: proc(g: ^Graph, id: string) -> i32 {
	node := index_of(g, id)
	return box_of_node(g, node) if node >= 0 else -1
}

@(test)
test_boxes_are_numbered_groups_first_and_then_nodes :: proc(t: ^testing.T) {
	// all-features.jsonl has three groups and fifteen nodes.
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	testing.expect_value(t, len(g.groups), 3)
	testing.expect_value(t, len(g.snap.nodes), 15)
	testing.expect_value(t, box_count(&g), 18)
	for group in 0 ..< 3 {
		box := box_of_group(&g, i32(group))
		testing.expect_value(t, box, i32(group))
		found, is_group := box_group(&g, box)
		testing.expect_value(t, found, i32(group))
		testing.expect_value(t, is_group, true)
		_, is_node := box_node(&g, box)
		testing.expectf(t, !is_node, "box %d is a group and a node", box)
	}
	for node in 0 ..< 15 {
		box := box_of_node(&g, i32(node))
		testing.expect_value(t, box, i32(3 + node))
		found, is_node := box_node(&g, box)
		testing.expect_value(t, found, i32(node))
		testing.expect_value(t, is_node, true)
		_, is_group := box_group(&g, box)
		testing.expectf(t, !is_group, "box %d is a node and a group", box)
	}
	// The groups come first, and the nodes follow in the order of the IDs.
	testing.expect_value(t, box_of_id(&g, "app"), i32(3))
	testing.expect_value(t, box_of_id(&g, "app/sub/dir"), i32(9))
	testing.expect_value(t, box_of_id(&g, "ext"), i32(15))
	testing.expect_value(t, box_of_id(&g, "ext#Client.Do"), i32(17))
	testing.expect_value(t, box_of_path(&g, "."), i32(0))
	testing.expect_value(t, box_of_path(&g, "sub/dir"), i32(1))
	testing.expect_value(t, box_of_path(&g, "external"), i32(2))

	// A number that is no box is neither a group nor a node.
	for box in ([]i32{-1, 18, 19, max(i32), min(i32)}) {
		group, is_group := box_group(&g, box)
		testing.expectf(t, !is_group && group == -1, "box %d: group %d, %v", box, group, is_group)
		node, is_node := box_node(&g, box)
		testing.expectf(t, !is_node && node == -1, "box %d: node %d, %v", box, node, is_node)
		testing.expect_value(t, box_text(&g, box), "<no box>")
		testing.expectf(t, !can_expand(&g, box), "box %d can expand", box)
	}

	// A snapshot without nodes has no box; nor does the zero graph.
	m, minimal := load_fixture(t, "valid/minimal.jsonl")
	if !minimal {
		return
	}
	defer destroy(&m)
	testing.expect_value(t, box_count(&m), 0)
	empty: Graph
	testing.expect_value(t, box_count(&empty), 0)
}

@(test)
test_container_box_is_the_box_that_holds_a_box :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	// A group's parent group, a package's group, a declaration's package, and a
	// method's type or interface. A root group has no container.
	Case :: struct {
		box:       string, // a node's ID, or "group <path>"
		container: string, // the same, or "" for -1
	}
	cases := []Case {
		{"group .", ""},
		{"group sub/dir", "group ."},
		{"group external", ""},
		{"app", "group ."},
		{"app/sub/dir", "group sub/dir"},
		{"ext", "group external"},
		{"app#Run", "app"},
		{"app#Server", "app"},
		{"app#Store", "app"},
		{"app/sub/dir#Load", "app/sub/dir"},
		{"app/sub/dir#cafe", "app/sub/dir"},
		{"ext#Client", "ext"},
		{"app#Server.Start", "app#Server"},
		{"app#Store.Get", "app#Store"},
		{"ext#Client.Do", "ext#Client"},
	}
	for c in cases {
		box := box_of_text(&g, c.box)
		if !testing.expectf(t, box >= 0, "no box %q", c.box) {
			continue
		}
		got := container_box(&g, box)
		want := ""
		if got >= 0 {
			want = box_text(&g, got)
		}
		testing.expectf(
			t,
			want == c.container,
			"container of %q is %q, want %q",
			c.box,
			want,
			c.container,
		)
		testing.expectf(
			t,
			(got < 0) == (c.container == ""),
			"container of %q is box %d",
			c.box,
			got,
		)
	}
	for box in ([]i32{-1, 18, max(i32), min(i32)}) {
		testing.expect_value(t, container_box(&g, box), i32(-1))
	}

	// The groups of the nested layout of the group tests: the parent group of
	// each group, and the group of each package.
	n, nested := nested_graph(t, false)
	if !nested {
		return
	}
	defer destroy(&n)
	parents := []i32{-1, 0, 1, 1, 3, 0, 5, 5, 0, 8, -1}
	if testing.expect_value(t, len(n.groups), len(parents)) {
		for parent, group in parents {
			got := container_box(&n, box_of_group(&n, i32(group)))
			testing.expectf(
				t,
				got == parent,
				"container of group %d is %d, want %d",
				group,
				got,
				parent,
			)
		}
	}
	package_groups := []Want_Node_Value {
		{"app", 0},
		{"aaa", 2},
		{"other", 2},
		{"tool", 3},
		{"tool2", 3},
		{"deep", 4},
		{"ab", 6},
		{"ac", 7},
		{"shapes", 8},
		{"sub", 9},
		{"ext/x", 10},
		{"ext/y", 10},
	}
	for w in package_groups {
		got := container_box(&n, box_of_id(&n, w.id))
		testing.expectf(
			t,
			got == w.value,
			"container of package %q is box %d, want group %d",
			w.id,
			got,
			w.value,
		)
	}
	testing.expect_value(t, container_box(&n, box_of_id(&n, "app#F")), box_of_id(&n, "app"))
}

@(test)
test_can_expand_is_true_for_groups_and_nodes_with_children :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	for group in 0 ..< len(g.groups) {
		box := box_of_group(&g, i32(group))
		testing.expectf(t, can_expand(&g, box), "group %d cannot expand", group)
	}
	can := []string {
		"app", // three declarations
		"app#Server", // a method
		"app#Store",
		"app/sub/dir",
		"ext",
		"ext#Client",
	}
	cannot := []string {
		"app#Run", // a function
		"app#Server.Start", // a method
		"app#Store.Get",
		"app/sub/dir#Load",
		"app/sub/dir#Size", // a type without methods
		"ext#Client.Do",
	}
	for id in can {
		testing.expectf(t, can_expand(&g, box_of_id(&g, id)), "%q cannot expand", id)
	}
	for id in cannot {
		testing.expectf(t, !can_expand(&g, box_of_id(&g, id)), "%q can expand", id)
	}
	// Every node that has children can, and no other node can.
	for node, i in g.snap.nodes {
		want := len(g.children[i]) > 0
		testing.expectf(
			t,
			can_expand(&g, box_of_node(&g, i32(i))) == want,
			"can_expand of %q is not %v",
			node.id,
			want,
		)
	}
}

// ---------------------------------------------------------------------------
// What is shown under an expansion.

// The box that a text names: a node's ID, or "group <path>" for a directory
// group ("group external" for the external group); -1 when there is none.
@(private)
box_of_text :: proc(g: ^Graph, text: string) -> i32 {
	if strings.has_prefix(text, "group ") {
		return box_of_path(g, text[len("group "):])
	}
	return box_of_id(g, text)
}

// The expansion that the viewer starts with: every group expanded, every node
// collapsed.
@(private)
default_expansion :: proc(g: ^Graph) -> []bool {
	expanded := make([]bool, box_count(g), context.temp_allocator)
	for i in 0 ..< len(g.groups) {
		expanded[i] = true
	}
	return expanded
}

// An expansion of every box the same.
@(private)
uniform_expansion :: proc(g: ^Graph, value: bool) -> []bool {
	expanded := make([]bool, box_count(g), context.temp_allocator)
	for i in 0 ..< len(expanded) {
		expanded[i] = value
	}
	return expanded
}

// Sets the boxes that the texts name.
@(private)
set_expansion :: proc(
	t: ^testing.T,
	g: ^Graph,
	expanded: []bool,
	value: bool,
	texts: ..string,
	loc := #caller_location,
) {
	for text in texts {
		box := box_of_text(g, text)
		if testing.expectf(t, box >= 0, "no box %q", text, loc = loc) {
			expanded[box] = value
		}
	}
}

// "<box> > <rep>" for each box that the texts name, for a list of hidden boxes
// that are represented by `rep`.
@(private)
under :: proc(rep: string, texts: ..string) -> []string {
	list := make([]string, len(texts), context.temp_allocator)
	for text, i in texts {
		list[i] = fmt.tprintf("%s > %s", text, rep)
	}
	return list
}

// The same for the texts of several lists, one after the other.
@(private)
under_all :: proc(rep: string, parts: ..[]string) -> []string {
	list := make([dynamic]string, context.temp_allocator)
	for part in parts {
		append(&list, ..under(rep, ..part))
	}
	return list[:]
}

// The lists one after the other.
@(private)
joined :: proc(parts: ..[]string) -> []string {
	list := make([dynamic]string, context.temp_allocator)
	for part in parts {
		append(&list, ..part)
	}
	return list[:]
}

// Expects the visible boxes, in the order of the boxes, and the hidden ones as
// "<box> > <rep>", in the same order. Expects that a visible box stands for
// itself too.
@(private)
expect_shown :: proc(
	t: ^testing.T,
	g: ^Graph,
	s: Shown,
	visible: []string,
	hidden: []string,
	loc := #caller_location,
) -> bool {
	if !testing.expectf(
		t,
		len(s.visible) == box_count(g) && len(s.rep) == box_count(g),
		"%d visible flags and %d representatives for %d boxes",
		len(s.visible),
		len(s.rep),
		box_count(g),
		loc = loc,
	) {
		return false
	}
	got_visible := make([dynamic]string, context.temp_allocator)
	got_hidden := make([dynamic]string, context.temp_allocator)
	for box in 0 ..< box_count(g) {
		if s.visible[box] {
			append(&got_visible, box_text(g, i32(box)))
			testing.expectf(
				t,
				s.rep[box] == i32(box),
				"%s is visible and is represented by %s",
				box_text(g, i32(box)),
				box_text(g, s.rep[box]),
				loc = loc,
			)
		} else {
			append(
				&got_hidden,
				fmt.tprintf("%s > %s", box_text(g, i32(box)), box_text(g, s.rep[box])),
			)
		}
	}
	ok := expect_ids(t, "the visible boxes", got_visible[:], visible, loc = loc)
	ok &= expect_ids(t, "the hidden boxes", got_hidden[:], hidden, loc = loc)
	return ok
}

// The module's declarations of all-features.jsonl, by package.
@(private)
APP_DECLARATIONS :: []string {
	"app#Run",
	"app#Server",
	"app#Server.Start",
	"app#Store",
	"app#Store.Get",
}

@(private)
DIR_DECLARATIONS :: []string {
	"app/sub/dir#Load",
	"app/sub/dir#Nihongo",
	"app/sub/dir#Size",
	"app/sub/dir#cafe",
	"app/sub/dir#clef",
}

@(test)
test_show_the_default_expansion_shows_groups_and_packages :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	s := show(&g, default_expansion(&g))
	defer shown_destroy(&s)
	// Every group and package is visible. A declaration is represented by its
	// package, and so is a method, whose type is hidden too.
	expect_shown(
		t,
		&g,
		s,
		{"group .", "group sub/dir", "group external", "app", "app/sub/dir", "ext"},
		joined(
			under("app", ..APP_DECLARATIONS),
			under("app/sub/dir", ..DIR_DECLARATIONS),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)
}

@(test)
test_show_a_collapsed_group_stands_for_what_it_holds :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// The module's root group collapsed: its sub-group, its packages, and their
	// declarations are all represented by it. The external group does not
	// change.
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, false, "group .")
	s := show(&g, expanded)
	defer shown_destroy(&s)
	expect_shown(
		t,
		&g,
		s,
		{"group .", "group external", "ext"},
		joined(
			under(
				"group .",
				"group sub/dir",
				"app",
				"app#Run",
				"app#Server",
				"app#Server.Start",
				"app#Store",
				"app#Store.Get",
				"app/sub/dir",
				"app/sub/dir#Load",
				"app/sub/dir#Nihongo",
				"app/sub/dir#Size",
				"app/sub/dir#cafe",
				"app/sub/dir#clef",
			),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)

	// Expanded again, but with the sub-group collapsed: its package is
	// represented by it, and the group's own package is not.
	expanded = default_expansion(&g)
	set_expansion(t, &g, expanded, false, "group sub/dir")
	collapsed := show(&g, expanded)
	defer shown_destroy(&collapsed)
	expect_shown(
		t,
		&g,
		collapsed,
		{"group .", "group sub/dir", "group external", "app", "ext"},
		joined(
			under("app", ..APP_DECLARATIONS),
			under_all("group sub/dir", {"app/sub/dir"}, DIR_DECLARATIONS),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)

	// The external group collapsed: its package and the package's nodes.
	expanded = default_expansion(&g)
	set_expansion(t, &g, expanded, false, "group external")
	external := show(&g, expanded)
	defer shown_destroy(&external)
	expect_shown(
		t,
		&g,
		external,
		{"group .", "group sub/dir", "group external", "app", "app/sub/dir"},
		joined(
			under("app", ..APP_DECLARATIONS),
			under("app/sub/dir", ..DIR_DECLARATIONS),
			under("group external", "ext", "ext#Client", "ext#Client.Do"),
		),
	)
}

@(test)
test_show_a_collapsed_group_below_other_groups :: proc(t: ^testing.T) {
	// The nested layout: "cmd/tool" holds two packages and the group
	// "cmd/tool/deep/er", which holds one. Collapsing it hides them, and the
	// group "cmd" above it, with its other child group, stays as it was.
	g, ok := nested_graph(t, false)
	if !ok {
		return
	}
	defer destroy(&g)
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, false, "group cmd/tool")
	s := show(&g, expanded)
	defer shown_destroy(&s)
	expect_shown(
		t,
		&g,
		s,
		{
			"group .",
			"group cmd",
			"group cmd/other",
			"group cmd/tool",
			"group internal/a",
			"group internal/a/b",
			"group internal/a/c",
			"group shapes",
			"group shapes/sub",
			"group external",
			"aaa",
			"ab",
			"ac",
			"app",
			"ext/x",
			"ext/y",
			"other",
			"shapes",
			"sub",
		},
		joined(
			under("group cmd/tool", "group cmd/tool/deep/er"),
			under("app", "app#F"),
			under("group cmd/tool", "deep", "tool", "tool2"),
		),
	)
}

@(test)
test_show_an_expanded_package_shows_its_declarations :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// The package app expanded: its types, interfaces, and functions are
	// visible, and their methods are represented by the type or interface.
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, true, "app")
	s := show(&g, expanded)
	defer shown_destroy(&s)
	expect_shown(
		t,
		&g,
		s,
		{
			"group .",
			"group sub/dir",
			"group external",
			"app",
			"app#Run",
			"app#Server",
			"app#Store",
			"app/sub/dir",
			"ext",
		},
		joined(
			under("app#Server", "app#Server.Start"),
			under("app#Store", "app#Store.Get"),
			under("app/sub/dir", ..DIR_DECLARATIONS),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)

	// The type Server expanded too: its method is visible.
	set_expansion(t, &g, expanded, true, "app#Server")
	typed := show(&g, expanded)
	defer shown_destroy(&typed)
	expect_shown(
		t,
		&g,
		typed,
		{
			"group .",
			"group sub/dir",
			"group external",
			"app",
			"app#Run",
			"app#Server",
			"app#Server.Start",
			"app#Store",
			"app/sub/dir",
			"ext",
		},
		joined(
			under("app#Store", "app#Store.Get"),
			under("app/sub/dir", ..DIR_DECLARATIONS),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)

	// An external package expands like a module package.
	set_expansion(t, &g, expanded, true, "ext")
	external := show(&g, expanded)
	defer shown_destroy(&external)
	expect_shown(
		t,
		&g,
		external,
		{
			"group .",
			"group sub/dir",
			"group external",
			"app",
			"app#Run",
			"app#Server",
			"app#Server.Start",
			"app#Store",
			"app/sub/dir",
			"ext",
			"ext#Client",
		},
		joined(
			under("app#Store", "app#Store.Get"),
			under("app/sub/dir", ..DIR_DECLARATIONS),
			under("ext#Client", "ext#Client.Do"),
		),
	)
}

@(test)
test_show_a_hidden_box_is_expanded_in_vain :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// The type Server is expanded, but its package is not, so neither the type
	// nor its method is visible: both are represented by the package.
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, true, "app#Server")
	s := show(&g, expanded)
	defer shown_destroy(&s)
	expect_shown(
		t,
		&g,
		s,
		{"group .", "group sub/dir", "group external", "app", "app/sub/dir", "ext"},
		joined(
			under("app", ..APP_DECLARATIONS),
			under("app/sub/dir", ..DIR_DECLARATIONS),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)

	// The package is expanded but its group is not: the group stands for all.
	expanded = default_expansion(&g)
	set_expansion(t, &g, expanded, true, "app", "app#Server")
	set_expansion(t, &g, expanded, false, "group .")
	collapsed := show(&g, expanded)
	defer shown_destroy(&collapsed)
	expect_shown(
		t,
		&g,
		collapsed,
		{"group .", "group external", "ext"},
		joined(
			under_all(
				"group .",
				{"group sub/dir", "app"},
				APP_DECLARATIONS,
				{"app/sub/dir"},
				DIR_DECLARATIONS,
			),
			under("ext", "ext#Client", "ext#Client.Do"),
		),
	)
}

@(test)
test_show_the_extremes_of_an_expansion :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// Everything expanded: every box is visible.
	all := make([dynamic]string, context.temp_allocator)
	for box in 0 ..< box_count(&g) {
		append(&all, box_text(&g, i32(box)))
	}
	expanded := show(&g, uniform_expansion(&g, true))
	defer shown_destroy(&expanded)
	expect_shown(t, &g, expanded, all[:], {})

	// Everything collapsed, and an expansion that covers no box, which counts
	// as collapsed too: only the root groups are visible, and each stands for
	// everything in it. An expansion that covers the first box only expands the
	// module's root group, so its package is visible and its sub-group is not
	// expanded.
	collapsed_hidden := joined(
		under_all(
			"group .",
			{"group sub/dir", "app"},
			APP_DECLARATIONS,
			{"app/sub/dir"},
			DIR_DECLARATIONS,
		),
		under("group external", "ext", "ext#Client", "ext#Client.Do"),
	)
	collapsed := show(&g, uniform_expansion(&g, false))
	defer shown_destroy(&collapsed)
	expect_shown(t, &g, collapsed, {"group .", "group external"}, collapsed_hidden)
	uncovered := show(&g, nil)
	defer shown_destroy(&uncovered)
	expect_shown(t, &g, uncovered, {"group .", "group external"}, collapsed_hidden)
	short := show(&g, []bool{true})
	defer shown_destroy(&short)
	expect_shown(
		t,
		&g,
		short,
		{"group .", "group sub/dir", "group external", "app"},
		joined(
			under("app", ..APP_DECLARATIONS),
			under_all("group sub/dir", {"app/sub/dir"}, DIR_DECLARATIONS),
			under("group external", "ext", "ext#Client", "ext#Client.Do"),
		),
	)
}

// A few expansions of a graph, each a function of the box's number: all
// collapsed, the default, all expanded, and three mixed ones that expand some
// groups, some packages, and some types.
@(private)
Expansion_Pattern :: enum {
	Collapsed,
	Default,
	Expanded,
	Every_Third,
	Even,
	Odd,
}

@(private)
pattern_expansion :: proc(g: ^Graph, pattern: Expansion_Pattern) -> []bool {
	expanded := make([]bool, box_count(g), context.temp_allocator)
	for i in 0 ..< len(expanded) {
		switch pattern {
		case .Collapsed:
			expanded[i] = false
		case .Default:
			expanded[i] = i < len(g.groups)
		case .Expanded:
			expanded[i] = true
		case .Every_Third:
			expanded[i] = i % 3 == 0
		case .Even:
			expanded[i] = i % 2 == 0
		case .Odd:
			expanded[i] = i % 2 == 1
		}
	}
	return expanded
}

// Expects what `show` gives for this expansion to agree with a walk up the
// containers of each box: the box is visible when no container above it is
// collapsed, and the outermost collapsed container is the box that stands for
// it.
@(private)
expect_show_invariants :: proc(
	t: ^testing.T,
	g: ^Graph,
	what: string,
	expanded: []bool,
	loc := #caller_location,
) {
	s := show(g, expanded)
	defer shown_destroy(&s)
	n := box_count(g)
	if !testing.expectf(
		t,
		len(s.visible) == n && len(s.rep) == n,
		"%s: %d visible flags and %d representatives for %d boxes",
		what,
		len(s.visible),
		len(s.rep),
		n,
		loc = loc,
	) {
		return
	}
	for box in 0 ..< n {
		visible, rep := true, i32(box)
		c, steps := container_box(g, i32(box)), 0
		for c >= 0 && steps <= n {
			if !expanded[c] {
				visible, rep = false, c
			}
			c = container_box(g, c)
			steps += 1
		}
		testing.expectf(
			t,
			s.visible[box] == visible && s.rep[box] == rep,
			"%s: box %q is %v and stands for %q, want %v and %q",
			what,
			box_text(g, i32(box)),
			s.visible[box],
			box_text(g, s.rep[box]),
			visible,
			box_text(g, rep),
			loc = loc,
		)
		// A representative is visible and stands for itself, and is the box
		// itself or one above it: never a box below.
		testing.expectf(
			t,
			s.rep[box] >= 0 &&
			int(s.rep[box]) < n &&
			s.visible[s.rep[box]] &&
			s.rep[s.rep[box]] == s.rep[box],
			"%s: the representative %d of box %d is not a visible box",
			what,
			s.rep[box],
			box,
			loc = loc,
		)
	}
}

@(test)
test_show_agrees_with_a_walk_up_the_containers_on_every_fixture :: proc(t: ^testing.T) {
	for rel in ([]string{"valid/all-features.jsonl", "golden/basic.jsonl", "golden/calls.jsonl", "valid/minimal.jsonl"}) {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer destroy(&g)
		for pattern in Expansion_Pattern {
			expect_show_invariants(
				t,
				&g,
				fmt.tprintf("%s, %v", rel, pattern),
				pattern_expansion(&g, pattern),
			)
		}
	}
	for reversed in ([]bool{false, true}) {
		g, ok := nested_graph(t, reversed)
		if !ok {
			continue
		}
		defer destroy(&g)
		for pattern in Expansion_Pattern {
			expect_show_invariants(
				t,
				&g,
				fmt.tprintf("nested, %v", pattern),
				pattern_expansion(&g, pattern),
			)
		}
	}
}

// ---------------------------------------------------------------------------
// Aggregated edges.

// An aggregate as text: its source box, its target box ("?" when it has none),
// its class, and how many edges and sites it holds.
@(private)
aggregate_text :: proc(g: ^Graph, a: Aggregate) -> string {
	target := "?" if a.target < 0 else box_text(g, a.target)
	return fmt.tprintf(
		"%s -> %s %v %d edges %d sites",
		box_text(g, a.source),
		target,
		a.class,
		len(a.edges),
		a.sites,
	)
}

// The member edges of an aggregate as edge_text shows them.
@(private)
member_texts :: proc(g: ^Graph, a: Aggregate) -> []string {
	texts := make([]string, len(a.edges), context.temp_allocator)
	for e, i in a.edges {
		texts[i] = edge_text(g, e)
	}
	return texts
}

// Expects the aggregates, in order, as aggregate_text shows them.
@(private)
expect_aggregates :: proc(
	t: ^testing.T,
	g: ^Graph,
	aggregates: []Aggregate,
	want: []string,
	loc := #caller_location,
) -> bool {
	got := make([]string, len(aggregates), context.temp_allocator)
	for a, i in aggregates {
		got[i] = aggregate_text(g, a)
	}
	return expect_ids(t, "the aggregates", got, want, loc = loc)
}

// The aggregates of one kind under one expansion, in a slice that the caller
// frees with aggregates_destroy.
@(private)
aggregates_under :: proc(
	g: ^Graph,
	expanded: []bool,
	kind: snapshot.Edge_Kind,
) -> (
	aggregates: []Aggregate,
) {
	s := show(g, expanded)
	defer shown_destroy(&s)
	return aggregate(g, s.rep, kind)
}

@(test)
test_aggregate_calls_under_the_default_expansion :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	aggregates := aggregates_under(&g, default_expansion(&g), .Calls)
	defer aggregates_destroy(aggregates)

	// Every declaration is represented by its package. The calls between the
	// declarations of app stay aggregates of the box app, one for each class;
	// the unresolved edge has no target; and app calls into the other package
	// and into the external one.
	expect_aggregates(
		t,
		&g,
		aggregates,
		{
			"app -> ? Unresolved 1 edges 2 sites",
			"app -> app Concrete 1 edges 1 sites",
			"app -> app Interface 1 edges 1 sites",
			"app -> app/sub/dir Concrete 2 edges 2 sites",
			"app -> ext Concrete 1 edges 1 sites",
		},
	)
	if len(aggregates) != 5 {
		return
	}
	// The unresolved aggregate has no target, and the others name their boxes.
	testing.expect_value(t, aggregates[0].target, i32(-1))
	testing.expect_value(t, aggregates[1].source, box_of_id(&g, "app"))
	testing.expect_value(t, aggregates[1].target, box_of_id(&g, "app"))
	testing.expect_value(t, aggregates[3].target, box_of_id(&g, "app/sub/dir"))
	for a in aggregates {
		testing.expect_value(t, a.kind, snapshot.Edge_Kind.Calls)
	}
	// The member edges, in edge order: the call from the package comes first.
	expect_ids(t, "members", member_texts(&g, aggregates[0]), {"calls app#Run -> ?"})
	expect_ids(
		t,
		"members",
		member_texts(&g, aggregates[1]),
		{"calls app#Run -> app#Server.Start"},
	)
	expect_ids(t, "members", member_texts(&g, aggregates[2]), {"calls app#Run -> app#Store.Get"})
	expect_ids(
		t,
		"members",
		member_texts(&g, aggregates[3]),
		{"calls app -> app/sub/dir#Load", "calls app#Run -> app/sub/dir#Load"},
	)
	expect_ids(
		t,
		"members",
		member_texts(&g, aggregates[4]),
		{"calls app#Server.Start -> ext#Client.Do"},
	)
}

@(test)
test_aggregate_imports_under_the_default_expansion_are_the_imports_edges :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	aggregates := aggregates_under(&g, default_expansion(&g), .Imports)
	defer aggregates_destroy(aggregates)
	expect_aggregates(
		t,
		&g,
		aggregates,
		{
			"app -> app/sub/dir Concrete 1 edges 3 sites",
			"app -> ext Concrete 1 edges 2 sites",
			"app/sub/dir -> ext Concrete 1 edges 1 sites",
		},
	)
	if len(aggregates) == 3 {
		expect_ids(t, "members", member_texts(&g, aggregates[0]), {"imports app -> app/sub/dir"})
		expect_ids(t, "members", member_texts(&g, aggregates[1]), {"imports app -> ext"})
		expect_ids(t, "members", member_texts(&g, aggregates[2]), {"imports app/sub/dir -> ext"})
	}

	// On every fixture, the imports aggregates under the default expansion are
	// the imports edges, one each and in the order of the edges: each
	// aggregate's one member is the edge between its boxes.
	for rel in ([]string{"golden/basic.jsonl", "golden/calls.jsonl", "valid/minimal.jsonl"}) {
		h, loaded := load_fixture(t, rel)
		if !loaded {
			continue
		}
		defer destroy(&h)
		list := aggregates_under(&h, default_expansion(&h), .Imports)
		defer aggregates_destroy(list)
		if !testing.expectf(
			t,
			len(list) == h.counts.edges[.Imports],
			"%s: %d imports aggregates for %d imports edges",
			rel,
			len(list),
			h.counts.edges[.Imports],
		) {
			continue
		}
		next := 0
		for edge, e in h.snap.edges {
			if edge.kind != .Imports {
				continue
			}
			a := list[next]
			next += 1
			testing.expectf(
				t,
				len(a.edges) == 1 &&
				a.edges[0] == i32(e) &&
				a.class == .Concrete &&
				box_of_node(&h, edge.source) == a.source &&
				box_of_node(&h, edge.target) == a.target &&
				len(edge.sites) == a.sites,
				"%s: %s is not the edge %s",
				rel,
				aggregate_text(&h, a),
				edge_text(&h, i32(e)),
			)
		}
	}
}

@(test)
test_aggregate_under_a_collapsed_root_group_keeps_the_relationships_inside_it :: proc(
	t: ^testing.T,
) {
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, false, "group .")

	// The module is one box, so the calls that stay in it are self aggregates:
	// they are kept, and the box has the class of each of them. Its call into
	// the external package is the one that leaves it.
	calls := aggregates_under(&g, expanded, .Calls)
	defer aggregates_destroy(calls)
	expect_aggregates(
		t,
		&g,
		calls,
		{
			"group . -> ? Unresolved 1 edges 2 sites",
			"group . -> group . Concrete 3 edges 3 sites",
			"group . -> group . Interface 1 edges 1 sites",
			"group . -> ext Concrete 1 edges 1 sites",
		},
	)
	if len(calls) == 4 {
		expect_ids(
			t,
			"members",
			member_texts(&g, calls[1]),
			{
				"calls app -> app/sub/dir#Load",
				"calls app#Run -> app#Server.Start",
				"calls app#Run -> app/sub/dir#Load",
			},
		)
	}

	// The imports between the module's packages are one self aggregate, and the
	// two imports of the external package are one aggregate with two edges.
	imports := aggregates_under(&g, expanded, .Imports)
	defer aggregates_destroy(imports)
	expect_aggregates(
		t,
		&g,
		imports,
		{"group . -> group . Concrete 1 edges 3 sites", "group . -> ext Concrete 2 edges 3 sites"},
	)

	// With the external group collapsed too, the whole snapshot is two boxes.
	set_expansion(t, &g, expanded, false, "group external")
	both := aggregates_under(&g, expanded, .Calls)
	defer aggregates_destroy(both)
	expect_aggregates(
		t,
		&g,
		both,
		{
			"group . -> ? Unresolved 1 edges 2 sites",
			"group . -> group . Concrete 3 edges 3 sites",
			"group . -> group . Interface 1 edges 1 sites",
			"group . -> group external Concrete 1 edges 1 sites",
		},
	)
}

@(test)
test_aggregate_the_calls_fixture_with_the_package_collapsed_and_expanded :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)

	// The default expansion: every declaration of the package calls is
	// represented by it, and so is every declaration of other and of each
	// external package by its package.
	collapsed := aggregates_under(&g, default_expansion(&g), .Calls)
	defer aggregates_destroy(collapsed)
	expect_aggregates(
		t,
		&g,
		collapsed,
		{
			CALLS + " -> ? Unresolved 6 edges 11 sites",
			CALLS + " -> " + CALLS + " Concrete 11 edges 18 sites",
			CALLS + " -> " + CALLS + " Interface 4 edges 8 sites",
			CALLS + " -> " + CALLS + "/other Concrete 1 edges 1 sites",
			CALLS + " -> " + CALLS + "/other Interface 1 edges 1 sites",
			CALLS + " -> go:example.com/dep Concrete 1 edges 1 sites",
			CALLS + " -> go:fmt Concrete 1 edges 1 sites",
			CALLS + " -> go:io Interface 2 edges 2 sites",
			CALLS + " -> go:strings Concrete 1 edges 1 sites",
			CALLS + "/other -> " + CALLS + "/other Concrete 1 edges 1 sites",
		},
	)

	// The package calls expanded: its functions, types, and interfaces are
	// boxes, and their methods are represented by their type or interface. The
	// calls of a function to several methods of one type are one aggregate.
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, true, CALLS)
	opened := aggregates_under(&g, expanded, .Calls)
	defer aggregates_destroy(opened)
	expect_aggregates(
		t,
		&g,
		opened,
		{
			CALLS + " -> ? Unresolved 1 edges 1 sites",
			CALLS + " -> " + CALLS + "#compute Concrete 1 edges 2 sites",
			CALLS + "#ConcreteCalls -> " + CALLS + "#T Concrete 3 edges 6 sites",
			CALLS + "#ConcreteCalls -> " + CALLS + "#Target Concrete 1 edges 1 sites",
			CALLS + "#Constrained -> " + CALLS + "#Shape Interface 1 edges 1 sites",
			CALLS + "#DeferAndGo -> " + CALLS + "#Target Concrete 1 edges 2 sites",
			CALLS + "#ExternalCalls -> go:example.com/dep Concrete 1 edges 1 sites",
			CALLS + "#ExternalCalls -> go:fmt Concrete 1 edges 1 sites",
			CALLS + "#ExternalCalls -> go:io Interface 2 edges 2 sites",
			CALLS + "#ExternalCalls -> go:strings Concrete 1 edges 1 sites",
			CALLS + "#GenericCalls -> " + CALLS + "#Generic Concrete 1 edges 2 sites",
			CALLS + "#GenericCalls -> " + CALLS + "#Getter Interface 1 edges 1 sites",
			CALLS + "#GenericCalls -> " + CALLS + "#Stack Concrete 1 edges 1 sites",
			CALLS + "#InPlaceConstraint -> ? Unresolved 1 edges 1 sites",
			CALLS + "#InterfaceCalls -> " + CALLS + "#Named Interface 1 edges 1 sites",
			CALLS + "#InterfaceCalls -> " + CALLS + "#Shape Interface 1 edges 5 sites",
			CALLS + "#Literals -> " + CALLS + "#Target Concrete 1 edges 2 sites",
			CALLS + "#LocalInterface -> ? Unresolved 1 edges 1 sites",
			CALLS + "#MethodValue -> ? Unresolved 1 edges 1 sites",
			CALLS + "#Mixed -> ? Unresolved 1 edges 1 sites",
			CALLS + "#Mixed -> " + CALLS + "/other Concrete 1 edges 1 sites",
			CALLS + "#Mixed -> " + CALLS + "/other Interface 1 edges 1 sites",
			CALLS + "#Unresolved -> ? Unresolved 1 edges 6 sites",
			CALLS + "#Unresolved -> " + CALLS + "#returned Concrete 1 edges 1 sites",
			CALLS + "#init@calls.go -> " + CALLS + "#Target Concrete 1 edges 1 sites",
			CALLS + "/other -> " + CALLS + "/other Concrete 1 edges 1 sites",
		},
	)

	// The member edges of the three calls of ConcreteCalls to the methods of T
	// are those three edges, in edge order.
	for a in opened {
		if box_text(&g, a.source) == CALLS + "#ConcreteCalls" &&
		   box_text(&g, a.target) == CALLS + "#T" {
			expect_ids(
				t,
				"members",
				member_texts(&g, a),
				{
					"calls " + CALLS + "#ConcreteCalls -> " + CALLS + "#T.Pointer",
					"calls " + CALLS + "#ConcreteCalls -> " + CALLS + "#T.ThroughAlias",
					"calls " + CALLS + "#ConcreteCalls -> " + CALLS + "#T.Value",
				},
			)
		}
	}
}

// Every edge of a kind is in exactly one aggregate, and each aggregate holds the
// edges whose boxes are its source and target, in the order the doc comment
// says. Checked against the representatives that `show` gave.
@(private)
expect_aggregate_invariants :: proc(
	t: ^testing.T,
	g: ^Graph,
	what: string,
	expanded: []bool,
	kind: snapshot.Edge_Kind,
	loc := #caller_location,
) {
	s := show(g, expanded)
	defer shown_destroy(&s)
	aggregates := aggregate(g, s.rep, kind)
	defer aggregates_destroy(aggregates)

	seen := make([]int, len(g.snap.edges), context.temp_allocator)
	for a, i in aggregates {
		if i > 0 {
			before := aggregates[i - 1]
			testing.expectf(
				t,
				(before.source < a.source) ||
				(before.source == a.source && before.target < a.target) ||
				(before.source == a.source && before.target == a.target && before.class < a.class),
				"%s: %s comes after %s",
				what,
				aggregate_text(g, a),
				aggregate_text(g, before),
				loc = loc,
			)
		}
		testing.expectf(
			t,
			a.kind == kind &&
			len(a.edges) > 0 &&
			s.visible[a.source] &&
			(a.target == -1 || s.visible[a.target]) &&
			(a.class == .Unresolved) == (a.target == -1),
			"%s: %s is not an aggregate of %v between visible boxes",
			what,
			aggregate_text(g, a),
			kind,
			loc = loc,
		)
		sites := 0
		for e, k in a.edges {
			testing.expectf(
				t,
				k == 0 || a.edges[k - 1] < e,
				"%s: the edges of %s are not ascending",
				what,
				aggregate_text(g, a),
				loc = loc,
			)
			edge := g.snap.edges[e]
			sites += len(edge.sites)
			seen[e] += 1
			target := i32(-1) if edge.target < 0 else s.rep[box_of_node(g, edge.target)]
			testing.expectf(
				t,
				edge.kind == kind &&
				s.rep[box_of_node(g, edge.source)] == a.source &&
				target == a.target &&
				call_class(g, e) == a.class,
				"%s: %s is not a member of %s",
				what,
				edge_text(g, e),
				aggregate_text(g, a),
				loc = loc,
			)
		}
		testing.expectf(
			t,
			sites == a.sites,
			"%s: %s has %d sites, its edges have %d",
			what,
			aggregate_text(g, a),
			a.sites,
			sites,
			loc = loc,
		)
	}
	for edge, e in g.snap.edges {
		want := 1 if edge.kind == kind else 0
		testing.expectf(
			t,
			seen[e] == want,
			"%s: %s is in %d aggregates, want %d",
			what,
			edge_text(g, i32(e)),
			seen[e],
			want,
			loc = loc,
		)
	}
}

@(test)
test_aggregate_holds_every_edge_once_on_every_fixture :: proc(t: ^testing.T) {
	for rel in ([]string{"valid/all-features.jsonl", "golden/basic.jsonl", "golden/calls.jsonl", "valid/minimal.jsonl"}) {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer destroy(&g)
		for pattern in Expansion_Pattern {
			for kind in snapshot.Edge_Kind {
				expect_aggregate_invariants(
					t,
					&g,
					fmt.tprintf("%s, %v, %v", rel, pattern, kind),
					pattern_expansion(&g, pattern),
					kind,
				)
			}
		}
	}
	g, ok := nested_graph(t, false)
	if !ok {
		return
	}
	defer destroy(&g)
	for pattern in Expansion_Pattern {
		for kind in snapshot.Edge_Kind {
			expect_aggregate_invariants(
				t,
				&g,
				fmt.tprintf("nested, %v, %v", pattern, kind),
				pattern_expansion(&g, pattern),
				kind,
			)
		}
	}
}

// ---------------------------------------------------------------------------
// The records in any order.

// One record of the stream of `mixed_graph`.
@(private)
Mixed_Step :: struct {
	op:          enum {
		Package,
		External,
		Declaration,
		External_Declaration,
		Calls,
		Unresolved,
		Imports,
	},
	id, a, b, c: string, // the ID; for a declaration its name, kind, and parent; for an edge, its target in `a`
}

// Three packages in three directories and an external one, with declarations
// of every kind and calls of every class, written in the order of the steps or
// in the opposite order. The reader sorts them, so the graph is the same.
@(private)
mixed_graph :: proc(t: ^testing.T, reversed: bool) -> (g: Graph, ok: bool) {
	steps := []Mixed_Step {
		{op = .Package, id = "a", a = "a"},
		{op = .Package, id = "b", a = "b"},
		{op = .Package, id = "c", a = "c"},
		{op = .External, id = "x"},
		{op = .Declaration, id = "a#F", a = "F", b = "function", c = "a"},
		{op = .Declaration, id = "a#G", a = "G", b = "function", c = "a"},
		{op = .Declaration, id = "a#I", a = "I", b = "interface", c = "a"},
		{op = .Declaration, id = "a#I.M", a = "M", b = "method", c = "a#I"},
		{op = .Declaration, id = "b#H", a = "H", b = "function", c = "b"},
		{op = .Declaration, id = "b#T", a = "T", b = "type", c = "b"},
		{op = .Declaration, id = "b#T.M", a = "M", b = "method", c = "b#T"},
		{op = .Declaration, id = "c#K", a = "K", b = "function", c = "c"},
		{op = .External_Declaration, id = "x#Ext", a = "Ext", b = "function", c = "x"},
		{op = .External_Declaration, id = "x#J", a = "J", b = "interface", c = "x"},
		{op = .External_Declaration, id = "x#J.M", a = "M", b = "method", c = "x#J"},
		{op = .Calls, id = "a#F", a = "b#H"},
		{op = .Calls, id = "a#G", a = "b#H"},
		{op = .Calls, id = "a#F", a = "a#I.M"},
		{op = .Calls, id = "a#F", a = "b#T.M"},
		{op = .Calls, id = "b#H", a = "c#K"},
		{op = .Calls, id = "c#K", a = "a#F"},
		{op = .Calls, id = "a#F", a = "x#Ext"},
		{op = .Calls, id = "a#G", a = "x#J.M"},
		{op = .Calls, id = "a", a = "a#F"},
		{op = .Unresolved, id = "a#G"},
		{op = .Unresolved, id = "c#K"},
		{op = .Imports, id = "a", a = "b"},
		{op = .Imports, id = "b", a = "c"},
		{op = .Imports, id = "c", a = "a"},
		{op = .Imports, id = "a", a = "x"},
	}
	s: Stream
	for i in 0 ..< len(steps) {
		step := steps[len(steps) - 1 - i] if reversed else steps[i]
		switch step.op {
		case .Package:
			add_package(&s, step.id, step.a)
		case .External:
			add_external(&s, step.id)
		case .Declaration:
			add_decl(&s, step.id, step.a, step.b, step.c)
		case .External_Declaration:
			add_node(
				&s,
				step.id,
				step.a,
				step.b,
				fmt.tprintf(`,"parent":%q,"external":true`, step.c),
			)
		case .Calls:
			add_calls(&s, step.id, step.a)
		case .Unresolved:
			add_unresolved_call(&s, step.id)
		case .Imports:
			add_imports(&s, step.id, step.a)
		}
	}
	return stream_graph(t, &s)
}

// Every aggregate of every kind, with its member edges, under one expansion, as
// text: the same text for two graphs means the same aggregates.
@(private)
aggregates_listing :: proc(g: ^Graph, expanded: []bool) -> []string {
	list := make([dynamic]string, context.temp_allocator)
	for kind in snapshot.Edge_Kind {
		aggregates := aggregates_under(g, expanded, kind)
		defer aggregates_destroy(aggregates)
		for a in aggregates {
			append(
				&list,
				fmt.tprintf("%v: %s: %q", kind, aggregate_text(g, a), member_texts(g, a)),
			)
		}
	}
	return list[:]
}

@(test)
test_aggregate_does_not_depend_on_the_order_of_the_records :: proc(t: ^testing.T) {
	forward, forward_ok := mixed_graph(t, false)
	if !forward_ok {
		return
	}
	defer destroy(&forward)
	backward, backward_ok := mixed_graph(t, true)
	if !backward_ok {
		return
	}
	defer destroy(&backward)
	if !testing.expect_value(t, box_count(&forward), box_count(&backward)) {
		return
	}

	// Under the default expansion, the module's packages and the external one
	// are boxes and every declaration is represented by its package.
	expect_aggregates_calls := []string {
		"a -> ? Unresolved 1 edges 1 sites",
		"a -> a Concrete 1 edges 1 sites",
		"a -> a Interface 1 edges 1 sites",
		"a -> b Concrete 3 edges 3 sites",
		"a -> x Concrete 1 edges 1 sites",
		"a -> x Interface 1 edges 1 sites",
		"b -> c Concrete 1 edges 1 sites",
		"c -> ? Unresolved 1 edges 1 sites",
		"c -> a Concrete 1 edges 1 sites",
	}
	for g in ([]^Graph{&forward, &backward}) {
		aggregates := aggregates_under(g, default_expansion(g), .Calls)
		defer aggregates_destroy(aggregates)
		expect_aggregates(t, g, aggregates, expect_aggregates_calls)
	}

	for pattern in Expansion_Pattern {
		first := aggregates_listing(&forward, pattern_expansion(&forward, pattern))
		second := aggregates_listing(&backward, pattern_expansion(&backward, pattern))
		expect_ids(t, fmt.tprintf("the aggregates under %v", pattern), second, first)
		testing.expectf(t, len(first) > 0, "no aggregate under %v", pattern)
	}
}

@(test)
test_aggregate_of_a_snapshot_without_edges_is_empty :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "valid/minimal.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	for kind in snapshot.Edge_Kind {
		aggregates := aggregates_under(&g, nil, kind)
		testing.expect_value(t, len(aggregates), 0)
		aggregates_destroy(aggregates)
	}
}

// ---------------------------------------------------------------------------
// Walks over aggregates.

// Walks the aggregates from the boxes that `starts` name (a node's ID, or
// "group <path>") and expects the boxes that `want` lists as "<box>@<distance>",
// in that order.
@(private)
expect_box_walk :: proc(
	t: ^testing.T,
	g: ^Graph,
	aggregates: []Aggregate,
	starts: []string,
	direction: Direction,
	hops: int,
	want: []string,
	loc := #caller_location,
) -> bool {
	boxes := make([]i32, len(starts), context.temp_allocator)
	for text, i in starts {
		boxes[i] = box_of_text(g, text)
		if !testing.expectf(t, boxes[i] >= 0, "no box %q", text, loc = loc) {
			return false
		}
	}
	reached := aggregate_neighborhood(aggregates, box_count(g), boxes, direction, hops)
	defer delete(reached)
	got := make([]string, len(reached), context.temp_allocator)
	for r, i in reached {
		got[i] = fmt.tprintf("%s@%d", box_text(g, r.node), r.distance)
	}
	return expect_ids(
		t,
		fmt.tprintf("%v within %d hops of %q", direction, hops, starts),
		got,
		want,
		loc = loc,
	)
}

@(test)
test_aggregate_neighborhood_walks_the_aggregated_calls_of_a_fixture :: proc(t: ^testing.T) {
	g, ok := load_fixture(t, "golden/calls.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, true, CALLS)
	aggregates := aggregates_under(&g, expanded, .Calls)
	defer aggregates_destroy(aggregates)

	// What a function calls: each box once, however many aggregates (one for
	// each class) lead to it, in the order of the boxes.
	expect_box_walk(
		t,
		&g,
		aggregates,
		{CALLS + "#ExternalCalls"},
		.Out,
		1,
		{"go:example.com/dep@1", "go:fmt@1", "go:io@1", "go:strings@1"},
	)
	expect_box_walk(
		t,
		&g,
		aggregates,
		{CALLS + "#ConcreteCalls"},
		.Out,
		5,
		{CALLS + "#T@1", CALLS + "#Target@1"},
	)
	// Mixed makes three aggregates: an unresolved one, which leads nowhere, and
	// two to the package other, which is one box. Other calls itself, which
	// changes nothing.
	expect_box_walk(t, &g, aggregates, {CALLS + "#Mixed"}, .Out, 1, {CALLS + "/other@1"})
	expect_box_walk(t, &g, aggregates, {CALLS + "#Mixed"}, .Out, 4, {CALLS + "/other@1"})
	expect_box_walk(t, &g, aggregates, {CALLS + "/other"}, .Out, 4, {})
	expect_box_walk(t, &g, aggregates, {CALLS + "#MethodValue"}, .Out, 4, {})

	// Who calls: in the order of the boxes, by distance.
	expect_box_walk(
		t,
		&g,
		aggregates,
		{CALLS + "#Target"},
		.In,
		1,
		{
			CALLS + "#ConcreteCalls@1",
			CALLS + "#DeferAndGo@1",
			CALLS + "#Literals@1",
			CALLS + "#init@calls.go@1",
		},
	)
	expect_box_walk(t, &g, aggregates, {CALLS + "/other"}, .In, 3, {CALLS + "#Mixed@1"})
	expect_box_walk(t, &g, aggregates, {"go:io"}, .In, 3, {CALLS + "#ExternalCalls@1"})
	expect_box_walk(t, &g, aggregates, {CALLS + "#compute"}, .In, 3, {CALLS + "@1"})
	expect_box_walk(t, &g, aggregates, {CALLS}, .In, 3, {})

	// No hops reach nothing.
	expect_box_walk(t, &g, aggregates, {CALLS + "#Mixed"}, .Out, 0, {})
	expect_box_walk(t, &g, aggregates, {CALLS + "#Mixed"}, .Out, -2, {})
}

@(test)
test_aggregate_neighborhood_follows_a_chain_through_the_boxes_that_are_visible :: proc(
	t: ^testing.T,
) {
	// The package app and its type Server are expanded: Run calls the method
	// of Server, which calls the external method, so the walk goes from the
	// function to the type and from the type to the external package.
	g, ok := load_fixture(t, "valid/all-features.jsonl")
	if !ok {
		return
	}
	defer destroy(&g)
	expanded := default_expansion(&g)
	set_expansion(t, &g, expanded, true, "app")
	aggregates := aggregates_under(&g, expanded, .Calls)
	defer aggregates_destroy(aggregates)

	expect_box_walk(
		t,
		&g,
		aggregates,
		{"app#Run"},
		.Out,
		1,
		{"app#Server@1", "app#Store@1", "app/sub/dir@1"},
	)
	expect_box_walk(
		t,
		&g,
		aggregates,
		{"app#Run"},
		.Out,
		2,
		{"app#Server@1", "app#Store@1", "app/sub/dir@1", "ext@2"},
	)
	expect_box_walk(
		t,
		&g,
		aggregates,
		{"app#Run"},
		.Out,
		9,
		{"app#Server@1", "app#Store@1", "app/sub/dir@1", "ext@2"},
	)
	expect_box_walk(t, &g, aggregates, {"ext"}, .In, 1, {"app#Server@1"})
	expect_box_walk(t, &g, aggregates, {"ext"}, .In, 2, {"app#Server@1", "app#Run@2"})
	expect_box_walk(t, &g, aggregates, {"ext"}, .In, 9, {"app#Server@1", "app#Run@2"})

	// Several starts: a box is reached from the nearest of them, and a start
	// is never in the result, even when another start leads to it.
	expect_box_walk(
		t,
		&g,
		aggregates,
		{"app#Run", "app#Server"},
		.Out,
		1,
		{"app#Store@1", "app/sub/dir@1", "ext@1"},
	)
	expect_box_walk(
		t,
		&g,
		aggregates,
		{"app#Run", "app#Server"},
		.Out,
		2,
		{"app#Store@1", "app/sub/dir@1", "ext@1"},
	)
	expect_box_walk(
		t,
		&g,
		aggregates,
		{"app#Run", "app#Run"},
		.Out,
		1,
		{"app#Server@1", "app#Store@1", "app/sub/dir@1"},
	)
}

@(test)
test_aggregate_neighborhood_leaves_out_the_starts_on_a_cycle :: proc(t: ^testing.T) {
	// a calls b, b calls c, c calls a, and a calls itself and makes an
	// unresolved call. The packages are the boxes.
	s: Stream
	for id in ([]string{"a", "b", "c"}) {
		add_package(&s, id, id)
		add_decl(&s, fmt.tprintf("%s#F", id), "F", "function", id)
	}
	add_calls(&s, "a#F", "b#F")
	add_calls(&s, "b#F", "c#F")
	add_calls(&s, "c#F", "a#F")
	add_calls(&s, "a#F", "a#F")
	add_unresolved_call(&s, "a#F")
	g, ok := stream_graph(t, &s)
	if !ok {
		return
	}
	defer destroy(&g)
	aggregates := aggregates_under(&g, default_expansion(&g), .Calls)
	defer aggregates_destroy(aggregates)
	expect_aggregates(
		t,
		&g,
		aggregates,
		{
			"a -> ? Unresolved 1 edges 1 sites",
			"a -> a Concrete 1 edges 1 sites",
			"a -> b Concrete 1 edges 1 sites",
			"b -> c Concrete 1 edges 1 sites",
			"c -> a Concrete 1 edges 1 sites",
		},
	)

	expect_box_walk(t, &g, aggregates, {"a"}, .Out, 1, {"b@1"})
	expect_box_walk(t, &g, aggregates, {"a"}, .Out, 2, {"b@1", "c@2"})
	expect_box_walk(t, &g, aggregates, {"a"}, .Out, 100, {"b@1", "c@2"})
	expect_box_walk(t, &g, aggregates, {"a"}, .In, 1, {"c@1"})
	expect_box_walk(t, &g, aggregates, {"a"}, .In, 5, {"c@1", "b@2"})
	expect_box_walk(t, &g, aggregates, {"b"}, .Out, 5, {"c@1", "a@2"})
	// The starts are not in the result, whichever leads to the other.
	expect_box_walk(t, &g, aggregates, {"a", "b"}, .Out, 5, {"c@1"})
	expect_box_walk(t, &g, aggregates, {"a", "b"}, .In, 5, {"c@1"})
	expect_box_walk(t, &g, aggregates, {"a", "b", "c"}, .Out, 5, {})
	expect_box_walk(t, &g, aggregates, {"a", "a"}, .Out, 1, {"b@1"})

	// Boxes that are not boxes, and no aggregates, reach nothing.
	boxes := box_count(&g)
	for start in ([]i32{-1, i32(boxes), max(i32), min(i32)}) {
		reached := aggregate_neighborhood(aggregates, boxes, {start}, .Out, 3)
		testing.expectf(t, len(reached) == 0, "box %d reached %d boxes", start, len(reached))
		delete(reached)
	}
	reached := aggregate_neighborhood(nil, boxes, {box_of_id(&g, "a")}, .Out, 3)
	testing.expect_value(t, len(reached), 0)
	delete(reached)
	reached = aggregate_neighborhood(aggregates, boxes, nil, .Out, 3)
	testing.expect_value(t, len(reached), 0)
	delete(reached)
	reached = aggregate_neighborhood(aggregates, 0, {0}, .In, 3)
	testing.expect_value(t, len(reached), 0)
	delete(reached)
}

// Expects that, from every package of the graph, a walk over the imports
// aggregates of the default expansion reaches what a walk over the imports edges
// does (`neighborhood`), with the same distances and in the same order: under
// that expansion the packages are the boxes and the aggregates are the edges.
@(private)
expect_import_walks_agree :: proc(
	t: ^testing.T,
	g: ^Graph,
	what: string,
	hops: int,
	loc := #caller_location,
) {
	aggregates := aggregates_under(g, default_expansion(g), .Imports)
	defer aggregates_destroy(aggregates)
	imports := bit_set[snapshot.Edge_Kind]{.Imports}
	for node, i in g.snap.nodes {
		if node.kind != .Package {
			continue
		}
		for direction in Direction {
			want := neighborhood(g, i32(i), direction, hops, imports)
			defer delete(want)
			got := aggregate_neighborhood(
				aggregates,
				box_count(g),
				{box_of_node(g, i32(i))},
				direction,
				hops,
			)
			defer delete(got)
			agree := len(got) == len(want)
			for k in 0 ..< min(len(got), len(want)) {
				agree &&=
					got[k].node == box_of_node(g, want[k].node) &&
					got[k].distance == want[k].distance
			}
			if !testing.expectf(
				t,
				agree,
				"%s: %v within %d hops of %q reaches %d boxes, the edges reach %d",
				what,
				direction,
				hops,
				node.id,
				len(got),
				len(want),
				loc = loc,
			) {
				return
			}
		}
	}
}

@(test)
test_aggregate_neighborhood_of_the_default_imports_is_the_neighborhood_of_the_edges :: proc(
	t: ^testing.T,
) {
	for rel in ([]string{"valid/all-features.jsonl", "golden/basic.jsonl", "golden/calls.jsonl", "valid/minimal.jsonl"}) {
		g, ok := load_fixture(t, rel)
		if !ok {
			continue
		}
		defer destroy(&g)
		for hops in 0 ..= 4 {
			expect_import_walks_agree(t, &g, rel, hops)
		}
	}
	g, ok := nested_graph(t, false)
	if !ok {
		return
	}
	defer destroy(&g)
	for hops in 0 ..= 3 {
		expect_import_walks_agree(t, &g, "nested", hops)
	}
}

// ---------------------------------------------------------------------------
// The real snapshots.

// What design Phase 3 measured on a real snapshot (docs/initial-plan.md,
// section 9, Phase 3 Results): its calls edges by class. The snapshots are not
// in the repository, and the test of them is skipped when YGGDRA_REAL_SNAPSHOTS
// is not set (graph_test.odin).
@(private)
Real_Calls :: struct {
	file:                                              string,
	concrete_calls, interface_calls, unresolved_calls: int,
}

@(test)
test_the_call_classes_and_aggregates_of_the_real_snapshots :: proc(t: ^testing.T) {
	dir, set := os.lookup_env(REAL_SNAPSHOTS_ENV, context.temp_allocator)
	if !set || dir == "" {
		log.infof("%s is not set: the test of the real snapshots is skipped", REAL_SNAPSHOTS_ENV)
		return
	}
	testing.set_fail_timeout(t, 120 * time.Second)

	real_snapshots := []Real_Calls {
		{"x-tools-v0.52.0.jsonl", 14122, 1158, 434},
		{"modernc-sqlite-v1.61.1.jsonl", 26159, 63, 368},
	}
	for want in real_snapshots {
		path := strings.concatenate({dir, "/", want.file})
		defer delete(path)
		snap, err, file_err, read_ok := snapshot.load_file(path)
		if !testing.expectf(
			t,
			read_ok,
			"%s: line %d: %s: %s (file error %v)",
			path,
			err.line,
			snapshot.rule_name(err.rule),
			err.message,
			file_err,
		) {
			continue
		}
		g := build(snap)
		defer destroy(&g)

		// The classes of the calls edges, and every imports edge is concrete.
		counts: [Call_Class]int
		for edge, e in g.snap.edges {
			class := call_class(&g, i32(e))
			if edge.kind == .Calls {
				counts[class] += 1
			} else if class != .Concrete {
				testing.expectf(t, false, "%s: %s is %v", want.file, edge_text(&g, i32(e)), class)
			}
		}
		testing.expect_value(t, counts[.Concrete], want.concrete_calls)
		testing.expect_value(t, counts[.Interface], want.interface_calls)
		testing.expect_value(t, counts[.Unresolved], want.unresolved_calls)

		// The aggregates under the three extremes: only the root groups (two),
		// the default, and everything.
		for pattern in ([]Expansion_Pattern{.Collapsed, .Default, .Expanded}) {
			expanded := pattern_expansion(&g, pattern)
			start := time.tick_now()
			s := show(&g, expanded)
			shown := time.tick_since(start)
			defer shown_destroy(&s)
			start = time.tick_now()
			calls := aggregate(&g, s.rep, .Calls)
			imports := aggregate(&g, s.rep, .Imports)
			aggregated := time.tick_since(start)
			defer aggregates_destroy(calls)
			defer aggregates_destroy(imports)
			log.infof(
				"%s, %v: %d boxes, show %v; %d calls and %d imports aggregates in %v",
				want.file,
				pattern,
				box_count(&g),
				shown,
				len(calls),
				len(imports),
				aggregated,
			)

			by_class: [Call_Class]int
			members := 0
			for a in calls {
				by_class[a.class] += len(a.edges)
				members += len(a.edges)
			}
			testing.expect_value(t, members, g.counts.edges[.Calls])
			testing.expect_value(t, by_class[.Concrete], want.concrete_calls)
			testing.expect_value(t, by_class[.Interface], want.interface_calls)
			testing.expect_value(t, by_class[.Unresolved], want.unresolved_calls)
			switch pattern {
			case .Collapsed:
				// The module and the external group: the module makes calls of
				// each class inside itself and into the external group, and
				// imports of both.
				testing.expectf(t, len(calls) <= 5, "%d aggregates between two boxes", len(calls))
				testing.expectf(
					t,
					len(imports) <= 2,
					"%d aggregates between two boxes",
					len(imports),
				)
			case .Default:
				testing.expect_value(t, len(imports), g.counts.edges[.Imports])
			case .Expanded:
				// Every node is a box, and an edge is the only one between its
				// two boxes, so every edge is an aggregate of its own.
				testing.expect_value(t, len(calls), g.counts.edges[.Calls])
				testing.expect_value(t, len(imports), g.counts.edges[.Imports])
			case .Every_Third, .Even, .Odd:
			}
		}
		for pattern in ([]Expansion_Pattern{.Collapsed, .Default, .Expanded, .Every_Third}) {
			for kind in snapshot.Edge_Kind {
				expect_aggregate_invariants(
					t,
					&g,
					fmt.tprintf("%s, %v, %v", want.file, pattern, kind),
					pattern_expansion(&g, pattern),
					kind,
				)
			}
		}
		expect_import_walks_agree(t, &g, want.file, 2)
	}
}
