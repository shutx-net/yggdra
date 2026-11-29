# Go Analyzer

This document defines how the Go analyzer loads a module and what it writes into the record stream of the [graph contract](contract.md). The rules apply to the Go analyzer only. The core does not depend on them.

Nothing here is implemented yet. Any change to this document changes the analyzer, its fixtures, and its tests in the same change.

## Command Line

```text
<analyzer> [flags] <dir>
```

| Flag | Meaning | Default |
| --- | --- | --- |
| `-goos <os>` | Target operating system | The host's |
| `-goarch <arch>` | Target architecture | The host's |
| `-tags <list>` | Extra build tags, separated by commas | None |

- One run analyzes one module under one build configuration. The header records the configuration ([Root and Context](#root-and-context)).
- v0 has no flag that allows downloads or cgo.

### Exit Status

The contract says when an analyzer may fail ([contract.md](contract.md#process)). The Go analyzer exits with a non-zero status when:

- the arguments are invalid, or `<dir>` is not a directory;
- no `go.mod` is found in `<dir>` or above it, or the `go.mod` cannot be parsed, so the module path is unknown;
- no `go` command is on `PATH`, or it cannot be started;
- an internal error occurs, or writing the stream fails.

Everything else is a diagnostic in a complete stream, even when no package loads. An example is a `go.mod` that requires a newer Go than the `go` command provides.

## The `go` Command

The analyzer uses the first `go` command on `PATH`. It does not pass its own environment on to that command. It builds the environment from two parts.

**Locations** come from the user's settings: `PATH`, `HOME`, and the module cache and build cache directories (`GOMODCACHE` and `GOCACHE`) that the user's `go env` reports. The analyzer asks `go env` with `GOTOOLCHAIN=local`, so that the question itself downloads nothing.

**Settings** are fixed by the analyzer:

| Setting | Value | Effect |
| --- | --- | --- |
| `GOENV` | `off` | The file written by `go env -w` is not read. That file applies whenever a variable is unset or empty, so clearing variables would not be enough |
| `GOFLAGS` | Not set | The analyzer passes its own flags on the command line: `-buildvcs=false`, and `-tags` when tags were given |
| `GOOS`, `GOARCH` | The values of `-goos` and `-goarch`, or the host's | One build configuration per run |
| `GOWORK` | `off` | A `go.work` file changes how imports resolve and is often not committed. The header could not show its effect |
| `GOPROXY` | `off` | A dependency missing from the module cache becomes a diagnostic, not a download |
| `GOTOOLCHAIN` | `local` | A `go.mod` that asks for another toolchain becomes a diagnostic, not a toolchain download |
| `CGO_ENABLED` | `0` | cgo and the C compiler never run. Files that import `"C"` are left out of the graph |
| `GOPACKAGESDRIVER` | `off` | `go/packages` starts no external driver. Otherwise it runs a `gopackagesdriver` found on `PATH` |

- No other variable reaches the `go` command. `GOPRIVATE` and `GONOPROXY` are the reason this is a rule and not a convenience: when either matches a module, `GOPROXY=off` no longer stops the `go` command from fetching that module directly from its version control host.
- `-buildvcs=false` keeps the `go` command from running version control tools inside the analyzed repository. It runs `git status` there when it lists packages with export data, which the analyzer never requests ([Loading](#loading)).
- This behavior was checked in November 2026 with Go 1.27.3. The driver lookup was read in the source of `golang.org/x/tools` v0.52.0.

## Loading

- Load the module that contains `<dir>`, with the pattern `./...` from the module's root directory. Nested modules are other modules and are not loaded.
- Exclude test files.
- Type-check from source rather than from compiled export data, so that loading does not build dependencies. The exact `go/packages` mode is confirmed during implementation.
- Load and type errors become `diagnostic` records with root-relative positions ([Diagnostics](#diagnostics)). The analyzer still emits everything it could establish.

## Root and Context

- `analyzer.name` is `go`.
- `analyzer.version` is `0.0.0` while `schema_version` is `0`. It is never derived from the build time or from the state of a repository.
- The root is the root directory of the module that contains `<dir>`.
- `context` contains exactly these keys:

  | Key | Type | Meaning |
  | --- | --- | --- |
  | `build_tags` | array of strings | Extra build tags, sorted. Empty if none |
  | `cgo_enabled` | boolean | Whether cgo was enabled. Always `false` in v0 |
  | `downloads` | boolean | Whether the `go` command was allowed to download modules or toolchains. Always `false` in v0 |
  | `go_version` | string | The version of the `go` command that loaded the packages, for example `go1.27.1` |
  | `goarch` | string | Target architecture |
  | `goos` | string | Target operating system |
  | `module` | string | The module path |

- Every setting that can change the graph is one of these keys or is fixed by the analyzer ([The `go` Command](#the-go-command)).
- `downloads` is recorded instead of the effective `GOPROXY` and `GOTOOLCHAIN` values, because those can name private hosts or contain credentials.
- Go's `encoding/json` writes a nil slice as `null`, which the contract rejects. An empty `build_tags` must be written as `[]`.

## Packages

- **Analyzed or external:** A package belongs to the analyzed code when it is in the analyzed module and the `go` command reports its directory. Every other package is external: packages of other modules, including vendored ones, and packages that cannot be found, whatever their import path.
- **Which packages are nodes:** A package of the module is a node when it has at least one Go file under the configuration, or when a package that has one imports it. External packages are nodes only as far as [Boundary of the Graph](#boundary-of-the-graph) allows.
- **Directories without a trace:** The `go` command does not report a directory whose Go files are all excluded by the configuration, unless a loaded package imports it. Such a directory has no node and no diagnostic.
- **`name`:** A package's `name` is the name in its package clause. When a package cannot be loaded, its `name` is the last element of its import path, and a diagnostic explains the failure.
- **`dir`:** The `dir` of a package in the module is its import path relative to the module path, or `.` for the package at the module root.

## Boundary of the Graph

External code (the standard library and dependencies) is represented only as far as the analyzed module refers to it: external packages as import targets, and external functions, methods, and their containing types as call targets. **No edge starts at an external node**, and external declarations that nothing refers to are not emitted.

## Node IDs

IDs are stable across commits as long as a declaration keeps its package, receiver, and name.

| Node | ID |
| --- | --- |
| Package | `go:<import path>` |
| Type, interface, function | `go:<import path>#<Name>` |
| Method | `go:<import path>#<Type>.<Method>` |

- IDs never contain line numbers, file paths of ordinary declarations, or build configuration.
- A declared type is an `interface` node when its underlying type is an interface, and a `type` node otherwise.
- Alias declarations (`type A = B`) are not nodes. A use of an alias refers to the type it names.
- Generic declarations use the uninstantiated declaration.
- Methods use the type that declares them, including methods reached through embedding.
- `init` functions are the exception to the file-path rule, because a package may have several: `go:<import path>#init@<file name>`, where the file name has no directory. The second and later `init` functions of one file append `#2`, `#3`, and so on, in source order, so the first keeps its ID when another is added after it.
- Declarations named `_`, types declared inside functions, and function literals are not nodes. Calls made inside a function literal belong to the enclosing declaration.

## How Go Constructs Are Recorded

| Source construct | Recorded as |
| --- | --- |
| Package import | `imports`, `established` |
| Call to a declared function or a concrete method | `calls`, `established`, target is the declaration |
| Call to a method of an interface that is a node | `calls`, `established`, target is the interface's method node; the implementation that runs is not identified |
| Call to a method of an interface that is not a node: an interface type written in place (a parameter of type `interface{ Close() error }`, a constraint written in a type parameter list) or an interface declared inside a function | `calls`, `unresolved`, no target |
| Call through a function value (variable, field, parameter, returned function) | `calls`, `unresolved`, no target |
| Any of the calls above in a package-level initializer | The same edge, with the package as source |
| Call to the `Error` method of the predeclared `error` type | Not recorded. `error` belongs to no package and has no node, like the built-ins |
| Call whose callee does not type-check | Not an edge. The `error` diagnostic for the type error covers it |
| Direct call of a function literal | Not an edge; the literal's body belongs to the enclosing declaration |
| Conversions such as `T(x)` and built-ins such as `len` | Not calls; not recorded |
| Reflection, dynamic registration, `go:linkname`, assembly | Not detected; not represented |

An `unresolved` edge always means that a call exists whose target cannot be named. It never stands for a failed analysis; that is an `error` diagnostic.

## Positions

- A declaration's `loc` is the position of its name.
- An `imports` site is the position of the import path's string literal.
- A `calls` site is the position of the call's opening parenthesis. Every call has exactly one, and no two calls share it.
- Positions are those in the file on disk. `//line` directives are ignored, because they can name absolute paths and files that are not Go source.

## Diagnostics

- **Errors:** Each error that the `go` command or the type checker reports is one `error` diagnostic.
- **Warnings:** For each package node of the module, each Go file that the `go` command ignored under the configuration is one `warning`. Its `loc` has the file and no line. This covers files excluded by build constraints and files that import `"C"`.
- Test files produce no warning. Leaving them out is a fixed rule of the analyzer, not an effect of the configuration.

### Paths in Messages

Before writing a diagnostic's `message`, the analyzer rewrites every absolute path in it:

| Path | Rewritten as |
| --- | --- |
| Inside the root | Relative to the root |
| Inside `GOROOT` | `$GOROOT/` followed by the rest of the path |
| Inside the module cache | `$GOMODCACHE/` followed by the rest of the path |
| Anywhere else | `$OUTSIDE` |

When a problem's position is outside the root, `loc` is omitted and the analyzer writes the rewritten position into `message`.

## Tests

- The analyzer reproduces the golden snapshots in the fixtures byte for byte.
- Golden tests pass `-goos` and `-goarch`, so the result does not depend on the machine that runs them.
- `go_version` is the full version of the `go` command. A change of the pinned Go version therefore changes every golden snapshot, and they are regenerated in the same change.
- The fixture modules need nothing outside the repository and the Go distribution. Their external code comes from the standard library, from a `replace` directive that points at a local directory, or from a `vendor` directory.
- The analyzer's tests check that no `message` contains an absolute path, because the core cannot ([contract.md](contract.md#diagnostic)).
