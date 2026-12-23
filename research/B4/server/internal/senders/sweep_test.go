package senders_test

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/sweep"
)

// A tie the sweep can't read is counted and kept, never taken for expired and deleted; the expired ties on
// either side of it still go.
func TestSweepKeepsATieItCannotReadAndCountsIt(t *testing.T) {
	s, dir := open(t)
	h := s.Handle([]byte("sender"))
	until := t0.Add(30 * 24 * time.Hour)
	for n := byte(1); n <= 3; n++ {
		bound(t, s, h, n, until)
	}
	bad := filepath.Join(dir, "bindings", linkID(2)+".json")
	if err := os.WriteFile(bad, []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	n, err := s.Sweep(reportrules.DefaultConfig(), until.Add(24*time.Hour))
	if _, statErr := os.Stat(bad); statErr != nil {
		t.Fatal("a tie the sweep could not read was deleted")
	}
	for _, id := range []string{linkID(1), linkID(3)} {
		if _, statErr := os.Stat(filepath.Join(dir, "bindings", id+".json")); !os.IsNotExist(statErr) {
			t.Error("an expired tie survived the sweep")
		}
	}
	var skipped *sweep.Error
	if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 || skipped.All() {
		t.Fatalf("sweep: %d %v, want 2 deleted and 1 skipped", n, err)
	}
}

// A tie the sweep can't remove is counted, so the log says so, instead of being passed over in silence.
func TestSweepCountsATieItCannotRemove(t *testing.T) {
	s, dir := open(t)
	until := t0.Add(30 * 24 * time.Hour)
	bound(t, s, s.Handle([]byte("sender")), 1, until)
	binds := filepath.Join(dir, "bindings")
	if err := os.Chmod(binds, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(binds, 0o700) })
	if f, err := os.CreateTemp(binds, ".probe-"); err == nil {
		f.Close()
		t.Skip("this user can write a read-only folder (root?)")
	}
	n, err := s.Sweep(reportrules.DefaultConfig(), until.Add(24*time.Hour))
	var skipped *sweep.Error
	if n != 0 || !errors.As(err, &skipped) || skipped.Skipped != 1 {
		t.Fatalf("sweep: %d %v, want the failed removal counted", n, err)
	}
}
