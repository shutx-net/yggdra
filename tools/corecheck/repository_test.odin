package corecheck

import "core:slice"
import "core:testing"

// The repository's root. #directory is the absolute directory of this file, so the test finds
// the repository from any working directory.
REPOSITORY :: #directory + "../.."

// The rules of docs/core.md#packages, checked on the repository's own core/. A failure lists one
// line per finding in the log.
@(test)
test_the_repository_follows_the_rules :: proc(t: ^testing.T) {
	tree, err := load(REPOSITORY, context.temp_allocator)
	if !testing.expectf(t, err == "", "cannot load the repository: %s", err) {
		return
	}
	found_main := false
	for source in tree.sources {
		if source.path == "core/yggdra/main.odin" {
			found_main = true
		}
	}
	if !testing.expect(t, found_main, "the sources lack core/yggdra/main.odin") {
		return
	}
	for f in check(tree, context.temp_allocator) {
		testing.expectf(t, false, "%s", finding_text(f, context.temp_allocator))
	}
}

// The procedures that take a format string are read from the vendored bindings. The count is not
// pinned, because it changes with the bindings.
@(test)
test_the_format_procedures_come_from_the_bindings :: proc(t: ^testing.T) {
	tree, err := load(REPOSITORY, context.temp_allocator)
	if !testing.expectf(t, err == "", "cannot load the repository: %s", err) {
		return
	}
	names := format_procedures(tree, context.temp_allocator)
	for want in ([]string{"Text", "TextWrapped", "SetTooltip", "SetItemTooltip", "TreeNodeExStr"}) {
		testing.expectf(t, slice.contains(names, want), "the format procedures lack %s", want)
	}
	testing.expect(
		t,
		!slice.contains(names, "TextUnformatted"),
		"TextUnformatted takes no format string",
	)
}
