package stories

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

type clock struct{ t time.Time }

func (c *clock) now() time.Time { return c.t }

// poster is a test poster: a store, a key and a story made with it.
type poster struct {
	t     *testing.T
	store *Store
	clock *clock
	priv  ed25519.PrivateKey
	pub   ed25519.PublicKey
	id    string
	raw   []byte
}

func newPoster(t *testing.T) *poster {
	t.Helper()
	store, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	c := &clock{t: time.Unix(1_800_000_000, 0)}
	store.Now = c.now
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	p := &poster{t: t, store: store, clock: c, priv: priv, pub: pub, raw: StoryID(pub)}
	id, err := store.Create(pub, ed25519.Sign(priv, Statement("sm-story-create-v1", p.raw, pub)), "")
	if err != nil {
		t.Fatal(err)
	}
	p.id = id
	return p
}

func random(n int) []byte {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return b
}

func (p *poster) sign(b []byte) []byte { return ed25519.Sign(p.priv, b) }

func (p *poster) hour() int64 { return p.clock.t.Unix() / 3600 }

// invite makes a signed invite and returns its id and proof.
func (p *poster) invite() (inviteID, proof []byte) {
	p.t.Helper()
	inviteID, proof = random(16), random(32)
	expiry := p.hour() + 24
	sig := p.sign(Statement("sm-story-invite-v1", p.raw, inviteID, h(proof), u64(uint64(expiry))))
	if err := p.store.AddInvite(p.id, inviteID, h(proof), expiry, sig); err != nil {
		p.t.Fatal(err)
	}
	return
}

type follower struct {
	key, pass, seat []byte
}

// join asks on a fresh invite and returns the follower and the invite.
func (p *poster) join() (follower, []byte, error) {
	inviteID, proof := p.invite()
	f := follower{key: random(32), pass: random(32)}
	return f, inviteID, p.store.Join(p.id, inviteID, proof, f.key, h(f.pass), []byte("sealed note"))
}

func (p *poster) allow(f *follower, inviteID []byte) error {
	f.seat = random(16)
	return p.store.Allow(p.id, f.seat, inviteID, f.key, p.sign(Statement("sm-story-seat-v1", p.raw, f.seat, inviteID, f.key)))
}

func (p *poster) seated() follower {
	p.t.Helper()
	f, inviteID, err := p.join()
	if err != nil {
		p.t.Fatal(err)
	}
	if err := p.allow(&f, inviteID); err != nil {
		p.t.Fatal(err)
	}
	return f
}

func (p *poster) keys(epoch uint64, seats ...follower) error {
	copies := []Copy{}
	for _, f := range seats {
		copies = append(copies, Copy{Seat: f.seat, Data: random(80)})
	}
	return p.store.PutKeys(p.id, epoch, copies, p.sign(KeysStatement(p.raw, epoch, copies)))
}

func (p *poster) post(epoch uint64) []byte {
	p.t.Helper()
	itemID, wrapped, body := random(16), random(68), random(300)
	if err := p.store.PutItem(p.id, itemID, epoch, wrapped, body, p.sign(ItemStatement(p.raw, itemID, epoch, wrapped, body))); err != nil {
		p.t.Fatal(err)
	}
	return itemID
}

func (p *poster) fetch(f *follower, want ...[]byte) (Fetched, error) {
	out, err := p.store.Fetch(p.id, f.seat, f.pass, want)
	if err == nil {
		f.pass = out.Pass
	}
	return out, err
}

// Done when 2: a sixth join and a sixth key copy are refused on a free story.
func TestFreeStoryRefusesASixthJoinAndASixthKeyCopy(t *testing.T) {
	p := newPoster(t)
	var seats []follower
	for range FreeSeats {
		seats = append(seats, p.seated())
	}
	if _, _, err := p.join(); !errors.Is(err, ErrFull) {
		t.Fatalf("sixth join: %v", err)
	}
	if err := p.keys(1, seats...); err != nil {
		t.Fatalf("five copies: %v", err)
	}
	// A copy may only name a seat the poster made, and seats are held to the limit, so a sixth copy has no
	// seat to name.
	extra := follower{seat: random(16)}
	if err := p.keys(2, append(seats, extra)...); !errors.Is(err, ErrNotFound) {
		t.Fatalf("sixth copy: %v", err)
	}
}

// Waiting asks count against the limit too, so five open asks leave no room for a sixth.
func TestWaitingAsksCountAgainstTheLimit(t *testing.T) {
	p := newPoster(t)
	for range FreeSeats {
		if _, _, err := p.join(); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := p.join(); !errors.Is(err, ErrFull) {
		t.Fatalf("sixth ask: %v", err)
	}
	// A day later the asks have lapsed and the room is back.
	p.clock.t = p.clock.t.Add(25 * time.Hour)
	if _, _, err := p.join(); err != nil {
		t.Fatalf("after lapse: %v", err)
	}
}

// Done when 2: a seat the poster did not sign is refused, so the server cannot add a follower.
func TestASeatWithoutThePostersSignatureIsRefused(t *testing.T) {
	p := newPoster(t)
	f, inviteID, err := p.join()
	if err != nil {
		t.Fatal(err)
	}
	f.seat = random(16)
	_, stranger, _ := ed25519.GenerateKey(rand.Reader)
	forged := ed25519.Sign(stranger, Statement("sm-story-seat-v1", p.raw, f.seat, inviteID, f.key))
	if err := p.store.Allow(p.id, f.seat, inviteID, f.key, forged); !errors.Is(err, ErrSignature) {
		t.Fatalf("forged seat: %v", err)
	}
	// A real signature for a different follower key doesn't seat this one.
	other := random(32)
	if err := p.store.Allow(p.id, f.seat, inviteID, other, p.sign(Statement("sm-story-seat-v1", p.raw, f.seat, inviteID, other))); !errors.Is(err, ErrNotFound) {
		t.Fatalf("other key: %v", err)
	}
	// Nor are unsigned key sets, items or removals taken.
	if err := p.store.PutKeys(p.id, 1, nil, random(64)); !errors.Is(err, ErrSignature) {
		t.Fatalf("unsigned keys: %v", err)
	}
	if err := p.store.Remove(p.id, f.seat, random(64)); !errors.Is(err, ErrSignature) {
		t.Fatalf("unsigned remove: %v", err)
	}
	if err := p.store.AddInvite(p.id, random(16), random(32), p.hour()+1, random(64)); !errors.Is(err, ErrSignature) {
		t.Fatalf("unsigned invite: %v", err)
	}
}

// Done when 2: an invite takes one ask, once.
func TestAReusedInviteIsRefused(t *testing.T) {
	p := newPoster(t)
	inviteID, proof := p.invite()
	if err := p.store.Join(p.id, inviteID, proof, random(32), random(32), []byte("n")); err != nil {
		t.Fatal(err)
	}
	if err := p.store.Join(p.id, inviteID, proof, random(32), random(32), []byte("n")); !errors.Is(err, ErrSpent) {
		t.Fatalf("second ask: %v", err)
	}
	// After Allow the invite is spent, so it can't be used again either, nor brought back by replaying the
	// poster's signed invite statement before it expires.
	f := follower{key: random(32)}
	inviteID2, proof2 := p.invite()
	if err := p.store.Join(p.id, inviteID2, proof2, f.key, random(32), []byte("n")); err != nil {
		t.Fatal(err)
	}
	if err := p.allow(&f, inviteID2); err != nil {
		t.Fatal(err)
	}
	if err := p.store.Join(p.id, inviteID2, proof2, random(32), random(32), []byte("n")); !errors.Is(err, ErrSpent) {
		t.Fatalf("after allow: %v", err)
	}
	expiry := p.hour() + 24
	replayed := p.sign(Statement("sm-story-invite-v1", p.raw, inviteID2, h(proof2), u64(uint64(expiry))))
	if err := p.store.AddInvite(p.id, inviteID2, h(proof2), expiry, replayed); err != nil {
		t.Fatalf("replayed invite statement: %v", err)
	}
	if err := p.store.Join(p.id, inviteID2, proof2, random(32), random(32), []byte("n")); !errors.Is(err, ErrSpent) {
		t.Fatalf("a replayed invite opened again: %v", err)
	}
	// A wrong proof is a stranger.
	inviteID3, _ := p.invite()
	if err := p.store.Join(p.id, inviteID3, random(32), random(32), random(32), []byte("n")); !errors.Is(err, ErrNotFound) {
		t.Fatalf("wrong proof: %v", err)
	}
}

func TestAnExpiredInviteIsRefused(t *testing.T) {
	p := newPoster(t)
	inviteID, proof := p.invite()
	p.clock.t = p.clock.t.Add(25 * time.Hour)
	if err := p.store.Join(p.id, inviteID, proof, random(32), random(32), []byte("n")); !errors.Is(err, ErrNotFound) {
		t.Fatalf("expired: %v", err)
	}
	if err := p.store.AddInvite(p.id, random(16), random(32), p.hour()+25, nil); err == nil {
		t.Fatal("an invite dated past 24 hours was taken")
	}
}

// Done when 2: a seat copied to a second device locks after both copies fetch.
func TestACopiedSeatLocksAfterBothCopiesFetch(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	if err := p.keys(1, a); err != nil {
		t.Fatal(err)
	}
	b := a // the same seat and pass, copied to a second device
	if _, err := p.fetch(&a); err != nil {
		t.Fatalf("first copy: %v", err)
	}
	if _, err := p.fetch(&b); err != nil {
		t.Fatalf("second copy takes the one retry: %v", err)
	}
	if _, err := p.fetch(&a); !errors.Is(err, ErrLocked) {
		t.Fatalf("first copy again: %v", err)
	}
	if _, err := p.fetch(&b); !errors.Is(err, ErrLocked) {
		t.Fatalf("locked for both: %v", err)
	}
	req, err := p.store.Read(p.id, uint64(p.clock.t.Unix()/60), p.sign(Statement("sm-story-read-v1", p.raw, u64(uint64(p.clock.t.Unix()/60)))))
	if err != nil || len(req.Seats) != 1 || !req.Seats[0].Locked {
		t.Fatalf("poster sees the lock: %+v %v", req, err)
	}
}

// A client that never got an answer retries with its previous pass once and carries on.
func TestALostAnswerIsRetriedOnceWithoutLocking(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	old := append([]byte(nil), a.pass...)
	if _, err := p.store.Fetch(p.id, a.seat, a.pass, nil); err != nil { // answer lost: pass not kept
		t.Fatal(err)
	}
	a.pass = old
	for i := range 5 {
		if _, err := p.fetch(&a); err != nil {
			t.Fatalf("fetch %d after a retry: %v", i, err)
		}
	}
	if _, err := p.store.Fetch(p.id, a.seat, random(32), nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a guessed pass: %v", err)
	}
	if _, err := p.fetch(&a); err != nil {
		t.Fatalf("a guessed pass must not lock the seat: %v", err)
	}
}

// A removed follower's seat is gone: fetching fails, and the next key set may not name it.
func TestARemovedSeatCannotFetchOrHoldACopy(t *testing.T) {
	p := newPoster(t)
	a, b := p.seated(), p.seated()
	if err := p.keys(1, a, b); err != nil {
		t.Fatal(err)
	}
	first := p.post(1)
	if out, err := p.fetch(&b, first); err != nil || len(out.Bodies) != 1 {
		t.Fatalf("before removal: %v", err)
	}
	if err := p.store.Remove(p.id, b.seat, p.sign(Statement("sm-story-remove-v1", p.raw, b.seat))); err != nil {
		t.Fatal(err)
	}
	if err := p.keys(2, a, b); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a copy for a removed seat: %v", err)
	}
	if err := p.keys(2, a); err != nil {
		t.Fatal(err)
	}
	second := p.post(2)
	if _, err := p.fetch(&b, second); !errors.Is(err, ErrNotFound) {
		t.Fatalf("removed fetch: %v", err)
	}
	out, err := p.fetch(&a, second)
	if err != nil || len(out.Bodies) != 1 {
		t.Fatalf("remaining follower: %v", err)
	}
	// Every key set the remaining follower gets still carries the poster's signature over all of it: removal
	// must not cut a copy out of a signed set.
	for _, ks := range out.KeySets {
		if !ed25519.Verify(p.pub, KeysStatement(p.raw, ks.Epoch, ks.Copies), ks.Signature) {
			t.Fatalf("epoch %d's key set no longer verifies", ks.Epoch)
		}
	}
	if len(out.KeySets) != 2 {
		t.Fatalf("key sets: %d", len(out.KeySets))
	}
}

// Done when 2, with a busy copier: the copied device fetches many times before the real one comes back, and the
// real one's pass still locks the seat instead of reading as "not found".
func TestACopiedSeatLocksHoweverOftenTheCopyFetches(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	if err := p.keys(1, a); err != nil {
		t.Fatal(err)
	}
	if _, err := p.fetch(&a); err != nil {
		t.Fatal(err)
	}
	b := a
	for i := range 50 {
		if _, err := p.fetch(&b); err != nil {
			t.Fatalf("copier fetch %d: %v", i, err)
		}
	}
	if _, err := p.fetch(&a); !errors.Is(err, ErrLocked) {
		t.Fatalf("the real device after 50 copier fetches: %v", err)
	}
	if _, err := p.fetch(&b); !errors.Is(err, ErrLocked) {
		t.Fatalf("copier after the lock: %v", err)
	}
}

// The follower's own first pass, used again after two rotations, locks too.
func TestTheJoinPassUsedLateLocks(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	join := append([]byte(nil), a.pass...)
	for range 3 {
		if _, err := p.fetch(&a); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := p.store.Fetch(p.id, a.seat, join, nil); !errors.Is(err, ErrLocked) {
		t.Fatalf("join pass late: %v", err)
	}
}

// A pass made for another seat, or one shaped like a server pass with a guessed tag, is a stranger.
func TestAnotherSeatsPassIsAStranger(t *testing.T) {
	p := newPoster(t)
	a, b := p.seated(), p.seated()
	if _, err := p.fetch(&a); err != nil {
		t.Fatal(err)
	}
	if _, err := p.fetch(&a); err != nil {
		t.Fatal(err)
	}
	old := p.store.mintPass(p.id, a.seat, 1)
	if _, err := p.store.Fetch(p.id, b.seat, old, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a's pass on b: %v", err)
	}
	forged := append(u64(1), random(passTagBytes)...)
	if _, err := p.store.Fetch(p.id, a.seat, forged, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("forged tag: %v", err)
	}
	if _, err := p.fetch(&a); err != nil {
		t.Fatalf("a after strangers: %v", err)
	}
}

// A refund lowers the limit but never stops the poster sealing new items for the followers already seated.
func TestARefundKeepsKeyRotationForSeatsAlreadyMade(t *testing.T) {
	p := newPoster(t)
	if err := p.store.Unlock(p.id, "tx", 25); err != nil {
		t.Fatal(err)
	}
	var seats []follower
	for range 8 {
		seats = append(seats, p.seated())
	}
	if err := p.store.Revoke("tx"); err != nil {
		t.Fatal(err)
	}
	if err := p.keys(1, seats...); err != nil {
		t.Fatalf("eight copies after the refund: %v", err)
	}
	if _, _, err := p.join(); !errors.Is(err, ErrFull) {
		t.Fatalf("a new join after the refund: %v", err)
	}
}

func TestEachSeatFetchesAnItemBodyAtMostThreeTimes(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	if err := p.keys(1, a); err != nil {
		t.Fatal(err)
	}
	itemID := p.post(1)
	for i := range DefaultFetchesPerItem {
		if out, err := p.fetch(&a, itemID); err != nil || len(out.Bodies) != 1 {
			t.Fatalf("fetch %d: %v", i, err)
		}
	}
	out, err := p.fetch(&a, itemID)
	if err != nil || len(out.Bodies) != 0 || len(out.Refused) != 1 {
		t.Fatalf("fourth: %+v %v", out, err)
	}
	if len(out.Items) != 1 {
		t.Fatal("the item list still names it")
	}
}

func TestItemsAreDeletedAfter24Hours(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	if err := p.keys(1, a); err != nil {
		t.Fatal(err)
	}
	itemID := p.post(1)
	p.clock.t = p.clock.t.Add(24 * time.Hour)
	out, err := p.fetch(&a, itemID)
	if err != nil || len(out.Items) != 0 || len(out.Bodies) != 0 {
		t.Fatalf("after a day: %+v %v", out, err)
	}
	if _, err := os.Stat(filepath.Join(p.store.root, p.id, "items", hex.EncodeToString(itemID))); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the body file is still on disk")
	}
	if len(out.KeySets) != 1 {
		t.Fatal("the newest key set must stay so the next item opens")
	}
}

func TestEpochsOnlyGoUpAndItemsUseTheCurrentOne(t *testing.T) {
	p := newPoster(t)
	a := p.seated()
	itemID, wrapped, body := random(16), random(60), random(10)
	if err := p.store.PutItem(p.id, itemID, 0, wrapped, body, p.sign(ItemStatement(p.raw, itemID, 0, wrapped, body))); !errors.Is(err, ErrStale) {
		t.Fatalf("an item before any key set: %v", err)
	}
	if err := p.keys(3, a); err != nil {
		t.Fatal(err)
	}
	if err := p.keys(3, a); !errors.Is(err, ErrStale) {
		t.Fatalf("same epoch: %v", err)
	}
	if err := p.store.PutItem(p.id, itemID, 2, wrapped, body, p.sign(ItemStatement(p.raw, itemID, 2, wrapped, body))); !errors.Is(err, ErrStale) {
		t.Fatalf("old epoch: %v", err)
	}
	// A signed item whose body was swapped fails its signature.
	if err := p.store.PutItem(p.id, itemID, 3, wrapped, random(10), p.sign(ItemStatement(p.raw, itemID, 3, wrapped, body))); !errors.Is(err, ErrSignature) {
		t.Fatalf("swapped body: %v", err)
	}
}

func TestReadIsOnlyAcceptedNearTheServersClock(t *testing.T) {
	p := newPoster(t)
	minute := uint64(p.clock.t.Unix()/60) - 11
	if _, err := p.store.Read(p.id, minute, p.sign(Statement("sm-story-read-v1", p.raw, u64(minute)))); !errors.Is(err, ErrExpired) {
		t.Fatalf("stale read: %v", err)
	}
	_, other, _ := ed25519.GenerateKey(rand.Reader)
	now := uint64(p.clock.t.Unix() / 60)
	if _, err := p.store.Read(p.id, now, ed25519.Sign(other, Statement("sm-story-read-v1", p.raw, u64(now)))); !errors.Is(err, ErrSignature) {
		t.Fatalf("someone else's read: %v", err)
	}
}

func TestUnlocksRaiseTheLimitOnceAndARefundDropsIt(t *testing.T) {
	p := newPoster(t)
	if err := p.store.Unlock(p.id, "tx1", 25); err != nil {
		t.Fatal(err)
	}
	if limit, _ := p.store.Limit(p.id); limit != 25 {
		t.Fatalf("limit %d", limit)
	}
	q := newPosterIn(t, p.store)
	if err := p.store.Unlock(q.id, "tx1", 25); !errors.Is(err, ErrUsedTx) {
		t.Fatalf("a reused transaction: %v", err)
	}
	if err := p.store.Unlock(p.id, "tx2", 100); err != nil {
		t.Fatal(err)
	}
	if err := p.store.Revoke("tx2"); err != nil {
		t.Fatal(err)
	}
	if limit, _ := p.store.Limit(p.id); limit != 25 {
		t.Fatalf("after refunding the 100: %d", limit)
	}
	if err := p.store.Revoke("tx1"); err != nil {
		t.Fatal(err)
	}
	if limit, _ := p.store.Limit(p.id); limit != FreeSeats {
		t.Fatalf("after both refunds: %d", limit)
	}
}

func newPosterIn(t *testing.T, store *Store) *poster {
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	raw := StoryID(pub)
	id, err := store.Create(pub, ed25519.Sign(priv, Statement("sm-story-create-v1", raw, pub)), "")
	if err != nil {
		t.Fatal(err)
	}
	return &poster{t: t, store: store, priv: priv, pub: pub, id: id, raw: raw}
}

func TestOneFreeStoryPerAccount(t *testing.T) {
	store, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	account := store.AccountHash("2000000123456789")
	make1 := func() (string, error) {
		pub, priv, _ := ed25519.GenerateKey(rand.Reader)
		return store.Create(pub, ed25519.Sign(priv, Statement("sm-story-create-v1", StoryID(pub), pub)), account)
	}
	if _, err := make1(); err != nil {
		t.Fatal(err)
	}
	if _, err := make1(); !errors.Is(err, ErrAccount) {
		t.Fatalf("second story: %v", err)
	}
	if account == "2000000123456789" || len(account) != 64 {
		t.Fatal("the account id must be kept only as a keyed hash")
	}
	data, _ := os.ReadFile(filepath.Join(store.root, "accounts.json"))
	if string(data) == "" || containsString(string(data), "2000000123456789") {
		t.Fatal("the raw account id was written")
	}
}

func containsString(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func TestCreateChecksTheKeyAndSignature(t *testing.T) {
	store, _ := OpenStore(t.TempDir())
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	if _, err := store.Create(pub, ed25519.Sign(priv, Statement("sm-story-create-v1", random(16), pub)), ""); !errors.Is(err, ErrSignature) {
		t.Fatalf("a signature for another id: %v", err)
	}
	if _, err := store.Create(pub[:31], nil, ""); !errors.Is(err, ErrInvalid) {
		t.Fatalf("short key: %v", err)
	}
	if _, err := store.Fetch("not-an-id", random(16), random(32), nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("bad id: %v", err)
	}
}

func TestAnIdleStoryEndsAndCannotBeMadeAgain(t *testing.T) {
	p := newPoster(t)
	p.clock.t = p.clock.t.Add(IdleHours * time.Hour)
	if err := p.store.Sweep(); err != nil {
		t.Fatal(err)
	}
	if _, err := p.store.Limit(p.id); !errors.Is(err, ErrGone) {
		t.Fatalf("after idling: %v", err)
	}
	if _, err := p.store.Create(p.pub, p.sign(Statement("sm-story-create-v1", p.raw, p.pub)), ""); !errors.Is(err, ErrGone) {
		t.Fatalf("made again: %v", err)
	}
	data, _ := os.ReadFile(filepath.Join(p.store.root, p.id, "meta.json"))
	if containsString(string(data), base64.StdEncoding.EncodeToString(p.pub)) {
		t.Fatalf("an ended story kept more than its mark: %s", data)
	}
}

func TestNothingOnDiskHoldsANoteInTheClearOrAnAddress(t *testing.T) {
	p := newPoster(t)
	_, _, err := p.join()
	if err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(filepath.Join(p.store.root, p.id, "meta.json"))
	for _, word := range []string{"ip", "addr", "name", "device"} {
		if containsString(string(data), `"`+word) {
			t.Fatalf("meta.json has a %q field", word)
		}
	}
}
