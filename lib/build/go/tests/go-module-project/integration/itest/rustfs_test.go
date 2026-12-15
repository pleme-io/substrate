//go:build stores

package itest

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestRustfs(t *testing.T) {
	dir := t.TempDir()
	port := FreePort(t)
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	if err := os.MkdirAll(filepath.Join(dir, "data"), 0o755); err != nil {
		t.Fatalf("data dir: %v", err)
	}
	key := make([]byte, 24)
	if _, err := rand.Read(key); err != nil {
		t.Fatalf("key: %v", err)
	}
	access, secret := hex.EncodeToString(key[:8]), hex.EncodeToString(key[8:])
	Start(t, dir, []string{
		"RUSTFS_ADDRESS=" + addr,
		"RUSTFS_ACCESS_KEY=" + access,
		"RUSTFS_SECRET_KEY=" + secret,
		"RUSTFS_CONSOLE_ENABLE=false",
		"RUSTFS_OBS_LOG_DIRECTORY=" + filepath.Join(dir, "logs"),
	}, "rustfs", "server", filepath.Join(dir, "data"))

	WaitHTTP(t, "http://"+addr+"/health", 60*time.Second)
	env := []string{"AWS_ACCESS_KEY_ID=" + access, "AWS_SECRET_ACCESS_KEY=" + secret, "AWS_REGION=us-east-1"}
	s3 := func(args ...string) string {
		return Run(t, env, "s5cmd", append([]string{"--endpoint-url", "http://" + addr}, args...)...)
	}
	put, got := filepath.Join(dir, "put.txt"), filepath.Join(dir, "got.txt")
	if err := os.WriteFile(put, []byte("rustfs fixture object"), 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}
	s3("mb", "s3://fixture")
	s3("cp", put, "s3://fixture/object.txt")
	s3("cp", "s3://fixture/object.txt", got)
	b, err := os.ReadFile(got)
	if err != nil || string(b) != "rustfs fixture object" {
		t.Fatalf("object read back as %q (%v)", b, err)
	}
}
