package api

import (
	"net/http"
	"time"
)

// Packet downloads (a share link's packet, a club or reply-box post, replies included) leave at the
// receiver's pace. The connection's 30 s WriteTimeout cut a 20 MiB one off below about 5.6 Mbit/s, while the
// app waits 300 s for it (ShareLinkOpening.swift), so every retry failed the same way. Uploads are paced in
// upload_spool.go.
//
// The write deadline grows with the bytes sent: the grace, plus one second for every defaultDownloadFloor
// bytes, never past the ceiling. A receiver that keeps up with the floor finishes; one that stalls or
// trickles is cut off soon after it falls behind. Only the write deadline is moved: net/http clears the read
// deadline once a request with no body has been read.
const (
	defaultDownloadGrace = 30 * time.Second
	defaultDownloadFloor = 64 << 10 // bytes a second, about 0.5 Mbit/s
	// defaultDownloadCeiling is past the grace plus 20 MiB at the floor (350 s) and past the app's 300 s.
	defaultDownloadCeiling = 6 * time.Minute
)

// pacedDownload wraps w so that each write of a packet or post moves the write deadline. Call it once the
// request has passed its checks, so a refusal keeps the server's own limit.
func (s *Server) pacedDownload(w http.ResponseWriter) http.ResponseWriter {
	grace, floor, ceiling := s.DownloadGrace, s.DownloadFloor, s.DownloadCeiling
	if grace <= 0 {
		grace = defaultDownloadGrace
	}
	if floor <= 0 {
		floor = defaultDownloadFloor
	}
	if ceiling <= 0 {
		ceiling = defaultDownloadCeiling
	}
	now := time.Now()
	p := &pacedWriter{ResponseWriter: w, rc: http.NewResponseController(w), from: now.Add(grace), end: now.Add(ceiling), floor: floor}
	p.extend(0)
	return p
}

type pacedWriter struct {
	http.ResponseWriter
	rc    *http.ResponseController
	from  time.Time // the deadline before any byte has been paid for
	end   time.Time
	floor int64
	sent  int64
}

// extend allows for n more bytes. It is called before they are written, so the write that carries them has
// its own time.
func (p *pacedWriter) extend(n int) {
	p.sent += int64(n)
	next := p.from.Add(time.Duration(p.sent * int64(time.Second) / p.floor))
	if next.After(p.end) {
		next = p.end
	}
	// A writer that can't take deadlines (a test's recorder) has none to move.
	_ = p.rc.SetWriteDeadline(next)
}

func (p *pacedWriter) Write(b []byte) (int, error) {
	p.extend(len(b))
	return p.ResponseWriter.Write(b)
}

// Unwrap lets http.ResponseController reach the connection through this writer.
func (p *pacedWriter) Unwrap() http.ResponseWriter { return p.ResponseWriter }
