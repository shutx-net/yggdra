package snapshot

import "core:os"
import "core:strings"

// Writes `data` to `path`, which a reader never sees half written: the bytes go
// to a temporary file in the same directory, and a rename puts it in place of
// `path`, replacing a file that is there. The bytes are written as they are; a
// snapshot is saved only after read has validated it, and it is never
// re-encoded. On failure the error is returned, and neither `path` nor a
// temporary file is left changed or behind.
write_file :: proc(path: string, data: []byte) -> os.Error {
	file, create_err := os.create_temp_file(temp_dir(path), ".yggdra-*.tmp")
	if create_err != nil {
		return create_err
	}
	temp_path := strings.clone(os.name(file))
	defer delete(temp_path)

	rest := data
	for len(rest) > 0 {
		n, write_err := os.write(file, rest)
		if write_err != nil {
			os.close(file)
			os.remove(temp_path)
			return write_err
		}
		rest = rest[n:]
	}
	if close_err := os.close(file); close_err != nil {
		os.remove(temp_path)
		return close_err
	}
	if rename_err := os.rename(temp_path, path); rename_err != nil {
		os.remove(temp_path)
		return rename_err
	}
	return nil
}

// The directory that receives the temporary file of `path`: the directory of
// `path` itself, because a rename does not cross file systems. A bare file name
// is in the working directory.
@(private)
temp_dir :: proc(path: string) -> string {
	dir, _ := os.split_path(path)
	return dir if dir != "" else "."
}
