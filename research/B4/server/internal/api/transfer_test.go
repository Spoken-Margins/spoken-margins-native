package api_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/links"
)

// The packet and post routes, against the real http.Server smserver runs, with every deadline scaled down
// about a hundredfold: the server-wide limits are 300 ms, so a body that takes a second or more to move is
// a "slow" one. Before the pacing, such a body was cut at the server-wide limit.
const (
	scaledLimit = 300 * time.Millisecond
	slowChunk   = 64 << 10
	slowGap     = 10 * time.Millisecond // 64 KiB every 10 ms: about 6 MiB/s, far above the scaled floor
	slowSize    = 6 << 20               // about a second at that pace, well past the loopback buffers
)

func pacedServer(t *testing.T, s *api.Server) *httptest.Server {
	t.Helper()
	s.TransferGrace = scaledLimit
	s.TransferFloor = 512 << 10
	s.TransferMax = time.Minute
	ts := httptest.NewUnstartedServer(nil)
	ts.Config = api.NewHTTPServer("", s.Handler(), api.Timeouts{Header: scaledLimit, Read: scaledLimit, Write: scaledLimit, Idle: time.Second})
	ts.Start()
	t.Cleanup(ts.Close)
	return ts
}

// slowReader hands out at most slowChunk bytes a call and waits slowGap before each call after the first.
type slowReader struct {
	r       io.Reader
	started bool
}

func (s *slowReader) Read(p []byte) (int, error) {
	if s.started {
		time.Sleep(slowGap)
	}
	s.started = true
	if len(p) > slowChunk {
		p = p[:slowChunk]
	}
	return s.r.Read(p)
}

func createdID(t *testing.T, body []byte) string {
	t.Helper()
	var out struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(body, &out); err != nil || out.ID == "" {
		t.Fatalf("bad response %s", body)
	}
	return out.ID
}

// A friend on a slow connection gets the whole packet, though it takes longer than the server-wide limit.
func TestASlowPacketDownloadIsNotCutAtTheServerLimit(t *testing.T) {
	s, _ := enabledLinks(t)
	packet := sealedOfSize(linkPacket, slowSize)
	w := postLink(t, s.Handler(), packet, linkPreview)
	if w.Code != http.StatusCreated {
		t.Fatalf("upload: %d %s", w.Code, w.Body)
	}
	id := createdID(t, w.Body.Bytes())
	ts := pacedServer(t, s)
	resp, err := ts.Client().Get(ts.URL + "/l/" + id + "/packet")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("HTTP %d", resp.StatusCode)
	}
	got, err := io.ReadAll(&slowReader{r: resp.Body})
	if err != nil || !bytes.Equal(got, packet) {
		t.Fatalf("got %d of %d bytes, err %v: the download was cut short", len(got), len(packet), err)
	}
}

// A sender on a slow uplink gets their link, though the upload takes longer than the server-wide limit.
func TestASlowLinkUploadIsNotCutAtTheServerLimit(t *testing.T) {
	s, _ := enabledLinks(t)
	ts := pacedServer(t, s)
	body, ct := multipartLink(t, [][2][]byte{{[]byte("packet"), sealedOfSize(linkPacket, slowSize)}, {[]byte("preview"), linkPreview}})
	resp, err := ts.Client().Post(ts.URL+"/api/v1/links", ct, &slowReader{r: bytes.NewReader(body)})
	if err != nil {
		t.Fatalf("the upload was cut: %v", err)
	}
	defer resp.Body.Close()
	if out, _ := io.ReadAll(resp.Body); resp.StatusCode != http.StatusCreated {
		t.Fatalf("HTTP %d %s, want 201", resp.StatusCode, out)
	}
}

// The longer allowance is earned by moving bytes: a client that sends a first chunk and then stalls is still
// cut off soon, not held open for TransferMax, so a slow-client attack is not made easier. A raw connection,
// because Go's client would wait on the stalled body before reporting anything.
func TestAStalledUploadIsStillCutOff(t *testing.T) {
	s, _ := enabledLinks(t)
	ts := pacedServer(t, s)
	body, ct := multipartLink(t, [][2][]byte{{[]byte("packet"), sealedOfSize(linkPacket, slowSize)}, {[]byte("preview"), linkPreview}})
	conn, err := net.Dial("tcp", ts.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	head := fmt.Sprintf("POST /api/v1/links HTTP/1.1\r\nHost: x\r\nContent-Type: %s\r\nContent-Length: %d\r\n\r\n", ct, len(body))
	if _, err := conn.Write(append([]byte(head), body[:slowChunk]...)); err != nil {
		t.Fatal(err)
	}
	// A ceiling only, far above the scaled grace and far below the TransferMax of a minute. The server either
	// answers with an error or closes the connection; either ends this read.
	conn.SetReadDeadline(time.Now().Add(15 * time.Second))
	got, err := io.ReadAll(conn)
	if errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal("the server held a stalled upload open")
	}
	if bytes.Contains(got, []byte(" 201 ")) {
		t.Fatal("a stalled upload made a link")
	}
}

// A club post (a reply too, #6537) goes up and comes down on a slow connection the same way.
func TestASlowClubPostAndItsDownloadAreNotCutAtTheServerLimit(t *testing.T) {
	c := newClubHarness(t)
	k := deriveClub(t, secretK(9))
	if r := c.create(k, sealedPart(links.PartClubHeader, 64, "h"), clubAddr); r.code != http.StatusCreated {
		t.Fatalf("create: %d %s", r.code, r.body)
	}
	ts := pacedServer(t, c.srv)
	packet := sealedPart(links.PartPacket, slowSize, "slow post")
	req, err := http.NewRequest(http.MethodPost, ts.URL+api.PathClubs+"/"+k.id+"/posts", &slowReader{r: bytes.NewReader(packet)})
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+k.post)
	resp, err := ts.Client().Do(req)
	if err != nil {
		t.Fatalf("the post was cut: %v", err)
	}
	out, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	var posted struct{ Seq int }
	if resp.StatusCode != http.StatusCreated || json.Unmarshal(out, &posted) != nil {
		t.Fatalf("post: HTTP %d %s, want 201", resp.StatusCode, out)
	}
	req, err = http.NewRequest(http.MethodGet, fmt.Sprintf("%s%s/%s/posts/%d", ts.URL, api.PathClubs, k.id, posted.Seq), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+k.read)
	resp, err = ts.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	got, err := io.ReadAll(&slowReader{r: resp.Body})
	if resp.StatusCode != http.StatusOK || err != nil || !bytes.Equal(got, packet) {
		t.Fatalf("HTTP %d, got %d of %d bytes, err %v: the download was cut short", resp.StatusCode, len(got), len(packet), err)
	}
}
