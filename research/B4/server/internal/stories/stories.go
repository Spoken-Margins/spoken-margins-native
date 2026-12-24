// Package stories stores private stories (#851, docs/design/story-protocol.md): a box of sealed items that
// only the seats a poster let in can fetch, for 24 hours each.
//
// The server holds sealed bytes, public keys, hashes and counts. It never holds a key, a name or a Margin.
// Every change only the poster may make (an invite, a seat, a key set, an item, a removal) carries the
// poster's Ed25519 signature over the statement the server rebuilds itself, so the server cannot add a
// follower. The store enforces each story's seat limit, counts body fetches per seat per item, and rotates
// a seat's pass on every fetch, locking a seat two devices are using.
//
// Times are hours (Unix seconds / 3600). No network address, install identity or name is written.
package stories

import (
	"bytes"
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"spokenmargins.dev/bridge/internal/links"
)

const (
	IDBytes  = 16
	KeyBytes = 32

	// FreeSeats is every story's limit before an unlock (owner, 2026-12-11).
	FreeSeats = 5
	// DefaultFetchesPerItem is how many times one seat may fetch one item's body.
	DefaultFetchesPerItem = 3
	// ItemHours is how long an item, its fetch counts and a key set are kept.
	ItemHours = 24
	// AskHours is how long a join waits for Allow or Decline. An invite may not be dated further ahead.
	AskHours = 24
	// IdleHours ends a story with no item and no fetch for 90 days.
	IdleHours = 90 * 24
	// ReadWindowMinutes is how far a poster's signed read may be from the server's clock.
	ReadWindowMinutes = 10

	MaxItemBytes    = links.MaxPacketBytes
	MaxWrappedBytes = 8 + 12 + KeyBytes + 16
	MaxNoteBytes    = 2 << 10
	MaxCopyBytes    = 32 + KeyBytes + 16
	MaxOpenInvites  = 20
	// passTagBytes is the MAC part of a server-made pass: u64be(n) ‖ tag.
	passTagBytes = KeyBytes - 8
)

var (
	ErrNotFound  = errors.New("stories: not found")
	ErrInvalid   = errors.New("stories: invalid request")
	ErrSignature = errors.New("stories: signature does not verify")
	ErrFull      = errors.New("stories: story is full")
	ErrSpent     = errors.New("stories: invite already used")
	ErrExpired   = errors.New("stories: expired")
	ErrLocked    = errors.New("stories: seat locked")
	ErrStale     = errors.New("stories: epoch out of order")
	ErrFetched   = errors.New("stories: fetch limit reached")
	ErrAccount   = errors.New("stories: this account already has a story")
	ErrUsedTx    = errors.New("stories: transaction already used")
	ErrExists    = errors.New("stories: story exists with another key")
	ErrGone      = errors.New("stories: gone")
)

// Statement is the signed bytes of docs/design/story-protocol.md section 3.
func Statement(label string, fields ...[]byte) []byte {
	out := append([]byte(label), 0)
	var n [4]byte
	for _, f := range fields {
		binary.BigEndian.PutUint32(n[:], uint32(len(f)))
		out = append(out, n[:]...)
		out = append(out, f...)
	}
	return out
}

func u64(v uint64) []byte {
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], v)
	return b[:]
}

func h(b []byte) []byte {
	s := sha256.Sum256(b)
	return s[:]
}

// StoryID is the first 16 bytes of SHA-256("sm-story-id-v1" ‖ poster public key).
func StoryID(posterKey []byte) []byte {
	return h(append([]byte("sm-story-id-v1"), posterKey...))[:IDBytes]
}

// Copy is one seat's sealed story key.
type Copy struct {
	Seat []byte `json:"seat"`
	Data []byte `json:"data"`
}

// KeysStatement sorts the copies by seat id, so the phone and the server build the same bytes.
func KeysStatement(id []byte, epoch uint64, copies []Copy) []byte {
	sorted := append([]Copy(nil), copies...)
	sort.Slice(sorted, func(i, j int) bool { return bytes.Compare(sorted[i].Seat, sorted[j].Seat) < 0 })
	fields := [][]byte{id, u64(epoch)}
	for _, c := range sorted {
		fields = append(fields, c.Seat, c.Data)
	}
	return Statement("sm-story-keys-v1", fields...)
}

func ItemStatement(id, item []byte, epoch uint64, wrapped, body []byte) []byte {
	return Statement("sm-story-item-v1", id, item, u64(epoch), h(wrapped), h(body))
}

type ask struct {
	FollowerKey []byte `json:"followerKey"`
	PassHash    []byte `json:"passHash"`
	Note        []byte `json:"note"`
	Hour        int64  `json:"hour"`
}

type invite struct {
	ProofHash  []byte `json:"proofHash"`
	ExpiryHour int64  `json:"expiryHour"`
	Ask        *ask   `json:"ask,omitempty"`
	// Spent marks an invite allowed or declined. It is kept until its expiry hour, so a replayed invite
	// statement cannot open it again; after that hour AddInvite refuses the statement anyway.
	Spent bool `json:"spent,omitempty"`
}

type seat struct {
	FollowerKey []byte `json:"followerKey"`
	Pass        []byte `json:"pass"`
	Prev        []byte `json:"prev,omitempty"`
	PrevRetried bool   `json:"prevRetried,omitempty"`
	JoinPass    []byte `json:"joinPass"`
	Minted      uint64 `json:"minted,omitempty"`
	Locked      bool   `json:"locked,omitempty"`
}

// KeySet is one epoch's copies with the poster's signature over all of them.
type KeySet struct {
	Epoch     uint64 `json:"epoch"`
	Hour      int64  `json:"hour"`
	Copies    []Copy `json:"copies"`
	Signature []byte `json:"signature"`
}

type item struct {
	Epoch     uint64         `json:"epoch"`
	Hour      int64          `json:"hour"`
	Wrapped   []byte         `json:"wrapped"`
	BodyHash  []byte         `json:"bodyHash"`
	Signature []byte         `json:"signature"`
	Fetches   map[string]int `json:"fetches,omitempty"`
}

type unlock struct {
	TxHash  string `json:"tx"`
	Limit   int    `json:"limit"`
	Revoked bool   `json:"revoked,omitempty"`
}

type meta struct {
	PosterKey []byte             `json:"posterKey"`
	Account   string             `json:"account,omitempty"`
	Unlocks   []unlock           `json:"unlocks,omitempty"`
	Epoch     uint64             `json:"epoch"`
	Invites   map[string]*invite `json:"invites"`
	Seats     map[string]*seat   `json:"seats"`
	KeySets   []KeySet           `json:"keySets,omitempty"`
	Items     map[string]*item   `json:"items"`
	LastHour  int64              `json:"lastHour"`
	Gone      bool               `json:"gone,omitempty"`
}

func (m *meta) limit() int {
	limit := FreeSeats
	for _, u := range m.Unlocks {
		if !u.Revoked && u.Limit > limit {
			limit = u.Limit
		}
	}
	return limit
}

func (m *meta) asks(nowHour int64) int {
	n := 0
	for _, inv := range m.Invites {
		if !inv.Spent && inv.Ask != nil && nowHour < inv.Ask.Hour+AskHours {
			n++
		}
	}
	return n
}

// Store keeps stories on disk, one meta.json per story and one file per item body.
type Store struct {
	root           string
	mu             sync.Mutex
	Now            func() time.Time
	FetchesPerItem int
	accountKey     []byte
}

// OpenStore opens or makes the store at root, with the HMAC key for account hashes made once.
func OpenStore(root string) (*Store, error) {
	if err := os.MkdirAll(root, 0o700); err != nil {
		return nil, err
	}
	keyPath := filepath.Join(root, "server.key")
	key, err := os.ReadFile(keyPath)
	if errors.Is(err, os.ErrNotExist) {
		key = make([]byte, 32)
		if _, err := rand.Read(key); err != nil {
			return nil, err
		}
		if err := os.WriteFile(keyPath, key, 0o600); err != nil {
			return nil, err
		}
	} else if err != nil {
		return nil, err
	}
	if len(key) != 32 {
		return nil, errors.New("stories: server.key is not 32 bytes")
	}
	return &Store{root: root, Now: time.Now, FetchesPerItem: DefaultFetchesPerItem, accountKey: key}, nil
}

func (s *Store) hour() int64 { return s.Now().Unix() / 3600 }

// AccountHash is the keyed hash kept in place of Apple's appTransactionId, so the raw id is never written.
func (s *Store) AccountHash(appTransactionID string) string {
	m := hmac.New(sha256.New, s.accountKey)
	m.Write([]byte("sm-story-account-v1"))
	m.Write([]byte(appTransactionID))
	return hex.EncodeToString(m.Sum(nil))
}

func validID(id string) bool {
	if len(id) != 2*IDBytes {
		return false
	}
	_, err := hex.DecodeString(id)
	return err == nil && id == lowerHex(id)
}

func lowerHex(s string) string {
	b, _ := hex.DecodeString(s)
	return hex.EncodeToString(b)
}

func (s *Store) dir(id string) string { return filepath.Join(s.root, id) }

func (s *Store) load(id string) (*meta, error) {
	if !validID(id) {
		return nil, ErrNotFound
	}
	data, err := os.ReadFile(filepath.Join(s.dir(id), "meta.json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, ErrNotFound
	} else if err != nil {
		return nil, err
	}
	var m meta
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, err
	}
	if m.Invites == nil {
		m.Invites = map[string]*invite{}
	}
	if m.Seats == nil {
		m.Seats = map[string]*seat{}
	}
	if m.Items == nil {
		m.Items = map[string]*item{}
	}
	return &m, nil
}

func (s *Store) live(id string) (*meta, error) {
	m, err := s.load(id)
	if err != nil {
		return nil, err
	}
	if m.Gone {
		return nil, ErrGone
	}
	s.expire(id, m)
	return m, nil
}

func writeFile(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (s *Store) save(id string, m *meta) error {
	data, err := json.Marshal(m)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Join(s.dir(id), "items"), 0o700); err != nil {
		return err
	}
	return writeFile(filepath.Join(s.dir(id), "meta.json"), data)
}

func (s *Store) verify(m *meta, statement, sig []byte) error {
	if len(m.PosterKey) != ed25519.PublicKeySize || !ed25519.Verify(m.PosterKey, statement, sig) {
		return ErrSignature
	}
	return nil
}

func rawID(id string) []byte {
	b, _ := hex.DecodeString(id)
	return b
}

// expire drops what has run out: items and key sets past 24 hours (the newest key set stays, so a follower can
// still open the next item), asks past 24 hours, and invites past their hour with no ask waiting.
func (s *Store) expire(id string, m *meta) {
	now := s.hour()
	for itemID, it := range m.Items {
		if now >= it.Hour+ItemHours {
			delete(m.Items, itemID)
			_ = os.Remove(filepath.Join(s.dir(id), "items", itemID))
		}
	}
	kept := m.KeySets[:0]
	for i, ks := range m.KeySets {
		if i == len(m.KeySets)-1 || now < ks.Hour+ItemHours {
			kept = append(kept, ks)
		}
	}
	m.KeySets = kept
	for inviteID, inv := range m.Invites {
		if inv.Ask != nil && now >= inv.Ask.Hour+AskHours && now >= inv.ExpiryHour {
			delete(m.Invites, inviteID)
		} else if inv.Ask != nil && now >= inv.Ask.Hour+AskHours {
			inv.Spent, inv.Ask = true, nil
		} else if inv.Ask == nil && now >= inv.ExpiryHour {
			delete(m.Invites, inviteID)
		}
	}
}

// Create makes a story for posterKey. accountHash, when set, is the keyed hash of Apple's appTransactionId:
// one free story per account. Creating the same story again with the same key is not an error.
func (s *Store) Create(posterKey, sig []byte, accountHash string) (string, error) {
	if len(posterKey) != ed25519.PublicKeySize {
		return "", ErrInvalid
	}
	raw := StoryID(posterKey)
	id := hex.EncodeToString(raw)
	if !ed25519.Verify(posterKey, Statement("sm-story-create-v1", raw, posterKey), sig) {
		return "", ErrSignature
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if m, err := s.load(id); err == nil {
		if m.Gone {
			return "", ErrGone
		}
		if !bytes.Equal(m.PosterKey, posterKey) {
			return "", ErrExists
		}
		return id, nil
	} else if !errors.Is(err, ErrNotFound) {
		return "", err
	}
	accounts, err := s.readIndex("accounts.json")
	if err != nil {
		return "", err
	}
	if accountHash != "" {
		if other, ok := accounts[accountHash]; ok && other != id {
			if om, err := s.load(other); err == nil && !om.Gone {
				return "", ErrAccount
			}
		}
	}
	m := &meta{PosterKey: posterKey, Account: accountHash, LastHour: s.hour(),
		Invites: map[string]*invite{}, Seats: map[string]*seat{}, Items: map[string]*item{}}
	if err := s.save(id, m); err != nil {
		return "", err
	}
	if accountHash != "" {
		accounts[accountHash] = id
		if err := s.writeIndex("accounts.json", accounts); err != nil {
			return "", err
		}
	}
	return id, nil
}

func (s *Store) readIndex(name string) (map[string]string, error) {
	out := map[string]string{}
	data, err := os.ReadFile(filepath.Join(s.root, name))
	if errors.Is(err, os.ErrNotExist) {
		return out, nil
	} else if err != nil {
		return nil, err
	}
	return out, json.Unmarshal(data, &out)
}

func (s *Store) writeIndex(name string, index map[string]string) error {
	data, err := json.Marshal(index)
	if err != nil {
		return err
	}
	return writeFile(filepath.Join(s.root, name), data)
}

// AddInvite records an invite the poster signed. It may be dated at most 24 hours ahead.
func (s *Store) AddInvite(id string, inviteID, proofHash []byte, expiryHour int64, sig []byte) error {
	if len(inviteID) != IDBytes || len(proofHash) != KeyBytes {
		return ErrInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	if err := s.verify(m, Statement("sm-story-invite-v1", rawID(id), inviteID, proofHash, u64(uint64(expiryHour))), sig); err != nil {
		return err
	}
	now := s.hour()
	if expiryHour <= now || expiryHour > now+AskHours {
		return ErrInvalid
	}
	key := hex.EncodeToString(inviteID)
	if old, ok := m.Invites[key]; ok {
		if bytes.Equal(old.ProofHash, proofHash) {
			return nil
		}
		return ErrSpent
	}
	open := 0
	for _, inv := range m.Invites {
		if !inv.Spent {
			open++
		}
	}
	if open >= MaxOpenInvites {
		return ErrFull
	}
	m.Invites[key] = &invite{ProofHash: proofHash, ExpiryHour: expiryHour}
	return s.save(id, m)
}

// Join records one ask on an invite: the follower's public key, the hash of their first pass and their sealed
// note. An invite takes one ask, once. A story whose seats and waiting asks have reached its limit takes none.
func (s *Store) Join(id string, inviteID, proof, followerKey, passHash, note []byte) error {
	if len(inviteID) != IDBytes || len(proof) != KeyBytes || len(followerKey) != KeyBytes ||
		len(passHash) != KeyBytes || len(note) == 0 || len(note) > MaxNoteBytes {
		return ErrInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	inv, ok := m.Invites[hex.EncodeToString(inviteID)]
	if !ok || !hmac.Equal(inv.ProofHash, h(proof)) {
		return ErrNotFound
	}
	if inv.Spent || inv.Ask != nil {
		return ErrSpent
	}
	now := s.hour()
	if len(m.Seats)+m.asks(now) >= m.limit() {
		return ErrFull
	}
	inv.Ask = &ask{FollowerKey: followerKey, PassHash: passHash, Note: note, Hour: now}
	return s.save(id, m)
}

// Ask is one waiting join, as the poster's phone reads it.
type Ask struct {
	Invite      []byte `json:"invite"`
	FollowerKey []byte `json:"followerKey"`
	Note        []byte `json:"note"`
	Hour        int64  `json:"hour"`
}

// SeatView is one seat as the poster's phone reads it.
type SeatView struct {
	Seat        []byte `json:"seat"`
	FollowerKey []byte `json:"followerKey"`
	Locked      bool   `json:"locked"`
}

// Requests is what a poster's signed read answers.
type Requests struct {
	Asks  []Ask      `json:"asks"`
	Seats []SeatView `json:"seats"`
	Limit int        `json:"limit"`
	Epoch uint64     `json:"epoch"`
}

// Read answers the poster's signed read, accepted within 10 minutes of the server's clock.
func (s *Store) Read(id string, unixMinute uint64, sig []byte) (Requests, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return Requests{}, err
	}
	if err := s.verify(m, Statement("sm-story-read-v1", rawID(id), u64(unixMinute)), sig); err != nil {
		return Requests{}, err
	}
	nowMinute := s.Now().Unix() / 60
	if d := int64(unixMinute) - nowMinute; d > ReadWindowMinutes || d < -ReadWindowMinutes {
		return Requests{}, ErrExpired
	}
	out := Requests{Asks: []Ask{}, Seats: []SeatView{}, Limit: m.limit(), Epoch: m.Epoch}
	for _, key := range sortedKeys(m.Invites) {
		if a := m.Invites[key].Ask; a != nil {
			out.Asks = append(out.Asks, Ask{Invite: rawID(key), FollowerKey: a.FollowerKey, Note: a.Note, Hour: a.Hour})
		}
	}
	for _, key := range sortedKeys(m.Seats) {
		st := m.Seats[key]
		out.Seats = append(out.Seats, SeatView{Seat: rawID(key), FollowerKey: st.FollowerKey, Locked: st.Locked})
	}
	return out, s.save(id, m)
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// Allow makes a seat from an invite's ask, as the poster signed it. The seat takes the ask's pass hash and the
// invite is spent.
func (s *Store) Allow(id string, seatID, inviteID, followerKey, sig []byte) error {
	if len(seatID) != IDBytes || len(inviteID) != IDBytes || len(followerKey) != KeyBytes {
		return ErrInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	if err := s.verify(m, Statement("sm-story-seat-v1", rawID(id), seatID, inviteID, followerKey), sig); err != nil {
		return err
	}
	inviteKey := hex.EncodeToString(inviteID)
	inv, ok := m.Invites[inviteKey]
	if !ok || inv.Spent || inv.Ask == nil || !bytes.Equal(inv.Ask.FollowerKey, followerKey) {
		return ErrNotFound
	}
	seatKey := hex.EncodeToString(seatID)
	if _, taken := m.Seats[seatKey]; taken {
		return ErrInvalid
	}
	if len(m.Seats) >= m.limit() {
		return ErrFull
	}
	m.Seats[seatKey] = &seat{FollowerKey: followerKey, Pass: inv.Ask.PassHash, JoinPass: inv.Ask.PassHash}
	inv.Spent, inv.Ask = true, nil
	return s.save(id, m)
}

// Decline drops an invite and any ask on it.
func (s *Store) Decline(id string, inviteID, sig []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	if err := s.verify(m, Statement("sm-story-decline-v1", rawID(id), inviteID), sig); err != nil {
		return err
	}
	if inv, ok := m.Invites[hex.EncodeToString(inviteID)]; ok {
		inv.Spent, inv.Ask = true, nil
	}
	return s.save(id, m)
}

// PutKeys stores a key set: a higher epoch, copies only for current seats. Seats are already held to the limit
// when they are made, so a key set is not capped again: a refund that lowers the limit must not stop the
// poster sealing new items for the followers they already have (story-protocol.md section 5).
func (s *Store) PutKeys(id string, epoch uint64, copies []Copy, sig []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	if err := s.verify(m, KeysStatement(rawID(id), epoch, copies), sig); err != nil {
		return err
	}
	if epoch <= m.Epoch {
		return ErrStale
	}
	seen := map[string]bool{}
	for _, c := range copies {
		key := hex.EncodeToString(c.Seat)
		if len(c.Seat) != IDBytes || len(c.Data) == 0 || len(c.Data) > MaxCopyBytes || seen[key] {
			return ErrInvalid
		}
		if _, ok := m.Seats[key]; !ok {
			return ErrNotFound
		}
		seen[key] = true
	}
	m.Epoch = epoch
	m.KeySets = append(m.KeySets, KeySet{Epoch: epoch, Hour: s.hour(), Copies: copies, Signature: sig})
	return s.save(id, m)
}

// PutItem stores an item posted at the current epoch.
func (s *Store) PutItem(id string, itemID []byte, epoch uint64, wrapped, body, sig []byte) error {
	if len(itemID) != IDBytes || len(wrapped) == 0 || len(wrapped) > MaxWrappedBytes || len(body) == 0 {
		return ErrInvalid
	}
	if len(body) > MaxItemBytes {
		return ErrInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	if err := s.verify(m, ItemStatement(rawID(id), itemID, epoch, wrapped, body), sig); err != nil {
		return err
	}
	if epoch != m.Epoch || m.Epoch == 0 {
		return ErrStale
	}
	key := hex.EncodeToString(itemID)
	if _, ok := m.Items[key]; ok {
		return ErrInvalid
	}
	if err := os.MkdirAll(filepath.Join(s.dir(id), "items"), 0o700); err != nil {
		return err
	}
	if err := writeFile(filepath.Join(s.dir(id), "items", key), body); err != nil {
		return err
	}
	now := s.hour()
	m.Items[key] = &item{Epoch: epoch, Hour: now, Wrapped: wrapped, BodyHash: h(body), Signature: sig}
	m.LastHour = now
	return s.save(id, m)
}

// Remove deletes a seat and its pass, and its copies in stored key sets. The poster's phone then uploads a key
// set at a higher epoch without it, so later items are sealed under a key the removed follower never gets.
func (s *Store) Remove(id string, seatID, sig []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	if err := s.verify(m, Statement("sm-story-remove-v1", rawID(id), seatID), sig); err != nil {
		return err
	}
	key := hex.EncodeToString(seatID)
	// The removed seat's copies stay in the old key sets: the poster signed each set whole, and cutting one
	// copy would break that signature for every follower still seated. The removed seat cannot fetch them.
	delete(m.Seats, key)
	for _, it := range m.Items {
		delete(it.Fetches, key)
	}
	return s.save(id, m)
}

// ItemView is one item in a fetch's answer.
type ItemView struct {
	Item      []byte `json:"item"`
	Epoch     uint64 `json:"epoch"`
	Hour      int64  `json:"hour"`
	Wrapped   []byte `json:"wrapped"`
	BodyHash  []byte `json:"bodyHash"`
	Signature []byte `json:"signature"`
}

// Fetched is a fetch's answer. KeySets are whole, so the follower can check the poster's signature over them;
// only the copy for its own seat opens for it.
type Fetched struct {
	Pass      []byte            `json:"pass"`
	PosterKey []byte            `json:"posterKey"`
	KeySets   []KeySet          `json:"keySets"`
	Items     []ItemView        `json:"items"`
	Bodies    map[string][]byte `json:"bodies"`
	Refused   []string          `json:"refused"`
}

// Fetch checks a seat's pass, rotates it, and answers the seat's key sets, the item list and the bodies asked
// for, each body at most FetchesPerItem times per seat. See story-protocol.md section 6 for the pass rules.
func (s *Store) Fetch(id string, seatID, pass []byte, want [][]byte) (Fetched, error) {
	if len(seatID) != IDBytes || len(pass) != KeyBytes {
		return Fetched{}, ErrNotFound
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return Fetched{}, err
	}
	seatKey := hex.EncodeToString(seatID)
	st, ok := m.Seats[seatKey]
	if !ok {
		return Fetched{}, ErrNotFound
	}
	if st.Locked {
		return Fetched{}, ErrLocked
	}
	presented := h(pass)
	switch {
	case hmac.Equal(presented, st.Pass):
		st.Prev, st.PrevRetried = st.Pass, false
	case st.Prev != nil && !st.PrevRetried && hmac.Equal(presented, st.Prev):
		st.PrevRetried = true
	case (st.Prev != nil && hmac.Equal(presented, st.Prev)) || hmac.Equal(presented, st.JoinPass) ||
		s.mintedFor(id, seatID, pass, st.Minted):
		st.Locked = true
		if err := s.save(id, m); err != nil {
			return Fetched{}, err
		}
		return Fetched{}, ErrLocked
	default:
		return Fetched{}, ErrNotFound
	}
	st.Minted++
	next := s.mintPass(id, seatID, st.Minted)
	st.Pass = h(next)

	out := Fetched{Pass: next, PosterKey: m.PosterKey, KeySets: []KeySet{}, Items: []ItemView{}, Bodies: map[string][]byte{}, Refused: []string{}}
	for _, ks := range m.KeySets {
		for _, c := range ks.Copies {
			if bytes.Equal(c.Seat, seatID) {
				out.KeySets = append(out.KeySets, ks)
				break
			}
		}
	}
	for _, key := range sortedKeys(m.Items) {
		it := m.Items[key]
		out.Items = append(out.Items, ItemView{Item: rawID(key), Epoch: it.Epoch, Hour: it.Hour, Wrapped: it.Wrapped, BodyHash: it.BodyHash, Signature: it.Signature})
	}
	for _, w := range want {
		key := hex.EncodeToString(w)
		it, ok := m.Items[key]
		if !ok {
			continue
		}
		if it.Fetches[seatKey] >= s.FetchesPerItem {
			out.Refused = append(out.Refused, key)
			continue
		}
		body, err := os.ReadFile(filepath.Join(s.dir(id), "items", key))
		if err != nil {
			continue
		}
		if it.Fetches == nil {
			it.Fetches = map[string]int{}
		}
		it.Fetches[seatKey]++
		out.Bodies[key] = body
	}
	m.LastHour = s.hour()
	return out, s.save(id, m)
}

// mintPass makes a seat's nth pass: u64be(n) ‖ HMAC(server key, story ‖ seat ‖ n). Because every pass the
// server ever gave a seat can be recognised from its key, a replaced pass locks the seat however many fetches
// later it comes back, and the server keeps no list of old passes (story-protocol.md section 6).
func (s *Store) mintPass(id string, seatID []byte, n uint64) []byte {
	return append(u64(n), s.passTag(id, seatID, n)...)
}

func (s *Store) passTag(id string, seatID []byte, n uint64) []byte {
	m := hmac.New(sha256.New, s.accountKey)
	m.Write([]byte("sm-story-pass-v1"))
	m.Write(rawID(id))
	m.Write(seatID)
	m.Write(u64(n))
	return m.Sum(nil)[:passTagBytes]
}

// mintedFor says whether pass is one this server made for this seat, at or before the latest it made. The
// caller has already ruled out the current and previous pass, so a true answer means a replaced pass.
func (s *Store) mintedFor(id string, seatID, pass []byte, latest uint64) bool {
	if len(pass) != KeyBytes {
		return false
	}
	n := binary.BigEndian.Uint64(pass[:8])
	if n == 0 || n > latest {
		return false
	}
	return hmac.Equal(pass[8:], s.passTag(id, seatID, n))
}

// Unlock raises a story's limit for a transaction the caller has verified with Apple. A transaction raises one
// story once.
func (s *Store) Unlock(id string, txHash string, limit int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return err
	}
	txs, err := s.readIndex("transactions.json")
	if err != nil {
		return err
	}
	if _, used := txs[txHash]; used {
		return ErrUsedTx
	}
	m.Unlocks = append(m.Unlocks, unlock{TxHash: txHash, Limit: limit})
	if err := s.save(id, m); err != nil {
		return err
	}
	txs[txHash] = id
	return s.writeIndex("transactions.json", txs)
}

// Revoke drops a refunded or revoked transaction's unlock, so the story falls back to the limit it had before.
// Seats already made stay; only new ones are refused. An unknown transaction is not an error.
func (s *Store) Revoke(txHash string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	txs, err := s.readIndex("transactions.json")
	if err != nil {
		return err
	}
	id, ok := txs[txHash]
	if !ok {
		return nil
	}
	m, err := s.load(id)
	if err != nil {
		return nil
	}
	for i := range m.Unlocks {
		if m.Unlocks[i].TxHash == txHash {
			m.Unlocks[i].Revoked = true
		}
	}
	return s.save(id, m)
}

// TransactionHash is the keyed hash kept in place of an Apple transaction id. Apple's ids are short numbers, so
// an unkeyed hash could be reversed by trying them all.
func (s *Store) TransactionHash(transactionID string) string {
	m := hmac.New(sha256.New, s.accountKey)
	m.Write([]byte("sm-story-tx-v1"))
	m.Write([]byte(transactionID))
	return hex.EncodeToString(m.Sum(nil))
}

// Limit is a story's current seat limit.
func (s *Store) Limit(id string) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.live(id)
	if err != nil {
		return 0, err
	}
	return m.limit(), nil
}

// Sweep drops expired items, asks and invites everywhere, and ends stories idle for 90 days, keeping only a
// meta.json marked gone so the id cannot be made again.
func (s *Store) Sweep() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	entries, err := os.ReadDir(s.root)
	if err != nil {
		return err
	}
	now := s.hour()
	for _, e := range entries {
		if !e.IsDir() || !validID(e.Name()) {
			continue
		}
		m, err := s.load(e.Name())
		if err != nil || m.Gone {
			continue
		}
		s.expire(e.Name(), m)
		if now >= m.LastHour+IdleHours {
			_ = os.RemoveAll(filepath.Join(s.dir(e.Name()), "items"))
			m = &meta{Gone: true, LastHour: m.LastHour}
		}
		if err := s.save(e.Name(), m); err != nil {
			return err
		}
	}
	return nil
}
