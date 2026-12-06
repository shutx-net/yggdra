# Reading the Results

[Contents](index.md) · [日本語](../ja/analysis.md)

This page explains what the viewer shows, and what it cannot show, so that you can trust a picture exactly as far as it deserves. The rules of the Go analyzer in full are in [docs/go-analyzer.md](https://github.com/shutx-net/yggdra/blob/main/docs/go-analyzer.md), for readers who want more.

## What a Snapshot Holds

A snapshot is the result of one analysis: one module, under one build configuration. It holds:

- the packages of the module, and the types, interfaces, functions, and methods in them;
- the imports between packages, and the calls between declarations, each with the places in the source where they occur (their sites);
- the external packages and declarations that the module imports or calls;
- the build configuration, and the diagnostics: the errors and the warnings that the analysis found.

The source files are the truth, and a snapshot is a copy that you can make again. When the code changes, analyze it again.

## Node IDs

Every node has an ID, and the search, the status bar, the tooltips, and `--select` use it. An ID is built from the import path, and does not contain a line number or the file of an ordinary declaration, so it stays the same while a declaration keeps its package, its receiver, and its name.

| Node | ID | Example |
| --- | --- | --- |
| A package | `go:<import path>` | `go:example.com/basic` |
| A type, an interface, or a function | `go:<import path>#<Name>` | `go:example.com/basic#Celsius` |
| A method | `go:<import path>#<Type>.<Method>` | `go:example.com/basic#Celsius.Kelvin` |

A package can have several `init` functions, so their IDs carry the file name: `go:example.com/basic#init@basic.go`. A second `init` in the same file gets the suffix `#2`.

## Established and Unresolved Calls

Every call that the analysis records is one of three kinds. The viewer tells them apart in the lines and in the details.

- A call is established when its target is a declaration that the analysis knows. That covers a call of a function, of a method of a type, of a method that a type has through embedding or through an alias, and of a generic function, whose target is the declaration without its type arguments. The line is solid, and the entry says `established`.
- A call of a method of an interface is also established, but the target is the method of the interface, and not the code that runs. A call such as `reader.Read(...)` on an `io.Reader` says that `Read` of `io.Reader` is called, and does not say which type's `Read` runs. The line is dashed, and the entry says `established, interface method`.
- A call is unresolved when the analysis cannot name any target. That is a call through a function value (a variable, a field, a parameter, a result of another call, or a method value), or a call of a method of an interface that is written in place instead of being declared. There is no line. The box gets a red cross, and the entry says `(no target)  unresolved`.

Unresolved never means that the analysis failed. It says that a call exists whose target cannot be named. A failed analysis is an error diagnostic (see Complete and Incomplete, below).

## What Is Not Recorded

The analysis follows the source, and some things are not in it:

- Test files. A file whose name ends in `_test.go` is left out, and gives no warning.
- Function literals are not nodes. The calls inside a function literal belong to the declaration around it, and a call that is made right where the literal is written is no edge of its own.
- Conversions such as `T(x)`, and built-in functions such as `len`, are not calls.
- A function or a method that is only mentioned, as in `f := t.M`, is not a call. Calling `f` later is a call through a function value, so it is unresolved.
- Alias declarations, such as `type A = B`, are not nodes. A use of the alias refers to the type that it names. Declarations named `_`, and types declared inside a function, are not nodes either.
- What the program does at run time: reflection, `go:linkname`, assembly, and code that is registered dynamically.
- Code that uses cgo. The analysis switches cgo off, so a file that imports `"C"` is left out (see Excluded by the Build Configuration, below).

## External Code

The standard library and the dependencies of the module show up only as far as the module refers to them. A package appears when the module imports it or calls into it. A declaration of it appears only when a call reaches it, so `go:fmt#Sprint` is there, and the rest of `fmt` is not.

No edge starts at external code, so an external box has no outgoing lines. The edge mode `module` hides the external boxes and their edges, and `all` shows them.

## Complete and Incomplete

An analysis is incomplete when it has at least one diagnostic with the severity `error`. The status bar says `incomplete (<n> errors)` in orange, `scan` and `open` print `; the analysis is incomplete`, and the `Snapshot` tab lists the diagnostics. An analysis with only warnings is complete.

An error does not stop the analysis. The viewer still shows everything that was established, and the errors say what is missing. Some typical causes:

- A dependency is not in the module cache. The analysis downloads nothing, so an import of a module that is missing is an error, such as `module lookup disabled by GOPROXY=off`, or `no required module provides package`. Run `go mod download` in the module, and analyze again.
- The code does not compile. Type errors, undefined names, and syntax errors are errors of the analysis too, with the file, line, and column of the problem.
- The `go.mod` asks for a newer Go release than your `go` command has. Then the analysis cannot load anything. The graph is empty, and the one error carries the `go` command's message, such as `go: go.mod requires go >= 1.999 (running go 1.27.3; GOTOOLCHAIN=local)`. Lower the line in `go.mod` if you can. A `go` command that is newer than the Go release that built the analyzer is refused ([Commands](commands.md) shows the message), so a module that needs a newer Go than that needs a release of yggdra that was built with it.

## Excluded by the Build Configuration

A Go file may be left out of an analysis because of the build configuration, which `-goos`, `-goarch`, and `-tags` set. Each such file is one warning, with the message `excluded by the build configuration`. The warning has the file and no line, and the `Snapshot` tab shows it like this:

```text
warning  basic_windows.go  excluded by the build configuration
```

The file is left out for one of these reasons: its name ends in a platform, such as `_windows.go`, and the analysis is for another platform; its `//go:build` line asks for a tag that the analysis does not have; or it imports `"C"`. The warning tells you that the picture does not contain that file. Analyze another configuration to see it. The `Snapshot` tab shows which configuration a snapshot is for, and [Common Tasks](workflows.md) compares two.

## Snapshots and Releases

While yggdra is at release 0.x, a release reads the snapshots that the same release wrote. A snapshot of another release may be read, or may be rejected, and `view` then prints the line and the rule that it broke. There is no conversion. Because a snapshot is only a copy of what the source says, the remedy is to run `scan` again. [Commands](commands.md) shows the message. The promise is in the [graph contract](https://github.com/shutx-net/yggdra/blob/main/docs/contract.md#snapshots-kept-outside-the-repository).
