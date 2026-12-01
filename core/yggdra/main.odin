// The yggdra program: it reads a snapshot and shows its package import graph (the `view` command).
// See docs/development.md for the commands and docs/initial-plan.md for the design.
package main

import "../graph"
import "../layout"
import "../snapshot"
import "../view"
import "core:fmt"
import "core:os"

main :: proc() {
	os.exit(run())
}

// Reads the command line and runs the command. Returns the exit status.
run :: proc() -> int {
	working_directory, directory_error := os.get_working_directory(context.allocator)
	if directory_error != nil {
		fmt.eprintln("yggdra: the working directory cannot be read")
		return EXIT_FAILURE
	}
	command, options, usage_error := parse_args(os.args[1:], working_directory)
	if problem, has_problem := usage_error.?; has_problem {
		return usage_failure(problem.message)
	}
	switch command {
	case .Help:
		fmt.print(usage_text())
		return EXIT_OK
	case .View:
		return run_view(options)
	case .None:
		return usage_failure("no command given")
	}
	return EXIT_USAGE
}

// Prints a message and the usage on stderr, and returns the status for a bad command line.
usage_failure :: proc(message: string) -> int {
	if message != "" {
		fmt.eprintfln("yggdra: %s", message)
	}
	fmt.eprint(usage_text())
	return EXIT_USAGE
}

// The `view` command: reads the snapshot, builds the graph, both layouts, and the view state
// before any window opens, so that every failure that does not need the window ends the run
// first, and then shows it.
run_view :: proc(options: Options) -> int {
	loaded, read_error, file_error, ok := snapshot.load_file(options.file)
	if file_error != nil {
		fmt.eprintln(format_file_error(options.file, file_error))
		return EXIT_FAILURE
	}
	if !ok {
		fmt.eprintln(format_snapshot_error(options.file, read_error))
		return EXIT_FAILURE
	}
	g := graph.build(loaded)
	defer graph.destroy(&g)

	app := App {
		options = options,
		g       = &g,
	}
	app.layouts[.Flat] = layout.compute(&g, .Flat)
	defer layout.destroy(&app.layouts[.Flat])
	app.layouts[.Import_Layer] = layout.compute(&g, .Import_Layer)
	defer layout.destroy(&app.layouts[.Import_Layer])
	app.state = view.make_state(&g)
	defer view.destroy_state(&app.state)

	if options.select != "" {
		node, found := graph.find_node(&g, options.select)
		if !found {
			return usage_failure(fmt.tprintf("--select: no node has the ID %q", options.select))
		}
		view.select_node(&app.state, node)
	}

	script: Script
	has_script := options.script != ""
	if has_script {
		script_error: string
		script, script_error = script_make(options.script, &app)
		if script_error != "" {
			return usage_failure(script_error)
		}
		if !make_output_directory(options.out_dir) {
			return EXIT_FAILURE
		}
	}
	return app_run(&app, script, has_script)
}
