// Command smoke greets once and fails when the greeting is empty.
package main

import (
	"fmt"
	"os"

	"example.com/greet"
)

func main() {
	g := greet.Greet("smoke")
	if g == "" {
		os.Exit(1)
	}
	fmt.Println(g)
}
