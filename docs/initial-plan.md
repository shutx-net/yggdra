# yggdra — Concept and Technical Design

> **Status:** Phases 0, 1, and 2 are done. The Go analyzer and its fixtures exist, and so do the core and the viewer (`core/`: the snapshot reader, the graph, the layout, analyzer process management, and a raylib and Dear ImGui viewer), the commands `yggdra open`, `scan`, and `view`, the Phase 1 spike (`spikes/phase1-viewer/`, throwaway), the vendored Dear ImGui and its Odin bindings (`third_party/`), and the license (`LICENSE`). The viewer shows the package import graph in 2D and 3D. The interactive path of Phase 2 (a real mouse and keyboard) has not been checked by hand (§9). Declarations and calls are drawn: an expanded package shows its types, interfaces, and functions as boxes, an expanded type or interface its methods, and an edge-kind switch shows the aggregated `calls` edges, with interface calls dashed and unresolved calls as red crosses (§8). The Go analyzer emits `calls` edges with certainty, and external call targets as nodes (Phase 3), and the two real snapshots were generated and measured again with them (§9, Phase 3 Results). Phase 1 decided that raylib stays and that the third axis stays, with the import layer as its one meaning (§9). Decisions below are settled for the MVP unless listed as open in §12.  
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
- Snapshot diffs, CI checks, and architecture rules (Phase 5; the contract is prepared for them).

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
| `layout` | Deterministic placement from graph and view state | Odin |
| `view` | The viewer's state without a window: the selection and its roles, the drawn edges, and the rows of the tree, the details, and the search | Odin |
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

Showing every node at once does not help anyone understand a large codebase. The view starts collapsed and reveals detail on demand:

1. **Overview:** packages, grouped by directory, with import edges and aggregated call edges.
2. **Intermediate:** the types and functions of an expanded package.
3. **Detail:** the methods, calls, and sites of a selected declaration.

External packages have no directory. They form a single group until the contract can classify them (§12, question 9).

Design Phase 2 showed the overview level: directory groups and packages as boxes, and `imports` edges as lines. Declarations had no box. They were reached through the project tree and the details panel, and a selected declaration highlighted its package. The single external group stays, and the default edge mode hides the edges that lead to it.

Design Phase 3 adds the intermediate and detail levels. Every type, interface, and function is a box inside its package's box, and every method a box inside its type's or interface's box, each at a fixed place: the layout does not know the view state, so expanding a container shows its children inside it, collapsing hides them, and no box moves. The project tree is the expansion. A row is open when its box is expanded, and the tree starts with every directory open and every package, type, and interface closed, which is the Phase 2 overview, drawn as it was. A click on a row's arrow, a double-click on a box, and a selection made in a list (which opens the rows above it) expand and collapse. The calls between the boxes that are shown are aggregated: an edge-kind switch shows either the `imports` edges or the aggregated `calls` edges, one kind at a time, and the roles of a selection (what it calls, what calls it) follow the shown kind. Calls to concrete functions and methods are solid lines, calls to a method of an interface are dashed lines beside the solid ones, and unresolved calls, which have no target, are a red cross on the box that makes them. What lies inside one box has no line, and the details list it with its sites.

### Layout

- Layout is a deterministic function of the graph and the view state (which groups are expanded). It uses no randomness and does not depend on input order.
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

The viewer's 3D needs are small: boxes, lines, and text. The spike draws them with raylib's immediate-mode calls and, with the whole x/tools snapshot drawn, meets the frame-time criterion without instancing (§9). `core/renderer` does the same for the groups and the packages.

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

*Containment layout* (§12, question 3). At the overview of x/tools (1280 x 800), 99.8 percent of the leaf boxes are at least 2 px wide (`small_cell_share`, the share of leaf boxes whose smaller side is under a given size, is 0.0017 at 2 px, 0.017 at 4 px, and 0.79 at 8 px). Boxes are therefore visible but most names are not: only the larger packages are labelled, and the declarations become readable after zooming in. sqlite's `lib` holds 3,857 of its 4,653 nodes and is one unlabelled grid of about 8 px cells at the overview, readable only when zoomed well inside. There 3D adds nothing, because `lib` is a flat slab (sqlite's highest import layer is 3). Edges in the module mode form a hairball at the overview in both views, while the highlighted edges of a selection stay clear because the rest is dimmed. The 2D containment layout is readable at package level on both real projects. Larger projects and level of detail remain for Phase 4.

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

**Completion criterion:** `yggdra open <dir>` shows the package import graph of a real repository. Met: see Results. The interactive path, with a real mouse and keyboard, is not run by any script, and the project owner's hands-on check of it was not performed (below).

**Results.** The work ran on 2026-12-01, with the tests of each behavior written first. The machine is the one of Phase 1 (AMD Radeon 680M, Mesa 26.3.1, KDE Plasma, 1280 x 800 window, no vsync), with Go 1.27.3 and Odin `dev-2026-11`.

*Conformance.* The reader accepts every sample of `fixtures/snapshots/valid` and `golden` and rejects each of the 60 samples of `invalid` with the rule and the line of `manifest.json`. It reads the two real snapshots in 73 ms (x/tools) and 42 ms (sqlite), validation included, in the test build. `yggdra scan` reproduces the five golden snapshots and the two real snapshots byte for byte: x/tools v0.52.0 (5,361 nodes, 2,213 edges, 0 errors, 31 warnings) and modernc.org/sqlite v1.61.1 (4,653 nodes, 112 edges, 0 errors, 327 warnings), each in about 1 s from the module cache with `GOPROXY=off`. The 281 tests of the seven `odin test` packages pass (snapshot 62, graph 24, layout 20, plugin 15, view 65, renderer 47, yggdra 48), with no leak, and so do the Go tests of the analyzer. A copy of the committed tree made with `git archive` builds with the commands of [development.md](development.md#build) and passes all of them.

*Completion criterion.* `bin/yggdra open <dir> --script tour -- -goos linux -goarch amd64` runs the analyzer, validates its output, opens the viewer, and exits 0 on golang.org/x/tools v0.52.0, modernc.org/sqlite v1.61.1, and golang.org/x/mod v0.42.0, on Wayland and on X11. The screenshots show the package import graph in 2D and in 3D, the selected package in magenta with its importers in cyan and what it imports in orange, and the details panel listing the sites of its imports. `scan` followed by `view` of the saved file gives the same pictures: no pixel differs by more than 12 in a channel. The repository's own `plugins/go-analyzer` is one package with no imports edge between module packages, so `tour` and `pick` refuse it with status 2 and a line that says why. `smoke` runs on it (10 steps, 2D and 3D, `all` edge mode with the 32 imports to external packages), and the first eight steps of `panel` pass, including the details with the sites of its imports.

*Frame time.* The mean frame time of `open` on x/tools over 300 frames at 1280 x 800, without vsync, with the panels and the labels on (limit 16.7 ms):

| View | Wayland | X11 |
| --- | --- | --- |
| 2D | 2.39 ms | 2.40 ms |
| 3D, import layer | 2.07 ms | 1.93 ms |

The spike's median with every node of x/tools drawn was about 12 ms (Phase 1). The viewer draws the 229 groups and the 304 packages as boxes and the 2,213 `imports` edges as lines, and no declarations.

*Platforms.* Wayland is the KDE session as it is, and X11 is XWayland (`XDG_SESSION_TYPE=x11`). raylib's log names `GLFW - Wayland` and `GLFW - X11`. The only `WARNING` lines are the GLFW error 65548 lines of Wayland. Of the 61 screenshots that a Wayland run and its X11 twin wrote, none differs (0.000 % of the pixels differ by more than 12 in a channel).

*Screenshots.* All 21 Wayland screenshots of the `tour` runs on the three repositories were read: the overviews in 2D and 3D, the selected package with its importers and imports, the search that finds it, the details with an entry open to its sites, and the Snapshot tab. So were the `all` edge mode of the analyzer's own module, its details with the sites of its imports, and the `incomplete` status bar of `fixtures/snapshots/valid/all-features.jsonl`. The screenshots of the X11 runs are pixel-identical to those of Wayland, and the `view` run on the saved x/tools scan is pixel-identical to the `open` run.

*Hands-on check by the project owner.* Not performed. The check would cover what no script can: orbit, pan, and zoom with a real mouse, the keys, the panels' scrolling, resizing and closing the window, on Wayland and on X11 ([development.md](development.md#run) has the commands). The project owner was asked for it after the work, and on 2026-12-01 chose to merge without it. The interactive path (real input through `input_from_raylib`, vsync with the 60 FPS target, and closing the window with its button) is therefore verified only by the synthetic input of the scripted runs and by short starts under `timeout`, in which the window opened on the platform that raylib's log names and `timeout` ended it. It stays to be checked by hand. No hands-on result exists, so none is recorded as met and none as a defect.

**Decisions.** The reasons are the project's, as they were when the work was planned.

- **The main package is `core/yggdra`, and the programs go to `bin/`.** `bin/` is ignored by git, and it holds `yggdra` and `go-analyzer`, so the lookup next to the executable (§4) works in development. Packaging is not in scope.
- **`core/view` is a headless package.** The selection, its roles, the drawn edges, and the rows of the panels are decided without a window, so that they are written test first and run without a display (§11).
- **The reader has a JSON parser of its own.** `core:encoding/json` accepts trailing commas, leading zeros, and raw control characters, turns a lone surrogate escape into U+FFFD, wraps an integer beyond 64 bits, and reports a repeated key only as an opaque error. Each would accept an invalid stream or report the wrong rule. Where the contract leaves a rule open, the reader's choices are in [core.md](core.md#choices).
- **The command line uses UNIX-style flags**, as §4's example (`--output`) does.
- **Only groups and packages are drawn.** Declarations are reached through the panels, and a selected declaration highlights its package. A layout box for a declaration comes with expanding and collapsing in Phase 3.
- **The analysis runs on the main thread before the window opens.** The viewer has nothing to show before the analysis ends, so no UI thread exists to block, and a failed analysis opens no window. `core/plugin` blocks the caller and has no cancel hook: the core stops an analyzer only when its timeout passes or its output passes the stream size limit.
- **All external packages stay in one group**, and the default edge mode hides their edges (question 9, below).

*Limits.* The names of boxes that another box hides are drawn over it. The status bar names the box under the pointer one frame late. The built-in font has no glyphs for non-Latin names. A diagnostic row is cut at the panel's edge, with its whole text in a tooltip, and the panels are 280 and 320 pixels wide. The scripts `pick` and `tour` need an imports edge between two module packages, and `panel` fails on a package with a long list of imports ([core.md](core.md#scripted-runs)).

### Phase 3 — Declarations and Calls

- Extend the Go analyzer to `calls` edges with certainty. Done: `established` edges to declarations, `unresolved` edges for the calls whose target cannot be named, the targets outside the module as external nodes, and the fixture `fixtures/go/calls` ([go-analyzer.md](go-analyzer.md)).
- Expand and collapse in the viewer, with aggregated edges derived in the core.

**Completion criterion:** The MVP Definition of Done (§13).

**Results.** The measurements of the analyzer and the core on real modules ran on 2026-12-02, on the machine of Phases 1 and 2 (16 processors), with Go 1.27.3 and Odin `dev-2026-11`. The results of the viewer's expanding and collapsing, and of the Definition of Done, follow when that work is done.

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
- **What the calls cost.** The records grow from 7,607 to 24,582 (x/tools) and from 5,094 to 32,085 (sqlite), and the streams from 1,770,564 to 6,244,353 bytes and from 1,076,400 to 9,718,452 bytes. The analyzer of the commit before Phase 3 (`b9af7ee`), built and run in the same session, gives streams of the byte count and record count of Phase 0's two streams again, so the rows without calls compare like with like. The calls add about 0.3 s to x/tools and 1.2 s to sqlite, and roughly double the peak memory. The type information that the calls need (`NeedTypesInfo`, kept for every package that the loader type-checks) is the change that [go-analyzer.md](go-analyzer.md#loading) names as raising the memory of a large load. The contract limits neither, and the default timeout is 600 s, so nothing changes. The memory of a larger project is for Phase 4 to measure.
- **Limits.** The limits of [contract.md](contract.md#limits) stay as they are. The longest line is 79,159 bytes of 16 MiB (0.47 %, 212 times below), the most records are 32,085 of 4,000,000 (0.80 %, 125 times below), the largest stream is 9,718,452 bytes of 1 GiB (0.91 %, 110 times below), and the nesting depth is 3 of 8. The most sites on one edge, 1,213, is far from the 16 MiB line (about 65 bytes a site, so about 258,000 sites would reach it), so the contract needs no cap on sites.
- **Reader.** `test_read_real_snapshots` of `core/snapshot` reads and validates the streams in 188 to 285 ms (x/tools) and 292 to 389 ms (sqlite) in the unoptimized test build, over four early runs: three of the test alone and one of the whole package, whose other tests share the processors. Phase 2 measured 73 and 42 ms on the streams without calls. Two later runs of the whole package took 505 and 638 ms (x/tools) and 757 and 803 ms (sqlite), both on a busy machine (other programs were running, and the load average read right after the second run was 11.8 on 16 processors). The bound of the test, 1 s, held every time, with a margin of 2.6 at the worst quiet reading and 1.2 at the worst busy one, so this test is the one that a loaded machine would fail first. The tests of `core/graph` and `core/layout` pin the new counts and pass within their bounds: the graph builds in 2.3 to 6.0 ms, and each layout takes 0.13 to 1.04 ms, against the 100 ms bound (two runs of each, the second on the busy machine).
- **Determinism and isolation.** For each module, the 8 timed runs gave identical bytes, and so did a run on a writable copy of the module in another directory, a run inside `unshare -rn` (a network namespace with no device but a loopback one), and `bin/yggdra scan <dir> --output <file> -- -goos linux -goarch amd64`. The headers say `cgo_enabled: false` and `downloads: false`, and the analyzer printed nothing on stderr. x/mod passes the same checks.
- **`golang.org/x/mod` v0.42.0** analyzes the same way: 721 nodes (11 packages in the module and 33 external, 471 declarations in the module and 206 external), 1,070 edges (109 `imports` and 961 `calls`, of which 870 are concrete, 68 interface method, and 23 unresolved, with 1,410 sites), no diagnostic, 1,793 records, 365,018 bytes, a longest line of 1,240 bytes, at most 24 sites on one edge (an unresolved one), 0.67 to 0.72 s, and 338 to 376 MiB.
- **The external group.** Declarations of external packages are nodes now, so the weight rule of Phase 2's layout (a package weighs 1 plus its nodes) would make the external group weigh 1,350 of 6,622 in x/tools, 436 of 5,054 in sqlite, and 239 of 721 in x/mod. That is 0.2039, 0.0863, and 0.3315 of the root square, and the boxes that `core/layout`, which still has that rule, gives the group are 0.2033, 0.0857, and 0.3308 of it (the gap between boxes explains the difference). With a weight of 1 per external package the group weighs 92 of 5,364 (0.0172) in x/tools, 36 of 4,654 (0.0077) in sqlite, and 33 of 515 (0.0641) in x/mod. Phase 2's overview, which had no external declaration nodes, gave 89 of 5,361 (0.0166) and 35 of 4,653 (0.0075).
- **Packages that only calls reach.** Three external packages of x/tools (`github.com/yuin/goldmark/parser`, `github.com/yuin/goldmark/renderer`, and `hash`) and one of sqlite (`hash`) are not imported by any package of the module. Each is reached by the calls of one interface method (`hash.Hash.Sum`, `parser.Parser.Parse`, and `renderer.Renderer.Render`), so each is an external package node with an interface node and a method node. That is why the packages grew from 304 to 307 and from 48 to 49. The groups did not change (229 and 15).

### Phase 4 — Validation on Real Projects

- Measure layout, rendering (nodes, edge lines, labels), picking, and search on graphs of thousands of nodes or more. Optimize only what the measurements show.
- Check extracted relationships against the source of real projects.
- Promote the contract to `schema_version` 1 once compatibility is needed.

### Phase 5 — Future Extensions

- Structural differences between two commits.
- Headless analysis in CI.
- Machine-checkable architecture rules, such as layer boundaries and cycle detection.
- `implements` edges and `inferred` candidate callees.
- Analyzers for other languages; OpenAPI, IaC, and runtime traces.

## 10. Proposed Repository Layout

`core/`, `docs/`, the Nix flake, `plugins/go-analyzer/`, `fixtures/`, `spikes/`, `third_party/`, `tools/`, and `LICENSE` exist so far. Phase 2 built `core/` fresh and used the spike under `spikes/` only as a reference (§9). `bin/` holds the built programs and is not in git.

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
├── plugins/
│   └── go-analyzer/          # Go analyzer
├── fixtures/                 # Sample Go module, golden and invalid snapshots
├── spikes/
│   └── phase1-viewer/        # Phase 1 spike (throwaway): raylib + Dear ImGui viewer
│       └── model/            # Its headless snapshot reader and layout, with tests
├── third_party/              # Vendored Dear ImGui and odin-imgui, with their licenses
├── tools/
│   └── corecheck/            # Checks core/ against the rules of docs/core.md
├── docs/
├── flake.nix                 # Pinned development environment
├── LICENSE                   # MIT
└── README.md
```

Tests live next to the code they test.

## 11. Toolchain and Testing

- **Pin everything.** The Nix flake pins the toolchain: Go's minor version in `flake.nix`, and Odin, raylib, and the other tools through the nixpkgs revision in `flake.lock` ([development.md](development.md)). Odin releases are monthly and may break source compatibility, so a lock update is a deliberate change. `go.mod` states the same Go version. Odin has no package manager, so third-party Odin libraries are vendored copies at a recorded commit. They live in `third_party/`, and [third_party/README.md](../third_party/README.md) records each source, commit, archive checksum, license, and local change.
- **The fixtures are the conformance suite.** The Go analyzer must reproduce the golden snapshots byte for byte. The Odin validator must accept every valid sample and reject every invalid one. Both sides are tested against the same files, which is what keeps producer and consumer from drifting.
- **Invalid samples state why they are invalid.** Each one breaks exactly one rule, and states the line and the name of that rule ([contract.md](contract.md#validation)). A sample that is rejected on another line or for another rule fails the test.
- **Golden snapshots do not depend on the machine.** The golden tests fix the target platform with flags, and the fixture modules need nothing outside the repository and the Go distribution. A change of the pinned Go version changes `go_version` in every golden snapshot, so they are regenerated in the same change ([go-analyzer.md](go-analyzer.md#tests)).
- **No JSON Schema file for now.** Nothing in the toolchain would validate against it, so it would drift from the code. The contract is prose plus fixtures until a tool consumes a schema.
- **GUI verification is isolated.** The headless packages are tested offline and without a display. The drawing, the panels, and the window are checked by scripted runs that open a window, and the interactive path is left to the project owner's hands-on check, which design Phase 2 did not get (§9, [core.md](core.md#scripted-runs)).

## 12. Open Questions and Risks

| # | Question | Resolved in |
| --- | --- | --- |
| 1 | Does raylib + Dear ImGui work reliably in Odin on NixOS, under Wayland and X11, with nixpkgs' raylib and GLFW? | Resolved in Phase 1: every fragility criterion is met, and raylib stays (§9) |
| 2 | Does 3D help or hurt compared with 2D, and what should the third axis mean? | Resolved in Phase 1: the third axis stays, and its one meaning is the import layer (§9) |
| 3 | Does the containment layout stay readable as node counts grow? | Phase 1 showed that the 2D layout is readable at package level on both real projects (§9). Phase 4 keeps larger projects and level of detail |
| 4 | Does `scan` need its own executable without raylib, for machines with no graphics libraries? | When CI use becomes real |
| 5 | Does the ID scheme hold on real code (vendoring, generics, embedding, several `init` functions)? | Resolved in Phase 3: on x/tools, sqlite, and x/mod, analyzed with calls, no ID occurs twice, every `calls` target is a node, and no ID carries type arguments (x/tools calls 30 generic functions of `slices`, `maps`, and `cmp` and methods of the generic type `sync/atomic.Pointer`, each named by its uninstantiated declaration). sqlite's 53 `init` functions get 40 `#N` suffixes, and the 35 of x/tools and the one of x/mod get none, because each file declares one. None of the three modules vendors a dependency, so vendoring and embedding are covered case by case by the fixtures `vendored` and `calls`, and the three streams show nothing that contradicts their rules (§9, Phase 3 Results) |
| 6 | How should test files, several build configurations, and multi-module workspaces enter the model? | After the MVP |
| 7 | When are `implements` edges and `inferred` candidates worth their noise? | Phase 5 |
| 8 | Is process isolation enough for the analyzer, or is OS-level confinement needed? | After the MVP |
| 9 | Should the contract say whether an external package belongs to the standard library, or to which module? External nodes carry only an ID and a name, so the core can neither hide the standard library nor group dependencies by module. | Phase 3, together with question 10. The project owner decided on 2026-12-01 to defer it. Design Phase 2 works with one external group, and its default edge mode hides the external edges. Grouping the external packages by module pays off once groups can collapse, which Phase 3 brings with question 10 (§8). The contract does not change for it |
| 10 | How are aggregated edges shown: calls that stay inside one collapsed group, `imports` beside aggregated `calls`, and the unresolved calls of a collapsed node? | Phase 3 |
| 11 | How does the CLI pass analyzer flags, such as the target platform and build tags, through a core that does not know them? One option is to pass on everything after `--`. | Resolved in Phase 2: everything after the first `--` goes to the analyzer unchanged, so the core knows none of its flags, and `--` is the usual separator for such arguments. `<dir>` comes last and absolute, so that it can never be read as a flag (§4, [core.md](core.md#the-command-line)) |
| 12 | What is the analyzer's default timeout, and how are the `go` processes that it started stopped when the core kills it? | Resolved in Phase 2: the default timeout is 600 s, the default of `go test`, far above the second or two that real mid-sized modules take (§9, Phase 0). The core sends SIGTERM, then SIGKILL after 10 s, which is longer than the 5 s that `go/packages` waits between interrupting `go list` and killing it. The Go analyzer cancels its `go` commands on SIGTERM and SIGINT. `core:os` has no process-group call, so this cooperation is the stop mechanism. SIGKILL cannot be handled, so processes that an analyzer started can outlive it then (§5, [contract.md](contract.md#process)) |
| 13 | Does `open` keep a snapshot, and what is the exit status of `scan` when the snapshot has error diagnostics? | Resolved in Phase 2: `open` keeps no snapshot unless `--output` is given, because the MVP has no caches (§2) and writing into the analyzed repository would be intrusive. `scan` exits 0 also with error diagnostics, because such a snapshot is valid ([contract.md](contract.md#diagnostic)) and the viewer shows it as incomplete. The summary line makes the errors visible. A stricter mode may come with CI use (Phase 5) |
| 14 | What should happen when the `go` command is newer than the Go release the analyzer was built with? In the dev shell both come from the same pin. | Before the analyzer runs outside the dev shell |
| 15 | How are the Dear ImGui bindings kept in the repository? Upstream's build script needs clang and Python, and generated build artifacts are not committed. | Resolved in Phase 1: vendored copies of Dear ImGui and of the generated bindings of `odin-imgui` in `third_party/`, compiled with the dev shell's `g++`, so neither clang nor Python is needed ([third_party/README.md](../third_party/README.md)) |
| 16 | Which license does the project use? | Resolved in Phase 1: MIT, in [LICENSE](../LICENSE) |
| 17 | Should a directory whose Go files are all excluded by the configuration leave a warning? The `go` command does not report it ([go-analyzer.md](go-analyzer.md#packages)). | Phase 4 |

**Reconsideration trigger:** Phase 1 did not trigger it: raylib stays (§9). If a later phase shows that UI work, rendering, or NixOS compatibility is significantly harder than expected, replace the rendering layer first (§8). The analyzer and the contract are unaffected.

## 13. MVP Definition of Done

- [ ] The native Odin viewer launches locally on Linux.
- [ ] The Go analyzer runs as a separate process, with no network access and no cgo.
- [ ] Packages, imports, declarations, and calls are extracted from a real Go module.
- [ ] Analyzing the same input twice yields byte-identical snapshots.
- [ ] The core rejects invalid snapshots and names the offending line.
- [ ] A saved snapshot can be loaded and explored, with camera controls and node selection.
- [ ] Incoming and outgoing dependencies and their source sites can be inspected for a selected node.
- [ ] Interface calls and unresolved calls are visibly distinct from calls to concrete declarations.
- [ ] A snapshot with error diagnostics is shown as incomplete.
- [ ] `scan` and `view` can be used independently.
- [ ] Viewing a snapshot needs no internet connection or browser.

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

**Next concrete step:** Phase 3 — extend the Go analyzer to `calls` edges with certainty, and add expanding and collapsing to the viewer, with the aggregated edges derived in the core. Questions 9 and 10 are decided with it (§9).
