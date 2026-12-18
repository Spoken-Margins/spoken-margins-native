package audience

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"testing"
	"time"
)

func TestTheBuiltInKeyFileParses(t *testing.T) {
	if _, err := OwnerKeys(); err != nil {
		t.Fatal(err)
	}
}

func TestParseKeys(t *testing.T) {
	pub, _, _ := ed25519.GenerateKey(rand.Reader)
	good := "# comment\n\ned25519 " + base64.StdEncoding.EncodeToString(pub) + "\n"
	if keys, err := ParseKeys(good); err != nil || len(keys) != 1 {
		t.Fatalf("%v %v", keys, err)
	}
	for _, bad := range []string{"rsa AAAA", "ed25519", "ed25519 bm90IGEga2V5", "ed25519 " + base64.StdEncoding.EncodeToString(pub) + " extra"} {
		if _, err := ParseKeys(bad); err == nil {
			t.Errorf("%q parsed", bad)
		}
	}
}

func TestParseClaimHasOneSpelling(t *testing.T) {
	n := "0123456789abcdef0123456789abcdef"
	if c, err := ParseClaim("v1;days=15;reports=3;t=1765000000;n=" + n); err != nil || c.Days != 15 || c.Reports != 3 || c.At.Unix() != 1765000000 {
		t.Fatalf("%+v %v", c, err)
	}
	for _, bad := range []string{
		"", "v2;days=15;reports=3;t=1;n=" + n,
		"v1;reports=3;days=15;t=1;n=" + n, // order matters
		"v1;days=015;reports=3;t=1;n=" + n,
		"v1;days=+15;reports=3;t=1;n=" + n,
		"v1;days=15;reports=3;t=1;n=" + n + ";x=1",
		"v1;days=15;reports=3;t=1;n=0123456789ABCDEF0123456789ABCDEF",
		"v1;days=15;reports=3;t=1;n=0123",
		"v1;days=0;reports=3;t=1;n=" + n,
		"v1;days=31;reports=3;t=1;n=" + n,
		"v1;days=15;reports=1;t=1;n=" + n,
		"v1;days=15;reports=11;t=1;n=" + n,
		"v1; days=15;reports=3;t=1;n=" + n,
	} {
		if _, err := ParseClaim(bad); err == nil {
			t.Errorf("%q parsed", bad)
		}
	}
}

func TestVerifyTakesANonceOnceAndOnlyInTheWindow(t *testing.T) {
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	v := NewVerifier([]ed25519.PublicKey{pub})
	now := time.Unix(1765000000, 0).UTC()
	reply := Reply{ID: "a", ReadHash: "b", PostHash: "c", Part: []byte("d")}
	claim := "v1;days=15;reports=3;t=1765000000;n=0123456789abcdef0123456789abcdef"
	sig := base64.StdEncoding.EncodeToString(ed25519.Sign(priv, Message(claim, []byte("p"), []byte("v"), reply)))
	if _, err := v.Verify(claim, sig, []byte("p"), []byte("v"), reply, now.Add(MaxSkew+time.Second)); err != ErrStale {
		t.Errorf("late: %v", err)
	}
	if _, err := v.Verify(claim, sig, []byte("p"), []byte("other"), reply, now); err != ErrSignature {
		t.Errorf("other preview: %v", err)
	}
	if _, err := v.Verify(claim, sig, []byte("p"), []byte("v"), reply, now); err != nil {
		t.Fatal(err)
	}
	if _, err := v.Verify(claim, sig, []byte("p"), []byte("v"), reply, now.Add(MaxSkew)); err != ErrReplayed {
		t.Errorf("replay: %v", err)
	}
	if _, err := NewVerifier(nil).Verify(claim, sig, []byte("p"), []byte("v"), reply, now); err != ErrNoKey {
		t.Errorf("no key: %v", err)
	}
}
