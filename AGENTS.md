# Agent Instructions

These instructions apply to the entire repository. Keep this file short and repository-wide; put package-specific rules, interfaces, and procedures in dedicated documentation, then link them below.

## Project intent

- Build a local-first, native tool for exploring and auditing software architecture, including code written by AI agents.
- Odin owns the language-agnostic core and native graph viewer. Analyzers are separate processes; Go is the first supported language.
- Source files are the source of truth. Graphs, caches, and snapshots are derived artifacts, not authoritative definitions.
- Keep the MVP narrow. Do not add OpenAPI, IaC, more language analyzers, cloud dependencies, or a web UI unless requested.

## Architecture principles

- Separate **analysis**, **graph semantics**, **layout**, and **rendering**. No analyzer-specific logic in the core or visual styling in analyzer output.
- Keep analyzer integration language-neutral and process-isolated, using an explicit, versioned data contract.
- Model relationships precisely: preserve source locations and evidence; distinguish established facts from inferred or unresolved relationships.
- Prefer deterministic graph output, stable identities, and reproducible analysis over visual polish.
- Choose small, reversible implementations over speculative abstractions. Avoid introducing frameworks or dependencies without a concrete need.
- Treat analyzed code and plugin output as untrusted. Validate inputs, handle failures, avoid implicit code execution, and do not introduce unexpected network access.

## Working rules

- Inspect the actual repository, relevant documentation, and tests before changing code. Do not assume planned paths or commands already exist.
- Make focused changes; preserve unrelated work. Follow the conventions of the code you touch.
- For changes to shared contracts, update every affected producer, consumer, fixture, and test together; version breaking formats explicitly.
- Add or update meaningful tests for changed behavior. Prefer deterministic, offline tests; isolate GUI-dependent verification.
- Run the repository's documented formatting, build, lint, and test commands where applicable. Never invent commands or claim checks passed if they were not run.
- Report what changed, what was verified, and any limitations or unresolved assumptions.
- Never commit secrets, proprietary fixtures, generated build artifacts, or unnecessary dependencies.

## Detailed documentation

Package-specific instructions belong in separate documents, **not** in this file. Add Markdown links here as those documents are created, and read the relevant documents before editing their components.

- [Development environment](docs/development.md): the Nix dev shell, how tool versions are pinned, the commands that build, test, lint, format, and run the Go analyzer, the core, and the viewer (the viewer spike stays as a record), the rules check of `tools/corecheck`, shellcheck of the shell scripts, the user guide's rules, its check (`tools/guide-check.sh`), its site built with Hugo and the theme Hextra (`tools/guide-build.sh`), and its images (`tools/guide-images.sh`), the full check that CI runs (`tools/check.sh`), the Pages workflow that publishes the user guide, the release build of the portable tarball (`tools/release.sh`), its CI check on a distribution without Nix (`tools/release-check.sh`), how a release is published, the Nix package of the flake (`nix/package.nix`) and its checks, and the checks to run after changing the flake.
- [User guide](docs/guide/index.md): the guide for users of yggdra, in English (docs/guide/en) and Japanese (docs/guide/ja), built with Hugo and the theme in third_party/hextra, and published with GitHub Pages. The pages have no front matter: docs/guide/hugo.toml gives each page its title and order, so a new page or a changed first heading changes it too. A change to a command, a message, the viewer's input, panels, or colors updates both languages in the same change; docs/development.md#user-guide has the rules and the check.
- [Graph contract](docs/contract.md): how an analyzer is run, and the record stream analyzers write and the core reads. Read it before changing either side.
- [Go analyzer](docs/go-analyzer.md): how the Go analyzer loads a module and what it records. Read it before changing the analyzer or its fixtures.
- [Core and viewer](docs/core.md): the rules for the packages under `core/` (snapshot reader, graph, layout, analyzer run, command line, viewer, scripted runs), which `tools/corecheck` checks in its Packages section. Read it before changing anything under `core/` or `tools/corecheck`.
- [Third-party code](third_party/README.md): where the vendored code (Dear ImGui, its Odin bindings, and the guide's theme Hextra) comes from, its licenses, and its local changes. Read it before changing anything under `third_party/`.
- [Design and plan](docs/initial-plan.md): goals, MVP scope, architecture, implementation sequence, and open questions.

<!-- Add links to existing documentation here, e.g. - [Graph model](docs/graph.md). Do not add broken links. -->
