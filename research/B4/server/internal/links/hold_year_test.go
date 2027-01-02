package links

import (
	"testing"
	"time"
)

// The other hold tests work out the deadline with HoldLifetime, so they agree with any length of hold. These
// dates are written out: one year, no more and no less.
func TestAHeldLinkIsKeptForOneYear(t *testing.T) {
	preview, packet, _, _ := loadVector(t)
	st, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	begun := time.Date(2026, 3, 1, 0, 0, 0, 0, time.UTC)
	id, _, err := st.Put(packet, preview, begun)
	if err != nil {
		t.Fatal(err)
	}
	if err := st.HoldByOwner(id, "R1", nil, begun); err != nil {
		t.Fatal(err)
	}
	if n, err := st.SweepHeld(time.Date(2027, 2, 28, 23, 59, 59, 0, time.UTC)); err != nil || n != 0 || !st.IsHeld(id) {
		t.Errorf("the last second of the year: deleted %d, %v, held %v; want it still there", n, err, st.IsHeld(id))
	}
	if n, err := st.SweepHeld(time.Date(2027, 3, 1, 0, 0, 0, 0, time.UTC)); err != nil || n != 1 || st.IsHeld(id) {
		t.Errorf("a year on: deleted %d, %v, held %v; want it gone", n, err, st.IsHeld(id))
	}
}
