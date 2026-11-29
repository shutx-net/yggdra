package basic

import "testing"

func TestCelsius(t *testing.T) {
	if Celsius(0).Kelvin() != 273.15 {
		t.Fatal("wrong")
	}
}
