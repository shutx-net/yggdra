# Development Environment

The development tools come from the Nix flake at the repository root (`flake.nix` and `flake.lock`). The flake defines shells for `x86_64-linux` and `aarch64-linux`; only `x86_64-linux` has been run.

## Entering the Shell

```bash
nix develop
```

With direnv, run `direnv allow` once. The shell then loads whenever you enter the repository.

The shell provides Go, gopls, Odin, ols, odinfmt, and raylib. It sets `GOTOOLCHAIN=local`, so the `go` command never downloads another toolchain.

## Tool Versions

| Tool | Pinned by |
| --- | --- |
| Go | Minor version in `flake.nix` (`go_1_27`); patch version through `flake.lock` |
| Odin, ols, odinfmt, raylib, gopls | The nixpkgs revision in `flake.lock` |

`nix flake update` moves nixpkgs, and with it every tool except the Go minor version.

- Odin releases may break source compatibility. Treat a lock update that changes Odin's version as a code change: read the release notes and rebuild everything.
- `vendor:raylib` binds one raylib version, and linking a different one breaks the ABI without any error. The `raylib-binding` check in `nix flake check` fails when nixpkgs' raylib differs from the binding.

After changing `flake.nix` or `flake.lock`, run:

```bash
nix fmt
```

```bash
nix flake check --all-systems
```

## Go Analyzer

The Go analyzer is the Go module in `plugins/go-analyzer`. The repository root has no `go.mod`, so run these commands from that directory, inside the dev shell:

```bash
cd plugins/go-analyzer
go build                           # writes ./go-analyzer, which .gitignore ignores
go test ./...
go test -count=1 ./...             # the same, ignoring the test cache
go vet ./...
gofmt -l .                         # lists the files that need formatting
gofmt -w .                         # formats them
go test -run TestGolden -update .  # rewrites the golden snapshots
```

- `go test` builds no analyzer binary. The tests run the real `go` command on the fixture modules and on temporary modules, and they need no network and nothing outside the dev shell and the repository. The golden tests fix `-goos` and `-goarch`, so they pass on any host.
- The test cache does not see `fixtures/`, which lies outside the analyzer's module. After changing anything there, run `go test -count=1 ./...`.
- Golden snapshots are never edited by hand, and each change made by `-update` is reviewed against [go-analyzer.md](go-analyzer.md#tests). Every golden snapshot records the full version of the `go` command as `go_version`, so a change of the pinned Go version (see Tool Versions) changes all of them. Regenerate them in the same change.
- The analyzer's own dependencies, `golang.org/x/mod` and `golang.org/x/tools`, resolve from the module cache. The first build or test on a machine that lacks them fetches them from the module proxy, and nothing else in these commands uses the network. `go mod tidy -diff` checks `go.mod` and `go.sum`. Tidy also loads the tests of dependencies, so `go.sum` lists `github.com/google/go-cmp`, which only the tests of `golang.org/x/tools` import. With `GOPROXY=off`, the check works only when the module cache holds that module.

To run the analyzer on a module, build it and pass the module's directory. The record stream goes to stdout, so redirect it into a file outside the repository to keep it. The flags are listed in [go-analyzer.md](go-analyzer.md#command-line). This run compares its output with a golden snapshot and prints nothing when they are equal:

```bash
./go-analyzer -goos linux -goarch amd64 ../../fixtures/go/basic | cmp - ../../fixtures/snapshots/golden/basic.jsonl
```

The fixtures are in `fixtures/`:

| Path | Holds |
| --- | --- |
| `fixtures/go/<module>` | The modules that the analyzer reads. `dep` and `brokendep` are reached through `replace` directives and are not analyzed by themselves |
| `fixtures/snapshots/golden` | The analyzer's expected output for those modules, one `<name>.jsonl` each, compared byte for byte |
| `fixtures/snapshots/valid` | Streams that every reader must accept. `noncanonical.jsonl` is valid but breaks the canonical form on purpose |
| `fixtures/snapshots/invalid` | Streams that every reader must reject, each breaking one rule. `manifest.json` gives the expected `rule` and 1-based `line` of each, and the `limits` of the `limit-exceeded` samples |

- Nothing in the repository reads `valid` and `invalid` yet. The core's validator will ([initial-plan.md, §11](initial-plan.md#11-toolchain-and-testing)).
- The samples are byte-exact: `invalid-utf8.jsonl` holds an invalid UTF-8 byte, and `truncated-no-final-line-feed.jsonl` lacks its final line feed. Do not let an editor or a git attribute (`eol`, `text=auto`) normalize files under `fixtures/`.
- Do not run `gofmt -w` on `fixtures/go`. `basic/wide.go` is unformatted on purpose, and `broken/parseerr/parseerr.go` does not parse. Every other Go file there is formatted.

## raylib Under Nix

- The upstream Odin distribution bundles prebuilt raylib libraries. nixpkgs' Odin deletes them and links `vendor:raylib` against the system raylib instead. The shell provides nixpkgs' raylib, and the shell's linker wrapper records its store path in the runpath of programs built there, so they run without `LD_LIBRARY_PATH`.
- nixpkgs' raylib uses nixpkgs' GLFW, which loads the X11, Wayland, and libGL libraries by store path. The GL drivers come from the system. On NixOS they are in `/run/opengl-driver` when `hardware.graphics.enable` is set. On other distributions they are not found without extra setup.
- nixpkgs' Odin also points `raygui` at a system library, which the shell does not provide. Programs that call no raygui procedures link without it.
- Programs built in the shell refer to store paths. They are for local development, not for distribution.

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
