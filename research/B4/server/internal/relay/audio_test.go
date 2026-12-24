package relay_test

import (
	"bytes"
	"context"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/relay"
)

func audioServer(t *testing.T, file []byte, contentType string) (string, *relay.Relay, int) {
	t.Helper()
	srv, r, port := upstream(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		switch req.URL.Path {
		case "/episode.mp3":
			w.Header().Set("Content-Type", contentType)
			http.ServeContent(w, req, "", time.Time{}, bytes.NewReader(file))
		case "/no-range.mp3":
			w.Header().Set("Content-Type", contentType)
			w.Write(file)
		case "/hop":
			http.Redirect(w, req, "/episode.mp3?signed=1", http.StatusFound)
		case "/to-private":
			http.Redirect(w, req, "http://10.0.0.7:"+strconv.Itoa(portOf(req))+"/episode.mp3", http.StatusFound)
		}
	}))
	return srv.URL, r, port
}

func portOf(req *http.Request) int {
	_, p, _ := strings.Cut(req.Host, ":")
	n, _ := strconv.Atoi(p)
	return n
}

func TestFetchRangeReadsTheRangeAsked(t *testing.T) {
	file := make([]byte, 100_000)
	for i := range file {
		file[i] = byte(i % 251)
	}
	base, r, _ := audioServer(t, file, "audio/mpeg")
	res, err := r.FetchRange(context.Background(), base+"/hop", 5000, 1000)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(res.Body, file[5000:6000]) || res.TotalSize != int64(len(file)) {
		t.Fatalf("got %d bytes, total %d", len(res.Body), res.TotalSize)
	}
	if !strings.HasSuffix(res.FinalURL, "/episode.mp3?signed=1") {
		t.Fatalf("final %q", res.FinalURL)
	}
	if _, err := r.FetchRange(context.Background(), base+"/episode.mp3", 200_000, 10); err != relay.ErrRangeNotSatisfiable {
		t.Fatalf("past the end: %v", err)
	}
	// A host that ignores Range is fine from 0, cut at the length asked...
	res, err = r.FetchRange(context.Background(), base+"/no-range.mp3", 0, 1000)
	if err != nil || len(res.Body) != 1000 {
		t.Fatalf("no range from 0: %v", err)
	}
	// ...and refused from anywhere else, where its bytes would give a wrong time.
	_, err = r.FetchRange(context.Background(), base+"/no-range.mp3", 5000, 1000)
	wantCode(t, "no range from 5000", err, "range_refused")
}

func TestFetchRangeTakesAudioOnly(t *testing.T) {
	for typ, ok := range map[string]bool{"audio/mpeg": true, "audio/x-mpeg": true, "application/octet-stream": true,
		"text/html": false, "application/json": false, "": false} {
		base, r, _ := audioServer(t, []byte("0123456789"), typ)
		_, err := r.FetchRange(context.Background(), base+"/episode.mp3", 0, 5)
		if ok && err != nil {
			t.Errorf("%q refused: %v", typ, err)
		}
		if !ok {
			wantCode(t, typ, err, "type_refused")
		}
	}
}

// The range reads keep every SSRF rule: a private address is refused when
// parsed, on a redirect hop, and by the production relay on loopback.
func TestFetchRangeKeepsTheAddressRules(t *testing.T) {
	base, r, port := audioServer(t, []byte("0123456789"), "audio/mpeg")
	_, err := r.FetchRange(context.Background(), "http://10.0.0.7:"+strconv.Itoa(port)+"/a.mp3", 0, 5)
	wantCode(t, "private literal", err, "address_refused")
	_, err = r.FetchRange(context.Background(), base+"/to-private", 0, 5)
	wantCode(t, "redirect to private", err, "address_refused")
	_, err = r.FetchRange(context.Background(), "http://private.test:"+strconv.Itoa(port)+"/a.mp3", 0, 5)
	wantCode(t, "name resolving private", err, "address_refused")
	prod := &relay.Relay{}
	_, err = prod.FetchRange(context.Background(), base+"/episode.mp3", 0, 5)
	if err == nil {
		t.Fatal("production rules reached loopback")
	}
	_, err = prod.FetchRange(context.Background(), "https://127.0.0.1/a.mp3", 0, 5)
	wantCode(t, "loopback", err, "address_refused")
}
