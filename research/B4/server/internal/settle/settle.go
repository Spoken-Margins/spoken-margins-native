// Package settle takes the time of day off a stored record's files (#7208).
//
// A file has four times. A program can set two of them, modified and accessed, to midnight of the day. The
// change time is set by the file system at every write, and the birth time when the file is made, so the
// only way to replace them is to make the file again later. Record does that from the daily sweep: after it,
// a record's files and folders say which day they were written and, for the rest, only when the sweep ran.
//
// A record is one folder of a store (a share link, a club or a reply box). It is made again whole when it
// holds a file or folder the last run did not see; otherwise only meta.json is written again, and the
// modified and accessed times are put back to their days. Nothing in the bytes changes. Between a write
// and the next sweep the file system still shows when the write happened.
//
// Record does not lock inside the process: the caller holds its store's lock, and Lock, which keeps another
// process (the owner's commands) from writing into a record while it is made again.
package settle

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	// <store>-settled/<id> lists what the last run made: each path of the record and its inode number. It
	// sits beside the store so a record holds only what its store put there.
	seenSuffix = "-settled"
	metaFile   = "meta.json"
	// A record being made again is built in .settle-<id>.new and then exchanged with it (swap). Where the
	// system can't exchange two folders, the old one moves to .settle-<id>.old first.
	prefix    = ".settle-"
	newSuffix = ".new"
	oldSuffix = ".old"
)

// Lock takes the store folder's lock and returns its release. It is not reentrant.
func Lock(storeDir string) (func(), error) {
	d, err := os.Open(storeDir)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(d.Fd()), syscall.LOCK_EX); err != nil {
		d.Close()
		return nil, err
	}
	// Closing the descriptor releases the lock.
	return func() { d.Close() }, nil
}

// Recover finishes or undoes a run that was cut off: a record that was moved aside and not replaced is put
// back, and every half-made or left-over copy is deleted. The caller holds Lock.
func Recover(storeDir string) error {
	entries, err := os.ReadDir(storeDir)
	if err != nil {
		return err
	}
	var errs []error
	// ".old" sorts after ".new", and the order does not matter: a record is restored only from ".old",
	// which was complete and served.
	for _, e := range entries {
		name, ok := strings.CutPrefix(e.Name(), prefix)
		if !ok {
			continue
		}
		path := filepath.Join(storeDir, e.Name())
		if id, old := strings.CutSuffix(name, oldSuffix); old {
			record := filepath.Join(storeDir, id)
			if _, err := os.Lstat(record); errors.Is(err, os.ErrNotExist) {
				errs = append(errs, os.Rename(path, record))
				continue
			}
		}
		errs = append(errs, os.RemoveAll(path))
	}
	return errors.Join(errs...)
}

type entry struct {
	rel  string // "." is the record folder
	dir  bool
	ino  uint64
	day  time.Time
	mode os.FileMode
}

func dayOf(t time.Time) time.Time {
	t = t.UTC()
	return time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, time.UTC)
}

// list walks the record, parents before children. Half-written temporary files (dot names) are left out.
func list(record string) ([]entry, error) {
	var out []entry
	err := filepath.WalkDir(record, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(record, path)
		if err != nil {
			return err
		}
		if rel != "." && strings.HasPrefix(d.Name(), ".") {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		if !info.IsDir() && !info.Mode().IsRegular() {
			return errors.New("settle: not a plain file or folder")
		}
		sys, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			return errors.New("settle: no inode number")
		}
		out = append(out, entry{rel: rel, dir: info.IsDir(), ino: uint64(sys.Ino), day: dayOf(info.ModTime()), mode: info.Mode().Perm()})
		return nil
	})
	return out, err
}

func seenPath(storeDir, id string) string { return filepath.Join(storeDir+seenSuffix, id) }

// Prune drops the lists of records the store no longer has.
func Prune(storeDir string) error {
	entries, err := os.ReadDir(storeDir + seenSuffix)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var errs []error
	for _, e := range entries {
		if _, err := os.Lstat(filepath.Join(storeDir, e.Name())); errors.Is(err, os.ErrNotExist) {
			errs = append(errs, os.Remove(seenPath(storeDir, e.Name())))
		}
	}
	return errors.Join(errs...)
}

func seen(list string, entries []entry) bool {
	data, err := os.ReadFile(list)
	if err != nil {
		return false
	}
	var known map[string]uint64
	if json.Unmarshal(data, &known) != nil {
		return false
	}
	for _, e := range entries {
		// meta.json is written again on every run, so it is never a reason to make the record again.
		if e.rel != metaFile && known[e.rel] != e.ino {
			return false
		}
	}
	return true
}

// Record settles the record storeDir/id. today is the day of the sweep: a record holding a file written
// today is not marked as seen, so the next day's run makes it again and this run's time is replaced too.
func Record(storeDir, id string, today time.Time) error {
	record := filepath.Join(storeDir, id)
	entries, err := list(record)
	if err != nil {
		return err
	}
	if seen(seenPath(storeDir, id), entries) {
		return refresh(record, entries)
	}
	return rebuild(storeDir, id, entries, dayOf(today))
}

// removeTemps deletes the half-written files a stopped process left, which would keep the time of that write
// for as long as the record lasts. No writer is at work: the caller holds both locks.
func removeTemps(record string) error {
	return filepath.WalkDir(record, func(path string, d fs.DirEntry, err error) error {
		if err != nil || path == record || d.IsDir() || !strings.HasPrefix(d.Name(), ".") {
			return err
		}
		return os.Remove(path)
	})
}

// refresh gives meta.json a new inode and puts every modified and accessed time back to its day.
func refresh(record string, entries []entry) error {
	if err := removeTemps(record); err != nil {
		return err
	}
	for _, e := range entries {
		if e.rel != metaFile {
			continue
		}
		tmp := filepath.Join(record, ".meta-settle")
		os.Remove(tmp)
		defer os.Remove(tmp)
		if err := copyFile(tmp, filepath.Join(record, metaFile), e.mode); err != nil {
			return err
		}
		if err := os.Rename(tmp, filepath.Join(record, metaFile)); err != nil {
			return err
		}
		if err := syncDir(record); err != nil {
			return err
		}
	}
	return setDays(record, entries)
}

func rebuild(storeDir, id string, entries []entry, today time.Time) error {
	record := filepath.Join(storeDir, id)
	next := filepath.Join(storeDir, prefix+id+newSuffix)
	old := filepath.Join(storeDir, prefix+id+oldSuffix)
	for _, path := range []string{next, old} {
		if err := os.RemoveAll(path); err != nil {
			return err
		}
	}
	defer os.RemoveAll(next)
	known := map[string]uint64{}
	var newest time.Time
	for _, e := range entries {
		dst, src := filepath.Join(next, e.rel), filepath.Join(record, e.rel)
		if e.dir {
			if err := os.Mkdir(dst, e.mode); err != nil {
				return err
			}
		} else if err := copyFile(dst, src, e.mode); err != nil {
			return err
		}
		info, err := os.Lstat(dst)
		if err != nil {
			return err
		}
		sys, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			return errors.New("settle: no inode number")
		}
		known[e.rel] = uint64(sys.Ino)
		if e.rel != "." && e.rel != metaFile && e.day.After(newest) {
			newest = e.day
		}
	}
	for _, e := range entries {
		if e.dir {
			if err := syncDir(filepath.Join(next, e.rel)); err != nil {
				return err
			}
		}
	}
	if err := setDays(next, entries); err != nil {
		return err
	}
	replaced, err := swap(next, record, old)
	if err != nil {
		return err
	}
	if err := syncDir(storeDir); err != nil {
		return err
	}
	if err := os.RemoveAll(replaced); err != nil {
		return err
	}
	if err := note(storeDir, id, known, newest.Before(today), today); err != nil {
		return err
	}
	// The store folder's own times follow its last change.
	return setDay(storeDir, today)
}

// note writes what the run made, or forgets the record so the next run makes it again.
func note(storeDir, id string, known map[string]uint64, keep bool, today time.Time) error {
	list := seenPath(storeDir, id)
	if err := os.Remove(list); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if !keep {
		return nil
	}
	if err := os.MkdirAll(storeDir+seenSuffix, 0o700); err != nil {
		return err
	}
	data, err := json.Marshal(known)
	if err != nil {
		return err
	}
	if err := writeSynced(list, bytes.NewReader(data), 0o600); err != nil {
		return err
	}
	if err := setDay(list, today); err != nil {
		return err
	}
	return setDay(storeDir+seenSuffix, today)
}

// setDays goes children first, so a folder's time is set after everything in it.
func setDays(record string, entries []entry) error {
	for i := len(entries) - 1; i >= 0; i-- {
		if err := setDay(filepath.Join(record, entries[i].rel), entries[i].day); err != nil {
			return err
		}
	}
	return nil
}

// setDay sets the modified and accessed times to midnight. Doing so also replaces the change time.
func setDay(path string, day time.Time) error {
	return os.Chtimes(path, day, day)
}

func copyFile(dst, src string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	return writeSynced(dst, in, mode)
}

func writeSynced(dst string, from io.Reader, mode os.FileMode) error {
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, from)
	if err == nil {
		err = out.Sync()
	}
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	return err
}

func syncDir(path string) error {
	d, err := os.Open(path)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}
