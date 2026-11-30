#!/bin/sh
# Build the static library that third_party/odin-imgui links: Dear ImGui's core sources and the
# dcimgui wrappers, compiled with g++ and archived with ar. It needs no network, Python, or clang.
#
# Usage: sh third_party/build-imgui.sh        (from any directory, inside the dev shell)
# Output: third_party/odin-imgui/imgui_linux_x64.a (imgui_linux_arm64.a on aarch64), which git
# ignores. Rerun it after a fresh clone and after any change under third_party/.
# Override the tools with CXX and AR.
set -eu

cxx=${CXX:-g++}
ar=${AR:-ar}

root=$(cd "$(dirname "$0")" && pwd)
imgui_dir=$root/imgui
wrapper_dir=$root/odin-imgui/dcimgui

# lib_name.odin in odin-imgui names the archive after the OS and the CPU.
case "$(uname -s)" in
Linux) ;;
*)
	echo "build-imgui.sh: only Linux is supported, not $(uname -s)" >&2
	exit 1
	;;
esac
case "$(uname -m)" in
x86_64 | amd64) arch=x64 ;;
aarch64 | arm64) arch=arm64 ;;
*)
	echo "build-imgui.sh: unsupported CPU $(uname -m)" >&2
	exit 1
	;;
esac
archive=$root/odin-imgui/imgui_linux_$arch.a

for tool in "$cxx" "$ar"; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "build-imgui.sh: $tool not found; run this inside the dev shell" >&2
		exit 1
	fi
done

# The objects go outside the repository and are removed on every way out.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# The defines odin-imgui's build.py passes for a build without Vulkan. IMGUI_IMPL_API only matters
# to the backend headers, which are not compiled here, and is kept to match upstream. build.py
# optimizes with -O3 on clang; -O2 is used here. The object paths collect in the positional
# parameters, so that a path with a space survives.
set --
for source in \
	"$imgui_dir/imgui.cpp" \
	"$imgui_dir/imgui_demo.cpp" \
	"$imgui_dir/imgui_draw.cpp" \
	"$imgui_dir/imgui_tables.cpp" \
	"$imgui_dir/imgui_widgets.cpp" \
	"$wrapper_dir/dcimgui_nodefaultargfunctions.cpp"; do
	object=$tmp/$(basename "$source" .cpp).o
	echo "build-imgui.sh: compiling $(basename "$source")"
	"$cxx" -c "$source" -o "$object" \
		-I "$imgui_dir" -I "$wrapper_dir" \
		-DIMGUI_DISABLE_OBSOLETE_FUNCTIONS '-DIMGUI_IMPL_API=extern"C"' \
		-std=c++11 -fPIC -fno-exceptions -fno-rtti -fno-threadsafe-statics -O2
	set -- "$@" "$object"
done

# An old archive must not keep members that are no longer built.
rm -f "$archive"
"$ar" rcs "$archive" "$@"
echo "build-imgui.sh: wrote $archive"
