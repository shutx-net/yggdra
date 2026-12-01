package broken

import (
	"example.com/broken/allexcluded"
	"example.com/broken/missing"
	"example.com/brokendep"
)

var _ = allexcluded.X

var _ = missing.Y

var _ = brokendep.Z

func Undefined() int { return notDeclared }

func Twice() {}

func Twice() { Undefined() }

func (r Unknown) Method() {}

func CallsUndefined() { undefinedFunc() }
