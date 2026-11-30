package main

// The rlgl procedures the spike needs, declared here instead of imported.
//
// nixpkgs' Odin deletes the bundled raylib libraries and patches vendor:raylib/raylib.odin
// and raygui.odin to link the system library. vendor:raylib/rlgl/rlgl.odin is not patched:
// it still names ../linux/libraylib.a, so a program that imports it fails to link.
// libraylib.so exports the rl* functions, so each one that is used is declared against it.

foreign import raylib_system "system:raylib"

@(default_calling_convention = "c", link_prefix = "rl")
foreign raylib_system {
	// Draw everything that is still queued in the active render batch.
	DrawRenderBatchActive :: proc() ---
}
