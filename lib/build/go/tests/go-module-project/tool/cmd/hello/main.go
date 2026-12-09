// Command hello prints the difference between two greetings.
package main

import (
	"fmt"

	"example.com/hello/internal/diff"
)

func main() {
	fmt.Println(diff.Greetings("hello", "hi"))
}
