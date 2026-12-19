package api

import (
	"io"
	"log"
	"net/http"
	"time"
)

// Timeouts are the http.Server's own limits, for every route. Header and Idle stay short whatever a route
// carries, so a client that sends its headers slowly, or holds an idle connection, is still cut off soon.
type Timeouts struct {
	Header, Read, Write, Idle time.Duration
}

// DefaultTimeouts are smserver's.
var DefaultTimeouts = Timeouts{Header: 10 * time.Second, Read: 30 * time.Second, Write: 30 * time.Second, Idle: 60 * time.Second}

// NewHTTPServer is the http.Server smserver runs, built in one place so a test can run the same one with its
// timeouts scaled down.
func NewHTTPServer(addr string, h http.Handler, t Timeouts) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           h,
		ReadHeaderTimeout: t.Header,
		ReadTimeout:       t.Read,
		WriteTimeout:      t.Write,
		IdleTimeout:       t.Idle,
		MaxHeaderBytes:    16 << 10,
		// The standard library's own error log can include peer addresses.
		ErrorLog: log.New(io.Discard, "", 0),
	}
}

// Pacing for the routes that move a packet or a post of up to 20 MiB: a share link's packet each way and a
// club or reply-box post each way. The server-wide 30 s cut a 20 MiB packet off below about 5.6 Mbit/s,
// while the app waits 300 s for a packet download and 180 s for a link upload, sized for about 170 s at
// 1 Mbit/s (ShareLinkOpening.swift, BridgePublicTransport.swift).
//
// The deadline grows with the bytes moved instead of being one long fixed time: a client gets the grace
// time, plus one second for every TransferFloor bytes it has sent or taken, up to TransferMax in all. A
// client that keeps up with the floor (about 0.5 Mbit/s by default) finishes; one that stalls or trickles
// is cut off soon after it falls behind, as before.
const (
	DefaultTransferGrace = 30 * time.Second
	DefaultTransferFloor = 64 << 10 // bytes a second, about 0.5 Mbit/s
	// DefaultTransferMax covers 20 MiB at the floor (320 s) plus the grace, and is above the app's 300 s.
	DefaultTransferMax = 6 * time.Minute
)

// pace keeps one transfer's read and write deadlines moving with its bytes.
type pace struct {
	rc    *http.ResponseController
	start time.Time
	end   time.Time
	grace time.Duration
	floor int64
	moved int64
}

// pace starts the deadline for one packet or post transfer: the grace from now, then more as bytes move.
// It sets both deadlines each time, so a slow upload's answer can still be written and a slow download's
// connection is not read as closed at the server-wide read limit.
func (s *Server) pace(w http.ResponseWriter) *pace {
	grace, floor, limit := s.TransferGrace, s.TransferFloor, s.TransferMax
	if grace <= 0 {
		grace = DefaultTransferGrace
	}
	if floor <= 0 {
		floor = DefaultTransferFloor
	}
	if limit <= 0 {
		limit = DefaultTransferMax
	}
	now := time.Now()
	p := &pace{rc: http.NewResponseController(w), start: now, end: now.Add(limit), grace: grace, floor: floor}
	p.add(0)
	return p
}

func (p *pace) add(n int) {
	p.moved += int64(n)
	d := p.start.Add(p.grace + time.Duration(p.moved*int64(time.Second)/p.floor))
	if d.After(p.end) {
		d = p.end
	}
	// A writer that can't take deadlines (a test recorder) keeps the server's own; nothing else to do.
	_ = p.rc.SetReadDeadline(d)
	_ = p.rc.SetWriteDeadline(d)
}

// pacedBody is a request body whose reads move the deadline.
type pacedBody struct {
	io.ReadCloser
	p *pace
}

func (b pacedBody) Read(buf []byte) (int, error) {
	n, err := b.ReadCloser.Read(buf)
	if n > 0 {
		b.p.add(n)
	}
	return n, err
}

// pacedBody wraps r.Body for an upload of a packet or post. Call it once the request has passed the checks
// that need no body, so a refused request never gets more than the server's own limits.
func (s *Server) pacedBody(w http.ResponseWriter, r *http.Request) {
	r.Body = pacedBody{ReadCloser: r.Body, p: s.pace(w)}
}

// pacedWriter is a response whose writes move the deadline.
type pacedWriter struct {
	http.ResponseWriter
	p *pace
}

func (w pacedWriter) Write(b []byte) (int, error) {
	n, err := w.ResponseWriter.Write(b)
	if n > 0 {
		w.p.add(n)
	}
	return n, err
}

// Unwrap lets http.ResponseController reach the connection through this writer.
func (w pacedWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }

// pacedWriter wraps w for a download of a packet or post.
func (s *Server) pacedWriter(w http.ResponseWriter) http.ResponseWriter {
	return pacedWriter{ResponseWriter: w, p: s.pace(w)}
}
