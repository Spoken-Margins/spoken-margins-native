// smserver is the Spoken Margins server (bridge stream, M1 skeleton).
//
//	smserver serve   -state DIR -public DIR [-listen 127.0.0.1:8795] [-attest-root PEM] [-allow-development] [-relay-origins https://web.example] [-link-origins https://web.example]
//	smserver block   -state DIR TAG      refuse one install from now on
//	smserver unblock -state DIR TAG
//	smserver switch  -public DIR [-minimum-build N] SERVICE on|off   the kill switch
//	smserver purge   -state DIR [-idle-days 90]
//	smserver validate-manifest FILE
//	smserver publish-manifest -public DIR FILE   the only way the manifest should change
//	smserver takedown-map -state DIR EPISODEKEY   delete a listening map at once and keep it down
//	smserver hold    -state DIR -report REPORTID [-link-file FILE|-] ID   hold a CyberTipline-reported link for a year
//	smserver show-reported-link -state DIR ID   print the reported links of a held link, never its content
//	smserver release-hold -state DIR -reason TEXT ID   end a hold early and delete the held copy
//	smserver make-test-ca DIR            a fake Apple CA for local testing
//	smserver replies count -state DIR    how many reply boxes there are and how many have an answer, naming none
//
// Admin is CLI-only, on the box: there is no remote admin endpoint to attack.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/appattest"
	"spokenmargins.dev/bridge/internal/appattest/fakeattest"
	"spokenmargins.dev/bridge/internal/audience"
	"spokenmargins.dev/bridge/internal/clubs"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/manifest"
	"spokenmargins.dev/bridge/internal/maps"
	"spokenmargins.dev/bridge/internal/relay"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
	"spokenmargins.dev/bridge/internal/senders"
	"spokenmargins.dev/bridge/internal/store"
	"spokenmargins.dev/bridge/internal/storekit"
	"spokenmargins.dev/bridge/internal/stories"
	"spokenmargins.dev/bridge/internal/sweep"
	"spokenmargins.dev/bridge/internal/tokens"
	"spokenmargins.dev/bridge/internal/weborigin"
)

const (
	defaultAppID = "J8SWC6J3VY.com.spokenmargins.native"
	// abuseLogDays bounds how long an over-limit install's tag is kept.
	abuseLogDays = 30
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	cmd, args := os.Args[1], os.Args[2:]
	var err error
	switch cmd {
	case "serve":
		err = serve(args)
	case "block", "unblock":
		err = block(cmd, args)
	case "switch":
		err = switchService(args)
	case "purge":
		err = purge(args)
	case "validate-manifest":
		err = validateManifest(args)
	case "publish-manifest":
		err = publishManifest(args)
	case "make-test-ca":
		err = makeTestCA(args)
	case "takedown":
		err = takedownLink(args)
	case "takedown-map":
		err = takedownMap(args)
	case "hold":
		err = holdLink(args)
	case "show-reported-link":
		err = showReportedLink(args, os.Stdout, time.Now())
	case "release-hold":
		err = releaseHold(args)
	case "reports":
		err = listReports(args, os.Stdout, time.Now())
	case "club":
		err = clubCommand(args, os.Stdout, time.Now())
	case "replies":
		err = repliesCommand(args, os.Stdout, time.Now())
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "smserver:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: smserver serve|block|unblock|switch|purge|validate-manifest|publish-manifest|make-test-ca|takedown|takedown-map|hold|show-reported-link|release-hold|reports|club|replies [flags]")
	os.Exit(2)
}

// parseRelayOrigins reads -relay-origins. A bad entry stops the server
// rather than being skipped, so a typo can't quietly leave the relay open
// to fewer (or other) origins than the owner meant.
func parseRelayOrigins(s string) ([]string, error) {
	var out []string
	for _, o := range strings.Split(s, ",") {
		o = strings.TrimSpace(o)
		if !relay.ValidOrigin(o) {
			return nil, fmt.Errorf("relay: %q is not an origin like https://web.example.com", o)
		}
		out = append(out, o)
	}
	return out, nil
}

func configPath(public string) string {
	return filepath.Join(public, filepath.FromSlash(strings.TrimPrefix(api.PathConfig, "/")))
}

// sweepLog logs what one cleanup did. When it failed or skipped entries, the line says how many and what kind
// of failure, from sweep.Describe: never a path, a link or club id, an install or an address.
func sweepLog(did, name string) func(int, error) {
	return func(n int, err error) {
		if n > 0 {
			log.Printf(did, n)
		}
		var some *sweep.Error
		if errors.As(err, &some) && !some.All() {
			// Some entries are stuck; the rest were done.
			log.Printf("%s: %s", name, sweep.Describe(err))
		} else if err != nil {
			log.Printf("%s failed: %s", name, sweep.Describe(err))
		}
	}
}

func serve(args []string) error {
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	listen := fs.String("listen", "127.0.0.1:8795", "address to listen on (keep it loopback behind Caddy)")
	stateDir := fs.String("state", "state", "directory for install records and the block list")
	public := fs.String("public", "public", "web root holding api/v1/config.json and bridge/v1/manifest.json")
	appID := fs.String("app-id", defaultAppID, "TeamID.bundleID the attestations must name")
	storyEnvironment := fs.String("story-storekit-environment", "Production", "the only App Store environment whose purchases unlock story seats (Production or Sandbox)")
	storyBundle := fs.String("story-storekit-bundle", "", "bundle id whose App Store purchases unlock story seats; empty turns unlocks off and lets a story be made without an app transaction (#851)")
	rootPath := fs.String("attest-root", "", "PEM root to trust instead of Apple's (local testing only)")
	allowDev := fs.Bool("allow-development", false, "accept App Attest development-environment keys (debug builds)")
	behindProxy := fs.Bool("behind-proxy", false, "take the client address from X-Forwarded-For when the peer is loopback")
	idleDays := fs.Int("idle-days", 90, "delete install records unused for this many days")
	installURL := fs.String("links-install-url", "", "join guide path such as /join/, App Store listing or TestFlight invitation (required for links)")
	relayOrigins := fs.String("relay-origins", "", "comma-separated web app origins that may use the feed relay (required for relay)")
	relayWarm := fs.Bool("relay-warm", false, "keep the relay's standing list of public feeds (internal/relay/standing_feeds.json) warm in memory, so a cached feed says nothing about who asked (#6458); off by default")
	relayWarmEvery := fs.Duration("relay-warm-every", relay.DefaultWarmInterval, "with -relay-warm, how often each standing feed is asked again (conditionally, jittered by up to 10%)")
	linkOrigins := fs.String("link-origins", "", "comma-separated web app origins that may read sealed link packets and previews (CORS); empty sends no CORS headers")
	requirePermit := fs.Bool("links-require-permit", false, "refuse a link upload that carries no sender permit (#2239). Do not turn on yet: builds before the permit, phones without App Attest, and any phone whose sender check fails send none. Order (#4134, README \"Turning on link permits\"): ship the build with refuse mode and the App Attest entitlement, then 'switch -minimum-build N links on', and only then this flag; undo in reverse")
	dcKey := fs.String("devicecheck-key", "", "path to the DeviceCheck .p8 key (#1728); with -devicecheck-key-id, a reinstall keeps a sender's strikes")
	dcKeyID := fs.String("devicecheck-key-id", "", "key id of the DeviceCheck key")
	dcDev := fs.Bool("devicecheck-development", false, "use Apple's development DeviceCheck servers (debug builds)")
	androidKey := fs.String("android-service-account", "", "path to the JSON key of the Google service account that decodes Play Integrity tokens; with -android-cert-sha256, Android installs can make links")
	androidPackage := fs.String("android-package", "com.spokenmargins.listener", "the Android app's package name")
	androidCerts := fs.String("android-cert-sha256", "", "comma-separated SHA-256 fingerprints of Play's app signing certificate, as Play Console shows them")
	audienceKeys := fs.String("audience-keys", "", "file of owner public keys for audience links (#6012), for local testing; empty uses the keys built in from internal/audience/owner.pub")
	linkWebURL := fs.String("links-web-url", "", "origin of the web app whose page plays a share link (https://app.example.com); empty keeps the share page text only")
	var qf quoteFlags
	qf.register(fs)
	var mf mapsFlags
	mf.register(fs)
	fs.Parse(args)

	if *installURL != "" && !links.ValidInstallURL(*installURL) {
		return errors.New("links: install URL must be a path such as /join/, an App Store listing or a TestFlight invitation")
	}
	if *linkWebURL != "" && !links.ValidWebOrigin(*linkWebURL) {
		return errors.New("links: -links-web-url must be an origin like https://app.example.com")
	}
	var feedRelay *relay.Relay
	if *relayOrigins != "" {
		origins, err := parseRelayOrigins(*relayOrigins)
		if err != nil {
			return err
		}
		// The 15-minute memory of public feeds is always on with the relay
		// (#6458); it makes no request of its own.
		feedRelay = &relay.Relay{Origins: origins, Cache: &relay.Cache{}}
	}
	if *relayWarm && feedRelay == nil {
		return errors.New("relay: -relay-warm needs -relay-origins")
	}
	if *relayWarmEvery < time.Hour {
		return errors.New("relay: -relay-warm-every must be at least 1h")
	}
	// A bad entry stops the server rather than being skipped, so a typo
	// can't quietly open the links to other origins than the owner meant.
	webOrigins, err := weborigin.Parse(*linkOrigins)
	if err != nil {
		return fmt.Errorf("links: -link-origins: %w", err)
	}
	linkStore, err := links.OpenStore(filepath.Join(*stateDir, "links"))
	if err != nil {
		// Optional link storage must not take health or the bridge down.
		log.Print("links: unavailable")
		linkStore = nil
	}
	// Links come up only with somewhere to record a report (#2239): a link nobody can report is not served.
	reportStore, err := reports.Open(filepath.Join(*stateDir, "reports"))
	if err != nil {
		log.Print("reports: unavailable, links off")
		reportStore = nil
		linkStore = nil
	}
	// The strike ladder's sender ledger (#2239). Without it links still work, unattributed, unless
	// permits are required: then a link nobody can be held to is not served.
	senderStore, err := senders.Open(filepath.Join(*stateDir, "senders"))
	if err != nil {
		log.Print("senders: unavailable")
		senderStore = nil
		if *requirePermit {
			linkStore = nil
		}
	}
	// DeviceCheck's two bits per device (#1728). Unset, a reinstall starts a sender clean.
	deviceCheck, err := setupDeviceCheck(*dcKey, *dcKeyID, *appID, *dcDev)
	if err != nil {
		return err
	}
	integrity, err := setupPlayIntegrity(*androidKey, *androidPackage, *androidCerts)
	if err != nil {
		return err
	}
	// Club mailboxes (#1799). Optional like links: if the folder cannot be opened, health and the
	// bridge stay up and club routes answer 503.
	clubStore, err := clubs.OpenStore(filepath.Join(*stateDir, "clubs"))
	if err != nil {
		log.Print("clubs: unavailable")
		clubStore = nil
	}
	// Private stories (#851). Optional like clubs; the stories switch governs the routes.
	storyStore, err := stories.OpenStore(filepath.Join(*stateDir, "stories"))
	if err != nil {
		log.Print("stories: unavailable")
		storyStore = nil
	}
	var storyKit *storekit.Verifier
	if *storyBundle != "" {
		storyKit = &storekit.Verifier{Roots: storekit.AppleRoots(), BundleID: *storyBundle, Environment: *storyEnvironment}
	}
	rootPEM := appattest.AppleRootPEM()
	if *rootPath != "" {
		data, err := os.ReadFile(*rootPath)
		if err != nil {
			return err
		}
		rootPEM = data
		log.Printf("WARNING: trusting %s instead of Apple's App Attestation root; for local testing only", *rootPath)
	}
	pool, err := appattest.PoolFromPEM(rootPEM)
	if err != nil {
		return err
	}
	st, err := store.Open(*stateDir)
	if err != nil {
		return err
	}
	cfgPath := configPath(*public)
	if _, err := os.Stat(cfgPath); errors.Is(err, os.ErrNotExist) {
		if err := config.Write(cfgPath, config.Default()); err != nil {
			return err
		}
		log.Printf("wrote default config to %s", cfgPath)
	}

	// The key comes from the service's environment file and is removed from
	// the environment once read.
	apiKey := os.Getenv(mapsKeyEnv)
	os.Unsetenv(mapsKeyEnv)
	mapStore, mapService, err := setupMaps(*stateDir, mf, apiKey, log.Printf)
	if err != nil {
		return err
	}
	// Anonymous tokens (#737). Keys are made on first use, so with the
	// tokens switch off this only creates two empty directories. If even
	// that fails, the server still starts and token routes answer 503.
	issuer, err := tokens.Open(filepath.Join(*stateDir, "tokens"))
	if err != nil {
		log.Printf("tokens: unavailable: %v", err)
		issuer = nil
	}
	// Audience links (#6012): the owner's public keys, built in unless a test server names a file.
	ownerKeys, err := audience.OwnerKeys()
	if *audienceKeys != "" {
		data, readErr := os.ReadFile(*audienceKeys)
		if readErr != nil {
			return readErr
		}
		ownerKeys, err = audience.ParseKeys(string(data))
	}
	if err != nil {
		return err
	}
	if len(ownerKeys) == 0 {
		log.Print("audience: no owner key, audience links are off")
	}
	// Packet uploads arrive into files here, unlinked as they are made (#6537); in the state directory so
	// they go to disk, not to a memory-backed /tmp counted against the service's memory limit.
	spoolDir := filepath.Join(*stateDir, "spool")
	if err := os.MkdirAll(spoolDir, 0o700); err != nil {
		return err
	}
	srv := &api.Server{
		Verifier:          &appattest.Verifier{Roots: pool, AppID: *appID, AllowDevelopment: *allowDev},
		Store:             st,
		Config:            &config.Reader{Path: cfgPath},
		PublicDir:         *public,
		RequestLog:        os.Stdout,
		AbuseLog:          appendFile(filepath.Join(*stateDir, "abuse.log")),
		TrustForwardedFor: *behindProxy,
		MapStore:          mapStore,
		Maps:              mapService,
		Tokens:            issuer,
		Links:             linkStore,
		Clubs:             clubStore,
		Stories:           storyStore,
		StoreKit:          storyKit,
		Reports:           reportStore,
		Senders:           senderStore,
		RequireLinkPermit: *requirePermit,
		DeviceCheck:       deviceCheck,
		Integrity:         integrity,
		LinkInstallURL:    *installURL,
		LinkWebURL:        *linkWebURL,
		Relay:             feedRelay,
		LinkOrigins:       webOrigins,
		Audience:          audience.NewVerifier(ownerKeys),
		SpoolDir:          spoolDir,
	}
	quoteTranscriber, err := qf.transcriber()
	if err != nil {
		return err
	}
	srv.QuoteTranscriber = quoteTranscriber
	srv.QuotePerIPPerHour = qf.perIP
	srv.QuotePerAddressPerHour = qf.perAddress
	srv.QuoteAudioMinutesPerDay = qf.minutesPerDay
	srv.QuoteConcurrent = qf.inFlight
	httpServer := &http.Server{
		Addr:              *listen,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    16 << 10,
		// The standard library's own error log can include peer addresses.
		ErrorLog: log.New(discard{}, "", 0),
	}

	if mapService != nil {
		mapService.Enabled = func() bool {
			doc, err := srv.Config.Current()
			return err == nil && doc.Enabled(config.ServiceMaps)
		}
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	sweepTranscripts := func() {
		sweepLog("maps: swept %d old transcripts", "maps: transcript sweep")(mapStore.Sweep(time.Now(), maps.TranscriptMaxAge))
	}
	sweepTranscripts()
	if storyStore != nil {
		// Story items last 24 hours (story-protocol.md section 5): sweep every hour, not with the daily purge.
		go func() {
			ticker := time.NewTicker(time.Hour)
			defer ticker.Stop()
			for {
				if err := storyStore.Sweep(); err != nil {
					log.Print("stories: hourly sweep failed")
				}
				select {
				case <-ctx.Done():
					return
				case <-ticker.C:
				}
			}
		}()
	}
	if mapService != nil {
		go mapService.Run(ctx)
	}
	if feedRelay != nil {
		// Forgets idle feeds on time even when nobody asks again (#6458).
		go feedRelay.Cache.Run(ctx)
	}
	if *relayWarm {
		_, standing := relay.StandingFeeds()
		warmer := &relay.Warmer{Relay: feedRelay, Feeds: standing, Interval: *relayWarmEvery, Enabled: func() bool {
			doc, err := srv.Config.Current()
			return err == nil && doc.Enabled(config.ServiceRelay)
		}}
		go warmer.Run(ctx)
	}
	go func() {
		purgeOnce := func() {
			if linkStore != nil {
				sweepLog("links: swept %d expired packets", "links: daily sweep")(linkStore.Sweep(time.Now()))
				sweepLog("links: deleted %d held links at one year", "links: held-link sweep")(linkStore.SweepHeld(time.Now()))
			}
			if clubStore != nil {
				sweepLog("clubs: ended %d expired clubs", "clubs: daily sweep")(clubStore.Sweep(time.Now()))
				sweepLog("clubs: deleted %d held clubs at one year", "clubs: held-club sweep")(clubStore.SweepHeld(time.Now()))
			}
			// Uploads pass through the spool folder, so its times follow the last one (#7208).
			day := time.Now().UTC().Truncate(24 * time.Hour)
			if err := os.Chtimes(filepath.Join(*stateDir, "spool"), day, day); err != nil && !errors.Is(err, os.ErrNotExist) {
				log.Print("spool: times not reset")
			}
			if reportStore != nil {
				cfg := reportrules.DefaultConfig()
				sweepLog("reports: deleted %d records past 90 days", "reports: daily sweep")(reportStore.Sweep(time.Now(), cfg.ReasonWindow, cfg.StrikeWindow))
			}
			if senderStore != nil {
				sweepLog("senders: deleted %d expired ties and settled senders", "senders: daily sweep")(senderStore.Sweep(reportrules.DefaultConfig(), time.Now()))
			}
			sweepLog("purged %d idle install records", "purge")(st.Purge(time.Now(), *idleDays))
			if issuer != nil {
				sweepLog("tokens: pruned %d expired key months", "tokens: prune")(issuer.Prune(time.Now()))
			}
			if _, err := store.PruneHourLog(filepath.Join(*stateDir, "abuse.log"), time.Now(), abuseLogDays); err != nil {
				log.Printf("abuse log prune failed: %v", err)
			}
		}
		purgeOnce()
		for {
			// Just after midnight UTC, so a record written one day is settled early the next (#7208).
			t := time.NewTimer(untilNextPurge(time.Now()))
			select {
			case <-ctx.Done():
				t.Stop()
				return
			case <-t.C:
				purgeOnce()
			}
		}
	}()
	go func() {
		// Logs and install records are written once an hour, never per request.
		t := time.NewTicker(time.Hour)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				if err := srv.Flush(); err != nil {
					log.Printf("hourly flush failed: %v", err)
				}
				srv.ForgetEndedAudienceReporters(time.Now())
				// Hourly, with a 23-hour limit, so no transcript outlives a day.
				sweepTranscripts()
			}
		}
	}()
	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		httpServer.Shutdown(shutdown)
	}()
	log.Printf("smserver %s listening on %s", api.Version, *listen)
	if err := httpServer.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return srv.Flush()
}

// appendFile opens the file for each write, so the daily prune can replace
// it by rename without the server writing into the old, unlinked copy.
type appendFile string

func (a appendFile) Write(p []byte) (int, error) {
	f, err := os.OpenFile(string(a), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	return f.Write(p)
}

type discard struct{}

func (discard) Write(p []byte) (int, error) { return len(p), nil }

func block(cmd string, args []string) error {
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	stateDir := fs.String("state", "state", "state directory")
	fs.Parse(args)
	if fs.NArg() != 1 {
		return fmt.Errorf("%s needs one install tag", cmd)
	}
	st, err := store.Open(*stateDir)
	if err != nil {
		return err
	}
	if cmd == "block" {
		err = st.Block(fs.Arg(0))
	} else {
		err = st.Unblock(fs.Arg(0))
	}
	if err == nil {
		fmt.Printf("%sed %s\n", cmd, fs.Arg(0))
	}
	return err
}

func switchService(args []string) error {
	fs := flag.NewFlagSet("switch", flag.ExitOnError)
	public := fs.String("public", "public", "web root")
	minimumBuild := fs.Int("minimum-build", config.KeepMinimumBuild, "app builds below this number get the service off; 0 removes the limit; leave out to keep it")
	fs.Parse(args)
	if fs.NArg() != 2 || (fs.Arg(1) != "on" && fs.Arg(1) != "off") {
		return fmt.Errorf("usage: smserver switch -public DIR [-minimum-build N] SERVICE on|off (services: %v)", config.KnownServices)
	}
	doc, err := config.SetWithMinimumBuild(configPath(*public), fs.Arg(0), fs.Arg(1) == "on", *minimumBuild)
	if err == nil {
		fmt.Println(doc.Summary())
	}
	return err
}

func purge(args []string) error {
	fs := flag.NewFlagSet("purge", flag.ExitOnError)
	stateDir := fs.String("state", "state", "state directory")
	idleDays := fs.Int("idle-days", 90, "delete records unused for this many days")
	fs.Parse(args)
	st, err := store.Open(*stateDir)
	if err != nil {
		return err
	}
	n, err := st.Purge(time.Now(), *idleDays)
	if err == nil {
		_, err = store.PruneHourLog(filepath.Join(*stateDir, "abuse.log"), time.Now(), abuseLogDays)
	}
	if err == nil {
		left, _ := st.Count()
		fmt.Printf("purged %d, %d remain\n", n, left)
	}
	return err
}

func validateManifest(args []string) error {
	if len(args) != 1 {
		return errors.New("usage: smserver validate-manifest FILE")
	}
	data, err := os.ReadFile(args[0])
	if err != nil {
		return err
	}
	m, err := manifest.Validate(data)
	if err != nil {
		return err
	}
	fmt.Printf("ok: %d sources\n", len(m.Sources))
	return nil
}

func publishManifest(args []string) error {
	fs := flag.NewFlagSet("publish-manifest", flag.ExitOnError)
	public := fs.String("public", "public", "web root")
	fs.Parse(args)
	if fs.NArg() != 1 {
		return errors.New("usage: smserver publish-manifest -public DIR FILE")
	}
	data, err := os.ReadFile(fs.Arg(0))
	if err != nil {
		return err
	}
	m, err := manifest.Publish(filepath.Join(*public, filepath.FromSlash(strings.TrimPrefix(api.PathManifest, "/"))), data)
	if err == nil {
		fmt.Printf("published: %d sources\n", len(m.Sources))
	}
	return err
}

func makeTestCA(args []string) error {
	if len(args) != 1 {
		return errors.New("usage: smserver make-test-ca DIR")
	}
	ca, err := fakeattest.NewCA()
	if err != nil {
		return err
	}
	if err := ca.Save(args[0]); err != nil {
		return err
	}
	fmt.Printf("wrote %s/test-root.pem (start serve with -attest-root) and %s/test-ca.pem (for smclient)\n", args[0], args[0])
	return nil
}

func takedownMap(args []string) error {
	fs := flag.NewFlagSet("takedown-map", flag.ExitOnError)
	stateDir := fs.String("state", "state", "state directory")
	fs.Parse(args)
	if fs.NArg() != 1 {
		return errors.New("usage: smserver takedown-map -state DIR EPISODEKEY")
	}
	ms, err := maps.OpenStore(filepath.Join(*stateDir, "maps"))
	if err != nil {
		return err
	}
	deleted, err := ms.Takedown(fs.Arg(0))
	if err != nil {
		return err
	}
	if deleted {
		fmt.Println("map deleted; no new map will be made for this episode")
	} else {
		fmt.Println("no map was stored; no map will be made for this episode")
	}
	return nil
}

func takedownLink(args []string) error {
	fs := flag.NewFlagSet("takedown", flag.ExitOnError)
	state := fs.String("state", "state", "state directory")
	fs.Parse(args)
	if fs.NArg() != 1 {
		return errors.New("usage: smserver takedown -state DIR ID")
	}
	st, err := links.OpenStore(filepath.Join(*state, "links"))
	if err != nil {
		return err
	}
	if err := st.Takedown(fs.Arg(0)); err != nil {
		return err
	}
	fmt.Println("shared link removed")
	return nil
}

const maxReportedLink = 64 << 10

// holdLink moves a reported link into restricted storage for a year and takes it down (#2235). The
// reported link, key included, is read from -link-file (or stdin with "-") and stored unread; it is
// never printed or logged.
func holdLink(args []string) error {
	fs := flag.NewFlagSet("hold", flag.ExitOnError)
	state := fs.String("state", "state", "state directory")
	report := fs.String("report", "", "the CyberTipline report id")
	linkFile := fs.String("link-file", "", "file holding the full reported link, or - for stdin")
	fs.Parse(args)
	if fs.NArg() != 1 || *report == "" {
		return errors.New("usage: smserver hold -state DIR -report REPORTID [-link-file FILE|-] ID")
	}
	var full []byte
	switch *linkFile {
	case "":
	case "-":
		data, err := io.ReadAll(io.LimitReader(os.Stdin, maxReportedLink+1))
		if err != nil {
			return err
		}
		full = data
	default:
		data, err := os.ReadFile(*linkFile)
		if err != nil {
			return err
		}
		full = data
	}
	if *linkFile != "" && (len(full) == 0 || len(full) > maxReportedLink) {
		return fmt.Errorf("the reported link must be between 1 and %d bytes", maxReportedLink)
	}
	st, err := links.OpenStore(filepath.Join(*state, "links"))
	if err != nil {
		return err
	}
	if err := st.HoldByOwner(fs.Arg(0), *report, full, time.Now()); err != nil {
		return err
	}
	fmt.Println("link taken down and held for one year")
	return nil
}

// showReportedLink prints the reported full links kept for a held link, one per line, so the owner can
// forward them in the CyberTipline report without opening the content (#3120). It reads only the reported-link
// files, never the packet, the preview or hold.json, and writes a line to links-held/access.log. A reported
// link is a stranger's text: control characters are dropped, so it cannot move the cursor or fake a line.
func showReportedLink(args []string, out io.Writer, now time.Time) error {
	fs := flag.NewFlagSet("show-reported-link", flag.ContinueOnError)
	state := fs.String("state", "state", "state directory")
	fs.SetOutput(io.Discard)
	if err := fs.Parse(args); err != nil || fs.NArg() != 1 {
		return errors.New("usage: smserver show-reported-link -state DIR ID")
	}
	st, err := links.OpenStore(filepath.Join(*state, "links"))
	if err != nil {
		return err
	}
	found, err := st.ReportedLinks(fs.Arg(0), now)
	if err != nil {
		return err
	}
	if len(found) == 0 {
		fmt.Fprintln(out, "no reported link was kept for this hold; the report did not send one, or it was dropped")
		return nil
	}
	for i, link := range found {
		shown := oneLine(string(link))
		note := ""
		if shown != string(link) {
			note = "   [altered: control or invisible characters shown as spaces]"
		}
		fmt.Fprintf(out, "%d: %s%s\n", i+1, shown, note)
	}
	fmt.Fprintf(out, "%d reported link(s). Open none of them; forward them to the CyberTipline.\n", len(found))
	return nil
}

func releaseHold(args []string) error {
	fs := flag.NewFlagSet("release-hold", flag.ExitOnError)
	state := fs.String("state", "state", "state directory")
	reason := fs.String("reason", "", "why the hold ends early (goes in the access log)")
	fs.Parse(args)
	if fs.NArg() != 1 || *reason == "" {
		return errors.New("usage: smserver release-hold -state DIR -reason TEXT ID")
	}
	st, err := links.OpenStore(filepath.Join(*state, "links"))
	if err != nil {
		return err
	}
	if err := st.ReleaseHeld(fs.Arg(0), *reason, time.Now()); err != nil {
		return err
	}
	fmt.Println("hold ended and the held copy deleted")
	return nil
}

// listReports prints the filed "Report this link" records so the owner can see them (#2846). It shows
// the report reference, the date, the category, the link id, what the link is now, and the reporter's
// written reason. It never opens a link's content, and a link pasted into a reason is shown without its
// key in every category. A reason is a stranger's text, so control characters are dropped and it prints
// on one line: it cannot move the cursor or fake another report.
func listReports(args []string, out io.Writer, now time.Time) error {
	fs := flag.NewFlagSet("reports", flag.ContinueOnError)
	state := fs.String("state", "state", "state directory")
	since := fs.Duration("since", 0, "only reports filed in the last DURATION, such as 24h or 168h (default: all kept)")
	category := fs.String("category", "", "only this category")
	fs.SetOutput(io.Discard)
	if err := fs.Parse(args); err != nil {
		return errors.New("usage: smserver reports -state DIR [-since DURATION] [-category CATEGORY]")
	}
	if fs.NArg() != 0 || *since < 0 {
		return errors.New("usage: smserver reports -state DIR [-since DURATION] [-category CATEGORY]")
	}
	if *category != "" {
		if _, err := reportrules.ParseCategory(*category); err != nil {
			return fmt.Errorf("unknown category %q (one of %v)", *category, reportrules.Categories())
		}
	}
	recs, err := reports.List(filepath.Join(*state, "reports"))
	if err != nil {
		return err
	}
	linksDir := filepath.Join(*state, "links")
	var clubStore *clubs.Store
	shown := 0
	for _, r := range recs {
		if *category != "" && string(r.Category) != *category {
			continue
		}
		if *since > 0 && now.Sub(r.At) > *since {
			continue
		}
		if r.ClubID != "" {
			// A report about a club. The club id is the owner's to read; the content never is.
			if clubStore == nil {
				if clubStore, err = clubs.OpenStore(filepath.Join(*state, "clubs")); err != nil {
					return err
				}
			}
			what := "club " + r.ClubID
			if r.Post > 0 {
				what += " post " + strconv.Itoa(r.Post)
			}
			fmt.Fprintf(out, "%s  %s  %-16s  %s  %s\n", r.Ref, r.At.UTC().Format("2006-01-02 15:04Z"), r.Category, what, clubStore.Status(r.ClubID, r.Post, now))
		} else {
			fmt.Fprintf(out, "%s  %s  %-16s  link %s  %s\n", r.Ref, r.At.UTC().Format("2006-01-02 15:04Z"), r.Category, r.LinkID, linkStatus(linksDir, r.LinkID, now))
		}
		if r.Reason != "" {
			fmt.Fprintf(out, "    reason: %s\n", oneLine(reports.RedactKeys(r.Reason)))
		}
		shown++
	}
	fmt.Fprintf(out, "%d report(s)\n", shown)
	return nil
}

// linkStatus says what a reported link is now. "STILL SERVED" means the report did not take it down,
// and "disabled, NOT held yet" is an abuse-material link a cap or failure parked: run `smserver
// takedown` on the first (and `hold` first for abuse material), and `hold` on the second.
func linkStatus(dir, id string, now time.Time) string {
	st, err := links.ReadStatus(dir, id, now)
	if err != nil {
		return "unknown (" + err.Error() + ")"
	}
	return string(st)
}

// oneLine drops control characters (newlines and escapes included) so stranger text stays on its line.
func oneLine(text string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) || unicode.Is(unicode.Zl, r) || unicode.Is(unicode.Zp, r) {
			return ' '
		}
		return r
	}, text)
}

// untilNextPurge is the wait from now to ten minutes past the next midnight UTC.
func untilNextPurge(now time.Time) time.Duration {
	next := now.UTC().Truncate(24 * time.Hour).Add(10 * time.Minute)
	if !next.After(now) {
		next = next.Add(24 * time.Hour)
	}
	return next.Sub(now)
}
