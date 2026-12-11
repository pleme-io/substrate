package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/mod/modfile"
	"golang.org/x/mod/module"
	"golang.org/x/mod/sumdb/dirhash"
	modzip "golang.org/x/mod/zip"
)

type mismatch struct {
	what, want, got string
}

func (m mismatch) Error() string {
	return fmt.Sprintf("checksum mismatch for %s\n\tgo.sum:          %s\n\tfetched source:  %s", m.what, m.want, m.got)
}

type diskFile struct {
	name, path string
}

func (f diskFile) Path() string                 { return f.name }
func (f diskFile) Lstat() (os.FileInfo, error)  { return os.Lstat(f.path) }
func (f diskFile) Open() (io.ReadCloser, error) { return os.Open(f.path) }

type dataFile struct {
	name string
	data []byte
}

func (f dataFile) Path() string                 { return f.name }
func (f dataFile) Lstat() (os.FileInfo, error)  { return dataInfo(f), nil }
func (f dataFile) Open() (io.ReadCloser, error) { return io.NopCloser(bytes.NewReader(f.data)), nil }

type dataInfo dataFile

func (i dataInfo) Name() string       { return filepath.Base(i.name) }
func (i dataInfo) Size() int64        { return int64(len(i.data)) }
func (i dataInfo) Mode() fs.FileMode  { return 0o644 }
func (i dataInfo) ModTime() time.Time { return time.Time{} }
func (i dataInfo) IsDir() bool        { return false }
func (i dataInfo) Sys() any           { return nil }

type request struct {
	out, root, dir string
	mod            module.Version
	unix           int64
	zipH1, modH1   string
}

func main() {
	var r request
	flag.StringVar(&r.out, "out", "", "proxy directory to write into")
	flag.StringVar(&r.root, "root", "", "repository tree at the pinned revision")
	flag.StringVar(&r.dir, "dir", "", "module directory inside the repository tree")
	flag.StringVar(&r.mod.Path, "module", "", "module path")
	flag.StringVar(&r.mod.Version, "version", "", "module version")
	flag.Int64Var(&r.unix, "time", 0, "commit time, unix seconds")
	flag.StringVar(&r.zipH1, "zip-h1", "", "go.sum h1 of the module zip")
	flag.StringVar(&r.modH1, "mod-h1", "", "go.sum h1 of the module go.mod")
	flag.Parse()
	if err := run(r); err != nil {
		fmt.Fprintf(os.Stderr, "substrate go-private-modules: %s@%s: %v\n", r.mod.Path, r.mod.Version, err)
		os.Exit(1)
	}
}

func run(r request) error {
	if r.out == "" || r.root == "" {
		return errors.New("--out and --root are required")
	}
	if err := module.Check(r.mod.Path, r.mod.Version); err != nil {
		return err
	}
	escPath, err := module.EscapePath(r.mod.Path)
	if err != nil {
		return err
	}
	escVersion, err := module.EscapeVersion(r.mod.Version)
	if err != nil {
		return err
	}
	dest := filepath.Join(r.out, filepath.FromSlash(escPath), "@v")
	if err := os.MkdirAll(dest, 0o755); err != nil {
		return err
	}
	base := filepath.Join(dest, escVersion)
	src := filepath.Join(r.root, filepath.FromSlash(r.dir))

	gomod, err := goMod(src, r.mod.Path)
	if err != nil {
		return err
	}
	if err := verify(r.mod.String()+"/go.mod", r.modH1, func() (string, error) {
		return dirhash.Hash1([]string{"go.mod"}, func(string) (io.ReadCloser, error) {
			return io.NopCloser(bytes.NewReader(gomod)), nil
		})
	}); err != nil {
		return err
	}
	if err := os.WriteFile(base+".mod", gomod, 0o644); err != nil {
		return err
	}

	files, err := collect(r.root, r.dir)
	if err != nil {
		return err
	}
	zf, err := os.Create(base + ".zip")
	if err != nil {
		return err
	}
	if err := modzip.Create(zf, r.mod, files); err != nil {
		zf.Close()
		return err
	}
	if err := zf.Close(); err != nil {
		return err
	}
	if err := verify(r.mod.String(), r.zipH1, func() (string, error) {
		return dirhash.HashZip(base+".zip", dirhash.Hash1)
	}); err != nil {
		return err
	}

	info, err := json.Marshal(struct {
		Version string
		Time    string
	}{r.mod.Version, time.Unix(r.unix, 0).UTC().Format(time.RFC3339)})
	if err != nil {
		return err
	}
	return os.WriteFile(base+".info", info, 0o644)
}

func verify(what, want string, hash func() (string, error)) error {
	if want == "" {
		return nil
	}
	got, err := hash()
	if err != nil {
		return err
	}
	if got != want {
		return mismatch{what, want, got}
	}
	return nil
}

func goMod(src, path string) ([]byte, error) {
	data, err := os.ReadFile(filepath.Join(src, "go.mod"))
	if errors.Is(err, fs.ErrNotExist) {
		return []byte("module " + modfile.AutoQuote(path) + "\n"), nil
	}
	return data, err
}

func collect(root, dir string) ([]modzip.File, error) {
	src := filepath.Join(root, filepath.FromSlash(dir))
	var files []modzip.File
	haveLicense := false
	err := filepath.WalkDir(src, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(src, p)
		if err != nil {
			return err
		}
		name := filepath.ToSlash(rel)
		if name == "LICENSE" {
			haveLicense = true
		}
		files = append(files, diskFile{name: name, path: p})
		return nil
	})
	if err != nil {
		return nil, err
	}
	if !haveLicense && strings.Trim(dir, "/") != "" {
		data, err := os.ReadFile(filepath.Join(root, "LICENSE"))
		if err == nil {
			files = append(files, dataFile{name: "LICENSE", data: data})
		} else if !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
	}
	return files, nil
}
