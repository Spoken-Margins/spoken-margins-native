// Package api is the HTTP surface of the Spoken Margins server (seam I11).
//
// Privacy rules this file enforces, not just documents:
//   - The request log is an hourly summary: hour, route, status, latency
//     bucket and a count. Never an IP address, key id, install tag, header,
//     query or body, and never one line per request.
//   - Client IPs are used only in memory, keyed through an HMAC with a
//     per-process secret, for rate limiting the unauthenticated endpoints.
//   - The abuse log holds hour, install tag, reason and a count, only for
//     over-limit installs, so the owner has something to block. It is also
//     written at the hourly flush. Explicit link reports also hold the
//     reported link id and its category, never the reporter address.
//   - Public documents (config, bridge manifest) are identical for everyone
//     and need no attestation, so fetching them reveals nothing but "an app
//     is running".
package api

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"spokenmargins.dev/bridge/internal/appattest"
	"spokenmargins.dev/bridge/internal/audience"
	"spokenmargins.dev/bridge/internal/clubs"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/fairslots"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/maps"
	"spokenmargins.dev/bridge/internal/quote"
	"spokenmargins.dev/bridge/internal/relay"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
	"spokenmargins.dev/bridge/internal/senders"
	"spokenmargins.dev/bridge/internal/store"
	"spokenmargins.dev/bridge/internal/storekit"
	"spokenmargins.dev/bridge/internal/stories"
	"spokenmargins.dev/bridge/internal/tokens"
)

// Version is reported by the health check.
const Version = "0.1.0-m1"

// Commit and Built are set at build time by deploy.sh and reported by the
// health check, so "what is the server running" has an answer that doesn't
// depend on anyone's notes (#3872). Empty in a build made any other way.
var (
	Commit = ""
	Built  = ""
)

const (
	HeaderKeyID     = "X-SM-Key-Id"
	HeaderAssertion = "X-SM-Assertion"
	HeaderTime      = "X-SM-Time"

	clientDataPrefix = "spokenmargins-assertion-v1"
	maxClockSkew     = 5 * time.Minute
	challengeTTL     = 5 * time.Minute
	maxChallenges    = 10000
	maxRegisterBody  = 32 << 10
	maxAttestedBody  = 64 << 10
	// maxConcurrentUploads keeps a burst of 2 MB transcript uploads inside
	// the service's 128 MB memory limit.
	maxConcurrentUploads = 4
	// maxUploadsPerNetwork is how many of those one client network may hold.
	maxUploadsPerNetwork = 2

	// Public paths, relative to both the URL root and PublicDir.
	PathConfig   = "/api/v1/config.json"
	PathManifest = "/bridge/v1/manifest.json"

	PathMapTranscripts = "/api/v1/maps/transcripts"
	pathMapsPrefix     = "/api/v1/maps/"
	// routeMaps is how the request log names every map fetch, so an
	// episode key is never written to disk.
	routeMaps = "/api/v1/maps/*"
)

// ClientData is what the app signs for an attested request. It binds the
// assertion to the method, path, time and exact body, so a captured
// assertion can't be reused for a different request.
func ClientData(method, path string, unix int64, body []byte) []byte {
	h := sha256.Sum256(body)
	return []byte(strings.Join([]string{clientDataPrefix, method, path, strconv.FormatInt(unix, 10), hex.EncodeToString(h[:])}, "\n"))
}

type Server struct {
	Verifier  *appattest.Verifier
	Store     *store.Store
	Config    *config.Reader
	PublicDir string
	// RequestLog and AbuseLog receive JSON lines. Nil discards.
	RequestLog io.Writer
	AbuseLog   io.Writer
	// TrustForwardedFor uses X-Forwarded-For from a loopback peer (Caddy on
	// the same box) as the client address for rate limiting.
	TrustForwardedFor bool
	Now               func() time.Time

	// MapStore serves listening maps; Maps accepts transcripts and makes
	// them. Either may be nil (Maps is nil when the server has no API key),
	// and the endpoint it backs then answers 503 like a switched-off one.
	MapStore *maps.Store
	Maps     *maps.Service

	// Tokens issues anonymous tokens (DESIGN.md §11). Nil answers 503.
	Tokens *tokens.Issuer

	// Links stores optional share packets; the install invitation is owner supplied.
	Links          *links.Store
	LinkInstallURL string
	// LinkWebURL is the origin of the web app whose page plays a link (#2168), such as https://app.spokenmargins.com.
	// Empty, the share page stays text and offers no hand-off.
	LinkWebURL string

	// Reports keeps the "Report this link" records (#2239). Nil answers 503 on a report, so a build
	// that wires links must wire this too. ReportRules zero means reportrules.DefaultConfig.
	Reports     *reports.Store
	ReportRules reportrules.Config

	// Senders ties a link made with a permit to its sender for the strike ladder (#2239, sender.go).
	// Nil, no link is ever attributed and a permit is not offered. RequireLinkPermit refuses an upload
	// without one: leave it off until the app sends permits, so the app that exists keeps working.
	Senders           *senders.Store
	RequireLinkPermit bool
	// Integrity accepts Android installs (android.go). Nil, the default, refuses them.
	Integrity IntegrityVerifier
	// DeviceCheck is Apple's two bits per device (#1728, sender.go). Nil, the server never asks an app for
	// a device token and a reinstall starts clean. Set, it is used only once someone has been struck.
	DeviceCheck DeviceChecker

	// Clubs stores club mailboxes (#1799, clubs.go). Nil answers 503 like the clubs switch being off.
	// A club request carries no install identity: the club's proof is its only credential.
	Clubs *clubs.Store

	// Stories stores private stories (#851, stories.go). Nil answers 503 like the stories switch being off.
	// StoreKit verifies Apple's signed purchases and app transactions; nil turns unlocks off and lets a story
	// be made without an app transaction (the test setup).
	Stories  *stories.Store
	StoreKit *storekit.Verifier

	// Relay fetches feeds and pages for the web app (#2985). Nil, or no
	// origins, answers 503 like the switch being off.
	Relay *relay.Relay

	// QuoteTranscriber transcribes audio for the quote finder (#6376, quote.go). Nil answers 503
	// "unconfigured"; the quote switch, off by default, answers 503 "disabled" before that.
	QuoteTranscriber quote.Transcriber
	// Quote limits, zero meaning the default in quoteLimits: finds per client network per hour (20),
	// per audio address per hour (30), minutes of audio transcribed per UTC day (300), and finds in
	// flight at once (1).
	QuotePerIPPerHour       int
	QuotePerAddressPerHour  int
	QuoteAudioMinutesPerDay int
	QuoteConcurrent         int

	// Audience checks the owner's signed uploads that make an audience link (#6012, internal/audience). Nil,
	// or one with no key, refuses every audience upload; ordinary links are unchanged either way.
	Audience *audience.Verifier

	// LinkOrigins are the web app origins that may read the sealed packet
	// and preview from another origin (#3013, link_cors.go). Empty, the
	// default, sends no CORS headers anywhere.
	LinkOrigins []string

	// Per-hour limits. Zero means the defaults below.
	ChallengesPerIPPerHour  int
	RequestsPerInstallPerHr int
	MapUploadsPerIPPerHour  int
	RelayPerIPPerHour       int
	// HoldsPerClientPerDay caps abuse-material reports per client network and UTC day that may begin a
	// year-long hold (#3120). Zero means 5. Past it the link is disabled with its content kept for the
	// owner to hold by hand, and the owner is alerted in the log; it is never silently taken down.
	HoldsPerClientPerDay int
	// ClubWritesPerIPPerHour caps club creates and posts per client network and hour, zero meaning 30
	// (as link uploads). ClubBytesPerIPPerHour caps the bytes of posts, zero meaning 200 MB, so one
	// network cannot fill the clubs folder in less than a day. Reads are not counted, as link reads are not.
	ClubWritesPerIPPerHour int
	ClubBytesPerIPPerHour  int64
	// ShareBytesPerNetworkPerDay caps the bytes of share links, and of answers to them, per client network
	// and UTC day (client_limits.go). Zero means 300 MB each.
	ShareBytesPerNetworkPerDay int
	// StoryWritesPerIPPerHour caps story requests per client network and hour, zero meaning 60.
	StoryWritesPerIPPerHour int

	// SpoolDir holds packet uploads while they arrive (upload_spool.go, #6537), as files unlinked the moment
	// they are made. Empty means the system's temporary folder; the service passes a folder in its state
	// directory, so the bytes go to disk and not to a memory-backed /tmp counted against its limit.
	SpoolDir string
	// UploadIdle and UploadCeiling bound a packet upload's reading: cut off after UploadIdle with no new
	// byte, or UploadCeiling after it began. Zero means 30 s and 3 minutes.
	UploadIdle    time.Duration
	UploadCeiling time.Duration
	// DownloadGrace, DownloadFloor (bytes a second) and DownloadCeiling pace a packet or post download
	// (download_pace.go). Zero means 30 s, 64 KiB/s and 6 minutes.
	DownloadGrace   time.Duration
	DownloadFloor   int64
	DownloadCeiling time.Duration

	once        sync.Once
	ipSecret    []byte
	mu          sync.Mutex
	challenges  map[string]time.Time
	ipWindow    window
	mapWindow   window
	linkWindow  window
	relayWindow window
	// The quote finder's limits (quote.go). Memory only, like every window.
	quoteWindow        window
	quoteAddressWindow window
	quoteSeconds       dayQuota
	quoteOnce          sync.Once
	quoteSlots         chan struct{}
	linkReportWindow   window
	linkOpenedWindow   window
	clubWindow         window
	storyWindow        window
	clubReportWindow   window
	clubBytes          byteWindow
	linkSlots          chan struct{}
	linkReports        map[linkReportKey]int
	uploadSlots        fairslots.Pool
	spoolSlots         fairslots.Pool
	shareBytes         dayQuota
	nearlyFull         dayNotes
	keyWindow          window
	logMu              sync.Mutex
	tokenQuota         dayQuota
	holdQuota          dayQuota
	permits            permitBook
	androidLinks       dayQuota
	requestCounts      map[logKey]int
	// audienceReporters is, per audience link, the keyed hashes of the networks that have reported it
	// (#6012, audience_reports.go). Memory only; a link's entry goes when it comes down, or within the hour after it ends.
	audienceMu        sync.Mutex
	audienceReporters map[string]map[string]time.Time
	abuseCounts       map[abuseKey]int
}

func (s *Server) init() {
	s.once.Do(func() {
		s.ipSecret = make([]byte, 32)
		if _, err := rand.Read(s.ipSecret); err != nil {
			panic(err)
		}
		s.challenges = map[string]time.Time{}
		if s.Now == nil {
			s.Now = time.Now
		}
		if s.ChallengesPerIPPerHour == 0 {
			s.ChallengesPerIPPerHour = 30
		}
		if s.RequestsPerInstallPerHr == 0 {
			s.RequestsPerInstallPerHr = 120
		}
		if s.MapUploadsPerIPPerHour == 0 {
			s.MapUploadsPerIPPerHour = 30
		}
		if s.RelayPerIPPerHour == 0 {
			s.RelayPerIPPerHour = 120
		}
		s.uploadSlots.Total, s.uploadSlots.PerKey = maxConcurrentUploads, maxUploadsPerNetwork
		s.linkSlots = make(chan struct{}, 1)
		s.spoolSlots.Total, s.spoolSlots.Reserve = spoolSlotCount, spoolSlotsKnown
		s.spoolSlots.PerKey, s.spoolSlots.PerWide = spoolSlotsPerNetwork, spoolSlotsPerWide
	})
}

// window is a fixed one-hour counter, reset wholesale when the hour ends,
// so nothing about a client outlives the hour it was counted in.
type window struct {
	mu     sync.Mutex
	start  time.Time
	counts map[string]int
}

func (w *window) hit(key string, now time.Time, limit int) bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.counts == nil || now.Sub(w.start) >= time.Hour {
		w.start, w.counts = now, map[string]int{}
	}
	w.counts[key]++
	return w.counts[key] <= limit
}

// refund gives back one hit, for a request the server itself could not take. When the
// hour has turned since, it gives back one of the new hour's, if there is one.
func (w *window) refund(key string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.counts[key] > 0 {
		w.counts[key]--
	}
}

func (s *Server) Handler() http.Handler {
	s.init()
	mux := http.NewServeMux()
	s.routes(mux)
	return s.logRequests(mux)
}

// router is what routes registers on: the mux, or a test's list of patterns.
type router interface {
	HandleFunc(pattern string, handler func(http.ResponseWriter, *http.Request))
}

// routes registers every route. A path with an {id} or {key} also needs its
// prefix in the log filter of deploy/caddy-global.caddy; a test checks that.
func (s *Server) routes(mux router) {
	mux.HandleFunc("GET /api/v1/health", s.health)
	mux.HandleFunc("GET "+PathConfig, s.public(PathConfig))
	mux.HandleFunc("GET "+PathManifest, s.public(PathManifest))
	mux.HandleFunc("POST /api/v1/attest/challenge", s.challenge)
	mux.HandleFunc("POST /api/v1/attest/register", s.register)
	mux.HandleFunc("POST "+PathAndroidRegister, s.registerAndroid)
	mux.HandleFunc("POST /api/v1/ping", s.attested(s.ping))
	mux.HandleFunc("POST "+PathMapTranscripts, s.uploadTranscript)
	mux.HandleFunc("GET "+pathMapsPrefix+"{key}", s.getMap)
	mux.HandleFunc("GET "+PathTokenKeys, s.tokensOn(s.tokenKeys))
	mux.HandleFunc("POST "+PathTokens, s.tokensOn(s.attested(s.issueTokens)))
	mux.HandleFunc("GET /l/{id}/preview", s.linkCORS(s.getLinkPreview))
	mux.HandleFunc("GET /l/share-link-open.mjs", s.getLinkScript)
	mux.HandleFunc("GET /l/share-link-page.mjs", s.getLinkScript)
	mux.HandleFunc("GET /l/card.png", s.getLinkCard)
	mux.HandleFunc("POST "+PathLinks, s.uploadLink)
	mux.HandleFunc("POST "+pathLinkWithdraw, s.withdrawLink)
	mux.HandleFunc("POST "+PathLinkSender, s.attested(s.linkSender))
	mux.HandleFunc("GET /l/{id}", s.getLink)
	mux.HandleFunc("GET /l/{id}/packet", s.linkCORS(s.getLinkPacket))
	mux.HandleFunc("GET /l/{id}/reply", s.linkCORS(s.getLinkReply))
	mux.HandleFunc("POST /l/{id}/report", s.reportLink)
	mux.HandleFunc("POST /l/{id}/opened", s.markLinkOpened)
	mux.HandleFunc("GET /l/{id}/opened", s.linkOpened)
	mux.HandleFunc("POST /l/{id}/report/reason", s.reportReason)
	mux.HandleFunc("GET "+PathRelay, s.relay)
	mux.HandleFunc("POST "+PathQuote, s.quoteFind)
	mux.HandleFunc("OPTIONS "+PathQuote, s.quotePreflight)
	mux.HandleFunc("POST "+PathClubs, s.createClub)
	mux.HandleFunc("POST "+PathClubs+"/{id}/posts", s.postClub)
	mux.HandleFunc("GET "+PathClubs+"/{id}/posts", s.listClubPosts)
	mux.HandleFunc("GET "+PathClubs+"/{id}/posts/{seq}", s.getClubItem)
	mux.HandleFunc("POST "+PathClubs+"/{id}/report", s.reportClub)
	mux.HandleFunc("POST "+PathClubs+"/{id}/report/reason", s.reportClubReason)
	mux.HandleFunc("POST "+PathClubs+"/{id}/close", s.closeReplyBox)
	mux.HandleFunc("GET /c/club-page.mjs", s.getClubScript)
	mux.HandleFunc("GET /c/{id}", s.getClubPage)
	s.storyRoutes(mux)
	if len(s.LinkOrigins) > 0 {
		// Registered only with origins listed, so an empty list leaves
		// OPTIONS answering 405 as it always has.
		mux.HandleFunc("OPTIONS /l/{id}/preview", s.linkPreflight)
		mux.HandleFunc("OPTIONS /l/{id}/packet", s.linkPreflight)
		mux.HandleFunc("OPTIONS /l/{id}/reply", s.linkPreflight)
		mux.HandleFunc("OPTIONS "+PathClubs+"/{id}/posts", s.replyPreflight)
	}
}

// Routes the request log may name. Anything else is logged as "other", so a
// probe for /api/v1/users/alice never writes "alice" to disk.
var loggedRoutes = map[string]bool{
	"/api/v1/health": true, PathConfig: true, PathManifest: true,
	PathAndroidRegister:        true,
	"/api/v1/attest/challenge": true, "/api/v1/attest/register": true, "/api/v1/ping": true,
	PathLinks: true, PathMapTranscripts: true, PathTokens: true, PathTokenKeys: true,
	PathRelay: true, PathQuote: true,
}

// logRoute is the route name the request log may record for path.
func logRoute(path string) string {
	if route, ok := isClubRoute(path); ok {
		return route
	}
	if route, ok := isStoryRoute(path); ok {
		return route
	}
	switch {
	case isLinkRoute(path):
		return routeLinks
	case isLinkWithdrawRoute(path):
		return pathLinkWithdraw
	case loggedRoutes[path]:
		return path
	case strings.HasPrefix(path, pathMapsPrefix):
		return routeMaps
	default:
		return "other"
	}
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}

// Unwrap lets http.ResponseController reach the connection, so a packet upload (upload_spool.go), a packet
// download (download_pace.go) and the quote route can move their deadlines.
func (r *statusRecorder) Unwrap() http.ResponseWriter { return r.ResponseWriter }

func latencyBucket(d time.Duration) string {
	switch {
	case d < 50*time.Millisecond:
		return "under50ms"
	case d < 500*time.Millisecond:
		return "under500ms"
	default:
		return "over500ms"
	}
}

// logKey is one row of the hourly request summary.
type logKey struct {
	hour, method, route, latency string
	status                       int
}

type abuseKey struct{ hour, tag, reason string }

func (s *Server) count(k logKey) {
	s.logMu.Lock()
	defer s.logMu.Unlock()
	if s.requestCounts == nil {
		s.requestCounts = map[logKey]int{}
	}
	s.requestCounts[k]++
}

func (s *Server) countAbuse(k abuseKey) {
	s.logMu.Lock()
	defer s.logMu.Unlock()
	if s.abuseCounts == nil {
		s.abuseCounts = map[abuseKey]int{}
	}
	s.abuseCounts[k]++
}

// Flush writes the hour's request summary (one line per route, status and
// latency bucket, with a count) and any abuse lines, then persists install
// records. The server calls it hourly and on shutdown. Nothing is written
// per request, so neither the journal's own timestamps nor file times can
// say when a particular request happened.
func (s *Server) Flush() error {
	s.logMu.Lock()
	requests, abuse, reports := s.requestCounts, s.abuseCounts, s.linkReports
	s.requestCounts, s.abuseCounts, s.linkReports = nil, nil, nil
	s.logMu.Unlock()
	for k, n := range requests {
		s.writeLine(s.RequestLog, map[string]any{
			"hour": k.hour, "method": k.method, "route": k.route,
			"status": k.status, "latency": k.latency, "count": n,
		})
	}
	for k, n := range abuse {
		s.writeLine(s.AbuseLog, map[string]any{"hour": k.hour, "tag": k.tag, "reason": k.reason, "count": n})
	}
	for k, n := range reports {
		s.writeLine(s.AbuseLog, map[string]any{"hour": k.hour, "id": k.id, "reason": k.reason, "count": n})
	}
	s.noteStorage(s.Now())
	return s.Store.Flush()
}

func (s *Server) logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		route := logRoute(r.URL.Path)
		method := r.Method
		if method != http.MethodGet && method != http.MethodPost {
			method = "other"
		}
		defer func() {
			// net/http's own panic message names the peer address, so recover
			// here and count it as a 500 on its route.
			if p := recover(); p != nil {
				rec.status = http.StatusInternalServerError
				fail(rec, http.StatusInternalServerError, "internal")
			}
			s.count(logKey{
				hour: s.Now().UTC().Format("2006-01-02T15"), method: method, route: route,
				status: rec.status, latency: latencyBucket(time.Since(start)),
			})
		}()
		next.ServeHTTP(rec, r)
	})
}

func (s *Server) writeLine(w io.Writer, v map[string]any) {
	if w == nil {
		return
	}
	line, _ := json.Marshal(v)
	s.logMu.Lock()
	defer s.logMu.Unlock()
	w.Write(append(line, '\n'))
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, status int, code string) {
	if status == http.StatusServiceUnavailable {
		w.Header().Set("Retry-After", "3600")
	}
	writeJSON(w, status, map[string]string{"error": code})
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	doc, err := s.Config.Current()
	services := map[string]string{}
	for _, name := range config.KnownServices {
		state := "off"
		if err == nil && doc.Enabled(name) {
			state = "on"
		}
		services[name] = state
	}
	writeJSON(w, http.StatusOK, map[string]any{"status": "ok", "version": Version, "commit": Commit, "built": Built, "services": services})
}

// public serves one of the documents every install gets identically. The
// ETag is a hash of the content, so it can't act as a per-install cookie.
func (s *Server) public(path string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		data, err := os.ReadFile(filepath.Join(s.PublicDir, filepath.FromSlash(strings.TrimPrefix(path, "/"))))
		if err != nil {
			fail(w, http.StatusNotFound, "not_found")
			return
		}
		sum := sha256.Sum256(data)
		w.Header().Set("ETag", `"`+hex.EncodeToString(sum[:16])+`"`)
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "public, max-age=300")
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
	}
}

func (s *Server) enabled(w http.ResponseWriter) bool {
	doc, err := s.Config.Current()
	if err != nil || !doc.Enabled(config.ServiceAttest) {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return false
	}
	return true
}

func (s *Server) clientKey(r *http.Request) string {
	m := hmac.New(sha256.New, s.ipSecret)
	m.Write([]byte(s.clientNetOf(r)))
	return hex.EncodeToString(m.Sum(nil))
}

// clientNetOf is the network the request came from, as clientNet reduces it. It is only ever hashed.
func (s *Server) clientNetOf(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	if s.TrustForwardedFor {
		if ip := net.ParseIP(host); ip != nil && ip.IsLoopback() {
			if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
				parts := strings.Split(xff, ",")
				host = strings.TrimSpace(parts[len(parts)-1])
			}
		}
	}
	return clientNet(host)
}

// clientNet is what one client controls: an IPv4 address, or an IPv6
// address's /64, the standard size of one subscriber's network. Keying an
// IPv6 client per address gave it a fresh hourly budget for every address
// it picked (#2988). Spellings of one address (case, zero padding,
// IPv4-mapped) are one key. A host that doesn't parse is used as it is.
func clientNet(host string) string {
	a, err := netip.ParseAddr(host)
	if err != nil {
		return host
	}
	a = a.Unmap().WithZone("")
	if a.Is6() {
		return netip.PrefixFrom(a, 64).Masked().String()
	}
	return a.String()
}

func (s *Server) challenge(w http.ResponseWriter, r *http.Request) {
	if !s.enabled(w) {
		return
	}
	now := s.Now()
	if !s.ipWindow.hit(s.clientKey(r), now, s.ChallengesPerIPPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	c := make([]byte, 32)
	if _, err := rand.Read(c); err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	s.mu.Lock()
	for k, exp := range s.challenges {
		if now.After(exp) {
			delete(s.challenges, k)
		}
	}
	if len(s.challenges) >= maxChallenges {
		s.mu.Unlock()
		fail(w, http.StatusServiceUnavailable, "busy")
		return
	}
	s.challenges[string(c)] = now.Add(challengeTTL)
	s.mu.Unlock()
	writeJSON(w, http.StatusOK, map[string]any{
		"challenge":        base64.StdEncoding.EncodeToString(c),
		"expiresInSeconds": int(challengeTTL.Seconds()),
	})
}

// takeChallenge consumes a challenge; each one works once.
func (s *Server) takeChallenge(c []byte) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	exp, ok := s.challenges[string(c)]
	delete(s.challenges, string(c))
	return ok && !s.Now().After(exp)
}

type registerRequest struct {
	KeyID       string `json:"keyId"`
	Challenge   string `json:"challenge"`
	Attestation string `json:"attestation"`
}

func (s *Server) register(w http.ResponseWriter, r *http.Request) {
	if !s.enabled(w) {
		return
	}
	if !s.ipWindow.hit(s.clientKey(r), s.Now(), s.ChallengesPerIPPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	var req registerRequest
	body := http.MaxBytesReader(w, r.Body, maxRegisterBody)
	dec := json.NewDecoder(body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	keyID, err1 := base64.StdEncoding.DecodeString(req.KeyID)
	challenge, err2 := base64.StdEncoding.DecodeString(req.Challenge)
	att, err3 := base64.StdEncoding.DecodeString(req.Attestation)
	if err1 != nil || err2 != nil || err3 != nil || len(keyID) != sha256.Size {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	if !s.takeChallenge(challenge) {
		fail(w, http.StatusBadRequest, "challenge_expired")
		return
	}
	key, err := s.Verifier.VerifyAttestation(keyID, challenge, att)
	if err != nil {
		fail(w, http.StatusUnauthorized, "invalid_attestation")
		return
	}
	pub, err := appattest.MarshalPublicKey(key.PublicKey)
	if err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	today := s.Now().UTC().Format(store.DayFormat)
	err = s.Store.Register(keyID, store.Install{PublicKey: pub, Environment: key.Environment, CreatedDay: today, LastSeenDay: today})
	switch {
	case errors.Is(err, store.ErrExists):
		fail(w, http.StatusConflict, "already_registered")
	case err != nil:
		fail(w, http.StatusInternalServerError, "internal")
	default:
		// Nothing identifying is returned; the app already knows its key id.
		writeJSON(w, http.StatusCreated, map[string]bool{"registered": true})
	}
}

// attested wraps a feature endpoint: kill switch, assertion, block list and
// per-install rate limit, in that order. The wrapped handler gets the body
// that was signed and never sees the key id.
func (s *Server) attested(h func(http.ResponseWriter, *http.Request, []byte)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !s.enabled(w) {
			return
		}
		keyID, err1 := base64.StdEncoding.DecodeString(r.Header.Get(HeaderKeyID))
		assertion, err2 := base64.StdEncoding.DecodeString(r.Header.Get(HeaderAssertion))
		unix, err3 := strconv.ParseInt(r.Header.Get(HeaderTime), 10, 64)
		if err1 != nil || err2 != nil || err3 != nil || len(keyID) != sha256.Size || len(assertion) == 0 {
			fail(w, http.StatusUnauthorized, "missing_assertion")
			return
		}
		now := s.Now()
		if d := now.Sub(time.Unix(unix, 0)); d > maxClockSkew || d < -maxClockSkew {
			fail(w, http.StatusUnauthorized, "clock_skew")
			return
		}
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxAttestedBody))
		if err != nil {
			fail(w, http.StatusRequestEntityTooLarge, "too_large")
			return
		}
		if s.Store.IsBlocked(keyID) {
			// Deliberately vague: the app stops retrying, an abuser learns little.
			fail(w, http.StatusForbidden, "refused")
			return
		}
		in, err := s.Store.Get(keyID)
		if errors.Is(err, store.ErrNotFound) {
			// The app responds by attesting a new key.
			fail(w, http.StatusUnauthorized, "unknown_key")
			return
		} else if err != nil {
			fail(w, http.StatusInternalServerError, "internal")
			return
		}
		pub, err := appattest.ParsePublicKey(in.PublicKey)
		if err != nil {
			fail(w, http.StatusInternalServerError, "internal")
			return
		}
		var counter uint32
		signed := ClientData(r.Method, r.URL.Path, unix, body)
		if in.Environment == EnvironmentAndroid {
			// Switching Android off (no verifier) stops the installs already registered too.
			if s.Integrity == nil {
				fail(w, http.StatusServiceUnavailable, "disabled")
				return
			}
			var ok bool
			if counter, ok = verifyAndroidAssertion(pub, in.Counter, signed, assertion); !ok {
				fail(w, http.StatusUnauthorized, "invalid_assertion")
				return
			}
			if r.URL.Path != PathLinkSender && r.URL.Path != "/api/v1/ping" {
				fail(w, http.StatusForbidden, "not_available")
				return
			}
		} else if counter, err = appattest.VerifyAssertion(s.Verifier.AppID, pub, in.Counter, signed, assertion); err != nil {
			fail(w, http.StatusUnauthorized, "invalid_assertion")
			return
		}
		if err := s.Store.Advance(keyID, counter, now); err != nil {
			fail(w, http.StatusUnauthorized, "invalid_assertion")
			return
		}
		tag := store.Tag(keyID)
		if !s.keyWindow.hit(tag, now, s.RequestsPerInstallPerHr) {
			s.countAbuse(abuseKey{hour: now.UTC().Format("2006-01-02T15"), tag: tag, reason: "rate_limited"})
			fail(w, http.StatusTooManyRequests, "rate_limited")
			return
		}
		ctx := context.WithValue(r.Context(), attestedKeyID{}, keyID)
		if in.Environment == EnvironmentAndroid {
			ctx = context.WithValue(ctx, androidLimit{}, androidDailyLinks(in, now))
		}
		h(w, r.WithContext(ctx), body)
	}
}

// attestedKeyID carries the verified install key id from attested to the handler it wraps.
type attestedKeyID struct{}

// androidLimit carries an Android install's links-a-day; absent for an iPhone, which has no such limit.
type androidLimit struct{}

// ping is an attested no-op: it lets the app (and the test client) confirm
// its key is registered and the channel works. It carries no content.
func (s *Server) ping(w http.ResponseWriter, r *http.Request, body []byte) {
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) mapsOn(w http.ResponseWriter, ready bool) bool {
	doc, err := s.Config.Current()
	if err != nil || !doc.Enabled(config.ServiceMaps) || !ready {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return false
	}
	return true
}

// untilNextMonth is how long until the spending cap resets.
func untilNextMonth(now time.Time) time.Duration {
	now = now.UTC()
	return time.Date(now.Year(), now.Month()+1, 1, 0, 0, 0, 0, time.UTC).Sub(now)
}

// uploadTranscript takes one episode transcript from a phone that opted in.
// It answers 202 when the transcript is queued, 200 when the episode already
// has a map (or was taken down), and never echoes the transcript back.
func (s *Server) uploadTranscript(w http.ResponseWriter, r *http.Request) {
	if !s.mapsOn(w, s.Maps != nil) {
		return
	}
	needToken, canCheck := s.mapTokenPolicy()
	if !canCheck {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return
	}
	from := s.client(r)
	if !s.mapWindow.hitClient(from, s.Now(), s.MapUploadsPerIPPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	// The token is checked before the body is read, and spent only when
	// the transcript is queued (#743).
	var spend func() error
	if needToken {
		token, ok := s.checkMapToken(w, r)
		if !ok {
			return
		}
		spend = func() error { return s.Tokens.Redeem(s.Now(), token, TokenPurposeMaps) }
	}
	release, ok := s.uploadSlots.Try(from.slot(false))
	if !ok {
		s.mapWindow.refundClient(from)
		fail(w, http.StatusServiceUnavailable, "busy")
		return
	}
	defer release()
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maps.MaxTranscriptBytes))
	if err != nil {
		fail(w, http.StatusBadRequest, "too_large")
		return
	}
	t, err := maps.ParseTranscript(body)
	if err != nil {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	outcome, err := s.Maps.SubmitSpending(t, spend)
	switch {
	case outcome == maps.SpendFailed && tokens.Refused(err):
		// Another upload spent this token since it was checked.
		s.askForToken(w, "token_refused")
	case err != nil:
		fail(w, http.StatusInternalServerError, "internal")
	case outcome == maps.CapReached:
		w.Header().Set("Retry-After", strconv.Itoa(int(untilNextMonth(s.Now()).Seconds())+1))
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "unavailable", "reason": "monthly_cap"})
	case outcome == maps.Busy:
		fail(w, http.StatusServiceUnavailable, "busy")
	case outcome == maps.AlreadyMapped:
		writeJSON(w, http.StatusOK, map[string]string{"status": "mapped"})
	case outcome == maps.Withdrawn:
		writeJSON(w, http.StatusOK, map[string]string{"status": "withdrawn"})
	default:
		writeJSON(w, http.StatusAccepted, map[string]string{"status": "accepted"})
	}
}

// getMap serves one episode's map. Maps are the same for everyone, so like
// the config they can be cached briefly; a takedown shows within minutes.
func (s *Server) getMap(w http.ResponseWriter, r *http.Request) {
	if !s.mapsOn(w, s.MapStore != nil) {
		return
	}
	data, err := s.MapStore.MapBytes(r.PathValue("key"))
	switch {
	case errors.Is(err, maps.ErrNotFound):
		fail(w, http.StatusNotFound, "not_found")
	case err != nil:
		fail(w, http.StatusInternalServerError, "internal")
	default:
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "public, max-age=300")
		w.Write(data)
	}
}
