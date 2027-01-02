package api

import (
	"bytes"
	"errors"
	"html"
	"io"
	"log"
	"mime"
	"mime/multipart"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
)

const PathLinks = "/api/v1/links"
const routeLinks = "/l/*"

// linksPerHour is how many links one client network may make (and withdraw) in an hour.
const linksPerHour = 30

func (s *Server) linksUp() bool {
	doc, err := s.Config.Current()
	return err == nil && doc.Enabled(config.ServiceLinks) && s.Links != nil && links.ValidInstallURL(s.LinkInstallURL)
}

func (s *Server) linksOn(w http.ResponseWriter) bool {
	if !s.linksUp() {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return false
	}
	return true
}

// Upload is multipart/form-data with exactly two parts, preview and packet, in
// either order. Both are sealed on the phone (#805) and stored as they came: the
// server checks only their sealed header and size, never decodes them, and asks
// for no identity.
func (s *Server) uploadLink(w http.ResponseWriter, r *http.Request) {
	if !s.linksOn(w) {
		return
	}
	from := s.client(r)
	if !s.linkWindow.hitClient(from, s.Now(), linksPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	// A 503 is the server's trouble, so it gives the try back.
	giveBack := func() { s.linkWindow.refundClient(from) }
	// Full is answered before the body is read when its stated size, less the multipart framing, can't fit.
	if !s.Links.HasRoom(r.ContentLength - (64 << 10)) {
		giveBack()
		fail(w, http.StatusServiceUnavailable, "full")
		return
	}
	// A permit (sender.go) ties the new link to its sender for the strike ladder (#2239). A bad one is
	// refused before the packet is read; it is spent only once the packet has passed its checks.
	permit := r.Header.Get(HeaderLinkPermit)
	allowance := networkAllowance("link", from)
	if permit != "" || s.RequireLinkPermit {
		if s.Senders == nil {
			fail(w, http.StatusServiceUnavailable, "disabled")
			return
		}
		if permit == "" {
			fail(w, http.StatusForbidden, "permit_required")
			return
		}
		sender, ok := s.permits.peek(permit, s.Now())
		if !ok {
			fail(w, http.StatusForbidden, "bad_permit")
			return
		}
		allowance = senderAllowance(sender)
	}
	// The day's bytes, answered before the body is read when its stated size can't fit.
	if !s.shareFits(allowance, r.ContentLength-(64<<10), s.Now()) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	media, params, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || media != "multipart/form-data" || params["boundary"] == "" {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	// Bound multipart headers and framing too; ParseMultipartForm would spill
	// oversized uploads to disk before enforcing the individual part limits.
	// The body is received to disk at the sender's pace (upload_spool.go, #6537); then one
	// buffered packet at a time leaves room under the service's 128 MB limit for map uploads,
	// runtime overhead and growing read buffers.
	spooled, ok := s.spoolUpload(w, r, links.MaxPacketBytes+links.MaxPreviewBytes+(64<<10), from.slot(permit != ""), giveBack)
	if !ok {
		return
	}
	defer spooled()
	slot, ok := s.takeLinkSlot(w, r, giveBack)
	if !ok {
		return
	}
	defer slot()
	mr := multipart.NewReader(r.Body, params["boundary"])
	var packet, preview []byte
	seen := map[string]bool{}
	for {
		part, err := mr.NextPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			linkReadFailure(w, err)
			return
		}
		name := part.FormName()
		if seen[name] || (name != "preview" && name != "packet") {
			fail(w, http.StatusBadRequest, "bad_request")
			return
		}
		seen[name] = true
		limit := links.MaxPacketBytes
		if name == "preview" {
			limit = links.MaxPreviewBytes
		}
		data, err := io.ReadAll(io.LimitReader(part, int64(limit)+1))
		if err != nil {
			linkReadFailure(w, err)
			return
		}
		if len(data) > limit {
			fail(w, http.StatusRequestEntityTooLarge, "too_large")
			return
		}
		if name == "preview" {
			preview = data
		} else {
			packet = data
		}
	}
	if !seen["preview"] || !seen["packet"] || len(packet) == 0 {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	if !links.Sealed(preview, links.PartPreview) {
		fail(w, http.StatusBadRequest, "bad_preview")
		return
	}
	if !links.Sealed(packet, links.PartPacket) {
		fail(w, http.StatusBadRequest, "bad_packet")
		return
	}
	now := s.Now()
	// An owner's audience link (#6012, audience_upload.go): checked before anything is stored, and refused
	// whole (no link made) when it cannot be one, so the owner's script never prints a link that is not.
	opts, isAudience, ok := s.audienceUpload(w, r, permit, packet, preview, now)
	if !ok {
		return
	}
	handle, daily := "", 0
	if permit != "" {
		spent, ok := s.permits.take(permit, now)
		if !ok {
			fail(w, http.StatusForbidden, "bad_permit")
			return
		}
		handle, daily = spent.handle, spent.dailyLinks
		// A strike can land between the check and the upload.
		if allowed, err := s.Senders.Allowed(handle, now); err != nil {
			fail(w, http.StatusInternalServerError, "internal")
			return
		} else if !allowed {
			fail(w, http.StatusForbidden, "sharing_paused")
			return
		}
	}
	// The sender's manage hash (#6274) comes as a header, never a multipart part: a server from before
	// refuses unknown parts but ignores a header, so a new app keeps making links against it. A header that
	// is not a hash is refused, so the app never believes a link can be withdrawn when it can't.
	if h := r.Header.Get(HeaderManageHash); h != "" {
		if !links.ValidManageHash(h) {
			fail(w, http.StatusBadRequest, "bad_manage_hash")
			return
		}
		opts.ManageHash = h
	}
	undoBytes, ok := s.reserveShare(allowance, int64(len(packet)+len(preview)), now)
	if !ok {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	// An Android install's links today, counted as they are made so permits held together can't pass the cap.
	day := ""
	if daily > 0 {
		var ok bool
		if day, ok = s.androidLinks.reserve(handle, 1, daily, now); !ok {
			undoBytes()
			fail(w, http.StatusTooManyRequests, "daily_limit")
			return
		}
	}
	id, expires, err := s.Links.PutWith(packet, preview, now, opts)
	if err != nil && day != "" {
		s.androidLinks.refund(handle, 1, day)
	}
	if err != nil {
		undoBytes()
	}
	if errors.Is(err, links.ErrFull) {
		giveBack()
		fail(w, http.StatusServiceUnavailable, "full")
		return
	}
	if err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	if handle != "" {
		// A link made with a permit is always attributed: if the tie cannot be kept, the link does not
		// stand, and the app asks again.
		if err := s.Senders.Bind(id, handle, expires); err != nil {
			log.Print("senders: link could not be tied to its sender, link removed")
			s.Links.Takedown(id)
			undoBytes()
			fail(w, http.StatusInternalServerError, "internal")
			return
		}
	}
	out := map[string]any{"id": id, "path": "/l/" + id, "expiresAt": expires}
	// Said only when this link's manage hash is stored (#6274): the app offers Withdraw for a link only on this
	// word, so a server from before (which ignores the header and answers without it) never gets a Withdraw
	// button that could only fail.
	if opts.ManageHash != "" {
		out["withdrawable"] = true
	}
	// A reply box, if the phone sent one (#4675, reply_box.go). Made only after the link stands and is bound
	// to its sender; if it cannot be made the link still stands, answered without "replyBox".
	if s.makeReplyBox(r, id, expires, now) {
		out["replyBox"] = true
	} else if isAudience {
		// An audience link exists for its answers: without its box it is not made at all.
		log.Print("audience: reply box not made, link removed")
		s.Links.Takedown(id)
		undoBytes()
		giveBack()
		fail(w, http.StatusServiceUnavailable, "replies_off")
		return
	}
	if isAudience {
		out["audience"] = map[string]int{"reports": opts.AudienceReports, "days": opts.Days}
	}
	writeJSON(w, http.StatusCreated, out)
	s.noteStorage(now)
}

// HeaderManageHash carries the SHA-256 (lowercase hex) of the sender's manage secret when a link is made
// (#6274). The secret itself is sent only to withdraw the link, as a Bearer token.
const HeaderManageHash = "Sm-Manage-Hash"

// pathLinkWithdraw is the route name the request log records for a withdrawal, never the link's id.
const pathLinkWithdraw = PathLinks + "/{id}/withdraw"

// withdrawLink is POST /api/v1/links/{id}/withdraw with the manage secret as a Bearer token (#6274). A wrong
// or missing secret, a link made without one and an unknown id all answer the same 404 bytes. The right
// secret answers 200 {"withdrawn":true} whatever the link's state, and only a live link changes (its content
// is deleted in the same call); a held or taken-down link is never changed and its sender is not told.
// Counted with link creation in the per-network hour.
func (s *Server) withdrawLink(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksOn(w) {
		return
	}
	now := s.Now()
	if !s.linkWindow.hitClient(s.client(r), now, linksPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	changed, err := s.Links.Withdraw(r.PathValue("id"), clubProof(r), now)
	if errors.Is(err, links.ErrNotFound) {
		fail(w, http.StatusNotFound, "not_found")
		return
	}
	if err != nil && !changed {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	if err != nil {
		// Withdrawn and refused everywhere; some content is left for the daily sweep.
		log.Print("links: withdrawn link's content not fully deleted; the sweep will")
	}
	writeJSON(w, http.StatusOK, map[string]bool{"withdrawn": true})
}

func linkReadFailure(w http.ResponseWriter, err error) {
	var large *http.MaxBytesError
	if errors.As(err, &large) {
		fail(w, http.StatusRequestEntityTooLarge, "too_large")
	} else {
		fail(w, http.StatusBadRequest, "bad_request")
	}
}

func linkFailure(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, links.ErrNotFound):
		fail(w, http.StatusNotFound, "not_found")
	case errors.Is(err, links.ErrWithdrawn):
		// Its own word, so the friend's app and web page can say the sender withdrew it (#6274). Older clients
		// read any 410 as an ended link.
		fail(w, http.StatusGone, "withdrawn")
	case errors.Is(err, links.ErrGone):
		fail(w, http.StatusGone, "expired_or_removed")
	default:
		fail(w, http.StatusInternalServerError, "internal")
	}
}

func linkHeaders(w http.ResponseWriter) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Robots-Tag", "noindex, nofollow")
	// The page runs only its own two modules and fetches only its own sealed preview.
	w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
}

// The page a friend opens in a browser. Every way it can fail answers a page in plain words, never the
// API's JSON, which the apps keep on /preview and /packet (#3251). The status code still tells a caller
// not found, gone and off apart; the words do not, so a taken-down link reads like an expired one.
// liveLinkInfo answers as Store.Live, then reads what the landing page says about the link (#6012). A link
// that ended between the two reads answers ErrGone, like any ended link.
func (s *Server) liveLinkInfo(id string) (links.LinkInfo, error) {
	now := s.Now()
	if err := s.Links.Live(id, now); err != nil {
		return links.LinkInfo{}, err
	}
	info, err := s.Links.Info(id, now)
	if err != nil {
		return links.LinkInfo{}, links.ErrGone
	}
	return info, nil
}

func (s *Server) getLink(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksUp() {
		s.linkUnavailablePage(w, r, http.StatusServiceUnavailable, links.UnavailablePaused)
		return
	}
	id := r.PathValue("id")
	info, err := s.liveLinkInfo(id)
	if err != nil {
		switch {
		case errors.Is(err, links.ErrNotFound):
			s.linkUnavailablePage(w, r, http.StatusNotFound, links.UnavailableGone)
		case errors.Is(err, links.ErrWithdrawn):
			s.linkUnavailablePage(w, r, http.StatusGone, links.UnavailableWithdrawn)
		case errors.Is(err, links.ErrGone):
			s.linkUnavailablePage(w, r, http.StatusGone, links.UnavailableGone)
		default:
			s.linkUnavailablePage(w, r, http.StatusInternalServerError, links.UnavailableError)
		}
		return
	}
	var page bytes.Buffer
	if err := links.RenderLink(&page, id, s.LinkInstallURL, s.LinkWebURL, info); err != nil {
		s.linkUnavailablePage(w, r, http.StatusInternalServerError, links.UnavailableError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Write(page.Bytes())
}

func (s *Server) linkUnavailablePage(w http.ResponseWriter, r *http.Request, status int, reason links.Unavailable) {
	installURL := s.LinkInstallURL
	if !links.OffersIPhoneInstall(r.UserAgent()) {
		installURL = ""
	}
	var page bytes.Buffer
	if err := links.RenderUnavailable(&page, reason, installURL); err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(status)
	w.Write(page.Bytes())
}

// The sealed preview, byte for byte. The landing page opens it in the browser.
func (s *Server) getLinkPreview(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksOn(w) {
		return
	}
	data, err := s.Links.Preview(r.PathValue("id"), s.Now())
	if err != nil {
		linkFailure(w, err)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Write(data)
}

// The landing page's two modules, embedded in the binary.
func (s *Server) getLinkScript(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksOn(w) {
		return
	}
	data, ok := links.PageScript(strings.TrimPrefix(r.URL.Path, "/l/"))
	if !ok {
		fail(w, http.StatusNotFound, "not_found")
		return
	}
	w.Header().Set("Content-Type", "text/javascript; charset=utf-8")
	w.Write(data)
}

// The picture a messenger's preview card shows for every share link (#5271). It is one constant file, so it answers
// while the links service is off too, and it is cacheable. It skips linkHeaders: an image needs neither no-store nor
// the page's CSP. Like every /l/ path it is logged only as the route /l/* in the hourly aggregate.
func (s *Server) getLinkCard(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Robots-Tag", "noindex")
	w.Write(links.CardPNG)
}

// LinkExpiresHeader carries the packet's expiry day, e.g. 2026-12-06.
const LinkExpiresHeader = "X-SM-Link-Expires"

func (s *Server) getLinkPacket(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksOn(w) {
		return
	}
	f, expires, err := s.Links.PacketUntil(r.PathValue("id"), s.Now())
	if err != nil {
		linkFailure(w, err)
		return
	}
	defer f.Close()
	// The day the link stops working, UTC, and nothing finer: the page words it for the friend (#2168). No
	// creation time (Lifetime is fixed) and no key; a held link is 410 above and never reaches here.
	w.Header().Set(LinkExpiresHeader, expires.UTC().Format("2006-01-02"))
	// This server keeps opened marks, so a friend's client may offer to send one (#5275). A client that
	// doesn't see it, against a server from before, sends nothing and shows no notice.
	w.Header().Set(LinkOpenedHeader, "1")
	s.setAudienceHeader(w, r.PathValue("id"))
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Disposition", `attachment; filename="shared.spokenmargins"`)
	http.ServeContent(s.pacedDownload(w), r, "", time.Time{}, f)
}

// Opened marks (#5275). A friend's browser or app posts the link's opened-token when they press Play or
// another start control; the sender's app asks with the same token whether it was. The token is an
// HMAC of the link id under the link's key, so only someone holding the whole link can make or read a
// mark: a messenger's preview fetcher or a scanner holding /l/<id> can't. The store keeps only the
// token's hash, with no time, address, device or count, and the request log names only /l/*.
const (
	LinkOpenedHeader      = "X-SM-Link-Opened"
	LinkOpenedTokenHeader = "X-SM-Opened-Token"
	// A token is 64 hex characters; anything much longer is not one, and is not read.
	maxOpenedBody = 128
	// Opened posts per client network and hour, in their own window: a friend's report allowance is
	// separate (linkReportWindow).
	linkOpenedPerHour = 30
)

// markLinkOpened answers 204 to every well-formed post, whether or not a mark was kept, so the answer
// says nothing about the link.
func (s *Server) markLinkOpened(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksOn(w) {
		return
	}
	id := r.PathValue("id")
	if !links.ValidID(id) {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, maxOpenedBody+1))
	if err != nil || len(body) > maxOpenedBody || !links.ValidOpenedToken(string(body)) {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	if !s.linkOpenedWindow.hit(s.clientKey(r), s.Now(), linkOpenedPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	// Unknown, expired and disabled links are answered like live ones; a write error is too, so the
	// answer never tells a caller anything.
	_ = s.Links.MarkOpened(id, string(body), s.Now())
	w.WriteHeader(http.StatusNoContent)
}

// linkOpened answers whether the token's mark is on the link. Only the sender's app asks, so it answers
// no CORS.
func (s *Server) linkOpened(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !s.linksOn(w) {
		return
	}
	id, token := r.PathValue("id"), r.Header.Get(LinkOpenedTokenHeader)
	if !links.ValidID(id) || !links.ValidOpenedToken(token) {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"opened": s.Links.IsOpened(id, token, s.Now())})
}

// Report this link (#2239). Every report takes the link down at once and blind: nobody reads what it
// held. The category is required from the first report; the written reason is owed from a reporter's
// second report within 7 days, in every category, and is collected on a second page so it never holds
// up the takedown. Only an abuse-material report may send the full link, key included: it is held for a
// year unread (links.Store.Hold, #2235) before the link comes down. For every other category a "link"
// field is dropped unread, so the key is never stored.
const (
	// Room for a 2048-byte link and a 6000-byte reason, each percent-encoded.
	maxReportForm = 32 << 10
	maxReportLink = 2048
	// The reporter's handle is kept for the 7-day reason window and the record for the 90-day strike
	// window, no longer (reports.Store.Sweep).
	reportHandleKeep = 7 * 24 * time.Hour
	reportRecordKeep = 90 * 24 * time.Hour
)

func (s *Server) reportConfig() reportrules.Config {
	if s.ReportRules.ReasonWindow == 0 {
		return reportrules.DefaultConfig()
	}
	return s.ReportRules
}

func (s *Server) reportLink(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !fromOwnPage(w, r) {
		return
	}
	if !s.linksOn(w) {
		return
	}
	if s.Reports == nil {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return
	}
	if !s.linkReportWindow.hit(s.clientKey(r), s.Now(), 30) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	id := r.PathValue("id")
	r.Body = http.MaxBytesReader(w, r.Body, maxReportForm)
	if err := r.ParseForm(); err != nil {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	// Read the body only: query parameters cannot choose a category or a reason.
	categories, reasons, fulls := r.PostForm["category"], r.PostForm["reason"], r.PostForm["link"]
	if len(categories) != 1 || len(reasons) > 1 || len(fulls) > 1 {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	reason := ""
	if len(reasons) == 1 {
		reason = strings.TrimSpace(reasons[0])
		if len(reason) > reports.MaxReasonBytes || !utf8.ValidString(reason) {
			fail(w, http.StatusBadRequest, "bad_reason")
			return
		}
	}
	now := s.Now()
	cfg := s.reportConfig()
	handle := s.Reports.Handle("net", s.clientNetOf(r))
	// Counted only for a category and a link that exist.
	var prior []time.Time
	if _, err := reportrules.ParseCategory(categories[0]); err == nil && !errors.Is(s.Links.Live(id, now), links.ErrNotFound) {
		prior = s.Reports.Note(handle, now, cfg.ReasonWindow, cfg.ReasonFromNth)
	}
	d := cfg.Intake(reportrules.Submission{Category: categories[0], Reason: reason, Channel: reportrules.ChannelForm}, prior, now)
	if d.Err != nil {
		fail(w, http.StatusBadRequest, "bad_category")
		return
	}
	// An audience link outside the categories that act at once (#6012, audience_reports.go): filed and
	// counted, and down only on the report that reaches its number.
	if s.audienceReport(w, r, id, d, reason, now) {
		return
	}
	ref, err := reports.NewRef()
	if err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	if d.SendFullLink {
		// Hold before takedown: a plain takedown deletes the ciphertext the year-long hold has to keep.
		// The link is used only if it names this link id; a missing or wrong one never stops the takedown.
		var full []byte
		if len(fulls) == 1 && len(fulls[0]) <= maxReportLink && strings.Contains(fulls[0], "/l/"+id) {
			full = []byte(strings.TrimSpace(fulls[0]))
		}
		perClient := s.HoldsPerClientPerDay
		if perClient <= 0 {
			perClient = 5
		}
		// Only a link that exists, and is not already held, can use up a client's allowance or raise a cap
		// alert: a made-up id must not forge an alert for the owner, and a re-report of a held link begins no
		// new hold (its link is added to the held ones, up to the per-item cap).
		if err := s.Links.Live(id, now); errors.Is(err, links.ErrNotFound) {
			linkFailure(w, err)
			return
		}
		var holdErr error
		if !s.Links.IsHeld(id) {
			if _, ok := s.holdQuota.reserve(s.clientKey(r), 1, perClient, now); !ok {
				holdErr = links.ErrHoldCap
				if err := s.Links.NoteHoldRefused(id, "holds today from one client network at the cap of "+strconv.Itoa(perClient), now); err != nil {
					log.Print("reports: cap line could not be written")
				}
			}
		}
		if holdErr == nil {
			holdErr = s.Links.Hold(id, "form-"+ref, full, now)
		}
		if holdErr != nil {
			if errors.Is(holdErr, links.ErrNotFound) {
				linkFailure(w, holdErr)
				return
			}
			if errors.Is(holdErr, links.ErrHoldCap) {
				// Not a plain takedown, which would delete the ciphertext a real report needs. The link goes
				// dark and keeps its content until its own 30 days are up. The owner is alerted and decides
				// (docs/legal/cybertipline-runbook.md, "The hold cap"). The reporter did nothing wrong, so
				// they see the normal page.
				log.Print("reports: HOLD CAP REACHED, link disabled and its content kept 30 days; the owner must hold it by hand (see the access log)")
				// The key goes beside the ciphertext, or the owner's hold by hand could not open it.
				if len(full) > 0 {
					if err := s.Links.ParkLink(id, full); err != nil {
						log.Print("reports: reported link could not be parked")
					}
				}
				if err := s.Links.Disable(id, now); err != nil {
					log.Print("reports: link could not be disabled")
					fail(w, http.StatusInternalServerError, "internal")
					return
				}
			} else if !errors.Is(s.Links.Live(id, now), links.ErrGone) {
				// The hold did its work if the link is already down (only its log line failed). Otherwise the
				// link goes dark now and keeps its content, so a retry can still hold it; the reporter is told
				// to try again and the owner's runbook command holds it by hand.
				log.Print("reports: hold failed, link disabled without a hold")
				if s.Links.Disable(id, now) != nil {
					log.Print("reports: link could not be disabled")
				}
				fail(w, http.StatusInternalServerError, "internal")
				return
			} else {
				log.Print("reports: hold finished with an error")
			}
		}
	} else {
		if err := s.Links.Live(id, now); err != nil {
			linkFailure(w, err)
			return
		}
		if err := s.Links.Takedown(id); err != nil {
			linkFailure(w, err)
			return
		}
	}
	s.countLinkReport(linkReportKey{hour: now.UTC().Format("2006-01-02T15"), id: id, reason: string(d.Category)})
	// The link is already down. Counting it against its sender (a link made without a permit has none)
	// or saving the record must not turn that into an error page.
	if s.Senders != nil && d.CountsForSender {
		if _, err := s.Senders.Report(cfg, id, now); err != nil {
			log.Print("senders: report not counted")
		}
	}
	filed := s.Reports.Add(reports.Record{Ref: ref, LinkID: id, Category: d.Category, At: now, Reason: reason}) == nil
	if !filed {
		log.Print("reports: record not saved")
	}
	writeReportPage(w, id, ref, filed, d.ReasonOutstanding && filed)
}

// reportReason is the second page of the form: it adds the written reason to a report already filed.
func (s *Server) reportReason(w http.ResponseWriter, r *http.Request) {
	linkHeaders(w)
	if !fromOwnPage(w, r) {
		return
	}
	if !s.linksOn(w) {
		return
	}
	if s.Reports == nil {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return
	}
	if !s.linkReportWindow.hit(s.clientKey(r), s.Now(), 30) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	id := r.PathValue("id")
	r.Body = http.MaxBytesReader(w, r.Body, maxReportForm)
	if err := r.ParseForm(); err != nil {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	refs, reasons := r.PostForm["ref"], r.PostForm["reason"]
	if len(refs) != 1 || len(reasons) != 1 {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	switch err := s.Reports.AddReason(refs[0], id, reasons[0]); {
	case err == nil, errors.Is(err, reports.ErrReasonGiven):
	case errors.Is(err, reports.ErrReasonMissing), errors.Is(err, reports.ErrReasonTooLong):
		fail(w, http.StatusBadRequest, "bad_reason")
		return
	case errors.Is(err, reports.ErrNotFound):
		fail(w, http.StatusNotFound, "not_found")
		return
	default:
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	io.WriteString(w, `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Report received</title><p>Thank you. Your reason has been added to the report.</p>`)
	io.WriteString(w, policyFooter()+`</html>`)
}

// writeReportPage is the acknowledgement. ref is letters and digits only, so it needs no escaping.
func writeReportPage(w http.ResponseWriter, id, ref string, filed, askReason bool) {
	id, ref = html.EscapeString(id), html.EscapeString(ref)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	var b strings.Builder
	b.WriteString(`<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Link reported</title><p>Thank you. This link has been taken down.</p>`)
	if filed {
		b.WriteString(`<p>Your reference number is <strong>` + ref + `</strong>.</p>`)
	}
	if askReason {
		b.WriteString(`<form method="post" action="/l/` + id + `/report/reason"><input type="hidden" name="ref" value="` + ref + `"><p><label for="reason">Please tell us briefly why you are reporting this link. A few words are enough.</label></p><p><textarea id="reason" name="reason" rows="4" cols="40" maxlength="2000" required></textarea></p><button type="submit">Send</button></form>`)
	}
	b.WriteString(policyFooter() + `</html>`)
	io.WriteString(w, b.String())
}

// policyFooter links the published policies from the report pages (#2238). The titles and paths are
// constants in the links package, so they need no escaping.
func policyFooter() string {
	var b strings.Builder
	b.WriteString(`<footer><p>`)
	for i, l := range links.PolicyLinks {
		if i > 0 {
			b.WriteString(` · `)
		}
		b.WriteString(`<a href="` + l.Path + `">` + l.Title + `</a>`)
	}
	b.WriteString(`</p></footer>`)
	return b.String()
}

type linkReportKey struct{ hour, id, reason string }

func (s *Server) countLinkReport(k linkReportKey) {
	s.logMu.Lock()
	defer s.logMu.Unlock()
	if s.linkReports == nil {
		s.linkReports = map[linkReportKey]int{}
	}
	s.linkReports[k]++
}

// All paths below /l/, including malformed ids and reports, share one route.
func isLinkRoute(path string) bool { return strings.HasPrefix(path, "/l/") }

// isLinkWithdrawRoute matches /api/v1/links/<anything>/withdraw, so the log names the route and never the id.
func isLinkWithdrawRoute(path string) bool {
	rest, ok := strings.CutPrefix(path, PathLinks+"/")
	return ok && strings.HasSuffix(rest, "/withdraw")
}
