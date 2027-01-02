// Package fairslots shares a small pool of slots between client networks, so the clients of one network
// can't leave everyone else waiting.
//
// A network may hold several slots while the pool is quiet: a household, or people behind one carrier
// address, can use the service at the same time. Once half the pool is taken, a network that already holds a
// slot gets no more, so what is left goes to networks that hold none.
//
// Keys are whatever the caller makes of a network (the API passes keyed hashes), held only while a slot is.
package fairslots

import (
	"context"
	"sync"
	"time"
)

// Client is who asks for a slot. An empty Key or Wide is not counted.
type Client struct {
	// Key is one client network: an IPv4 address or an IPv6 /64.
	Key string
	// Wide is the larger network around an IPv6 Key (its /48), or empty.
	Wide string
	// Known is a client that has shown something the server gave out, and may use the slots kept in Reserve.
	Known bool
}

// Pool is safe for concurrent use. Set its fields before the first Take.
type Pool struct {
	// Total is every slot. Zero means no limit on the pool as a whole.
	Total int
	// Reserve is how many of Total only a Known client may take.
	Reserve int
	// PerKey and PerWide are the most one network may hold. Zero means no limit.
	PerKey, PerWide int
	// Crowded overrides the half-full test, for a pool that follows another's.
	Crowded func() bool

	mu      sync.Mutex
	used    int
	unknown int
	held    map[string]int
	wide    map[string]int
	changed chan struct{}
}

// Busy reports whether half the pool or more is taken.
func (p *Pool) Busy() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.busyLocked()
}

func (p *Pool) busyLocked() bool { return p.Total > 0 && p.used*2 >= p.Total }

// Used is how many slots are taken now.
func (p *Pool) Used() int {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.used
}

// Try takes a slot for c now, or reports false. release may be called more than once.
func (p *Pool) Try(c Client) (release func(), ok bool) {
	release, ok, _ = p.try(c)
	return release, ok
}

// Take is Try that waits up to wait for a slot, and stops waiting when ctx ends.
func (p *Pool) Take(ctx context.Context, c Client, wait time.Duration) (release func(), ok bool) {
	release, ok, changed := p.try(c)
	if ok || wait <= 0 {
		return release, ok
	}
	timer := time.NewTimer(wait)
	defer timer.Stop()
	for {
		select {
		case <-changed:
		case <-timer.C:
			return nil, false
		case <-ctx.Done():
			return nil, false
		}
		if release, ok, changed = p.try(c); ok {
			return release, true
		}
	}
}

// Wake makes every waiting Take look again, for a pool whose Crowded depends on something else.
func (p *Pool) Wake() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.wakeLocked()
}

func (p *Pool) wakeLocked() {
	if p.changed != nil {
		close(p.changed)
		p.changed = nil
	}
}

// try also returns the channel that closes at the next change, read under the same lock as the refusal, so
// a slot freed in between is never missed.
func (p *Pool) try(c Client) (func(), bool, <-chan struct{}) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.changed == nil {
		p.changed = make(chan struct{})
	}
	if !p.fitsLocked(c) {
		return nil, false, p.changed
	}
	if p.held == nil {
		p.held, p.wide = map[string]int{}, map[string]int{}
	}
	p.used++
	if !c.Known {
		p.unknown++
	}
	add(p.held, c.Key, 1)
	add(p.wide, c.Wide, 1)
	var once sync.Once
	return func() {
		once.Do(func() {
			p.mu.Lock()
			defer p.mu.Unlock()
			p.used--
			if !c.Known {
				p.unknown--
			}
			add(p.held, c.Key, -1)
			add(p.wide, c.Wide, -1)
			p.wakeLocked()
		})
	}, true, nil
}

func (p *Pool) fitsLocked(c Client) bool {
	if p.Total > 0 && (p.used >= p.Total || (!c.Known && p.unknown >= p.Total-p.Reserve)) {
		return false
	}
	held := p.held[c.Key]
	if c.Key == "" {
		held = 0
	}
	if p.PerKey > 0 && held >= p.PerKey {
		return false
	}
	if p.PerWide > 0 && c.Wide != "" && p.wide[c.Wide] >= p.PerWide {
		return false
	}
	if held == 0 {
		return true
	}
	if p.Crowded != nil {
		return !p.Crowded()
	}
	return !p.busyLocked()
}

func add(m map[string]int, key string, n int) {
	if key == "" {
		return
	}
	if m[key] += n; m[key] <= 0 {
		delete(m, key)
	}
}
