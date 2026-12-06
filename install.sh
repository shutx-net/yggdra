#!/bin/sh
# Installs a release of yggdra for the current user: docs/development.md#the-install-script describes the
# steps and the reasons.
#
# Usage: sh install.sh [--version X.Y.Z] [--prefix DIR]
#        sh install.sh --file PATH/yggdra-X.Y.Z-linux-x86_64.tar.gz [--prefix DIR]
#        sh install.sh --uninstall [--prefix DIR]
#        sh install.sh --help
#
# Without --file it downloads the tarball of the release and its .sha256 from GitHub Releases, the latest
# release when --version is not given. With --file it uses PATH and PATH.sha256, and uses no network.
# The prefix is $HOME/.local by default. The release is unpacked to
# <prefix>/lib/yggdra/yggdra-<VERSION>-linux-x86_64/, and <prefix>/bin/yggdra is a symbolic link to the
# yggdra of that directory. Installing again replaces the version that is installed, so one is installed at
# a time. --uninstall removes the link and that directory.
#
# The prefix is made absolute, and its repeated slashes, `.` components, and trailing slashes are removed, so
# that one prefix has one spelling; a prefix with a `..` component is refused.
#
# It needs no root and never uses sudo. It writes only <prefix>/bin/yggdra (and a temporary link beside
# it), <prefix>/lib/yggdra, and a temporary directory that it removes, and it edits no shell startup file.
# The directories that it made under the prefix are removed again, when they are empty, if it fails or is
# interrupted; a successful run keeps them.
# It needs Linux on x86-64, which is all that a release is built for, and tar, gzip, sha256sum, mktemp,
# readlink, and, to download, curl.
#
# The only program of the release that it runs is `yggdra version`, after the checksum and the listing of
# the tarball passed. The checksum guards against a damaged download. It does not guard against a release
# that GitHub serves with a changed tarball, because the tarball and the checksum file come from the same
# place. The checksum file is parsed here, not given to `sha256sum -c`.
#
# Exit status: 0 on success, 1 on a failure or a refusal, 2 on a usage error.
#
# The code is in functions, and the last line calls main, so a download that stops in the middle runs
# nothing.
set -u

repo=shutx-net/yggdra
releases_url=https://github.com/$repo/releases

# What the cleanup removes, when it is not empty.
tmp=
staging=
newlink=
# The directories of the prefix that this run made, as words (prefix, lib, libdir, bin), for the cleanup
# to remove again when the run fails. It is emptied once the link is switched.
made=

say() {
	echo "install.sh: $*"
}

die() {
	echo "install.sh: $*" >&2
	exit 1
}

usage() {
	cat <<'EOF'
usage: sh install.sh [--version X.Y.Z] [--prefix DIR]
       sh install.sh --file PATH/yggdra-X.Y.Z-linux-x86_64.tar.gz [--prefix DIR]
       sh install.sh --uninstall [--prefix DIR]
       sh install.sh --help

  --version X.Y.Z  install this release (X.Y.Z or vX.Y.Z); the default is the latest release
  --file PATH      install the tarball PATH, with its checksum file PATH.sha256; no download
  --prefix DIR     install under DIR, by default $HOME/.local
  --uninstall      remove what an install made under the prefix
  --help           print this text
EOF
}

# usage_error <message>: exit status 2, with the usage on stderr.
usage_error() {
	echo "install.sh: $*" >&2
	usage >&2
	exit 2
}

# is_version <text>: X.Y.Z, three numbers made of digits. A case pattern is used, not grep, because grep
# works line by line and would accept a first line that fits.
is_version() {
	case $1 in
	'' | *[!0-9.]* | .* | *. | *..*) return 1 ;;
	esac
	case $1 in
	*.*.*.*) return 1 ;;
	*.*.*) return 0 ;;
	esac
	return 1
}

cleanup() {
	[ -z "$tmp" ] || rm -rf "$tmp"
	[ -z "$staging" ] || rm -rf "$staging"
	[ -z "$newlink" ] || rm -f "$newlink"
	# Deepest first. rmdir does not remove a directory that is not empty.
	case " $made " in *" bin "*) rmdir "$bin" 2>/dev/null ;; esac
	case " $made " in *" libdir "*) rmdir "$libdir" 2>/dev/null ;; esac
	case " $made " in *" lib "*) rmdir "$prefix/lib" 2>/dev/null ;; esac
	case " $made " in *" prefix "*) rmdir "$prefix" 2>/dev/null ;; esac
}

# make_dir <word> <directory>: makes the directory when it does not exist, and notes the word so that the
# cleanup removes the directory again when the run fails. The prefix is made with its parents, which stay.
make_dir() {
	[ ! -d "$2" ] || return 0
	if [ "$1" = prefix ]; then
		mkdir -p "$2" || die "cannot make $2"
	else
		mkdir "$2" || die "cannot make $2"
	fi
	made="$made $1"
}

# need_tool <tool>...: names the first one that is missing.
need_tool() {
	for tool in "$@"; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool not found; install.sh needs it"
	done
}

# check_existing_link: <prefix>/bin/yggdra, when there is one, must be a link that this script made: a
# symbolic link to the yggdra of a directory of <prefix>/lib/yggdra. It is the only thing that is replaced
# or removed outside of lib/yggdra, so nothing else is touched.
check_existing_link() {
	[ -e "$bin/yggdra" ] || [ -L "$bin/yggdra" ] || return 0
	if [ -L "$bin/yggdra" ]; then
		target=$(readlink "$bin/yggdra") || die "cannot read the link $bin/yggdra"
		# A case pattern would let `*` match a `/`, so the version is cut out and checked instead.
		case $target in
		"$libdir"/yggdra-*-linux-x86_64/yggdra)
			middle=${target#"$libdir"/yggdra-}
			middle=${middle%-linux-x86_64/yggdra}
			is_version "$middle" && return 0
			;;
		esac
	fi
	die "$bin/yggdra is not a link that install.sh made; it is left as it is"
}

# fetch <url> <file>: https only, TLS 1.2 or later.
fetch() {
	curl --proto =https --tlsv1.2 -fsSL -o "$2" "$1" || die "cannot download $1"
}

# latest_version: asks GitHub where the latest release is, and takes the version from the address that
# it redirects to, which must be exactly <releases>/tag/v<X.Y.Z>.
latest_version() {
	query=$releases_url/latest
	effective=$(curl --proto =https --tlsv1.2 -fsSL -o /dev/null -w '%{url_effective}' "$query") ||
		die "cannot find the latest release: $query"
	case $effective in
	"$releases_url/tag/v"*) version=${effective#"$releases_url/tag/v"} ;;
	*) die "the latest release is at $effective, which is not $releases_url/tag/v<X.Y.Z>" ;;
	esac
	is_version "$version" || die "the latest release is at $effective, which is not $releases_url/tag/v<X.Y.Z>"
}

# check_sum: the checksum file holds exactly `<64 lowercase hex>  <name>.tar.gz` on one line, and the hex is
# that of the tarball.
check_sum() {
	content=$(cat "$sums") || die "cannot read the checksum file $sums"
	case $content in
	*'
'*) die "the checksum file must hold one line: <64 hex digits>  $name.tar.gz" ;;
	esac
	hex=${content%%  *}
	if [ "$content" != "$hex  $name.tar.gz" ] || [ "${#hex}" -ne 64 ]; then
		die "the checksum file is not '<64 hex digits>  $name.tar.gz'"
	fi
	case $hex in
	*[!0-9a-f]*) die "the checksum file is not '<64 lowercase hex digits>  $name.tar.gz'" ;;
	esac
	got=$(sha256sum "$tarball") || die "sha256sum cannot read the tarball"
	got=${got%% *}
	[ "$got" = "$hex" ] || die "the checksum of the tarball is $got, and the checksum file says $hex"
}

# check_listing: one top directory, $name/, and under it only files and directories, no absolute name and
# no `..`. The check is made here, so that it does not depend on what the tar of this system refuses.
check_listing() {
	tar -tzf "$tarball" >"$tmp/members" 2>"$tmp/tar.err" || die "tar cannot list the tarball: $(cat "$tmp/tar.err")"
	tar -tvzf "$tarball" >"$tmp/types" 2>"$tmp/tar.err" || die "tar cannot list the tarball: $(cat "$tmp/tar.err")"
	[ -s "$tmp/members" ] || die "the tarball is empty"
	while IFS= read -r member; do
		case $member in
		"$name" | "$name"/*) ;;
		*) die "the tarball must hold only the directory $name/, and it holds $member" ;;
		esac
		case /$member/ in
		*/../*) die "the tarball holds a name with '..': $member" ;;
		esac
	done <"$tmp/members"
	while IFS= read -r line; do
		case $line in
		-* | d*) ;;
		*) die "the tarball holds something that is neither a file nor a directory: $line" ;;
		esac
	done <"$tmp/types"
}

# check_program <file>: a regular, executable file that is not a link.
check_program() {
	if [ -L "$1" ] || [ ! -f "$1" ] || [ ! -x "$1" ]; then
		die "the tarball has no executable file $name/$(basename "$1")"
	fi
}

uninstall() {
	removed=0
	if [ -L "$bin/yggdra" ]; then
		rm -f "$bin/yggdra" || die "cannot remove $bin/yggdra"
		say "removed $bin/yggdra"
		removed=1
	fi
	if [ -d "$libdir" ]; then
		for entry in "$libdir"/yggdra-*-linux-x86_64 "$libdir"/.install.*; do
			[ -e "$entry" ] || [ -L "$entry" ] || continue
			rm -rf "$entry" || die "cannot remove $entry"
			say "removed $entry"
			removed=1
		done
		rmdir "$libdir" 2>/dev/null
		if [ -d "$libdir" ]; then
			say "left $libdir: it holds other files"
		else
			removed=1
		fi
	fi
	if [ "$removed" -eq 0 ]; then
		say "nothing to remove: yggdra is not installed under $prefix"
	fi
}

main() {
	version=
	file=
	prefix=
	mode=install
	for arg in "$@"; do
		case $arg in
		--help)
			usage
			exit 0
			;;
		esac
	done
	while [ "$#" -gt 0 ]; do
		case $1 in
		--version | --file | --prefix)
			[ "$#" -ge 2 ] || usage_error "$1 needs a value"
			[ -n "$2" ] || usage_error "$1 needs a value that is not empty"
			case $1 in
			--version)
				[ -z "$version" ] || usage_error "--version is given twice"
				version=$2
				;;
			--file)
				[ -z "$file" ] || usage_error "--file is given twice"
				file=$2
				;;
			--prefix)
				[ -z "$prefix" ] || usage_error "--prefix is given twice"
				prefix=$2
				;;
			esac
			shift 2
			;;
		--uninstall)
			mode=uninstall
			shift
			;;
		*) usage_error "unknown argument: $1" ;;
		esac
	done
	if [ -n "$file" ] && [ -n "$version" ]; then
		usage_error "--file and --version cannot be used together"
	fi
	if [ "$mode" = uninstall ] && { [ -n "$file" ] || [ -n "$version" ]; }; then
		usage_error "--uninstall cannot be used with --version or --file"
	fi
	if [ -n "$version" ]; then
		given=$version
		version=${version#v}
		is_version "$version" || usage_error "the version must be X.Y.Z or vX.Y.Z, not $given"
	fi
	if [ -n "$file" ]; then
		name=${file##*/}
		case $name in
		yggdra-*-linux-x86_64.tar.gz)
			version=${name#yggdra-}
			version=${version%-linux-x86_64.tar.gz}
			;;
		*) version= ;;
		esac
		is_version "$version" || usage_error "the file name must be yggdra-X.Y.Z-linux-x86_64.tar.gz, not $name"
	fi

	if [ "$mode" = install ]; then
		os=$(uname -s)
		arch=$(uname -m)
		if [ "$os" != Linux ] || [ "$arch" != x86_64 ]; then
			die "this system is $os on $arch; only Linux on x86-64 (Linux x86_64) is built"
		fi
		if [ -n "$file" ]; then
			need_tool tar gzip sha256sum mktemp readlink
		else
			need_tool tar gzip sha256sum mktemp readlink curl
		fi
	else
		need_tool readlink
	fi

	if [ -z "$prefix" ]; then
		[ -n "${HOME:-}" ] || die "HOME is not set; give --prefix"
		prefix=$HOME/.local
	fi
	case $prefix in
	/*) ;;
	*) prefix=$(pwd)/$prefix ;;
	esac
	# One spelling for one prefix: no `//`, no `.` component, no trailing `/`.
	while :; do
		case $prefix in
		*//*) prefix=${prefix%%//*}/${prefix#*//} ;;
		*/./*) prefix=${prefix%%/./*}/${prefix#*/./} ;;
		*/.) prefix=${prefix%/.} ;;
		*/) prefix=${prefix%/} ;;
		*) break ;;
		esac
	done
	case /$prefix/ in
	*/../*) usage_error "the prefix has a '..' component; give the prefix without '..': $prefix" ;;
	esac
	bin=$prefix/bin
	libdir=$prefix/lib/yggdra
	if [ -L "$libdir" ]; then
		die "$libdir is a symbolic link; it is left as it is"
	fi
	check_existing_link

	if [ "$mode" = uninstall ]; then
		uninstall
		return 0
	fi

	trap cleanup EXIT
	trap 'exit 1' HUP INT TERM
	tmp=$(mktemp -d) || die "cannot make a temporary directory"
	if [ -z "$file" ] && [ -z "$version" ]; then
		latest_version
	fi
	name=yggdra-$version-linux-x86_64
	tarball=$tmp/$name.tar.gz
	sums=$tarball.sha256
	if [ -n "$file" ]; then
		[ -f "$file" ] || die "$file is not a file"
		[ -f "$file.sha256" ] || die "the checksum file $file.sha256 does not exist"
		cp -- "$file" "$tarball" || die "cannot read $file"
		cp -- "$file.sha256" "$sums" || die "cannot read $file.sha256"
	else
		url=$releases_url/download/v$version/$name.tar.gz
		fetch "$url" "$tarball"
		fetch "$url.sha256" "$sums"
	fi
	check_sum
	check_listing

	# From here on the prefix is written to.
	# The prefix / has the empty text here, after its trailing slash was removed.
	make_dir prefix "${prefix:-/}"
	make_dir lib "$prefix/lib"
	make_dir libdir "$libdir"
	staging=$(mktemp -d "$libdir/.install.XXXXXX") || die "cannot make a temporary directory in $libdir"
	tar -xzf "$tarball" -C "$staging" || die "tar cannot unpack the tarball"
	staged=$staging/$name
	[ -d "$staged" ] && [ ! -L "$staged" ] || die "the tarball has no directory $name/"
	check_program "$staged/yggdra"
	check_program "$staged/go-analyzer"

	# The one program of the download that is run. Its answer must be the version that was asked for.
	if ! got=$("$staged/yggdra" version 2>&1 </dev/null); then
		die "yggdra version of the release failed: $got
The release needs Linux on x86-64-v2 with glibc 2.28 or later (README What It Needs). The previous installation, if there is one, is unchanged."
	fi
	if [ "$got" != "yggdra $version" ]; then
		die "yggdra version prints '$got', not 'yggdra $version'
The release needs Linux on x86-64-v2 with glibc 2.28 or later (README What It Needs). The previous installation, if there is one, is unchanged."
	fi

	# Switch: the new directory under its final name, then a new link over the old one. The directory of
	# the same version, when there is one, goes into the staging directory and is removed with it.
	# <prefix>/bin is made first, so that a bin that cannot be made stops it before anything is moved.
	make_dir bin "$bin"
	final=$libdir/$name
	if [ -e "$final" ] || [ -L "$final" ]; then
		mv "$final" "$staging/old" || die "cannot move $final away"
	fi
	if ! mv "$staged" "$final"; then
		[ ! -e "$staging/old" ] || mv "$staging/old" "$final"
		die "cannot move the release to $final"
	fi
	newlink=$bin/.yggdra.new.$$
	rm -f "$newlink"
	ln -s "$final/yggdra" "$newlink" || die "cannot make a link in $bin"
	mv -f "$newlink" "$bin/yggdra" || die "cannot replace $bin/yggdra"
	newlink=
	made=

	# One version at a time.
	for old in "$libdir"/yggdra-*-linux-x86_64; do
		[ "$old" != "$final" ] || continue
		[ -e "$old" ] || [ -L "$old" ] || continue
		rm -rf "$old" || echo "install.sh: cannot remove $old" >&2
	done

	say "installed yggdra $version: $bin/yggdra -> $final/yggdra"
	case ":${PATH:-}:" in
	*":$bin:"*) ;;
	*) say "add $bin to PATH to run yggdra" ;;
	esac
}

main "$@"
