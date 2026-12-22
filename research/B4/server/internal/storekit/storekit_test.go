package storekit

import (
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"errors"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/storekit/storekittest"
)

type chain struct{ storekittest.Chain }

func newChain(t *testing.T, leafMarker, intermediateMarker bool) chain {
	return chain{storekittest.New(t, leafMarker, intermediateMarker)}
}

func (c chain) sign(t *testing.T, payload any) string { return c.Sign(t, payload) }

func (c chain) verifier() *Verifier {
	return &Verifier{Roots: c.Roots(), BundleID: "com.spokenmargins.native"}
}

func tx(token string) map[string]any {
	return map[string]any{"transactionId": "2000000001", "originalTransactionId": "2000000001", "bundleId": "com.spokenmargins.native",
		"productId": "sm.story.room25", "appAccountToken": token, "environment": "Sandbox"}
}

func TestATransactionFromTheTrustedChainVerifies(t *testing.T) {
	c := newChain(t, true, true)
	got, err := c.verifier().VerifyTransaction(c.sign(t, tx("ce7a0dff-efeb-6f96-a4a5-9564b53d00f2")))
	if err != nil || got.ProductID != "sm.story.room25" || got.AppAccountToken != "ce7a0dff-efeb-6f96-a4a5-9564b53d00f2" {
		t.Fatalf("%+v %v", got, err)
	}
}

// Done when 4: a forged transaction doesn't verify, whether it is signed under another root, missing Apple's
// markers, altered after signing, or for another app.
func TestAForgedTransactionIsRefused(t *testing.T) {
	trusted := newChain(t, true, true)
	forger := newChain(t, true, true)
	if _, err := trusted.verifier().VerifyTransaction(forger.sign(t, tx("x"))); !errors.Is(err, ErrInvalid) {
		t.Fatalf("another root: %v", err)
	}
	noLeafMarker := newChain(t, false, true)
	if _, err := noLeafMarker.verifier().VerifyTransaction(noLeafMarker.sign(t, tx("x"))); !errors.Is(err, ErrInvalid) {
		t.Fatalf("no leaf marker: %v", err)
	}
	noInterMarker := newChain(t, true, false)
	if _, err := noInterMarker.verifier().VerifyTransaction(noInterMarker.sign(t, tx("x"))); !errors.Is(err, ErrInvalid) {
		t.Fatalf("no intermediate marker: %v", err)
	}
	jws := trusted.sign(t, tx("x"))
	parts := splitJWS(jws)
	other, _ := json.Marshal(map[string]any{"transactionId": "2000000001", "bundleId": "com.spokenmargins.native",
		"productId": "sm.story.room100", "appAccountToken": "x"})
	altered := parts[0] + "." + base64.RawURLEncoding.EncodeToString(other) + "." + parts[2]
	if _, err := trusted.verifier().VerifyTransaction(altered); !errors.Is(err, ErrInvalid) {
		t.Fatalf("altered payload: %v", err)
	}
	wrongApp := tx("x")
	wrongApp["bundleId"] = "com.example.other"
	if _, err := trusted.verifier().VerifyTransaction(trusted.sign(t, wrongApp)); !errors.Is(err, ErrBundle) {
		t.Fatalf("another app: %v", err)
	}
	for _, bad := range []string{"", "a.b", "a.b.c", parts[0] + "." + parts[1] + ".AAAA"} {
		if _, err := trusted.verifier().VerifyTransaction(bad); !errors.Is(err, ErrInvalid) {
			t.Fatalf("%q: %v", bad, err)
		}
	}
	if _, err := (&Verifier{BundleID: "com.spokenmargins.native"}).VerifyTransaction(jws); !errors.Is(err, ErrInvalid) {
		t.Fatalf("no roots: %v", err)
	}
}

func TestAnExpiredChainIsRefused(t *testing.T) {
	c := newChain(t, true, true)
	v := c.verifier()
	v.Now = func() time.Time { return time.Now().Add(48 * time.Hour) }
	if _, err := v.VerifyTransaction(c.sign(t, tx("x"))); !errors.Is(err, ErrInvalid) {
		t.Fatalf("expired: %v", err)
	}
}

func TestAppTransactionAndNotification(t *testing.T) {
	c := newChain(t, true, true)
	at, err := c.verifier().VerifyAppTransaction(c.sign(t, map[string]any{"appTransactionId": "704", "bundleId": "com.spokenmargins.native"}))
	if err != nil || at.AppTransactionID != "704" {
		t.Fatalf("%+v %v", at, err)
	}
	if _, err := c.verifier().VerifyAppTransaction(c.sign(t, map[string]any{"bundleId": "com.spokenmargins.native"})); !errors.Is(err, ErrInvalid) {
		t.Fatalf("no id: %v", err)
	}
	inner := c.sign(t, tx("tok"))
	n, err := c.verifier().VerifyNotification(c.sign(t, map[string]any{"notificationType": "REFUND",
		"data": map[string]any{"bundleId": "com.spokenmargins.native", "signedTransactionInfo": inner}}))
	if err != nil || n.Type != "REFUND" || n.Transaction.TransactionID != "2000000001" {
		t.Fatalf("%+v %v", n, err)
	}
	forger := newChain(t, true, true)
	if _, err := c.verifier().VerifyNotification(c.sign(t, map[string]any{"notificationType": "REFUND",
		"data": map[string]any{"bundleId": "com.spokenmargins.native", "signedTransactionInfo": forger.sign(t, tx("tok"))}})); !errors.Is(err, ErrInvalid) {
		t.Fatalf("a forged inner transaction: %v", err)
	}
}

func TestTheEmbeddedAppleRootParses(t *testing.T) {
	pool := AppleRoots()
	if pool == nil {
		t.Fatal("no pool")
	}
	if _, err := asn1.Marshal(oidLeaf); err != nil {
		t.Fatal(err)
	}
}

func splitJWS(s string) []string {
	out := []string{}
	start := 0
	for i := range len(s) {
		if s[i] == '.' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}
