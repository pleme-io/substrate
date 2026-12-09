package greet

import "testing"

func TestGreet(t *testing.T) {
	if got := Greet(" ada "); got != "hello, ada" {
		t.Fatalf("Greet = %q", got)
	}
}

func TestKnown(t *testing.T) {
	if !Known("hi") || Known("bye") {
		t.Fatal("Known disagrees with words.txt")
	}
}
