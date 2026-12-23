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

// The two packet download routes on a real server, with the 30 s WriteTimeout scaled down to 300 ms.
const (
	downloadSize  = 16 << 20 // well past what the loopback buffers hold
	downloadChunk = 64 << 10
)

func slowDownloadServer(t *testing.T, s *api.Server, h http.Handler) *httptest.Server {
	t.Helper()
	s.DownloadGrace = 300 * time.Millisecond
	s.DownloadFloor = 2 << 20 // high, so a stalled download is given up within seconds
	s.DownloadCeiling = time.Minute
	ts := httptest.NewUnstartedServer(h)
	ts.Config.ReadTimeout = 300 * time.Millisecond
	ts.Config.WriteTimeout = 300 * time.Millisecond
	ts.Start()
	t.Cleanup(ts.Close)
	return ts
}

// readSlowly takes 64 KiB every 10 ms: about 6 MiB/s, far above the scaled floor, under three seconds in all.
func readSlowly(r io.Reader) ([]byte, error) {
	var got bytes.Buffer
	for {
		_, err := io.CopyN(&got, r, downloadChunk)
		if err == io.EOF {
			return got.Bytes(), nil
		}
		if err != nil {
			return got.Bytes(), err
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func linkWithPacket(t *testing.T) (*api.Server, *httptest.Server, string, []byte) {
	t.Helper()
	s, _ := enabledLinks(t)
	packet := sealedOfSize(linkPacket, downloadSize)
	w := postLink(t, s.Handler(), packet, linkPreview)
	var made struct{ ID string }
	if w.Code != http.StatusCreated || json.Unmarshal(w.Body.Bytes(), &made) != nil {
		t.Fatalf("upload: %d %s", w.Code, w.Body)
	}
	ts := slowDownloadServer(t, s, s.Handler())
	return s, ts, ts.URL + "/l/" + made.ID + "/packet", packet
}

func TestASlowPacketDownloadIsNotCutAtTheServerLimit(t *testing.T) {
	_, ts, url, packet := linkWithPacket(t)
	resp, err := ts.Client().Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	got, err := readSlowly(resp.Body)
	if resp.StatusCode != http.StatusOK || err != nil || !bytes.Equal(got, packet) {
		t.Fatalf("HTTP %d, got %d of %d bytes, err %v: the download was cut short", resp.StatusCode, len(got), len(packet), err)
	}
}

// The extra time is earned by taking bytes: a receiver that stops reading is still cut off, long before the
// ceiling of a minute.
func TestAStalledPacketDownloadIsStillCutOff(t *testing.T) {
	s, _ := enabledLinks(t)
	packet := sealedOfSize(linkPacket, downloadSize)
	w := postLink(t, s.Handler(), packet, linkPreview)
	var made struct{ ID string }
	if w.Code != http.StatusCreated || json.Unmarshal(w.Body.Bytes(), &made) != nil {
		t.Fatalf("upload: %d %s", w.Code, w.Body)
	}
	inner := s.Handler()
	done := make(chan struct{})
	ts := slowDownloadServer(t, s, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer close(done)
		inner.ServeHTTP(w, r)
	}))
	resp, err := ts.Client().Get(ts.URL + "/l/" + made.ID + "/packet")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	// Nothing is read. The server must give up on its own; 20 s is only a ceiling for the test.
	select {
	case <-done:
	case <-time.After(20 * time.Second):
		t.Fatal("the server held a stalled download open")
	}
	if got, err := io.ReadAll(resp.Body); err == nil && len(got) == len(packet) {
		t.Fatal("a stalled download was sent whole")
	}
}

func TestASlowClubPostDownloadIsNotCutAtTheServerLimit(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(41))
	c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr)
	packet := sealedPart(links.PartPacket, downloadSize, "slow")
	r := c.post(k, packet, clubAddr)
	var posted struct{ Seq int }
	if r.code != http.StatusCreated || json.Unmarshal(r.body, &posted) != nil {
		t.Fatalf("post: %d %s", r.code, r.body)
	}
	ts := slowDownloadServer(t, c.srv, c.h)
	req, err := http.NewRequest(http.MethodGet, fmt.Sprintf("%s%s/%s/posts/%d", ts.URL, api.PathClubs, k.id, posted.Seq), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+k.read)
	resp, err := ts.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	got, err := readSlowly(resp.Body)
	if resp.StatusCode != http.StatusOK || err != nil || !bytes.Equal(got, packet) {
		t.Fatalf("HTTP %d, got %d of %d bytes, err %v: the download was cut short", resp.StatusCode, len(got), len(packet), err)
	}
}
