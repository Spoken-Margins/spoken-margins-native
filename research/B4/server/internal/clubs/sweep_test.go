package clubs

import (
	"encoding/json"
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
	if got := sweep.Describe(err); got != "skipped 1 of 3 entries (first: malformed JSON)" {
		t.Errorf("log line %q", got)
	}
}

// A club whose dates the sweep can't parse is skipped and counted, never taken for expired and ended.
func TestSweepNeverEndsAClubWhoseDatesItCannotParse(t *testing.T) {
	for _, field := range []string{"lastActiveDay", "createdDay"} {
		t.Run(field, func(t *testing.T) {
			s, cs := threeEmptyClubs(t)
			bad := cs[1]
			var raw map[string]any
			data, err := os.ReadFile(s.path(bad.id, "meta.json"))
			if err != nil || json.Unmarshal(data, &raw) != nil {
				t.Fatalf("meta: %v", err)
			}
			if _, ok := raw[field]; !ok {
				t.Fatalf("meta.json has no %s: %s", field, data)
			}
			raw[field] = "not a day"
			data, _ = json.Marshal(raw)
			if err := os.WriteFile(s.path(bad.id, "meta.json"), data, 0o600); err != nil {
				t.Fatal(err)
			}
			n, err := s.Sweep(t0.AddDate(0, 0, FirstPostDays+1))
			if _, statErr := os.Stat(s.path(bad.id, "header")); statErr != nil {
				t.Fatal("a club with a date the sweep could not parse was ended")
			}
			var skipped *sweep.Error
			if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 || skipped.All() {
				t.Fatalf("sweep: %d %v, want 2 ended and 1 skipped", n, err)
			}
		})
	}
}

// When the sweep can finish none of what it looked at, the error says so, and the caller logs a failure.
func TestSweepSaysWhenItSkippedEveryClub(t *testing.T) {
	s, cs := threeEmptyClubs(t)
	for _, c := range cs {
		if err := os.WriteFile(s.path(c.id, "meta.json"), []byte("{"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	_, err := s.Sweep(t0.AddDate(0, 0, FirstPostDays+1))
	var skipped *sweep.Error
	if !errors.As(err, &skipped) || !skipped.All() || skipped.Skipped != 3 {
		t.Fatalf("err %v, want all 3 skipped", err)
	}
}
