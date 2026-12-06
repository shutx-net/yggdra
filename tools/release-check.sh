#!/bin/sh
# Checks a release tarball on the system that runs this script: the check of docs/development.md#release
# that CI runs in an AlmaLinux 8 container, and that can be run on any glibc system.
#
# Usage: sh tools/release-check.sh <dist/yggdra-VERSION-linux-x86_64.tar.gz>
#
# It needs a Go of the same release as the flake's (the golden snapshot records it), Xvfb with Mesa's
# software OpenGL, and the X11 libraries that the README names. It needs no Nix, no git, and no network.
# One of its steps installs the tarball with install.sh of the repository, into a prefix of its own, and
# uninstalls it again.
# It runs the programs of the tarball, so run it only on a tarball that you built. It finds the repository
# from its own path and reads VERSION. Its own files are in a temporary directory that it removes on every
# way out. Xvfb makes /tmp/.X99-lock and /tmp/.X11-unix/X99, which it removes when it stops cleanly, and
# the programs that it runs write their caches under $HOME (the Go build cache, Mesa's shader cache).
#
# It keeps going after a failed step, so that one run shows every problem, and exits 1 when any step
# failed. A step that needs a failed one fails too. For each step it prints `release-check.sh: == <step>`,
# then `release-check.sh: ok <step> (<n>s)` or `release-check.sh: FAILED <step> (<n>s)`, in the manner of
# tools/check.sh. The last line is `release-check.sh: all checks passed`, or `release-check.sh: failed:`
# followed by the failed steps.
set -u

say() {
	echo "release-check.sh: $*"
}

if [ "$#" -ne 1 ]; then
	echo "usage: sh tools/release-check.sh <yggdra-VERSION-linux-x86_64.tar.gz>" >&2
	exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
tarball_dir=$(cd "$(dirname "$1")" && pwd) || exit 1
tarball=$tarball_dir/$(basename "$1")
[ -f "$tarball" ] || {
	echo "release-check.sh: $1 is not a file" >&2
	exit 1
}
[ -f "$root/VERSION" ] || {
	echo "release-check.sh: $root/VERSION does not exist" >&2
	exit 1
}
version=$(tr -d '\n' <"$root/VERSION")
display=:99
socket=/tmp/.X11-unix/X${display#:}

# Everything that the steps write goes here, and is removed on every way out, with the X server.
tmp=$(mktemp -d) || exit 1
xvfb_pid=
cleanup() {
	if [ -n "$xvfb_pid" ]; then
		kill "$xvfb_pid" 2>/dev/null
		wait "$xvfb_pid" 2>/dev/null
	fi
	rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# step <name> <command...>: runs the command in this shell, says how it ended, and remembers a failure.
failed=
step() {
	step_name=$1
	shift
	say "== $step_name"
	started=$(date +%s)
	if "$@"; then
		status=ok
	else
		status=FAILED
		failed="$failed $step_name"
	fi
	say "$status $step_name ($(($(date +%s) - started))s)"
}

# Name what is missing, instead of failing every step with "command not found".
tools() {
	missing=
	for tool in tar gzip go Xvfb timeout cmp ldd sed grep mktemp sleep kill find sort cat wc tr date basename dirname chmod sha256sum readlink; do
		command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
	done
	if [ -n "$missing" ]; then
		say "not found:$missing"
		return 1
	fi
	say "go: $(GOTOOLCHAIN=local go version)"
}

# The directory of the unpacked tarball, set by the unpack step. The steps that run its programs need it.
dir=
need_dir() {
	if [ -z "$dir" ]; then
		say "the tarball was not unpacked, so there is nothing to run"
		return 1
	fi
}

# What the tarball holds: one directory with the two programs, the documents, and the licenses.
unpack() {
	mkdir "$tmp/unpack" || return 1
	if ! tar -xzf "$tarball" -C "$tmp/unpack"; then
		say "tar cannot unpack $tarball"
		return 1
	fi
	find "$tmp/unpack" -mindepth 1 -maxdepth 1 | sed 's|.*/||' >"$tmp/top.out"
	if [ "$(wc -l <"$tmp/top.out")" -ne 1 ]; then
		say "the tarball must hold one top directory, and it holds: $(tr '\n' ' ' <"$tmp/top.out")"
		return 1
	fi
	top=$(cat "$tmp/top.out")
	if [ "$top" != "yggdra-$version-linux-x86_64" ] || [ ! -d "$tmp/unpack/$top" ]; then
		say "the top entry is $top, not the directory yggdra-$version-linux-x86_64"
		return 1
	fi
	problems=0
	for f in yggdra go-analyzer; do
		if [ ! -f "$tmp/unpack/$top/$f" ] || [ ! -x "$tmp/unpack/$top/$f" ]; then
			say "$top/$f is missing or not executable"
			problems=1
		fi
	done
	for f in README.md LICENSE THIRD-PARTY-NOTICES.md; do
		if [ ! -s "$tmp/unpack/$top/$f" ]; then
			say "$top/$f is missing or empty"
			problems=1
		fi
	done
	if [ ! -d "$tmp/unpack/$top/licenses" ]; then
		say "$top/licenses/ is missing"
		problems=1
	fi
	[ "$problems" -eq 0 ] || return 1
	dir=$tmp/unpack/$top
	find "$dir" -mindepth 1 -maxdepth 1 | sed 's|.*/||' | LC_ALL=C sort >"$tmp/top.out"
	say "unpacked $top: $(tr '\n' ' ' <"$tmp/top.out")"
}

# The system's glibc, which the tarball is built to run on from 2.28, and the libraries that yggdra needs
# at load time. (GLFW opens the X11 and OpenGL libraries later, and the windowed steps show whether it can.)
libraries() {
	need_dir || return 1
	say "system: $(getconf GNU_LIBC_VERSION 2>/dev/null || echo 'getconf is missing'); $(ldd --version 2>&1 | sed -n 1p)"
	if ! ldd "$dir/yggdra" >"$tmp/ldd.out" 2>&1; then
		cat "$tmp/ldd.out"
		say "ldd cannot read yggdra"
		return 1
	fi
	sed 's/^[[:space:]]*/  /' "$tmp/ldd.out"
	if grep 'not found' "$tmp/ldd.out"; then
		say "yggdra needs libraries that this system lacks"
		return 1
	fi
}

yggdra_version() {
	need_dir || return 1
	got=$("$dir/yggdra" version 2>&1)
	say "yggdra version: $got"
	if [ "$got" != "yggdra $version" ]; then
		say "expected 'yggdra $version'"
		return 1
	fi
}

# install.sh of the repository installs the real tarball (with the .sha256 beside it, as dist/ and a
# download have it) into a prefix of this script, and removes it again.
install_check() {
	need_dir || return 1
	prefix=$tmp/prefix
	if ! sh "$root/install.sh" --file "$tarball" --prefix "$prefix" >"$tmp/install.log" 2>&1; then
		sed 's/^/  /' "$tmp/install.log"
		say "install.sh --file exited with a failure"
		return 1
	fi
	sed 's/^/  /' "$tmp/install.log"
	problems=0
	got=$("$prefix/bin/yggdra" version 2>&1)
	say "installed yggdra version: $got"
	if [ "$got" != "yggdra $version" ]; then
		say "expected 'yggdra $version' from $prefix/bin/yggdra"
		problems=1
	fi
	if [ ! -x "$prefix/lib/yggdra/yggdra-$version-linux-x86_64/go-analyzer" ]; then
		say "$prefix/lib/yggdra/yggdra-$version-linux-x86_64/go-analyzer is missing or not executable"
		problems=1
	fi
	if ! sh "$root/install.sh" --uninstall --prefix "$prefix" >"$tmp/uninstall.log" 2>&1; then
		sed 's/^/  /' "$tmp/uninstall.log"
		say "install.sh --uninstall exited with a failure"
		return 1
	fi
	sed 's/^/  /' "$tmp/uninstall.log"
	if [ -e "$prefix/bin/yggdra" ] || [ -L "$prefix/bin/yggdra" ] || [ -e "$prefix/lib/yggdra" ]; then
		say "install.sh --uninstall left $prefix/bin/yggdra or $prefix/lib/yggdra"
		problems=1
	fi
	[ "$problems" -eq 0 ] || return 1
}

# The analyzer reports the Go release that built it, which must be that of the Go on this system: the
# golden snapshot of the next steps records it.
analyzer_version() {
	need_dir || return 1
	go_version=$(GOTOOLCHAIN=local go env GOVERSION | sed 's/ .*//')
	got=$("$dir/go-analyzer" -version 2>&1)
	say "go-analyzer -version: $got"
	if [ "$got" != "go-analyzer $version (built with $go_version)" ]; then
		say "expected 'go-analyzer $version (built with $go_version)', the Go of this system"
		return 1
	fi
}

# The golden snapshot records the Go release (context.go_version), so this compares bytes only when the Go
# of this system is the one that wrote it.
scan() {
	need_dir || return 1
	"$dir/yggdra" scan "$root/fixtures/go/calls" --output "$tmp/calls.jsonl" -- -goos linux -goarch amd64 >"$tmp/scan.log" 2>&1
	code=$?
	if [ "$code" -ne 0 ]; then
		tail -n 5 "$tmp/scan.log"
		say "yggdra scan exited $code"
		return 1
	fi
	if ! cmp "$tmp/calls.jsonl" "$root/fixtures/snapshots/golden/calls.jsonl"; then
		say "the snapshot differs from fixtures/snapshots/golden/calls.jsonl (the Go of this system is $(GOTOOLCHAIN=local go env GOVERSION))"
		return 1
	fi
	say "the snapshot equals fixtures/snapshots/golden/calls.jsonl ($(wc -c <"$tmp/calls.jsonl") bytes)"
}

# An X server that stops with the script. Mesa's software renderer draws into it.
xvfb() {
	if [ -e "$socket" ]; then
		say "display $display is already in use ($socket exists)"
		return 1
	fi
	Xvfb "$display" -screen 0 1280x800x24 -nolisten tcp >"$tmp/xvfb.log" 2>&1 &
	xvfb_pid=$!
	waited=0
	while [ ! -e "$socket" ]; do
		if ! kill -0 "$xvfb_pid" 2>/dev/null; then
			cat "$tmp/xvfb.log"
			say "Xvfb stopped"
			xvfb_pid=
			return 1
		fi
		if [ "$waited" -ge 10 ]; then
			cat "$tmp/xvfb.log"
			say "Xvfb made no socket in 10 s"
			return 1
		fi
		sleep 1
		waited=$((waited + 1))
	done
	say "Xvfb is up on $display after $waited s"
}

# windowed <name> <arguments of yggdra>...: a scripted run in the X server, with both streams in one log,
# as docs/development.md#scripted-runs saves them. The environment is explicit, so that a Wayland desktop
# cannot take the run. raylib's own last lines can follow yggdra's `yggdra: frames=` line in the log,
# because raylib's standard output reaches the file when the program exits, so the check is that the line
# is in the log.
windowed() {
	name=$1
	shift
	need_dir || return 1
	if [ -z "$xvfb_pid" ] || ! kill -0 "$xvfb_pid" 2>/dev/null; then
		say "there is no X server"
		return 1
	fi
	(
		unset WAYLAND_DISPLAY
		DISPLAY="$display" XDG_SESSION_TYPE=x11 timeout 180 "$dir/yggdra" "$@"
	) >"$tmp/$name.log" 2>&1
	code=$?
	say "$name: exit $code, $(wc -l <"$tmp/$name.log") lines of log"
	problems=0
	if [ "$code" -ne 0 ]; then
		say "$name exited $code (124 is the timeout)"
		problems=1
	fi
	if ! grep -F 'GLFW - X11' "$tmp/$name.log" >/dev/null; then
		say "$name: the log does not name 'GLFW - X11'"
		problems=1
	fi
	if ! grep -F 'yggdra: frames=' "$tmp/$name.log" >/dev/null; then
		say "$name: the log has no 'yggdra: frames=' line"
		problems=1
	fi
	shots=0
	empty=0
	for png in "$tmp/$name"/7?-*.png; do
		[ -e "$png" ] || continue
		shots=$((shots + 1))
		if [ ! -s "$png" ]; then
			say "$name: $(basename "$png") is empty"
			empty=$((empty + 1))
		fi
	done
	say "$name: $shots screenshots 70 to 79, $empty of them empty"
	if [ "$shots" -eq 0 ]; then
		say "$name: no screenshot 7?-*.png in $tmp/$name"
		problems=1
	fi
	[ "$empty" -eq 0 ] || problems=1
	if [ "$problems" -ne 0 ]; then
		tail -n 8 "$tmp/$name.log"
		return 1
	fi
}

open_window() {
	windowed open open "$root/fixtures/go/calls" --script calls --out-dir "$tmp/open" -- -goos linux -goarch amd64
}

view_window() {
	need_dir || return 1
	if [ ! -s "$tmp/calls.jsonl" ]; then
		say "the scan step wrote no snapshot to view"
		return 1
	fi
	windowed view view "$tmp/calls.jsonl" --script calls --out-dir "$tmp/view"
}

# A go command that reports a newer Go release than the one that built the analyzer must stop the analyzer
# before it lists any package. The fake answers the two `go env` queries and fails any other command.
newer_go() {
	need_dir || return 1
	mkdir -p "$tmp/fake/bin" "$tmp/fake/goroot/src" || return 1
	cat >"$tmp/fake/bin/go" <<EOF
#!/bin/sh
if [ "\$1" = list ]; then
	echo 'fake go: list ran' >&2
	exit 1
fi
case "\$3" in
GOMODCACHE) echo '{"GOCACHE":"$tmp/fake/gocache","GOMODCACHE":"$tmp/fake/gomodcache"}' ;;
*) echo '{"GOROOT":"$tmp/fake/goroot","GOVERSION":"go1.99.0"}' ;;
esac
EOF
	chmod +x "$tmp/fake/bin/go"
	PATH="$tmp/fake/bin:$PATH" "$dir/yggdra" scan "$root/fixtures/go/calls" --output "$tmp/fake.jsonl" -- -goos linux -goarch amd64 >"$tmp/fake.log" 2>&1
	code=$?
	sed 's/^/  /' "$tmp/fake.log"
	problems=0
	if [ "$code" -ne 1 ]; then
		say "yggdra scan exited $code, not 1"
		problems=1
	fi
	if ! grep -F 'go1.99.0' "$tmp/fake.log" >/dev/null; then
		say "the output does not name go1.99.0"
		problems=1
	fi
	if [ -e "$tmp/fake.jsonl" ]; then
		say "yggdra scan wrote a file"
		problems=1
	fi
	[ "$problems" -eq 0 ] || return 1
}

# For the record, and not judged: what the two windowed runs logged.
record() {
	for name in open view; do
		[ -f "$tmp/$name.log" ] || continue
		say "record of the $name log:"
		grep -E 'WARNING|ERROR' "$tmp/$name.log" | sed 's/^/  /'
		grep -E '> (Vendor|Renderer|Version):' "$tmp/$name.log" | sed 's/^/  /'
	done
}

step tools tools
step unpack unpack
step libraries libraries
step yggdra-version yggdra_version
step install install_check
step go-analyzer-version analyzer_version
step scan scan
step xvfb xvfb
step open open_window
step view view_window
step newer-go newer_go
record

if [ -n "$failed" ]; then
	say "failed:$failed"
	exit 1
fi
say "all checks passed"
