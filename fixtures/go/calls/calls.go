// Package calls has a case for each row of the table "How Go Constructs Are
// Recorded" in docs/go-analyzer.md that concerns calls, and for each reading
// that the text below the table adds. The comment of a case says what the
// analyzer records for the call that follows it: "established to #X" is a
// calls edge to the node go:example.com/calls#X, "unresolved" is a calls edge
// without a target, and "no edge" is no record. The call is the one that the
// comment precedes. The calls inside the declarations that serve as targets
// are not cases.
package calls

import (
	"errors"
	"fmt"
	"io"
	"strings"
	"unsafe"

	"example.com/calls/other"
	"example.com/dep"
)

// Target is called by many cases.
func Target() {}

func compute() int { return 0 }

func returned() func() { return nil }

// T has a method of each receiver form.
type T struct{}

// Value has a value receiver.
func (T) Value() {}

// Pointer has a pointer receiver.
func (*T) Pointer() {}

// Alias is an alias, so it is no node, and its method belongs to T.
type Alias = T

// ThroughAlias is declared through the alias.
func (Alias) ThroughAlias() {}

// Outer embeds T, so it has the methods of T and declares none.
type Outer struct{ T }

// Shape is an interface that is a node.
type Shape interface{ Area() float64 }

// Named embeds Shape and declares one method of its own.
type Named interface {
	Shape
	Name() string
}

// Solid is declared from an interface, so it has the methods of Shape.
type Solid Shape

// Holder embeds an interface in a struct.
type Holder struct{ Shape }

// Getter is a generic interface.
type Getter[V any] interface{ Get() V }

// Stack is a generic type.
type Stack[E any] struct{}

// Push is a method of a generic type.
func (Stack[E]) Push(E) {}

// Generic is a generic function.
func Generic[E any](E) {}

// Handler has a field that holds a function.
type Handler struct{ Fn func() }

// Hook is a function value.
var Hook func()

// ConcreteCalls covers the row "Call to a declared function or a concrete
// method", and the readings that give the same record: a method that a type
// has through an alias or through embedding, and a method expression.
func ConcreteCalls(t T, a Alias, o Outer) {
	// Established to #Target.
	Target()
	// Established to #T.Value.
	t.Value()
	// Established to #T.Pointer.
	t.Pointer()
	// Established to #T.ThroughAlias.
	a.ThroughAlias()
	// A promoted method: established to #T.Value, the method that T declares.
	o.Value()
	// A called method expression is a call of the method: established to
	// #T.Value, and then #T.Pointer.
	T.Value(t)
	(*T).Pointer(&t)
}

// InterfaceCalls covers the row "Call to a method of an interface that is a
// node". The target is the method of the interface that declares it, and the
// implementation that runs is not identified.
func InterfaceCalls(s Shape, n Named, so Solid, h Holder) {
	// Established to #Shape.Area.
	s.Area()
	// An interface embedded in an interface: established to #Shape.Area.
	n.Area()
	// Established to #Named.Name.
	n.Name()
	// A type declared from an interface: established to #Shape.Area.
	so.Area()
	// An interface embedded in a struct: established to #Shape.Area.
	h.Area()
	// A method expression of an interface: established to #Shape.Area.
	Shape.Area(s)
}

// ExternalCalls covers calls to the declarations of other modules and of the
// standard library. A call is an edge to an external node, which is made for
// the call: the function or method, the type or interface that declares the
// method, and the package.
func ExternalCalls(r io.Reader, rc io.ReadCloser, sb *strings.Builder) {
	// Established to go:fmt#Sprint.
	fmt.Sprint(1)
	// Established to go:example.com/dep#Hello.
	dep.Hello()
	// A method of an external interface: established to go:io#Reader.Read.
	r.Read(nil)
	// The method of the interface that declares it: established to
	// go:io#Closer.Close.
	rc.Close()
	// Established to go:strings#Builder.WriteString.
	sb.WriteString("x")
}

// GenericCalls covers generic declarations. A call of an instantiation targets
// the generic declaration.
func GenericCalls(s Stack[int], g Getter[int]) {
	// Implicit instantiation: established to #Generic.
	Generic(1)
	// Explicit instantiation: established to #Generic.
	Generic[int](1)
	// Established to #Stack.Push.
	s.Push(1)
	// Established to #Getter.Get.
	g.Get()
}

// Constrained calls a method of a named constraint, which is an interface that
// is a node: established to #Shape.Area.
func Constrained[V Shape](v V) {
	v.Area()
}

// InPlaceConstraint calls a method of a constraint that is written in place.
// The interface is no node, so the call is unresolved.
func InPlaceConstraint[V interface{ Area() float64 }](v V) {
	v.Area()
}

// Unresolved covers the rows with a call whose target cannot be named. All
// unresolved calls of one declaration are one edge with a site for each.
func Unresolved(p interface{ Close() error }, h Handler, f func(), fs []func()) {
	// A method of an interface that is written in place: unresolved.
	p.Close()
	// A field: unresolved.
	h.Fn()
	// A parameter: unresolved.
	f()
	// A variable: unresolved.
	Hook()
	// An element of a slice: unresolved.
	fs[0]()
	// The outer call calls the result of returned(), so it is unresolved. The
	// inner call is established to #returned.
	returned()()
}

// LocalInterface calls a method of an interface that is declared inside a
// function, so it is no node: unresolved.
func LocalInterface() {
	type Local interface{ Close() }
	var l Local
	l.Close()
}

// MethodValue calls a method value. The reference to the method is no call
// and gives no edge, and the call of the value is unresolved.
func MethodValue(t T) {
	f := t.Value
	f()
}

// A package-level initializer is the source of its calls, and so is a function
// literal inside it: established to #compute, twice, and unresolved once for
// the call of the function value Hook.
var (
	fromCall    = compute()
	fromLiteral = func() int { return compute() }
	viaHook     = func() { Hook() }
)

// A call in an init function has the init function as its source: established
// to #Target, from #init@calls.go.
func init() { Target() }

// DeferAndGo covers the statements that start a call. Each is a call:
// established to #Target.
func DeferAndGo() {
	defer Target()
	go Target()
}

// Literals covers function literals. The body of a literal belongs to the
// declaration around it, so both calls of Target are established to #Target,
// with Literals as the source. Calling the literal directly is no edge.
func Literals() {
	func() { Target() }()
	g := func() { Target() }
	_ = g
}

// MyInt is converted below.
type MyInt int

// NoEdges covers what is not a call.
func NoEdges(err error, s []int, x int) {
	// A conversion: no edge.
	_ = MyInt(x)
	_ = []byte("x")
	// A built-in: no edge.
	_ = len(s)
	_ = unsafe.Sizeof(x)
	// The Error method of the predeclared type error belongs to no package:
	// no edge.
	_ = err.Error()
	// A reference to a function is no call, and external declarations that
	// nothing calls are no nodes: no edge, and no node for errors.New.
	_ = errors.New
	f := Target
	_ = f
	// A method expression that is not called: no edge.
	m := T.Value
	_ = m
}

// A call in a declaration that is no node is not recorded, because it has no
// source. Neither of these declarations is a node.
func _() { Target() }

func (T) _() { Target() }

// Mixed makes one call of each class to targets in the package other: to a
// function, to a method of an interface, and through a function value.
func Mixed(s other.Service) {
	// Established to other#Helper.
	other.Helper()
	// Established to other#Service.Serve.
	s.Serve()
	// Unresolved.
	other.Callback()
}
