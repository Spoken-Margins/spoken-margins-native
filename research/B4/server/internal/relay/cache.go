package relay

// The relay's short memory of public feeds (#6458, owner 2026-12-18): so a
// publisher never sees our server ask for the same feed over and over.
//
//   - Memory only. Nothing is written to disk or logged, and the URL is still
//     written nowhere. The cache is bounded in entries and bytes, oldest-asked
//     out first, so it can't be used to fill the server's memory.
//   - Passive. A listener's request is the only thing that fills or refreshes
//     an entry; the cache makes no request of its own. (The standing list's
//     Warmer, below, is separate and off unless -relay-warm is given.)
//   - Fresh for 15 minutes. After that the next request asks the publisher
//     with If-None-Match / If-Modified-Since, and a 304 keeps the stored copy
//     another 15 minutes.
//   - Dropped after an hour nobody asked for it (Idle). An hour is the
//     per-client relay window and about how often a podcast app polls, so a
//     listener refreshing within it gets a cheap 304, and the server holds
//     the address of a feed nobody wants for at most an hour.
//   - Never a private-looking link (Shareable, the same test that keeps a
//     link out of a packet), a link reached through a redirect from or to
//     one, an answer with Set-Cookie, Cache-Control private, no-store or
//     no-cache, Vary on anything but Accept-Encoding, or anything but a 200.
//     Concurrent requests for a private link never share one fetch either.
//     The owner's rule (#4176): the relay must never hand one listener's
//     private feed to another.
//   - No probing. With about one relay user a week, "is feed X in the
//     cache?" would say what that person follows. So the answer carries no
//     sign of the cache (Cache-Control: no-store to the browser, no Age, no
//     cache header), and an answer that did not download the feed (a hit, a
//     304, a stored copy during Retry-After) is held until about as long as
//     downloading that feed took: the time measured when it was fetched,
//     times a random factor between 0.85 and 1.15. That is the feed's own
//     time from this server, so it matches what a prober would measure for
//     a miss, and the factor keeps it from being one exact number.
//   - Polite. One upstream fetch per URL at a time (concurrent callers share
//     it), and a 429 or 503 with Retry-After stops every request to that host
//     until then (5 minutes for a 429 without one, never more than 6 hours),
//     serving a stored copy meanwhile when there is one.

import (
	"context"
	"math/rand/v2"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	DefaultFresh          = 15 * time.Minute
	DefaultIdle           = time.Hour
	DefaultCacheEntries   = 256
	DefaultCacheBytes     = 96 << 20
	defaultTooManyBackoff = 5 * time.Minute
	maxBackoff            = 6 * time.Hour
	holdMin, holdSpread   = 0.85, 0.30
)

// Cache is safe for concurrent use. The zero value uses the defaults above;
// Now, Sleep and Rand exist for tests.
type Cache struct {
	Fresh      time.Duration
	Idle       time.Duration
	MaxEntries int
	MaxBytes   int64

	Now   func() time.Time
	Sleep func(context.Context, time.Duration) error
	// Rand returns a number in [0, 1).
	Rand func() float64

	once     sync.Once
	mu       sync.Mutex
	entries  map[string]*entry
	bytes    int64
	inflight map[string]*call
	backoff  map[string]time.Time
	standing map[string]bool
	waiters  int
}

type entry struct {
	res          Result
	etag         string
	lastModified string
	took         time.Duration
	freshUntil   time.Time
	lastAsked    time.Time
}

type call struct {
	done chan struct{}
	res  *Result
	err  error
}

type validators struct{ etag, lastModified string }

func (c *Cache) init() {
	c.once.Do(func() {
		if c.Fresh == 0 {
			c.Fresh = DefaultFresh
		}
		if c.Idle == 0 {
			c.Idle = DefaultIdle
		}
		if c.MaxEntries == 0 {
			c.MaxEntries = DefaultCacheEntries
		}
		if c.MaxBytes == 0 {
			c.MaxBytes = DefaultCacheBytes
		}
		if c.Now == nil {
			c.Now = time.Now
		}
		if c.Sleep == nil {
			c.Sleep = func(ctx context.Context, d time.Duration) error {
				t := time.NewTimer(d)
				defer t.Stop()
				select {
				case <-t.C:
					return nil
				case <-ctx.Done():
					return ctx.Err()
				}
			}
		}
		if c.Rand == nil {
			c.Rand = rand.Float64
		}
		c.entries = map[string]*entry{}
		c.inflight = map[string]*call{}
		c.backoff = map[string]time.Time{}
		c.standing = map[string]bool{}
	})
}

// Len and Bytes report the cache's size, for tests and nothing else.
func (c *Cache) Len() int {
	c.init()
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.entries)
}

func (c *Cache) Bytes() int64 {
	c.init()
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.bytes
}

func (c *Cache) waiting() int {
	c.init()
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.waiters
}

// cacheKey is the URL as the publisher sees it: scheme and host in lower
// case, no default port, no fragment (never sent), path and query as given.
func cacheKey(u *url.URL) string {
	k := *u
	k.Scheme = strings.ToLower(k.Scheme)
	host, port := strings.ToLower(k.Hostname()), k.Port()
	if (k.Scheme == "http" && port == "80") || (k.Scheme == "https" && port == "443") {
		port = ""
	}
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if port != "" {
		host += ":" + port
	}
	k.Host = host
	k.Fragment, k.RawFragment = "", ""
	return k.String()
}

func (e *entry) result() *Result {
	r := e.res
	return &r
}

// sweep drops entries nobody asked for within Idle (standing-list entries
// are the warmer's to keep) and Retry-After holds that have passed.
func (c *Cache) sweep(now time.Time) {
	for k, e := range c.entries {
		if !c.standing[k] && now.Sub(e.lastAsked) > c.Idle {
			c.remove(k)
		}
	}
	for h, until := range c.backoff {
		if !now.Before(until) {
			delete(c.backoff, h)
		}
	}
}

func (c *Cache) remove(k string) {
	if e, ok := c.entries[k]; ok {
		c.bytes -= int64(len(e.res.Body))
		delete(c.entries, k)
	}
}

func (c *Cache) store(k string, e *entry) {
	c.remove(k)
	if int64(len(e.res.Body)) > c.MaxBytes {
		return
	}
	c.entries[k] = e
	c.bytes += int64(len(e.res.Body))
	for len(c.entries) > c.MaxEntries || c.bytes > c.MaxBytes {
		oldest := ""
		for key, x := range c.entries {
			if oldest == "" || x.lastAsked.Before(c.entries[oldest].lastAsked) {
				oldest = key
			}
		}
		c.remove(oldest)
	}
}

// hold keeps an answer that downloaded nothing until about as long as
// downloading the feed took (the package comment says why).
func (c *Cache) hold(ctx context.Context, start time.Time, took time.Duration, res *Result) (*Result, error) {
	if took > 0 {
		target := time.Duration(float64(took) * (holdMin + holdSpread*c.Rand()))
		if remaining := target - c.Now().Sub(start); remaining > 0 {
			if err := c.Sleep(ctx, remaining); err != nil {
				return nil, ErrTimeout
			}
		}
	}
	return res, nil
}

// fetch answers a shareable URL through the cache. The caller holds a slot,
// so a hit counts toward "busy" exactly as a fetch does.
func (c *Cache) fetch(ctx context.Context, r *Relay, u *url.URL) (*Result, error) {
	c.init()
	key := cacheKey(u)
	start := c.Now()
	c.mu.Lock()
	c.sweep(start)
	e := c.entries[key]
	if e != nil {
		e.lastAsked = start
		if start.Before(e.freshUntil) {
			res, took := e.result(), e.took
			c.mu.Unlock()
			return c.hold(ctx, start, took, res)
		}
	}
	if until, ok := c.backoff[strings.ToLower(u.Hostname())]; ok && start.Before(until) {
		if e != nil {
			res, took := e.result(), e.took
			c.mu.Unlock()
			return c.hold(ctx, start, took, res)
		}
		c.mu.Unlock()
		return nil, ErrUpstreamStatus
	}
	if cl := c.inflight[key]; cl != nil {
		c.waiters++
		c.mu.Unlock()
		defer func() { c.mu.Lock(); c.waiters--; c.mu.Unlock() }()
		select {
		case <-cl.done:
			return cl.res, cl.err
		case <-ctx.Done():
			return nil, ErrTimeout
		}
	}
	cl := &call{done: make(chan struct{})}
	c.inflight[key] = cl
	var cond *validators
	if e != nil && (e.etag != "" || e.lastModified != "") {
		cond = &validators{e.etag, e.lastModified}
	}
	c.mu.Unlock()

	res, err, took := c.refresh(ctx, r, u, key, cond, start)

	c.mu.Lock()
	delete(c.inflight, key)
	cl.res, cl.err = res, err
	close(cl.done)
	c.mu.Unlock()
	if err != nil {
		return nil, err
	}
	return c.hold(ctx, start, took, res)
}

// refresh asks the publisher, conditionally when cond is set, and updates
// the entry. took is non-zero when the answer downloaded nothing and must be
// held.
func (c *Cache) refresh(ctx context.Context, r *Relay, u *url.URL, key string, cond *validators, start time.Time) (*Result, error, time.Duration) {
	up, err := r.upstream(ctx, u, cond)
	now := c.Now()
	if err != nil {
		return nil, err, 0
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	e := c.entries[key]
	switch {
	case up.status == http.StatusNotModified:
		if e == nil || cond == nil {
			return nil, ErrUpstreamStatus, 0
		}
		e.freshUntil = now.Add(c.Fresh)
		return e.result(), nil, e.took
	case up.status == http.StatusTooManyRequests || up.status == http.StatusServiceUnavailable:
		wait := retryAfter(up.header.Get("Retry-After"), now)
		if wait == 0 && up.status == http.StatusTooManyRequests {
			wait = defaultTooManyBackoff
		}
		if wait > maxBackoff {
			wait = maxBackoff
		}
		if wait > 0 {
			c.backoff[strings.ToLower(u.Hostname())] = now.Add(wait)
		}
		if e != nil {
			return e.result(), nil, e.took
		}
		return nil, ErrUpstreamStatus, 0
	}
	if storable(up) {
		lastAsked := now
		if e != nil {
			lastAsked = e.lastAsked
		}
		c.store(key, &entry{
			res:          *up.result,
			etag:         up.header.Get("ETag"),
			lastModified: up.header.Get("Last-Modified"),
			took:         now.Sub(start),
			freshUntil:   now.Add(c.Fresh),
			lastAsked:    lastAsked,
		})
	} else {
		c.remove(key)
	}
	return up.result, nil, 0
}

// storable is every "never keep" rule in the package comment.
func storable(up *upstreamAnswer) bool {
	if up.status != http.StatusOK || up.privateHop || !Shareable(up.result.FinalURL) {
		return false
	}
	h := up.header
	if len(h.Values("Set-Cookie")) > 0 {
		return false
	}
	for _, v := range h.Values("Cache-Control") {
		for _, d := range strings.Split(v, ",") {
			d = strings.ToLower(strings.TrimSpace(d))
			if i := strings.IndexAny(d, "= "); i >= 0 {
				d = d[:i]
			}
			if d == "no-store" || d == "private" || d == "no-cache" {
				return false
			}
		}
	}
	for _, v := range h.Values("Vary") {
		for _, f := range strings.Split(v, ",") {
			if f = strings.ToLower(strings.TrimSpace(f)); f != "" && f != "accept-encoding" {
				return false
			}
		}
	}
	return true
}

// retryAfter reads seconds or an HTTP date; 0 when absent or unreadable.
func retryAfter(v string, now time.Time) time.Duration {
	v = strings.TrimSpace(v)
	if v == "" {
		return 0
	}
	if n, err := strconv.Atoi(v); err == nil {
		if n <= 0 {
			return 0
		}
		return time.Duration(n) * time.Second
	}
	if t, err := http.ParseTime(v); err == nil && t.After(now) {
		return t.Sub(now)
	}
	return 0
}

// warm refreshes one standing-list feed for the Warmer: no slot, no hold, and
// nothing when the host asked us to wait or a listener's fetch is under way.
func (c *Cache) warm(ctx context.Context, r *Relay, u *url.URL) {
	c.init()
	key := cacheKey(u)
	now := c.Now()
	c.mu.Lock()
	c.standing[key] = true
	c.sweep(now)
	if until, ok := c.backoff[strings.ToLower(u.Hostname())]; ok && now.Before(until) {
		c.mu.Unlock()
		return
	}
	if c.inflight[key] != nil {
		c.mu.Unlock()
		return
	}
	cl := &call{done: make(chan struct{})}
	c.inflight[key] = cl
	var cond *validators
	if e := c.entries[key]; e != nil && (e.etag != "" || e.lastModified != "") {
		cond = &validators{e.etag, e.lastModified}
	}
	c.mu.Unlock()
	res, err, _ := c.refresh(ctx, r, u, key, cond, now)
	c.mu.Lock()
	delete(c.inflight, key)
	cl.res, cl.err = res, err
	close(cl.done)
	c.mu.Unlock()
}
