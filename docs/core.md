# Core and Viewer

This document defines the rules that an implementation of `core/` follows: what each package is responsible for, how the reader checks a record stream, what the graph and the layout compute, how an analyzer is run, what the command line does, what the viewer shows, and how the scripted runs check it. The record stream itself is defined in [contract.md](contract.md). The commands that build, test, and run the code are in [development.md](development.md#core-and-viewer), and the design with its reasons is in [initial-plan.md](initial-plan.md).

Any change to this document changes the code and its tests in the same change.

## Packages

The table is the rule for what each package imports, and `tools/corecheck` reads it and fails when the code differs ([development.md](development.md#rules-check)).

| Package | Responsibility | Imports | Window libraries |
| --- | --- | --- | --- |
| `core/snapshot` | Reads and validates the record stream, and writes it unchanged | none | none |
| `core/graph` | Indexes, directory groups, import layers, neighbourhoods, and search over a snapshot, and what expanding and collapsing need: the class of a calls edge, the boxes of a view, what an expansion shows, and the edges between the visible boxes, aggregated from the edges of what they hide | `snapshot` | none |
| `core/layout` | Deterministic placement of the groups and of every node, the packages, declarations, and methods, as boxes | `graph` | none |
| `core/plugin` | Runs an analyzer as a child process and enforces its limits | none | none |
| `core/view` | What the viewer knows without a window: the selection and its roles, which boxes are expanded and so shown, the shown kind of edge, the aggregated edges that are drawn and highlighted, what the camera frames, the hops, the project tree (the rows of the expansion), the details, the snapshot rows, the status bar's texts, the search, and click and double-click detection | `graph`, `snapshot` | none |
| `core/renderer` | Camera, picking, labels, and drawing of the boxes that the view shows and of the lines between them, with raylib | `vendor:raylib`, `system:raylib`, `graph`, `layout`, `view` | raylib |
| `core/ui` | The Dear ImGui backend for raylib and the panels | `vendor:raylib`, `third_party/odin-imgui`, `graph`, `renderer`, `snapshot`, `view` | raylib, Dear ImGui |
| `core/yggdra` | The main package: the command line, the analyzer run, the window and its frame loop, and the scripted runs | `vendor:raylib`, `third_party/odin-imgui`, `graph`, `layout`, `plugin`, `renderer`, `snapshot`, `ui`, `view` | raylib, Dear ImGui |

- Every package may import `base:` and `core:` packages, which the table does not list.
- Imports lists every other import of the package's files other than its tests, `foreign import`s included: a package of `core/` by its directory's name, a collection package by its path, and any other directory of the repository by its path (`third_party/odin-imgui` is the Dear ImGui bindings). The list is exact, so an entry that no such file imports is an error too. A test file may also import what those packages reach through the table, so the tests of `layout` use `snapshot`, which `graph` imports.
- Window libraries are the ones that a package reaches through its imports and theirs: raylib (`vendor:raylib`, `system:raylib`, and the packages below `vendor:raylib/`) and Dear ImGui. The column must agree with the Imports. A package whose window libraries are none is headless, and its tests need no display.
- Nothing imports `core/yggdra`, the main package, which Odin itself would allow. Odin refuses an import cycle, so the check has no rule for cycles between packages.
- The core knows no language, no analyzer flag or exit status, and no ID scheme. It compares IDs bytewise and never reads one. The one name in the core that belongs to an analyzer is the default file name `go-analyzer` (`DEFAULT_ANALYZER_NAME` in `core/yggdra/cli.odin`).
- A snapshot is untrusted input. So that no input can overflow the stack, no procedure in a file of `core/` other than a test calls itself, directly or through other procedures of its package, unless the recursion table below lists it with what bounds its depth, and `tools/corecheck` fails on a cycle that the table does not list and on a listed name that is in no cycle. Code that follows containment, directories, or imports uses a work list. The check follows a call by name, so a call through a procedure value (a callback, a field, or a constant that renames a procedure) is not seen, and a name that a procedure declares itself (a variable, a constant, a parameter or result of a procedure literal, a loop or type-switch variable, or a polymorphic name) hides the procedure of that name in the whole of that procedure, also in blocks that do not see the declaration. The names of the fields and members of local types, and of the parameters of a procedure type, hide nothing. A procedure that an attribute whose key begins with `deferred_` names, such as `@(deferred_out)` or `@(deferred_none)`, counts as called by the procedure that carries the attribute. A call into another package cannot lead back, since Odin refuses import cycles.
- Nothing imports `vendor:raylib/rlgl`, which does not link under nixpkgs' Odin. `core/renderer/rlgl.odin` declares the `rlgl` procedures that are used ([development.md](development.md#raylib-under-nix)). The check refuses that import anywhere in `core/`.
- Text from a snapshot never reaches Dear ImGui as a format string. Nothing in `core/`, tests included, refers to a procedure of the bindings that has a `#c_vararg` parameter, such as `Text` or `SetTooltip`, whether it calls it or not, and `tools/corecheck` reads those procedures from the bindings' source and fails on a reference. The `*Unformatted` procedures take the text as it is, and `core/ui` uses them. The optional `format` parameters of the numeric widgets are not covered, and `core/` uses none. That such text is never the label of a widget either, where a `##` in it would hide the rest of it (`core/ui/rows.odin`), is not checked.
- Tests live next to the code. A test of a headless package reads the fixtures in `fixtures/snapshots` through `#directory`, so it runs from any working directory, which no check covers. Nothing in `core/`, tests included, changes the working directory, the environment, the signal handlers, the file mode mask, or the locale, because `odin test` runs tests in parallel and the program installs no signal handler, and `tools/corecheck` fails on a reference to a procedure that does ([the list](../tools/corecheck/references.odin)).
- Both reference rules, the format strings and the process-wide state, see a procedure of an import only as `<import>.<name>`, so `tools/corecheck` refuses a `using` of an import anywhere in `core/`. It reads a local that has an import's name as that import, which is a finding and never a miss. It follows a constant that renames a procedure, in the bindings or in the standard library, only where the list in `references.odin` names the renaming (such as `os.chdir` and `posix.setlocale`); the bindings have no such constant today.

The recursion table lists, by package, the procedures that may recurse and what bounds their depth, and a nested procedure is written after its parents, as `outer.inner`.

| Package | Procedures | What bounds the depth |
| --- | --- | --- |
| `core/snapshot` | `parse_value`, `parse_object`, `parse_array` | `enter` fails beyond `max_depth`, which the reader sets to the nesting limit, and the reader checks a line's nesting before it parses the line ([Checks](#checks)); `test_json_bounds_its_recursion` pins the bound |

## The Reader

`core/snapshot` turns bytes into a `Snapshot` or into the first violation. Its entry points are `read(data, limits)`, `load_file(path, limits)`, `write_file(path, data)`, and `destroy`.

### Checks

The reader stops at the first violation and reports its 1-based line and the name of the rule ([contract.md](contract.md#validation)). For one line it checks, in this order:

1. The stream size (the bytes through the end of the line, its line feed included), the record count, and the line length, against the [limits](contract.md#limits).
2. That the line ends in a line feed (`truncated`), that it is not empty, that it is UTF-8, and that arrays and objects nest no deeper than the limit, counted outside strings. All of this comes before the line is parsed, so a hostile line never reaches the parser.
3. The JSON syntax (`invalid-json`), then repeated keys (`duplicate-key`).
4. The record rules: the record type, the order of the records, the keys, the types, and the values.

Some checks need more than one line: every `parent` is checked after the last node, the counts in `complete` against the records, and a stream that ends without `complete` is `truncated` where it ends.

The reader has a JSON parser of its own, because `core:encoding/json` accepts what RFC 8259 forbids (trailing commas, leading zeros, raw control characters), turns a lone surrogate escape into U+FFFD, wraps an integer beyond 64 bits, and reports a repeated key only as an opaque error.

### Choices

Where [contract.md](contract.md) leaves the rule open, the reader decides as follows. Each choice is pinned by a test.

| Input | Result |
| --- | --- |
| A record whose `type` is missing, is not a string, or is not one of the five names | `unknown-record-type`, and `missing-header` on line 1 |
| A line that is valid JSON but not an object | `invalid-json` |
| An empty stream | `truncated` on line 1 |
| A carriage return before the line feed | JSON whitespace |
| A raw control character, NUL included, inside a JSON string | `invalid-json` |
| `\u0000` or a lone surrogate escape in a string | `invalid-string` |
| A string that is invalid after unescaping, whatever its key is | `invalid-string`, before its value is checked |
| `-0`, `1.0`, or `1e0` where an integer is expected | `invalid-integer` |
| A number where a string, boolean, array, or object is expected | `wrong-type` |
| An empty `file` or `dir` | `invalid-path` |
| An empty `parent`, `source`, or `target` | `unknown-reference` |
| An empty `kind`, `certainty`, or `severity` | `invalid-value` |
| An unresolved `imports` edge | `invalid-value`, checked before the presence of `target` |
| An empty key or string value in `header.context` | Accepted |

- For one node, a problem with the parent is `unknown-reference`, then `reference-kind`, then `external-mismatch`. A `duplicate-node` comes before any problem with the parent.
- An error is reported on the line of the record that holds the reference, also when the reader finds it after the last node.
- Any other order of two rules on one line is not specified.

### Result

- The error is `Error{line, rule, message}`. The message is a short constant that names the record and the key (`node: loc.line`) or the limit (`stream size`, `record count`, `line length`, `nesting depth`). The program prints it as `<line>: <rule>: <message>`.
- A snapshot owns one arena, so `destroy` frees everything. Nothing in it points into the bytes that were read.
- The output does not depend on the order of the records within a section. Nodes are sorted by ID, bytewise. `Node.parent` and `Edge.source` are indices into the nodes, and `Edge.target` is `-1` for an unresolved edge. Edges are sorted by (`source`, `kind`, `target`) with an absent target first and `calls` before `imports`, sites by (`file`, `line`, `col`), diagnostics as the contract says, and the keys of `header.context` bytewise.
- The reader assumes that the record count and the stream size keep the number of nodes under 2³¹, which the default limits do.
- `load_file` reads at most `stream_size + 1` bytes. A file over the limit is rejected on the line where it crosses the limit, and a source that never ends is not read to its end.
- `write_file` writes the bytes unchanged to a temporary file `.yggdra-<random>.tmp` in the target's directory and renames it over the target, so a failure leaves no partial file and no temporary file. It does not validate: the caller reads the stream first.

## The Graph

`graph.build(snapshot)` takes over a validated snapshot and builds the indexes once. `destroy` frees the snapshot and every index, which live in one arena.

| Index | Holds |
| --- | --- |
| `children` | The children of every node, by ID |
| `out_edges`, `in_edges` | Edge indices per node. An unresolved edge is only in `out_edges` |
| `imports_out`, `imports_in` | The packages that a package imports and that import it, by ID. Only `imports` edges count |
| `package_of` | The package of every node. A package is its own |
| `groups`, `roots`, `group_of` | The directory groups, their top level, and the group of every package |
| `counts`, `incomplete` | The counts of nodes and edges by kind, of module and external packages, and of error and warning diagnostics, and whether an error diagnostic exists |

- **Directory groups.** A group exists for a directory when a package lies in it or below it. The groups are in pre-order, with the child groups sorted segment by segment (`a/z` before `a-x` before `a.y`), and the external group is last. `roots` is the module's root group, then the external group, each only if it exists. A group without a package and with exactly one child group merges into that child, so a root group may be `a/b`. A group's `label` is its path below its parent group, `.` for the module root, and `external` for the external group. All external packages form that one group, because the contract does not classify them ([initial-plan.md §12](initial-plan.md#12-open-questions-and-risks), question 9).
- **Import layers.** `import_layers` gives each package a layer: 0 for a package that imports nothing and for every external package, otherwise one more than the highest layer among the packages it imports. An import to a package that is on the walk's stack would close a cycle, so it is ignored and counted. The walk uses no recursion.
- **Neighbourhoods.** `neighborhood(start, direction, hops, kinds)` returns the nodes within `hops` edges of `start`, following the edge kinds given, with their shortest distance, sorted by (distance, node index). The start is not in it, and an unresolved edge leads nowhere.
- **Search.** `search(text, limit, kinds)` returns at most `limit` nodes: first those whose name equals the text, then those whose name contains it, then those whose ID contains it, each part in ID order. The comparison folds the case of ASCII letters only and compares every other byte exactly.
- `find_node` is a binary search by ID.

### Call Classes, Boxes, and Aggregated Edges

Expanding and collapsing show a directory group, a package, a type, or an interface either as one box or as the boxes of what it holds. The graph derives what that needs from the snapshot and from an expansion that arrives as plain data (one flag per box), never as a view type. Nothing here reads an ID or a name, depends on the order of the records or on the iteration order of a map, or recurses.

- **Call classes.** `call_class(g, edge)` gives each edge one of three classes from the contract alone: `Unresolved` for an edge that has no target, `Interface` for an edge whose target is a method whose parent is an interface (an interface of the module or an external one), and `Concrete` for every other edge, an `imports` edge included. An interface call does not identify the code that runs. This is the class that the viewer shows apart from concrete and unresolved calls.
- **Boxes.** A box is a directory group or a node, numbered with the groups first, in the order of `groups`, and then the nodes, in the order of the snapshot's nodes: `box_of_group(g, group)` is the group's index and `box_of_node(g, node)` is the number of groups plus the node's index. `box_count`, `box_group`, and `box_node` (the inverse, with `ok`) complete the numbering. `container_box(g, box)` is the box that holds a box: a group's parent group, a package's group, a declaration's package, and a method's type or interface, and -1 for a root group. `can_expand(g, box)` is true for a group and for a node that has children. A package has a box of its own beside its group's.
- **What an expansion shows.** `show(g, expanded)`, with one flag per box, gives per box `visible` and `rep`. A root group is visible. Any other box is visible when its container is visible and expanded, and a box that is not is represented by its nearest visible container; a visible box is its own representative. The viewer starts with every group expanded and every node collapsed, so every group and package is visible, and a declaration or a method is represented by its package. A box that the flags do not cover counts as collapsed. The boxes are placed in passes (groups, packages, declarations, methods), which works because groups are in pre-order and containment is at most three levels deep.
- **Aggregated edges.** `aggregate(g, rep, kind)` takes the representatives of `show` and gives, for the edges of one kind, one aggregate for each (source box, target box, class). `target` is -1 for the unresolved edges of a source, `edges` lists the member edges in edge order, and `sites` is the number of their sites together, so the member edges are the evidence of the line between two boxes. A relationship whose two ends are one box stays an aggregate with the same source and target, and the viewer decides not to draw it. The list is sorted by (source, target, class), with the aggregates that have no target first among those of a source. Every edge of the kind is in exactly one aggregate, and under the default expansion the `imports` aggregates are exactly the `imports` edges, one each.
- **Walks over aggregates.** `aggregate_neighborhood(aggregates, box_count, starts, direction, hops)` walks aggregates as `neighborhood` walks edges: breadth first from one or several boxes, the starts left out of the result, an unresolved aggregate leading nowhere, and an aggregate whose two ends are one box changing nothing. It returns `Reached` values, as `neighborhood` does, but the `node` of one is a box, and they are sorted by (distance, box). Under the default expansion it reaches from a package what `neighborhood` reaches over the `imports` edges.
- A result of `show` or `aggregate` is owned by the caller, who frees it with `shown_destroy` or `aggregates_destroy` and the allocator that made it.

## The Layout

`layout.compute(graph, meaning)` places every group and every node, a package, a type, an interface, a function, and a method, as an axis-aligned box: `has_box` is true for every node, and `Layout.nodes` holds a box for each. It is a deterministic function of the graph's content: no randomness, no map order, no input order. Positions are never stored in a snapshot. The layout knows no expansion state ([the graph's boxes and expansions](#call-classes-boxes-and-aggregated-edges)), so no position depends on one: expanding a container shows its children inside it and moves no box, and collapsing it hides them, and a collapsed box keeps its size.

- **Plane.** The model's x and y span the square [0, 1000] × [0, 1000], and z is up. The renderer maps the model's x and y to raylib's X and Z, and its z to raylib's Y.
- **Treemap.** The root groups tile the square with no padding. A group places its child groups and its packages in the rectangle inside its box, a package its types, interfaces, and functions, and a type or an interface its methods, each by a squarified treemap over items sorted by weight (descending), then groups before packages, then path or ID. A type, an interface, or a function weighs 1 plus its methods, so a method and a function weigh 1. A package of the module weighs 1 plus its declarations and methods. An external package weighs 1 whatever it contains: the analyzer records only the external declarations that a call reaches, and they must not take room from the module, so every group and package box is where it was before they were recorded, and an expanded external package shows its declarations inside a small box. A group weighs the sum of its members.
- **Padding.** A group, a package, a type, or an interface at depth `d` (`group_depth` or `node_depth`, which is the depth of a node's group plus 1 for a package, plus 2 for a type, an interface, or a function, and plus 3 for a method) leaves a padding of 5 × 0.75ᵈ and a header band of 12 × 0.75ᵈ along its minimum-y side for its label, and its children lie in the rest, its inner rectangle. The padding is at most 8 % of the box's smaller side and the header at most 15 % of its height. Each cell is inset by 0.25 on every side, at most 10 % of its smaller side.
- **Heights.** One unit of height is `LEVEL` = 20 model units. The two meanings share the plane exactly and differ only in z:

  | Meaning | View | Height of a box |
  | --- | --- | --- |
  | `Flat` | 2D | At containment depth `d` (a root group 0, a package one deeper than its group, a type, an interface, or a function one deeper than its package, a method one deeper than its type or interface): z from 0.2 d to 0.2 d + 0.2 |
  | `Import_Layer` | 3D | A group lies on the ground (z from 0 to 0.2). A package stands at z from 40 × layer to 40 × layer + 10. A type, an interface, or a function stands on the top of its package and a method on the top of its type or interface, each 5 thick (`DECL_THICKNESS` = 0.25 `LEVEL`), so a declaration does not change its package's import layer |

- `extent` is the root square in x and y and the lowest and highest z of any group or package. Declarations and methods are left out, so the fit of the overview, which the camera and the scripted runs take from it, does not change with them: a declaration or a method can reach above the extent. `hash` is an FNV-1a hash of every node's ID and box, in node order, then the groups' paths and boxes. It does not depend on the order of the records, and the tests use it to check that a layout did not change.
- The constants are exported from `core/layout/layout.odin`. Changing one changes every layout and the hashes in the tests.
- A layout points to nothing in the graph, but its indices are the graph's. Use it only with the graph it was computed for.

## Running an Analyzer

`core/plugin` runs an analyzer as specified in [contract.md](contract.md#process). `plugin.run(argv, options)` starts one process, waits for it, and returns a `Result`.

- **Start.** `argv[0]` must be an absolute path: `PATH` is not searched, a relative path is `Start_Failed` with `Invalid_Path`, and an empty `argv` is `Invalid_Command`. The arguments reach the process unchanged, its standard input is `/dev/null`, and its environment and working directory are the caller's.
- **Reading.** One loop polls both pipes, so a full pipe never blocks the analyzer. At most 50 ms pass between looks at the clock and at the process.
- **Standard output.** It is kept up to `stdout_limit` bytes, which the caller sets to the reader's stream size limit. Exactly the limit is accepted, and one byte more ends the run.
- **Standard error.** The last `stderr_keep` bytes (64 KiB) are kept, and `stderr_dropped` counts the bytes before them.
- **Stop sequence.** When the timeout passes, or standard output passes its limit, or a pipe cannot be read, the process gets SIGTERM. After the grace period it gets SIGKILL. `Result.stopped` says whether SIGTERM was enough.
- **Drain.** After the process exits, the pipes get a drain period to end. A pipe that is still open then is held by a process that the analyzer started.
- **End.** A run ends with the process reaped, within the timeout, the grace period, and the drain period, plus the time a killed process needs to die.
- **Verdict.** `Result.success` means that the process exited with status 0. `exit_code` is the exit status, or the number of the signal that killed the process. The core interprets no exit status other than 0.

| Option | Default |
| --- | --- |
| `timeout` | 600 s |
| `grace` | 10 s, longer than the 5 s that `go/packages` waits before it kills `go list` |
| `drain` | 1 s |
| `stdout_limit` | 1 GiB |
| `stderr_keep` | 64 KiB |

| Outcome | Meaning |
| --- | --- |
| `Exited` | The process exited. `success` and `exit_code` say how |
| `Start_Failed` | Nothing ran. `start_error` says why |
| `Timed_Out` | The timeout passed and the process was stopped |
| `Output_Too_Large` | Standard output passed the limit and the process was stopped |
| `Output_Left_Open` | The process exited, but a pipe stayed open past the drain period |
| `Read_Failed` | A pipe could not be read, or its data could not be stored |

- When several things go wrong, the first of `Timed_Out` and `Output_Too_Large` decides, then `Output_Left_Open`, then `Read_Failed`.
- A run is accepted only when the outcome is `Exited` and `success` is true. The output of every other run is discarded, and no snapshot results.
- `run` blocks the calling thread and has no cancel hook. The core stops an analyzer only when its timeout passes or its standard output passes the limit. The program installs no signal handler, and the check refuses the procedures that would ([Packages](#packages)), so a Ctrl-C in a terminal reaches `yggdra` and the analyzer through the terminal's process group, and not through `yggdra`.
- The Go analyzer stops its own `go` commands on SIGTERM and SIGINT ([go-analyzer.md](go-analyzer.md#exit-status)). SIGKILL cannot be handled, so processes that an analyzer started can outlive it then.
- The analysis runs on the main thread before the window opens, and a failed analysis opens none.

## The Command Line

```text
yggdra open <dir> [flags] [-- <analyzer flags>...]
yggdra scan <dir> --output <file> [flags] [-- <analyzer flags>...]
yggdra view <file> [flags]
yggdra version
yggdra help
```

`yggdra help` (also `-h`, `--help`, and `-help`) prints the usage on stdout and exits 0. The usage text is the reference for the flags and their wording. A bad command line prints one line and the usage on stderr, and exits 2.

| Command | Does |
| --- | --- |
| `open` | Runs the analyzer on `<dir>`, validates its output, and shows the graph. With `--output`, it also saves the stream |
| `scan` | Runs the analyzer, validates its output, and saves the stream. It opens no window |
| `view` | Reads and validates a saved snapshot and shows the graph |
| `version` | Prints `yggdra <version>` and a line feed on stdout, such as `yggdra 0.1.0`, and exits 0. `--version` and `-version` do the same |

- `version`, like `help`, reads nothing after its own word, and prints nothing on stderr. The number is the content of the file `VERSION` at the repository root, read when the program is compiled, so no copy of it exists in the source ([development.md](development.md#version)). The analyzer's version is its own: `go-analyzer -version` ([go-analyzer.md](go-analyzer.md#command-line)).
- The flags are written `--flag value`, `--flag=value`, or `-flag value`. The directory or the file is the one argument without a flag name. The usage lists it as `--path`, because `core:flags` names a positional by its field.
- The command line is split at the first `--` before anything is read. What follows goes to the analyzer unchanged, even a word that looks like one of `yggdra`'s flags, a `-h`, or a second `--`. An empty tail is allowed for `open` and `scan`. `view` refuses a `--`, because it runs no analyzer. The core therefore knows none of the analyzer's flags.
- The analyzer's argv is the analyzer, the words after `--`, and `<dir>` last, made absolute and cleaned, so that it can never be read as a flag.

| Flag | Commands | Meaning |
| --- | --- | --- |
| `--analyzer <path>` | `open`, `scan` | The analyzer to run. A bare name is a file in the working directory |
| `--timeout <seconds>` | `open`, `scan` | Whole seconds, 1 to 86400. The default is 600 |
| `--output <file>` | `scan` (required), `open` | The file for the snapshot, made absolute against the working directory |
| `--frames <n>` | `view`, `open` | Draw `n` ≥ 1 frames, then exit 0. No input reaches the program |
| `--screenshot <file>` | `view`, `open` | Only with `--frames`: write the last frame to this PNG file |
| `--script <name>` | `view`, `open` | Run a [script](#scripted-runs), then exit 0. It needs `--out-dir` and cannot be combined with `--frames` |
| `--out-dir <dir>` | `view`, `open` | Only with `--script`: the directory for its screenshots, created if missing |
| `--width <px>`, `--height <px>` | `view`, `open` | The window's size, 64 to 16384. The defaults are 1280 and 800 |
| `--max-seconds <s>` | `view`, `open` | Stop a run that takes longer, with status 4. The default is 60 for `--frames` and `--script`, and no limit otherwise |
| `--view 2d\|3d` | `view`, `open` | The view at the start. The default is `2d` |
| `--select <ID>` | `view`, `open` | Select the node with this ID and frame the camera on it |

- A flag that the command does not take is refused by name. A path for `--screenshot` or `--out-dir` must not contain a single quote.
- `<dir>` that does not exist or is not a directory is a bad command line (`<dir>: no such directory`, `<dir>: not a directory`), named as the user typed it.

### The Analyzer's Location

- `--analyzer <path>`, made absolute against the working directory, or else `go-analyzer` in the directory of the `yggdra` executable (the real path, with symbolic links resolved). `PATH` and configuration directories are never searched.
- A missing, non-regular, or non-executable analyzer exits 1 before anything runs: `yggdra: the analyzer <path> does not exist|is not a file|is not executable; build it into bin/ next to yggdra, or pass --analyzer <path>`.
- The analyzer runs with the environment of `yggdra`.

### What the Commands Print

Everything goes to stderr, one `yggdra: ...` line each.

1. `yggdra: analyzing <dir>`, as the user typed it, once an analyzer was found.
2. What the analyzer wrote on stderr, the last bytes of it. Control characters other than the line feed and the tab, the C1 controls, and bytes that are not UTF-8 are shown as `?`, because the text can come from the analyzed code and a terminal obeys escape sequences. When earlier bytes were dropped, a first line says how many.
3. Either one failure line and status 1, or `yggdra: <n> nodes, <m> edges, <e> errors, <w> warnings`, with `1` in the singular, and `; the analysis is incomplete` when `e` > 0.

| Failure line (status 1) | Cause |
| --- | --- |
| `cannot start the analyzer <path>: <reason>` | The process did not start |
| `the analyzer did not finish within <n> second(s) and was stopped` | The timeout passed. `had to be killed` when SIGKILL was needed |
| `the analyzer's output exceeded the limit of <n> bytes and it was stopped` | Standard output passed the stream size limit |
| `the analyzer's output stayed open after it exited: a process that it started still holds it` | `Output_Left_Open` |
| `the analyzer's output could not be read` | `Read_Failed` |
| `the analyzer exited with status <n>` | A status other than 0, or the number of the signal |
| `the analyzer's output is invalid: line <L>: <rule>: <message>` | The reader rejected the stream |
| `cannot write <file>: <reason>` | `--output` could not be written |

The way the run ended is reported before the validity of its output, and the output of a failed run is not read.

### Saving

- `scan` and `open --output` write the analyzer's bytes unchanged through `write_file`, after the reader accepted them. An existing file is replaced, and every failure leaves the file as it was. They print `yggdra: wrote <absolute file>`.
- `scan` exits 0 also when the snapshot has error diagnostics. Such a snapshot is valid, and the summary line says that the analysis is incomplete.
- `open` keeps no snapshot unless `--output` is given. When `--output` cannot be written, `open` exits 1 and opens no window.
- `open` checks `--select` against the snapshot before it writes `--output`, so a `--select` that no node has exits 2 and leaves no file.

### Exit Statuses

| Status | Meaning |
| --- | --- |
| 0 | Success |
| 1 | The snapshot (`yggdra: <path>:<line>: <rule>: <message>`, or `cannot read <path>: <reason>`), the window, a screenshot, an output file or directory, or the analysis failed, or the window was closed before a `--frames` or `--script` run ended |
| 2 | A bad command line, including an unknown `--select` ID, an unknown script, and a script that the snapshot cannot run |
| 3 | A check of a script failed (`script: <step> failed: <reason>`) |
| 4 | The watchdog stopped a run that took longer than `--max-seconds` |

## The Viewer

The window has three parts: the left panel (280 px wide), the right panel (320 px), and the status bar (24 px high). The graph view is the rectangle between them. The camera renders to the whole window, and the panels cover its edges. In a window narrower than both panels plus one pixel, the panels shrink in proportion.

### Views

- **2D** shows the `Flat` layout from above through an orthographic camera. **3D** shows the `Import_Layer` layout through a perspective camera that orbits its target, starting at a yaw of 45° and a pitch of 35°, which are fixed so that screenshots compare between runs. Both views draw the same boxes through the same code. The window starts in the view that `--view` names.
- A box is a directory group or a node, in [the graph's numbering of boxes](#call-classes-boxes-and-aggregated-edges): the renderer has one for every group and every node, the groups first, so a box has the same number in the renderer and in the view. Which of them are shown is the view's decision ([What the view decides](#selection)): only the boxes that it shows are drawn, picked, hovered, named, and framed, and a box that it does not show is stood for by the box that holds it. At the start the shown boxes are the directories and the packages, the overview of Phase 2, drawn as it was. An expanded package shows its types, interfaces, and functions as boxes inside its own, and an expanded type or interface its methods, at the places that [the layout](#the-layout) gave them, so no box moves when another expands or collapses. The color of a box says what it is, and none of them is near the role colors (magenta, orange, cyan) or the red of an unresolved call, which a test pins as a distance:

  | Box | Color |
  | --- | --- |
  | Directory | Slate |
  | Package of the module | Green |
  | External package | Khaki |
  | Type | Violet |
  | Interface | Plum |
  | Function | Blue |
  | Method | Slate teal |
  | Type, interface, function, or method of an external package | Light khaki |

- Edges are the aggregated edges of the shown kind ([Selection](#selection)), drawn as lines between the anchors of the boxes at their two ends. An anchor is over the middle of a box, a little above its top. In 2D it is above every box that is shown, and in 3D above the tallest box that is shown on it, so that the lines of an expanded package or type leave over its declarations and its methods. Imports and calls to a function or to a method of a type are solid lines. A call to a method of an interface is a dashed line, at most 64 dashes, moved 7 units sideways so that it never lies on a solid line between the same two boxes. Unresolved calls have no target and so no line: a box whose own or hidden nodes make some has a red cross on a corner of its top, clear of its name. An aggregate whose two ends are one box has no line. The program starts with the kind `imports`, and the switch in the left panel changes it.
- **How the boxes and the lines reach the screen.** The faces of the shown boxes are drawn from a vertex array on the GPU, 36 vertices for each box in the order of the boxes, with one draw call. The array is made again when the view or the meaning changes, and a frame of the same view state (its address, its `version` and `structure_version`), meaning, and number of boxes reuses it. The outlines, lines, dashes, and crosses go straight into rlgl's batch, the outlines every frame, and the segments of the lines, with their colors, are computed once for a view state and a meaning and kept under the same key. The vertices are those of raylib's `DrawCube`, `DrawCubeWires`, and `DrawLine3D`, bit for bit, so a screenshot is the same byte for byte as one drawn by those calls: a test checks them against the order and the values of raylib's. The bit-for-bit equality of the faces' matrix product with the batch's assumes that raylib's `rlMatrixMultiply` is compiled without fused multiply-add, as the x86-64 build is (the screenshot comparisons confirm it there), and an aarch64 build, where GCC fuses by default, has not been checked. This relies on rlgl's default shader and default texture, which the vertex array is drawn with as the batch is, and on drawing the faces, the outlines, and then the lines in that order, because the depth test decides equal depths by it. The first frame that draws a box makes the vertex array, never `renderer_make`, and `renderer_destroy` gives it back before the window closes. When it cannot be made (the GPU gives no vertex array, the default shader lacks the attributes, or the vertices are more than one buffer holds) the renderer logs a warning and draws the faces one box at a time, as raylib draws a cube. `core/renderer/rlgl.odin` declares every rlgl procedure that is used, and nothing imports `vendor:raylib/rlgl`.
- The camera fits the whole layout when the window opens, and again when the view switches. A camera that the user has not moved since its fit follows a resized window. A click in the view selects but does not move the camera. A selection made in a list (search, tree, details) frames the selection: a package with the boxes that its roles highlight, a declaration's package in the kind `imports` and in the kind `calls` the declaration with the boxes that it calls and that call it, a directory with the packages below it that are shown.

### Input

| Input | 2D | 3D |
| --- | --- | --- |
| Left drag | Pan | Orbit, with the pitch kept between 3° and 89° |
| Right or middle drag | Pan | Pan in the ground plane |
| Wheel | Zoom, a factor of 1.1 per step | The same |
| F2, or the 2D and 3D buttons | Switch the view | The same |
| Hover | The box under the pointer gets a white outline, and the status bar names it | The same |
| Click | Select the box under the pointer, or clear the selection when there is none | The same |
| Double-click | Select the box under the pointer, and expand it, or collapse it when it is expanded, if it holds anything | The same |

- A click is a press and a release at most 4 pixels apart. A drag is no click. A double-click is a second click within 0.4 seconds and 4 pixels of the first, the time being the sum of the delta times of the frames between the two releases: a drag between them makes them two single clicks, and the click after a double-click begins a new pair. The first click of a pair selects as a click does, and the second expands or collapses what it picked. Where boxes overlap, the nearest one under the pointer is picked, and the deeper one when two are at the same distance.
- While Dear ImGui wants the pointer (over a panel, or a drag that began there) or the keyboard (a text input is active), the camera ignores them. The wheel over a panel scrolls it and does not zoom the view.
- Escape does not close the window. Closing it with its button ends the run with status 0.

### Selection

A click selects a box that is shown: a package, a directory, or a declaration. The selection gives every box a role:

| Role | Color | Which boxes |
| --- | --- | --- |
| Selected | Magenta, with a white outline | The selected package. For a directory, the directory, the directories below it, and their packages |
| Imports | Orange | The packages that the selection imports, up to the number of hops |
| Importers | Cyan | The packages that import the selection, up to the number of hops. A package that is both gets this role |
| Home | Its own color | The package of a selected declaration in the kind `imports`. In the kind `calls`, the visible box that stands for a selection that is hidden |
| None | Dimmed toward the background while anything is selected | The rest |

- **Hops** is 1 to 5 and defaults to 1. It is how many `imports` edges the roles reach from the selection's package (more exactly, how many aggregates of the shown kind, below).
- The own colors are slate for a directory, green for a module package, and khaki for an external package. A package that imports itself stays Selected.
- External packages count as neighbours only when the edge mode is not `module`.

| Edge mode | Edges drawn |
| --- | --- |
| `module` (the default) | `imports` edges between module packages |
| `all` | Every `imports` edge, with the external packages |
| `selection` | Only the edges that touch the selection's package (the home package for a declaration). None without a selection |

The edges of the roles are highlighted: orange on the side of what the selection imports, cyan on the side of its importers. The other drawn edges are dimmed while anything is selected. The table and the colors are those of the kind `imports` and of the kind `calls`, which the edge-kind switch of the left panel shows: its aggregated edges follow the same rules, with the roles for what the selection calls (orange) and what calls it (cyan), and "What the view decides", below, states the rules for both kinds.

**What the view decides.** `core/view` holds more than the panels let the user change, and the rules above are what it decides at the start. Its state has an expansion (one flag for each box of [the graph's numbering](#call-classes-boxes-and-aggregated-edges): a directory, a package, a declaration, or a method), what that shows (`shown`), the shown kind of edge (`imports` at the start, or `calls`), and the aggregates of that kind between the visible boxes. At the start every directory is expanded and every package, type, and interface is collapsed, so the visible boxes are the directories and the packages, and the aggregates are the `imports` edges, one each: the roles, the edges drawn, and the camera are the ones above. The switch of the left panel changes the kind, and the expansion changes through the arrows of the project tree, a double-click on a box, and the reveal of a selection that was made in a list (`select_revealed`, which expands what holds it before it selects it, so that the roles and the frame of that same frame are of its own box); no change of either moves a box, since [the layout](#the-layout) knows neither. `set_expansion` sets the whole expansion at once, from one flag for each box (the flag of a box that cannot expand counts as false), and makes the shown boxes and the aggregates again once, where one change for each box would make them again for each box that changes: the `bench` script uses it to expand and collapse everything, which a user does with no control of the program. A call that changes the expansion is one step of `structure_version`, a call with the flags that are there already changes and counts nothing, and a slice that is not one flag per box is refused. Everything below is about the visible boxes and the aggregates between them, and every procedure that changes the state makes all of it again and counts the change (`version`; `structure_version` counts the changes of the shown boxes and of the aggregates, which the details follow).

- **Starts and neighbours.** A selection has starts, the boxes where its walks begin, and the boxes that a walk reaches in at most `hops` aggregates get the roles Imports (Out: what the starts reach) and Importers (In: what reaches them, and In wins when both do), as `neighborhood` does for edges. The kind `calls` makes these what the selection calls and what calls it. An aggregate whose two ends are one box, and one without a target, leads nowhere. The edge mode `module` gives no role to an external box, a box of an external node or the external group.
- **A node.** The selected node is Selected, whether or not it is visible. In the kind `imports` the walks start at the box that stands for its package, which is the package when that is visible and otherwise the collapsed directory that holds it, and that box is Home unless it is the selected node: a declaration keeps its package in its own color. In the kind `calls` the walks start at the node's box when it is visible, and at the visible box that stands for it when it is not, which is then Home; a node that is visible and expanded starts them at itself and at every visible box below it, all Selected.
- **A directory.** One that is collapsed starts the walks at its own box, in either kind, and one that is hidden in a collapsed directory at the box that stands for it, which is Home. One that is expanded marks itself and every visible box below it Selected, and has no neighbours, as before.
- **Edges drawn and highlighted.** The edge mode applies to the aggregates: `module` draws those whose boxes are not external, `all` every one, and `selection` those that touch a Selected or Home box. An aggregate without a target (unresolved calls) follows the same rules for its source alone. An aggregate whose two ends are one box is flagged by the same rules as any other, as an `imports` edge of a package to itself is, and the renderer draws no line for it: what lies inside a box is in the details. A drawn aggregate is highlighted on the Out side when it starts at a start or less than `hops` aggregates away going out, and on the In side when it ends at a start or less than `hops` aggregates away going in; one that both walks take is on the In side unless it starts at a start, and one without a target is highlighted, on the Out side, when its source is a start.
- **Framing.** A selected package is framed with the boxes of its roles, and a declaration or method, in the kind `imports`, as the box that stands for its package. In the kind `calls`, the boxes that the walks start at and the boxes with a role. A collapsed directory is framed with its neighbours, and an expanded one alone.

### Labels

- The name of a box that the view shows is drawn when it fits on the screen: the name of a package, a type, an interface, a function, or a method inside its face, and the name of a directory along its header band. A package, a type, or an interface that is expanded is named along its header band too, which its children leave free, as a directory is. Names inside faces are placed before the names of directories and of expanded boxes, and the larger box first. A name that would overlap one placed before it is left out, and at most 400 are drawn. The width of a name is measured once for each box and kept, and the test for an overlap looks only at the names placed near the new one, through a grid, with the result of testing every name placed. A box that the view does not show has no name, even when it is selected.
- The names of the selection and of the highlighted boxes are always drawn. A name that does not fit goes above the box.
- Labels are a 2D overlay, so the name of a box hidden behind another is drawn over the box in front.

### Panels

**Left panel** (`View`), from the top:

- **Search.** A text input over the name and the ID of every node. It shows at most 50 results in a list of 7 rows that scrolls, ordered as `search` orders them. A click selects the result and frames it.
- **View.** The buttons `2D` and `3D import layers`, the edge kind (`imports` or `calls`, one at a time), the edge modes, and the hops. The tooltips of the modes and of the hops speak of the shown kind.
- **Legend and controls.** Closed until opened. It lists the colors of the boxes and of the roles, the solid line, the dashed line, the red cross, and the keys, the double-click among them.
- **Project tree.** The tree is the view's expansion. Its rows are the boxes that the view shows: the root groups, below an open group its child groups and its packages, below an open package its declarations, and below an open type or interface its methods. A row is open when its box is expanded, so at the start every directory row is open and every package, type, and interface row closed. A click on a row selects it and frames it. A click on its arrow opens or closes it, which expands or collapses its box and shows or hides the boxes below it, as a double-click on a box in the view does, and the tree follows a change made there. A selection made elsewhere (the search, the details, the view) opens the rows above it, so it has a box, and scrolls the tree to its row. The rows are built again only when the expansion changes.

**Right panel** (`Details`), in two tabs:

- **Selection.** The facts of the selection (kind, name, ID, directory or `file:line:col`, and a link to what contains it), then its edges in sections: `Imports` and `Imported by` for a package, and `Calls` and `Called by` where they exist. Each entry shows the other end's name, with its ID in a tooltip, its call class, and its site count, in orange when unresolved and in violet for a call to a method of an interface: `<name>  established, <n> site(s)`, `<name>  established, interface method, <n> site(s)` for a call to a method of an interface (whose code the analysis cannot name), and `(no target)  unresolved, <n> site(s)`. Its arrow opens the entry to its sites, one `file:line:col` each, and a click on the entry selects its other end. When the selection's box stands for nodes that are hidden (a collapsed directory in either kind of edge, and in the kind `calls` a collapsed package, type, or interface that holds something), three more sections follow its edges: `<Kind> out (aggregated)` and `<Kind> in (aggregated)` for the aggregates of the shown kind that leave and enter the box, and `<Kind> inside` for those that lie inside it, with `Imports` or `Calls` as the kind. An entry names the other box (a directory's label, a node's name, `(no target)` for unresolved calls, and the box itself for what lies inside), its class, its edge count, and its site count, and opens to one row for each site of the edges that it holds, `file:line:col  <source name> -> <target name>`. That is the evidence of a line between two boxes, and of what no line shows. The `calls` script collapses a package and its directory and opens one of these entries to its sites. Below the edges are the members: the declarations of a package, the methods of a type or an interface, and the directories and packages of a directory. A click on a member selects it.
- **Snapshot.** The analyzer, the status (`complete` or `incomplete (<n> errors)`, as in the status bar), the counts, the `header.context` entries, and the diagnostics with severity, location, and the start of the message. The whole message is in a tooltip.

**Status bar**, from the left: `complete` in green, or `incomplete (<n> errors)` in orange; the counts `<n> nodes, <p> packages (<x> external), <i> imports, <c> calls, <w> warnings`; the view; the selection; and the box under the pointer.

- Each noun that counts exactly `1` is in the singular, as in the summary line of `open` and `scan` ([What the Commands Print](#what-the-commands-print)): `incomplete (1 error)`, `1 node`, `1 package`, `1 import`, `1 call`, `1 warning`. `0` and every other count are plural. The `1` of `(1 external)` has no noun.
- `core/view` makes the status and the counts once per snapshot (`Snapshot_Info.status` and `counts_line`, covered by its tests), and `core/ui` draws them and counts nothing.

### Limits

- The built-in font has no glyphs for non-Latin text, so a name in another script shows as `?`. The text is the snapshot's.
- A diagnostic row is cut at the panel's edge. The panels are fixed at 280 and 320 pixels.
- The name of the box under the pointer in the status bar is one frame behind.
- All external packages are one group, and the default edge mode hides their edges. An external package weighs 1 in the layout, so its declarations, which show when it is expanded, are a unit or two across at the overview and come into view only when zoomed in.
- In the 3D view a line from a declaration to a package on a lower layer can pass under the box of its own package and show only where it comes out, because lines are drawn with the depth test, as boxes are.
- The tree lists every directory and package from the start, so on a large project it is long (x/tools: 229 directories and 307 packages), and a package that is expanded adds its declarations. The lines of a large project are many: x/tools has 2,366 aggregated calls between its packages at the start, and 15,714 with everything expanded. A box with unresolved calls has a cross, and many boxes have one.
- A window shows the graph only after the analysis ended. Nothing is drawn while an analyzer runs.

## Scripted Runs

A script drives the program without a user. It feeds synthetic input frames to the code that real input reaches, checks what the program did after each step, and names the frames to write as PNG files. `--frames` and `--script` runs ignore the real keyboard and mouse, use a fixed frame time of 1/60 s, and do not ask for vsync. The interactive path (real mouse and keyboard, vsync, closing the window) is therefore not run by any script. Design Phases 2 and 3 did not get the project owner's hands-on check of it (the owner chose to merge design Phase 2 without it), and the owner performed it in Phase 4, on Wayland and on X11 ([initial-plan.md §9](initial-plan.md#9-implementation-sequence), Phase 4, has the outcome).

| Script | Steps | Screenshots | Checks |
| --- | --- | --- | --- |
| `smoke` | 10 | `00` to `08` | The overview is drawn and framed in 2D and 3D. Orbit, pan, zoom, F2, the 3D button, and `all` mode change what they should. The wheel over a panel does not move the camera. A resized window keeps the layout framed |
| `pick` | 9 | `10` to `15` | Hover names a box. A click selects it and gives its neighbours their roles. A click on nothing clears it. A drag is no click. In 2D and in 3D |
| `panel` | 31 or 32 | `20` to `34`, `40`, `41`, `50` | The tree, open at the start, and its package row opened to the declarations that become boxes of the view, the details and their sites, the search with its keys, the hops, the Snapshot tab, the wheel over each panel and over the view, and a resize |
| `tour` | 9 | `60` to `66` | The 2D and 3D overviews, the package that most module packages import, selected in both views and found through the search, its first list of edges opened to its sites, and the Snapshot tab |
| `calls` | 12 to 15 | `70` to `79` | The overview of the start. The switch to the kind `calls` draws the aggregated calls and no imports line, and the mode `all` adds the external boxes. A double-click on the box of the subject's package expands it: its declarations are boxes of the view and rows of the tree. A click on the subject declaration gives the roles that its calls give, a dashed line for an interface call and a red cross on its box for an unresolved call. Its details open to the sites of an interface entry and of the unresolved entry. The 3D view. The package collapsed through its arrow in the tree, which stands for the subject, then its directory collapsed and selected, and an aggregated entry of its details opened to its sites. After each step the frame's counts of boxes, of lines by kind and class, and of crosses are compared with the state of `core/view`, and the rows of the tree with the boxes that the view shows |
| `bench` | 37 | `bench-00` to `bench-14` | After each state, the frame record against `core/view` as `calls` does it (the boxes drawn, the lines by kind and class, the crosses, the rows of the tree), the state itself (kind, mode, selection, expansion, and what the camera frames), and that exactly the frames that were meant were recorded. For the search, that the input is empty again and that the search ran once for each text that it was given. Never a time |

- `pick` and `tour` need an imports edge between two module packages, and `panel` needs a first directory that holds a package. `calls` needs a declaration of the module that has an outgoing calls edge. Its subject is the declaration of the module whose outgoing calls edges cover the most classes (concrete, interface method, unresolved), then have the most sites, then has the lowest index (`Mixed` in `golden/calls.jsonl`); the steps that open an interface entry and an unresolved entry are left out when the subject has none, and one that expands the type is added when the subject is a method. A snapshot that cannot run a script is refused with status 2 and a line that says why. A module of one package, such as `plugins/go-analyzer`, runs `smoke` but not `pick` or `tour`.
- `bench` times what a user does and prints it. It needs what `calls` needs, and a snapshot that lacks it is refused as `calls` is, with status 2 and the line `--script bench needs a package of the module that holds a declaration` or `--script bench needs a declaration of the module that makes a calls edge`. Its output is evidence, not a check: its numbers depend on the machine and on its load, and neither the script nor any test compares a time with a bound. Give it a larger `--max-seconds` than the default of 60: it draws about a thousand frames, and a real snapshot, a slow machine, or a busy one can take longer than that ([development.md](development.md#scripted-runs)).
  - **States.** In 2D, then in 3D: `overview-imports` (the start), `overview-calls` (the edge kind `calls`), `overview-calls-all` (and the edge mode `all`), `package-calls` (and the largest package of the module expanded: the one with the most declarations and methods, the lowest index on a tie), `package-selected` (and its declaration or method with the most outgoing calls edges, then the most sites, then the lowest index, selected and framed as a selection made in a list is, which expands its type when it is a method), `everything-calls` (every box that can expand expanded through `set_expansion`, nothing selected, the whole layout framed), and `everything-selected` (and the subject of `calls` selected and framed). After each pass the expansion and the kind go back to the start's. Between the passes comes the `search`, in 2D and in the start state: the input is clicked, the name of the largest package is typed one character a frame and erased with Backspace (a press and a release a frame each), and Escape follows in a step of its own. The bench chooses all of this from the graph and the names in it, and reads no ID and no `header.context` key.
  - **Frames.** Each state is entered by one action, whose own time is measured, followed by 10 frames that are not measured, the first of them timed apart. Then 60 frames are measured, in which the pointer visits the centres of a 10 x 6 grid over the view, one a frame, so that hovering picks every frame (the measured frames of the search are exactly the typing and erasing frames, 3 for each character of the name). Then one frame writes the screenshot `bench-<nn>-<state>-<2d|3d>`, and is not measured. The actions and the checks run before a frame is drawn and the time of a frame is taken inside it, so none of them is in a time. The first frame after an action and the frame that writes a screenshot are in no statistics.
  - **Sections.** Every frame is timed in these parts, which `app_frame` measures and prints nothing about: `ui` (Dear ImGui's new frame, the panels, and its render), `camera` (the camera update and any framing), `pick` (hovering and clicking), `draw` (from `BeginDrawing` to `EndMode3D`, which holds `boxes`, the faces of the shown boxes, made again when the view or the meaning changed, and drawn, and their outlines, and `lines`, the rest of `view_draw`: lines, dashes, crosses, and the outline of the hovered box, with the segments made again when the view or the meaning changed), `labels`, `imgui` (the draw of the panels), `swap` (`EndDrawing`), and `total`, the whole of `app_frame`.
  - **Lines.** All on stderr, one `yggdra: bench ...` line each, before the usual last line of every run. `layout meaning=<flat|import_layer> ms=<x>`: `layout.compute` of the program's graph, computed again and thrown away. `action=<name> view=<2d|3d> ms=<x> first_frame_ms=<y>`, for `reset`, `kind-calls`, `mode-all`, `expand-package`, `select-declaration`, `expand-everything`, `select-subject`, `collapse-everything`, and `kind-imports` in each view: the time of the change and the time of the first frame after it. `state=<state> view=<2d|3d> frames=<n> boxes=<b> lines=<l> markers=<m> labels=<k> total=<p50>/<p95>/<max> total_mean=<mean>`, then `<section>=<p50>/<p95>/<max>` for `ui`, `camera`, `pick`, `draw`, `boxes`, `lines`, `labels`, `imgui`, and `swap`, in milliseconds with two decimals: the first `boxes`, `lines`, and `labels` are what the last measured frame drew (boxes, lines, and names placed; `markers` are the crosses of unresolved calls), the second are times. The percentiles are nearest-rank: the values at the ranks ceil(0.50 n) and ceil(0.95 n) of the sorted samples. `search query=<text> results=<n> ms=<x>` for the first character of the largest package's name, its first two characters, the whole name, the name of the subject declaration of `calls`, and `zzzzzz`: `graph.search` with the panel's limit and kinds, called directly. A control character in a query is shown as `?`.
- `panel` clicks the first member of the first package, and the script has no way to scroll the details to it. On a package whose edge lists are long, that row is below the panel's edge and the script fails with status 3 (`click-member failed: the panel drew no row <n> of the details`). The package of `plugins/go-analyzer`, with 32 imports, is such a package: its first eight steps pass.
- Each screenshot is written after the frame is completely drawn: the render batch is flushed, raylib's `TakeScreenshot` writes the file with an absolute path, and `EndDrawing` follows. Under Wayland the back buffer is undefined after the swap. The program exits 1 when the file is missing or empty afterwards, and it removes an older file of the same name first.
- Every run that opened a window ends with `yggdra: frames=<n> mean_frame_ms=<x>` on stderr. raylib writes its own `INFO` and `WARNING` lines to stdout, so save both streams of a run.
- Wrap every windowed run in `timeout`. A compositor may stop frame callbacks for a window it does not show, and the program's watchdog cannot fire while a buffer swap blocks.
- A script is a list of steps in `core/yggdra/script.odin`, `script_panel.odin`, `script_calls.odin`, and `script_bench.odin`. A new script gets a case in `script_make` and a name in `SCRIPT_NAMES`. Targets of a step resolve from the last drawn frame, so a step that changes the view is followed by a step that uses it.
