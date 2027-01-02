package api_test

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/audience"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/links"
)

// Audience links (#6012): the owner's signed upload, and the report rule it buys.

type ownerKey struct{ priv ed25519.PrivateKey }

func newOwnerKey(t *testing.T) ownerKey {
	t.Helper()
	_, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return ownerKey{priv}
}

func nonce(t *testing.T) string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
}

// signed returns the vector's reply headers plus a claim and its signature over the vector's upload.
func (k ownerKey) signed(t *testing.T, v replyVector, days, reports int, at time.Time, n string) map[string][]string {
	t.Helper()
	hdr := vectorHeaders(v)
	claim := fmt.Sprintf("v1;days=%d;reports=%d;t=%d;n=%s", days, reports, at.Unix(), n)
	part, err := base64.StdEncoding.DecodeString(v.UploadHeaders[api.HeaderReplyPart])
	if err != nil {
		t.Fatal(err)
	}
	msg := audience.Message(claim, linkPacket, linkPreview, audience.Reply{
		ID: v.UploadHeaders[api.HeaderReplyID], ReadHash: v.UploadHeaders[api.HeaderReplyReadHash],
		PostHash: v.UploadHeaders[api.HeaderReplyPostHash], Part: part,
	})
	hdr[audience.HeaderClaim] = []string{claim}
	hdr[audience.HeaderSignature] = []string{base64.StdEncoding.EncodeToString(ed25519.Sign(k.priv, msg))}
	return hdr
}

func audienceHarness(t *testing.T, keys ...ownerKey) *clubHarness {
	t.Helper()
	c := newReplyHarness(t)
	var pubs []ed25519.PublicKey
	for _, k := range keys {
		pubs = append(pubs, k.priv.Public().(ed25519.PublicKey))
	}
	c.srv.Audience = audience.NewVerifier(pubs)
	c.h = c.srv.Handler()
	return c
}

func linkCount(t *testing.T, c *clubHarness) int {
	t.Helper()
	n := 0
	for path := range everythingUnder(t, c.stateDir+"/links") {
		if strings.HasSuffix(path, "/meta.json") {
			n++
		}
	}
	return n
}

func TestAnAudienceUploadIsRefusedWholeWithoutTheOwnersKey(t *testing.T) {
	owner := newOwnerKey(t)
	v := loadReplyVector(t)
	for name, c := range map[string]*clubHarness{"no key": audienceHarness(t), "other key": audienceHarness(t, newOwnerKey(t))} {
		r := c.uploadWith(owner.signed(t, v, 15, 3, c.clock.Now(), nonce(t)))
		want := map[string]int{"no key": 503, "other key": 403}[name]
		if r.code != want {
			t.Errorf("%s: HTTP %d %s, want %d", name, r.code, r.body, want)
		}
		if n := linkCount(t, c); n != 0 {
			t.Errorf("%s: %d links made", name, n)
		}
	}
}

func TestASignedUploadMakesAShorterAudienceLinkWithABox(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	v := loadReplyVector(t)
	id, out := c.uploaded(owner.signed(t, v, 15, 3, c.clock.Now(), nonce(t)))
	if out["replyBox"] != true {
		t.Fatalf("no reply box: %v", out)
	}
	aud, _ := out["audience"].(map[string]any)
	if aud["reports"] != float64(3) || aud["days"] != float64(15) {
		t.Fatalf("audience %v", out["audience"])
	}
	exp, _ := time.Parse(time.RFC3339, out["expiresAt"].(string))
	if want := c.clock.Now().Add(15*24*time.Hour + time.Hour).Truncate(time.Hour); !exp.Equal(want) {
		t.Errorf("expires %v, want %v", exp, want)
	}
	page := c.req("GET", "/l/"+id, nil, "", "", nil)
	for _, want := range []string{"These Margins are here for 15 days.", "It comes down when <strong>3 people</strong> report it.", "comes down <strong>at once</strong>"} {
		if !strings.Contains(string(page.body), want) {
			t.Errorf("page lacks %q", want)
		}
	}
	if strings.Contains(string(page.body), "taken down at once") || strings.Contains(string(page.body), "30 days") {
		t.Error("audience page still promises the ordinary link's rules")
	}
	for _, path := range []string{"/l/" + id + "/reply", "/l/" + id + "/packet"} {
		if got := c.req("GET", path, nil, "", "", nil).hdr.Get(api.LinkAudienceHeader); got != "3" {
			t.Errorf("%s: %s %q, want 3", path, api.LinkAudienceHeader, got)
		}
	}
	// An ordinary link with a box (an app's) carries no mark and keeps today's page.
	plain, _ := c.uploaded(vectorHeaders(loadReplyVectorWithNewBox(t, v)))
	if got := c.req("GET", "/l/"+plain+"/reply", nil, "", "", nil).hdr.Get(api.LinkAudienceHeader); got != "" {
		t.Errorf("ordinary link marked %q", got)
	}
	if body := string(c.req("GET", "/l/"+plain, nil, "", "", nil).body); !strings.Contains(body, "It is taken down at once") || !strings.Contains(body, "available for 30 days") {
		t.Error("ordinary page changed")
	}
}

// loadReplyVectorWithNewBox is the vector with another box id, so a second upload's box does not collide.
func loadReplyVectorWithNewBox(t *testing.T, v replyVector) replyVector {
	v.UploadHeaders = map[string]string{
		api.HeaderReplyID:       "0123456789abcdef0123456789abcdef",
		api.HeaderReplyReadHash: v.UploadHeaders[api.HeaderReplyReadHash],
		api.HeaderReplyPostHash: v.UploadHeaders[api.HeaderReplyPostHash],
		api.HeaderReplyPart:     v.UploadHeaders[api.HeaderReplyPart],
	}
	return v
}

func TestAnAudienceSignatureFitsOnlyItsOwnUploadOnceAndInTime(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	v := loadReplyVector(t)
	now := c.clock.Now()

	// Another claim under the same signature: a forged report count.
	hdr := owner.signed(t, v, 15, 3, now, nonce(t))
	hdr[audience.HeaderClaim] = []string{strings.Replace(hdr[audience.HeaderClaim][0], "reports=3", "reports=10", 1)}
	if r := c.uploadWith(hdr); r.code != 403 {
		t.Errorf("changed claim: HTTP %d", r.code)
	}
	// Another reply box under the same signature.
	hdr = owner.signed(t, v, 15, 3, now, nonce(t))
	hdr[api.HeaderReplyID] = []string{"0123456789abcdef0123456789abcdef"}
	if r := c.uploadWith(hdr); r.code != 403 {
		t.Errorf("changed box: HTTP %d", r.code)
	}
	// Too old.
	if r := c.uploadWith(owner.signed(t, v, 15, 3, now.Add(-11*time.Minute), nonce(t))); r.code != 403 || !strings.Contains(string(r.body), "audience_clock") {
		t.Errorf("stale: HTTP %d %s", r.code, r.body)
	}
	// A claim the bounds refuse, even signed.
	for _, bad := range [][2]int{{31, 3}, {0, 3}, {15, 1}, {15, 11}} {
		if r := c.uploadWith(owner.signed(t, v, bad[0], bad[1], now, nonce(t))); r.code != 403 {
			t.Errorf("days %d reports %d: HTTP %d", bad[0], bad[1], r.code)
		}
	}
	// With a permit: an audience link has no sender.
	hdr = owner.signed(t, v, 15, 3, now, nonce(t))
	hdr[api.HeaderLinkPermit] = []string{"permit"}
	if r := c.uploadWith(hdr); r.code == 201 {
		t.Error("permit and claim together made a link")
	}
	if n := linkCount(t, c); n != 0 {
		t.Fatalf("%d links made by refused uploads", n)
	}
	// The real one passes once; the same nonce again is refused.
	n := nonce(t)
	c.uploaded(owner.signed(t, v, 15, 3, now, n))
	if r := c.uploadWith(owner.signed(t, loadReplyVectorWithNewBox(t, v), 15, 3, now, n)); r.code != 403 {
		t.Errorf("replayed nonce: HTTP %d", r.code)
	}
}

func TestAnAudienceUploadWithRepliesOffOrNoBoxMakesNoLink(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	v := loadReplyVector(t)
	c.setSwitch(config.ServiceReplies, false)
	if r := c.uploadWith(owner.signed(t, v, 15, 3, c.clock.Now(), nonce(t))); r.code != 503 || !strings.Contains(string(r.body), "replies_off") {
		t.Errorf("replies off: HTTP %d %s", r.code, r.body)
	}
	c.setSwitch(config.ServiceReplies, true)
	hdr := owner.signed(t, v, 15, 3, c.clock.Now(), nonce(t))
	delete(hdr, api.HeaderReplyPart)
	if r := c.uploadWith(hdr); r.code != 400 {
		t.Errorf("no box: HTTP %d", r.code)
	}
	if n := linkCount(t, c); n != 0 {
		t.Errorf("%d links made", n)
	}
}

func harassment() string { return "category=harassment&reason=spam" }

func TestAnAudienceLinkComesDownOnTheThirdDifferentReporter(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	id, _ := c.uploaded(owner.signed(t, loadReplyVector(t), 15, 3, c.clock.Now(), nonce(t)))
	steps := []struct {
		addr    string
		count   string
		stillUp bool
	}{
		{"203.0.113.7", "1 of 3", true},
		{"203.0.200.9", "1 of 3", true}, // same /16: the same reporter, not counted again
		{"198.51.100.1", "2 of 3", true},
		{"192.0.2.5", "", false},
	}
	for i, s := range steps {
		code, body := postReport(c.h, id, harassment(), s.addr)
		if code != 200 {
			t.Fatalf("report %d: HTTP %d %s", i, code, body)
		}
		if s.stillUp {
			if !strings.Contains(body, "Report counted") || !strings.Contains(body, "("+s.count+")") {
				t.Errorf("report %d: page %q", i, body)
			}
			if linkIsDown(c.h, id) {
				t.Fatalf("report %d took the audience link down", i)
			}
			st, _ := links.ReadStatus(c.stateDir+"/links", id, c.clock.Now())
			if want := "served, audience link, " + s.count + " reports"; string(st) != want {
				t.Errorf("status %q, want %q", st, want)
			}
		} else {
			if !strings.Contains(body, "This link has been taken down.") {
				t.Errorf("third reporter's page %q", body)
			}
			if !linkIsDown(c.h, id) {
				t.Fatal("the third different reporter did not take the link down")
			}
		}
	}
}

func TestTheSeriousCategoriesTakeAnAudienceLinkDownAtOnce(t *testing.T) {
	owner := newOwnerKey(t)
	for _, cat := range []string{"intimate_images", "abuse_material"} {
		c := audienceHarness(t, owner)
		id, _ := c.uploaded(owner.signed(t, loadReplyVector(t), 15, 3, c.clock.Now(), nonce(t)))
		code, body := postReport(c.h, id, "category="+cat, "203.0.113.7")
		if code != 200 || strings.Contains(body, "Report counted") {
			t.Errorf("%s: HTTP %d %q", cat, code, body)
		}
		if !linkIsDown(c.h, id) {
			t.Errorf("%s: link still up after one report", cat)
		}
		held := c.srv.Links.IsHeld(id)
		if held != (cat == "abuse_material") {
			t.Errorf("%s: held %v", cat, held)
		}
	}
}

func TestAnOrdinaryLinkStillComesDownOnTheFirstReport(t *testing.T) {
	c := audienceHarness(t, newOwnerKey(t))
	id, _ := c.uploaded(vectorHeaders(loadReplyVector(t)))
	if code, body := postReport(c.h, id, harassment(), "203.0.113.7"); code != 200 || !strings.Contains(body, "This link has been taken down.") {
		t.Fatalf("HTTP %d %q", code, body)
	}
	if !linkIsDown(c.h, id) {
		t.Fatal("ordinary link still up")
	}
}

func TestTheAudienceCountKeepsNothingAboutAReporterOnDisk(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	id, _ := c.uploaded(owner.signed(t, loadReplyVector(t), 15, 3, c.clock.Now(), nonce(t)))
	postReport(c.h, id, harassment(), "203.0.113.7")
	for path, data := range everythingUnder(t, c.stateDir) {
		for _, needle := range []string{"203.0.113.7", "203.0", "203.0.0.0/16"} {
			if strings.Contains(string(data), needle) {
				t.Errorf("%s holds %q", path, needle)
			}
		}
	}
}

func TestAudienceReportersOnOneIPv6SiteCountOnce(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	id, _ := c.uploaded(owner.signed(t, loadReplyVector(t), 15, 3, c.clock.Now(), nonce(t)))
	steps := []struct{ addr, count string }{
		{"[2001:db8:1:1::1]", "1 of 3"},
		{"[2001:db8:1:2::7]", "1 of 3"}, // another /64 of the same /48: the same reporter
		{"[2001:db8:2::1]", "2 of 3"},
	}
	for i, s := range steps {
		code, body := postReport(c.h, id, harassment(), s.addr)
		if code != 200 || !strings.Contains(body, "("+s.count+")") {
			t.Fatalf("report %d from %s: HTTP %d, page %q", i, s.addr, code, body)
		}
	}
	if linkIsDown(c.h, id) {
		t.Fatal("two IPv6 sites took the audience link down")
	}
}
