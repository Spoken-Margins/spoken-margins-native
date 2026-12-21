package sweep

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A summary goes to the log, so it must say what kind of failure it was and never the path or id in it.
func TestDescribeNamesTheKindAndNeverThePath(t *testing.T) {
	id := "439724d74f910ed919e98ef13bd1a8c1"
	_, openErr := os.ReadFile(filepath.Join(t.TempDir(), id, "meta.json"))
	jsonErr := json.Unmarshal([]byte("{"), &struct{}{})
	cases := []struct {
		err  error
		want string
	}{
		{openErr, "open: no such file or directory"},
		{fmt.Errorf("held link %s: %w", id, jsonErr), "malformed JSON"},
		{fmt.Errorf("held link %s: %w", id, errors.New("other")), "*errors.errorString"},
		{nil, ""},
	}
	for _, c := range cases {
		if got := Describe(c.err); got != c.want || strings.Contains(got, id) {
			t.Errorf("Describe(%v) = %q, want %q", c.err, got, c.want)
		}
	}
	var s Skips
	if s.Err() != nil {
		t.Fatal("nothing skipped, yet an error")
	}
	for i := 0; i < 3; i++ {
		s.Saw()
	}
	s.Add(nil)
	s.Add(fmt.Errorf("link %s: %w", id, openErr))
	s.Add(jsonErr)
	err := s.Err()
	if got := Describe(err); got != "skipped 2 of 3 entries (first: open: no such file or directory)" {
		t.Errorf("summary %q", got)
	}
	var e *Error
	if !errors.As(err, &e) || e.All() {
		t.Error("2 of 3 skipped is not all")
	}
	s.Add(jsonErr)
	if !errors.As(s.Err(), &e) || !e.All() {
		t.Error("3 of 3 skipped is all")
	}
	if !errors.Is(err, os.ErrNotExist) {
		t.Error("the first error should stay reachable for a caller that looks")
	}
}
