package api_test

import (
	"bytes"
	"net/http/httptest"
	"strings"
	"testing"
)

// Past the links folder's cap an upload is answered as a full club is, existing links still open, and a
// takedown makes room again.
func TestLinkUploadPastTheTotalCapAnswersFull(t *testing.T) {
	s, _ := enabledLinks(t)
	size := int64(len(linkPacket) + len(linkPreview))
	s.Links.MaxTotalBytes = 2*size - 1
	h := s.Handler()
	id := createdLink(t, h)

	// There is room for something, so only the store's exact check can refuse this one.
	w := postLink(t, h, linkPacket, linkPreview)
	if w.Code != 503 || !strings.Contains(w.Body.String(), `"full"`) {
		t.Fatalf("past the cap: %d %s, want 503 full", w.Code, w.Body)
	}
	if w := linkRequest(h, "GET", "/l/"+id+"/packet", "", nil, "203.0.113.7"); w.Code != 200 || !bytes.Equal(w.Body.Bytes(), linkPacket) {
		t.Fatalf("an existing link at the cap: %d", w.Code)
	}

	// No room at all: answered without reading the body.
	s.Links.MaxTotalBytes = size
	data, ct := multipartLink(t, [][2][]byte{{[]byte("packet"), linkPacket}, {[]byte("preview"), linkPreview}})
	body := &countingBody{}
	r := httptest.NewRequest("POST", "/api/v1/links", body)
	r.ContentLength = int64(len(data))
	r.RemoteAddr = "203.0.113.7:12345"
	r.Header.Set("Content-Type", ct)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 503 || !strings.Contains(w.Body.String(), `"full"`) || body.read != 0 {
		t.Fatalf("no room: %d %s after reading %d bytes, want 503 full after 0", w.Code, w.Body, body.read)
	}

	if err := s.Links.Takedown(id); err != nil {
		t.Fatal(err)
	}
	createdLink(t, h)
}
