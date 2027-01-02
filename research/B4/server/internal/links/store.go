// Package links stores share packets without interpreting or changing their bytes.
package links

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"time"

	"spokenmargins.dev/bridge/internal/settle"
	"spokenmargins.dev/bridge/internal/sweep"
)

const (
	MaxPacketBytes  = 20 << 20
	MaxPreviewBytes = 16 << 10
	// MaxReplyBytes bounds a link's sealed reply part (#4675): a box id, a post proof and a sealing key.
	MaxReplyBytes = 1 << 10
	Lifetime      = 30 * 24 * time.Hour
	// TombstoneLifetime is how long the record of an ended link is kept after its expiry (#7214). It answers
	// 410 for that long, and the sweep then deletes it, unless a hold still needs it.
	TombstoneLifetime = 90 * 24 * time.Hour
	// DefaultMaxTotalBytes is what all share links together may store, the same as clubs.DefaultMaxTotalBytes.
	DefaultMaxTotalBytes int64 = 5 << 30
)

var (
	ErrNotFound = errors.New("links: not found")
	ErrGone     = errors.New("links: gone")
	ErrTooLarge = errors.New("links: too large")
	ErrUnsealed = errors.New("links: not a sealed part")
	// ErrNotAudience: the link is an ordinary one, so its first report takes it down (#6012).
	ErrNotAudience = errors.New("links: not an audience link")
	// ErrFull is the whole links folder's cap (MaxTotalBytes), as clubs.ErrFull is for clubs.
	ErrFull = errors.New("links: full")
	// ErrWithdrawn: the link's sender withdrew it (#6274). It is an ErrGone too, so every caller that
	// answers an ended link keeps doing so; a caller that wants the friend's own words checks it first.
	ErrWithdrawn = fmt.Errorf("links: withdrawn by its sender: %w", ErrGone)
)

// ManageSecretHexLen is the length of a link's manage secret as the sender's phone sends it (#6274): 32
// random bytes in lowercase hex, never in the link. ManageHashHexLen is its stored SHA-256, also lowercase
// hex. The same shapes as a club's proof and its hash (clubs.HashProof).
const (
	ManageSecretHexLen = 64
	ManageHashHexLen   = 64
)

// previewFile holds the sealed preview. Before #805 reached the server it was "preview.json", a
// readable preview; no shipped build ever uploaded one, but takedown and the sweep still delete
// that name so no readable copy outlives its link.
const previewFile = "preview"

// replyFile holds a link's sealed reply part (#4675, docs/design/reply-mailbox.md), when the sender's phone
// made a reply box with the link. It is content: takedown and the sweep delete it with the packet.
const replyFile = "reply"

// A parked link (ParkLink) can also hold reported full links, key included, in the same slots a hold uses.
// They are content: takedown and the sweep delete them with the packet, so no key outlives its link.
var contentFiles = func() []string {
	names := []string{"packet", previewFile, "preview.json", replyFile}
	for n := 1; n <= MaxReportedLinks; n++ {
		names = append(names, reportedLinkName(n))
	}
	return names
}()

// Only expiry metadata survives deletion, so previously issued links still
// answer 410 after a sweep or takedown, until the sweep deletes that too (TombstoneLifetime).
// No content or client address survives.
type Store struct {
	dir string
	mu  sync.RWMutex
	// HoldLimits caps what Hold will keep (hold.go). Zero fields mean DefaultHoldLimits.
	HoldLimits HoldLimits
	// MaxTotalBytes caps the content of every stored link together. Zero means DefaultMaxTotalBytes. Held
	// copies are in their own folder under their own cap (HoldLimits), and tombstones are not content.
	MaxTotalBytes int64
	// stored is the content bytes on disk: counted when the store opens, kept as links come and go, and
	// counted again by the sweep. reserved is what uploads still being written will add, so uploads that
	// overlap can't pass the cap together. Both are guarded by mu.
	stored, reserved int64
}
type metadata struct {
	ExpiresAt time.Time `json:"expiresAt"`
	// Disabled means the link is no longer served but its content stays until ExpiresAt, so a hold that
	// could not be made (or was refused at a cap) can still be made by hand. Disable sets it.
	Disabled bool `json:"disabled,omitempty"`
	// OpenedMarks says a friend opened the link (#5275): the SHA-256 of an opened-token only someone holding
	// the whole link can make, never the token itself, and nothing about who, when, from where or how often.
	// A server build from before #5275 ignores the field. Takedown, Disable and the sweep drop it.
	OpenedMarks []string `json:"openedMarks,omitempty"`
	// Days is the link's lifetime in days when it is not the full Lifetime: only an owner's audience link
	// (#6012) is shorter. Zero means Lifetime. A server build from before #6012 ignores it.
	Days int `json:"days,omitempty"`
	// Audience marks the owner's audience link (#6012): a link made from his Mac with a signed upload, for
	// many listeners, that comes down on the Reports-th report from different people rather than the first
	// (outside the categories that act at once). Count is how many different people have reported it so far;
	// nothing about who they are is stored. A server build from before #6012 ignores it, and then treats the
	// link as any other: one report takes it down.
	Audience *Audience `json:"audience,omitempty"`
	// ManageHash is the SHA-256 of the sender's manage secret (#6274), when the phone sent one: only the
	// sender can withdraw the link. Every later state of the link keeps it (a withdrawal, a takedown, a hold,
	// a disable, the sweep), so the sender's withdraw keeps answering the same. A server build from before
	// #6274 ignores it.
	ManageHash string `json:"manageHash,omitempty"`
	// Withdrawn says the sender withdrew the link (#6274): its content was deleted then and there, and it
	// answers ErrWithdrawn from then on. A server build from before #6274 ignores it and, finding no
	// content, answers 410 as for any ended link.
	Withdrawn bool `json:"withdrawn,omitempty"`
	// EndsAt is when a taken-down link would have expired: a takedown sets ExpiresAt to the epoch, and the
	// record is still kept TombstoneLifetime from the link's own expiry, like any other.
	EndsAt *time.Time `json:"endsAt,omitempty"`
}

// hourAfter rounds t up to a whole hour, so a stored expiry says only the hour a link was made (#7214).
func hourAfter(t time.Time) time.Time {
	t = t.UTC()
	if h := t.Truncate(time.Hour); !h.Equal(t) {
		return h.Add(time.Hour)
	}
	return t
}

var epoch = time.Unix(0, 0).UTC()

// end is when the link expired, or will: zero when a tombstone does not say.
func (m metadata) end() time.Time {
	if m.ExpiresAt.After(epoch) {
		return m.ExpiresAt
	}
	if m.EndsAt != nil {
		return *m.EndsAt
	}
	return time.Time{}
}

// Audience is an audience link's report rule and its count so far (#6012).
type Audience struct {
	Reports int `json:"reports"`
	Count   int `json:"count,omitempty"`
}

// lifetime is how long a link was made to last: Lifetime, or an audience link's own shorter length.
func (m metadata) lifetime() time.Duration {
	if m.Days > 0 && time.Duration(m.Days)*24*time.Hour < Lifetime {
		return time.Duration(m.Days) * 24 * time.Hour
	}
	return Lifetime
}

// PutOptions are what an owner's signed upload may set on a new link (#6012). The zero value is today's link.
type PutOptions struct {
	// Days shortens the link's life to this many days (1 to 30). Zero keeps Lifetime.
	Days int
	// AudienceReports makes an audience link that comes down on this many reports from different people.
	// Zero makes an ordinary link.
	AudienceReports int
	// ManageHash is the hash of the sender's manage secret (#6274), or empty for a link that can't be
	// withdrawn. It must be ManageHashHexLen lowercase hex.
	ManageHash string
}

// ValidManageHash is the stored hash's shape: 64 lowercase hex characters.
func ValidManageHash(h string) bool {
	return len(h) == ManageHashHexLen && ValidID(h[:32]) && ValidID(h[32:])
}

// HashManageSecret is the SHA-256 the server stores for a manage secret, both written as lowercase hex.
// The phone applies the same function when it makes the link. A secret of the wrong shape has no hash.
func HashManageSecret(secret string) (string, bool) {
	if len(secret) != ManageSecretHexLen || !ValidID(secret[:32]) || !ValidID(secret[32:]) {
		return "", false
	}
	raw, err := hex.DecodeString(secret)
	if err != nil {
		return "", false
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:]), true
}

// MaxOpenedMarks caps the marks one link keeps. One real open is one mark (everyone holding the link makes
// the same token), so a full link means someone holding only the id posted junk: they can hide an open, but
// never fake one, because a random value never matches the sender's token.
const MaxOpenedMarks = 8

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
	if err := s.recountLocked(); err != nil {
		return nil, err
	}
	return s, nil
}

// roomLocked reports whether n more content bytes fit under the cap.
func (s *Store) roomLocked(n int64) bool { return s.stored+s.reserved+n <= s.Cap() }

// Cap is the most content all links together may hold.
func (s *Store) Cap() int64 {
	if s.MaxTotalBytes <= 0 {
		return DefaultMaxTotalBytes
	}
	return s.MaxTotalBytes
}

// HasRoom reports whether a link of about n bytes would fit now, so the server can answer before it reads
// a body. Only PutWith decides: it reserves the exact size.
func (s *Store) HasRoom(n int64) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.roomLocked(max(n, 1))
}

// Total is the content bytes stored for all links, without tombstones or held copies.
func (s *Store) Total() int64 {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.stored
}

// recountLocked sets stored from the disk. It counts the files that are there, whatever meta.json says, so
// content a failed or interrupted delete left behind still counts until it is gone. A folder it can't read
// adds nothing, and must not keep the other links from opening.
func (s *Store) recountLocked() error {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return err
	}
	var total int64
	for _, e := range entries {
		if ValidID(e.Name()) {
			total += s.contentBytes(e.Name())
		}
	}
	s.stored = total
	return nil
}

func (s *Store) contentBytes(id string) int64 {
	files, _ := os.ReadDir(filepath.Join(s.dir, id))
	var total int64
	for _, f := range files {
		if !slices.Contains(contentFiles, f.Name()) {
			continue
		}
		if info, err := f.Info(); err == nil {
			total += info.Size()
		}
	}
	return total
}

func ValidID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, c := range id {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// Put publishes a complete directory atomically. A failed upload leaves no link.
// Both parts must be sealed (#805); their bytes are stored as they came. Past MaxTotalBytes it is ErrFull.
func (s *Store) Put(packet []byte, preview []byte, now time.Time) (string, time.Time, error) {
	return s.PutWith(packet, preview, now, PutOptions{})
}

// PutWith is Put with an owner's options (#6012). Days outside 1 to 30 and a report count below 2 are refused,
// so a mistake can never make a link longer-lived or easier to keep up than the caller checked.
func (s *Store) PutWith(packet []byte, preview []byte, now time.Time, opts PutOptions) (string, time.Time, error) {
	if opts.Days < 0 || opts.Days > int(Lifetime/(24*time.Hour)) || opts.AudienceReports < 0 || opts.AudienceReports == 1 ||
		(opts.ManageHash != "" && !ValidManageHash(opts.ManageHash)) {
		return "", time.Time{}, errors.New("links: bad link options")
	}
	if len(packet) == 0 {
		return "", time.Time{}, errors.New("links: empty packet")
	}
	if len(packet) > MaxPacketBytes || len(preview) > MaxPreviewBytes {
		return "", time.Time{}, ErrTooLarge
	}
	if !Sealed(preview, PartPreview) || !Sealed(packet, PartPacket) {
		return "", time.Time{}, ErrUnsealed
	}
	idBytes := make([]byte, 16)
	if _, err := rand.Read(idBytes); err != nil {
		return "", time.Time{}, err
	}
	id := hex.EncodeToString(idBytes)
	m := metadata{Days: opts.Days, ManageHash: opts.ManageHash}
	if opts.Days == int(Lifetime/(24*time.Hour)) {
		m.Days = 0
	}
	if opts.AudienceReports > 0 {
		m.Audience = &Audience{Reports: opts.AudienceReports}
	}
	expires := hourAfter(now.Add(m.lifetime()))
	m.ExpiresAt = expires
	size := int64(len(packet) + len(preview))
	s.mu.Lock()
	if !s.roomLocked(size) {
		s.mu.Unlock()
		return "", time.Time{}, ErrFull
	}
	s.reserved += size
	s.mu.Unlock()
	// Runs last, after a failed upload's files are removed. A link that was made has moved to stored by then.
	pending := size
	defer func() {
		s.mu.Lock()
		s.reserved -= pending
		s.mu.Unlock()
	}()
	dir, err := os.MkdirTemp(s.dir, ".upload-")
	if err != nil {
		return "", time.Time{}, err
	}
	defer os.RemoveAll(dir)
	meta, _ := json.Marshal(m)
	for name, data := range map[string][]byte{"meta.json": meta, "packet": packet, previewFile: preview} {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o600); err != nil {
			return "", time.Time{}, err
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	// Do not overwrite an existing id, even in the extraordinarily unlikely
	// event of a random collision.
	if _, err := os.Stat(filepath.Join(s.dir, id)); !errors.Is(err, os.ErrNotExist) {
		return "", time.Time{}, errors.New("links: id collision")
	}
	if err := os.Rename(dir, filepath.Join(s.dir, id)); err != nil {
		return "", time.Time{}, err
	}
	s.stored += size
	s.reserved -= size
	pending = 0
	return id, expires, nil
}

// readMetaFile reads a link's meta.json. A test swaps it to make one read fail.
var readMetaFile = os.ReadFile

func (s *Store) live(id string, now time.Time) error {
	_, err := s.liveUntil(id, now)
	return err
}

// liveUntil is live that also says when the link stops being served.
func (s *Store) liveUntil(id string, now time.Time) (time.Time, error) {
	if !ValidID(id) {
		return time.Time{}, ErrNotFound
	}
	data, err := readMetaFile(filepath.Join(s.dir, id, "meta.json"))
	if errors.Is(err, os.ErrNotExist) {
		return time.Time{}, ErrNotFound
	}
	if err != nil {
		return time.Time{}, err
	}
	var meta metadata
	if err := json.Unmarshal(data, &meta); err != nil {
		return time.Time{}, err
	}
	if meta.Withdrawn {
		return time.Time{}, ErrWithdrawn
	}
	if meta.Disabled || !now.Before(meta.ExpiresAt) {
		return time.Time{}, ErrGone
	}
	return meta.ExpiresAt, nil
}

// parked reports whether a disabled link's content is still inside its original lifetime, so the sweep
// must leave it for a hold to be made by hand. It fails closed: a meta.json it can't read or parse is an
// error, which the sweep counts and skips, never "not parked", which would delete a reported link's content.
func (s *Store) parked(id string, now time.Time) (bool, error) {
	data, err := readMetaFile(filepath.Join(s.dir, id, "meta.json"))
	if err != nil {
		return false, err
	}
	var meta metadata
	if err := json.Unmarshal(data, &meta); err != nil {
		return false, err
	}
	return meta.Disabled && now.Before(meta.ExpiresAt), nil
}

// Live answers nil while the link can be opened, ErrNotFound or ErrGone otherwise.
func (s *Store) Live(id string, now time.Time) error {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if err := s.live(id, now); err != nil {
		return err
	}
	if _, err := os.Stat(filepath.Join(s.dir, id, previewFile)); errors.Is(err, os.ErrNotExist) {
		return ErrGone
	} else if err != nil {
		return err
	}
	return nil
}

// Preview returns the sealed preview bytes unchanged. Only the browser, with the key, can open them.
func (s *Store) Preview(id string, now time.Time) ([]byte, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if err := s.live(id, now); err != nil {
		return nil, err
	}
	data, err := os.ReadFile(filepath.Join(s.dir, id, previewFile))
	if errors.Is(err, os.ErrNotExist) {
		return nil, ErrGone
	}
	return data, err
}

// Packet opens a real file so serving a download does not buffer another 20 MB.
func (s *Store) Packet(id string, now time.Time) (*os.File, error) {
	f, _, err := s.PacketUntil(id, now)
	return f, err
}

// PacketUntil is Packet that also returns when the link stops being served. A disabled (held or reported) link
// is already ErrGone, so the date returned is always the one the server enforces for a served link.
func (s *Store) PacketUntil(id string, now time.Time) (*os.File, time.Time, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	expires, err := s.liveUntil(id, now)
	if err != nil {
		return nil, time.Time{}, err
	}
	f, err := os.Open(filepath.Join(s.dir, id, "packet"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, time.Time{}, ErrGone
	}
	return f, expires, err
}

// PutReply stores a link's sealed reply part beside its packet (#4675). The link must be live and the part
// sealed as part 4; it is stored as it came, and a second call for the same link is refused, so a link's
// reply part never changes once made.
func (s *Store) PutReply(id string, part []byte, now time.Time) error {
	if len(part) > MaxReplyBytes {
		return ErrTooLarge
	}
	if !Sealed(part, PartReply) {
		return ErrUnsealed
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.live(id, now); err != nil {
		return err
	}
	dir := filepath.Join(s.dir, id)
	if _, err := os.Stat(filepath.Join(dir, "packet")); err != nil {
		return ErrGone
	}
	if !s.roomLocked(int64(len(part))) {
		return ErrFull
	}
	f, err := os.CreateTemp(dir, ".reply-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(part)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err := os.Chmod(f.Name(), 0o600); err != nil {
		return err
	}
	// Link, not rename, so an existing reply part is never replaced.
	if err := os.Link(f.Name(), filepath.Join(dir, replyFile)); err != nil {
		if errors.Is(err, os.ErrExist) {
			return errors.New("links: reply part already stored")
		}
		return err
	}
	s.stored += int64(len(part))
	return nil
}

// Reply returns the link's sealed reply part unchanged: ErrNotFound when the link has none, and the same
// answers as Packet for a link that has ended or was taken down.
func (s *Store) Reply(id string, now time.Time) ([]byte, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if err := s.live(id, now); err != nil {
		return nil, err
	}
	if _, err := os.Stat(filepath.Join(s.dir, id, "packet")); errors.Is(err, os.ErrNotExist) {
		return nil, ErrGone
	}
	data, err := os.ReadFile(filepath.Join(s.dir, id, replyFile))
	if errors.Is(err, os.ErrNotExist) {
		return nil, ErrNotFound
	}
	return data, err
}

func (s *Store) deleteContent(id string) error {
	for _, name := range contentFiles {
		path := filepath.Join(s.dir, id, name)
		var size int64
		if info, err := os.Lstat(path); err == nil {
			size = info.Size()
		}
		// Each file stops counting as it goes, so a delete that fails half way leaves the total true.
		if err := os.Remove(path); err == nil {
			s.stored = max(0, s.stored-size)
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

// Sweep uses the stored deadline, not access or modification times. Tombstones
// remain so an expired id cannot turn into a misleading 404 after the sweep, and are
// deleted TombstoneLifetime after the link's expiry.
// A folder it can't read or clear is counted and skipped, never a reason to stop: it returns how many links
// it cleared and, when it skipped any, a *sweep.Error.
func (s *Store) Sweep(now time.Time) (int, error) {
	var skips sweep.Skips
	// A record this run could not finish is already counted, and is not settled.
	stuck := map[string]bool{}
	n, err := s.sweepLinks(now, &skips, stuck)
	if err != nil {
		return 0, err
	}
	s.settleAll(now, &skips, stuck)
	return n, skips.Err()
}

// settleAll takes the time of day off every link's files (#7208), one link at a time so requests wait for
// no more than one.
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
	if _, err := os.Stat(filepath.Join(s.dir, id)); errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return settle.Record(s.dir, id, now)
}

func (s *Store) sweepLinks(now time.Time, skips *sweep.Skips, stuck map[string]bool) (int, error) {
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
			// An interrupted upload may leave a temporary directory. Avoid active writes.
			if info, err := e.Info(); err == nil && now.Sub(info.ModTime()) >= time.Hour {
				skips.Add(os.RemoveAll(filepath.Join(s.dir, e.Name())))
			}
			continue
		}
		fail := func(err error) {
			if err != nil {
				stuck[e.Name()] = true
			}
			skips.Add(err)
		}
		if err := s.live(e.Name(), now); err == nil {
			// Rewriting every live link's meta.json each day leaves the file system's change time saying
			// only which day the sweep ran, so it can't date an opened mark to the hour (#5275).
			// A link whose file can't be rewritten keeps its old times; it must not stop the sweep deleting others.
			stuck[e.Name()] = s.rewriteMetaLocked(e.Name()) != nil
			continue
		} else if errors.Is(err, ErrGone) {
			if parked, err := s.parked(e.Name(), now); err != nil || parked {
				fail(err)
				continue
			}
			stored := false
			for _, name := range contentFiles {
				if _, err := os.Stat(filepath.Join(s.dir, e.Name(), name)); err == nil {
					stored = true
				}
			}
			if err := s.deleteContent(e.Name()); err != nil {
				fail(err)
				continue
			}
			// After the content is gone, so a record that can't be rewritten never keeps content past its life;
			// the next sweep tries again.
			fail(s.retireLocked(e.Name(), now))
			if stored {
				n++
			}
		} else {
			// One unreadable link must not keep every link that sorts after it past its 30 days.
			fail(err)
		}
	}
	// A takedown or hold from the command line is another process, which this counter does not see. Count the
	// folder again, once a day, so the cap follows the disk. If it can't be read, the running total stands.
	_ = s.recountLocked()
	return n, nil
}

// retireLocked tidies the record of an ended link whose content is gone: it drops the opened marks and
// rounds the expiry, and deletes the record TombstoneLifetime after that expiry. A held link keeps its
// record, which a later report needs; so does one whose hold can't be checked.
func (s *Store) retireLocked(id string, now time.Time) error {
	meta, err := s.readMeta(id)
	if err != nil {
		return err
	}
	dir := filepath.Join(s.dir, id)
	changed := len(meta.OpenedMarks) > 0
	meta.OpenedMarks = nil
	switch end := meta.end(); {
	case end.IsZero():
		// A takedown from a build before EndsAt: count its time from this sweep.
		at := hourAfter(now.Add(Lifetime))
		meta.EndsAt, changed = &at, true
	case !now.Before(end.Add(TombstoneLifetime)):
		if _, err := os.Stat(filepath.Join(s.heldDir(), id)); errors.Is(err, os.ErrNotExist) {
			return os.RemoveAll(dir)
		} else if err != nil {
			return err
		}
	}
	if meta.ExpiresAt.After(epoch) && !hourAfter(meta.ExpiresAt).Equal(meta.ExpiresAt) {
		meta.ExpiresAt, changed = hourAfter(meta.ExpiresAt), true
	}
	if !changed {
		return nil
	}
	return s.writeMetaLocked(dir, meta)
}

// Takedown works from a separate CLI process too: publish the tombstone before
// deleting content, so every subsequent request is refused immediately.
func (s *Store) Takedown(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := settle.Lock(s.dir)
	if err != nil {
		return err
	}
	defer unlock()
	return s.takedownLocked(id)
}

// Disable stops a link being served and keeps its content, for when a hold could not be made or was
// refused at a cap: the link goes dark at once and the ciphertext stays for a hold to be made by hand.
// It stays for a full Lifetime from now (longer if the link had longer left), so a link reported on day 29
// still gives the owner thirty days. The daily sweep deletes it then and not before. (Until #3120 this
// wrote the same epoch tombstone as a takedown, so the next sweep deleted the content the comment said
// it kept.)
func (s *Store) Disable(id string, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !ValidID(id) {
		return ErrNotFound
	}
	unlock, err := settle.Lock(s.dir)
	if err != nil {
		return err
	}
	defer unlock()
	dir := filepath.Join(s.dir, id)
	data, err := os.ReadFile(filepath.Join(dir, "meta.json"))
	if errors.Is(err, os.ErrNotExist) {
		return ErrNotFound
	}
	if err != nil {
		return err
	}
	var meta metadata
	if err := json.Unmarshal(data, &meta); err != nil {
		// Unreadable expiry: fall back to a takedown rather than leave the link served.
		return s.tombstoneLocked(id)
	}
	if meta.Disabled {
		return nil
	}
	meta.Disabled = true
	meta.OpenedMarks = nil
	if keep := hourAfter(now.Add(Lifetime)); keep.After(meta.ExpiresAt) {
		meta.ExpiresAt = keep
	}
	return s.writeMetaLocked(dir, meta)
}

func (s *Store) takedownLocked(id string) error {
	if err := s.tombstoneLocked(id); err != nil {
		return err
	}
	return s.deleteContent(id)
}

// tombstoneLocked publishes the expired metadata, so every later request is refused.
func (s *Store) tombstoneLocked(id string) error {
	if !ValidID(id) {
		return ErrNotFound
	}
	dir := filepath.Join(s.dir, id)
	if _, err := os.Stat(dir); errors.Is(err, os.ErrNotExist) {
		return ErrNotFound
	} else if err != nil {
		return err
	}
	tomb := metadata{ExpiresAt: epoch}
	// The sender's hash and a withdrawal outlive a takedown (#6274), so the sender's withdraw answers the
	// same after a report as before it, and the sender is never told the link was reported. An unreadable
	// meta.json keeps neither: the takedown must not wait on it.
	if old, err := s.readMeta(id); err == nil {
		tomb.ManageHash, tomb.Withdrawn = old.ManageHash, old.Withdrawn
		if end := old.end(); !end.IsZero() {
			end = hourAfter(end)
			tomb.EndsAt = &end
		}
	}
	return s.writeMetaLocked(dir, tomb)
}

// Withdraw is the sender taking back their own link (#6274). The secret is checked first, in constant time,
// whatever the link's state: a wrong or missing secret, a link stored without a hash and an unknown id all
// answer ErrNotFound alike. With the right secret it answers nil in every state, and only a live link
// changes: its tombstone ({withdrawn, manageHash, expiresAt}) is published first, so every later request is
// refused at once, and then its packet, preview, reply part and opened marks are deleted in the same call
// (Cole's ruling, 2026-12-22: delete at once). A link that was taken down, held, disabled or has expired is
// left exactly as it is, so a hold for a report always wins and its sender learns nothing about it.
// changed says whether this call withdrew a live link.
func (s *Store) Withdraw(id, secret string, now time.Time) (changed bool, err error) {
	given, ok := HashManageSecret(secret)
	if !ok {
		// Still the same work as a real check, so a missing secret answers in the same time.
		given = string(make([]byte, ManageHashHexLen))
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	meta, err := s.readMeta(id)
	if errors.Is(err, ErrNotFound) {
		return false, ErrNotFound
	}
	if err != nil {
		return false, err
	}
	stored := meta.ManageHash
	if !ValidManageHash(stored) {
		stored = string(make([]byte, ManageHashHexLen))
	}
	if subtle.ConstantTimeCompare([]byte(given), []byte(stored)) != 1 || !ok || !ValidManageHash(meta.ManageHash) {
		return false, ErrNotFound
	}
	if meta.Withdrawn || meta.Disabled || !now.Before(meta.ExpiresAt) || !s.hasPreview(id) {
		return false, nil
	}
	// A held copy means a report reached this link; a hold always wins, even one whose takedown has not
	// finished yet. Anything but "no such folder" counts as held.
	if _, err := os.Stat(filepath.Join(s.heldDir(), id)); !errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	dir := filepath.Join(s.dir, id)
	if err := s.writeMetaLocked(dir, metadata{ExpiresAt: meta.ExpiresAt, ManageHash: meta.ManageHash, Withdrawn: true}); err != nil {
		return false, err
	}
	if err := s.deleteContent(id); err != nil {
		// The link is already refused everywhere; the daily sweep deletes what is left.
		return true, err
	}
	return true, nil
}

// MarkOpened records that someone holding the whole link opened it (#5275): it keeps the SHA-256 of token,
// once, and only while the link is served. It reports nothing back, so the route can answer the same to
// every caller. The file times are set back to the link's creation, so the write is not dated; the change
// time can't be set back, and the daily sweep blurs it to the day.
func (s *Store) MarkOpened(id, token string, now time.Time) error {
	if !ValidOpenedToken(token) {
		return ErrNotFound
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	meta, err := s.readMeta(id)
	if err != nil {
		return err
	}
	if meta.Disabled || !now.Before(meta.ExpiresAt) || !s.hasPreview(id) {
		return ErrGone
	}
	mark := openedMark(token)
	for _, m := range meta.OpenedMarks {
		if m == mark {
			return nil
		}
	}
	if len(meta.OpenedMarks) >= MaxOpenedMarks {
		return nil
	}
	meta.OpenedMarks = append(meta.OpenedMarks, mark)
	dir := filepath.Join(s.dir, id)
	if err := s.writeMetaLocked(dir, meta); err != nil {
		return err
	}
	return backdate(dir, meta)
}

// IsOpened says whether token's mark is on a served link. A disabled, expired or unknown link is never opened.
func (s *Store) IsOpened(id, token string, now time.Time) bool {
	if !ValidOpenedToken(token) {
		return false
	}
	s.mu.RLock()
	defer s.mu.RUnlock()
	meta, err := s.readMeta(id)
	if err != nil || meta.Disabled || !now.Before(meta.ExpiresAt) || !s.hasPreview(id) {
		return false
	}
	mark := openedMark(token)
	for _, m := range meta.OpenedMarks {
		if m == mark {
			return true
		}
	}
	return false
}

// LinkInfo is what a served link's own page needs to say about it (#6012): how many days it was made for,
// and, for an audience link, how many reports from different people take it down.
type LinkInfo struct {
	Days int
	// DaysLeft is the whole days, rounded up, until the link ends.
	DaysLeft        int
	AudienceReports int
	AudienceCount   int
}

// Info reads a served link's lifetime and audience rule. An unknown, ended or taken-down link answers as Live.
func (s *Store) Info(id string, now time.Time) (LinkInfo, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	meta, err := s.readMeta(id)
	if err != nil {
		return LinkInfo{}, err
	}
	if meta.Disabled || !now.Before(meta.ExpiresAt) || !s.hasPreview(id) {
		return LinkInfo{}, ErrGone
	}
	info := LinkInfo{Days: int(meta.lifetime() / (24 * time.Hour))}
	day := 24 * time.Hour
	// Never more than the link was made for, though its expiry is rounded up to the hour.
	info.DaysLeft = min(int((meta.ExpiresAt.Sub(now)+day-1)/day), info.Days)
	if meta.Audience != nil {
		info.AudienceReports, info.AudienceCount = meta.Audience.Reports, meta.Audience.Count
	}
	return info, nil
}

// CountAudienceReport adds one report from a new reporter to a served audience link and returns the count
// after it and the number that takes the link down. Only the count is stored, never who reported. A link that
// is not an audience link answers ErrNotAudience; one that is no longer served answers as Live.
func (s *Store) CountAudienceReport(id string, now time.Time) (count, reports int, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	meta, err := s.readMeta(id)
	if err != nil {
		return 0, 0, err
	}
	if meta.Disabled || !now.Before(meta.ExpiresAt) || !s.hasPreview(id) {
		return 0, 0, ErrGone
	}
	if meta.Audience == nil || meta.Audience.Reports < 2 {
		return 0, 0, ErrNotAudience
	}
	meta.Audience.Count++
	dir := filepath.Join(s.dir, id)
	if err := s.writeMetaLocked(dir, meta); err != nil {
		return 0, 0, err
	}
	if err := backdate(dir, meta); err != nil {
		return 0, 0, err
	}
	return meta.Audience.Count, meta.Audience.Reports, nil
}

// ValidOpenedToken is the opened-token's shape: 64 lowercase hex characters, an HMAC-SHA256 the clients
// make from the link's key and id.
func ValidOpenedToken(token string) bool {
	return len(token) == 64 && ValidID(token[:32]) && ValidID(token[32:])
}

// hasPreview says the link's content is still there. A takedown from the CLI deletes it after writing the tombstone,
// so a mark written between the two can't make a taken-down link read opened (Live checks the same).
func (s *Store) hasPreview(id string) bool {
	_, err := os.Stat(filepath.Join(s.dir, id, previewFile))
	return err == nil
}

func openedMark(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func (s *Store) readMeta(id string) (metadata, error) {
	if !ValidID(id) {
		return metadata{}, ErrNotFound
	}
	data, err := os.ReadFile(filepath.Join(s.dir, id, "meta.json"))
	if errors.Is(err, os.ErrNotExist) {
		return metadata{}, ErrNotFound
	}
	if err != nil {
		return metadata{}, err
	}
	var meta metadata
	if err := json.Unmarshal(data, &meta); err != nil {
		return metadata{}, err
	}
	return meta, nil
}

// rewriteMetaLocked writes a live link's meta.json again for the sweep and backdates it, so every live
// link's change time is the sweep's. An expiry stored before it was rounded is rounded here.
func (s *Store) rewriteMetaLocked(id string) error {
	meta, err := s.readMeta(id)
	if err != nil {
		return err
	}
	meta.ExpiresAt = hourAfter(meta.ExpiresAt)
	dir := filepath.Join(s.dir, id)
	if err := s.writeMetaLocked(dir, meta); err != nil {
		return err
	}
	return backdate(dir, meta)
}

// backdate sets a served link's meta.json and folder times to the day it was made, which its expiry already
// says (Lifetime is fixed), so a later write tells nobody when it happened. settle.Record does the rest.
func backdate(dir string, meta metadata) error {
	made := meta.ExpiresAt.Add(-meta.lifetime()).UTC().Truncate(24 * time.Hour)
	if err := os.Chtimes(filepath.Join(dir, "meta.json"), made, made); err != nil {
		return err
	}
	return os.Chtimes(dir, made, made)
}

// writeMetaLocked replaces meta.json atomically.
func (s *Store) writeMetaLocked(dir string, meta metadata) error {
	f, err := os.CreateTemp(dir, ".meta-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	data, _ := json.Marshal(meta)
	_, err = f.Write(data)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), filepath.Join(dir, "meta.json"))
}

// Status is what a link is now, for the owner's read-only `smserver reports` (#2846).
type Status string

const (
	StatusServed   Status = "STILL SERVED"
	StatusDown     Status = "taken down"
	StatusHeld     Status = "taken down, held"
	StatusParked   Status = "disabled, NOT held yet"
	StatusExpired  Status = "expired"
	StatusNoSuchID Status = "no such link"
	// StatusWithdrawn: its sender withdrew it and its content was deleted then (#6274).
	StatusWithdrawn Status = "withdrawn by its sender"
	// StatusHeldAfterWithdrawal: reported and held after its sender withdrew it, so the hold kept no content.
	StatusHeldAfterWithdrawal Status = "taken down, held, but withdrawn first: no content was held"
)

// ReadStatus says what the link id is in the links folder dir. It only reads: it makes no folder, so
// a wrong -state path creates nothing. A takedown leaves an epoch tombstone, so it can be told apart
// from a link that simply ran out its 30 days.
func ReadStatus(dir, id string, now time.Time) (Status, error) {
	if !ValidID(id) {
		return StatusNoSuchID, nil
	}
	held := false
	if _, err := os.Stat(filepath.Join(dir+heldSuffix, id)); err == nil {
		held = true
	}
	data, err := os.ReadFile(filepath.Join(dir, id, "meta.json"))
	if errors.Is(err, os.ErrNotExist) {
		if held {
			return StatusHeld, nil
		}
		return StatusNoSuchID, nil
	}
	if err != nil {
		return "", err
	}
	var meta metadata
	if err := json.Unmarshal(data, &meta); err != nil {
		return "", err
	}
	switch {
	case meta.Withdrawn:
		if held {
			// A report after the withdrawal: the hold ran, but the content was already gone (the accepted cost).
			return StatusHeldAfterWithdrawal, nil
		}
		return StatusWithdrawn, nil
	case meta.Disabled && now.Before(meta.ExpiresAt):
		if held {
			return StatusHeld, nil
		}
		return StatusParked, nil
	case now.Before(meta.ExpiresAt) && !meta.Disabled:
		if _, err := os.Stat(filepath.Join(dir, id, previewFile)); err != nil {
			return StatusDown, nil // content gone: not served (Live answers 410 too)
		}
		// An audience link under its count is served on purpose (#6012): say so, so the owner's list does not
		// read STILL SERVED, which means a report failed to take a link down.
		if a := meta.Audience; a != nil && a.Reports >= 2 && a.Count < a.Reports {
			return Status(fmt.Sprintf("served, audience link, %d of %d reports", a.Count, a.Reports)), nil
		}
		return StatusServed, nil
	case !meta.ExpiresAt.After(time.Unix(0, 0).UTC()):
		if held {
			return StatusHeld, nil
		}
		return StatusDown, nil
	default:
		if held {
			return StatusHeld, nil
		}
		return StatusExpired, nil
	}
}
