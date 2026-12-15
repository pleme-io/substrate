package diff

import "testing"

func TestGreetingsEqual(t *testing.T) {
	if d := Greetings("hi", "hi"); d != "" {
		t.Fatalf("equal greetings differ: %s", d)
	}
}

func TestGreetingsDiffer(t *testing.T) {
	if Greetings("hello", "hi") == "" {
		t.Fatal("different greetings compare equal")
	}
}
