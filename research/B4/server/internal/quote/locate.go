package quote

import (
	"context"
	"errors"
	"net/url"
)

// Locating a quote in the listener's copy for the web listener (#6376,
// docs/quote-links.md). The browser plays the episode itself and sends the
// final, post-redirect audio address it is playing; the server range-reads
// about a minute of that copy around the AI's guess, transcribes it on this
// box, and runs Find. It keeps nothing: the audio, the words, the address
// and the quote live in this request's memory only, and nothing here logs.

// Range is one range read of the audio file.
type Range struct {
	Body     []byte
	FinalURL string
	// TotalSize is the file's size, or -1 when the host didn't say.
	TotalSize int64
}

// ReadRange reads length bytes from start. It returns ErrPastEnd when start
// is past the end of the file. The API's reader is the relay's FetchRange,
// so every read goes through its SSRF guard.
type ReadRange func(ctx context.Context, url string, start, length int64) (Range, error)

// ErrPastEnd is what a ReadRange returns for a range past the file's end.
var ErrPastEnd = errors.New("quote: range past the end")

// Transcriber turns MP3 bytes into words timed from the start of those bytes.
type Transcriber interface {
	Transcribe(ctx context.Context, audio []byte) ([]Word, error)
}

// Request is what the web listener sends.
type Request struct {
	URL        string
	Quote      string
	AtMs       int64
	DurationMs int64
}

// Reasons a quote is not placed, as the API answers them.
const (
	ReasonNotHeard    = "notHeard"
	ReasonAmbiguous   = "ambiguous"
	ReasonUnplaceable = "unplaceable"
	ReasonTooShort    = "tooShort"
	ReasonBusy        = "busy"
)

// Answer is placed at StartMs, or not placed for Reason.
type Answer struct {
	Placed  bool
	StartMs int64
	Reason  string
	// AudioURL is the copy StartMs is a time in: the final address the reads
	// landed on after the host's redirects. A browser that asked with an
	// address it couldn't follow itself (a tracker hop with no CORS) plays
	// another copy, perhaps with other dynamic ads, until it moves to this one.
	// Set only when placed.
	AudioURL string
}

// PlayableAddress is raw when a web page may play it: an absolute https
// address with a host and no user info. Anything else is "".
func PlayableAddress(raw string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || u.Opaque != "" {
		return ""
	}
	return u.String()
}

const (
	DefaultMaxBytes   = 4 << 20
	DefaultMaxAudioMs = 4 * 60_000

	prefixBytes = 64 << 10
	// Longer than any two MP3 frames, which finding one takes.
	twoFrames     = 4 << 10
	afterTagBytes = 16 << 10
	leadMs        = 15_000
	firstWindowMs = 60_000
	// The first window is heard in two parts, and the second only when the
	// first didn't have the quote. 30 s is the length whisper works in, so a
	// good guess is answered in half the time.
	firstPartMs = 30_000
	// The wider read, ±2 minutes around the guess: 105 s more before the
	// first window and 75 s more after it.
	widerBeforeMs = 105_000
	widerAfterMs  = 75_000
)

// Locator places quotes. Read and Transcriber are required.
type Locator struct {
	Read        ReadRange
	Transcriber Transcriber
	// Spend reserves ms of audio from the daily allowance just before it is
	// transcribed; false means there is none left, and the answer is busy.
	// Nil allows everything.
	Spend func(ms int64) bool
	// MaxBytes caps every byte read for one request; MaxAudioMs caps the
	// audio transcribed for one. Zero means the defaults above.
	MaxBytes   int64
	MaxAudioMs int64
}

var (
	errUnplaceable = errors.New("quote: unplaceable")
	errBusy        = errors.New("quote: busy")
)

// Locate answers where req.Quote starts in the copy at req.URL. An error is a
// read or transcription failure; every other outcome is an Answer.
func (l *Locator) Locate(ctx context.Context, req Request) (Answer, error) {
	if len(Tokens(req.Quote)) < MinQuoteTokens {
		return Answer{Reason: ReasonTooShort}, nil
	}
	maxBytes, maxAudioMs := l.MaxBytes, l.MaxAudioMs
	if maxBytes <= 0 {
		maxBytes = DefaultMaxBytes
	}
	if maxAudioMs <= 0 {
		maxAudioMs = DefaultMaxAudioMs
	}
	run := &listening{l: l, maxBytes: maxBytes}
	layout, err := run.layout(ctx, req.URL)
	if err != nil {
		return run.answer(err)
	}
	run.end = run.total
	if run.end <= 0 && req.DurationMs > 0 {
		run.end = layout.ByteAt(req.DurationMs)
	}
	budgetMs := min(maxAudioMs, (maxBytes-run.read)*8000/int64(layout.Header.Bitrate))

	startMs := max(0, req.AtMs-leadMs)
	lengthMs := min(int64(firstWindowMs), budgetMs)
	partMs := min(int64(firstPartMs), lengthMs)
	heard, err := run.listen(ctx, layout, startMs, partMs)
	if err != nil {
		return run.answer(err)
	}
	outcome := Find(req.Quote, heard)
	if outcome.Kind == NotHeard {
		rest, err := run.listen(ctx, layout, startMs+partMs, lengthMs-partMs)
		if err != nil {
			return run.answer(err)
		}
		heard = append(heard, rest...)
		outcome = Find(req.Quote, heard)
	}
	if outcome.Kind == NotHeard {
		rest := budgetMs - lengthMs
		before := min(int64(widerBeforeMs), rest*widerBeforeMs/(widerBeforeMs+widerAfterMs))
		after := min(int64(widerAfterMs), rest-before)
		beforeStart := max(0, startMs-before)
		earlier, err := run.listen(ctx, layout, beforeStart, startMs-beforeStart)
		if err != nil {
			return run.answer(err)
		}
		later, err := run.listen(ctx, layout, startMs+lengthMs, after)
		if err != nil {
			return run.answer(err)
		}
		// One list in time order, so a quote across a window's edge is found.
		all := append(append(earlier, heard...), later...)
		outcome = Find(req.Quote, all)
	}
	switch outcome.Kind {
	case Found:
		return Answer{Placed: true, StartMs: int64(outcome.StartMs), AudioURL: run.url}, nil
	case Ambiguous:
		return Answer{Reason: ReasonAmbiguous}, nil
	case TooShort:
		return Answer{Reason: ReasonTooShort}, nil
	default:
		return Answer{Reason: ReasonNotHeard}, nil
	}
}

// listening is one request's reads: the pinned address and the bytes read.
type listening struct {
	l        *Locator
	url      string
	maxBytes int64
	read     int64
	total    int64
	end      int64
}

func (run *listening) answer(err error) (Answer, error) {
	switch {
	case errors.Is(err, errUnplaceable):
		return Answer{Reason: ReasonUnplaceable}, nil
	case errors.Is(err, errBusy):
		return Answer{Reason: ReasonBusy}, nil
	}
	return Answer{}, err
}

func (run *listening) get(ctx context.Context, start, length int64) ([]byte, error) {
	length = min(length, run.maxBytes-run.read)
	if length <= 0 {
		return nil, nil
	}
	r, err := run.l.Read(ctx, run.url, start, length)
	if err != nil {
		return nil, err
	}
	if int64(len(r.Body)) > length {
		r.Body = r.Body[:length]
	}
	run.read += int64(len(r.Body))
	// Later reads go straight to the copy the first one landed on.
	run.url = r.FinalURL
	if r.TotalSize > 0 {
		run.total = r.TotalSize
	}
	return r.Body, nil
}

// layout reads the start of the file: the ID3 tag's size and the first frame.
func (run *listening) layout(ctx context.Context, url string) (Layout, error) {
	run.url = url
	prefix, err := run.get(ctx, 0, prefixBytes)
	if err != nil {
		if errors.Is(err, ErrPastEnd) {
			return Layout{}, errUnplaceable
		}
		return Layout{}, err
	}
	tagEnd := ID3End(prefix)
	base := int64(0)
	// A tag with big pictures: read just past it rather than all of it.
	if tagEnd+4096 > int64(len(prefix)) && len(prefix) == prefixBytes {
		if prefix, err = run.get(ctx, tagEnd, afterTagBytes); err != nil {
			if errors.Is(err, ErrPastEnd) {
				return Layout{}, errUnplaceable
			}
			return Layout{}, err
		}
		base = tagEnd
	}
	layout, err := ParseLayout(prefix, base, tagEnd)
	if err != nil {
		return Layout{}, errUnplaceable
	}
	return layout, nil
}

// listen reads and transcribes lengthMs of audio from startMs, and returns
// the words with times in the whole file.
func (run *listening) listen(ctx context.Context, layout Layout, startMs, lengthMs int64) ([]Word, error) {
	if lengthMs <= 0 {
		return nil, nil
	}
	start := layout.ByteAt(startMs)
	length := lengthMs * int64(layout.Header.Bitrate) / 8000
	if run.end > 0 {
		if start >= run.end {
			return nil, nil
		}
		length = min(length, run.end-start)
	}
	body, err := run.get(ctx, start, length)
	if errors.Is(err, ErrPastEnd) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	offset, header, ok := FirstFrame(body, 0, min(len(body), 8192))
	// A few bytes left at the end of the file hold nothing to hear.
	if !ok && len(body) < twoFrames && run.end > 0 && start+int64(len(body)) >= run.end {
		return nil, nil
	}
	if !ok || !header.agrees(layout.Header) || !CheckedFrames(body, offset, layout.Header) {
		return nil, errUnplaceable
	}
	audio := body[offset:]
	if run.l.Spend != nil && !run.l.Spend(int64(len(audio))*8000/int64(layout.Header.Bitrate)) {
		return nil, errBusy
	}
	words, err := run.l.Transcriber.Transcribe(ctx, audio)
	if err != nil {
		return nil, err
	}
	at := layout.MsAt(start + int64(offset))
	for i := range words {
		words[i].StartMs += int(at)
	}
	return words, nil
}
