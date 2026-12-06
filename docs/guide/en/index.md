# yggdra User Guide

[日本語](../ja/index.md)

yggdra shows the architecture of one Go module: its packages, the declarations in them (types, interfaces, functions, and methods), the imports between packages, and the calls between declarations. The viewer draws them as boxes and lines in 2D, and in 3D with the import layer of each package as its height. Everything runs on your machine, and nothing is sent anywhere.

This guide is for the person who uses yggdra, and describes release 0.1.0. How to install it is in the [README](https://github.com/shutx-net/yggdra/blob/main/README.md#install).

## Before You Start

- yggdra needs a `go` command on `PATH` to analyze a module, and the analyzer refuses a `go` command of a newer Go release than the one that built it. Release 0.1.0 accepts Go 1.27 and older. [What It Needs](https://github.com/shutx-net/yggdra/blob/main/README.md#what-it-needs) in the README has the exact rule, and the platforms and libraries.
- Run `go mod download` in the module first. The analysis downloads nothing, so a dependency that is not in the module cache shows up as an error in the result (see [Complete and Incomplete](analysis.md)).
- `open` and `view` need an X11 or Wayland desktop. `scan` opens no window, and needs none.

## First Run

Check that the program runs, then open a module:

```bash
yggdra version
yggdra open <dir> -- -goos linux -goarch amd64
```

`yggdra version` prints `yggdra 0.1.0`. In the second command, `<dir>` is a Go module, or a directory inside one. Everything after `--` goes to the analyzer, and `-goos linux -goarch amd64` names the platform that is analyzed, so that the result does not depend on the machine ([Commands](commands.md) explains the analyzer's flags).

While the analysis runs, yggdra prints a few lines in the terminal, and the window stays closed. The window opens when the analysis has ended, and nothing is drawn before that. A module of a few hundred packages takes a second or two.

The window opens in 2D. Closing it with its close button ends the program. The Escape key does not close it.

![The 2D overview of the example module: the left panel, the graph in the middle, the right panel, and the status bar](../images/overview-2d.png)

The picture shows a small example module, `example.com/basic`. The left panel has the search, the controls, and the project tree. The right panel shows the details of what is selected, and nothing is selected yet. Between them, the green boxes are the packages of the module, laid out by directory, and the brown boxes on the right are the six external packages that it uses. The lines are the imports between the packages of the module. The status bar at the bottom says that the analysis is complete and counts what the snapshot holds.

## The Pages of This Guide

- [Commands](commands.md): the commands and their flags, what they print, their exit statuses, and what to do when something goes wrong.
- [The Viewer Window](viewer.md): how to move around, what the boxes, colors, lines, and marks mean, and how to select, expand, and collapse.
- [Panels and Status Bar](panels.md): the search, the controls, the project tree, the details, and the status bar.
- [Reading the Results](analysis.md): what a snapshot holds, how calls are recorded, what is left out, and what an incomplete analysis means.
- [Common Tasks](workflows.md): step-by-step recipes.

The pictures in this guide come from the test fixtures of the project, `example.com/basic` and `example.com/calls`. For the design and the details behind the behavior, see the [project documents](https://github.com/shutx-net/yggdra/blob/main/README.md#documents).
