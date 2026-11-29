// Package shapes implements the interfaces of basic.
package shapes

import "example.com/dep/sub"

// Square has methods with both receiver forms.
type Square struct {
	Side float64
	V    sub.Value
}

// Area has a value receiver.
func (s Square) Area() float64 { return s.Side * s.Side }

// Perimeter has a pointer receiver.
func (s *Square) Perimeter() float64 { return 4 * s.Side }

// Base has a method that types embedding it get.
type Base struct{}

// Describe is declared by Base only.
func (Base) Describe() string { return "base" }

// Fancy embeds types, so it has methods but declares none.
type Fancy struct {
	Base
	*Square
}
