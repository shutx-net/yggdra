// Package other is called from package calls, so that calls cross packages in
// each class: to a function, to a method of an interface, and through a
// function value.
package other

// Helper calls another function of its own package.
func Helper() { helped() }

func helped() {}

// Service is an interface with a method.
type Service interface{ Serve() }

// Impl implements Service.
type Impl struct{}

// Serve is the method of Impl.
func (Impl) Serve() {}

// Callback is a function value.
var Callback func()
