package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
)

type osExecutor struct{}

func (osExecutor) Exec(argv []string, out io.Writer) int {
	fmt.Fprintf(out, "kind-run: %q\n", argv)
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Stdout = out
	cmd.Stderr = out
	if err := cmd.Run(); err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			return ee.ExitCode()
		}
		fmt.Fprintf(out, "kind-run: %s: %v\n", argv[0], err)
		return 127
	}
	return 0
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("kind-run", flag.ContinueOnError)
	fs.SetOutput(stderr)
	configPath := fs.String("config", "", "the kind-run config (JSON)")
	planOnly := fs.Bool("plan", false, "print the plan and run nothing")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if *configPath == "" {
		fmt.Fprintln(stderr, "kind-run: --config is required")
		return 2
	}
	c, err := LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(stderr, "kind-run: %v\n", err)
		return 2
	}
	work := c.Artifacts
	if work == "" {
		work, err = os.MkdirTemp("", "kind-run-"+c.Cluster+"-")
		if err != nil {
			fmt.Fprintf(stderr, "kind-run: %v\n", err)
			return 2
		}
	}
	if work, err = filepath.Abs(work); err != nil || os.MkdirAll(work, 0o755) != nil {
		fmt.Fprintf(stderr, "kind-run: artifacts directory %q is not usable\n", c.Artifacts)
		return 2
	}
	enc := json.NewEncoder(stdout)
	enc.SetIndent("", "  ")
	if *planOnly {
		_ = enc.Encode(c.Plan(work, func(p string) string { return p }))
		return 0
	}
	r := Execute(c, c.Plan(work, Loadable(work)), osExecutor{}, work, stderr)
	_ = enc.Encode(r)
	receipt, _ := json.MarshalIndent(r, "", "  ")
	_ = os.WriteFile(filepath.Join(work, "receipt.json"), receipt, 0o644)
	fmt.Fprintln(stderr, "kind-run: "+r.Outcome+", artifacts in "+work+", exit "+strconv.Itoa(ExitCode(r.Outcome)))
	return ExitCode(r.Outcome)
}
