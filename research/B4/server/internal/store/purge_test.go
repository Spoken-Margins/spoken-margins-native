package store

import (
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/sweep"
)

// One install record Purge can't read must not keep every idle record that sorts after it: before this,
// Purge returned at the first one it couldn't read.
func TestPurgeGoesOnPastARecordItCannotRead(t *testing.T) {
	dir := t.TempDir()
	s, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	day := time.Date(2026, 9, 28, 15, 4, 5, 0, time.UTC)
	old := day.AddDate(0, 0, -100).Format(DayFormat)
	var paths []string
	for _, k := range []string{"idle-one-32-bytes-long-012345678", "idle-two-32-bytes-long-012345678", "idle-three-32-bytes-long-0123456"} {
		key := []byte(k)
		if err := s.Register(key, Install{CreatedDay: old, LastSeenDay: old}); err != nil {
			t.Fatal(err)
		}
		paths = append(paths, s.path(key))
	}
	if err := s.Flush(); err != nil {
		t.Fatal(err)
	}
	sort.Strings(paths)
	bad := paths[1]
	if err := os.Chmod(bad, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(bad, 0o600) })
	if f, err := os.Open(bad); err == nil {
		f.Close()
		t.Skip("this user can read a mode-0 file (root?)")
	}
	n, err := s.Purge(day, 90)
	if _, statErr := os.Stat(paths[2]); !os.IsNotExist(statErr) {
		t.Error("an idle record after the unreadable one survived the purge")
	}
	var skipped *sweep.Error
	if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 {
		t.Fatalf("purge: %d %v, want 2 removed and 1 skipped", n, err)
	}
	if msg := sweep.Describe(err); strings.Contains(msg, filepath.Base(bad)[:16]) {
		t.Errorf("the log line %q names the install", msg)
	}
}
