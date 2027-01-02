package api

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"log"
	"net/http"
	"net/netip"
	"sync"
	"time"

	"spokenmargins.dev/bridge/internal/fairslots"
)

// Limits are counted per client network: an IPv4 address, or an IPv6 /64 (clientNet). An IPv6 site is
// usually given a /48 or a /56, which is many /64s, so the limits on what the server stores or fetches are
// counted a second time per /48: requests at wideFactor times the limit, since one /48 can hold many
// households or phones, and bytes at wideBytesFactor times it, since bytes are what fill a store.
const (
	wideFactor      = 8
	wideBytesFactor = 2
)

const (
	// Share bytes per client network and UTC day: links made without a permit, and, in a count of their own,
	// answers to reply boxes. A link made with a permit counts against its sender instead, so people behind
	// one address don't share an allowance. It is about 90 voice replies of three minutes, or 15 packets at
	// the 20 MB cap, and never a limit on one Margin.
	defaultShareBytesPerDay = 300 << 20
	// nearlyFullPercent is how full a store may be before the log says so, once a day.
	nearlyFullPercent = 80
)

// netClient is a request's client network as the limits count it, both parts keyed hashes.
type netClient struct {
	key string
	// wide is the /48 around an IPv6 client, or empty.
	wide string
}

func (s *Server) client(r *http.Request) netClient {
	c := netClient{key: s.clientKey(r)}
	if wide := wideNet(s.clientNetOf(r)); wide != "" {
		m := hmac.New(sha256.New, s.ipSecret)
		m.Write([]byte("wide\x00" + wide))
		c.wide = hex.EncodeToString(m.Sum(nil))
	}
	return c
}

// slot is the client as a slot pool counts it.
func (c netClient) slot(known bool) fairslots.Client {
	return fairslots.Client{Key: c.key, Wide: c.wide, Known: known}
}

// wideNet is the /48 around net, which clientNet made, or empty for anything but IPv6.
func wideNet(net string) string {
	p, err := netip.ParsePrefix(net)
	if err != nil || !p.Addr().Is6() {
		return ""
	}
	return netip.PrefixFrom(p.Addr(), 48).Masked().String()
}

// hitClient counts one request for c against its own limit and its /48's.
func (w *window) hitClient(c netClient, now time.Time, limit int) bool {
	if !w.hit(c.key, now, limit) {
		return false
	}
	return c.wide == "" || w.hit(c.wide, now, limit*wideFactor)
}

func (w *window) refundClient(c netClient) {
	w.refund(c.key)
	if c.wide != "" {
		w.refund(c.wide)
	}
}

// reserveClient takes n bytes from c's hour and its /48's, or nothing.
func (w *byteWindow) reserveClient(c netClient, n, limit int64, now time.Time) bool {
	if c.wide != "" && !w.reserve(c.wide, n, limit*wideBytesFactor, now) {
		return false
	}
	if w.reserve(c.key, n, limit, now) {
		return true
	}
	if c.wide != "" {
		w.reserve(c.wide, -n, limit*wideBytesFactor, now)
	}
	return false
}

// refundClient gives back what reserveClient took.
func (w *byteWindow) refundClient(c netClient, n, limit int64, now time.Time) {
	w.reserve(c.key, -n, limit, now)
	if c.wide != "" {
		w.reserve(c.wide, -n, limit*wideBytesFactor, now)
	}
}

func (s *Server) shareBytesPerDay() int {
	if s.ShareBytesPerNetworkPerDay > 0 {
		return s.ShareBytesPerNetworkPerDay
	}
	return defaultShareBytesPerDay
}

// shareAllowance is one count of the day's share bytes: kind and who it is counted for.
type shareAllowance struct {
	key, wide string
}

func networkAllowance(kind string, c netClient) shareAllowance {
	a := shareAllowance{key: kind + "\x00" + c.key}
	if c.wide != "" {
		a.wide = kind + "\x00" + c.wide
	}
	return a
}

func senderAllowance(handle string) shareAllowance {
	return shareAllowance{key: "sender\x00" + handle}
}

// fits reports whether n more bytes would fit in a's day, before a body is read. Only reserveShare decides.
func (s *Server) shareFits(a shareAllowance, n int64, now time.Time) bool {
	undo, ok := s.reserveShare(a, max(n, 1), now)
	if ok {
		undo()
	}
	return ok
}

// reserveShare takes n bytes from a's day, or nothing. undo gives them back.
func (s *Server) reserveShare(a shareAllowance, n int64, now time.Time) (undo func(), ok bool) {
	limit := s.shareBytesPerDay()
	day, ok := s.shareBytes.reserve(a.key, int(n), limit, now)
	if !ok {
		return nil, false
	}
	if a.wide != "" {
		if _, ok := s.shareBytes.reserve(a.wide, int(n), limit*wideBytesFactor, now); !ok {
			s.shareBytes.refund(a.key, int(n), day)
			return nil, false
		}
	}
	return func() {
		s.shareBytes.refund(a.key, int(n), day)
		if a.wide != "" {
			s.shareBytes.refund(a.wide, int(n), day)
		}
	}, true
}

// dayNotes lets a line be logged once a UTC day for each name.
type dayNotes struct {
	mu   sync.Mutex
	last map[string]string
}

func (d *dayNotes) first(name string, now time.Time) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	day := now.UTC().Format("2006-01-02")
	if d.last[name] == day {
		return false
	}
	if d.last == nil {
		d.last = map[string]string{}
	}
	d.last[name] = day
	return true
}

// noteStorage logs, once a day for each store, that it is nearlyFullPercent full, so the owner hears of it
// before uploads are refused. The line says which store and how full, and nothing about what is in it.
func (s *Server) noteStorage(now time.Time) {
	note := func(name string, held, limit int64) {
		if limit <= 0 || held < limit/100*nearlyFullPercent || !s.nearlyFull.first(name, now) {
			return
		}
		log.Printf("storage: %s are %d%% full (%d of %d MB)", name, held*100/limit, held>>20, limit>>20)
	}
	if s.Links != nil {
		note("share links", s.Links.Total(), s.Links.Cap())
	}
	if s.Clubs != nil {
		note("clubs", s.Clubs.Total(), s.Clubs.Cap())
		note("reply boxes", s.Clubs.ReplyTotal(), s.Clubs.ReplyCap())
	}
}
