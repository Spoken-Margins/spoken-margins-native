package links

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// What the server keeps about a link says only the hour it was made, and goes 90 days after the link (#7214).

var madeAt = time.Date(2026, 3, 4, 13, 14, 15, 987654321, time.UTC)

func storedMeta(t *testing.T, s *Store, id string) metadata {
	t.Helper()
	m, err := s.readMeta(id)
	if err != nil {
		t.Fatal(err)
	}
	return m
}

func setMeta(t *testing.T, s *Store, id string, m metadata) {
	t.Helper()
	data, _ := json.Marshal(m)
	if err := os.WriteFile(filepath.Join(s.dir, id, "meta.json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func retentionStore(t *testing.T) (*Store, string, time.Time) {
	t.Helper()
	s, err := OpenStore(filepath.Join(t.TempDir(), "links"))
	if err != nil {
		t.Fatal(err)
	}
	preview, packet, _, _ := loadVector(t)
	id, expires, err := s.Put(packet, preview, madeAt)
	if err != nil {
		t.Fatal(err)
	}
	return s, id, expires
}

func TestAnExpiryIsRoundedUpToTheHour(t *testing.T) {
	s, id, expires := retentionStore(t)
	want := time.Date(2026, 4, 3, 14, 0, 0, 0, time.UTC)
	if !expires.Equal(want) || !storedMeta(t, s, id).ExpiresAt.Equal(want) {
		t.Fatalf("expires %v, stored %v, want %v", expires, storedMeta(t, s, id).ExpiresAt, want)
	}
	// The rounding never makes the page promise more days than the link was made for.
	if info, err := s.Info(id, madeAt); err != nil || info.DaysLeft != 30 {
		t.Fatalf("days left %d, %v", info.DaysLeft, err)
	}
	if err := s.Disable(id, madeAt.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	if at := storedMeta(t, s, id).ExpiresAt; !at.Equal(at.Truncate(time.Hour)) {
		t.Fatalf("disable stored %v", at)
	}
}

func TestTheSweepRoundsAnExpiryStoredToTheInstant(t *testing.T) {
	s, id, expires := retentionStore(t)
	exact := madeAt.Add(Lifetime)
	setMeta(t, s, id, metadata{ExpiresAt: exact})
	if _, err := s.Sweep(madeAt.Add(24 * time.Hour)); err != nil {
		t.Fatal(err)
	}
	if got := storedMeta(t, s, id).ExpiresAt; !got.Equal(expires) {
		t.Fatalf("a live link kept %v", got)
	}
	setMeta(t, s, id, metadata{ExpiresAt: exact})
	if _, err := s.Sweep(expires); err != nil {
		t.Fatal(err)
	}
	if got := storedMeta(t, s, id).ExpiresAt; !got.Equal(expires) {
		t.Fatalf("an ended link kept %v", got)
	}
}

// Each way a link can end keeps its record 90 days from the link's own expiry, then the sweep deletes it.
func TestAnEndedLinksRecordIsDeletedAfterNinetyDays(t *testing.T) {
	secret := "11223344556677889900aabbccddeeff11223344556677889900aabbccddeeff"
	hash, _ := HashManageSecret(secret)
	for name, end := range map[string]func(*Store, string){
		"expired": func(*Store, string) {},
		"taken down": func(s *Store, id string) {
			if err := s.Takedown(id); err != nil {
				t.Fatal(err)
			}
		},
		"taken down twice": func(s *Store, id string) {
			s.Takedown(id)
			s.Takedown(id)
		},
		"withdrawn": func(s *Store, id string) {
			m := storedMeta(t, s, id)
			m.ManageHash = hash
			setMeta(t, s, id, m)
			if changed, err := s.Withdraw(id, secret, madeAt); err != nil || !changed {
				t.Fatal(changed, err)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			s, id, expires := retentionStore(t)
			end(s, id)
			for _, at := range []time.Time{expires, expires.Add(TombstoneLifetime - time.Second)} {
				if _, err := s.Sweep(at); err != nil {
					t.Fatal(err)
				}
				if err := s.Live(id, at); !errors.Is(err, ErrGone) {
					t.Fatalf("at %v: %v, want gone", at, err)
				}
			}
			if _, err := s.Sweep(expires.Add(TombstoneLifetime)); err != nil {
				t.Fatal(err)
			}
			if _, err := os.Stat(filepath.Join(s.dir, id)); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("the record is still there: %v", err)
			}
		})
	}
}

// A takedown from an earlier build left no date at all: its 90 days start at the first sweep that sees it.
func TestAnUndatedTakedownRecordGetsADateAndThenGoes(t *testing.T) {
	s, id, _ := retentionStore(t)
	if err := s.Takedown(id); err != nil {
		t.Fatal(err)
	}
	setMeta(t, s, id, metadata{ExpiresAt: epoch})
	if _, err := s.Sweep(madeAt); err != nil {
		t.Fatal(err)
	}
	m := storedMeta(t, s, id)
	if m.EndsAt == nil {
		t.Fatal("no date")
	}
	if _, err := s.Sweep(m.EndsAt.Add(TombstoneLifetime)); err != nil {
		t.Fatal(err)
	}
	if err := s.Live(id, madeAt); !errors.Is(err, ErrNotFound) {
		t.Fatalf("%v, want not found", err)
	}
}

func TestAHeldLinksRecordIsKeptWhileItIsHeld(t *testing.T) {
	s, id, expires := retentionStore(t)
	if err := s.Hold(id, "report-1", nil, madeAt); err != nil {
		t.Fatal(err)
	}
	late := expires.Add(TombstoneLifetime + 24*time.Hour)
	if _, err := s.Sweep(late); err != nil {
		t.Fatal(err)
	}
	if err := s.Hold(id, "report-1", nil, late); err != nil {
		t.Fatalf("a held link can't be reported again: %v", err)
	}
	if err := s.ReleaseHeld(id, "test", late); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Sweep(late); err != nil {
		t.Fatal(err)
	}
	if err := s.Live(id, late); !errors.Is(err, ErrNotFound) {
		t.Fatalf("%v, want not found", err)
	}
}
