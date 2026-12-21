package api_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/quote"
	"spokenmargins.dev/bridge/internal/relay"
)

const (
	quoteFrame = 417 // MPEG1 layer III, 128 kbps, 44.1 kHz, no padding
	quoteAtMs  = 300_000
	quoteSaid  = "the case for a fast takeoff rests almost entirely on one assumption that research itself can be automated"
	tagSize    = 1000
)

// quoteEpisode is a generated CBR MP3 (an ID3 tag, then frames with valid
// headers, each carrying its index) and the fake transcript said in it.
type quoteEpisode struct {
	file   []byte
	words  []quote.Word
	served atomic.Int64
	// gate, when set, holds every transcription until closed; entered is
	// signalled as one starts.
	gate    chan struct{}
	entered chan struct{}
}

func newQuoteEpisode(minutes int, vbr bool) *quoteEpisode {
	tag := []byte{'I', 'D', '3', 4, 0, 0, 0, 0, byte(tagSize >> 7), byte(tagSize & 0x7F)}
	file := append(tag, make([]byte, tagSize)...)
	n := minutes * 60 * 16_000 / quoteFrame
	for i := 0; i < n; i++ {
		f := make([]byte, quoteFrame)
		copy(f, []byte{0xFF, 0xFB, 0x90, 0x44})
		binary.BigEndian.PutUint32(f[4:], uint32(i))
		if i == 0 && vbr {
			copy(f[36:], "Xing")
		}
		file = append(file, f...)
	}
	e := &quoteEpisode{file: file}
	for ms := 0; ms < minutes*60_000; ms += 1000 {
		if ms < quoteAtMs-1000 || ms >= quoteAtMs+10_000 {
			e.words = append(e.words, quote.Word{Text: "filler", StartMs: ms})
		}
	}
	for i, w := range strings.Fields(quoteSaid) {
		e.words = append(e.words, quote.Word{Text: w, StartMs: quoteAtMs + i*340})
	}
	return e
}

// Transcribe reads the first frame's index to know where its audio starts,
// and returns the words said in that span timed from its start.
func (e *quoteEpisode) Transcribe(ctx context.Context, audio []byte) ([]quote.Word, error) {
	if e.entered != nil {
		e.entered <- struct{}{}
	}
	if e.gate != nil {
		<-e.gate
	}
	startMs := int(binary.BigEndian.Uint32(audio[4:8])) * quoteFrame * 8000 / 128_000
	spanMs := len(audio) * 8000 / 128_000
	var out []quote.Word
	for _, w := range e.words {
		if w.StartMs >= startMs && w.StartMs < startMs+spanMs {
			out = append(out, quote.Word{Text: w.Text, StartMs: w.StartMs - startMs})
		}
	}
	return out, nil
}

// quoteSetup serves the episode from an httptest server the relay may reach
// (loopback on its port only, like testRelay), and switches the route on.
func quoteSetup(t *testing.T, h *harness, e *quoteEpisode) string {
	t.Helper()
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/redirect":
			http.Redirect(w, r, "/private-episode-path.mp3?token=listener-secret", http.StatusFound)
			return
		case "/to-private":
			http.Redirect(w, r, "http://192.168.1.20"+strings.TrimPrefix(r.Host, "127.0.0.1")+"/a.mp3", http.StatusFound)
			return
		}
		w.Header().Set("Content-Type", "audio/mpeg")
		rec := &countingWriter{ResponseWriter: w, n: &e.served}
		http.ServeContent(rec, r, "", time.Time{}, bytes.NewReader(e.file))
	}))
	t.Cleanup(up.Close)
	u, _ := url.Parse(up.URL)
	port, _ := strconv.Atoi(u.Port())
	loop := netip.MustParseAddr("127.0.0.1")
	h.srv.Relay = &relay.Relay{Origins: []string{webOrigin}, Ports: []int{port}, Allowed: func(a netip.Addr) bool { return a == loop }}
	h.srv.QuoteTranscriber = e
	if _, err := config.Set(h.configPath, config.ServiceQuote, true); err != nil {
		t.Fatal(err)
	}
	return up.URL + "/redirect"
}

type countingWriter struct {
	http.ResponseWriter
	n *atomic.Int64
}

func (c *countingWriter) Write(p []byte) (int, error) {
	c.n.Add(int64(len(p)))
	return c.ResponseWriter.Write(p)
}

type quoteReply struct {
	Placed   bool   `json:"placed"`
	StartMs  *int64 `json:"startMs"`
	Reason   string `json:"reason"`
	Error    string `json:"error"`
	AudioURL string `json:"audioUrl"`
}

func postQuote(t *testing.T, h *harness, body string) (int, quoteReply, string) {
	t.Helper()
	req, _ := http.NewRequest("POST", h.http.URL+api.PathQuote, strings.NewReader(body))
	req.Header.Set("Origin", webOrigin)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	var reply quoteReply
	json.Unmarshal(raw, &reply)
	if got := resp.Header.Get("Access-Control-Allow-Origin"); got != webOrigin {
		t.Fatalf("a listed web app can't read the answer (%d %s): ACAO %q", resp.StatusCode, raw, got)
	}
	return resp.StatusCode, reply, string(raw)
}

func quoteBody(target, said string, atMs int) string {
	b, _ := json.Marshal(map[string]any{"url": target, "quote": said, "atMs": atMs})
	return string(b)
}

func TestQuoteIsOffUntilSwitchedOnAndConfigured(t *testing.T) {
	h := newHarness(t)
	e := newQuoteEpisode(6, false)
	target := quoteSetup(t, h, e)
	if _, err := config.Set(h.configPath, config.ServiceQuote, false); err != nil {
		t.Fatal(err)
	}
	if code, _, raw := postQuote(t, h, quoteBody(target, quoteSaid, 290_000)); code != 503 || !strings.Contains(raw, "disabled") {
		t.Fatalf("switch off: %d %s", code, raw)
	}
	if config.Default().Enabled(config.ServiceQuote) {
		t.Fatal("quote is on by default")
	}
	config.Set(h.configPath, config.ServiceQuote, true)
	h.srv.QuoteTranscriber = nil
	if code, _, raw := postQuote(t, h, quoteBody(target, quoteSaid, 290_000)); code != 503 || !strings.Contains(raw, "unconfigured") {
		t.Fatalf("no transcriber: %d %s", code, raw)
	}
	if e.served.Load() != 0 {
		t.Fatal("read audio while off")
	}
}

func TestQuoteRefusesBadBodies(t *testing.T) {
	h := newHarness(t)
	target := quoteSetup(t, h, newQuoteEpisode(6, false))
	for name, body := range map[string]string{
		"not json":   "url=x",
		"too big":    `{"url":"` + strings.Repeat("a", 5000) + `"}`,
		"short":      quoteBody(target, "the case for a fast takeoff", 0),
		"long":       quoteBody(target, strings.Repeat("word ", 41), 0),
		"negative":   quoteBody(target, quoteSaid, -1),
		"past a day": quoteBody(target, quoteSaid, 25*3600*1000),
	} {
		if code, _, raw := postQuote(t, h, body); code != 400 {
			t.Errorf("%s: %d %s", name, code, raw)
		}
	}
}

func TestQuoteFoundAndNotFound(t *testing.T) {
	h := newHarness(t)
	e := newQuoteEpisode(8, false)
	target := quoteSetup(t, h, e)
	code, reply, raw := postQuote(t, h, quoteBody(target, quoteSaid, 290_000))
	if code != 200 || !reply.Placed || reply.StartMs == nil || *reply.StartMs < quoteAtMs-500 || *reply.StartMs > quoteAtMs+500 {
		t.Fatalf("found: %d %s", code, raw)
	}
	// The copy it landed on is plain http here, which a page can't play: no
	// address, so a browser on another copy says "About here".
	if reply.AudioURL != "" {
		t.Fatalf("an http copy was named: %s", raw)
	}
	// A guess 100 s late is found by the one wider read.
	code, reply, raw = postQuote(t, h, quoteBody(target, quoteSaid, 400_000))
	if code != 200 || !reply.Placed || *reply.StartMs < quoteAtMs-500 || *reply.StartMs > quoteAtMs+500 {
		t.Fatalf("found wider: %d %s", code, raw)
	}
	e.served.Store(0)
	code, reply, raw = postQuote(t, h, quoteBody(target, "nuclear fusion will power every home in europe within the next decade", 200_000))
	if code != 200 || reply.Placed || reply.Reason != "notHeard" || reply.StartMs != nil || reply.AudioURL != "" {
		t.Fatalf("not found: %d %s", code, raw)
	}
	if n := e.served.Load(); n > quote.DefaultMaxBytes {
		t.Fatalf("read %d bytes for one request", n)
	}
}

func TestQuoteRefusesVariableBitrate(t *testing.T) {
	h := newHarness(t)
	target := quoteSetup(t, h, newQuoteEpisode(2, true))
	if code, reply, raw := postQuote(t, h, quoteBody(target, quoteSaid, 30_000)); code != 200 || reply.Placed || reply.Reason != "unplaceable" {
		t.Fatalf("VBR: %d %s", code, raw)
	}
}

// The reads keep the relay's SSRF rules: a private literal, a redirect to a
// private address, and loopback under the production rules are refused.
func TestQuoteKeepsTheRelayAddressRules(t *testing.T) {
	h := newHarness(t)
	e := newQuoteEpisode(2, false)
	target := quoteSetup(t, h, e)
	u, _ := url.Parse(target)
	for name, addr := range map[string]string{
		"private literal":     "http://10.0.0.1:" + u.Port() + "/a.mp3",
		"redirect to private": strings.TrimSuffix(target, "/redirect") + "/to-private",
	} {
		code, reply, raw := postQuote(t, h, quoteBody(addr, quoteSaid, 0))
		if code != 403 || reply.Placed || reply.Reason != "unplaceable" || reply.Error != "address_refused" {
			t.Errorf("%s: %d %s", name, code, raw)
		}
	}
	h.srv.Relay = &relay.Relay{Origins: []string{webOrigin}}
	if code, _, raw := postQuote(t, h, quoteBody(target, quoteSaid, 0)); code < 400 || code == 503 {
		t.Fatalf("production rules on loopback: %d %s", code, raw)
	}
	if e.served.Load() != 0 {
		t.Fatal("a refused address was read")
	}
}

func TestQuoteLimitsAnswerBusy(t *testing.T) {
	h := newHarness(t)
	e := newQuoteEpisode(8, false)
	target := quoteSetup(t, h, e)
	body := quoteBody(target, quoteSaid, 290_000)

	h.srv.QuotePerIPPerHour = 2
	for i := 0; i < 2; i++ {
		if code, _, raw := postQuote(t, h, body); code != 200 {
			t.Fatalf("find %d: %d %s", i, code, raw)
		}
	}
	if code, reply, raw := postQuote(t, h, body); code != 429 || reply.Placed || reply.Reason != "busy" {
		t.Fatalf("per client: %d %s", code, raw)
	}

	h2 := newHarness(t)
	target2 := quoteSetup(t, h2, e)
	h2.srv.QuotePerAddressPerHour = 1
	postQuote(t, h2, quoteBody(target2, quoteSaid, 290_000))
	if code, reply, raw := postQuote(t, h2, quoteBody(target2, quoteSaid, 290_000)); code != 429 || reply.Reason != "busy" {
		t.Fatalf("per address: %d %s", code, raw)
	}

	// One minute a day: the first window fits, the wider read does not.
	h3 := newHarness(t)
	target3 := quoteSetup(t, h3, e)
	h3.srv.QuoteAudioMinutesPerDay = 1
	if code, reply, raw := postQuote(t, h3, quoteBody(target3, quoteSaid, 400_000)); code != 429 || reply.Reason != "busy" {
		t.Fatalf("daily minutes: %d %s", code, raw)
	}
}

func TestQuoteOneTranscriptionAtATime(t *testing.T) {
	h := newHarness(t)
	e := newQuoteEpisode(8, false)
	e.gate, e.entered = make(chan struct{}), make(chan struct{}, 8)
	target := quoteSetup(t, h, e)
	done := make(chan int, 1)
	go func() {
		req, _ := http.NewRequest("POST", h.http.URL+api.PathQuote, strings.NewReader(quoteBody(target, quoteSaid, 290_000)))
		req.Header.Set("Origin", webOrigin)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			done <- 0
			return
		}
		resp.Body.Close()
		done <- resp.StatusCode
	}()
	<-e.entered
	var release sync.Once
	open := func() { release.Do(func() { close(e.gate) }) }
	defer open()
	// A ceiling only: the answer is immediate when the slot is held.
	client := &http.Client{Timeout: 10 * time.Second}
	req, _ := http.NewRequest("POST", h.http.URL+api.PathQuote, strings.NewReader(quoteBody(target, quoteSaid, 290_000)))
	req.Header.Set("Origin", webOrigin)
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("second in flight was not refused: %v", err)
	}
	raw, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 429 || !strings.Contains(string(raw), `"reason":"busy"`) {
		t.Fatalf("second in flight: %d %s", resp.StatusCode, raw)
	}
	open()
	if code := <-done; code != 200 {
		t.Fatalf("first: %d", code)
	}
}

// The request log names the route and nothing else: no address, quote or time.
func TestQuoteLogNamesTheRouteOnly(t *testing.T) {
	h := newHarness(t)
	target := quoteSetup(t, h, newQuoteEpisode(8, false))
	postQuote(t, h, quoteBody(target, quoteSaid, 290_000))
	postQuote(t, h, quoteBody("http://10.0.0.1/secret-feed.mp3", quoteSaid, 290_000))
	if err := h.srv.Flush(); err != nil {
		t.Fatal(err)
	}
	log := h.reqLog.String() + h.abuseLog.String()
	if !strings.Contains(log, `"route":"`+api.PathQuote+`"`) {
		t.Fatalf("quote route not counted: %s", log)
	}
	for _, leak := range []string{"private-episode-path", "listener-secret", "secret-feed", "127.0.0.1", "10.0.0.1",
		"takeoff", "290000", "300000", "redirect"} {
		if strings.Contains(log, leak) {
			t.Fatalf("log holds %q: %s", leak, log)
		}
	}
}

func TestQuotePreflight(t *testing.T) {
	h := newHarness(t)
	quoteSetup(t, h, newQuoteEpisode(1, false))
	ask := func(origin, method, headers string) *http.Response {
		req, _ := http.NewRequest("OPTIONS", h.http.URL+api.PathQuote, nil)
		req.Header.Set("Origin", origin)
		req.Header.Set("Access-Control-Request-Method", method)
		if headers != "" {
			req.Header.Set("Access-Control-Request-Headers", headers)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp
	}
	if resp := ask(webOrigin, "POST", "content-type"); resp.StatusCode != 204 || resp.Header.Get("Access-Control-Allow-Origin") != webOrigin {
		t.Fatalf("listed origin: %d", resp.StatusCode)
	}
	for _, c := range [][3]string{{"https://evil.test", "POST", "content-type"}, {webOrigin, "GET", ""}, {webOrigin, "POST", "x-other"}} {
		if resp := ask(c[0], c[1], c[2]); resp.StatusCode != 403 || resp.Header.Get("Access-Control-Allow-Origin") != "" {
			t.Errorf("%v: %d", c, resp.StatusCode)
		}
	}
}
