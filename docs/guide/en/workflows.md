# Common Tasks

[Contents](index.md) · [日本語](../ja/workflows.md)

Each section is a short recipe. It ends with what to look at in the window. The commands are the ones that [Commands](commands.md) describes, and `<dir>` is a Go module, or a directory inside one.

## Look at a Module

1. In the module, run `go mod download`, so that the dependencies are in the module cache. The analysis downloads nothing.
2. Run `yggdra open <dir> -- -goos linux -goarch amd64`, with the platform that you want to look at.
3. Wait for the window. While yggdra analyzes, it prints lines in the terminal, and the window is not open yet.

Start with the status bar. It says `complete`, or `incomplete (<n> errors)`, and it counts what the analysis found. If it is incomplete, read the diagnostics in the `Snapshot` tab first (see [Reading the Results](analysis.md)). Then look at the 2D picture: the big boxes are the big packages, the lines are the imports, and the brown boxes are the external packages. Press F2 to see the import layers in 3D.

## Save a Snapshot and View It Offline

A snapshot is a file, so you can analyze once and look at it later, on another machine, or without the module:

```bash
yggdra scan <dir> --output graph.jsonl -- -goos linux -goarch amd64
yggdra view graph.jsonl
```

`scan` opens no window and prints its summary line. `view` reads the file, runs no analyzer, and needs no network. `yggdra open <dir> --output graph.jsonl -- ...` does both at once: it analyzes, saves the file, and opens the window. Use the same release of yggdra for both commands, because a release reads only the snapshots that it wrote. Look at the title of the window and at the `Snapshot` tab, which names the analyzer, the module, and the build configuration that the file holds.

## Compare Build Configurations

One snapshot is one build configuration. To compare two, analyze twice and open each in its own window:

```bash
yggdra scan <dir> --output linux.jsonl -- -goos linux -goarch amd64
yggdra scan <dir> --output windows.jsonl -- -goos windows -goarch arm64 -tags alpha,zeta
yggdra view linux.jsonl
yggdra view windows.jsonl
```

Run the two `view` commands in two terminals. For the example module `fixtures/go/basic` of the repository, the two summary lines differ:

```text
yggdra: 46 nodes, 19 edges, 0 errors, 5 warnings
yggdra: 47 nodes, 19 edges, 0 errors, 4 warnings
```

In the windows, compare the status bars. Then open the `Snapshot` tab of each: `goos`, `goarch`, and `build_tags` in the context name the configuration. In the first window, the search finds the function `OnLinux`, and in the second it finds `OnWindows` and `Extra`. The warnings differ too: the first lists `basic_windows.go` as excluded, and the second lists `basic_linux.go`.

## Start From One Package

To open the viewer with a node selected, give its ID to `--select`, and choose the view with `--view`:

```bash
yggdra view graph.jsonl --select go:example.com/basic --view 3d
```

The camera frames the selection and its neighbours, and the right panel describes it. `open` takes the same two flags. To find an ID, type part of the name into the search and hover over a result, or select the box and read the ID in the status bar, or in the first lines of the details. [Reading the Results](analysis.md) explains how IDs are built.

## Find What Depends on a Package

1. Select the package, in the view, in the tree, or through the search.
2. Look for the cyan boxes. They are the packages that import it. The orange boxes are the packages that it imports.
3. Raise `hops` to 2 or more to follow the importers of the importers.
4. Choose the edge mode `selection` to draw only the lines that touch the package.

The section `Imported by` of the details lists the importers by name, and each entry opens to the places in the source where the import is written. When the package is external, choose the edge mode `all` first. The mode `module` draws no line that touches an external box, so the importers are cyan but have no line to the package.

## Follow the Calls of a Function

1. Choose the edge kind `calls`.
2. Search for the function by name, and click the result. The viewer opens everything that holds it, so that its box is shown, and frames it. You can also double-click its package, and click the function.
3. Read the sections `Calls` and `Called by` of the details.

The orange boxes are what the function calls, and the cyan boxes are what calls it. A click on an entry selects the other end, and the arrow of an entry opens it to the sites of the calls. A method has its type around it, so the viewer opens the type as well. A dashed line is a call of a method of an interface: the analysis does not know which code runs.

## Find Calls Whose Target Is Unknown

1. Choose the edge kind `calls`.
2. Look for red crosses. A cross is on a box that holds calls without a target.
3. Select a box with a cross, and open the entry `(no target)  unresolved` in the details. Its sites are the calls.

For a closed directory or package, the details have the section `Calls out (aggregated)`, and its entry `(no target)` has the sites of all the calls below it. Each site row names the declaration that makes the call: `<file>:<line>:<col>  <source> -> (no target)`. These calls go through a function value, or through an interface that is written in place. [Reading the Results](analysis.md) explains why they have no target.

## Large Modules

The project tree lists every directory and every package from the start, and a big module has many lines. Work from the outside in:

- Leave the packages closed, and look at the directories and the imports first.
- Use the search to find what you want, and click the result. The viewer opens the path to it.
- Choose the edge mode `selection`, so that only the lines of what you look at are drawn.
- Close what you do not need, with the arrows of the tree.

The Go distribution itself has two modules that you can analyze without a network, because the Go installation holds them: `std`, the standard library, and `cmd`, the Go tools.

```bash
yggdra scan "$(go env GOROOT)/src" --output std.jsonl -- -goos linux -goarch amd64
yggdra scan "$(go env GOROOT)/src/cmd" --output cmd.jsonl -- -goos linux -goarch amd64
```

With Go 1.27.3 for linux/amd64, `std` has 24,264 nodes and `cmd` has 19,981. On the machine of the project, the first takes about 2 seconds and 660 MiB of memory, and the second about 4 seconds and 1.6 GiB. These figures are approximate, and they change with the Go release and the machine. [docs/development.md](https://github.com/shutx-net/yggdra/blob/main/docs/development.md#run) has them.
