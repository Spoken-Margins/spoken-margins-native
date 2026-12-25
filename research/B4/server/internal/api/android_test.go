package api_test

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/appattest"
	"spokenmargins.dev/bridge/internal/playintegrity"
)

// fakeIntegrity accepts the token "good:<requestHash>" and nothing else.
type fakeIntegrity struct{}

func (fakeIntegrity) Verify(_ context.Context, token, requestHash string, _ time.Time) error {
	if token == "good:"+requestHash {
		return nil
	}
	return playintegrity.ErrRejected
}

type androidPhone struct {
	r       *senderRig
	key     *ecdsa.PrivateKey
	public  []byte
	counter uint32
	// phone is Android's ID for the app, hashed: the same after a reinstall.
	phone string
}

func newAndroidPhone(t *testing.T, r *senderRig) *androidPhone {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	public, err := appattest.MarshalPublicKey(&key.PublicKey)
	if err != nil {
		t.Fatal(err)
	}
	return &androidPhone{r: r, key: key, public: public, phone: strings.Repeat("ab", 32)}
}

func (p *androidPhone) post(t *testing.T, path string, headers map[string]string, body []byte) (int, map[string]any) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodPost, p.r.http.URL+path, bytes.NewReader(body))
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	out := map[string]any{}
	data, _ := io.ReadAll(resp.Body)
	json.Unmarshal(data, &out)
	return resp.StatusCode, out
}

func (p *androidPhone) register(t *testing.T, token func(hash string) string) (int, map[string]any) {
	t.Helper()
	_, c := p.post(t, "/api/v1/attest/challenge", nil, nil)
	challenge, _ := c["challenge"].(string)
	public := base64.StdEncoding.EncodeToString(p.public)
	body, _ := json.Marshal(map[string]string{
		"publicKey": public, "challenge": challenge, "integrityToken": token(api.AndroidRequestHash(public, challenge)),
	})
	return p.post(t, api.PathAndroidRegister, nil, body)
}

func good(hash string) string { return "good:" + hash }

func (p *androidPhone) signed(t *testing.T, path string) (int, map[string]any) {
	t.Helper()
	p.counter++
	unix := p.r.now.Unix()
	var sent []byte
	if path == api.PathLinkSender {
		sent = []byte(`{"phone":"` + p.phone + `"}`)
	}
	count := binary.BigEndian.AppendUint32(nil, p.counter)
	digest := sha256.Sum256(append(api.ClientData("POST", path, unix, sent), count...))
	sig, err := ecdsa.SignASN1(rand.Reader, p.key, digest[:])
	if err != nil {
		t.Fatal(err)
	}
	id := sha256.Sum256(p.public)
	return p.post(t, path, map[string]string{
		api.HeaderKeyID:     base64.StdEncoding.EncodeToString(id[:]),
		api.HeaderAssertion: base64.StdEncoding.EncodeToString(append(count, sig...)),
		api.HeaderTime:      strconv.FormatInt(unix, 10),
	}, sent)
}

func newAndroidRig(t *testing.T) *senderRig {
	r := newSenderRig(t)
	r.srv.Integrity = fakeIntegrity{}
	return r
}

func TestAndroidIsRefusedUnlessConfigured(t *testing.T) {
	r := newSenderRig(t)
	if status, out := newAndroidPhone(t, r).register(t, good); status != 503 || out["error"] != "disabled" {
		t.Fatalf("got %d %v", status, out)
	}
}

func TestAndroidRegistersOnlyWithAVerdictForThisKeyAndChallenge(t *testing.T) {
	r := newAndroidRig(t)
	p := newAndroidPhone(t, r)
	if status, out := p.register(t, func(string) string { return "good:another-request" }); status != 401 || out["error"] != "invalid_attestation" {
		t.Fatalf("a verdict for another request: %d %v", status, out)
	}
	if status, out := p.signed(t, api.PathLinkSender); status != 401 || out["error"] != "unknown_key" {
		t.Fatalf("an unregistered key: %d %v", status, out)
	}
	if status, out := p.register(t, good); status != 201 {
		t.Fatalf("register: %d %v", status, out)
	}
}

func TestAndroidSenderGetsAPermitAndReplaysAreRefused(t *testing.T) {
	r := newAndroidRig(t)
	p := newAndroidPhone(t, r)
	p.register(t, good)
	status, out := p.signed(t, api.PathLinkSender)
	if status != 200 || out["permit"] == nil {
		t.Fatalf("check: %d %v", status, out)
	}
	p.counter--
	if status, out := p.signed(t, api.PathLinkSender); status != 401 || out["error"] != "invalid_assertion" {
		t.Fatalf("replayed counter: %d %v", status, out)
	}
	// A signature from another key, under this key's id, is refused.
	other := newAndroidPhone(t, r)
	p.key = other.key
	if status, out := p.signed(t, api.PathLinkSender); status != 401 || out["error"] != "invalid_assertion" {
		t.Fatalf("another key: %d %v", status, out)
	}
}

func TestAndroidMayOnlyPingAndAskToShare(t *testing.T) {
	r := newAndroidRig(t)
	p := newAndroidPhone(t, r)
	p.register(t, good)
	if status, out := p.signed(t, "/api/v1/ping"); status != 200 {
		t.Fatalf("ping: %d %v", status, out)
	}
	// Switching Android off stops an install already registered.
	r.srv.Integrity = nil
	if status, out := p.signed(t, api.PathLinkSender); status != 503 {
		t.Fatalf("switched off: %d %v", status, out)
	}
}

func TestANewAndroidInstallMakesThreeLinksADay(t *testing.T) {
	r := newAndroidRig(t)
	r.srv.RequireLinkPermit = true
	p := newAndroidPhone(t, r)
	p.register(t, good)
	var held []string
	for range 4 {
		_, out := p.signed(t, api.PathLinkSender)
		permit, _ := out["permit"].(string)
		held = append(held, permit)
	}
	// Four permits held at once still make only three links.
	for i, permit := range held {
		status, _, code := r.upload(t, permit)
		if want := map[bool]int{true: 201, false: 429}[i < 3]; status != want {
			t.Fatalf("link %d: %d %v", i+1, status, code)
		}
	}
	if _, out := p.signed(t, api.PathLinkSender); out["dailyLimit"] != true || out["permit"] != nil {
		t.Fatalf("after the limit: %v", out)
	}
	// The next day it can share again, and after a week it can make more.
	r.now = r.now.Add(8 * 24 * time.Hour)
	for i := range 10 {
		_, out := p.signed(t, api.PathLinkSender)
		permit, _ := out["permit"].(string)
		if status, _, code := r.upload(t, permit); status != 201 {
			t.Fatalf("after a week, link %d: %d %v", i+1, status, code)
		}
	}
	if _, out := p.signed(t, api.PathLinkSender); out["dailyLimit"] != true {
		t.Fatalf("after ten: %v", out)
	}
}

// A reported phone stays paused after the app is deleted and installed again, which makes a new key.
func TestAndroidStrikesOutlastAReinstall(t *testing.T) {
	r := newAndroidRig(t)
	p := newAndroidPhone(t, r)
	p.register(t, good)
	for i := range 2 {
		_, out := p.signed(t, api.PathLinkSender)
		permit, _ := out["permit"].(string)
		status, id, code := r.upload(t, permit)
		if status != 201 {
			t.Fatalf("link %d: %d %v", i, status, code)
		}
		r.report(t, id, "harassment")
	}
	again := newAndroidPhone(t, r)
	again.register(t, good)
	if _, out := again.signed(t, api.PathLinkSender); out["sharingAllowed"] != false || out["permit"] != nil {
		t.Fatalf("after a reinstall: %v", out)
	}
	other := newAndroidPhone(t, r)
	other.phone = strings.Repeat("cd", 32)
	other.register(t, good)
	if _, out := other.signed(t, api.PathLinkSender); out["permit"] == nil {
		t.Fatalf("another phone: %v", out)
	}
}
