package api_test

import (
	"bytes"
	"fmt"
	"log"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/reports"
)

// shareHarness is a club harness with share links on, and a link body to upload.
func shareHarness(t *testing.T) (c *clubHarness, upload func(addr string) reply, hold func(addr string, release chan struct{}) <-chan reply) {
	t.Helper()
	c = newClubHarness(t)
	var err error
	if c.srv.Links, err = links.OpenStore(t.TempDir()); err != nil {
		t.Fatal(err)
	}
	if c.srv.Reports, err = reports.Open(t.TempDir()); err != nil {
		t.Fatal(err)
	}
	c.srv.LinkInstallURL = "https://testflight.apple.com/join/fixture"
	if _, err := config.Set(c.configPath, config.ServiceLinks, true); err != nil {
		t.Fatal(err)
	}
	data, ct := multipartLink(t, [][2][]byte{{[]byte("packet"), linkPacket}, {[]byte("preview"), linkPreview}})
	upload = func(addr string) reply {
		w := linkRequest(c.h, "POST", api.PathLinks, ct, data, addr)
		return reply{code: w.Code, body: w.Body.Bytes(), hdr: w.Header()}
	}
	hold = func(addr string, release chan struct{}) <-chan reply {
		gate := &gatedBody{started: make(chan struct{}), release: release, data: data}
		done := make(chan reply, 1)
		go func() {
			r := httptest.NewRequest("POST", api.PathLinks, gate)
			r.RemoteAddr = addr + ":4321"
			r.Header.Set("Content-Type", ct)
			w := httptest.NewRecorder()
			c.h.ServeHTTP(w, r)
			done <- reply{code: w.Code, body: w.Body.Bytes()}
		}()
		<-gate.started
		return done
	}
	return c, upload, hold
}

// Four people behind one address can send at the same time, and their slow uploads leave room for everyone else.
func TestSlowUploadsFromOneNetworkLeaveRoomForOthers(t *testing.T) {
	_, upload, hold := shareHarness(t)
	release := make(chan struct{})
	var held []<-chan reply
	for range 4 {
		held = append(held, hold("198.51.100.1", release))
	}
	// More than the hour's 30 uploads: a busy answer doesn't use one up.
	for range 31 {
		if r := upload("198.51.100.1"); r.code != 503 {
			t.Fatalf("a fifth upload from one network: %d %s, want 503", r.code, r.body)
		}
	}
	for i := range 8 {
		if r := upload(fmt.Sprintf("203.0.113.%d", i+1)); r.code != 201 {
			t.Errorf("another network's upload: %d %s, want 201", r.code, r.body)
		}
	}
	close(release)
	for _, done := range held {
		if r := <-done; r.code != 201 {
			t.Errorf("a slow upload: %d %s, want 201", r.code, r.body)
		}
	}
	if r := upload("198.51.100.1"); r.code != 201 {
		t.Errorf("an upload after the busy answers: %d %s, want 201", r.code, r.body)
	}
}

// Uploads that show no permit or proof never take the last slots, so a post with its proof still gets in.
func TestSlotsAreKeptForProvenUploads(t *testing.T) {
	c, upload, hold := shareHarness(t)
	k := deriveClub(t, secretK(70))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	release := make(chan struct{})
	var held []<-chan reply
	for i := range 12 {
		held = append(held, hold(fmt.Sprintf("198.51.100.%d", i+1), release))
	}
	if r := upload("203.0.113.1"); r.code != 503 || r.errCode() != "busy" {
		t.Errorf("an upload with no permit: %d %s, want 503 busy", r.code, r.body)
	}
	if r := c.post(k, sealedPart(2, 64, "proven"), "203.0.113.1"); r.code != 201 {
		t.Errorf("a post with its proof: %d %s, want 201", r.code, r.body)
	}
	close(release)
	for _, done := range held {
		<-done
	}
}

// Each network has its own bytes for the day, refused before the body is read, and back the next day.
func TestShareBytesAreCountedPerNetworkAndDay(t *testing.T) {
	c, upload, _ := shareHarness(t)
	size := len(linkPacket) + len(linkPreview)
	c.srv.ShareBytesPerNetworkPerDay = 2*size + 1
	for i, want := range []int{201, 201, 429} {
		if r := upload("198.51.100.1"); r.code != want {
			t.Fatalf("upload %d: %d %s, want %d", i+1, r.code, r.body, want)
		}
	}
	if r := upload("198.51.100.2"); r.code != 201 {
		t.Errorf("another network: %d %s", r.code, r.body)
	}
	body := &countingBody{}
	r := httptest.NewRequest("POST", api.PathLinks, body)
	r.ContentLength = 1 << 20
	r.RemoteAddr = "198.51.100.3:1"
	r.Header.Set("Content-Type", "multipart/form-data; boundary=x")
	w := httptest.NewRecorder()
	c.h.ServeHTTP(w, r)
	if w.Code != 429 || body.read != 0 {
		t.Errorf("a stated size past the day's bytes: %d after reading %d bytes, want 429 after 0", w.Code, body.read)
	}
	// One IPv6 site has twice one network's bytes, however many /64s it sends from.
	for i, want := range []int{201, 201, 201, 201, 429} {
		if r := upload(fmt.Sprintf("[2001:db8:7:%d::1]", i+1)); r.code != want {
			t.Errorf("IPv6 upload %d: %d %s, want %d", i+1, r.code, r.body, want)
		}
	}
	c.clock.Advance(24 * time.Hour)
	if r := upload("198.51.100.1"); r.code != 201 {
		t.Errorf("the next day: %d %s", r.code, r.body)
	}
}

// A sender with a permit has an allowance of their own, so people behind one address don't share it.
func TestAPermitCountsItsSendersBytesNotTheNetworks(t *testing.T) {
	r := newSenderRig(t)
	r.srv.ShareBytesPerNetworkPerDay = len(linkPacket) + len(linkPreview)
	for i, want := range []int{201, 429} {
		if code, _, e := r.upload(t, ""); code != want {
			t.Fatalf("upload %d without a permit: %d %s, want %d", i+1, code, e, want)
		}
	}
	for i, want := range []int{201, 429} {
		if code, _, e := r.upload(t, r.permit(t)); code != want {
			t.Fatalf("upload %d with a permit: %d %s, want %d", i+1, code, e, want)
		}
	}
}

func TestTheLogSaysOnceADayThatAStoreIsNearlyFull(t *testing.T) {
	c, upload, _ := shareHarness(t)
	size := int64(len(linkPacket) + len(linkPreview))
	c.srv.Links.MaxTotalBytes = 5 * size
	var out bytes.Buffer
	log.SetOutput(&out)
	defer log.SetOutput(os.Stderr)
	lines := func() int { return strings.Count(out.String(), "storage: share links are ") }
	for i, want := range []int{0, 0, 0, 1, 1} {
		if r := upload("198.51.100.1"); r.code != 201 {
			t.Fatalf("upload %d: %d %s", i+1, r.code, r.body)
		}
		if lines() != want {
			t.Errorf("after %d of 5 links: %d lines, want %d: %s", i+1, lines(), want, &out)
		}
	}
	c.clock.Advance(24 * time.Hour)
	c.srv.Flush()
	if lines() != 2 {
		t.Errorf("the next day: %d lines, want 2", lines())
	}
	if strings.Contains(out.String(), "198.51.100.1") {
		t.Error("the line names an address")
	}
}

// Club creates are counted a second time for an IPv6 site's /48.
func TestClubCreatesAreCountedPerIPv6Site(t *testing.T) {
	c := newClubHarness(t)
	c.srv.ClubWritesPerIPPerHour = 1
	for i := range 9 {
		want := 201
		if i == 8 {
			want = 429
		}
		k := deriveClub(t, secretK(byte(100+i)))
		if r := c.create(k, sealedPart(links.PartClubHeader, 64, "h"), fmt.Sprintf("[2001:db8:9:%d::1]", i+1)); r.code != want {
			t.Errorf("create %d: %d, want %d", i+1, r.code, want)
		}
	}
	if r := c.create(deriveClub(t, secretK(120)), sealedPart(links.PartClubHeader, 64, "h"), "[2001:db8:a:1::1]"); r.code != 201 {
		t.Errorf("another site: %d, want 201", r.code)
	}
}

// A report comes from the share page's own form or an app, in current and older browsers.
func TestReportsComeFromOurOwnPage(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	for _, c := range []struct {
		name string
		hdr  map[string]string
		want int
	}{
		{"another site", map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://other.example"}, 403},
		{"another site, no referrer", map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "null"}, 403},
		{"another host of this site", map[string]string{"Sec-Fetch-Site": "same-site", "Origin": "null"}, 403},
		{"another site, older browser", map[string]string{"Origin": "https://other.example"}, 403},
		{"own form", map[string]string{"Sec-Fetch-Site": "same-origin", "Origin": "null"}, 200},
		{"own form, older browser", map[string]string{"Origin": "null"}, 200},
		{"own form, older browser with an origin", map[string]string{"Origin": "https://example.com"}, 200},
		{"an app", nil, 200},
	} {
		id := createdLink(t, h)
		for _, route := range []string{"/report", "/report/reason"} {
			w := corsRequest(h, "POST", "/l/"+id+route, "", c.hdr, []byte("category=copyright"), "application/x-www-form-urlencoded")
			if route == "/report" && w.Code != c.want || (w.Code == 403) != (c.want == 403) {
				t.Errorf("%s%s: %d %s, want %d", c.name, route, w.Code, w.Body, c.want)
			}
		}
		if up := linkRequest(h, "GET", "/l/"+id+"/packet", "", nil, "203.0.113.7").Code == 200; up != (c.want == 403) {
			t.Errorf("%s: link still up %v", c.name, up)
		}
	}
}

// A form with no real category, or naming no link, is not a report, so the next one is still the reporter's first
// and owes no reason.
func TestOnlyRealReportsCountTowardsAReason(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	send := func(id, form string) *httptest.ResponseRecorder {
		return linkRequest(h, "POST", "/l/"+id+"/report", "application/x-www-form-urlencoded", []byte(form), "203.0.113.9")
	}
	id := createdLink(t, h)
	if w := send(id, "category=nonsense"); w.Code != 400 {
		t.Fatalf("a category that isn't one: %d", w.Code)
	}
	if w := send(strings.Repeat("0", 32), "category=copyright"); w.Code != 404 {
		t.Fatalf("a link that isn't one: %d", w.Code)
	}
	if w := send(id, "category=copyright"); w.Code != 200 || strings.Contains(w.Body.String(), "textarea") {
		t.Errorf("a first report: %d, asks for a reason: %v", w.Code, strings.Contains(w.Body.String(), "textarea"))
	}
	if w := send(createdLink(t, h), "category=copyright"); w.Code != 200 || !strings.Contains(w.Body.String(), "textarea") {
		t.Errorf("a second report: %d, want it to ask for a reason", w.Code)
	}
}
