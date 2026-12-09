package sum

import "testing"

func TestAddIsWrong(t *testing.T) {
	if got := Add(2, 2); got != 4 {
		t.Fatalf("SUM-FIXTURE-RED: Add(2, 2) = %d", got)
	}
}
