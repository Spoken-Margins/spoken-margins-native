// Package storekittest makes a test App Store signing chain for tests: a root, an intermediate and a leaf that
// carry Apple's marker extensions, and a signer for compact JWS. It is never Apple's chain, so nothing it signs
// verifies against the production root.
package storekittest

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"testing"
	"time"
)

var (
	oidLeaf         = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidIntermediate = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}
)

// Chain is a test signing chain.
type Chain struct {
	Root, Intermediate, Leaf []byte
	RootCert                 *x509.Certificate
	leafKey                  *ecdsa.PrivateKey
}

func cert(t testing.TB, tmpl, parent *x509.Certificate, pub *ecdsa.PublicKey, signer *ecdsa.PrivateKey) []byte {
	t.Helper()
	der, err := x509.CreateCertificate(rand.Reader, tmpl, parent, pub, signer)
	if err != nil {
		t.Fatal(err)
	}
	return der
}

// New makes a chain valid for an hour either side of now. leafMarker and intermediateMarker choose whether the
// leaf and the intermediate carry Apple's marker extensions.
func New(t testing.TB, leafMarker, intermediateMarker bool) Chain {
	t.Helper()
	now := time.Now()
	key := func() *ecdsa.PrivateKey { k, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader); return k }
	rootKey, interKey, leafKey := key(), key(), key()
	rootTmpl := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Test Root"},
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour), IsCA: true, BasicConstraintsValid: true,
		KeyUsage: x509.KeyUsageCertSign}
	rootDER := cert(t, rootTmpl, rootTmpl, &rootKey.PublicKey, rootKey)
	rootCert, _ := x509.ParseCertificate(rootDER)
	interTmpl := &x509.Certificate{SerialNumber: big.NewInt(2), Subject: pkix.Name{CommonName: "Test Intermediate"},
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour), IsCA: true, BasicConstraintsValid: true,
		KeyUsage: x509.KeyUsageCertSign}
	if intermediateMarker {
		interTmpl.ExtraExtensions = []pkix.Extension{{Id: oidIntermediate, Value: []byte{5, 0}}}
	}
	interDER := cert(t, interTmpl, rootCert, &interKey.PublicKey, rootKey)
	interCert, _ := x509.ParseCertificate(interDER)
	leafTmpl := &x509.Certificate{SerialNumber: big.NewInt(3), Subject: pkix.Name{CommonName: "Test Leaf"},
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature}
	if leafMarker {
		leafTmpl.ExtraExtensions = []pkix.Extension{{Id: oidLeaf, Value: []byte{5, 0}}}
	}
	leafDER := cert(t, leafTmpl, interCert, &leafKey.PublicKey, interKey)
	return Chain{Root: rootDER, Intermediate: interDER, Leaf: leafDER, RootCert: rootCert, leafKey: leafKey}
}

// Roots is a pool holding only this chain's root.
func (c Chain) Roots() *x509.CertPool {
	pool := x509.NewCertPool()
	pool.AddCert(c.RootCert)
	return pool
}

// Sign makes a compact ES256 JWS of payload with this chain in x5c.
func (c Chain) Sign(t testing.TB, payload any) string {
	t.Helper()
	header, _ := json.Marshal(map[string]any{"alg": "ES256", "x5c": []string{
		base64.StdEncoding.EncodeToString(c.Leaf),
		base64.StdEncoding.EncodeToString(c.Intermediate),
		base64.StdEncoding.EncodeToString(c.Root),
	}})
	body, _ := json.Marshal(payload)
	signing := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(body)
	digest := sha256.Sum256([]byte(signing))
	r, s, err := ecdsa.Sign(rand.Reader, c.leafKey, digest[:])
	if err != nil {
		t.Fatal(err)
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return signing + "." + base64.RawURLEncoding.EncodeToString(sig)
}
