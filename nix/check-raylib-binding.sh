#!/bin/sh
# Checks that the raylib that yggdra links is the version that vendor:raylib binds. vendor:raylib binds one
# raylib version, and linking another breaks the ABI without an error (docs/development.md#tool-versions).
# The flake check `raylib-binding` and the build of the Nix package (nix/package.nix) both run it.
#
# Usage: sh nix/check-raylib-binding.sh <path of vendor/raylib/raylib.odin> <raylib version>
#
# It exits 0 and prints nothing when the binding's VERSION constant equals the given version. It exits 1
# with a message on stderr when they differ, or when the binding has no such constant.
set -eu

if [ "$#" -ne 2 ]; then
	echo "usage: sh check-raylib-binding.sh <path of vendor/raylib/raylib.odin> <raylib version>" >&2
	exit 2
fi
binding=$1
want=$2

bound=$(sed -n 's/^VERSION[[:space:]]*::[[:space:]]*"\([^"]*\)".*/\1/p' "$binding" | sed -n 1p)
if [ "$bound" != "$want" ]; then
	echo "check-raylib-binding.sh: raylib $want does not match the version vendor:raylib binds: ${bound:-none}" >&2
	exit 1
fi
