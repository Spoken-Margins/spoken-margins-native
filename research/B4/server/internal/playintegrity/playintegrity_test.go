package playintegrity

import (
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
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

var (
	now  = time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)
	cert = sha256.Sum256([]byte("play signing certificate"))
)

func good() map[string]any {
	return map[string]any{
		"requestDetails": map[string]any{"requestPackageName": "com.example", "requestHash": "h", "timestampMillis": strconv.FormatInt(now.UnixMilli(), 10)},
		"appIntegrity": map[string]any{"appRecognitionVerdict": "PLAY_RECOGNIZED", "packageName": "com.example",
			"certificateSha256Digest": []string{base64.RawURLEncoding.EncodeToString(cert[:])}},
		"deviceIntegrity": map[string]any{"deviceRecognitionVerdict": []string{"MEETS_DEVICE_INTEGRITY"}},
		"accountDetails":  map[string]any{"appLicensingVerdict": "LICENSED"},
	}
}

// fakeGoogle answers the token and decode calls, checking the service account's signature.
func fakeGoogle(t *testing.T, verdict map[string]any, decodeStatus int) *Client {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/token":
			parts := strings.Split(r.FormValue("assertion"), ".")
			digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
			sig, _ := base64.RawURLEncoding.DecodeString(parts[2])
			if rsa.VerifyPKCS1v15(&key.PublicKey, crypto.SHA256, digest[:], sig) != nil {
				w.WriteHeader(401)
				return
			}
			json.NewEncoder(w).Encode(map[string]any{"access_token": "access", "expires_in": 3600})
		case "/v1/com.example:decodeIntegrityToken":
			if r.Header.Get("Authorization") != "Bearer access" {
				w.WriteHeader(401)
				return
			}
			w.WriteHeader(decodeStatus)
			json.NewEncoder(w).Encode(map[string]any{"tokenPayloadExternal": verdict})
		default:
			w.WriteHeader(404)
		}
	}))
	t.Cleanup(server.Close)
	der, _ := x509.MarshalPKCS8PrivateKey(key)
	account, _ := json.Marshal(map[string]string{
		"client_email": "server@example.iam.gserviceaccount.com", "token_uri": server.URL + "/token",
		"private_key": string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
	})
	c, err := New(account, "com.example", []string{strings.ToUpper(hex.EncodeToString(cert[:]))})
	if err != nil {
		t.Fatal(err)
	}
	c.BaseURL = server.URL
	return c
}

func TestVerifyAcceptsOnlyThePlayInstalledAppOnASoundPhone(t *testing.T) {
	if err := fakeGoogle(t, good(), 200).Verify(context.Background(), "t", "h", now); err != nil {
		t.Fatalf("a good verdict: %v", err)
	}
	set := func(section, field string, value any) func(map[string]any) {
		return func(v map[string]any) { v[section].(map[string]any)[field] = value }
	}
	for name, change := range map[string]func(map[string]any){
		"another app's request":   set("requestDetails", "requestPackageName", "com.other"),
		"another request":         set("requestDetails", "requestHash", "other"),
		"an old token":            set("requestDetails", "timestampMillis", strconv.FormatInt(now.Add(-time.Hour).UnixMilli(), 10)),
		"no time":                 set("requestDetails", "timestampMillis", ""),
		"sideloaded or re-signed": set("appIntegrity", "appRecognitionVerdict", "UNRECOGNIZED_VERSION"),
		"unevaluated":             set("appIntegrity", "appRecognitionVerdict", "UNEVALUATED"),
		"another package":         set("appIntegrity", "packageName", "com.other"),
		"another certificate":     set("appIntegrity", "certificateSha256Digest", []string{"AAAA"}),
		"rooted or emulator":      set("deviceIntegrity", "deviceRecognitionVerdict", []string{}),
		"not from Play":           set("accountDetails", "appLicensingVerdict", "UNLICENSED"),
	} {
		v := good()
		change(v)
		if err := fakeGoogle(t, v, 200).Verify(context.Background(), "t", "h", now); !errors.Is(err, ErrRejected) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestVerifyTellsARefusedTokenFromGoogleBeingDown(t *testing.T) {
	if err := fakeGoogle(t, good(), 400).Verify(context.Background(), "t", "h", now); !errors.Is(err, ErrRejected) {
		t.Errorf("400: %v", err)
	}
	if err := fakeGoogle(t, good(), 500).Verify(context.Background(), "t", "h", now); !errors.Is(err, ErrUnavailable) {
		t.Errorf("500: %v", err)
	}
}
