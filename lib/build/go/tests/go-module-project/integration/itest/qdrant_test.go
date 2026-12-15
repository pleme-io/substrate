//go:build stores

package itest

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestQdrant(t *testing.T) {
	dir := t.TempDir()
	httpPort, grpcPort := FreePort(t), FreePort(t)
	Start(t, dir, []string{
		"QDRANT__SERVICE__HOST=127.0.0.1",
		fmt.Sprintf("QDRANT__SERVICE__HTTP_PORT=%d", httpPort),
		fmt.Sprintf("QDRANT__SERVICE__GRPC_PORT=%d", grpcPort),
		"QDRANT__STORAGE__STORAGE_PATH=" + filepath.Join(dir, "storage"),
		"QDRANT__STORAGE__SNAPSHOTS_PATH=" + filepath.Join(dir, "snapshots"),
		"QDRANT__TELEMETRY_DISABLED=true",
	}, "qdrant")

	base := fmt.Sprintf("http://127.0.0.1:%d", httpPort)
	WaitHTTP(t, base+"/readyz", 60*time.Second)
	send(t, http.MethodPut, base+"/collections/fixture", `{"vectors":{"size":2,"distance":"Dot"}}`)
	send(t, http.MethodPut, base+"/collections/fixture/points?wait=true", `{"points":[{"id":7,"vector":[1,0],"payload":{"word":"seven"}}]}`)
	body := send(t, http.MethodGet, base+"/collections/fixture/points/7", "")
	if !strings.Contains(body, `"seven"`) {
		t.Fatalf("point 7 read back as %s", body)
	}
}

func send(t *testing.T, method, url, body string) string {
	t.Helper()
	req, err := http.NewRequest(method, url, bytes.NewBufferString(body))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("%s %s: %v", method, url, err)
	}
	defer func() { _ = resp.Body.Close() }()
	out, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("%s %s: status %d: %s", method, url, resp.StatusCode, out)
	}
	return string(out)
}
