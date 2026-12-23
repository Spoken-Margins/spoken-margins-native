package links

import (
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

var totalNow = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)

// cappedStore holds room links of the vector's size and not one byte more.
func cappedStore(t *testing.T, room int64) (s *Store, put func() (string, error), size int64) {
	t.Helper()
	s, err := OpenStore(filepath.Join(t.TempDir(), "links"))
	if err != nil {
		t.Fatal(err)
	}
	preview, packet, _, _ := loadVector(t)
	size = int64(len(preview) + len(packet))
	s.MaxTotalBytes = room * size
	return s, func() (string, error) {
		id, _, err := s.Put(packet, preview, totalNow)
		return id, err
	}, size
}

func mustPut(t *testing.T, put func() (string, error)) string {
	t.Helper()
	id, err := put()
	if err != nil {
		t.Fatal(err)
	}
	return id
}

// wantTotal checks the running total, that no reservation is left, and that a fresh open counts the same.
func wantTotal(t *testing.T, s *Store, want int64) {
	t.Helper()
	if got := s.Total(); got != want {
		t.Errorf("total = %d, want %d", got, want)
	}
	if s.reserved != 0 {
		t.Errorf("reserved = %d with no upload running", s.reserved)
	}
	again, err := OpenStore(s.dir)
	if err != nil {
		t.Fatal(err)
	}
	if got := again.Total(); got != want {
		t.Errorf("counted at open = %d, want %d", got, want)
	}
}

func TestLinksPastTheTotalCapAreRefusedAndExistingOnesStillOpen(t *testing.T) {
	s, put, size := cappedStore(t, 2)
	id := mustPut(t, put)
	mustPut(t, put)
	if _, err := put(); !errors.Is(err, ErrFull) {
		t.Fatalf("third link: %v, want ErrFull", err)
	}
	if entries, _ := os.ReadDir(s.dir); len(entries) != 2 {
		t.Errorf("%d folders after a refused link, want 2", len(entries))
	}
	if err := s.Live(id, totalNow); err != nil {
		t.Errorf("an existing link at the cap: %v", err)
	}
	wantTotal(t, s, 2*size)
}

func TestTheDefaultTotalCapIsFiveGiB(t *testing.T) {
	s, _, _ := cappedStore(t, 0)
	if !s.HasRoom(5<<30) || s.HasRoom(5<<30+1) {
		t.Error("a store with no maximum set does not cap at 5 GiB")
	}
}

// Every way content leaves the folder gives its room back; the tombstone left behind does not count.
func TestTheTotalGoesBackDown(t *testing.T) {
	for name, remove := range map[string]func(s *Store, id string) error{
		"takedown": func(s *Store, id string) error { return s.Takedown(id) },
		"expiry": func(s *Store, id string) error {
			_, err := s.Sweep(totalNow.Add(Lifetime))
			return err
		},
		"one-year hold": func(s *Store, id string) error { return s.Hold(id, "R1", []byte("link"), totalNow) },
		"disabled, then expired": func(s *Store, id string) error {
			if err := s.ParkLink(id, []byte("a reported link")); err != nil {
				return err
			}
			if err := s.Disable(id, totalNow); err != nil {
				return err
			}
			if s.Total() != s.contentBytes(id) || s.HasRoom(1) {
				return errors.New("a disabled link's kept content stopped counting")
			}
			_, err := s.Sweep(totalNow.Add(Lifetime))
			return err
		},
		"takedown from another process": func(s *Store, id string) error {
			cli, err := OpenStore(s.dir)
			if err != nil {
				return err
			}
			if err := cli.Takedown(id); err != nil {
				return err
			}
			_, err = s.Sweep(totalNow)
			return err
		},
	} {
		t.Run(name, func(t *testing.T) {
			s, put, size := cappedStore(t, 1)
			id := mustPut(t, put)
			if _, err := put(); !errors.Is(err, ErrFull) {
				t.Fatalf("second link: %v, want ErrFull", err)
			}
			if err := remove(s, id); err != nil {
				t.Fatal(err)
			}
			wantTotal(t, s, 0)
			// Doing it again takes nothing more off.
			if err := s.Takedown(id); err != nil {
				t.Fatal(err)
			}
			mustPut(t, put)
			wantTotal(t, s, size)
		})
	}
}

func TestAReplyPartCountsAndIsRefusedPastTheCap(t *testing.T) {
	s, put, size := cappedStore(t, 1)
	id := mustPut(t, put)
	part := append([]byte("SMLINK\x01\x04"), make([]byte, SealedOverhead)...)
	if err := s.PutReply(id, part, totalNow); !errors.Is(err, ErrFull) {
		t.Fatalf("reply part past the cap: %v, want ErrFull", err)
	}
	s.MaxTotalBytes += int64(len(part))
	if err := s.PutReply(id, part, totalNow); err != nil {
		t.Fatal(err)
	}
	wantTotal(t, s, size+int64(len(part)))
	if err := s.Takedown(id); err != nil {
		t.Fatal(err)
	}
	wantTotal(t, s, 0)
}

func TestAFailedPutGivesItsRoomBack(t *testing.T) {
	s, put, _ := cappedStore(t, 1)
	moved := s.dir + "-moved"
	if err := os.Rename(s.dir, moved); err != nil {
		t.Fatal(err)
	}
	if _, err := put(); err == nil || errors.Is(err, ErrFull) {
		t.Fatalf("put with no folder: %v, want a write error", err)
	}
	if err := os.Rename(moved, s.dir); err != nil {
		t.Fatal(err)
	}
	wantTotal(t, s, 0)
	mustPut(t, put)
}

func TestPutsAtOnceNeverPassTheCap(t *testing.T) {
	const room, puts = 3, 24
	s, put, size := cappedStore(t, room)
	var wg sync.WaitGroup
	start := make(chan struct{})
	errs := make(chan error, puts)
	for range puts {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			_, err := put()
			errs <- err
		}()
	}
	close(start)
	wg.Wait()
	close(errs)
	made := 0
	for err := range errs {
		if err == nil {
			made++
		} else if !errors.Is(err, ErrFull) {
			t.Errorf("put: %v", err)
		}
	}
	if made != room {
		t.Errorf("%d links made, want %d", made, room)
	}
	wantTotal(t, s, room*size)
}

// A store that already holds more than its maximum serves and expires what it has, and takes nothing new.
func TestAStoreAboveItsCapStillServesAndExpires(t *testing.T) {
	first, put, size := cappedStore(t, 3)
	id := mustPut(t, put)
	mustPut(t, put)
	s, err := OpenStore(first.dir)
	if err != nil {
		t.Fatal(err)
	}
	s.MaxTotalBytes = size
	if err := s.Live(id, totalNow); err != nil {
		t.Fatal(err)
	}
	if f, err := s.Packet(id, totalNow); err != nil {
		t.Fatal(err)
	} else {
		f.Close()
	}
	preview, packet, _, _ := loadVector(t)
	if _, _, err := s.Put(packet, preview, totalNow); !errors.Is(err, ErrFull) {
		t.Fatalf("put above the cap: %v, want ErrFull", err)
	}
	if n, err := s.Sweep(totalNow.Add(Lifetime)); n != 2 || err != nil {
		t.Fatalf("sweep: %d, %v", n, err)
	}
	wantTotal(t, s, 0)
	if _, _, err := s.Put(packet, preview, totalNow); err != nil {
		t.Fatal(err)
	}
}
