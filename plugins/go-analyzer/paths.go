package main

import (
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// rewriter keeps absolute paths out of diagnostics (docs/go-analyzer.md,
// "Paths in Messages"). Its fields are absolute, cleaned directories.
type rewriter struct {
	root       string // the module's root directory
	goroot     string
	gomodcache string
}

// directory is a directory that message rewrites, and what its path becomes.
type directory struct {
	path        string
	replacement string // empty for the root: paths inside it become relative
}

// directories returns the directories that message knows, longest first, so
// that the longest one wins when they are nested.
func (r rewriter) directories() []directory {
	var dirs []directory
	for _, d := range []directory{
		{r.root, ""},
		{r.goroot, "$GOROOT"},
		{r.gomodcache, "$GOMODCACHE"},
	} {
		if d.path != "" {
			dirs = append(dirs, d)
		}
	}
	sort.SliceStable(dirs, func(i, j int) bool { return len(dirs[i].path) > len(dirs[j].path) })
	return dirs
}

// message rewrites every absolute path in s: a path inside the root becomes
// relative to it (the root itself becomes "."), a path inside GOROOT or the
// module cache starts with $GOROOT or $GOMODCACHE, and any other absolute path
// becomes $OUTSIDE. When directories are nested, the longest one wins.
//
// A path starts with a '/' at the start of s or after a start delimiter (white
// space and the characters "'`()[]{}<>,;=) and ends at the next end delimiter
// (the same characters and ':'). The three directories are matched literally,
// so they may contain delimiters themselves, but only at path boundaries: /a/bc
// is not inside /a/b. A ':' never starts a path, so URLs and positions such as
// a.go:3:4 stay unchanged, while /abs/x.go:3:4 becomes $OUTSIDE:3:4. Relative
// paths are left unchanged.
func (r rewriter) message(s string) string {
	dirs := r.directories()
	var b strings.Builder
	for i := 0; i < len(s); {
		if s[i] != '/' || !pathMayStartAt(s, i) {
			b.WriteByte(s[i])
			i++
			continue
		}
		if d, rest, ok := matchDirectory(dirs, s[i:]); ok {
			// rest is what follows the directory: empty, or a '/' and more,
			// or an end delimiter and more.
			switch {
			case d.replacement != "":
				b.WriteString(d.replacement)
				i = len(s) - len(rest)
			case strings.HasPrefix(rest, "/"):
				// <root>/more becomes more. Nothing after the slash leaves
				// the root itself.
				rest = rest[1:]
				if rest == "" || isEndDelimiter(firstRune(rest)) {
					b.WriteByte('.')
				}
				i = len(s) - len(rest)
			default:
				b.WriteByte('.')
				i = len(s) - len(rest)
			}
			continue
		}
		if i+1 < len(s) && s[i+1] != '/' && !isEndDelimiter(firstRune(s[i+1:])) {
			end := i + 1
			for end < len(s) && !isEndDelimiter(firstRune(s[end:])) {
				end += runeLen(s[end:])
			}
			b.WriteString("$OUTSIDE")
			i = end
			continue
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

// pathMayStartAt reports whether the '/' at s[i] is at the start of s or
// directly after a start delimiter.
func pathMayStartAt(s string, i int) bool {
	if i == 0 {
		return true
	}
	c, _ := utf8.DecodeLastRuneInString(s[:i])
	return isStartDelimiter(c)
}

// matchDirectory finds the longest directory that s, which starts with a '/',
// begins with, and returns what follows it. The directory must end at a path
// boundary: the end of s, a '/', or an end delimiter.
func matchDirectory(dirs []directory, s string) (directory, string, bool) {
	for _, d := range dirs {
		// The directory "/" is the only one that ends with a slash. Its
		// remainder starts with the slash that it consumes.
		base := strings.TrimSuffix(d.path, "/")
		rest, ok := strings.CutPrefix(s, base)
		if !ok {
			continue
		}
		if d.path == "/" {
			if d.replacement != "" {
				// GOROOT or the module cache cannot be the filesystem root.
				continue
			}
			return d, rest, true
		}
		if rest == "" || rest[0] == '/' || isEndDelimiter(firstRune(rest)) {
			return d, rest, true
		}
	}
	return directory{}, "", false
}

func firstRune(s string) rune {
	c, _ := utf8.DecodeRuneInString(s)
	return c
}

func runeLen(s string) int {
	_, n := utf8.DecodeRuneInString(s)
	return n
}

func isStartDelimiter(c rune) bool {
	return unicode.IsSpace(c) || strings.ContainsRune("\"'`()[]{}<>,;=", c)
}

func isEndDelimiter(c rune) bool { return c == ':' || isStartDelimiter(c) }

// position converts the position of a problem into a diagnostic's loc. A
// relative file is joined to the root first. A file inside the root gives a
// location with the slash-separated path relative to the root, the line and
// col (0 means absent, and a col needs a line), and an empty prefix. Any other
// file gives no location and a prefix for the message, "<rewritten file>:<line>:<col>: ",
// with the line and col only when they are present. An empty file gives
// neither.
func (r rewriter) position(file string, line, col int) (*location, string) {
	if file == "" {
		return nil, ""
	}
	if line < 0 {
		line = 0
	}
	if line == 0 || col < 0 {
		col = 0
	}
	abs := file
	if !filepath.IsAbs(abs) {
		abs = filepath.Join(r.root, abs)
	}
	abs = filepath.Clean(abs)
	if rel, err := filepath.Rel(r.root, abs); err == nil {
		rel = filepath.ToSlash(rel)
		if rel != "." && rel != ".." && !strings.HasPrefix(rel, "../") {
			return &location{File: rel, Line: line, Col: col}, ""
		}
	}
	prefix := r.message(abs)
	if line != 0 {
		prefix += ":" + strconv.Itoa(line)
		if col != 0 {
			prefix += ":" + strconv.Itoa(col)
		}
	}
	return nil, prefix + ": "
}
