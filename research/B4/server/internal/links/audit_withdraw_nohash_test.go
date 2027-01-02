package links

import (
	"errors"
	"testing"
	"time"
)

// A link made without a manage hash (every link from an app before #6274, and any upload that sends no
// Sm-Manage-Hash header) can never be withdrawn, whatever the caller sends: no secret at all, a malformed
// one, or a well-formed one. TestWithdrawRefusesEveryWrongSecretAlike tries such a link only with a
// well-formed secret; with a missing or malformed one the store compares two all-zero stand-ins, which are
// equal, so only the "no stored hash" and "secret was malformed" conditions stand between anyone who holds
// the link's id (every friend it was sent to) and deleting it.
func TestALinkWithoutAManageHashIsNeverWithdrawnByAMissingOrMalformedSecret(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	preview, packet, _, _ := loadVector(t)
	id, _, err := s.Put(packet, preview, made)
	if err != nil {
		t.Fatal(err)
	}
	later := made.Add(time.Hour)
	for _, secret := range []string{"", "secret", "Bearer", string(make([]byte, ManageSecretHexLen)), string(make([]byte, ManageHashHexLen+1))} {
		changed, err := s.Withdraw(id, secret, later)
		if !errors.Is(err, ErrNotFound) || changed {
			t.Errorf("secret %q: changed=%v err=%v, want not found and unchanged", secret, changed, err)
		}
		if err := s.Live(id, later); err != nil {
			t.Fatalf("secret %q: the link is no longer live: %v", secret, err)
		}
		f, err := s.Packet(id, later)
		if err != nil {
			t.Fatalf("secret %q: the packet is gone: %v", secret, err)
		}
		f.Close()
	}
}
