# Go Analyzer

This document defines how the Go analyzer loads a module and what it writes into the record stream of the [graph contract](contract.md). The rules apply to the Go analyzer only. The core does not depend on them.

Any change to this document changes the analyzer, its fixtures, and its tests in the same change.

## Command Line

```text
<analyzer> [flags] <dir>
<analyzer> -version
```

| Flag | Meaning | Default |
| --- | --- | --- |
| `-goos <os>` | Target operating system | The host's |
| `-goarch <arch>` | Target architecture | The host's |
| `-tags <list>` | Extra build tags, separated by commas | None |
| `-version` | Print `go-analyzer <version> (built with <go version>)` and a line feed on stdout, and exit 0. The version is the release's ([Root and Context](#root-and-context)), and the Go version is the one that built the analyzer, for example `go-analyzer 0.1.0 (built with go1.27.3)` | Off |

- One run analyzes one module under one build configuration. The header records the configuration ([Root and Context](#root-and-context)).
- v0 has no flag that allows downloads or cgo.
- `<dir>` is resolved through symbolic links before the module is looked for, so the root and every position that the `go` command reports use the same real path.
- `-version` takes no other flag and no `<dir>`: it analyzes nothing, and runs no `go` command. With any other flag or an argument it is an invalid argument.
- Each element of the `-tags` list is non-empty and consists of letters, digits, `_`, and `.`. `-goos` and `-goarch` take lowercase letters and digits. A pair of `-goos` and `-goarch` that the `go` command does not support, such as `windows` and `riscv64`, is an invalid argument.

### Exit Status

The contract says when an analyzer may fail ([contract.md](contract.md#process)). The Go analyzer exits with status `2` when the arguments are invalid:

- the flags cannot be parsed, `-h` is given, or the number of arguments other than flags is not one;
- `-version` is given together with another flag or with an argument (`-version` alone exits with status `0`);
- `<dir>` does not exist or is not a directory;
- a `-tags`, `-goos`, or `-goarch` value breaks the rules above, or the `go` command does not support the pair of `-goos` and `-goarch`.

It exits with status `1` when:

- no `go.mod` is found in `<dir>` or above it, or the `go.mod` cannot be parsed, so the module path is unknown;
- the module path is not a valid import path, such as an absolute path. The `go` command rejects it too, and the header must not carry it;
- no `go` command is on `PATH`, or it cannot be started, or one of the `go` commands that run before loading ([The `go` Command](#the-go-command)) fails, other than by rejecting the platform;
- the `go` command is of a newer Go release than the Go that built the analyzer, or its `GOVERSION` names no release ([The Go Release](#the-go-release));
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

### The Go Release

The analyzer type-checks every package from source with the `go/types` of the Go that built it. The standard library comes from the `GOROOT` of the user's `go` command. When that command is of a newer Go release than the one that built the analyzer, the two can disagree, so the analyzer refuses to run. It compares the Go language versions (`go/version.Lang`, so `go1.27.3` and `go1.27rc1` are both `go1.27`), never the patch levels. The check runs right after `go env -json GOROOT GOVERSION` and before the platform check, so a refused run starts no `go list` and writes nothing on stdout:

| Case | Result |
| --- | --- |
| The language version of `GOVERSION` is the same as the analyzer's, or older | The run continues unchanged. The header records the full `GOVERSION` as `go_version`, as always |
| It is newer | Exit status `1`. The one line on stderr names both full versions, says that the `go` command is a newer Go release than the one that built the analyzer, says that the analyzer's type checker may not read code written for that release, and asks for a `go` command of the analyzer's release or older first on `PATH` |
| The first space-separated field of `GOVERSION` is not a Go version, as in `devel go1.28-abcdef ...` | Exit status `1`, with a line that says the Go release of the `go` command cannot be told from its version |
| The first field of the analyzer's own `runtime.Version()` is not a Go version (a development build of the analyzer) | No check |

Only the first space-separated field counts, because `GOVERSION` can carry an experiment after the version, as in `go1.27.3 X:nodwarf5`. `go-analyzer -version` prints the Go release that built the analyzer, which is the newest language version it accepts.

The reason, as far as the sources show. `go/packages` (`golang.org/x/tools` v0.52.0, `packages.go`) gives the type checker the Go version of the module. With a module whose `go.mod` names the newer release, `go/types` reports `package requires newer Go version ... (application built with ...)` for each of its packages (`go/types/check.go`, the `TooNew` check, in Go 1.27.3). The standard library packages carry no module, so they get no version from `go/packages`. A language feature of the newer release that they use is unknown to the older checker, and becomes errors in them and in what depends on them. A file with a newer `//go:build go1.N` line fails the same way. The analysis would then report errors that are about the tool, not about the user's code. The analyzer refuses instead of guessing which run would be affected.

The cost: once a newer Go release is out, a user of that release needs a `go` command of the analyzer's release (or older) first on `PATH`, or a yggdra release built with the newer Go.

- `GOTOOLCHAIN=local` keeps the `go` command from switching to another toolchain, so the version that is checked is the one that loads. The analyzer never downloads a toolchain and never asks for the matching one.
- For the same reason, a `go` command of an older release refuses a module whose `go.mod` names a newer one, with `go.mod requires go >= ...`. That is the `go` command's own rule, not the analyzer's, and the analyzer reports it as an `error` diagnostic, as for the fixture `toonew`.
- The refusal of a newer release is tested offline with fake `go` commands and unit tests of the version comparison. An older release is tested with a real one, Go 1.26 from the dev shell ([Tests](#tests)): the golden snapshots, the standard library, and the rules of `./...`. `cmd` of Go 1.26.11 was analyzed once by hand: the stream was complete, and its only diagnostics were warnings for excluded files. A release older than 1.26 is not tested (docs/initial-plan.md, section 12, question 20).
- Recorded on 2026-12-06.

## Loading

- Load the module that contains `<dir>`, with the pattern `./...` from the module's root directory. Nested modules are other modules and are not loaded.
- Exclude test files.
- Type-check from source rather than from compiled export data, so that loading does not build dependencies. The `go/packages` mode is `NeedName | NeedFiles | NeedImports | NeedDeps | NeedTypes | NeedTypesInfo | NeedSyntax | NeedModule`. `NeedDeps` is what keeps `go/packages` from asking the `go` command for export data: without it, `NeedTypes` makes `go/packages` list packages with `-export=true`, which builds the dependencies. With it, every package, the standard library included, is parsed and type-checked from source.
- `NeedTypesInfo` keeps the type checker's record of each syntax tree: the types of expressions, the object that each identifier uses, the selections of methods and fields, and the instantiations. The analyzer resolves the callee of every call from it ([How Go Constructs Are Recorded](#how-go-constructs-are-recorded)). It is kept for every package that `NeedDeps` type-checks, the standard library included, so it raises the memory of a large load.
- The packages of one load share one file set. The analyzer relies on it: it finds the node of a declaration by the position of its name, which is unique only within one file set.
- `go/packages` receives the isolated environment as its whole environment ([The `go` Command](#the-go-command)).
- Load and type errors become `diagnostic` records with root-relative positions ([Diagnostics](#diagnostics)). The analyzer still emits everything it could establish.
- Parse errors are reported at their positions in the file on disk. The parser applies `//line` directives to the positions of its errors, and the analyzer undoes that.

## Root and Context

- `analyzer.name` is `go`.
- `analyzer.version` is the release's version: the content of the file `VERSION` at the root of the repository, `0.1.0` now. `main.go` keeps it as the constant `analyzerVersion`, because `go:embed` cannot reach a file outside the analyzer's module, and a test compares the constant with the file ([Tests](#tests)). It is never derived from the build time or from the state of a repository, and a plain `go build` gives it.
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
  | `module` | string | The module path. It is `std` for the standard library (`GOROOT/src`) and `cmd` for the Go tools (`GOROOT/src/cmd`) |

- Every setting that can change the graph is one of these keys or is fixed by the analyzer ([The `go` Command](#the-go-command)).
- `downloads` is recorded instead of the effective `GOPROXY` and `GOTOOLCHAIN` values, because those can name private hosts or contain credentials.
- Go's `encoding/json` writes a nil slice as `null`, which the contract rejects. An empty `build_tags` must be written as `[]`.

## Packages

- **Analyzed or external:** A package belongs to the analyzed code when it is in the analyzed module and the `go` command reports its directory. Every other package is external: packages of other modules, including vendored ones, and packages that cannot be found, whatever their import path. An import of an absolute or relative path names no package and gives no node ([Positions](#positions)).
- **The Go distribution:** The standard library and the Go tools are two modules, `std` (`$(go env GOROOT)/src`) and `cmd` (`$(go env GOROOT)/src/cmd`), each with a `go.mod`, and the analyzer takes either as a target. The `go` command reports their packages without a module, so the rule above, which asks for the main module, found none of them, and the analyzer wrote an empty graph with no diagnostic. When the module path is `std` or `cmd`, a package that `go/packages` reports without a module is analyzed when its directory is inside the root and outside `<root>/vendor`, and when its import path starts with `cmd/` for `cmd`, or does not start with `vendor/` for `std`. The vendored copies of other modules stay external: `vendor/golang.org/x/...` in `std`, and in `cmd` the packages that the `go` command gives an import path below `cmd/vendor/`, which only their directory keeps out. The standard library is external for `cmd`, as for any module. A package that `go/packages` assigns to the main module follows the rule above in every module, and for every other module a package without a module is external, whatever its directory. The rule reads the module path and the root, nothing else: no environment variable and no `GOROOT` path. Every Go file of these packages that the configuration excludes is a warning ([Diagnostics](#diagnostics)), so a run has many (1,213 for `std` and 137 for `cmd`, with Go 1.27.3 for linux/amd64).
- **Which packages are nodes:** A package of the module is a node when it has at least one Go file under the configuration, or when a package that has one imports it. External packages are nodes only as far as [Boundary of the Graph](#boundary-of-the-graph) allows.
- **Directories without a node:** The `go` command does not report a directory whose Go files are all excluded by the configuration, unless a loaded package imports it. It does report a directory that has only test files. Such a directory has no Go file under the configuration, so it has no node, unless a package that has a Go file imports it. Each of its non-test Go files is a warning all the same ([Diagnostics](#diagnostics)); only a directory without any non-test Go file leaves no trace, with two exceptions: a directory whose import path is malformed gets no warning ([Diagnostics](#diagnostics)), and when the walk cannot be trusted, no directory that the `go` command does not report gets one ([Diagnostics](#diagnostics)).
- **`name`:** A package's `name` is the name in its package clause. When a package cannot be loaded, its `name` is the last element of its import path, and a diagnostic explains the failure.
- **`dir`:** The `dir` of a package in the module is its import path relative to the module path, or `.` for the package at the module root. The module `std` is the exception: no import path of the standard library starts with `std/`, and its packages lie at `GOROOT/src/<import path>`, so the `dir` of a package of `std` that is not below the module path is its import path (`fmt` for `go:fmt`, `net/http` for `go:net/http`). A package of `cmd` follows the rule (`go` for `go:cmd/go`). IDs do not change.

## Boundary of the Graph

External code (the standard library and dependencies) is represented only as far as the analyzed module refers to it: external packages as import targets, and external functions, methods, and their containing types as call targets. **No edge starts at an external node**, and external declarations that nothing refers to are not emitted.

A call whose target is outside the module ([How Go Constructs Are Recorded](#how-go-constructs-are-recorded)) makes these nodes, each with `external: true`, a `parent`, and no `loc`:

- the function or method that is called, as a `function` or `method` node;
- for a method, the type or interface that declares it, as the method's parent. Its kind is `interface` when its underlying type is an interface (`go:io#Reader` for a call of `Read` on an `io.Reader`), and `type` otherwise;
- the package of the declaration, as the parent of the function or the type, also when no package of the module imports it. A method that a type has through an alias or through embedding belongs to the package that declares it: `os.FileMode` is an alias of `io/fs.FileMode`, so a call of its `IsDir` makes `go:io/fs`, `go:io/fs#FileMode`, and `go:io/fs#FileMode.IsDir`.

The IDs follow [Node IDs](#node-ids), and the `name` of a package is the name in its package clause. A call of an instantiated generic function or method targets the uninstantiated declaration, so no ID contains `[`.

Only a call makes these nodes. A function that is merely referred to, such as `errors.New` in `f := errors.New`, and a method that no call reaches, are not nodes, whatever their package exports.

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
| Call of a method that a type has through embedding or through an alias | `calls`, `established`, target is the method of the type that declares it |
| Call of an instantiated generic function, or of a method of an instantiated generic type | `calls`, `established`, target is the uninstantiated declaration |
| Called method expression (`T.M(x)`, `(*T).M(x)`, `I.M(x)`) | A call of that method, so the same edge as `x.M()` |
| Call to a method of an interface that is a node | `calls`, `established`, target is the interface's method node; the implementation that runs is not identified |
| Call to a method of an interface that is not a node: an interface type written in place (a parameter of type `interface{ Close() error }`, a constraint written in a type parameter list), an interface declared inside a function, or an alias of an interface written in place | `calls`, `unresolved`, no target |
| Call through a function value (variable, field, parameter, returned function, method value, element of a slice, result of a type assertion, value of a type parameter whose type set is function types) | `calls`, `unresolved`, no target |
| `defer` and `go` statements | The call is a call, and is recorded like any other |
| Any of the calls above in a package-level initializer, also inside a function literal there | The same edge, with the package as source |
| Any of the calls above in an `init` function | The same edge, with that `init` function as source |
| Method value or function reference that is not called (`f := t.M`, `g := F`) | Not a call; not recorded. Calling `f` later is a call through a function value |
| Call to the `Error` method of the predeclared `error` type | Not recorded. `error` belongs to no package and has no node, like the built-ins |
| Call whose callee does not type-check, such as an undefined function or a call of a value that is no function | Not an edge. The `error` diagnostic for the type error covers it |
| Direct call of a function literal | Not an edge; the literal's body belongs to the enclosing declaration |
| Call inside a declaration that is not a node: one named `_` (`func _()`, `func (T) _()`), one that repeats the ID of an earlier declaration, or a method whose receiver does not make it a node | Not recorded, because the call has no source. The last two are type errors that an `error` diagnostic reports, and a declaration named `_` cannot be called |
| Conversions such as `T(x)` and built-ins such as `len` | Not calls; not recorded |
| Reflection, dynamic registration, `go:linkname`, assembly | Not detected; not represented |

An **interface that is a node** is an interface type declared at package level, in the module or in an external package. The target of a call to one of its methods is the method of the interface whose type literal declares it ([Node IDs](#node-ids)). That is the same method when the call goes through an interface that embeds it (`type J interface{ I }`), through a type declared from it (`type K I`), through a struct that embeds it, or through a type parameter that it constrains (`[T I]`). An external interface is a node only when a call reaches it ([Boundary of the Graph](#boundary-of-the-graph)).

An interface that is not a node has no method nodes, so a call of its methods cannot name a target. That is the case for an interface written in place inside a named one (`type N interface{ interface{ M() } }`), and for a type parameter whose constraint is written in place (`[T interface{ M() }]`): the method belongs to the interface written in place.

An `unresolved` edge always means that a call exists whose target cannot be named. It never stands for a failed analysis; that is an `error` diagnostic.

## Positions

- A declaration's `loc` is the position of its name.
- An `imports` site is the position of the import path's string literal. Every import that the `go` command resolves to a package, blank and dot imports included, is one site, so a package imported twice, or from two files, has one edge with several sites. An import that it does not resolve, such as an absolute or relative path, a self-import, or the import that closes a cycle, has no site; an `error` diagnostic reports it.
- A `calls` site is the position of the call's opening parenthesis. Every call has exactly one, and no two calls share it. All calls of one source to one target are one edge with all their sites, and all unresolved calls of one source are one edge.
- Positions are those in the file on disk. `//line` directives are ignored, because they can name absolute paths and files that are not Go source.

## Diagnostics

- **Errors:** Each error that the `go` command, the parser, or the type checker reports is one `error` diagnostic. Errors are reported for every loaded package, external ones included. A type error that the type checker reports in parts, such as a redeclaration and its other declaration, gives one diagnostic for each part. Soft errors, such as an unused variable, are errors too. Messages are trimmed of surrounding white space.
- **Warnings:** Each non-test Go file that `./...` covers and that the `go` command ignored under the configuration is one `warning`, with the message `excluded by the build configuration`. Its `loc` has the file and no line. This covers files excluded by build constraints and files that import `"C"`. It holds whether the file's directory is a package node, a directory that the `go` command reports and that is no node (it has only test files besides the excluded file), or a directory that the `go` command does not report at all ([Packages](#packages)). The `go` command lists the excluded files of the first two kinds. The analyzer finds the third kind by walking the root as `./...` does: every directory that the walk covers and that no loaded package has as its directory (the `Dir` of every package that the load returned, whatever module the `go` command assigns to it, as the standard library has none) gives one warning for each of its non-test Go files.
  - The walk leaves out, with everything below it, a directory whose name starts with `.` or `_` or is `testdata`, a directory that an `ignore` directive of the module's `go.mod` names (`./x` names the directory `x` at the root, and `x` names every directory of that name), and a directory that holds a `go.mod`, which is another module. A directory named `vendor` is covered itself, but what lies below it is not. The root is covered, whatever its own name is. A file whose name starts with `.` or `_`, and a file whose name ends in `_test.go`, is no Go file here.
  - The walk follows no symbolic link: it does not enter a link to a directory, and a link named like a Go file counts as a file, as it does for the `go` command when the link points at a file. The walk stats nothing, so a link named like a Go file that points at a directory counts too, where the `go` command skips it. It only lists directory entries: it opens no Go file and starts no process.
  - The walk's warnings are given only when what `./...` covered is known. The `go` command's walk of `./...` stops at the first directory that it cannot read, and below a directory named `vendor` too (it reads there, and only the match leaves `vendor` out), and the load then returns its error as a package named `./...` without a directory. When the load returns that package with an error, or when the analyzer's walk cannot read the root or a directory that it enters, the analyzer gives no warning from the walk, because it does not know what `./...` covered: either signal is enough. The warnings of the files that the `go` command lists for the packages that it reported stay, and the error of the pattern is an `error` diagnostic without `loc` (for example `pattern ./...: open b: permission denied`), which says why the other warnings are gone. A directory that neither walk enters (one below a name that `./...` leaves out, one that an `ignore` directive names, one inside another module) is never read, and changes nothing.
  - The walk gives no warning for a directory whose import path is malformed, such as one named `my dir`. The `go` command reports it with an error and no directory, and `go/packages` cuts the package's path at the space, so the load cannot say which directory it was.
  - These are the rules of `go list ./...` of the Go that was checked (1.27.3), found by running it. A release that changes them is caught by a test ([Tests](#tests)).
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

- `TestCheckGoRelease` tests the rule of [The Go Release](#the-go-release) over version strings: patch levels and release candidates of the analyzer's release, an older release, an experiment suffix, newer releases, and versions that name no release, with the analyzer built by a release and by a development build. `TestRunRefusesANewerGoCommand` runs the analyzer with fake `go` commands first on `PATH`: a newer release is refused with one line, status `1`, an empty stdout, and no `go list`; a newer patch of the same release passes the check and fails later for the fake's own reason.
- The tests of `oldergo_test.go` run the analyzer with the `go` command of an older Go release, which the environment variable `YGGDRA_OLDER_GO` names by its absolute path. The dev shell sets it to Go 1.26, and the tests are skipped without it. They fail when that command is not of an older release than the one that built the tests. `TestOlderGoReleaseGolden` runs the golden cases but `toonew` on a copy of `fixtures/go` whose `go` lines in `go.mod` and `vendor/modules.txt` are lowered to the older release, and each stream must be its golden snapshot but for `go_version`. `toonew` is left out because its one diagnostic is the `go` command's refusal, which names that command's release. `TestOlderGoReleaseStandardLibrary` analyzes the older release's standard library with the checks of `TestStandardLibrary`, and `TestOlderGoReleaseWalk` runs `TestWalkAgreesWithGoList` with the older `go` command.
- The fixture modules are in `fixtures/go`, and the golden snapshots in `fixtures/snapshots/golden`. The analyzer reproduces each snapshot byte for byte.
- `fixtures/go/calls` is the fixture of [How Go Constructs Are Recorded](#how-go-constructs-are-recorded): one function for each row of the table that concerns calls and for each reading below it, with a comment that names the record it expects. It type-checks without a diagnostic, so every unresolved call and every call that is no edge is a case of the table, not a failure of the analysis. The calls that cannot type-check are in `fixtures/go/broken`.
- `extract_test.go` writes small modules and checks the whole list of `calls` edges of each: source, target, certainty, and every site, so an edge that is missing or extra fails the test. Some calls go to a package whose import path sorts after the caller's, because the analyzer must know the declarations of every package before it classifies a call.
- The warnings for excluded files are tested on temporary modules, each directory of which is one case: a package node, a directory that has only test files besides the excluded file, a directory that the `go` command does not report, and each kind of directory that `./...` leaves out. `TestWalkAgreesWithGoList` checks the rules of the walk against the `go` command itself: with a Go file that builds in every directory, the directories that `go list -e ./...` reports are exactly the directories whose files the walk lists, so a release of Go that changes what `./...` covers fails it. It also prints the error of each package that the `go` command lists and fails when there is one, the error of the pattern included, because the module has no directory that cannot be read. The directories that cannot be read have their own tests, which skip when the process runs as root or when the file system leaves the directory readable: end to end, one below the root and one below a directory named `vendor` (no warning from the walk, the error of the pattern, and the warning of a file that the `go` command lists stays); each of the two signals alone, the pattern's record with a readable root and an unreadable directory without the record; the walk's own report of an unreadable directory, the root included; and the unreadable directories that nothing enters, which change nothing.
- `TestAnalyzed` checks which packages belong to the analyzed code, over constructed packages: every case of the rule for `std` and `cmd` ([Packages](#packages)), and the rule of every other module. `TestStandardLibrary` analyzes `$(go env GOROOT)/src`, the module `std`, with `-goos linux -goarch amd64`: it loads the whole standard library, which takes about 3 s and 800 MiB with an empty build cache. It checks lower bounds and named packages only (more than 300 packages of the module, `go:fmt` with `dir` `fmt`, every `vendor/` package external, no `error` diagnostic), because the numbers follow the release of Go. `cmd` takes about 4 s and 1.6 GiB, so no test analyzes it.
- A golden snapshot is never edited by hand. `go test -run TestGolden -update .` in `plugins/go-analyzer` rewrites the snapshots from the analyzer's output, and each change is reviewed against this document.
- Golden tests pass `-goos` and `-goarch`, so the result does not depend on the machine that runs them.
- `TestVersionMatchesRepository` fails when the constant `analyzerVersion` differs from `VERSION`. A change of `VERSION` changes line 1 of every golden snapshot, so they are regenerated in the same change ([development.md](development.md#version)).
- `go_version` is the full version of the `go` command. A change of the pinned Go version therefore changes every golden snapshot, and they are regenerated in the same change.
- The fixture modules need nothing outside the repository and the Go distribution. Their external code comes from the standard library, from a `replace` directive that points at a local directory, or from a `vendor` directory.
- The analyzer's tests check that no `message` contains an absolute path, because the core cannot ([contract.md](contract.md#diagnostic)).
