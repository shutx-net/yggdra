package main

import (
	"encoding/json"
	"go/version"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"testing"
)

// The tests in this file run the analyzer with the go command of an older Go
// release than the one that builds the tests, which runs unchanged
// (docs/go-analyzer.md#the-go-release). The environment variable
// YGGDRA_OLDER_GO names that go command by its absolute path, and the tests are
// skipped without it. The dev shell sets it to the go command of Go 1.26:
//
//	go test -count=1 -run OlderGoRelease -v .
const olderGoVariable = "YGGDRA_OLDER_GO"

// olderGo puts the go command that YGGDRA_OLDER_GO names first on PATH for the
// rest of the test, and returns its GOVERSION. It fails the test when that
// command is not of an older Go release than the one that built the test.
func olderGo(t *testing.T) string {
	t.Helper()
	goPath := os.Getenv(olderGoVariable)
	if goPath == "" {
		t.Skipf("%s is not set", olderGoVariable)
	}
	if !filepath.IsAbs(goPath) || filepath.Base(goPath) != "go" {
		t.Fatalf("%s = %q, want the absolute path of a go command", olderGoVariable, goPath)
	}
	t.Setenv("PATH", filepath.Dir(goPath)+string(os.PathListSeparator)+os.Getenv("PATH"))
	goVersion := hostGoVersion(t)
	have, built := firstField(goVersion), firstField(runtime.Version())
	if !version.IsValid(have) || !version.IsValid(built) || version.Compare(version.Lang(have), version.Lang(built)) >= 0 {
		t.Fatalf("%s reports %q, which is not an older Go release than %s, which built the test", olderGoVariable, goVersion, built)
	}
	return goVersion
}

// goDirective matches the go line of a go.mod and the go version that
// vendor/modules.txt records for a module.
var goDirective = regexp.MustCompile(`(?m)^(go |## explicit; go )(\S+)$`)

// lowerGoDirectives returns content with every go version of goDirective whose
// language version is newer than lang (go1.26) replaced by the first release of
// lang (1.26.0). With GOTOOLCHAIN=local the go command refuses a module that
// asks for a newer release than its own.
func lowerGoDirectives(content, lang string) string {
	return goDirective.ReplaceAllStringFunc(content, func(line string) string {
		m := goDirective.FindStringSubmatch(line)
		if version.Compare(version.Lang("go"+m[2]), lang) <= 0 {
			return line
		}
		return m[1] + strings.TrimPrefix(lang, "go") + ".0"
	})
}

func TestLowerGoDirectives(t *testing.T) {
	for _, tt := range []struct{ in, want string }{
		{"module m\n\ngo 1.27.0\n", "module m\n\ngo 1.26.0\n"},
		{"module m\n\ngo 1.27\n\nrequire x v1.0.0\n", "module m\n\ngo 1.26.0\n\nrequire x v1.0.0\n"},
		{"module m\n\ngo 1.26.3\n", "module m\n\ngo 1.26.3\n"},
		{"module m\n\ngo 1.21\n", "module m\n\ngo 1.21\n"},
		{"# x v0.0.0 => ../x\n## explicit; go 1.27.0\nx\n", "# x v0.0.0 => ../x\n## explicit; go 1.26.0\nx\n"},
		{"# x v1.0.0\n## explicit\nx\n", "# x v1.0.0\n## explicit\nx\n"},
		{"module m\n\ntoolchain go1.27.3\n", "module m\n\ntoolchain go1.27.3\n"},
	} {
		if got := lowerGoDirectives(tt.in, "go1.26"); got != tt.want {
			t.Errorf("lowerGoDirectives(%q) = %q, want %q", tt.in, got, tt.want)
		}
	}
}

// lowerFixtures copies fixtures/go into a temporary directory, with the go
// versions of every go.mod and vendor/modules.txt lowered to lang, and returns
// the copy's directory. The replace directives of the fixtures name their
// neighbors, so the copy keeps the whole tree.
func lowerFixtures(t *testing.T, lang string) string {
	t.Helper()
	src, err := filepath.Abs(fixturesDir)
	if err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(t.TempDir(), "go")
	if err := os.CopyFS(dst, os.DirFS(src)); err != nil {
		t.Fatal(err)
	}
	err = filepath.WalkDir(dst, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || (d.Name() != "go.mod" && d.Name() != "modules.txt") {
			return err
		}
		content, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if lowered := lowerGoDirectives(string(content), lang); lowered != string(content) {
			return os.WriteFile(path, []byte(lowered), 0o644)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return dst
}

// withGoVersion returns stream with the go_version of its header replaced by
// goVersion.
func withGoVersion(t *testing.T, stream, goVersion string) string {
	t.Helper()
	first, rest, _ := strings.Cut(stream, "\n")
	var head header
	if err := json.Unmarshal([]byte(first), &head); err != nil {
		t.Fatal(err)
	}
	old := `"go_version":` + strconv.Quote(head.Context.GoVersion)
	if strings.Count(first, old) != 1 {
		t.Fatalf("the header %s does not hold %s once", first, old)
	}
	return strings.Replace(first, old, `"go_version":`+strconv.Quote(goVersion), 1) + "\n" + rest
}

// TestOlderGoReleaseGolden runs the golden cases with the older go command, on
// a copy of the fixtures whose go versions are lowered to its release. Each
// stream must be the golden snapshot but for go_version in the header. toonew
// is left out: its one diagnostic is the go command's own refusal of the
// module, and it names the release of the go command.
func TestOlderGoReleaseGolden(t *testing.T) {
	goVersion := olderGo(t)
	fixtures := lowerFixtures(t, version.Lang(firstField(goVersion)))
	for _, tt := range goldenCases {
		if tt.module == "toonew" {
			continue
		}
		t.Run(tt.name, func(t *testing.T) {
			dir := filepath.Join(fixtures, tt.module)
			got := analyzeDir(t, dir, tt.args)
			checkSnapshot(t, got, dir)
			if t.Failed() {
				return
			}
			file := filepath.Join(goldenDir, tt.name+".jsonl")
			want, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			if wantOlder := withGoVersion(t, string(want), goVersion); got != wantOlder {
				t.Errorf("the output differs from %s with go_version %s: %s", file, goVersion, firstDifference(got, wantOlder))
			}
		})
	}
}

// TestOlderGoReleaseStandardLibrary analyzes the standard library of the older
// release, read by the type checker of the newer release that built the test.
func TestOlderGoReleaseStandardLibrary(t *testing.T) {
	goVersion := olderGo(t)
	goroot, _ := goDirs(t)
	if head := checkStandardLibrary(t, goroot); !t.Failed() && head.Context.GoVersion != goVersion {
		t.Errorf("go_version = %q, want %q", head.Context.GoVersion, goVersion)
	}
}

// TestOlderGoReleaseWalk checks the rules of the walk against the older go
// command, as TestWalkAgreesWithGoList does against the go command of the dev
// shell.
func TestOlderGoReleaseWalk(t *testing.T) {
	lang := version.Lang(firstField(olderGo(t)))
	checkWalkAgreesWithGoList(t, lowerGoDirectives(ignoreGoMod, lang), lowerGoDirectives(nestedGoMod, lang))
}
