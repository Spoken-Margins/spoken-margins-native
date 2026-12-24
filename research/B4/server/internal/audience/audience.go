// Package audience checks an owner's audience-link upload (#6012). An audience link is a share link for many
// listeners: it comes down on the third report from different people rather than the first (outside the
// categories that act at once), it can last fewer than 30 days, and its answers come back to the owner, who
// passes them to the creator.
//
// Only the owner can make one. His Mac signs the upload with an Ed25519 key that never leaves it
// (`scripts/make-share-link --audience`); this server holds only the public key, embedded from owner.pub. A
// shipped app, the web app or anyone else holding a link cannot make the signature, so a link can never claim
// to be an audience link.
//
// The signature covers the claim header as sent (its days, report count, time and a random single-use nonce)
// and the SHA-256 of every part of the upload: the sealed packet, the sealed preview, and the reply box's id,
// read hash, post hash and sealed reply part. A captured signature therefore fits only its own upload, and the
// nonce and the 10-minute window stop it being used twice.
package audience

import (
	"crypto/ed25519"
	"crypto/sha256"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"
)

// The request headers of a signed upload.
const (
	HeaderClaim     = "X-SM-Audience"
	HeaderSignature = "X-SM-Audience-Sig"
)

// The bounds a claim must keep.
const (
	MinReports = 2
	MaxReports = 10
	MaxDays    = 30
	// MaxSkew is how far the claim's time may be from the server's, either way.
	MaxSkew = 10 * time.Minute
)

var (
	ErrNoKey     = errors.New("audience: no owner key on this server")
	ErrBadClaim  = errors.New("audience: bad claim")
	ErrStale     = errors.New("audience: claim too old or too new")
	ErrReplayed  = errors.New("audience: nonce already used")
	ErrSignature = errors.New("audience: bad signature")
)

//go:embed owner.pub
var ownerPub string

// Claim is what the owner asked for: the link's days, the reports that take it down, when, and a nonce.
type Claim struct {
	Days    int
	Reports int
	At      time.Time
	Nonce   string
}

// ParseKeys reads public key lines ("ed25519 <base64>"), ignoring blank lines and # comments.
func ParseKeys(text string) ([]ed25519.PublicKey, error) {
	var keys []ed25519.PublicKey
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) != 2 || fields[0] != "ed25519" {
			return nil, fmt.Errorf("audience: key line is not \"ed25519 <base64>\"")
		}
		raw, err := base64.StdEncoding.DecodeString(fields[1])
		if err != nil || len(raw) != ed25519.PublicKeySize {
			return nil, fmt.Errorf("audience: key is not a 32-byte Ed25519 public key")
		}
		keys = append(keys, ed25519.PublicKey(raw))
	}
	return keys, nil
}

// OwnerKeys are the keys embedded from owner.pub.
func OwnerKeys() ([]ed25519.PublicKey, error) { return ParseKeys(ownerPub) }

// ParseClaim reads the claim header: "v1;days=15;reports=3;t=<unix seconds>;n=<32 lowercase hex>", in that
// order and nothing else, so one claim has one spelling and its signature one meaning.
func ParseClaim(header string) (Claim, error) {
	parts := strings.Split(header, ";")
	if len(parts) != 5 || parts[0] != "v1" {
		return Claim{}, ErrBadClaim
	}
	value := func(part, name string) (string, bool) {
		v, ok := strings.CutPrefix(part, name+"=")
		return v, ok && v != ""
	}
	number := func(part, name string) (int64, bool) {
		v, ok := value(part, name)
		if !ok || strings.HasPrefix(v, "0") || strings.HasPrefix(v, "+") {
			return 0, false
		}
		n, err := strconv.ParseInt(v, 10, 64)
		return n, err == nil
	}
	days, ok1 := number(parts[1], "days")
	reports, ok2 := number(parts[2], "reports")
	at, ok3 := number(parts[3], "t")
	nonce, ok4 := value(parts[4], "n")
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return Claim{}, ErrBadClaim
	}
	if days < 1 || days > MaxDays || reports < MinReports || reports > MaxReports {
		return Claim{}, ErrBadClaim
	}
	if len(nonce) != 32 || strings.Trim(nonce, "0123456789abcdef") != "" {
		return Claim{}, ErrBadClaim
	}
	return Claim{Days: int(days), Reports: int(reports), At: time.Unix(at, 0).UTC(), Nonce: nonce}, nil
}

// Reply is the reply box sent with the upload (internal/api/reply_box.go): an audience link always has one.
type Reply struct {
	ID, ReadHash, PostHash string
	Part                   []byte
}

func hexSum(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

// Message is the exact bytes the owner's key signs.
func Message(header string, packet, preview []byte, reply Reply) []byte {
	return []byte(strings.Join([]string{
		"spokenmargins-audience-v1",
		header,
		hexSum(packet),
		hexSum(preview),
		reply.ID,
		reply.ReadHash,
		reply.PostHash,
		hexSum(reply.Part),
	}, "\n"))
}

// Verifier checks signed uploads and remembers the nonces it has taken, in memory, for three times MaxSkew: longer than any claim time can stay inside the window.
type Verifier struct {
	keys []ed25519.PublicKey
	mu   sync.Mutex
	seen map[string]time.Time
}

// NewVerifier checks against keys. With none, every upload is refused with ErrNoKey.
func NewVerifier(keys []ed25519.PublicKey) *Verifier {
	return &Verifier{keys: keys, seen: map[string]time.Time{}}
}

// HasKey says whether any audience upload can pass.
func (v *Verifier) HasKey() bool { return v != nil && len(v.keys) > 0 }

// Verify checks one upload and, when it passes, takes its nonce so it can never pass again.
func (v *Verifier) Verify(header, signature string, packet, preview []byte, reply Reply, now time.Time) (Claim, error) {
	if !v.HasKey() {
		return Claim{}, ErrNoKey
	}
	claim, err := ParseClaim(header)
	if err != nil {
		return Claim{}, err
	}
	if d := now.Sub(claim.At); d > MaxSkew || d < -MaxSkew {
		return Claim{}, ErrStale
	}
	sig, err := base64.StdEncoding.DecodeString(signature)
	if err != nil || len(sig) != ed25519.SignatureSize {
		return Claim{}, ErrSignature
	}
	msg := Message(header, packet, preview, reply)
	ok := false
	for _, key := range v.keys {
		if ed25519.Verify(key, msg, sig) {
			ok = true
			break
		}
	}
	if !ok {
		return Claim{}, ErrSignature
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	for n, at := range v.seen {
		if now.Sub(at) > 3*MaxSkew {
			delete(v.seen, n)
		}
	}
	if _, used := v.seen[claim.Nonce]; used {
		return Claim{}, ErrReplayed
	}
	v.seen[claim.Nonce] = now
	return claim, nil
}
