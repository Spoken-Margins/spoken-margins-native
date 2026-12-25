package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAMissingKeyLeavesAndroidOffWithoutStoppingTheServer(t *testing.T) {
	dir := t.TempDir()
	cert := "AA:BB"
	got, err := setupPlayIntegrity(filepath.Join(dir, "play.json"), "com.spokenmargins.listener", cert)
	if err != nil || got != nil {
		t.Fatalf("missing key: %v %v", got, err)
	}
	bad := filepath.Join(dir, "bad.json")
	if err := os.WriteFile(bad, []byte("not a key"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := setupPlayIntegrity(bad, "com.spokenmargins.listener", cert); err == nil {
		t.Fatal("a damaged key must stop the start, not pass as off")
	}
}
