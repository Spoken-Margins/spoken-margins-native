package api_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/links"
)

// A voice reply from a phone on a weak signal arrives over longer than the connection's 30 s ReadTimeout
// (#6537). These run a real server with the same timeouts scaled down: ReadTimeout and WriteTimeout 300 ms,
// UploadIdle 500 ms.
func slowUploadServer(t *testing.T, c *clubHarness, ceiling time.Duration) *httptest.Server {
	t.Helper()
	c.srv.UploadIdle = 500 * time.Millisecond
	c.srv.UploadCeiling = ceiling
	c.srv.SpoolDir = t.TempDir()
	ts := httptest.NewUnstartedServer(c.h)
	ts.Config.ReadTimeout = 300 * time.Millisecond
	ts.Config.WriteTimeout = 300 * time.Millisecond
	ts.Start()
	t.Cleanup(ts.Close)
	return ts
}

// trickle sends data in pieces, one every gap, then stalls for stall before closing the body.
func trickle(data []byte, pieces int, gap, stall time.Duration) io.Reader {
	pr, pw := io.Pipe()
	go func() {
		size := (len(data) + pieces - 1) / pieces
		for len(data) > 0 {
			n := min(size, len(data))
			if _, err := pw.Write(data[:n]); err != nil {
				return
			}
			data = data[n:]
			time.Sleep(gap)
		}
		time.Sleep(stall)
		pw.Close()
	}()
	return pr
}

func postOver(t *testing.T, ts *httptest.Server, k clubKeys, body io.Reader, length int) (int, string) {
	t.Helper()
	req, err := http.NewRequest("POST", ts.URL+api.PathClubs+"/"+k.id+"/posts", body)
	if err != nil {
		t.Fatal(err)
	}
	req.ContentLength = int64(length)
	req.Header.Set("Authorization", "Bearer "+k.post)
	resp, err := ts.Client().Do(req)
	if err != nil {
		return 0, err.Error()
	}
	defer resp.Body.Close()
	out, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(out)
}

func TestAReplyArrivingSlowerThanTheReadTimeoutIsStored(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(31))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	ts := slowUploadServer(t, c, 5*time.Second)
	packet := sealedPart(2, 64<<10, "slow")
	// Twenty pieces 50 ms apart: about a second in all, over three times the 300 ms timeouts, never 500 ms
	// quiet, and about 64 KB/s, well over the floor.
	code, body := postOver(t, ts, k, trickle(packet, 20, 50*time.Millisecond, 0), len(packet))
	if code != 201 {
		t.Fatalf("a slow post: %d %s, want 201", code, body)
	}
	var l listing
	json.Unmarshal(c.list(k, 0, clubAddr).body, &l)
	if len(l.Posts) != 1 || l.Posts[0].Size != len(packet) {
		t.Errorf("posts kept: %+v, want the one slow post whole", l.Posts)
	}
}

func TestAnUploadThatStopsArrivingIsCutOff(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(32))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	ts := slowUploadServer(t, c, 5*time.Second)
	packet := sealedPart(2, 4<<10, "stalls")
	// All but its end arrives, then nothing for 2 s, four times UploadIdle.
	code, body := postOver(t, ts, k, trickle(packet[:len(packet)-1], 2, 50*time.Millisecond, 2*time.Second), len(packet))
	if code == 201 {
		t.Fatalf("a stalled post was stored: %d %s", code, body)
	}
	assertNoPosts(t, c, k)
}

func TestAnUploadStillArrivingAtTheCeilingIsCutOff(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(33))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	ts := slowUploadServer(t, c, 600*time.Millisecond)
	packet := sealedPart(2, 64<<10, "endless")
	// Never quiet for UploadIdle, but still arriving at 1.5 s, past the 600 ms ceiling.
	code, body := postOver(t, ts, k, trickle(packet, 15, 100*time.Millisecond, 0), len(packet))
	if code == 201 {
		t.Fatalf("a post past the ceiling was stored: %d %s", code, body)
	}
	assertNoPosts(t, c, k)
}

func TestATrickleUnderTheFloorIsCutOff(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(36))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	ts := slowUploadServer(t, c, 5*time.Second)
	packet := sealedPart(2, 64, "trickle")
	// A byte every 50 ms: never quiet for UploadIdle, but 20 bytes a second, far under the 4 KB/s floor, so it
	// is cut off well before its 3 s or the 5 s ceiling.
	start := time.Now()
	code, body := postOver(t, ts, k, trickle(packet, len(packet), 50*time.Millisecond, 0), len(packet))
	if code == 201 {
		t.Fatalf("a trickle was stored: %d %s", code, body)
	}
	if took := time.Since(start); took > 2500*time.Millisecond {
		t.Errorf("a trickle was cut off after %v, want soon after UploadIdle", took)
	}
	assertNoPosts(t, c, k)
}

func assertNoPosts(t *testing.T, c *clubHarness, k clubKeys) {
	t.Helper()
	var l listing
	json.Unmarshal(c.list(k, 0, clubAddr).body, &l)
	if len(l.Posts) != 0 {
		t.Errorf("%d posts kept, want none", len(l.Posts))
	}
}

// holdUpload starts an upload that stays open until release closes, and returns once the server is reading it.
func holdUpload(c *clubHarness, path, proof, addr string, data []byte, release chan struct{}) <-chan reply {
	gate := &gatedBody{started: make(chan struct{}), release: release, data: data}
	done := make(chan reply, 1)
	go func() { done <- c.do("POST", path, gate, proof, addr) }()
	<-gate.started
	return done
}

// At most sixteen packets arrive at once: one more answers 503 busy, costs its sender nothing, and the sixteen
// are stored once they arrive.
func TestAnUploadPastEverySlotAnswersBusyAndCostsNothing(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(34))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	release := make(chan struct{})
	var held []<-chan reply
	for i := range 16 {
		held = append(held, holdUpload(c, api.PathClubs+"/"+k.id+"/posts", k.post, fmt.Sprintf("198.51.100.%d", 100+i), sealedPart(2, 64, fmt.Sprint("p", i)), release))
	}
	// More tries than the 30 an hour one network has.
	for range 35 {
		if r := c.post(k, sealedPart(2, 64, "one more"), "198.51.100.31"); r.code != 503 || r.errCode() != "busy" {
			t.Fatalf("a post while sixteen arrive: HTTP %d %s, want 503 busy", r.code, r.body)
		}
	}
	close(release)
	for _, done := range held {
		if r := <-done; r.code != 201 {
			t.Errorf("an arriving post: HTTP %d %s", r.code, r.body)
		}
	}
	if r := c.post(k, sealedPart(2, 64, "after"), "198.51.100.31"); r.code != 201 {
		t.Errorf("a post once they are in: HTTP %d %s, want 201", r.code, r.body)
	}
}

// A packet over the cap is still refused while it is received, before anything is stored.
func TestASpooledPostOverTheCapIsRefused(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(35))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	// No declared length, so only the reading can find it too large.
	body := io.MultiReader(bytes.NewReader(sealedPart(2, 64, "big")), bytes.NewReader(make([]byte, links.MaxPacketBytes)))
	if r := c.do("POST", api.PathClubs+"/"+k.id+"/posts", io.NopCloser(body), k.post, clubAddr); r.code != 413 {
		t.Errorf("an oversized post: HTTP %d %s, want 413", r.code, r.body)
	}
	assertNoPosts(t, c, k)
}
