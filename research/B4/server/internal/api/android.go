package api

import (
	"context"
	"crypto/ecdsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"spokenmargins.dev/bridge/internal/appattest"
	"spokenmargins.dev/bridge/internal/playintegrity"
	"spokenmargins.dev/bridge/internal/store"
)

// Android installs (decision of 2026-11-05: Play Integrity is the counterpart of App Attest). The app makes a
// P-256 key in the Android Keystore and registers its public half once, with a Play Integrity token whose
// request hash covers that key and a server challenge. After that it signs requests as an iPhone does, so the
// block list, the per-install rate limit and the strike ladder treat both alike. An Android install may only
// ping and ask to make a link.
//
// An "assertion" from Android is a 4-byte big-endian counter followed by an ECDSA signature over the request's
// ClientData followed by that counter.
const (
	PathAndroidRegister = "/api/v1/attest/android/register"
	EnvironmentAndroid  = "android"

	androidRegisterPrefix = "spokenmargins-android-register-v1"

	// Links a day for one phone: a new install gets fewer for its first week. Play's device recall, the true
	// counterpart of DeviceCheck, is a closed beta, so strikes are kept by phone mark (phoneMarkIn).
	androidNewDays  = 7
	androidNewLinks = 3
	androidDayLinks = 10
)

// IntegrityVerifier is Google's check; *playintegrity.Client is the real one.
type IntegrityVerifier interface {
	Verify(ctx context.Context, token, requestHash string, now time.Time) error
}

// AndroidRequestHash is what the app puts in its integrity request: it ties Google's verdict to this key and
// this challenge. publicKey and challenge are the base64 strings the register body carries.
func AndroidRequestHash(publicKey, challenge string) string {
	h := sha256.Sum256([]byte(strings.Join([]string{androidRegisterPrefix, publicKey, challenge}, "\n")))
	return base64.RawURLEncoding.EncodeToString(h[:])
}

func (s *Server) registerAndroid(w http.ResponseWriter, r *http.Request) {
	if !s.enabled(w) {
		return
	}
	if s.Integrity == nil {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return
	}
	if !s.ipWindow.hit(s.clientKey(r), s.Now(), s.ChallengesPerIPPerHour) {
		fail(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	var req struct {
		PublicKey string `json:"publicKey"`
		Challenge string `json:"challenge"`
		Token     string `json:"integrityToken"`
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxRegisterBody))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	point, err1 := base64.StdEncoding.DecodeString(req.PublicKey)
	challenge, err2 := base64.StdEncoding.DecodeString(req.Challenge)
	if err1 != nil || err2 != nil || req.Token == "" {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	if _, err := appattest.ParsePublicKey(point); err != nil {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	if !s.takeChallenge(challenge) {
		fail(w, http.StatusBadRequest, "challenge_expired")
		return
	}
	now := s.Now()
	err := s.Integrity.Verify(r.Context(), req.Token, AndroidRequestHash(req.PublicKey, req.Challenge), now)
	switch {
	case errors.Is(err, playintegrity.ErrRejected):
		fail(w, http.StatusUnauthorized, "invalid_attestation")
		return
	case err != nil:
		fail(w, http.StatusServiceUnavailable, "unavailable")
		return
	}
	keyID := sha256.Sum256(point)
	today := now.UTC().Format(store.DayFormat)
	err = s.Store.Register(keyID[:], store.Install{PublicKey: point, Environment: EnvironmentAndroid, CreatedDay: today, LastSeenDay: today})
	switch {
	case errors.Is(err, store.ErrExists):
		fail(w, http.StatusConflict, "already_registered")
	case err != nil:
		fail(w, http.StatusInternalServerError, "internal")
	default:
		writeJSON(w, http.StatusCreated, map[string]bool{"registered": true})
	}
}

// phoneMarkIn reads the phone mark from an Android sender check's signed body: the app's SHA-256 of Android's
// ID for this app, which stays the same across a reinstall until a factory reset. Only its keyed hash is
// stored (the sender handle), and only while a link lasts unless one of them was reported. The app is trusted
// to send it truthfully because only the genuine app can register.
func phoneMarkIn(body []byte) (string, bool) {
	var in struct {
		Phone string `json:"phone"`
	}
	if json.Unmarshal(body, &in) != nil || len(in.Phone) != 2*sha256.Size {
		return "", false
	}
	_, err := hex.DecodeString(in.Phone)
	return strings.ToLower(in.Phone), err == nil
}

// verifyAndroidAssertion checks an Android install's signature and returns its counter.
func verifyAndroidAssertion(pub *ecdsa.PublicKey, previous uint32, clientData, assertion []byte) (uint32, bool) {
	if len(assertion) <= 4 {
		return 0, false
	}
	counter := binary.BigEndian.Uint32(assertion)
	digest := sha256.Sum256(append(append([]byte(nil), clientData...), assertion[:4]...))
	return counter, counter > previous && ecdsa.VerifyASN1(pub, digest[:], assertion[4:])
}

// androidDailyLinks is how many links this Android install may make today.
func androidDailyLinks(in *store.Install, now time.Time) int {
	created, err := time.Parse(store.DayFormat, in.CreatedDay)
	if err != nil || now.UTC().Sub(created) < androidNewDays*24*time.Hour {
		return androidNewLinks
	}
	return androidDayLinks
}
