//go:build linux

package clubs

import (
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"syscall"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/links"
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

// A post, the first use of a day and a reply leave exact change and birth times until the sweep (#7208).
func TestSweepTakesTheTimeOfDayOffClubsAndReplyBoxes(t *testing.T) {
	s := open(t)
	made1 := time.Date(2026, 11, 24, 13, 5, 7, 0, time.UTC)
	c := newClub(1)
	if _, err := s.Create(c.id, c.readHash, c.postHash, sealed(links.PartClubHeader, 64, "header"), made1); err != nil {
		t.Fatal(err)
	}
	post := sealed(links.PartPacket, 100, "one")
	seq, err := s.Post(c.id, c.post, post, made1.Add(time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	box := newClub(2)
	link := "0123456789abcdef0123456789abcdef"
	if err := s.CreateReply(box.id, box.readHash, box.postHash, link, made1.Add(48*time.Hour), made1); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Post(box.id, box.post, answer(100, "two"), made1.Add(time.Hour)); err != nil {
		t.Fatal(err)
	}

	before := map[string]map[string]syscall.Stat_t{c.id: inodes(t, s.path(c.id)), box.id: inodes(t, s.path(box.id))}
	mark := fsClockPasses(t)
	next := made1.Add(11 * time.Hour) // the next UTC day
	if _, err := s.Sweep(next); err != nil {
		t.Fatal(err)
	}
	for id, was := range before {
		assertSettled(t, s.path(id), was, mark)
	}
	if got := item(t, s, c, seq); string(got) != string(post) {
		t.Fatal("the post's bytes changed")
	}

	// The next sweep writes meta.json again, for the reads since, and leaves the posts where they are.
	if _, err := s.List(c.id, c.read, 0, next.Add(24*time.Hour)); err != nil {
		t.Fatal(err)
	}
	was := inodes(t, s.path(c.id))
	mark = fsClockPasses(t)
	if _, err := s.Sweep(next.Add(48 * time.Hour)); err != nil {
		t.Fatal(err)
	}
	now := inodes(t, s.path(c.id))
	name := filepath.Join("posts", strconv.Itoa(seq))
	if now["meta.json"].Ino == was["meta.json"].Ino {
		t.Error("meta.json still has the birth time of the last read")
	}
	if now[name].Ino != was[name].Ino {
		t.Error("an unchanged post was copied again")
	}
	for rel, st := range now {
		if st.Ctim.Nano() < mark.Nano() {
			t.Errorf("%s still has an earlier change time", rel)
		}
	}
}

// A sweep on the day of a write replaces the time of the write, and the next day's replaces its own.
func TestARecordWrittenTodayIsMadeAgainTomorrow(t *testing.T) {
	s := open(t)
	at := time.Date(2026, 11, 24, 13, 0, 0, 0, time.UTC)
	c := newClub(1)
	if _, err := s.Create(c.id, c.readHash, c.postHash, sealed(links.PartClubHeader, 64, "header"), at); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Post(c.id, c.post, sealed(links.PartPacket, 100, "one"), at); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Sweep(at.Add(time.Hour)); err != nil {
		t.Fatal(err)
	}
	was := inodes(t, s.path(c.id))
	mark := fsClockPasses(t)
	if _, err := s.Sweep(at.Add(24 * time.Hour)); err != nil {
		t.Fatal(err)
	}
	assertSettled(t, s.path(c.id), was, mark)
}

// A run cut off between its two renames is undone when the store opens, and nothing of it is left.
func TestOpeningTheStorePutsBackARecordAnInterruptedRunMovedAside(t *testing.T) {
	s := open(t)
	c := newClub(1)
	made(t, s, c)
	old, next := filepath.Join(s.dir, ".settle-"+c.id+".old"), filepath.Join(s.dir, ".settle-"+c.id+".new")
	if err := os.Rename(s.path(c.id), old); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(next, 0o700); err != nil {
		t.Fatal(err)
	}
	again, err := OpenStore(s.dir)
	if err != nil {
		t.Fatal(err)
	}
	if got := item(t, again, c, 0); string(got) != string(sealed(links.PartClubHeader, 64, "header")) {
		t.Fatal("the club did not come back")
	}
	for _, path := range []string{old, next} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Errorf("%s is left over", filepath.Base(path))
		}
	}
}
