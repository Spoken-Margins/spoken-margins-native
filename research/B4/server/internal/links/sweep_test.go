package links

import (
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/sweep"
)

// threeExpiredLinks puts three links made at the same time and returns their ids in the order the sweep
// walks them.
func threeExpiredLinks(t *testing.T, made time.Time) (*Store, []string) {
	t.Helper()
	s, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	preview, packet, _, _ := loadVector(t)
	var ids []string
	for i := 0; i < 3; i++ {
		id, _, err := s.Put(packet, preview, made)
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	sort.Strings(ids)
	return s, ids
}

// One link folder the sweep can't read must not keep every link that sorts after it past its 30 days:
// before this, Sweep returned at the first such folder, every day.
func TestSweepGoesOnPastALinkItCannotRead(t *testing.T) {
	made := time.Date(2026, 11, 1, 0, 0, 0, 0, time.UTC)
	cases := map[string]func(t *testing.T, meta string){
		"malformed meta.json": func(t *testing.T, meta string) {
			if err := os.WriteFile(meta, []byte("{"), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"empty meta.json": func(t *testing.T, meta string) {
			if err := os.WriteFile(meta, nil, 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"unreadable meta.json": func(t *testing.T, meta string) {
			if err := os.Chmod(meta, 0); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.Chmod(meta, 0o600) })
			if f, err := os.Open(meta); err == nil {
				f.Close()
				t.Skip("this user can read a mode-0 file (root?)")
			}
		},
	}
	for name, spoil := range cases {
		t.Run(name, func(t *testing.T) {
			s, ids := threeExpiredLinks(t, made)
			bad := ids[1]
			spoil(t, filepath.Join(s.dir, bad, "meta.json"))
			n, err := s.Sweep(made.Add(Lifetime + time.Hour))
			for _, id := range []string{ids[0], ids[2]} {
				if _, statErr := os.Stat(filepath.Join(s.dir, id, "packet")); !os.IsNotExist(statErr) {
					t.Errorf("a link sorting %s the bad one kept its packet past 30 days", map[bool]string{true: "before", false: "after"}[id < bad])
				}
			}
			if n != 2 {
				t.Errorf("swept %d, want the 2 readable links counted", n)
			}
			var skipped *sweep.Error
			if !errors.As(err, &skipped) || skipped.Skipped != 1 {
				t.Fatalf("err = %v, want a sweep.Error that counts the 1 bad folder", err)
			}
			if msg := sweep.Describe(err); strings.Contains(msg, bad) || strings.Contains(msg, s.dir) {
				t.Errorf("the log line %q names the link or its path", msg)
			}
		})
	}
}

// A link whose content can't be deleted is counted and skipped; the sweep still deletes the next one.
func TestSweepGoesOnPastALinkItCannotDelete(t *testing.T) {
	made := time.Date(2026, 11, 1, 0, 0, 0, 0, time.UTC)
	s, ids := threeExpiredLinks(t, made)
	stuck := filepath.Join(s.dir, ids[1])
	if err := os.Chmod(stuck, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(stuck, 0o700) })
	if f, err := os.CreateTemp(stuck, ".probe-"); err == nil {
		f.Close()
		t.Skip("this user can write a read-only folder (root?)")
	}
	n, err := s.Sweep(made.Add(Lifetime + time.Hour))
	if _, statErr := os.Stat(filepath.Join(s.dir, ids[2], "packet")); !os.IsNotExist(statErr) {
		t.Error("the link after the stuck one kept its packet past 30 days")
	}
	var skipped *sweep.Error
	if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 {
		t.Fatalf("sweep: %d %v, want 2 deleted and 1 skipped", n, err)
	}
}

// A reported link is disabled and keeps its content for its whole lifetime, for a hold by hand. If the sweep
// can't read its meta.json, it must skip the link, never take the failure for "not parked" and delete.
func TestSweepNeverDeletesADisabledLinkWhoseMetaItCannotRead(t *testing.T) {
	made := time.Date(2026, 11, 1, 0, 0, 0, 0, time.UTC)
	cases := map[string]int{"every read fails": 0, "a read after the first fails": 1}
	for name, good := range cases {
		t.Run(name, func(t *testing.T) {
			s, ids := threeExpiredLinks(t, made)
			reported := ids[1]
			if err := s.Disable(reported, made.Add(24*time.Hour)); err != nil {
				t.Fatal(err)
			}
			meta := filepath.Join(s.dir, reported, "meta.json")
			reads := 0
			readMetaFile = func(p string) ([]byte, error) {
				if p == meta {
					reads++
					if reads > good {
						return nil, &os.PathError{Op: "open", Path: p, Err: syscall.EIO}
					}
				}
				return os.ReadFile(p)
			}
			t.Cleanup(func() { readMetaFile = os.ReadFile })
			// Inside the reported link's own lifetime (Disable gives it a fresh one), past the others'.
			n, err := s.Sweep(made.Add(Lifetime + time.Hour))
			if _, statErr := os.Stat(filepath.Join(s.dir, reported, "packet")); statErr != nil {
				t.Fatal("the reported link's content was deleted inside its lifetime")
			}
			var skipped *sweep.Error
			if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 {
				t.Fatalf("sweep: %d %v, want 2 deleted and the reported link skipped", n, err)
			}
		})
	}
}
