// Package playintegrity checks Google's Play Integrity verdict for an Android install, the counterpart of
// package appattest for iPhones (decision of 2026-11-05). The app asks Play Services for a token bound to a
// hash of its new public key, and the server has Google decode it. Only the Play-installed, Play-signed app on
// a phone that passes device integrity is accepted; a sideloaded or re-signed copy is not.
//
// A token is passed straight through to Google and never kept, logged or put in an error.
package playintegrity

import (
	"bytes"
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	// BaseURL is Google's API. Tests point Client.BaseURL at a fake.
	BaseURL = "https://playintegrity.googleapis.com"

	scope = "https://www.googleapis.com/auth/playintegrity"

	// maxAge is how old a token's request may be: the app asks for it and registers at once.
	maxAge   = 5 * time.Minute
	maxReply = 64 << 10
)

var (
	// ErrRejected is a token Google refused to decode, or a verdict that does not prove this app.
	ErrRejected = errors.New("playintegrity: not proven")
	// ErrUnavailable means Google could not answer, or refused the server's own credentials.
	ErrUnavailable = errors.New("playintegrity: unavailable")
)

// Verdict is the part of Google's tokenPayloadExternal the server reads.
type Verdict struct {
	RequestDetails struct {
		RequestPackageName string `json:"requestPackageName"`
		RequestHash        string `json:"requestHash"`
		TimestampMillis    string `json:"timestampMillis"`
	} `json:"requestDetails"`
	AppIntegrity struct {
		AppRecognitionVerdict   string   `json:"appRecognitionVerdict"`
		PackageName             string   `json:"packageName"`
		CertificateSha256Digest []string `json:"certificateSha256Digest"`
	} `json:"appIntegrity"`
	DeviceIntegrity struct {
		DeviceRecognitionVerdict []string `json:"deviceRecognitionVerdict"`
	} `json:"deviceIntegrity"`
	AccountDetails struct {
		AppLicensingVerdict string `json:"appLicensingVerdict"`
	} `json:"accountDetails"`
}

// Client decodes tokens as a service account of the Google Cloud project linked to the app.
type Client struct {
	PackageName string
	// CertDigests are the accepted signing certificates, as Google reports them (base64url, no padding):
	// Play's app signing certificate, not the upload key.
	CertDigests []string
	// BaseURL is the package's BaseURL when empty.
	BaseURL string
	HTTP    *http.Client

	email    string
	key      *rsa.PrivateKey
	tokenURL string

	mu      sync.Mutex
	access  string
	expires time.Time
}

// New reads a service account's JSON key and the accepted certificate fingerprints, written as Play Console
// shows them (hex, with or without colons).
func New(serviceAccountJSON []byte, packageName string, fingerprints []string) (*Client, error) {
	var account struct {
		Email    string `json:"client_email"`
		Key      string `json:"private_key"`
		TokenURI string `json:"token_uri"`
	}
	if err := json.Unmarshal(serviceAccountJSON, &account); err != nil || account.Email == "" || account.TokenURI == "" {
		return nil, errors.New("playintegrity: not a service account key file")
	}
	block, _ := pem.Decode([]byte(account.Key))
	if block == nil {
		return nil, errors.New("playintegrity: the key file holds no private key")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	key, ok := parsed.(*rsa.PrivateKey)
	if err != nil || !ok {
		return nil, errors.New("playintegrity: the private key is not an RSA key")
	}
	if packageName == "" || len(fingerprints) == 0 {
		return nil, errors.New("playintegrity: a package name and a signing certificate fingerprint are needed")
	}
	c := &Client{PackageName: packageName, email: account.Email, key: key, tokenURL: account.TokenURI}
	for _, f := range fingerprints {
		raw, err := hex.DecodeString(strings.ReplaceAll(strings.TrimSpace(f), ":", ""))
		if err != nil || len(raw) != sha256.Size {
			return nil, errors.New("playintegrity: a certificate fingerprint is 32 bytes of hex")
		}
		c.CertDigests = append(c.CertDigests, base64.RawURLEncoding.EncodeToString(raw))
	}
	return c, nil
}

// Verify has Google decode token and checks that it proves this app, on a sound phone, installed from Play,
// for the request whose hash is requestHash.
func (c *Client) Verify(ctx context.Context, token, requestHash string, now time.Time) error {
	v, err := c.decode(ctx, token, now)
	if err != nil {
		return err
	}
	r, a := v.RequestDetails, v.AppIntegrity
	millis, err := strconv.ParseInt(r.TimestampMillis, 10, 64)
	age := now.Sub(time.UnixMilli(millis))
	switch {
	case r.RequestPackageName != c.PackageName, r.RequestHash != requestHash:
		return fmt.Errorf("%w: another request", ErrRejected)
	case err != nil || age > maxAge || age < -maxAge:
		return fmt.Errorf("%w: stale", ErrRejected)
	case a.AppRecognitionVerdict != "PLAY_RECOGNIZED" || a.PackageName != c.PackageName:
		return fmt.Errorf("%w: not the app Play distributes", ErrRejected)
	case !slices.ContainsFunc(a.CertificateSha256Digest, func(d string) bool {
		return slices.Contains(c.CertDigests, strings.TrimRight(d, "="))
	}):
		return fmt.Errorf("%w: signed by another certificate", ErrRejected)
	case !slices.Contains(v.DeviceIntegrity.DeviceRecognitionVerdict, "MEETS_DEVICE_INTEGRITY"):
		return fmt.Errorf("%w: the phone does not pass device integrity", ErrRejected)
	case v.AccountDetails.AppLicensingVerdict != "LICENSED":
		return fmt.Errorf("%w: not installed from Play", ErrRejected)
	}
	return nil
}

func (c *Client) decode(ctx context.Context, token string, now time.Time) (Verdict, error) {
	var out struct {
		Payload *Verdict `json:"tokenPayloadExternal"`
	}
	access, err := c.accessToken(ctx, now)
	if err != nil {
		return Verdict{}, err
	}
	body, _ := json.Marshal(map[string]string{"integrityToken": token})
	base := c.BaseURL
	if base == "" {
		base = BaseURL
	}
	endpoint := base + "/v1/" + url.PathEscape(c.PackageName) + ":decodeIntegrityToken"
	status, data, err := c.post(ctx, endpoint, "application/json", access, body)
	switch {
	case err != nil:
		return Verdict{}, ErrUnavailable
	case status == http.StatusBadRequest:
		return Verdict{}, fmt.Errorf("%w: Google refused the token", ErrRejected)
	case status != http.StatusOK:
		return Verdict{}, fmt.Errorf("%w: HTTP %d", ErrUnavailable, status)
	}
	if json.Unmarshal(data, &out) != nil || out.Payload == nil {
		return Verdict{}, ErrUnavailable
	}
	return *out.Payload, nil
}

// accessToken is the service account's OAuth token, from a signed assertion (RFC 7523), reused until it is
// close to its end.
func (c *Client) accessToken(ctx context.Context, now time.Time) (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.access != "" && now.Before(c.expires) {
		return c.access, nil
	}
	part := func(v any) string {
		b, _ := json.Marshal(v)
		return base64.RawURLEncoding.EncodeToString(b)
	}
	signing := part(map[string]string{"alg": "RS256", "typ": "JWT"}) + "." + part(map[string]any{
		"iss": c.email, "scope": scope, "aud": c.tokenURL, "iat": now.Unix(), "exp": now.Add(time.Hour).Unix(),
	})
	digest := sha256.Sum256([]byte(signing))
	signature, err := rsa.SignPKCS1v15(rand.Reader, c.key, crypto.SHA256, digest[:])
	if err != nil {
		return "", ErrUnavailable
	}
	form := url.Values{
		"grant_type": {"urn:ietf:params:oauth:grant-type:jwt-bearer"},
		"assertion":  {signing + "." + base64.RawURLEncoding.EncodeToString(signature)},
	}
	status, data, err := c.post(ctx, c.tokenURL, "application/x-www-form-urlencoded", "", []byte(form.Encode()))
	var reply struct {
		Access    string `json:"access_token"`
		ExpiresIn int64  `json:"expires_in"`
	}
	if err != nil || status != http.StatusOK || json.Unmarshal(data, &reply) != nil || reply.Access == "" {
		return "", fmt.Errorf("%w: no access token", ErrUnavailable)
	}
	c.access, c.expires = reply.Access, now.Add(time.Duration(reply.ExpiresIn)*time.Second-time.Minute)
	return c.access, nil
}

func (c *Client) post(ctx context.Context, endpoint, contentType, bearer string, body []byte) (int, []byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Content-Type", contentType)
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	client := c.HTTP
	if client == nil {
		client = http.DefaultClient
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxReply))
	return resp.StatusCode, data, err
}
