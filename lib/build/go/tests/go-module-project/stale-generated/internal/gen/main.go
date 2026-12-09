// Command gen writes the current version line to $GEN_OUT.
package main

import "os"

func main() {
	if err := os.WriteFile(os.Getenv("GEN_OUT"), []byte("version 2\n"), 0o644); err != nil {
		os.Exit(1)
	}
}
