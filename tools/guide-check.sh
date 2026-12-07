#!/bin/sh
# Checks the user guide, docs/guide: that the two languages (en and ja) are in step, page for page,
# and that the Markdown follows the formatting and link rules of docs/development.md#user-guide.
# The full check, tools/check.sh, runs it as the step guide-check.
#
# Usage: sh tools/guide-check.sh [<guide directory>]     (from any directory)
#
# The guide directory defaults to <repository root>/docs/guide. The repository root, which links
# into the repository are checked against, is always the one of this script, so a copy of the guide
# can be checked with the real repository.
#
# It reports every problem, not only the first, as one line each on standard error:
#   guide-check.sh: <file>[:<line>]: rule <id>: <problem>
# and ends with `guide-check.sh: ok` and status 0, or `guide-check.sh: <n> problem(s)` and status 1.
# The rule ids are those of docs/development.md#the-guide-check. <file> is relative to the guide directory.
#
# It needs only POSIX sh and POSIX utilities (awk, sed, sort, comm, find, grep), no git and no network.
# Its awk is POSIX awk only, so that it runs with gawk, mawk, and busybox: no gensub, no third
# argument of match, no IGNORECASE, no regular-expression intervals, and no \< or \y. It writes only
# to a temporary directory that it removes, and changes no file.
set -u

LC_ALL=C
export LC_ALL

root=$(cd "$(dirname "$0")/.." && pwd) || exit 1

if [ $# -gt 1 ]; then
	echo "usage: sh tools/guide-check.sh [<guide directory>]" >&2
	exit 2
fi
given=${1:-$root/docs/guide}
if [ ! -d "$given" ]; then
	printf '%s\n' "guide-check.sh: $given: rule 0: the guide directory does not exist" >&2
	printf '%s\n' "guide-check.sh: 1 problem(s)" >&2
	exit 1
fi
guide=$(cd "$given" && pwd) || exit 1

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

tab=$(printf '\t')
problems="$tmp/problems"
: >"$problems"

# problem <file> <line or 0> <rule> <text>
problem() {
	if [ "$2" -gt 0 ]; then
		printf '%s\n' "guide-check.sh: $1:$2: rule $3: $4" >>"$problems"
	else
		printf '%s\n' "guide-check.sh: $1: rule $3: $4" >>"$problems"
	fi
}

# The awk program that reads one page. The environment has GC_REL, the page's path relative to the
# guide directory. It writes, to the files that the variables name:
#   problems  the problems of rule 7 (appended)
#   heads     <line> TAB - TAB <level>      the ATX headings outside fenced blocks
#   fences    <line> TAB <block> TAB <line>  every line of every fenced block, fences included
#   images    <line> TAB - TAB <target>     the image targets, outside code
#   links     <target>                      the other link targets, outside code
#   rels      <rel> TAB <line> TAB /<path> TAB <target>   the resolved relative targets
#   gh        <rel> TAB <line> TAB /<path> TAB #<fragment>  the links into the repository on GitHub
cat >"$tmp/scan.awk" <<'EOF'
function problem(ln, rule, msg) {
	if (ln > 0) {
		print "guide-check.sh: " rel ":" ln ": rule " rule ": " msg >> pf
	} else {
		print "guide-check.sh: " rel ": rule " rule ": " msg >> pf
	}
}

function lead_ticks(s,   n) {
	n = 0
	while (substr(s, n + 1, 1) == "`") {
		n++
	}
	return n
}

# strip_code(s): s with every inline code span replaced by one space. A run of backticks opens a
# span that the next run of the same length closes; a run without one is text.
function strip_code(s,   out, n, i, j, k, m, run, found) {
	out = ""
	n = length(s)
	i = 1
	while (i <= n) {
		if (substr(s, i, 1) != "`") {
			out = out substr(s, i, 1)
			i++
			continue
		}
		j = i
		while (j <= n && substr(s, j, 1) == "`") {
			j++
		}
		run = j - i
		k = j
		found = 0
		while (k <= n) {
			if (substr(s, k, 1) == "`") {
				m = k
				while (m <= n && substr(s, m, 1) == "`") {
					m++
				}
				if (m - k == run) {
					found = 1
					break
				}
				k = m
			} else {
				k++
			}
		}
		if (found) {
			out = out " "
			i = m
		} else {
			out = out substr(s, i, run)
			i = j
		}
	}
	return out
}

# resolve(t): the path of the relative target t from the directory of the page, without . and ..
# segments, or "" when it leaves the guide directory.
function resolve(t,   full, n, parts, i, depth, stack, out) {
	if (dirpart == "") {
		full = t
	} else {
		full = dirpart "/" t
	}
	n = split(full, parts, "/")
	depth = 0
	for (i = 1; i <= n; i++) {
		if (parts[i] == "" || parts[i] == ".") {
			continue
		}
		if (parts[i] == "..") {
			if (depth == 0) {
				return ""
			}
			depth--
			continue
		}
		depth++
		stack[depth] = parts[i]
	}
	out = ""
	for (i = 1; i <= depth; i++) {
		out = out "/" stack[i]
	}
	return out
}

function frag_of(t) {
	if (index(t, "#") == 0) {
		return ""
	}
	return substr(t, index(t, "#"))
}

# link(t, isimg, ln): classifies one link or image target.
function link(t, isimg, ln,   path, frag, p, r) {
	sub("[ \t].*$", "", t)
	if (isimg) {
		print ln "\t-\t" t >> oimages
	} else {
		print t >> olinks
	}
	if (t ~ "^https?://") {
		if (index(t, ghblob) == 1) {
			p = substr(t, length(ghblob) + 1)
		} else if (index(t, ghtree) == 1) {
			p = substr(t, length(ghtree) + 1)
		} else {
			return
		}
		frag = frag_of(p)
		if (frag != "") {
			p = substr(p, 1, index(p, "#") - 1)
		}
		print rel "\t" ln "\t/" p "\t" frag >> ogh
		return
	}
	if (t == "") {
		problem(ln, "7a", "a link has an empty target")
		return
	}
	if (substr(t, 1, 1) == "/") {
		problem(ln, "7a", "the link target \"" t "\" is an absolute path")
		return
	}
	if (index(t, "#") > 0) {
		problem(ln, "7a", "the link target \"" t "\" has a fragment; github.com and Hugo each make the anchors of a page, and they are not checked")
		return
	}
	if (t ~ "^[A-Za-z][-A-Za-z0-9+.]*:") {
		problem(ln, "7a", "the link target \"" t "\" is not a relative path or an http(s) link")
		return
	}
	r = resolve(t)
	if (r == "") {
		problem(ln, "7a", "the link target \"" t "\" leaves the guide directory")
		return
	}
	print rel "\t" ln "\t" r "\t" t >> orels
}

# scan_links(s, ln): every [text](target) of s, which has no code in it.
function scan_links(s, ln,   rest, off, p, abs, after, q, tgt, i, depth, c, isimg) {
	rest = s
	off = 0
	while ((p = index(rest, "](")) > 0) {
		abs = off + p
		after = substr(rest, p + 2)
		q = index(after, ")")
		if (q == 0) {
			break
		}
		tgt = substr(after, 1, q - 1)
		depth = 1
		i = abs - 1
		while (i >= 1) {
			c = substr(s, i, 1)
			if (c == "]") {
				depth++
			} else if (c == "[") {
				depth--
				if (depth == 0) {
					break
				}
			}
			i--
		}
		if (depth == 0) {
			isimg = (i > 1 && substr(s, i - 1, 1) == "!")
			link(tgt, isimg, ln)
		}
		rest = substr(rest, p + 1 + q + 1)
		off = off + p + 1 + q
	}
}

BEGIN {
	rel = ENVIRON["GC_REL"]
	dirpart = rel
	if (index(dirpart, "/") > 0) {
		sub("/[^/]*$", "", dirpart)
	} else {
		dirpart = ""
	}
	ghblob = "https://github.com/shutx-net/yggdra/blob/main/"
	ghtree = "https://github.com/shutx-net/yggdra/tree/main/"
	infence = 0
	fenceblock = 0
	prevkind = "start"
	closeline = 0
}

{
	line = $0
	if (index(line, "{{") > 0) {
		problem(NR, "7d", "`{{` can start a Hugo shortcode, which Hugo reads in code too")
	}
	if (infence) {
		print NR "\t" fenceblock "\t" line >> ofences
		n = lead_ticks(line)
		if (n >= fencelen && substr(line, n + 1) ~ "^[ \t]*$") {
			infence = 0
			prevkind = "close"
			closeline = NR
		}
		next
	}

	blank = (line ~ "^[ \t\r]*$")
	if (prevkind == "close" && !blank) {
		problem(closeline, "7f", "a closing fence must be followed by a blank line")
	}
	okprev = (prevkind == "start" || prevkind == "blank" || prevkind == "close")

	n = lead_ticks(line)
	if (n >= 3) {
		if (!okprev) {
			problem(NR, "7f", "an opening fence must follow a blank line")
		}
		infence = 1
		fencelen = n
		fencestart = NR
		fenceblock++
		print NR "\t" fenceblock "\t" line >> ofences
		prevkind = "open"
		next
	}
	if (line ~ "^[ \t]+```") {
		problem(NR, "7h", "a fence is indented; fences never sit inside list items")
	}

	stripped = strip_code(line)
	kind = "text"
	level = 0
	if (blank) {
		kind = "blank"
	} else if (match(line, "^#+") && RLENGTH <= 6 && (length(line) == RLENGTH || substr(line, RLENGTH + 1, 1) ~ "[ \t]")) {
		kind = "heading"
		level = RLENGTH
	} else if (line ~ "^([-*] |[0-9]+[.] )") {
		kind = "list"
	} else if (line ~ "^[ \t]" && prevkind == "list") {
		kind = "list"
	} else if (line ~ "^[|]") {
		kind = "table"
	}

	if (kind == "heading") {
		if (!okprev) {
			problem(NR, "7f", "a heading must follow a blank line")
		}
		print NR "\t-\t" level >> oheads
	} else if (kind == "list" && line ~ "^([-*] |[0-9]+[.] )") {
		if (!okprev && prevkind != "list") {
			problem(NR, "7f", "the first item of a list must follow a blank line")
		}
	} else if (kind == "table") {
		if (!okprev && prevkind != "table") {
			problem(NR, "7f", "the first row of a table must follow a blank line")
		}
	}

	if (line ~ "^\\[[^]]*\\]:") {
		problem(NR, "7g", "a reference-style link definition; write the link in place")
	}
	if (stripped ~ "<[A-Za-z/!]") {
		problem(NR, "7e", "a `<` followed by a letter, `/`, or `!` outside code is read as HTML; put it in a code span")
	}
	if (index(stripped, "--") > 0 && line !~ "^[-|: ]*$") {
		problem(NR, "7e", "`--` outside code is turned into a dash by Hugo; put it in a code span")
	}

	scan_links(stripped, NR)
	prevkind = kind
}

END {
	if (infence) {
		problem(fencestart, "7f", "the fence that opens here is never closed")
	}
}
EOF

# The awk program that finds out whether a Markdown file has a heading whose GitHub slug is the
# variable frag. It prints found or nothing.
cat >"$tmp/slug.awk" <<'EOF'
function lead_ticks(s,   n) {
	n = 0
	while (substr(s, n + 1, 1) == "`") {
		n++
	}
	return n
}

function slug(h,   out, i, c) {
	sub("^#+[ \t]*", "", h)
	sub("[ \t]+#+[ \t]*$", "", h)
	sub("[ \t]+$", "", h)
	gsub("[]][(][^)]*[)]", "", h)
	out = ""
	for (i = 1; i <= length(h); i++) {
		c = substr(h, i, 1)
		if (c ~ "[A-Z]") {
			out = out tolower(c)
		} else if (c ~ "[a-z0-9_-]") {
			out = out c
		} else if (c == " ") {
			out = out "-"
		} else if (index(ascii, c) == 0) {
			out = out c
		}
	}
	return out
}

BEGIN {
	for (i = 1; i < 128; i++) {
		ascii = ascii sprintf("%c", i)
	}
	frag = ENVIRON["GC_FRAG"]
}

{
	if (infence) {
		n = lead_ticks($0)
		if (n >= fencelen && substr($0, n + 1) ~ "^[ \t]*$") {
			infence = 0
		}
		next
	}
	n = lead_ticks($0)
	if (n >= 3) {
		infence = 1
		fencelen = n
		next
	}
	if (match($0, "^#+") && RLENGTH <= 6 && (length($0) == RLENGTH || substr($0, RLENGTH + 1, 1) ~ "[ \t]")) {
		s = slug($0)
		if (seen[s] == 0) {
			full = s
		} else {
			full = s "-" seen[s]
		}
		seen[s]++
		if (full == frag) {
			found = 1
		}
	}
}

END {
	if (found) {
		print "found"
	}
}
EOF

# The awk program that compares two extracts of a page (variables en and ja, the files; enname and
# janame, the pages), and says where the first difference is. kind is heads, fences, or images.
cat >"$tmp/compare.awk" <<'EOF'
function parse(l) {
	ln = l
	sub("\t.*", "", ln)
	b = substr(l, length(ln) + 2)
	g = b
	sub("\t.*", "", g)
	p = substr(b, length(g) + 2)
}

function msg(l, rule, text) {
	if (l > 0) {
		print "guide-check.sh: " janame ":" l ": rule " rule ": " text
	} else {
		print "guide-check.sh: " janame ": rule " rule ": " text
	}
}

BEGIN {
	while ((getline l < en) > 0) {
		ne++
		parse(l)
		le[ne] = ln
		ge[ne] = g
		pe[ne] = p
	}
	while ((getline l < ja) > 0) {
		nj++
		parse(l)
		lj[nj] = ln
		gj[nj] = g
		pj[nj] = p
	}
	n = ne
	if (nj > n) {
		n = nj
	}
	for (i = 1; i <= n; i++) {
		if (i > ne || i > nj || pe[i] != pj[i]) {
			break
		}
	}
	if (i > n) {
		exit 0
	}
	if (kind == "heads") {
		if (i > nj) {
			msg(0, 2, "has " nj " headings, but " enname " has " ne ", so heading " i " is missing")
		} else if (i > ne) {
			msg(lj[i], 2, "heading " i " has no counterpart: " enname " has only " ne " headings")
		} else {
			msg(lj[i], 2, "heading " i " is level " pj[i] ", but heading " i " of " enname " is level " pe[i])
		}
	} else if (kind == "fences") {
		if (i > nj) {
			msg(0, 3, "the fenced blocks end early: block " ge[i] " of " enname " (line " le[i] ") is missing, or is cut short")
		} else if (i > ne) {
			msg(lj[i], 3, "fenced block " gj[i] " has no counterpart in " enname)
		} else {
			msg(lj[i], 3, "fenced block " gj[i] " differs from " enname " (line " le[i] " there); the blocks must be identical, byte for byte")
		}
	} else {
		if (i > nj) {
			msg(0, 4, "image " i " of " enname ", \"" pe[i] "\", is missing")
		} else if (i > ne) {
			msg(lj[i], 4, "image " i ", \"" pj[i] "\", is not in " enname)
		} else {
			msg(lj[i], 4, "image " i " is \"" pj[i] "\", but " enname " has \"" pe[i] "\"")
		}
	}
}
EOF


# The extracts of every page, and the problems of rule 7 that need only the page.
mkdir "$tmp/x" || exit 1
find "$guide" -name '*.md' -type f | sort >"$tmp/pages.list"
: >"$tmp/rels"
: >"$tmp/gh"
while IFS= read -r f; do
	page=${f#"$guide"/}
	base="$tmp/x/$page"
	mkdir -p "$(dirname "$base")" || exit 1
	: >"$base.heads"
	: >"$base.fences"
	: >"$base.images"
	: >"$base.links"
	GC_REL=$page awk -v pf="$problems" -v oheads="$base.heads" -v ofences="$base.fences" \
		-v oimages="$base.images" -v olinks="$base.links" -v orels="$tmp/rels" -v ogh="$tmp/gh" \
		-f "$tmp/scan.awk" "$f" || exit 1
done <"$tmp/pages.list"

# Rule 1: the same pages in en and ja, and no subdirectory. list_names <lang> writes the sorted
# names of the pages of <lang> to $tmp/names.<lang>.
list_names() {
	: >"$tmp/names.$1"
	if [ ! -d "$guide/$1" ]; then
		problem "$1" 0 1 "the directory is missing; the guide has en and ja"
		return
	fi
	for p in "$guide/$1"/* "$guide/$1"/.[!.]*; do
		if [ ! -e "$p" ] && [ ! -L "$p" ]; then
			continue
		fi
		name=${p##*/}
		if [ -d "$p" ]; then
			problem "$1/$name" 0 1 "a subdirectory; the pages are files of $1 itself"
		else
			case $name in
			*.md) printf '%s\n' "$name" >>"$tmp/names.$1" ;;
			esac
		fi
	done
	sort -o "$tmp/names.$1" "$tmp/names.$1"
}
list_names en
list_names ja
comm -23 "$tmp/names.en" "$tmp/names.ja" >"$tmp/only.en"
comm -13 "$tmp/names.en" "$tmp/names.ja" >"$tmp/only.ja"
comm -12 "$tmp/names.en" "$tmp/names.ja" >"$tmp/both"
while IFS= read -r name; do
	problem "en/$name" 0 1 "there is no ja/$name"
done <"$tmp/only.en"
while IFS= read -r name; do
	problem "ja/$name" 0 1 "there is no en/$name"
done <"$tmp/only.ja"

# compare <kind> <extract suffix> <name>: rules 2, 3, and 4 of one pair of pages.
compare() {
	awk -v kind="$1" -v en="$tmp/x/en/$3.$2" -v ja="$tmp/x/ja/$3.$2" -v enname="en/$3" -v janame="ja/$3" \
		-f "$tmp/compare.awk" >>"$problems"
}

# quoted <file>: the lines of the file in quotes, on one line.
quoted() {
	sed 's/.*/"&"/' "$1" | tr '\n' ' ' | sed 's/ $//'
}

# Rules 2 to 5, for each pair.
while IFS= read -r name; do
	compare heads heads "$name"
	compare fences fences "$name"
	compare images images "$name"
	for lang in en ja; do
		sed -e 's|\.\./en/|../LANG/|g' -e 's|\.\./ja/|../LANG/|g' "$tmp/x/$lang/$name.links" | sort >"$tmp/norm.$lang"
	done
	comm -23 "$tmp/norm.en" "$tmp/norm.ja" >"$tmp/link.only.en"
	comm -13 "$tmp/norm.en" "$tmp/norm.ja" >"$tmp/link.only.ja"
	if [ -s "$tmp/link.only.en" ] || [ -s "$tmp/link.only.ja" ]; then
		problem "ja/$name" 0 5 "the link targets differ from en/$name; only in en: $(quoted "$tmp/link.only.en"); only in ja: $(quoted "$tmp/link.only.ja")"
	fi
done <"$tmp/both"

# Rule 6: each page links to its counterpart.
while IFS= read -r name; do
	if ! grep -Fxq -- "../ja/$name" "$tmp/x/en/$name.links"; then
		problem "en/$name" 0 6 "the page does not link to ../ja/$name"
	fi
done <"$tmp/names.en"
while IFS= read -r name; do
	if ! grep -Fxq -- "../en/$name" "$tmp/x/ja/$name.links"; then
		problem "ja/$name" 0 6 "the page does not link to ../en/$name"
	fi
done <"$tmp/names.ja"

# Rule 7a: the relative targets resolve to files of the guide. The files that are used are kept for
# rule 8.
: >"$tmp/refs"
while IFS="$tab" read -r page line path target; do
	printf '%s\n' "${path#/}" >>"$tmp/refs"
	if [ ! -f "$guide$path" ]; then
		problem "$page" "$line" 7a "the link target \"$target\" is not an existing file of the guide (looked for ${path#/})"
	fi
done <"$tmp/rels"

# Rule 7b: the links into the repository on GitHub name existing paths and headings.
while IFS="$tab" read -r page line path frag; do
	path=${path#/}
	frag=${frag#"#"}
	case "/$path/" in
	*/../* | */./*)
		problem "$page" "$line" 7b "the GitHub link names \"$path\", which leaves the repository"
		continue
		;;
	esac
	if [ ! -e "$root/$path" ]; then
		problem "$page" "$line" 7b "the GitHub link names \"$path\", which is not in the repository"
		continue
	fi
	if [ -z "$frag" ]; then
		continue
	fi
	case $path in
	*.md) ;;
	*) continue ;;
	esac
	if [ -f "$root/$path" ]; then
		found=$(GC_FRAG=$frag awk -f "$tmp/slug.awk" "$root/$path")
		if [ -z "$found" ]; then
			problem "$page" "$line" 7b "$path has no heading whose GitHub anchor is \"$frag\""
		fi
	fi
done <"$tmp/gh"

# Rule 8: every file of images/ is a .png that some page references.
if [ -d "$guide/images" ]; then
	find "$guide/images" -type f | sort >"$tmp/images.list"
	while IFS= read -r f; do
		img=${f#"$guide"/}
		case $img in
		*.png) ;;
		*)
			problem "$img" 0 8 "not a .png file"
			continue
			;;
		esac
		if ! grep -Fxq -- "$img" "$tmp/refs"; then
			problem "$img" 0 8 "no page references this image"
		fi
	done <"$tmp/images.list"
fi

if [ -s "$problems" ]; then
	cat "$problems" >&2
	printf '%s\n' "guide-check.sh: $(grep -c '' "$problems") problem(s)" >&2
	exit 1
fi
printf '%s\n' "guide-check.sh: ok"
