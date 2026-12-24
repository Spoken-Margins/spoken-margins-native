// Package storekit verifies Apple's signed StoreKit JWS (#851, docs/design/story-protocol.md section 7): a
// purchase's signed transaction, the app's signed app transaction and App Store Server Notifications V2.
//
// Apple's App Store Server Library has no Go version, so this does what it does with the standard library:
// ES256 over the JWS, the x5c chain up to a trusted root (Apple Root CA G3 in production), Apple's marker
// extensions on the leaf and the intermediate, and the bundle id. The tests sign with a chain they make, carrying
// the same extensions under a test root.
package storekit

import (
	"crypto/ecdsa"
	"crypto/sha256"
	_ "embed"
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"math/big"
	"strings"
	"time"

	"crypto/x509"
)

//go:embed AppleRootCA-G3.pem
var appleRootG3 []byte

var (
	// oidLeaf marks a certificate Apple uses to sign App Store data; oidIntermediate marks Apple's
	// Worldwide Developer Relations intermediate. Apple's own library checks both.
	oidLeaf         = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidIntermediate = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}

	ErrInvalid = errors.New("storekit: signed data does not verify")
	ErrBundle  = errors.New("storekit: signed for another app")
	// ErrEnvironment is a purchase from another App Store environment: a Sandbox or Xcode purchase, which costs
	// a tester nothing, offered to a production server.
	ErrEnvironment = errors.New("storekit: signed in another environment")
)

// Verifier checks JWS against a set of roots. Now is the time a chain is checked at.
type Verifier struct {
	Roots    *x509.CertPool
	BundleID string
	// Environment, when set, is the only App Store environment accepted ("Production" or "Sandbox"). Apple's
	// own verifier is made for one environment the same way.
	Environment string
	Now         func() time.Time
}

func (v *Verifier) environment(env string) error {
	if v.Environment != "" && env != v.Environment {
		return ErrEnvironment
	}
	return nil
}

// AppleRoots is a pool holding Apple Root CA G3, the root of App Store signing.
func AppleRoots() *x509.CertPool {
	pool := x509.NewCertPool()
	block, _ := pem.Decode(appleRootG3)
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		panic("storekit: embedded Apple root does not parse: " + err.Error())
	}
	pool.AddCert(cert)
	return pool
}

func hasExtension(cert *x509.Certificate, oid asn1.ObjectIdentifier) bool {
	for _, ext := range cert.Extensions {
		if ext.Id.Equal(oid) {
			return true
		}
	}
	return false
}

// Decode verifies a compact JWS and unmarshals its payload into out.
func (v *Verifier) Decode(jws string, out any) error {
	parts := strings.Split(jws, ".")
	if len(parts) != 3 || v.Roots == nil {
		return ErrInvalid
	}
	headerJSON, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return ErrInvalid
	}
	var header struct {
		Alg string   `json:"alg"`
		X5c []string `json:"x5c"`
	}
	if json.Unmarshal(headerJSON, &header) != nil || header.Alg != "ES256" || len(header.X5c) < 2 {
		return ErrInvalid
	}
	certs := make([]*x509.Certificate, len(header.X5c))
	for i, c := range header.X5c {
		der, err := base64.StdEncoding.DecodeString(c)
		if err != nil {
			return ErrInvalid
		}
		if certs[i], err = x509.ParseCertificate(der); err != nil {
			return ErrInvalid
		}
	}
	leaf, intermediate := certs[0], certs[1]
	if !hasExtension(leaf, oidLeaf) || !hasExtension(intermediate, oidIntermediate) {
		return ErrInvalid
	}
	intermediates := x509.NewCertPool()
	intermediates.AddCert(intermediate)
	now := time.Now
	if v.Now != nil {
		now = v.Now
	}
	if _, err := leaf.Verify(x509.VerifyOptions{
		Roots: v.Roots, Intermediates: intermediates, CurrentTime: now(),
		KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny},
	}); err != nil {
		return ErrInvalid
	}
	key, ok := leaf.PublicKey.(*ecdsa.PublicKey)
	if !ok {
		return ErrInvalid
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil || len(sig) != 64 {
		return ErrInvalid
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if !ecdsa.Verify(key, digest[:], new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:])) {
		return ErrInvalid
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil || json.Unmarshal(payload, out) != nil {
		return ErrInvalid
	}
	return nil
}

// Transaction is the part of a signed transaction the stories use.
type Transaction struct {
	TransactionID         string `json:"transactionId"`
	OriginalTransactionID string `json:"originalTransactionId"`
	BundleID              string `json:"bundleId"`
	ProductID             string `json:"productId"`
	AppAccountToken       string `json:"appAccountToken"`
	RevocationDate        int64  `json:"revocationDate,omitempty"`
	Environment           string `json:"environment"`
}

// VerifyTransaction checks a signed transaction for this app.
func (v *Verifier) VerifyTransaction(jws string) (Transaction, error) {
	var tx Transaction
	if err := v.Decode(jws, &tx); err != nil {
		return Transaction{}, err
	}
	if tx.BundleID != v.BundleID {
		return Transaction{}, ErrBundle
	}
	if tx.TransactionID == "" {
		return Transaction{}, ErrInvalid
	}
	if err := v.environment(tx.Environment); err != nil {
		return Transaction{}, err
	}
	return tx, nil
}

// AppTransaction is the part of the app's signed app transaction the stories use.
type AppTransaction struct {
	AppTransactionID string `json:"appTransactionId"`
	BundleID         string `json:"bundleId"`
	Environment      string `json:"environment"`
}

// VerifyAppTransaction checks the app's signed app transaction.
func (v *Verifier) VerifyAppTransaction(jws string) (AppTransaction, error) {
	var at AppTransaction
	if err := v.Decode(jws, &at); err != nil {
		return AppTransaction{}, err
	}
	if at.BundleID != v.BundleID {
		return AppTransaction{}, ErrBundle
	}
	if at.AppTransactionID == "" {
		return AppTransaction{}, ErrInvalid
	}
	if err := v.environment(at.Environment); err != nil {
		return AppTransaction{}, err
	}
	return at, nil
}

// Notification is an App Store Server Notification V2 with its transaction verified.
type Notification struct {
	Type        string
	Transaction Transaction
}

// VerifyNotification checks a notification's signedPayload and the signed transaction inside it.
func (v *Verifier) VerifyNotification(signedPayload string) (Notification, error) {
	var payload struct {
		NotificationType string `json:"notificationType"`
		Data             struct {
			BundleID              string `json:"bundleId"`
			Environment           string `json:"environment"`
			SignedTransactionInfo string `json:"signedTransactionInfo"`
		} `json:"data"`
	}
	if err := v.Decode(signedPayload, &payload); err != nil {
		return Notification{}, err
	}
	if payload.Data.BundleID != v.BundleID {
		return Notification{}, ErrBundle
	}
	if err := v.environment(payload.Data.Environment); err != nil {
		return Notification{}, err
	}
	out := Notification{Type: payload.NotificationType}
	if payload.Data.SignedTransactionInfo != "" {
		tx, err := v.VerifyTransaction(payload.Data.SignedTransactionInfo)
		if err != nil {
			return Notification{}, err
		}
		out.Transaction = tx
	}
	return out, nil
}
