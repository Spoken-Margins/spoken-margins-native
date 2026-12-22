package tokens

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/sweep"
)

// One old month Prune can't remove must not keep the old months after it.
func TestPruneGoesOnPastAMonthItCannotRemove(t *testing.T) {
	dir := t.TempDir()
	i := openIssuer(t, dir)
	months := []string{"2025-01", "2025-02", "2025-03"}
	for _, m := range months {
		if err := os.WriteFile(filepath.Join(dir, "keys", m+".pem"), []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.MkdirAll(filepath.Join(dir, "spent", m, "ab"), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "spent", m, "ab", "x"), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	stuck := filepath.Join(dir, "spent", months[1], "ab")
	if err := os.Chmod(stuck, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(stuck, 0o700) })
	if f, err := os.CreateTemp(stuck, ".probe-"); err == nil {
		f.Close()
		t.Skip("this user can write a read-only folder (root?)")
	}
	n, err := i.Prune(time.Date(2026, 1, 15, 0, 0, 0, 0, time.UTC))
	for _, p := range []string{"keys/2025-03.pem", "spent/2025-03"} {
		if _, statErr := os.Stat(filepath.Join(dir, p)); !errors.Is(statErr, os.ErrNotExist) {
			t.Errorf("%s survived the prune after a month it could not remove", p)
		}
	}
	var skipped *sweep.Error
	if n != 2 || !errors.As(err, &skipped) || skipped.Skipped != 1 || skipped.All() {
		t.Fatalf("prune: %d %v, want 2 pruned and 1 skipped", n, err)
	}
}
