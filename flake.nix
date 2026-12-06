{
  description = "yggdra development environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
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

      checks = forAllSystems (pkgs: {
        # vendor:raylib binds one raylib version; linking another breaks the ABI without an error.
        raylib-binding = pkgs.runCommand "raylib-binding" { } ''
          binding=${pkgs.odin}/share/vendor/raylib/raylib.odin
          if ! grep -Eq '^VERSION[[:space:]]*::[[:space:]]*"${lib.escapeRegex pkgs.raylib.version}"' "$binding"; then
            echo "raylib ${pkgs.raylib.version} does not match the version vendor:raylib binds:" >&2
            grep -E '^VERSION[[:space:]]*::' "$binding" >&2
            exit 1
          fi
          touch $out
        '';
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
