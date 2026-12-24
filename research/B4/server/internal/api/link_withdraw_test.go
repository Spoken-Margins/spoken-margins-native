package api_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

// The manage-secret vector (#6274) the phone and the server share.
func manageVector(t *testing.T) (secret, hash, other string) {
	t.Helper()
	data, err := os.ReadFile("../../../contracts/fixtures/share-link-manage-secret.json")
	if err != nil {
		t.Fatal(err)
	}
	var v struct{ SecretHex, HashHex, OtherSecretHex string }
	if err := json.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	return v.SecretHex, v.HashHex, v.OtherSecretHex
}

func postLinkWithHash(t *testing.T, h http.Handler, hash, addr string) *httptest.ResponseRecorder {
	t.Helper()
	data, ct := multipartLink(t, [][2][]byte{{[]byte("packet"), linkPacket}, {[]byte("preview"), linkPreview}})
	r := httptest.NewRequest("POST", "/api/v1/links", bytes.NewReader(data))
	r.RemoteAddr = addr + ":12345"
	r.Header.Set("Content-Type", ct)
	if hash != "" {
		r.Header.Set("Sm-Manage-Hash", hash)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func linkIDOf(t *testing.T, w *httptest.ResponseRecorder) string {
	t.Helper()
	if w.Code != 201 {
		t.Fatalf("upload: %d %s", w.Code, w.Body)
	}
	var out struct{ ID string }
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil || out.ID == "" {
		t.Fatalf("upload answer %s", w.Body)
	}
	return out.ID
}

func withdrawRequest(h http.Handler, id, auth, addr string) *httptest.ResponseRecorder {
	r := httptest.NewRequest("POST", "/api/v1/links/"+id+"/withdraw", nil)
	r.RemoteAddr = addr + ":12345"
	if auth != "" {
		r.Header.Set("Authorization", auth)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func TestWithdrawLinkOverHTTP(t *testing.T) {
	s, _ := enabledLinks(t)
	now := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s.Now = func() time.Time { return now }
	var reqLog bytes.Buffer
	s.RequestLog = &reqLog
	h := s.Handler()
	secret, hash, other := manageVector(t)
	id := linkIDOf(t, postLinkWithHash(t, h, hash, "203.0.113.7"))
	plain := createdLink(t, h) // an older app's link: no hash
	kept := linkIDOf(t, postLinkWithHash(t, h, hash, "203.0.113.7"))

	// Every way of not being the sender answers the same 404 bytes.
	var first []byte
	for name, c := range map[string][2]string{
		"wrong secret":        {id, "Bearer " + other},
		"no secret":           {id, ""},
		"not bearer":          {id, secret},
		"the hash as secret":  {id, "Bearer " + hash},
		"link without a hash": {plain, "Bearer " + secret},
		"unknown link":        {"0123456789abcdef0123456789abcdef", "Bearer " + secret},
		"not an id":           {"nope", "Bearer " + secret},
	} {
		w := withdrawRequest(h, c[0], c[1], "198.51.100.1")
		if w.Code != 404 {
			t.Fatalf("%s: %d %s", name, w.Code, w.Body)
		}
		if first == nil {
			first = w.Body.Bytes()
		} else if !bytes.Equal(first, w.Body.Bytes()) {
			t.Fatalf("%s: body %q differs from %q", name, w.Body, first)
		}
	}
	if w := linkRequest(h, "GET", "/l/"+id+"/preview", "", nil, "203.0.113.7"); w.Code != 200 {
		t.Fatalf("a refused withdraw changed the link: %d", w.Code)
	}

	w := withdrawRequest(h, id, "Bearer "+secret, "198.51.100.1")
	if w.Code != 200 || strings.TrimSpace(w.Body.String()) != `{"withdrawn":true}` || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("withdraw: %d %s", w.Code, w.Body)
	}
	// Again: still 200.
	if w := withdrawRequest(h, id, "Bearer "+secret, "198.51.100.1"); w.Code != 200 {
		t.Fatalf("second withdraw: %d %s", w.Code, w.Body)
	}
	// The friend's reads: the page says who ended it; the API says withdrawn on a 410.
	page := linkRequest(h, "GET", "/l/"+id, "", nil, "203.0.113.9")
	if page.Code != 410 || !strings.Contains(page.Body.String(), "Your friend withdrew this link") || !strings.Contains(page.Body.String(), "ask them to send it again") {
		t.Fatalf("page: %d %s", page.Code, page.Body)
	}
	for _, path := range []string{"/preview", "/packet", "/reply"} {
		w := linkRequest(h, "GET", "/l/"+id+path, "", nil, "203.0.113.9")
		if w.Code != 410 || strings.TrimSpace(w.Body.String()) != `{"error":"withdrawn"}` {
			t.Fatalf("%s: %d %s", path, w.Code, w.Body)
		}
	}
	// The other link made with the same hash, and the older one, still open.
	for _, other := range []string{kept, plain} {
		if w := linkRequest(h, "GET", "/l/"+other+"/packet", "", nil, "203.0.113.9"); w.Code != 200 {
			t.Fatalf("link %s: %d", other, w.Code)
		}
	}
	// An ended link that was never withdrawn keeps today's words.
	if err := s.Links.Takedown(plain); err != nil {
		t.Fatal(err)
	}
	if w := linkRequest(h, "GET", "/l/"+plain+"/packet", "", nil, "203.0.113.9"); w.Code != 410 || !strings.Contains(w.Body.String(), "expired_or_removed") {
		t.Fatalf("taken down: %d %s", w.Code, w.Body)
	}
	if w := linkRequest(h, "GET", "/l/"+plain, "", nil, "203.0.113.9"); strings.Contains(w.Body.String(), "withdrew") {
		t.Fatal("a taken-down link reads withdrawn")
	}
	// The request log names the route, never the id or the secret.
	if err := s.Flush(); err != nil {
		t.Fatal(err)
	}
	for _, leak := range []string{id, secret, hash} {
		if strings.Contains(reqLog.String(), leak) {
			t.Fatalf("request log holds %q:\n%s", leak, reqLog.String())
		}
	}
	if !strings.Contains(reqLog.String(), "/api/v1/links/{id}/withdraw") {
		t.Fatalf("request log does not name the route:\n%s", reqLog.String())
	}
}

func TestLinkCreateManageHashHeader(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	_, hash, _ := manageVector(t)
	for _, bad := range []string{"xyz", strings.ToUpper(hash), hash[:63], hash + "0"} {
		if w := postLinkWithHash(t, h, bad, "203.0.113.7"); w.Code != 400 || !strings.Contains(w.Body.String(), "bad_manage_hash") {
			t.Fatalf("hash %q: %d %s", bad, w.Code, w.Body)
		}
	}
	// The app offers Withdraw only on "withdrawable": said when the hash is stored, never without one.
	for _, c := range []struct {
		hash string
		says bool
	}{{hash, true}, {"", false}} {
		w := postLinkWithHash(t, h, c.hash, "203.0.113.7")
		linkIDOf(t, w)
		var out map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatal(err)
		}
		if got, present := out["withdrawable"]; c.says != present || (present && got != true) {
			t.Fatalf("hash %q: withdrawable = %v (present %v), want %v", c.hash, got, present, c.says)
		}
	}
}

// Withdrawals count with link creation in the per-network hour, so the route can't be used to guess secrets.
func TestWithdrawLinkIsRateLimited(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	secret, _, _ := manageVector(t)
	got429 := false
	for i := 0; i < 40; i++ {
		w := withdrawRequest(h, "0123456789abcdef0123456789abcdef", "Bearer "+secret, "198.51.100.77")
		if w.Code == 429 {
			got429 = true
			break
		}
	}
	if !got429 {
		t.Fatal("no limit on withdraw tries")
	}
	if w := postLinkWithHash(t, h, "", "198.51.100.77"); w.Code != 429 {
		t.Fatalf("creation after the limit: %d", w.Code)
	}
}
