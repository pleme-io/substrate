package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNarHashMatchesNixHashPath(t *testing.T) {
	got, err := NarHashSRI("testdata/tree")
	if err != nil {
		t.Fatal(err)
	}
	if want := "sha256-GqYqmRq6UxJ15OpbGflghDMKxUXGtiRZUqgTeAvJQx4="; got != want {
		t.Fatalf("NarHashSRI = %s, want %s (nix hash path --type sha256 --sri testdata/tree)", got, want)
	}
}

func TestSetVendorHashReplacesTheOneLine(t *testing.T) {
	spec := []byte("name: x\nvendor_hash: sha256-old=\nneeds: []\n")
	out, changed, err := SetVendorHash(spec, "sha256-new=")
	if err != nil || !changed {
		t.Fatalf("changed=%v err=%v", changed, err)
	}
	if string(out) != "name: x\nvendor_hash: sha256-new=\nneeds: []\n" {
		t.Fatalf("got %q", out)
	}
	same, changed, err := SetVendorHash(out, "sha256-new=")
	if err != nil || changed || string(same) != string(out) {
		t.Fatalf("a current hash rewrote the spec: changed=%v err=%v", changed, err)
	}
}

func TestSetVendorHashRefusesZeroOrManyLines(t *testing.T) {
	for _, spec := range []string{"name: x\n", "vendor_hash: a\nvendor_hash: b\n", "nested:\n  vendor_hash: a\n"} {
		if _, _, err := SetVendorHash([]byte(spec), "null"); err == nil {
			t.Fatalf("accepted %q", spec)
		}
	}
}

func TestRunCheckReportsAStaleSpecAndWritesNothing(t *testing.T) {
	dir := t.TempDir()
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.WriteFile(filepath.Join(dir, "go.mod"), []byte("module example.com/m\n\ngo 1.24\n"), 0o644))
	must(os.WriteFile(filepath.Join(dir, "main.go"), []byte("package main\n\nfunc main() {}\n"), 0o644))
	spec := filepath.Join(dir, "module.yaml")
	must(os.WriteFile(spec, []byte("name: m\nvendor_hash: sha256-stale=\n"), 0o644))
	var out strings.Builder
	if code := run([]string{"-dir", dir, "-check"}, &out); code != exitStale {
		t.Fatalf("exit %d, want %d: %s", code, exitStale, out.String())
	}
	if b, _ := os.ReadFile(spec); !strings.Contains(string(b), "sha256-stale=") {
		t.Fatalf("-check wrote the spec: %s", b)
	}
	if code := run([]string{"-dir", dir}, &out); code != exitOK {
		t.Fatalf("exit %d: %s", code, out.String())
	}
	if b, _ := os.ReadFile(spec); !strings.Contains(string(b), "vendor_hash: null\n") {
		t.Fatalf("a module with no requirements did not get null: %s", b)
	}
}
