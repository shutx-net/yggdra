#!/bin/sh
# Checks the Nix package of yggdra (nix/package.nix): the layout of its output, the two version lines, a
# scan of a fixture with no go command on PATH, and the refusal of a newer go command. The flake check
# `package` runs it in the Nix sandbox, offline, so it needs nothing but the package and the fixtures.
# (docs/development.md describes the package and the check.)
#
# Usage: sh nix/check-package.sh <package out> <version> <go version, e.g. go1.27.3> <fixtures root>
#
# <fixtures root> holds go/calls, go/dep, and snapshots/golden/calls.jsonl, laid out as in fixtures/. The
# golden snapshot records the Go release (context.go_version), so the scan step compares bytes only when
# the package's Go is the one that wrote it.
#
# It keeps going after a failed step, so that one run shows every problem, and exits 1 when any step
# failed. For each step it prints `check-package.sh: == <step>`, then `check-package.sh: ok <step>` or
# `check-package.sh: FAILED <step>`, in the manner of tools/check.sh. The last line is
# `check-package.sh: all checks passed`, or `check-package.sh: failed:` followed by the failed steps.
set -u

say() {
	echo "check-package.sh: $*"
}

if [ "$#" -ne 4 ]; then
	echo "usage: sh check-package.sh <package out> <version> <go version> <fixtures root>" >&2
	exit 2
fi
out=$1
version=$2
go_version=$3
fixtures=$4

# Everything that the steps write goes here, and is removed on every way out.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$tmp/home" "$tmp/work" || exit 1
HOME=$tmp/home
export HOME
cd "$tmp/work" || exit 1

# step <name> <command...>: runs the command in this shell, says how it ended, and remembers a failure.
failed=
step() {
	step_name=$1
	shift
	say "== $step_name"
	if "$@"; then
		status=ok
	else
		status=FAILED
		failed="$failed $step_name"
	fi
	say "$status $step_name"
}

# What the package holds: the two programs as regular files in libexec/yggdra (yggdra looks for
# go-analyzer next to its own real path, and never on PATH), and the wrapper as the only program in bin.
layout() {
	problems=0
	for f in yggdra go-analyzer; do
		p=$out/libexec/yggdra/$f
		if [ -L "$p" ] || [ ! -f "$p" ] || [ ! -x "$p" ]; then
			say "$p is not a regular executable file"
			problems=1
		fi
	done
	if [ ! -x "$out/bin/yggdra" ]; then
		say "$out/bin/yggdra is missing or not executable"
		problems=1
	fi
	if [ -e "$out/bin/go-analyzer" ] || [ -L "$out/bin/go-analyzer" ]; then
		say "$out/bin/go-analyzer exists"
		problems=1
	fi
	[ "$problems" -eq 0 ] || return 1
}

yggdra_version() {
	got=$("$out/bin/yggdra" version 2>&1)
	say "yggdra version: $got"
	if [ "$got" != "yggdra $version" ]; then
		say "expected 'yggdra $version'"
		return 1
	fi
}

analyzer_version() {
	got=$("$out/libexec/yggdra/go-analyzer" -version 2>&1)
	say "go-analyzer -version: $got"
	if [ "$got" != "go-analyzer $version (built with $go_version)" ]; then
		say "expected 'go-analyzer $version (built with $go_version)'"
		return 1
	fi
}

# The scan step relies on the wrapper's Go, so there must be none on PATH.
no_go() {
	if command -v go >/dev/null 2>&1; then
		say "a go command is on PATH: $(command -v go)"
		return 1
	fi
}

scan() {
	"$out/bin/yggdra" scan "$fixtures/go/calls" --output "$tmp/calls.jsonl" -- -goos linux -goarch amd64 >"$tmp/scan.log" 2>&1
	code=$?
	if [ "$code" -ne 0 ]; then
		tail -n 5 "$tmp/scan.log"
		say "yggdra scan exited $code"
		return 1
	fi
	if ! cmp "$tmp/calls.jsonl" "$fixtures/snapshots/golden/calls.jsonl"; then
		say "the snapshot differs from snapshots/golden/calls.jsonl"
		return 1
	fi
	say "the snapshot equals snapshots/golden/calls.jsonl ($(wc -c <"$tmp/calls.jsonl") bytes)"
}

# A go command that reports a newer Go release than the one that built the analyzer must stop the analyzer
# before it lists any package, and it comes before the wrapper's Go on PATH. The fake answers the two
# `go env` queries and fails any other command.
newer_go() {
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
	PATH="$tmp/fake/bin:$PATH" "$out/bin/yggdra" scan "$fixtures/go/calls" --output "$tmp/fake.jsonl" -- -goos linux -goarch amd64 >"$tmp/fake.log" 2>&1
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

step layout layout
step yggdra-version yggdra_version
step go-analyzer-version analyzer_version
step no-go no_go
step scan scan
step newer-go newer_go

if [ -n "$failed" ]; then
	say "failed:$failed"
	exit 1
fi
say "all checks passed"
