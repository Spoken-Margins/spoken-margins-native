package main

import (
	"context"
	"log"
	"path/filepath"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/clubs"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/maps"
	"spokenmargins.dev/bridge/internal/relay"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
	"spokenmargins.dev/bridge/internal/senders"
	"spokenmargins.dev/bridge/internal/store"
	"spokenmargins.dev/bridge/internal/stories"
	"spokenmargins.dev/bridge/internal/tokens"
)

// hourlyServer is what the server itself writes out and forgets each hour.
type hourlyServer interface {
	Flush() error
	ForgetEndedAudienceReporters(time.Time)
}

// cleanups is everything serve deletes, writes out or forgets on a clock. A nil store is one that could not
// be opened or is switched off; its jobs are skipped.
type cleanups struct {
	stateDir string
	idleDays int

	server   hourlyServer
	installs *store.Store
	links    *links.Store
	clubs    *clubs.Store
	reports  *reports.Store
	senders  *senders.Store
	issuer   *tokens.Issuer
	stories  *stories.Store
	maps     *maps.Store
	cache    *relay.Cache
}

// cleanupsFor takes the same stores the server serves from.
func cleanupsFor(srv *api.Server, stateDir string, idleDays int) cleanups {
	c := cleanups{
		stateDir: stateDir,
		idleDays: idleDays,
		server:   srv,
		installs: srv.Store,
		links:    srv.Links,
		clubs:    srv.Clubs,
		reports:  srv.Reports,
		senders:  srv.Senders,
		issuer:   srv.Tokens,
		stories:  srv.Stories,
		maps:     srv.MapStore,
	}
	if srv.Relay != nil {
		c.cache = srv.Relay.Cache
	}
	return c
}

// newTicker starts the clock for one named job and returns how to stop it. Tests send the ticks themselves.
type newTicker func(job string, every time.Duration) (<-chan time.Time, func())

func realTicker(_ string, every time.Duration) (<-chan time.Time, func()) {
	t := time.NewTicker(every)
	return t.C, t.Stop
}

// start sweeps old transcripts before it returns, then runs each job on its clock until ctx ends.
func (c cleanups) start(ctx context.Context, tick newTicker) {
	c.sweepTranscripts()
	if c.stories != nil {
		// Story items last 24 hours (story-protocol.md section 5): sweep every hour, not with the daily purge.
		go func() {
			ticks, stop := tick("stories", time.Hour)
			defer stop()
			c.sweepStories()
			onEach(ctx, ticks, c.sweepStories)
		}()
	}
	if c.cache != nil {
		// Forgets idle feeds on time even when nobody asks again (#6458).
		go c.cache.Run(ctx)
	}
	go func() {
		c.daily()
		ticks, stop := tick("daily", 24*time.Hour)
		defer stop()
		onEach(ctx, ticks, c.daily)
	}()
	go func() {
		// Logs and install records are written once an hour, never per request.
		ticks, stop := tick("hourly", time.Hour)
		defer stop()
		onEach(ctx, ticks, c.hourly)
	}()
}

func onEach(ctx context.Context, ticks <-chan time.Time, job func()) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticks:
			job()
		}
	}
}

func (c cleanups) sweepTranscripts() {
	sweepLog("maps: swept %d old transcripts", "maps: transcript sweep")(c.maps.Sweep(time.Now(), maps.TranscriptMaxAge))
}

func (c cleanups) sweepStories() {
	if err := c.stories.Sweep(); err != nil {
		log.Print("stories: hourly sweep failed")
	}
}

func (c cleanups) daily() {
	if c.links != nil {
		sweepLog("links: swept %d expired packets", "links: daily sweep")(c.links.Sweep(time.Now()))
		sweepLog("links: deleted %d held links at one year", "links: held-link sweep")(c.links.SweepHeld(time.Now()))
	}
	if c.clubs != nil {
		sweepLog("clubs: ended %d expired clubs", "clubs: daily sweep")(c.clubs.Sweep(time.Now()))
		sweepLog("clubs: deleted %d held clubs at one year", "clubs: held-club sweep")(c.clubs.SweepHeld(time.Now()))
	}
	if c.reports != nil {
		cfg := reportrules.DefaultConfig()
		sweepLog("reports: deleted %d records past 90 days", "reports: daily sweep")(c.reports.Sweep(time.Now(), cfg.ReasonWindow, cfg.StrikeWindow))
	}
	if c.senders != nil {
		sweepLog("senders: deleted %d expired ties and settled senders", "senders: daily sweep")(c.senders.Sweep(reportrules.DefaultConfig(), time.Now()))
	}
	sweepLog("purged %d idle install records", "purge")(c.installs.Purge(time.Now(), c.idleDays))
	if c.issuer != nil {
		sweepLog("tokens: pruned %d expired key months", "tokens: prune")(c.issuer.Prune(time.Now()))
	}
	if _, err := store.PruneHourLog(filepath.Join(c.stateDir, "abuse.log"), time.Now(), abuseLogDays); err != nil {
		log.Printf("abuse log prune failed: %v", err)
	}
}

func (c cleanups) hourly() {
	if err := c.server.Flush(); err != nil {
		log.Printf("hourly flush failed: %v", err)
	}
	c.server.ForgetEndedAudienceReporters(time.Now())
	// Hourly, with a 23-hour limit, so no transcript outlives a day.
	c.sweepTranscripts()
}
