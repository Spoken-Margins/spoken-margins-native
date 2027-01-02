package relay_test

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/fairslots"
	"spokenmargins.dev/bridge/internal/relay"
)

func from(key string) context.Context {
	return relay.WithClient(context.Background(), fairslots.Client{Key: key})
}

// slowPublisher answers /slow paths once the request is given up or the test ends, and any other at once.
func slowPublisher(t *testing.T) (*relay.Relay, *clock, string, chan string, chan string) {
	t.Helper()
	started, ended, end := make(chan string, 64), make(chan string, 64), make(chan struct{})
	r, c, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		if strings.HasPrefix(req.URL.Path, "/slow") {
			started <- req.URL.Path
			select {
			case <-req.Context().Done():
			case <-end:
			}
			ended <- req.URL.Path
			return
		}
		w.Write([]byte("<rss>" + req.URL.Path + "</rss>"))
	}))
	t.Cleanup(func() { close(end) })
	r.SlotWait = 50 * time.Millisecond
	return r, c, base, started, ended
}

func TestOneNetworksSlowFetchesLeaveRoomForOthers(t *testing.T) {
	r, _, base, started, _ := slowPublisher(t)
	for i := range 6 {
		go r.Fetch(from("a"), fmt.Sprintf("%s/slow%d", base, i))
		<-started
	}
	// At its share, a network is answered alike whether or not the feed is stored.
	fetchBody(t, r, base+"/stored.rss")
	for _, path := range []string{"/stored.rss", "/new.rss"} {
		_, err := r.Fetch(from("a"), base+path)
		wantCode(t, path+" for a network at its share", err, "busy")
	}
	for i := range 6 {
		if _, err := r.Fetch(from(fmt.Sprint("other", i)), fmt.Sprintf("%s/new%d.rss", base, i)); err != nil {
			t.Errorf("another network's feed: %v", err)
		}
	}
}

func TestAStoredFeedNeedsNoSlot(t *testing.T) {
	r, _, base, started, _ := slowPublisher(t)
	r.MaxConcurrent = 3
	fetchBody(t, r, base+"/stored.rss")
	for i := range 3 {
		go r.Fetch(from(fmt.Sprint("n", i)), fmt.Sprintf("%s/slow%d", base, i))
		<-started
	}
	_, err := r.Fetch(from("listener"), base+"/new.rss")
	wantCode(t, "a new feed with every slot taken", err, "busy")
	if _, err := r.Fetch(from("listener"), base+"/stored.rss"); err != nil {
		t.Errorf("a stored feed with every slot taken: %v", err)
	}
}

// When nobody waits for a fetch any more it stops, its slot is free, and the feed isn't remembered as failing.
func TestAFetchNobodyWaitsForIsStopped(t *testing.T) {
	r, _, base, started, ended := slowPublisher(t)
	r.MaxConcurrent = 1
	r.SlotWait = 5 * time.Second
	for range 3 {
		ctx, hangUp := context.WithCancel(from("a"))
		left := make(chan struct{})
		go func() { r.Fetch(ctx, base+"/slow"); close(left) }()
		select {
		case <-started:
		case <-time.After(10 * time.Second):
			t.Fatal("a fetch never started: an earlier one still has the slot")
		}
		hangUp()
		<-left
		select {
		case <-ended:
		case <-time.After(5 * time.Second):
			t.Fatal("the fetch went on after its caller left")
		}
	}
	if _, err := r.Fetch(from("b"), base+"/next.rss"); err != nil {
		t.Fatalf("a feed after the callers left: %v", err)
	}

	// A stored feed past its fresh minute, asked for again by someone who leaves.
	hang := make(chan struct{}, 1)
	gone := make(chan struct{})
	r2, c2, base2 := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		select {
		case <-hang:
			gone <- struct{}{}
			<-req.Context().Done()
			return
		default:
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	fetchBody(t, r2, base2+"/f.rss")
	c2.Advance(2 * time.Minute)
	hang <- struct{}{}
	ctx, hangUp := context.WithCancel(relay.WithFresh(from("a")))
	left := make(chan struct{})
	go func() { r2.Fetch(ctx, base2+"/f.rss"); close(left) }()
	<-gone
	hangUp()
	<-left
	if _, err := r2.Fetch(relay.WithFresh(from("b")), base2+"/f.rss"); err != nil {
		t.Errorf("a refresh after someone else left theirs: %v", err)
	}
}

func TestABodyThatTricklesIsCutOff(t *testing.T) {
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		gap, piece := 10*time.Millisecond, strings.Repeat("x", 400) // about 40 KB a second
		if req.URL.Path == "/trickle" {
			piece = "x"
		}
		for range 60 {
			if _, err := w.Write([]byte(piece)); err != nil {
				return
			}
			w.(http.Flusher).Flush()
			select {
			case <-time.After(gap):
			case <-req.Context().Done():
				return
			}
		}
		if req.URL.Path == "/trickle" {
			<-req.Context().Done()
		}
	}))
	r.BodyGrace = 200 * time.Millisecond
	// The whole fetch's own limit answers alike, so it is far off.
	r.Timeout = 20 * time.Second
	began := time.Now()
	_, err := r.Fetch(context.Background(), base+"/trickle")
	wantCode(t, "a trickled body", err, "timeout")
	if took := time.Since(began); took > r.Timeout/2 {
		t.Errorf("a trickled body was cut off after %v, by the whole fetch's limit", took)
	}
	if got := len(fetchBody(t, r, base+"/steady")); got != 60*400 {
		t.Errorf("a slow but steady body: %d bytes", got)
	}
}

// One address that refuses holds only itself; the host's other feeds still load.
func TestOneRefusedAddressDoesNotHoldItsHost(t *testing.T) {
	r, _, base := cachedRelay(t, http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/refuses" {
			w.Header().Set("Retry-After", "3600")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.Write([]byte("<rss/>"))
	}))
	for _, q := range []string{"", "?a=1", "?a=2"} {
		if _, err := r.Fetch(context.Background(), base+"/refuses"+q); err == nil {
			t.Fatal("a refused address succeeded")
		}
	}
	fetchBody(t, r, base+"/feed.xml")
}

// A page reads several feeds at once, and one busy network elsewhere doesn't change that.
func TestOneBusyNetworkLeavesOthersSeveralFetches(t *testing.T) {
	r, _, base, started, _ := slowPublisher(t)
	for i := range 6 {
		go r.Fetch(from("a"), fmt.Sprintf("%s/slow%d", base, i))
		<-started
	}
	for i := range 2 {
		go r.Fetch(from("page"), fmt.Sprintf("%s/slowpage%d", base, i))
		select {
		case <-started:
		case <-time.After(10 * time.Second):
			t.Fatalf("the page's feed %d never reached the publisher", i+1)
		}
	}
	if _, err := r.Fetch(from("page"), base+"/third.rss"); err != nil {
		t.Fatalf("the page's third feed: %v", err)
	}
}
