//go:build go1.26

package stories

import (
	"crypto/ecdh"
	"crypto/hpke"
	"crypto/rand"
	"encoding/hex"
	"testing"
)

// The vector's key copy opens with the follower's key under the suite story-protocol.md section 5 names. crypto/hpke
// is Go 1.26; the module's toolchain is newer, so this always runs in CI.
func TestVectorKeyCopyOpensWithHPKE(t *testing.T) {
	v := loadVector(t)
	priv, err := ecdh.X25519().NewPrivateKey(hx(t, v.Follower.PrivateKeyHex))
	if err != nil {
		t.Fatal(err)
	}
	if hex.EncodeToString(priv.PublicKey().Bytes()) != v.Follower.PublicKeyHex {
		t.Error("follower public key")
	}
	k, err := hpke.NewDHKEMPrivateKey(priv)
	if err != nil {
		t.Fatal(err)
	}
	storyKey, err := hpke.Open(k, hpke.HKDFSHA256(), hpke.AES256GCM(), hx(t, v.KeyCopy.InfoHex), b64(t, v.KeyCopy.SealedBase64))
	if err != nil || hex.EncodeToString(storyKey) != v.StoryKeyHex {
		t.Fatalf("key copy: %v", err)
	}
	other, _ := ecdh.X25519().GenerateKey(rand.Reader)
	ok, _ := hpke.NewDHKEMPrivateKey(other)
	if _, err := hpke.Open(ok, hpke.HKDFSHA256(), hpke.AES256GCM(), hx(t, v.KeyCopy.InfoHex), b64(t, v.KeyCopy.SealedBase64)); err == nil {
		t.Fatal("another key opened the copy")
	}
}
