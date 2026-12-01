package corecheck

import "core:os"
import "core:strings"
import "core:testing"

// A fresh directory under the system's temporary directory, which the test removes with
// remove_test_dir. The tests never write to the working directory.
make_test_dir :: proc(t: ^testing.T) -> (path: string, ok: bool) {
	err: os.Error
	path, err = os.make_directory_temp("", "yggdra-corecheck-test-*", context.allocator)
	if !testing.expectf(t, err == nil, "cannot make a temporary directory: %v", err) {
		return "", false
	}
	return path, true
}

remove_test_dir :: proc(path: string) {
	os.remove_all(path)
	delete(path)
}

// Writes a file below the directory and makes the directories above it.
write_test_file :: proc(t: ^testing.T, dir, rel, text: string) -> bool {
	path := strings.concatenate({dir, "/", rel}, context.temp_allocator)
	if slash := strings.last_index_byte(path, '/'); slash > 0 {
		err := os.make_directory_all(path[:slash])
		if !testing.expectf(
			t,
			err == nil || err == .Exist,
			"cannot make the directory of %s: %v",
			rel,
			err,
		) {
			return false
		}
	}
	err := os.write_entire_file(path, text)
	return testing.expectf(t, err == nil, "cannot write %s: %v", rel, err)
}

@(test)
test_load_reads_the_odin_files_below_core_the_bindings_and_the_document :: proc(t: ^testing.T) {
	dir, made := make_test_dir(t)
	if !made {
		return
	}
	defer remove_test_dir(dir)
	// The sources of core/ and the bindings are read. A file elsewhere, in a subdirectory of the
	// bindings, or in another directory of third_party/ is not.
	ok :=
		write_test_file(t, dir, "core/a/a.odin", "package a\n") &&
		write_test_file(t, dir, "core/a/sub/b.odin", "package sub\n") &&
		write_test_file(t, dir, "core/a/notes.txt", "not a source\n") &&
		write_test_file(t, dir, "core/c/c_test.odin", "package c\n") &&
		write_test_file(t, dir, "docs/core.md", "# Core\n") &&
		write_test_file(t, dir, "docs/other.odin", "package other\n") &&
		write_test_file(t, dir, "tools/t.odin", "package t\n") &&
		write_test_file(t, dir, "third_party/odin-imgui/imgui.odin", "package imgui\n") &&
		write_test_file(t, dir, "third_party/odin-imgui/lib_name.odin", "package imgui\n") &&
		write_test_file(t, dir, "third_party/odin-imgui/readme.txt", "not a source\n") &&
		write_test_file(t, dir, "third_party/odin-imgui/dcimgui/c.odin", "package dcimgui\n") &&
		write_test_file(t, dir, "third_party/other/o.odin", "package o\n")
	if !ok {
		return
	}

	tree, err := load(dir, context.temp_allocator)
	testing.expect_value(t, err, "")
	testing.expect_value(t, tree.core_md, "# Core\n")
	// Only the files directly in the bindings' directory are read, and all sources are sorted.
	if !testing.expect_value(t, len(tree.sources), 5) {
		return
	}
	testing.expect_value(t, tree.sources[0].path, "core/a/a.odin")
	testing.expect_value(t, tree.sources[0].text, "package a\n")
	testing.expect_value(t, tree.sources[1].path, "core/a/sub/b.odin")
	testing.expect_value(t, tree.sources[1].text, "package sub\n")
	testing.expect_value(t, tree.sources[2].path, "core/c/c_test.odin")
	testing.expect_value(t, tree.sources[3].path, "third_party/odin-imgui/imgui.odin")
	testing.expect_value(t, tree.sources[3].text, "package imgui\n")
	testing.expect_value(t, tree.sources[4].path, "third_party/odin-imgui/lib_name.odin")
}

@(test)
test_load_names_the_bindings_that_it_cannot_read :: proc(t: ^testing.T) {
	dir, made := make_test_dir(t)
	if !made {
		return
	}
	defer remove_test_dir(dir)
	ok :=
		write_test_file(t, dir, "core/a/a.odin", "package a\n") &&
		write_test_file(t, dir, "docs/core.md", "# Core\n")
	if !ok {
		return
	}

	_, err := load(dir, context.temp_allocator)
	testing.expectf(
		t,
		strings.has_prefix(err, "cannot read third_party/odin-imgui: "),
		"the error is %q, want a prefix of \"cannot read third_party/odin-imgui: \"",
		err,
	)
}

@(test)
test_load_names_the_document_that_it_cannot_read :: proc(t: ^testing.T) {
	dir, made := make_test_dir(t)
	if !made {
		return
	}
	defer remove_test_dir(dir)
	if !write_test_file(t, dir, "core/a/a.odin", "package a\n") {
		return
	}

	_, err := load(dir, context.temp_allocator)
	testing.expectf(
		t,
		strings.has_prefix(err, "cannot read docs/core.md: "),
		"the error is %q, want a prefix of \"cannot read docs/core.md: \"",
		err,
	)
}

@(test)
test_load_names_the_directory_that_it_cannot_read :: proc(t: ^testing.T) {
	dir, made := make_test_dir(t)
	if !made {
		return
	}
	defer remove_test_dir(dir)
	if !write_test_file(t, dir, "docs/core.md", "# Core\n") {
		return
	}

	_, err := load(dir, context.temp_allocator)
	testing.expectf(
		t,
		strings.has_prefix(err, "cannot read core: "),
		"the error is %q, want a prefix of \"cannot read core: \"",
		err,
	)
}
