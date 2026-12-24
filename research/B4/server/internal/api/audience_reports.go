package api

import (
	"errors"
	"html"
	"io"
	"log"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"time"

	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
)

// Reports on an audience link (#6012). Outside the categories that act at once, a report is filed and counted,
// and the link comes down on the report that brings the count to the link's number from different people.
//
// "Different people" is told apart per link by the reporter's wider network: an IPv4 /16 or an IPv6 /48, so a
// stranger who switches between addresses of one provider stays one reporter. The key is reports.Store.Handle
// over the link id and that network, the same keyed hash (its key lives only in this process) the 7-day reason
// window already uses, and it is kept here in memory only, per link, until the link comes down or, within the hour, ends (ForgetEndedAudienceReporters). The
// link's own meta.json keeps only the count. After a restart the keys are new, so a reporter can count again:
// that errs towards taking the link down.

// audienceNet is the wider network one reporter is counted by.
func audienceNet(host string) string {
	a, err := netip.ParseAddr(host)
	if err != nil {
		// clientNetOf gives an IPv6 client as its /64 already; widen that prefix like an address.
		p, perr := netip.ParsePrefix(host)
		if perr != nil {
			return host
		}
		a = p.Addr()
	}
	a = a.Unmap().WithZone("")
	if a.Is6() {
		return netip.PrefixFrom(a, 48).Masked().String()
	}
	return netip.PrefixFrom(a, 16).Masked().String()
}

// audienceReporterNew records this reporter for the link and says whether they are new to it.
func (s *Server) audienceReporterNew(id, key string, now time.Time) bool {
	s.audienceMu.Lock()
	defer s.audienceMu.Unlock()
	if s.audienceReporters == nil {
		s.audienceReporters = map[string]map[string]time.Time{}
	}
	// Links end within 30 days, so a set older than that belongs to a link that has ended.
	for link, set := range s.audienceReporters {
		newest := time.Time{}
		for _, at := range set {
			if at.After(newest) {
				newest = at
			}
		}
		if now.Sub(newest) > links.Lifetime {
			delete(s.audienceReporters, link)
		}
	}
	set := s.audienceReporters[id]
	if set == nil {
		set = map[string]time.Time{}
		s.audienceReporters[id] = set
	}
	if _, seen := set[key]; seen {
		return false
	}
	set[key] = now
	return true
}

// forgetAudienceReporters drops a link's reporter keys once it has come down.
func (s *Server) forgetAudienceReporters(id string) {
	s.audienceMu.Lock()
	defer s.audienceMu.Unlock()
	delete(s.audienceReporters, id)
}

// audienceReport handles a report on a link that may be an audience link. It answers handled=false for an
// ordinary link, a category that acts at once, or the report that reaches the count: the caller then takes the
// link down as for any report. Otherwise it files the report, writes the "Report counted" page and answers true.
func (s *Server) audienceReport(w http.ResponseWriter, r *http.Request, id string, d reportrules.Decision, reason string, now time.Time) (handled bool) {
	if d.Category.ActsAtOnce() {
		// The link comes down on this report, so who reported it before need not be kept.
		s.forgetAudienceReporters(id)
		return false
	}
	info, err := s.Links.Info(id, now)
	if err != nil || info.AudienceReports < 2 {
		return false
	}
	host := s.clientNetOf(r)
	key := s.Reports.Handle("audience", id+"\x00"+audienceNet(host))
	count, reportsNeeded := info.AudienceCount, info.AudienceReports
	if s.audienceReporterNew(id, key, now) {
		count, reportsNeeded, err = s.Links.CountAudienceReport(id, now)
		if errors.Is(err, links.ErrNotAudience) {
			return false
		}
		if err != nil {
			// Not counted, so not kept up on the count either: fall back to the ordinary rule.
			log.Print("audience: report could not be counted, link taken down as an ordinary one")
			return false
		}
	}
	if count >= reportsNeeded {
		s.forgetAudienceReporters(id)
		return false
	}
	ref, err := reports.NewRef()
	if err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return true
	}
	s.countLinkReport(linkReportKey{hour: now.UTC().Format("2006-01-02T15"), id: id, reason: string(d.Category)})
	filed := s.Reports.Add(reports.Record{Ref: ref, LinkID: id, Category: d.Category, At: now, Reason: reason}) == nil
	if !filed {
		log.Print("reports: record not saved")
	}
	writeCountedPage(w, id, ref, count, reportsNeeded, filed, d.ReasonOutstanding && filed)
	return true
}

// writeCountedPage is the acknowledgement for a report that counted but did not take an audience link down.
func writeCountedPage(w http.ResponseWriter, id, ref string, count, reportsNeeded int, filed, askReason bool) {
	id, ref = html.EscapeString(id), html.EscapeString(ref)
	n := strconv.Itoa(reportsNeeded)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	var b strings.Builder
	b.WriteString(`<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Report counted</title>`)
	b.WriteString(`<style>body{font:17px/1.55 system-ui,sans-serif;margin:0;background:#faf9f6;color:#252524}main{max-width:42rem;margin:auto;padding:1.5rem}a{color:#305d78}.rule{display:grid;grid-template-columns:3.5rem 1fr;gap:.4rem;align-items:start}.rule>span:first-child{display:flex;justify-content:center;padding-top:.35rem}small{color:#555}</style><main>`)
	b.WriteString(`<h1>Report counted</h1><p class="rule"><span>` + links.ReportDots(count, reportsNeeded) + `</span><span>Thank you. This link went to many listeners, so it stays up until ` + n + ` people report it. Yours is counted<span class="count"> (` + strconv.Itoa(count) + ` of ` + n + `)</span>.</span></p>`)
	if filed {
		b.WriteString(`<p>Your reference number is <strong>` + ref + `</strong>.</p>`)
	}
	if askReason {
		b.WriteString(`<form method="post" action="/l/` + id + `/report/reason"><input type="hidden" name="ref" value="` + ref + `"><p><label for="reason">Please tell us briefly why you are reporting this link. A few words are enough.</label></p><p><textarea id="reason" name="reason" rows="4" cols="40" maxlength="2000" required></textarea></p><button type="submit">Send</button></form>`)
	}
	b.WriteString(`<p><small>A person reads every report within 3 business days.</small></p>`)
	b.WriteString(policyFooter() + `</main></html>`)
	io.WriteString(w, b.String())
}

// ForgetEndedAudienceReporters drops the reporter keys of every link no longer served: ended, taken down by
// hand, or gone. smserver runs it hourly, so no key outlives its link by more than an hour.
func (s *Server) ForgetEndedAudienceReporters(now time.Time) {
	s.audienceMu.Lock()
	defer s.audienceMu.Unlock()
	for link := range s.audienceReporters {
		if s.Links == nil || s.Links.Live(link, now) != nil {
			delete(s.audienceReporters, link)
		}
	}
}
