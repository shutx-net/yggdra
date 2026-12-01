package snapshot

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

// A fresh directory under the system's temporary directory. The caller removes
// it with remove_test_dir.
@(private)
make_test_dir :: proc(t: ^testing.T) -> (path: string, ok: bool) {
	err: os.Error
	path, err = os.make_directory_temp("", "yggdra-snapshot-test-*", context.allocator)
	if !testing.expectf(t, err == nil, "cannot make a temporary directory: %v", err) {
		return "", false
	}
	return path, true
}

@(private)
remove_test_dir :: proc(path: string) {
	os.remove_all(path)
	delete(path)
}

// The names in a directory, sorted. The caller deletes them with delete_names.
@(private)
directory_names :: proc(path: string) -> (names: []string, ok: bool) {
	infos, err := os.read_all_directory_by_path(path, context.allocator)
	if err != nil {
		return nil, false
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	list := make([dynamic]string)
	for info in infos {
		append(&list, strings.clone(info.name))
	}
	slice.sort(list[:])
	return list[:], true
}

@(private)
expect_directory_is :: proc(t: ^testing.T, path: string, want: []string, loc := #caller_location) {
	names, ok := directory_names(path)
	if !testing.expectf(t, ok, "cannot list %s", path, loc = loc) {
		return
	}
	defer delete_names(names)
	testing.expectf(
		t,
		slice.equal(names, want),
		"%s holds %v, want %v",
		path,
		names,
		want,
		loc = loc,
	)
}

@(private)
all_byte_values :: proc() -> []byte {
	data := make([]byte, 256 * 3)
	for i in 0 ..< len(data) {
		data[i] = byte(i % 256)
	}
	return data
}

@(test)
test_write_file_writes_the_bytes_unchanged :: proc(t: ^testing.T) {
	dir, ok := make_test_dir(t)
	if !ok {
		return
	}
	defer remove_test_dir(dir)
	target := strings.concatenate({dir, "/out.jsonl"})
	defer delete(target)

	// Any bytes: the file is not re-encoded, so NUL and bytes that are not UTF-8 stay.
	data := all_byte_values()
	defer delete(data)
	testing.expect_value(t, write_file(target, data), nil)
	back, read_err := os.read_entire_file(target, context.allocator)
	defer delete(back)
	testing.expect_value(t, read_err, nil)
	testing.expect(t, slice.equal(back, data), "the bytes read back differ from the bytes written")
	// Only the target is left: no temporary file.
	expect_directory_is(t, dir, {"out.jsonl"})

	// Empty data make an empty file.
	empty := strings.concatenate({dir, "/empty.jsonl"})
	defer delete(empty)
	testing.expect_value(t, write_file(empty, nil), nil)
	size_back, size_err := os.read_entire_file(empty, context.allocator)
	defer delete(size_back)
	testing.expect_value(t, size_err, nil)
	testing.expect_value(t, len(size_back), 0)
	expect_directory_is(t, dir, {"empty.jsonl", "out.jsonl"})
}

@(test)
test_write_file_replaces_an_existing_file :: proc(t: ^testing.T) {
	dir, ok := make_test_dir(t)
	if !ok {
		return
	}
	defer remove_test_dir(dir)
	target := strings.concatenate({dir, "/out.jsonl"})
	defer delete(target)

	first := "a first, longer snapshot\n"
	second := "a second\n"
	testing.expect_value(t, write_file(target, transmute([]byte)first), nil)
	testing.expect_value(t, write_file(target, transmute([]byte)second), nil)
	back, read_err := os.read_entire_file(target, context.allocator)
	defer delete(back)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, string(back), second)
	expect_directory_is(t, dir, {"out.jsonl"})
}

@(test)
test_write_file_into_a_missing_directory_fails_cleanly :: proc(t: ^testing.T) {
	dir, ok := make_test_dir(t)
	if !ok {
		return
	}
	defer remove_test_dir(dir)
	target := strings.concatenate({dir, "/missing/out.jsonl"})
	defer delete(target)

	data := "x\n"
	err := write_file(target, transmute([]byte)data)
	testing.expect(t, err != nil, "writing into a missing directory succeeded")
	// Neither the target, nor its directory, nor a temporary file was made.
	expect_directory_is(t, dir, {})
}

@(test)
test_write_file_leaves_nothing_behind_when_the_rename_fails :: proc(t: ^testing.T) {
	dir, ok := make_test_dir(t)
	if !ok {
		return
	}
	defer remove_test_dir(dir)
	// The target is a directory that holds a file: a file cannot replace it.
	target := strings.concatenate({dir, "/out.jsonl"})
	defer delete(target)
	inner := strings.concatenate({target, "/keep"})
	defer delete(inner)
	testing.expect_value(t, os.make_directory(target), nil)
	keep := "kept\n"
	testing.expect_value(t, os.write_entire_file(inner, keep), nil)

	data := "x\n"
	err := write_file(target, transmute([]byte)data)
	testing.expect(t, err != nil, "a file replaced a directory")
	// The directory is as it was, and no temporary file is left next to it.
	expect_directory_is(t, dir, {"out.jsonl"})
	expect_directory_is(t, target, {"keep"})
}

// The temporary file goes into the target's directory, and a path with no
// directory part is in the working directory. The working directory is not
// changed here (docs/core.md#packages; tools/corecheck checks it).
@(test)
test_temporary_files_go_next_to_the_target :: proc(t: ^testing.T) {
	testing.expect_value(t, temp_dir("out.jsonl"), ".")
	testing.expect_value(t, temp_dir("a/out.jsonl"), "a")
	testing.expect_value(t, temp_dir("a/b/out.jsonl"), "a/b")
	testing.expect_value(t, temp_dir("/out.jsonl"), "/")
}
