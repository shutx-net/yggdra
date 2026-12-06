package main

import "core:fmt"
import "core:strings"

// The text of the file VERSION at the repository root, read when the program is compiled. That file
// is the one place where the release's number is written by hand (docs/development.md, Version).
@(private = "file")
VERSION_FILE :: #load("../../VERSION", string)

// The release's number, such as `0.1.0`, without the line feed of the file.
version :: proc() -> string {
	return strings.trim_right_space(VERSION_FILE)
}

// The output of `yggdra version`: the program's name, the number, and a line feed. The caller frees
// it.
version_line :: proc(allocator := context.allocator) -> string {
	return fmt.aprintf("yggdra %s\n", version(), allocator = allocator)
}
