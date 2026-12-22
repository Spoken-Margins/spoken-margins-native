package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"

	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/stories"
)

// Private stories (#851, docs/design/story-protocol.md). Every route is a POST under PathStories, behind the
// stories switch. Bytes travel as standard base64 (Go's []byte in JSON). A story request carries no install
// identity: the poster's signature or a seat's pass is the credential, and the request log names every story
// route as one, so no id, seat or pass is written to disk.
const (
	PathStories  = "/api/v1/stories"
	routeStories = "/api/v1/stories/*"

	maxStoryBody     = 64 << 10
	maxStoryItemBody = stories.MaxItemBytes*4/3 + (64 << 10)

	defaultStoryWritesPerIPPerHour = 60
)

// StoryProducts maps the two one-time unlocks to the limit each gives (a Default taken on #851; prices are the
// owner's).
var StoryProducts = map[string]int{"sm.story.room25": 25, "sm.story.room100": 100}

func (s *Server) storiesUp() bool {
	doc, err := s.Config.Current()
	return err == nil && doc.Enabled(config.ServiceStories) && s.Stories != nil
}

func (s *Server) storyRoutes(mux *http.ServeMux) {
	mux.HandleFunc("POST "+PathStories, s.storyHandler(maxStoryBody, s.createStory))
	mux.HandleFunc("POST "+PathStories+"/appstore", s.storyHandler(maxStoryBody, s.storyNotification))
	for route, h := range map[string]func(http.ResponseWriter, *http.Request, string){
		"invites":  s.storyInvite,
		"join":     s.storyJoin,
		"requests": s.storyRequests,
		"seats":    s.storyAllow,
		"decline":  s.storyDecline,
		"keys":     s.storyKeys,
		"remove":   s.storyRemove,
		"fetch":    s.storyFetch,
		"unlock":   s.storyUnlock,
	} {
		mux.HandleFunc("POST "+PathStories+"/{id}/"+route, s.storyHandler(maxStoryBody, withID(h)))
	}
	mux.HandleFunc("POST "+PathStories+"/{id}/items", s.storyHandler(int64(maxStoryItemBody), withID(s.storyItem)))
}

func withID(h func(http.ResponseWriter, *http.Request, string)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) { h(w, r, r.PathValue("id")) }
}

func (s *Server) storyHandler(limit int64, h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		clubHeaders(w)
		if !s.storiesUp() {
			fail(w, http.StatusServiceUnavailable, "disabled")
			return
		}
		per := s.StoryWritesPerIPPerHour
		if per <= 0 {
			per = defaultStoryWritesPerIPPerHour
		}
		if !s.storyWindow.hit(s.clientKey(r), s.Now(), per) {
			fail(w, http.StatusTooManyRequests, "rate_limited")
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, limit)
		h(w, r)
	}
}

func decodeStory(w http.ResponseWriter, r *http.Request, into any) bool {
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(into); err != nil {
		var large *http.MaxBytesError
		if errors.As(err, &large) {
			fail(w, http.StatusRequestEntityTooLarge, "too_large")
		} else {
			fail(w, http.StatusBadRequest, "bad_request")
		}
		return false
	}
	return true
}

// isStoryRoute names every story path as one route for the request log.
func isStoryRoute(path string) (string, bool) {
	if path == PathStories || strings.HasPrefix(path, PathStories+"/") {
		return routeStories, true
	}
	return "", false
}

// storyFailure maps the store's answers. An unknown story, seat, invite or pass is "not_found" with one body.
func storyFailure(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, stories.ErrNotFound):
		fail(w, http.StatusNotFound, "not_found")
	case errors.Is(err, stories.ErrGone):
		fail(w, http.StatusGone, "expired_or_removed")
	case errors.Is(err, stories.ErrSignature):
		fail(w, http.StatusForbidden, "bad_signature")
	case errors.Is(err, stories.ErrFull):
		fail(w, http.StatusConflict, "story_full")
	case errors.Is(err, stories.ErrSpent):
		fail(w, http.StatusConflict, "invite_used")
	case errors.Is(err, stories.ErrExpired):
		fail(w, http.StatusConflict, "expired")
	case errors.Is(err, stories.ErrLocked):
		fail(w, http.StatusLocked, "seat_locked")
	case errors.Is(err, stories.ErrStale):
		fail(w, http.StatusConflict, "stale_epoch")
	case errors.Is(err, stories.ErrAccount):
		fail(w, http.StatusConflict, "account_has_story")
	case errors.Is(err, stories.ErrUsedTx):
		fail(w, http.StatusConflict, "transaction_used")
	case errors.Is(err, stories.ErrExists):
		fail(w, http.StatusConflict, "id_in_use")
	case errors.Is(err, stories.ErrInvalid):
		fail(w, http.StatusBadRequest, "bad_request")
	default:
		fail(w, http.StatusInternalServerError, "internal")
	}
}

func storyDone(w http.ResponseWriter, err error) {
	if err != nil {
		storyFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// createStory takes the poster's key and signature. With a StoreKit verifier configured it also requires the
// app's signed app transaction, for one free story per Apple Account.
func (s *Server) createStory(w http.ResponseWriter, r *http.Request) {
	var in struct {
		PosterKey      []byte `json:"posterKey"`
		Signature      []byte `json:"signature"`
		AppTransaction string `json:"appTransaction,omitempty"`
	}
	if !decodeStory(w, r, &in) {
		return
	}
	account := ""
	if s.StoreKit != nil {
		at, err := s.StoreKit.VerifyAppTransaction(in.AppTransaction)
		if err != nil {
			fail(w, http.StatusForbidden, "bad_app_transaction")
			return
		}
		account = s.Stories.AccountHash(at.AppTransactionID)
	}
	id, err := s.Stories.Create(in.PosterKey, in.Signature, account)
	if err != nil {
		storyFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"id": id})
}

func (s *Server) storyInvite(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Invite     []byte `json:"invite"`
		ProofHash  []byte `json:"proofHash"`
		ExpiryHour int64  `json:"expiryHour"`
		Signature  []byte `json:"signature"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.AddInvite(id, in.Invite, in.ProofHash, in.ExpiryHour, in.Signature))
	}
}

func (s *Server) storyJoin(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Invite      []byte `json:"invite"`
		Proof       []byte `json:"proof"`
		FollowerKey []byte `json:"followerKey"`
		PassHash    []byte `json:"passHash"`
		Note        []byte `json:"note"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.Join(id, in.Invite, in.Proof, in.FollowerKey, in.PassHash, in.Note))
	}
}

func (s *Server) storyRequests(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Minute    uint64 `json:"minute"`
		Signature []byte `json:"signature"`
	}
	if !decodeStory(w, r, &in) {
		return
	}
	out, err := s.Stories.Read(id, in.Minute, in.Signature)
	if err != nil {
		storyFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) storyAllow(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Seat        []byte `json:"seat"`
		Invite      []byte `json:"invite"`
		FollowerKey []byte `json:"followerKey"`
		Signature   []byte `json:"signature"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.Allow(id, in.Seat, in.Invite, in.FollowerKey, in.Signature))
	}
}

func (s *Server) storyDecline(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Invite    []byte `json:"invite"`
		Signature []byte `json:"signature"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.Decline(id, in.Invite, in.Signature))
	}
}

func (s *Server) storyKeys(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Epoch     uint64         `json:"epoch"`
		Copies    []stories.Copy `json:"copies"`
		Signature []byte         `json:"signature"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.PutKeys(id, in.Epoch, in.Copies, in.Signature))
	}
}

func (s *Server) storyItem(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Item      []byte `json:"item"`
		Epoch     uint64 `json:"epoch"`
		Wrapped   []byte `json:"wrapped"`
		Body      []byte `json:"body"`
		Signature []byte `json:"signature"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.PutItem(id, in.Item, in.Epoch, in.Wrapped, in.Body, in.Signature))
	}
}

func (s *Server) storyRemove(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Seat      []byte `json:"seat"`
		Signature []byte `json:"signature"`
	}
	if decodeStory(w, r, &in) {
		storyDone(w, s.Stories.Remove(id, in.Seat, in.Signature))
	}
}

func (s *Server) storyFetch(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Seat []byte   `json:"seat"`
		Pass []byte   `json:"pass"`
		Want [][]byte `json:"want"`
	}
	if !decodeStory(w, r, &in) {
		return
	}
	if len(in.Want) > 50 {
		fail(w, http.StatusBadRequest, "bad_request")
		return
	}
	out, err := s.Stories.Fetch(id, in.Seat, in.Pass, in.Want)
	if err != nil {
		storyFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// storyUnlock raises a story's limit for a purchase Apple signed, for this app, for one of the two unlocks, with
// the story's id as its appAccountToken, and not revoked.
func (s *Server) storyUnlock(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Transaction string `json:"transaction"`
	}
	if !decodeStory(w, r, &in) {
		return
	}
	if s.StoreKit == nil {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return
	}
	tx, err := s.StoreKit.VerifyTransaction(in.Transaction)
	limit, known := StoryProducts[tx.ProductID]
	if err != nil || !known || tx.RevocationDate != 0 || !strings.EqualFold(tx.AppAccountToken, StoryAccountToken(id)) {
		fail(w, http.StatusForbidden, "bad_transaction")
		return
	}
	storyDone(w, s.Stories.Unlock(id, s.Stories.TransactionHash(tx.TransactionID), limit))
}

// storyNotification takes App Store Server Notifications V2. A refund or revocation drops the unlock it names.
func (s *Server) storyNotification(w http.ResponseWriter, r *http.Request) {
	var in struct {
		SignedPayload string `json:"signedPayload"`
	}
	if !decodeStory(w, r, &in) {
		return
	}
	if s.StoreKit == nil {
		fail(w, http.StatusServiceUnavailable, "disabled")
		return
	}
	n, err := s.StoreKit.VerifyNotification(in.SignedPayload)
	if err != nil {
		fail(w, http.StatusForbidden, "bad_notification")
		return
	}
	if (n.Type == "REFUND" || n.Type == "REVOKE") && n.Transaction.TransactionID != "" {
		if err := s.Stories.Revoke(s.Stories.TransactionHash(n.Transaction.TransactionID)); err != nil {
			fail(w, http.StatusInternalServerError, "internal")
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// StoryAccountToken is a story id written as a UUID, the appAccountToken its unlock purchases carry.
func StoryAccountToken(id string) string {
	if len(id) != 32 {
		return ""
	}
	return id[0:8] + "-" + id[8:12] + "-" + id[12:16] + "-" + id[16:20] + "-" + id[20:32]
}
