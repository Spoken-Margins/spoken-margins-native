package relay_test

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/relay"
)

// clock is the cache's only time source in these tests. Sleep records what
// the relay asked for and moves the clock on; nothing really sleeps.
type clock struct {
	mu    sync.Mutex
	t     time.Time
	slept []time.Duration
	// stop, when set, cancels the run once the clock passes it.
	stop   time.Time
	cancel func()
}

func newClock() *clock { return &clock{t: time.Date(2026, 12, 18, 9, 0, 0, 0, time.UTC)} }

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *clock) Advance(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

func (c *clock) Sleep(ctx context.Context, d time.Duration) error {
	c.mu.Lock()
	c.slept = append(c.slept, d)
	c.t = c.t.Add(d)
	over := !c.stop.IsZero() && c.t.After(c.stop)
	c.mu.Unlock()
	if over && c.cancel != nil {
		c.cancel()
	}
	return ctx.Err()
}

func (c *clock) Slept() []time.Duration {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append([]time.Duration(nil), c.slept...)
}

// cachedRelay is upstream() with a cache on the fake clock. Rand is fixed at
// the middle of its range unless a test changes it.
func cachedRelay(t *testing.T, h http.Handler) (*relay.Relay, *clock, string) {
	t.Helper()
	_, r, port := upstream(t, h)
	c := newClock()
	r.Cache = &relay.Cache{Now: c.Now, Sleep: c.Sleep, Rand: func() float64 { return 0.5 }}
	return r, c, "http://feed.test:" + strconv.Itoa(port)
}

func fetchBody(t *testing.T, r *relay.Relay, target string) string {
	t.Helper()
	res, err := r.Fetch(context.Background(), target)
	if err != nil {
		t.Fatalf("fetch %s: %v", target, err)
	}
	return string(res.Body)
}

// The owner's rule (#4176, 2026-11-21): the relay must never hand one
// listener's private feed to another. Every private-looking link, and every
// answer a cache must not keep, is fetched afresh for the next caller.
func TestPrivateFeedIsNeverServedToAnotherCaller(t *testing.T) {
	var n atomic.Int32
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		count := n.Add(1)
		switch req.URL.Path {
		case "/go-private":
			http.Redirect(w, req, "/members/feed.rss", http.StatusFound)
			return
		case "/private/moved":
			http.Redirect(w, req, "/public.rss", http.StatusFound)
			return
		case "/cookie.rss":
			w.Header().Set("Set-Cookie", "s=1")
		case "/private-cc.rss":
			w.Header().Set("Cache-Control", "private, max-age=600")
		case "/no-store.rss":
			w.Header().Set("Cache-Control", "no-store")
		case "/vary.rss":
			w.Header().Set("Vary", "Accept-Encoding, Cookie")
		case "/partial.rss":
			w.Header().Set("Content-Type", "application/rss+xml")
			w.WriteHeader(http.StatusNonAuthoritativeInfo)
			fmt.Fprintf(w, "<rss>%d</rss>", count)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		fmt.Fprintf(w, "<rss>%d</rss>", count)
	}))
	for _, path := range []string{
		"/premium/feed.rss",
		"/feed.rss?token=abc",
		"/feed.rss?s=Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
		"/go-private",    // a public link that lands on a private one
		"/private/moved", // a private link that lands on a public one
		"/cookie.rss",
		"/private-cc.rss",
		"/no-store.rss",
		"/vary.rss",
		"/partial.rss",
	} {
		first := fetchBody(t, r, base+path)
		second := fetchBody(t, r, base+path)
		if first == second {
			t.Errorf("%s: the second caller got the first caller's answer %q", path, first)
		}
	}
	if got := r.Cache.Len(); got != 0 {
		t.Errorf("%d entries kept, want none", got)
	}

	// Two callers of one private link at once each get their own fetch: the
	// upstream answers only when both have asked, so a shared fetch never ends.
	var arrived atomic.Int32
	release := make(chan struct{})
	r2, _, base2 := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if arrived.Add(1) == 2 {
			close(release)
		}
		select {
		case <-release:
		case <-time.After(5 * time.Second):
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r2.Fetch(context.Background(), base2+"/patrons/feed.rss")
		}()
	}
	wg.Wait()
	if arrived.Load() != 2 {
		t.Errorf("concurrent private fetches shared one upstream request (%d arrived)", arrived.Load())
	}
}

// A public feed is kept 15 minutes, then asked again with its validators; a
// 304 keeps the stored copy another 15 minutes.
func TestPublicFeedIsKeptFifteenMinutesThenRevalidated(t *testing.T) {
	var full, conditional atomic.Int32
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Header.Get("If-None-Match") == `"v1"` && req.Header.Get("If-Modified-Since") != "" {
			conditional.Add(1)
			w.WriteHeader(http.StatusNotModified)
			return
		}
		full.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		w.Header().Set("Last-Modified", "Wed, 17 Dec 2026 10:00:00 GMT")
		w.Header().Set("Vary", "Accept-Encoding")
		w.Write([]byte("<rss>daily</rss>"))
	}))
	feed := base + "/feed.rss"
	fetchBody(t, r, feed)
	c.Advance(14 * time.Minute)
	if got := fetchBody(t, r, feed); got != "<rss>daily</rss>" {
		t.Fatalf("body %q", got)
	}
	if full.Load() != 1 || conditional.Load() != 0 {
		t.Fatalf("within 15 minutes: full=%d conditional=%d, want 1 and 0", full.Load(), conditional.Load())
	}
	c.Advance(2 * time.Minute)
	if got := fetchBody(t, r, feed); got != "<rss>daily</rss>" {
		t.Fatalf("after 304: body %q", got)
	}
	if full.Load() != 1 || conditional.Load() != 1 {
		t.Fatalf("after 16 minutes: full=%d conditional=%d, want 1 and 1", full.Load(), conditional.Load())
	}
	c.Advance(10 * time.Minute)
	fetchBody(t, r, feed)
	if full.Load() != 1 || conditional.Load() != 1 {
		t.Fatalf("a 304 keeps the copy 15 more minutes: full=%d conditional=%d", full.Load(), conditional.Load())
	}
}

// An entry nobody asked for in an hour is dropped, so the server doesn't hold
// a feed's address long after anyone wanted it.
func TestDropsAnEntryNotAskedForInAnHour(t *testing.T) {
	var full atomic.Int32
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Header.Get("If-None-Match") != "" {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		full.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		w.Write([]byte("<rss/>"))
	}))
	fetchBody(t, r, base+"/a.rss")
	c.Advance(61 * time.Minute)
	fetchBody(t, r, base+"/b.rss") // any use sweeps
	if r.Cache.Len() != 1 {
		t.Fatalf("%d entries after an hour idle, want only the new one", r.Cache.Len())
	}
	fetchBody(t, r, base+"/a.rss")
	if full.Load() != 3 {
		t.Fatalf("full fetches %d, want 3: the idle entry must be gone, not revalidated", full.Load())
	}
}

// The cache is bounded in entries and in bytes, oldest-asked out first.
func TestCacheIsBounded(t *testing.T) {
	var full atomic.Int32
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		full.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		if req.URL.Path == "/big.rss" {
			w.Write([]byte(strings.Repeat("x", 2000)))
			return
		}
		w.Write([]byte("<rss/>"))
	}))
	r.Cache.MaxEntries = 2
	r.Cache.MaxBytes = 1000
	for _, p := range []string{"/a.rss", "/b.rss", "/c.rss"} {
		fetchBody(t, r, base+p)
		c.Advance(time.Second)
	}
	if r.Cache.Len() != 2 {
		t.Fatalf("%d entries, want the cap of 2", r.Cache.Len())
	}
	fetchBody(t, r, base+"/a.rss")
	if full.Load() != 4 {
		t.Fatalf("the oldest-asked entry was not the one dropped (full=%d)", full.Load())
	}
	fetchBody(t, r, base+"/big.rss")
	if r.Cache.Bytes() > 1000 {
		t.Fatalf("%d bytes kept, cap 1000", r.Cache.Bytes())
	}
}

// Probing: with about one relay user a week, "is feed X in the cache?" says
// what that person follows. A hit is held for about as long as fetching that
// feed took, and its answer carries the same headers as a fetch.
func TestCacheHitLooksLikeAFetch(t *testing.T) {
	var clk *clock
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		clk.Advance(800 * time.Millisecond) // the publisher takes 0.8 s
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		w.Write([]byte("<rss/>"))
	}))
	clk = c
	front := httptest.NewServer(r)
	t.Cleanup(front.Close)
	get := func() http.Header {
		req, _ := http.NewRequest("GET", front.URL+"/?url="+url.QueryEscape(base+"/feed.rss"), nil)
		req.Header.Set("Origin", "https://web.spokenmargins.test")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		h := resp.Header.Clone()
		h.Del("Date")
		return h
	}
	miss := get()
	if len(c.Slept()) != 0 {
		t.Fatalf("a real fetch was held: %v", c.Slept())
	}
	hit := get()
	slept := c.Slept()
	if len(slept) != 1 || slept[0] < 680*time.Millisecond || slept[0] > 920*time.Millisecond {
		t.Fatalf("hit held for %v, want about the 0.8 s the fetch took", slept)
	}
	if fmt.Sprint(miss) != fmt.Sprint(hit) {
		t.Errorf("a hit's headers differ from a fetch's:\nmiss %v\nhit  %v", miss, hit)
	}
	if hit.Get("Cache-Control") != "no-store" || hit.Get("Age") != "" {
		t.Errorf("hit headers %v", hit)
	}

	// The delay is drawn, not fixed: the ends of Rand's range give the ends of
	// the window.
	for _, tc := range []struct {
		rand     float64
		min, max time.Duration
	}{{0, 670 * time.Millisecond, 690 * time.Millisecond}, {0.999, 910 * time.Millisecond, 925 * time.Millisecond}} {
		r.Cache.Rand = func() float64 { return tc.rand }
		get()
		s := c.Slept()
		if d := s[len(s)-1]; d < tc.min || d > tc.max {
			t.Errorf("rand %v: held %v, want %v to %v", tc.rand, d, tc.min, tc.max)
		}
	}
}

// Concurrent callers of one public feed share one upstream fetch.
func TestConcurrentCallersShareOneFetch(t *testing.T) {
	var full atomic.Int32
	release := make(chan struct{})
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		full.Add(1)
		<-release
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	var wg sync.WaitGroup
	bodies := make([]string, 3)
	for i := range bodies {
		wg.Add(1)
		go func() {
			defer wg.Done()
			res, err := r.Fetch(context.Background(), base+"/shared.rss")
			if err == nil {
				bodies[i] = string(res.Body)
			}
		}()
	}
	deadline := time.Now().Add(5 * time.Second)
	for r.Cache.Waiting() < 2 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	close(release)
	wg.Wait()
	if full.Load() != 1 {
		t.Fatalf("%d upstream fetches for 3 concurrent callers, want 1", full.Load())
	}
	for i, b := range bodies {
		if b != "<rss/>" {
			t.Errorf("caller %d got %q", i, b)
		}
	}
}

// A 429 or 503 with Retry-After: serve the stored copy if there is one, and
// ask that host nothing until the time is up.
func TestHonoursRetryAfter(t *testing.T) {
	var asked atomic.Int32
	var limited atomic.Bool
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		asked.Add(1)
		if limited.Load() {
			w.Header().Set("Retry-After", "600")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss>kept</rss>"))
	}))
	fetchBody(t, r, base+"/a.rss")
	limited.Store(true)
	c.Advance(16 * time.Minute)
	if got := fetchBody(t, r, base+"/a.rss"); got != "<rss>kept</rss>" {
		t.Fatalf("on 429 got %q, want the stored copy", got)
	}
	if asked.Load() != 2 {
		t.Fatalf("asked %d", asked.Load())
	}
	c.Advance(5 * time.Minute)
	fetchBody(t, r, base+"/a.rss")
	if _, err := r.Fetch(context.Background(), base+"/b.rss"); err == nil {
		t.Fatal("a feed with no stored copy succeeded during Retry-After")
	}
	if asked.Load() != 2 {
		t.Fatalf("the host was asked %d times during Retry-After, want 2", asked.Load())
	}
	limited.Store(false)
	c.Advance(6 * time.Minute)
	fetchBody(t, r, base+"/b.rss")
	if asked.Load() != 3 {
		t.Fatalf("after Retry-After the host was not asked again (asked %d)", asked.Load())
	}
}

// The standing list is kept warm on a jittered schedule with conditional
// requests, never two to one host within a minute, and its entries outlive
// the hour-idle rule.
func TestWarmerKeepsStandingFeedsPolitely(t *testing.T) {
	type hit struct {
		host, path string
		at         time.Time
		cond       bool
	}
	var mu sync.Mutex
	var hits []hit
	var clk *clock
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		mu.Lock()
		hits = append(hits, hit{req.Host, req.URL.Path, clk.Now(), req.Header.Get("If-None-Match") != ""})
		mu.Unlock()
		if req.Header.Get("If-None-Match") != "" {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		w.Write([]byte("<rss/>"))
	}))
	clk = c
	var feeds []string
	for i := 0; i < 6; i++ {
		feeds = append(feeds, fmt.Sprintf("%s/show%d.rss", base, i))
	}
	interval := 3 * time.Hour
	w := &relay.Warmer{Relay: r, Feeds: feeds, Interval: interval, Now: c.Now, Sleep: c.Sleep, Rand: func() float64 { return 0.5 }}
	ctx, cancel := context.WithCancel(context.Background())
	c.stop = c.Now().Add(2*interval + time.Hour)
	c.cancel = cancel
	done := make(chan struct{})
	go func() { w.Run(ctx); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		cancel()
		t.Fatal("warmer did not stop")
	}
	mu.Lock()
	defer mu.Unlock()
	per := map[string][]hit{}
	for i, h := range hits {
		per[h.path] = append(per[h.path], h)
		if i > 0 && h.host == hits[i-1].host && h.at.Sub(hits[i-1].at) < time.Minute {
			t.Errorf("two requests to %s %v apart", h.host, h.at.Sub(hits[i-1].at))
		}
	}
	if len(per) != len(feeds) {
		t.Fatalf("warmed %d of %d feeds", len(per), len(feeds))
	}
	for path, hs := range per {
		if len(hs) < 2 || len(hs) > 3 {
			t.Errorf("%s fetched %d times in two intervals", path, len(hs))
			continue
		}
		if hs[0].cond || !hs[1].cond {
			t.Errorf("%s: first should be a full fetch and later ones conditional", path)
		}
		if gap := hs[1].at.Sub(hs[0].at); gap < interval*85/100 || gap > interval*115/100 {
			t.Errorf("%s re-asked after %v, want about %v", path, gap, interval)
		}
	}
	if r.Cache.Len() != len(feeds) {
		t.Errorf("%d standing entries kept past the idle hour, want %d", r.Cache.Len(), len(feeds))
	}
}

// The standing list ships in the repo, is public, and is not built from what
// listeners ask for.
func TestStandingListIsPublicFeeds(t *testing.T) {
	note, feeds := relay.StandingFeeds()
	if len(feeds) < 15 || len(feeds) > 40 {
		t.Fatalf("%d standing feeds", len(feeds))
	}
	if !strings.Contains(note, "never derived from what listeners") {
		t.Errorf("the list's note must say it is not derived from listener requests: %q", note)
	}
	seen := map[string]bool{}
	for _, f := range feeds {
		u, err := url.Parse(f)
		if err != nil || u.Scheme != "https" || !relay.Shareable(f) || seen[f] {
			t.Errorf("standing feed %q is not a unique public https link", f)
		}
		seen[f] = true
	}
}

// The Go port of ShareableLinkPolicy reads the same table as the web test
// (Web/src/packet/links.test.ts), so the two can't drift.
func TestShareableMatchesTheSharedTable(t *testing.T) {
	raw, err := os.ReadFile("../../../../../Contracts/fixtures/link-policy/shareable-links.json")
	if err != nil {
		t.Fatal(err)
	}
	var table struct {
		Shareable []string `json:"shareable"`
		Private   []string `json:"private"`
	}
	if err := json.Unmarshal(raw, &table); err != nil {
		t.Fatal(err)
	}
	if len(table.Shareable) == 0 || len(table.Private) == 0 {
		t.Fatal("empty table")
	}
	for _, l := range table.Shareable {
		if !relay.Shareable(l) {
			t.Errorf("shareable link called private: %s", l)
		}
	}
	for _, l := range table.Private {
		if relay.Shareable(l) {
			t.Errorf("private link called shareable: %s", l)
		}
	}
}
