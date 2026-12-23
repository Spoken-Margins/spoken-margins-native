package relay

import (
	"context"
	"io"
	"mime"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// Range reads for the quote finder (#6376, internal/quote). The same client
// as Fetch, so the SSRF rules above (the checked dialer, the port and address
// rules, every redirect hop re-checked, no proxy, no cookie jar, no
// Referer) hold for audio too. What differs: a Range header, audio types
// only, a byte cap per read set by the caller, and a longer timeout of its
// own. The bytes are never passed back to a browser: the API answers only a
// time. Nothing here is logged and nothing is written to disk.

const (
	// DefaultAudioTimeout bounds one range read, redirects included.
	DefaultAudioTimeout = 20 * time.Second
	// MaxRangeBytes caps any single range read whatever the caller asks.
	MaxRangeBytes = 4 << 20

	audioAccept = "audio/mpeg, audio/*;q=0.9, application/octet-stream;q=0.5"
)

var (
	ErrRangeRefused        = &Error{http.StatusBadGateway, "range_refused"}
	ErrRangeNotSatisfiable = &Error{http.StatusBadGateway, "range_not_satisfiable"}
)

// audioTypes: any audio/*, and application/octet-stream, which some podcast
// hosts (plain S3 buckets among them) send for MP3. Octet-stream is safe
// here because the body never leaves the server and is used only if it
// parses as MPEG audio frames (internal/quote); anything else is refused
// there as unplaceable.
func audioType(media string) bool {
	return strings.HasPrefix(media, "audio/") || media == "application/octet-stream"
}

// RangeResult is one range read.
type RangeResult struct {
	Body []byte
	// FinalURL is where the last redirect landed; every hop was checked.
	FinalURL string
	// TotalSize is the whole file's size from Content-Range, or -1.
	TotalSize   int64
	ContentType string
}

func (r *Relay) rangeClient() *http.Client {
	r.init()
	r.audioOnce.Do(func() {
		// The relay's own transport (its dial is the SSRF guard) and redirect
		// check, with a timeout of its own so the text relay's 10 s is unchanged.
		r.audioClient = &http.Client{Transport: r.client.Transport, CheckRedirect: r.client.CheckRedirect, Timeout: DefaultAudioTimeout}
	})
	return r.audioClient
}

// FetchRange reads length bytes from start of an audio file under every rule
// above. A server that ignores Range is accepted only for a read from 0 (the
// body is then cut at length); otherwise the read is refused, since bytes
// from the wrong place would give a wrong time. Errors are always *Error.
func (r *Relay) FetchRange(ctx context.Context, raw string, start, length int64) (*RangeResult, error) {
	u, err := r.Parse(raw)
	if err != nil {
		return nil, err
	}
	if start < 0 || length <= 0 {
		return nil, ErrBadURL
	}
	length = min(length, MaxRangeBytes)
	client := r.rangeClient()
	ctx, cancel := context.WithTimeout(ctx, DefaultAudioTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, ErrBadURL
	}
	req.Header.Set("User-Agent", UserAgent)
	req.Header.Set("Accept", audioAccept)
	req.Header.Set("Accept-Encoding", "identity")
	req.Header.Set("Range", "bytes="+strconv.FormatInt(start, 10)+"-"+strconv.FormatInt(start+length-1, 10))
	resp, err := client.Do(req)
	if err != nil {
		return nil, classify(ctx, err)
	}
	defer resp.Body.Close()
	total := int64(-1)
	switch resp.StatusCode {
	case http.StatusPartialContent:
		first, size, ok := parseContentRange(resp.Header.Get("Content-Range"))
		if !ok || first != start {
			return nil, ErrRangeRefused
		}
		total = size
	case http.StatusOK:
		if start != 0 {
			return nil, ErrRangeRefused
		}
		total = resp.ContentLength
	case http.StatusRequestedRangeNotSatisfiable:
		return nil, ErrRangeNotSatisfiable
	default:
		return nil, ErrUpstreamStatus
	}
	media, _, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if err != nil || !audioType(media) {
		return nil, ErrTypeRefused
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, length))
	if err != nil {
		return nil, classify(ctx, err)
	}
	final := u.String()
	if resp.Request != nil && resp.Request.URL != nil {
		final = resp.Request.URL.String()
	}
	return &RangeResult{Body: body, FinalURL: final, TotalSize: total, ContentType: media}, nil
}

// parseContentRange reads "bytes first-last/size"; size is -1 for "*".
func parseContentRange(s string) (first, size int64, ok bool) {
	rest, found := strings.CutPrefix(s, "bytes ")
	if !found {
		return 0, 0, false
	}
	span, sizeText, found := strings.Cut(rest, "/")
	if !found {
		return 0, 0, false
	}
	firstText, _, found := strings.Cut(span, "-")
	if !found {
		return 0, 0, false
	}
	first, err := strconv.ParseInt(firstText, 10, 64)
	if err != nil || first < 0 {
		return 0, 0, false
	}
	size = -1
	if sizeText != "*" {
		if size, err = strconv.ParseInt(sizeText, 10, 64); err != nil || size < 0 {
			return 0, 0, false
		}
	}
	return first, size, true
}
