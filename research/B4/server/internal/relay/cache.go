package relay

// The relay's short memory of public feeds (#6458, owner 2026-12-18): so a
// publisher never sees our server ask for the same feed over and over.
//
//   - Memory only. Nothing is written to disk or logged, and the URL is still
//     written nowhere. The cache is bounded in entries and bytes (bodies,
//     keys and validators all counted), oldest-asked out first, so it can't
//     be used to fill the server's memory.
//   - Feeds only: RSS, Atom, JSON Feed and XML. A web page goes straight
//     through and is never kept, since a page that changes per response
//     would give a hit away by its content.
//   - Passive. A listener's request is the only thing that fills or refreshes
//     an entry; the cache makes no request of its own. (The standing list's
//     Warmer is separate and off unless -relay-warm is given.)
//   - Fresh for 15 minutes. After that the next request asks the publisher
//     with If-None-Match / If-Modified-Since, and a 304 keeps the stored copy
//     another 15 minutes.
//   - Dropped 15 minutes after the last ask (Idle), by a sweep that runs
//     every minute whether or not anyone asks (Run), so a feed nobody asks
//     for again is gone within about half an hour of being fetched.
//   - A fresh ask (?fresh=1, sent only when a listener taps refresh, #6544)
//     is answered from memory only if that copy was downloaded or confirmed
//     with a 304 in the last minute (FreshFloor), by anyone, or by joining a
//     fetch already under way; otherwise it asks the publisher as a request
//     past 15 minutes would. The floor is global, not per caller, since
//     anyone can send the parameter: at most one conditional request per feed
//     a minute. A fresh ask that can't reach the publisher (an error, or the
//     host under Retry-After) answers the error, never the stored copy, so
//     the page never calls a feed "checked just now" when it wasn't; within
//     a minute of such a failure a fresh ask gets the same answer without
//     asking again, so the floor holds for a publisher that refuses us too.
//     A Retry-After also blocks the feed that was asked for, not only the
//     host that answered, so a redirect can't lead around it. A fresh answer
//     looks like any other: no Age, the same hold.
//   - Never kept past half an hour (MaxAge), however often it is asked for:
//     a 304 extends freshness, not the age of the copy, so the next request
//     after that downloads the feed whole. The standing list is the one
//     exception: its copies are the warmer's to keep.
//   - Never a private-looking link (Shareable, the same test that keeps a
//     link out of a packet), a link reached through a redirect from or to
//     one, an answer with Set-Cookie, Cache-Control private, no-store or
//     no-cache, Vary on anything but Accept-Encoding, or anything but a 200.
//     Concurrent requests for a private link never share one fetch either.
//     The owner's rule (#4176): the relay must never hand one listener's
//     private feed to another.
//   - Less to probe. With about one relay user a week, "is feed X in the
//     cache?" would say what that person follows. The answer carries no sign
//     of the cache (Cache-Control: no-store to the browser, no Age, no cache
//     header), and an answer that downloaded nothing (a hit, a 304, a caller
//     who joined another's fetch, a stored copy or a refusal during
//     Retry-After) is held until about as long as downloading took: that
//     feed's own measured time, or a recent fetch's when there is none,
//     times a random factor between 0.85 and 1.15. What it doesn't cover: a
//     304 or a share of another's fetch that is itself slower than the
//     draw, a feed whose content changes between two reads within 15
//     minutes, and our own server, which sees every address as it is asked.
//     Stored copies need no fetch slot, so they are still served while
//     every slot is taken. A network's share of requests (relay.go, seats)
//     is counted the same whether or not a copy is stored.
//   - Polite. One upstream fetch per URL at a time (concurrent callers share
//     it, and the fetch outlives a caller who leaves while another waits for
//     it; when the last one leaves it is stopped). A 429 or 503 with
//     Retry-After stops every request to the address that answered it, and
//     for the address asked for when a redirect led there, until then (5
//     minutes for a 429 without one, never more than 10 minutes). The whole
//     host is left alone once two of its addresses have answered so. A
//     stored copy is served meanwhile when there is one.

import (
	"context"
	"math/rand/v2"
	"mime"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	DefaultFresh = 15 * time.Minute
	DefaultIdle  = 15 * time.Minute
	// DefaultMaxAge is a SweepEvery short of the half hour listeners are
	// told, so a copy is gone by then even if the sweep has just run.
	DefaultMaxAge         = 30*time.Minute - SweepEvery
	DefaultCacheEntries   = 256
	DefaultCacheBytes     = 96 << 20
	SweepEvery            = time.Minute
	defaultTooManyBackoff = 5 * time.Minute
	maxBackoff            = 10 * time.Minute
	maxValidator          = 1 << 10
	holdMin, holdSpread   = 0.85, 0.30
	// defaultTook is the hold when no fetch has been timed yet.
	defaultTook = time.Second
	recentTooks = 32
)

// FreshFloor is how recently a copy must have been downloaded or confirmed
// to answer a fresh ask: the web page's "just now" (#6544).
const FreshFloor = time.Minute

// feedTypes are the relayed types the cache may keep; pages are left out.
var feedTypes = map[string]bool{
	"application/rss+xml":   true,
	"application/atom+xml":  true,
	"application/feed+json": true,
	"application/xml":       true,
	"text/xml":              true,
}

// Cache is safe for concurrent use. The zero value uses the defaults above;
// Now, Sleep and Rand exist for tests.
type Cache struct {
	Fresh      time.Duration
	Idle       time.Duration
	MaxAge     time.Duration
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
	// refused is when each address (path) of a host that answered 429 or 503
	// may be asked again; asked is the same for a feed (cacheKey) a redirect
	// led from.
	refused  map[string]map[string]time.Time
	asked    map[string]time.Time
	standing map[string]bool
	waiters  int
	// tooks are recent full-download times, durations only (no URL), to
	// hold an answer that has no feed time of its own.
	tooks []time.Duration
}

type entry struct {
	res          Result
	etag         string
	lastModified string
	took         time.Duration
	freshUntil   time.Time
	lastAsked    time.Time
	// storedAt is when the body was downloaded; a 304 leaves it alone.
	storedAt time.Time
	// confirmedAt is when the publisher last gave or confirmed this copy
	// (a download or a 304), for a fresh ask.
	confirmedAt time.Time
	// failedAt and failedErr are this feed's last ask that the publisher
	// didn't answer with the feed (an error, or a 429/503), so a fresh ask
	// within FreshFloor of it gets the same answer without asking again.
	failedAt  time.Time
	failedErr error
	size      int64
}

type call struct {
	done chan struct{}
	res  *Result
	err  error
	took time.Duration
	// stale is true when res is the stored copy, answered because the
	// host said to wait; a fresh ask turns it down.
	stale bool
	// refs is how many callers still want the answer; stop ends the fetch
	// when none does. Guarded by Cache.mu.
	refs int
	stop func()
}

// leave is one caller of cl going away. The last one stops the fetch, and
// the next caller for that feed starts its own.
func (c *Cache) leave(key string, cl *call) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if cl.refs--; cl.refs > 0 {
		return
	}
	cl.stop()
	if c.inflight[key] == cl {
		delete(c.inflight, key)
	}
}

// finish hands cl's answer to everyone waiting on it.
func (c *Cache) finish(key string, cl *call, res *Result, err error, took time.Duration, stale bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.inflight[key] == cl {
		delete(c.inflight, key)
	}
	cl.res, cl.err, cl.took, cl.stale = res, err, took, stale
	close(cl.done)
}

// refuse records that the address final answered 429 or 503 when the feed
// key was asked for. Called with c.mu held.
func (c *Cache) refuse(key string, asked, final *url.URL, until time.Time) {
	host := strings.ToLower(final.Hostname())
	if c.refused[host] == nil {
		c.refused[host] = map[string]time.Time{}
	}
	c.refused[host][final.EscapedPath()] = until
	if final.String() != asked.String() {
		c.asked[key] = until
	}
}

// heldUntil is when the feed key at u may be asked for again, zero when now:
// its own address's Retry-After, or the host's once two addresses have been
// refused. Called with c.mu held.
func (c *Cache) heldUntil(key string, u *url.URL, now time.Time) time.Time {
	until := c.asked[key]
	paths := c.refused[strings.ToLower(u.Hostname())]
	if t := paths[u.EscapedPath()]; t.After(until) {
		until = t
	}
	// The host is held while two addresses are, so until the second latest.
	var latest, second time.Time
	for _, t := range paths {
		if t.After(latest) {
			latest, second = t, latest
		} else if t.After(second) {
			second = t
		}
	}
	if second.After(until) {
		until = second
	}
	if !now.Before(until) {
		return time.Time{}
	}
	return until
}

type freshKey struct{}

// WithFresh marks a request as a fresh ask (the package comment says what
// that means). ServeHTTP sets it for ?fresh=1.
func WithFresh(ctx context.Context) context.Context {
	return context.WithValue(ctx, freshKey{}, true)
}

func freshAsked(ctx context.Context) bool {
	v, _ := ctx.Value(freshKey{}).(bool)
	return v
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
		if c.MaxAge == 0 {
			c.MaxAge = DefaultMaxAge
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
		c.refused = map[string]map[string]time.Time{}
		c.asked = map[string]time.Time{}
		c.standing = map[string]bool{}
	})
}

// Run sweeps every SweepEvery until ctx ends, so an entry nobody asks for
// again is dropped on time even when no request comes. smserver runs it on
// the server's context.
func (c *Cache) Run(ctx context.Context) {
	c.init()
	for ctx.Err() == nil {
		if c.Sleep(ctx, SweepEvery) != nil {
			return
		}
		c.mu.Lock()
		c.sweep(c.Now())
		c.mu.Unlock()
	}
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

// sweep drops entries nobody asked for within Idle or downloaded MaxAge ago
// (standing-list entries are the warmer's to keep) and Retry-After holds that
// have passed.
func (c *Cache) sweep(now time.Time) {
	for k, e := range c.entries {
		if !c.standing[k] && (now.Sub(e.lastAsked) > c.Idle || now.Sub(e.storedAt) >= c.MaxAge) {
			c.remove(k)
		}
	}
	for h, paths := range c.refused {
		for p, until := range paths {
			if !now.Before(until) {
				delete(paths, p)
			}
		}
		if len(paths) == 0 {
			delete(c.refused, h)
		}
	}
	for k, until := range c.asked {
		if !now.Before(until) {
			delete(c.asked, k)
		}
	}
}

func (c *Cache) remove(k string) {
	if e, ok := c.entries[k]; ok {
		c.bytes -= e.size
		delete(c.entries, k)
	}
}

func (c *Cache) store(k string, e *entry) {
	c.remove(k)
	e.size = int64(len(k) + len(e.res.Body) + len(e.res.FinalURL) + len(e.res.ContentType) + len(e.etag) + len(e.lastModified))
	if e.size > c.MaxBytes {
		return
	}
	c.entries[k] = e
	c.bytes += e.size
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

func (c *Cache) noteTook(d time.Duration) {
	if d <= 0 {
		return
	}
	c.tooks = append(c.tooks, d)
	if len(c.tooks) > recentTooks {
		c.tooks = c.tooks[len(c.tooks)-recentTooks:]
	}
}

// typicalTook draws a recent fetch time, for an answer with none of its own.
// Called with c.mu held.
func (c *Cache) typicalTook() time.Duration {
	if len(c.tooks) == 0 {
		return defaultTook
	}
	i := int(c.Rand() * float64(len(c.tooks)))
	if i >= len(c.tooks) {
		i = len(c.tooks) - 1
	}
	return c.tooks[i]
}

// hold keeps an answer that downloaded nothing until about as long as
// downloading the feed took (the package comment says why).
func (c *Cache) hold(ctx context.Context, start time.Time, took time.Duration) error {
	if took <= 0 {
		return nil
	}
	target := time.Duration(float64(took) * (holdMin + holdSpread*c.Rand()))
	if remaining := target - c.Now().Sub(start); remaining > 0 {
		if err := c.Sleep(ctx, remaining); err != nil {
			return ErrTimeout
		}
	}
	return nil
}

func (c *Cache) held(ctx context.Context, start time.Time, took time.Duration, res *Result, err error) (*Result, error) {
	if herr := c.hold(ctx, start, took); herr != nil {
		return nil, herr
	}
	return res, err
}

// fetch answers a shareable URL through the cache. The caller holds a seat;
// only the one that asks the publisher takes a slot, waiting until giveUp.
func (c *Cache) fetch(ctx context.Context, r *Relay, u *url.URL, giveUp time.Time) (*Result, error) {
	c.init()
	key := cacheKey(u)
	fresh := freshAsked(ctx)
	start := c.Now()
	c.mu.Lock()
	c.sweep(start)
	e := c.entries[key]
	if e != nil {
		e.lastAsked = start
		if (fresh && start.Sub(e.confirmedAt) < FreshFloor) || (!fresh && start.Before(e.freshUntil)) {
			res, took := e.result(), e.took
			c.mu.Unlock()
			return c.held(ctx, start, took, res, nil)
		}
		if fresh && e.failedErr != nil && start.Sub(e.failedAt) < FreshFloor {
			err, took := e.failedErr, e.took
			c.mu.Unlock()
			return c.held(ctx, start, took, nil, err)
		}
	}
	if !c.heldUntil(key, u, start).IsZero() {
		if fresh {
			took := c.typicalTook()
			if e != nil {
				took = e.took
			}
			c.mu.Unlock()
			return c.held(ctx, start, took, nil, ErrBusy)
		}
		if e != nil {
			res, took := e.result(), e.took
			c.mu.Unlock()
			return c.held(ctx, start, took, res, nil)
		}
		took := c.typicalTook()
		c.mu.Unlock()
		return c.held(ctx, start, took, nil, ErrUpstreamStatus)
	}
	if cl := c.inflight[key]; cl != nil {
		c.waiters++
		cl.refs++
		c.mu.Unlock()
		defer func() { c.mu.Lock(); c.waiters--; c.mu.Unlock() }()
		select {
		case <-cl.done:
		case <-ctx.Done():
			c.leave(key, cl)
			return nil, ErrTimeout
		}
		took := cl.took
		if took <= 0 {
			c.mu.Lock()
			took = c.typicalTook()
			c.mu.Unlock()
		}
		if fresh && cl.stale {
			return c.held(ctx, start, took, nil, ErrBusy)
		}
		return c.held(ctx, start, took, cl.res, cl.err)
	}
	// The fetch is shared, so it must not end when this caller leaves while
	// another waits; the relay's own timeout still bounds it.
	shared, stop := context.WithCancel(context.WithoutCancel(ctx))
	defer stop()
	cl := &call{done: make(chan struct{}), refs: 1, stop: stop}
	c.inflight[key] = cl
	var cond *validators
	if e != nil && (e.etag != "" || e.lastModified != "") {
		cond = &validators{e.etag, e.lastModified}
	}
	c.mu.Unlock()

	stayed := context.AfterFunc(ctx, func() { c.leave(key, cl) })
	defer stayed()
	free, err := r.takeSlot(shared, giveUp)
	if err != nil {
		c.finish(key, cl, nil, err, 0, false)
		return nil, err
	}
	res, err, holdFor, took, stale := c.refresh(shared, r, u, key, cond, start)
	free()
	c.finish(key, cl, res, err, took, stale)
	if err != nil {
		return nil, err
	}
	if fresh && stale {
		return c.held(ctx, start, holdFor, nil, ErrBusy)
	}
	return c.held(ctx, start, holdFor, res, nil)
}

// refresh asks the publisher, conditionally when cond is set, and updates
// the entry. holdFor is non-zero when the answer downloaded nothing and must
// be held; took is the feed's download time, for callers who shared it.
// stale is true when res is the stored copy because the host said to wait.
func (c *Cache) refresh(ctx context.Context, r *Relay, u *url.URL, key string, cond *validators, start time.Time) (res *Result, err error, holdFor, took time.Duration, stale bool) {
	up, err := r.upstream(ctx, u, cond)
	if err == nil && up.status == http.StatusNotModified {
		c.mu.Lock()
		e := c.entries[key]
		if e != nil {
			now := c.Now()
			e.freshUntil = now.Add(c.Fresh)
			e.confirmedAt = now
			e.failedErr = nil
			res, took := e.result(), e.took
			c.mu.Unlock()
			return res, nil, took, took, false
		}
		c.mu.Unlock()
		// The entry was dropped while the request was out: fetch it whole.
		up, err = r.upstream(ctx, u, nil)
	}
	now := c.Now()
	c.mu.Lock()
	defer c.mu.Unlock()
	e := c.entries[key]
	if err != nil {
		// A fetch stopped because everyone left says nothing about the feed.
		if e != nil && ctx.Err() == nil {
			e.failedAt, e.failedErr = now, err
		}
		return nil, err, 0, 0, false
	}
	switch up.status {
	case http.StatusNotModified:
		return nil, ErrUpstreamStatus, 0, 0, false
	case http.StatusTooManyRequests, http.StatusServiceUnavailable:
		wait := retryAfter(up.header.Get("Retry-After"), now)
		if wait == 0 && up.status == http.StatusTooManyRequests {
			wait = defaultTooManyBackoff
		}
		if wait > maxBackoff {
			wait = maxBackoff
		}
		if wait > 0 {
			c.refuse(key, u, up.final, now.Add(wait))
		}
		if e != nil {
			e.failedAt, e.failedErr = now, ErrBusy
			return e.result(), nil, e.took, e.took, true
		}
		return nil, ErrUpstreamStatus, 0, 0, false
	}
	took = now.Sub(start)
	c.noteTook(took)
	if storable(up) {
		lastAsked := now
		if e != nil {
			lastAsked = e.lastAsked
		}
		etag, lastModified := up.header.Get("ETag"), up.header.Get("Last-Modified")
		if len(etag) > maxValidator {
			etag = ""
		}
		if len(lastModified) > maxValidator {
			lastModified = ""
		}
		c.store(key, &entry{
			res:          *up.result,
			etag:         etag,
			lastModified: lastModified,
			took:         took,
			freshUntil:   now.Add(c.Fresh),
			lastAsked:    lastAsked,
			storedAt:     now,
			confirmedAt:  now,
		})
	} else {
		c.remove(key)
	}
	return up.result, nil, 0, took, false
}

// storable is every "never keep" rule in the package comment.
func storable(up *upstreamAnswer) bool {
	if up.status != http.StatusOK || up.result == nil || up.privateHop || !Cacheable(up.result.FinalURL) {
		return false
	}
	if media, _, err := mime.ParseMediaType(up.result.ContentType); err != nil || !feedTypes[media] {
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
	if !c.heldUntil(key, u, now).IsZero() {
		c.mu.Unlock()
		return
	}
	if c.inflight[key] != nil {
		c.mu.Unlock()
		return
	}
	// The warmer wants the answer whoever leaves, so its fetch is never stopped.
	cl := &call{done: make(chan struct{}), refs: 1, stop: func() {}}
	c.inflight[key] = cl
	var cond *validators
	if e := c.entries[key]; e != nil && (e.etag != "" || e.lastModified != "") {
		cond = &validators{e.etag, e.lastModified}
	}
	c.mu.Unlock()
	res, err, _, took, stale := c.refresh(ctx, r, u, key, cond, now)
	c.finish(key, cl, res, err, took, stale)
}
