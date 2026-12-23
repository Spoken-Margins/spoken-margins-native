package api

import (
	"errors"
	"log"
	"net/http"
	"strconv"
	"time"

	"spokenmargins.dev/bridge/internal/audience"
	"spokenmargins.dev/bridge/internal/links"
)

// LinkAudienceHeader goes on an audience link's /reply and /packet answers (#6012), with the number of
// reports from different people that take it down. Only the server sets it, after the owner's signature was
// checked at upload, so the web listener can say truthfully that Spoken Margins hears the answers: a link
// maker cannot write it, as they could write anything into the sealed reply part.
const LinkAudienceHeader = "X-SM-Link-Audience"

// audienceUpload reads an upload's audience claim. No claim headers: an ordinary link (ok, not audience). A
// claim: the server must have the owner's key, take answers, and be sent a reply box, and the signature must
// cover this upload; otherwise the upload is refused here and no link is made. A permit (an app's sender) and
// a claim never go together: an audience link has no sender to strike.
func (s *Server) audienceUpload(w http.ResponseWriter, r *http.Request, permit string, packet, preview []byte, now time.Time) (links.PutOptions, bool, bool) {
	claims, sigs := r.Header.Values(audience.HeaderClaim), r.Header.Values(audience.HeaderSignature)
	if len(claims) == 0 && len(sigs) == 0 {
		return links.PutOptions{}, false, true
	}
	if len(claims) != 1 || len(sigs) != 1 || permit != "" {
		fail(w, http.StatusBadRequest, "bad_audience")
		return links.PutOptions{}, true, false
	}
	if !s.Audience.HasKey() {
		fail(w, http.StatusServiceUnavailable, "audience_off")
		return links.PutOptions{}, true, false
	}
	if !s.repliesUp() {
		fail(w, http.StatusServiceUnavailable, "replies_off")
		return links.PutOptions{}, true, false
	}
	box, ok := replyHeaders(r)
	if !ok {
		fail(w, http.StatusBadRequest, "reply_box_required")
		return links.PutOptions{}, true, false
	}
	claim, err := s.Audience.Verify(claims[0], sigs[0], packet, preview,
		audience.Reply{ID: box.id, ReadHash: box.readHash, PostHash: box.postHash, Part: box.part}, now)
	switch {
	case err == nil:
	case errors.Is(err, audience.ErrNoKey):
		fail(w, http.StatusServiceUnavailable, "audience_off")
		return links.PutOptions{}, true, false
	case errors.Is(err, audience.ErrStale):
		fail(w, http.StatusForbidden, "audience_clock")
		return links.PutOptions{}, true, false
	default:
		log.Print("audience: upload refused, signature or claim did not pass")
		fail(w, http.StatusForbidden, "bad_audience")
		return links.PutOptions{}, true, false
	}
	return links.PutOptions{Days: claim.Days, AudienceReports: claim.Reports}, true, true
}

// setAudienceHeader marks an audience link's answer. Any other link, or one that cannot be read, gets none.
func (s *Server) setAudienceHeader(w http.ResponseWriter, id string) {
	info, err := s.Links.Info(id, s.Now())
	if err == nil && info.AudienceReports >= 2 {
		w.Header().Set(LinkAudienceHeader, strconv.Itoa(info.AudienceReports))
	}
}
