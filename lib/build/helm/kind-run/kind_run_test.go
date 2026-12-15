package main

import (
	"bytes"
	"compress/gzip"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

type fakeExec struct {
	failOn string
	ran    [][]string
}

func (f *fakeExec) Exec(argv []string, out io.Writer) int {
	f.ran = append(f.ran, argv)
	if f.failOn != "" && strings.Join(argv[:3], " ") == f.failOn {
		return 1
	}
	return 0
}

func (f *fakeExec) count(prefix string) int {
	n := 0
	for _, a := range f.ran {
		if strings.HasPrefix(strings.Join(a, " "), prefix) {
			n++
		}
	}
	return n
}

func fixture() Config {
	return Config{
		Cluster: "fixture",
		Images:  []string{"/store/a.tar", "/store/b.tar.gz"},
		Releases: []Release{
			{Name: "web", Namespace: "apps", Chart: "/store/chart", Values: []string{"/store/values.json"}},
			{Name: "db", Namespace: "apps", Chart: "/store/db"},
		},
		Timeout: "90s",
	}
}

func same(p string) string { return p }

func TestValidateAcceptsFixture(t *testing.T) {
	if err := fixture().Validate(); err != nil {
		t.Fatalf("fixture refused: %v", err)
	}
}

func TestValidateRefusesEachFault(t *testing.T) {
	cases := map[string]func(*Config){
		"cluster":   func(c *Config) { c.Cluster = "Bad_Name" },
		"releases":  func(c *Config) { c.Releases = nil },
		"name":      func(c *Config) { c.Releases[0].Name = "" },
		"namespace": func(c *Config) { c.Releases[0].Namespace = "NS" },
		"chart":     func(c *Config) { c.Releases[0].Chart = "" },
		"twice":     func(c *Config) { c.Releases[1].Name = "web" },
		"images":    func(c *Config) { c.Images = []string{""} },
		"timeout":   func(c *Config) { c.Timeout = "soon" },
	}
	for want, mutate := range cases {
		c := fixture()
		c.Releases = slices.Clone(c.Releases)
		mutate(&c)
		err := c.Validate()
		if err == nil {
			t.Errorf("%s: a bad config was accepted", want)
			continue
		}
		if want == "twice" && !strings.Contains(err.Error(), "declared twice") {
			t.Errorf("twice: error %q does not name the duplicate", err)
		}
	}
}

func TestLoadConfigRefusesUnknownField(t *testing.T) {
	path := filepath.Join(t.TempDir(), "c.json")
	if err := os.WriteFile(path, []byte(`{"cluster":"x","releases":[{"name":"a","namespace":"b","chart":"c"}],"bogus":1}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadConfig(path); err == nil || !strings.Contains(err.Error(), "bogus") {
		t.Fatalf("unknown field not refused by name: %v", err)
	}
}

func TestPlanShape(t *testing.T) {
	p := fixture().Plan("/w", same)
	if got := strings.Join(p.Create[0].Argv, " "); got != "kind create cluster --name fixture --kubeconfig /w/kubeconfig --wait 120s" {
		t.Errorf("create argv %q", got)
	}
	if len(p.Create) != 3 || p.Create[2].Argv[3] != "/store/b.tar.gz" {
		t.Errorf("one load per image expected, got %v", p.Create)
	}
	web := strings.Join(p.Install[0].Argv, " ")
	for _, want := range []string{"helm upgrade --install web /store/chart", "--namespace apps --create-namespace", "--kubeconfig /w/kubeconfig", "--wait --timeout 90s", "--values /store/values.json"} {
		if !strings.Contains(web, want) {
			t.Errorf("install argv %q lacks %q", web, want)
		}
	}
	if strings.Contains(strings.Join(p.Install[1].Argv, " "), "--values") {
		t.Errorf("a release without values got --values")
	}
	if len(p.Delete) != 1 || p.Delete[0].Argv[1] != "delete" {
		t.Errorf("delete step expected, got %v", p.Delete)
	}
	describes := 0
	for _, s := range p.Diagnose {
		if s.Argv[3] == "describe" {
			describes++
		}
	}
	if describes != 1 {
		t.Errorf("one describe per namespace expected, got %d", describes)
	}
	keep := fixture()
	keep.Keep = true
	if len(keep.Plan("/w", same).Delete) != 0 {
		t.Errorf("keep still deletes the cluster")
	}
	img := fixture()
	img.NodeImage = "kindest/node:v1"
	if !slices.Contains(img.Plan("/w", same).Create[0].Argv, "kindest/node:v1") {
		t.Errorf("nodeImage does not reach kind create")
	}
}

func TestExecutePass(t *testing.T) {
	ex := &fakeExec{}
	r := Execute(fixture(), fixture().Plan(t.TempDir(), same), ex, t.TempDir(), io.Discard)
	if r.Outcome != OutcomePass || ExitCode(r.Outcome) != 0 {
		t.Fatalf("outcome %s", r.Outcome)
	}
	if ex.count("kubectl") != 0 {
		t.Errorf("a passing run collected diagnostics")
	}
	if ex.count("kind delete cluster") != 1 {
		t.Errorf("a passing run did not delete the cluster")
	}
}

func TestExecuteInstallFailureDiagnosesAndDeletes(t *testing.T) {
	work := t.TempDir()
	ex := &fakeExec{failOn: "helm upgrade --install"}
	r := Execute(fixture(), fixture().Plan(work, same), ex, work, io.Discard)
	if r.Outcome != OutcomeFail || ExitCode(r.Outcome) != 1 {
		t.Fatalf("outcome %s", r.Outcome)
	}
	if ex.count("helm") != 1 {
		t.Errorf("installs continued after a failure")
	}
	if ex.count("kubectl --kubeconfig") < 4 || ex.count("kind export logs") != 1 {
		t.Errorf("logs and events were not collected: %v", ex.ran)
	}
	if ex.count("kind delete cluster") != 1 {
		t.Errorf("a failed run left the cluster behind")
	}
	files, _ := filepath.Glob(filepath.Join(work, "diagnose", "*.txt"))
	if len(files) == 0 {
		t.Errorf("no diagnostic output was kept")
	}
}

func TestExecuteCreateFailureIsError(t *testing.T) {
	ex := &fakeExec{failOn: "kind create cluster"}
	r := Execute(fixture(), fixture().Plan(t.TempDir(), same), ex, t.TempDir(), io.Discard)
	if r.Outcome != OutcomeError || ExitCode(r.Outcome) != 2 {
		t.Fatalf("outcome %s", r.Outcome)
	}
	if ex.count("helm") != 0 || ex.count("kind load") != 0 {
		t.Errorf("steps ran after the cluster failed to create")
	}
	if ex.count("kind delete cluster") != 1 {
		t.Errorf("a half-created cluster was not deleted")
	}
}

func TestExecuteDeleteFailureIsError(t *testing.T) {
	ex := &fakeExec{failOn: "kind delete cluster"}
	r := Execute(fixture(), fixture().Plan(t.TempDir(), same), ex, t.TempDir(), io.Discard)
	if r.Outcome != OutcomeError {
		t.Fatalf("a leaked cluster reported %s", r.Outcome)
	}
}

func TestLoadableGunzips(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "img.tar.gz")
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	_, _ = zw.Write([]byte("archive"))
	_ = zw.Close()
	if err := os.WriteFile(src, buf.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	out := Loadable(dir)(src)
	b, err := os.ReadFile(out)
	if err != nil || string(b) != "archive" || strings.HasSuffix(out, ".gz") {
		t.Fatalf("gunzip gave %q %q %v", out, b, err)
	}
	if Loadable(dir)("/x/plain.tar") != "/x/plain.tar" {
		t.Errorf("a plain archive was rewritten")
	}
}

func TestRunPlanOnly(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "c.json")
	_ = os.WriteFile(path, []byte(`{"cluster":"x","artifacts":"`+dir+`","releases":[{"name":"a","namespace":"b","chart":"c"}]}`), 0o600)
	var out bytes.Buffer
	if code := run([]string{"--config", path, "--plan"}, &out, io.Discard); code != 0 || !strings.Contains(out.String(), `"helm"`) {
		t.Fatalf("plan exit %d: %s", code, out.String())
	}
	if code := run([]string{}, io.Discard, io.Discard); code != 2 {
		t.Errorf("missing --config exit %d, want 2", code)
	}
}
