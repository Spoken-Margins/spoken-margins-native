package api_test

import (
	"fmt"
	"testing"
)

// One report takes a share link down at once, unread (#2239), so the per-network hourly limit on
// POST /l/{id}/report is the only thing between one client and taking down every link it can name.
// No test drove that limit: raising it from 30 to 30 million failed nothing.
func TestLinkReportsAreLimitedPerNetworkAndHour(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	kept := createdLink(t, h)
	for i := 0; i < 30; i++ {
		// A well-formed id no link has: the limit counts the request before it looks at the link.
		code, body := postReport(h, fmt.Sprintf("%032x", i+1), "category=copyright", "203.0.113.77")
		if code == 429 {
			t.Fatalf("report %d: already limited: %s", i+1, body)
		}
	}
	if code, body := postReport(h, kept, "category=copyright", "203.0.113.77"); code != 429 {
		t.Fatalf("31st report in the hour from one network: HTTP %d %s, want 429", code, body)
	}
	if linkIsDown(h, kept) {
		t.Fatal("a report refused by the limit still took the link down")
	}
	// The second page (the written reason) shares the allowance.
	if w := linkRequest(h, "POST", "/l/"+kept+"/report/reason", "application/x-www-form-urlencoded", []byte("ref=ABCDEFGH&reason=because"), "203.0.113.77"); w.Code != 429 {
		t.Fatalf("a reason after the hour's reports: HTTP %d %s, want 429", w.Code, w.Body)
	}
	// Another network is not held back by this one.
	if code, body := postReport(h, kept, "category=copyright", "198.51.100.23"); code != 200 {
		t.Fatalf("another network's report: HTTP %d %s, want 200", code, body)
	}
}

// The reason page has the same limit when it is the only thing a client posts.
func TestLinkReportReasonsAreLimitedPerNetworkAndHour(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	id := createdLink(t, h)
	post := func() int {
		return linkRequest(h, "POST", "/l/"+id+"/report/reason", "application/x-www-form-urlencoded", []byte("ref=ABCDEFGH&reason=because"), "203.0.113.78").Code
	}
	for i := 0; i < 30; i++ {
		if code := post(); code == 429 {
			t.Fatalf("reason %d: already limited", i+1)
		}
	}
	if code := post(); code != 429 {
		t.Fatalf("31st reason in the hour from one network: HTTP %d, want 429", code)
	}
}

// "Read the body only: query parameters cannot choose a category or a reason" (links.go). A report whose
// category is only in the URL is refused and the link stays up; reading r.Form instead of r.PostForm
// failed nothing.
func TestALinkReportCategoryInTheQueryStringIsNotRead(t *testing.T) {
	s, _ := enabledLinks(t)
	h := s.Handler()
	id := createdLink(t, h)
	w := linkRequest(h, "POST", "/l/"+id+"/report?category=copyright", "application/x-www-form-urlencoded", []byte(""), "203.0.113.79")
	if w.Code != 400 {
		t.Fatalf("category only in the query: HTTP %d %s, want 400", w.Code, w.Body)
	}
	if linkIsDown(h, id) {
		t.Fatal("a query-string category took the link down")
	}
}
