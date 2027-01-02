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

// An entry nobody asked for in 15 minutes is dropped when it is next looked
// at, and is never revalidated after that.
func TestDropsAnEntryNotAskedForIn15Minutes(t *testing.T) {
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
	c.Advance(16 * time.Minute)
	fetchBody(t, r, base+"/b.rss")
	if r.Cache.Len() != 1 {
		t.Fatalf("%d entries after 16 minutes idle, want only the new one", r.Cache.Len())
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
	c.Advance(10 * time.Minute)
	fetchBody(t, r, base+"/a.rss") // a hit keeps the entry asked for
	limited.Store(true)
	c.Advance(6 * time.Minute)
	if got := fetchBody(t, r, base+"/a.rss"); got != "<rss>kept</rss>" {
		t.Fatalf("on 429 got %q, want the stored copy", got)
	}
	if asked.Load() != 2 {
		t.Fatalf("asked %d", asked.Load())
	}
	c.Advance(5 * time.Minute)
	fetchBody(t, r, base+"/a.rss")
	if asked.Load() != 2 {
		t.Fatalf("the feed was asked for %d times during its Retry-After, want 2", asked.Load())
	}
	// A second address refused: now the host as a whole is left alone.
	for range 2 {
		if _, err := r.Fetch(context.Background(), base+"/b.rss"); err == nil {
			t.Fatal("a feed with no stored copy succeeded while the publisher refused")
		}
	}
	if _, err := r.Fetch(context.Background(), base+"/c.rss"); err == nil {
		t.Fatal("a third feed succeeded while the host was held")
	}
	if asked.Load() != 3 {
		t.Fatalf("the host was asked %d times with two addresses refused, want 3", asked.Load())
	}
	limited.Store(false)
	c.Advance(6 * time.Minute) // a.rss may be asked for again, so only b.rss is held
	fetchBody(t, r, base+"/c.rss")
	c.Advance(5 * time.Minute)
	fetchBody(t, r, base+"/b.rss")
	if asked.Load() != 5 {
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

// Security review of #6466, 1: with about one relay user a week, nothing may
// wait for a later request to forget a feed. The sweeper alone drops it.
func TestIdleEntryIsDroppedWithNoLaterRequest(t *testing.T) {
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		w.Write([]byte("<rss/>"))
	}))
	fetchBody(t, r, base+"/a.rss")
	fetchBody(t, r, base+"/b.rss")
	ctx, cancel := context.WithCancel(context.Background())
	c.stop = c.Now().Add(31 * time.Minute)
	c.cancel = cancel
	done := make(chan struct{})
	go func() { r.Cache.Run(ctx); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		cancel()
		t.Fatal("sweeper did not stop with its context")
	}
	if n := r.Cache.Len(); n != 0 {
		t.Fatalf("%d entries still held half an hour after the only ask", n)
	}
}

// 2: a Retry-After blocks the host that answered, not the host asked for, and
// for at most ten minutes. Otherwise victim.test/x redirecting to another host
// answering "429, Retry-After: 21600" would block victim.test for 6 hours.
func TestRetryAfterBlocksOnlyTheHostThatAnswered(t *testing.T) {
	var victim, otherHits atomic.Int32
	var port int
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if strings.HasPrefix(req.Host, "other.test") {
			otherHits.Add(1)
			w.Header().Set("Retry-After", "21600")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		victim.Add(1)
		if req.URL.Path == "/redir" {
			http.Redirect(w, req, "http://other.test:"+strconv.Itoa(port)+"/x.rss", http.StatusFound)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	u, _ := url.Parse(base)
	port, _ = strconv.Atoi(u.Port())
	r.Lookup = fakeDNS(map[string][]string{"feed.test": {"127.0.0.1"}, "other.test": {"127.0.0.1"}})
	if _, err := r.Fetch(context.Background(), base+"/redir"); err == nil {
		t.Fatal("a 429 at the end of a redirect succeeded")
	}
	before := victim.Load()
	fetchBody(t, r, base+"/ok.rss")
	if victim.Load() != before+1 {
		t.Fatal("the host that redirected was blocked by the host it redirected to")
	}
	other := "http://other.test:" + strconv.Itoa(port) + "/x.rss"
	r.Fetch(context.Background(), other)
	if otherHits.Load() != 1 {
		t.Fatalf("the host that answered 429 was asked again at once (%d)", otherHits.Load())
	}
	c.Advance(11 * time.Minute)
	r.Fetch(context.Background(), other)
	if otherHits.Load() != 2 {
		t.Fatalf("the block lasted past ten minutes (%d)", otherHits.Load())
	}
}

// 3: only feed types are kept. A page body that changes per response would
// give a hit away by its content, whatever the timing.
func TestPagesAreNotCached(t *testing.T) {
	var n atomic.Int32
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		count := n.Add(1)
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprintf(w, "<p>%d</p>", count)
	}))
	fetchBody(t, r, base+"/post")
	fetchBody(t, r, base+"/post")
	if n.Load() != 2 || r.Cache.Len() != 0 {
		t.Fatalf("an HTML page was served from memory (upstream %d, kept %d)", n.Load(), r.Cache.Len())
	}
}

// 4: a Retry-After refusal and a caller who joined another's fetch are held
// like a hit, so neither answers faster than a fetch.
func TestRefusalsAndWaitersAreHeld(t *testing.T) {
	var clk *clock
	gate := make(chan struct{})
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/busy.rss" {
			w.Header().Set("Retry-After", "600")
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		clk.Advance(800 * time.Millisecond)
		if req.URL.Path == "/slow.rss" {
			<-gate
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	clk = c
	fetchBody(t, r, base+"/warm.rss") // one real fetch time to draw from
	r.Fetch(context.Background(), base+"/busy.rss")
	n := len(c.Slept())
	r.Fetch(context.Background(), base+"/busy.rss") // now held, nothing stored
	if s := c.Slept(); len(s) != n+1 || s[n] < 600*time.Millisecond {
		t.Fatalf("the Retry-After refusal was not held: %v", s)
	}

	arrived := make(chan struct{}, 1)
	r2, c2, base2 := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		clk.Advance(800 * time.Millisecond)
		arrived <- struct{}{}
		<-gate
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	clk = c2
	var wg sync.WaitGroup
	wg.Add(2)
	go func() { defer wg.Done(); r2.Fetch(context.Background(), base2+"/slow.rss") }()
	<-arrived // the leader's fetch is out and 0.8 s have passed: the waiter starts now
	go func() { defer wg.Done(); r2.Fetch(context.Background(), base2+"/slow.rss") }()
	deadline := time.Now().Add(5 * time.Second)
	for r2.Cache.Waiting() < 1 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	close(gate)
	wg.Wait()
	if s := c2.Slept(); len(s) != 1 || s[0] < 600*time.Millisecond {
		t.Fatalf("the caller who joined another's fetch was not held: %v", s)
	}
}

// 4: when the caller who started a fetch goes away, the others still get it.
func TestWaitersSurviveTheLeaderLeaving(t *testing.T) {
	gate := make(chan struct{})
	arrived := make(chan struct{}, 1)
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		arrived <- struct{}{}
		<-gate
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss>ok</rss>"))
	}))
	leaderCtx, leave := context.WithCancel(context.Background())
	go r.Fetch(leaderCtx, base+"/f.rss")
	<-arrived
	got := make(chan string, 1)
	go func() {
		res, err := r.Fetch(context.Background(), base+"/f.rss")
		if err != nil {
			got <- err.Error()
			return
		}
		got <- string(res.Body)
	}()
	deadline := time.Now().Add(5 * time.Second)
	for r.Cache.Waiting() < 1 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	leave()
	time.Sleep(10 * time.Millisecond) // let a leader-bound fetch fail first, if it would
	close(gate)
	if b := <-got; b != "<rss>ok</rss>" {
		t.Fatalf("waiter got %q after the leader left", b)
	}
}

// 5: a 304 for an entry evicted while the request was out fetches again.
func TestNotModifiedAfterEvictionRefetches(t *testing.T) {
	gate := make(chan struct{})
	condArrived := make(chan struct{}, 1)
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/a.rss" && req.Header.Get("If-None-Match") != "" {
			condArrived <- struct{}{}
			<-gate
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", `"v1"`)
		w.Write([]byte("<rss>" + req.URL.Path + "</rss>"))
	}))
	r.Cache.MaxEntries = 1
	fetchBody(t, r, base+"/a.rss")
	c.Advance(10 * time.Minute)
	fetchBody(t, r, base+"/a.rss")
	c.Advance(6 * time.Minute)
	got := make(chan string, 1)
	go func() {
		res, err := r.Fetch(context.Background(), base+"/a.rss")
		if err != nil {
			got <- err.Error()
			return
		}
		got <- string(res.Body)
	}()
	<-condArrived
	fetchBody(t, r, base+"/b.rss") // evicts a
	close(gate)
	if b := <-got; b != "<rss>/a.rss</rss>" {
		t.Fatalf("after a 304 for an evicted entry got %q", b)
	}
}

// 6: a validator over 1 KB is not kept, and the byte count covers keys and
// validators, not only bodies.
func TestLongValidatorsAreNotKeptAndBytesCountEverything(t *testing.T) {
	var sawCond atomic.Bool
	long := `"` + strings.Repeat("e", 2000) + `"`
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Header.Get("If-None-Match") != "" {
			sawCond.Store(true)
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", long)
		w.Write([]byte("<rss/>"))
	}))
	fetchBody(t, r, base+"/a.rss")
	if got := r.Cache.Bytes(); got <= int64(len("<rss/>")) || got > 1000 {
		t.Fatalf("bytes %d: want the body plus key, without the 2 KB ETag", got)
	}
	c.Advance(10 * time.Minute)
	fetchBody(t, r, base+"/a.rss")
	c.Advance(6 * time.Minute)
	fetchBody(t, r, base+"/a.rss")
	if sawCond.Load() {
		t.Fatal("a 2 KB ETag was kept and sent back")
	}
}

// Listeners are told a public feed is kept for up to half an hour. A feed
// asked for again inside every idle window must not stay for as long as 304s
// keep coming: the copy goes within half an hour of being downloaded.
func TestOftenAskedFeedIsNotKeptPastHalfAnHour(t *testing.T) {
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
	start := c.Now()
	fetchBody(t, r, base+"/a.rss")
	for c.Now().Sub(start) < 20*time.Minute {
		c.Advance(10 * time.Minute)
		fetchBody(t, r, base+"/a.rss")
	}
	if got := full.Load(); got != 1 {
		t.Fatalf("%d downloads in the first 20 minutes, want 1", got)
	}
	c.Advance(10 * time.Minute)
	fetchBody(t, r, base+"/a.rss")
	if got := full.Load(); got != 2 {
		t.Fatalf("%d downloads after half an hour, want 2: the old copy was still held", got)
	}
}

// A Substack audio file is shareable by its shape, but a paid episode's looks the same and the relay has no feed to
// ask, so it is never cached (#6555).
func TestSubstackFileIsNeverCacheable(t *testing.T) {
	audio := "https://api.substack.com/feed/podcast/135814349/b2eb329d905cd62c66e0a8a3367a745a.mp3"
	if !relay.Shareable(audio) || relay.Cacheable(audio) {
		t.Fatalf("Shareable %v, Cacheable %v; want true, false", relay.Shareable(audio), relay.Cacheable(audio))
	}
	if !relay.Cacheable("https://feeds.example.com/show.rss") {
		t.Fatal("a public feed must stay cacheable")
	}
}

// #6544: a listener's tap on refresh sends ?fresh=1, and "Checked just now"
// must be true. A fresh ask is answered from memory only when the copy was
// downloaded or confirmed in the last minute (by anyone); otherwise the
// publisher is asked, conditionally, and a 304 keeps the copy.
func TestFreshAskRevalidatesACopyOlderThanAMinute(t *testing.T) {
	var full, conditional atomic.Int32
	var version atomic.Int32
	version.Store(1)
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		etag := fmt.Sprintf(`"v%d"`, version.Load())
		if req.Header.Get("If-None-Match") == etag {
			conditional.Add(1)
			w.WriteHeader(http.StatusNotModified)
			return
		}
		full.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Header().Set("ETag", etag)
		fmt.Fprintf(w, "<rss>%d</rss>", version.Load())
	}))
	feed := base + "/feed.rss"
	fresh := relay.WithFresh(context.Background())
	freshBody := func() string {
		t.Helper()
		res, err := r.Fetch(fresh, feed)
		if err != nil {
			t.Fatalf("fresh fetch: %v", err)
		}
		return string(res.Body)
	}

	fetchBody(t, r, feed) // an automatic read fills the memory
	c.Advance(30 * time.Second)
	if got := freshBody(); got != "<rss>1</rss>" || full.Load() != 1 || conditional.Load() != 0 {
		t.Fatalf("fresh within a minute: body %q full=%d conditional=%d, want memory and no request", got, full.Load(), conditional.Load())
	}

	c.Advance(2 * time.Minute) // still inside the 15 minutes an automatic read trusts
	if got := fetchBody(t, r, feed); got != "<rss>1</rss>" || conditional.Load() != 0 {
		t.Fatalf("an automatic read asked the publisher (conditional=%d)", conditional.Load())
	}
	if got := freshBody(); got != "<rss>1</rss>" || full.Load() != 1 || conditional.Load() != 1 {
		t.Fatalf("fresh after a minute: body %q full=%d conditional=%d, want one 304", got, full.Load(), conditional.Load())
	}
	c.Advance(20 * time.Second)
	freshBody() // the 304 just confirmed the copy: no new request
	if conditional.Load() != 1 {
		t.Fatalf("a second tap within a minute of a 304 asked again (conditional=%d)", conditional.Load())
	}

	// The audit's case: a new episode is out while the memory still holds the old feed.
	version.Store(2)
	c.Advance(2 * time.Minute)
	if got := fetchBody(t, r, feed); got != "<rss>1</rss>" {
		t.Fatalf("automatic read within 15 minutes: %q, want the remembered copy", got)
	}
	if got := freshBody(); got != "<rss>2</rss>" {
		t.Fatalf("a tapped refresh got %q while the publisher had <rss>2</rss>", got)
	}
	if got := fetchBody(t, r, feed); got != "<rss>2</rss>" {
		t.Fatalf("the fresh download did not replace the stored copy: %q", got)
	}
}

// A fresh ask never answers the stored copy in place of the publisher: when
// the host is under Retry-After or the ask fails, it answers an error, so the
// page counts the show as "couldn't be checked".
func TestFreshAskNeverAnswersAStaleCopy(t *testing.T) {
	var asked atomic.Int32
	var mode atomic.Int32 // 0 ok, 1 429, 2 500
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		asked.Add(1)
		switch mode.Load() {
		case 1:
			w.Header().Set("Retry-After", "600")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		case 2:
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss>kept</rss>"))
	}))
	fresh := relay.WithFresh(context.Background())
	fetchBody(t, r, base+"/a.rss")

	// The revalidation fails outright.
	mode.Store(2)
	c.Advance(2 * time.Minute)
	if _, err := r.Fetch(fresh, base+"/a.rss"); err != relay.ErrUpstreamStatus {
		t.Fatalf("fresh ask on a failing publisher: %v, want upstream_status", err)
	}

	// The host says to wait: the asker is told busy, not handed the copy.
	mode.Store(1)
	c.Advance(2 * time.Minute)
	if _, err := r.Fetch(fresh, base+"/a.rss"); err != relay.ErrBusy {
		t.Fatalf("fresh ask answered by a 429: %v, want busy", err)
	}
	n := asked.Load()
	c.Advance(2 * time.Minute)
	if _, err := r.Fetch(fresh, base+"/a.rss"); err != relay.ErrBusy {
		t.Fatalf("fresh ask during Retry-After: %v, want busy", err)
	}
	if asked.Load() != n {
		t.Fatalf("a fresh ask went past the host's Retry-After (%d requests)", asked.Load()-n)
	}
	// An automatic read in the same minutes still gets the stored copy, as before.
	if got := fetchBody(t, r, base+"/a.rss"); got != "<rss>kept</rss>" {
		t.Fatalf("automatic read during Retry-After: %q", got)
	}
}

// A fresh ask that joins a fetch already out shares it, and the answer is
// held like any other that downloaded nothing; when that fetch ends on the
// stored copy (the host said wait), the fresh asker gets busy, the other the copy.
func TestFreshAskJoinsAFetchUnderWay(t *testing.T) {
	var full atomic.Int32
	var limited atomic.Bool
	release := make(chan struct{})
	arrived := make(chan struct{}, 4)
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		arrived <- struct{}{}
		<-release
		if limited.Load() {
			w.Header().Set("Retry-After", "600")
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		full.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	join := func(release chan struct{}) (plain, freshErr error) {
		var wg sync.WaitGroup
		wg.Add(2)
		go func() { defer wg.Done(); _, plain = r.Fetch(context.Background(), base+"/j.rss") }()
		<-arrived
		go func() { defer wg.Done(); _, freshErr = r.Fetch(relay.WithFresh(context.Background()), base+"/j.rss") }()
		deadline := time.Now().Add(5 * time.Second)
		for r.Cache.Waiting() < 1 && time.Now().Before(deadline) {
			time.Sleep(time.Millisecond)
		}
		close(release)
		wg.Wait()
		return
	}
	if plain, freshErr := join(release); plain != nil || freshErr != nil || full.Load() != 1 {
		t.Fatalf("joined fetch: plain=%v fresh=%v upstream=%d, want both ok from one fetch", plain, freshErr, full.Load())
	}
	held := len(c.Slept())
	if held < 1 {
		t.Fatal("the fresh asker who joined another's fetch was not held")
	}

	c.Advance(10 * time.Minute)
	fetchBody(t, r, base+"/j.rss") // a hit keeps the entry asked for
	limited.Store(true)
	c.Advance(6 * time.Minute)
	release = make(chan struct{})
	if plain, freshErr := join(release); plain != nil || freshErr != relay.ErrBusy {
		t.Fatalf("fetch ending on the stored copy: plain=%v fresh=%v, want ok and busy", plain, freshErr)
	}
}

// A private-looking link never touches the memory, fresh or not.
func TestFreshAskOnAPrivateLinkPassesThrough(t *testing.T) {
	var n atomic.Int32
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		n.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	fresh := relay.WithFresh(context.Background())
	for range 2 {
		if _, err := r.Fetch(fresh, base+"/feed.rss?token=abc"); err != nil {
			t.Fatal(err)
		}
	}
	if n.Load() != 2 || r.Cache.Len() != 0 {
		t.Fatalf("private link: upstream %d, kept %d", n.Load(), r.Cache.Len())
	}
}

// ?fresh=1 on the relay's own request is what makes an ask fresh; any other
// value, or none, is an ordinary read.
func TestFreshParameterReachesTheCache(t *testing.T) {
	var asked atomic.Int32
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		asked.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	r.Origins = []string{"https://app.test"}
	serve := func(query string) int {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/relay?url="+url.QueryEscape(base+"/f.rss")+query, nil)
		req.Header.Set("Origin", "https://app.test")
		w := httptest.NewRecorder()
		r.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("relay %s: %d %s", query, w.Code, w.Body.String())
		}
		if w.Header().Get("Age") != "" || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("relay %s carries a cache sign: Age=%q Cache-Control=%q", query, w.Header().Get("Age"), w.Header().Get("Cache-Control"))
		}
		return int(asked.Load())
	}
	serve("")
	c.Advance(2 * time.Minute)
	if got := serve("&fresh=0"); got != 1 {
		t.Fatalf("fresh=0 asked the publisher (%d)", got)
	}
	if got := serve(""); got != 1 {
		t.Fatalf("no fresh asked the publisher (%d)", got)
	}
	if got := serve("&fresh=1"); got != 2 {
		t.Fatalf("fresh=1 did not ask the publisher (%d)", got)
	}
}

// The one-request-a-minute floor holds when the publisher refuses us too: a
// fresh ask within a minute of a failed one gets the same error without
// asking again (a publisher blocking us with 403s is the owner's #6458 worry).
func TestFreshAskFloorHoldsAfterAFailure(t *testing.T) {
	var asked atomic.Int32
	var failing atomic.Bool
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		asked.Add(1)
		if failing.Load() {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	fresh := relay.WithFresh(context.Background())
	fetchBody(t, r, base+"/f.rss")
	failing.Store(true)
	c.Advance(2 * time.Minute)
	for i := range 3 {
		if _, err := r.Fetch(fresh, base+"/f.rss"); err != relay.ErrUpstreamStatus {
			t.Fatalf("fresh ask %d on a refusing publisher: %v, want upstream_status", i, err)
		}
		c.Advance(10 * time.Second)
	}
	if asked.Load() != 2 {
		t.Fatalf("three fresh asks within a minute of a refusal asked the publisher %d times, want 1", asked.Load()-1)
	}
	if got := fetchBody(t, r, base+"/f.rss"); got != "<rss/>" {
		t.Fatalf("an automatic read lost the stored copy: %q", got)
	}
	failing.Store(false)
	c.Advance(time.Minute)
	if _, err := r.Fetch(fresh, base+"/f.rss"); err != nil || asked.Load() != 3 {
		t.Fatalf("a minute later a fresh ask did not ask again: err=%v asked=%d", err, asked.Load())
	}
}

// A feed whose address redirects to a host that says Retry-After: the block
// is kept on the feed asked for too, so a fresh tap can't go around it.
func TestFreshAskHonoursRetryAfterBehindARedirect(t *testing.T) {
	var limitedHits atomic.Int32
	var limited atomic.Bool
	var port int
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/vanity.rss" {
			http.Redirect(w, req, "http://other.test:"+strconv.Itoa(port)+"/real.rss", http.StatusFound)
			return
		}
		if limited.Load() {
			limitedHits.Add(1)
			w.Header().Set("Retry-After", "600")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	u, _ := url.Parse(base)
	port, _ = strconv.Atoi(u.Port())
	r.Lookup = fakeDNS(map[string][]string{"feed.test": {"127.0.0.1"}, "other.test": {"127.0.0.1"}})
	fresh := relay.WithFresh(context.Background())
	fetchBody(t, r, base+"/vanity.rss")
	limited.Store(true)
	c.Advance(2 * time.Minute)
	if _, err := r.Fetch(fresh, base+"/vanity.rss"); err != relay.ErrBusy {
		t.Fatalf("fresh ask answered by a 429 behind a redirect: %v, want busy", err)
	}
	for range 3 {
		c.Advance(2 * time.Minute)
		if _, err := r.Fetch(fresh, base+"/vanity.rss"); err != relay.ErrBusy {
			t.Fatalf("fresh ask during the redirect target's Retry-After: %v, want busy", err)
		}
	}
	if limitedHits.Load() != 1 {
		t.Fatalf("the host that said Retry-After was asked %d times, want 1", limitedHits.Load())
	}
}
