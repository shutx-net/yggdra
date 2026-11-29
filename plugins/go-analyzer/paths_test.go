package main

import (
	"reflect"
	"testing"
)

func TestRewriterMessage(t *testing.T) {
	r := rewriter{root: "/work/mod", goroot: "/usr/local/go", gomodcache: "/home/u/go/pkg/mod"}
	tests := []struct {
		name string
		r    rewriter
		in   string
		want string
	}{
		{"root file with position", r, "/work/mod/a.go:3:4: undefined: x", "a.go:3:4: undefined: x"},
		{"root subdirectory", r, "/work/mod/sub/dir/x.go", "sub/dir/x.go"},
		{"the root itself", r, "/work/mod", "."},
		{"the root with a trailing slash", r, "/work/mod/", "."},
		{"the root in a sentence", r, "cannot open /work/mod: no such file", "cannot open .: no such file"},
		{"the root followed by a colon", r, "/work/mod:3", ".:3"},
		{"GOROOT", r, "/usr/local/go/src/fmt/print.go:10:2", "$GOROOT/src/fmt/print.go:10:2"},
		{"the GOROOT directory", r, "/usr/local/go", "$GOROOT"},
		{"module cache", r, "/home/u/go/pkg/mod/golang.org/x/mod@v0.42.0/modfile/rule.go:1:1", "$GOMODCACHE/golang.org/x/mod@v0.42.0/modfile/rule.go:1:1"},
		{"the module cache directory", r, "(/home/u/go/pkg/mod)", "($GOMODCACHE)"},
		{"other absolute path", r, "/etc/passwd", "$OUTSIDE"},
		{"other absolute path with position", r, "/abs/x.go:3:4: bad", "$OUTSIDE:3:4: bad"},
		{"a root inside the module cache", rewriter{root: "/home/u/go/pkg/mod/example.com/m@v1.0.0", goroot: "/usr/local/go", gomodcache: "/home/u/go/pkg/mod"},
			"/home/u/go/pkg/mod/example.com/m@v1.0.0/a.go:1:1 and /home/u/go/pkg/mod/other@v1.0.0/b.go:2:2",
			"a.go:1:1 and $GOMODCACHE/other@v1.0.0/b.go:2:2"},
		{"a sibling that shares a prefix with the root", rewriter{root: "/a/b"}, "/a/bc/x.go:3:4 /a/b/x.go:3:4 /a/b-c", "$OUTSIDE:3:4 x.go:3:4 $OUTSIDE"},
		{"a sibling that shares a prefix with GOROOT", rewriter{goroot: "/usr/go"}, "/usr/go1/src/x.go /usr/go/src/x.go", "$OUTSIDE $GOROOT/src/x.go"},
		{"double quotes", r, `open "/work/mod/x.go": no such file`, `open "x.go": no such file`},
		{"single quotes", r, `import '/etc/passwd'`, `import '$OUTSIDE'`},
		{"backquotes", r, "`/work/mod/x.go`", "`x.go`"},
		{"parentheses", r, "(/work/mod/x.go:1:2)", "(x.go:1:2)"},
		{"brackets and braces", r, "[/elsewhere/y.go] {/work/mod/z.go}", "[$OUTSIDE] {z.go}"},
		{"angle brackets", r, "<unknown>:</usr/local/go/src/x.go>", "<unknown>:<$GOROOT/src/x.go>"},
		{"after an equals sign", r, "dir=/work/mod/x pkg=/elsewhere/y", "dir=x pkg=$OUTSIDE"},
		{"after a comma and a semicolon", r, "/a/x,/b/y;/c/z", "$OUTSIDE,$OUTSIDE;$OUTSIDE"},
		{"after a colon is not a path", r, "x:/abs/y.go", "x:/abs/y.go"},
		{"a URL", r, "see https://go.dev/doc/modules/gomod-ref for more", "see https://go.dev/doc/modules/gomod-ref for more"},
		{"a URL with a port", r, "https://example.com:8080/a/b", "https://example.com:8080/a/b"},
		{"a relative position", r, "a.go:3:4: undefined: x", "a.go:3:4: undefined: x"},
		{"relative paths", r, "./x.go ../y.go sub/z.go", "./x.go ../y.go sub/z.go"},
		{"several paths", r, "/work/mod/a.go imports /elsewhere/b.go and /usr/local/go/src/c.go", "a.go imports $OUTSIDE and $GOROOT/src/c.go"},
		{"a lone slash and double slashes", r, "a / b // c (/) //go:build", "a / b // c (/) //go:build"},
		{"no path", r, "undefined: x", "undefined: x"},
		{"empty", r, "", ""},
		{"non-ASCII text", r, "エラー /work/mod/x.go です /etc/y", "エラー x.go です $OUTSIDE"},
		{"an ideographic space before a path", r, "エラー\u3000/etc/y", "エラー\u3000$OUTSIDE"},
		{"a root with a space", rewriter{root: "/tmp/my dir/mod"}, "/tmp/my dir/mod/x.go:3:4: bad /tmp/my dir/mod", "x.go:3:4: bad ."},
		{"a root with a space and a nested directory with one", rewriter{root: "/tmp/my dir/mod"}, "/tmp/my dir/mod/sub dir/x.go:3:4", "sub dir/x.go:3:4"},
		{"no directories known", rewriter{}, "/a/b:3 c", "$OUTSIDE:3 c"},
		{"already rewritten GOROOT", r, "$GOROOT/src/x.go:1:1", "$GOROOT/src/x.go:1:1"},
		{"already rewritten module cache", r, "($GOMODCACHE/x@v1/y.go) and $OUTSIDE/y", "($GOMODCACHE/x@v1/y.go) and $OUTSIDE/y"},
		{"the filesystem root as root", rewriter{root: "/"}, "/etc/passwd:3 /", "etc/passwd:3 ."},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := tt.r.message(tt.in)
			if got != tt.want {
				t.Errorf("message(%q) = %q, want %q", tt.in, got, tt.want)
			}
			// A rewritten message holds no absolute path any more, so
			// rewriting it again changes nothing.
			if again := tt.r.message(got); again != got {
				t.Errorf("message is not idempotent: %q became %q", got, again)
			}
		})
	}
}

func TestRewriterPosition(t *testing.T) {
	r := rewriter{root: "/work/mod", goroot: "/usr/local/go", gomodcache: "/home/u/go/pkg/mod"}
	tests := []struct {
		name       string
		file       string
		line, col  int
		wantLoc    *location
		wantPrefix string
	}{
		{"relative file", "a/b.go", 3, 4, &location{File: "a/b.go", Line: 3, Col: 4}, ""},
		{"absolute file in the root", "/work/mod/a/b.go", 3, 4, &location{File: "a/b.go", Line: 3, Col: 4}, ""},
		{"an unclean path in the root", "/work/mod/./a//b.go", 5, 1, &location{File: "a/b.go", Line: 5, Col: 1}, ""},
		{"a file in the root without a position", "a.go", 0, 0, &location{File: "a.go"}, ""},
		{"a file in the root with a line only", "a.go", 7, 0, &location{File: "a.go", Line: 7}, ""},
		{"a column without a line is dropped", "a.go", 0, 5, &location{File: "a.go"}, ""},
		{"a file whose name starts with dots", "..x.go", 1, 1, &location{File: "..x.go", Line: 1, Col: 1}, ""},
		{"outside the root", "/other/x.go", 3, 4, nil, "$OUTSIDE:3:4: "},
		{"outside the root with a line only", "/other/x.go", 3, 0, nil, "$OUTSIDE:3: "},
		{"outside the root without a position", "/other/x.go", 0, 0, nil, "$OUTSIDE: "},
		{"a sibling of the root", "/work/mod2/x.go", 1, 2, nil, "$OUTSIDE:1:2: "},
		{"a relative file that leaves the root", "../x.go", 1, 2, nil, "$OUTSIDE:1:2: "},
		{"GOROOT", "/usr/local/go/src/fmt/print.go", 10, 2, nil, "$GOROOT/src/fmt/print.go:10:2: "},
		{"the module cache", "/home/u/go/pkg/mod/x@v1/y.go", 4, 5, nil, "$GOMODCACHE/x@v1/y.go:4:5: "},
		{"the root itself", "/work/mod", 3, 4, nil, ".:3:4: "},
		{"no file", "", 3, 4, nil, ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			gotLoc, gotPrefix := r.position(tt.file, tt.line, tt.col)
			if !reflect.DeepEqual(gotLoc, tt.wantLoc) || gotPrefix != tt.wantPrefix {
				t.Errorf("position(%q, %d, %d) = %+v, %q; want %+v, %q",
					tt.file, tt.line, tt.col, gotLoc, gotPrefix, tt.wantLoc, tt.wantPrefix)
			}
		})
	}

	t.Run("a root with a space", func(t *testing.T) {
		r := rewriter{root: "/tmp/my dir/mod"}
		gotLoc, gotPrefix := r.position("/tmp/my dir/mod/x.go", 3, 4)
		if want := (&location{File: "x.go", Line: 3, Col: 4}); !reflect.DeepEqual(gotLoc, want) || gotPrefix != "" {
			t.Errorf("position = %+v, %q; want %+v", gotLoc, gotPrefix, want)
		}
	})
}
