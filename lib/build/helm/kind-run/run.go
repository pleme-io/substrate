package main

import (
	"compress/gzip"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type Result struct {
	Step
	Exit       int    `json:"exit"`
	Millis     int64  `json:"ms"`
	OutputFile string `json:"output,omitempty"`
}

type Receipt struct {
	Cluster string   `json:"cluster"`
	Outcome string   `json:"outcome"`
	Failed  string   `json:"failed,omitempty"`
	Steps   []Result `json:"steps"`
}

type Executor interface {
	Exec(argv []string, out io.Writer) int
}

const (
	OutcomePass  = "pass"
	OutcomeFail  = "fail"
	OutcomeError = "error"
)

func ExitCode(outcome string) int {
	switch outcome {
	case OutcomePass:
		return 0
	case OutcomeFail:
		return 1
	default:
		return 2
	}
}

func Execute(c Config, p Plan, ex Executor, work string, log io.Writer) Receipt {
	r := Receipt{Cluster: c.Cluster, Outcome: OutcomePass}
	n := 0
	run := func(s Step, keepOutput bool) bool {
		n++
		var sink io.Writer = log
		var file string
		if keepOutput {
			file = filepath.Join(work, "diagnose", strings.Join([]string{pad(n), s.Argv[0], s.Argv[len(s.Argv)-1]}, "-")+".txt")
			if err := os.MkdirAll(filepath.Dir(file), 0o755); err == nil {
				if f, err := os.Create(file); err == nil {
					defer func() { _ = f.Close() }()
					sink = io.MultiWriter(log, f)
				}
			}
		}
		start := time.Now()
		code := ex.Exec(s.Argv, sink)
		r.Steps = append(r.Steps, Result{Step: s, Exit: code, Millis: time.Since(start).Milliseconds(), OutputFile: file})
		return code == 0
	}
	created := false
	for i, s := range p.Create {
		if !run(s, false) {
			r.Outcome, r.Failed = OutcomeError, strings.Join(s.Argv, " ")
			created = i > 0
			break
		}
		created = true
	}
	if r.Outcome == OutcomePass {
		for _, s := range p.Install {
			if !run(s, false) {
				r.Outcome, r.Failed = OutcomeFail, strings.Join(s.Argv, " ")
				break
			}
		}
	}
	if r.Outcome != OutcomePass && created {
		for _, s := range p.Diagnose {
			run(s, true)
		}
	}
	if created || r.Outcome == OutcomeError {
		for _, s := range p.Delete {
			if !run(s, false) && r.Outcome == OutcomePass {
				r.Outcome, r.Failed = OutcomeError, strings.Join(s.Argv, " ")
			}
		}
	}
	return r
}

func pad(n int) string {
	s := "000" + itoa(n)
	return s[len(s)-3:]
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	return string(b)
}

func Loadable(work string) func(string) string {
	return func(path string) string {
		if !strings.HasSuffix(path, ".gz") {
			return path
		}
		out := filepath.Join(work, "images", strings.TrimSuffix(filepath.Base(path), ".gz"))
		if err := gunzip(path, out); err != nil {
			return path
		}
		return out
	}
}

func gunzip(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer func() { _ = in.Close() }()
	zr, err := gzip.NewReader(in)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, zr); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}
