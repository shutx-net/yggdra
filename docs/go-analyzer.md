# Go Analyzer

This document defines how the Go analyzer loads a module and what it writes into the record stream of the [graph contract](contract.md). The rules apply to the Go analyzer only. The core does not depend on them.

Any change to this document changes the analyzer, its fixtures, and its tests in the same change.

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
- `<dir>` is resolved through symbolic links before the module is looked for, so the root and every position that the `go` command reports use the same real path.
- Each element of the `-tags` list is non-empty and consists of letters, digits, `_`, and `.`. `-goos` and `-goarch` take lowercase letters and digits. A pair of `-goos` and `-goarch` that the `go` command does not support, such as `windows` and `riscv64`, is an invalid argument.

### Exit Status

The contract says when an analyzer may fail ([contract.md](contract.md#process)). The Go analyzer exits with status `2` when the arguments are invalid:

- the flags cannot be parsed, `-h` is given, or the number of arguments other than flags is not one;
- `<dir>` does not exist or is not a directory;
- a `-tags`, `-goos`, or `-goarch` value breaks the rules above, or the `go` command does not support the pair of `-goos` and `-goarch`.

It exits with status `1` when:

- no `go.mod` is found in `<dir>` or above it, or the `go.mod` cannot be parsed, so the module path is unknown;
- the module path is not a valid import path, such as an absolute path. The `go` command rejects it too, and the header must not carry it;
- no `go` command is on `PATH`, or it cannot be started, or one of the `go` commands that run before loading ([The `go` Command](#the-go-command)) fails, other than by rejecting the platform;
- an internal error occurs, or writing the stream fails;
- it receives SIGINT or SIGTERM ([contract.md](contract.md#process)). It cancels every `go` command that it started: `go/packages` interrupts `go list` and kills it if it is still running 5 seconds later, and the short `go env` and `go list` commands of [The `go` Command](#the-go-command) are killed. It writes nothing to stdout, and the one line on stderr is `go-analyzer: interrupted`. It exits once loading has returned, because parsing and type-checking start no `go` command and are not interrupted; a graph that came out complete is discarded all the same.

With either status, one line on stderr gives the reason, and stdout stays empty unless writing the stream itself failed. The analyzer builds and checks the whole stream before it writes the first byte.

Everything else is a diagnostic in a complete stream, even when no package loads. An example is a `go.mod` that requires a newer Go than the `go` command provides.

## The `go` Command

The analyzer uses the first `go` command on `PATH`. It does not pass its own environment on to that command. It builds the environment from two parts.

**Locations** come from the user's settings: `PATH`, and the module cache and build cache directories (`GOMODCACHE` and `GOCACHE`) that the user's `go env` reports. The analyzer asks `go env` with `GOTOOLCHAIN=local`, so that the question itself downloads nothing.

`HOME` is not passed on. Without it, the `go` command finds no configuration directory, so it neither reads the user's telemetry mode nor starts a telemetry upload. The question about locations is the one exception to the rule that the analyzer's environment stays out: it runs in that environment to see what the user set with `go env -w`. When the user has turned telemetry on, that one `go env` call can still start the `go` command's daily upload.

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

- No other variable reaches the `go` command, apart from the question about locations and what `go/packages` adds itself: `PWD` for every command it starts, and `GO111MODULE=off` for its query of the release tags. `GOPRIVATE` and `GONOPROXY` are the reason this is a rule and not a convenience: when either matches a module, `GOPROXY=off` no longer stops the `go` command from fetching that module directly from its version control host.
- Before loading, the analyzer runs two more `go` commands in this environment. `go env -json GOROOT GOVERSION` gives the `go_version` of the header and the location of the standard library. The second checks that the `go` command supports the `GOOS` and `GOARCH` pair: `go env` accepts any `GOOS`, so the analyzer lists the package `unsafe` with `go list`, run in `GOROOT/src`. Exit status `2` of that command means an unsupported pair; any other failure, such as a build cache that cannot be created, is a failure of the analysis. Running the check inside the analyzed module would turn a `go.mod` that needs a newer Go into a failure, where the contract wants a diagnostic.
- Every `go` command runs with the analyzer's context, which SIGINT and SIGTERM cancel ([Exit Status](#exit-status)).
- `-buildvcs=false` keeps the `go` command from running version control tools inside the analyzed repository. It runs `git status` there when it lists packages with export data, which the analyzer never requests ([Loading](#loading)).
- This behavior was checked in November 2026 with Go 1.27.3. The driver lookup was read in the source of `golang.org/x/tools` v0.52.0.

## Loading

- Load the module that contains `<dir>`, with the pattern `./...` from the module's root directory. Nested modules are other modules and are not loaded.
- Exclude test files.
- Type-check from source rather than from compiled export data, so that loading does not build dependencies. The `go/packages` mode is `NeedName | NeedFiles | NeedImports | NeedDeps | NeedTypes | NeedSyntax | NeedModule`. `NeedDeps` is what keeps `go/packages` from asking the `go` command for export data: without it, `NeedTypes` makes `go/packages` list packages with `-export=true`, which builds the dependencies. With it, every package, the standard library included, is parsed and type-checked from source.
- `go/packages` receives the isolated environment as its whole environment ([The `go` Command](#the-go-command)).
- Load and type errors become `diagnostic` records with root-relative positions ([Diagnostics](#diagnostics)). The analyzer still emits everything it could establish.
- Parse errors are reported at their positions in the file on disk. The parser applies `//line` directives to the positions of its errors, and the analyzer undoes that.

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

- **Analyzed or external:** A package belongs to the analyzed code when it is in the analyzed module and the `go` command reports its directory. Every other package is external: packages of other modules, including vendored ones, and packages that cannot be found, whatever their import path. An import of an absolute or relative path names no package and gives no node ([Positions](#positions)).
- **Which packages are nodes:** A package of the module is a node when it has at least one Go file under the configuration, or when a package that has one imports it. External packages are nodes only as far as [Boundary of the Graph](#boundary-of-the-graph) allows.
- **Directories without a trace:** The `go` command does not report a directory whose Go files are all excluded by the configuration, unless a loaded package imports it. It does report a directory that has only test files. Such a directory has no Go file under the configuration, so it has no node and no diagnostic, unless a package that has a Go file imports it.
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
- A method declared with a receiver is a node only when the receiver's base type, without pointers, parentheses, and type arguments, is a `type` node of the same package. A method declared through an alias belongs to the type that the alias names, when that is a type declared in the package. A method of an interface, of a type from another package, or of an undefined type is a type error and has no node.
- The methods of an `interface` node are those written in its own type literal. Embedded interfaces and type unions add none, so `type J I` has no method nodes.
- When the source declares one ID twice, which only a type error allows, the declaration that comes first in (file, line, col) order is the node, and the others are not. Methods follow the declarations that stay, so no node has a parent that is not a node.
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
- An `imports` site is the position of the import path's string literal. Every import that the `go` command resolves to a package, blank and dot imports included, is one site, so a package imported twice, or from two files, has one edge with several sites. An import that it does not resolve, such as an absolute or relative path, a self-import, or the import that closes a cycle, has no site; an `error` diagnostic reports it.
- A `calls` site is the position of the call's opening parenthesis. Every call has exactly one, and no two calls share it.
- Positions are those in the file on disk. `//line` directives are ignored, because they can name absolute paths and files that are not Go source.

## Diagnostics

- **Errors:** Each error that the `go` command, the parser, or the type checker reports is one `error` diagnostic. Errors are reported for every loaded package, external ones included. A type error that the type checker reports in parts, such as a redeclaration and its other declaration, gives one diagnostic for each part. Soft errors, such as an unused variable, are errors too. Messages are trimmed of surrounding white space.
- **Warnings:** For each package node of the module, each Go file that the `go` command ignored under the configuration is one `warning`, with the message `excluded by the build configuration`. Its `loc` has the file and no line. This covers files excluded by build constraints and files that import `"C"`.
- Test files produce no warning. Leaving them out is a fixed rule of the analyzer, not an effect of the configuration.
- When the `go` command fails before it lists any package, as it does for a `go.mod` that requires a newer Go, the graph is empty and the only diagnostic is an `error` without `loc` that carries the failure.

### Paths in Messages

Before writing a diagnostic's `message`, the analyzer rewrites every absolute path in it:

| Path | Rewritten as |
| --- | --- |
| Inside the root | Relative to the root |
| Inside `GOROOT` | `$GOROOT/` followed by the rest of the path |
| Inside the module cache | `$GOMODCACHE/` followed by the rest of the path |
| Anywhere else | `$OUTSIDE` |

When a problem's position is outside the root, `loc` is omitted and the analyzer writes the rewritten position into `message`.

A position that the type checker writes inside its own message, as in `method T.M already declared at collide.go:11:10`, follows the `//line` directives of the file. The analyzer rewrites it like any other path but does not undo the directives.

## Tests

- The fixture modules are in `fixtures/go`, and the golden snapshots in `fixtures/snapshots/golden`. The analyzer reproduces each snapshot byte for byte.
- A golden snapshot is never edited by hand. `go test -run TestGolden -update .` in `plugins/go-analyzer` rewrites the snapshots from the analyzer's output, and each change is reviewed against this document.
- Golden tests pass `-goos` and `-goarch`, so the result does not depend on the machine that runs them.
- `go_version` is the full version of the `go` command. A change of the pinned Go version therefore changes every golden snapshot, and they are regenerated in the same change.
- The fixture modules need nothing outside the repository and the Go distribution. Their external code comes from the standard library, from a `replace` directive that points at a local directory, or from a `vendor` directory.
- The analyzer's tests check that no `message` contains an absolute path, because the core cannot ([contract.md](contract.md#diagnostic)).
