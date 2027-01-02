package clubs

import (
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/links"
)

// The other hold tests work out the deadline with links.HoldLifetime, so they agree with any length of hold.
// These dates are written out: one year, no more and no less.
func TestAHeldClubIsKeptForOneYear(t *testing.T) {
	s, c := open(t), newClub(9)
	begun := time.Date(2026, 3, 1, 0, 0, 0, 0, time.UTC)
	if _, err := s.Create(c.id, c.readHash, c.postHash, sealed(links.PartClubHeader, 64, "header"), begun); err != nil {
		t.Fatal(err)
	}
	if err := s.HoldByOwner(c.id, "R1", nil, begun); err != nil {
		t.Fatal(err)
	}
	if n, err := s.SweepHeld(time.Date(2027, 2, 28, 23, 59, 59, 0, time.UTC)); err != nil || n != 0 || !s.IsHeld(c.id) {
		t.Errorf("the last second of the year: deleted %d, %v, held %v; want it still there", n, err, s.IsHeld(c.id))
	}
	if n, err := s.SweepHeld(time.Date(2027, 3, 1, 0, 0, 0, 0, time.UTC)); err != nil || n != 1 || s.IsHeld(c.id) {
		t.Errorf("a year on: deleted %d, %v, held %v; want it gone", n, err, s.IsHeld(c.id))
	}
}
