# yggdra — Concept and Technical Design

> **Status:** Phases 0 to 4 are done. The Go analyzer and its fixtures exist, and so do the core and the viewer (`core/`: the snapshot reader, the graph, the layout, analyzer process management, and a raylib and Dear ImGui viewer), the commands `yggdra open`, `scan`, and `view`, the Phase 1 spike (`spikes/phase1-viewer/`, throwaway), the vendored Dear ImGui and its Odin bindings (`third_party/`), and the license (`LICENSE`). The viewer shows the package import graph in 2D and 3D and, since Phase 3, declarations and calls: an expanded package shows its types, interfaces, and functions as boxes, an expanded type or interface its methods, and an edge-kind switch shows the aggregated `calls` edges, with interface calls dashed and unresolved calls as red crosses (§8). The Go analyzer emits `calls` edges with certainty, and external call targets as nodes. Every item of the MVP Definition of Done (§13) is met, with its evidence in §9 (Phase 3 Results). Phase 4 added a warning for every excluded Go file that `./...` covers, wherever its directory lies; the Go distribution's modules `std` and `cmd` as analysis targets (graphs of up to 24,264 nodes, where the analyzer had written an empty graph); the script `--script bench`, which times the frames of the viewer by section; a check of the extracted relationships against the source of six real projects, with 0 mismatches; the measurements of the analyzer and the viewer on those graphs; and a drawing of the boxes, lines, and names that changes no pixel (the faces of the boxes in a vertex array on the GPU, the lines computed once for each state of the view, the names placed through a grid). Of the 260 values that the owner's targets judge, 258 are within them, and 2 are known misses that the owner accepted (decision Q7 A): cmd `package-selected` in 2D, 19.68 ms on Wayland and 18.96 ms on X11, against 16.7 ms (§9, Phase 4). The project owner's hands-on check of the interactive path (a real mouse and keyboard, vsync, closing the window), which Phases 2 and 3 did not get, was performed in Phase 4 on the program that ships, on Wayland and on X11: all nine items are OK, and the owner reported no problem (§9, Phase 4). Phase 1 decided that raylib stays and that the third axis stays, with the import layer as its one meaning (§9). Decisions below are settled for the MVP unless listed as open in §12.  
> **Rules:** This document gives the design and its reasons. The rules an implementation must follow are in [contract.md](contract.md), [go-analyzer.md](go-analyzer.md), and [core.md](core.md), and they win where this document differs.  
> **Name:** `yggdra` (project and CLI)  
> **Initial target:** Structural analysis and interactive exploration of Go projects, on Linux  
> **Technologies:** Odin, raylib, Dear ImGui, Go  
> **Guiding principles:** Web-independent, local-first, static analysis, SSOT, analyzers as separate processes

## 1. Background and Goals

As AI coding agents take on an increasing share of the implementation work in large software products, it becomes harder for humans to understand the overall code structure, dependencies, and impact of changes.

Conventional file trees, code search, and flat dependency graphs make it difficult to combine a high-level overview with detailed exploration. This project aims to build **a native tool that extracts structure from source code and presents it in an interactive spatial view, allowing humans to explore, understand, and audit software systems**.

### Intended Value

- Explore a project at multiple levels of granularity: packages, types, functions, and calls.
- Select a node to follow incoming and outgoing dependencies and the source evidence behind them.
- Help humans understand and review the structure of implementations created or modified by AI coding agents.
- Eventually support commit-to-commit comparisons, architecture constraint checks, and analysis in CI.
- Keep both analysis and exploration local, without requiring a web service or browser.

Auditing a change means comparing the snapshots of two commits. Comparison itself is a later phase, but it only works if node identities are stable and output is deterministic, so both are MVP requirements (§6).

### Source of Truth (SSOT)

**Source code and related definition files are the single source of truth.** The generated graph is derived data that can be regenerated. Every relationship shown in the viewer keeps a link to the source location that supports it.

## 2. MVP Scope and Non-Goals

### MVP Scope

1. Analyze one Go module under one build configuration.
2. Extract packages, import dependencies, and declarations of types, functions, and methods.
3. Extract calls that the type checker resolves, and record calls it cannot resolve without guessing their targets.
4. Emit the result as a deterministic snapshot in the common graph format.
5. Render the graph in a native Odin viewer with camera controls, as a 2D top-down view and as a 3D view whose height is the import layer (§8).
6. Support node selection, search, dependency highlighting, and source-location inspection.
7. Save snapshots and reopen them later.

### Not in the MVP

**Analysis**

- Other languages and formats (OpenAPI, Terraform, CloudFormation, Kubernetes, ...).
- SSA and call-graph algorithms (CHA/RTA/VTA), candidate callees for interface calls, and `implements` or `references` edges.
- Test files (`_test.go`), several build configurations in one snapshot, and multi-module workspaces.
- Analysis that downloads modules or runs cgo.
- Incremental analysis, file watching, caches, and databases.
- Runtime traces.

**Integration**

- A generic plugin SDK, plugin discovery or registration, bidirectional RPC, and binary protocols.

**Viewer**

- Force-directed layout, animation, and visual polish.
- An in-app source viewer and editor integration (a path and line number are enough).
- Windows and macOS builds.
- A renderer abstraction layer (confining raylib imports to `renderer`, `ui`, and the main package is enough, see §3).

**Product**

- SaaS, cloud synchronization, or anything that requires a browser or web server.
- Snapshot diffs, CI checks, and architecture rules (Phase 6; the contract is prepared for them).

## 3. High-Level Architecture

```text
       Go source repository (SSOT)
                  |
                  v
             Go Analyzer
       (standalone Go process)
        go/packages + go/types
                  |
                  | stdout: JSON Lines, one-way
                  | (same format as a saved snapshot)
                  v
      +-----------------------------+
      |     Odin Core (headless)    |
      |                             |
      |  plugin    process control  |
      |  snapshot  read, validate,  |
      |            write            |
      |  graph     index, query,    |
      |            aggregate        |
      |  layout    deterministic    |
      |            placement        |
      |  view      selection, roles,|
      |            rows (no window) |
      +--------------+--------------+
                     |
                     v
      +-----------------------------+
      |     Native Desktop Viewer   |
      |                             |
      |  renderer  raylib: 3D,      |
      |            camera, picking  |
      |  ui        Dear ImGui:      |
      |            panels, search   |
      +--------------+--------------+
                     |
                     v
            OS + GPU / driver
```

| Component | Responsibility | Implementation |
| --- | --- | --- |
| Go Analyzer | Go-specific loading, type checking, and extraction | Go |
| Graph contract | Language-independent nodes, edges, and evidence | Versioned JSON Lines records (§6) |
| `plugin` | Start the analyzer, enforce limits, collect its output | Odin (`core:os` process API) |
| `snapshot` | Read, validate, and write the record stream | Odin |
| `graph` | Indexes, queries, search, directory groups, and import layers; call classes, and the edges aggregated between the visible boxes of an expansion (Phase 3) | Odin |
| `layout` | Deterministic placement from the graph alone: a fixed box for every group and node, so that expanding and collapsing move nothing (Phase 3) | Odin |
| `view` | The viewer's state without a window: the expansion and the shown edge kind, the selection and its roles, the drawn edges, and the rows of the tree, the details, and the search | Odin |
| `renderer` | Drawing, camera navigation, hit testing | Odin |
| `ui` | Project tree, search, detail panels, display controls | Odin |
| `yggdra` (`core/yggdra`) | The main package: the command line, the analyzer run, the window, and the scripted runs | Odin |

**Dependency rule:** The headless packages stay testable without a display, and the rendering layer stays replaceable. The table in [core.md](core.md#packages) states what each package imports and which window libraries it reaches, and `tools/corecheck` checks the code against it. `view` exists so that the viewer's logic that needs no window is tested without one.

### Why Odin for the Core?

- Learning and using Odin is part of the motivation for this project.
- It gives direct control over native rendering and memory.
- Its data-oriented style fits graph storage, array processing, and camera math.
- It needs no browser, Electron, or Node.js runtime.

Known costs: Odin has no stable 1.0 release and no package manager, and its Dear ImGui bindings are third-party (§8). They are contained by pinning the toolchain (§11) and by the process boundary: the Go analyzer and the graph contract do not depend on the viewer's language, so a failed viewer experiment costs only the viewer.

**Language-specific analysis stays out of Odin.** Go's own loader and type checker are the practical way to analyze Go.

## 4. Runtime and CLI

The Odin core is a native executable. The Go analyzer is a second executable, started by the core as a child process. No JVM, Node.js, browser, or HTTP server is involved.

The MVP targets Linux only. NixOS with KDE Plasma is the first test environment, under both Wayland and X11. Other platforms are not built or tested, but the headless packages should not take Linux-only shortcuts where a portable call costs the same.

### CLI

```bash
# Analyze a module and open the viewer
bin/yggdra open <dir> -- -goos linux -goarch amd64

# Analyze and save only
bin/yggdra scan <dir> --output graph.jsonl -- -goos linux -goarch amd64

# Inspect an existing snapshot offline
bin/yggdra view graph.jsonl

# Print the release number
bin/yggdra version
```

- `open` and `scan` run the Go analyzer on `<dir>`. Everything after `--` goes to the analyzer unchanged, so the core knows none of its flags (§12, question 11). `<dir>` is passed last, as an absolute path.
- The core locates the Go analyzer in `bin/`, next to its own executable (`bin/go-analyzer`), or through `--analyzer <path>`. It does not search `PATH` or configuration directories.
- `open` saves no snapshot unless `--output` is given. `scan` exits 0 also when the snapshot has error diagnostics, and its summary line says that the analysis is incomplete (§12, question 13).
- Exit status 0 is success, 1 a failed analysis, snapshot, or window, 2 a bad command line, 3 a failed check of a script, and 4 the watchdog. The flags, the messages, and the statuses are in [core.md](core.md#the-command-line), and the commands to build and run them in [development.md](development.md#core-and-viewer).

## 5. Analyzer Integration

### Principles

- Analyzers run **out of process**. They are never loaded into the Odin process as shared libraries.
- Each analyzer is written in whatever language has the best tooling for its target.
- Analyzers describe **meaning**. They never emit colors, coordinates, or other presentation data.
- Language differences are reconciled through the common graph contract.
- Analyzer output is untrusted input: the core validates all of it (§6).

### Protocol v0

The analyzer is a one-shot command, specified in [contract.md](contract.md#process). There is no handshake and no request channel.

```text
Odin Core                                Go Analyzer
    |                                        |
    +-- start: <analyzer> [flags] <dir> ---->|
    |<------- stdout: header ----------------+
    |<------- stdout: node, edge, ... -------+
    |<------- stdout: diagnostic ... --------+
    |<------- stdout: complete --------------+
    |<------- exit code 0 -------------------+
```

- **stdout** carries protocol records only, one JSON object per line.
- **stderr** carries human-readable logs only.
- **stdin** is not used.
- The stream starts with one `header` and ends with one `complete`. A stream without `complete` is truncated and is rejected.
- **Exit status** `0` means a complete stream. A problem in the analyzed source is a diagnostic in a complete stream. The analyzer fails only when it cannot write a correct header or cannot finish its own work.
- A saved snapshot is this same record stream. There is one format, not an IPC format and a file format.

Because the analyzer needs nothing but arguments, it can be run and tested by hand without the core.

### Host Responsibilities

- Enforce a timeout (600 s by default, `--timeout` changes it) and stop the analyzer when it expires: SIGTERM, then SIGKILL after a grace period of 10 s. The Go analyzer stops its own `go` commands on SIGTERM and SIGINT ([go-analyzer.md](go-analyzer.md#exit-status)). The same sequence stops an analyzer whose output grows past the stream size limit.
- Read stdout and stderr concurrently, so that a full pipe cannot block the analyzer. One loop polls both pipes. After the analyzer exits, the pipes get one more second to end, because a process that the analyzer started may hold them.
- Keep the last 64 KiB of stderr and copy it to the user's terminal as text, with control characters made harmless.
- Run the analysis before the window opens, on the main thread. No UI thread exists while it runs, so none can block, and a failed analysis opens no window.
- Enforce the input limits of the contract ([contract.md](contract.md#limits)). stdout is kept up to the stream size limit.
- Treat a non-zero exit code, a timeout, or a truncated or invalid stream as a failed analysis. A failed analysis produces no snapshot. The core does not interpret an exit code other than 0.

[core.md](core.md#running-an-analyzer) has the details and the outcomes.

### Security

Analysis targets may contain proprietary source code and may themselves be untrusted.

- Only the bundled analyzer is started. There is no mechanism for running third-party analyzers.
- The analyzer must not reach the network or execute code from the analyzed repository. The Go analyzer's rules that enforce this are in [go-analyzer.md](go-analyzer.md#the-go-command).

> A separate process gives fault isolation; it is **not** an operating-system sandbox. Filesystem and network confinement would need additional controls.

## 6. Graph Contract

The analyzer's output and saved snapshots share one versioned format, specified in [contract.md](contract.md). Its main decisions:

- Records are JSON Lines: one `header`, the `node` records, the `edge` records, the `diagnostic` records, and one `complete` whose counts expose truncation.
- Nodes form one containment tree: package → type, interface, or function; type or interface → method. Files are not nodes; declarations carry their file and position.
- Edges are `imports` and `calls`. One edge merges every occurrence of a relationship and lists each one as a site, so every relationship keeps its evidence.
- Every edge has a certainty: `established` (proven by the type checker) or `unresolved` (the relationship exists, but its target cannot be named). `inferred` is reserved for approximations. There are no numeric confidence scores.
- Node IDs stay the same across commits as long as a declaration keeps its package, receiver, and name.
- Output is deterministic and machine-independent: sorted records, no timestamps, no absolute paths.
- The core validates every record strictly, including unknown and duplicate keys, and rejects an invalid stream with the offending line and the name of the broken rule. A snapshot with error diagnostics is valid, but the viewer shows it as incomplete.

### Core Responsibilities

1. Validate records and build indexes.
2. Query incoming and outgoing dependencies and n-hop neighborhoods.
3. Collapse and expand along the containment tree, deriving aggregated edges.
4. Keep evidence reachable from every displayed relationship, including aggregates.
5. Save and load snapshots.

## 7. Go Analyzer

How the analyzer loads a module and what it records is specified in [go-analyzer.md](go-analyzer.md).

### Technologies

| Go Package / API | Use |
| --- | --- |
| `golang.org/x/tools/go/packages` | Loading the module's packages under one build configuration |
| `go/types` | Resolving identifiers, callees, and method receivers |
| `go/ast` / `go/token` | Traversing syntax and reporting positions |

`go/ssa` and `go/callgraph` are not used in the MVP.

### Main Decisions

- **One module, one build configuration.** The analyzer loads the module that contains the given directory with the pattern `./...`, excludes test files, and records the configuration in the header.
- **An isolated `go` command.** The analyzer builds the command's environment itself. Nothing is downloaded, no other toolchain is selected, cgo never runs, no workspace file is read, and the user's `GOFLAGS` and `go env -w` settings do not apply. v0 has no flag that relaxes this.
- **Type-checking from source.** Loading does not use compiled export data, so it does not build dependencies.
- **Errors are diagnostics.** Load and type errors become `diagnostic` records, and the analyzer still emits everything it could establish.
- **The graph stops at the module's edge.** External code appears only as the target of an import or a call. No edge starts at an external node.
- **Calls are recorded as far as their targets can be named.** A call to a declared function, to a concrete method, or to a method of a declared interface is `established`. A call through a function value, or to a method of an interface that has no node, is `unresolved`. Conversions, built-ins, and the `Error` method of `error` are not recorded. Reflection, `go:linkname`, and assembly are not detected.

**Design rule:** Never confuse a relationship that **may exist** with one that was **established**. The viewer presents interface methods as abstract targets and unresolved calls as unresolved. `unresolved` never stands for a failed analysis; that is an `error` diagnostic.

## 8. Viewer

### Screen Layout

```text
+----------------------------------------------------------+
| yggdra                      [Search]  [Filters] [View]   |
+----------------+---------------------------+-------------+
| Project Tree   |                           | Details     |
|                |        Graph View         |             |
| Packages       |                           | Node info   |
| Types          |   orbit / pan / zoom      | Edges       |
| Functions      |   select / highlight      | Certainty   |
|                |                           | Sites       |
+----------------+---------------------------+-------------+
| status: analysis / diagnostics / node count / selection  |
+----------------------------------------------------------+
```

Design Phase 2 built this layout without the top bar: the search, the 2D and 3D switch, and the edge modes are at the top of the left panel, above the project tree, and the right panel has a Selection tab and a Snapshot tab ([core.md](core.md#the-viewer)).

### Essential Interactions

- Orbit, pan, and zoom the camera.
- Select nodes and inspect their details.
- Highlight incoming and outgoing dependencies in distinct colors.
- Expand and collapse along the containment tree.
- Search by name and move the camera to a match.
- Show the file path and line of every node and edge site.

### Level of Detail

Showing every node at once does not help anyone understand a large codebase. The view starts at the overview, with every directory open and every package closed, and reveals detail on demand:

1. **Overview:** packages, grouped by directory, with import edges, or with aggregated call edges when the edge kind is switched (one kind at a time, see Design Phase 3 below).
2. **Intermediate:** the types and functions of an expanded package.
3. **Detail:** the methods, calls, and sites of a selected declaration.

External packages have no directory. They form a single group, which opens and closes like any directory, until a later version of the contract can classify them (§12, question 9).

Design Phase 2 showed the overview level: directory groups and packages as boxes, and `imports` edges as lines. Declarations had no box. They were reached through the project tree and the details panel, and a selected declaration highlighted its package. The single external group stays, and the default edge mode hides the edges that lead to it.

Design Phase 3 adds the intermediate and detail levels. Every type, interface, and function is a box inside its package's box, and every method a box inside its type's or interface's box, each at a fixed place: the layout does not know the view state, so expanding a container shows its children inside it, collapsing hides them, and no box moves. The project tree is the expansion. A row is open when its box is expanded, and the tree starts with every directory open and every package, type, and interface closed, which is the Phase 2 overview, drawn as it was. A click on a row's arrow, a double-click on a box, and a selection made in a list (which opens the rows above it) expand and collapse. The calls between the boxes that are shown are aggregated: an edge-kind switch shows either the `imports` edges or the aggregated `calls` edges, one kind at a time, and the roles of a selection (what it calls, what calls it) follow the shown kind. Calls to concrete functions and methods are solid lines, calls to a method of an interface are dashed lines beside the solid ones, and unresolved calls, which have no target, are a red cross on the box that makes them. What lies inside one box has no line, and the details list it with its sites.

### Layout

- Layout is a deterministic function of the graph alone. It uses no randomness and does not depend on input order, and it does not know the view state: every box has a fixed place, and expanding or collapsing shows or hides boxes without moving any of them (Phase 3, above).
- The first layout follows the containment tree: nested regions on a plane, children inside their parent's region.
- Force-directed layout is excluded. It gives a different picture on every run, which destroys the reader's mental map and contradicts deterministic output.
- Positions and styling are never written to a snapshot.

### The Third Axis Is the Import Layer

The third axis stays, and its one meaning is the import layer. The project owner decided this on 2026-12-01, after Phase 1 compared a top-down 2D view with a 3D view on the same real data (§9). Containment depth is therefore not a meaning of the third axis. The owner's reasons are recorded in §9.

- **The import layer** is computed as the Phase 1 spike does: an external package, or a package that imports nothing, is layer 0; every other package is one more than the highest layer among the packages it imports; an import that would close a cycle is ignored. A package's height is its layer.
- **The 2D view** is the containment layout seen from the top, with the third axis unused. The layout produces 3D coordinates, and a flat layout is the case where one axis is unused, so both views run through the same code.
- **A known problem**, recorded with the decision for later phases: tall towers hide low packages behind them. In the screenshots of task T2, `internal/event/core` cannot be seen in 3D.

The goal is accurate, understandable exploration, not 3D for its own sake.

### Rendering and UI Libraries

raylib stays. Phase 1 met every fragility criterion for raylib with Dear ImGui in Odin on NixOS/KDE, under Wayland and X11 (§9). The fallback of keeping Dear ImGui and replacing raylib with SDL3 or GLFW plus OpenGL is not taken. Design Phase 2 builds the viewer on raylib 6.2 (nixpkgs, GLFW 3.4) with Dear ImGui v1.93.0-docking through the vendored odin-imgui bindings and an Odin rlgl backend.

Facts checked in November 2026 against Odin `dev-2026-11`, and established by Phase 1:

- `vendor:raylib` binds raylib 6.2 and includes `rlgl` and `raygui`. The upstream distribution bundles prebuilt raylib libraries, but nixpkgs' Odin deletes them and links the system raylib instead. The dev shell therefore links nixpkgs' raylib 6.2, built on nixpkgs' GLFW 3.4 ([development.md](development.md)).
- `vendor:raylib/rlgl` does not link under nixpkgs' Odin, so the `rlgl` procedures are declared in a `foreign` block against the system raylib, as the spike does in `spikes/phase1-viewer/rlgl.odin` and `core/renderer/rlgl.odin` does. Nothing imports `vendor:raylib/rlgl`.
- GLFW follows `XDG_SESSION_TYPE`. In a Wayland session, `XDG_SESSION_TYPE=x11` runs a program on X11 through XWayland.
- Dear ImGui is not in `vendor`. The Dear ImGui bindings are the generated sources of `odin-imgui`, vendored with Dear ImGui under `third_party/` and built with the dev shell's `g++`, so neither Python nor clang is needed. `imgui.odin` links libstdc++ instead of libc++, the one change to vendored code ([third_party/README.md](../third_party/README.md)).
- The `odin-imgui` bindings cover GLFW, SDL2, SDL3, OpenGL 3, and other backends, but **not raylib**. The backend for raylib is written in Odin, on `rlgl` and raylib's input procedures. The spike has the original (`spikes/phase1-viewer/imgui_impl_raylib.odin`), and design Phase 2 ported it to `core/ui/imgui_impl_raylib.odin`.
- `vendor:microui` and `raygui` exist, but do not cover the trees, tables, and text input this UI needs.

The viewer's 3D needs are small: boxes, lines, and text. The spike draws them with raylib's immediate-mode calls and, with the whole x/tools snapshot drawn, meets the frame-time criterion without instancing (§9). `core/renderer` draws the boxes that the view shows: the groups and the packages at the start, and declarations and methods once their container is expanded; since Phase 4 it keeps their faces in a vertex array on the GPU (§9).

## 9. Implementation Sequence

### Phase 0 — Contract and Real Data

- Write the v0 contract document ([contract.md](contract.md)). Done.
- Pin the toolchains (§11). Done.
- Build a thin Go analyzer that emits packages, `imports` edges, declaration nodes, and diagnostics, deterministically ([go-analyzer.md](go-analyzer.md)). It type-checks, because a declaration's kind depends on its underlying type, but it emitted no `calls` edges yet (Phase 3 added them). Done.
- Add a small Go module as a fixture, with a golden snapshot, plus valid and invalid snapshot samples (§11). Done: six fixture modules, five golden snapshots, four valid samples, and 60 invalid samples with their manifest.
- Generate snapshots of one or two real, mid-sized open-source Go projects for viewer evaluation, and record their names and commits in this document. The snapshots are generated locally and not committed. Done. The two modules below were analyzed with `-goos linux -goarch amd64`, no build tags, and Go 1.27.3:

  | | `golang.org/x/tools` | `modernc.org/sqlite` |
  | --- | --- | --- |
  | Version | v0.52.0 | v1.61.1 |
  | VCS commit | `16517d951552611e7bd358c48ee1051fd0e57b0c` | `014351f110f66c8f485cff948fea608d7dcfafb1` |
  | Packages: in the module / external | 215 / 89 | 13 / 35 |
  | Nodes: types / interfaces / functions / methods | 796 / 54 / 1,978 / 2,229 | 68 / 18 / 4,260 / 259 |
  | Edges (all `imports`) | 2,213 | 112 |
  | Diagnostics | 31 warnings, no errors | 327 warnings, no errors |
  | Records | 7,607 | 5,094 |
  | Stream size | 1,770,564 bytes | 1,076,400 bytes |
  | Longest line | 2,422 bytes | 3,162 bytes |
  | Most sites on one edge | 31 | 50 |
  | Wall time, 8 runs | 0.8 to 1.0 s | 1.3 to 1.6 s |
  | Peak memory, 8 runs | 305 to 347 MiB | 380 to 388 MiB |

  - All 358 warnings are `excluded by the build configuration`, and the streams have no `calls` edges. Against the defaults of [contract.md](contract.md#limits), the longest line is 3,162 bytes of 16 MiB, the most records are 7,607 of 4,000,000, and the largest stream is 1,770,564 bytes of 1 GiB.
  - Both streams pass a throwaway checker of the rules and the canonical form of [contract.md](contract.md), which is not in the repository. Wall time is that of a whole run on a warm module cache, and peak memory is the largest resident set of the analyzer or one of its `go` commands.
  - A second run gives identical bytes, and so does a run on a writable copy of each module in another directory.
  - In sqlite, 40 of the 53 `init` function IDs carry a `#N` suffix, because several `init` functions share a file (§12, question 5). No ID occurs twice in either stream.
  - Both modules are read from the module cache, `$(go env GOMODCACHE)/<module>@<version>`, where `go mod download <module>@<version>` puts a module. The commits are the `Origin.Hash` of `$(go env GOMODCACHE)/cache/download/<module>/@v/<version>.info`.
  - The analyzer runs with `GOPROXY=off`. For `golang.org/x/tools`, one `go mod download` run in its directory, outside the analyzer and from `proxy.golang.org` only, fetched the four modules that the cache lacked: `github.com/google/go-cmp` v0.6.0, `github.com/yuin/goldmark` v1.4.13, `golang.org/x/net` v0.61.0, and `golang.org/x/telemetry` v0.0.0-20261009151841-97e8ea77aa2a. Before that, the analyzer wrote an empty graph with one `error` diagnostic for this module. The sqlite module and its dependencies were already in the cache.
  - To regenerate, build the analyzer ([development.md](development.md#go-analyzer)), then run these from `plugins/go-analyzer`, with `$out` set to a directory outside the repository:

    ```bash
    mod=$(go env GOMODCACHE)
    (cd "$mod/golang.org/x/tools@v0.52.0" && GOWORK=off GOFLAGS= GOPROXY=https://proxy.golang.org go mod download)
    ./go-analyzer -goos linux -goarch amd64 "$mod/golang.org/x/tools@v0.52.0" > "$out/x-tools-v0.52.0.jsonl"
    ./go-analyzer -goos linux -goarch amd64 "$mod/modernc.org/sqlite@v1.61.1" > "$out/modernc-sqlite-v1.61.1.jsonl"
    ```
- Document the commands that build, test, and format the code, and the command that regenerates the golden snapshots, in [development.md](development.md), in the same change as the first code. Done.

**Completion criterion:** The analyzer reproduces the golden snapshot byte for byte, and a snapshot of a real project exists.

Real data comes first because layout decisions made on a hand-written toy graph do not survive contact with a real one. Declarations are part of that data: without them the containment tree is flat, and Phase 1 could judge neither the containment layout nor the third axis.

### Phase 1 — Risk Spikes (time-boxed)

- Before starting, record in this document the length of the time box, the tasks on which the 2D and 3D views are compared (for example, "list every package that depends on X" and "follow a path from A to B"), and what would make the raylib integration count as fragile. Done. The parameters below were set on 2026-11-30, before any spike code existed.

  - **Time box.** The box is 5 working days, from the start of work on the spike harness to the decision step. The raylib + Dear ImGui integration may be sent back for a new plan at most twice, whether the cause is a needed change of approach, a missing tool or permission, or a failure whose cause is not found. If a fragility criterion is still unmet after the second return, or when the box runs out, raylib counts as fragile and the fallback of §8 is taken: keep Dear ImGui and replace raylib with SDL3 or GLFW plus OpenGL.
  - **Fragility criteria.** raylib counts as fragile when any of these is unmet.

    | ID | Area | Met when | Evidence |
    | --- | --- | --- | --- |
    | F1 | Build | A clean checkout builds the spike in the dev shell with only the commands in [development.md](development.md). The build needs no override or patch of a Nix package, no `LD_LIBRARY_PATH` or other run-time environment fix, and no change to vendored code beyond those recorded in `third_party/README.md`. Declaring `rlgl` procedures against the system raylib is expected and does not count, because `vendor:raylib/rlgl` does not link under nixpkgs' Odin (verified). | The log of a build from a clean checkout, and `third_party/README.md` |
    | F2 | Platforms | On Wayland and on X11, raylib's log names the expected GLFW platform (`PLATFORM: DESKTOP (GLFW - Wayland)` or `PLATFORM: DESKTOP (GLFW - X11)`) and the radeonsi renderer. The scripted runs exit 0, and so do 10 consecutive short runs per platform, each with a non-blank screenshot. There is no crash, hang, or log line at WARNING or above, except GLFW error 65548. A Wayland client can neither read nor set its window position, and raylib logs that error for it. | The logs, exit codes, and screenshots of the runs |
    | F3 | Rendering | In the screenshots of both platforms, Dear ImGui text is legible, clipping is correct, and the panel and the 3D scene compose correctly. Both survive a window resize. `imgui.CHECKVERSION` passes. | Screenshots of both platforms before and after a resize, and the log of the run |
    | F4 | Input | The project owner tries these by hand on both platforms: opening tree nodes by click, scrolling the panel, typing into the text input (letters, Backspace, arrows, Enter; Escape does not quit), resizing the window, and orbit, pan, and zoom in the view. While the pointer or the keyboard focus is in the panel, the camera does not move. | The project owner's hands-on check |
    | F5 | Frame time | With the whole `golang.org/x/tools` snapshot drawn (every node and import edge) at 1280 x 800 without vsync, the median frame time is at most 16.7 ms, in 2D and in 3D. | Frame-time measurements of both views |
    | F6 | Glue | The Dear ImGui backend uses only raylib's public API and the `rlgl` procedures that libraylib exports, never GLFW handles or raylib internals. It needs at most two workarounds for raylib or GLFW defects, and each one is recorded. | The backend's source, and the recorded workarounds |

    HiDPI is not judged, because the only display is one 1920 x 1200 panel at scale 1.
  - **Platforms.** Wayland is the KDE session as it is. X11 is XWayland, selected with `XDG_SESSION_TYPE=x11` while `DISPLAY` is set. raylib's log then names `PLATFORM: DESKTOP (GLFW - X11)`, and without it `PLATFORM: DESKTOP (GLFW - Wayland)` (verified). Unsetting `WAYLAND_DISPLAY` does not switch to X11, because `libwayland` then connects to `wayland-0`, and raylib still logs Wayland (verified). A real Plasma X11 session (`startplasma-x11` is installed) is optional and is checked only if the project owner wants it.
  - **Comparison.** The tasks run on `golang.org/x/tools` v0.52.0 and `modernc.org/sqlite` v1.61.1, the snapshots of Phase 0. The 2D view is the containment layout seen from the top, with the third axis unused. The 3D view offers two meanings for the third axis:
    - **Import layer.** A package's height is the length of its longest import chain, as the spike computes it: an external package, or a package that imports nothing, is layer 0; every other package is one more than the highest layer among the packages it imports; an import that would close a cycle is ignored. In x/tools it runs from 0 to 10 (9 when the imports of external packages are not counted).
    - **Containment depth.** Each containment level is a terrace above its parent.

    Each timed task is done once in 2D and once in 3D with import layer. The two views get different but equivalent targets, so that the second attempt is not answered from memory, and which view goes first alternates between tasks. Per task, an in-app timer gives the seconds, and the correctness and a note are recorded. The panel never lists importers or imports. During the timed tasks it runs in task mode, where its tree stops at packages, so the answers, including the method counts, come from the view. Package names are relative to the module path, and the answers were found on the snapshots when the tasks were set.

    | Task | What is done | 2D target | 3D target | Data set | Recorded |
    | --- | --- | --- | --- | --- | --- |
    | T1 fan-in | List every package of the module that imports the target | `go/ssa`: 14 importers | `go/analysis/singlechecker`: 13 importers | x/tools | Seconds, correctness, a note |
    | T2 path | Find the shortest import path between two packages | `cmd/bundle` to `internal/event/core`: 4 hops, unique (`cmd/bundle`, `go/packages`, `internal/gocommand`, `internal/event`, `internal/event/core`) | `cmd/callgraph` to `go/types/objectpath`: 4 hops, unique (`cmd/callgraph`, `go/packages`, `go/gcexportdata`, `internal/gcimporter`, `go/types/objectpath`) | x/tools | Seconds, correctness, a note |
    | T3 locate | Find every type with the given name and say which has more methods | `Cursor`: `go/ast/astutil` has 9 methods and `go/ast/inspector` has 24 | `Program`: `go/loader` has 3 and `go/ssa` has 17 | x/tools | Seconds, correctness, a note |
    | T4 overview (untimed) | Judge whether the containment layout stays readable at the overview and after zooming into the largest package | The 2D view | The 3D view, once with each meaning | x/tools, and sqlite, whose package `lib` holds 3,857 of its 4,653 nodes | A judgment per view and meaning, and a note |
  - **Judgment.** The screenshots and measurements come first. Then the project owner runs the spike by hand on Wayland and X11 with this task list. That run is also the only check of F4, because no input-injection tool such as `xdotool` or `ydotool` is installed. The project owner then states both decisions of the completion criterion, and they are recorded in this document.
  - **Dear ImGui** (§12, question 15). The sources and the Odin bindings are vendored copies under `third_party/`, with no change to the flake. Two archives are fetched, once each over HTTPS, into new empty directories outside the repository, and nothing in them is executed. The project owner approved these two downloads and no others.

    | Source | Pinned at | License |
    | --- | --- | --- |
    | `odin-imgui`: gitlab.com/L-4/odin-imgui | Commit `bbb0a7c6ed72dc80444eee6ce05238b55937dd53` of 2026-11-17 | MIT |
    | Dear ImGui: github.com/ocornut/imgui | Tag `v1.93.0-docking`, commit `b916186e66aa3c02b72c6ca17455516512ed8049` | MIT |

    - `odin-imgui` commits the generated bindings for Dear ImGui v1.93.0-docking, so neither Python nor `dear_bindings` is needed. The shell's `g++` and `ar` build the static library, so clang is not needed either.
    - Kept: `third_party/imgui/`, Dear ImGui's core sources and license, unmodified; and `third_party/odin-imgui/`, the package files the spike needs. The one local change is in `imgui.odin`, whose foreign import `system:c++` becomes `system:stdc++`, because libc++ is neither in the dev shell nor in the local Nix store.
    - The change that adds these files records the sources, commits, archive checksums, licenses, kept files, and that local change in `third_party/README.md`, and links it from [AGENTS.md](../AGENTS.md).
    - `third_party/build-imgui.sh` compiles the static library with `g++` into `third_party/odin-imgui/imgui_linux_x64.a`, which git ignores.
    - The backend that connects Dear ImGui to raylib is written in Odin in the spike, on `rlgl` and raylib's input procedures.
  - **Spike code.** The spike is `spikes/phase1-viewer/` (package `main`), and its headless part is `spikes/phase1-viewer/model/`: the snapshot reader, the containment layout, and their tests. Nothing is added under `core/`, so a negative result removes nothing there. In every outcome, the pull request is merged with a merge commit and contains the docs (the parameters, the results, and the decisions), `LICENSE`, `third_party/`, and the spike as the record of the evidence, documented as throwaway. `third_party/` stays in every outcome, because the fallback keeps Dear ImGui.

    | Outcome | What follows |
    | --- | --- |
    | raylib stays | Phase 2 builds `core/` fresh and uses the spike only as a reference. The reader is rewritten to the validation rules of [contract.md](contract.md), not promoted. |
    | raylib is fragile | The spike stays as the record of the failure. Its `model` package and screenshot harness are what a fallback spike reuses. |
    | The third axis is dropped | The 3D code stays only in the spike. |

- raylib + Dear ImGui in Odin on NixOS/KDE, under Wayland and X11: a window, a 3D scene, and one panel with a tree and a text input. Done.
- Load a real snapshot, apply the containment layout, and compare 2D with 3D. Done.

**Results.** The work ran from 2026-11-30 to the decisions on 2026-12-01, well within the time box of 5 working days, with no return to the planner.

*Fragility criteria.* All six are met.

| ID | Result | Evidence |
| --- | --- | --- |
| F1 | Met | From a copy of the working tree without ignored files (a copy, not a fresh git clone), the documented commands build the spike. The link fails, as documented, until `third_party/build-imgui.sh` has built the library, and then the build exits 0. The binary runs on both platforms with `LD_LIBRARY_PATH` removed. The only change to vendored code is the one recorded in `third_party/README.md` (`system:c++` to `system:stdc++`). |
| F2 | Met | On both platforms the log names the expected GLFW platform and the radeonsi renderer (AMD Radeon 680M, Mesa 26.3.1). The scripted runs (`smoke`, `ui`, `tasks`, `overview`, `pick`) and 10 of 10 short runs per platform, first with raylib alone and again with Dear ImGui, exit 0 with non-blank screenshots. The only WARNING lines are GLFW error 65548 on Wayland. The screenshots of the two platforms are byte-identical. |
| F3 | Met | Dear ImGui text is legible, clipping is correct, the panel and the scene compose before and after a resize, and `imgui.CHECKVERSION` passes (`imgui: 1.93.0 layout check passed`). When the real snapshots were drawn, a texture state that the backend had left bound was found and fixed (boxes were drawn transparent, and the ground grid was missing). After the fix every screenshot is right. |
| F4 | Met, on the project owner's report | The project owner ran the checks on Wayland and on X11 and reported no problem on either. |
| F5 | Met | The largest median frame time is 12.4 ms, against the limit of 16.7 ms (see Measurements). |
| F6 | Met | The backend uses raylib's public API and the `rlgl` procedures that libraylib exports (`rlSetClipPlanes` and `rlGetTextureIdDefault` were added when the real snapshots were drawn), never a GLFW handle or a raylib internal. Workarounds: 0 for GLFW and, counted conservatively, 1 for raylib: the backend's texture reset at the end of `impl_render`, needed because `rlSetTexture(0)` does not restore raylib's default texture. The limit is 2. |

*Tasks.* The project owner did the tasks on Wayland and on X11 and reported no problem with the answers and no notes. The timer logs hold one timed task per platform, both in 3D with import layer: 53.4 s on Wayland and 43.1 s on X11. Which task was timed is not recorded. No task was timed in 2D, so there is no 2D-versus-3D time comparison, and the judgment rests on the screenshots and the owner's report, as the judgment method allows. The screenshots are 30 task pictures per platform, one per subject and view.

| Task | What the screenshots show |
| --- | --- |
| T1 fan-in | 2D is clearest for `go/ssa`. 3D with import layer is clearest for `go/analysis/singlechecker`, whose 13 importers float apart above it. |
| T2 path | Neither view shows a 4-hop path in one picture, because only the selection's direct imports and importers are highlighted, so the path is found by stepping through selections. In 3D the towers hide `internal/event/core`. |
| T3 locate | 2D is clearest: the method cells are labelled grids whose counts (9, 24, 3, 17) can be read exactly. In 3D with import layer some method names are missing. In 3D with containment depth, `go/loader`'s `Program` cannot be read. |
| T4 overview | Untimed. In 2D the x/tools overview is readable at package level, and `go/ssa` down to the type level. 3D with import layer separates the packages by layer. 3D with containment depth is dense, with front towers hiding the back rows. sqlite's `lib` is a flat slab, so 3D adds nothing there. More in the paragraph on the containment layout below. |

*Measurements.* Median frame time in milliseconds with the whole snapshot drawn, at 1280 x 800, without vsync, with 4x MSAA, and with the panel and labels on:

| Snapshot, platform | 2D | 3D, import layer | 3D, containment depth |
| --- | --- | --- | --- |
| x/tools, Wayland | 11.9 | 11.9 | 12.0 |
| x/tools, X11 | 12.4 | 12.0 | 12.1 |
| sqlite, both platforms | 9.7 to 9.8 | 9.7 to 9.8 | 9.7 to 9.8 |

The 95th percentile stays below 13 ms and the maximum at or below 15.6 ms. A `-o:speed` build gives the same times, so the cost is raylib's immediate-mode submission and the driver. Loading and layout, from the spike's `-stats`: x/tools (5,361 nodes and 2,213 `imports` edges) loads in about 78 ms, each layout meaning takes about 2.5 ms, and the peak memory is about 11.6 MiB. sqlite (4,653 nodes and 112 `imports` edges) loads in about 51 ms, and its peak memory is about 10.5 MiB. The layout hashes are identical across runs.

*Containment layout* (§12, question 3). At the overview of x/tools (1280 x 800), 99.8 percent of the leaf boxes are at least 2 px wide (`small_cell_share`, the share of leaf boxes whose smaller side is under a given size, is 0.0017 at 2 px, 0.017 at 4 px, and 0.79 at 8 px). Boxes are therefore visible but most names are not: only the larger packages are labelled, and the declarations become readable after zooming in. sqlite's `lib` holds 3,857 of its 4,653 nodes and is one unlabelled grid of about 8 px cells at the overview, readable only when zoomed well inside. There 3D adds nothing, because `lib` is a flat slab (sqlite's highest import layer is 3). Edges in the module mode form a hairball at the overview in both views, while the highlighted edges of a selection stay clear because the rest is dimmed. The 2D containment layout is readable at package level on both real projects.

**Decisions.** The project owner made both decisions on 2026-12-01.

- **raylib stays.** The project owner chose between "raylib stays" and "replace raylib". Design Phase 2 builds the viewer on raylib 6.2 (nixpkgs, GLFW 3.4) with Dear ImGui v1.93.0-docking through the vendored odin-imgui bindings and an Odin rlgl backend. The owner's reason, as stated in the option they chose: every fragility criterion F1 to F6 is met, and their hands-on run on Wayland and on X11 showed no problem. The fallback of §8 (SDL3 or GLFW plus OpenGL) is not taken.
- **The third axis stays, and its one meaning is the import layer.** The project owner chose among "stays as import layer", "stays as containment depth", "stays with the meaning decided later (switchable)", and "dropped, 2D only". Containment depth is therefore not a meaning of the third axis. The owner's reasons: after the hands-on run they found 3D easier to understand than 2D overall (their words, translated: "3D, after all"); the import layer is the 3D view that the timed runs used, and its height shows the layering of the imports; and in the screenshots containment depth was the most occluded view. A known problem, recorded with the decision for later phases: tall towers hide low packages behind them (in T2's screenshots, `internal/event/core` cannot be seen in 3D). The import layer as the spike computes it (`import_layers` in `spikes/phase1-viewer/model/graph.odin`): an external package, or a package that imports nothing, is layer 0; every other package is one more than the highest layer among the packages it imports; an import that would close a cycle is ignored.
- **The spike code.** The outcome is "raylib stays", with the third axis kept: in the outcome table under Spike code above, the row "raylib stays" applies, and the row "The third axis is dropped" does not. Everything stays in the repository as merged: `spikes/phase1-viewer/` (with `model/`), `third_party/`, and `LICENSE`. Nothing is removed. The spike is the record of the evidence and is throwaway. Design Phase 2 builds `core/` fresh and uses the spike only as a reference, the Dear ImGui backend and the 3D drawing included. The reader is rewritten to the validation rules of [contract.md](contract.md), not promoted.

**Completion criterion:** Two decisions are recorded in this document: whether raylib stays, and whether the third axis stays and what it means. Met: see Decisions above.

### Phase 2 — Core and Viewer on the Package Graph

- Headless packages: snapshot reader and validator, graph indexes and queries, layout. Tested without a display. Done: `core/snapshot`, `core/graph`, `core/layout`, and `core/view`, the viewer's state without a window.
- Viewer: camera, picking, selection, search, highlighting, detail panel with sites, in the 2D top-down view and in the 3D view with the import layer (§8). Done: `core/renderer`, `core/ui`, and the window of `core/yggdra`.
- Analyzer process management: start, concurrent pipe reading, timeout, exit code. Done: `core/plugin`, with a stop sequence, and the Go analyzer stops its `go` commands on SIGTERM and SIGINT.
- `open`, `scan`, and `view`. Done: `core/yggdra`.

[core.md](core.md) has the rules of the packages, and [development.md](development.md#core-and-viewer) the commands.

**Completion criterion:** `yggdra open <dir>` shows the package import graph of a real repository. Met: see Results. The interactive path, with a real mouse and keyboard, is not run by any script, and the project owner's hands-on check of it was performed in Phase 4 (below).

**Results.** The work ran on 2026-12-01, with the tests of each behavior written first. The machine is the one of Phase 1 (AMD Radeon 680M, Mesa 26.3.1, KDE Plasma, 1280 x 800 window, no vsync), with Go 1.27.3 and Odin `dev-2026-11`. This section is the record of design Phase 2 as it ended, before Phase 3 added declarations and calls to the picture: its snapshots are those of Phase 0, without `calls` edges, and its counts are of that time.

*Conformance.* The reader accepts every sample of `fixtures/snapshots/valid` and `golden` and rejects each of the 60 samples of `invalid` with the rule and the line of `manifest.json`. It reads the two real snapshots in 73 ms (x/tools) and 42 ms (sqlite), validation included, in the test build. `yggdra scan` reproduces the five golden snapshots and the two real snapshots byte for byte: x/tools v0.52.0 (5,361 nodes, 2,213 edges, 0 errors, 31 warnings) and modernc.org/sqlite v1.61.1 (4,653 nodes, 112 edges, 0 errors, 327 warnings), each in about 1 s from the module cache with `GOPROXY=off`. The 281 tests of the seven `odin test` packages pass (snapshot 62, graph 24, layout 20, plugin 15, view 65, renderer 47, yggdra 48), with no leak, and so do the Go tests of the analyzer. A copy of the committed tree made with `git archive` builds with the commands of [development.md](development.md#build) and passes all of them.

*Completion criterion.* `bin/yggdra open <dir> --script tour -- -goos linux -goarch amd64` runs the analyzer, validates its output, opens the viewer, and exits 0 on golang.org/x/tools v0.52.0, modernc.org/sqlite v1.61.1, and golang.org/x/mod v0.42.0, on Wayland and on X11. The screenshots show the package import graph in 2D and in 3D, the selected package in magenta with its importers in cyan and what it imports in orange, and the details panel listing the sites of its imports. `scan` followed by `view` of the saved file gives the same pictures: no pixel differs by more than 12 in a channel. The repository's own `plugins/go-analyzer` is one package with no imports edge between module packages, so `tour` and `pick` refuse it with status 2 and a line that says why. `smoke` runs on it (10 steps, 2D and 3D, `all` edge mode with the 32 imports to external packages), and the first eight steps of `panel` pass, including the details with the sites of its imports.

*Frame time.* The mean frame time of `open` on x/tools over 300 frames at 1280 x 800, without vsync, with the panels and the labels on (limit 16.7 ms):

| View | Wayland | X11 |
| --- | --- | --- |
| 2D | 2.39 ms | 2.40 ms |
| 3D, import layer | 2.07 ms | 1.93 ms |

The spike's median with every node of x/tools drawn was about 12 ms (Phase 1). The viewer of Phase 2 drew the 229 groups and the 304 packages as boxes and the 2,213 `imports` edges as lines, and no declarations.

*Platforms.* Wayland is the KDE session as it is, and X11 is XWayland (`XDG_SESSION_TYPE=x11`). raylib's log names `GLFW - Wayland` and `GLFW - X11`. The only `WARNING` lines are the GLFW error 65548 lines of Wayland. Of the 61 screenshots that a Wayland run and its X11 twin wrote, none differs (0.000 % of the pixels differ by more than 12 in a channel).

*Screenshots.* All 21 Wayland screenshots of the `tour` runs on the three repositories were read: the overviews in 2D and 3D, the selected package with its importers and imports, the search that finds it, the details with an entry open to its sites, and the Snapshot tab. So were the `all` edge mode of the analyzer's own module, its details with the sites of its imports, and the `incomplete` status bar of `fixtures/snapshots/valid/all-features.jsonl`. The screenshots of the X11 runs are pixel-identical to those of Wayland, and the `view` run on the saved x/tools scan is pixel-identical to the `open` run.

*Hands-on check by the project owner.* Not performed in Phase 2 (performed in Phase 4, §9). The check would cover what no script can: orbit, pan, and zoom with a real mouse, the keys, the panels' scrolling, resizing and closing the window, on Wayland and on X11 ([development.md](development.md#run) has the commands). The project owner was asked for it after the work, and on 2026-12-01 chose to merge without it. The interactive path (real input through `input_from_raylib`, vsync with the 60 FPS target, and closing the window with its button) was therefore verified in Phase 2 only by the synthetic input of the scripted runs and by short starts under `timeout`, in which the window opened on the platform that raylib's log names and `timeout` ended it.

**Decisions.** The reasons are the project's, as they were when the work was planned.

- **The main package is `core/yggdra`, and the programs go to `bin/`.** `bin/` is ignored by git, and it holds `yggdra` and `go-analyzer`, so the lookup next to the executable (§4) works in development. Packaging is not in scope.
- **`core/view` is a headless package.** The selection, its roles, the drawn edges, and the rows of the panels are decided without a window, so that they are written test first and run without a display (§11).
- **The reader has a JSON parser of its own.** `core:encoding/json` accepts trailing commas, leading zeros, and raw control characters, turns a lone surrogate escape into U+FFFD, wraps an integer beyond 64 bits, and reports a repeated key only as an opaque error. Each would accept an invalid stream or report the wrong rule. Where the contract leaves a rule open, the reader's choices are in [core.md](core.md#choices).
- **The command line uses UNIX-style flags**, as §4's example (`--output`) does.
- **Only groups and packages were drawn.** Declarations were reached through the panels, and a selected declaration highlighted its package. Phase 3 changed this, as planned: every declaration and method has a layout box now, and expanding and collapsing show them (Phase 3 Decisions, below).
- **The analysis runs on the main thread before the window opens.** The viewer has nothing to show before the analysis ends, so no UI thread exists to block, and a failed analysis opens no window. `core/plugin` blocks the caller and has no cancel hook: the core stops an analyzer only when its timeout passes or its output passes the stream size limit.
- **All external packages stay in one group**, and the default edge mode hides their edges (question 9, below).

*Limits.* The names of boxes that another box hides are drawn over it. The status bar names the box under the pointer one frame late. The built-in font has no glyphs for non-Latin names. A diagnostic row is cut at the panel's edge, with its whole text in a tooltip, and the panels are 280 and 320 pixels wide. The scripts `pick` and `tour` need an imports edge between two module packages, and `panel` fails on a package with a long list of imports ([core.md](core.md#scripted-runs)).

### Phase 3 — Declarations and Calls

- Extend the Go analyzer to `calls` edges with certainty. Done: `established` edges to declarations, `unresolved` edges for the calls whose target cannot be named, the targets outside the module as external nodes, and the fixture `fixtures/go/calls` ([go-analyzer.md](go-analyzer.md)).
- Expand and collapse in the viewer, with aggregated edges derived in the core. Done: `core/graph` derives the call class of every edge and the edges aggregated between the visible boxes of an expansion, `core/layout` gives every declaration and method a fixed box inside its container's, `core/view` holds the expansion, the shown edge kind, and the roles and edges over the aggregated graph, and the viewer draws the declarations and the aggregated calls and lets the user expand and collapse boxes ([core.md](core.md)).

**Completion criterion:** The MVP Definition of Done (§13). Met: every item has recorded evidence, in the table under Results. The interactive path, with a real mouse and keyboard, is not run by any script, and the project owner's hands-on check of it was performed in Phase 4 (below).

**Results.** The measurements of the analyzer and the core on real modules ran on 2026-12-02, on the machine of Phases 1 and 2 (16 processors), with Go 1.27.3 and Odin `dev-2026-11`. The expanding and collapsing in the viewer and the Definition of Done were built and checked later the same day, with the tests of each behavior written first, and their results follow the measurements.

*Real projects with calls.* The two modules of Phase 0 were analyzed again from `$(go env GOMODCACHE)/<module>@<version>`, with `-goos linux -goarch amd64`, no build tags, and no download: the analyzer runs with `GOPROXY=off`, and the cache already held every dependency. Phase 0's table above stays as history, and the commits are the same. This one has the same rows and adds the `calls` edges by class, the external declaration nodes, the analyzer without calls, and the reader's time. A `calls` edge is *concrete* when its target is a function or a method of a type, an *interface method* edge when its target is a method whose parent is an interface, and *unresolved* when it has no target.

| | `golang.org/x/tools` | `modernc.org/sqlite` |
| --- | --- | --- |
| Version | v0.52.0 | v1.61.1 |
| Packages: in the module / external | 215 / 92 | 13 / 36 |
| Nodes in the module: types / interfaces / functions / methods | 796 / 54 / 1,978 / 2,229 | 68 / 18 / 4,260 / 259 |
| External declaration nodes: types / interfaces / functions / methods | 144 / 30 / 518 / 566 | 28 / 11 / 257 / 104 |
| Nodes, all | 6,622 | 5,054 |
| Edges: `imports` / `calls` | 2,213 / 15,714 | 112 / 26,590 |
| `calls` edges: concrete / interface method / unresolved | 14,122 / 1,158 / 434 | 26,159 / 63 / 368 |
| Sites of those `calls` edges | 21,618 / 1,818 / 1,174 | 61,875 / 80 / 534 |
| Diagnostics | 31 warnings, no errors | 327 warnings, no errors |
| Records | 24,582 | 32,085 |
| Stream size | 6,244,353 bytes | 9,718,452 bytes |
| Longest line | 5,465 bytes | 79,159 bytes |
| Most sites on one edge | 104 (`calls`, concrete) | 1,213 (`calls`, concrete) |
| Wall time, 8 runs | 1.07 to 1.17 s | 2.51 to 2.61 s |
| Peak memory, 8 runs | 637 to 665 MiB | 819 to 844 MiB |
| Wall time, 8 runs, analyzer without calls | 0.74 to 0.85 s | 1.27 to 1.33 s |
| Peak memory, 8 runs, analyzer without calls | 310 to 343 MiB | 381 to 391 MiB |
| Reader, 4 runs of the test build | 188 to 285 ms | 292 to 389 ms |

- **Consistency.** The reader accepts both streams, and so does `yggdra scan`, which validates what the analyzer writes. No ID occurs twice, every source and target of a `calls` edge is a node, every established edge has a target, no unresolved edge has one, and no ID contains `[`. Every site of a `calls` edge is an opening parenthesis in the source file: 24,610 sites in x/tools and 62,489 in sqlite, none wrong (a throwaway script, not in the repository).
- **Where the calls go.** Of the 15,280 established `calls` edges of x/tools, 8,429 end in an external declaration (4,199 functions, 3,447 methods of types, and 783 methods of interfaces) and 6,851 in the module (3,182, 3,294, and 375). Of the 26,222 of sqlite, 9,998 end outside (7,453, 2,513, and 32) and 16,224 inside (15,980, 213, and 31). By source, x/tools has 9,031 edges from functions, 6,414 from methods, 50 from `init` functions, and 219 from packages (their initializers), and sqlite has 25,966, 554, 58, and 12. In x/tools 5,116 of the established edges stay inside one package, and the others join 1,884 ordered pairs of packages; in sqlite 15,540 stay inside, and the others join 92 pairs. Of those pairs, 1,833 and 90 are also an `imports` edge, so at the level of packages nearly every calls line repeats an imports line.
- **The largest edge.** In both streams the longest line is the `calls` edge with the most sites. In sqlite it runs from the package `modernc.org/sqlite/lib` (its package-level initializers) to `modernc.org/libc#Int32FromInt32`, with 1,213 sites in 79,159 bytes, so the largest edge is a concrete one. The most sites on one unresolved edge are 65 in x/tools and 22 in sqlite, and on one interface-method edge 13 and 5. Unresolved edges are one per source (434 and 368 sources).
- **What the calls cost.** The records grow from 7,607 to 24,582 (x/tools) and from 5,094 to 32,085 (sqlite), and the streams from 1,770,564 to 6,244,353 bytes and from 1,076,400 to 9,718,452 bytes. The analyzer of the commit before Phase 3 (`b9af7ee`), built and run in the same session, gives streams of the byte count and record count of Phase 0's two streams again, so the rows without calls compare like with like. The calls add about 0.3 s to x/tools and 1.2 s to sqlite, and roughly double the peak memory. The type information that the calls need (`NeedTypesInfo`, kept for every package that the loader type-checks) is the change that [go-analyzer.md](go-analyzer.md#loading) names as raising the memory of a large load. The contract limits neither, and the default timeout is 600 s, so nothing changes.
- **Limits.** The limits of [contract.md](contract.md#limits) stay as they are. The longest line is 79,159 bytes of 16 MiB (0.47 %, 212 times below), the most records are 32,085 of 4,000,000 (0.80 %, 125 times below), the largest stream is 9,718,452 bytes of 1 GiB (0.91 %, 110 times below), and the nesting depth is 3 of 8. The most sites on one edge, 1,213, is far from the 16 MiB line (about 65 bytes a site, so about 258,000 sites would reach it), so the contract needs no cap on sites.
- **Reader.** `test_read_real_snapshots` of `core/snapshot` reads and validates the streams in 188 to 285 ms (x/tools) and 292 to 389 ms (sqlite) in the unoptimized test build, over four early runs: three of the test alone and one of the whole package, whose other tests share the processors. Phase 2 measured 73 and 42 ms on the streams without calls. Two later runs of the whole package took 505 and 638 ms (x/tools) and 757 and 803 ms (sqlite), both on a busy machine (other programs were running, and the load average read right after the second run was 11.8 on 16 processors). The bound of the test, 1 s, held every time, with a margin of 2.6 at the worst quiet reading and 1.2 at the worst busy one; Phase 4 removed it (decision Q4). The tests of `core/graph` and `core/layout` pin the new counts and pass within their bounds: the graph builds in 2.3 to 6.0 ms, and each layout takes 0.13 to 1.04 ms, against the 100 ms bound (two runs of each, the second on the busy machine).
- **Determinism and isolation.** For each module, the 8 timed runs gave identical bytes, and so did a run on a writable copy of the module in another directory, a run inside `unshare -rn` (a network namespace with no device but a loopback one), and `bin/yggdra scan <dir> --output <file> -- -goos linux -goarch amd64`. The headers say `cgo_enabled: false` and `downloads: false`, and the analyzer printed nothing on stderr. x/mod passes the same checks.
- **`golang.org/x/mod` v0.42.0** analyzes the same way: 721 nodes (11 packages in the module and 33 external, 471 declarations in the module and 206 external), 1,070 edges (109 `imports` and 961 `calls`, of which 870 are concrete, 68 interface method, and 23 unresolved, with 1,410 sites), no diagnostic, 1,793 records, 365,018 bytes, a longest line of 1,240 bytes, at most 24 sites on one edge (an unresolved one), 0.67 to 0.72 s, and 338 to 376 MiB.
- **The external group.** Declarations of external packages are nodes now, so the weight rule of Phase 2's layout (a package weighs 1 plus its nodes) would make the external group weigh 1,350 of 6,622 in x/tools, 436 of 5,054 in sqlite, and 239 of 721 in x/mod. That is 0.2039, 0.0863, and 0.3315 of the root square, and the boxes that `core/layout`, which still had that rule when this was measured, gave the group were 0.2033, 0.0857, and 0.3308 of it (the gap between boxes explains the difference). With a weight of 1 per external package the group weighs 92 of 5,364 (0.0172) in x/tools, 36 of 4,654 (0.0077) in sqlite, and 33 of 515 (0.0641) in x/mod. Phase 2's overview, which had no external declaration nodes, gave 89 of 5,361 (0.0166) and 35 of 4,653 (0.0075). The owner chose the weight of 1 (Decisions, below), and `core/layout` has it now: the group's box is 0.01664 of the root square in x/tools and 0.00723 in sqlite, and every group and package box is the one that Phase 2 drew (compared box by box with Phase 2's layout code on the three real snapshots, with their external declarations left out, and on five golden snapshots, without a difference).
- **Packages that only calls reach.** Three external packages of x/tools (`github.com/yuin/goldmark/parser`, `github.com/yuin/goldmark/renderer`, and `hash`) and one of sqlite (`hash`) are not imported by any package of the module. Each is reached by the calls of one interface method (`hash.Hash.Sum`, `parser.Parser.Parse`, and `renderer.Renderer.Render`), so each is an external package node with an interface node and a method node. That is why the packages grew from 304 to 307 and from 48 to 49. The groups did not change (229 and 15).

*Boxes and aggregated edges.* Every node has a box now: a package's types, interfaces, and functions tile its inner rectangle and a type's or interface's methods tile theirs, so that x/tools has 6,622 boxes besides its 229 directories and sqlite 5,054 besides 15. A layout takes 2.4 to 6.5 ms for x/tools and 1.7 to 7.5 ms for sqlite in the unoptimized test build, against the bound of 100 ms. The core derives the class of every `calls` edge from the kinds of its nodes (it reads no ID) and the edges aggregated between the visible boxes of an expansion, one aggregate for each source box, target box, and class, with the member edges and their sites kept as evidence. Under the start of the viewer (directories open, packages closed) x/tools has 2,366 aggregated `calls` and 2,213 aggregated `imports`, with everything expanded 15,714 and 2,213, and with only the two root groups open 5 and 2 (sqlite: 118 and 112, 26,590 and 112, and 5 and 2). Deriving the visible set takes 0.2 to 0.5 ms and both kinds of aggregate 13 to 19 ms on the two real snapshots in the unoptimized test build. The aggregates of the `imports` kind under the start are the `imports` edges one for one, and the walks over them equal the neighbourhoods of Phase 2 (a test pins this on four fixtures, a nested layout, and the real snapshots), which is why the Phase 2 overview did not change.

*Conformance.* The 356 tests of the seven `odin test` packages of Phase 2 pass (snapshot 62, graph 49, layout 23, plugin 15, view 92, renderer 67, yggdra 48, against 281 at the end of Phase 2), and so do the 123 of `tools/corecheck`, with no leak or bad free. So do the Go tests of the analyzer, `go vet`, `gofmt`, `go mod tidy -diff`, the format check, and the two runs with `YGGDRA_ANALYZER` (the real analyzer stopped with SIGTERM, and `scan` compared with the six golden snapshots): `sh tools/check.sh` ends with `check.sh: all checks passed`. The reader accepts every sample of `fixtures/snapshots/valid` and `golden` and rejects each of the 60 samples of `invalid` with the rule and the line of `manifest.json`. `fixtures/go/calls` and its golden snapshot pin every row of the calls table of [go-analyzer.md](go-analyzer.md) and every reading below it.

*Definition of Done.* The runs of this table were made on 2026-12-02 with the programs built from the committed tree by the commands of [development.md](development.md#build). `<x/tools>`, `<sqlite>`, and `<x/mod>` are `golang.org/x/tools` v0.52.0, `modernc.org/sqlite` v1.61.1, and `golang.org/x/mod` v0.42.0 in the module cache, and `<saved>` is the file that `bin/yggdra scan <x/tools> --output <saved> -- -goos linux -goarch amd64` wrote. A screenshot is named by its script and its number.

| # | Item of §13 | Result | Evidence |
| --- | --- | --- | --- |
| 1 | The native Odin viewer launches locally on Linux | Met | `bin/yggdra open <module> --script tour -- -goos linux -goarch amd64` and the same with `--script calls` exit 0 on x/tools, sqlite, and x/mod, on Wayland and on X11: 12 runs, each of which ran the analyzer, validated its output, and opened the window that raylib's log names. No script refused a module. All 51 Wayland screenshots of these runs were read: the overviews in 2D and 3D, the selected package with its importers and imports, the search, the details with an entry open to its sites, and the Snapshot tab (`tour` 60 to 66), and for `calls` the overview, the kind `calls`, the mode `all`, an expanded package, the subject declaration, its interface and unresolved entries open, the 3D view, the collapsed package, and a collapsed directory with an aggregated entry open (`calls` 70 to 79) |
| 2 | The Go analyzer runs as a separate process, with no network access and no cgo | Met | `core/plugin` starts `bin/go-analyzer` as a child process and reads its standard output (§5). Every header says `cgo_enabled: false` and `downloads: false` (checked on the snapshots of x/tools, sqlite, and x/mod). The measurements above: the 8 runs per module gave identical bytes, and so did a run inside `unshare -rn`, and the analyzer printed nothing on stderr. Here: `bin/yggdra scan <x/tools>` inside `unshare -rn`, where `/proc/net/dev` lists a loopback device only, exits 0 and writes the same file (6,622 nodes, 17,927 edges, 31 warnings) as outside it |
| 3 | Packages, imports, declarations, and calls are extracted from a real Go module | Met | x/tools: 307 packages (215 in the module, 92 external); 5,057 declarations in the module (796 types, 54 interfaces, 1,978 functions, 2,229 methods) and 1,258 external (144, 30, 518, 566); 2,213 `imports` edges; 15,714 `calls` edges: 14,122 concrete, 1,158 interface method, and 434 unresolved, with 21,618, 1,818, and 1,174 sites. sqlite: 49 packages (13 and 36); 4,605 declarations in the module (68, 18, 4,260, 259) and 400 external (28, 11, 257, 104); 112 `imports`; 26,590 `calls`: 26,159, 63, and 368, with 61,875, 80, and 534 sites. The scans of this phase reproduce these numbers, and every one of the 24,610 and 62,489 sites of the calls is an opening parenthesis in the source (a throwaway script, not in the repository) |
| 4 | Analyzing the same input twice yields byte-identical snapshots | Met | The measurements above: 8 runs per module, a run on a writable copy, a run in `unshare -rn`, and `scan` give identical bytes. The golden tests compare the analyzer with the six golden snapshots byte for byte, in Go and in Odin (`yggdra-analyzer`). Here: two `scan` runs of x/mod write identical files (sha256 `ee361751…`), and the scans of x/tools and sqlite equal the snapshots of the measurements byte for byte |
| 5 | The core rejects invalid snapshots and names the offending line | Met | `bin/yggdra view fixtures/snapshots/invalid/reference-kind-calls-target.jsonl` exits 1 with `yggdra: <path>:6: reference-kind: edge: target of a calls edge`, and `count-mismatch.jsonl` with `yggdra: <path>:7: count-mismatch: complete: the counts differ from the records`, as `manifest.json` says. All 56 samples that need no lowered limit do the same with their own rule and line. The four `limit-exceeded` samples are invalid only under the lowered limits of the manifest, which the command line cannot set; the reader's conformance tests, which pass in the full check, run them with those limits |
| 6 | A saved snapshot can be loaded and explored, with camera controls and node selection | Met | `scan <x/tools>` writes `<saved>` (6,244,353 bytes) and opens no window, and `bin/yggdra view <saved>` with `--script smoke`, `--script pick`, `--script tour`, and `--script calls` exits 0 on both platforms. All 15 screenshots of `smoke` and `pick` were read: the orbit, the pan, and the zoom, F2, the mode `all`, a resized window, the hover and the click that select a package and give its importers and imports their roles in 2D and in 3D, and the click on nothing. The screenshots of `tour` and `calls` are pixel-identical to those of the `open` runs of row 1, which were read, and show the expanding and collapsing. The camera and the selection are driven by synthetic input (Hands-on check, below) |
| 7 | Incoming and outgoing dependencies and their source sites can be inspected for a selected node | Met | The details list the edges of a node in both directions, each entry with its class and its number of sites: `Imports (9)` and `Imported by (73)` of `go/analysis` in x/tools (`tour` 62), `Calls (60)` of the method `builder.expr0` of `go/ssa` (`calls` 74), and `Called by (3)` of the method `stmt.query` of sqlite (`calls` 74). An entry opens to its sites, one `file:line:col` each. Read: an imports entry open (`panel` 27 on `fixtures/snapshots/golden/basic.jsonl` and `tour` 65), the interface entry and the unresolved entry of a declaration open (`calls` 75 and 76 on x/tools, sqlite, and x/mod, and on `golden/calls.jsonl`), and an aggregated entry of a collapsed directory open to its sites (`calls` 79: `bytes`, 28 edges and 104 sites, below `go/ssa`, with rows such as `go/ssa/mode.go:76:19`). No script opens a concrete calls entry of a declaration or an incoming entry: `panel` opens a calls entry only when the first declaration has outgoing calls, and `Blank` of `basic.jsonl` has none. The concrete entries that were opened are an aggregated one (`calls` 79) and the imports entries, and the tests of `core/view` pin the sites of an entry |
| 8 | Interface calls and unresolved calls are visibly distinct from calls to concrete declarations | Met | In the `calls` runs a call to a function or to a method of a type is a solid line, a call to a method of an interface a dashed line shifted beside the solid ones, and an unresolved call a red cross on a corner of the box that makes it, with no line. `golden/calls.jsonl` 72 shows the dashed line from `calls` to `io` beside the solid lines to `dep`, `fmt`, and `strings`, and 74 `Mixed` in magenta with a solid and a dashed orange line to `other`; x/tools 71 and 72 show a cross on each package box whose own or hidden nodes make unresolved calls (434 sources make them). The details name the class in its colour: `established` in white, `established, interface method` in violet, and `(no target)  unresolved` in orange (`calls` 74 to 76 on x/tools, sqlite, x/mod, and `golden/calls.jsonl`). The legend, which no script opens, was opened in a throwaway build made outside the repository, and its text explains the solid line, the dashed line, the red cross, the colours of the roles, and the double-click |
| 9 | A snapshot with error diagnostics is shown as incomplete | Met | `bin/yggdra view fixtures/snapshots/golden/broken.jsonl --frames 60 --screenshot <file>` exits 0, and the status bar of the screenshot starts `incomplete (21 errors)` in orange and goes on `16 nodes, 5 packages (2 external), 3 imports, 0 calls, 1 warning` |
| 10 | `scan` and `view` can be used independently | Met | `scan <x/tools>` exits 0 without opening a window: its log has only the three `yggdra:` lines of the analysis. A copy of `bin/yggdra` alone in a new directory, with no `go-analyzer` next to it, runs `view <saved> --script smoke` and exits 0 on both platforms, with the 9 screenshots equal to those of the normal run; its `scan` exits 1 with `the analyzer … does not exist` and writes no file |
| 11 | Viewing a snapshot needs no internet connection or browser | Met | `unshare -rn timeout 180 bin/yggdra view <saved> --script smoke --out-dir <dir>` exits 0 on Wayland and on X11, with the 9 screenshots equal to those of the normal run. The window opens inside the network namespace because the compositor's and XWayland's sockets are files, which a network namespace does not hide. A search of `core/` for `core:net`, `http`, `xdg-open`, and `browser` finds no line: nothing under `core/` imports `core:net`, speaks HTTP, or starts a browser |

*Frame time.* Phase 2 measured the mean frame time of `open` on x/tools over 300 frames at 1280 x 800 without vsync: 2.39 ms in 2D and 2.07 ms in 3D on Wayland, and 2.40 and 1.93 ms on X11. This phase's machine was not as quiet: another job kept the load average at 24 to 27 on 16 processors during every run below, so its numbers do not compare with Phase 2's. To compare anyway, the program of the commit before Phase 3 (built with the same command) ran beside this one in the same session, alternating, on its own snapshot of x/tools (Phase 0's stream, which the analyzer of that commit reproduces: 1,770,564 bytes and 7,607 records). The runs are `view <file> --frames 300` in the default state of each program (the kind `imports`, every directory open, every package closed), three runs each, in ms:

| Program and snapshot | Wayland, 2D | Wayland, 3D | X11, 2D | X11, 3D |
| --- | --- | --- | --- | --- |
| Phase 2, without calls | 5.86 to 5.98 | 4.88 to 5.65 | 6.04 to 6.31 | 4.82 to 5.63 |
| Phase 3, with calls | 7.46 to 7.69 | 6.53 to 7.17 | 7.39 to 7.95 | 6.77 to 7.28 |

On the same load, the default state costs about 1.3 times what it did in Phase 2, and stays far under the limit of 16.7 ms. The cause is not profiled. The mean frame time of the `calls` run (a measurement for Phase 4, not a pass criterion), with calls shown, was 38.79 ms on Wayland and 40.04 ms on X11 for the `open` run on x/tools, and 38.23 and 39.39 ms for `view <saved>` (98 frames); 30.15 and 30.14 ms on sqlite (98 frames); 30.20 and 19.50 ms on x/mod (90 frames); and 29.04 and 25.46 ms on `golden/calls.jsonl` (90 frames). Each is the mean over every frame of a script, among them the frames that write a screenshot, so it is not the frame time of a user's interaction, and it was taken under the load above. A trial run of the `calls` script on x/tools while the viewer was being built gave 15.46 ms, on a machine whose load was not recorded.

*Platforms.* Wayland is the KDE session as it is, and X11 is XWayland (`XDG_SESSION_TYPE=x11`). raylib's log names `GLFW - Wayland` in the 17 windowed runs on Wayland and `GLFW - X11` in the 17 on X11, and all 34 exit 0. The only `WARNING` lines are the GLFW error 65548 lines of Wayland (51, three per run), and X11 has none. Of the 129 screenshots that a Wayland run and its X11 twin wrote, none differs by a single byte, and the screenshots of the `open` runs on x/tools equal those of the `view` runs on the saved file.

*Screenshots.* Read, from the Wayland runs: all 51 of the `tour` and `calls` runs of `open` (row 1), all 15 of `smoke` and `pick` on the saved file, all 10 of `calls` on `golden/calls.jsonl`, 4 of the 17 of `panel` on `golden/basic.jsonl` (23, 25, 27, and 28), the one of `broken.jsonl`, and the legend. Not read one by one: the other 13 of `panel` (20 to 22, 24, 29 to 34, 40, 41, and 50), and the X11 screenshots, which are byte-identical to the Wayland ones. The `smoke` screenshots of the run with `yggdra` alone and of the run in the network namespace are equal to those of the normal run. They show what the checks of the scripts say: the declarations as boxes inside their package, with their names in its header band, dashed lines beside solid ones, red crosses, the aggregated lines of a collapsed directory, the details with their classes in colour, and sites opened. The overview of x/tools in the kind `calls` is legible but dense: 2,366 aggregated calls and a cross on every box with unresolved calls.

*Hands-on check by the project owner.* Not performed, for Phase 2 or for Phase 3 (performed in Phase 4, §9). It would cover what no script can: orbit, pan, and zoom with a real mouse, the keys, the double-click on a box that expands or collapses it (the scripts send it as synthetic input), scrolling the panels, resizing and closing the window, on Wayland and on X11 ([development.md](development.md#run) has the commands). The interactive path (real input through `input_from_raylib`, vsync with the 60 FPS target, and closing the window with its button) was therefore verified in Phases 2 and 3 only by the synthetic input of the scripted runs and by short starts under `timeout`. The items of §13 are met by the recorded evidence above, which is what they ask for.

**Decisions.** The project owner answered nine questions on 2026-12-02, before the work began, each between options that were listed with their costs. The reasons are those of the options they chose.

- **One kind of edge at a time (§12, question 10).** An edge-kind switch, `imports` or `calls`, sits beside the edge modes and starts at `imports`; the edge mode, the hops, and the roles of a selection follow the shown kind, so with `calls` a selection highlights what it calls (orange) and what calls it (cyan), aggregated to the visible boxes. Reasons: at the level of packages nearly every calls line repeats an imports line (1,833 of the 1,884 pairs of packages joined by calls in x/tools), so both kinds at once would draw two lines between most pairs; orange and cyan keep one meaning; and Phase 2's overview is unchanged at the start. The cost: the two kinds are never seen at once.
- **Classes by line style, and a cross for what has no target (§12, question 10).** Calls to concrete functions and methods are solid lines. Calls to a method of an interface are dashed lines shifted sideways, so that they never hide a solid one, and both keep the usual line colours. An unresolved call has no target and so no line: a box whose own or hidden nodes make unresolved calls has a red cross on a corner of its top. The details name the class of each calls entry (`established`, `established, interface method`, `unresolved`), and the legend explains all three. Reasons: orange and cyan keep meaning direction, and classes shown only in the panels would be the weakest reading of "visibly distinct" (§13).
- **What lies inside one box has no line.** Calls (or imports) whose two ends fall into the same visible box are not drawn. The details of that box list them under `Calls inside` or `Imports inside`, with their counts and sites. Reason: a loop mark would be another mark to read, and its label would compete with the names of the boxes.
- **The start is Phase 2's overview.** Every directory is expanded, every package, type, and interface collapsed, the edge kind is `imports`, the edge mode `module`, and the hops 1. Reason: Phase 2's overview, framing, and scripts stay as they were, and calls are one click away. §8 first said that the view starts collapsed. That is read as the packages and types being closed, not as only the root directories being boxes, and §8 now says so.
- **Boxes never move.** Every type, interface, and function has a box inside its package's box, and every method one inside its type's or interface's, weighted 1 plus its methods by the same squarified treemap; in 3D a declaration stands on its package's top and a method on its type's. The boxes are computed once: expanding shows a container's children inside it, collapsing hides them, and a collapsed box keeps its size. Reasons: a stable mental map, which [core.md](core.md) had prepared by making a package a leaf, simplicity, and a layout that stays a function of the graph alone.
- **The project tree is the expansion.** There is one state: the tree's open rows are the view's expansion. Opening a directory, package, type, or interface row (its arrow, or a double-click on its box) shows its children as boxes, and closing it hides them; a selection made in the search, the details, or the view opens the rows above it, so that it has a box. Reasons: one source of truth, nothing new to learn, and a tree that always says what the view shows. The cost: the tree starts long, and the `panel` script and the tree's tests changed.
- **One external group (§12, question 9).** The contract carries only an ID and a name for an external package, the owner decided on 2026-12-01 that it does not change for this, and the core reads no ID and knows no language. So the external packages stay one group, which opens and closes like any directory, so that its edges aggregate into one box. Question 9 is resolved for the MVP. Any grouping by module or by the standard library waits for a later version of the contract.
- **An external package weighs 1.** Called external declarations are nodes, but every group and package box stays exactly where Phase 2 put it, and an expanded external package shows its called declarations inside that small box. Reasons: the overview that the owner evaluated stays, and the module stays the focus. The cost: the declarations of an expanded external package are small, about a unit across or less at the overview of x/tools and sqlite, and come into view only when zoomed in. Under the rule that every node counts, the group would take 0.2033 of the root square in x/tools and 0.0857 in sqlite, and with the weight of 1 it takes 0.0166 and 0.0072.
- **Calls in a body that is no node are not recorded (the calls table of [go-analyzer.md](go-analyzer.md)).** The body of `func _()`, of a method `func (T) _()`, of a duplicate declaration, and of a method whose receiver a type error keeps from being a type node has no node to be the source of an edge, so it makes none, and the stream stays valid (a test shows it). Reason: such a body cannot be called, or a type error already covers it. The owner also accepted these readings of the table, which go-analyzer.md records: a called method expression (`T.M(x)`, `I.M(x)`) is a call to that method; a method value or a function that is referred to and not called is no call; `defer` and `go` calls are calls; calls in an `init` function have it as their source, and calls in a function literal inside a package-level initializer have the package; a package-level interface of an external package is an external interface node; a method promoted through embedding (also an interface embedded in a struct or in another interface) targets the type that declares it; a call through a named constraint targets that interface's method, while an in-place constraint or an in-place interface embedded in a named one is unresolved; and a call of an instantiated generic targets the uninstantiated declaration.

*Known limits and risks.* The viewer's limits are in [core.md](core.md#limits): in 3D a line from a declaration to a package on a lower layer can pass under the box of its own package and show only where it comes out; external declarations are tiny at the overview; the tree lists every directory and package from the start and a long list of details rows is clipped by the panel; and a red cross marks every box with unresolved calls, so on x/tools the crosses and the lines of the kind `calls` are dense. Two more are known:

- **Gaps in the evidence.** No script opens an individual concrete calls entry of a declaration or an incoming entry to its sites (row 7), and no scripted run shows the legend, which is closed until opened (row 8). The first is a limit of the `panel` and `calls` scripts, the second of the program's start state.
- **Not fixed: the Phase 1 spike's test.** The throwaway spike's model test (`spikes/phase1-viewer/model`) pins the counts of Phase 0's snapshots, so with `YGGDRA_SPIKE_SNAPSHOTS` pointing at the real snapshots of this phase it fails 1 of its 16 tests (`expected node_count to be 5361, got 6622`). The spike is the record of Phase 1, is not changed, and is not in `tools/check.sh`; its own snapshots are Phase 0's.

### Phase 4 — Validation on Real Projects

- Measure layout, rendering (nodes, edge lines, labels), picking, and search on graphs of thousands of nodes or more. Optimize only what the measurements show. Done: x/tools, sqlite, libc, and the Go distribution's `std` and `cmd` (up to 24,264 nodes) were measured, and the measurements found 12 misses of the owner's targets, all of them states with an expanded package. The optimization of the drawing (phases 6 to 8 of this work) changes no pixel, and the measurements after it leave 2 misses, cmd `package-selected` in 2D on Wayland and on X11, which the owner accepted as a known miss (decision Q7 A).
- Check extracted relationships against the source of real projects. Done: a program that shares no code with the analyzer read the source of six real projects again, and every `imports` and `calls` edge and site agrees with it and every call without an edge is accounted for, with 0 mismatches. The check found nothing to change.
- Promote the contract to `schema_version` 1 once compatibility is needed. Done: `schema_version` stays 0. Nothing outside this repository writes or keeps a snapshot, every format change still updates the analyzer, the core, the fixtures, and the tests together, and the first need for compatibility is Phase 6's comparison of the snapshots of two commits.

**Completion criterion:** On real graphs of up to 24,264 nodes, the states that a user reaches have a p95 frame time of at most 16.7 ms and the changes that a user makes take at most 100 ms (decision Q2 A), the extracted relationships agree with the source, and the version of the contract is decided. Met, except for the known misses that the owner accepted (decision Q7 A): cmd `package-selected` in 2D, 19.68 ms on Wayland and 18.96 ms on X11 (Known limits and risks, below).

**Results.** The runs below were made on 2026-12-02 with Go 1.27.3 for linux/amd64, with the programs built from the committed tree by the commands of [development.md](development.md#build), and with no network: the module cache already held every dependency, and nothing was written into the module cache or into GOROOT.

*Relationships against the source.* Phase 3 checked only that every `calls` site is an opening parenthesis in the source (24,610 sites in x/tools and 62,489 in sqlite). This check is stronger. A program that shares no code with the analyzer reads the text of the source again, and what it finds is compared with every `imports` and `calls` edge of six real snapshots and accounted against every call that has no edge. The program, the scripts, the logs, and the verdict files are throwaway evidence in the plan directory of this work. They are not in the repository.

- **The six snapshots.** Each was written by `bin/yggdra scan <dir> --output <file> -- -goos linux -goarch amd64`, with no download: x/tools v0.52.0, sqlite v1.61.1, x/mod v0.42.0, and libc v1.79.0 from the module cache, and the Go distribution's `std` (`$(go env GOROOT)/src`) and `cmd` (`$(go env GOROOT)/src/cmd`) of Go 1.27.3, which the analyzer takes as targets ([go-analyzer.md](go-analyzer.md#packages)). The streams of x/tools, sqlite, and x/mod are the bytes of Phase 3's table (6,244,353, 9,718,452, and 365,018), and a second run of all six wrote the same bytes, the same samples, and the same verdict files.
- **What the program reads.** It uses only the Go standard library (`go/build` and `go/parser`; no `go/packages`, no `go/types`) and never reads a snapshot. For the directory of every package node of the module it lists the non-test Go files that `go/build` accepts for GOOS linux, GOARCH amd64, cgo off, and no tags (leaving out, as `Import` does, a file that imports `"C"` and a file in package `documentation`: 22 files, all of them importing `"C"`, in std and cmd); every import spec, with the position of its opening quote; and every call expression, with the position of its opening parenthesis, the shape of its callee and the callee's last identifier, its number of arguments, and its enclosing top-level declaration (none, a function, a method with the base type of its receiver, or an `init` with its ordinal in its file). To tell what an identifier callee names, it uses go/parser's own resolution of identifiers within a file, the top-level names of the package's files, and those of the imported packages whose source is in GOROOT or in the module itself; it computes no type. The Go files that it leaves out are exactly the files that the snapshot warns about (`excluded by the build configuration`) in the same directories, in all six modules.
- **The checks.** The method, the sample sizes, the orderings, and the acceptance of 0 mismatches were fixed before the first run, except where the last bullet says otherwise.
  - *(I) imports, every edge.* Every site of every `imports` edge is the opening quote of an import spec of a listed file in the source package's directory whose path is the target's ID without `go:` (with `vendor/` before it in std and `cmd/vendor/` in cmd, where the go command resolves the import to the vendor directory), and every import spec that names a package is a site of the edge from that package to that target.
  - *(C1) calls, every edge.* Every site of every `calls` edge is the opening parenthesis of a listed call. The call's enclosing declaration gives the edge's source by the rules of [go-analyzer.md](go-analyzer.md#node-ids) (a function, an `init` with `#k` from the second of a file on, a method with the receiver's base type, the package for a variable or constant initializer), and for an established edge the callee's last identifier is the target's name. A site whose callee shape that rule cannot read is reviewed by hand.
  - *(C3) calls, every edge where the syntax tells the callee. Added to the plan.* A call of a function that the package declares has that function as its target, a call through a variable is unresolved, a conversion has no edge, and a call of a name qualified by an import has its target in the imported package (or is unresolved when that package's source declares the name as a variable). It covers 221,324 of the 368,739 sites.
  - *(C2) calls, by hand.* In x/tools, sqlite, and std, the 10 edges of each class (concrete, interface method, unresolved) with the smallest SHA-256 of `kind + "\n" + source + "\n" + target` (the target empty for an unresolved edge) were printed with their first site and two lines of source around it, and each got a written verdict read from the source: the callee resolves to the target declaration (the receiver's type for a method, the interface whose type literal declares an interface method, the uninstantiated declaration for a generic), or, for an unresolved edge, which row of the calls table it is. 90 verdicts.
  - *(R) calls with no edge.* Every listed call that is the site of no `calls` edge goes into one bucket, automatically: a built-in, a function of package unsafe, a conversion to a type literal, a conversion to a type or interface node of the module, a direct call of a function literal, `.Error()` with no arguments, a call inside a declaration that is no node, `suspicious` (the callee names a function, a method, or a function value, so an edge was expected), or `unclassified`. Every `suspicious` call, and the 15 `unclassified` calls with the smallest SHA-256 of `file:line:col` in each of x/tools, sqlite, std, and cmd, got a written verdict that names the rule of the calls table that makes it no edge, or MISSING. 74 verdicts.

- **The numbers.** Every row is a count over one snapshot. The calls listed are the sites plus the calls with no edge, in every module.

  | | x/tools | sqlite | x/mod | libc | std | cmd |
  | --- | --- | --- | --- | --- | --- | --- |
  | Package nodes of the module (directories read) | 215 | 13 | 11 | 30 | 353 | 192 |
  | Go files listed (left out by the configuration) | 535 (31) | 261 (327) | 22 (0) | 91 (1,264) | 1,704 (1,101) | 930 (106) |
  | `imports` edges / sites | 2,213 / 3,350 | 112 / 364 | 109 / 145 | 137 / 208 | 2,618 / 5,597 | 2,790 / 5,568 |
  | `calls` edges: established / unresolved | 15,280 / 434 | 26,222 / 368 | 938 / 23 | 11,621 / 41 | 51,950 / 1,038 | 81,247 / 829 |
  | `calls` sites | 24,610 | 62,489 | 1,410 | 26,903 | 80,983 | 172,344 |
  | Calls listed | 30,487 | 213,447 | 2,059 | 143,825 | 122,295 | 198,206 |
  | Calls with no edge | 5,877 | 150,958 | 649 | 116,922 | 41,312 | 25,862 |
  | built-in | 4,338 | 252 | 514 | 185 | 17,446 | 10,132 |
  | function of package unsafe | 23 | 1,082 | 0 | 83 | 445 | 65 |
  | conversion to a type literal | 137 | 1,283 | 18 | 757 | 623 | 274 |
  | conversion to a type node of the module | 153 | 40 | 2 | 68 | 5,361 | 639 |
  | direct call of a function literal | 105 | 44 | 14 | 1,428 | 210 | 187 |
  | `.Error()` | 32 | 18 | 9 | 0 | 147 | 59 |
  | in a declaration that is no node | 0 | 0 | 0 | 0 | 0 | 1 |
  | `suspicious` | 0 | 0 | 0 | 0 | 4 | 10 |
  | `unclassified` | 1,089 | 148,239 | 92 | 114,401 | 17,076 | 14,495 |
  | Mismatches of (I), (C1), and (C3) | 0 | 0 | 0 | 0 | 0 | 0 |
  | Hand verdicts: (C1) sites / (C2) / (R) | 2 / 30 / 15 | 0 / 30 / 15 | 0 / – / – | 0 / – / – | 14 / 30 / 19 | 16 / – / 25 |

- **Outcome.** Every check passed with 0 mismatches, 0 wrong verdicts, and 0 MISSING. (I) covers all 7,979 `imports` edges and 15,232 sites, (C1) all 189,991 `calls` edges and 368,739 sites, and every listed call expression is either the site of an edge or in a bucket of the table (the calls listed are the sites plus the calls with no edge, in every module). The analyzer and its fixtures were not changed.
  - The 32 sites for review by hand in (C1) are explained by the calls table: 31 are calls of a local variable or parameter that is named like a built-in and shadows it (`print := func(...)` in go/types and x/tools, `close` assigned by `trace.Start`, `clear := func()` in the runtime, the parameter `new func() (*V, error)`), which is a call through a function value, and 1 is a method of cmd/compile/internal/syntax declared through the alias receiver `token` (`type token = Token`), whose source `Token.String` is what the rule for alias receivers gives.
  - The 90 verdicts of (C2) found every established edge to resolve to its target, and every unresolved edge to be a call through a variable, a parameter, a field of function type, a returned function, a type assertion, or the `(*(*func(...))(unsafe.Pointer(&struct{ uintptr }{x})))(...)` form that the generated code of sqlite's `lib` uses for function pointers. An interface-method edge goes to the interface whose own type literal declares the method also when the call is made through an interface that embeds it (`io.ReadCloser` to `io.Reader.Read`, `ast.Expr` to `ast.Node.Pos`).
  - In (R), the 60 sampled `unclassified` calls are conversions (to predeclared types, to pointers to aliases of the package, to aliases and types of other packages such as `loader.Sym` (an alias in cmd's own `cmd/link/internal/loader`) and `token.Pos`, and to `unsafe.Pointer`), and the 14 `suspicious` calls are conversions to the type parameter of a generic receiver (`EI(x)` in internal/trace, `R(noResource)` in cmd/trace), which go/parser leaves unresolved. Of the 74 verdicts none is MISSING.
- **What the numbers allow.** (I), (C1), and (C3) look at every edge and site of their kind, so for them there is no sampling error. (C2) and (R) are samples, and 0 errors in `n` independent samples bounds the error rate at about 3/`n` with 95 % confidence: the 30 verdicts of each class of (C2) bound it at about 10 %, the 90 together at about 3.3 %, and the 15 `unclassified` samples of each module in (R) at about 20 %, the 60 together at 5 %. The three modules of (C2) are not independent draws of one population, so this is a reading, not a proof. The checks leave open the target of a call that goes through a method of a receiver or through a function value, which is about 40 % of the sites: it is checked in full by the callee's name and the enclosing declaration, and by the 90 verdicts, but the receiver's type is not recomputed, because the program computes no type. A `.Error()` call with no arguments that has no edge is taken for the method of the built-in `error` without checking the receiver (265 calls in the six modules), and a call through a function value that has no edge is found only where the syntax shows it (a variable, a field, a result).
- **Changes of method after the first runs.** They were made before any verdict was written. As first written, `suspicious` meant that the callee's last identifier equals the name of any function or method node of the module, which put 488 calls of x/tools, 2 of libc, 16,565 of std, and 1,853 of cmd there, all of them conversions, such as `uint64(x)` and `int(x)` (the modules have methods named `uint64`, `int`, and `Pointer`). That cannot be reviewed by hand and ignores what the identifier names, so it was replaced by a reading of what the syntax says the callee is: a plain identifier that go/parser or the package's top-level names make a function, a variable, or a constant, or that names nothing known (also through a dot import); a name qualified by an import that is a function node of that package or that the imported package's source declares as a function or a variable; any other selector (a method, or a field of function type); a dereferenced variable or field (`(*f)(x)`); and a callee that is the result of an expression. A review compared the two readings call by call: every call that the first reading flags and the second does not (the 488, 2, 16,565, and 1,853 above) is a conversion (to a predeclared type, to a type or an alias of the package, to a type of an imported package, or to a type parameter), each checked against its declaration in the source, and the second reading flags 14 calls that the first did not (4 in std and 10 in cmd). Every `unclassified` call (295,392 in the six modules) was checked the same way and is a conversion. The program also learned the declarations of the imported packages and go/parser's resolution of identifiers, (C3) was added, the review by hand of (C1) was widened to the unresolved sites of an identifier named like a built-in, and the `builtin` and `.Error()` buckets were made stricter than the first text, which moved no call in any of the six modules. The checks were tried on corrupted copies of a snapshot (a moved or deleted site, a changed source or target, a deleted edge, and wrong, missing, and extra verdicts) and failed where they should.

*Measurements.* This part measures and judges, and it changes no program: no optimization was made, no bound or build flag was touched, and no timing assertion was added. The runs were made on 2026-12-02 from the committed tree (commit e4ee0e2), built by the commands of [development.md](development.md#build), with Go 1.27.3, Odin dev-2026-11, GNU time 1.10, and no network. The machine has 16 processors (AMD Ryzen 7 7735HS) and 30,841 MiB of memory. raylib 6.2 drew through Mesa 26.3.1 (OpenGL 4.6) on an AMD Radeon 680M, in a 1280 x 800 window on a 1920 x 1200 display, on Wayland (the KDE session as it is, `GLFW - Wayland`) and on X11 (XWayland, `env XDG_SESSION_TYPE=x11`, `GLFW - X11`). The scripts, the throwaway program for the read, build, and layout (built against `core/` with `-collection`), the `-o:speed` builds, the logs, the tables, and the screenshots are in the plan directory of this work, not in the repository.

- **The snapshots.** The five largest of phase 3's six: x/tools, sqlite, and libc from the module cache, and the Go distribution's `std` and `cmd` of Go 1.27.3. A scan of all six with these programs wrote the same bytes as phase 3's files (every SHA-256 equal), so the analyzer did not change since. Every one is far inside the limits of [contract.md](contract.md): the largest share of a limit is 0.02881 of the stream size (cmd, 1 GiB) and 0.02625 of the records (cmd, 4,000,000).

| Snapshot | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| Version or Go release | v0.52.0 | v1.61.1 | v1.79.0 | Go 1.27.3 | Go 1.27.3 |
| Nodes (packages of the module, external packages) | 6,622 (215, 92) | 5,054 (13, 36) | 5,390 (30, 26) | 24,264 (353, 8) | 19,981 (192, 166) |
| Boxes (groups and nodes) | 6,851 | 5,069 | 5,422 | 24,632 | 20,181 |
| `imports` edges / sites | 2,213 / 3,350 | 112 / 364 | 137 / 208 | 2,618 / 5,597 | 2,790 / 5,568 |
| `calls` edges: concrete / interface method / unresolved | 14,122 / 1,158 / 434 | 26,159 / 63 / 368 | 11,620 / 1 / 41 | 49,327 / 2,623 / 1,038 | 79,503 / 1,744 / 829 |
| `calls` edges, total / sites | 15,714 / 24,610 | 26,590 / 62,489 | 11,662 / 26,903 | 52,988 / 80,983 | 82,076 / 172,344 |
| Warnings (diagnostics) | 31 | 327 | 1,283 | 1,213 | 137 |
| Records | 24,582 | 32,085 | 18,474 | 81,085 | 104,986 |
| Stream size (bytes) | 6,244,353 | 9,718,452 | 4,361,519 | 17,708,936 | 30,938,788 |
| Longest line (bytes) | 5,465 | 79,159 | 69,106 | 26,219 | 144,601 |
| Of the limits: longest line (16 MiB), records (4,000,000), size (1 GiB) | 0.00033 / 0.00615 / 0.00582 | 0.00472 / 0.00802 / 0.00905 | 0.00412 / 0.00462 / 0.00406 | 0.00156 / 0.02027 / 0.01649 | 0.00862 / 0.02625 / 0.02881 |

- **The load.** Before every timed run a script waited until the 1-minute load average was below 2.0 (polling every 30 s for at most 15 minutes) and wrote the result into the run's log, which starts and ends with `nproc` and `/proc/loadavg`. A run counts as LOADED when its gate was not reached or the load at its start or end was 2.0 or more. Another job (`logdb.test`, a `go test` of another session, seen in `loadwatch.log`) kept the load average between 1.1 and 1.9 and raised it above 2.0 from time to time. The gate was reached at each of the 82 runs, after waiting 9 s at most; the load at the start of a run was 0.57 to 1.97, and at its end 0.57 to 3.25. Three runs of the analyzer ended with a load of 2.0 or more and are marked LOADED below (x/tools run 2, libc run 3, cmd run 5). Every other run, including all the runs behind the other tables, was quiet by this rule. No windowed run was LOADED, and none was made again (a windowed run that the machine's load overtook would have been kept as evidence and repeated, at most twice; none was).
- **The analyzer** (`bin/go-analyzer` under GNU time -v, the output compared with the snapshot after each run: identical every time). Phase 3 measured x/tools at 1.07 to 1.17 s and 637 to 665 MiB, and sqlite at 2.51 to 2.61 s and 819 to 844 MiB, on another load. The memory is the same, the time is about a tenth higher on this machine. The one slow run of cmd (5.46 s, against 3.69 to 4.70 s in the other four) was not flagged by the load average; the LOADED runs are x/tools run 2 (1.25 s), libc run 3 (1.55 s), and cmd run 5 (3.79 s), inside the ranges.

| Snapshot | Runs | Wall time (s) | Maximum resident set (MiB) | Runs with a load of 2.0 or more |
| --- | --- | --- | --- | --- |
| x/tools | 3 | 1.24 to 1.27 | 638 to 657 | LOADED: run 2 |
| sqlite | 3 | 2.83 to 2.84 | 821 to 839 | none |
| libc | 5 | 1.44 to 1.55 | 453 to 456 | LOADED: run 3 |
| std | 5 | 1.64 to 1.69 | 633 to 669 | none |
| cmd | 5 | 3.69 to 5.46 | 1566 to 1598 | LOADED: run 5 |

- **Read, build, and layout, without a window** (a throwaway program, 5 repetitions on each snapshot, each from nothing; the median and, in parentheses, the minimum; the default optimization of the product build, then `-o:speed`). Reading the stream is the largest step before the first frame, 0.14 to 0.94 s with the default build and 0.03 to 0.19 s with `-o:speed`. Everything after it, the graph, both layouts, the state, `set_edge_kind(calls)`, and `set_expansion` with every box expanded, takes under 50 ms for every snapshot. The program is not the viewer: its largest resident set (cmd) is 59.2 MiB.

| Step: median (minimum), default / -o:speed, ms | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| snapshot.load_file | 273.46 (179.41) / 37.59 (37.30) | 288.65 (286.58) / 58.57 (57.75) | 139.74 (138.23) / 28.26 (28.15) | 569.08 (563.26) / 121.10 (118.52) | 937.68 (930.18) / 189.26 (186.66) |
| graph.build | 1.78 (1.64) / 0.39 (0.37) | 1.57 (1.53) / 0.37 (0.36) | 1.11 (1.09) / 0.21 (0.21) | 5.20 (5.14) / 1.53 (1.18) | 5.74 (5.65) / 1.57 (1.39) |
| layout.compute flat | 2.06 (1.81) / 0.72 (0.70) | 1.41 (1.37) / 0.51 (0.49) | 2.05 (2.00) / 0.72 (0.70) | 8.03 (7.92) / 3.10 (2.91) | 7.23 (7.11) / 2.64 (2.55) |
| layout.compute import_layer | 2.00 (1.91) / 0.73 (0.71) | 1.45 (1.43) / 0.50 (0.49) | 2.14 (2.11) / 0.69 (0.69) | 8.27 (8.06) / 2.99 (2.81) | 7.48 (7.36) / 2.53 (2.52) |
| view.make_state | 0.79 (0.76) / 0.20 (0.20) | 0.31 (0.30) / 0.05 (0.05) | 0.27 (0.27) / 0.04 (0.04) | 1.68 (1.65) / 0.40 (0.39) | 1.65 (1.62) / 0.36 (0.34) |
| view.set_edge_kind calls | 6.18 (5.95) / 2.26 (2.25) | 15.74 (15.65) / 5.43 (5.35) | 7.17 (7.11) / 2.38 (2.35) | 22.69 (22.48) / 8.61 (8.35) | 47.10 (46.87) / 16.69 (16.41) |
| view.set_expansion every box | 3.70 (3.55) / 1.03 (1.02) | 5.64 (5.59) / 1.54 (1.51) | 2.65 (2.57) / 0.66 (0.65) | 12.29 (12.19) / 3.66 (3.44) | 18.62 (18.25) / 5.07 (4.93) |

- **The env-gated tests** of `core/snapshot`, `core/graph`, and `core/layout` (`YGGDRA_REAL_SNAPSHOTS`, the unoptimized test build with memory tracking, 3 runs each; they know x/tools and sqlite only). All passed. Each was run as the whole package (as the documented command runs it, so the real-snapshot test shares the processors with the others) and with only its real-snapshot tests (`-define:ODIN_TEST_NAMES`). A layout takes 1.57 to 3.21 ms against the test's bound of 100 ms. The read, whose 1 s bound Phase 4 removed, takes 194 to 419 ms.

| Package | What | Snapshot | Whole package, 3 runs (ms) | Real-snapshot tests alone, 3 runs (ms) |
| --- | --- | --- | --- | --- |
| core/snapshot | read | x-tools-v0.52.0 | 251.48 to 272.43 | 194.10 to 196.03 |
| core/snapshot | read | modernc-sqlite-v1.61.1 | 375.25 to 419.24 | 302.82 to 308.70 |
| core/graph | build | x-tools-v0.52.0 | 2.68 to 2.89 | 2.35 to 2.40 |
| core/graph | build | modernc-sqlite-v1.61.1 | 2.28 to 2.62 | 2.22 to 2.28 |
| core/graph | aggregate Expanded | x-tools-v0.52.0 | 12.39 to 13.11 | 9.99 to 10.65 |
| core/graph | aggregate Expanded | modernc-sqlite-v1.61.1 | 16.87 to 17.18 | 16.80 to 16.91 |
| core/layout | layout Flat | x-tools-v0.52.0 | 2.20 to 2.23 | 2.00 to 2.36 |
| core/layout | layout Flat | modernc-sqlite-v1.61.1 | 1.57 to 1.61 | 1.57 to 1.68 |
| core/layout | layout Import_Layer | x-tools-v0.52.0 | 2.22 to 2.24 | 2.07 to 2.16 |
| core/layout | layout Import_Layer | modernc-sqlite-v1.61.1 | 3.09 to 3.21 | 3.05 to 3.16 |

- **Frames.** `bin/yggdra view <snapshot> --script bench --out-dir <dir> --max-seconds 900` under `timeout 1200` and GNU time -v, 3 runs on Wayland and 1 on X11 on each of the five snapshots, run in rounds (a round is one run of each snapshot). Every run exited 0, and the 20 runs of the product build drew 1,034 to 1,046 frames in 10.5 to 30.0 s. The only `WARNING` lines are the 3 lines of GLFW error 65548 in each Wayland run, and X11 has none. p50 and p95 are of the 60 measured frames of a state (3 for each character typed, 9 to 21 frames, for `search`), in milliseconds, as the median over the 3 Wayland runs and as the one X11 run.

| State, view: p50 / p95 of `total`, Wayland, median over 3 runs (ms) | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| overview-imports 2D | 2.84 / 3.73 | 1.08 / 1.53 | 1.07 / 1.75 | 4.74 / 5.33 | 3.49 / 4.29 |
| overview-imports 3D | 2.55 / 2.74 | 0.98 / 1.18 | 1.01 / 1.10 | 4.21 / 4.44 | 3.31 / 3.40 |
| overview-calls 2D | 2.81 / 3.03 | 1.09 / 1.68 | 1.05 / 1.86 | 5.22 / 5.60 | 3.59 / 4.10 |
| overview-calls 3D | 2.58 / 2.62 | 1.00 / 1.30 | 1.01 / 1.34 | 4.81 / 4.93 | 3.45 / 3.83 |
| overview-calls-all 2D | 3.53 / 4.58 | 1.09 / 1.42 | 1.07 / 1.49 | 5.07 / 5.68 | 4.18 / 4.67 |
| overview-calls-all 3D | 3.27 / 3.37 | 1.06 / 1.75 | 1.02 / 1.28 | 4.81 / 4.99 | 3.87 / 3.92 |
| package-calls 2D | 4.33 / 5.09 | 13.34 / 14.84 | 15.24 / 16.44 | 10.91 / 11.46 | 21.04 / 22.18 |
| package-calls 3D | 4.08 / 4.94 | 12.20 / 12.62 | 13.61 / 13.83 | 10.59 / 10.97 | 20.69 / 20.97 |
| package-selected 2D | 5.07 / 5.83 | 15.26 / 17.25 | 15.89 / 17.23 | 12.07 / 12.59 | 33.04 / 38.19 |
| package-selected 3D | 5.28 / 5.39 | 13.66 / 14.30 | 14.29 / 14.73 | 12.10 / 12.61 | 29.24 / 29.68 |
| everything-calls 2D (not judged) | 20.61 / 21.39 | 17.79 / 20.17 | 15.57 / 17.17 | 63.90 / 64.68 | 58.73 / 60.52 |
| everything-calls 3D (not judged) | 20.18 / 20.88 | 16.09 / 16.40 | 14.18 / 14.87 | 65.45 / 66.89 | 59.38 / 60.73 |
| everything-selected 2D (not judged) | 21.52 / 22.41 | 22.46 / 26.03 | 16.12 / 18.05 | 66.28 / 67.21 | 59.72 / 62.19 |
| everything-selected 3D (not judged) | 22.60 / 23.36 | 17.16 / 18.27 | 16.38 / 16.90 | 67.45 / 68.44 | 60.75 / 61.42 |
| search 2D | 3.78 / 6.50 | 2.03 / 2.23 | 2.01 / 2.56 | 11.57 / 13.51 | 8.34 / 12.74 |

| State, view: p50 / p95 of `total`, X11, 1 run (ms) | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| overview-imports 2D | 2.88 / 3.67 | 1.12 / 2.99 | 1.07 / 1.63 | 4.76 / 6.03 | 3.49 / 4.45 |
| overview-imports 3D | 2.49 / 2.88 | 0.99 / 1.04 | 1.01 / 1.37 | 4.32 / 4.67 | 3.29 / 3.31 |
| overview-calls 2D | 2.95 / 3.22 | 1.13 / 1.92 | 1.22 / 1.73 | 5.27 / 6.15 | 3.53 / 3.70 |
| overview-calls 3D | 2.61 / 2.66 | 0.99 / 1.04 | 1.03 / 1.55 | 4.87 / 5.36 | 3.41 / 3.89 |
| overview-calls-all 2D | 3.70 / 4.32 | 1.19 / 1.24 | 1.10 / 1.50 | 5.31 / 6.11 | 4.07 / 4.89 |
| overview-calls-all 3D | 3.33 / 3.40 | 1.02 / 1.08 | 1.04 / 1.43 | 4.95 / 5.60 | 3.94 / 4.66 |
| package-calls 2D | 4.42 / 4.97 | 13.58 / 15.13 | 15.16 / 16.69 | 11.09 / 11.89 | 21.04 / 22.18 |
| package-calls 3D | 4.04 / 4.23 | 12.06 / 12.51 | 13.65 / 14.67 | 10.59 / 10.77 | 20.74 / 20.96 |
| package-selected 2D | 5.14 / 6.07 | 15.31 / 17.28 | 15.51 / 16.84 | 12.10 / 13.05 | 33.11 / 37.67 |
| package-selected 3D | 5.36 / 6.94 | 13.63 / 14.14 | 14.19 / 14.75 | 12.08 / 12.28 | 29.37 / 29.77 |
| everything-calls 2D (not judged) | 20.71 / 22.25 | 17.68 / 20.02 | 15.36 / 17.07 | 63.95 / 66.01 | 58.85 / 60.96 |
| everything-calls 3D (not judged) | 20.30 / 21.03 | 16.09 / 16.96 | 14.21 / 15.26 | 66.34 / 68.28 | 59.30 / 59.93 |
| everything-selected 2D (not judged) | 21.41 / 22.27 | 22.30 / 25.97 | 16.13 / 17.93 | 66.92 / 68.56 | 59.79 / 61.70 |
| everything-selected 3D (not judged) | 22.52 / 23.29 | 17.29 / 18.44 | 16.34 / 17.23 | 67.66 / 68.98 | 60.41 / 61.13 |
| search 2D | 3.79 / 6.68 | 1.98 / 2.08 | 1.99 / 2.59 | 11.91 / 13.98 | 8.28 / 12.78 |

Each state is entered by one change and measured over 60 frames in which the pointer visits a 10 x 6 grid. The overviews (`overview-*`) are cheap: p95 of at most 6.15 ms on every snapshot, in both views and on both platforms. The states with an expanded package (`package-calls`, `package-selected`) are not: they draw 753 boxes on x/tools and 2,942 on std, but 3,921 on sqlite, 5,167 on libc, and 6,300 on cmd, and their frame time follows. Of the judged states those with a p95 over 8 ms are these, with their dominant sections (the largest p95 after `total`, and the largest among the parts that contain no other):

| Snapshot | State, view | p95 of `total`, Wayland (X11) | Largest section after `total`, Wayland (p95) | Largest part that contains no other (p95) |
| --- | --- | --- | --- | --- |
| sqlite | package-calls 2D | 14.84 (15.13) | draw 12.78 | boxes 9.83 |
| sqlite | package-calls 3D | 12.62 (12.51) | draw 11.50 | boxes 8.36 |
| sqlite | package-selected 2D | 17.25 (17.28) | draw 12.52 | boxes 9.72 |
| sqlite | package-selected 3D | 14.30 (14.14) | draw 11.64 | boxes 8.53 |
| libc | package-calls 2D | 16.44 (16.69) | draw 13.92 | boxes 12.14 |
| libc | package-calls 3D | 13.83 (14.67) | draw 12.78 | boxes 10.87 |
| libc | package-selected 2D | 17.23 (16.84) | draw 13.76 | boxes 11.97 |
| libc | package-selected 3D | 14.73 (14.75) | draw 13.14 | boxes 11.19 |
| std | package-calls 2D | 11.46 (11.89) | draw 8.98 | boxes 6.70 |
| std | package-calls 3D | 10.97 (10.77) | draw 9.17 | boxes 6.56 |
| std | package-selected 2D | 12.59 (13.05) | draw 9.29 | boxes 6.91 |
| std | package-selected 3D | 12.61 (12.28) | draw 9.38 | boxes 6.91 |
| std | search 2D | 13.51 (13.98) | ui 9.00 | ui 9.00 |
| cmd | package-calls 2D | 22.18 (22.18) | draw 19.75 | boxes 13.80 |
| cmd | package-calls 3D | 20.97 (20.96) | draw 19.23 | boxes 13.24 |
| cmd | package-selected 2D | 38.19 (37.67) | draw 21.91 | boxes 16.09 |
| cmd | package-selected 3D | 29.68 (29.77) | draw 19.30 | boxes 13.46 |
| cmd | search 2D | 12.74 (12.78) | ui 9.20 | ui 9.20 |

`draw` holds `boxes` and `lines`, so it is always the largest section after `total`; inside it the boxes cost more than the lines. The one state not dominated by `draw` is `search` on std and cmd, whose typing frames cost `ui` (Dear ImGui's new frame, the panels, and its render) 9.00 and 9.20 ms at p95. The states with every box expanded, which no control of the program reaches and which are recorded and not judged, are all dominated by `draw` (the boxes first), with p95 values like these:

| Snapshot | p95 of `total` of everything-calls and everything-selected, 2D and 3D, both platforms (ms) | Largest section after `total` |
| --- | --- | --- |
| x/tools | 20.88 to 23.36 | draw |
| sqlite | 16.40 to 26.03 | draw |
| libc | 14.87 to 18.05 | draw |
| std | 64.68 to 68.98 | draw |
| cmd | 59.93 to 62.19 | draw |

- **Changes and the search** (the time of the change plus the time of the first frame after it, in milliseconds, Wayland median and X11 in parentheses; the search runs `graph.search` once for each of five queries, with the panel's limit of 50 and all kinds).

| Change, view: ms of the change plus ms of the first frame after it, Wayland median (X11) | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| kind-calls 2D | 9.94 (10.36) | 18.26 (18.24) | 9.11 (8.94) | 31.17 (30.68) | 53.92 (53.47) |
| kind-calls 3D | 9.46 (9.47) | 18.37 (18.24) | 8.96 (9.43) | 30.22 (30.98) | 53.75 (53.71) |
| mode-all 2D | 3.67 (3.99) | 1.30 (1.26) | 1.39 (1.44) | 5.40 (7.30) | 4.36 (4.21) |
| mode-all 3D | 3.42 (3.41) | 1.23 (1.30) | 1.22 (1.21) | 4.95 (5.16) | 4.02 (4.11) |
| expand-package 2D | 11.00 (11.70) | 19.30 (19.13) | 17.45 (17.71) | 33.40 (33.95) | 51.79 (50.80) |
| expand-package 3D | 10.56 (10.53) | 18.76 (18.54) | 16.96 (16.73) | 33.84 (33.30) | 50.85 (50.89) |
| select-declaration 2D | 12.16 (12.14) | 15.76 (15.33) | 15.07 (15.67) | 13.99 (13.68) | 34.28 (35.40) |
| select-declaration 3D | 12.24 (12.06) | 14.89 (14.90) | 15.05 (14.94) | 13.27 (13.43) | 33.43 (33.19) |
| kind-imports 2D | 4.63 (5.10) | 1.61 (1.51) | 1.56 (1.53) | 6.54 (6.69) | 6.02 (5.86) |
| kind-imports 3D | 5.40 (4.48) | 1.57 (1.49) | 1.53 (1.62) | 6.46 (7.05) | 5.97 (5.87) |
| expand-everything 2D (not judged) | 25.23 (25.43) | 22.38 (22.46) | 17.27 (17.65) | 82.52 (84.61) | 78.50 (78.14) |
| expand-everything 3D (not judged) | 25.06 (25.49) | 22.52 (22.16) | 17.50 (17.22) | 86.17 (83.78) | 80.25 (80.22) |
| select-subject 2D (not judged) | 22.44 (22.19) | 22.58 (22.01) | 15.50 (15.76) | 71.39 (71.19) | 66.08 (65.92) |
| select-subject 3D (not judged) | 24.27 (24.07) | 19.10 (19.08) | 16.71 (16.59) | 72.46 (73.37) | 67.18 (67.31) |
| collapse-everything 2D (not judged) | 11.60 (11.47) | 19.59 (19.00) | 9.85 (9.41) | 32.76 (33.35) | 57.48 (58.06) |
| collapse-everything 3D (not judged) | 11.86 (11.64) | 19.28 (20.23) | 9.75 (10.21) | 33.41 (33.14) | 57.87 (57.41) |
| reset 2D (not judged) | 5.14 (4.51) | 3.26 (2.68) | 3.08 (2.89) | 8.65 (6.99) | 6.09 (5.47) |
| reset 3D (not judged) | 2.61 (2.52) | 1.18 (1.17) | 1.08 (1.16) | 4.30 (4.71) | 3.30 (3.34) |

| Snapshot | The five queries | Wayland median of each query, range (ms) | X11 (ms) | Slowest on Wayland |
| --- | --- | --- | --- | --- |
| x/tools | `s`, `ss`, `ssa`, `expr0`, `zzzzzz` | 1.10 to 3.32 | 1.04 to 3.31 | `ssa` 3.32 |
| sqlite | `s`, `sq`, `sqlite3`, `query`, `zzzzzz` | 0.55 to 2.56 | 0.58 to 2.49 | `query` 2.56 |
| libc | `l`, `li`, `libc`, `_do_glob`, `zzzzzz` | 1.00 to 1.79 | 1.17 to 1.84 | `zzzzzz` 1.79 |
| std | `r`, `ru`, `runtime`, `builtin`, `zzzzzz` | 3.23 to 9.04 | 3.13 to 8.93 | `ru` 9.04 |
| cmd | `s`, `ss`, `ssa`, `exprCheckPtr`, `zzzzzz` | 4.81 to 9.45 | 4.86 to 9.39 | `zzzzzz` 9.45 |

The judged changes cost at most 53.92 ms (cmd, `kind-calls`, 2D); the ones that the verdict does not judge (`expand-everything`, `select-subject`, `collapse-everything`, and `reset`) cost 1.08 to 86.17 ms as Wayland medians. A search takes 0.55 to 9.45 ms.

- **The viewer's memory** (the maximum resident set of the whole run, from GNU time -v). A run of the calls fixture with `--frames 30` already needs 133.6 to 134.1 MiB on Wayland (GLFW, Mesa, raylib, and Dear ImGui, with a snapshot of a few records), so most of the viewer's 154 to 183 MiB is not the snapshot's.

| Snapshot | Viewer's maximum resident set, Wayland, 3 runs (MiB) | X11, 1 run (MiB) | Throwaway program, load, build, layouts, state (MiB) |
| --- | --- | --- | --- |
| x/tools | 156 to 157 | 106 | 15.2 |
| sqlite | 156 to 159 | 105 | 19.6 |
| libc | 154 to 154 | 102 | 11.8 |
| std | 175 to 176 | 125 | 37.9 |
| cmd | 182 to 183 | 132 | 59.2 |

- **The platforms.** X11 against Wayland on the 55 judged states: the p95 of `total` is within -0.71 to 1.55 ms of the Wayland median (X11 is slower in 34 states, faster in 20, and equal in 1), and the two platforms agree about every target.
- **The `-o:speed` build** of the viewer (outside the repository; one bench run on Wayland on each snapshot, which the plan asked for on x/tools and std, and the stage that added sqlite, libc, and cmd ran after the runs above had shown misses on them, only so that each miss has its result). Its p95 of `total` over the default build's median is 0.27 to 1.09 on the 55 judged states. For the misses on Wayland:

| Snapshot | Judged state, view, Wayland, that missed the target | p95 of `total`, default build (median of 3) | -o:speed build (1 run) | Ratio |
| --- | --- | --- | --- | --- |
| sqlite | package-selected 2D | 17.25 | 13.00 | 0.75 |
| libc | package-selected 2D | 17.23 | 15.61 | 0.91 |
| cmd | package-calls 2D | 22.18 | 20.50 | 0.92 |
| cmd | package-calls 3D | 20.97 | 16.49 | 0.79 |
| cmd | package-selected 2D | 38.19 | 28.10 | 0.74 |
| cmd | package-selected 3D | 29.68 | 21.77 | 0.73 |

  So the optimization of the compiled Odin code alone would bring sqlite's and libc's `package-selected` and cmd's 3D `package-calls` under 16.7 ms in these single runs, and would leave cmd's three others over it. It does not touch the boxes: in cmd's `package-selected` 2D the boxes cost a p95 of 17.03 ms with `-o:speed` against 16.09 ms with the default build, while the lines fall from 6.50 to 3.75 ms and the names from 11.03 to 6.08 ms. The time of the boxes does not depend on the optimization of the Odin code, which hands the same boxes to raylib and the driver in both builds.
- **Frame times of the first two phases.** Phase 2 measured the mean frame time of `open` on x/tools over 300 frames at 1280 x 800 without vsync: 2.39 ms in 2D and 2.07 ms in 3D on Wayland, and Phase 3, on a load average of 24 to 27 with another job, 7.46 to 7.69 and 6.53 to 7.17 ms for its own program. The same runs with this program (`view <x/tools> --frames 300`, and with `--view 3d`, 3 runs each on Wayland, in the default state) give these means; the means are about 1.3 times Phase 2's, the ratio that Phase 3 found by running both programs side by side. The load average was 1.10 to 1.18 during these runs.

| View | The three runs (ms) | Range (ms) |
| --- | --- | --- |
| 2D | 3.06 / 3.02 / 3.09 | 3.02 to 3.09 |
| 3D | 2.58 / 2.66 / 2.64 | 2.58 to 2.66 |

  The bench's mean frame time over its whole run, with the states that expand every box in it and 15 screenshot frames, is 9.78 to 9.85 ms on x/tools, 10.45 to 10.62 on sqlite, 10.05 to 10.12 on libc, 24.74 to 24.97 on std, and 26.77 to 27.12 on cmd (Phase 3's mean of its `calls` script on x/tools, 38.79 ms, is of another script on a load of 24 to 27).
- **The verdict**, under the owner's targets of 2026-12-02 (decision Q2 A): the states a user reaches (`overview-imports`, `overview-calls`, `overview-calls-all`, `package-calls`, `package-selected`, and `search`) have a p95 of `total` of at most 16.7 ms, as the median over the 3 Wayland runs and in the X11 run, in 2D and 3D, on every snapshot; the changes a user makes (`kind-calls`, `mode-all`, `expand-package`, `select-declaration`, `kind-imports`, and the search queries) take at most 100 ms including the first frame after them; `everything-calls`, `everything-selected`, `expand-everything`, `select-subject`, and `collapse-everything` are recorded and not judged. Of the 260 values judged (110 states, 100 changes, 50 search queries), 248 are within their target and **12 are missed**, all of them states:

| Snapshot | State, view | p95 of `total`, Wayland (X11) | Largest section after `total`, and largest part | Next parts of 1.5 ms or more (p95) |
| --- | --- | --- | --- | --- |
| sqlite | `package-selected` 2D | 17.25 (17.28) | `draw` 12.52, `boxes` 9.72 | `swap` 3.77, `lines` 3.00, `labels` 1.67 |
| libc | `package-selected` 2D | 17.23 (16.84) | `draw` 13.76, `boxes` 11.97 | `swap` 3.36, `lines` 1.84 |
| cmd | `package-calls` 2D | 22.18 (22.18) | `draw` 19.75, `boxes` 13.80 | `lines` 5.70 |
| cmd | `package-calls` 3D | 20.97 (20.96) | `draw` 19.23, `boxes` 13.24 | `lines` 5.98 |
| cmd | `package-selected` 2D | 38.19 (37.67) | `draw` 21.91, `boxes` 16.09 | `labels` 11.03, `swap` 7.13, `lines` 6.50 |
| cmd | `package-selected` 3D | 29.68 (29.77) | `draw` 19.30, `boxes` 13.46 | `labels` 9.20, `lines` 5.86 |

  The boxes come first in every row; in cmd's `package-selected` the names (194 in 2D, 118 in 3D) come second. The three runs on Wayland agree (sqlite `package-selected` 2D: p95 of 17.13, 17.25, and 17.56 ms; cmd: 38.19, 42.39, and 37.31), and no run was LOADED. Every change and every search is far inside 100 ms. x/tools and std meet every target. Under the plan a miss is what lets a phase of optimization enter; this phase makes none, and reports these misses to the plan.
- **Whether the layout stays readable** (§12 question 3). The 40 screenshots of the first Wayland run of x/tools, sqlite, std, and cmd (`overview-imports`, `overview-calls`, `package-calls`, `package-selected`, and `everything-calls`, in 2D and 3D) were read, and a judgment of each is in the plan directory. The boxes of the packages and the directories stay visible and named in every overview, up to 24,264 nodes (92 names drawn on x/tools, 128 on std, 89 on cmd), and where the lines are dense (std, cmd) the packages stay readable and the lines are not traceable one by one in the middle. The declarations do not: at the fitted overview a unit is 0.68 pixels, and 90.2 % of x/tools', 98.5 % of std's, and 98.2 % of cmd's declarations and methods of the module are under 8 pixels across, so an expanded package is a field of tiles with 14 to 127 names, covered by the lines of the mode `all`, in every `package-calls` picture. Names come with a selection: 70 to 207 names are drawn in `package-selected`, readable up to a few dozen callees (x/tools, std) and not at 217 (sqlite) or 2,042 (cmd), where the names pile up. The states with every box expanded are hairballs at every size. The 3D view reads like the 2D one at the overview, better where the import layers are many, and draws names for the large boxes only (11 to 37).

| Snapshot | Boxes of the module | Count | Smaller side under 2 px | under 4 px | under 8 px |
| --- | --- | --- | --- | --- | --- |
| x/tools | package | 215 | 0.9 % | 7.4 % | 20.0 % |
| x/tools | declaration and method | 5,057 | 0.2 % | 4.8 % | 90.2 % |
| sqlite | package | 13 | 0.0 % | 0.0 % | 0.0 % |
| sqlite | declaration and method | 4,605 | 0.0 % | 0.1 % | 8.5 % |
| libc | package | 30 | 0.0 % | 96.7 % | 96.7 % |
| libc | declaration and method | 5,176 | 0.0 % | 1.5 % | 3.5 % |
| std | package | 353 | 6.8 % | 14.7 % | 37.7 % |
| std | declaration and method | 23,798 | 30.7 % | 92.3 % | 98.5 % |
| cmd | package | 192 | 4.2 % | 8.3 % | 25.5 % |
| cmd | declaration and method | 18,042 | 5.6 % | 62.7 % | 98.2 % |

- **What the numbers do not say.** One run on X11 and one `-o:speed` run per snapshot are single values. The sections are those of `app_frame`; below `draw` there is no profile, so the share of raylib and of the driver in `boxes` is not separated from the program's. The owner's hands-on check of the interactive path is not part of these measurements.
- **Changes of method.** They were made before the numbers were read, except the first, which only adds runs. (1) The `-o:speed` bench of sqlite, libc, and cmd was added after the runs of the verdict showed misses on them (above). (2) The rule that a windowed run overtaken by the load is repeated was written into the script before the first run, and never applied. (3) For the changes and the queries, whose value the targets give no statistic for, the median over the runs of a platform is judged, as for the states, and a single run over the target whose median is under it would be listed as a note (there is none). (4) The env-gated tests ran in two forms, the whole package and only the real-snapshot tests, because the first shares the processors with the package's other tests.

*Where the frame time goes.* The 12 misses that phase 5 listed are the six states of the tables below (sqlite and libc `package-selected` in 2D, and cmd `package-calls` and `package-selected` in 2D and 3D), each on Wayland and on X11, dominated by `boxes`. This part finds where their frame time goes, with throwaway variants of the renderer, and applies a rule that was fixed before any variant ran to choose the smallest change that leaves every screenshot byte-identical. It changes no file of the repository except this document, and no number of the part above. A variant is a program built from a copy of the committed tree (`git archive HEAD`, with the Dear ImGui library copied in), changed only in that copy by a patch, and built with the command of [development.md](development.md#build) with `-out` outside the repository. The patches, the scripts, the logs, the tables, and the screenshots are in the plan directory of this work, not in the repository. The runs were made on 2026-12-02 on the machine and the Wayland session of the part above (1280 x 800 window, Mesa 26.3.1 on the Radeon 680M), with `--script bench --max-seconds 900` under `timeout 1200`, one run of each program on sqlite, libc, and cmd, behind the same load gate (a run that was LOADED was repeated once: one was, V3 on cmd, with a load average of 1.88 to 2.45, and its repeat was not; the load average was 0.31 to 1.88 at the start and the end of every run that counts). Only Wayland was run, so the rule is judged on the six states and not on their X11 twins.

- **The programs and the rule** (fixed before any variant ran). V0 is the committed program, unchanged. Each of the others is V0 with one change. V1: the boxes go through a larger, multi-buffered rlgl batch made once after the window opens (3 buffers of 65,536 elements, against rlgl's 1 buffer of 8192 elements, which holds 32,768 vertices). V2: the faces and the outlines of the boxes are put into the batch directly from Odin, one `rlBegin` for each kind, the color set when it changes, and `rlVertex3f` for each vertex, without the matrix push, translation, and normals of raylib's `DrawCube` and `DrawCubeWires`. V3: the faces are kept in a vertex array on the GPU (positions and colors), made again only when the view's state changes, and drawn with one call before the outlines, which are emitted as in V2. V4: the lines (the aggregates, the dashes of interface calls, and the crosses of unresolved calls) are computed once for a state of the view and emitted directly as in V2. V5: the labels, with a uniform grid of the rectangles that are placed for the clash test of `place_labels` (the same order and the same acceptance) and the width of each name measured once and kept. The combinations C1 = V1 + V5, C2 = V2 + V5, C3 = V2 + V4 + V5, C4 = V3 + V5, and C5 = V3 + V4 + V5 are measured in this order, and the first one that is pixel-identical, has a p95 of `total` of at most 15.0 ms in each of the six states, keeps every judged change (`kind-calls`, `mode-all`, `expand-package`, `select-declaration`, `kind-imports`, the time of the change and of the first frame after it, in 2D and 3D, on the three snapshots) at most 80 ms, and then meets the same limits in a second run made right after, is chosen. The 15.0 and 80 ms are the margins of this rule for a single run, not the owner's targets of 16.7 and 100 ms. Pixel-identical means that each of a run's 45 screenshots (15 for each snapshot) equals, byte for byte, phase 5's reference of the same name from its first Wayland run.
- **V0 and the oracle.** V0 reproduces phase 5: its p95 of `total` and of `boxes` in the six states are within 15 % of phase 5's Wayland median, and its 45 screenshots equal phase 5's. The programs of V1 to V5 and C1 to C5 and the program with the split timers also draw the 45 screenshots of phase 5, byte for byte, which is what makes their times comparable: the pictures are the same, and only the way that raylib is handed them differs.

| State | V0 `total` | phase 5 `total` | Difference | V0 `boxes` | phase 5 `boxes` | Difference |
| --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 17.73 | 17.25 | +2.8 % | 10.95 | 9.72 | +12.7 % |
| libc `package-selected` 2D | 17.13 | 17.23 | -0.6 % | 12.16 | 11.97 | +1.6 % |
| cmd `package-calls` 2D | 24.73 | 22.18 | +11.5 % | 14.25 | 13.80 | +3.3 % |
| cmd `package-calls` 3D | 21.79 | 20.97 | +3.9 % | 13.78 | 13.24 | +4.1 % |
| cmd `package-selected` 2D | 37.80 | 38.19 | -1.0 % | 16.35 | 16.09 | +1.6 % |
| cmd `package-selected` 3D | 31.67 | 29.68 | +6.7 % | 14.78 | 13.46 | +9.8 % |

- **What the frame time is made of.** A program that is V0 with timers and no other change (the clock is read for a whole loop or a whole call, never for each name or dash: reading it is a system call in Odin's `time` package, and doing so for each name made the labels 6 ms slower in a trial) gives the parts of `boxes`, `lines`, and `labels`: p95 in ms, one run. `faces` is the loop of `DrawCubeV` over the shown boxes, `outlines` the loop of `DrawCubeWiresV`, and `flush` an explicit `rlDrawRenderBatchActive` after them; `anchors` is `anchor_points`, `collect` is `collect_lines`, `dashes` the `dash_segments` of the interface-call lines (computed in a pass of their own), `draw_line` the `DrawLine3D` calls, and `markers` the crosses. The parts of a section do not add up to its p95, which is taken over frames.

| State | faces | outlines | flush | `boxes` | anchors | collect | dashes | draw_line | markers | `lines` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 6.61 | 4.19 | 0.01 | 10.57 | 0.10 | 1.33 | 0.04 | 1.80 | 0.28 | 3.68 |
| libc `package-selected` 2D | 8.29 | 5.17 | 0.02 | 12.91 | 0.11 | 0.73 | 0.02 | 0.95 | 0.09 | 1.86 |
| cmd `package-calls` 2D | 8.94 | 5.47 | 0.03 | 14.34 | 0.28 | 2.06 | 0.11 | 3.24 | 0.27 | 5.89 |
| cmd `package-calls` 3D | 8.25 | 5.45 | 0.02 | 13.57 | 0.53 | 2.03 | 0.11 | 3.36 | 0.26 | 6.31 |
| cmd `package-selected` 2D | 9.42 | 6.24 | 0.04 | 15.48 | 0.31 | 2.18 | 0.12 | 3.22 | 0.26 | 6.09 |
| cmd `package-selected` 3D | 8.50 | 5.43 | 0.03 | 13.68 | 0.51 | 1.98 | 0.12 | 3.27 | 0.27 | 6.10 |

| State | candidates | place | draw_text | labels_rest | `labels` | `swap` | `total` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 0.43 | 0.39 | 0.83 | 0.14 | 1.71 | 3.90 | 17.50 |
| libc `package-selected` 2D | 0.32 | 0.04 | 0.22 | 0.15 | 0.71 | 2.74 | 16.83 |
| cmd `package-calls` 2D | 0.57 | 0.11 | 0.22 | 0.40 | 1.27 | 4.69 | 25.13 |
| cmd `package-calls` 3D | 0.52 | 0.02 | 0.08 | 0.41 | 1.00 | 0.32 | 21.72 |
| cmd `package-selected` 2D | 3.87 | 5.34 | 1.41 | 0.50 | 11.06 | 7.47 | 38.14 |
| cmd `package-selected` 3D | 3.66 | 4.50 | 0.80 | 0.48 | 9.39 | 0.37 | 30.67 |

  A box is 36 vertices of faces and 24 of an outline (the vertices that raylib's `DrawCubeV` and `DrawCubeWiresV` put into the batch were captured from the batch's own arrays), and a line is 2. In cmd `package-selected` 2D the faces of 6,300 boxes are 226,800 vertices and cost 9.42 ms, which is 41.5 ns a vertex, and the outlines are 151,200 vertices and cost 6.24 ms, which is 41.3 ns a vertex; over the six states the two come to 35.9 to 46.8 ns a vertex, and a box in cmd `package-selected` 2D costs 1.5 microseconds for its faces and 0.99 for its outline. Raylib's `DrawCubeV` pushes the matrix, translates it to the box, and gives `rlVertex3f` each vertex, which with the matrix on the stack multiplies it by the transform and writes its position, texture coordinate, normal, and color (36 bytes) into four arrays; the batch holds 32,768 vertices, and every time it is full its arrays are uploaded with four `glBufferSubData` calls and drawn, so cmd's 6,300 boxes are about 11.5 batches in a frame. The explicit flush is nothing (0.01 to 0.04 ms): the submission is in the loops. In the same state a line costs 97 ns in the `DrawLine3D` calls and 65 ns in `collect_lines`, for 33,336 lines. The names cost most in `place_labels` and `collect_label_candidates` when the selection forces many of them (cmd `package-selected` 2D: 5.34 ms for the placement and 3.87 ms for the candidates, which measure the width of each name with `MeasureText` every frame, and 1.41 ms to draw the 194 names that were placed).
- **The variants alone** (p95 of `total` and of the section that each changes, in ms, one run each). V1 and V2 do not lower `boxes`: V1 lowers it in sqlite (9.03 against 10.95 ms), leaves it as it is in libc, and leaves it equal or higher in the four cmd states (19.04 against 16.35 ms in `package-selected` 2D), and V2 puts fewer calls and no matrix multiplication around the same vertices and is higher than V0 in five of the six states, so the cost is in the vertices that go through `rlVertex3f` and not in the calls around them or in a wait for the buffer. V3 takes the faces out of that path (the same triangles are still drawn by the GPU), and its `boxes` is 4.91 to 7.03 ms in every state against 10.95 to 16.35 ms in V0. V4 takes `lines` from 1.82 to 6.32 ms down to 1.00 to 3.41 ms, and V5 takes `labels` in cmd `package-selected` from 10.93 and 9.45 ms (2D and 3D) to 5.52 and 4.58 ms.

| State, p95 of `total` (ms) | V0 | V1 | V2 | V3 | V4 | V5 |
| --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 17.73 | 17.65 | 17.63 | 12.68 | 15.12 | 16.75 |
| libc `package-selected` 2D | 17.13 | 16.56 | 17.69 | 11.95 | 16.74 | 16.69 |
| cmd `package-calls` 2D | 24.73 | 24.75 | 25.59 | 17.41 | 22.98 | 24.66 |
| cmd `package-calls` 3D | 21.79 | 22.50 | 22.54 | 14.46 | 17.83 | 20.79 |
| cmd `package-selected` 2D | 37.80 | 38.30 | 41.04 | 28.55 | 34.56 | 31.79 |
| cmd `package-selected` 3D | 31.67 | 34.56 | 30.68 | 23.04 | 30.02 | 25.18 |

| State (ms) | `boxes` V0 | V1 | V2 | V3 | `lines` V0 | V4 | `labels` V0 | V5 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 10.95 | 9.03 | 11.14 | 4.91 | 3.82 | 1.58 | 1.90 | 1.29 |
| libc `package-selected` 2D | 12.16 | 12.22 | 13.23 | 7.03 | 1.82 | 1.00 | 0.68 | 0.60 |
| cmd `package-calls` 2D | 14.25 | 14.26 | 15.93 | 6.57 | 6.09 | 2.91 | 1.28 | 1.11 |
| cmd `package-calls` 3D | 13.78 | 13.93 | 14.13 | 6.25 | 6.10 | 2.93 | 0.98 | 0.86 |
| cmd `package-selected` 2D | 16.35 | 19.04 | 18.59 | 6.73 | 6.32 | 3.17 | 10.93 | 5.52 |
| cmd `package-selected` 3D | 14.78 | 15.27 | 14.09 | 5.86 | 6.02 | 3.41 | 9.45 | 4.58 |

  The `swap` section, which is `EndDrawing` and holds the wait for the GPU, has a tail in 2D (a p95 of 3.40 to 7.37 ms in V0, against a median of about 0.3 ms); it falls to 0.32 and 0.31 ms in V3 on sqlite and libc, stays at 4.65 and 6.86 ms in V3 on cmd `package-calls` and `package-selected` in 2D, and is 0.27 to 1.22 ms in those two states in the two runs of C5 (the `swap` of the combinations is in the summary of the plan directory). The `swap` of the programs alone:

| State, p95 of `swap` (ms) | V0 | V1 | V2 | V3 | V4 | V5 |
| --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 3.57 | 3.75 | 3.70 | 0.32 | 2.70 | 3.96 |
| libc `package-selected` 2D | 3.40 | 2.01 | 2.99 | 0.31 | 3.34 | 2.68 |
| cmd `package-calls` 2D | 4.52 | 3.72 | 4.22 | 4.65 | 5.37 | 4.54 |
| cmd `package-calls` 3D | 0.54 | 0.41 | 0.43 | 0.33 | 0.24 | 0.24 |
| cmd `package-selected` 2D | 7.37 | 7.07 | 7.08 | 6.86 | 7.36 | 6.61 |
| cmd `package-selected` 3D | 0.40 | 0.49 | 0.38 | 0.32 | 0.37 | 0.26 |

- **The pictures.** Every program of the rule, V0 to V5 and C1 to C5, drew 45 screenshots that equal phase 5's, byte for byte. The vertices that V2 to V4 emit are raylib's bit for bit (4,000 random boxes and lines of every magnitude, compared with what `DrawCubeV`, `DrawCubeWiresV`, and `DrawLine3D` write into a batch: no vertex differs), V3's model-view-projection matrix is rlgl's own product, and the 69 tests of the renderer's package (the 67 of the committed tree, which pin the placement of the names among other things, and 2 that compare it with the clash test over every rectangle on random sets, one of which fails when the grid is made to look at one column of cells only) pass in the copy of V5. A variant of V5 that places the names twice in every frame, as V0 does and with the grid, and compares the two, ran the whole bench on the three snapshots (1,046, 1,037, and 1,034 frames) and found no frame in which they differ.

| Program | Run | Screenshots identical to phase 5's | Screenshots that differ, by snapshot |
| --- | --- | --- | --- |
| V0 | 1 | 45 of 45 | none |
| split timers | 1 | 45 of 45 | none |
| V1 | 1 | 45 of 45 | none |
| V2 | 1 | 45 of 45 | none |
| V3 | 1 | 45 of 45 | none |
| V4 | 1 | 45 of 45 | none |
| V5 | 1 | 45 of 45 | none |
| V5 with the check | 1 | 45 of 45 | none |
| C1 | 1 | 45 of 45 | none |
| C2 | 1 | 45 of 45 | none |
| C3 | 1 | 45 of 45 | none |
| C4 | 1 | 45 of 45 | none |
| C5 | 1 | 45 of 45 | none |
| C5 | 2 | 45 of 45 | none |
| C5 + B | 1 | 20 of 45 | sqlite 4, libc 8, cmd 13 |
| C5 + B | 2 | 20 of 45 | sqlite 4, libc 8, cmd 13 |
| C5 + C | 1 | 36 of 45 | sqlite 4, libc 1, cmd 4 |
| C5 + C | 2 | 36 of 45 | sqlite 4, libc 1, cmd 4 |
| C5 + D | 1 | 20 of 45 | sqlite 4, libc 8, cmd 13 |
| C5 + D | 2 | 20 of 45 | sqlite 4, libc 8, cmd 13 |

- **The combinations and the choice.** None meets the rule. C5, the most that the pixel-identical changes do, brings sqlite, libc, and cmd `package-calls` 3D under 15.0 ms in both of its runs and cmd `package-calls` 2D in its second (15.70, then 12.86 ms), and leaves cmd `package-selected` at 19.24 and 18.88 ms in 2D and at 16.16 and 16.12 ms in 3D. No judged change comes near 80 ms (the largest of any run is 60.61 ms). The rule's steps: C1, C2, and C3 fail in all six states (C3 in sqlite by 0.04 ms), C4 in three, and C5 in three in its first run; its second run, which the rule does not look at because its first run failed, fails in two. No combination is chosen, and the second run of a combination was made only for C5.

| Combination | Run | Largest p95 of `total` of the six states (ms) | States over 15.0 ms | Largest judged change (ms) | Pixel-identical | Rule |
| --- | --- | --- | --- | --- | --- | --- |
| C1 | 1 | 33.60 (cmd `package-selected` 2D) | 6 | 56.78 | yes | fails |
| C2 | 1 | 33.03 (cmd `package-selected` 2D) | 6 | 54.93 | yes | fails |
| C3 | 1 | 29.39 (cmd `package-selected` 2D) | 6 | 54.18 | yes | fails |
| C4 | 1 | 26.51 (cmd `package-selected` 2D) | 3 | 55.07 | yes | fails |
| C5 | 1 | 19.24 (cmd `package-selected` 2D) | 3 | 55.35 | yes | fails |
| C5 | 2 | 18.88 (cmd `package-selected` 2D) | 2 | 53.31 | yes | fails |

| State, p95 of `total` (ms) | V0 | C1 run 1 | C2 run 1 | C3 run 1 | C4 run 1 | C5 run 1 | C5 run 2 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 17.73 | 17.17 | 17.38 | 15.04 | 9.90 | 11.23 | 8.88 |
| libc `package-selected` 2D | 17.13 | 16.61 | 17.25 | 17.04 | 10.56 | 7.81 | 8.65 |
| cmd `package-calls` 2D | 24.73 | 24.64 | 22.92 | 21.91 | 16.34 | 15.70 | 12.86 |
| cmd `package-calls` 3D | 21.79 | 22.43 | 21.77 | 18.82 | 13.54 | 10.81 | 10.77 |
| cmd `package-selected` 2D | 37.80 | 33.60 | 33.03 | 29.39 | 26.51 | 19.24 | 18.88 |
| cmd `package-selected` 3D | 31.67 | 27.24 | 25.94 | 23.41 | 17.78 | 16.16 | 16.12 |

- **The diagnostic at 640 x 400** (cmd, one run each): a frame whose `boxes` does not shrink with the window is not limited by the GPU's fill. V0's `boxes` of the four cmd states goes from 14.25, 13.78, 16.35, and 14.78 ms to 13.44, 13.14, 13.35, and 13.72 ms, so most of it is not fill; the names shrink the most (in cmd `package-selected` 2D the labels of V0 go from 10.93 to 6.33 ms, because fewer fit), and C5 at 640 x 400 is 12.92 ms in that state against 19.24 ms at 1280 x 800.

| State (p95, ms) | V0 `total` 1280 x 800 | V0 `total` 640 x 400 | V0 `boxes` 1280 x 800 | V0 `boxes` 640 x 400 | C5 `total` 1280 x 800 | C5 `total` 640 x 400 | C5 `boxes` 1280 x 800 | C5 `boxes` 640 x 400 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| cmd `package-calls` 2D | 24.73 | 21.01 | 14.25 | 13.44 | 15.70 | 9.21 | 8.49 | 5.23 |
| cmd `package-calls` 3D | 21.79 | 20.76 | 13.78 | 13.14 | 10.81 | 9.83 | 6.01 | 5.62 |
| cmd `package-selected` 2D | 37.80 | 26.19 | 16.35 | 13.35 | 19.24 | 12.92 | 7.31 | 5.88 |
| cmd `package-selected` 3D | 31.67 | 27.26 | 14.78 | 13.72 | 16.16 | 13.45 | 6.81 | 5.86 |

- **The visible options of open question 6, on top of C5** (benched because no combination meets the rule; the owner answered A on 2026-12-02: no visible change is approved in advance, so none is chosen here). B draws no outline for a box whose smaller side is under 2 pixels on the screen, C draws no box whose larger side is under 1 pixel, and D is both; the size of a box is that of its top face at its center, with the pixels a unit as the labels measure it, and a box that C does not draw still counts as shown, so that the script's own check of the boxes drawn passes (a measurement-only build: it does not skip the hovering or the picking of such a box, and the `boxes` count of its state lines is the number of boxes shown, not of boxes drawn). Each was run twice, because C's first run was slower than C5 in sections that C does not touch (cmd `package-selected` 2D: 26.56 ms against 19.24, with `lines` and `labels` also larger); its second run is 18.68 ms. None of the options lowers the frame time where it misses: cmd `package-selected` stays at 18.6 to 18.9 ms in 2D in the second runs of C5 and of all three options. In that state, which frames one package, the options leave the picture as it is; so they do in sqlite `package-selected` 2D, and the three pictures that the decision asks for (cmd `package-calls` 2D, cmd `package-selected` 2D, and sqlite `package-selected` 2D) are identical to phase 5's under every option but one, cmd `package-calls` 2D under B and D (680 pixels of 1,024,000 differ, by at most 39 in a channel). B and D change the overviews and the 3D views of libc and cmd (in cmd `package-calls` 3D, another of the six states, 1,391 pixels differ, by at most 132 in a channel), C only the states with every box expanded (which the verdict does not judge), and the largest change of any option is in one of those. The tables give the p95 of `total` in both runs, the sections in the second run, the largest judged change, the three pictures, and the picture that each option changes most:

| State, p95 of `total` (ms) | C5 run 1 | C5 run 2 | C5 + B run 1 | C5 + B run 2 | C5 + C run 1 | C5 + C run 2 | C5 + D run 1 | C5 + D run 2 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 11.23 | 8.88 | 10.26 | 11.88 | 8.73 | 9.00 | 9.56 | 13.48 |
| libc `package-selected` 2D | 7.81 | 8.65 | 8.26 | 8.23 | 8.61 | 11.23 | 9.84 | 9.98 |
| cmd `package-calls` 2D | 15.70 | 12.86 | 12.13 | 11.88 | 13.45 | 11.65 | 12.93 | 13.09 |
| cmd `package-calls` 3D | 10.81 | 10.77 | 11.44 | 11.05 | 11.23 | 11.80 | 10.91 | 11.91 |
| cmd `package-selected` 2D | 19.24 | 18.88 | 20.95 | 18.64 | 26.56 | 18.68 | 20.50 | 18.81 |
| cmd `package-selected` 3D | 16.16 | 16.12 | 17.08 | 16.70 | 16.57 | 19.79 | 16.69 | 17.54 |

| State, run 2 (ms) | C5 `boxes` | `lines` | `labels` | C5 + B `boxes` | `lines` | `labels` | C5 + C `boxes` | `lines` | `labels` | C5 + D `boxes` | `lines` | `labels` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite `package-selected` 2D | 4.29 | 1.94 | 1.59 | 5.49 | 2.32 | 1.76 | 4.25 | 1.89 | 1.55 | 5.82 | 2.59 | 2.22 |
| libc `package-selected` 2D | 5.75 | 1.05 | 0.67 | 5.53 | 1.02 | 0.63 | 7.59 | 1.29 | 0.79 | 7.01 | 1.27 | 0.86 |
| cmd `package-calls` 2D | 7.39 | 3.51 | 1.25 | 6.58 | 3.23 | 1.17 | 6.44 | 3.17 | 1.15 | 7.07 | 3.57 | 1.28 |
| cmd `package-calls` 3D | 5.92 | 3.10 | 0.89 | 6.20 | 3.12 | 0.90 | 6.78 | 3.43 | 0.93 | 6.76 | 3.27 | 0.94 |
| cmd `package-selected` 2D | 7.15 | 3.53 | 6.23 | 7.16 | 3.49 | 6.29 | 7.25 | 3.51 | 6.45 | 7.26 | 3.52 | 6.32 |
| cmd `package-selected` 3D | 6.30 | 3.15 | 4.82 | 7.06 | 3.23 | 5.29 | 7.91 | 3.86 | 6.30 | 7.13 | 3.75 | 5.37 |

| Program | Run | Largest judged change (ms) | Screenshots that differ from phase 5's |
| --- | --- | --- | --- |
| C5 | 1 | 55.35 | 0 of 45 |
| C5 | 2 | 53.31 | 0 of 45 |
| C5 + B | 1 | 55.24 | 25 of 45 |
| C5 + B | 2 | 55.10 | 25 of 45 |
| C5 + C | 1 | 56.56 | 9 of 45 |
| C5 + C | 2 | 55.45 | 9 of 45 |
| C5 + D | 1 | 60.61 | 25 of 45 |
| C5 + D | 2 | 54.51 | 25 of 45 |

| Screenshot (phase 5's reference against the option's) | C5 + B | C5 + C | C5 + D |
| --- | --- | --- | --- |
| cmd `03-package-calls-2d` | 680 of 1,024,000 pixels (0.066 %), largest difference of a channel 39 | identical | 680 of 1,024,000 pixels (0.066 %), largest difference of a channel 39 |
| cmd `04-package-selected-2d` | identical | identical | identical |
| sqlite `04-package-selected-2d` | identical | identical | identical |

| Option | Screenshots that differ | The one that differs most | Its pixels that differ | Largest difference of a channel in any |
| --- | --- | --- | --- | --- |
| C5 + B | 25 | cmd `13-everything-calls-3d` | 22,533 of 1,024,000 (2.200 %) | 203 |
| C5 + C | 9 | cmd `13-everything-calls-3d` | 830 of 1,024,000 (0.081 %) | 165 |
| C5 + D | 25 | cmd `13-everything-calls-3d` | 22,528 of 1,024,000 (2.200 %) | 203 |

- **What remains in cmd `package-selected`, and what this part does not say.** At C5 the 18.88 ms of cmd `package-selected` 2D in its second run are 10.81 ms of `draw` (7.15 of `boxes`, which are the 24 vertices of each of the 6,300 outlines, and 3.53 of `lines`, which are the 66,672 vertices of the 33,336 lines; rlgl's retained draw, `rlDrawVertexArray`, draws triangles only, so neither can be kept on the GPU through it) and 6.23 ms of `labels`, which V5 halved and did not remove. No pixel-identical program that was measured goes below these, and the visible options of the question leave this state alone. Culling the boxes and the lines that lie outside the view is a change that would leave the pictures as they are and was not tried or measured here. The numbers are one run of each program (two for C5 and for the options), p95 over the 60 frames of a state, on a machine that was shared with other sessions' jobs (the runs that count were not LOADED); C5's `package-calls` 2D shows a difference of 2.84 ms between its two runs, so a difference of that size between two programs is within the noise of one run. The split timers perturb the program they time a little (they read the clock about a dozen times in a frame). V3 depends on rlgl's default shader and on the order of its draw calls, which the pictures check and a change of raylib could break.
- **Changes of method.** They were made before any variant was judged by the rule. (1) The first trial of the split timers read the clock around each `MeasureText` call and each `dash_segments` call, which made the labels 17.17 ms in cmd `package-selected` 2D against 10.93; the clock is now read around whole loops, the dashes are computed in a pass of their own, and nothing of that trial is used. (2) An earlier trial of V0 on a loaded machine gave a p95 of `boxes` 16.7 % above phase 5's median in libc and was repeated, as the criterion says; the full run in which V0 agrees at once is the one that counts. (3) V5 holds both the grid and the cached widths, because the split timers show both the placement and the candidates large in cmd `package-selected`. (4) "The 12 miss states" are applied as the six states of this part on Wayland. (5) The second runs of C5 and of the options were added after the first full run, for the reason given above; they change no verdict.

*Measurements after the optimization.* This part measures again with the program of phases 7 and 8 (commit b090fad: the faces of the boxes kept in a vertex array on the GPU, the outlines and the lines handed to rlgl as direct vertices with the lines computed once for each state of the view, and the labels placed through a grid with each name measured once), by the method of the part *Measurements.* and against its unchanged targets, and it changes no file of the repository but this document. The runs were made on 2026-12-02 on the machine and in the Wayland session of the parts above (16 processors, raylib 6.2 through Mesa 26.3.1 on the Radeon 680M, a 1280 x 800 window on a 1920 x 1200 display), with the programs built from the committed tree by the commands of [development.md](development.md#build), Go 1.27.3, Odin dev-2026-11, and no network. The scripts, the logs, the tables, and the screenshots are in the plan directory of this work, not in the repository. The two parts above stay as they are, and every comparison below with a number of theirs is descriptive, not a criterion.

- **What was run.** The six snapshots were scanned again with these programs and are byte for byte the files of phase 5. Then `view <snapshot> --script bench --out-dir <dir> --max-seconds 900` under `timeout 1200` and GNU time -v, 3 runs on Wayland and 1 on X11 on each of x/tools, sqlite, libc, std, and cmd, in rounds as in phase 5, and `view <x/tools> --frames 300` in 2D and 3D, 3 runs each. The scripts smoke, pick, tour, and calls on x/tools, panel on `fixtures/snapshots/golden/basic.jsonl`, and calls on `fixtures/snapshots/golden/calls.jsonl` (also on X11) were run with the program of 40c0771 (before the optimization, built from `git archive` in the plan directory) and with this one, to compare their screenshots. The analyzer, the read, build, and layout steps, the env-gated tests, and the `-o:speed` builds of phase 5 were not run: phases 7 and 8 changed only `core/renderer`, a comment of `core/yggdra/app.odin`, and `docs/core.md`, which the analyzer, the reader, the graph, the layout, and `core/view` do not use. The whole run took about 4 minutes.
- **The load.** The gate is phase 5's: before every timed run, wait until the 1-minute load average is below 2.0, and call the run LOADED when the gate was not reached or the load at its start or end was 2.0 or more. It polled up to 60 times, 30 s apart (phase 5 polled 30 times, and phase 8 used 60 as well; the limit is the method, not the length of the wait), and no run needed it: the gate was reached at once every time. No run was LOADED, none was made again (phase 5's rule for a run that the load overtakes was never applied), and each log starts and ends with `nproc` (16) and `/proc/loadavg`. Every run exited 0 with no `WARNING` line but GLFW's error 65548 (3 lines on Wayland, none on X11), and none of the lines that say that the faces cannot be kept on the GPU.

| Runs | Count | Load average at the start | Load average at the end | Longest wait for the gate (s) | LOADED |
| --- | --- | --- | --- | --- | --- |
| Bench, Wayland | 15 | 0.23 to 1.10 | 0.29 to 1.27 | 0 | 0 |
| Bench, X11 | 5 | 1.15 to 1.27 | 1.11 to 1.23 | 0 | 0 |
| `--frames 300`, Wayland | 6 | 1.10 to 1.11 | 1.10 to 1.11 | 0 | 0 |
| Memory check, Wayland | 2 | 0.23 to 0.23 | 0.23 to 0.23 | 0 | 0 |

- **The verdict**, under the owner's targets of decision Q2 A, with the rules of phase 5's `summary.py` unchanged (a state: the median over the 3 Wayland runs, and the X11 run, of the p95 of `total` at most 16.7 ms; a change: `ms` plus `first_frame_ms` at most 100 ms; a search query at most 100 ms; `everything-calls`, `everything-selected`, `expand-everything`, `select-subject`, `collapse-everything`, and `reset` recorded and not judged). Of the 260 values judged (110 states, 100 changes, 50 search queries), 258 are within their target and **2 are missed**, both of them one of phase 5's 12 misses, cmd `package-selected` in 2D on Wayland and on X11, so by decision Q7 A they are known misses. There is no regression: no value that met its target in phase 5 misses now, no change takes more than 100 ms, and so there is no borderline case either.

| Snapshot | State, view | Class | p95 of `total` now, Wayland median of 3 (X11) | The three Wayland runs now | phase 5, Wayland (X11) | Now, Wayland: `boxes` / `lines` / `labels` / `swap` (p95) |
| --- | --- | --- | --- | --- | --- | --- |
| cmd | `package-selected` 2D | known miss | 19.68 (18.96) | 19.68 / 18.68 / 30.92 | 38.19 (37.67) | 7.41 / 3.73 / 7.38 / 0.39 |

- **The 12 former misses, before and after.** They are six states on two platforms. Ten of the 12 meet the target now. The table gives the p95 of `total` in phase 5 (median of its runs), in phase 6's two runs of C5 (the combination that phases 7 and 8 implemented, Wayland only, one run each), and now (the median of the three Wayland runs, then the three runs; the X11 run).

| Snapshot | State, view | Platform | phase 5 | C5 run 1 (phase 6) | C5 run 2 (phase 6) | Now | The Wayland runs now | At most 16.7 ms now |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| sqlite | `package-selected` 2D | Wayland | 17.25 | 11.23 | 8.88 | 8.58 | 8.17 / 8.58 / 11.84 | yes |
| sqlite | `package-selected` 2D | X11 | 17.28 | - | - | 8.67 | 8.67 | yes |
| libc | `package-selected` 2D | Wayland | 17.23 | 7.81 | 8.65 | 10.92 | 11.33 / 10.92 / 8.59 | yes |
| libc | `package-selected` 2D | X11 | 16.84 | - | - | 9.97 | 9.97 | yes |
| cmd | `package-calls` 2D | Wayland | 22.18 | 15.70 | 12.86 | 11.94 | 11.46 / 11.94 / 12.89 | yes |
| cmd | `package-calls` 2D | X11 | 22.18 | - | - | 11.77 | 11.77 | yes |
| cmd | `package-calls` 3D | Wayland | 20.97 | 10.81 | 10.77 | 10.94 | 10.91 / 10.94 / 11.46 | yes |
| cmd | `package-calls` 3D | X11 | 20.96 | - | - | 10.77 | 10.77 | yes |
| cmd | `package-selected` 2D | Wayland | 38.19 | 19.24 | 18.88 | 19.68 | 19.68 / 18.68 / 30.92 | no |
| cmd | `package-selected` 2D | X11 | 37.67 | - | - | 18.96 | 18.96 | no |
| cmd | `package-selected` 3D | Wayland | 29.68 | 16.16 | 16.12 | 16.35 | 16.33 / 16.35 / 17.17 | yes |
| cmd | `package-selected` 3D | X11 | 29.77 | - | - | 16.34 | 16.34 | yes |

  The sections of the same 12, p95 in ms, as phase 5 / C5 run 1 / C5 run 2 / now (a `-` where phase 6 made no run):

| Snapshot | State, view | Platform | `boxes` | `lines` | `labels` | `swap` |
| --- | --- | --- | --- | --- | --- | --- |
| sqlite | `package-selected` 2D | Wayland | 9.72 / 5.06 / 4.29 / 4.13 | 3.00 / 2.45 / 1.94 / 1.83 | 1.67 / 1.87 / 1.59 / 1.44 | 3.77 / 0.30 / 0.30 / 0.29 |
| sqlite | `package-selected` 2D | X11 | 9.67 / - / - / 4.19 | 2.95 / - / - / 1.86 | 1.65 / - / - / 1.47 | 4.13 / - / - / 0.24 |
| libc | `package-selected` 2D | Wayland | 11.97 / 5.25 / 5.75 / 7.22 | 1.84 / 1.02 / 1.05 / 1.24 | 0.69 / 0.62 / 0.67 / 0.79 | 3.36 / 0.16 / 0.36 / 0.32 |
| libc | `package-selected` 2D | X11 | 13.04 / - / - / 6.78 | 1.85 / - / - / 1.37 | 0.70 / - / - / 0.95 | 2.91 / - / - / 0.25 |
| cmd | `package-calls` 2D | Wayland | 13.80 / 8.49 / 7.39 / 6.75 | 5.70 / 4.51 / 3.51 / 3.42 | 1.23 / 1.51 / 1.25 / 1.17 | 0.42 / 1.22 / 0.37 / 0.31 |
| cmd | `package-calls` 2D | X11 | 14.23 / - / - / 6.39 | 5.90 / - / - / 3.30 | 1.24 / - / - / 1.19 | 0.32 / - / - / 0.44 |
| cmd | `package-calls` 3D | Wayland | 13.24 / 6.01 / 5.92 / 5.98 | 5.98 / 3.12 / 3.10 / 3.30 | 0.97 / 0.89 / 0.89 / 0.90 | 0.22 / 0.23 / 0.26 / 0.28 |
| cmd | `package-calls` 3D | X11 | 13.05 / - / - / 5.97 | 6.07 / - / - / 3.11 | 0.98 / - / - / 0.89 | 0.32 / - / - / 0.26 |
| cmd | `package-selected` 2D | Wayland | 16.09 / 7.31 / 7.15 / 7.41 | 6.50 / 3.72 / 3.53 / 3.73 | 11.03 / 6.92 / 6.23 / 7.38 | 7.13 / 0.27 / 0.34 / 0.39 |
| cmd | `package-selected` 2D | X11 | 16.50 / - / - / 7.05 | 6.76 / - / - / 3.57 | 11.19 / - / - / 6.45 | 7.51 / - / - / 0.37 |
| cmd | `package-selected` 3D | Wayland | 13.46 / 6.81 / 6.30 / 6.40 | 5.86 / 3.18 / 3.15 / 3.20 | 9.20 / 4.85 / 4.82 / 4.84 | 0.25 / 1.96 / 2.01 / 2.03 |
| cmd | `package-selected` 3D | X11 | 13.42 / - / - / 6.61 | 5.97 / - / - / 3.18 | 9.19 / - / - / 4.94 | 0.33 / - / - / 1.89 |

  The `swap` tail is gone: a former miss has a `swap` of at most 2.03 ms now (cmd `package-selected` 3D on Wayland; 1.89 on X11), against 7.13 ms in phase 5 (cmd `package-selected` 2D), and none is over 3 ms, so the tail is not a finding. cmd `package-selected` 3D is the one whose `swap` rose (0.25 ms in phase 5, 1.96 and 2.01 ms in phase 6's C5 runs, 2.03 now); this phase did not look for the cause.
- **What remains in cmd `package-selected` 2D.** The median is 19.68 ms on Wayland and 18.96 ms on X11 against 16.7, and it is `boxes` (7.41 and 7.05 ms), `labels` (7.38 and 6.45), and `lines` (3.73 and 3.57) in that order. The two C5 runs of phase 6 had 19.24 and 18.88 ms. The three Wayland runs are 19.68, 18.68, and 30.92 ms: the third is the same program in the same state, started at a load average of 1.07 and ended at 1.27, and each of its `boxes`, `lines`, and `labels` is larger than in the other two runs (11.81, 6.36, and 10.53 ms against 7.41, 3.73, and 7.38 ms in the run that gives the median). The median absorbs it; it shows how far one run of this state can be from another on this machine. cmd `package-selected` 3D meets the target by 0.35 ms on Wayland (16.35 ms) and by 0.36 ms on X11 (16.34 ms), with one Wayland run over it (16.33, 16.35, and 17.17 ms), which the verdict records as a note and not as a miss.
- **Every judged state beside phase 5's.** Of the 110 states, 101 have a lower p95 than in phase 5, 1 has the same, and 8 have a higher one, by 0.81 ms at most (libc `overview-imports` 3D on Wayland), all of them states of at most 2.67 ms. The largest fall is 18.71 ms (cmd `package-selected` 2D on X11). The cell is the p95 of `total` now, and phase 5's in parentheses.

| State, view: p95 of `total` now (phase 5), Wayland, median over 3 runs (ms) | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| overview-imports 2D | 2.27 (3.73) | 1.43 (1.53) | 1.75 (1.75) | 3.73 (5.33) | 3.21 (4.29) |
| overview-imports 3D | 1.97 (2.74) | 1.19 (1.18) | 1.91 (1.10) | 3.31 (4.44) | 2.51 (3.40) |
| overview-calls 2D | 2.44 (3.03) | 1.39 (1.68) | 1.31 (1.86) | 4.05 (5.60) | 2.85 (4.10) |
| overview-calls 3D | 1.73 (2.62) | 1.02 (1.30) | 1.11 (1.34) | 4.01 (4.93) | 2.34 (3.83) |
| overview-calls-all 2D | 3.11 (4.58) | 1.23 (1.42) | 1.40 (1.49) | 4.37 (5.68) | 3.23 (4.67) |
| overview-calls-all 3D | 3.17 (3.37) | 1.06 (1.75) | 1.03 (1.28) | 3.50 (4.99) | 3.39 (3.92) |
| package-calls 2D | 4.04 (5.09) | 8.80 (14.84) | 11.16 (16.44) | 7.27 (11.46) | 11.94 (22.18) |
| package-calls 3D | 2.98 (4.94) | 7.24 (12.62) | 7.12 (13.83) | 6.06 (10.97) | 10.94 (20.97) |
| package-selected 2D | 5.03 (5.83) | 8.58 (17.25) | 10.92 (17.23) | 8.72 (12.59) | 19.68 (38.19) |
| package-selected 3D | 4.41 (5.39) | 8.57 (14.30) | 8.88 (14.73) | 7.93 (12.61) | 16.35 (29.68) |
| search 2D | 5.48 (6.50) | 2.32 (2.23) | 2.34 (2.56) | 12.40 (13.51) | 11.71 (12.74) |

| State, view: p95 of `total` now (phase 5), X11, 1 run (ms) | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| overview-imports 2D | 2.14 (3.67) | 1.15 (2.99) | 1.22 (1.63) | 3.60 (6.03) | 2.90 (4.45) |
| overview-imports 3D | 1.90 (2.88) | 1.03 (1.04) | 1.01 (1.37) | 3.16 (4.67) | 2.94 (3.31) |
| overview-calls 2D | 2.90 (3.22) | 1.39 (1.92) | 1.53 (1.73) | 4.73 (6.15) | 3.29 (3.70) |
| overview-calls 3D | 2.67 (2.66) | 1.03 (1.04) | 2.11 (1.55) | 3.53 (5.36) | 2.55 (3.89) |
| overview-calls-all 2D | 3.90 (4.32) | 1.25 (1.24) | 1.26 (1.50) | 4.99 (6.11) | 3.32 (4.89) |
| overview-calls-all 3D | 2.47 (3.40) | 1.38 (1.08) | 1.01 (1.43) | 3.56 (5.60) | 3.73 (4.66) |
| package-calls 2D | 4.88 (4.97) | 7.19 (15.13) | 9.24 (16.69) | 7.98 (11.89) | 11.77 (22.18) |
| package-calls 3D | 2.66 (4.23) | 7.28 (12.51) | 7.08 (14.67) | 5.99 (10.77) | 10.77 (20.96) |
| package-selected 2D | 4.79 (6.07) | 8.67 (17.28) | 9.97 (16.84) | 9.14 (13.05) | 18.96 (37.67) |
| package-selected 3D | 4.79 (6.94) | 8.91 (14.14) | 8.06 (14.75) | 7.42 (12.28) | 16.34 (29.77) |
| search 2D | 5.38 (6.68) | 2.49 (2.08) | 2.26 (2.59) | 12.74 (13.98) | 11.95 (12.78) |

- **Changes and the search.** No judged change takes 100 ms or more: the largest is 56.54 ms (cmd `kind-calls` 3D on X11; on Wayland 54.70 ms in 2D, against phase 5's largest of 53.92 ms), and the slowest search query takes 10.04 ms (cmd `ss` on X11). The changes cost about what they did: their time is mostly the program's work on the graph and not the drawing (the `set_edge_kind` of `kind-calls` alone takes 47.10 ms on cmd in phase 5's table of the steps without a window). The second table is the search.

| Change, view: ms of the change plus ms of the first frame after it, Wayland median now (phase 5) | x/tools | sqlite | libc | std | cmd |
| --- | --- | --- | --- | --- | --- |
| kind-calls 2D | 9.55 (9.94) | 18.49 (18.26) | 8.93 (9.11) | 30.55 (31.17) | 54.70 (53.92) |
| kind-calls 3D | 8.98 (9.46) | 18.58 (18.37) | 8.93 (8.96) | 30.39 (30.22) | 53.98 (53.75) |
| mode-all 2D | 3.50 (3.67) | 1.28 (1.30) | 1.24 (1.39) | 5.00 (5.40) | 4.21 (4.36) |
| mode-all 3D | 3.08 (3.42) | 1.24 (1.23) | 1.19 (1.22) | 4.94 (4.95) | 3.96 (4.02) |
| expand-package 2D | 10.55 (11.00) | 17.57 (19.30) | 14.65 (17.45) | 32.70 (33.40) | 49.07 (51.79) |
| expand-package 3D | 10.42 (10.56) | 15.79 (18.76) | 12.64 (16.96) | 31.82 (33.84) | 47.00 (50.85) |
| select-declaration 2D | 11.50 (12.16) | 12.80 (15.76) | 12.27 (15.07) | 11.84 (13.99) | 28.91 (34.28) |
| select-declaration 3D | 11.54 (12.24) | 12.28 (14.89) | 11.31 (15.05) | 11.61 (13.27) | 25.92 (33.43) |
| kind-imports 2D | 4.24 (4.63) | 1.55 (1.61) | 1.52 (1.56) | 6.21 (6.54) | 5.68 (6.02) |
| kind-imports 3D | 3.90 (5.40) | 1.55 (1.57) | 1.57 (1.53) | 6.19 (6.46) | 5.75 (5.97) |

| Snapshot | The five queries | Wayland median of each query, range now (phase 5) (ms) | X11, range now (phase 5) (ms) | Slowest on Wayland now (ms) |
| --- | --- | --- | --- | --- |
| x/tools | `s`, `ss`, `ssa`, `expr0`, `zzzzzz` | 1.05 to 3.28 (1.10 to 3.32) | 1.05 to 3.30 (1.04 to 3.31) | `ssa` 3.28 |
| sqlite | `s`, `sq`, `sqlite3`, `query`, `zzzzzz` | 0.57 to 2.56 (0.55 to 2.56) | 0.55 to 2.58 (0.58 to 2.49) | `query` 2.56 |
| libc | `l`, `li`, `libc`, `_do_glob`, `zzzzzz` | 0.99 to 1.80 (1.00 to 1.79) | 1.00 to 1.80 (1.17 to 1.84) | `zzzzzz` 1.80 |
| std | `r`, `ru`, `runtime`, `builtin`, `zzzzzz` | 3.19 to 9.11 (3.23 to 9.04) | 3.30 to 9.51 (3.13 to 8.93) | `ru` 9.11 |
| cmd | `s`, `ss`, `ssa`, `exprCheckPtr`, `zzzzzz` | 4.79 to 9.47 (4.81 to 9.45) | 5.40 to 10.04 (4.86 to 9.39) | `zzzzzz` 9.47 |

- **`--frames 300`** on x/tools, the means of 300 frames in the default state without vsync, now and in phase 5: 1.89 to 1.99 ms in 2D and 1.65 to 1.73 ms in 3D, against phase 5's 3.02 to 3.09 and 2.58 to 2.66 ms, and below the 2.39 and 2.07 ms that phase 2 measured on a program without calls.

| View | The three runs now (ms) | Range now (ms) | phase 5's three runs (ms) | phase 5's range (ms) |
| --- | --- | --- | --- | --- |
| 2D | 1.96 / 1.99 / 1.89 | 1.89 to 1.99 | 3.06 / 3.02 / 3.09 | 3.02 to 3.09 |
| 3D | 1.72 / 1.65 / 1.73 | 1.65 to 1.73 | 2.58 / 2.66 / 2.64 | 2.58 to 2.66 |

- **The screenshots.** No screenshot changed, so decisions Q6 A and Q7 A hold. All 300 screenshots of the 20 bench runs (15 for each) are byte-identical to phase 5's of the same snapshot and name (taken from its first Wayland run, which equals all its runs and both its platforms), X11 included, and all 69 screenshots of the scripts are byte-identical to those of the program of 40c0771. The boxes, lines, crosses, and names that the last frame of each of the 300 states drew, and the frames, equal phase 5's.

| Snapshot | Wayland run 1 | Wayland run 2 | Wayland run 3 | X11 run 1 |
| --- | --- | --- | --- | --- |
| x/tools | 15 of 15 | 15 of 15 | 15 of 15 | 15 of 15 |
| sqlite | 15 of 15 | 15 of 15 | 15 of 15 | 15 of 15 |
| libc | 15 of 15 | 15 of 15 | 15 of 15 | 15 of 15 |
| std | 15 of 15 | 15 of 15 | 15 of 15 | 15 of 15 |
| cmd | 15 of 15 | 15 of 15 | 15 of 15 | 15 of 15 |

| Script and snapshot | Platform | Screenshots identical to the program of 40c0771's |
| --- | --- | --- |
| smoke on x/tools | Wayland | 9 of 9 |
| pick on x/tools | Wayland | 6 of 6 |
| tour on x/tools | Wayland | 7 of 7 |
| calls on x/tools | Wayland | 10 of 10 |
| panel on golden/basic.jsonl | Wayland | 17 of 17 |
| calls on golden/calls.jsonl | Wayland | 10 of 10 |
| calls on golden/calls.jsonl | X11 | 10 of 10 |

- **The viewer's memory** (the maximum resident set of the whole run, GNU time -v; recorded, not judged) is larger than in phase 5 in every row. This phase did not look for the cause.

| Snapshot | Viewer's maximum resident set now (phase 5), Wayland, 3 runs (MiB) | X11, 1 run (MiB) |
| --- | --- | --- |
| x/tools | 160 to 161 (156 to 157) | 109 (106) |
| sqlite | 161 to 162 (156 to 159) | 111 (105) |
| libc | 157 to 158 (154 to 154) | 105 (102) |
| std | 188 to 189 (175 to 176) | 138 (125) |
| cmd | 193 to 194 (182 to 183) | 143 (132) |

- **What the numbers do not say.** One run on X11 is one value. Each p95 is that of 60 frames of a state, on a machine that other sessions share; in sqlite, libc, and cmd one Wayland run of `package-selected` 2D is far from the other two (sqlite: 8.17, 8.58, and 11.84 ms; libc: 11.33, 10.92, and 8.59 ms; cmd: 19.68, 18.68, and 30.92 ms), which the median absorbs, so the single runs of phase 6 (libc `package-selected` 2D at 7.81 and 8.65 ms against 10.92 ms now) and the Wayland medians here are not to be told apart by less than a few milliseconds. The same-window controls that the plan asked for in case of a regression (three more gated pairs of this program and the program of 40c0771) were not run, because the verdict lists none. The owner's hands-on check of the interactive path is not part of these measurements.
- **Changes of method.** None to a target, a rule, or a number of runs. The gate polled up to 60 times, as above. A stage `shots` and a check of the screenshots and of the counts that the states drew (against phase 5's) were added to phase 5's script, and the classification of every miss (a known miss, or a regression, borderline or not) and the comparisons with phase 5's and phase 6's numbers were added to the summary beside phase 5's rules, after the runs were made; none changes a value of the verdict (the summary's first eight sections on phase 5's own tables are phase 5's `summary.txt` byte for byte, and its 260 judged values are the same).

*What Phase 4 changed.* In this record the steps of the work are called phase 1 to phase 9, in lower case, to tell them from the design Phases. The programs changed in three places, and the format of the contract in none (Decisions, below).

- **The analyzer** (phases 1 and 2, [go-analyzer.md](go-analyzer.md#diagnostics)). Every non-test Go file that `./...` covers and that the build configuration excludes is one warning, also where the `go` command reports no directory. The Go distribution's modules `std` and `cmd` are analysis targets, where the analyzer had written an empty graph with no diagnostic (exit 0, 0 nodes): `std` gives 24,264 nodes and 55,606 edges in 1.6 s and 663 MiB, and `cmd` 19,981 nodes and 84,866 edges in 3.35 s and 1,591 MiB. Their snapshots are byte-identical across runs, inside `unshare -rn`, and through `scan`. The golden snapshots `basic` and `basic-windows` gained one warning each, the snapshots of x/tools, sqlite, and x/mod did not change, and libc gained 19 warnings (1,283 in all).
- **The bench** (phase 4, [core.md](core.md#scripted-runs)). `bin/yggdra view <file> --script bench` and `open <dir> --script bench` time, without a user, the frames of 7 states in 2D and in 3D and of the search, split into the sections `ui`, `camera`, `pick`, `draw` (with `boxes` and `lines`), `labels`, `imgui`, and `swap`, with the 9 changes in each view (5 of them changes that a user makes), 5 search queries, and the 2 layouts, in 37 steps that write 15 screenshots. A snapshot without a package that holds a declaration, or without a declaration that makes a calls edge, is refused with status 2. Its numbers are evidence that depends on the machine and its load, not checks, and no test compares them with a bound. `view.set_expansion` sets a whole expansion in one step, which is how the states with every box expanded are made. The real-snapshot read test of `core/snapshot` logs its time and no longer bounds it (Q4).
- **The renderer** (phases 7 and 8, [core.md](core.md#views)). The faces of the shown boxes are drawn from a vertex array on the GPU, made again only when the state of the view, the meaning of the layout, or the number of boxes changes. The outlines, lines, dashes, and crosses go straight into rlgl's batch with the vertices of raylib's `DrawCubeWires` and `DrawLine3D`, bit for bit, and the segments of the lines are computed once for a state of the view. The width of each name is measured once, and the names are placed through a grid that gives the placements that testing every placed name gives. No screenshot changed: 144 of 144 pairs are identical in phase 7 and again in phase 8, and in phase 9 all 300 bench screenshots and all 69 of the scripts.
- **The contract** did not change, except for one sentence of its Limits that records the check of the limits against `cmd`, and `schema_version` stays 0.

*Conformance.* The 392 tests of the seven `odin test` packages pass (snapshot 62, graph 49, layout 23, plugin 15, view 98, renderer 80, yggdra 65, against 356 at the end of Phase 3), and so do the 123 of `tools/corecheck`, with no leak or bad free. So do the Go tests of the analyzer (among them `TestStandardLibrary`, which analyzes the standard library, and `TestWalkAgreesWithGoList`, which compares the walk of `./...` with the `go` command), `go vet`, `gofmt`, `go mod tidy -diff`, the format check, and the two runs with `YGGDRA_ANALYZER` (the real analyzer stopped with SIGTERM, and `scan` compared with the six golden snapshots): `sh tools/check.sh` ends with `check.sh: all checks passed`. A scan of the six real snapshots (x/tools, sqlite, x/mod, libc, `std`, and `cmd`) writes the same bytes as it did in phase 3, before and after the optimization (6 of 6 in phase 5 and again in phase 9).

*Hands-on check by the project owner.* Performed in Phase 4, which Phases 2 and 3 did not get, on 2026-12-02, by the project owner with a real mouse and keyboard, after the optimization and before this record, so that the owner checked the program that ships: `bin/yggdra` and `bin/go-analyzer` built from the committed tree with the code of b090fad (the commit of phase 8; the commit of phase 9, 03d4fe6, differs from it only in this document). The owner ran `bin/yggdra open "$(go env GOMODCACHE)/golang.org/x/tools@v0.52.0" -- -goos linux -goarch amd64; echo "exit=$?"` on Wayland and, with `env XDG_SESSION_TYPE=x11` in front, on X11, with the nine-item checklist of decision Q3 A, and gave one report for all items and both platforms (their words, translated: "Everything, on both, is smooth and seems to have no problem"). Each cell below stands on that report, not on a note of its own.

| # | Item | Wayland | X11 |
| --- | --- | --- | --- |
| 1 | Left drag in 3D orbits, right or middle drag pans, the wheel zooms, F2 and the 2D and 3D buttons switch the view | OK | OK |
| 2 | Hovering a box gives it a white outline and names it in the status bar; a click selects (magenta, with orange and cyan neighbours), a click on nothing clears, a drag is no click | OK | OK |
| 3 | A double-click on a package expands it to its declarations and another collapses it; the arrows of the tree do the same | OK | OK |
| 4 | The edge kind `calls`, the mode `all`, and hops 2 change the lines | OK | OK |
| 5 | In the search, letters, Backspace, the arrows, and Enter work, Escape gives back the old text and does not close the window, and a click on a result frames it | OK | OK |
| 6 | The wheel over each panel scrolls it and does not zoom | OK | OK |
| 7 | Resizing the window re-frames a camera that was not moved | OK | OK |
| 8 | With go/ssa expanded in the kind `calls`, moving the camera feels smooth | OK, smooth | OK, smooth |
| 9 | The window's close button ends the program with status 0, and the last line `yggdra: frames=... mean_frame_ms=...` shows about 16.7 ms (vsync) | OK | OK |

- **Item 9, the numbers.** The owner also pasted the end of one run's output: `yggdra: frames=988 mean_frame_ms=16.67`, raylib's lines that unload its objects, and `exit=0`. They did not say on which platform the run was made, so these numbers are recorded for one run on one of the two platforms, not for both, and the item stands on the owner's report for the other platform, with no numbers quoted. 16.67 ms is the 60 frames per second that vsync gives. Among the pasted lines is raylib's `VAO: [ID 2] Unloaded vertex array data from VRAM (GPU)`, the log of the renderer giving back the vertex array of the faces before the window closed, so the faces were kept on the GPU in that run; only the end of the output was pasted, so the start, where the warning of the fallback path would stand (Known limits and risks, below), was not seen.
- **Findings.** None: the owner reported no problem on either platform, so nothing was found and nothing was fixed in Phase 4.

**Decisions.** The project owner answered seven questions on 2026-12-02, each between options that were listed with their costs: Q1 to Q5 before the work began, Q6 after phase 5 listed its 12 misses, and Q7 after phase 6 found no pixel-identical combination that met its rule. The owner chose option A each time, the one that the plan recommended. The reasons and costs are those of the options they chose.

- **Which graphs larger than x/tools to measure (Q1).** Chosen: teach the analyzer the Go distribution's modules `std` and `cmd`, then measure `std` and `cmd` beside x/tools, sqlite, and libc. Reason: the module cache holds no module larger than x/tools (6,622 nodes), the next largest being libc (5,390 nodes), while the two modules are always local, and the analyzer wrote an empty graph with no diagnostic for both, a silent failure that this removes. Cost: an analyzer change (the contract, the IDs, and the core stay), a Go test that analyzes the standard library (2.9 s and 762 MiB with an empty build cache, as measured), and snapshots that follow the Go release that the flake pins. Not taken: one larger third-party module fetched by `go mod download` (network use, and a size that cannot be checked before the fetch), synthetic modules (not real code, so no real answer to §12 question 3), and the cache alone (nothing above 6,622 nodes).
- **The targets (Q2).** Chosen, in the owner's terms: the states that a user reaches have a p95 frame time of at most 16.7 ms, as the median over 3 Wayland runs and in the X11 run, in 2D and 3D, on every real snapshot measured; the changes that a user makes take at most 100 ms including the first frame after; the states with every box expanded are recorded and not judged; and a miss makes phase 5 return to the plan. Reason: 16.7 ms is the 60 frames per second that vsync gives an interactive run, and the p95 judges the stutters that a median hides. Cost: any miss sends the plan back with the dominant part of the frame, as the 12 misses of phase 5 did. Not taken: judging every box expanded too, at 33.3 ms (an optimization phase very likely), Phase 1's median only (stutters and slow changes not judged), and no thresholds.
- **The owner's hands-on check, and when (Q3).** Chosen: the owner does the check of the interactive path that Phases 2 and 3 never got, with the nine items above, on both platforms, and the documents replace "not performed" with the report. Cost: about 15 minutes, and a problem would have become a finding, fixed in Phase 4 only if the owner asked. The option put the check after phase 5 and before phase 6. When the plan was changed twice (phases 6 to 9 entered after phase 5), the check moved to after phase 9 and before this record, so that the owner checked the viewer that ships; its intent did not change. The outcome is above.
- **The reader's time bound (Q4).** Chosen: remove the 1 s assertion of `test_read_real_snapshots` of `core/snapshot`, keep the count pins, and log the time. Reason: Phase 3 left the bound to the owner, because its margin was about 1.2 on a busy machine. Cost: the test can no longer fail because of load, and a slower reader shows in measurements and not in the test (phase 5 measured the read at 194 to 419 ms in the test build). The other env-gated bounds, 100 ms for a layout and 2 s for the groups, have margins of 13 times and more and stay. Phase 3's risk, the reader's time bound, is closed by it.
- **A warning for an excluded file everywhere (Q5, §12 question 17).** Chosen: one warning for each excluded non-test Go file that `./...` covers, whether or not its directory is a package node. Reason: the existing diagnostic record carries it, with contract v0 unchanged; planning found no such directory in x/tools, sqlite, or x/mod, one in `fixtures/go/basic`, and two in libc (19 files). Cost: the golden snapshots `basic` and `basic-windows` gained one warning each, and the counts of the Odin tests followed (5 diagnostics against 4, and 4 against 3); the analyzer mirrors the `go` command's rules for `./...` (`testdata`, `vendor`, names that start with `.` or `_`, nested modules, no symbolic links), pinned by tests, with the risk that a later Go release changes them. The build differs from the option in four ways, all tested and in [go-analyzer.md](go-analyzer.md#diagnostics): the walk also honors the `ignore` directives of the root's `go.mod`, as `go list` does; a directory named `vendor` is covered itself, and only what lies below it is left out; a directory whose import path is malformed, such as `my dir`, gives no warning, because the load cannot say which directory it reported; and a symbolic link named like a Go file counts as a file, without a stat.
- **No visible change is approved in advance (Q6).** Asked after phase 5's 12 misses, which the boxes dominate. Chosen: no visible change is approved in advance. If the pixel-identical changes left a miss, the phase would stop and bring the measured effect of each visible option, with before and after screenshots, and the owner would choose then. Reason and cost: nothing on the screen changes without the owner seeing it, at the price of one more round trip if it is needed. The visible options were B (a box whose smaller side is under 2 pixels is drawn without its outline), C (a box whose larger side is under 1 pixel is not drawn, nor hovered or picked, which changes the rule of [core.md](core.md#views) that every shown box is drawn), and D (both). In phase 6 they were benched on top of C5, and none lowered cmd `package-selected` in 2D (18.6 to 18.9 ms), so the question came back to the owner as Q7.
- **How far the optimization goes (Q7).** Asked after phase 6 found that no combination met its selection rule. Chosen: implement C5, which is V3 + V4 + V5 (the faces in a vertex array on the GPU, the lines computed once for each state of the view, and the label grid with the widths measured once) and is pixel-identical; measure again by phase 5's method with the unchanged targets (16.7 ms and 100 ms); record a state that still misses as a known miss that does not send the plan back; change nothing visible (Q6 A stands); and finish Phase 4. Reason as the option stated it: C5 draws the 45 screenshots of phase 5 byte for byte, fixes four of the six states (sqlite and libc `package-selected` in 2D, cmd `package-calls` in 2D and 3D) and leaves cmd `package-selected` at 19.24 and 18.88 ms in 2D and 16.16 and 16.12 ms in 3D (its two runs), and the visible options B, C, and D leave that state at 18.6 to 18.9 ms too. Cost: a known miss remains; C5 depends on rlgl's default shader and the order of its draw calls, which the screenshot oracle guards; and culling what lies outside the view is untried and expected to be weak where the view frames the expanded package. Not taken: C5 plus one more bounded exploration of pixel-identical changes, and no change of the renderer in this work.
- **The contract stays at `schema_version` 0.** Nothing outside this repository writes or keeps a snapshot, and every change of the format still updates the analyzer, the core, the fixtures, and the tests together. Phase 4 found nothing that promises compatibility: the warning for an excluded file is the existing diagnostic record, `std` and `cmd` change no format, and the optimization changes no record. The first need for compatibility is Phase 6's comparison of the snapshots of two commits, where `schema_version` 1 becomes due ([contract.md](contract.md)).

*Known limits and risks.* The viewer's limits are in [core.md](core.md#limits), and the limits of the relationship check are in its part above (the receiver's type of a method call is not recomputed, and 265 `.Error()` calls with no edge are taken for the method of the built-in `error`); it found nothing to fix. Phase 4 adds these:

- **The known misses (decision Q7 A).** One state misses its target, on both platforms, and it is called a miss here and not a pass: cmd `package-selected` in 2D, the selection of the declaration with 2,042 callees in the expanded largest package of cmd (6,300 boxes, 194 names, and 33,336 lines drawn). Its p95 of `total` is 19.68 ms on Wayland (the median of three runs of 19.68, 18.68, and 30.92 ms) and 18.96 ms on X11, against 16.7 ms; phase 5 had 38.19 and 37.67 ms. Its largest sections (p95, Wayland and X11) are `boxes` 7.41 and 7.05 ms, `labels` 7.38 and 6.45 ms, and `lines` 3.73 and 3.57 ms. cmd `package-selected` in 3D meets its target by only 0.35 ms on Wayland (16.35 ms) and 0.36 ms on X11 (16.34 ms), with one Wayland run over it (17.17 ms): it counts as met, and a slightly busier machine or a slightly larger graph would miss it. Every other judged value is within its target, among them every change (the largest takes 56.54 ms) and every search query (the slowest takes 10.04 ms).
- **What phase 6 found about where the time goes.** The cost of a box is per vertex in raylib's immediate mode: a vertex costs 41 ns through `rlVertex3f` (41.5 ns for the faces and 41.3 ns for the outlines of cmd `package-selected` in 2D), however small the box is on the screen, and it is not the calls around the vertices or a wait for the buffer (a larger batch and direct vertices did not lower it). rlgl can keep only triangles on the GPU (`rlDrawVertexArray` draws triangles only), so the faces are kept there, and the outlines (24 vertices for each box) and the lines (2 vertices each) are still emitted every frame, which is what remains of `boxes` and `lines` in the known miss. Culling what lies outside the view was not tried or measured; it is expected to be weak in that state, where the view frames the expanded package. The visible options B, C, and D left the state at 18.6 to 18.9 ms in 2D, so they would not have removed the miss either. How the misses could meet the target without a visible change is §12 question 18.
- **The states with every box expanded** are recorded and not judged, because no control of the program reaches them. After the optimization their p95 of `total` (everything-calls and everything-selected, in 2D and 3D, on both platforms) is 10.94 to 13.81 ms on x/tools, 9.19 to 19.76 on sqlite, 7.17 to 13.64 on libc, 31.51 to 33.26 on `std`, and 29.45 to 37.26 on `cmd`, against 20.88 to 23.36, 16.40 to 26.03, 14.87 to 18.05, 64.68 to 68.98, and 59.93 to 62.19 ms in phase 5. Only x/tools and libc stay under 16.7 ms in all of them, and these states are hairballs at every size (§12 question 3), so no one reads them.
- **The Go release.** The snapshots of `std` and `cmd` follow the Go release that the flake pins: their counts are those of Go 1.27.3 for linux/amd64 (`std` has 24,264 nodes and 1,213 warnings, `cmd` 19,981 and 137), so `TestStandardLibrary` checks lower bounds and named packages only, and the analyzer's rule for the two modules was tested against Go 1.27.3 and no other release (§12 question 20). That test runs in every `go test`, which takes 2.9 s and 762 MiB with an empty build cache and about 10 s inside the whole suite on a loaded machine; `cmd` takes 3.35 s and 1,591 MiB, so no test analyzes it, and its warnings were compared with `go list` by a script of this work that is not in the repository.
- **The walk of `./...` mirrors the `go` command.** The warnings for files in directories that the `go` command does not report (111 in 22 directories of `std`, 31 in 26 of `cmd`) come from a walk of the root with the rules that `go list ./...` has in Go 1.27.3, found by running it and by reading cmd/go (the `ignore` directive of `go.mod` exists only since Go 1.25). `TestWalkAgreesWithGoList` repeats the comparison with the `go` command on every `go test`, so a release that changes what `./...` covers fails it; until the test is run with that release, the two can disagree. A directory that cannot be read, which stops the walk of the `go` command too, now leaves out every warning of the walk ([go-analyzer.md](go-analyzer.md#diagnostics)). Three limits are recorded and not fixed: a directory whose import path is malformed gets no warning, a symbolic link named like a Go file that points at a directory counts as a file where `go` skips it, and a `go.mod` that is a symbolic link (a link named `go.mod` that points at a directory, or that dangles) ends the walk as another module, where the `go` command, which follows the link, does not.
- **`builtin/builtin.go`.** The walk gives this file the warning `excluded by the build configuration`, although the reason that the `go` command does not report `builtin` is that it is a pseudo-package that it never reports. The file is one that `./...` covers, so the warning stays, and a reader may take it for a file that a build tag excluded.
- **A GOROOT behind a symbolic link.** A package of the Go distribution belongs to the analyzed code when its directory lies inside the root that the analyzer resolved. If the `go` command reported a GOROOT through a symbolic link, so that a package's directory did not lie below the real root, the packages would stay external and the analyzer would write the empty graph again, with no diagnostic. This is recorded and not fixed: the dev shell's GOROOT is a real path, and the isolated environment sets none. Likewise a package of `std` whose import path starts with `cmd/` would be analyzed with a `dir` that starts with `cmd/`; none exists in Go 1.27.3.
- **cmd's external group.** The calls of `cmd` reach the standard library, so `cmd` has 166 external packages with 1,581 external declarations (`std` has 8 external packages, from `vendor/`). With the weight of 1 for an external package that Phase 3 chose, the external group of `cmd` is 0.9 % of the root square; it would be 8.7 % if every node counted, the rule that Phase 3 turned down. Phase 4 did not revisit that decision.
- **The viewer's memory** is recorded and not judged. After the optimization its maximum resident set is larger than in phase 5 in every row, by 3 to 13 MiB: 13 MiB on `std` and 11 MiB on `cmd` on both platforms, and 3 MiB on x/tools on X11 (cmd: 193 to 194 MiB on Wayland against 182 to 183, and 143 against 132 on X11). The cause was not looked for, and none is claimed. The `swap` of cmd `package-selected` in 3D, which was 0.25 ms in phase 5, is 2.03 ms now, and its cause was not looked for either (§12 question 19).
- **The fallback of the faces.** When the vertex array of the faces cannot be made (the GPU gives no vertex array object, the default shader lacks the position or color attribute, or the vertices are more than one buffer holds), the renderer logs the `WARNING` line `the faces cannot be kept on the GPU, and are drawn one by one` each time it makes the faces again, which is when the view state, the meaning, or the number of shown boxes changes (the key that [core.md](core.md#views) gives), not once, and draws the faces one box at a time as raylib's `DrawCubeV` does; a build in which the upload always fails draws the same pictures as before the optimization. [development.md](development.md#scripted-runs) names that line beside the lines of GLFW error 65548 that a Wayland run logs. No such run was seen: none of the logs of the program as built, in phases 7 to 9, has the line, and the owner's pasted lines show the faces on the GPU.
- **The evidence of identical pictures is not in the repository.** The scripts, logs, tables, and screenshots of the measurements and of the pixel-identity checks are in the plan directory of this work. The tests of `core/renderer` (80) check the vertices of a box, the data of the vertex array, the cache of the lines, the keys, the matrix product, and the placement of the names against the placement that tests every name; the loops that emit the outlines and the lines and the procedures that use the GPU are covered only by windowed runs (the screenshot comparison and the comparison of the vertices with raylib's), which are not in the repository. The drawing relies on rlgl's default shader and default texture and on the order faces, outlines, lines, so a later change of raylib or of the renderer has to be compared with the pictures again.
- **What the bench measures.** `package-selected` selects the declaration or method with the most outgoing calls edges, so on x/tools it is the method `builder.expr0` of go/ssa, which also expands its type (801 boxes against 753 in `package-calls`); the filter that would leave out methods is one place (`bench_busiest_declaration`). The search's frames are the typing and erasing frames, 3 for each character of the largest package's name (9 on x/tools, 21 on `std`), so its p95 is of 9 to 21 frames, and `search` exists in 2D only. Times are taken inside `app_frame`, so input, scripts, and checks are in none of them, and the first frame after a change and the frame that writes a screenshot are in no statistics. Other sessions' jobs share the machine, so one run of a state can differ from the next by 10 ms or more (the third run of cmd `package-selected` in 2D is 30.92 ms against 19.68 and 18.68): the verdict takes the median of 3 runs and gates every run on the load.
- **The timing criterion of phase 8 was amended, and its literal reading failed.** The step for the labels, phase 8, asked that the labels of cmd `package-selected` in a gated run be within 25 % of phase 6's V5, 5.52 ms in 2D and 4.58 ms in 3D at p95 (limits 6.90 and 5.72 ms). The named run had 7.45 and 6.04 ms (135 and 132 %, and the rule called it loaded by 0.05 of load), and only 1 of 5 runs was inside both limits, so phase 8 returned `failed` on that criterion alone and its result file stays the record of that reading. Its code was not at fault: phase 6's C5 program, whose label code is V5's, run right after each of the five runs, was over each limit in 2 of the 5 windows (the 2D limit in windows 2 and 5, the 3D limit in windows 1 and 5; 8.73 ms in 2D in one). The plan of this work amended the criterion on 2026-12-02 to what it meant, against V5's code measured in the same window: the median over the pairs of the program's labels p95 over the control's at most 1.25, and an interleaved comparison of `place_labels` with V5's in one process at most 1.25 times its cost. Over the five pairs the medians are 1.081 in 2D and 0.991 in 3D, and the comparison gives 1.012 and 1.017 times V5's cost, so the amended criterion is met. The literal one is not: in the gated runs of phase 9, which were not loaded, the labels of that state are 7.38 ms in 2D (the Wayland median; 6.45 ms on X11) and 4.84 ms in 3D, which is over 6.90 ms in 2D and under 5.72 ms in 3D.

### Phase 5 — Release

The project owner decided on 2026-12-06 that a release comes next, before the extensions that were planned as Phase 5 and are now Phase 6. Today the programs run only on the machine that built them: `bin/yggdra` links raylib 6.2, GLFW 3.4, the C++ runtime, and glibc 2.44 dynamically, by `/nix/store` paths of the dev shell (`ldd bin/yggdra`). The flake has a dev shell and checks but no package, `README.md` holds only its title, and neither program reports its version. The owner chose a tarball for Linux in general and no Nix package, and a phase that stops before anything is published.

- A tarball for Linux on x86-64 that runs outside Nix. It holds `yggdra` and, next to it, `go-analyzer` ([core.md](core.md#the-analyzers-location)), with the license and the notices of the third-party code that the programs contain ([third_party/README.md](../third_party/README.md), raylib, GLFW). raylib and GLFW are linked into `yggdra`, so the system provides only what a Linux desktop has. The oldest glibc, and the system libraries that the program still loads (OpenGL and the libraries of Wayland or X11), are settled when the phase is planned and listed in the README. Done: `tools/release.sh` builds `yggdra-0.1.0-linux-x86_64.tar.gz` with `yggdra`, `go-analyzer`, `README.md`, `LICENSE`, `THIRD-PARTY-NOTICES.md`, and `licenses/`. The floor is glibc 2.28 and x86-64-v2, and the libraries are those of [development.md](development.md#libraries) and the README.
- A documented command builds the tarball from the committed tree, and a CI workflow builds it and checks it outside the dev shell, on at least one Linux distribution without Nix. Done: `nix develop .#release -c sh tools/release.sh` ([development.md](development.md#release)), and the workflow `.github/workflows/tarball.yml`, which runs `tools/release-check.sh` in an AlmaLinux 8 container ([development.md](development.md#the-tarball-workflow)).
- Both programs report their version. A release of the 0.x series is numbered as such while the contract is at `schema_version` 0. Done: `yggdra version` and `go-analyzer -version`, from the file `VERSION` (0.1.0), which the analyzer also writes into every header as `analyzer.version` ([development.md](development.md#version)).
- The `go` command of the user (§12 question 14). The analyzer runs the first `go` on `PATH`, and outside the dev shell that command can be of another Go release than the one that built the analyzer. The phase decides what the analyzer does then, tests it, and documents it. Done: a `go` command of a newer Go release is refused, and the same or an older one runs ([go-analyzer.md](go-analyzer.md#the-go-release)).
- Snapshots outside the repository. A release is the first time that snapshots are written and kept outside this repository, by its users. The phase states what a 0.x release promises about the snapshots of `schema_version` 0, for example that a release reads only the snapshots that a release of the same contract wrote, or it promotes the contract to `schema_version` 1 (§12 question 21). Done: `schema_version` stays 0, and the promise is in [contract.md](contract.md#snapshots-kept-outside-the-repository).
- `README.md`: what yggdra is, what it needs (a Go toolchain for `open` and `scan`, a desktop for the viewer), how to install the tarball, and the commands `open`, `scan`, and `view`, with links to the documents. Done: [README.md](../README.md).
- Not in this phase:
  - Publishing. The phase ends with the tarball, the workflow, and the documents ready, and a tag and a GitHub Release are made only when the project owner decides, after reviewing them.
  - A Nix package, and installers or packages of distributions.
  - Other platforms. aarch64 is unchecked ([core.md](core.md#views)), and macOS and Windows stay outside the MVP (§2).

**Completion criterion:** On a Linux x86-64 system without Nix, the tarball built by the documented command from the committed tree runs `yggdra open` on a Go module, `yggdra scan`, and `yggdra view` of the saved snapshot, and both programs report their version. The behavior with a `go` command of another Go release is decided, tested, and documented, and so is what a release promises about its snapshots. The README explains how to install and use the release, and nothing is published. Met, with the evidence of Results: the tarball built from the committed tree ran `scan`, `open`, and `view` of the saved snapshot in an AlmaLinux 8 container without Nix, in the CI run below, and both programs printed their version there. The behavior with another Go release and the promise about snapshots are decided, tested, and documented, and the README is written. Nothing is published. The exceptions are in Known limits and risks: Wayland and a CPU without AVX were not run outside Nix.

**Results.** The work ran on 2026-12-06, in four steps (version, `go` release, tarball, CI), then this record. The Go release is go1.27.3, and Odin is `dev-2026-11a`.

*The build.* `nix develop .#release -c sh tools/release.sh` builds `dist/yggdra-0.1.0-linux-x86_64.tar.gz` (9.3 MB) in 40 to 70 s on the 16-CPU machine, with the store and the module cache warm, and in 1 min 17 s in CI on `ubuntu-24.04` with the Nix cache. zig 0.17.1 compiles and links against glibc 2.28 with `-mcpu=x86_64_v2`. raylib 6.2 is built by its own Makefile with its bundled GLFW 3.5.1 for X11 and Wayland, Dear ImGui by `third_party/build-imgui.sh`, Odin writes objects, and `go-analyzer` is a static Go build with `CGO_ENABLED=0`. The tarball holds `yggdra` (11.9 MB), `go-analyzer` (8.7 MB), `README.md`, `LICENSE`, `THIRD-PARTY-NOTICES.md`, and 16 files in `licenses/`, under one directory, with owner 0, the commit time of `HEAD` as mtime, sorted names, and `gzip -n`. It is not reproducible bit for bit: Odin stores the path of the temporary build directory in `yggdra`, and every other file is the same in two runs.

*The ELF facts* (`tools/release.sh` fails the build unless they hold). `yggdra` has the interpreter `/lib64/ld-linux-x86-64.so.2`, no RPATH or RUNPATH, and the NEEDED entries `libm.so.6`, `libc.so.6`, `ld-linux-x86-64.so.2`, `libpthread.so.0`, and `libdl.so.2`. The highest `GLIBC_` version that it references is 2.27 (the limit is 2.28), and `objdump` finds no instruction of x86-64-v3: no AVX, FMA, BMI1, BMI2, LZCNT, or MOVBE instruction. Odin's default for amd64 is x86-64-v2: the 89 objects of `core/yggdra` are the same with and without `-microarch:x86-64-v2`, and `-microarch:x86-64-v3` changes 62 of them. `go-analyzer` is static.

*The notices.* `THIRD-PARTY-NOTICES.md` names Odin's packages, raylib, GLFW, the 17 third-party headers that raylib's build compiles and the 9 Wayland protocol files, Dear ImGui with its three stb files and its two embedded Proggy fonts, odin-imgui, Odin's `core:unicode` tables (UNICODE LICENSE V3), zig's compiler-rt, the glibc start files and `libc_nonshared` members that the link pulls in, go1.27.3, and the three `golang.org/x` modules. The record of raylib's third-party files has 32 entries (6 of them are named by raylib's sources and not compiled). zig's compiler-rt is under the MIT license of Zig, not Apache as the plan expected, and the glibc start files are linked, LGPL-2.1-or-later, as the plan did not expect. The build fails when the set of these files, their recorded texts, or the license words that the notices rely on change. The final review of the phase found the fonts and the Unicode tables missing and added them; the notices are not proved complete, and development.md says which linked code under licenses that exempt binary copies (Boost Software License 1.0, Apache-2.0 with the LLVM exception) they leave out.

*CI.* The workflow `tarball` passed on the pull request, as did `check`: [run 47606053145](https://github.com/shutx-net/yggdra/actions/runs/47606053145), 2026-12-06. It builds the tarball (1 min 17 s), unpacks the official go1.27.3, whose sha256 it checks and whose release it compares with the flake's, and runs `tools/release-check.sh` in AlmaLinux 8.10 with glibc 2.28 and no Nix. Every step passed: `tools`, `unpack`, `libraries` (`ldd` finds no `not found`), `yggdra-version` (`yggdra 0.1.0`), `go-analyzer-version` (`go-analyzer 0.1.0 (built with go1.27.3)`), `scan` (the 15,803 bytes of `fixtures/snapshots/golden/calls.jsonl`, equal byte for byte), `xvfb`, `open` and `view` (each exit 0, with the 10 screenshots 70 to 79 of the script `calls`, none empty), and `newer-go` (a fake `go1.99.0` is refused). Mesa 23.1.4 gave the renderer `llvmpipe (LLVM 17.0.6, 256 bits)` and OpenGL `4.5 (Core Profile)`. The packages were Xvfb 1.20.11, Mesa 23.1.4, libglvnd, and libX11 1.6.8 with the Xrandr, Xinerama, Xcursor, and Xi libraries. The run covers X11 through Xvfb and a software renderer only. It checked the tree before the final review of the phase, which found the missing notices above, a CPU rule that let instructions of x86-64-v3 through, a build step that went on after a failed command, a `go build` that took the caller's Go environment, and a contract fixture that no longer matched its Example. The fixes were made in the same pull request, and both workflows passed on it again before the merge.

*The local runs.* NixOS has no `/lib64/ld-linux-x86-64.so.2`, so the tarball's `yggdra` ran there through a patched copy (a new interpreter and `LD_LIBRARY_PATH`, [development.md](development.md#checked-on-nixos)). `version`, `scan` of `fixtures/go/calls` (equal to the golden snapshot), and `open` and `view` with `--script calls` exited 0 on Wayland and on X11. The screenshots of `view` are byte for byte those of the dev build `bin/yggdra`.

*The `go` release.* The check compares the Go language versions, runs the same and older releases unchanged, and refuses a newer one with one line and status 1. It was tested with unit tables and fake `go` commands only ([go-analyzer.md](go-analyzer.md#the-go-release)).

**Decisions.**

- **The build route is zig and Odin's object mode.** The dev shell's gcc links the newest glibc of its store, and no gcc of it can link against an older one. `zig cc` links against glibc 2.28's symbol versions on any host. `odin build -build-mode:obj` writes objects, and one `zig cc` link joins them with Dear ImGui and raylib. Cost: zig 0.17.1 is another pinned tool, and the notices must name what it links (compiler-rt and the glibc start files).
- **glibc 2.28 and x86-64-v2 are the floor.** 2.28 is `manylinux_2_28` and RHEL 8 and its rebuilds, the oldest enterprise distributions still supported. x86-64-v2 is Odin's own default for amd64, and the build passes it explicitly so that a change of the default cannot raise the floor unseen. Cost: no system older than 2009 or glibc 2.28, and no tuning for newer CPUs.
- **raylib's bundled GLFW 3.5.1, built by raylib's Makefile, with two switches.** The release cannot use nixpkgs' raylib and GLFW 3.4, which find their libraries by store path. `SUPPORT_CLIPBOARD_IMAGE` is off because it would make libX11 a link-time dependency, and the audio module is left out. GLFW opens the X11 and Wayland libraries at run time, so one binary serves both. Cost: the GLFW of the release differs from the dev shell's (Known limits).
- **No C++ runtime.** Dear ImGui is built without exceptions and RTTI and needs only `__cxa_atexit` from glibc, so `libstdc++` is not a dependency.
- **The tarball's layout and notices.** One directory with the two programs in it, because the core finds the analyzer next to its own real file ([core.md](core.md#the-analyzers-location)). The notices are made from the pinned sources, and the build fails when a component, a text, or a license phrase changes. The project owner decided on 2026-12-06, during Phase 3, that for glibc's `init.c` (one constant, `_IO_stdin_used`, LGPL-2.1-or-later without the linking permission of the other glibc files) the notice and the LGPL text in the tarball are enough ([development.md](development.md#notices)). The same day the owner agreed that a windowed run's log only needs the line `yggdra: frames=`, which is the last line of stderr and not of a log of both streams, and development.md says so.
- **`VERSION` is the one source, and 0.1.0 is the first number.** `yggdra` reads the file when it is compiled, and `go-analyzer` has the same number in a constant that a test compares with the file. The header's `analyzer.version` names the release that wrote a snapshot, and the six golden snapshots were regenerated. 0.x says that the contract is at `schema_version` 0.
- **A newer Go is refused, and the same and older ones run.** The analyzer type-checks with the `go/types` of the Go that built it, and the standard library comes from the user's `GOROOT`. A newer library can use features that an older checker does not know, and the errors would be about the tool, not the user's code. An older library is read by a newer checker, which knows its features. The check compares language versions, not patch levels. Cost: a user of a newer Go needs an older `go` first on `PATH`, or a release built with the newer Go. Closes §12 question 14.
- **A 0.x release promises only that it reads the snapshots that the same release wrote.** `schema_version` stays 0 ([contract.md](contract.md#snapshots-kept-outside-the-repository)). A snapshot is a cache that a new scan makes again, nothing converts an old one, and a rejected one is named by line and rule. Promoting the contract to 1 would promise compatibility that nothing needs yet. It is due in Phase 6, before the snapshots of two commits are compared. Resolves §12 question 21 for this phase.
- **CI is one job on `ubuntu-24.04`, which builds with Nix and checks in an AlmaLinux 8 container, and it uploads nothing.** The image is pinned by the digest of its multi-architecture index, and the official go1.27.3 by its sha256. AlmaLinux 8 has glibc 2.28, the floor itself, so a newer symbol would fail there. Cost: the image digest and the Go archive's checksum live in the workflow, outside `flake.lock`, and the packages of `dnf` are not pinned.

**Known limits and risks.**

- Wayland was run only locally, through a patched copy, and not in CI. The container has no compositor, and the check does not cover a real GPU either.
- An older Go release than 1.27 has only the evidence of unit tests and fake `go` commands. The rules for `./...`, `std`, and `cmd` were found with go1.27.3 (§12 question 20).
- The tarball's GLFW is 3.5.1 and the dev shell's is 3.4, and the tarball's raylib is built with two switches off. The scripted runs give the same pictures, but a change that only GLFW 3.5.1 shows would not appear in `check.sh`.
- The x86-64-v2 floor is checked statically, on the listing of `objdump`, against a list of the instructions of x86-64-v3. No CPU without AVX ran the programs, and the CI runner has AVX.
- The second Go pin of the workflow (the version and the sha256) and the image digest live outside `flake.lock`, so a Go update in the flake fails the comparison step until the workflow follows.
- The tarball is not reproducible bit for bit (the build path in `yggdra`).
- The phase published nothing: no tag, no GitHub Release, and no upload. Publishing was left to the project owner, after reviewing the tarball, the workflow, and the documents.

**After the phase.** The project owner decided on 2026-12-06, after the phase was merged, to publish 0.1.0: the tag `v0.1.0` and a GitHub Release with the tarball and its SHA-256, built from the tagged commit of `main` and checked with `tools/release-check.sh` outside Nix before the upload, by the procedure of [development.md](development.md#publishing). The README points to the releases. Publishing fixes as released what the phase settled and the owner could still have changed before it: the number 0.1.0, the refusal of every newer Go, and the notices' reading of the embedded Proggy fonts, whose notice in `imgui_draw.cpp` names the MIT license with no text of it, as covered by the MIT text of Dear ImGui. The project owner asked on 2026-12-06, after 0.1.0 was published, for an install script: `install.sh` at the repository root, fetched from `https://raw.githubusercontent.com/shutx-net/yggdra/main/install.sh`, installs a release tarball ([development.md](development.md#the-install-script)). On 2026-12-07 the project owner asked for a Nix package in the repository's flake, reversing the choice above of no Nix package, so that Nix and NixOS users can run yggdra with `nix run` and `nix profile add` ([development.md](development.md#nix-package)).

### Phase 6 — Future Extensions

- Structural differences between two commits.
- Headless analysis in CI.
- Machine-checkable architecture rules, such as layer boundaries and cycle detection.
- `implements` edges and `inferred` candidate callees.
- Analyzers for other languages; OpenAPI, IaC, and runtime traces.

## 10. Proposed Repository Layout

`core/`, `docs/`, the Nix flake, `plugins/go-analyzer/`, `fixtures/`, `spikes/`, `third_party/`, `tools/`, `.github/workflows/`, `VERSION`, and `LICENSE` exist so far. Phase 2 built `core/` fresh and used the spike under `spikes/` only as a reference (§9). `bin/` holds the built programs and `dist/` the release tarball, and neither is in git.

```text
yggdra/
├── core/                     # Odin
│   ├── snapshot/             # JSON Lines read, validate, write      (headless)
│   ├── graph/                # Indexes, groups, layers, queries      (headless)
│   ├── layout/               # Deterministic placement               (headless)
│   ├── plugin/               # Analyzer process management           (headless)
│   ├── view/                 # Selection, roles, and rows, no window (headless)
│   ├── renderer/             # raylib
│   ├── ui/                   # Dear ImGui and its raylib backend
│   └── yggdra/               # Main package: command line, window, scripts
├── bin/                      # yggdra and go-analyzer, built; not in git
├── dist/                     # Release tarball and its checksum; not in git
├── .github/
│   └── workflows/            # check.yml (tools/check.sh), tarball.yml (release and its check)
├── plugins/
│   └── go-analyzer/          # Go analyzer
├── fixtures/                 # Sample Go modules, golden and invalid snapshots
├── spikes/
│   └── phase1-viewer/        # Phase 1 spike (throwaway): raylib + Dear ImGui viewer
│       └── model/            # Its headless snapshot reader and layout, with tests
├── third_party/              # Vendored Dear ImGui and odin-imgui, with their licenses
├── tools/
│   ├── corecheck/            # Checks core/ against the rules of docs/core.md
│   ├── check.sh              # The full check that CI runs
│   ├── release.sh            # Builds the release tarball (release shell)
│   ├── release-check.sh      # Checks a tarball on a system without Nix
│   └── release-notices/      # Record of raylib's third-party files, for the notices
├── docs/
├── flake.nix                 # Pinned development environment, and the release shell
├── VERSION                   # The release number, the one source
├── LICENSE                   # MIT
└── README.md
```

Tests live next to the code they test.

## 11. Toolchain and Testing

- **Pin everything.** The Nix flake pins the toolchain: Go's minor version in `flake.nix`, and Odin, raylib, zig (for the release), and the other tools through the nixpkgs revision in `flake.lock` ([development.md](development.md)). The tarball workflow pins two things outside `flake.lock`: the official Go release (version and sha256) and the AlmaLinux image (by digest). Odin releases are monthly and may break source compatibility, so a lock update is a deliberate change. `go.mod` states the same Go version. Odin has no package manager, so third-party Odin libraries are vendored copies at a recorded commit. They live in `third_party/`, and [third_party/README.md](../third_party/README.md) records each source, commit, archive checksum, license, and local change.
- **The fixtures are the conformance suite.** The Go analyzer must reproduce the golden snapshots byte for byte. The Odin validator must accept every valid sample and reject every invalid one. Both sides are tested against the same files, which is what keeps producer and consumer from drifting.
- **Invalid samples state why they are invalid.** Each one breaks exactly one rule, and states the line and the name of that rule ([contract.md](contract.md#validation)). A sample that is rejected on another line or for another rule fails the test.
- **Golden snapshots do not depend on the machine.** The golden tests fix the target platform with flags, and the fixture modules need nothing outside the repository and the Go distribution. A change of the pinned Go version changes `go_version` in every golden snapshot, so they are regenerated in the same change ([go-analyzer.md](go-analyzer.md#tests)).
- **No JSON Schema file for now.** Nothing in the toolchain would validate against it, so it would drift from the code. The contract is prose plus fixtures until a tool consumes a schema.
- **GUI verification is isolated.** The headless packages are tested offline and without a display. The drawing, the panels, and the window are checked by scripted runs that open a window, and the interactive path is left to the project owner's hands-on check, which design Phases 2 and 3 did not get and the owner performed in Phase 4 (§9, [core.md](core.md#scripted-runs)).

## 12. Open Questions and Risks

| # | Question | Resolved in |
| --- | --- | --- |
| 1 | Does raylib + Dear ImGui work reliably in Odin on NixOS, under Wayland and X11, with nixpkgs' raylib and GLFW? | Resolved in Phase 1: every fragility criterion is met, and raylib stays (§9) |
| 2 | Does 3D help or hurt compared with 2D, and what should the third axis mean? | Resolved in Phase 1: the third axis stays, and its one meaning is the import layer (§9) |
| 3 | Does the containment layout stay readable as node counts grow? | Resolved in Phase 4: at package level, yes, up to 24,264 nodes. The boxes of the packages and directories stay visible and named in every overview of x/tools, sqlite, `std`, and `cmd`. The declarations do not: at the fitted overview a unit is 0.68 pixels, and 90.2 % of x/tools', 98.5 % of `std`'s, and 98.2 % of `cmd`'s declarations and methods are under 8 pixels across, so an expanded package is a field of tiles, and names come with a selection (readable up to a few dozen callees, not at 217 or 2,042). The states with every box expanded are hairballs. The screenshots taken after the optimization are byte-identical to those taken before it, so the judgment holds for the optimized program. A level of detail that changes the picture was benched and did not lower the frame time where it misses (decisions Q6 and Q7), so none is built (§9, Phase 4) |
| 4 | Does `scan` need its own executable without raylib, for machines with no graphics libraries? | When CI use becomes real |
| 5 | Does the ID scheme hold on real code (vendoring, generics, embedding, several `init` functions)? | Resolved in Phase 3: on x/tools, sqlite, and x/mod, analyzed with calls, no ID occurs twice, every `calls` target is a node, and no ID carries type arguments (x/tools calls 30 generic functions of `slices`, `maps`, and `cmp` and methods of the generic type `sync/atomic.Pointer`, each named by its uninstantiated declaration). sqlite's 53 `init` functions get 40 `#N` suffixes, and the 35 of x/tools and the one of x/mod get none, because each file declares one. None of the three modules vendors a dependency, so vendoring and embedding are covered case by case by the fixtures `vendored` and `calls`, and the three streams show nothing that contradicts their rules (§9, Phase 3 Results) |
| 6 | How should test files, several build configurations, and multi-module workspaces enter the model? | After the MVP |
| 7 | When are `implements` edges and `inferred` candidates worth their noise? | Phase 6 |
| 8 | Is process isolation enough for the analyzer, or is OS-level confinement needed? | After the MVP |
| 9 | Should the contract say whether an external package belongs to the standard library, or to which module? External nodes carry only an ID and a name, so the core can neither hide the standard library nor group dependencies by module. | Resolved in Phase 3 for the MVP. The project owner decided on 2026-12-01 to defer it and on 2026-12-02 to keep one external group, which opens and closes like any directory, so that its edges aggregate into one box. The contract does not change for it, and the core still reads no ID and knows no language. Any grouping by module or by the standard library waits for a later version of the contract (§9, Phase 3 Decisions) |
| 10 | How are aggregated edges shown: calls that stay inside one collapsed group, `imports` beside aggregated `calls`, and the unresolved calls of a collapsed node? | Resolved in Phase 3, on 2026-12-02: an edge-kind switch shows `imports` or the aggregated `calls` edges, one kind at a time, and the roles of a selection follow the shown kind. Calls to concrete declarations are solid lines and calls to a method of an interface are dashed lines beside them. An unresolved call has no target, so the box of the declaration that makes it, or the collapsed box that stands for that declaration, has a red cross. What lies inside one collapsed box has no line, and the details list it with its sites under `Calls inside` or `Imports inside` (§8, §9 Phase 3 Decisions) |
| 11 | How does the CLI pass analyzer flags, such as the target platform and build tags, through a core that does not know them? One option is to pass on everything after `--`. | Resolved in Phase 2: everything after the first `--` goes to the analyzer unchanged, so the core knows none of its flags, and `--` is the usual separator for such arguments. `<dir>` comes last and absolute, so that it can never be read as a flag (§4, [core.md](core.md#the-command-line)) |
| 12 | What is the analyzer's default timeout, and how are the `go` processes that it started stopped when the core kills it? | Resolved in Phase 2: the default timeout is 600 s, the default of `go test`, far above the second or two that real mid-sized modules take (§9, Phase 0). The core sends SIGTERM, then SIGKILL after 10 s, which is longer than the 5 s that `go/packages` waits between interrupting `go list` and killing it. The Go analyzer cancels its `go` commands on SIGTERM and SIGINT. `core:os` has no process-group call, so this cooperation is the stop mechanism. SIGKILL cannot be handled, so processes that an analyzer started can outlive it then (§5, [contract.md](contract.md#process)) |
| 13 | Does `open` keep a snapshot, and what is the exit status of `scan` when the snapshot has error diagnostics? | Resolved in Phase 2: `open` keeps no snapshot unless `--output` is given, because the MVP has no caches (§2) and writing into the analyzed repository would be intrusive. `scan` exits 0 also with error diagnostics, because such a snapshot is valid ([contract.md](contract.md#diagnostic)) and the viewer shows it as incomplete. The summary line makes the errors visible. A stricter mode may come with CI use (Phase 6) |
| 14 | What should happen when the `go` command is newer than the Go release the analyzer was built with? In the dev shell both come from the same pin. | Resolved in Phase 5: a `go` command of a newer Go release than the one that built the analyzer is refused, with one line that names both releases and why, and the same or an older release runs. The check compares language versions, not patch levels, and it was tested with unit tables and fake `go` commands ([go-analyzer.md](go-analyzer.md#the-go-release), §9 Phase 5 Decisions). After the release, an older release is tested with a real one: the full check runs the analyzer's tests with the `go` command of Go 1.26 too (question 20) |
| 15 | How are the Dear ImGui bindings kept in the repository? Upstream's build script needs clang and Python, and generated build artifacts are not committed. | Resolved in Phase 1: vendored copies of Dear ImGui and of the generated bindings of `odin-imgui` in `third_party/`, compiled with the dev shell's `g++`, so neither clang nor Python is needed ([third_party/README.md](../third_party/README.md)) |
| 16 | Which license does the project use? | Resolved in Phase 1: MIT, in [LICENSE](../LICENSE) |
| 17 | Should a directory whose Go files are all excluded by the configuration leave a warning? The `go` command does not report it ([go-analyzer.md](go-analyzer.md#packages)). | Resolved in Phase 4: yes, one `warning` for each excluded non-test Go file that `./...` covers, whether or not its directory is a package node (decision Q5 A). The rules of `./...` are those of `go list` in Go 1.27.3, found by running it and guarded by a test against it ([go-analyzer.md](go-analyzer.md#diagnostics), §9, Phase 4 Decisions) |
| 18 | How can the known misses meet the target without a visible change? Two levers were not tried: culling the boxes and lines that lie outside the view, and drawing the outlines and lines from buffers kept below rlgl, whose retained draw handles triangles only | No phase is assigned, unless the project owner names one (§9, Phase 4 Known limits and risks) |
| 19 | Why is the viewer's resident set 3 to 13 MiB larger after the optimization than before it, and why did the `swap` of cmd `package-selected` in 3D rise from 0.25 ms to 2.03 ms? | Not looked for in Phase 4, and no phase is assigned (§9, Phase 4 Known limits and risks) |
| 20 | Do the analyzer's rules for `./...` and for the modules `std` and `cmd` hold for a Go release other than 1.27.3? The snapshots of `std` and `cmd` follow the Go release that the flake pins | When the pinned Go changes: `TestWalkAgreesWithGoList` fails if a release changes what `./...` covers, and the counts of `std` and `cmd` change with the release (§9, Phase 4 Known limits and risks). For Go 1.26 it is answered: since 2026-12-06 the dev shell also holds Go 1.26 (1.26.11), and the analyzer's tests run with its `go` command too. The rules of `./...` agree with its `go list`, its `std` loads without an `error` diagnostic, and the fixtures, lowered to Go 1.26, give the golden snapshots but for `go_version`. `cmd` of Go 1.26.11 was analyzed once by hand, complete and with warnings for excluded files only ([go-analyzer.md](go-analyzer.md#the-go-release)). Releases older than 1.26 stay open |
| 21 | When does the contract become `schema_version` 1? | Phase 6: comparing the snapshots of two commits is the first need for compatibility. Phase 4 found nothing that promises it, so `schema_version` stays 0 (§9, Phase 4 Decisions). Phase 5, the first release, kept `schema_version` 0 and states the promise of a 0.x release in [contract.md](contract.md#snapshots-kept-outside-the-repository): it reads the snapshots that the same release wrote. The promotion to 1 stays with Phase 6 (§9, Phase 5 Decisions) |

**Reconsideration trigger:** Phase 1 did not trigger it: raylib stays (§9). If a later phase shows that UI work, rendering, or NixOS compatibility is significantly harder than expected, replace the rendering layer first (§8). The analyzer and the contract are unaffected.

## 13. MVP Definition of Done

Each item points to its row of the Definition of Done table in §9, Phase 3 Results, where its evidence is.

- [x] The native Odin viewer launches locally on Linux. (Row 1: `open` with the scripts `tour` and `calls` on three real modules, on Wayland and on X11.)
- [x] The Go analyzer runs as a separate process, with no network access and no cgo. (Row 2: `cgo_enabled: false` and `downloads: false` in every header, and runs inside a network namespace with identical bytes.)
- [x] Packages, imports, declarations, and calls are extracted from a real Go module. (Row 3: x/tools and sqlite, with counts.)
- [x] Analyzing the same input twice yields byte-identical snapshots. (Row 4.)
- [x] The core rejects invalid snapshots and names the offending line. (Row 5: 56 samples through `view`, and the four limit samples through the reader's tests.)
- [x] A saved snapshot can be loaded and explored, with camera controls and node selection. (Row 6, by the synthetic input of the scripted runs.)
- [x] Incoming and outgoing dependencies and their source sites can be inspected for a selected node. (Row 7, with the gap that row names: no script opens a concrete calls entry of a declaration or an incoming entry.)
- [x] Interface calls and unresolved calls are visibly distinct from calls to concrete declarations. (Row 8: dashed lines, red crosses, and the classes in colour.)
- [x] A snapshot with error diagnostics is shown as incomplete. (Row 9.)
- [x] `scan` and `view` can be used independently. (Row 10.)
- [x] Viewing a snapshot needs no internet connection or browser. (Row 11.)

The items are ticked on the scripted runs and the recorded checks. The project owner's hands-on check of the interactive path (a real mouse and keyboard, vsync, closing the window) is not an item of this list. Design Phases 2 and 3 did not get it, and the project owner performed it in Phase 4, on Wayland and on X11: all nine items of its checklist are OK, and the owner reported no problem (§9, Phase 4).

## 14. Design Principles

1. **Source First:** Source code is authoritative; the graph is derived data.
2. **Evidence First:** Every displayed relationship keeps its source sites.
3. **Local First:** No web or cloud dependency.
4. **Language-Agnostic Core:** Language-specific analysis lives in analyzers.
5. **Renderer Independence:** No coordinates or styling in the graph model.
6. **Deterministic Output:** Same input, same bytes; stable identities.
7. **Progressive Disclosure:** Reveal detail through exploration, not all at once.
8. **Small Core, Real Analyzer:** A working Go analyzer before any general framework.
9. **No False Certainty:** Established, inferred, and unresolved are never mixed.

---

**Next concrete step:** Phase 6 — structural differences between two commits (§9), where `schema_version` 1 becomes due (§12, question 21). Phase 5 closed the release (§9): a tarball for Linux on x86-64 that runs outside Nix, built by a documented command and checked by CI in a container without Nix, the programs' versions, a decided behavior for a `go` command of a newer Go release (question 14), what a release promises about its snapshots (question 21), and the README. After it the project owner decided to publish 0.1.0 as a GitHub Release ([development.md](development.md#publishing)). It leaves these open for the next work (§12), as Phase 4 left them: the known miss, cmd `package-selected` in 2D at 19.68 ms on Wayland and 18.96 ms on X11 against 16.7 ms, and how it could meet the target without a visible change (question 18); the viewer's larger resident set and the `swap` of that 3D state, whose causes were not looked for (question 19); and the Go release that the snapshots of `std` and `cmd` and the rules of the walk of `./...` follow (question 20).
