package api_test

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/tokens"
)

// Each guard here could be removed with every other test still green (#7267).

// Maps tokens are the one other attested route. An Android install asking for them is turned away by the
// scope check, not by whatever the tokens handler makes of an empty body.
func TestAndroidMayNotAskForTokens(t *testing.T) {
	r := newAndroidRig(t)
	issuer, err := tokens.Open(filepath.Join(r.stateDir, "tokens"))
	if err != nil {
		t.Fatal(err)
	}
	r.srv.Tokens = issuer
	if _, err := config.Set(r.configPath, config.ServiceTokens, true); err != nil {
		t.Fatal(err)
	}
	p := newAndroidPhone(t, r)
	if status, out := p.register(t, good); status != 201 {
		t.Fatalf("register: %d %v", status, out)
	}
	if status, out := p.signed(t, api.PathTokens); status != 403 || out["error"] != "not_available" {
		t.Errorf("tokens from Android: %d %v, want 403 not_available", status, out)
	}
}

// registerWith registers p with a challenge of the test's choosing and an integrity verdict that matches it.
func (p *androidPhone) registerWith(t *testing.T, challenge string) (int, map[string]any) {
	t.Helper()
	public := base64.StdEncoding.EncodeToString(p.public)
	body, _ := json.Marshal(map[string]string{
		"publicKey": public, "challenge": challenge, "integrityToken": good(api.AndroidRequestHash(public, challenge)),
	})
	return p.post(t, api.PathAndroidRegister, nil, body)
}

func TestAndroidRegistrationTakesOnlyTheServersChallengeOnce(t *testing.T) {
	r := newAndroidRig(t)
	never := base64.StdEncoding.EncodeToString([]byte("a challenge the server never gave"))
	if status, out := newAndroidPhone(t, r).registerWith(t, never); status != 400 || out["error"] != "challenge_expired" {
		t.Errorf("a challenge never issued: %d %v, want 400 challenge_expired", status, out)
	}
	first := newAndroidPhone(t, r)
	_, c := first.post(t, "/api/v1/attest/challenge", nil, nil)
	challenge, _ := c["challenge"].(string)
	if status, out := first.registerWith(t, challenge); status != 201 {
		t.Fatalf("register: %d %v", status, out)
	}
	if status, out := newAndroidPhone(t, r).registerWith(t, challenge); status != 400 || out["error"] != "challenge_expired" {
		t.Errorf("a challenge already used: %d %v, want 400 challenge_expired", status, out)
	}
}

// An upload is spooled to a file in SpoolDir; nothing may stay there, or the disk fills and links answer busy.
func TestTheSpoolFolderIsEmptyAfterAStoredAndARefusedUpload(t *testing.T) {
	c := newReplyHarness(t)
	c.srv.SpoolDir = t.TempDir()
	empty := func(when string) {
		t.Helper()
		left, err := os.ReadDir(c.srv.SpoolDir)
		if err != nil {
			t.Fatal(err)
		}
		if len(left) != 0 {
			t.Errorf("%s: %d file(s) left in the spool folder, such as %s", when, len(left), left[0].Name())
		}
	}
	c.uploaded(nil)
	empty("after a stored upload")
	data, contentType := multipartLink(t, [][2][]byte{{[]byte("packet"), linkPacket}, {[]byte("preview"), []byte("not sealed")}})
	if r := c.req("POST", api.PathLinks, data, "", "", map[string]string{"Content-Type": contentType}); r.code != 400 {
		t.Fatalf("refused upload: %d %s", r.code, r.body)
	}
	empty("after a refused upload")
}

// Closing a reply box counts against the network's hourly club writes, like every other write to a box.
func TestClosingAReplyBoxIsLimitedPerHour(t *testing.T) {
	c := newReplyHarness(t)
	c.srv.ClubWritesPerIPPerHour = 2
	v := loadReplyVector(t)
	c.uploaded(vectorHeaders(v))
	closePath := api.PathClubs + "/" + v.ID + "/close"
	for i := range 2 {
		if r := c.req("POST", closePath, nil, v.ReadProof, "", nil); r.code != 200 {
			t.Fatalf("close %d: %d %s", i+1, r.code, r.body)
		}
	}
	if r := c.req("POST", closePath, nil, v.ReadProof, "", nil); r.code != 429 || r.errCode() != "rate_limited" {
		t.Errorf("close past the hourly limit: %d %s, want 429 rate_limited", r.code, r.body)
	}
}

// liveContent is every link file that still holds something a sender uploaded. A removed link keeps only
// its tombstone, meta.json.
func liveContent(t *testing.T, stateDir string) []string {
	t.Helper()
	var left []string
	for _, name := range []string{"packet", "preview", "reply"} {
		found, err := filepath.Glob(filepath.Join(stateDir, "links", "*", name+"*"))
		if err != nil {
			t.Fatal(err)
		}
		left = append(left, found...)
	}
	return left
}

// A link made with a permit that cannot be tied to its sender is nobody's to strike, so it does not stand.
func TestALinkThatCannotBeTiedToItsSenderIsRemoved(t *testing.T) {
	r := newSenderRig(t)
	permit := r.permit(t)
	// Bind writes into senders/bindings; a file where the folder was makes that write, and only it, fail.
	bindings := filepath.Join(r.stateDir, "senders", "bindings")
	if err := os.RemoveAll(bindings); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(bindings, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if status, _, code := r.upload(t, permit); status != 500 {
		t.Fatalf("upload: %d %s, want 500", status, code)
	}
	if made, _ := filepath.Glob(filepath.Join(r.stateDir, "links", "*", "meta.json")); len(made) != 1 {
		t.Fatalf("%d links were made, want the 1 that has to be removed", len(made))
	}
	if left := liveContent(t, r.stateDir); len(left) != 0 {
		t.Errorf("the untied link is still stored: %v", left)
	}
}

// fullAfterTheLink leaves room for the vector's link and not one byte more, so Links.PutReply fails.
func fullAfterTheLink(c *clubHarness) {
	c.srv.Links.MaxTotalBytes = int64(len(linkPacket) + len(linkPreview))
}

// A box whose link never got its reply part is one nobody can post to, so it is removed.
func TestAReplyBoxWhosePartCannotBeStoredIsRemoved(t *testing.T) {
	c := newReplyHarness(t)
	v := loadReplyVector(t)
	fullAfterTheLink(c)
	_, out := c.uploaded(vectorHeaders(v))
	if _, ok := out["replyBox"]; ok {
		t.Fatalf("201 body %v says there is a reply box", out)
	}
	if c.srv.Clubs.Box(v.ID).Exists {
		t.Error("the half-made reply box is still there")
	}
}

// An audience link exists for its answers, so without a box it is not left standing.
func TestAnAudienceLinkWithNoReplyBoxIsRemoved(t *testing.T) {
	owner := newOwnerKey(t)
	c := audienceHarness(t, owner)
	v := loadReplyVector(t)
	fullAfterTheLink(c)
	if r := c.uploadWith(owner.signed(t, v, 15, 3, c.clock.Now(), nonce(t))); r.code != 503 || r.errCode() != "replies_off" {
		t.Fatalf("upload: %d %s, want 503 replies_off", r.code, r.body)
	}
	if n := linkCount(t, c); n != 1 {
		t.Fatalf("%d links were made, want the 1 that has to be removed", n)
	}
	if left := liveContent(t, c.stateDir); len(left) != 0 {
		t.Errorf("the audience link with no box is still stored: %v", left)
	}
}
