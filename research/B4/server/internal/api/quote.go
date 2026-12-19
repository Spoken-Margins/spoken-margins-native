package api

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/quote"
	"spokenmargins.dev/bridge/internal/relay"
)

// PathQuote finds where a quote starts in the web listener's own copy of an
// episode (#6376, docs/quote-links.md): POST {url, quote, atMs, durationMs?}.
// The browser plays the episode itself and sends the final audio address it
// landed on (or, under the relay's consent, the tracker address it couldn't
// follow, and the answer names the copy the server landed on); the server
// range-reads about a minute of that copy through the
// relay's SSRF-guarded client, transcribes it on this box (quote.Whisper,
// pipes only), and answers a time or why not. Nothing is kept: the request
// log names this path only, and no address, quote, time or transcript is
// written anywhere.
const PathQuote = "/api/v1/quote"

const (
	maxQuoteBody      = 4 << 10
	minQuoteWords     = 10
	maxQuoteWords     = 40
	maxQuoteAtMs      = 24 * 3600 * 1000
	quoteTimeout      = 90 * time.Second
	quoteWriteTimeout = quoteTimeout + 15*time.Second
	quoteCORSMaxAge   = "600"
)

// quoteRequest is the body. durationMs is optional: the length the browser
// read from the audio element, used when the host doesn't say the file size.
type quoteRequest struct {
	URL        string `json:"url"`
	Quote      string `json:"quote"`
	AtMs       int64  `json:"atMs"`
	DurationMs int64  `json:"durationMs"`
}

type quoteAnswer struct {
	Placed  bool   `json:"placed"`
	StartMs *int64 `json:"startMs,omitempty"`
	Reason  string `json:"reason,omitempty"`
	// AudioURL is the copy StartMs is a time in (quote.Answer.AudioURL), sent
	// only when placed and only as an https address a page may play. The web
	// listener moves its player to it before it says "Starts at" when it asked
	// with an address it couldn't follow itself; with none it says "About here".
	// It is the address the browser sent, after the host's own redirects.
	AudioURL string `json:"audioUrl,omitempty"`
	// Error names a refused or failed read (relay codes such as
	// address_refused), so the web app can tell them apart; never the address.
	Error string `json:"error,omitempty"`
}

func (s *Server) quoteLimits() (perClient, perAddress, minutesPerDay, inFlight int) {
	or := func(v, d int) int {
		if v > 0 {
			return v
		}
		return d
	}
	return or(s.QuotePerIPPerHour, 20), or(s.QuotePerAddressPerHour, 30), or(s.QuoteAudioMinutesPerDay, 300), or(s.QuoteConcurrent, 1)
}

// quoteOn follows relayOn: the owner's switch, off by default, and a relay
// with web app origins, whose client does the reads. Then a transcriber.
func (s *Server) quoteOn(w http.ResponseWriter) bool {
	doc, err := s.Config.Current()
	if err != nil || !doc.Enabled(config.ServiceQuote) || s.Relay == nil || len(s.Relay.Origins) == 0 {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return false
	}
	if s.QuoteTranscriber == nil {
		fail(w, http.StatusServiceUnavailable, "unconfigured")
		return false
	}
	return true
}

// addressKey keys the per-address limit through the per-process HMAC, so the
// address itself is never held.
func (s *Server) addressKey(raw string) string {
	m := hmac.New(sha256.New, s.ipSecret)
	m.Write([]byte("quote-address\n" + raw))
	return hex.EncodeToString(m.Sum(nil))
}

func busy(w http.ResponseWriter) {
	w.Header().Set("Retry-After", "60")
	writeJSON(w, http.StatusTooManyRequests, quoteAnswer{Reason: quote.ReasonBusy})
}

func (s *Server) quoteFind(w http.ResponseWriter, r *http.Request) {
	// Before the switch, so a listed web app can read every refusal (relay.go).
	if s.Relay != nil {
		s.Relay.CORS(w, r)
	}
	if !s.quoteOn(w) || !s.Relay.Admit(w, r) {
		return
	}
	perClient, perAddress, minutesPerDay, inFlight := s.quoteLimits()
	now := s.Now()
	// Counted before the body is read, so malformed requests spend it too.
	if !s.quoteWindow.hit(s.clientKey(r), now, perClient) {
		busy(w)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxQuoteBody)
	var req quoteRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		fail(w, http.StatusBadRequest, "bad_body")
		return
	}
	if words := len(strings.Fields(req.Quote)); words < minQuoteWords || words > maxQuoteWords {
		fail(w, http.StatusBadRequest, "bad_quote")
		return
	}
	if req.AtMs < 0 || req.AtMs > maxQuoteAtMs || req.DurationMs < 0 || req.DurationMs > maxQuoteAtMs {
		fail(w, http.StatusBadRequest, "bad_time")
		return
	}
	if _, err := s.Relay.Parse(req.URL); err != nil {
		writeRelayRefusal(w, err)
		return
	}
	if !s.quoteAddressWindow.hit(s.addressKey(req.URL), now, perAddress) {
		busy(w)
		return
	}
	s.quoteOnce.Do(func() { s.quoteSlots = make(chan struct{}, inFlight) })
	select {
	case s.quoteSlots <- struct{}{}:
		defer func() { <-s.quoteSlots }()
	default:
		busy(w)
		return
	}
	// Transcription can outlast the server's 30 s write timeout.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(quoteWriteTimeout))
	ctx, cancel := context.WithTimeout(r.Context(), quoteTimeout)
	defer cancel()

	limitSeconds := minutesPerDay * 60
	locator := &quote.Locator{
		Read: func(ctx context.Context, url string, start, length int64) (quote.Range, error) {
			res, err := s.Relay.FetchRange(ctx, url, start, length)
			if errors.Is(err, relay.ErrRangeNotSatisfiable) {
				return quote.Range{}, quote.ErrPastEnd
			}
			if err != nil {
				return quote.Range{}, err
			}
			return quote.Range{Body: res.Body, FinalURL: res.FinalURL, TotalSize: res.TotalSize}, nil
		},
		Transcriber: s.QuoteTranscriber,
		Spend: func(ms int64) bool {
			_, ok := s.quoteSeconds.reserve("audio", int((ms+999)/1000), limitSeconds, s.Now())
			return ok
		},
	}
	answer, err := locator.Locate(ctx, quote.Request{URL: req.URL, Quote: req.Quote, AtMs: req.AtMs, DurationMs: req.DurationMs})
	if err != nil {
		var re *relay.Error
		switch {
		case errors.As(err, &re):
			writeRelayRefusal(w, re)
		case ctx.Err() != nil:
			writeJSON(w, http.StatusGatewayTimeout, quoteAnswer{Reason: quote.ReasonUnplaceable, Error: "timeout"})
		default:
			writeJSON(w, http.StatusBadGateway, quoteAnswer{Reason: quote.ReasonUnplaceable, Error: "transcriber"})
		}
		return
	}
	switch {
	case answer.Placed:
		writeJSON(w, http.StatusOK, quoteAnswer{Placed: true, StartMs: &answer.StartMs, AudioURL: quote.PlayableAddress(answer.AudioURL)})
	case answer.Reason == quote.ReasonBusy:
		busy(w)
	default:
		writeJSON(w, http.StatusOK, quoteAnswer{Reason: answer.Reason})
	}
}

// writeRelayRefusal answers a refused or failed read with the relay's status
// and code, and "unplaceable", so the page opens "about here".
func writeRelayRefusal(w http.ResponseWriter, err error) {
	var re *relay.Error
	if !errors.As(err, &re) {
		re = relay.ErrUpstream
	}
	writeJSON(w, re.Status, quoteAnswer{Reason: quote.ReasonUnplaceable, Error: re.Code})
}

// quotePreflight answers OPTIONS: the web app's POST carries a JSON body, so a
// browser asks first. POST with Content-Type only, for a relay origin only;
// anything else is refused with no CORS headers.
func (s *Server) quotePreflight(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	h.Add("Vary", "Origin")
	h.Add("Vary", "Access-Control-Request-Method")
	h.Add("Vary", "Access-Control-Request-Headers")
	h.Set("Cache-Control", "no-store")
	origin := r.Header.Get("Origin")
	headers := strings.ToLower(strings.TrimSpace(r.Header.Get("Access-Control-Request-Headers")))
	if s.Relay == nil || !s.Relay.AllowedOrigin(origin) ||
		r.Header.Get("Access-Control-Request-Method") != http.MethodPost ||
		(headers != "" && headers != "content-type") {
		fail(w, http.StatusForbidden, "origin_refused")
		return
	}
	h.Set("Access-Control-Allow-Origin", origin)
	h.Set("Access-Control-Allow-Methods", http.MethodPost)
	h.Set("Access-Control-Allow-Headers", "Content-Type")
	h.Set("Access-Control-Max-Age", quoteCORSMaxAge)
	w.WriteHeader(http.StatusNoContent)
}
