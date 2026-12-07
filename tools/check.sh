#!/bin/sh
# The full check: every check of docs/development.md that needs neither a display nor anything
# outside the repository and the Go module proxy, the offline test of install.sh, and the check and
# the build of the user guide. CI runs it, and docs/development.md#full-check lists what it runs.
#
# Usage: sh tools/check.sh                   (from any directory, inside the dev shell)
#        nix develop -c sh tools/check.sh    (from the repository root, outside the dev shell)
#
# It keeps going after a failed step, so that one run shows every problem, and exits 1 when any step
# failed. A step that needs a failed one (the tests after a failed build) fails too. It writes
# bin/go-analyzer, bin/yggdra, and third_party/odin-imgui/imgui_linux_x64.a, which git ignores, and
# everything else to a temporary directory that it removes. It needs no git, so it also runs in a
# copy made by git archive. It never formats a file, rewrites a snapshot, or opens a window.
set -u

root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
cd "$root" || exit 1

# Name what is missing, instead of failing every step with "command not found". build-imgui.sh
# checks g++ and ar itself.
for tool in go gofmt staticcheck odin odinfmt g++ shellcheck hugo; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "check.sh: $tool not found; run this inside the dev shell: nix develop -c sh tools/check.sh" >&2
		exit 1
	fi
done
# Without it the tests of the analyzer with an older Go release would pass by being skipped.
if [ -z "${YGGDRA_OLDER_GO:-}" ]; then
	echo "check.sh: YGGDRA_OLDER_GO is not set; run this inside the dev shell: nix develop -c sh tools/check.sh" >&2
	exit 1
fi
echo "check.sh: $(go version), $(odin version), $(nproc) CPUs, older Go: $("$YGGDRA_OLDER_GO" env GOVERSION)"

# Everything that the checks write besides the three ignored files goes here, and is removed on
# every way out.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# The Odin packages whose tests run, in the order of Test in docs/development.md. test_list fails
# when a package with tests is missing here, and a package that gets tests is added here and to
# Test in the same change.
packages="core/snapshot core/graph core/layout core/plugin core/view core/renderer core/yggdra tools/corecheck"

# step <name> <command...>: runs the command, says how it ended, and remembers a failure.
failed=
step() {
	name=$1
	shift
	echo "check.sh: == $name"
	start=$(date +%s)
	if "$@"; then
		status=ok
	else
		status=FAILED
		failed="$failed $name"
	fi
	echo "check.sh: $status $name ($(($(date +%s) - start))s)"
}

# gofmt -l and the format loop of docs/development.md exit 0 when they list files, so a listed
# file fails here.
gofmt_check() {
	gofmt -l plugins/go-analyzer >"$tmp/gofmt.out" || return 1
	if [ -s "$tmp/gofmt.out" ]; then
		sed 's/^/unformatted: /' "$tmp/gofmt.out"
		return 1
	fi
}

odinfmt_check() {
	find core tools -name '*.odin' | LC_ALL=C sort | while IFS= read -r f; do
		odinfmt "$f" | cmp -s - "$f" || echo "unformatted: $f"
	done >"$tmp/odinfmt.out"
	if [ -s "$tmp/odinfmt.out" ]; then
		cat "$tmp/odinfmt.out"
		return 1
	fi
}

staticcheck_check() {
	(cd plugins/go-analyzer && staticcheck ./...)
}

# Every shell script outside hidden directories, which hold git's files and, in a checkout that has
# them, other worktrees with their own copies of the scripts. No script found fails, so that the step
# cannot pass by checking nothing.
shellcheck_check() {
	find . -name '.?*' -prune -o -name '*.sh' -type f -print >"$tmp/scripts.out" || return 1
	if [ ! -s "$tmp/scripts.out" ]; then
		echo "no shell script found"
		return 1
	fi
	find . -name '.?*' -prune -o -name '*.sh' -type f -exec shellcheck {} +
}

# A package with tests that is not in $packages would pass without its tests ever running.
test_list() {
	find core tools -name '*_test.odin' | sed 's|/[^/]*$||' | LC_ALL=C sort -u >"$tmp/with-tests.out"
	for p in $packages; do echo "$p"; done | LC_ALL=C sort -u >"$tmp/listed.out"
	LC_ALL=C comm -23 "$tmp/with-tests.out" "$tmp/listed.out" >"$tmp/unlisted.out"
	if [ -s "$tmp/unlisted.out" ]; then
		sed 's|^|not in the list of packages of tools/check.sh: |' "$tmp/unlisted.out"
		return 1
	fi
}

# odin_test <package> [NAME=value...]: odin test with the documented flags. Without the define,
# odin test only logs a leak or a bad free as a [WARN ] line and passes the test. -out puts the
# executable of a failed run in $tmp, where the working directory would keep it. env sets the
# variables, because a prefix assignment on a function is unspecified in POSIX.
odin_test() {
	package=$1
	shift
	env "$@" odin test "$package" -vet -strict-style -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$tmp/$(basename "$package")"
}

# The order is that of docs/development.md: the Go analyzer, Build, Test, Format, Shell Scripts, the
# user guide, then the test of the install script (Release). The Dear ImGui library comes before the Odin build, which
# links it, and the analyzer comes before the two tests that run it.
step gofmt gofmt_check
step go-vet go -C plugins/go-analyzer vet ./...
step staticcheck staticcheck_check
step go-test go -C plugins/go-analyzer test -count=1 ./...
step go-mod-tidy go -C plugins/go-analyzer mod tidy -diff
step build-imgui sh third_party/build-imgui.sh
mkdir -p bin
step go-build go -C plugins/go-analyzer build -o ../../bin/go-analyzer .
step odin-build odin build core/yggdra -out:bin/yggdra -vet -strict-style
step test-list test_list
for p in $packages; do
	step "odin-test-$p" odin_test "$p"
done
step odin-test-core/plugin-analyzer odin_test core/plugin YGGDRA_ANALYZER="$root/bin/go-analyzer"
step odin-test-core/yggdra-analyzer odin_test core/yggdra YGGDRA_ANALYZER="$root/bin/go-analyzer"
step odinfmt odinfmt_check
step shellcheck shellcheck_check
step guide-check sh tools/guide-check.sh
step guide-build sh tools/guide-build.sh "$tmp/guide-site"
step install-test sh tools/install-test.sh

if [ -n "$failed" ]; then
	echo "check.sh: failed:$failed"
	exit 1
fi
echo "check.sh: all checks passed"
