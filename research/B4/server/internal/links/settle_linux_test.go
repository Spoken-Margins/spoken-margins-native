//go:build linux

package links

import (
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

// fsClockPasses waits until the file system's clock is past every change made so far, and returns a time
// from it. A file's change time can't be set, so a later one proves a later write.
func fsClockPasses(t *testing.T) syscall.Timespec {
	t.Helper()
	probe := filepath.Join(t.TempDir(), "probe")
	stamp := func() syscall.Timespec {
		if err := os.WriteFile(probe, []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
		var st syscall.Stat_t
		if err := syscall.Stat(probe, &st); err != nil {
			t.Fatal(err)
		}
		return st.Ctim
	}
	first := stamp()
	for deadline := time.Now().Add(5 * time.Second); ; {
		if now := stamp(); now.Nano() > first.Nano() {
			return now
		}
		if time.Now().After(deadline) {
			t.Fatal("the file system's clock did not move")
		}
	}
}

func inodes(t *testing.T, root string) map[string]syscall.Stat_t {
	t.Helper()
	out := map[string]syscall.Stat_t{}
	err := filepath.WalkDir(root, func(path string, _ fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		// Held open until the test ends, so the inode number of a replaced file can't be given to its
		// replacement.
		held, err := os.Open(path)
		if err != nil {
			return err
		}
		t.Cleanup(func() { held.Close() })
		var st syscall.Stat_t
		if err := syscall.Stat(path, &st); err != nil {
			return err
		}
		rel, err := filepath.Rel(root, path)
		out[rel] = st
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// assertSettled checks a record after a sweep: every file and folder was made again or, for one a later
// sweep only refreshed, changed after mark; and its modified and accessed times are midnight. A new inode
// is how a file's birth time changes.
func assertSettled(t *testing.T, root string, before map[string]syscall.Stat_t, mark syscall.Timespec) {
	t.Helper()
	now := inodes(t, root)
	if len(now) != len(before) {
		t.Fatalf("%d files and folders, had %d", len(now), len(before))
	}
	for rel, st := range now {
		if st.Ino == before[rel].Ino {
			t.Errorf("%s is the same file as before the sweep", rel)
		}
		if st.Ctim.Nano() < mark.Nano() {
			t.Errorf("%s still has the change time of an earlier write", rel)
		}
		for name, at := range map[string]syscall.Timespec{"modified": st.Mtim, "accessed": st.Atim} {
			if at.Nsec != 0 || at.Sec%86400 != 0 {
				t.Errorf("%s %s %v, want midnight", rel, name, time.Unix(at.Unix()).UTC())
			}
		}
	}
}

// A link's folder, packet, preview, reply part and record were all made at the moment of the upload, and a
// takedown rewrites the record later. None of those times outlives the next day's sweep (#7208).
func TestSweepTakesTheTimeOfDayOffLinkRecords(t *testing.T) {
	made := time.Date(2026, 11, 24, 13, 5, 7, 0, time.UTC)
	s, id := openedStore(t, made)
	preview, packet, _, _ := loadVector(t)
	down, _, err := s.Put(packet, preview, made)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.PutReply(id, sealedReply(64), made); err != nil {
		t.Fatal(err)
	}
	if err := s.Takedown(down); err != nil {
		t.Fatal(err)
	}
	before := map[string]map[string]syscall.Stat_t{}
	for _, link := range []string{id, down} {
		before[link] = inodes(t, filepath.Join(s.dir, link))
	}
	mark := fsClockPasses(t)
	if _, err := s.Sweep(made.Add(11 * time.Hour)); err != nil { // the next UTC day
		t.Fatal(err)
	}
	for link, was := range before {
		assertSettled(t, filepath.Join(s.dir, link), was, mark)
	}
	f, err := s.Packet(id, made.Add(12*time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	got, err := io.ReadAll(f)
	if err != nil || string(got) != string(packet) {
		t.Fatal("the packet's bytes changed")
	}
	if err := s.Live(down, made); !errors.Is(err, ErrGone) {
		t.Fatalf("a taken-down link answers %v", err)
	}
}

// A write the process stopped in the middle of leaves a temporary file. The next sweep removes it.
func TestSweepRemovesAHalfWrittenFileFromASettledLink(t *testing.T) {
	made := time.Date(2026, 11, 24, 13, 0, 0, 0, time.UTC)
	s, id := openedStore(t, made)
	if _, err := s.Sweep(made.Add(24 * time.Hour)); err != nil {
		t.Fatal(err)
	}
	left := filepath.Join(s.dir, id, ".meta-123")
	if err := os.WriteFile(left, []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Sweep(made.Add(48 * time.Hour)); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(left); !os.IsNotExist(err) {
		t.Fatalf("the half-written file is still there: %v", err)
	}
}
