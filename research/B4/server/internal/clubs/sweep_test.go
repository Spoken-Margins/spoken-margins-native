package clubs

import (
	"errors"
	"os"
	"sort"
	"strings"
	"testing"

	"spokenmargins.dev/bridge/internal/sweep"
)

// threeEmptyClubs makes three clubs at t0 and returns them in the order the sweep walks them. An empty club
// ends after FirstPostDays.
func threeEmptyClubs(t *testing.T) (*Store, []club) {
	t.Helper()
	s := open(t)
	cs := []club{newClub(1), newClub(40), newClub(80)}
	for _, c := range cs {
		made(t, s, c)
	}
	sort.Slice(cs, func(i, j int) bool { return cs[i].id < cs[j].id })
	return s, cs
}

// One club the sweep can't end must not keep every club that sorts after it: before this, Sweep returned
// at the first club whose ending failed.
func TestSweepGoesOnPastAClubItCannotEnd(t *testing.T) {
	s, cs := threeEmptyClubs(t)
	stuck := s.path(cs[1].id)
	if err := os.Chmod(stuck, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(stuck, 0o700) })
	if f, err := os.CreateTemp(stuck, ".probe-"); err == nil {
		f.Close()
		t.Skip("this user can write a read-only folder (root?)")
	}
	n, err := s.Sweep(t0.AddDate(0, 0, FirstPostDays+1))
	assertOnlyTombstone(t, s, cs[2].id)
	var skipped *sweep.Error
	if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 {
		t.Fatalf("sweep: %d %v, want 2 ended and 1 skipped", n, err)
	}
	if msg := sweep.Describe(err); strings.Contains(msg, cs[1].id) {
		t.Errorf("the log line %q names the club", msg)
	}
}

// A club whose meta.json doesn't parse was skipped in silence; it is now counted, so the log says a club
// is stuck, and the clubs after it still end.
func TestSweepCountsAClubItCannotRead(t *testing.T) {
	s, cs := threeEmptyClubs(t)
	if err := os.WriteFile(s.path(cs[1].id, "meta.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	n, err := s.Sweep(t0.AddDate(0, 0, FirstPostDays+1))
	assertOnlyTombstone(t, s, cs[2].id)
	var skipped *sweep.Error
	if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 {
		t.Fatalf("sweep: %d %v, want 2 ended and 1 skipped", n, err)
	}
	if got := sweep.Describe(err); got != "skipped 1 entry (first: malformed JSON)" {
		t.Errorf("log line %q", got)
	}
}
