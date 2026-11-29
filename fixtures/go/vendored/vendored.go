// Package vendored uses a dependency that its vendor directory provides.
package vendored

import "example.com/dep"

// Greet calls the dependency.
func Greet() string { return dep.Hello() }
