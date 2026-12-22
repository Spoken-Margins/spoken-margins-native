package links

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"
)

// The manage-secret vector (#6274) the phone and the server share.
type manageVector struct {
	SecretHex, HashHex, OtherSecretHex string
}

func loadManageVector(t *testing.T) manageVector {
	t.Helper()
	data, err := os.ReadFile("../../../contracts/fixtures/share-link-manage-secret.json")
	if err != nil {
		t.Fatal(err)
	}
	var v manageVector
	if err := json.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func withdrawableStore(t *testing.T, now time.Time) (*Store, string, manageVector) {
	t.Helper()
	v := loadManageVector(t)
	s, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	preview, packet, _, _ := loadVector(t)
	id, _, err := s.PutWith(packet, preview, now, PutOptions{ManageHash: v.HashHex})
	if err != nil {
		t.Fatal(err)
	}
	return s, id, v
}

func filesIn(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	sort.Strings(names)
	return names
}

func TestManageSecretHashMatchesTheSharedVector(t *testing.T) {
	v := loadManageVector(t)
	got, ok := HashManageSecret(v.SecretHex)
	if !ok || got != v.HashHex {
		t.Fatalf("hash %q %v, want %q", got, ok, v.HashHex)
	}
	for _, bad := range []string{"", v.SecretHex[:63], v.SecretHex + "0", "Z" + v.SecretHex[1:], "A" + v.SecretHex[1:]} {
		if _, ok := HashManageSecret(bad); ok {
			t.Errorf("%q hashed", bad)
		}
	}
	if !ValidManageHash(v.HashHex) || ValidManageHash(v.HashHex[:63]) || ValidManageHash("") {
		t.Fatal("hash shape check wrong")
	}
	if _, _, err := (&Store{dir: t.TempDir()}).PutWith([]byte{1}, nil, time.Now(), PutOptions{ManageHash: "not-a-hash"}); err == nil {
		t.Fatal("a malformed manage hash was stored")
	}
}

// Cole's ruling (2026-12-22): a withdrawal deletes the content at once and leaves only the tombstone.
func TestWithdrawDeletesContentAtOnceAndLeavesOnlyTheTombstone(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s, id, v := withdrawableStore(t, made)
	ov := loadOpenedVector(t)
	if err := s.MarkOpened(id, ov.TokenHex, made); err != nil {
		t.Fatal(err)
	}
	if err := s.PutReply(id, sealedReply(60), made); err != nil {
		t.Fatal(err)
	}
	before := s.Total()
	if before == 0 {
		t.Fatal("nothing stored")
	}
	now := made.Add(time.Hour)
	changed, err := s.Withdraw(id, v.SecretHex, now)
	if err != nil || !changed {
		t.Fatalf("withdraw: %v %v", changed, err)
	}
	if got := filesIn(t, filepath.Join(s.dir, id)); len(got) != 1 || got[0] != "meta.json" {
		t.Fatalf("folder holds %v, want only meta.json", got)
	}
	if s.Total() != 0 {
		t.Fatalf("total %d after withdraw", s.Total())
	}
	fields := metaFields(t, s, id)
	if keysOf(fields) != "expiresAt,manageHash,withdrawn" {
		t.Fatalf("tombstone fields %s", keysOf(fields))
	}
	var meta metadata
	data, _ := os.ReadFile(filepath.Join(s.dir, id, "meta.json"))
	_ = json.Unmarshal(data, &meta)
	if !meta.ExpiresAt.Equal(made.Add(Lifetime)) || meta.ManageHash != v.HashHex || !meta.Withdrawn {
		t.Fatalf("tombstone %+v", meta)
	}
	// Every read answers withdrawn, which is also gone for every caller that only knows gone.
	if err := s.Live(id, now); !errors.Is(err, ErrWithdrawn) || !errors.Is(err, ErrGone) {
		t.Fatalf("Live: %v", err)
	}
	if _, err := s.Preview(id, now); !errors.Is(err, ErrWithdrawn) {
		t.Fatalf("Preview: %v", err)
	}
	if _, _, err := s.PacketUntil(id, now); !errors.Is(err, ErrWithdrawn) {
		t.Fatalf("Packet: %v", err)
	}
	if _, err := s.Reply(id, now); !errors.Is(err, ErrWithdrawn) {
		t.Fatalf("Reply: %v", err)
	}
	if s.IsOpened(id, ov.TokenHex, now) {
		t.Fatal("still reads opened")
	}
	if _, err := s.Info(id, now); !errors.Is(err, ErrGone) {
		t.Fatalf("Info: %v", err)
	}
	if err := s.MarkOpened(id, ov.TokenHex, now); !errors.Is(err, ErrGone) {
		t.Fatalf("MarkOpened: %v", err)
	}
	if st, _ := ReadStatus(s.dir, id, now); st != StatusWithdrawn {
		t.Fatalf("status %q", st)
	}
	// Again with the right secret: 200 and nothing changes.
	if changed, err := s.Withdraw(id, v.SecretHex, now); err != nil || changed {
		t.Fatalf("second withdraw: %v %v", changed, err)
	}
	// The sweep keeps the tombstone, before and after the link's own end, so the id never turns into a 404.
	for _, at := range []time.Time{now.Add(24 * time.Hour), made.Add(Lifetime + 24*time.Hour)} {
		if _, err := s.Sweep(at); err != nil {
			t.Fatal(err)
		}
		if err := s.Live(id, at); !errors.Is(err, ErrWithdrawn) {
			t.Fatalf("after sweep at %v: %v", at, err)
		}
		if changed, err := s.Withdraw(id, v.SecretHex, at); err != nil || changed {
			t.Fatalf("withdraw after sweep: %v %v", changed, err)
		}
	}
}

func TestWithdrawRefusesEveryWrongSecretAlike(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s, id, v := withdrawableStore(t, made)
	preview, packet, _, _ := loadVector(t)
	noHash, _, err := s.Put(packet, preview, made)
	if err != nil {
		t.Fatal(err)
	}
	upper := []byte(v.SecretHex)
	upper[0] = 'A'
	cases := []struct{ name, id, secret string }{
		{"wrong", id, v.OtherSecretHex},
		{"missing", id, ""},
		{"malformed", id, "secret"},
		{"uppercase", id, string(upper)},
		{"the hash itself", id, v.HashHex},
		{"link made without a hash", noHash, v.SecretHex},
		{"unknown id", "0123456789abcdef0123456789abcdef", v.SecretHex},
		{"bad id", "../" + id, v.SecretHex},
	}
	for _, c := range cases {
		changed, err := s.Withdraw(c.id, c.secret, made.Add(time.Hour))
		if !errors.Is(err, ErrNotFound) || changed {
			t.Errorf("%s: %v %v, want not found", c.name, changed, err)
		}
	}
	for _, link := range []string{id, noHash} {
		if err := s.Live(link, made.Add(time.Hour)); err != nil {
			t.Fatalf("%s no longer live: %v", link, err)
		}
	}
}

// Withdrawing never touches another link, even one stored with the same hash.
func TestWithdrawTouchesOnlyItsOwnLink(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s, id, v := withdrawableStore(t, made)
	preview, packet, _, _ := loadVector(t)
	other, _, err := s.PutWith(packet, preview, made, PutOptions{ManageHash: v.HashHex})
	if err != nil {
		t.Fatal(err)
	}
	if changed, err := s.Withdraw(id, v.SecretHex, made); err != nil || !changed {
		t.Fatal(changed, err)
	}
	if err := s.Live(other, made); err != nil {
		t.Fatalf("the other link: %v", err)
	}
	if got := filesIn(t, filepath.Join(s.dir, other)); len(got) != 3 {
		t.Fatalf("the other link's folder: %v", got)
	}
}

// A right secret answers the same in every state, and only a live link changes: a hold or a takedown always
// wins, and its sender is never told.
func TestWithdrawLeavesEndedTakenDownHeldAndDisabledLinksAlone(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	now := made.Add(time.Hour)
	for name, end := range map[string]func(*Store, string) error{
		"taken down": func(s *Store, id string) error { return s.Takedown(id) },
		"held":       func(s *Store, id string) error { return s.Hold(id, "R1", []byte("full-link"), now) },
		"disabled":   func(s *Store, id string) error { return s.Disable(id, now) },
		"expired":    func(s *Store, id string) error { return nil },
	} {
		t.Run(name, func(t *testing.T) {
			s, id, v := withdrawableStore(t, made)
			if err := end(s, id); err != nil {
				t.Fatal(err)
			}
			at := now
			if name == "expired" {
				at = made.Add(Lifetime)
			}
			dir := filepath.Join(s.dir, id)
			metaBefore, _ := os.ReadFile(filepath.Join(dir, "meta.json"))
			filesBefore := filesIn(t, dir)
			heldBefore := filesInIfAny(filepath.Join(s.heldDir(), id))
			statusBefore, _ := ReadStatus(s.dir, id, at)
			changed, err := s.Withdraw(id, v.SecretHex, at)
			if err != nil || changed {
				t.Fatalf("withdraw: %v %v, want nil and unchanged", changed, err)
			}
			metaAfter, _ := os.ReadFile(filepath.Join(dir, "meta.json"))
			if !bytes.Equal(metaBefore, metaAfter) {
				t.Fatalf("meta changed: %s -> %s", metaBefore, metaAfter)
			}
			if got := filesIn(t, dir); !slicesEqual(got, filesBefore) {
				t.Fatalf("files %v -> %v", filesBefore, got)
			}
			if got := filesInIfAny(filepath.Join(s.heldDir(), id)); !slicesEqual(got, heldBefore) {
				t.Fatalf("held copy %v -> %v", heldBefore, got)
			}
			if statusAfter, _ := ReadStatus(s.dir, id, at); statusAfter != statusBefore {
				t.Fatalf("status %q -> %q", statusBefore, statusAfter)
			}
			// And the hash is still there, so the sender's withdraw answers the same as before the report.
			var meta metadata
			_ = json.Unmarshal(metaAfter, &meta)
			if meta.ManageHash != v.HashHex {
				t.Fatalf("hash lost: %s", metaAfter)
			}
		})
	}
}

// A report after a withdrawal finds nothing to hold (the accepted cost of deleting at once), takes the link
// down as usual, and the sender's hash and the withdrawal stay.
func TestReportAfterWithdrawalKeepsTheTombstoneWords(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s, id, v := withdrawableStore(t, made)
	if _, err := s.Withdraw(id, v.SecretHex, made); err != nil {
		t.Fatal(err)
	}
	if err := s.Hold(id, "R1", []byte("full-link"), made); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"packet", previewFile} {
		if _, err := os.Stat(filepath.Join(s.heldDir(), id, name)); err == nil {
			t.Fatalf("held %s after a withdrawal", name)
		}
	}
	var meta metadata
	data, _ := os.ReadFile(filepath.Join(s.dir, id, "meta.json"))
	_ = json.Unmarshal(data, &meta)
	if meta.ManageHash != v.HashHex || !meta.Withdrawn {
		t.Fatalf("tombstone after hold: %s", data)
	}
	if changed, err := s.Withdraw(id, v.SecretHex, made); err != nil || changed {
		t.Fatal(changed, err)
	}
	if st, _ := ReadStatus(s.dir, id, made); st != StatusHeldAfterWithdrawal {
		t.Fatalf("owner's status %q", st)
	}
}

// A link with live content but a held copy (a hold whose takedown has not finished) is never withdrawn.
func TestWithdrawNeverTouchesALinkWithAHeldCopy(t *testing.T) {
	made := time.Date(2026, 12, 22, 9, 0, 0, 0, time.UTC)
	s, id, v := withdrawableStore(t, made)
	if err := os.MkdirAll(filepath.Join(s.heldDir(), id), 0o700); err != nil {
		t.Fatal(err)
	}
	if changed, err := s.Withdraw(id, v.SecretHex, made); err != nil || changed {
		t.Fatal(changed, err)
	}
	if err := s.Live(id, made); err != nil {
		t.Fatalf("link changed: %v", err)
	}
}

func filesInIfAny(dir string) []string {
	entries, _ := os.ReadDir(dir)
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	sort.Strings(names)
	return names
}

func slicesEqual(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
