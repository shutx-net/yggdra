# Commands

[Contents](index.md) · [日本語](../ja/commands.md)

yggdra has five commands. `open`, `scan`, and `view` do the work, and `help` and `version` print text.

## The Commands

| Command | What it does |
| --- | --- |
| `yggdra open <dir>` | Analyzes `<dir>` and opens the viewer on the result. It saves nothing, unless you give `--output <file>` |
| `yggdra scan <dir> --output <file>` | Analyzes `<dir>` and saves the snapshot to the file. It opens no window |
| `yggdra view <file>` | Reads a saved snapshot, checks it, and opens the viewer. It runs no analyzer, and needs no network |
| `yggdra help` | Prints the usage, with every flag, and exits with status 0. `-h`, `--help`, and `-help` do the same |
| `yggdra version` | Prints `yggdra 0.1.0` and exits with status 0. `--version` and `-version` do the same |

- `<dir>` is a Go module, or a directory inside one. The analyzer looks for the `go.mod` in `<dir>` and then in the directories above it, so the whole module is analyzed either way.
- `scan` exits with status 0 also when the analysis is incomplete, because such a snapshot is valid. Its summary line says so (see What the Commands Print, below).
- `open` and `scan` need a `go` command, and `open` and `view` need a desktop. `view` and `scan` do not need each other, so you can scan on a machine without a display, and view the file on one with a desktop. Use the same release for both.

## The Analyzer's Flags

`open` and `scan` run the Go analyzer, which is the file `go-analyzer` next to `yggdra`. Everything that you write after `--` goes to the analyzer, unchanged. yggdra knows none of these flags, and even a word after `--` that looks like one of yggdra's own flags is the analyzer's. `view` runs no analyzer, and refuses a `--`.

```bash
yggdra open <dir> -- -goos linux -goarch amd64
yggdra scan <dir> --output graph.jsonl -- -goos linux -goarch amd64 -tags a,b
```

| Flag | Meaning |
| --- | --- |
| `-goos <os>` | The operating system that is analyzed. The default is the machine's own |
| `-goarch <arch>` | The architecture that is analyzed. The default is the machine's own |
| `-tags <list>` | Extra build tags, separated by commas |

- One run analyzes one module under one build configuration. The files that the configuration leaves out are not in the graph (see [Reading the Results](analysis.md)). To see another configuration, analyze again with other flags.
- Name the platform, as the examples do, when you want a snapshot that does not depend on the machine that made it. The snapshot records the configuration, and the `Snapshot` tab shows it.
- Each tag consists of letters, digits, `_`, and `.`. `-goos` and `-goarch` take lowercase letters and digits, and the pair must be one that the `go` command supports. A flag that the analyzer refuses ends the run with the analyzer's own line and `yggdra: the analyzer exited with status 2`.
- The analysis uses only what is on your machine. It downloads no module and no Go toolchain, so it can only read the dependencies that are in the module cache. It ignores a `go.work` file, never runs the C compiler, and leaves out the files that import `"C"`.
- Run `go-analyzer -version`, in the directory of `yggdra`, to see the Go release that built the analyzer. It is the newest release that the analyzer accepts.

## Flags of yggdra

| Flag | Commands | Meaning |
| --- | --- | --- |
| `--output <file>` | `scan` (required), `open` | Saves the snapshot to the file, and replaces a file that is there. A failed write leaves the old file as it was |
| `--view 2d` or `--view 3d` | `open`, `view` | The view at the start. The default is `2d` |
| `--select <ID>` | `open`, `view` | Selects the node with this ID, and frames it. An ID that no node has is a bad command line |
| `--timeout <seconds>` | `open`, `scan` | Stops the analyzer after this many whole seconds, from 1 to 86400. The default is 600 |
| `--width <px>` and `--height <px>` | `open`, `view` | The size of the window, from 64 to 16384 pixels. The defaults are 1280 and 800. You can resize the window afterwards |
| `--analyzer <path>` | `open`, `scan` | Runs this analyzer. The default is `go-analyzer` in the directory of the `yggdra` file, a symbolic link to `yggdra` is followed. `PATH` is never searched |

- You can write a flag as `--flag value`, `--flag=value`, or `-flag value`. The directory or the file of the command is the one argument without a flag name.
- A flag that the command does not take is refused by name, such as `--timeout` for `view`.
- `yggdra help` also lists the flags of the scripted runs, which run the viewer without a user and are used to test the program.

## What the Commands Print

`open` and `scan` write to the terminal, on standard error, one line at a time. This is a `scan` of the example module:

```text
yggdra: analyzing fixtures/go/basic
yggdra: 46 nodes, 19 edges, 0 errors, 5 warnings
yggdra: wrote <the absolute path of the file>
```

- `yggdra: analyzing <dir>` comes first, with the directory as you typed it.
- What the analyzer writes on its own standard error follows, such as `go-analyzer: no go.mod found in <dir> or any parent directory`. A control character, or a byte that is not valid UTF-8, is shown as `?`.
- The summary line counts the nodes (packages, types, interfaces, functions, and methods, the external ones included), the edges (imports and calls together), the errors, and the warnings. A count of exactly 1 is singular, as in `1 edge`.
- When there is an error, the summary line ends with `; the analysis is incomplete`, as in `yggdra: 16 nodes, 3 edges, 21 errors, 1 warning; the analysis is incomplete`. [Reading the Results](analysis.md) says what that means.
- `yggdra: wrote <file>` names the saved file with its absolute path.

When the window opens, more lines appear. raylib, the library that opens the window, logs lines that start with `INFO:` on standard output, and yggdra adds `imgui: 1.93.0 layout check passed` and, when you close the window, `yggdra: frames=<n> mean_frame_ms=<x>` and `imgui: textures created=<n> updates=<n> destroyed=<n>`. On Wayland, raylib also logs `WARNING: GLFW: Error: 65548 Description: Wayland: The platform does not provide the window position`, which does no harm. These lines are for diagnosis, and you can ignore them.

## Exit Statuses

| Status | Meaning |
| --- | --- |
| 0 | Success. Closing the window with its close button is a success too |
| 1 | The run failed: the snapshot cannot be read or is invalid, the analysis failed, the output file cannot be written, or the window cannot be created |
| 2 | The command line is wrong. yggdra prints one line that says what is wrong, and the usage |

Two more statuses exist for the scripted runs that test the program: 3 when a check of a script fails, and 4 when a run takes longer than its time limit.

## When Something Goes Wrong

| What you see | What it means, and what to do |
| --- | --- |
| `yggdra: the analyzer <path> does not exist; build it into bin/ next to yggdra, or pass --analyzer <path>` (also `is not a file` and `is not executable`) | `yggdra` did not find the analyzer. Keep `yggdra` and `go-analyzer` in one directory. A symbolic link to `yggdra` works, because the analyzer is looked for next to the real file |
| `go-analyzer: no go.mod found in <dir> or any parent directory`, then `yggdra: the analyzer exited with status 1` | `<dir>` is not in a Go module. Give the directory of a module, or a directory inside one |
| `go-analyzer: no go command found on PATH` | Put the `go` command on `PATH`. `open` and `scan` need it, and `view` does not |
| `go-analyzer: the go command reports <version>, a newer Go release than <version>, which built the analyzer; the analyzer's type checker may not read code written for that release; put a go command of Go 1.27 or older first on PATH` | Your `go` command is newer than the Go release that built the analyzer. Put a `go` command of Go 1.27 or older first on `PATH` |
| `yggdra: the analyzer did not finish within <n> seconds and was stopped` | The analysis took longer than `--timeout`, which is 600 seconds unless you set it. Give a larger value |
| `yggdra: <file>:<line>: <rule>: <message>`, with a rule such as `unsupported-version` | `view` found that the file is not a snapshot that this release reads. A release reads the snapshots that it wrote itself. Make the snapshot again with `scan` |
| `yggdra: cannot read <file>: file does not exist` | The file named for `view` is not there |
| `yggdra: the window could not be created` | The window did not open, and raylib's lines before it say why. There may be no desktop, or a library is missing. [What It Needs](https://github.com/shutx-net/yggdra/blob/main/README.md#what-it-needs) in the README lists them. `scan` needs no window |
| `yggdra: ...; the analysis is incomplete` | Not a failure. The snapshot was made and is shown, with error diagnostics. A dependency missing from the module cache looks like this. See [Complete and Incomplete](analysis.md) |
| `yggdra: cannot write <file>: <reason>` | `--output` could not be written, for example because its directory does not exist |

A bad command line prints `yggdra:` with the reason, then the usage, and exits with status 2. Examples are `yggdra: scan needs --output <file>: yggdra scan <dir> --output <file>`, `yggdra: <dir>: no such directory`, and `yggdra: --select: no node has the ID "<ID>"`.
