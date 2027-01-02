package api

import (
	"errors"
	"io"
	"net/http"
	"os"
	"time"

	"spokenmargins.dev/bridge/internal/fairslots"
)

// Packet uploads (share links and club posts, replies included) arrive at the sender's pace. On a weak signal
// a 3 MB voice reply takes most of a minute (#6537), so two things that used to hold for the whole upload
// don't any more:
//
//   - The connection's 30 s ReadTimeout and WriteTimeout. While bytes keep arriving the read deadline moves
//     on, UploadIdle past the last byte, up to UploadCeiling after the upload began; the write deadline is
//     moved past that ceiling so the answer can still be sent. A body that stops for UploadIdle, or is still
//     arriving at the ceiling, is cut off as before, and so is one that has averaged under
//     uploadMinBytesPerSec once UploadIdle has passed, so a trickle can't keep a spool slot to the ceiling.
//   - The one buffered-packet slot (linkSlots) that keeps the service inside its 128 MB memory limit. The
//     body is first copied to an unlinked file in SpoolDir under one of spoolSlotCount slots; only then is the
//     memory slot taken, for the moment it takes to read the file back and store it. A slow upload now holds
//     a spool slot and a little disk, never the slot every other packet upload needs.
const (
	defaultUploadIdle    = 30 * time.Second
	defaultUploadCeiling = 3 * time.Minute
	// uploadWriteGrace is how long after the ceiling the answer may still take to write.
	uploadWriteGrace = 30 * time.Second
	// spoolSlotCount bounds the packets being received at once, so at most this many files of up to
	// 20 MB sit in SpoolDir (and in the page cache the service's memory limit counts until written back).
	// spoolSlotsKnown of them are kept for a sender with a permit or a box's post proof. One network may hold
	// spoolSlotsPerNetwork while the pool is quiet, and gets no second one once it is half full (fairslots).
	spoolSlotCount       = 16
	spoolSlotsKnown      = 4
	spoolSlotsPerNetwork = 4
	spoolSlotsPerWide    = 6
	// uploadMinBytesPerSec is the slowest average an upload may keep after its first UploadIdle: 32 kbit/s,
	// a sixteenth of the 0.5 Mbit/s weak signal #6537 was about.
	uploadMinBytesPerSec = 4 << 10
	// linkSlotWait is how long a fully received packet waits for the memory slot: another packet in it is
	// being read from disk and stored, which takes milliseconds, not the sender's upload time.
	linkSlotWait = 10 * time.Second
)

func (s *Server) uploadIdle() time.Duration {
	if s.UploadIdle > 0 {
		return s.UploadIdle
	}
	return defaultUploadIdle
}

func (s *Server) uploadCeiling() time.Duration {
	if s.UploadCeiling > 0 {
		return s.UploadCeiling
	}
	return defaultUploadCeiling
}

// spoolUpload receives r's body, at most limit bytes, into an unlinked file in SpoolDir and points r.Body at
// it. On false it has already answered: 503 busy when there is no spool slot for from, 413 too_large past
// limit, 400 bad_request for a body that broke off or stalled. busy is called before every 503, so a request
// the server couldn't take costs its sender nothing. On true the caller must call release when done.
func (s *Server) spoolUpload(w http.ResponseWriter, r *http.Request, limit int64, from fairslots.Client, busy func()) (release func(), ok bool) {
	free, ok := s.spoolSlots.Try(from)
	if !ok {
		busy()
		fail(w, http.StatusServiceUnavailable, "busy")
		return nil, false
	}
	f, err := os.CreateTemp(s.SpoolDir, "upload-*")
	if err != nil {
		free()
		busy()
		fail(w, http.StatusServiceUnavailable, "busy")
		return nil, false
	}
	// Unlinked at once: the bytes go when the file is closed, or with the process, and nothing is left
	// behind in SpoolDir.
	os.Remove(f.Name())
	release = func() {
		f.Close()
		free()
	}
	body := http.MaxBytesReader(w, r.Body, limit)
	disk := &spoolWriter{f: f}
	if _, err := io.Copy(disk, s.keepReading(w, body)); err != nil {
		release()
		var large *http.MaxBytesError
		switch {
		case errors.As(err, &large):
			fail(w, http.StatusRequestEntityTooLarge, "too_large")
		case disk.err != nil:
			// Our disk, not the sender's body: worth trying again.
			busy()
			fail(w, http.StatusServiceUnavailable, "busy")
		default:
			fail(w, http.StatusBadRequest, "bad_request")
		}
		return nil, false
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		release()
		busy()
		fail(w, http.StatusServiceUnavailable, "busy")
		return nil, false
	}
	r.Body = f
	return release, true
}

// spoolWriter remembers a failed write, so a full disk is told from a body that broke off.
type spoolWriter struct {
	f   *os.File
	err error
}

func (w *spoolWriter) Write(p []byte) (int, error) {
	n, err := w.f.Write(p)
	if err != nil {
		w.err = err
	}
	return n, err
}

// errUploadTooSlow cuts off an upload averaging under uploadMinBytesPerSec.
var errUploadTooSlow = errors.New("upload too slow")

// keepReading wraps body so each read that brings bytes moves the connection's read deadline to UploadIdle
// from now, never past UploadCeiling from the start, and moves the write deadline past that ceiling. Where
// the connection can't take deadlines (a test's recorder), body is read as it is.
func (s *Server) keepReading(w http.ResponseWriter, body io.Reader) io.Reader {
	rc := http.NewResponseController(w)
	start := time.Now()
	end := start.Add(s.uploadCeiling())
	if rc.SetWriteDeadline(end.Add(uploadWriteGrace)) != nil {
		return body
	}
	k := &deadlineReader{body: body, rc: rc, idle: s.uploadIdle(), start: start, end: end}
	k.extend()
	return k
}

type deadlineReader struct {
	body  io.Reader
	rc    *http.ResponseController
	idle  time.Duration
	start time.Time
	end   time.Time
	read  int64
}

func (d *deadlineReader) extend() {
	next := time.Now().Add(d.idle)
	if next.After(d.end) {
		next = d.end
	}
	d.rc.SetReadDeadline(next)
}

func (d *deadlineReader) Read(p []byte) (int, error) {
	n, err := d.body.Read(p)
	d.read += int64(n)
	if elapsed := time.Since(d.start); elapsed > d.idle && float64(d.read) < uploadMinBytesPerSec*elapsed.Seconds() {
		return n, errUploadTooSlow
	}
	if n > 0 {
		d.extend()
	}
	return n, err
}

// takeLinkSlot takes the one buffered-packet slot for a packet already received, waiting up to linkSlotWait
// while another is stored. On false it has answered 503 busy, after calling busy, or the client has gone.
func (s *Server) takeLinkSlot(w http.ResponseWriter, r *http.Request, busy func()) (release func(), ok bool) {
	timer := time.NewTimer(linkSlotWait)
	defer timer.Stop()
	select {
	case s.linkSlots <- struct{}{}:
		return func() { <-s.linkSlots }, true
	case <-timer.C:
		busy()
		fail(w, http.StatusServiceUnavailable, "busy")
	case <-r.Context().Done():
	}
	return nil, false
}
