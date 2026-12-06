#!/bin/sh
# Tests install.sh of the repository root: docs/development.md#the-install-script describes both.
#
# Usage: sh tools/install-test.sh                   (from any directory)
#        nix develop -c sh tools/install-test.sh    (from the repository root, outside the dev shell)
#
# It needs no network and no real curl: a fake curl and a fake uname come first on PATH, and the fake
# curl serves files from a directory of the test. It builds its own fake release tarballs (shell scripts
# in place of the programs), and it never reads dist/. It runs install.sh only with its own HOME, a
# directory in its temporary directory, so the real ~/.local is never touched. Everything that it writes
# is in that temporary directory, which it removes on every way out.
#
# It keeps going after a failed case, so that one run shows every problem, and exits 1 when any case
# failed. For each case it prints `install-test.sh: == <case>`, then `install-test.sh: ok <case> (<n>s)`
# or `install-test.sh: FAILED <case> (<n>s)`, in the manner of tools/check.sh. The last line is
# `install-test.sh: all checks passed`, or `install-test.sh: failed:` followed by the failed cases.
set -u

say() {
	echo "install-test.sh: $*"
}

root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
installer=$root/install.sh

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# The environment of every run of install.sh: a home of its own, and none of the XDG directories.
mkdir -p "$tmp/home" "$tmp/fakebin" "$tmp/server" "$tmp/work" || exit 1
HOME=$tmp/home
export HOME
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME
FAKE_CURL_LOG=$tmp/curl.log
FAKE_SERVER=$tmp/server
FAKE_LATEST=0.0.0
export FAKE_CURL_LOG FAKE_SERVER FAKE_LATEST
unset FAKE_UNAME_S FAKE_UNAME_M
PATH=$tmp/fakebin:$PATH
export PATH
# install.sh makes its temporary directory with mktemp -d, which must land here too and be empty after
# every case.
TMPDIR=$tmp/tmpdir
export TMPDIR
mkdir "$TMPDIR" || exit 1

# A curl that logs its arguments, one line per call, and answers from $FAKE_SERVER: the file named like
# the last path segment of the URL, or exit status 22 (what curl -f says for a 404) when there is none.
# The query for the latest release answers with the URL that GitHub redirects to.
cat >"$tmp/fakebin/curl" <<'EOF'
#!/bin/sh
echo "$*" >>"$FAKE_CURL_LOG"
out=
url=
while [ "$#" -gt 0 ]; do
	case $1 in
	-o) out=$2; shift 2 ;;
	-w | --proto) shift 2 ;;
	-*) shift ;;
	*) url=$1; shift ;;
	esac
done
case $url in
*/releases/latest)
	printf '%s' "https://github.com/shutx-net/yggdra/releases/tag/v$FAKE_LATEST"
	exit 0
	;;
esac
src=$FAKE_SERVER/${url##*/}
[ -f "$src" ] || exit 22
cp "$src" "$out"
EOF
# A uname for every case, so that the test does not depend on the host being Linux on x86-64.
cat >"$tmp/fakebin/uname" <<'EOF'
#!/bin/sh
case $1 in
-s) echo "${FAKE_UNAME_S:-Linux}" ;;
-m) echo "${FAKE_UNAME_M:-x86_64}" ;;
*) exit 1 ;;
esac
EOF
chmod +x "$tmp/fakebin/curl" "$tmp/fakebin/uname"

# step <name> <command...>: runs the case in this shell, says how it ended, and remembers a failure.
# A case reports a problem with fail, which says what and counts it.
failed=
problems=0
step() {
	step_name=$1
	shift
	say "== $step_name"
	started=$(date +%s)
	problems=0
	"$@"
	if [ -n "$(find "$TMPDIR" -mindepth 1 | head -n 1)" ]; then
		fail "install.sh left something in its temporary directory: $(find "$TMPDIR" -mindepth 1 | tr '\n' ' ')"
	fi
	if [ "$problems" -eq 0 ]; then
		status=ok
	else
		status=FAILED
		failed="$failed $step_name"
	fi
	say "$status $step_name ($(($(date +%s) - started))s)"
}

fail() {
	say "  problem: $*"
	problems=$((problems + 1))
}

# A new prefix that does not exist yet.
prefix_count=0
new_prefix() {
	prefix_count=$((prefix_count + 1))
	prefix=$tmp/prefix$prefix_count
}

# run <arguments of install.sh>...: runs it with both streams in $tmp/out, and sets code.
run() {
	rm -f "$tmp/curl.log"
	sh "$installer" "$@" >"$tmp/out" 2>&1 </dev/null
	code=$?
}

# runenv <NAME=value> <arguments of install.sh>...: run with one more variable in the environment of
# install.sh. (A prefix assignment on a function is unspecified in POSIX, so env sets it.)
runenv() {
	re_var=$1
	shift
	rm -f "$tmp/curl.log"
	env "$re_var" sh "$installer" "$@" >"$tmp/out" 2>&1 </dev/null
	code=$?
}

# want_code <status>, want_out <text>, no_out <text>: the status and the output of the last run.
want_code() {
	[ "$code" -eq "$1" ] || fail "exit status $code, want $1; output: $(tr '\n' '|' <"$tmp/out")"
}
want_out() {
	grep -F -- "$1" "$tmp/out" >/dev/null || fail "the output lacks '$1'; output: $(tr '\n' '|' <"$tmp/out")"
}
no_out() {
	if grep -F -- "$1" "$tmp/out" >/dev/null; then
		fail "the output has '$1'; output: $(tr '\n' '|' <"$tmp/out")"
	fi
}
no_curl() {
	[ ! -e "$tmp/curl.log" ] || fail "curl ran: $(tr '\n' '|' <"$tmp/curl.log")"
}

# state <dir>: what the tree holds, with link targets and the checksums of the files, and nothing of
# modification times (the directories of a prefix change when a temporary entry comes and goes).
state() {
	if [ ! -e "$1" ] && [ ! -L "$1" ]; then
		echo "absent"
		return
	fi
	(
		cd "$1" || exit 1
		find . | LC_ALL=C sort | while IFS= read -r p; do
			if [ -L "$p" ]; then
				echo "$p -> $(readlink "$p")"
			elif [ -f "$p" ]; then
				echo "$p $(cksum <"$p")"
			else
				echo "$p/"
			fi
		done
	)
}

# nothing_in <prefix>: the prefix is absent or empty.
nothing_in() {
	if [ -e "$1" ] && [ -n "$(find "$1" -mindepth 1 | head -n 1)" ]; then
		fail "$1 is not empty: $(find "$1" -mindepth 1 | tr '\n' ' ')"
	fi
}

# want_installed <prefix> <version>: the link, its absolute target, the directory, no leftovers.
want_installed() {
	wi_dir=$1/lib/yggdra/yggdra-$2-linux-x86_64
	if [ ! -L "$1/bin/yggdra" ]; then
		fail "$1/bin/yggdra is not a link"
	elif [ "$(readlink "$1/bin/yggdra")" != "$wi_dir/yggdra" ]; then
		fail "the link points to $(readlink "$1/bin/yggdra"), want $wi_dir/yggdra"
	fi
	[ -x "$wi_dir/go-analyzer" ] || fail "$wi_dir/go-analyzer is missing"
	[ -f "$wi_dir/README.md" ] || fail "$wi_dir/README.md is missing"
	[ -f "$wi_dir/licenses/x.txt" ] || fail "$wi_dir/licenses/x.txt is missing"
	if [ "$("$1/bin/yggdra" version 2>&1)" != "yggdra $2" ]; then
		fail "$1/bin/yggdra version prints '$("$1/bin/yggdra" version 2>&1)', want 'yggdra $2'"
	fi
	if [ -n "$(find "$1/lib/yggdra" -name '.install.*')" ]; then
		fail "an .install.* entry is left in $1/lib/yggdra"
	fi
	if [ -n "$(find "$1/bin" -name '.yggdra.new.*')" ]; then
		fail "a .yggdra.new.* entry is left in $1/bin"
	fi
	wi_count=$(find "$1/lib/yggdra" -mindepth 1 -maxdepth 1 | wc -l)
	[ "$wi_count" -eq 1 ] || fail "$1/lib/yggdra holds $wi_count entries, want 1"
}

# mkrelease <dir> <version> [<text of yggdra version> [<name of the top directory>]]: writes
# <dir>/yggdra-<version>-linux-x86_64.tar.gz and its .sha256 as tools/release.sh does, of a tree of
# scripts. The tree stays in $tmp/build/<top directory> for the cases that change the tarball.
mkrelease() {
	mr_name=yggdra-$2-linux-x86_64
	mr_top=${4:-$mr_name}
	rm -rf "$tmp/build"
	mkdir -p "$tmp/build/$mr_top/licenses" "$1" || return 1
	# shellcheck disable=SC2016 # the script that this writes expands $1 when it runs
	printf '#!/bin/sh\nif [ "$1" = version ]; then\n\techo "%s"\nfi\n' "${3:-yggdra $2}" >"$tmp/build/$mr_top/yggdra"
	printf '#!/bin/sh\necho "go-analyzer %s"\n' "$2" >"$tmp/build/$mr_top/go-analyzer"
	chmod +x "$tmp/build/$mr_top/yggdra" "$tmp/build/$mr_top/go-analyzer"
	echo "readme $2" >"$tmp/build/$mr_top/README.md"
	echo "license" >"$tmp/build/$mr_top/LICENSE"
	echo "notices" >"$tmp/build/$mr_top/THIRD-PARTY-NOTICES.md"
	echo "license text" >"$tmp/build/$mr_top/licenses/x.txt"
	mr_tar "$1/$mr_name.tar.gz" "$mr_top"
	mr_sum "$1" "$mr_name"
}

# mr_tar <tarball> <member>...: a tarball of members of $tmp/build, plus the options in $mr_opts.
mr_opts=
mr_tar() {
	mr_out=$1
	shift
	# shellcheck disable=SC2086 # $mr_opts holds separate options
	tar -czf "$mr_out" $mr_opts -C "$tmp/build" "$@"
}

# mr_sum <dir> <name>: <dir>/<name>.tar.gz.sha256, written in the directory of the tarball.
mr_sum() {
	(cd "$1" && sha256sum "$2.tar.gz" >"$2.tar.gz.sha256")
}

# A release of <version> in $tmp/rel/<version>, for the cases of file mode.
release() {
	mkrelease "$tmp/rel/$1" "$1" || fail "cannot build the release $1"
}

rel() {
	echo "$tmp/rel/$1/yggdra-$1-linux-x86_64.tar.gz"
}

case_file_install() {
	release 0.1.0
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	want_out 'yggdra 0.1.0'
	want_installed "$prefix" 0.1.0
	no_curl
}

case_reinstall() {
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	before=$(state "$prefix")
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	want_installed "$prefix" 0.1.0
	[ "$(state "$prefix")" = "$before" ] || fail "the second run changed the prefix"
}

case_upgrade() {
	release 0.2.0
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	run --file "$(rel 0.2.0)" --prefix "$prefix"
	want_code 0
	want_installed "$prefix" 0.2.0
	[ ! -e "$prefix/lib/yggdra/yggdra-0.1.0-linux-x86_64" ] || fail "the 0.1.0 directory is still there"
}

case_default_prefix() {
	rm -rf "$HOME/.local"
	run --file "$(rel 0.1.0)"
	want_code 0
	want_installed "$HOME/.local" 0.1.0
	# Without HOME and without --prefix there is nowhere to install.
	sh -c 'unset HOME; exec sh "$@"' sh "$installer" --file "$(rel 0.1.0)" >"$tmp/out" 2>&1 </dev/null
	code=$?
	want_code 1
	want_out 'HOME'
	runenv HOME= --file "$(rel 0.1.0)"
	want_code 1
	want_out 'HOME'
	rm -rf "$HOME/.local"
}

case_relative_prefix() {
	mkdir -p "$tmp/work/sub"
	rm -rf "$tmp/work/sub/rp"
	(
		cd "$tmp/work/sub" || exit 1
		sh "$installer" --file "$(rel 0.1.0)" --prefix rp >"$tmp/out" 2>&1 </dev/null
	)
	code=$?
	want_code 0
	want_installed "$tmp/work/sub/rp" 0.1.0
	run --uninstall --prefix "$tmp/work/sub/rp"
	want_code 0
}

# A failed install leaves the prefix as it was: a prefix that did not exist still does not, and one that
# existed (empty, or with a lib of its own) keeps what it had and nothing more.
case_failed_leaves_nothing() {
	mkrelease "$tmp/rel/ver" 0.2.0 'yggdra 9.9.9'
	bad=$tmp/rel/ver/yggdra-0.2.0-linux-x86_64.tar.gz
	new_prefix
	run --file "$bad" --prefix "$prefix"
	want_code 1
	want_out 'yggdra 9.9.9'
	[ ! -e "$prefix" ] && [ ! -L "$prefix" ] || fail "a failed install left $prefix: $(find "$prefix" | tr '\n' ' ')"
	new_prefix
	mkdir "$prefix"
	run --file "$bad" --prefix "$prefix"
	want_code 1
	[ -d "$prefix" ] || fail "the existing empty prefix is gone"
	nothing_in "$prefix"
	new_prefix
	mkdir -p "$prefix/lib"
	run --file "$bad" --prefix "$prefix"
	want_code 1
	[ "$(state "$prefix")" = "$(printf '%s\n%s' './' './lib/')" ] || fail "the prefix with a lib changed: $(state "$prefix" | tr '\n' ' ')"
	# A good release, and a <prefix>/bin that is a file: it fails before the release is moved into place.
	release 0.1.0
	new_prefix
	mkdir "$prefix"
	echo file >"$prefix/bin"
	before=$(state "$prefix")
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 1
	[ "$(state "$prefix")" = "$before" ] || fail "the prefix with a file bin changed: $(state "$prefix" | tr '\n' ' ')"
}

# The same prefix, spelled in several ways, is one installation.
case_prefix_spelling() {
	release 0.1.0
	release 0.2.0
	rm -rf "$tmp/work/sp"
	mkdir -p "$tmp/work/sp"
	sp=$tmp/work/sp
	(
		cd "$sp" || exit 1
		sh "$installer" --file "$(rel 0.1.0)" --prefix ./p >"$tmp/out" 2>&1 </dev/null
	)
	code=$?
	want_code 0
	want_installed "$sp/p" 0.1.0
	case $(readlink "$sp/p/bin/yggdra") in
	*/./* | *//*) fail "the link target is not normalized: $(readlink "$sp/p/bin/yggdra")" ;;
	esac
	for spelling in p p/ ./p/ "$sp//p" "$sp/./p" "$sp/p/." "$sp///p//"; do
		(
			cd "$sp" || exit 1
			sh "$installer" --file "$(rel 0.2.0)" --prefix "$spelling" >"$tmp/out" 2>&1 </dev/null
		)
		code=$?
		want_code 0
		want_installed "$sp/p" 0.2.0
		case $(readlink "$sp/p/bin/yggdra") in
		"$sp/p/lib/yggdra/yggdra-0.2.0-linux-x86_64/yggdra") ;;
		*) fail "with --prefix $spelling the link points to $(readlink "$sp/p/bin/yggdra")" ;;
		esac
		(
			cd "$sp" || exit 1
			sh "$installer" --file "$(rel 0.1.0)" --prefix "$spelling" >"$tmp/out" 2>&1 </dev/null
		)
		code=$?
		want_code 0
		want_installed "$sp/p" 0.1.0
	done
	(
		cd "$sp" || exit 1
		sh "$installer" --uninstall --prefix "$sp//p/./" >"$tmp/out" 2>&1 </dev/null
	)
	code=$?
	want_code 0
	[ ! -e "$sp/p/bin/yggdra" ] && [ ! -L "$sp/p/bin/yggdra" ] || fail "the uninstall with another spelling left the link"
	[ ! -e "$sp/p/lib/yggdra" ] || fail "the uninstall with another spelling left lib/yggdra"
	# A `..` component is refused, before anything is written.
	for bad in ../p p/../q "$sp/p/.." .. "$sp/../x"; do
		(
			cd "$sp" || exit 1
			sh "$installer" --file "$(rel 0.1.0)" --prefix "$bad" >"$tmp/out" 2>&1 </dev/null
		)
		code=$?
		want_code 2
		want_out 'usage'
		want_out 'without'
		no_curl
	done
	(
		cd "$sp" || exit 1
		sh "$installer" --uninstall --prefix p/../q >"$tmp/out" 2>&1 </dev/null
	)
	code=$?
	want_code 2
	[ ! -e "$sp/q" ] && [ ! -e "$tmp/work/x" ] || fail "a refused prefix was written"
	rm -rf "$sp"
}

case_stdin() {
	new_prefix
	rm -f "$tmp/curl.log"
	# A pipe, as `curl ... | sh` gives, not a file that sh could seek in. The status is that of the last
	# command of the pipe, sh.
	# shellcheck disable=SC2002 # the pipe is the point of the case
	cat "$installer" | sh -s -- --file "$(rel 0.1.0)" --prefix "$prefix" >"$tmp/out" 2>&1
	code=$?
	want_code 0
	want_installed "$prefix" 0.1.0
}

case_path_hint() {
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	want_out "add $prefix/bin to PATH"
	runenv "PATH=$prefix/bin:$PATH" --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	no_out 'PATH'
}

case_checksum_mismatch() {
	mkrelease "$tmp/rel/bad1" 0.1.0
	printf '%s  yggdra-0.1.0-linux-x86_64.tar.gz\n' "$(printf 'x' | sha256sum | cut -d' ' -f1)" \
		>"$tmp/rel/bad1/yggdra-0.1.0-linux-x86_64.tar.gz.sha256"
	new_prefix
	run --file "$tmp/rel/bad1/yggdra-0.1.0-linux-x86_64.tar.gz" --prefix "$prefix"
	want_code 1
	want_out 'checksum'
	nothing_in "$prefix"
	# An existing installation stays as it is.
	run --file "$(rel 0.2.0)" --prefix "$prefix"
	want_code 0
	before=$(state "$prefix")
	run --file "$tmp/rel/bad1/yggdra-0.1.0-linux-x86_64.tar.gz" --prefix "$prefix"
	want_code 1
	want_out 'checksum'
	[ "$(state "$prefix")" = "$before" ] || fail "the prefix changed"
}

case_checksum_missing() {
	mkrelease "$tmp/rel/bad2" 0.1.0
	rm "$tmp/rel/bad2/yggdra-0.1.0-linux-x86_64.tar.gz.sha256"
	new_prefix
	run --file "$tmp/rel/bad2/yggdra-0.1.0-linux-x86_64.tar.gz" --prefix "$prefix"
	want_code 1
	want_out 'checksum'
	nothing_in "$prefix"
}

case_checksum_malformed() {
	name=yggdra-0.1.0-linux-x86_64.tar.gz
	mkrelease "$tmp/rel/bad3" 0.1.0
	good=$(cut -d' ' -f1 "$tmp/rel/bad3/$name.sha256")
	upper=$(echo "$good" | tr 'a-f' 'A-F')
	short=$(echo "$good" | cut -c1-63)
	for variant in two-lines other-name uppercase short empty single-space no-name; do
		case $variant in
		two-lines) printf '%s  %s\n%s  %s\n' "$good" "$name" "$good" "$name" ;;
		other-name) printf '%s  other.tar.gz\n' "$good" ;;
		uppercase) printf '%s  %s\n' "$upper" "$name" ;;
		short) printf '%s  %s\n' "$short" "$name" ;;
		empty) : ;;
		single-space) printf '%s %s\n' "$good" "$name" ;;
		no-name) printf '%s\n' "$good" ;;
		esac >"$tmp/rel/bad3/$name.sha256"
		new_prefix
		run --file "$tmp/rel/bad3/$name" --prefix "$prefix"
		want_code 1
		want_out 'checksum'
		nothing_in "$prefix"
		say "  malformed checksum file ($variant) refused: $(sed -n 1p "$tmp/out")"
	done
}

# Tarballs whose listing is wrong, each with a matching .sha256, so that only the listing is at fault.
case_bad_listing() {
	name=yggdra-0.1.0-linux-x86_64
	for variant in second-top wrong-top dotdot absolute dir-link; do
		mr_opts=
		case $variant in
		second-top)
			mkrelease "$tmp/rel/lst" 0.1.0
			echo extra >"$tmp/build/extra"
			mr_tar "$tmp/rel/lst/$name.tar.gz" "$name" extra
			;;
		wrong-top)
			mkrelease "$tmp/rel/lst" 0.1.0 'yggdra 0.1.0' yggdra-0.1.1-linux-x86_64
			;;
		dotdot)
			mkrelease "$tmp/rel/lst" 0.1.0
			mr_opts="-P --transform=s,^$name/README.md\$,$name/../evil,"
			mr_tar "$tmp/rel/lst/$name.tar.gz" "$name"
			;;
		absolute)
			mkrelease "$tmp/rel/lst" 0.1.0
			mr_opts="-P --transform=s,^$name/README.md\$,$tmp/abs-evil,"
			mr_tar "$tmp/rel/lst/$name.tar.gz" "$name"
			;;
		dir-link)
			mkrelease "$tmp/rel/lst" 0.1.0
			ln -s /tmp "$tmp/build/$name/dirlink"
			mr_tar "$tmp/rel/lst/$name.tar.gz" "$name"
			;;
		esac
		mr_opts=
		mr_sum "$tmp/rel/lst" "$name"
		new_prefix
		run --file "$tmp/rel/lst/$name.tar.gz" --prefix "$prefix"
		want_code 1
		want_out 'tarball'
		nothing_in "$prefix"
		say "  bad listing ($variant) refused: $(sed -n 1p "$tmp/out")"
	done
}

case_symlink_program() {
	name=yggdra-0.1.0-linux-x86_64
	mkrelease "$tmp/rel/sym" 0.1.0
	rm "$tmp/build/$name/yggdra"
	ln -s go-analyzer "$tmp/build/$name/yggdra"
	mr_tar "$tmp/rel/sym/$name.tar.gz" "$name"
	mr_sum "$tmp/rel/sym" "$name"
	new_prefix
	run --file "$tmp/rel/sym/$name.tar.gz" --prefix "$prefix"
	want_code 1
	nothing_in "$prefix"
}

case_missing_program() {
	name=yggdra-0.1.0-linux-x86_64
	mkrelease "$tmp/rel/mis" 0.1.0
	rm "$tmp/build/$name/go-analyzer"
	mr_tar "$tmp/rel/mis/$name.tar.gz" "$name"
	mr_sum "$tmp/rel/mis" "$name"
	new_prefix
	run --file "$tmp/rel/mis/$name.tar.gz" --prefix "$prefix"
	want_code 1
	want_out 'go-analyzer'
	[ ! -e "$prefix/bin/yggdra" ] || fail "bin/yggdra was made"
	[ -z "$(find "$prefix/lib/yggdra" -mindepth 1 2>/dev/null)" ] || fail "something is left in lib/yggdra"
}

case_bad_version_output() {
	mkrelease "$tmp/rel/ver" 0.2.0 'yggdra 9.9.9'
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	before=$(state "$prefix")
	run --file "$tmp/rel/ver/yggdra-0.2.0-linux-x86_64.tar.gz" --prefix "$prefix"
	want_code 1
	want_out 'yggdra 9.9.9'
	want_out 'glibc'
	[ "$(state "$prefix")" = "$before" ] || fail "the previous installation changed"
	want_installed "$prefix" 0.1.0
	# A release that does not run at all.
	mkrelease "$tmp/rel/ver2" 0.2.0
	printf '#!/bin/sh\nexit 3\n' >"$tmp/build/yggdra-0.2.0-linux-x86_64/yggdra"
	mr_tar "$tmp/rel/ver2/yggdra-0.2.0-linux-x86_64.tar.gz" yggdra-0.2.0-linux-x86_64
	mr_sum "$tmp/rel/ver2" yggdra-0.2.0-linux-x86_64
	run --file "$tmp/rel/ver2/yggdra-0.2.0-linux-x86_64.tar.gz" --prefix "$prefix"
	want_code 1
	[ "$(state "$prefix")" = "$before" ] || fail "the previous installation changed after a program that fails"
}

case_foreign_link() {
	new_prefix
	mkdir -p "$prefix/bin"
	echo mine >"$prefix/bin/yggdra"
	before=$(state "$prefix")
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
	[ "$(state "$prefix")" = "$before" ] || fail "a regular file was changed"
	new_prefix
	mkdir -p "$prefix/bin"
	ln -s /bin/sh "$prefix/bin/yggdra"
	before=$(state "$prefix")
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
	[ "$(state "$prefix")" = "$before" ] || fail "a foreign link was changed"
	# Also in download mode, where it must refuse before any curl call.
	mkrelease "$tmp/server" 0.1.0
	run --version 0.1.0 --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
	no_curl
	rm -f "$tmp/server"/*
	# A link whose target only matches the pattern of the name, with a `/` or `..` where the version is.
	new_prefix
	mkdir -p "$prefix/bin"
	ln -s "$prefix/lib/yggdra/yggdra-a/../../elsewhere/b-linux-x86_64/yggdra" "$prefix/bin/yggdra"
	before=$(state "$prefix")
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
	[ "$(state "$prefix")" = "$before" ] || fail "a link with a path in place of the version was changed"
	run --uninstall --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
	# A link into the right directory with the wrong name is foreign too.
	new_prefix
	mkdir -p "$prefix/bin"
	ln -s "$prefix/lib/yggdra/other" "$prefix/bin/yggdra"
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
}

case_platform() {
	new_prefix
	mkrelease "$tmp/server" 0.1.0
	runenv FAKE_UNAME_S=Darwin --version 0.1.0 --prefix "$prefix"
	want_code 1
	want_out 'Darwin'
	want_out 'x86_64'
	want_out 'Linux'
	no_curl
	nothing_in "$prefix"
	runenv FAKE_UNAME_M=aarch64 --version 0.1.0 --prefix "$prefix"
	want_code 1
	want_out 'aarch64'
	want_out 'Linux'
	no_curl
	nothing_in "$prefix"
	runenv FAKE_UNAME_S=Darwin --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 1
	nothing_in "$prefix"
	rm -f "$tmp/server"/*
}

# expect_usage <arguments of install.sh>...: a usage error, before anything is downloaded or written.
expect_usage() {
	run "$@"
	if [ "$code" -ne 2 ]; then
		fail "install.sh $*: exit status $code, want 2; output: $(tr '\n' '|' <"$tmp/out")"
		return
	fi
	want_out 'usage'
	no_curl
}

case_usage() {
	mkrelease "$tmp/server" 0.1.0
	good=$(rel 0.1.0)
	expect_usage --version 0.1
	expect_usage --version ../1.2.3
	expect_usage --version '1.2.3;x'
	expect_usage --version 1.2.3.4
	expect_usage --version ''
	expect_usage --version vv1.2.3
	expect_usage --version 1..3
	expect_usage --version 1.2.3-rc1
	expect_usage --version '1.2.3
1.2.3'
	expect_usage --version=1.2.3
	expect_usage --file "$good" --version 0.1.0
	expect_usage --uninstall --version 0.1.0
	expect_usage --uninstall --file "$good"
	expect_usage --frobnicate
	expect_usage extra
	expect_usage --prefix
	expect_usage --prefix ''
	expect_usage --version
	expect_usage --file
	expect_usage --file "$good" --prefix
	expect_usage --file "$tmp/rel/0.1.0/yggdra-latest-linux-x86_64.tar.gz"
	expect_usage --file "$tmp/rel/0.1.0/other.tar.gz"
	expect_usage --file "$tmp/rel/0.1.0/yggdra-0.1.0-linux-arm64.tar.gz"
	expect_usage --file "$tmp/rel/0.1.0/"
	expect_usage --version 0.1.0 --version 0.2.0
	[ ! -e "$HOME/.local" ] || fail "a usage error wrote into the default prefix"
	rm -f "$tmp/server"/*
}

case_download_version() {
	mkrelease "$tmp/server" 0.1.0
	new_prefix
	run --version v0.1.0 --prefix "$prefix"
	want_code 0
	want_installed "$prefix" 0.1.0
	if [ -f "$tmp/curl.log" ]; then
		lines=$(wc -l <"$tmp/curl.log")
		[ "$lines" -eq 2 ] || fail "curl ran $lines times, want 2"
		grep -F 'https://github.com/shutx-net/yggdra/releases/download/v0.1.0/yggdra-0.1.0-linux-x86_64.tar.gz' "$tmp/curl.log" |
			grep -v 'sha256' >/dev/null || fail "the tarball was not requested"
		grep -F 'https://github.com/shutx-net/yggdra/releases/download/v0.1.0/yggdra-0.1.0-linux-x86_64.tar.gz.sha256' "$tmp/curl.log" >/dev/null ||
			fail "the checksum was not requested"
		if [ "$(grep -c -F -- '--proto =https --tlsv1.2 -fsSL -o ' "$tmp/curl.log")" -ne 2 ]; then
			fail "a curl call lacks the fixed options: $(tr '\n' '|' <"$tmp/curl.log")"
		fi
	else
		fail "curl did not run"
	fi
	# X.Y.Z without the v is the same.
	new_prefix
	run --version 0.1.0 --prefix "$prefix"
	want_code 0
	want_installed "$prefix" 0.1.0
	rm -f "$tmp/server"/*
}

case_download_latest() {
	mkrelease "$tmp/server" 0.2.0
	new_prefix
	runenv FAKE_LATEST=0.2.0 --prefix "$prefix"
	want_code 0
	want_installed "$prefix" 0.2.0
	if [ -f "$tmp/curl.log" ]; then
		first=$(sed -n 1p "$tmp/curl.log")
		[ "$first" = "--proto =https --tlsv1.2 -fsSL -o /dev/null -w %{url_effective} https://github.com/shutx-net/yggdra/releases/latest" ] ||
			fail "the first curl call is '$first'"
	else
		fail "curl did not run"
	fi
	rm -f "$tmp/server"/*
}

case_latest_bad() {
	new_prefix
	for latest in nonsense 1.2 '1.2.3;x'; do
		runenv "FAKE_LATEST=$latest" --prefix "$prefix"
		want_code 1
		nothing_in "$prefix"
		# It stops at the answer for the latest release, and asks for no file.
		[ "$(wc -l <"$tmp/curl.log")" -eq 1 ] || fail "curl ran more than once for '$latest'"
	done
}

case_download_missing() {
	new_prefix
	run --version 9.9.9 --prefix "$prefix"
	want_code 1
	want_out 'https://github.com/shutx-net/yggdra/releases/download/v9.9.9/yggdra-9.9.9-linux-x86_64.tar.gz'
	nothing_in "$prefix"
	# The tarball is there, the checksum is not.
	mkrelease "$tmp/server" 0.1.0
	rm "$tmp/server/yggdra-0.1.0-linux-x86_64.tar.gz.sha256"
	run --version 0.1.0 --prefix "$prefix"
	want_code 1
	want_out 'yggdra-0.1.0-linux-x86_64.tar.gz.sha256'
	nothing_in "$prefix"
	rm -f "$tmp/server"/*
}

case_uninstall() {
	new_prefix
	mkdir -p "$prefix/bin"
	echo keep >"$prefix/bin/other-tool"
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	run --uninstall --prefix "$prefix"
	want_code 0
	no_curl
	[ ! -e "$prefix/bin/yggdra" ] && [ ! -L "$prefix/bin/yggdra" ] || fail "bin/yggdra is still there"
	[ ! -e "$prefix/lib/yggdra" ] || fail "lib/yggdra is still there"
	[ -f "$prefix/bin/other-tool" ] || fail "another file of bin/ was removed"
	run --uninstall --prefix "$prefix"
	want_code 0
	want_out 'nothing'
	# A foreign bin/yggdra is refused and kept.
	rm -f "$prefix/bin/yggdra"
	echo mine >"$prefix/bin/yggdra"
	before=$(state "$prefix")
	run --uninstall --prefix "$prefix"
	want_code 1
	want_out 'not a link that install.sh made'
	[ "$(state "$prefix")" = "$before" ] || fail "the foreign file was changed"
	# A user's file in lib/yggdra stays, with a leftover staging directory and the other versions gone.
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	want_code 0
	echo mine >"$prefix/lib/yggdra/notes.txt"
	mkdir "$prefix/lib/yggdra/.install.abc123"
	run --uninstall --prefix "$prefix"
	want_code 0
	want_out 'other files'
	[ ! -e "$prefix/bin/yggdra" ] && [ ! -L "$prefix/bin/yggdra" ] || fail "bin/yggdra is still there"
	[ ! -e "$prefix/lib/yggdra/yggdra-0.1.0-linux-x86_64" ] || fail "the version directory is still there"
	[ ! -e "$prefix/lib/yggdra/.install.abc123" ] || fail "the .install.* entry is still there"
	[ -f "$prefix/lib/yggdra/notes.txt" ] || fail "the user's file was removed"
	# A prefix that never had an installation.
	new_prefix
	run --uninstall --prefix "$prefix"
	want_code 0
	want_out 'nothing'
	nothing_in "$prefix"
	# It needs no platform and no curl.
	new_prefix
	run --file "$(rel 0.1.0)" --prefix "$prefix"
	runenv FAKE_UNAME_S=Darwin --uninstall --prefix "$prefix"
	want_code 0
	[ ! -e "$prefix/lib/yggdra" ] || fail "an uninstall on another platform did not remove the files"
}

case_help() {
	rm -f "$tmp/curl.log"
	for s in Linux Darwin; do
		FAKE_UNAME_S=$s sh "$installer" --help >"$tmp/help.out" 2>"$tmp/help.err" </dev/null
		code=$?
		[ "$code" -eq 0 ] || fail "--help exited $code with uname $s"
		grep -F 'usage' "$tmp/help.out" >/dev/null || fail "--help prints no usage on stdout (uname $s)"
		grep -F -- '--uninstall' "$tmp/help.out" >/dev/null || fail "--help does not name --uninstall"
		[ ! -s "$tmp/help.err" ] || fail "--help wrote to stderr"
	done
	no_curl
}

step file-install case_file_install
step reinstall case_reinstall
step upgrade case_upgrade
step default-prefix case_default_prefix
step relative-prefix case_relative_prefix
step prefix-spelling case_prefix_spelling
step failed-leaves-nothing case_failed_leaves_nothing
step stdin case_stdin
step path-hint case_path_hint
step checksum-mismatch case_checksum_mismatch
step checksum-missing case_checksum_missing
step checksum-malformed case_checksum_malformed
step bad-listing case_bad_listing
step symlink-program case_symlink_program
step missing-program case_missing_program
step bad-version-output case_bad_version_output
step foreign-link case_foreign_link
step platform case_platform
step usage case_usage
step download-version case_download_version
step download-latest case_download_latest
step latest-bad case_latest_bad
step download-missing case_download_missing
step uninstall case_uninstall
step help case_help

if [ -n "$failed" ]; then
	say "failed:$failed"
	exit 1
fi
say "all checks passed"
