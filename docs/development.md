# Development Environment

The development tools come from the Nix flake at the repository root (`flake.nix` and `flake.lock`). The flake defines shells and a package for `x86_64-linux` and `aarch64-linux`; only `x86_64-linux` has been run. It also defines a second shell, `release`, for `x86_64-linux` only, which builds the release tarball ([Release](#release)). The package, `yggdra`, builds the program and the analyzer for Nix and NixOS users ([Nix Package](#nix-package)). The rest of this document is about the default shell.

## Entering the Shell

```bash
nix develop
```

With direnv, run `direnv allow` once. The shell then loads whenever you enter the repository.

The shell provides Go, gopls, staticcheck, Odin, ols, odinfmt, raylib, and shellcheck. It sets `GOTOOLCHAIN=local`, so the `go` command never downloads another toolchain.

## Tool Versions

| Tool | Pinned by |
| --- | --- |
| Go | Minor version in `flake.nix` (`go_1_27`); patch version through `flake.lock` |
| The older Go that the analyzer's tests also run the analyzer with (`YGGDRA_OLDER_GO`, [Go Analyzer](#go-analyzer)) | Minor version in `flake.nix` (`go_1_26`); patch version through `flake.lock` (1.26.11 on 2026-12-06) |
| Odin, ols, odinfmt, raylib, gopls | The nixpkgs revision in `flake.lock` |
| staticcheck (the package `go-tools`) and shellcheck | The nixpkgs revision in `flake.lock` (staticcheck 2026.2.2 and shellcheck 0.11.0 on 2026-12-06) |
| zig, which compiles and links the release tarball ([Release](#release)) | The nixpkgs revision in `flake.lock` (0.17.1 on 2026-12-06) |
| Hugo, which builds the site of the user guide ([The Site](#the-site)) | The nixpkgs revision in `flake.lock` (0.170.0 on 2026-12-07) |
| The official Go of the container in which [CI](#the-tarball-workflow) checks the release tarball | `GO_VERSION` and `GO_SHA256` in `.github/workflows/tarball.yml`, outside `flake.lock`; it must equal the flake's Go, and the workflow fails when it does not |
| The AlmaLinux 8 image of that container | `IMAGE` in `.github/workflows/tarball.yml`, a digest, outside `flake.lock`; the packages that `dnf` installs in it are not pinned |
| The raylib source that the release shell builds, `pkgs.raylib.src` (6.2, with its bundled GLFW 3.5.1), and the Odin, Go, zig, and glibc source archives that it takes license texts from | The nixpkgs revision in `flake.lock` |

`nix flake update` moves nixpkgs, and with it every tool except the minor versions of the two Go releases.

- Odin releases may break source compatibility. Treat a lock update that changes Odin's version as a code change: read the release notes and rebuild everything.
- `vendor:raylib` binds one raylib version, and linking a different one breaks the ABI without any error. The `raylib-binding` check in `nix flake check` fails when nixpkgs' raylib differs from the binding.
- `tools/corecheck` parses Odin source with `core:odin/parser`, which comes with Odin and is pinned with it. A lock update that changes Odin can change what the parser accepts, so run the [rules check](#rules-check) again then.
- nixpkgs builds staticcheck with its own default Go, not with the Go of the first row. Both were go1.27.3 on 2026-12-06, and `go version -m "$(command -v staticcheck)"` prints it. That Go must not be older than the pinned one: on 2026-12-06, a staticcheck built with go1.26.11 failed on the analyzer, with go1.27.3 on `PATH`, at a type error in the standard library of go1.27.3 (`unknown field rfd in struct literal of type splicePipe`). When a lock update or a move of the pinned Go leaves staticcheck's Go behind, the `staticcheck` step of the [full check](#full-check) can fail like that.

After changing `flake.nix` or `flake.lock`, run:

```bash
nix fmt
```

```bash
nix flake check --all-systems
```

The check also builds the Nix package and runs its checks ([Nix Package](#nix-package)), so it takes a build of Dear ImGui and of the analyzer. It builds only the checks of the machine's own system (`x86_64-linux` here); `--all-systems` evaluates the others.

## Go Analyzer

The Go analyzer is the Go module in `plugins/go-analyzer`. The repository root has no `go.mod`, so run these commands from that directory, inside the dev shell:

```bash
cd plugins/go-analyzer
go build                           # writes ./go-analyzer, which .gitignore ignores
go build -o ../../bin/go-analyzer .  # writes bin/go-analyzer, where yggdra looks for it (needs bin/, see Core and Viewer)
go test ./...
go test -count=1 ./...             # the same, ignoring the test cache
go vet ./...
staticcheck ./...                  # staticcheck's default checks, the tests too
go mod tidy -diff                  # prints what tidy would change in go.mod and go.sum, and writes nothing
gofmt -l .                         # lists the files that need formatting
gofmt -w .                         # formats them
go test -run TestGolden -update .  # rewrites the golden snapshots
```

- `go test` builds no analyzer binary. The tests run the real `go` command on the fixture modules and on temporary modules, and they need no network and nothing outside the dev shell and the repository. The golden tests fix `-goos` and `-goarch`, so they pass on any host.
- `TestStandardLibrary` analyzes the whole standard library, `$(go env GOROOT)/src`, in the test process. It takes about 3 s and 800 MiB of memory, with an empty build cache too, and it is the heaviest test of the module ([go-analyzer.md](go-analyzer.md#tests)).
- The dev shell sets `YGGDRA_OLDER_GO` to the `go` command of Go 1.26, which is not on `PATH`. The tests whose names start with `TestOlderGoRelease` run the analyzer with it: the golden cases on a copy of the fixtures lowered to Go 1.26, the standard library of Go 1.26, and the rules of `./...` ([go-analyzer.md](go-analyzer.md#tests)). They add about 3 s, and they are skipped without the variable. When the pinned Go moves to a new minor release, move this one too, to the release before it.
- The module has no `staticcheck.conf`, so `staticcheck` runs its default checks. It keeps a cache in `~/.cache/staticcheck`, outside the repository, as `go` keeps its build cache. A finding is fixed in the code or, when it is wrong, silenced on its line with a `//lint:ignore <check> <reason>` comment.
- The test cache does not see `fixtures/`, which lies outside the analyzer's module. After changing anything there, run `go test -count=1 ./...`.
- Golden snapshots are never edited by hand, and each change made by `-update` is reviewed against [go-analyzer.md](go-analyzer.md#tests). Every golden snapshot records the full version of the `go` command as `go_version`, so a change of the pinned Go version (see Tool Versions) changes all of them. Regenerate them in the same change.
- The analyzer's own dependencies, `golang.org/x/mod` and `golang.org/x/tools`, resolve from the module cache. The first build or test on a machine that lacks them fetches them from the module proxy, and nothing else in these commands uses the network. `go mod tidy -diff` checks `go.mod` and `go.sum`. A change of `go.mod` or `go.sum` also changes `vendorHash` of the Nix package, in the same change ([Nix Package](#what-it-builds)). Tidy also loads the tests of dependencies, so `go.sum` lists `github.com/google/go-cmp`, which only the tests of `golang.org/x/tools` import. With `GOPROXY=off`, the check works only when the module cache holds that module.

To run the analyzer on a module, build it and pass the module's directory. The record stream goes to stdout, so redirect it into a file outside the repository to keep it. The flags are listed in [go-analyzer.md](go-analyzer.md#command-line). This run compares its output with a golden snapshot and prints nothing when they are equal:

```bash
./go-analyzer -goos linux -goarch amd64 ../../fixtures/go/basic | cmp - ../../fixtures/snapshots/golden/basic.jsonl
```

The fixtures are in `fixtures/`:

| Path | Holds |
| --- | --- |
| `fixtures/go/<module>` | The modules that the analyzer reads. `dep` and `brokendep` are reached through `replace` directives and are not analyzed by themselves. `calls` has one commented case for each row of the calls table in [go-analyzer.md](go-analyzer.md#how-go-constructs-are-recorded) and for each reading below it |
| `fixtures/snapshots/golden` | The analyzer's expected output for those modules, one `<name>.jsonl` each (six: `basic`, `basic-windows`, `broken`, `calls`, `toonew`, and `vendored`), compared byte for byte |
| `fixtures/snapshots/valid` | Streams that every reader must accept. `noncanonical.jsonl` is valid but breaks the canonical form on purpose |
| `fixtures/snapshots/invalid` | Streams that every reader must reject, each breaking one rule. `manifest.json` gives the expected `rule` and 1-based `line` of each, and the `limits` of the `limit-exceeded` samples |

- The tests of `core/snapshot` read `valid` and `invalid`: the reader accepts every sample of `valid` and `golden` and rejects each sample of `invalid` with the rule and line of `manifest.json` ([core.md](core.md#the-reader)). The tests of `core/yggdra` compare the analyzer's output with `golden` byte for byte when `YGGDRA_ANALYZER` is set. The tests of the viewer spike's reader (`spikes/phase1-viewer/model`) also read them, but that reader is throwaway and accepts 16 of the 60 invalid samples.
- The samples are byte-exact: `invalid-utf8.jsonl` holds an invalid UTF-8 byte, and `truncated-no-final-line-feed.jsonl` lacks its final line feed. Do not let an editor or a git attribute (`eol`, `text=auto`) normalize files under `fixtures/`.
- Do not run `gofmt -w` on `fixtures/go`. `basic/wide.go` is unformatted on purpose, and `broken/parseerr/parseerr.go` does not parse. Every other Go file there is formatted.

## Core and Viewer

The core and the viewer are the Odin packages under `core/`, and `core/yggdra` is the main package that builds the `yggdra` program ([core.md](core.md)). `tools/corecheck` checks the source of `core/` against the rules of [core.md](core.md#packages). Run these commands from the repository root, inside the dev shell.

### Build

```bash
sh third_party/build-imgui.sh                                  # builds the Dear ImGui library, once per checkout (see Dear ImGui below)
mkdir -p bin                                                   # .gitignore ignores bin/
go -C plugins/go-analyzer build -o ../../bin/go-analyzer .     # writes bin/go-analyzer
odin build core/yggdra -out:bin/yggdra -vet -strict-style      # writes bin/yggdra
```

- `yggdra` looks for `go-analyzer` in its own directory, so the two files stay together in `bin/`. `--analyzer <path>` names another build ([core.md](core.md#the-analyzers-location)).
- The Dear ImGui library is not in git, so the first command comes first. A copy of the tree made with `git archive` builds with these four commands in this order, and passes the tests below, the rules check among them, the format check, and the [full check](#full-check).

### Test

```bash
odin test core/snapshot -vet -strict-style
odin test core/graph -vet -strict-style
odin test core/layout -vet -strict-style
odin test core/plugin -vet -strict-style
odin test core/view -vet -strict-style
odin test core/renderer -vet -strict-style
odin test core/yggdra -vet -strict-style
odin test tools/corecheck -vet -strict-style
```

These tests need no display, and `core/ui` has no tests of its own: the [scripted runs](#scripted-runs) check it. Two environment variables switch on tests that need something outside the repository. Without a variable, the test logs that it was skipped.

| Variable | Used by | Holds |
| --- | --- | --- |
| `YGGDRA_REAL_SNAPSHOTS` | `core/snapshot`, `core/graph`, `core/layout` | A directory with `x-tools-v0.52.0.jsonl` and `modernc-sqlite-v1.61.1.jsonl`, the real snapshots of [initial-plan.md §9](initial-plan.md#9-implementation-sequence) |
| `YGGDRA_ANALYZER` | `core/plugin`, `core/yggdra` | The absolute path of a build of the Go analyzer. The tests then stop the real analyzer with SIGTERM and compare `scan` with the golden snapshots |

```bash
env YGGDRA_REAL_SNAPSHOTS=<dir> odin test core/snapshot -vet -strict-style
env YGGDRA_REAL_SNAPSHOTS=<dir> odin test core/graph -vet -strict-style
env YGGDRA_REAL_SNAPSHOTS=<dir> odin test core/layout -vet -strict-style
env YGGDRA_ANALYZER="$PWD/bin/go-analyzer" odin test core/plugin -vet -strict-style
env YGGDRA_ANALYZER="$PWD/bin/go-analyzer" odin test core/yggdra -vet -strict-style
```

- A test run that fails leaves its executable, named after the package directory, in the working directory. Add `-out:<path outside the repository>` to a run that may fail. A run that passes removes it.
- `odin test` reports a leak of a test's memory as a `[WARN ]` line and does not fail the test. Search the log for `leak`. With `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, a leak or a bad free fails the test instead; the [full check](#full-check) passes it.
- The tests run in parallel, so a test that needs a path uses `#directory` or a temporary directory, and the rules check below refuses the procedures that change the working directory or the environment ([core.md](core.md#packages)). `core/yggdra`'s analyzer tests need `YGGDRA_ANALYZER` and take about one second more.

### Rules Check

```bash
odin test tools/corecheck -vet -strict-style
```

- The check reads `docs/core.md`, with its table of packages and its recursion table, and every `.odin` file under `core/`. It also reads the `.odin` files directly in `third_party/odin-imgui`, from which it takes the procedures that take a format string. It parses the files with `core:odin/parser`, and it compiles and runs nothing of `core/`.
- It needs no display and no network. The test finds the repository through `#directory`, so it runs from any working directory.
- A failure lists one line per finding in the test's log: `<file>:<line>: <rule>: <message>`, or `<file>: <rule>: <message>` when the finding is about a whole file, package, or document.
- A finding is fixed by changing the code or, when the architecture changes on purpose, the table of packages or the recursion table in [core.md](core.md#packages) in the same change. The rules themselves are in core.md, not repeated here.

### Format

```bash
odinfmt -w core                                                                                       # formats every .odin file under core/
odinfmt -w tools                                                                                      # formats every .odin file under tools/
for f in $(find core tools -name '*.odin' | sort); do odinfmt "$f" | cmp -s - "$f" || echo "unformatted: $f"; done   # lists the files that odinfmt would change, and writes nothing
```

### Run

```bash
bin/yggdra open <dir> -- -goos linux -goarch amd64                        # analyzes <dir>, then shows its package import graph
bin/yggdra open <dir> --output <file>.jsonl -- -goos linux -goarch amd64  # also saves the snapshot
bin/yggdra scan <dir> --output <file>.jsonl -- -goos linux -goarch amd64  # saves the snapshot and opens no window
bin/yggdra view <file>.jsonl                                              # shows a saved snapshot
env XDG_SESSION_TYPE=x11 bin/yggdra open <dir> -- -goos linux -goarch amd64   # the same on X11, through XWayland
bin/yggdra help                                                           # the usage, with every flag
bin/yggdra version                                                        # prints `yggdra 0.1.0`; the number is VERSION (see Version)
bin/go-analyzer -version                                                  # prints `go-analyzer 0.1.0 (built with go1.27.3)`; the Go version is the one that built it
```

- `<dir>` is a directory inside a Go module. Everything after `--` goes to the Go analyzer unchanged ([go-analyzer.md](go-analyzer.md#command-line)). The commands above fix the platform, so that the snapshot does not depend on the machine.
- The snapshots in `fixtures/snapshots/golden` are in the repository, so `bin/yggdra view fixtures/snapshots/golden/basic.jsonl` runs on any checkout. `fixtures/snapshots/valid/all-features.jsonl` has error diagnostics and shows as `incomplete`.
- The two real modules of [initial-plan.md §9](initial-plan.md#9-implementation-sequence) are in the module cache, in `$(go env GOMODCACHE)/golang.org/x/tools@v0.52.0` and `$(go env GOMODCACHE)/modernc.org/sqlite@v1.61.1`. `scan` of each gives that snapshot byte for byte. The analysis of x/tools takes about a second and that of sqlite about two and a half, and it uses no network.
- The Go distribution's own two modules are real modules too, and the pinned Go always has them, so they need no module cache and no network: `$(go env GOROOT)/src` is the module `std` and `$(go env GOROOT)/src/cmd` is the module `cmd`. They are the largest graphs that an offline checkout can analyze ([go-analyzer.md](go-analyzer.md#packages), "The Go distribution"):

  ```bash
  bin/yggdra scan "$(go env GOROOT)/src" --output <file>.jsonl -- -goos linux -goarch amd64       # std
  bin/yggdra scan "$(go env GOROOT)/src/cmd" --output <file>.jsonl -- -goos linux -goarch amd64   # cmd
  ```

  With Go 1.27.3 for linux/amd64, `std` has 24,264 nodes and takes about 2 s and 660 MiB of memory at its peak, and `cmd` has 19,981 nodes and takes about 4 s and 1.6 GiB. The snapshots follow the Go release that the flake pins, so their numbers change with it. Write them outside the repository: they are 17 and 30 MiB.
- Without `--frames` and `--script`, the window runs until you close it with its close button, and vsync limits it to 60 frames per second. Escape does not close it. GLFW chooses between Wayland and X11 ([raylib Under Nix](#raylib-under-nix)).

### Scripted Runs

```bash
timeout 180 bin/yggdra view fixtures/snapshots/golden/basic.jsonl --script panel --out-dir <dir>   # writes the screenshots of the script to <dir>
timeout 180 bin/yggdra view fixtures/snapshots/golden/calls.jsonl --script calls --out-dir <dir>   # declarations, calls, and expanding and collapsing; needs calls edges
timeout 180 bin/yggdra open <dir> --script tour --out-dir <dir> -- -goos linux -goarch amd64
timeout 180 bin/yggdra open <dir> --script calls --out-dir <dir> -- -goos linux -goarch amd64   # the same on a real module, from the analyzer's output
timeout 1200 bin/yggdra view <file>.jsonl --script bench --out-dir <dir> --max-seconds 900        # frame times by section; needs calls edges, takes seconds on a fixture and longer on a real snapshot
timeout 1200 bin/yggdra open <dir> --script bench --out-dir <dir> --max-seconds 900 -- -goos linux -goarch amd64   # the same, from the analyzer's output
unshare -rn timeout 180 bin/yggdra view <file>.jsonl --script smoke --out-dir <dir>               # in a network namespace, where only a loopback device exists
timeout 180 bin/yggdra open <dir> --frames 60 --screenshot <file>.png -- -goos linux -goarch amd64   # draws 60 frames and writes the last one
timeout 180 bin/yggdra open <dir> --frames 300 --view 3d -- -goos linux -goarch amd64              # the frame time of the 3D view
env XDG_SESSION_TYPE=x11 timeout 180 bin/yggdra view <file>.jsonl --script tour --out-dir <dir>   # on X11
```

- The flags, the scripts, and what each checks are in [core.md](core.md#scripted-runs). `pick` and `tour` need an imports edge between two module packages, and `calls` and `bench` need a declaration of the module that makes a calls edge, as `fixtures/snapshots/golden/calls.jsonl` and the real snapshots have.
- `bench` prints `yggdra: bench ...` lines on stderr, ahead of the usual last line: `layout` (2), `action` (18), `state` (15), and `search` (5), each as [core.md](core.md#scripted-runs) says, and writes the screenshots `bench-<nn>-<state>-<2d|3d>.png`. Their numbers (frame times by part of the frame, the times of the changes and of the search, and of the layout) are evidence that depends on the machine and on its load, taken by the one run that you made: they are not checks, no test compares them with a bound, and a run made while the machine is busy shows it. Read `boxes`, `lines`, and `labels` of a state line by position: the first is how many the last frame drew, the second the time of that part. It draws about a thousand frames (1,040 on the calls fixture, 1,034 on x/tools, and 1,046 on the Go distribution's `std`), and the states with every box expanded are the slowest of them, so a real snapshot takes longer than a fixture, and a slow or a busy machine takes longer again: the commands give it `--max-seconds 900` under `timeout 1200`, and the default of 60 seconds is for the other scripts.
- `unshare -rn` runs a command in a network namespace that holds a loopback device only. `view` opens its window there too, because the sockets of the Wayland compositor and of XWayland are files, which a network namespace does not hide, so it shows that viewing a snapshot needs no network. `scan` of a real module runs inside it as well and writes the same file, because the analyzer uses no network (the module cache has to hold every dependency).
- `--frames` and `--script` runs ignore the keyboard and the mouse, use a fixed frame time, and do not ask for vsync. They open a window on the desktop for a few seconds. Wrap every such run in `timeout`.
- Save the standard output and the standard error of a run together (`> <name>.log 2>&1`), because raylib logs to standard output. A run that opened a window writes `yggdra: frames=<n> mean_frame_ms=<x>` as the last line of its standard error. In the saved log, raylib's own last lines, such as `INFO: Window closed successfully`, can come after it, because raylib's standard output reaches the file when the program exits. `grep -h -E 'WARNING|ERROR' <name>.log` finds nothing on X11, and on Wayland only the lines of GLFW error 65548 ([raylib Under Nix](#raylib-under-nix)). A run whose GPU gives no vertex array for the faces of the boxes logs the `WARNING` line `the faces cannot be kept on the GPU, and are drawn one by one` on either platform, each time it makes the faces again, which is when the view state, the meaning, or the number of shown boxes changes (the key that [core.md](core.md#views) gives), not once, and it draws the same picture more slowly.
- Read the screenshots. A script's checks say that the program did what it should, and only the screenshot shows what a user sees.

### Version

The file `VERSION` at the repository root is the single source of the release's number: one line, `0.1.0` now. While the contract is at `schema_version` 0, the number is of the 0.x series ([contract.md](contract.md#snapshots-kept-outside-the-repository)).

- `yggdra` takes the number from `VERSION` when it is compiled (`#load` in `core/yggdra/version.odin`), so no copy of it exists in Odin source.
- The Go analyzer writes the number as `analyzer.version` in the header of every snapshot. `go:embed` cannot reach a file outside the analyzer's module, so `analyzerVersion` in `plugins/go-analyzer/main.go` is a copy, and `TestVersionMatchesRepository` fails when it differs from `VERSION`.
- The Nix package takes its version from `VERSION` too (`builtins.readFile`), and the `package` check compares what the built programs print with it.
- Both numbers are fixed by the source: no build flag, build time, or git state changes them, and a plain `go build` and `odin build` give the right one.

To change the version:

1. Edit `VERSION` and the constant `analyzerVersion` in `plugins/go-analyzer/main.go`.
2. Run `go test -run TestGolden -update .` in `plugins/go-analyzer`. It changes line 1 of the six golden snapshots and nothing else.
3. Review the golden diff: `git diff fixtures/snapshots/golden` shows only `analyzer.version` on line 1 of each file.
4. Run the full check ([Full Check](#full-check)). `core/view` compares the analyzer shown by the snapshot panel with `VERSION`, so it needs no edit. `fixtures/snapshots/valid` and `invalid` keep their own arbitrary analyzer versions, and the header that `stream_test.go` builds itself stays as it is.
5. The Example of [contract.md](contract.md#example) and `fixtures/snapshots/valid/contract-example.jsonl` are the same text, byte for byte, and its header names the analyzer version. A version change either leaves both at the old number or changes both together, never one. To check it, copy the lines of the Example's fenced `jsonl` block (the only one in the file) into a file and run `cmp` on it and the fixture. The tests of the reader do not depend on the number, because the files of `valid/` carry arbitrary ones.

### Dear ImGui

- Dear ImGui and its Odin bindings are vendored copies in `third_party/`. [third_party/README.md](../third_party/README.md) says where they come from, which files are kept, and what was changed. `core/ui` and `core/yggdra` import the bindings with the relative path `../../third_party/odin-imgui`.
- The bindings link a static library, which is built from the vendored sources and is not in git. Run `sh third_party/build-imgui.sh` once after a fresh clone, and again after any change under `third_party/imgui` or `third_party/odin-imgui`. It takes about half a minute, needs only the shell's `g++` and `ar`, runs from any directory, and writes `third_party/odin-imgui/imgui_linux_x64.a`, which `.gitignore` ignores. Without the library, building `yggdra` fails at the link step.
- `imgui.odin` links `system:stdc++`, not `system:c++` as upstream does. The dev shell has no libc++, and the library is built with `g++` against libstdc++. This is the one change to a vendored file.
- At start, `ui_init` creates the Dear ImGui context, switches off its `imgui.ini` and `imgui_log.txt` files, so that nothing is written to the working directory, calls `imgui.CHECKVERSION()`, and logs `imgui: 1.93.0 layout check passed`. A mismatch between the bindings and the library stops the program before that line. At shutdown, the program logs `imgui: textures created=<n> updates=<n> destroyed=<n>`.
- The backend is [imgui_impl_raylib.odin](../core/ui/imgui_impl_raylib.odin), ported from the spike's [backend](../spikes/phase1-viewer/imgui_impl_raylib.odin). It takes the frame's `Input_Frame`, so a script drives it like the mouse and keyboard, and it draws through the `rlgl` procedures declared in [rlgl.odin](../core/renderer/rlgl.odin) and answers Dear ImGui's texture requests with raylib textures.
- The backend ends with `rlSetTexture(rlGetTextureIdDefault())`, which gives rlgl's state back as raylib's own shapes expect it. The backend draws with the font atlas as the batch's texture, and `rlSetTexture(0)` does not undo that. Without the call, the first draw call of the next frame keeps the atlas, and a cube or a line that raylib draws without a texture of its own samples it at the texture coordinate that the last Dear ImGui vertex left behind. A snapshot's boxes then came out transparent whenever that coordinate was on a transparent texel (checked: with the call removed, setting the coordinate to the atlas's white pixel made them opaque, and raylib's shapes rectangle did not). This is the one fix of rlgl state that the backend needs (fragility criterion F6 of [initial-plan.md §9](initial-plan.md#9-implementation-sequence)).
- Each frame goes: input, Dear ImGui's new frame, the panels, `imgui.Render`, the camera, hover and click, the 3D scene, the labels, the Dear ImGui draw, the screenshot, `EndDrawing`. So the screenshots show the panels.
- While Dear ImGui wants the mouse (the pointer is over a panel, or a click started there), the camera ignores the mouse. While it wants the keyboard (the search input is active), the camera ignores keys. In the search input, Escape returns the text to its value when the input became active and ends the editing, and Enter ends the editing and keeps the text. Neither reaches the program, and Escape never closes it.

## Shell Scripts

```bash
find . -name '.?*' -prune -o -name '*.sh' -type f -exec shellcheck {} +   # from the repository root, inside the dev shell
```

- This runs shellcheck on every `*.sh` file of the repository: the installer `install.sh` at the repository root, the scripts of `tools/` and `nix/`, `third_party/build-imgui.sh`, and the fake analyzers in `core/plugin/testdata`. It skips hidden files and directories, which hold git's files and, in a checkout that has them, other worktrees with their own copies of the scripts (such as `.claude/worktrees/`).
- Every script starts with `#!/bin/sh`, so shellcheck checks it as a POSIX shell script. It runs with its default options, so a finding of any level fails, `info` and `style` too. A finding is fixed in the script or, when it is wrong, silenced with a `# shellcheck disable=<code>` comment that says why.
- Shell code that is not in a `*.sh` file is not checked: the `run` steps of the workflows. The two scripts of the Nix package, `nix/check-package.sh` and `nix/check-raylib-binding.sh`, are `*.sh` files and are checked.

## User Guide

The user guide, [docs/guide](guide/en/index.md), is for a person who uses yggdra, not one who develops it: the commands, the viewer window, the panels, how to read the results, and common tasks. It is in English and in Japanese, and it describes the behavior of the release in `VERSION`, with every statement checked against the code or a run. Developer facts stay in the documents that [AGENTS.md](../AGENTS.md) lists, and the guide links to a few of them.

- The pages are `docs/guide/en/*.md` and `docs/guide/ja/*.md`, page for page with the same six file names: `index`, `commands`, `viewer`, `panels`, `analysis`, and `workflows`. The screenshots are `docs/guide/images/*.png`, shared by both languages, because the viewer's text is English only.
- English is the source and Japanese is its translation, line for line. A change to anything a user sees (a command, a flag, a message, an input, a panel, a label, a color) changes both languages of the guide in the same change, and the images when the look changes.
- In both languages, the labels of the window and the lines that the program prints stay in English, in code spans or fenced blocks, exactly as the program draws or prints them. The fenced blocks are identical in the two languages, so the Japanese explanation of a command goes in the prose around a block, never into the block.
- Each page is a Markdown file that both github.com and the guide's site ([The Site](#the-site), built by Hugo with its Markdown renderer goldmark) render, so the pages follow these rules:
  - A link from a page to a page or an image is relative (`viewer.md`, `../images/overview-2d.png`): github.com follows it as it is, and the site's link hook turns a `.md` target into the page's address. A link never carries a `#fragment`, because github.com and Hugo each make the anchors of a page and nothing checks that they agree, least of all for a Japanese heading. Every other link is absolute, such as `https://github.com/shutx-net/yggdra/blob/main/README.md#install`. The pages refer to a section of a guide page by its name, without a link.
  - No `{{` anywhere, code included, because `{{<` and `{{%` start a Hugo shortcode, which Hugo reads in a code span and a fenced block too (a fenced `{{< foo >}}` failed the build on 2026-12-07).
  - No raw HTML: a placeholder such as `<dir>` or `<ID>` appears only in a code span or a fenced block, because outside them it is read as an HTML tag and disappears. Hugo also warns about it, which fails the build.
  - `--` appears only in code, because Hugo's typographer turns it into a dash, in Japanese text too. A table's delimiter row, such as `| --- | --- |`, is the one exception. The typographer also makes straight quotes curly and `...` an ellipsis, which the guide accepts.
  - A heading, the first item of a list, the first row of a table, and an opening fence each follow a blank line, and a closing fence is followed by one.
  - A fenced block starts and ends at column 0 and never sits inside a list item. A list of steps puts its commands in a block after the list.
  - The two rules above came from kramdown, the renderer of the guide's first site, which disagreed with github.com about what interrupts a paragraph and how an indented fence nests. github.com and goldmark, both CommonMark, agree on those cases (checked on 2026-12-07 with GitHub's Markdown API and Hugo 0.170.0), and the guide keeps the rules as its style.
  - No reference-style link (`[x]: url`).
  - The guide's rules that no script checks: no `|` inside a table cell, fenced blocks only as `bash` or `text` and with no comment in them, no `**` bold next to full-width punctuation (GitHub can fail to render it), and the Japanese is natural, polite (です・ます) Japanese for users.

### The Guide Check

```bash
sh tools/guide-check.sh                    # the guide of this repository
sh tools/guide-check.sh <guide directory>  # a copy of it, with this repository's files for the links into it
```

- It needs only POSIX `sh` and POSIX utilities, with no Nix tool, no git, and no network. Its awk is POSIX awk only, so that it runs with gawk, mawk (Ubuntu's `awk`), and busybox, and under dash. It writes only to a temporary directory that it removes. `tools/check.sh` runs it as the step `guide-check`, so [CI](#ci) does too.
- It reports every problem, as `guide-check.sh: <file>[:<line>]: rule <id>: <problem>`, with `<file>` relative to the guide directory, and ends with `guide-check.sh: ok` and status 0, or `guide-check.sh: <n> problem(s)` and status 1. The rules, by `<id>`:
  - 1: `en/` and `ja/` hold the same `*.md` names, and neither has a subdirectory.
  - 2 to 5, for each pair of pages: the sequences of heading levels (2), the fenced blocks, info strings included, byte for byte (3), the image targets (4), and the multiset of link targets outside code (5) are equal, once `../en/` and `../ja/` count as one. Only the first difference of rules 2 to 4 is reported.
  - 6: each page links to its counterpart, `../ja/<name>` from English and `../en/<name>` from Japanese. The guide puts the link on the third line.
  - 7, for every `*.md` file under the guide directory: (a) a relative target has no fragment, is not absolute, and resolves to an existing file inside the guide directory; (b) a link to `https://github.com/shutx-net/yggdra/blob/main/<path>` or `.../tree/main/<path>` names an existing path of the repository, and a fragment on a `.md` file is the GitHub anchor of one of its headings outside fenced blocks (letters in lowercase, spaces turned into `-`, punctuation removed, a repeated one with `-1`, `-2`, and so on); any other `http` or `https` link is not checked; (d) no `{{`; (e) outside code, no `<` before a letter, `/`, or `!`, and no `--` apart from a table's delimiter row; (f) the blank lines around a heading, a list, a table, and a fence; (g) no reference-style link; (h) no indented fence.
  - 8: every file of `images/` is a `.png` that some page references. A missing image is rule 7a.
- The repository root, which the links into the repository are checked against, is the one of the script, so a copy of the guide can be checked, and broken on purpose, without touching the repository. It does not check a spelling, an external URL, or that the Japanese says what the English says: read the two pages side by side.

### The Site

```bash
sh tools/guide-build.sh <destination>                  # builds the site and checks it; inside the dev shell
hugo server --source docs/guide --renderToMemory       # previews it at http://localhost:1313/yggdra/; inside the dev shell
```

- Hugo builds the site from `docs/guide` with the theme Hextra, a copy of which is in `third_party/hextra` ([third_party/README.md](../third_party/README.md#hextra) has its version, the files kept, and how to update it). The theme gives the pages their look: a sidebar with the pages of the language, a table of contents with the link "Edit this page on GitHub", links to the previous and next page, a language switch, a switch between light and dark colors, code colored by Chroma with a copy button, and a layout for a narrow window. Its texts come in both languages from the theme. `docs/guide` holds the configuration `hugo.toml`, a link hook and a heading hook that replace the theme's (`layouts/_markup/`), a partial that replaces the theme's icons (`layouts/_partials/favicons.html`), and the additions to the theme's stylesheet (`assets/css/custom.css`). The theme's search is off, the theme's own icons and logo are not used, and `hugo.toml` lets the build fetch nothing (`security.http`), so the build needs no network, and the pages load nothing from another host.
- The addresses are those of the guide's first site, which Jekyll built. The guide's own `index.md`, which chooses a language, is the root (`/yggdra/`). Each language's `index.md` is its home page (`/yggdra/en/`, `/yggdra/ja/`). Every other page is `<language>/<name>.html` (`uglyURLs`), and the screenshots are `images/<name>.png`. The mounts of `hugo.toml` make `en/` and `ja/` the content of their language and give each `index.md` the name `_index.md` that Hugo gives a home page; a cascade puts the chooser, a page of the English site, at the root, and keeps it out of the lists of pages, so it is in neither the sidebar nor the links to the previous and next page. `<html lang>` is the language of the page, and `en` on the root.
- A page has no front matter, so github.com shows the Markdown as it is. What the theme reads from front matter, `hugo.toml` gives in cascades: the title of each page, which is its first heading, and its weight, the order of the sidebar, which is that of the list of pages on each home page. A new page, or a changed first heading, changes `hugo.toml` too, and `tools/guide-build.sh` fails until they agree. The cascades also give the theme's layout of documentation to every page but the chooser, the edit links of the three pages that the mounts rename, and each language's description to its pages, because a page's description would otherwise be its first lines.
- The theme shows a page's title above the page, so the heading hook leaves out the page's own first heading, and makes every other heading as the theme does, with a link to itself. The chooser has no title, and keeps its heading. The link hook turns a link to a `.md` file into the page's address (`viewer.md` into `viewer.html`, an `index.md` into its directory) and leaves every other link alone. The theme's own hook would leave a link into the other language as a link to a `.md` file, because it looks the target up among the pages of the page's language. The link hook also marks a link into the other language with `hreflang`, and the stylesheet hides the line below a page's title when it holds such a link: the line that links to the contents and to the other language for a reader on github.com, which the sidebar and the language switch replace on a window wide enough for the sidebar. A narrow window keeps the line, because its pages and its language switch are behind the menu button.
- The site also carries the theme's license, at `licenses/hextra.txt`, because it carries the theme's stylesheet and scripts.
- `tools/guide-build.sh` runs `hugo build` with `--noBuildLock` and its cache in a temporary directory, so it writes nothing but `<destination>`, which must be missing or an empty directory. A warning of Hugo fails it (`--panicOnWarning`), such as raw HTML that a page would lose, a setting that the Hugo of a lock update deprecates, or two pages with one address (`--printPathWarnings`). It then checks what it built: the root and every page of the two languages are there, each with its `<html lang>`, one `<h1>` that is the first heading of its Markdown file, and its link that edits that file; each page links to its counterpart in the other language, and the root to both home pages; every `href` and `src` that stays on the site names a file of it; and no page loads a script, a stylesheet, an image, or an icon from another host (the `src` of an element, or the `href` of a `<link>` other than `canonical` and `alternate`). It ends with `guide-build.sh: ok (...)`, or with one line per problem and status 1. `tools/check.sh` runs it as the step `guide-build`, and [the Pages workflow](#the-pages-workflow) publishes what it builds.
- The preview rebuilds the site on every change of `docs/guide`. Without `--renderToMemory`, `hugo server` and `hugo build` write `docs/guide/public`, which `.gitignore` ignores. The preview runs in Hugo's development environment, where the theme links its stylesheets one by one instead of as one file.
- What was checked on 2026-12-07 beyond the script: `guide-build.sh` passed with the network cut off (`unshare -rn`), `security.http` refused a `resources.GetRemote` that a test partial made, and screenshots in headless Chrome of pages of both languages in light and dark colors, showed the sidebar, the table of contents, one title, and no line of links below it, and a window 420 pixels wide showed the line of links and the menu button. A `bash` block of plain commands has few colors, because Chroma colors only the tokens that its lexer knows, such as strings and `$(`.

### Publishing the Guide

The guide is published at https://shutx-net.github.io/yggdra/, with the English pages at `/yggdra/en/` and the Japanese ones at `/yggdra/ja/`, by [The Pages Workflow](#the-pages-workflow). Pages is enabled with the source `GitHub Actions`: the project owner ran the first command below on 2026-12-07, which returned the `html_url` above and `build_type` `workflow`. The commands are those of a repository that needs the setting again:

```bash
gh api -X POST repos/shutx-net/yggdra/pages -f build_type=workflow   # creates the site
gh api -X PUT repos/shutx-net/yggdra/pages -f build_type=workflow    # when a site exists
gh workflow run pages.yml --ref main                                 # the first deployment, or a new one
gh api repos/shutx-net/yggdra/pages                                  # checks it
```

- The first push to `main` that contains `pages.yml` deploys at once. Without the setting, the deploy job fails, and `gh workflow run pages.yml --ref main` deploys after it is made. When the `github-pages` environment refuses the deployment, allow `main` in the environment's settings.
- The `pages` run of a pull request uploads the site that it built and would publish. Its artifact can be downloaded with `gh run download <run id> -n github-pages` and unpacked with `tar -xf artifact.tar` to read the HTML.

### Images

```bash
sh tools/guide-images.sh   # from any directory; needs bin/yggdra (Build) and an X11 or Wayland desktop
```

- It runs the scripted runs `tour` on `fixtures/snapshots/golden/basic.jsonl` and `calls` on `fixtures/snapshots/golden/calls.jsonl`, and copies seven of their frames to `docs/guide/images`: `overview-2d.png`, `overview-3d.png`, `selected-3d.png`, `details-sites.png`, and `snapshot-tab.png` from the frames `60-overview-2d`, `61-overview-3d`, `63-subject-3d`, `65-details-entry-open`, and `66-snapshot-tab` of `tour`; `calls-declaration.png` and `aggregated-sites.png` from the frames `74-subject` and `79-aggregated-sites` of `calls`. It writes nothing else in the repository, and leaves other files in `docs/guide/images` alone.
- It opens a window for a few seconds, so neither `tools/check.sh` nor CI runs it. The text of the guide describes what the pictures show.
- The bytes of a frame depend on the GPU and the driver. Run it again only when the look of the viewer changes, read every image before committing it, and change the text that the pictures bear on in the same change. The images are documentation: commit them.

## Full Check

```bash
sh tools/check.sh                  # from any directory, inside the dev shell
nix develop -c sh tools/check.sh   # from the repository root, outside the dev shell
```

`tools/check.sh` runs every check of this document that needs neither a display nor anything outside the repository and the Go module proxy, and exits with status 1 when any of them fails. It is the one list of what the full check runs, and [CI](#ci) runs it for every pull request and every push to `main`. The sections above give each command for running it alone.

- It runs these steps in this order: `gofmt`, `go-vet`, `staticcheck`, `go-test`, and `go-mod-tidy` (`gofmt -l`, `go vet`, `staticcheck`, `go test -count=1`, and `go mod tidy -diff` of the [Go analyzer](#go-analyzer)); `build-imgui`, `go-build`, and `odin-build` (the commands of [Build](#build) in their order); `test-list` (below); `odin-test-<package>`, with the package's path, for each of the eight packages of [Test](#test); `odin-test-core/plugin-analyzer` and `odin-test-core/yggdra-analyzer` (the two `YGGDRA_ANALYZER` runs, with the `bin/go-analyzer` that `go-build` wrote); `odinfmt` (the loop of [Format](#format)); `shellcheck` (the command of [Shell Scripts](#shell-scripts)); `guide-check` (`sh tools/guide-check.sh`, [User Guide](#user-guide)); `guide-build` (`sh tools/guide-build.sh` into the temporary directory, [The Site](#the-site)); and `install-test` (`sh tools/install-test.sh`, [The Install Script](#the-install-script)).
- Three problems that the commands above only print fail the check: a file that `gofmt -l` lists, a file that the format loop lists, and a leak or a bad free in an Odin test. The script passes `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` to every `odin test`. It also passes `-out:` with a temporary directory, so a failed test run leaves no executable in the tree.
- `test-list` fails when a directory under `core/` or `tools/` holds a `_test.odin` file and is not in the script's list of packages, because the tests of such a package would never run. A package that gets tests is added to the script and to [Test](#test) in the same change. For the same reason, `shellcheck` fails when it finds no script.
- It keeps going after a failure. For each step it prints `check.sh: == <step>`, then `check.sh: ok <step> (<n>s)` or `check.sh: FAILED <step> (<n>s)`. The last line is `check.sh: all checks passed`, or `check.sh: failed:` followed by every failed step. A step that needs a failed one fails too, like the tests after a failed build.
- Outside the dev shell it stops before the first step with `check.sh: <tool> not found; run this inside the dev shell: nix develop -c sh tools/check.sh`, naming the first of `go`, `gofmt`, `staticcheck`, `odin`, `odinfmt`, `g++`, `shellcheck`, and `hugo` that is missing, or with `check.sh: YGGDRA_OLDER_GO is not set; ...` when the [older Go](#go-analyzer) is missing, because without it the tests of the analyzer with that release would pass by being skipped. Its first line names the versions of Go, Odin, and the older Go.
- It writes what Build writes (`bin/go-analyzer`, `bin/yggdra`, and the Dear ImGui library, which `.gitignore` ignores) and everything else to a temporary directory that it removes. It needs no git, so it runs in a copy made by `git archive` too.
- It uses the network only as [Go Analyzer](#go-analyzer) says: the module proxy, for the analyzer's dependencies and for `go-cmp`, which `go mod tidy -diff` needs.
- It takes about a minute when the dev shell is already in the Nix store, and the Dear ImGui build is about half of that.
- It does not run the windowed commands of [Run](#run) and [Scripted Runs](#scripted-runs), which need a display ([Running Without a Display](#running-without-a-display) is not used); the `YGGDRA_REAL_SNAPSHOTS` variants of [Test](#test), because the snapshots are not in the repository; the [viewer spike](#viewer-spike), which is kept as a record; the [release](#release) build, which needs the release shell and takes its own time; `nix fmt` and `nix flake check --all-systems`, which run after a change of the flake ([Tool Versions](#tool-versions)); the second one is not part of the script, but [CI](#the-check-workflow) runs it as a second step; a lint of the shell code that is not in a `*.sh` file ([Shell Scripts](#shell-scripts)); the screenshots of the user guide ([Images](#images)), which need a display; or any check of the Markdown files other than the user guide, whose pages, links, and images `guide-check` checks ([The Check](#the-guide-check)).
- A change to a command above that the script also runs changes the script in the same change, and a change to the script changes this section.

### CI

Three workflows run on GitHub Actions. [.github/workflows/check.yml](../.github/workflows/check.yml) (`check`) runs the full check and then the flake checks. [.github/workflows/tarball.yml](../.github/workflows/tarball.yml) (`tarball`) builds the release tarball and checks it on a distribution without Nix ([The Tarball Workflow](#the-tarball-workflow)). These two run for every pull request and every push to `main`. [.github/workflows/pages.yml](../.github/workflows/pages.yml) (`pages`) builds the user guide for a pull request or a push that changes it, and deploys it from `main` ([The Pages Workflow](#the-pages-workflow)). They are the repository's own CI, not the analysis in CI that [initial-plan.md](initial-plan.md) plans for Phase 6.

#### The Check Workflow

On an `ubuntu-24.04` runner, after `actions/checkout` and `cachix/install-nix-action`, `check.yml` runs two steps. The first is `nix develop -c sh tools/check.sh`. The second, `nix flake check --all-systems -L`, runs also when the first failed (`if: ${{ !cancelled() }}`), so that one run shows both.

- The runner gets the dev shell from cache.nixos.org, about 750 MiB to download and 3 GiB unpacked, and builds nothing. Nothing is cached between runs: not the Nix store, not the Go module cache, and not the Go build cache.
- The runner has no display and no GPU, which the full check does not need. Its `/bin/sh`, with which the tests of `core/plugin` and `core/yggdra` run their fake analyzers, is dash rather than bash. Those tests passed when run with dash from the pinned nixpkgs.
- The workflow's token can only read the repository (`permissions: contents: read`), and the checkout keeps no credentials (`persist-credentials: false`). The workflow runs on `pull_request`, never on `pull_request_target`, so a pull request from a fork runs without secrets.
- A new push to a pull request cancels the check that is still running for it. Every push to `main` is checked. A run stops after 30 minutes.
- Each action is pinned to the full SHA of the commit of a release tag, with the tag in a comment. To move to another release, `gh api repos/<owner>/<repo>/git/ref/tags/<tag>` gives the tag's object. When its type is `tag`, `gh api repos/<owner>/<repo>/git/tags/<sha>` gives the commit. Change the SHA and the comment together.
- `cachix/install-nix-action` installs the Nix version that it pins (2.36.0 for v32.1.0), which can differ from the Nix of a local machine.
- The second step builds the Nix package and runs its checks (`raylib-binding` and `package`, [Nix Package](#nix-package)) from the runner's empty store, so a stale `vendorHash` fails there. It builds the package from source (Dear ImGui and the analyzer; Odin, Go, and raylib come from cache.nixos.org), within the job's 30-minute timeout, which is unchanged. The step has not run on a runner yet, so its time is not known; the first pull request that carries it shows it. It does not check `nix fmt`.
- Apart from the flake checks, `check.yml` runs nothing but the full check, so what the full check does not run (the bullet above that begins "It does not run") is not run in CI either, apart from the release build and the check of the tarball, which `tarball.yml` runs. No workflow runs `nix fmt` or any check of a Markdown file other than the user guide, which the `guide-check` step of the full check covers. Run them by hand when they apply.
- All three workflows use the same pin of `actions/checkout`; `check.yml` and `tarball.yml` also use the same pin of `cachix/install-nix-action`, and the same permissions, concurrency rule, and Nix options. Change the shared pins of the files together.

#### The Tarball Workflow

`tarball.yml` has one job on `ubuntu-24.04` with a timeout of 45 minutes. The build and the check are in one job because passing the tarball to a second job would need an upload, and nothing is uploaded: the workflow has no `actions/upload-artifact`, no release, no tag, and no cache of the tarball, and its token can only read the repository. Its steps are:

1. `actions/checkout` and `cachix/install-nix-action`, pinned as in `check.yml`.
2. `nix develop .#release -c sh tools/release.sh`: the command of [Release](#release). The runner needs the release shell and the source archives from cache.nixos.org, and the Go module proxy.
3. The official `go1.27.3.linux-amd64.tar.gz` from https://go.dev/dl/, into `$RUNNER_TEMP`: downloaded, compared with the SHA-256 that the workflow states (`GO_SHA256`), and unpacked.
4. A comparison of `go env GOVERSION` of that Go with that of the release shell. The step fails when they differ. This is a rule, not a courtesy: the golden snapshot that the check compares byte for byte records the Go release (`context.go_version`), and the analyzer that the tarball holds reports the release of the Go that built it.
5. `docker run --rm` of the AlmaLinux 8 image, with the checkout mounted read-only at `/src` and the unpacked Go read-only at `/opt/go`. In the container, as root: it stops when `nix` is a command or `/nix` exists; it installs with `dnf` the packages `tar`, `gzip`, `diffutils`, `xorg-x11-server-Xvfb`, `mesa-dri-drivers`, `mesa-libGL`, `libglvnd-glx`, `libX11`, `libXrandr`, `libXinerama`, `libXcursor`, and `libXi`; and runs `PATH=/opt/go/bin:$PATH sh /src/tools/release-check.sh /src/dist/yggdra-<VERSION>-linux-x86_64.tar.gz`, with `<VERSION>` read from `VERSION` of the checkout.

Each step of the container script prints a line that starts with `container:` or `release-check.sh:` and the output of `dnf` goes to a file that is shown only when it fails, so that a failed run can be read from its log. The log of a good run shows the container's glibc (2.28), `ok` for every step of [`tools/release-check.sh`](#checks-without-nix), and the renderer of Mesa (`llvmpipe`).

The pins, and how to move them:

- **The image.** `IMAGE` is `docker.io/library/almalinux@sha256:768bedc3...`, the digest of the index of `almalinux:8` (all architectures; Docker picks the amd64 image of it) of 2026-12-06, AlmaLinux 8.10. `nix run --inputs-from . nixpkgs#skopeo -- inspect docker://docker.io/library/almalinux:8` prints it as `Digest`, and it is the SHA-256 of the output of the same command with `--raw`. The image is pinned, so a new build of `almalinux:8` does not reach CI until someone changes the digest. The packages that `dnf` installs are not pinned: they come from the AlmaLinux 8 repositories on the day of the run (Mesa 23.1.4 with LLVM 17.0.6 and Xvfb 1.20.11 on 2026-12-06).
- **Go.** `GO_VERSION` and `GO_SHA256` name the official release archive. https://go.dev/dl/?mode=json&include=all lists every file with its `sha256`; take the entry of `go<version>.linux-amd64.tar.gz` and check the value against the file that you download. A lock update that moves the flake's Go (`nix flake update`) changes `go env GOVERSION` of the release shell, and the comparison step then fails until the two values follow it. Change them together with the golden snapshots ([Version](#version) describes the golden update).

What it covers, and what it does not:

- It runs the tarball on glibc 2.28, the floor of the release, on a system that has no Nix: the libraries that `yggdra` loads at start, `version` of both programs, the install and uninstall of the tarball with [install.sh](#the-install-script), `scan` of `fixtures/go/calls` against `fixtures/snapshots/golden/calls.jsonl`, `open` and `view` with `--script calls` in a window, and the refusal of a newer `go` command.
- The window is X11 through Xvfb, drawn by Mesa's software renderer (`llvmpipe`, OpenGL 4.5). Wayland and a GPU driver are not covered: the container has no Wayland libraries, and the checks of the screenshots say only that they exist and are not empty, not that they are right.
- It runs on the x86-64 hardware of the runner, so it shows that the tarball runs there, not that it runs on an x86-64-v2 CPU that lacks AVX. [Checks of the Programs](#checks-of-the-programs) covers the floor.
- The docker run needs Docker, which the runner has and this development machine does not. The same steps ran on this machine on 2026-12-06 in the unpacked layer of the pinned image, with `bwrap` as uid 0 of a user namespace and with `/src` and `/opt/go` mounted the same way: `dnf` installed the packages, and `tools/release-check.sh` passed. That is a rehearsal of the container script, not a run of the workflow.

#### The Pages Workflow

`pages.yml` builds the user guide ([User Guide](#user-guide)) as a site and deploys it. It runs for a `pull_request` and for a `push` to `main` only when the change touches `docs/guide/**`, `third_party/hextra/**` (the theme), `tools/guide-check.sh`, `tools/guide-build.sh`, `flake.lock` (which pins Hugo), or the workflow itself (the `paths` filter), and for a `workflow_dispatch`. Its token can only read the repository, and the checkout keeps no credentials.

- The `build` job (`ubuntu-24.04`, 10 minutes) runs `sh tools/guide-check.sh` with the runner's dash and mawk before it installs anything, installs Nix with `cachix/install-nix-action`, builds the site with `nix shell --inputs-from . nixpkgs#hugo -c sh tools/guide-build.sh _site` ([The Site](#the-site)), and uploads it with `actions/upload-pages-artifact` on every run, with a retention of 1 day. `--inputs-from .` takes nixpkgs from `flake.lock`, so the Hugo is the dev shell's, without the rest of the dev shell. On a pull request the artifact lets the rendered site be read before the merge; nothing is deployed.
- The `deploy` job needs `build` and runs only for a push to `main` or a manual run on `main` (`github.event_name != 'pull_request' && github.ref == 'refs/heads/main'`). It is the only job with `pages: write` and `id-token: write`, and it deploys to the `github-pages` environment with `actions/deploy-pages`. A pull request, a fork's too, can never deploy.
- There is no `actions/configure-pages`: it fails while Pages is not enabled, and the site gets its address from `baseURL` in `docs/guide/hugo.toml`, which also keeps the links to the stylesheet right in a pull-request build.
- The concurrency group is the workflow and the pull request number, or the ref, and only a pull request's run is cancelled by a newer one, so a deployment on `main` is never cancelled halfway.
- The pins are as in [the check workflow](#the-check-workflow): `actions/checkout` (v7.0.1) and `cachix/install-nix-action` (v32.1.0), the pins of the check workflow, `actions/upload-pages-artifact` (v5.0.0), and `actions/deploy-pages` (v5.0.1).
- Unlike the other two workflows, this one needs a repository setting: Pages with the source `GitHub Actions` ([Publishing the Guide](#publishing-the-guide)).

## Release

```bash
nix develop .#release -c sh tools/release.sh   # from any directory in the repository
```

This builds `dist/yggdra-<VERSION>-linux-x86_64.tar.gz` and `dist/yggdra-<VERSION>-linux-x86_64.tar.gz.sha256` from the committed tree and prints their path and checksum. `<VERSION>` is the file [VERSION](#version). `.gitignore` ignores `dist/`. The command publishes nothing: [Publishing](#publishing) is a separate step.

It needs Nix and the network on a first run, as [Build](#build) does. The release shell comes from the Nix cache, and so do the source archives that its `YGGDRA_*` variables name: raylib, Odin (151 MiB, for its license), Go, zig, and glibc (for their license texts). The Go module proxy gives the analyzer's modules. Later runs need nothing but the store and the module cache. The release shell is the second dev shell of `flake.nix`, for `x86_64-linux` only. It holds the same Go and Odin as the default shell, and zig, `wayland-scanner`, `make`, binutils, and git. The package of the flake is a different build, for Nix and NixOS users ([Nix Package](#nix-package)).

[CI](#the-tarball-workflow) builds the tarball with this command for every pull request and checks it on a distribution without Nix with [tools/release-check.sh](#checks-without-nix) ([.github/workflows/tarball.yml](../.github/workflows/tarball.yml)); it uploads nothing.

It stops at the first step that fails, with the log of that step. The checks of the finished programs run every rule before they fail, so that one run shows every problem. Outside the release shell it stops at once with a line naming the first missing tool or variable.

### What It Does

1. It warns, and goes on, when tracked files differ from `HEAD`: the tarball is built from `git archive HEAD`, unpacked into a temporary directory that the script removes on every way out, so that those changes are not in it. It writes nothing into the working tree except `dist/`, and it needs no root. It keeps zig's cache in the temporary directory too, so zig writes nothing into the home directory. The Go tool uses its module cache and build cache as usual.
2. It writes wrapper scripts for `zig cc`, `zig c++`, and `zig ar`. `zig cc` is the C and C++ compiler and the linker, with `-target x86_64-linux-gnu.2.28 -mcpu=x86_64_v2`.
3. It builds Dear ImGui with `third_party/build-imgui.sh` of the unpacked tree (`CXX` and `AR` name the wrappers), so the library of the dev build is not touched.
4. It copies raylib's source from the Nix store (`pkgs.raylib.src`, the raylib 6.2 that the dev shell links) and builds it with raylib's own Makefile: `PLATFORM=PLATFORM_DESKTOP_GLFW`, `GLFW_LINUX_ENABLE_X11=TRUE`, `GLFW_LINUX_ENABLE_WAYLAND=TRUE`, `RAYLIB_LIBTYPE=STATIC`, and `RAYLIB_MODULE_AUDIO=FALSE`. The headers of Xlib and Wayland come from `YGGDRA_RELEASE_INCLUDE`. Before the build it compares the third-party files of raylib's sources with [tools/release-notices](#notices), and after it checks what the compiler read.
5. It builds Odin's objects with `odin build core/yggdra -build-mode:obj -vet -strict-style -microarch:x86-64-v2`, and links all of them with the Dear ImGui archive, `libraylib.a`, and `-lm -ldl -lpthread -lrt` through `zig cc`.
6. It builds the analyzer in `plugins/go-analyzer`: `CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1 GOFLAGS= GOEXPERIMENT= go build -trimpath -buildvcs=false`. The variables that change the binary are set for the command, so the caller's Go environment cannot reach it: `GOAMD64=v1` is Go's default and is within the x86-64-v2 floor.
7. It checks the two programs ([Checks](#checks-of-the-programs)).
8. It writes the notices ([Notices](#notices)), the files of the tarball, and the tarball.

The tarball holds one directory, `yggdra-<VERSION>-linux-x86_64/`, with `yggdra` and `go-analyzer` (mode 0755), the repository's `README.md` and `LICENSE`, `THIRD-PARTY-NOTICES.md`, and `licenses/`. It is written with GNU tar `--sort=name --owner=0 --group=0 --numeric-owner --mtime=@<commit time of HEAD>` and `gzip -n`.

### Targets

- glibc 2.28 and later. 2.28 is the floor of `manylinux_2_28` and of RHEL 8 and its rebuilds, the oldest enterprise distributions that are still supported. `zig cc` links against glibc 2.28's symbol versions whatever the host has, which no gcc of the dev shell can do. If a link at 2.28 ever fails because of a newer glibc function, raise the target to the lowest version that links, and change the floor in the script, here, and in the README.
- x86-64-v2 CPUs (SSE4.2 and POPCNT, about 2009 and later). Odin's default for amd64 is already x86-64-v2: the 89 objects of `core/yggdra` are identical with and without `-microarch:x86-64-v2`, and `-microarch:x86-64-v3` changes 62 of them (checked on 2026-12-06 with Odin dev-2026-11). The flag is kept so that a change of that default cannot raise the floor unseen. The zig wrappers pass `-mcpu=x86_64_v2` for raylib, GLFW, and Dear ImGui.
- raylib is built by its own Makefile, with its bundled GLFW 3.5.1 for X11 and Wayland. The dev shell uses nixpkgs' raylib, which uses nixpkgs' GLFW 3.4 and finds its libraries by store path ([raylib Under Nix](#raylib-under-nix)). The same raylib source and the same Odin binding are used in both builds.
- Two switches differ from raylib's defaults. `SUPPORT_CLIPBOARD_IMAGE` is off, because `GetClipboardImage` calls Xlib directly, which would make libX11 a link-time dependency, and yggdra never reads an image from the clipboard. The audio module is left out, because yggdra plays no sound.
- No C++ runtime is linked. The Dear ImGui archive is built without exceptions and RTTI and needs only `__cxa_atexit` from outside, which glibc provides. [third_party/README.md](../third_party/README.md#the-release) says the same.

### Libraries

The NEEDED entries of `yggdra` are a subset of `libc.so.6`, `libm.so.6`, `libdl.so.2`, `libpthread.so.0`, `librt.so.1`, and `ld-linux-x86-64.so.2`, and every glibc has them. GLFW opens the others when the window opens (`_glfwPlatformLoadModule`, read in the GLFW 3.5.1 source of raylib 6.2, `src/external/glfw/src` on 2026-12-06):

| Platform | Required | Optional |
| --- | --- | --- |
| X11 | `libX11.so.6`; `libGLX.so.0`, or else `libGL.so.1` (GLX, `glx_context.c`) | `libXrandr.so.2`, `libXinerama.so.1`, `libXcursor.so.1`, `libXi.so.6`, `libX11-xcb.so.1`, `libXrender.so.1`, `libXext.so.6`, `libXxf86vm.so.1` (each only improves a feature) |
| Wayland | `libwayland-client.so.0`, `libwayland-cursor.so.0`, `libwayland-egl.so.1`, `libxkbcommon.so.0`, `libEGL.so.1` | `libdecor-0.so.0` (window decorations; GLFW draws its own without it) |

- On Wayland, GLFW loads `libOpenGL.so.0` or else `libGL.so.1` for OpenGL's entry points when the EGL library lacks `EGL_KHR_get_all_proc_addresses` (`egl_context.c`). Mesa and GLVND have it, so the library is needed in practice only with an unusual EGL.
- GLFW also names `libvulkan.so.1` (used only when a program calls its Vulkan functions), `libOSMesa.so.8` (only for the OSMesa context API), and `libGLESv2.so.2` and `libGLESv1_CM.so.1` (only for OpenGL ES contexts). yggdra uses none of them.
- With no display or no GPU driver, the window does not open. The GL drivers come from the system, as under [raylib Under Nix](#raylib-under-nix).

### Checks of the Programs

`tools/release.sh` fails the build unless all of these hold. `sh tools/release.sh check <yggdra> <go-analyzer>` runs only these, in the release shell, on two programs that exist.

- `yggdra`'s interpreter is `/lib64/ld-linux-x86-64.so.2`, and it has no RPATH or RUNPATH (`readelf -l`, `readelf -d`).
- Its NEEDED entries are in the list above.
- The highest `GLIBC_` symbol version that it references (`objdump -T`, sorted with `sort -V`) is at most 2.28.
- `objdump -d --no-show-raw-insn` finds no instruction of the x86-64-v3 level. That is every mnemonic that starts with `v`, which every AVX, AVX2, FMA, and AVX-512 instruction has, the scalar ones too (`vfmadd213ss`, `vdivsd`), which use no `%ymm` or `%zmm` register; and the integer instructions of BMI1 and BMI2 (`andn`, `bextr`, `blsi`, `blsmsk`, `blsr`, `bzhi`, `mulx`, `pdep`, `pext`, `rorx`, `sarx`, `shlx`, `shrx`), `lzcnt`, and `movbe`. The mnemonics `verr` and `verw` are not VEX and are let through; no other x86-64 mnemonic starts with `v`, except the virtualization instructions `vm*`, which no program of the release holds. `tzcnt` is let through: it is `rep bsf`, which an older CPU runs as `bsf`, and zig emits it for x86-64-v2 too (`yggdra` has 107 of them, and none of the instructions above). This is a check of the listing, not of a run: data in an executable section can be disassembled as an instruction, and an instruction that the list does not name would pass.
- `go-analyzer` has no program interpreter, so it is statically linked, and `go-analyzer -version` prints `go-analyzer <VERSION> (built with <the Go version of the shell>)`.

Each rule was shown to fail first, on programs that break it: the dev build `bin/yggdra` (a `/nix/store` interpreter, a RUNPATH, the extra NEEDED entries `libraylib.so.620` and `libstdc++.so.6`, and `GLIBC_2.43`), a program built with `gcc -O3 -mavx2` (the AVX register), a program of scalar float code built with `zig cc -mcpu=x86_64_v3 -O2` (`vfmadd213ss` and `vdivsd` on `%xmm`, which the first rule, a search for `%ymm` and `%zmm`, let through), a program of integer shifts, a count of leading zeros, and a 128-bit product built the same way (`shlx`, `shrx`, `sarx`, `lzcnt`, `andn`, and `mulx`, which the second rule, a search for mnemonics that start with `v`, let through), and `bin/yggdra` given as the analyzer (an interpreter and another `-version` line).

### Notices

`THIRD-PARTY-NOTICES.md` names the components that are linked into either program and that the build knows, with the version, the license as the pinned file states it, where it comes from, and the file in `licenses/` that holds the text. It is not proved complete: the checks below catch a change of a known component, not an unknown one inside Odin's packages or the Go standard library. Found by reading the sources and `nm` of `yggdra` on 2026-12-06, and not named in the notices: Odin's `core:strconv` holds ports under the Boost Software License 1.0 (`fast_float.odin` from ffc.h, and `zmij.odin`, the Żmij float formatting), and Odin's `base:runtime` holds parts of LLVM's compiler-rt under the Apache License v2.0 with LLVM Exceptions (`internal_i128.odin`). Both licenses exempt a binary copy from the duty to carry their text, so the notices leave them out. Nothing else was searched for: a package of Odin or of the Go standard library that holds a notice of its own would not be found by the script. The script copies each text from the pinned source, checks that the file still contains the words that the notices rely on, and fails when it does not, or when `third_party/README.md` no longer names the vendored commits. A new component is a change of the script.

- yggdra's own `LICENSE` (MIT) is at the top of the tarball. The components are: Odin's base, core, and `vendor:raylib` packages (the `LICENSE` of the Odin source archive), raylib, GLFW, Dear ImGui with its three stb files and its two embedded fonts, odin-imgui, Odin's `core:unicode` tables, zig's compiler-rt, the glibc start files and `libc_nonshared.a` that zig links, the Go standard library, and the Go modules that `go version -m` lists for `go-analyzer`.
- zig links more than its own code into every program, and the notices say what (`nm` of `yggdra` shows it). The first part is its compiler-rt, written in Zig (`__divti3`, `__modti3`, `__udivti3`, `__umodti3`, `__udivmodti4`, `__floattidf`, `__fixdfti`, `__fixunsdfti`, `__extendhfsf2`, `__truncdfhf2`, `__truncsfhf2`), which falls under the MIT license of the Zig project. The sources that define these symbols carry no other notice. The second part is the glibc start file `crt1.o` (`_start`, `_IO_stdin_used`) and the members of `libc_nonshared.a` that the link needs (`__libc_csu_init`, `__libc_csu_fini`, and `stat`), which zig builds from its copy of the glibc sources. They are LGPL-2.1-or-later, and each of those sources but `init.c` (one constant) adds an unlimited permission to link its compiled version into programs, in the header that `licenses/glibc-start-files.txt` copies. The text of the LGPL is `COPYING.LESSERv2` of the pinned glibc source archive. The Zig library also holds the Apache-licensed sources of libc++, libunwind, and others, but no C++ runtime and no unwinder is linked, and zig builds `libubsan_rt.a` but `yggdra` has no `ubsan` symbol. For `init.c`, the one file without the permission, the project owner decided on 2026-12-06 that the notice and the text of the LGPL are enough: the file holds one constant, `_IO_stdin_used`, and the same `crt1.o` is linked into every C program that gcc builds against glibc, the dev build included.
- The Go distribution that nixpkgs installs has no `LICENSE`, so its text comes from the Go source archive (`YGGDRA_GO_SRC`).
- Dear ImGui embeds two fonts as compressed data in `third_party/imgui/imgui_draw.cpp`, ProggyClean (`ProggyClean.ttf`, MIT, Copyright (c) 2004, 2005 Tristan Grimmer) and a minimal ProggyForever (`ProggyForever-Regular-minimal.ttf`, MIT, Copyright (c) 2026 Disco Hello and Copyright (c) 2019, 2023 Tristan Grimmer). `nm` of `yggdra` shows both blobs. Each notice is the comment of its section in the file, which names the license and the copyright and holds no permission text. `licenses/dear-imgui-fonts.txt` copies the two comments with `awk` from the unpacked source, and the script fails when a section or a notice line is gone. The notices say that the MIT permission text of `licenses/dear-imgui.txt` is the one that applies, which is the one assumption in this component.
- Odin's `core:unicode` is linked (`nm` shows its tables: `char_properties`, and the `*_ranges16`, `*_ranges32`, `*_singles16`, and `*_singles32` tables behind `is_letter`, `is_upper`, `is_number`, and the other `is_` procedures). `core/unicode/generated.odin` says that it is generated from `UnicodeData.txt` and `PropList.txt` of the Unicode Character Database, under the UNICODE LICENSE V3, and holds the text of that license in its header comment. `licenses/unicode.txt` copies the text from the line of its title to its last sentence, with `awk` from the pinned Odin source; the script fails when the title, the last sentence, the permission words, or the copyright line (`Copyright © <years> Unicode, Inc.`, which the notices quote) is no longer there. The other linked file of the package, `tables.odin` (only `char_properties`, a Latin-1 table), `fold.odin`, `letter.odin`, and `inrange.odin` carry no notice, and the unlinked tables of `tables.odin` that cite Unicode 15.1.0 are not in the program. The package `core:unicode/utf8` has no notice and links no data of the Unicode Character Database.
- raylib's third-party files are recorded in [tools/release-notices/raylib-external.list](../tools/release-notices/raylib-external.list), with each text in `tools/release-notices/raylib-external/`. The script fails when the set of `#include "external/..."` lines of the sources that it compiles (`rcore.c` with `platforms/rcore_desktop_glfw.c`, `rshapes.c`, `rtextures.c`, `rtext.c`, `rmodels.c`, `rglfw.c`, and `rlgl.h`) or of the Wayland protocol files differs from the list, when a recorded text is not the recorded lines of the pinned file, or, after the build, when the headers that the compiler read (`-MMD`) differ from those that the list marks as built. A raylib update that changes any of this fails the build until the notices follow. To record a file, read its license, set its `lines`, and copy them: `sed -n '<from>,<to>p' <raylib source>/src/<path> >tools/release-notices/raylib-external/<name>.txt`, where `<name>` is the path below `external/` with `/` replaced by `-`, plus `.txt`.
- The script reads `tools/release-notices` from the tree that it stands in, and everything else from the archive. In CI the two are the same commit. A change to the notices can be built before it is committed.

### Checked on NixOS

The tarball is built for systems that have `/lib64/ld-linux-x86-64.so.2`, and NixOS has none, so it cannot run there as it is. NixOS users run the [Nix package](#nix-package) instead. The script does not run the tarball there: running it on a distribution without Nix is the separate check of [Checks Without Nix](#checks-without-nix). On this machine the result was checked through a patched copy, which is not a check outside Nix: extract the tarball, run `patchelf --set-interpreter <glibc>/lib/ld-linux-x86-64.so.2` on the copy of `yggdra` (an explicit call of `ld.so` would make `/proc/self/exe` the loader and break the analyzer lookup), and set `LD_LIBRARY_PATH` to `/run/opengl-driver/lib` and the `lib` directories of the `.out` outputs of libglvnd, libx11, libxrandr, libxinerama, libxcursor, libxi, libxext, libxrender, libxfixes, wayland, libxkbcommon, libxcb, libxau, and libxdmcp. Then `version`, `scan` of `fixtures/go/calls` (equal to `fixtures/snapshots/golden/calls.jsonl` byte for byte), and `open` and `view` with `--script calls` ran on Wayland and on X11 and exited 0 ([Scripted Runs](#scripted-runs)).

### Checks Without Nix

```bash
sh tools/release-check.sh dist/yggdra-<VERSION>-linux-x86_64.tar.gz   # on a glibc system that has the tools below
```

[tools/release-check.sh](../tools/release-check.sh) is a POSIX `sh` script that checks a tarball on the system that runs it. [CI](#the-tarball-workflow) runs it in an AlmaLinux 8 container. It needs no Nix, no git, and no network. It finds the repository from its own path (the fixtures and `VERSION` come from there), keeps its own files in a temporary directory that it removes, and does not refuse to run where Nix exists, so it can be run on any glibc system. It runs the programs of the tarball, so run it only on one that you built.

It needs `tar`, `gzip`, `cmp`, `ldd`, `timeout`, `sha256sum`, `readlink`, `Xvfb`, and a `go` command on `PATH` of the same release as the flake's Go (the golden snapshot records it), and, for the windows, Mesa's OpenGL and the X11 libraries of [Libraries](#libraries). It keeps going after a failed step and exits 1 when any failed. For each step it prints `release-check.sh: == <step>`, then `ok` or `FAILED` with the time, as [`tools/check.sh`](#full-check) does, and the last line is `release-check.sh: all checks passed` or `release-check.sh: failed:` with the names. The steps:

1. `tools`: the programs that the script needs exist.
2. `unpack`: the tarball holds one directory, `yggdra-<VERSION>-linux-x86_64`, with `yggdra` and `go-analyzer` (executable), `README.md`, `LICENSE`, `THIRD-PARTY-NOTICES.md`, and `licenses/`.
3. `libraries`: it prints the system's glibc, and `ldd` of `yggdra` finds no `not found`.
4. `yggdra-version`: `yggdra version` prints exactly `yggdra <VERSION>`.
5. `install`: `sh install.sh --file <tarball> --prefix <tmp>/prefix` (the `.sha256` beside the tarball, as `dist/` and a download have it) exits 0, `<tmp>/prefix/bin/yggdra version` prints exactly `yggdra <VERSION>`, and `<tmp>/prefix/lib/yggdra/yggdra-<VERSION>-linux-x86_64/go-analyzer` is executable. Then `sh install.sh --uninstall --prefix <tmp>/prefix` exits 0 and `<tmp>/prefix/bin/yggdra` and `<tmp>/prefix/lib/yggdra` are gone.
6. `go-analyzer-version`: `go-analyzer -version` prints `go-analyzer <VERSION> (built with <go>)`, where `<go>` is the first field of `go env GOVERSION` of the system.
7. `scan`: `yggdra scan fixtures/go/calls --output <tmp>/calls.jsonl -- -goos linux -goarch amd64` exits 0 and writes the bytes of `fixtures/snapshots/golden/calls.jsonl`.
8. `xvfb`: it starts `Xvfb :99 -screen 0 1280x800x24 -nolisten tcp`, waits at most 10 seconds for `/tmp/.X11-unix/X99`, and stops the server on every way out. It fails when that socket exists already.
9. `open` and `view`: `timeout 180 yggdra open fixtures/go/calls --script calls --out-dir <tmp>/open -- -goos linux -goarch amd64` and `timeout 180 yggdra view <tmp>/calls.jsonl --script calls --out-dir <tmp>/view`, each with both streams in one log and with the environment `DISPLAY=:99`, `XDG_SESSION_TYPE=x11`, and no `WAYLAND_DISPLAY`, so that a Wayland desktop cannot take the run. Each must exit 0, name `GLFW - X11` in the log, have a `yggdra: frames=` line in the log (raylib's own `INFO: Window closed successfully` can come after it in a log of both streams, [Scripted Runs](#scripted-runs)), and write at least one screenshot `70` to `79` of the script, none of them empty (ten when the script runs through).
10. `newer-go`: a fake `go` first on `PATH` that reports `go1.99.0` makes `yggdra scan` exit 1 with `go1.99.0` in its output and write no file.

Outside that directory, `Xvfb` makes `/tmp/.X99-lock` and `/tmp/.X11-unix/X99`, which are removed when the server stops on a clean exit (a killed script can leave them), and the programs that the script runs write their caches under `$HOME`: the Go build cache, and Mesa's shader cache.

After the steps it prints the `WARNING` and `ERROR` lines and the GL vendor, renderer, and version lines of the two windowed logs, for the record. It does not judge them: on 2026-12-06 the renderer was `llvmpipe (LLVM 17.0.6, 256 bits)` with `4.5 (Core Profile) Mesa 23.1.4`, and there was no `WARNING` or `ERROR` line.

The script was shown to fail first on a tarball whose `yggdra` is a script that prints `yggdra 9.9.9`: the step `yggdra-version` failed, with the printed and the expected text, and so did the steps that need a real `yggdra` (`libraries`, `scan`, `newer-go`). The machine that ran it had no `Xvfb`, so `tools`, `xvfb`, `open`, and `view` failed too, each naming what was missing.

### Evidence of 2026-12-06

These are the facts of the runs on this machine (16 CPUs, with the release shell, the source archives, and the module cache already in place). They change with the machine and with the pinned versions.

- A run takes 40 to 70 s, depending on the load of the machine: Dear ImGui 18 to 31 s, raylib 7 to 14 s, Odin 0 to 1 s, the link 11 to 18 s, and the analyzer 0 to 9 s (the Go build cache decides). The first run adds the downloads.
- It printed `raylib 6.2 with GLFW 3.5.1, zig 0.17.1, target glibc 2.28, go1.27.3, Odin dev-2026-11a`. The tarball is 9.3 MB, `yggdra` is 11.9 MB, and `go-analyzer` is 8.7 MB.
- `yggdra` has the NEEDED entries `libm.so.6`, `libc.so.6`, `ld-linux-x86-64.so.2`, `libpthread.so.0`, and `libdl.so.2`, and references `GLIBC_2.27` at most. 2.28 is the target that zig links against, and the promised floor. `go-analyzer -version` prints `go-analyzer 0.1.0 (built with go1.27.3)`.
- The ten screenshots of `view fixtures/snapshots/golden/calls.jsonl --script calls` from the tarball's `yggdra` are byte for byte the same as those of the dev build `bin/yggdra`, on Wayland and on X11.
- Two runs of the script give tarballs that differ in `yggdra` alone: Odin stores the absolute path of every source file, with the random name of the temporary directory, in the program (53 strings in the run that was looked at). Everything else, `go-analyzer` included, is the same. The tarball is therefore not reproducible bit for bit yet; a fixed build path would make it so.

### Publishing

A release is published by hand, from the machine that builds it. No workflow publishes: [`tarball.yml`](#the-tarball-workflow) builds and checks a tarball and uploads nothing. The project owner decides when a number is published. For the number `<VERSION>`:

1. The number is in `VERSION` on `main` ([Version](#version)), and `check` and `tarball` passed on that commit.
2. In a checkout of exactly that commit, with no change to tracked files, run the command of [Release](#release). The tarball comes from `git archive HEAD`, so `git rev-parse HEAD` must print the commit that the tag will name.
3. Run [`tools/release-check.sh`](#checks-without-nix) on that tarball on a distribution without Nix. CI checked a tarball of the same tree, but the build is not reproducible bit for bit, so the file that is uploaded must be checked itself.
4. Tag the commit and push the tag: `git tag -a v<VERSION> -m "yggdra <VERSION>" <commit>`, then `git push origin v<VERSION>`.
5. Make a draft release with the tarball and its checksum file: `gh release create v<VERSION> --verify-tag --draft --title "yggdra <VERSION>" --notes-file <notes> dist/yggdra-<VERSION>-linux-x86_64.tar.gz dist/yggdra-<VERSION>-linux-x86_64.tar.gz.sha256`. `--verify-tag` stops when the tag is not on GitHub, so `gh` cannot make a tag of its own.
6. Download the draft's two files into an empty directory with `gh release download v<VERSION> --dir <dir>`, and check them there with `sha256sum -c yggdra-<VERSION>-linux-x86_64.tar.gz.sha256`. The checksum file names the tarball without a directory, so the check runs in the directory of the two files. Then publish the draft: `gh release edit v<VERSION> --draft=false`.

The notes say what the release needs (the README's What It Needs), the tarball's SHA-256, what a release promises about snapshots ([contract.md](contract.md#snapshots-kept-outside-the-repository)), and what the checks did not cover.

### The Install Script

```bash
sh install.sh                                   # the latest release, under ~/.local
sh install.sh --version 0.1.0 --prefix DIR      # a release, under DIR
sh install.sh --file PATH/yggdra-0.1.0-linux-x86_64.tar.gz   # a tarball that you have, with PATH.sha256 beside it
sh install.sh --uninstall                       # remove what it installed
curl -fsSL https://raw.githubusercontent.com/shutx-net/yggdra/main/install.sh | sh -s -- --version 0.1.0   # the same, piped
```

[install.sh](../install.sh) at the repository root is a POSIX `sh` script that installs a release tarball ([Publishing](#publishing)) for the current user. [README.md](../README.md#install) tells a user how to get and run it. It needs no root and no Nix, uses no `sudo`, and edits no shell startup file.

- Flags: `--version X.Y.Z` (`vX.Y.Z` is the same; the default is the latest release), `--file <tarball>`, `--prefix <dir>`, `--uninstall`, and `--help`, which prints the usage on stdout and exits 0 before any other check. `--file` cannot be given with `--version`, and `--uninstall` not with either. An unknown flag, a flag without its value, a flag given twice, a version that is not three numbers, or a file name that is not `yggdra-X.Y.Z-linux-x86_64.tar.gz` ends with status 2 and the usage on stderr, before anything is downloaded. Status 1 is a failure or a refusal, and 0 is success.
- The prefix is `$HOME/.local` by default (status 1 when `HOME` is empty and `--prefix` is not given), and a relative `--prefix` is made absolute against the working directory. The prefix then gets one spelling: repeated slashes are collapsed, `.` components and trailing slashes are removed, so `./p`, `p`, `p/`, and `$PWD//p` are the same prefix with the same link target, and an install under one spelling can be upgraded or uninstalled under another. A prefix with a `..` component ends with status 2, the usage on stderr, and a message that says to give the prefix without `..`, before anything is written. The release is unpacked to `<prefix>/lib/yggdra/yggdra-<VERSION>-linux-x86_64/`, the tarball's directory as it is, and `<prefix>/bin/yggdra` is a symbolic link with the absolute target `<prefix>/lib/yggdra/yggdra-<VERSION>-linux-x86_64/yggdra`. `yggdra` finds the analyzer next to the real file, so the link works. It writes nothing else, and the directories that it made under the prefix (`<prefix>`, `<prefix>/lib`, `<prefix>/lib/yggdra`, `<prefix>/bin`) are removed again with `rmdir`, deepest first, when it fails or is interrupted after it made them; `rmdir` leaves a directory that is not empty, and a successful run keeps them, so a failed install on a fresh prefix leaves the prefix as it was. When `<prefix>/bin` is not in `PATH`, it prints one line that says to add it.
- Download: only `curl`, with `--proto =https --tlsv1.2 -fsSL`. Without `--version` it asks `https://github.com/shutx-net/yggdra/releases/latest` where that redirects to, which must be exactly `.../releases/tag/v<X.Y.Z>`. Then it downloads `https://github.com/shutx-net/yggdra/releases/download/v<VERSION>/yggdra-<VERSION>-linux-x86_64.tar.gz` and the same name with `.sha256`. No variable or flag changes these addresses, and it does not use the GitHub API. With `--file` it uses no network at all, and takes the version from the file name; the file and its `.sha256` are copied into the temporary directory, and only the copies are used.
- The order of its checks, with nothing written under the prefix until the last of the first five has passed:
  1. The platform: `uname -s` is `Linux` and `uname -m` is `x86_64`, the only platform that a release is built for ([README](../README.md#what-it-needs)). `--uninstall` and `--help` skip this.
  2. The tools: `tar`, `gzip`, `sha256sum`, `mktemp`, `readlink`, and `curl` when it downloads; the first one that is missing is named. `--uninstall` needs only `readlink`.
  3. An existing `<prefix>/bin/yggdra` must be a symbolic link whose target is `<prefix>/lib/yggdra/yggdra-<X.Y.Z>-linux-x86_64/yggdra` (a version of three numbers, not any text, so a target with a `/` or `..` in its name does not count), a link that install.sh made. Anything else stops it with `not a link that install.sh made`, before any download. A `<prefix>/lib/yggdra` that is a symbolic link stops it too, because it removes other versions inside that directory.
  4. The checksum, as parsed text: the `.sha256` file must hold exactly one line, `<64 lowercase hex digits>  yggdra-<VERSION>-linux-x86_64.tar.gz`, and the hex digits must equal the first field of `sha256sum` of the tarball. The file is never given to `sha256sum -c`, so nothing in it can name another file. A missing, malformed, or different checksum stops it with a message that says `checksum`.
  5. The listing, which it reads with `tar -tzf` and `tar -tvzf` before it unpacks: every member is the directory `yggdra-<VERSION>-linux-x86_64/` or under it, none has a `..` component, and every member is a regular file or a directory. A link or a device in the tarball stops it. Its own check does not rely on what the system's `tar` refuses on unpacking. The tarball of 0.1.0 holds only files and directories.
  6. It makes `<prefix>/lib/yggdra` (and `<prefix>` and `<prefix>/lib` when they do not exist; `<prefix>/bin` is made after the check of step 7, before the switch), unpacks into a fresh directory `<prefix>/lib/yggdra/.install.XXXXXX` (`mktemp -d`, on the same file system as the final directory), and requires `yggdra` and `go-analyzer` to be regular, executable files that are not links.
  7. It runs `yggdra version` of that directory and requires exactly `yggdra <VERSION>`. This is the only program of the download that it runs, and only after the checks above passed. If it fails, it prints what the program printed and a hint that a release needs Linux on x86-64-v2 with glibc 2.28 or later, and the previous installation is unchanged.
- Switching: `<prefix>/bin` is made when it does not exist, so that a `bin` that cannot be made (a file of that name, for example) stops it before anything is moved; then the directory is renamed to its final name (an old directory of the same version goes into the staging directory first and is removed with it), and a link `<prefix>/bin/.yggdra.new.<pid>` is made and renamed over `<prefix>/bin/yggdra` with `mv -f`, so the link is replaced in one step. Then every other `<prefix>/lib/yggdra/yggdra-*-linux-x86_64` directory is removed, so one version is installed at a time. The staging and the temporary download directories are removed on every way out, a signal included. Running it twice with the same input gives the same result. The check of step 3 comes first because `mv -f` onto a link that points to a directory would move into that directory instead of replacing the link.
- `--uninstall` removes `<prefix>/bin/yggdra` when it is a link that install.sh made (otherwise it stops as above), removes the `yggdra-*-linux-x86_64` and `.install.*` entries of `<prefix>/lib/yggdra`, and then removes that directory with `rmdir`. When other files are in it, it says so and leaves them, and the status is still 0. When there is nothing to remove, it says so and exits 0. It removes nothing outside `<prefix>/bin/yggdra` and `<prefix>/lib/yggdra`, and uses no network and no platform check.
- It can be piped into `sh` (`curl -fsSL <raw URL> | sh`, with flags after `sh -s --`). Its code is in functions and the last line is `main "$@"`, so nothing runs until the whole script has been read, and a download that stops in the middle runs nothing. It does not use `$0` or its own path, and the one program of the release that it runs, `yggdra version`, reads `/dev/null`, so nothing reads the rest of the script from the pipe.
- The checksum file comes from the same release as the tarball, so the check guards against a damaged or truncated download, not against a release that was changed on GitHub. The script says so in its header.
- [tools/release-check.sh](../tools/release-check.sh) installs the real tarball with this script and uninstalls it in its `install` step ([Checks Without Nix](#checks-without-nix)), so CI covers the script on the real layout in the AlmaLinux 8 container of [The Tarball Workflow](#the-tarball-workflow).
- On NixOS it stops at step 7: the tarball needs `/lib64/ld-linux-x86-64.so.2`, which NixOS lacks ([Checked on NixOS](#checked-on-nixos)), so `yggdra version` cannot run there, and nothing is installed (the directories that it made are removed again). The [Nix package](#nix-package) is the way to run yggdra on NixOS.

[tools/install-test.sh](../tools/install-test.sh) tests it:

```bash
sh tools/install-test.sh   # inside the dev shell, from any directory; offline
```

The test needs no network and no real `curl`. It puts a fake `curl` and a fake `uname` first on `PATH`: the fake `curl` logs its arguments and serves files from a directory of the test (it answers the query for the latest release with the address that GitHub redirects to), and the fake `uname` makes the result independent of the host. It builds its own tarballs of shell scripts, with the `.sha256` that [tools/release.sh](../tools/release.sh) writes, and never reads `dist/`. It sets `HOME` and `TMPDIR` to directories of its own, unsets the `XDG_*` directories, checks after every case that the script left nothing in that `TMPDIR`, and removes everything that it writes. For each case it prints `install-test.sh: == <case>` and then `ok` or `FAILED`, in the manner of the other scripts, and its last line is `install-test.sh: all checks passed` or `install-test.sh: failed:` with the names. The cases are `file-install`, `reinstall`, `upgrade`, `default-prefix`, `relative-prefix`, `prefix-spelling` (`./p`, `p`, `p/`, `$PWD//p`, and `$PWD/./p` are one installation, and a `..` prefix exits 2 with nothing written), `failed-leaves-nothing` (a failed install leaves a fresh prefix absent, an empty prefix empty, a prefix with its own `lib` as it was, and a prefix whose `bin` is a file as it was), `stdin` (`sh -s` reads the script from a pipe, as `curl ... | sh` gives it), `path-hint`, `checksum-mismatch`, `checksum-missing`, `checksum-malformed`, `bad-listing`, `symlink-program`, `missing-program`, `bad-version-output`, `foreign-link`, `platform`, `usage`, `download-version`, `download-latest`, `latest-bad`, `download-missing`, `uninstall`, and `help`. [The full check](#full-check) runs it as its last step, `install-test`. It also passed with dash from the pinned nixpkgs as `sh`, the shell of CI's `/bin/sh`. It does not test a real download from GitHub, and it cannot run a real release tarball, which is the work of [Checks Without Nix](#checks-without-nix).

## Nix Package

```bash
nix build .#yggdra                                          # from the repository root; `.#` is the same package; the result link is `result`
nix run .# -- version                                       # prints `yggdra 0.1.0`; everything after `--` goes to yggdra
nix run .# -- scan fixtures/go/calls --output <file>.jsonl -- -goos linux -goarch amd64
nix flake check --all-systems -L                            # builds the package and runs both flake checks; CI runs it
nix build .#checks.x86_64-linux.package                     # only the package check
nix build .#yggdra.go-analyzer.goModules --rebuild          # fetches the analyzer's modules again and confirms vendorHash
nix profile add .#yggdra                                    # installs it for the current user (`nix profile install` is a deprecated alias in the pinned Nix 2.35)
```

The flake has a package, `packages.<system>.yggdra`, also `default`, so that Nix and NixOS users can run and install yggdra without the release tarball, which does not run on NixOS ([Checked on NixOS](#checked-on-nixos)). The project owner asked for it on 2026-12-07. [README.md](../README.md#with-nix) tells a user how to use it. It is built from the source of the commit that the flake names, on the user's machine, from the flake's pinned nixpkgs. It exists from the commit that added it on, so the tag `v0.1.0` has none.

The files are [nix/package.nix](../nix/package.nix) (the package), [nix/check-raylib-binding.sh](../nix/check-raylib-binding.sh) (the raylib guard), and [nix/check-package.sh](../nix/check-package.sh) (the package check). `flake.nix` calls the package with `callPackage` and defines the two checks.

### What It Builds

- Two derivations. `yggdra-go-analyzer` (`buildGoModule`, reachable as `yggdra.go-analyzer`) builds `plugins/go-analyzer` with `CGO_ENABLED=0` and `-s -w`. `yggdra` (`stdenv.mkDerivation`) builds Dear ImGui with `third_party/build-imgui.sh` and `core/yggdra` with `odin build -vet -strict-style`, and installs both programs.
- The pins are the dev shell's: Odin, raylib, and the Go of the first row of [Tool Versions](#tool-versions) (`go_1_27`) come from the nixpkgs revision in `flake.lock`. nixpkgs has no `buildGo127Module`, so the analyzer's builder is `buildGoModule.override { go = go_1_27; }`. The version is `VERSION` ([Version](#version)).
- Layout of the output:
  - `$out/libexec/yggdra/yggdra` and `$out/libexec/yggdra/go-analyzer`, regular files. `yggdra` looks for the analyzer next to its own real path and never on `PATH` ([core.md](core.md#the-analyzers-location)), so the two stay together.
  - `$out/bin/yggdra`, a binary wrapper (`makeBinaryWrapper`) that starts the program in `libexec`. There is no `bin/go-analyzer`: the analyzer is not on `PATH`.
- The `go` command. The analyzer runs the first `go` on `PATH` ([go-analyzer.md](go-analyzer.md#the-go-release)), and the wrapper appends the bin directory of the pinned `go_1_27` to `PATH` (`--suffix PATH`). So `nix run` works with no Go installed, and a `go` that the user has earlier on `PATH` wins; a newer one than 1.27 is still refused, as everywhere. The project owner chose this on 2026-12-07. The trade-off: the pinned Go is a fallback that a user with their own Go does not use, and Go is about half of the closure (269 MiB of 556 MiB on 2026-12-07), which the user with their own Go pays for too. A wrapper that put the pinned Go first would make the analysis independent of the user's Go, and was not chosen.
- The sources are filtered with `lib.fileset`: `yggdra` takes only `VERSION`, `core`, and `third_party` without `third_party/hextra` (the theme of the user guide's site), and the analyzer takes only the `.go`, `go.mod`, and `go.sum` files of `plugins/go-analyzer`. A change outside these files (for example in `docs/` or in the theme) rebuilds neither; a change to any other file of `core/` or `third_party/`, its Markdown files included, rebuilds `yggdra`.
- The `odin build` command runs with `NIX_ENFORCE_PURITY=0`. Odin links the Dear ImGui archive as `-L/ -l:"<absolute path>"`, and the purity filter of nixpkgs' `ld` and `cc` wrappers drops `-L/`, so the archive would not be found. The variable is set for that command only.
- Odin stores the absolute path of every source file of its core library in the program, which would pull Odin and clang, about 2.5 GB, into the closure. `postFixup` runs `remove-references-to -t <odin>` on the program, and `disallowedReferences = [ odin ]` fails the build when a reference is left. This was shown to fail first, with `remove-references-to` removed.
- `doCheck = false` for the analyzer. Its tests need `fixtures/`, which lies outside the module, and `YGGDRA_OLDER_GO`, and they run in the [full check](#full-check). The `package` check runs the built analyzer against a golden snapshot instead.
- The raylib guard. `vendor:raylib` binds one raylib version ([Tool Versions](#tool-versions)). `nix/check-raylib-binding.sh <raylib.odin> <raylib version>` fails when they differ. The `raylib-binding` flake check runs it, and so does the package's build before it compiles anything, so the rule is in one place and a build with another raylib stops at once.
- `vendorHash` in `nix/package.nix` is the hash of the analyzer's Go modules. A change of `plugins/go-analyzer/go.mod` or `go.sum` changes it, and it is changed in the same change. To get the new one, set it to `lib.fakeHash`, run `nix build .#yggdra`, and copy the hash that the error prints after `got:`. `nix build .#yggdra.go-analyzer.goModules --rebuild` confirms it. A stale hash fails the build, and CI builds from an empty store, so it catches a hash that a local store hides.

### The Check

The flake check `package` (`nix build .#checks.x86_64-linux.package`, derivation `yggdra-package-check`) runs `nix/check-package.sh <out> <version> <go version> <fixtures root>` in the Nix sandbox, offline, with the package from the same flake. The script keeps going after a failed step and prints `check-package.sh: ok <step>` or `FAILED <step>` for each, in the manner of [`tools/check.sh`](#full-check). Its steps:

1. `layout`: `bin/yggdra` is an executable, `libexec/yggdra/yggdra` and `libexec/yggdra/go-analyzer` are regular executable files, and there is no `bin/go-analyzer`.
2. `yggdra-version`: `yggdra version` prints exactly `yggdra <VERSION>`.
3. `go-analyzer-version`: `go-analyzer -version` prints `go-analyzer <VERSION> (built with <go>)`.
4. `no-go`: no `go` command is on `PATH` of the check, so the next step runs on the Go that the wrapper appends.
5. `scan`: `yggdra scan fixtures/go/calls` writes the bytes of `fixtures/snapshots/golden/calls.jsonl`. The golden snapshot records the Go release, so this passes only while the package's Go is the one that wrote it (`go1.27.3` on 2026-12-07, both `go_1_27` of `flake.lock`). A lock update that moves the Go changes the goldens in the same change ([Version](#version)).
6. `newer-go`: a fake `go` that reports `go1.99.0`, first on `PATH`, makes `yggdra scan` exit 1, name `go1.99.0`, and write no file.

The check was shown to fail first, with a wrong expected version, with a raylib of another version, and with the references to Odin left in.

The flake check `raylib-binding` is the guard above, on nixpkgs' raylib. `nix flake check --all-systems` builds the checks of `x86_64-linux` and only evaluates those of `aarch64-linux`.

### Platforms

The package is defined for `x86_64-linux` and `aarch64-linux`. Only `x86_64-linux` is built and run: aarch64 has been evaluated and not built ([core.md](core.md#views) says the same of the viewer). Other platforms have no package.

### Running It

- `bin/yggdra scan` and the analyzer need no display. `open` and `view` need GL drivers, which the package does not bring: nixpkgs' GLFW loads the X11, Wayland, and libGL libraries by store path, and the drivers come from the system ([raylib Under Nix](#raylib-under-nix)). On NixOS they are in `/run/opengl-driver` when `hardware.graphics.enable` is set. The system's drivers are loaded with the flake's glibc and C++ runtime, so a NixOS whose nixpkgs is much newer than `flake.lock` may fail to load them (a missing `GLIBC_` or `GLIBCXX_` version); the runs below were on NixOS 26.11.20261203 (nixpkgs dd3cfca, not the lock's 1a08097), whose drivers link the same glibc 2.44 and the libstdc++ of gcc 16.2 as the lock on 2026-12-07. On another distribution with Nix, a Nix program does not find the distribution's drivers. `scan` needs no GL and is expected to work there, but neither it nor `open` and `view` was run on such a system.
- The `calls` script of [Scripted Runs](#scripted-runs) (`view` of `fixtures/snapshots/golden/calls.jsonl`) was run with the built `bin/yggdra` on NixOS on 2026-12-07, from an environment with only the system's `PATH`: on Wayland (`GLFW - Wayland`) and on X11 (`GLFW - X11`), each with ten screenshots and exit status 0, with only the GLFW 65548 `WARNING` lines on Wayland and none on X11, as the dev build has ([Scripted Runs](#scripted-runs)).
- The closure of the output is 582,765,224 bytes (556 MiB) on 2026-12-07 (`nix path-info -S --closure-size`). The largest parts are raylib with its libraries (about 316 MiB), Go 1.27.3 (269 MiB), and the program and the analyzer themselves, 3.2 MB and 5.9 MB. The closure holds no Odin, clang, binutils, gopls, staticcheck, or shellcheck. The program still holds the paths of Odin's source files as text (`/nix/store/eeeee...-odin-.../share/core/...` and `/build/source/core/...`), Odin's caller locations for panic and assert messages; they are not references, and `disallowedReferences` fails the build if a real one is left.
- The package's `$out/libexec/yggdra/yggdra` has a RUNPATH of `$ORIGIN` and store paths only, and the interpreter of the glibc in the store.

## Viewer Spike

The viewer spike is the Phase 1 spike of [initial-plan.md §9](initial-plan.md#9-implementation-sequence), the Odin package `spikes/phase1-viewer`: a raylib window with a Dear ImGui panel and a viewer of real snapshots in 2d and 3d. Phase 1 is done (raylib stays, and the third axis stays as the import layer), and design Phase 2 is done too: `core/` replaces the spike ([Core and Viewer](#core-and-viewer)). The spike stays in the repository as the record of Phase 1's evidence. It is throwaway code, not part of `core/`, and nothing imports it. Its build and a `-frames` run were checked again in design Phase 2, and the other commands below were last run in Phase 1. Run them from the repository root, inside the dev shell:

```bash
sh third_party/build-imgui.sh                                  # builds the Dear ImGui library, once per checkout (see below)
odin build spikes/phase1-viewer -out:spikes/phase1-viewer/viewer -vet -strict-style  # writes the binary, which .gitignore ignores
spikes/phase1-viewer/viewer                                    # interactive, on Wayland in a Wayland session
env XDG_SESSION_TYPE=x11 spikes/phase1-viewer/viewer           # interactive, on X11 (XWayland)
spikes/phase1-viewer/viewer -script:smoke -out-dir:<dir>       # runs a script that writes screenshots to <dir>
spikes/phase1-viewer/viewer -script:ui -out-dir:<dir>          # the same for the script that drives the panel
spikes/phase1-viewer/viewer -frames:30 -screenshot:<file>.png  # draws 30 frames and writes the last one
spikes/phase1-viewer/viewer -imgui-demo                        # also shows Dear ImGui's demo window
spikes/phase1-viewer/viewer -snapshot:<file>.jsonl             # draws a snapshot (2d view) instead of the demo scene
spikes/phase1-viewer/viewer -snapshot:<file>.jsonl -view:3d -z:layer -select:<node ID>
spikes/phase1-viewer/viewer -stats -snapshot:<file>.jsonl      # prints statistics as JSON on stdout, opens no window
spikes/phase1-viewer/viewer -measure:300 -report:<file>.json -snapshot:<file>.jsonl  # frame times of the overview in each view
```

`<file>.jsonl` is a snapshot ([contract.md](contract.md)). The golden snapshots in `fixtures/snapshots/golden` are in the repository, so `-snapshot:fixtures/snapshots/golden/basic.jsonl` runs on any checkout. The two real snapshots of [initial-plan.md §9](initial-plan.md#9-implementation-sequence) are generated locally and not committed.

Without `-frames` and `-script`, the program runs until you close the window with its close button. Escape never closes it. The interactive run asks for vsync and targets 60 frames per second.

| Flag | Meaning |
| --- | --- |
| `-frames:<n>` | Render `n` frames and exit 0. |
| `-screenshot:<path>` | Only with `-frames`: write the last frame to this PNG file. A relative path is relative to the working directory. |
| `-script:<name>` | Run a built-in script and exit 0. It needs `-out-dir` and cannot be combined with `-frames`. `smoke` and `ui` run on the demo scene. `tasks`, `overview`, and `pick` need `-snapshot`, and `tasks` the golang.org/x/tools one. |
| `-out-dir:<dir>` | Only with `-script`: the directory for the script's screenshots, created if missing. |
| `-width:<px>`, `-height:<px>` | Size of the window. The defaults are 1280 and 800. |
| `-imgui-demo` | Also show Dear ImGui's demo window, over the scene. |
| `-max-seconds:<s>` | Stop a run that takes longer than this, with status 4. The default is 60 for `-frames` and `-script`, and there is no limit otherwise. |
| `-snapshot:<file>` | Load the snapshot and draw its containment layout instead of the demo scene. A snapshot that the reader rejects exits 1 with `viewer: <path>:<line>: <reason>`. |
| `-view:2d\|3d` | Only with `-snapshot`: the view at the start. The default is `2d`. |
| `-z:layer\|containment` | Only with `-snapshot`: the meaning of the third axis in the 3d view. The default is `layer`. |
| `-select:<node ID>` | Only with `-snapshot`: select this node and frame the camera on it. An ID that the snapshot lacks exits 2. |
| `-task-mode` | Only with `-snapshot`: start in task mode (see below). |
| `-stats` | Only with `-snapshot`: print one JSON object on stdout, open no window, exit 0. |
| `-measure:<n>` | Only with `-snapshot`: time `n` frames of the overview in each view, without vsync, and write the report to `-report`. |
| `-report:<file>` | Only with `-measure`: the file for the JSON report. |

- A command line that the program rejects exits with status 2 and prints the usage on stderr, before a window opens. `-h` prints the usage on stdout and exits 0. The other statuses are 1 (the window, the output directory, or a screenshot failed, or the window was closed before a run ended), 3 (a step of a script failed), and 4 (the watchdog). Every run that opened a window ends with `viewer: frames=<n> mean_frame_ms=<x>` on stderr.
- `-frames` and `-script` runs ignore the real keyboard and mouse, use a fixed frame time of 1/60 s, and do not ask for vsync. Each run opens a window on the desktop for about a second. Wrap every such run in `timeout`, because a compositor may stop frame callbacks for a window it does not show, and the program's own watchdog cannot fire while a buffer swap blocks.
- The `smoke` script drives the camera through synthetic input frames, the same path as the mouse. It writes `00-start.png` (3d preset), `01-orbit.png` (after an orbit drag), `02-topdown.png` (2d preset), `03-resized.png` (after the window is resized to 1024 x 640), and `04-zoomed.png` (after wheel steps). If the window does not report the new size within 120 frames, it prints the size it got and exits 3. Its screenshots include the panel.
- A screenshot is taken after the frame is completely drawn: the program flushes rlgl's render batch with `rlDrawRenderBatchActive`, then calls `TakeScreenshot` with an absolute path, before `EndDrawing`. Under Wayland the back buffer is undefined after the swap. If the file is missing or empty afterwards, the program exits 1. raylib's own F12 key is still active and writes `screenshotNNN.png` into the working directory. The spike's own captures do not use it.
- The scene is a ground grid and 36 boxes named `r1c1` to `r6c6`, drawn in the same way in both presets. The ground plane is raylib's X-Z plane and height is raylib's Y. Seen from above, +X is to the right and -Z is up on the screen.

| Input | 3d preset | 2d preset |
| --- | --- | --- |
| Left drag | Orbit around the target, with the pitch clamped | Pan |
| Right or middle drag | Pan in the ground plane | Pan |
| Wheel | Zoom | Zoom |
| F2 | Switch to 2d | Switch to 3d |

### Snapshots in the Viewer

With `-snapshot`, the viewer shows a real snapshot, to compare a 2d view with a 3d view of the containment layout ([initial-plan.md §9](initial-plan.md#9-implementation-sequence)). The snapshot is read, and the layout of every meaning is computed once, before the window opens. Switching the view or the meaning does not compute anything again.

- The headless part is the package `spikes/phase1-viewer/model` (the snapshot reader, the graph with its directory groups and import adjacency, and the layout). It imports only `core:` packages. Test it without a display:

  ```bash
  odin test spikes/phase1-viewer/model -vet -strict-style                              # fixtures only, about 10 ms
  YGGDRA_SPIKE_SNAPSHOTS=<dir> odin test spikes/phase1-viewer/model -vet -strict-style  # also the two real snapshots
  ```

  `<dir>` holds `x-tools-v0.52.0.jsonl` and `modernc-sqlite-v1.61.1.jsonl`, the snapshots of [initial-plan.md §9](initial-plan.md#9-implementation-sequence). Without the variable the real-snapshot test says that it is skipped.
- The layout puts the whole module in the square `[0, 1000]` x `[0, 1000]` of the model's x and y. The model's x and y are raylib's X and Z, and its z is raylib's Y. The 2d view is the Flat layout seen through the top-down orthographic preset. The 3d view is the chosen meaning, `layer` (a package's height is its import layer, and a declaration stands on its package) or `containment` (each containment level is a terrace above its parent), seen through the orbit preset at a fixed yaw of 45 and pitch of 35 degrees. Both views go through the same drawing code, which draws in passes (all solid boxes, then all outlines, then the edges), because rlgl ends a draw call at each change of primitive.
- Every group, package, declaration, and method is a box with an outline. The colors say what it is: group slate, package green, external package khaki, type violet, interface pink, function blue, method orange.
- Import edges are lines between the centers of the package boxes' tops. The edge mode is `module` (the default: between module packages), `all` (also to external packages), or `selection` (only the selection's edges). With a selection, what it imports and its outgoing edges are orange, what imports it and its incoming edges are cyan, the selection is magenta, and everything else is dimmed. A selected declaration or method shows the edges of its package. In mode `module`, external packages are neither colored nor framed.
- A package's name is drawn when its box is large enough on the screen to hold it, and always for the selection and the highlighted packages. Names of declarations, methods, and groups follow the same rule, so they appear when zoomed in far enough. A name that would overlap one drawn before it is left out. Hovering a box shows its name, kind, and ID. A click (press and release without a drag) selects the nearest box under the pointer, the deepest one when boxes nest, and a click on nothing clears the selection.
- The panel has a search box (case-insensitive substring of name or ID, at most 50 results, the ones whose name equals the text first), the 2d/3d switch, the meaning, the edge mode, the task mode, a task timer, the identity of the selection (ID, kind, and directory or file and line), and the containment tree, which is clipped to the rows on the screen. Selecting through the tree or the search frames the camera on the selection (a package with the packages it imports and that import it, a declaration alone). Selecting in the view does not move the camera. Switching the view, the meaning, or pressing F2 frames the selection, or the whole layout without one.
- In task mode the tree stops at packages and the search leaves out methods, so a task such as counting the methods of a type is answered from the view. The timer's Stop button prints `task-timer: view=<2d|3d-layer|3d-containment> seconds=<n.n>` on stdout, the only thing the viewer prints there besides `-stats`.
- The panel covers the left 260 pixels, so the camera fits the area to its right. In the 3d preset the clip planes follow the camera's distance: the fitted overview of x/tools is about 1,700 units away, the planes are then at 35 and 4,300, and a depth step is about 0.005 units, where raylib's default planes (0.05 and 4,000) would give about 3.6.
- `-stats` prints the snapshot's file name, module, node count, `imports` and `calls` edge counts, error and warning diagnostics, load time, the largest import layer, the peak resident memory (`VmHWM`), and for each meaning its layout time, the 16 hex digits of `layout_hash` as `hash`, and `small_cell_share` at 1280 x 800 with 2 pixels. Two runs differ only in the times and the memory.
- `-measure:<n>` draws the fitted overview of each view with edge mode `all` and the labels on, with the panel, discards 60 frames, and times `n` frames by wall clock without vsync or a frame-rate target. `-report:<file>` gets the median, 95th percentile, and maximum frame time per view, the window size, and the snapshot, as JSON. The views are `2d`, `3d-layer`, `3d-containment`, and a fourth, `2d-tree-expanded`, with the largest package open in the tree.
- The script `tasks` (x/tools only) selects each subject of the comparison tasks T1 to T3 of the plan, frames it with its highlighted neighbours, and writes `<task>-<slug>-<view>.png` for the views `2d`, `3d-layer`, and `3d-containment`. The slug is the ID without `go:` and the module path, with `/` and `#` replaced by `-`. The script `overview` writes `overview-<view>.png` for each view at the fitted overview, selects the package with the most children, and writes `largest-<view>.png`. The script `pick` clicks, hovers, types, and checks the result after each step; it exits 3 when a check fails.

| Input | Effect |
| --- | --- |
| Click in the view | Select the box under the pointer (or nothing) |
| Hover | Name, kind, and ID of the box |
| Click on a row of the tree or the search | Select it and frame the camera on it |
| Arrow of a tree row | Open or close it |
| F2, 2d/3d in the panel, meaning in the panel | Change the view; the camera frames the selection or the whole layout |

### Dear ImGui in the Spike

The vendored library, its build, the context, the backend, and the texture reset are described under [Dear ImGui](#dear-imgui) above. These facts belong to the spike only.

- The spike imports the bindings with the relative path `../../third_party/odin-imgui`. Its backend is [imgui_impl_raylib.odin](../spikes/phase1-viewer/imgui_impl_raylib.odin) and its `rlgl` declarations are in [rlgl.odin](../spikes/phase1-viewer/rlgl.odin), the originals that `core/ui` and `core/renderer` were ported from.
- The demo scene was affected by the texture state that the backend's reset fixes: since the panel was added, its ground grid (the first draw of the frame) was missing from the screenshots, and its boxes happened to sample opaque texels.
- Each frame goes: input, Dear ImGui's new frame, the panel, `imgui.Render`, the camera, the 3D scene, the overlay, the Dear ImGui draw, the screenshot, `EndDrawing`. So the screenshots show the panel.
- The panel is one Dear ImGui window at the left edge, 260 pixels wide and as high as the window. With the demo scene it has a text input that filters the tree by name, a 2d/3d switch, the frame time, and a tree of the demo scene (with a snapshot it is the panel of the previous section): a root, one node per row `r1` to `r6`, and one leaf per box. A filter shows the leaves whose name contains it, case-insensitively, and the rows that hold one, and opens those rows. Clicking a leaf selects its box, which the scene draws brighter with a white outline.
- The `ui` script feeds `Input_Frame`s into the backend and waits a few frames after each injection before it asserts what Dear ImGui and the camera did. In order: click the `r2` node (it is open); click the input and type `r2cx` (no name contains it, so the tree has no row); press Backspace (the text is `r2c` and the tree shows only the six boxes of row 2); press Escape (the program still runs, the input is inactive, and the text is empty again); click the input, type `r2c`, and press Enter (the input is inactive and the text stays); click the leaf `r2c3` (it is selected); turn the wheel over the panel (the camera does not change) and over the scene (it zooms); drag in the scene (the orbit changes); resize the window to 1024 x 640 (the panel lies inside it). It writes `00-start.png` to `09-resized.png`, one after each visible change, and exits 3 with `script: <step> failed: <reason>` when an assertion fails. It cannot test the path from the real keyboard and mouse into raylib, because no input-injection tool exists on this machine.
- The `-frames` runs put the pointer outside the window, so nothing is hovered.

## raylib Under Nix

- The upstream Odin distribution bundles prebuilt raylib libraries. nixpkgs' Odin deletes them and links `vendor:raylib` against the system raylib instead. The shell provides nixpkgs' raylib, and the shell's linker wrapper records its store path in the runpath of programs built there, so they run without `LD_LIBRARY_PATH`.
- nixpkgs' raylib uses nixpkgs' GLFW, which loads the X11, Wayland, and libGL libraries by store path. The GL drivers come from the system. On NixOS they are in `/run/opengl-driver` when `hardware.graphics.enable` is set. On other distributions they are not found without extra setup.
- nixpkgs' Odin also points `raygui` at a system library, which the shell does not provide. Programs that call no raygui procedures link without it.
- `vendor:raylib/rlgl` does not link under nixpkgs' Odin. The patch above leaves `rlgl/rlgl.odin` alone, and it still names `../linux/libraylib.a`, which nixpkgs deletes, so a program that imports it fails with `cannot find -l:.../vendor/raylib/rlgl//../linux/libraylib.a`. `libraylib.so` exports the `rl*` procedures, so [rlgl.odin](../core/renderer/rlgl.odin) in `core/renderer` declares each one it uses in a `foreign` block against `system:raylib`, with `link_prefix = "rl"`, and nothing imports `vendor:raylib/rlgl`. The spike's [rlgl.odin](../spikes/phase1-viewer/rlgl.odin) is the original that it was ported from.
- GLFW chooses between Wayland and X11 when raylib opens its window. GLFW 3.4 follows `XDG_SESSION_TYPE` when the matching `WAYLAND_DISPLAY` or `DISPLAY` is set, and otherwise tries Wayland first. In a Wayland session, `env XDG_SESSION_TYPE=x11` runs a program on X11 through XWayland. Unsetting `WAYLAND_DISPLAY` alone does not, because `libwayland` then connects to `wayland-0` anyway. raylib's INFO line `PLATFORM: DESKTOP (GLFW - <platform>)` names the result. On Wayland, raylib also logs `WARNING: GLFW: Error: 65548` three times at startup, because a Wayland client can neither read nor set its window position.
- Programs built in the shell refer to store paths. They are for local development, not for distribution. [Release](#release) builds the tarball for distributions without Nix, with raylib's own build and zig instead, and the [Nix package](#nix-package) is the way to run yggdra with Nix: it is built in the Nix sandbox, with its own raylib and a closure of store paths.

## Running Without a Display

A raylib program can be smoke-tested on a machine without a display, using a virtual X server and Mesa's software renderer from the pinned nixpkgs. Run this from the repository root, outside `nix develop`, and replace `./program` with the program to test:

```bash
mesa=$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#mesa)
xvfb=$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#xvfb-run)
LD_LIBRARY_PATH=$mesa/lib LIBGL_DRIVERS_PATH=$mesa/lib/dri \
  __EGL_VENDOR_LIBRARY_FILENAMES=$mesa/share/glvnd/egl_vendor.d/50_mesa.json \
  "$xvfb/bin/xvfb-run" -a -s '-screen 0 640x480x24' ./program
```

This exercises X11 with software rendering only. It says nothing about Wayland or about the GPU drivers of a real desktop.
