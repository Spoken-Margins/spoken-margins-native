package main

import (
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
)

// The stores' sweeps are each tested (links, reports), but only `serve` calls them, from a closure in
// main.go that no test ran: deleting the links sweep or the reports sweep from it failed nothing. This
// starts the real server on a state folder that holds a share link past its 30 days and a report past
// its 90, and waits for the start-up purge to delete both, as the privacy policy says it does.
func TestServeDeletesExpiredLinksAndOldReportsWhenItStarts(t *testing.T) {
	dir := t.TempDir()
	state, public := filepath.Join(dir, "state"), filepath.Join(dir, "public")
	if err := config.Write(configPath(public), config.Default()); err != nil {
		t.Fatal(err)
	}
	now := time.Now()

	linkStore, err := links.OpenStore(filepath.Join(state, "links"))
	if err != nil {
		t.Fatal(err)
	}
	sealed := func(part byte) []byte {
		return append([]byte{'S', 'M', 'L', 'I', 'N', 'K', 1, part}, []byte("twelve-nonce opaque ciphertext sixteen-byte-tag")...)
	}
	expired, _, err := linkStore.Put(sealed(links.PartPacket), sealed(links.PartPreview), now.Add(-links.Lifetime-24*time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	fresh, _, err := linkStore.Put(sealed(links.PartPacket), sealed(links.PartPreview), now)
	if err != nil {
		t.Fatal(err)
	}
	packetOf := func(id string) string { return filepath.Join(state, "links", id, "packet") }
	if _, err := os.Stat(packetOf(expired)); err != nil {
		t.Fatalf("the expired link's packet should still be on disk before the server starts: %v", err)
	}

	reportStore, err := reports.Open(filepath.Join(state, "reports"))
	if err != nil {
		t.Fatal(err)
	}
	for ref, at := range map[string]time.Time{"OLDREPORT": now.Add(-100 * 24 * time.Hour), "NEWREPORT": now.Add(-time.Hour)} {
		if err := reportStore.Add(reports.Record{Ref: ref, LinkID: expired, Category: reportrules.Copyright, At: at}); err != nil {
			t.Fatal(err)
		}
	}

	addr := freePort(t)
	cmd := exec.Command(os.Args[0])
	cmd.Env = append(os.Environ(), "SMSERVER_TEST_MAIN=1",
		fmt.Sprintf("SMSERVER_TEST_ARGS=serve -listen %s -state %s -public %s", addr, state, public))
	var out lockedBuffer
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer cmd.Process.Kill()

	// Wait on the state itself; the deadline is only a ceiling (docs/testing.md, "Waiting in tests").
	purged := func() bool {
		if _, err := os.Stat(packetOf(expired)); !errors.Is(err, os.ErrNotExist) {
			return false
		}
		recs, err := reports.List(filepath.Join(state, "reports"))
		return err == nil && len(recs) == 1 && recs[0].Ref == "NEWREPORT"
	}
	deadline := time.Now().Add(30 * time.Second)
	started := false
	for time.Now().Before(deadline) && !(started && purged()) {
		if !started {
			if resp, err := http.Get("http://" + addr + "/api/v1/health"); err == nil {
				resp.Body.Close()
				started = true
			}
		}
		time.Sleep(20 * time.Millisecond)
	}
	cmd.Process.Signal(syscall.SIGTERM)
	cmd.Wait()
	if !started {
		t.Fatalf("the server did not start:\n%s", out.String())
	}
	if _, err := os.Stat(packetOf(expired)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a link past its 30 days still has its packet on disk after the server's start-up purge (stat: %v)\n%s", err, out.String())
	}
	if _, err := os.Stat(packetOf(fresh)); err != nil {
		t.Errorf("the purge deleted a link that has not expired: %v", err)
	}
	recs, err := reports.List(filepath.Join(state, "reports"))
	if err != nil || len(recs) != 1 || recs[0].Ref != "NEWREPORT" {
		t.Errorf("reports after the start-up purge: %v (err %v), want only the one from the last 90 days", recs, err)
	}
}
