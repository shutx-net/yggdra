# Third-Party Code

Code that this repository builds on and did not write, copied from the archives named below: Dear ImGui and odin-imgui on 2026-11-30, and Hextra on 2026-12-07. Each directory keeps its upstream license file. The sources are the only authoritative copy: nothing here is generated except the static library that [build-imgui.sh](build-imgui.sh) builds, and git ignores that.

The decision to vendor Dear ImGui and its bindings, and what they replace, are in [initial-plan.md §9](../docs/initial-plan.md#9-implementation-sequence) (Phase 1, Dear ImGui) and §12, question 15. The commands to build and run are in [development.md](../docs/development.md#core-and-viewer). [Hextra](#hextra) is the theme of the user guide's site, not part of the program.

## imgui

Dear ImGui, the immediate-mode UI library.

| | |
| --- | --- |
| Source | `https://github.com/ocornut/imgui/archive/b916186e66aa3c02b72c6ca17455516512ed8049.tar.gz` |
| Version | Tag `v1.93.0-docking`, commit `b916186e66aa3c02b72c6ca17455516512ed8049` (the commit id that the archive carries in its header) |
| SHA-256 of the archive | `a8e9ed7adb544e2d528722e96a229272716fb9e220a4b9e2ceee5469d548f562` |
| License | MIT, Copyright (c) 2014-2026 Omar Cornut: `LICENSE.txt` |
| Files kept | `LICENSE.txt`, `imconfig.h`, `imgui.h`, `imgui.cpp`, `imgui_demo.cpp`, `imgui_draw.cpp`, `imgui_internal.h`, `imgui_tables.cpp`, `imgui_widgets.cpp`, `imstb_rectpack.h`, `imstb_textedit.h`, `imstb_truetype.h` |
| Files left out | `backends/`, `docs/`, `examples/`, `misc/`, and the repository's own metadata (`.github/`, `.gitignore`, and so on) |
| Local changes | None. Every kept file is byte-identical to the archive. |

`imgui_demo.cpp` is needed because the bindings' wrapper calls `ShowDemoWindow`. The viewer writes its own backend for raylib, [core/ui/imgui_impl_raylib.odin](../core/ui/imgui_impl_raylib.odin), which is the one that uses these bindings. The spike's [imgui_impl_raylib.odin](../spikes/phase1-viewer/imgui_impl_raylib.odin) is the original that it was ported from. So no file of `backends/` is used.

## odin-imgui

The Odin bindings for Dear ImGui, generated from Dear ImGui's headers by the upstream project, with the C wrapper (`dcimgui`) that the bindings call.

| | |
| --- | --- |
| Source | `https://gitlab.com/L-4/odin-imgui/-/archive/bbb0a7c6ed72dc80444eee6ce05238b55937dd53/odin-imgui-bbb0a7c6ed72dc80444eee6ce05238b55937dd53.tar.gz` |
| Version | Commit `bbb0a7c6ed72dc80444eee6ce05238b55937dd53` of 2026-11-17 (the commit id that the archive carries in its header). Its `build.py` names `imgui_version = "v1.93.0-docking"`, the version in `imgui/`. |
| SHA-256 of the archive | `d3958ea5c8bdb91cdc6661969b65907af46c765ff2536e0e0f0f2a0c4695db48` |
| License | MIT, Copyright (c) 2024 Trevin Sorenson: `LICENSE` |
| Files kept | `LICENSE`, `imgui.odin`, `imgui_internal.odin`, `imconfig.odin`, `imgui_manual.odin`, `lib_name.odin`, `dcimgui/dcimgui_nodefaultargfunctions.cpp`, `dcimgui/dcimgui_nodefaultargfunctions.h` |
| Files left out | The JSON metadata of `dcimgui/`, the wrapper of Dear ImGui's internal API (`dcimgui_nodefaultargfunctions_internal.*`), the prebuilt Windows library, `wasm/`, `examples/`, the `imgui_impl_*` packages (they are bindings to the C++ backends, which are not used), `imgui_js.odin`, `build.py`, `gen_odin.py`, and the README |
| Local changes | One line of `imgui.odin`, see below |

`imgui_internal.odin` is kept because `imgui.odin` uses types that it declares (`Context`, `DrawListSharedData`, `FontLoader`, `FontAtlasBuilder`, `TextFilterItem`, `DrawTextFlags`), and the package does not compile without them. Nothing in `core/` or in the spike calls an internal procedure, so the wrapper that implements those is not built.

### Local change

In `imgui.odin`, the foreign import for Linux names `"system:stdc++"` instead of `"system:c++"`:

```odin
foreign import lib { IMGUI_LIB_NAME, "system:stdc++" }
```

Reason: `system:c++` asks the linker for libc++, which is neither in the dev shell nor in the local Nix store, so the link fails. The dev shell's `g++` builds the library against libstdc++, which `system:stdc++` links. This is the only change to vendored code. It is a change of the link line, not of the bindings, and nothing else was needed to build and run the spike (fragility criterion F1 of [initial-plan.md §9](../docs/initial-plan.md#9-implementation-sequence)).

## The static library

`sh third_party/build-imgui.sh` compiles the five core sources of `imgui/` and `dcimgui_nodefaultargfunctions.cpp` with the dev shell's `g++` (`CXX` overrides it) and archives them with `ar` (`AR`) into `odin-imgui/imgui_linux_x64.a` (`imgui_linux_arm64.a` on aarch64), which is the name that `lib_name.odin` expects. It needs no network, Python, or clang, and may run from any directory. The flags follow `build.py` of odin-imgui for a build without Vulkan: `-DIMGUI_DISABLE_OBSOLETE_FUNCTIONS`, `-DIMGUI_IMPL_API=extern"C"`, `-std=c++11`, `-fPIC`, `-fno-exceptions`, `-fno-rtti`, `-fno-threadsafe-statics`. The differences: `g++` instead of clang, `-O2` instead of `-O3`, and no backend sources.

The library and the bindings must come from the same Dear ImGui version with the same defines, or struct layouts drift silently. `yggdra` and the spike call `imgui.CHECKVERSION()` at start, which stops the program when they differ.

## The Release

The release tarball ([development.md](../docs/development.md#release)) builds this code again: `tools/release.sh` unpacks `git archive HEAD` and runs `build-imgui.sh` there with `zig c++` as the compiler, so that the library needs only glibc 2.28. The library of the dev build is not touched, and no C++ runtime is linked: the archive needs nothing from libstdc++ but `__cxa_atexit`, which glibc provides. The tarball carries the licenses of the code of `imgui/` and `odin-imgui/` (`licenses/dear-imgui.txt`, `dear-imgui-stb.txt`, and `odin-imgui.txt`) with its other notices in `THIRD-PARTY-NOTICES.md`. `tools/release.sh` fails when this README no longer names the two commits above, as a reminder to read the new license files and update the notices.

The Nix package ([development.md](../docs/development.md#nix-package)) also builds this code, with `build-imgui.sh` run in its build, the stdenv's `g++` and `ar`, and so libstdc++, like the dev build. Nothing here changes for it.

## Updating Dear ImGui and odin-imgui

1. Download the new archives of both projects, check that the commit of `odin-imgui` generates its bindings for the Dear ImGui version that you take, and record their SHA-256 sums here.
2. Copy the same files into the same places, byte for byte, and apply the local change above again.
3. Run `sh third_party/build-imgui.sh`, build `yggdra`, and run its `panel` script on Wayland and on X11: `timeout 180 bin/yggdra view fixtures/snapshots/golden/basic.jsonl --script panel --out-dir <dir>`, and the same with `env XDG_SESSION_TYPE=x11` in front ([development.md](../docs/development.md#core-and-viewer)).
4. Record any further change to a vendored file in this document, with its reason.
5. Read the new license files, and change the notices in `tools/release.sh` if they say something else ([development.md](../docs/development.md#release)).

## hextra

Hextra, the Hugo theme of the user guide's site, which the project owner chose on 2026-12-07 for a site that looks like documentation: the sidebar, the table of contents, colored code, and the light and dark colors. [The Site](../docs/development.md#the-site) describes how the guide uses it. It is not part of the program: no build of yggdra, no release tarball, and no Nix package uses it, and the Nix package leaves it out of its source.

| | |
| --- | --- |
| Source | `https://github.com/imfing/hextra/archive/refs/tags/v0.13.0.tar.gz` |
| Version | Tag `v0.13.0`, commit `adf732f8d97cb8e149d4aba232a449d41cd9e38c` (the commit id that the archive carries in its header). Its `theme.toml` asks for Hugo 0.146.0 or newer, and the guide builds with the Hugo of the dev shell. |
| SHA-256 of the archive | `603dc5576aa1af84531e303ff376b0bff2213ee0391727a514e0d3bdd26ad006` |
| License | MIT, Copyright (c) 2023 Xin: `LICENSE` |
| Files kept | `LICENSE`, `theme.toml`, `hugo.toml`, `layouts/`, `assets/`, `i18n/`, `data/` |
| Files left out | `static/` (the theme's icons, logo, and web manifest, which the guide does not use), `docs/` and `examples/` (the theme's own site), `tests/`, `images/`, the README files, the files of the theme's development (`package.json`, `package-lock.json`, `postcss.config.mjs`, `playwright.config.ts`, `build.sh`, `dev.toml`, `netlify.toml`, `go.mod`, `.devcontainer/`, `.github/`, `.vscode/`, and the dotfiles), and its instructions for coding agents (`AGENTS.md`, `CLAUDE.md`) |
| Local changes | None. Every kept file is byte-identical to the archive. |

- The guide changes the theme from `docs/guide`, never here: the settings in `hugo.toml`, a link hook and a heading hook that replace the theme's (`layouts/_markup/`), a partial that replaces the theme's icons (`layouts/_partials/favicons.html`), and `assets/css/custom.css`, which the theme adds after its own stylesheet.
- `assets/css/compiled/main.css` is the theme's stylesheet as the theme's project builds it with Tailwind CSS. The site uses it as it is, so the build needs no Node.js and no PostCSS.
- The partials that load a script from a CDN (search, math, Mermaid, diagrams, galleries) run only when a page or the configuration asks for them. The guide asks for none, and `hugo.toml` turns the search off. `tools/guide-build.sh` fails when a page loads anything from another host, and `hugo.toml` lets the build fetch nothing.
- The site carries the theme's stylesheet and scripts, so it also carries this `LICENSE`, at `licenses/hextra.txt`. Its footer says "Powered by Hextra", with a link to the theme's repository.
- Nothing in `tools/release.sh` or the release tarball refers to this directory.

### Updating Hextra

1. Download the archive of the new tag, record its commit and SHA-256 sum here, and read its release notes for changes to the settings, the hooks, and the partials that the guide uses or replaces.
2. Replace the kept files and directories with the new ones, byte for byte, and leave out the same files.
3. Compare the theme's `layouts/_markup/render-heading.html` and `render-link.html` with the guide's own (`docs/guide/layouts/_markup/`), which copy the theme's markup for a heading, and the theme's `_partials/favicons.html` with the guide's.
4. Run `sh tools/guide-build.sh <destination>` in the dev shell, then preview the site and read a page of each language, in light and dark colors and on a narrow window ([development.md](../docs/development.md#the-site)).
5. Read the new `LICENSE`.
