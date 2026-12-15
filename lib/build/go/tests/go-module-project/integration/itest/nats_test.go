//go:build integration

package itest

import (
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestNats(t *testing.T) {
	dir := t.TempDir()
	port := FreePort(t)
	Start(t, dir, nil, "nats-server", "-a", "127.0.0.1", "-p", fmt.Sprint(port))

	conn, r := Dial(t, fmt.Sprintf("127.0.0.1:%d", port), 30*time.Second)
	info, err := r.ReadString('\n')
	if err != nil || !strings.HasPrefix(info, "INFO ") {
		t.Fatalf("no INFO from nats-server: %q %v", info, err)
	}
	if _, err := fmt.Fprint(conn, "CONNECT {\"verbose\":false}\r\nSUB fixture 1\r\nPUB fixture 5\r\nhello\r\nPING\r\n"); err != nil {
		t.Fatalf("write: %v", err)
	}
	var got []string
	for len(got) < 3 {
		line, err := r.ReadString('\n')
		if err != nil {
			t.Fatalf("read after %q: %v", got, err)
		}
		got = append(got, strings.TrimSpace(line))
	}
	want := []string{"MSG fixture 1 5", "hello", "PONG"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("nats-server answered %q, want %q", got, want)
	}
}
