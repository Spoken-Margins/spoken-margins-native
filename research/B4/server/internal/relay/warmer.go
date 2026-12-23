package relay

// The standing list (#6458, owner 2026-12-18): a fixed set of widely followed
// public feeds the server keeps warm, so the likeliest feeds are always in
// memory and a cache hit on one says nothing about any listener. It replaces
// random decoy polls, which would add the publisher load the cache exists to
// remove. Off unless smserver is started with -relay-warm; each feed is asked
// about once per -relay-warm-every (3 hours by default), conditionally, at a
// jittered time, and never within a minute of another of the warmer's own
// requests to its host. That gap covers only the warmer: a listener's
// request may reach the same host at any time.

import (
	"context"
	_ "embed"
	"encoding/json"
	"net/url"
	"time"
)

const (
	DefaultWarmInterval = 3 * time.Hour
	DefaultWarmHostGap  = time.Minute
)

//go:embed standing_feeds.json
var standingFeedsJSON []byte

// StandingFeeds returns the checked-in list and the note that says where it
// came from.
func StandingFeeds() (note string, feeds []string) {
	var doc struct {
		Note  string   `json:"note"`
		Feeds []string `json:"feeds"`
	}
	if err := json.Unmarshal(standingFeedsJSON, &doc); err != nil {
		return "", nil
	}
	return doc.Note, doc.Feeds
}

// Warmer keeps the standing list warm in Relay.Cache. Now, Sleep and Rand
// default to the cache's; tests set them.
type Warmer struct {
	Relay    *Relay
	Feeds    []string
	Interval time.Duration
	HostGap  time.Duration
	// Enabled, when set, is asked before each request; false skips that
	// feed's turn (the owner's relay switch is off).
	Enabled func() bool

	Now   func() time.Time
	Sleep func(context.Context, time.Duration) error
	Rand  func() float64
}

// Run warms until ctx ends. A feed that fails Parse or Shareable is skipped.
func (w *Warmer) Run(ctx context.Context) {
	if w.Relay == nil || w.Relay.Cache == nil {
		return
	}
	c := w.Relay.Cache
	c.init()
	w.Relay.init()
	if w.Interval == 0 {
		w.Interval = DefaultWarmInterval
	}
	if w.HostGap == 0 {
		w.HostGap = DefaultWarmHostGap
	}
	if w.Now == nil {
		w.Now = c.Now
	}
	if w.Sleep == nil {
		w.Sleep = c.Sleep
	}
	if w.Rand == nil {
		w.Rand = c.Rand
	}
	type feed struct {
		u   *url.URL
		due time.Time
	}
	var feeds []*feed
	for _, raw := range w.Feeds {
		u, err := w.Relay.Parse(raw)
		if err != nil || !Cacheable(raw) {
			continue
		}
		feeds = append(feeds, &feed{u: u})
	}
	if len(feeds) == 0 {
		return
	}
	// Spread the first round over one interval, each in its own slot.
	start := w.Now()
	for i, f := range feeds {
		f.due = start.Add(time.Duration(float64(w.Interval) * (float64(i) + w.Rand()) / float64(len(feeds))))
	}
	hostLast := map[string]time.Time{}
	for ctx.Err() == nil {
		next := feeds[0]
		for _, f := range feeds[1:] {
			if f.due.Before(next.due) {
				next = f
			}
		}
		now := w.Now()
		if next.due.After(now) {
			if w.Sleep(ctx, next.due.Sub(now)) != nil {
				return
			}
			continue
		}
		// The one-minute gap is between the warmer's own requests only.
		host := next.u.Hostname()
		if last, ok := hostLast[host]; ok && now.Sub(last) < w.HostGap {
			next.due = last.Add(w.HostGap).Add(time.Duration(float64(w.HostGap) * w.Rand()))
			continue
		}
		if w.Enabled == nil || w.Enabled() {
			hostLast[host] = now
			c.warm(ctx, w.Relay, next.u)
		}
		next.due = w.Now().Add(time.Duration(float64(w.Interval) * (0.9 + 0.2*w.Rand())))
	}
}
