#!/bin/sh
# Builds the release tarball: dist/yggdra-<VERSION>-linux-x86_64.tar.gz. docs/development.md#release
# describes the steps, the targets, and the reasons.
#
# Usage: nix develop .#release -c sh tools/release.sh           (from any directory in the repository)
#        sh tools/release.sh check <yggdra> <go-analyzer>       (inside the release shell: only the checks
#                                                                of the two programs, on files that exist)
#
# It builds the source of `git archive HEAD`, unpacked into a temporary directory that it removes on every
# way out, so changes that are not committed are not in the tarball (it warns when there are some). It
# writes dist/ and nothing else in the working tree, and it needs no root. It needs the release shell of
# flake.nix, which provides zig, Odin, Go, and the pinned sources that the YGGDRA_* variables name, and the
# network on a first run: the Nix cache for the shell, and the Go module proxy for the analyzer's modules.
#
# It stops at the first step that fails. The checks of the two programs run every rule before they fail, so
# that one run shows every problem.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)

say() {
	echo "release.sh: $*"
}

die() {
	echo "release.sh: $*" >&2
	exit 1
}

# need_tool <tool>...: names the first one that is missing, instead of failing in the middle of a build.
need_tool() {
	for tool in "$@"; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool not found; run this inside the release shell: nix develop .#release -c sh tools/release.sh"
	done
}

need_var() {
	for var in "$@"; do
		eval "value=\${$var:-}"
		[ -n "$value" ] || die "$var is not set; run this inside the release shell: nix develop .#release -c sh tools/release.sh"
	done
}

# What the checks require of yggdra. The glibc floor is the oldest release that the tarball promises (docs/
# development.md#release); the NEEDED list is what a glibc system always has.
glibc_floor=2.28
needed_allowed="libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 ld-linux-x86-64.so.2"
interpreter=/lib64/ld-linux-x86-64.so.2

failures=0
fail() {
	echo "release.sh: FAILED: $*" >&2
	failures=$((failures + 1))
}

# check_yggdra <file>: the rules of yggdra, one FAILED line for each that does not hold. It needs $tmp.
check_yggdra() {
	file=$1

	found=$(readelf -l "$file" | sed -n 's/.*Requesting program interpreter: \(.*\)]/\1/p')
	if [ "$found" != "$interpreter" ]; then
		fail "$file: the interpreter is '${found:-none}', not $interpreter"
	fi

	readelf -d "$file" >"$tmp/dynamic.out"
	if grep -E '\((RPATH|RUNPATH)\)' "$tmp/dynamic.out" >"$tmp/path.out"; then
		fail "$file: it has an RPATH or RUNPATH: $(sed 's/^ *//' "$tmp/path.out" | tr '\n' ' ')"
	fi
	sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' "$tmp/dynamic.out" >"$tmp/needed.out"
	while IFS= read -r lib; do
		case " $needed_allowed " in
		*" $lib "*) ;;
		*) fail "$file: NEEDED $lib is not one of: $needed_allowed" ;;
		esac
	done <"$tmp/needed.out"

	objdump -T "$file" >"$tmp/symbols.out"
	newest=$(grep -oE 'GLIBC_[0-9]+(\.[0-9]+)*' "$tmp/symbols.out" | sed 's/^GLIBC_//' | sort -Vu | tail -n 1)
	if [ -z "$newest" ]; then
		fail "$file: it references no GLIBC_ symbol version, so the check of the glibc floor means nothing"
	elif [ "$(printf '%s\n%s\n' "$newest" "$glibc_floor" | sort -V | tail -n 1)" != "$glibc_floor" ]; then
		fail "$file: it needs GLIBC_$newest, newer than the floor GLIBC_$glibc_floor: $(grep "GLIBC_$newest" "$tmp/symbols.out" | sed 's/.* //' | head -n 3 | tr '\n' ' ')"
	fi

	# yggdra is built for x86-64-v2, so it must hold no instruction that only x86-64-v3 and later CPUs have.
	# AVX, AVX2, FMA, and AVX-512 instructions, also the scalar ones such as vfmadd213ss or vdivsd, which use
	# only %xmm registers, have a mnemonic that starts with 'v'. The only other x86-64 mnemonics that start
	# with 'v' are verr and verw, and the virtualization instructions vm*, which no user program holds. The
	# integer instructions of x86-64-v3 have names of their own: those of BMI1 and BMI2 (andn, bextr, blsi,
	# blsmsk, blsr, bzhi, mulx, pdep, pext, rorx, sarx, shlx, shrx), lzcnt, and movbe. tzcnt is not among
	# them: it is `rep bsf`, which older CPUs run as bsf, and compilers emit it for x86-64-v2 too. In the
	# listing, a tab follows the address, and the mnemonic is the first word after it.
	objdump -d --no-show-raw-insn "$file" >"$tmp/disassembly.out"
	if awk -F'\t' 'NF >= 2 { split($2, word, " "); m = word[1]
			if ((m ~ /^v/ && m !~ /^ver[rw]$/) || m ~ /^(andn|bextr|blsi|blsmsk|blsr|bzhi|mulx|pdep|pext|rorx|sarx|shlx|shrx|lzcnt|movbe)$/) { if (!n) first = $0; n++ } }
		END { if (n) printf "%d instructions, the first is%s\n", n, first; exit !n }' "$tmp/disassembly.out" >"$tmp/vex.out"; then
		fail "$file: the code has instructions of x86-64-v3 (AVX, FMA, BMI, LZCNT, or MOVBE), which x86-64-v2 CPUs lack: $(sed 's/[[:space:]]\{1,\}/ /g' "$tmp/vex.out")"
	fi
}

# check_analyzer <file>: the analyzer is one static program that reports the version of the release and the
# Go release that built it.
check_analyzer() {
	file=$1
	# The first field of GOVERSION is the release. The rest can be " X:<experiments>" of the caller's
	# GOEXPERIMENT, which the build clears, and the golden snapshot records the release only.
	# tools/release-check.sh compares the same field.
	expected="go-analyzer $(tr -d '\n' <"$version_file") (built with $(go env GOVERSION | sed 's/ .*//'))"

	if readelf -l "$file" | grep -E '^ *INTERP' >/dev/null; then
		fail "$file: it has a program interpreter, so it is not statically linked"
	fi
	got=$("$file" -version 2>&1 || true)
	if [ "$got" != "$expected" ]; then
		fail "$file: -version prints '$got', not '$expected'"
	fi
}

# check_programs <yggdra> <go-analyzer>: both, and a non-zero status when any rule failed.
check_programs() {
	failures=0
	check_yggdra "$1"
	check_analyzer "$2"
	if [ "$failures" -ne 0 ]; then
		die "$failures rule(s) failed"
	fi
	say "ok: the checks of the two programs"
}

case "${1:-build}" in
check)
	[ "$#" -eq 3 ] || die "usage: sh tools/release.sh check <yggdra> <go-analyzer>"
	need_tool readelf objdump go sort sed grep tr mktemp
	tmp=$(mktemp -d)
	trap 'rm -rf "$tmp"' EXIT
	trap 'exit 1' HUP INT TERM
	version_file=$root/VERSION
	check_programs "$2" "$3"
	exit 0
	;;
build) ;;
*) die "usage: sh tools/release.sh [check <yggdra> <go-analyzer>]" ;;
esac

need_tool zig odin go make git tar gzip xz readelf objdump wayland-scanner sha256sum sort comm sed awk grep tr cmp cut cp chmod find head wc ls cat basename readlink mktemp nproc date
need_var YGGDRA_RAYLIB_SRC YGGDRA_ODIN_SRC YGGDRA_GO_SRC YGGDRA_ZIG_SRC YGGDRA_GLIBC_SRC YGGDRA_RELEASE_INCLUDE

# Everything that the build writes besides dist/ goes into $tmp. The store's sources are read-only, so a
# copy of one must be made writable before it can be removed.
tmp=$(mktemp -d)
cleanup() {
	chmod -R u+w "$tmp" 2>/dev/null || true
	rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# step <name> <command...>: runs the command with its output in a log, which is shown only when it fails.
step() {
	step_name=$1
	shift
	say "== $step_name"
	started=$(date +%s)
	if ! "$@" >"$tmp/$step_name.log" 2>&1; then
		tail -n 40 "$tmp/$step_name.log" >&2
		die "$step_name failed"
	fi
	say "ok $step_name ($(($(date +%s) - started))s)"
}

build_started=$(date +%s)

# The tracked files of HEAD are built, and nothing else. Changes that are not committed are not in the tarball.
if ! git -C "$root" diff --quiet HEAD --; then
	echo "release.sh: WARNING: tracked files differ from HEAD; those changes are not in the tarball" >&2
fi
commit=$(git -C "$root" rev-parse HEAD)
commit_time=$(git -C "$root" log -1 --format=%ct HEAD)
src=$tmp/src
mkdir "$src"
git -C "$root" archive HEAD -o "$tmp/src.tar"
tar -x -C "$src" -f "$tmp/src.tar"
version_file=$src/VERSION
version=$(tr -d '\n' <"$version_file")
name=yggdra-$version-linux-x86_64
say "building $name from commit $commit"

# zig is the C and C++ compiler and the linker. Its cache goes into $tmp, so that zig writes nothing to the
# home directory and every run builds the same. (The Go tool keeps its module and build caches where it
# always does.) -target names glibc 2.28, which the program then needs at the
# least, and -mcpu is the x86-64-v2 floor of the CPU.
ZIG_GLOBAL_CACHE_DIR=$tmp/zig-cache
ZIG_LOCAL_CACHE_DIR=$tmp/zig-cache-local
export ZIG_GLOBAL_CACHE_DIR ZIG_LOCAL_CACHE_DIR
zig=$(command -v zig)
target=x86_64-linux-gnu.$glibc_floor
w=$tmp/w
mkdir "$w"
printf '#!/bin/sh\nexec %s cc -target %s -mcpu=x86_64_v2 "$@"\n' "$zig" "$target" >"$w/cc"
printf '#!/bin/sh\nexec %s c++ -target %s -mcpu=x86_64_v2 "$@"\n' "$zig" "$target" >"$w/c++"
printf '#!/bin/sh\nexec %s ar "$@"\n' "$zig" >"$w/ar"
chmod +x "$w/cc" "$w/c++" "$w/ar"
say "zig $("$zig" version), target $target, x86_64_v2"

# Dear ImGui and the wrappers of odin-imgui, from the unpacked tree, so that the dev build's archive is not touched.
step imgui env CXX="$w/c++" AR="$w/ar" sh "$src/third_party/build-imgui.sh"

# The third-party code of raylib is not found by guessing at release time. tools/release-notices records
# each file, with its license text, and the build fails when raylib's sources name another one. The records
# are read from beside this script, not from the archive, so that a change of them can be built before it is
# committed. In CI the two are the same commit.
list=$here/release-notices/raylib-external.list
text_dir=$here/release-notices/raylib-external

entries() {
	grep -v -E '^(#|$)' "$list"
}

# text_name <path>: the name of the file that holds the recorded text of a path.
text_name() {
	echo "$1" | sed 's|^external/||; s|/|-|g'
}

# notice_text <path> <lines>: the lines of the pinned file, from a list of from-to ranges joined by ','.
notice_text() {
	old_ifs=$IFS
	IFS=,
	for range in $2; do
		IFS=$old_ifs
		sed -n "${range%-*},${range#*-}p" "$raylib/src/$1"
		IFS=,
	done
	IFS=$old_ifs
}

# The files that raylib's compiled sources name, against the recorded ones, and the recorded texts against the
# pinned source.
check_raylib_notices() {
	[ -f "$list" ] || die "$list is missing"
	entries >"$tmp/entries.out"
	cut -d'|' -f1 "$tmp/entries.out" | LC_ALL=C sort >"$tmp/recorded.out"
	(
		cd "$raylib/src"
		cat rcore.c platforms/rcore_desktop_glfw.c rshapes.c rtextures.c rtext.c rmodels.c rglfw.c rlgl.h |
			sed -n -E 's|^[[:space:]]*#[[:space:]]*include[[:space:]]+"(\.\./)?(external/[^"]*)".*|\2|p' |
			grep -v '^external/glfw/'
		ls external/glfw/deps/wayland/*.xml
	) | LC_ALL=C sort -u >"$tmp/included.out"
	if ! cmp -s "$tmp/recorded.out" "$tmp/included.out"; then
		LC_ALL=C comm -23 "$tmp/recorded.out" "$tmp/included.out" | sed 's|^|release.sh: recorded in raylib-external.list, but raylib 6.2 does not name it: |' >&2
		LC_ALL=C comm -13 "$tmp/recorded.out" "$tmp/included.out" | sed 's|^|release.sh: named by raylib 6.2, but not recorded in raylib-external.list: |' >&2
		die "tools/release-notices/raylib-external.list does not match the third-party files of raylib; record the license of each new one (docs/development.md#release)"
	fi
	while IFS='|' read -r path _ lines _; do
		[ -f "$raylib/src/$path" ] || die "$path is recorded in raylib-external.list, but the pinned raylib has no such file"
		[ "$lines" != - ] || continue
		notice_text "$path" "$lines" >"$tmp/notice.out"
		if ! cmp -s "$tmp/notice.out" "$text_dir/$(text_name "$path").txt"; then
			die "$text_dir/$(text_name "$path").txt is not lines $lines of $path in the pinned raylib; copy the lines again (docs/development.md#release)"
		fi
	done <"$tmp/entries.out"
	say "ok: the $(wc -l <"$tmp/recorded.out") third-party files of raylib are recorded, with their texts"
}

# After the build: the headers that the compiler read are those that the list marks as built, and every
# Wayland protocol file made its generated code. The tr splits the compiler's .d files at spaces and
# backslashes: '[\n*]' is a line feed for each character of the first set.
check_raylib_built() {
	cat "$raylib"/src/*.d | tr -s '\\ ' '[\n*]' | sed -n 's|^.*/src/||; /^external\//p' | grep -v '^external/glfw/' | LC_ALL=C sort -u >"$tmp/read.out"
	awk -F'|' '$2 == "yes" && $1 !~ /\.xml$/ { print $1 }' "$tmp/entries.out" | LC_ALL=C sort >"$tmp/marked.out"
	if ! cmp -s "$tmp/marked.out" "$tmp/read.out"; then
		LC_ALL=C comm -23 "$tmp/marked.out" "$tmp/read.out" | sed 's|^|release.sh: marked built in raylib-external.list, but the compiler did not read it: |' >&2
		LC_ALL=C comm -13 "$tmp/marked.out" "$tmp/read.out" | sed 's|^|release.sh: read by the compiler, but not marked built in raylib-external.list: |' >&2
		die "the built column of tools/release-notices/raylib-external.list is wrong"
	fi
	awk -F'|' '$2 == "yes" && $1 ~ /\.xml$/ { print $1 }' "$tmp/entries.out" | while IFS= read -r path; do
		base=$(basename "$path" .xml)
		[ -f "$raylib/src/$base-client-protocol-code.h" ] || die "$path is marked built, but raylib made no code from it"
	done
	say "ok: the compiler read the $(wc -l <"$tmp/marked.out") headers that the list marks as built"
}

# raylib 6.2 from the pinned source, built by its own Makefile with its bundled GLFW 3.5.1, for X11 and Wayland.
# Xlib's headers are needed to compile GLFW, and GLFW opens the libraries at run time. raylib's clipboard
# image support calls Xlib directly, which would make libX11 a dependency of the link, and yggdra never reads an
# image from the clipboard. The audio module is left out: yggdra plays no sound. -MMD lists the headers
# that each source includes.
raylib=$tmp/raylib
cp -r "$YGGDRA_RAYLIB_SRC" "$raylib"
chmod -R u+w "$raylib"
include_flags=
old_ifs=$IFS
IFS=:
for dir in $YGGDRA_RELEASE_INCLUDE; do
	include_flags="$include_flags -isystem $dir"
done
IFS=$old_ifs
raylib_version=$(sed -n 's/^#define RAYLIB_VERSION  *"\(.*\)"/\1/p' "$raylib/src/raylib.h")
glfw_header=$raylib/src/external/glfw/include/GLFW/glfw3.h
glfw_version=$(for part in MAJOR MINOR REVISION; do sed -n "s/^#define GLFW_VERSION_$part  *\([0-9]*\).*/\1/p" "$glfw_header"; done | tr '\n' . | sed 's/\.$//')
say "raylib $raylib_version, GLFW $glfw_version (bundled in raylib)"
check_raylib_notices
step raylib make -C "$raylib/src" PLATFORM=PLATFORM_DESKTOP_GLFW GLFW_LINUX_ENABLE_X11=TRUE GLFW_LINUX_ENABLE_WAYLAND=TRUE \
	RAYLIB_LIBTYPE=STATIC RAYLIB_MODULE_AUDIO=FALSE CC="$w/cc" AR="$w/ar" \
	CUSTOM_CFLAGS="$include_flags -DSUPPORT_CLIPBOARD_IMAGE=0 -MMD" -j"$(nproc)"
check_raylib_built

# Odin writes the objects of every package, and zig links them.
mkdir "$tmp/obj"
# step runs a function in the condition of an `if`, where `set -e` does nothing, so every command of a step
# function that can fail ends it with `|| exit 1` (the functions are subshells).
odin_build() (
	cd "$src" || exit 1
	odin build core/yggdra -build-mode:obj -out:"$tmp/obj/yggdra.o" -vet -strict-style -microarch:x86-64-v2 || exit 1
)
step odin odin_build
stage=$tmp/stage/$name
mkdir -p "$stage"
step link "$w/cc" -o "$stage/yggdra" "$tmp"/obj/*.o "$src/third_party/odin-imgui/imgui_linux_x64.a" "$raylib/src/libraylib.a" -lm -ldl -lpthread -lrt

# The analyzer is a static program: cgo is off, and the paths and the VCS state are not recorded. Every
# variable of the caller's Go environment that changes the binary is set here: GOAMD64=v1 is Go's default
# and is within the x86-64-v2 floor, GOFLAGS and GOEXPERIMENT are empty.
go_build() (
	cd "$src/plugins/go-analyzer" || exit 1
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1 GOFLAGS='' GOEXPERIMENT='' go build -trimpath -buildvcs=false -o "$stage/go-analyzer" . || exit 1
)
step go go_build

say "== checks of the two programs"
check_programs "$stage/yggdra" "$stage/go-analyzer"

# The notices. Every license text is copied from the pinned source of its component, and each copy first
# checks that the file still says what the notices say about it. When one does not, the license of a
# component changed or the component is a new one: read the file, then change the notices below.
say "== notices"
mkdir "$stage/licenses"
need_text() {
	grep -q -F "$2" "$1" || die "$1 does not contain '$2'; read the license and change the notices of tools/release.sh"
}
# put_license <source file> <name in licenses/> <text that the file must contain>
put_license() {
	[ -f "$1" ] || die "$1 does not exist; the notices name it"
	need_text "$1" "$3"
	cp "$1" "$stage/licenses/$2"
}
zlib_text="Permission is granted to anyone to use this software for any purpose"
mit_text="Permission is hereby granted, free of charge"
bsd_text="Neither the name of"

put_license "$YGGDRA_ODIN_SRC/LICENSE" odin.txt "Copyright (c) 2016-2025 Ginger Bill"
need_text "$stage/licenses/odin.txt" "Permission is granted to anyone to use this software for any purpose"
put_license "$YGGDRA_RAYLIB_SRC/LICENSE" raylib.txt "$zlib_text"
put_license "$YGGDRA_RAYLIB_SRC/src/external/glfw/LICENSE.md" glfw.txt "$zlib_text"
put_license "$src/third_party/imgui/LICENSE.txt" dear-imgui.txt "$mit_text"
put_license "$src/third_party/odin-imgui/LICENSE" odin-imgui.txt "$mit_text"
put_license "$YGGDRA_ZIG_SRC/LICENSE" zig.txt "The MIT License (Expat)"
# The Go distribution that nixpkgs installs has no LICENSE file, so the text comes from the source archive.
tar -xzOf "$YGGDRA_GO_SRC" go/LICENSE >"$stage/licenses/go.txt"
need_text "$stage/licenses/go.txt" "$bsd_text"
need_text "$stage/licenses/go.txt" "Copyright 2009 The Go Authors"

# The vendored Dear ImGui and odin-imgui are the ones that third_party/README.md describes.
need_text "$src/third_party/README.md" "bbb0a7c6ed72dc80444eee6ce05238b55937dd53"
need_text "$src/third_party/README.md" "b916186e66aa3c02b72c6ca17455516512ed8049"
imgui_version=$(sed -n 's/^#define IMGUI_VERSION  *"\(.*\)"/\1/p' "$src/third_party/imgui/imgui.h")

# Dear ImGui carries three stb files under their own notices.
for f in imstb_rectpack.h imstb_textedit.h imstb_truetype.h; do
	printf '==== third_party/imgui/%s ====\n' "$f"
	awk '/^This software is available under 2 licenses/ { start = NR - 2 } { line[NR] = $0 } END { if (!start) exit 1; for (i = start; i <= NR; i++) print line[i] }' "$src/third_party/imgui/$f"
	echo
done >"$stage/licenses/dear-imgui-stb.txt"

# Dear ImGui embeds two fonts as compressed data, each under the notice that imgui_draw.cpp states in the
# comment of its section: the lines between the two rules that follow the section's header, which a rule
# precedes (the index at the top of the file has no rule before its lines). Both blobs are
# in yggdra (nm shows proggy_clean_ttf_compressed_data and proggy_forever_minimal_ttf_compressed_data).
# font_notice <imgui_draw.cpp> <file name of the font>: fails when the section or its notice is not there.
font_notice() {
	awk -v section="$2" '
		{ after_rule = rule; rule = ($0 ~ /^\/\/-+$/) }
		state == 0 && after_rule && index($0, "[SECTION] Default font data (" section ")") { state = 1; next }
		state == 1 && rule { state = 2; next }
		state == 2 && rule { exit }
		state == 2 { print; found = 1 }
		END { exit !found }' "$1"
}
for font in ProggyClean.ttf ProggyForever-Regular-minimal.ttf; do
	printf '==== %s, in the comment of its section in third_party/imgui/imgui_draw.cpp ====\n' "$font"
	font_notice "$src/third_party/imgui/imgui_draw.cpp" "$font" || die "third_party/imgui/imgui_draw.cpp has no notice in the section of the font $font; read the file and change the notices of tools/release.sh"
	echo
done >"$stage/licenses/dear-imgui-fonts.txt"
need_text "$stage/licenses/dear-imgui-fonts.txt" "// MIT License / Copyright (c) 2004, 2005 Tristan Grimmer"
need_text "$stage/licenses/dear-imgui-fonts.txt" "// MIT license / Copyright (c) 2026 Disco Hello, Copyright (c) 2019,2023 Tristan Grimmer"
need_text "$stage/licenses/dear-imgui-fonts.txt" "https://github.com/bluescan/proggyfonts"
need_text "$stage/licenses/dear-imgui-fonts.txt" "https://github.com/ocornut/proggyforever"

# Odin's core:unicode is linked (nm shows its tables). generated.odin says that the tables come from
# UnicodeData.txt and PropList.txt of the Unicode Character Database, and holds the UNICODE LICENSE V3 in its
# header comment: from the line of its title to the last sentence, with the tab of the comment removed.
# tables.odin (of which only char_properties is linked), fold.odin, and the other files of core:unicode
# carry no notice.
unicode_src=$YGGDRA_ODIN_SRC/core/unicode/generated.odin
[ -f "$unicode_src" ] || die "$unicode_src does not exist; the notices name it"
need_text "$unicode_src" "generated from UnicodeData.txt and PropList.txt"
awk '/^[[:space:]]*UNICODE LICENSE V3[[:space:]]*$/ { on = 1 }
	on { sub(/^\t/, ""); print }
	on && /authorization of the copyright holder\.$/ { done = 1; exit }
	END { exit !done }' "$unicode_src" >"$stage/licenses/unicode.txt" || die "$unicode_src no longer holds the text of the UNICODE LICENSE V3, from its title to 'authorization of the copyright holder.'; read the file and change the notices of tools/release.sh"
need_text "$stage/licenses/unicode.txt" "Permission is hereby granted, free of charge, to any person obtaining a"
need_text "$stage/licenses/unicode.txt" "IN NO EVENT SHALL THE COPYRIGHT HOLDER"
unicode_copyright=$(sed -n 's/^.*\(Copyright © [0-9-]* Unicode, Inc\.\).*$/\1/p' "$stage/licenses/unicode.txt" | head -n 1)
[ -n "$unicode_copyright" ] || die "licenses/unicode.txt has no 'Copyright © <years> Unicode, Inc.' line; read $unicode_src and change the notices of tools/release.sh"

# raylib's third-party files that this build compiles, each under a heading.
while IFS='|' read -r path built lines version license _; do
	[ "$built" = yes ] && [ "$lines" != - ] || continue
	printf '==== %s (version %s; %s) ====\n' "$path" "$version" "$license"
	cat "$text_dir/$(text_name "$path").txt"
	echo
done <"$tmp/entries.out" >"$stage/licenses/raylib-external.txt"

# What zig links into every program: its own compiler-rt, and the glibc start files (crt1.o, from start-2.33.S,
# abi-note.S, and init.c) and the members of libc_nonshared.a that the link pulls in (elf-init-2.33.c, which
# gives __libc_csu_init and __libc_csu_fini, and io/stat-2.32.c, which gives stat; nm of yggdra shows them,
# and not atexit or the others). The Zig source holds the sources that zig builds them from. Each of these
# files adds the permission to link it into programs to the LGPL-2.1-or-later, except init.c, which holds
# one constant (_IO_stdin_used). The headers are copied, and the script fails when four of the five do not
# grant the permission.
glibc_top=$(tar -tJf "$YGGDRA_GLIBC_SRC" | head -n 1)
glibc_top=${glibc_top%/}
tar -xJOf "$YGGDRA_GLIBC_SRC" "$glibc_top/COPYING.LESSERv2" >"$stage/licenses/glibc-lgpl-2.1.txt"
need_text "$stage/licenses/glibc-lgpl-2.1.txt" "GNU LESSER GENERAL PUBLIC LICENSE"
need_text "$stage/licenses/glibc-lgpl-2.1.txt" "Version 2.1"
for f in sysdeps/x86_64/start-2.33.S csu/abi-note.S csu/init.c csu/elf-init-2.33.c io/stat-2.32.c; do
	[ -f "$YGGDRA_ZIG_SRC/lib/libc/glibc/$f" ] || die "$YGGDRA_ZIG_SRC/lib/libc/glibc/$f does not exist; the notices name it"
	printf '==== lib/libc/glibc/%s of the Zig source ====\n' "$f"
	sed -n '1,/\*\//p' "$YGGDRA_ZIG_SRC/lib/libc/glibc/$f"
	echo
done >"$stage/licenses/glibc-start-files.txt"
[ "$(grep -c 'gives you unlimited' "$stage/licenses/glibc-start-files.txt")" -eq 4 ] || die "the glibc files of zig changed: four of the five headers in glibc-start-files.txt (all but init.c) must grant the permission to link; read them and change the notices of tools/release.sh"

# The Go modules of go-analyzer, as `go version -m` lists them, are all of golang.org/x, which is BSD-3-Clause.
mod_cache=$(go env GOMODCACHE)
go version -m "$stage/go-analyzer" | awk '$1 == "dep" { print $2, $3 }' >"$tmp/go-modules.out"
[ -s "$tmp/go-modules.out" ] || die "go version -m lists no module of go-analyzer"
: >"$tmp/go-modules.md"
while read -r module module_version; do
	case "$module" in
	golang.org/x/*) ;;
	*) die "go-analyzer contains $module, which the notices do not know; read its license and change tools/release.sh" ;;
	esac
	file=$(echo "$module" | sed 's|/|-|g').txt
	put_license "$mod_cache/$module@$module_version/LICENSE" "go-$file" "$bsd_text"
	printf '| %s | %s | BSD-3-Clause | https://%s, through the Go module proxy | licenses/go-%s |\n' "$module" "$module_version" "$module" "$file" >>"$tmp/go-modules.md"
done <"$tmp/go-modules.out"

odin_path=$(readlink -f "$(command -v odin)")
odin_version=$(echo "$odin_path" | sed -n 's|.*/[0-9a-z]*-odin-\(dev-[^/]*\)/.*|\1|p')
[ -n "$odin_version" ] || odin_version=$(odin version | sed 's/^odin version //')
go_version=$(go env GOVERSION | sed 's/ .*//')
yggdra_needed=$(readelf -d "$stage/yggdra" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | sort | tr '\n' ' ' | sed 's/ $//; s/ /, /g')
[ -n "$yggdra_needed" ] || die "readelf lists no NEEDED entry of yggdra"
zig_version=$("$zig" version)

{
	cat <<'EOF'
# Third-Party Notices

yggdra is licensed under the MIT License (the file LICENSE). This archive holds two programs, `yggdra` and `go-analyzer`, and they contain the third-party code that is named below. The text of each license is in `licenses/`. Each text was copied from the pinned source of the component when the archive was built, and none was retyped.

## yggdra

The program is written in Odin and linked statically with raylib, GLFW, and Dear ImGui. It needs only glibc and the system's X11 or Wayland and OpenGL libraries.

| Component | Version | License | Where it comes from | License text |
| --- | --- | --- | --- | --- |
EOF
	printf '| Odin: the base, core, and vendor:raylib packages that yggdra imports | %s | zlib-style license, Copyright (c) 2016-2025 Ginger Bill | https://github.com/odin-lang/Odin | licenses/odin.txt |\n' "$odin_version"
	printf '| Odin'"'"'s core:unicode: its tables of character classes (used by is_letter, is_upper, is_number, is_print, and the others), which Odin generated from UnicodeData.txt and PropList.txt of the Unicode Character Database | the files that core/unicode/generated.odin of Odin %s names | UNICODE LICENSE V3, %s | https://www.unicode.org/license.txt, in core/unicode/generated.odin of Odin | licenses/unicode.txt |\n' "$odin_version" "$unicode_copyright"
	printf '| raylib | %s | zlib/libpng-style license, Copyright (c) 2013-2026 Ramon Santamaria | https://github.com/raysan5/raylib | licenses/raylib.txt |\n' "$raylib_version"
	printf '| GLFW, as bundled in raylib | %s | zlib/libpng-style license | https://github.com/glfw/glfw, in src/external/glfw of raylib | licenses/glfw.txt |\n' "$glfw_version"
	printf '| The third-party files of raylib that are compiled into yggdra (see the next table) | as listed | as listed | src/external of raylib | licenses/raylib-external.txt |\n'
	printf '| Dear ImGui | %s (tag v1.93.0-docking) | MIT License, Copyright (c) 2014-2026 Omar Cornut | https://github.com/ocornut/imgui | licenses/dear-imgui.txt |\n' "$imgui_version"
	printf '| The stb_rect_pack, stb_textedit, and stb_truetype files of Dear ImGui (imstb_*.h) | as in the files | MIT or public domain (Unlicense), Copyright (c) 2017 Sean Barrett | https://github.com/ocornut/imgui | licenses/dear-imgui-stb.txt |\n'
	printf '| The fonts ProggyClean (ProggyClean.ttf) and ProggyForever (ProggyForever-Regular-minimal.ttf), embedded as compressed data in imgui_draw.cpp of Dear ImGui. The notices in that file name the license and the copyright, and hold no permission text: the MIT permission text of licenses/dear-imgui.txt is the one that applies | as in the file | ProggyClean: MIT License, Copyright (c) 2004, 2005 Tristan Grimmer. ProggyForever: MIT license, Copyright (c) 2026 Disco Hello, Copyright (c) 2019,2023 Tristan Grimmer | https://github.com/bluescan/proggyfonts and https://github.com/ocornut/proggyforever | licenses/dear-imgui-fonts.txt |\n'
	printf '| odin-imgui: the Odin bindings and the dcimgui wrapper of Dear ImGui | commit bbb0a7c6ed72dc80444eee6ce05238b55937dd53 | MIT License, Copyright (c) 2024 Trevin Sorenson | https://gitlab.com/L-4/odin-imgui | licenses/odin-imgui.txt |\n'
	printf '| compiler-rt of Zig, which links the program: integer and floating-point helper functions | %s | MIT License (Expat), Copyright (c) Zig contributors | https://codeberg.org/ziglang/zig | licenses/zig.txt |\n' "$zig_version"
	printf '| The glibc start files (crt1.o) and the static parts of libc (libc_nonshared.a: __libc_csu_init, __libc_csu_fini, and stat) that the link pulls in, built by Zig from its copy of the glibc sources | glibc sources of Zig %s | GNU Lesser General Public License, version 2.1 or later. Every one of these files but init.c (one constant, _IO_stdin_used) adds an unlimited permission to link its compiled version into programs, which the headers in licenses/glibc-start-files.txt state | https://codeberg.org/ziglang/zig (lib/libc/glibc) and https://sourceware.org/glibc/ | licenses/glibc-lgpl-2.1.txt and licenses/glibc-start-files.txt |\n' "$zig_version"
	printf '\n'
	printf 'The program needs these libraries of the system when it starts (the NEEDED entries of yggdra, as readelf -d lists them): %s. At run time GLFW loads the system'"'"'s X11, Wayland, and OpenGL libraries. They are not part of this archive.\n' "$yggdra_needed"
	cat <<'EOF'

The audio module of raylib is not built, so miniaudio and the audio decoders of raylib are not in the program.

### The third-party files of raylib that are compiled into yggdra

raylib 6.2 includes these single-file libraries from src/external, and its bundled GLFW generates code from these Wayland protocol files. The build checked that the compiler read exactly these headers. The texts are in `licenses/raylib-external.txt`, each under the name of its file. Some of the files contain code of others, which their texts name: jsmn in cgltf.h, the Khronos platform header in glad.h, and the Xoshiro128** and SplitMix64 generators in rprand.h.

| File | Version | License | Copyright |
| --- | --- | --- | --- |
EOF
	awk -F'|' '$2 == "yes" { printf "| %s | %s | %s | %s |\n", $1, $4, $5, $6 }' "$tmp/entries.out"
	cat <<'EOF'

## go-analyzer

The program is written in Go and linked statically. It contains the Go standard library and runtime, and these modules.

| Component | Version | License | Where it comes from | License text |
| --- | --- | --- | --- | --- |
EOF
	printf '| The Go standard library and runtime | %s | BSD-3-Clause | https://go.dev | licenses/go.txt |\n' "$go_version"
	cat "$tmp/go-modules.md"
} >"$stage/THIRD-PARTY-NOTICES.md"

# The two documents of the repository, and the modes: 0755 for the two programs, 0644 for files, 0755 for directories.
cp "$src/README.md" "$src/LICENSE" "$stage/"
find "$stage" -type d -exec chmod 755 {} +
find "$stage" -type f -exec chmod 644 {} +
chmod 755 "$stage/yggdra" "$stage/go-analyzer"

# The tarball: sorted names, no owner, the time of the commit, and no name or time in the gzip header.
say "== tarball"
dist=$root/dist
mkdir -p "$dist"
tarball=$dist/$name.tar.gz
tar --format=gnu --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$commit_time" -C "$tmp/stage" -cf "$tmp/$name.tar" "$name"
gzip -n -c "$tmp/$name.tar" >"$tarball"
(cd "$dist" && sha256sum "$name.tar.gz" >"$name.tar.gz.sha256")
say "built in $(($(date +%s) - build_started))s"
say "raylib $raylib_version with GLFW $glfw_version, zig $zig_version, target glibc $glibc_floor, $go_version, Odin $odin_version"
say "tarball: $tarball"
say "sha256: $(cat "$dist/$name.tar.gz.sha256")"
