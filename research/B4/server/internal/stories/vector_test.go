package stories

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ed25519"
	"crypto/hkdf"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"os"
	"testing"
)

// The phone's story sealing (Packages/SessionKit StorySealing, #851), this server and the web opener agree on
// research/B4/contracts/fixtures/story-sealing-vector.json. This side checks the statements the server rebuilds,
// the derivations, the frames and the HPKE key copy.
type storyVector struct {
	PosterSeedHex      string `json:"posterSeedHex"`
	PosterPublicKeyHex string `json:"posterPublicKeyHex"`
	StoryIDHex         string `json:"storyIDHex"`
	AccountToken       string `json:"accountToken"`
	Invite             struct {
		SecretHex, IDHex, ProofHex, ProofHashHex, JoinKeyHex, Link string
	} `json:"invite"`
	JoinNote struct {
		Plaintext    string `json:"plaintext"`
		NonceHex     string `json:"nonceHex"`
		SealedBase64 string `json:"sealedBase64"`
	} `json:"joinNote"`
	Follower struct {
		PrivateKeyHex string `json:"privateKeyHex"`
		PublicKeyHex  string `json:"publicKeyHex"`
	} `json:"follower"`
	SeatIDHex   string `json:"seatIDHex"`
	Epoch       uint64 `json:"epoch"`
	StoryKeyHex string `json:"storyKeyHex"`
	KeyCopy     struct {
		InfoHex      string `json:"infoHex"`
		SealedBase64 string `json:"sealedBase64"`
	} `json:"keyCopy"`
	Item struct {
		ItemIDHex        string `json:"itemIDHex"`
		ItemKeyHex       string `json:"itemKeyHex"`
		WrapKeyHex       string `json:"wrapKeyHex"`
		PacketBase64     string `json:"packetBase64"`
		BodyNonceHex     string `json:"bodyNonceHex"`
		WrapNonceHex     string `json:"wrapNonceHex"`
		BodyBase64       string `json:"bodyBase64"`
		WrappedKeyBase64 string `json:"wrappedKeyBase64"`
	} `json:"item"`
	Statements []struct {
		Label        string   `json:"label"`
		FieldsHex    []string `json:"fieldsHex"`
		BytesHex     string   `json:"bytesHex"`
		SignatureHex string   `json:"signatureHex"`
	} `json:"statements"`
	ExpiryHour uint64 `json:"expiryHour"`
	UnixMinute uint64 `json:"unixMinute"`
}

func loadVector(t *testing.T) storyVector {
	t.Helper()
	data, err := os.ReadFile("../../../contracts/fixtures/story-sealing-vector.json")
	if err != nil {
		t.Fatal(err)
	}
	var v storyVector
	if err := json.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func hx(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func b64(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func derive(t *testing.T, key []byte, info string, n int) []byte {
	t.Helper()
	out, err := hkdf.Key(sha256.New, key, nil, info, n)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func openFrame(t *testing.T, part byte, key, context, sealed []byte) []byte {
	t.Helper()
	header := []byte{'S', 'M', 'L', 'I', 'N', 'K', 1, part}
	if !bytes.Equal(sealed[:8], header) {
		t.Fatalf("header %x", sealed[:8])
	}
	block, _ := aes.NewCipher(key)
	gcm, _ := cipher.NewGCM(block)
	plain, err := gcm.Open(nil, sealed[8:20], sealed[20:], append(append([]byte{}, header...), context...))
	if err != nil {
		t.Fatalf("part %d: %v", part, err)
	}
	return plain
}

func TestVectorIDsAndStatements(t *testing.T) {
	v := loadVector(t)
	priv := ed25519.NewKeyFromSeed(hx(t, v.PosterSeedHex))
	pub := priv.Public().(ed25519.PublicKey)
	if hex.EncodeToString(pub) != v.PosterPublicKeyHex || hex.EncodeToString(StoryID(pub)) != v.StoryIDHex {
		t.Fatal("story id")
	}
	id := StoryID(pub)
	seat := hx(t, v.SeatIDHex)
	copyBytes := b64(t, v.KeyCopy.SealedBase64)
	item := hx(t, v.Item.ItemIDHex)
	rebuilt := map[string][]byte{
		"sm-story-create-v1":  Statement("sm-story-create-v1", id, pub),
		"sm-story-invite-v1":  Statement("sm-story-invite-v1", id, hx(t, v.Invite.IDHex), hx(t, v.Invite.ProofHashHex), u64(v.ExpiryHour)),
		"sm-story-seat-v1":    Statement("sm-story-seat-v1", id, seat, hx(t, v.Invite.IDHex), hx(t, v.Follower.PublicKeyHex)),
		"sm-story-decline-v1": Statement("sm-story-decline-v1", id, hx(t, v.Invite.IDHex)),
		"sm-story-keys-v1":    KeysStatement(id, v.Epoch, []Copy{{Seat: seat, Data: copyBytes}}),
		"sm-story-item-v1":    ItemStatement(id, item, v.Epoch, b64(t, v.Item.WrappedKeyBase64), b64(t, v.Item.BodyBase64)),
		"sm-story-remove-v1":  Statement("sm-story-remove-v1", id, seat),
		"sm-story-read-v1":    Statement("sm-story-read-v1", id, u64(v.UnixMinute)),
	}
	if len(v.Statements) != len(rebuilt) {
		t.Fatalf("%d statements", len(v.Statements))
	}
	for _, s := range v.Statements {
		want := rebuilt[s.Label]
		if hex.EncodeToString(want) != s.BytesHex {
			t.Errorf("%s bytes differ", s.Label)
		}
		if !ed25519.Verify(pub, want, hx(t, s.SignatureHex)) {
			t.Errorf("%s signature", s.Label)
		}
	}
}

func TestVectorDerivationsFramesAndKeyCopy(t *testing.T) {
	v := loadVector(t)
	secret := hx(t, v.Invite.SecretHex)
	for info, want := range map[string]string{
		"sm-story-invite-id-v1":    v.Invite.IDHex,
		"sm-story-invite-proof-v1": v.Invite.ProofHex,
		"sm-story-join-v1":         v.Invite.JoinKeyHex,
	} {
		n := 32
		if info == "sm-story-invite-id-v1" {
			n = 16
		}
		if hex.EncodeToString(derive(t, secret, info, n)) != want {
			t.Errorf("%s", info)
		}
	}
	if hex.EncodeToString(h(hx(t, v.Invite.ProofHex))) != v.Invite.ProofHashHex {
		t.Error("proof hash")
	}
	id := hx(t, v.StoryIDHex)
	note := openFrame(t, 7, hx(t, v.Invite.JoinKeyHex), append(append([]byte{}, id...), hx(t, v.Invite.IDHex)...), b64(t, v.JoinNote.SealedBase64))
	if string(note) != v.JoinNote.Plaintext {
		t.Errorf("note %q", note)
	}

	storyKey := hx(t, v.StoryKeyHex)
	if len(b64(t, v.KeyCopy.SealedBase64)) > MaxCopyBytes {
		t.Error("a real copy is over MaxCopyBytes")
	}

	wrapKey := derive(t, storyKey, "sm-story-wrap-v1", 32)
	if hex.EncodeToString(wrapKey) != v.Item.WrapKeyHex {
		t.Error("wrap key")
	}
	itemID := hx(t, v.Item.ItemIDHex)
	wrapped := b64(t, v.Item.WrappedKeyBase64)
	if len(wrapped) > MaxWrappedBytes {
		t.Error("a real wrapped key is over MaxWrappedBytes")
	}
	itemKey := openFrame(t, 6, wrapKey, append(append(append([]byte{}, id...), itemID...), u64(v.Epoch)...), wrapped)
	packet := openFrame(t, 5, itemKey, append(append([]byte{}, id...), itemID...), b64(t, v.Item.BodyBase64))
	if !bytes.Equal(packet, b64(t, v.Item.PacketBase64)) {
		t.Error("packet")
	}
}
