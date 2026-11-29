// Package basic exercises every declaration the Go analyzer records.
package basic

import (
	"fmt"
	f "fmt"

	"example.com/basic/internal/util"
	"example.com/basic/shapes"
	"example.com/dep"
)

// Celsius is a defined type.
type Celsius float64

// Temp is an alias, so it is no node, and its method belongs to Celsius.
type Temp = Celsius

// Kelvin is declared through the alias Temp.
func (t Temp) Kelvin() float64 { return float64(t) + 273.15 }

// Shape is an interface with two methods.
type Shape interface {
	Area() float64
	Perimeter() float64
}

// Named embeds Shape. Only the method written here is a method node.
type Named interface {
	Shape
	Name() string
}

// Solid is declared from an interface, so it is an interface without methods
// of its own.
type Solid Shape

// Number is a constraint with a type union and no methods.
type Number interface{ ~int | ~float64 }

// Getter is a generic interface.
type Getter[T any] interface{ Get() T }

// Pair is a generic type with methods on its instantiated receiver forms.
type Pair[K comparable, V any] struct {
	Key K
	Val V
}

// String has a value receiver.
func (p Pair[K, V]) String() string { return fmt.Sprint(p.Key, p.Val) }

// Swap has a pointer receiver.
func (p *Pair[K, V]) Swap() {}

// Map is a generic function.
func Map[T, U any](xs []T, fn func(T) U) []U {
	out := make([]U, 0, len(xs))
	for _, x := range xs {
		out = append(out, fn(x))
	}
	return out
}

// Describe uses every import of this file.
func Describe(s shapes.Square) string {
	return f.Sprint(util.Upper("square"), dep.Hello(), s.Side)
}

// Local declares a type inside a function, which is no node.
func Local() int {
	type hidden int
	return int(hidden(1))
}

type _ struct{}

func _() {}

var _ = Local

func init() {}

func init() {}
