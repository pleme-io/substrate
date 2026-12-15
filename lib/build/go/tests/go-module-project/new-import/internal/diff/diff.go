// Package diff compares greetings.
package diff

import "github.com/google/go-cmp/cmp"

// Greetings returns the difference between two greetings, empty when equal.
func Greetings(a, b string) string {
	return cmp.Diff(a, b)
}
