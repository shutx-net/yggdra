package broken

func Dup() {}

type Dup struct{}

func (Dup) M() {}

type T struct{}

func (T) M() {}

func (T) M() {}

type I interface{ A() }

type I interface{ B() }
