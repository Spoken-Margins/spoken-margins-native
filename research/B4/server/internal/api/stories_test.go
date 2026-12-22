package api_test

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/storekit"
	"spokenmargins.dev/bridge/internal/storekit/storekittest"
	"spokenmargins.dev/bridge/internal/stories"
)

// Private stories through the real handler (#851, docs/design/story-protocol.md).

type storyHarness struct {
	*clubHarness
	store *stories.Store
	chain storekittest.Chain
	now   time.Time
}

func newStoryHarness(t *testing.T) *storyHarness {
	t.Helper()
	c := newClubHarness(t)
	st, err := stories.OpenStore(filepath.Join(c.stateDir, "stories"))
	if err != nil {
		t.Fatal(err)
	}
	h := &storyHarness{clubHarness: c, store: st, chain: storekittest.New(t, true, true), now: time.Now()}
	st.Now = func() time.Time { return h.now }
	c.srv.Stories = st
	c.srv.StoreKit = &storekit.Verifier{Roots: h.chain.Roots(), BundleID: "com.spokenmargins.native", Environment: "Sandbox"}
	if _, err := config.Set(c.configPath, config.ServiceStories, true); err != nil {
		t.Fatal(err)
	}
	c.h = c.srv.Handler()
	return h
}

func rnd(n int) []byte {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return b
}

func sum(b []byte) []byte {
	s := sha256.Sum256(b)
	return s[:]
}

func (h *storyHarness) post(path string, body any) reply {
	h.t.Helper()
	data, _ := json.Marshal(body)
	return h.do(http.MethodPost, path, bytes.NewReader(data), "", clubAddr)
}

type storyPoster struct {
	priv ed25519.PrivateKey
	pub  ed25519.PublicKey
	raw  []byte
	id   string
}

func (h *storyHarness) create() storyPoster {
	h.t.Helper()
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	raw := stories.StoryID(pub)
	r := h.post(api.PathStories, map[string]any{
		"posterKey": pub, "signature": ed25519.Sign(priv, stories.Statement("sm-story-create-v1", raw, pub)),
		"appTransaction": h.chain.Sign(h.t, map[string]any{"appTransactionId": hex.EncodeToString(rnd(8)), "bundleId": "com.spokenmargins.native", "environment": "Sandbox"}),
	})
	if r.code != http.StatusOK {
		h.t.Fatalf("create: %d %s", r.code, r.body)
	}
	return storyPoster{priv: priv, pub: pub, raw: raw, id: hex.EncodeToString(raw)}
}

func (p storyPoster) sign(b []byte) []byte { return ed25519.Sign(p.priv, b) }

func (h *storyHarness) path(p storyPoster, route string) string {
	return api.PathStories + "/" + p.id + "/" + route
}

type storySeat struct{ key, pass, seat, invite []byte }

func (h *storyHarness) ask(p storyPoster) (storySeat, reply) {
	h.t.Helper()
	invite, proof := rnd(16), rnd(32)
	expiry := h.now.Unix()/3600 + 24
	if r := h.post(h.path(p, "invites"), map[string]any{"invite": invite, "proofHash": sum(proof), "expiryHour": expiry,
		"signature": p.sign(stories.Statement("sm-story-invite-v1", p.raw, invite, sum(proof), u64be(uint64(expiry))))}); r.code != http.StatusOK {
		h.t.Fatalf("invite: %d %s", r.code, r.body)
	}
	s := storySeat{key: rnd(32), pass: rnd(32), invite: invite}
	return s, h.post(h.path(p, "join"), map[string]any{"invite": invite, "proof": proof, "followerKey": s.key, "passHash": sum(s.pass), "note": []byte("sealed")})
}

func (h *storyHarness) allow(p storyPoster, s *storySeat) reply {
	s.seat = rnd(16)
	return h.post(h.path(p, "seats"), map[string]any{"seat": s.seat, "invite": s.invite, "followerKey": s.key,
		"signature": p.sign(stories.Statement("sm-story-seat-v1", p.raw, s.seat, s.invite, s.key))})
}

func (h *storyHarness) seat(p storyPoster) storySeat {
	h.t.Helper()
	s, r := h.ask(p)
	if r.code != http.StatusOK {
		h.t.Fatalf("join: %d %s", r.code, r.body)
	}
	if r := h.allow(p, &s); r.code != http.StatusOK {
		h.t.Fatalf("allow: %d %s", r.code, r.body)
	}
	return s
}

func (h *storyHarness) keys(p storyPoster, epoch uint64, seats ...storySeat) reply {
	copies := []stories.Copy{}
	for _, s := range seats {
		copies = append(copies, stories.Copy{Seat: s.seat, Data: rnd(80)})
	}
	return h.post(h.path(p, "keys"), map[string]any{"epoch": epoch, "copies": copies, "signature": p.sign(stories.KeysStatement(p.raw, epoch, copies))})
}

func (h *storyHarness) item(p storyPoster, epoch uint64) []byte {
	h.t.Helper()
	itemID, wrapped, body := rnd(16), rnd(68), rnd(400)
	r := h.post(h.path(p, "items"), map[string]any{"item": itemID, "epoch": epoch, "wrapped": wrapped, "body": body,
		"signature": p.sign(stories.ItemStatement(p.raw, itemID, epoch, wrapped, body))})
	if r.code != http.StatusOK {
		h.t.Fatalf("item: %d %s", r.code, r.body)
	}
	return itemID
}

func (h *storyHarness) fetch(p storyPoster, s *storySeat, want ...[]byte) (stories.Fetched, reply) {
	r := h.post(h.path(p, "fetch"), map[string]any{"seat": s.seat, "pass": s.pass, "want": want})
	var out stories.Fetched
	if r.code == http.StatusOK {
		_ = json.Unmarshal(r.body, &out)
		s.pass = out.Pass
	}
	return out, r
}

func u64be(v uint64) []byte {
	b := make([]byte, 8)
	for i := 7; i >= 0; i-- {
		b[i] = byte(v)
		v >>= 8
	}
	return b
}

func TestAStoryEndToEndThroughTheHandler(t *testing.T) {
	h := newStoryHarness(t)
	p := h.create()
	ana, ben := h.seat(p), h.seat(p)
	if r := h.keys(p, 1, ana, ben); r.code != http.StatusOK {
		t.Fatalf("keys: %d %s", r.code, r.body)
	}
	first := h.item(p, 1)
	out, r := h.fetch(p, &ben, first)
	if r.code != http.StatusOK || len(out.Bodies) != 1 || len(out.KeySets) != 1 || !bytes.Equal(out.PosterKey, p.pub) {
		t.Fatalf("ben's fetch: %d %s", r.code, r.body)
	}

	if r := h.post(h.path(p, "remove"), map[string]any{"seat": ben.seat, "signature": p.sign(stories.Statement("sm-story-remove-v1", p.raw, ben.seat))}); r.code != http.StatusOK {
		t.Fatalf("remove: %d %s", r.code, r.body)
	}
	if r := h.keys(p, 2, ana); r.code != http.StatusOK {
		t.Fatalf("keys after removal: %d %s", r.code, r.body)
	}
	second := h.item(p, 2)
	if _, r := h.fetch(p, &ben, second); r.code != http.StatusNotFound || r.errCode() != "not_found" {
		t.Fatalf("removed fetch: %d %s", r.code, r.body)
	}
	if out, r := h.fetch(p, &ana, second); r.code != http.StatusOK || len(out.Bodies) != 1 {
		t.Fatalf("ana: %d %s", r.code, r.body)
	}

	minute := uint64(h.now.Unix() / 60)
	r = h.post(h.path(p, "requests"), map[string]any{"minute": minute, "signature": p.sign(stories.Statement("sm-story-read-v1", p.raw, u64be(minute)))})
	var req stories.Requests
	if r.code != http.StatusOK || json.Unmarshal(r.body, &req) != nil || len(req.Seats) != 1 || req.Limit != stories.FreeSeats || req.Epoch != 2 {
		t.Fatalf("requests: %d %s", r.code, r.body)
	}

	// The request log names every story route as one, with no id, seat or pass.
	if err := h.srv.Flush(); err != nil {
		t.Fatal(err)
	}
	logged := h.reqLog.String()
	if !strings.Contains(logged, "/api/v1/stories/*") || strings.Contains(logged, p.id) {
		t.Fatalf("request log: %s", logged)
	}
}

func TestStoryRoutesAnswerAsTheSpecSays(t *testing.T) {
	h := newStoryHarness(t)
	p := h.create()
	for range stories.FreeSeats {
		h.seat(p)
	}
	if _, r := h.ask(p); r.code != http.StatusConflict || r.errCode() != "story_full" {
		t.Fatalf("sixth join: %d %s", r.code, r.body)
	}
	forged := storySeat{key: rnd(32), seat: rnd(16), invite: rnd(16)}
	_, stranger, _ := ed25519.GenerateKey(rand.Reader)
	r := h.post(h.path(p, "seats"), map[string]any{"seat": forged.seat, "invite": forged.invite, "followerKey": forged.key,
		"signature": ed25519.Sign(stranger, stories.Statement("sm-story-seat-v1", p.raw, forged.seat, forged.invite, forged.key))})
	if r.code != http.StatusForbidden || r.errCode() != "bad_signature" {
		t.Fatalf("forged seat: %d %s", r.code, r.body)
	}
	if r := h.post(h.path(p, "join"), map[string]any{"invite": rnd(16), "proof": rnd(32), "followerKey": rnd(32), "passHash": rnd(32), "note": []byte("n"), "extra": 1}); r.code != http.StatusBadRequest {
		t.Fatalf("unknown field: %d", r.code)
	}
	if r := h.post(api.PathStories+"/0123/fetch", map[string]any{"seat": rnd(16), "pass": rnd(32)}); r.code != http.StatusNotFound {
		t.Fatalf("bad id: %d", r.code)
	}
}

func TestStoriesAreOffUntilTheSwitchIsOn(t *testing.T) {
	h := newStoryHarness(t)
	if _, err := config.Set(h.configPath, config.ServiceStories, false); err != nil {
		t.Fatal(err)
	}
	if r := h.post(api.PathStories, map[string]any{}); r.code != http.StatusServiceUnavailable || r.errCode() != "disabled" {
		t.Fatalf("off: %d %s", r.code, r.body)
	}
}

func TestOneFreeStoryPerAppleAccountThroughTheHandler(t *testing.T) {
	h := newStoryHarness(t)
	appTx := h.chain.Sign(t, map[string]any{"appTransactionId": "704", "bundleId": "com.spokenmargins.native", "environment": "Sandbox"})
	make1 := func(at string) reply {
		pub, priv, _ := ed25519.GenerateKey(rand.Reader)
		return h.post(api.PathStories, map[string]any{"posterKey": pub,
			"signature": ed25519.Sign(priv, stories.Statement("sm-story-create-v1", stories.StoryID(pub), pub)), "appTransaction": at})
	}
	if r := make1(appTx); r.code != http.StatusOK {
		t.Fatalf("first: %d %s", r.code, r.body)
	}
	if r := make1(appTx); r.code != http.StatusConflict || r.errCode() != "account_has_story" {
		t.Fatalf("second: %d %s", r.code, r.body)
	}
	forger := storekittest.New(t, true, true)
	if r := make1(forger.Sign(t, map[string]any{"appTransactionId": "705", "bundleId": "com.spokenmargins.native", "environment": "Sandbox"})); r.code != http.StatusForbidden {
		t.Fatalf("forged app transaction: %d %s", r.code, r.body)
	}
	if r := make1(""); r.code != http.StatusForbidden {
		t.Fatalf("none: %d %s", r.code, r.body)
	}
}

// Done when 4: a forged transaction, another story's transaction, another product, a revoked or a reused one
// does not raise the limit. A real one does, and Apple's refund notice drops it again.
func TestOnlyAGenuineUnlockForThisStoryRaisesTheLimit(t *testing.T) {
	h := newStoryHarness(t)
	p, other := h.create(), h.create()
	tx := func(token, product, id string, revoked bool) map[string]any {
		m := map[string]any{"transactionId": id, "originalTransactionId": id, "bundleId": "com.spokenmargins.native",
			"productId": product, "appAccountToken": token, "environment": "Sandbox"}
		if revoked {
			m["revocationDate"] = 1800000000000
		}
		return m
	}
	unlock := func(jws string) reply { return h.post(h.path(p, "unlock"), map[string]any{"transaction": jws}) }
	limit := func() int {
		l, err := h.store.Limit(p.id)
		if err != nil {
			t.Fatal(err)
		}
		return l
	}
	token := api.StoryAccountToken(p.id)
	forger := storekittest.New(t, true, true)
	for name, jws := range map[string]string{
		"forged":        forger.Sign(t, tx(token, "sm.story.room25", "1", false)),
		"other story":   h.chain.Sign(t, tx(api.StoryAccountToken(other.id), "sm.story.room25", "2", false)),
		"other product": h.chain.Sign(t, tx(token, "sm.tip.coffee", "3", false)),
		"revoked":       h.chain.Sign(t, tx(token, "sm.story.room25", "4", true)),
		"garbage":       "a.b.c",
		"production":    h.chain.Sign(t, map[string]any{"transactionId": "6", "bundleId": "com.spokenmargins.native", "productId": "sm.story.room25", "appAccountToken": token, "environment": "Production"}),
	} {
		if r := unlock(jws); r.code != http.StatusForbidden || limit() != stories.FreeSeats {
			t.Fatalf("%s: %d %s, limit %d", name, r.code, r.body, limit())
		}
	}
	good := h.chain.Sign(t, tx(token, "sm.story.room25", "5", false))
	if r := unlock(good); r.code != http.StatusOK || limit() != 25 {
		t.Fatalf("genuine: %d %s, limit %d", r.code, r.body, limit())
	}
	if r := unlock(good); r.code != http.StatusConflict || r.errCode() != "transaction_used" {
		t.Fatalf("reused: %d %s", r.code, r.body)
	}
	refund := h.chain.Sign(t, map[string]any{"notificationType": "REFUND",
		"data": map[string]any{"bundleId": "com.spokenmargins.native", "environment": "Sandbox", "signedTransactionInfo": good}})
	if r := h.post(api.PathStories+"/appstore", map[string]any{"signedPayload": refund}); r.code != http.StatusOK || limit() != stories.FreeSeats {
		t.Fatalf("refund: %d %s, limit %d", r.code, r.body, limit())
	}
	if r := h.post(api.PathStories+"/appstore", map[string]any{"signedPayload": forger.Sign(t, map[string]any{"notificationType": "REFUND",
		"data": map[string]any{"bundleId": "com.spokenmargins.native", "environment": "Sandbox", "signedTransactionInfo": good}})}); r.code != http.StatusForbidden {
		t.Fatalf("forged notification: %d %s", r.code, r.body)
	}
}
