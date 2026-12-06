# Panels and Status Bar

[Contents](index.md) · [日本語](../ja/panels.md)

The left panel, titled `View`, holds the search, the controls, the legend, and the project tree, from the top down. The right panel, titled `Details`, has two tabs. The status bar runs along the bottom.

## Search

The input at the top of the left panel shows the hint `search name or ID` until you type. It looks at every node of the snapshot: packages, types, interfaces, functions, and methods, the external ones included.

- It lists at most 50 results, in this order: the nodes whose name equals your text, then the nodes whose name contains it, then the nodes whose ID contains it. Within each part the order is that of the IDs. The comparison ignores the case of ASCII letters and compares every other character exactly.
- A result says what the node is and its name, such as `package basic` or `function Blank`. Hover over it to see its ID. The list shows seven rows at a time and scrolls.
- A click on a result selects the node and frames it. The project tree opens to it.
- When nothing matches, the panel says `no match`.
- Escape ends the editing and puts back the text that the input had when you began to edit. Enter ends the editing and keeps the text. Neither closes the window.

## View Controls

Under the search are four controls. Hover over a choice of `edge kind`, `edges`, or `hops` to see a tooltip.

| Control | Choices | What it does |
| --- | --- | --- |
| `view` | `2D`, `3D import layers` | The view. F2 switches it too |
| `edge kind` | `imports`, `calls` | Which edges are drawn and walked: the imports between packages, or the calls between declarations, added up between the boxes that are shown |
| `edges` | `module`, `all`, `selection` | Which lines are drawn. `module` draws the edges between boxes of the module, `all` adds the external packages, and `selection` draws only the edges of the selection |
| `hops` | `1` to `5` | How many steps the roles of the selection reach |

The tooltips follow the edge kind. For `imports`, `module` says `imports edges between module packages`, `all` says `every imports edge, with the external packages`, and `selection` says `only the imports edges of the selection`. For `calls`, they say `calls between boxes of the module`, `every call, with the external packages`, and `only the calls of the selection`.

## Legend and Controls

The header `legend and controls` is closed until you click it. When it is open, it lists the colors of the boxes (the same names as in [The Viewer Window](viewer.md)), the colors of the selection and of its neighbours, the solid line, the dashed line, and the red cross, and then the controls: F2, the drags, the wheel, the click, the double-click, and the arrows of the tree.

## Project Tree

The tree fills the rest of the left panel. Its rows are the boxes that the view shows: the directories, below an open directory its directories and then its packages, below an open package its types, interfaces, and functions, and below an open type or interface its methods. At the start every directory is open and every package is closed.

- A row shows the label of a directory, or the name of a node. Hover over it to see the ID, or the path of a directory. The color of a row is the color of its box, made lighter.
- A click on a row selects the box and frames it.
- A click on the arrow of a row opens or closes it. That expands or collapses the box in the view, exactly as a double-click on the box does.
- The tree follows the view. A double-click on a box changes its rows, and a selection that you make in the search, the details, or the view opens the rows above it and scrolls to its row.

## Details: Selection

The tab `Selection` of the right panel describes what is selected. While nothing is, it says `nothing selected` and tells you to click a package or a directory.

For a node, the first lines are the facts:

- `kind` (such as `package`, `type`, `function`, or `method`), `name`, and `ID`;
- `dir`, for a package of the module;
- `external: not in the analyzed module`, for an external node;
- `at`, the place of the declaration's name as `file:line:col`, for a node that has one;
- a link to what contains the node, such as `in package calls`, `in directory .`, or `in the external packages`. A click on it selects that box and frames it.

Below the facts are the edges, in sections. A package has `Imports` and `Imported by`. A declaration has `Calls` and `Called by`. Another section is shown when it has an entry, and each title carries a count, such as `Imports (7)`. The title is orange for what the selection imports or calls, and cyan for what imports or calls it.

An entry is one other box, in this form:

```text
<name>  established, <n> site(s)
<name>  established, interface method, <n> site(s)
(no target)  unresolved, <n> site(s)
```

- `established` means that the analysis knows the target. `established, interface method` is a call of a method of an interface, whose code the analysis cannot name. It is violet. `(no target)` is a call that goes through a function value or an interface that is written in place. It is orange. [Reading the Results](analysis.md) explains the three.
- A site is one place in the source where the edge occurs. The arrow of an entry opens it to its sites, one `file:line:col` each. A click on the entry itself selects the box at the other end and frames it. Hover over it to see the ID.
- Under the edges are the members: `Declarations` of a package, `Methods` of a type or an interface, and `Directories` and `Packages` of a directory. Each is a row such as `function Blank`, and a click selects it.

![The package basic selected, with the first entry of Imports opened to its site](../images/details-sites.png)

In the picture, the entry `embed` is open, and its one site is `extras.go:4:4`. The search box holds the ID of the package, so the list above the controls shows the nodes whose ID contains it.

When the selected box is closed and stands for boxes that are hidden, three more sections follow its edges. They show the lines that end at the box, and the relationships that lie inside it:

- `<Kind> out (aggregated)` and `<Kind> in (aggregated)` hold the lines that leave the box and enter it.
- `<Kind> inside` holds the edges between the things inside the box. They have no line.

`<Kind>` is `Imports` or `Calls`. A closed directory has these sections in both edge kinds, and a closed package, type, or interface that holds something has them in the kind `calls`. An entry names the other box and says how many edges and sites it adds up. The class can be `established, interface method` or `unresolved`, as in the other entries:

```text
<name>  established, <n> edge(s), <n> site(s)
```

An entry of these sections opens to the sites of all the edges that it holds. Each row says where the edge occurs and which declarations it joins:

```text
<file>:<line>:<col>  <source> -> <target>
```

![A closed directory selected in 3D, with an aggregated entry opened to its sites](../images/aggregated-sites.png)

In the picture, the directory `.` of the second example module is closed and selected, in the kind `calls`. Its section `Calls out (aggregated)` has an entry for each external package that its code calls (`dep`, `fmt`, `io`, and `strings`), and one for the calls that have no target, `(no target)  unresolved, 6 edges, 11 sites`. The entry `dep` is open: its one site is the call of `Hello` in `ExternalCalls`, at `calls.go:126:11`.

## Details: Snapshot

The tab `Snapshot` says what the analysis was and what it found:

- `analyzer`, the analyzer's name and version, and `status`, which is `complete`, or `incomplete (<n> errors)` in orange.
- `counts`: the nodes, the packages (with the number of external ones), the types, interfaces, functions, and methods, the imports edges, the calls edges, and the diagnostics with their errors and warnings.
- `context`: the build configuration that the analyzer recorded, one row for each key. The Go analyzer records `build_tags`, `cgo_enabled`, `downloads`, `go_version`, `goarch`, `goos`, and `module`.
- `diagnostics (<n>)`: one row for each diagnostic, as the severity, the place, and the message. Errors are red and warnings are yellow. A row is cut at the edge of the panel and shows the message on one line. Hover over it to see the place and the whole message.

![The Snapshot tab of the example module](../images/snapshot-tab.png)

In the picture, the analysis is complete. The context shows `goos: linux` and `goarch: amd64`. All five diagnostics are warnings that say `excluded by the build configuration`, each with the file that was left out.

## Status Bar

The status bar has these parts, from the left, separated by a vertical bar:

- `complete` in green, or `incomplete (<n> errors)` in orange;
- the counts, in the form `<n> nodes, <p> packages (<x> external), <i> imports, <c> calls, <w> warnings`;
- the view, `view 2D` or `view 3D`;
- the selection: `nothing selected`, `selected <ID>`, or `selected directory <label>`;
- the box under the pointer, when there is one, as `pointer: <name> (<kind>) <ID>`.

A count of exactly 1 is singular: `incomplete (1 error)`, `1 node`, `1 package`, `1 import`, `1 call`, and `1 warning`. Here is the status bar of the picture in [Expanding and Collapsing](viewer.md), with a function selected and the pointer over it:

```text
complete | 57 nodes, 8 packages (6 external), 7 imports, 29 calls, 0 warnings | view 2D | selected go:example.com/calls#Mixed | pointer: Mixed (function) go:example.com/calls#Mixed
```
