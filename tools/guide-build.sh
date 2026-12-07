#!/bin/sh
# Builds the site of the user guide, docs/guide, with Hugo and the theme in third_party/hextra, and
# checks what it built: the language chooser and every page of the two languages are there, each with
# its language in <html lang>, one <h1> that is the first heading of its Markdown file, and a link that
# edits that file on GitHub; every page links to its counterpart in the other language, and the chooser
# to both home pages; every link and image that stays on the site names a file of the site; and no
# page loads a script, a stylesheet, an image, or an icon from another host. The full check,
# tools/check.sh, runs it as the step guide-build, and the Pages workflow publishes what it builds.
#
# Usage: sh tools/guide-build.sh <destination>    (from any directory, with hugo on PATH: the dev shell has it)
#
# <destination> must be missing or an empty directory. Hugo writes nothing beside the guide's sources,
# and its cache goes to a temporary directory that the script removes. It ends with
# `guide-build.sh: ok (...)` and status 0, or with one line per problem and status 1. It needs no git
# and no network, and its awk is POSIX awk only.
set -u

LC_ALL=C
export LC_ALL

root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
guide=$root/docs/guide

if [ $# -ne 1 ]; then
	echo "usage: sh tools/guide-build.sh <destination>" >&2
	exit 2
fi
if ! command -v hugo >/dev/null 2>&1; then
	echo "guide-build.sh: hugo not found; run this inside the dev shell: nix develop -c sh tools/guide-build.sh <destination>" >&2
	exit 1
fi
if [ -e "$1" ] && { [ ! -d "$1" ] || [ -n "$(ls -A "$1")" ]; }; then
	echo "guide-build.sh: $1 is not an empty directory" >&2
	exit 1
fi
mkdir -p "$1" || exit 1
dest=$(cd "$1" && pwd) || exit 1

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# A warning fails the build: raw HTML that the page would lose, a deprecated setting, or two pages
# with one address.
if ! hugo build --source "$guide" --destination "$dest" --cacheDir "$tmp/cache" --noBuildLock \
	--panicOnWarning --printPathWarnings; then
	echo "guide-build.sh: hugo failed" >&2
	exit 1
fi

# The site's address, from hugo.toml, and its path on the host, such as /yggdra/.
site=$(sed -n "s/^baseURL = '\\(https:\\/\\/[^']*\\/\\)'\$/\\1/p" "$guide/hugo.toml")
if [ -z "$site" ]; then
	echo "guide-build.sh: no baseURL = 'https://.../' in $guide/hugo.toml" >&2
	exit 1
fi
base=/${site#https://*/}

problems=$tmp/problems
: >"$problems"
problem() {
	printf '%s\n' "guide-build.sh: $1" >>"$problems"
}

# expect <page> <language> <source>: the page was built, in that language, with the first heading of
# its source, a path relative to docs/guide, as its one <h1>, and links to the page that edits the
# source. The theme makes the <h1> from the title that hugo.toml gives the page, and the heading hook
# leaves out the source's own. The theme makes the edit link from the path of the source file, and
# hugo.toml gives it to the pages that the mounts rename. The link check below leaves it alone, because
# it leaves the site.
expect() {
	if [ ! -f "$dest/$1" ]; then
		problem "$1: missing"
		return
	fi
	if ! grep -Eq "<html lang=\"$2\"[ >]" "$dest/$1"; then
		problem "$1: has no <html lang=\"$2\">"
	fi
	heading=$(sed -n '1s/^# //p' "$guide/$3")
	count=$(grep -o '<h1[ >]' "$dest/$1" | grep -c '')
	if [ "$count" -ne 1 ]; then
		problem "$1: has $count <h1>, not 1"
	else
		title=$(grep -o '<h1[ >][^<]*</h1>' "$dest/$1" | sed -e 's/<[^>]*>//g' -e "s/&#39;/'/g" \
			-e 's/&quot;/"/g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g')
		if [ "$title" != "$heading" ]; then
			problem "$1: its <h1> is \"$title\", but the first heading of $3 is \"$heading\" (hugo.toml gives the title)"
		fi
	fi
	if ! grep -Fq "href=\"https://github.com/shutx-net/yggdra/edit/main/docs/guide/$3\"" "$dest/$1"; then
		problem "$1: has no link that edits docs/guide/$3"
	fi
}
expect index.html en index.md
for lang in en ja; do
	for f in "$guide/$lang"/*.md; do
		name=${f##*/}
		expect "$lang/${name%.md}.html" "$lang" "$lang/$name"
	done
done

# Every href and src of every built page, as <page> TAB <value> TAB <the file of the site that it
# names>, or "-" when it leaves the site, or "+" when the page loads it from another host: the src of
# an element, or the href of a <link> other than rel="canonical" or "alternate". A link to another
# site, a data: URL, and a link to the same page give nothing.
cat >"$tmp/links.awk" <<'EOF'
# resolve(t): the file of the site that the path t names, relative to the page's directory, or to
# the site's root when it starts with /; "-" when it leaves the site.
function resolve(t,   full, n, parts, i, depth, stack, out) {
	if (substr(t, 1, 1) == "/") {
		full = t
	} else {
		full = dir "/" t
	}
	n = split(full, parts, "/")
	depth = 0
	for (i = 1; i <= n; i++) {
		if (parts[i] == "" || parts[i] == ".") {
			continue
		}
		if (parts[i] == "..") {
			if (depth == 0) {
				return "-"
			}
			depth--
			continue
		}
		depth++
		stack[depth] = parts[i]
	}
	out = ""
	for (i = 1; i <= depth; i++) {
		out = out (i > 1 ? "/" : "") stack[i]
	}
	if (out == "" || t ~ "/$" || t ~ "(^|/)[.][.]?$") {
		out = out (out == "" ? "" : "/") "index.html"
	}
	return out
}

BEGIN {
	dir = page
	if (index(dir, "/") > 0) {
		sub("/[^/]*$", "", dir)
	} else {
		dir = ""
	}
}

{
	s = $0
	while (match(s, "(<link [^>]*)?(href|src)=\"[^\"]*\"")) {
		v = substr(s, RSTART, RLENGTH)
		s = substr(s, RSTART + RLENGTH)
		# The whole <link> tag, whose rel may follow its href.
		tag = s
		sub(">.*$", "", tag)
		tag = v tag
		loads = v ~ "^src=" || (v ~ "^<link " && tag !~ "rel=\"(canonical|alternate)\"")
		sub("^.*(href|src)=\"", "", v)
		sub("\"$", "", v)
		t = v
		sub("#.*$", "", t)
		sub("[?].*$", "", t)
		if (t == "" || t ~ "^data:") {
			continue
		}
		if (index(t, site) == 1) {
			t = "/" substr(t, length(site) + 1)
		} else if (t ~ "^[A-Za-z][-A-Za-z0-9+.]*:" || t ~ "^//") {
			if (loads) {
				print page "\t" v "\t+"
			}
			continue
		} else if (index(t, base) == 1) {
			t = "/" substr(t, length(base) + 1)
		} else if (substr(t, 1, 1) == "/") {
			print page "\t" v "\t-"
			continue
		}
		print page "\t" v "\t" resolve(t)
	}
}
EOF
(cd "$dest" && find . -name '*.html' -type f) | sed 's|^\./||' | sort >"$tmp/pages"
: >"$tmp/links"
while IFS= read -r page; do
	awk -v page="$page" -v site="$site" -v base="$base" -f "$tmp/links.awk" "$dest/$page" >>"$tmp/links" || exit 1
done <"$tmp/pages"

tab=$(printf '\t')
while IFS="$tab" read -r page value file; do
	if [ "$file" = - ]; then
		problem "$page: the link \"$value\" leaves the site"
	elif [ "$file" = + ]; then
		problem "$page: loads \"$value\" from another host"
	elif [ ! -f "$dest/$file" ]; then
		problem "$page: the link \"$value\" names no file of the site (looked for $file)"
	fi
done <"$tmp/links"

# link <page> <file>: the page links to the file.
link() {
	if ! awk -F "$tab" -v p="$1" -v f="$2" '$1 == p && $3 == f { found = 1 } END { exit !found }' "$tmp/links"; then
		problem "$1: no link to $2"
	fi
}
link index.html en/index.html
link index.html ja/index.html
for f in "$guide/en"/*.md; do
	name=${f##*/}
	name=${name%.md}
	if [ -f "$guide/ja/$name.md" ]; then
		link "en/$name.html" "ja/$name.html"
		link "ja/$name.html" "en/$name.html"
	fi
done

if [ -s "$problems" ]; then
	cat "$problems" >&2
	printf '%s\n' "guide-build.sh: $(grep -c '' "$problems") problem(s)" >&2
	exit 1
fi
printf '%s\n' "guide-build.sh: ok ($(grep -c '' "$tmp/pages") pages, $(grep -c '' "$tmp/links") links on the site, in $dest)"
