{
  description = "yggdra: a native viewer of the architecture of Go modules, and its development environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;
      # The MVP targets Linux only.
      forAllSystems =
        f:
        lib.genAttrs [
          "x86_64-linux"
          "aarch64-linux"
        ] (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # The program and the Go analyzer beside it (docs/development.md#nix-package). The dev shells below
      # are what to build and test it with.
      packages = forAllSystems (pkgs: rec {
        yggdra = pkgs.callPackage ./nix/package.nix { };
        default = yggdra;
      });

      devShells = forAllSystems (pkgs: {
        # Not mkShellNoCC: its linker setup hook puts raylib on the search path and runpath of Odin programs.
        default = pkgs.mkShell {
          packages = [
            pkgs.go_1_27
            pkgs.gopls
            # Provides staticcheck, built with nixpkgs' default Go (docs/development.md#tool-versions).
            pkgs.go-tools
            pkgs.odin
            # Also provides odinfmt.
            pkgs.ols
            pkgs.shellcheck
            # Builds and previews the site of the user guide (docs/development.md#user-guide).
            pkgs.hugo
          ];
          # nixpkgs' Odin links vendor:raylib against the system raylib instead of the bundled one.
          buildInputs = [ pkgs.raylib ];

          env.GOTOOLCHAIN = "local";
          # The analyzer's tests also run the analyzer with this go command of an older Go release
          # (docs/development.md#go-analyzer). It is not on PATH.
          env.YGGDRA_OLDER_GO = "${pkgs.go_1_26}/bin/go";
        };

        # Builds the release tarball with tools/release.sh (docs/development.md#release). It is a shell, not a
        # package. zig is the C and C++ compiler and linker, so that the program needs only glibc 2.28, and the
        # shell has no C compiler of its own. A null name leaves the attribute out, so it exists on x86_64-linux only.
        ${if pkgs.stdenv.hostPlatform.system == "x86_64-linux" then "release" else null} =
          pkgs.mkShellNoCC
            {
              packages = [
                pkgs.go_1_27
                pkgs.odin
                pkgs.zig
                pkgs.wayland-scanner
                pkgs.gnumake
                # readelf, nm, and objdump.
                pkgs.binutils
                pkgs.git
              ];

              env = {
                GOTOOLCHAIN = "local";
                # The pinned sources: the raylib that the default shell links, built again here, and the source
                # archives of Odin, Go, zig, and glibc, which hold the license texts of what the tarball carries.
                YGGDRA_RAYLIB_SRC = "${pkgs.raylib.src}";
                YGGDRA_ODIN_SRC = "${pkgs.odin.src}";
                YGGDRA_GO_SRC = "${pkgs.go_1_27.src}";
                YGGDRA_ZIG_SRC = "${pkgs.zig.src}";
                YGGDRA_GLIBC_SRC = "${pkgs.glibc.src}";
                # The headers of the X11 and Wayland libraries that raylib's bundled GLFW includes.
                YGGDRA_RELEASE_INCLUDE = lib.makeSearchPathOutput "dev" "include" [
                  pkgs.libx11
                  pkgs.libxrandr
                  pkgs.libxinerama
                  pkgs.libxcursor
                  pkgs.libxi
                  pkgs.libxext
                  pkgs.libxrender
                  pkgs.libxfixes
                  pkgs.xorgproto
                  pkgs.wayland
                  pkgs.libxkbcommon
                ];
              };
            };
      });

      checks = forAllSystems (
        pkgs:
        let
          package = self.packages.${pkgs.stdenv.hostPlatform.system}.yggdra;
          # Only what the check runs: the fixture that it scans and the snapshot that it compares with.
          fixtures = lib.fileset.toSource {
            root = ./fixtures;
            fileset = lib.fileset.unions [
              ./fixtures/go/calls
              ./fixtures/go/dep
              ./fixtures/snapshots/golden/calls.jsonl
            ];
          };
        in
        {
          # vendor:raylib binds one raylib version; linking another breaks the ABI without an error.
          raylib-binding = pkgs.runCommand "raylib-binding" { } ''
            sh ${./nix/check-raylib-binding.sh} ${pkgs.odin}/share/vendor/raylib/raylib.odin ${pkgs.raylib.version}
            touch $out
          '';

          # Builds the package and runs it offline in the sandbox, with no go command on PATH.
          package = pkgs.runCommand "yggdra-package-check" { } ''
            sh ${./nix/check-package.sh} ${package} ${package.version} go${pkgs.go_1_27.version} ${fixtures}
            touch $out
          '';
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
