//go:build stores

package itest

import (
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestValkey(t *testing.T) {
	dir := t.TempDir()
	port := FreePort(t)
	Start(t, dir, nil, "valkey-server", "--bind", "127.0.0.1", "--port", fmt.Sprint(port), "--save", "", "--appendonly", "no", "--dir", dir)

	conn, r := Dial(t, fmt.Sprintf("127.0.0.1:%d", port), 30*time.Second)
	if _, err := fmt.Fprint(conn, "*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$5\r\nvalue\r\n*2\r\n$3\r\nGET\r\n$1\r\nk\r\n"); err != nil {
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
	if strings.Join(got, "|") != "+OK|$5|value" {
		t.Fatalf("valkey answered %q", got)
	}
}
