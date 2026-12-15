//go:build integration

package itest

import (
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPostgres(t *testing.T) {
	dir := t.TempDir()
	data := filepath.Join(dir, "data")
	port := FreePort(t)
	Run(t, nil, "initdb", "-D", data, "-U", "postgres", "-A", "trust", "--no-sync")
	Start(t, dir, nil, "postgres", "-D", data, "-p", fmt.Sprint(port),
		"-c", "listen_addresses=127.0.0.1", "-c", "unix_socket_directories=", "-c", "fsync=off")

	psql := Require(t, "psql")
	var out string
	Eventually(t, "postgres", 30*time.Second, func() error {
		b, err := exec.Command(psql, "-h", "127.0.0.1", "-p", fmt.Sprint(port), "-U", "postgres", "-d", "postgres", "-qAtc",
			"create table t (v int); insert into t values (42); select v from t").CombinedOutput()
		out = string(b)
		if err != nil {
			return fmt.Errorf("%v: %s", err, b)
		}
		return nil
	})
	if strings.TrimSpace(out) != "42" {
		t.Fatalf("select returned %q, want 42", out)
	}
}
