//go:build stores

package itest

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestSurrealdb(t *testing.T) {
	dir := t.TempDir()
	port := FreePort(t)
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	Start(t, dir, nil, "surreal", "start", "--bind", addr, "--user", "root", "--pass", "root", "memory")

	base := "http://" + addr
	WaitHTTP(t, base+"/health", 60*time.Second)
	req, err := http.NewRequest(http.MethodPost, base+"/sql", bytes.NewBufferString("CREATE fixture:1 SET v = 4242; SELECT v FROM fixture:1;"))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.SetBasicAuth("root", "root")
	req.Header.Set("Accept", "application/json")
	req.Header.Set("surreal-ns", "fixture")
	req.Header.Set("surreal-db", "fixture")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("POST /sql: %v", err)
	}
	defer func() { _ = resp.Body.Close() }()
	out, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK || strings.Count(string(out), "4242") < 2 {
		t.Fatalf("surreal answered %d: %s", resp.StatusCode, out)
	}
}
