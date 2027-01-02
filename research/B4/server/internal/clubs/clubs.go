// Package clubs stores club mailboxes: a box of sealed packets that every member of a club can read
// and add to (#1799, docs/design/club-mailbox.md).
//
// The server holds the box and never the key. A club's key K is made on the creator's phone and
// travels only in the invite link's # part. The phone derives four values from it: the club id, a
// read proof, a post proof and a sealing key. The server is given the id and the SHA-256 of the two
// proofs when the club is made, so it can tell a member from a stranger without knowing K, and it
// stores each post's bytes exactly as they came. It never decodes, reorders or merges them.
//
// On disk, for each club, and nothing else:
//
//	<id>/meta.json   the two proof hashes, the days it was made and last used, and an optional state
//	<id>/header      the sealed header (item 0 of the box: the club's name, sealed)
//	<id>/posts/<n>   the sealed posts, numbered from 1 with no gaps
//	<id>/disabled/<n> a post a report disabled: its bytes, kept until the club ends so a hold can still
//	                 be made by hand. Its place in posts/ is an empty file, so numbers keep their gaps closed.
//	<id>/reported-link, reported-link-2 .. 5
//	                 only after an abuse-material report the hold cap refused: the reported invite link, parked
//	                 for the owner's hold by hand, gone when the club ends (see hold.go).
//
// Times are days, never instants: meta.json holds days and every file and folder time is set to
// midnight UTC, so neither the contents nor the file system say when in a day anyone posted or
// read. There is no member list, no name, no address and no install identity here.
//
// A club that expires or is taken down keeps only its meta.json, marked "gone", so its id cannot
// be made again and a member who still holds the proof is told it is gone. Anyone else, and anyone
// with a wrong or missing proof, is told "not found", the same as for an id that never existed.
package clubs

import (
	"bytes"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"sync"
	"time"

	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/settle"
	"spokenmargins.dev/bridge/internal/sweep"
)

const (
	// MaxPostBytes is the same as a share link's packet.
	MaxPostBytes = links.MaxPacketBytes
	// MaxHeaderBytes bounds the sealed header (a name and a label).
	MaxHeaderBytes = 16 << 10

	DefaultMaxPosts            = 200
	DefaultMaxClubBytes  int64 = 200 << 20
	DefaultMaxTotalBytes int64 = 5 << 30
	// DefaultMaxReplyTotalBytes is the reply boxes' own pool, so clubs and answers to share links can't
	// crowd each other out.
	DefaultMaxReplyTotalBytes int64 = 2 << 30

	// FirstPostDays is how long a club may stay empty. IdleDays is how long a club that has had a post
	// may go with no post and no read.
	FirstPostDays = 7
	IdleDays      = 90
	// DisabledDays is how long a club that was disabled (by a report or by the owner) keeps its content
	// for a hold by hand: 30 days from the day it was disabled, as a reported share link does.
	DisabledDays = 30

	dayFormat = "2006-01-02"

	// ProofHexLen and HashHexLen are the written length of a 32-byte proof and of its SHA-256.
	ProofHexLen = 64
	HashHexLen  = 64
)

var (
	// ErrNotFound answers an id that does not exist, a wrong or missing proof, and a bad id alike.
	ErrNotFound = errors.New("clubs: not found")
	// ErrGone answers only a request that carried a valid proof for a club that has ended or was disabled.
	ErrGone = errors.New("clubs: gone")
	// ErrConflict answers a create for an id that exists with other proof hashes.
	ErrConflict = errors.New("clubs: id in use")
	// ErrInvalid is a create whose id, hashes or header are malformed.
	ErrInvalid  = errors.New("clubs: invalid request")
	ErrTooLarge = errors.New("clubs: too large")
	ErrUnsealed = errors.New("clubs: not a sealed part")
	// ErrClubFull is the club's own cap (posts or bytes). ErrFull is the whole clubs folder's cap.
	ErrClubFull = errors.New("clubs: club full")
	ErrFull     = errors.New("clubs: full")
)

// Limits are the caps. Zero fields mean the defaults.
type Limits struct {
	MaxPosts      int
	MaxClubBytes  int64
	MaxTotalBytes int64
	// MaxReplyTotalBytes caps every reply box together (reply.go).
	MaxReplyTotalBytes int64
}

func (l Limits) posts() int {
	if l.MaxPosts <= 0 {
		return DefaultMaxPosts
	}
	return l.MaxPosts
}
func (l Limits) club() int64 {
	if l.MaxClubBytes <= 0 {
		return DefaultMaxClubBytes
	}
	return l.MaxClubBytes
}
func (l Limits) total() int64 {
	if l.MaxTotalBytes <= 0 {
		return DefaultMaxTotalBytes
	}
	return l.MaxTotalBytes
}
func (l Limits) replyTotal() int64 {
	if l.MaxReplyTotalBytes <= 0 {
		return DefaultMaxReplyTotalBytes
	}
	return l.MaxReplyTotalBytes
}

// Kind is which proof a request carries.
type Kind int

const (
	Read Kind = iota
	Post
)

type metadata struct {
	ReadHash      string `json:"readHash"`
	PostHash      string `json:"postHash"`
	CreatedDay    string `json:"createdDay"`
	LastActiveDay string `json:"lastActiveDay"`
	// State is "" for a live club, "disabled" while it is not served but its content stays, "gone" once
	// the content is deleted.
	State string `json:"state,omitempty"`
	// DisabledDay is the day State became "disabled", for the 30-day keep. Cleared when the club ends.
	DisabledDay string `json:"disabledDay,omitempty"`
	// Kind is "" for a club and "reply" for a reply box (reply.go, #4675). A reply box also keeps the id of
	// the share link it was made with (cleared when the box ends) and when that link stops taking answers.
	Kind       string `json:"kind,omitempty"`
	LinkID     string `json:"linkId,omitempty"`
	PostsUntil string `json:"postsUntil,omitempty"`
}

const (
	stateDisabled = "disabled"
	stateGone     = "gone"
	// stateClosed is a reply box its sender closed (reply.go): it takes no more posts, and its sender can
	// still read, and report what is in it, until the box ends.
	stateClosed = "closed"
)

// PostInfo is one row of a club's list.
type PostInfo struct {
	Seq  int   `json:"seq"`
	Size int64 `json:"size"`
}

type Store struct {
	dir    string
	Limits Limits
	// HoldLimits caps what the public report path may hold for a year (hold.go). Zero fields mean the
	// share-link defaults.
	HoldLimits links.HoldLimits
	mu         sync.Mutex
	// total is the bytes held in every live club, and replyTotal in every live reply box. They are counted
	// when the store opens and kept as posts arrive and clubs end, so a cap needs no walk.
	total, replyTotal int64
}

// OpenStore opens (and makes) the clubs folder and counts what it already holds.
func OpenStore(dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	s := &Store{dir: dir}
	unlock, err := settle.Lock(dir)
	if err != nil {
		return nil, err
	}
	err = settle.Recover(dir)
	unlock()
	if err != nil {
		return nil, err
	}
	s.recount()
	return s, nil
}

// ValidID reports whether id is 32 lowercase hex digits, the 16 bytes a phone derives from the key.
func ValidID(id string) bool { return lowerHex(id, 32) }

// ValidHash reports whether h is a written SHA-256.
func ValidHash(h string) bool { return lowerHex(h, HashHexLen) }

func lowerHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// HashProof is the SHA-256 the server stores for a proof, both written as lowercase hex. It is the
// function a phone applies to a proof when it makes a club.
func HashProof(proof string) (string, bool) {
	if !lowerHex(proof, ProofHexLen) {
		return "", false
	}
	raw, err := hex.DecodeString(proof)
	if err != nil {
		return "", false
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:]), true
}

func dayOf(t time.Time) time.Time {
	t = t.UTC()
	return time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, time.UTC)
}

func (s *Store) path(id string, rest ...string) string {
	return filepath.Join(append([]string{s.dir, id}, rest...)...)
}

func (s *Store) readMeta(id string) (metadata, error) {
	var m metadata
	if !ValidID(id) {
		return m, ErrNotFound
	}
	data, err := os.ReadFile(s.path(id, "meta.json"))
	if errors.Is(err, os.ErrNotExist) {
		return m, ErrNotFound
	}
	if err != nil {
		return m, err
	}
	return m, json.Unmarshal(data, &m)
}

// writeMeta replaces meta.json atomically and sets its time to midnight of day.
func (s *Store) writeMeta(id string, m metadata, day time.Time) error {
	dir := s.path(id)
	f, err := os.CreateTemp(dir, ".meta-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	data, _ := json.Marshal(m)
	_, err = f.Write(data)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err := os.Rename(f.Name(), s.path(id, "meta.json")); err != nil {
		return err
	}
	setTimes(day, s.path(id, "meta.json"), dir)
	return nil
}

func setTimes(day time.Time, paths ...string) {
	for _, p := range paths {
		os.Chtimes(p, day, day)
	}
}

// matches reports whether proof is the club's proof of the given kind. A well-formed proof does one
// SHA-256 and one constant-time comparison whether the club exists or not, so a wrong proof and an unknown
// club take the same time. A malformed proof skips the hash, but it does so for an existing club and an
// unknown id alike, so it says nothing about which ids are clubs.
func matches(m metadata, kind Kind, proof string) bool {
	got, ok := HashProof(proof)
	want := m.ReadHash
	if kind == Post {
		want = m.PostHash
	}
	if !ok {
		got = string(make([]byte, HashHexLen))
	}
	equal := subtle.ConstantTimeCompare([]byte(got), []byte(want)) == 1
	return ok && equal
}

var noClub = metadata{ReadHash: string(make([]byte, HashHexLen)), PostHash: string(make([]byte, HashHexLen))}

// access is the one gate every read and post goes through, with s.mu held. It answers ErrNotFound to
// anyone without the club's proof, and ErrGone only to someone who has it.
func (s *Store) access(id string, kind Kind, proof string, now time.Time) (metadata, error) {
	m, err := s.readMeta(id)
	if errors.Is(err, ErrNotFound) {
		matches(noClub, kind, proof)
		return m, ErrNotFound
	}
	if err != nil {
		return m, err
	}
	if !matches(m, kind, proof) {
		return m, ErrNotFound
	}
	if (m.State != "" && m.State != stateClosed) || s.expired(id, m, now) {
		return m, ErrGone
	}
	if kind == Post && !takesPosts(m, now) {
		return m, ErrGone
	}
	return m, nil
}

// expired is the lifetime rule: a club with no post seven days after it was made, or no post and no read
// for ninety days, has ended. Days, not instants.
func (s *Store) expired(id string, m metadata, now time.Time) bool {
	today := dayOf(now)
	if m.State == stateDisabled {
		// A disabled club keeps its content DisabledDays from the day it was disabled, whatever its idle or
		// first-post rules say, so the owner's hold by hand has the whole time. (A disabled club with no
		// readable day, made before the day was kept, falls back to the rules below.)
		if d, err := time.Parse(dayFormat, m.DisabledDay); err == nil {
			return !today.Before(d.AddDate(0, 0, DisabledDays))
		}
	}
	if m.Kind == kindReply {
		// A reply box lives as long as its link and seven days more, so its sender can still collect an
		// answer sent on the link's last day. A box nobody answers is normal: no first-post or idle rule.
		return !now.Before(readsUntil(m))
	}
	if last, err := time.Parse(dayFormat, m.LastActiveDay); err != nil || !today.Before(last.AddDate(0, 0, IdleDays)) {
		return true
	}
	created, err := time.Parse(dayFormat, m.CreatedDay)
	if err != nil {
		return true
	}
	if !today.Before(created.AddDate(0, 0, FirstPostDays)) {
		if _, _, count := s.posts(id); count == 0 {
			return true
		}
	}
	return false
}

// endable is expired for the sweep, which deletes. It fails closed: a day or a deadline it can't parse, or a
// posts folder it can't list, is an error the sweep counts and skips, never "expired". (A disabled club with
// no readable DisabledDay still falls back to the club rules, as expired says.)
func (s *Store) endable(id string, m metadata, now time.Time) (bool, error) {
	if m.Kind == kindReply {
		if _, err := time.Parse(time.RFC3339, m.PostsUntil); err != nil {
			return false, err
		}
		return s.expired(id, m, now), nil
	}
	if _, err := time.Parse(dayFormat, m.DisabledDay); m.State != stateDisabled || err != nil {
		for _, day := range []string{m.LastActiveDay, m.CreatedDay} {
			if _, err := time.Parse(dayFormat, day); err != nil {
				return false, err
			}
		}
		if _, err := os.ReadDir(s.path(id, "posts")); err != nil && !errors.Is(err, os.ErrNotExist) {
			return false, err
		}
	}
	return s.expired(id, m, now), nil
}

// posts lists the post files in order, with the highest number and the bytes they hold.
func (s *Store) posts(id string) (infos []PostInfo, bytesHeld int64, count int) {
	entries, err := os.ReadDir(s.path(id, "posts"))
	if err != nil {
		return nil, 0, 0
	}
	for _, e := range entries {
		n, err := strconv.Atoi(e.Name())
		if err != nil || n < 1 || strconv.Itoa(n) != e.Name() {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		infos = append(infos, PostInfo{Seq: n, Size: info.Size()})
		bytesHeld += info.Size()
	}
	sort.Slice(infos, func(i, j int) bool { return infos[i].Seq < infos[j].Seq })
	return infos, bytesHeld, len(infos)
}

// samePost finds a post of the box, live or disabled by a report, whose bytes are exactly packet. Every sealed post
// carries a fresh 12-byte nonce and a tag over it, so two posts are byte-equal only when one is a retry of the other:
// the nonce is the client-made id, and the server keeps nothing new to tell posts apart. Only files of the same size
// are read.
func (s *Store) samePost(id string, infos []PostInfo, packet []byte) (int, bool) {
	size := int64(len(packet))
	for _, info := range infos {
		if info.Size == size && s.fileIs(s.path(id, "posts", strconv.Itoa(info.Seq)), packet) {
			return info.Seq, true
		}
	}
	entries, err := os.ReadDir(s.path(id, "disabled"))
	if err != nil {
		return 0, false
	}
	for _, e := range entries {
		n, err := strconv.Atoi(e.Name())
		if err != nil || n < 1 || strconv.Itoa(n) != e.Name() {
			continue
		}
		if info, err := e.Info(); err == nil && info.Mode().IsRegular() && info.Size() == size && s.fileIs(s.path(id, "disabled", e.Name()), packet) {
			return n, true
		}
	}
	return 0, false
}

// fileIs reports whether the file at path holds exactly want.
func (s *Store) fileIs(path string, want []byte) bool {
	got, err := os.ReadFile(path)
	return err == nil && bytes.Equal(got, want)
}

// contentBytes is what a club's header and posts hold.
func (s *Store) contentBytes(id string) int64 {
	var n int64
	if info, err := os.Stat(s.path(id, "header")); err == nil {
		n += info.Size()
	}
	_, held, _ := s.posts(id)
	return n + held + s.disabledBytes(id)
}

// disabledBytes is what the disabled posts of a club still hold.
func (s *Store) disabledBytes(id string) int64 {
	entries, err := os.ReadDir(s.path(id, "disabled"))
	if err != nil {
		return 0
	}
	var n int64
	for _, e := range entries {
		if info, err := e.Info(); err == nil && info.Mode().IsRegular() {
			n += info.Size()
		}
	}
	return n
}

// touch records that the club was used today. Only the day is kept, and the file is written only when
// the day changes.
func (s *Store) touch(id string, m metadata, now time.Time) error {
	today := dayOf(now)
	if last, err := time.Parse(dayFormat, m.LastActiveDay); err == nil && !today.After(last) {
		return nil
	}
	m.LastActiveDay = today.Format(dayFormat)
	return s.writeMeta(id, m, today)
}

// Create makes a club from what the creator's phone sends: the id, the hashes of the two proofs and the
// sealed header. It reports whether it made one. A repeat with the same id and the same hashes is not an
// error and changes nothing, so a retry after a lost answer works; the same id with other hashes is
// ErrConflict. The id is 128 bits, so that answer tells a stranger nothing they could not guess.
func (s *Store) Create(id, readHash, postHash string, header []byte, now time.Time) (bool, error) {
	// The two proofs are different values; one hash for both would make a read proof a post proof.
	if !ValidID(id) || !ValidHash(readHash) || !ValidHash(postHash) || readHash == postHash || len(header) == 0 {
		return false, ErrInvalid
	}
	if len(header) > MaxHeaderBytes {
		return false, ErrTooLarge
	}
	if !links.Sealed(header, links.PartClubHeader) {
		return false, ErrUnsealed
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if m, err := s.readMeta(id); err == nil {
		if subtle.ConstantTimeCompare([]byte(m.ReadHash+m.PostHash), []byte(readHash+postHash)) != 1 || m.Kind != "" {
			return false, ErrConflict
		}
		if m.State != "" || s.expired(id, m, now) {
			return false, ErrGone
		}
		return false, nil
	} else if !errors.Is(err, ErrNotFound) {
		return false, err
	}
	if s.total+int64(len(header)) > s.Limits.total() {
		return false, ErrFull
	}
	tmp, err := os.MkdirTemp(s.dir, ".club-")
	if err != nil {
		return false, err
	}
	defer os.RemoveAll(tmp)
	if err := os.Mkdir(filepath.Join(tmp, "posts"), 0o700); err != nil {
		return false, err
	}
	day := dayOf(now)
	meta, _ := json.Marshal(metadata{ReadHash: readHash, PostHash: postHash, CreatedDay: day.Format(dayFormat), LastActiveDay: day.Format(dayFormat)})
	for name, data := range map[string][]byte{"meta.json": meta, "header": header} {
		if err := os.WriteFile(filepath.Join(tmp, name), data, 0o600); err != nil {
			return false, err
		}
	}
	setTimes(day, filepath.Join(tmp, "meta.json"), filepath.Join(tmp, "header"), filepath.Join(tmp, "posts"), tmp)
	if err := os.Rename(tmp, s.path(id)); err != nil {
		return false, err
	}
	// Making and moving the folder changed the clubs folder's own time; put it back to the day.
	setTimes(day, s.path(id), s.dir)
	s.total += int64(len(header))
	return true, nil
}

// Check says whether the proof opens the club now, without using it or reading anything. The server asks
// before it reads a request's body, so a stranger cannot make it buffer 20 MB.
func (s *Store) Check(id string, kind Kind, proof string, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, err := s.access(id, kind, proof, now)
	return err
}

// Post adds one sealed packet to the club and returns its number. Numbers start at 1 and have no gaps.
func (s *Store) Post(id, postProof string, packet []byte, now time.Time) (int, error) {
	seq, _, err := s.Add(id, postProof, packet, now)
	return seq, err
}

// Add is Post that also says whether the packet was stored: false when it repeats a post already held.
func (s *Store) Add(id, postProof string, packet []byte, now time.Time) (seq int, added bool, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.access(id, Post, postProof, now)
	if err != nil {
		return 0, false, err
	}
	if len(packet) == 0 {
		return 0, false, ErrUnsealed
	}
	maxPosts, maxBytes, maxPost := s.caps(m)
	if len(packet) > maxPost {
		return 0, false, ErrTooLarge
	}
	if !links.Sealed(packet, links.PartPacket) {
		return 0, false, ErrUnsealed
	}
	infos, held, count := s.posts(id)
	// A retry of a post the box already took (#6538): the page kept the sealed bytes after a send whose answer was
	// lost, so the same bytes mean the same post. Its number answers again, before any cap, and nothing is stored.
	if seq, ok := s.samePost(id, infos, packet); ok {
		s.touch(id, m, now) // as a post does; a failed day mark only means the club may expire a day early
		return seq, false, nil
	}
	size := int64(len(packet))
	if count >= maxPosts || held+s.disabledBytes(id)+size > maxBytes {
		return 0, false, ErrClubFull
	}
	pooled, limit := s.pool(m)
	if *pooled+size > limit {
		return 0, false, ErrFull
	}
	seq = 1
	if count > 0 {
		seq = infos[count-1].Seq + 1
	}
	f, err := os.CreateTemp(s.path(id), ".post-")
	if err != nil {
		return 0, false, err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(packet)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return 0, false, err
	}
	if err := os.Chmod(f.Name(), 0o600); err != nil {
		return 0, false, err
	}
	today := dayOf(now)
	dest := s.path(id, "posts", strconv.Itoa(seq))
	setTimes(today, f.Name())
	if err := os.Rename(f.Name(), dest); err != nil {
		return 0, false, err
	}
	setTimes(today, s.path(id, "posts"), s.path(id))
	*pooled += size
	if err := s.touch(id, m, now); err != nil {
		// The post is in. A failed day mark only means the club may expire a day early; the next
		// read or post marks it.
		return seq, true, nil
	}
	return seq, true, nil
}

// List is the posts after number `after`, in order. It counts as a read.
func (s *Store) List(id, readProof string, after int, now time.Time) ([]PostInfo, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.access(id, Read, readProof, now)
	if err != nil {
		return nil, err
	}
	s.touch(id, m, now)
	infos, _, _ := s.posts(id)
	out := []PostInfo{}
	for _, p := range infos {
		if p.Seq > after {
			out = append(out, p)
		}
	}
	return out, nil
}

// Item opens one item of the box for reading: number 0 is the sealed header, 1 and up are the posts. It
// opens a real file, so serving it does not buffer another 20 MB, and it counts as a read.
func (s *Store) Item(id, readProof string, seq int, now time.Time) (*os.File, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	m, err := s.access(id, Read, readProof, now)
	if err != nil {
		return nil, err
	}
	s.touch(id, m, now)
	name := s.path(id, "header")
	if seq == 0 && m.Kind == kindReply {
		// A reply box has no header.
		return nil, ErrNotFound
	}
	if seq > 0 {
		name = s.path(id, "posts", strconv.Itoa(seq))
	} else if seq < 0 {
		return nil, ErrNotFound
	}
	f, err := os.Open(name)
	if errors.Is(err, os.ErrNotExist) {
		return nil, ErrNotFound
	}
	return f, err
}

// Disable stops a club being served, for every request, and keeps its content for DisabledDays, so a hold
// can still be made by hand. A member with the proof is told it is gone.
func (s *Store) Disable(id string, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := settle.Lock(s.dir)
	if err != nil {
		return err
	}
	defer unlock()
	m, err := s.readMeta(id)
	if err != nil {
		return err
	}
	if m.State != "" && m.State != stateClosed {
		return nil
	}
	m.State = stateDisabled
	m.DisabledDay = dayOf(now).Format(dayFormat)
	return s.writeMeta(id, m, dayOf(now))
}

// Takedown ends a club at once: the tombstone is published before the content is deleted, so every
// later request is refused. It works from a separate command-line process too.
func (s *Store) Takedown(id string, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := settle.Lock(s.dir)
	if err != nil {
		return err
	}
	defer unlock()
	m, err := s.readMeta(id)
	if err != nil {
		return err
	}
	return s.endLocked(id, m, now)
}

func (s *Store) endLocked(id string, m metadata, now time.Time) error {
	if m.State != stateGone {
		// The bytes stop counting the moment the tombstone is published: that is also how a restart reads
		// the folder, so a failure below cannot leave the counter and the disk disagreeing for good.
		held := s.contentBytes(id)
		m.State = stateGone
		m.DisabledDay = ""
		// An ended reply box no longer says which link it came with, nor when that link ended.
		m.LinkID, m.PostsUntil = "", ""
		if err := s.writeMeta(id, m, dayOf(now)); err != nil {
			return err
		}
		pool, _ := s.pool(m)
		*pool = max(*pool-held, 0)
	}
	return s.removeContent(id, now)
}

// removeContent deletes a club's header and posts. It is also how Sweep finishes a takedown that was
// interrupted after its tombstone was written.
func (s *Store) removeContent(id string, now time.Time) error {
	if err := os.Remove(s.path(id, "header")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := os.RemoveAll(s.path(id, "posts")); err != nil {
		return err
	}
	if err := os.RemoveAll(s.path(id, "disabled")); err != nil {
		return err
	}
	for n := 1; n <= links.MaxReportedLinks; n++ {
		if err := os.Remove(s.path(id, reportedLinkName(n))); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	// Removing files changes the folder's own time; put it back to the day.
	setTimes(dayOf(now), s.path(id))
	return nil
}

// Sweep ends every club whose lifetime is over and clears what an interrupted write left behind. A club
// that is gone keeps its tombstone. A club it can't read or end is counted and skipped, never a reason to
// stop. It returns how many clubs it ended and, when it skipped any, a *sweep.Error.
func (s *Store) Sweep(now time.Time) (int, error) {
	var skips sweep.Skips
	// A record this run could not finish is already counted, and is not settled.
	stuck := map[string]bool{}
	n, err := s.sweepClubs(now, &skips, stuck)
	if err != nil {
		return 0, err
	}
	s.settleAll(now, &skips, stuck)
	return n, skips.Err()
}

// settleAll takes the time of day off every box's files (#7208), one box at a time so requests wait for no
// more than one.
func (s *Store) settleAll(now time.Time, skips *sweep.Skips, stuck map[string]bool) {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		skips.Add(err)
		return
	}
	for _, e := range entries {
		if ValidID(e.Name()) && !stuck[e.Name()] {
			skips.Add(s.settleOne(e.Name(), now))
		}
	}
	skips.Add(settle.Prune(s.dir))
}

func (s *Store) settleOne(id string, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := settle.Lock(s.dir)
	if err != nil {
		return err
	}
	defer unlock()
	if _, err := os.Stat(s.path(id)); errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return settle.Record(s.dir, id, now)
}

func (s *Store) sweepClubs(now time.Time, skips *sweep.Skips, stuck map[string]bool) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := settle.Lock(s.dir)
	if err != nil {
		return 0, err
	}
	defer unlock()
	if err := settle.Recover(s.dir); err != nil {
		return 0, err
	}
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return 0, err
	}
	n := 0
	for _, e := range entries {
		skips.Saw()
		if !ValidID(e.Name()) {
			if info, err := e.Info(); err == nil && now.Sub(info.ModTime()) >= time.Hour {
				if err := os.RemoveAll(s.path(e.Name())); err != nil {
					skips.Add(err)
					continue
				}
				setTimes(dayOf(now), s.dir)
			}
			continue
		}
		fail := func(err error) {
			if err != nil {
				stuck[e.Name()] = true
			}
			skips.Add(err)
		}
		m, err := s.readMeta(e.Name())
		if err != nil {
			// Skipped before too, but in silence: count it, so the log says a club is stuck.
			fail(err)
			continue
		}
		if m.State == stateGone {
			// A takedown interrupted after its tombstone leaves content behind; finish it.
			fail(s.removeContent(e.Name(), now))
			// A box ended by an earlier build still says when its link ended.
			if m.PostsUntil != "" {
				m.PostsUntil = ""
				fail(s.writeMeta(e.Name(), m, dayOf(now)))
			}
			continue
		}
		s.sweepTemps(e.Name(), now)
		// A reply box made before its link's expiry was rounded still says the instant (#7214).
		if until := postsUntil(m); m.Kind == kindReply && !until.IsZero() && !until.Equal(until.Truncate(time.Hour)) {
			m.PostsUntil = until.Truncate(time.Hour).Add(time.Hour).UTC().Format(time.RFC3339)
			fail(s.writeMeta(e.Name(), m, dayOf(now)))
		}
		end, err := s.endable(e.Name(), m, now)
		if err != nil {
			fail(err)
			continue
		}
		if end {
			// One club that can't be ended must not keep every club that sorts after it.
			if err := s.endLocked(e.Name(), m, now); err != nil {
				fail(err)
				continue
			}
			n++
		}
	}
	// A takedown from the command line is another process, so this one's counter does not see it. Count the
	// folder again, once a day, so the cap follows the disk.
	s.recount()
	return n, nil
}

// recount sets the total from the disk.
func (s *Store) recount() {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return
	}
	s.total, s.replyTotal = 0, 0
	for _, e := range entries {
		if !ValidID(e.Name()) {
			continue
		}
		if m, err := s.readMeta(e.Name()); err == nil && m.State != stateGone {
			pool, _ := s.pool(m)
			*pool += s.contentBytes(e.Name())
		}
	}
}

// sweepTemps removes post and meta temp files older than an hour, left by a crash mid-write.
func (s *Store) sweepTemps(id string, now time.Time) {
	entries, err := os.ReadDir(s.path(id))
	if err != nil {
		return
	}
	for _, e := range entries {
		if e.IsDir() || (e.Name() != "" && e.Name()[0] != '.') {
			continue
		}
		if info, err := e.Info(); err == nil && now.Sub(info.ModTime()) >= time.Hour {
			os.Remove(s.path(id, e.Name()))
		}
	}
}

// pool is the count and the cap a box's bytes go against: the clubs', or the reply boxes' own.
func (s *Store) pool(m metadata) (held *int64, limit int64) {
	if m.Kind == kindReply {
		return &s.replyTotal, s.Limits.replyTotal()
	}
	return &s.total, s.Limits.total()
}

// Total is the bytes held in live clubs, for the owner's read.
func (s *Store) Total() int64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.total
}

// ReplyTotal is the bytes held in live reply boxes.
func (s *Store) ReplyTotal() int64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.replyTotal
}

// Cap and ReplyCap are the most clubs, and reply boxes, may hold together.
func (s *Store) Cap() int64      { return s.Limits.total() }
func (s *Store) ReplyCap() int64 { return s.Limits.replyTotal() }
