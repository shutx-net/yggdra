# yggdra

yggdra is a local-first, native tool for exploring and auditing the architecture of a Go module. An analyzer records the packages, imports, declarations, and calls of the module with their source sites. A viewer shows them in 2D and in 3D, with the import layer as height. Everything runs on your machine, and nothing is sent anywhere.

The release is 0.x. While the data contract is at `schema_version` 0, a release reads the snapshots that the same release wrote, and no more ([the promise](docs/contract.md#snapshots-kept-outside-the-repository)). Releases are on [GitHub Releases](https://github.com/shutx-net/yggdra/releases), each with the tarball and its SHA-256. The documents linked below live in the source repository, not in the tarball.

## What It Needs

- Linux on x86-64, with a CPU of the x86-64-v2 level (SSE4.2 and POPCNT, about 2009 and later) and glibc 2.28 or later. This is the level of RHEL 8 and its rebuilds. No other platform is built or tested. This and the library list below are those of the release tarball. The [Nix package](#with-nix) brings its own libraries and its own Go from nixpkgs, and needs only Nix and, for `open` and `view`, GL drivers.
- For `open` and `view`, an X11 or Wayland desktop with OpenGL 3.3 and these libraries (GLFW opens them when the window opens):
  - X11: `libX11.so.6`, and `libGLX.so.0` or `libGL.so.1`.
  - Wayland: `libwayland-client.so.0`, `libwayland-cursor.so.0`, `libwayland-egl.so.1`, `libxkbcommon.so.0`, and `libEGL.so.1`.
  - Some more X libraries (Xrandr, Xinerama, Xcursor, Xi) only improve a feature. The full list is in [docs/development.md](docs/development.md#libraries).
- For `open` and `scan`, a `go` command on `PATH` of Go 1.27 or older. A newer one is refused, with the reason ([docs/go-analyzer.md](docs/go-analyzer.md#the-go-release)). Go 1.27 and 1.26 are tested; a Go older than 1.26 is expected to work but is not tested. The `go` line of the module's `go.mod` must not name a newer release than the `go` command, which is the `go` command's own rule. The analyzer downloads nothing, so the dependencies of the module must be in the module cache already: run `go mod download` in the module first.

`view` and `scan` do not need each other. `scan` opens no window, and `view` runs no analyzer.

## Install

### With Nix

On Nix and NixOS, run or install yggdra from the repository's flake. The release tarball and `install.sh` below do not run on NixOS, which has no `/lib64/ld-linux-x86-64.so.2`, so this is the way there.

```bash
nix run github:shutx-net/yggdra -- version
nix run github:shutx-net/yggdra -- open <dir> -- -goos linux -goarch amd64
nix profile add github:shutx-net/yggdra    # installs `yggdra` for the current user; older Nix calls it `nix profile install`, a deprecated alias in Nix 2.35
```

- Nix builds the package from source on first use, from the flake's pinned nixpkgs, so the first run takes a while. The package exists from the commit that added it on: the tag `v0.1.0` has none, so name a commit or use `main`.
- The program is wrapped so that the pinned Go 1.27 is added at the end of `PATH`. `open` and `scan` use your own `go` when you have one (a Go newer than 1.27 is still refused), and the pinned Go when you have none.
- On NixOS, the GL drivers for `open` and `view` come from `hardware.graphics.enable = true`. They are loaded with the flake's glibc and C++ runtime, so a NixOS whose nixpkgs is much newer than the flake's may fail to load them; only a NixOS of the same nixpkgs generation was tested. On another distribution with Nix, `scan` needs no GL and is expected to work, but `open` and `view` need GL drivers that Nix programs do not find; neither was tested there.
- `nix run` and `nix profile` need the `nix-command` and `flakes` features; without them in your Nix configuration, add `--extra-experimental-features 'nix-command flakes'`.
- Only `x86_64-linux` is built and run. The flake also defines the package for `aarch64-linux`, which is not built.
- What the package holds, and how it is built and checked: [docs/development.md](docs/development.md#nix-package).

### With the Release Tarball

The install script downloads a release, checks its SHA-256, and installs it for the current user. It needs `curl` (only to download), `tar`, `gzip`, `sha256sum`, `mktemp`, and `readlink`, and no root. Pipe it from the `main` branch into `sh`:

```bash
curl -fsSL https://raw.githubusercontent.com/shutx-net/yggdra/main/install.sh | sh                          # the latest release
curl -fsSL https://raw.githubusercontent.com/shutx-net/yggdra/main/install.sh | sh -s -- --version 0.1.0   # flags go after `sh -s --`
```

Or download it, read it, and run it:

```bash
curl -fsSLO https://raw.githubusercontent.com/shutx-net/yggdra/main/install.sh
sh install.sh                    # the latest release
sh install.sh --version 0.1.0    # a given release
sh install.sh --prefix ~/opt/yggdra
sh install.sh --file yggdra-<version>-linux-x86_64.tar.gz   # a tarball that you have, with the .sha256 file beside it; no download
sh install.sh --uninstall
```

It unpacks the release into `~/.local/lib/yggdra/yggdra-<version>-linux-x86_64`, links `~/.local/bin/yggdra` to it, checks that `yggdra version` runs, and keeps one version. `--prefix` replaces `~/.local`, and `--uninstall` takes the same `--prefix`. When `~/.local/bin` is not in `PATH`, it prints a line that says to add it. The details are in [docs/development.md](docs/development.md#the-install-script). It does not run on NixOS: use the [Nix package](#with-nix) there.

Without the script:

1. Download `yggdra-<version>-linux-x86_64.tar.gz` and `yggdra-<version>-linux-x86_64.tar.gz.sha256` of a release from [GitHub Releases](https://github.com/shutx-net/yggdra/releases) into one directory, and check the tarball there with `sha256sum -c yggdra-<version>-linux-x86_64.tar.gz.sha256`.
2. Unpack the tarball anywhere: `tar xzf yggdra-<version>-linux-x86_64.tar.gz`.
3. Keep `yggdra` and `go-analyzer` in the same directory. `yggdra` finds the analyzer next to its own file, and never searches `PATH`.
4. Optionally link `yggdra` into a directory on `PATH`, for example `ln -s "$PWD/yggdra-<version>-linux-x86_64/yggdra" ~/.local/bin/yggdra`. The analyzer is looked for next to the real file, so a symbolic link works.
5. Check it with `yggdra version`, which prints `yggdra <version>`.

To uninstall, run `sh install.sh --uninstall` (with the same `--prefix`), or, after the steps above, remove the directory and the link.

The tarball holds `yggdra`, `go-analyzer`, this README, `LICENSE` (MIT), `THIRD-PARTY-NOTICES.md`, and the license texts in `licenses/`.

To build a tarball from the source, run `nix develop .#release -c sh tools/release.sh` ([docs/development.md](docs/development.md#release)). It writes `dist/yggdra-<version>-linux-x86_64.tar.gz`.

## Use

```bash
# Analyze a module and open the viewer
yggdra open <dir> -- -goos linux -goarch amd64

# Analyze and save a snapshot, with no window
yggdra scan <dir> --output graph.jsonl -- -goos linux -goarch amd64

# Open a saved snapshot, offline
yggdra view graph.jsonl

yggdra help
yggdra version
```

- `open` runs the analyzer on `<dir>`, which is a Go module or a directory inside one, and shows the package graph. With `--output <file>` it also saves the snapshot.
- `scan` runs the analyzer and saves the snapshot. It exits 0 also when the snapshot has errors, and its summary line says that the analysis is incomplete.
- `view` reads and checks a saved snapshot and shows it.
- Everything after `--` goes to the analyzer unchanged, so `yggdra` knows none of its flags. `-goos linux -goarch amd64` selects the platform that is analyzed, and `-tags a,b` the build tags. `go-analyzer -version` and [docs/go-analyzer.md](docs/go-analyzer.md#command-line) have the rest.
- `help` prints every flag, such as `--view 2d|3d`, `--select <ID>`, and `--timeout <seconds>`. The statuses and messages are in [docs/core.md](docs/core.md#the-command-line).

In the window, drag with the left button to pan in 2D and to orbit in 3D, with the right button to pan, and use the wheel to zoom. Click selects a box, double-click expands or collapses it, and F2 switches between 2D and 3D. [docs/core.md](docs/core.md#input) has the controls and the panels.

The user guide covers the commands, the window, the panels, and common tasks: [English](https://shutx-net.github.io/yggdra/en/) and [日本語](https://shutx-net.github.io/yggdra/ja/), with its source in [docs/guide](docs/guide/index.md).

## Documents

- User guide: [English](https://shutx-net.github.io/yggdra/en/) and [日本語](https://shutx-net.github.io/yggdra/ja/), for the commands, the viewer window, the panels, and common tasks.
- [docs/core.md](docs/core.md): the command line, the viewer, and its input.
- [docs/contract.md](docs/contract.md): the snapshot format that the analyzer writes and the viewer reads.
- [docs/go-analyzer.md](docs/go-analyzer.md): what the Go analyzer loads and records.
- [docs/development.md](docs/development.md): the development environment, the checks, the release build, and how a release is published.
- [docs/initial-plan.md](docs/initial-plan.md): the design and the record of each phase.
- [third_party/README.md](third_party/README.md): the vendored code, with its licenses.
- [LICENSE](LICENSE): MIT. The tarball's `THIRD-PARTY-NOTICES.md` names the licenses of the code that the programs contain.
