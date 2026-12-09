// Package greet builds greetings from the generated word list.
package greet

import "strings"

// Greet returns a greeting for name in the first known word.
func Greet(name string) string {
	return Words[0] + ", " + strings.TrimSpace(name)
}

// Known reports whether word is in the generated word list.
func Known(word string) bool {
	for _, w := range Words {
		if w == word {
			return true
		}
	}
	return false
}
