package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"flag"
	"fmt"
	"hash"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
)

const (
	exitOK      = 0
	exitStale   = 1
	exitRefused = 2
)

var vendorHashLine = regexp.MustCompile(`(?m)^vendor_hash:[^\n]*$`)

// SetVendorHash replaces the one top-level `vendor_hash:` line of a module spec.
func SetVendorHash(spec []byte, value string) ([]byte, bool, error) {
	found := vendorHashLine.FindAllIndex(spec, -1)
	if len(found) != 1 {
		return nil, false, fmt.Errorf("the spec has %d top-level vendor_hash lines; exactly one is required", len(found))
	}
	line := []byte("vendor_hash: " + value)
	start, end := found[0][0], found[0][1]
	if bytes.Equal(spec[start:end], line) {
		return spec, false, nil
	}
	out := make([]byte, 0, len(spec)+len(line))
	out = append(out, spec[:start]...)
	out = append(out, line...)
	out = append(out, spec[end:]...)
	return out, true, nil
}

// NarHashSRI is the SRI sha256 of a path's NAR serialization, as `nix hash path` prints it.
func NarHashSRI(path string) (string, error) {
	h := sha256.New()
	writeStr(h, "nix-archive-1")
	if err := narEntry(h, path); err != nil {
		return "", err
	}
	return "sha256-" + base64.StdEncoding.EncodeToString(h.Sum(nil)), nil
}

func writeStr(h hash.Hash, s string) {
	var n [8]byte
	binary.LittleEndian.PutUint64(n[:], uint64(len(s)))
	h.Write(n[:])
	h.Write([]byte(s))
	if pad := (8 - len(s)%8) % 8; pad > 0 {
		h.Write(make([]byte, pad))
	}
}

func narEntry(h hash.Hash, path string) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	writeStr(h, "(")
	switch mode := info.Mode(); {
	case mode&fs.ModeSymlink != 0:
		target, err := os.Readlink(path)
		if err != nil {
			return err
		}
		writeStr(h, "type")
		writeStr(h, "symlink")
		writeStr(h, "target")
		writeStr(h, target)
	case mode.IsDir():
		writeStr(h, "type")
		writeStr(h, "directory")
		entries, err := os.ReadDir(path)
		if err != nil {
			return err
		}
		names := make([]string, 0, len(entries))
		for _, e := range entries {
			names = append(names, e.Name())
		}
		sort.Strings(names)
		for _, name := range names {
			writeStr(h, "entry")
			writeStr(h, "(")
			writeStr(h, "name")
			writeStr(h, name)
			writeStr(h, "node")
			if err := narEntry(h, filepath.Join(path, name)); err != nil {
				return err
			}
			writeStr(h, ")")
		}
	case mode.IsRegular():
		writeStr(h, "type")
		writeStr(h, "regular")
		if mode&0o111 != 0 {
			writeStr(h, "executable")
			writeStr(h, "")
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		writeStr(h, "contents")
		writeStr(h, string(data))
	default:
		return fmt.Errorf("%s: a NAR holds no %s", path, mode.Type())
	}
	writeStr(h, ")")
	return nil
}

func copyModule(src, dst string) error {
	return filepath.WalkDir(src, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, p)
		if err != nil {
			return err
		}
		if d.IsDir() && (rel == "vendor" || rel == ".git") {
			return filepath.SkipDir
		}
		target := filepath.Join(dst, rel)
		info, err := d.Info()
		if err != nil {
			return err
		}
		switch {
		case d.IsDir():
			return os.MkdirAll(target, 0o755)
		case info.Mode()&fs.ModeSymlink != 0:
			link, err := os.Readlink(p)
			if err != nil {
				return err
			}
			return os.Symlink(link, target)
		case info.Mode().IsRegular():
			in, err := os.Open(p)
			if err != nil {
				return err
			}
			defer in.Close()
			out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, info.Mode().Perm())
			if err != nil {
				return err
			}
			if _, err := io.Copy(out, in); err != nil {
				out.Close()
				return err
			}
			return out.Close()
		}
		return nil
	})
}

// VendorHash vendors a copy of the module and returns its vendor hash, or "null" when it has no requirements.
func VendorHash(dir string) (string, error) {
	tmp, err := os.MkdirTemp("", "go-vendor-hash-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(tmp)
	work := filepath.Join(tmp, "module")
	if err := copyModule(dir, work); err != nil {
		return "", fmt.Errorf("copy %s: %w", dir, err)
	}
	cmd := exec.Command("go", "mod", "vendor")
	cmd.Dir = work
	cmd.Env = append(os.Environ(), "GOFLAGS=-mod=mod", "GOTOOLCHAIN=local", "GOWORK=off")
	cmd.Stdout = os.Stderr
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("go mod vendor: %w", err)
	}
	vendor := filepath.Join(work, "vendor")
	if _, err := os.Stat(vendor); errors.Is(err, fs.ErrNotExist) {
		return "null", nil
	}
	return NarHashSRI(vendor)
}

func run(args []string, stdout io.Writer) int {
	fl := flag.NewFlagSet("go-vendor-hash", flag.ContinueOnError)
	dir := fl.String("dir", ".", "module root (holds go.mod and the spec)")
	spec := fl.String("spec", "module.yaml", "spec file, relative to -dir")
	check := fl.Bool("check", false, "exit 1 when the spec's vendor_hash is stale; write nothing")
	if err := fl.Parse(args); err != nil {
		return exitRefused
	}
	value, err := VendorHash(*dir)
	if err != nil {
		fmt.Fprintln(os.Stderr, "go-vendor-hash:", err)
		return exitRefused
	}
	path := filepath.Join(*dir, *spec)
	current, err := os.ReadFile(path)
	if err != nil {
		fmt.Fprintln(os.Stderr, "go-vendor-hash:", err)
		return exitRefused
	}
	next, changed, err := SetVendorHash(current, value)
	if err != nil {
		fmt.Fprintf(os.Stderr, "go-vendor-hash: %s: %v\n", path, err)
		return exitRefused
	}
	switch {
	case !changed:
		fmt.Fprintf(stdout, "%s: vendor_hash %s (current)\n", path, value)
	case *check:
		fmt.Fprintf(stdout, "%s: vendor_hash is stale; it should be %s\n", path, value)
		return exitStale
	default:
		if err := os.WriteFile(path, next, 0o644); err != nil {
			fmt.Fprintln(os.Stderr, "go-vendor-hash:", err)
			return exitRefused
		}
		fmt.Fprintf(stdout, "%s: vendor_hash %s (written; re-run the lock evaluator)\n", path, value)
	}
	return exitOK
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout))
}
