package main

import (
	"context"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/clubs"
	"spokenmargins.dev/bridge/internal/config"
	"spokenmargins.dev/bridge/internal/links"
	"spokenmargins.dev/bridge/internal/maps"
	"spokenmargins.dev/bridge/internal/relay"
	"spokenmargins.dev/bridge/internal/reportrules"
	"spokenmargins.dev/bridge/internal/reports"
	"spokenmargins.dev/bridge/internal/senders"
	"spokenmargins.dev/bridge/internal/store"
	"spokenmargins.dev/bridge/internal/stories"
	"spokenmargins.dev/bridge/internal/tokens"
)

// fakeClock hands out each job's ticks. A tick is taken only once the job's earlier run has returned, so
// after tick() twice the first of the two runs is done, with no waiting on time.
type fakeClock struct {
	t      *testing.T
	jobs   map[string]chan time.Time
	every  map[string]time.Duration
	asked  chan string
	served map[string]bool
}

func newFakeClock(t *testing.T) *fakeClock {
	c := &fakeClock{t: t, jobs: map[string]chan time.Time{}, every: map[string]time.Duration{}, asked: make(chan string, 8), served: map[string]bool{}}
	for _, job := range []string{"stories", "daily", "hourly"} {
		c.jobs[job] = make(chan time.Time)
	}
	return c
}

func (c *fakeClock) ticker(job string, every time.Duration) (<-chan time.Time, func()) {
	c.asked <- job + " " + every.String()
	return c.jobs[job], func() {}
}

func (c *fakeClock) tick(job string) {
	c.t.Helper()
	select {
	case c.jobs[job] <- time.Now():
	case <-time.After(30 * time.Second):
		c.t.Fatalf("the %s job is not waiting on its clock", job)
	}
}

type spyServer struct{ flushed, forgot atomic.Int32 }

func (s *spyServer) Flush() error                           { s.flushed.Add(1); return nil }
func (s *spyServer) ForgetEndedAudienceReporters(time.Time) { s.forgot.Add(1) }

// expired plants one thing each cleanup job must delete, all in one state folder, and reports what is left.
type expired struct {
	t *testing.T
	c cleanups
	// n tells one planting from the next.
	n int
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func sealedPart(part byte) []byte {
	return append([]byte{'S', 'M', 'L', 'I', 'N', 'K', 1, part}, []byte("twelve-nonce opaque ciphertext sixteen-byte-tag")...)
}

func gone(path string) bool {
	_, err := os.Stat(path)
	return errors.Is(err, fs.ErrNotExist)
}

func newExpired(t *testing.T) *expired {
	dir := t.TempDir()
	c := cleanups{stateDir: dir, idleDays: 90, server: &spyServer{}}
	var err error
	c.installs, err = store.Open(dir)
	must(t, err)
	c.links, err = links.OpenStore(filepath.Join(dir, "links"))
	must(t, err)
	c.clubs, err = clubs.OpenStore(filepath.Join(dir, "clubs"))
	must(t, err)
	c.reports, err = reports.Open(filepath.Join(dir, "reports"))
	must(t, err)
	c.senders, err = senders.Open(filepath.Join(dir, "senders"))
	must(t, err)
	c.issuer, err = tokens.Open(filepath.Join(dir, "tokens"))
	must(t, err)
	c.stories, err = stories.OpenStore(filepath.Join(dir, "stories"))
	must(t, err)
	c.maps, err = maps.OpenStore(filepath.Join(dir, "maps"))
	must(t, err)
	return &expired{t: t, c: c}
}

// daily plants what the daily purge deletes and returns, for each job, whether its thing is gone.
func (e *expired) daily() map[string]func() bool {
	t, c := e.t, e.c
	t.Helper()
	e.n++
	now := time.Now()
	old := now.AddDate(-2, 0, 0)
	id := func(tag string) string { return strings.Repeat(tag, 15) + "0" + string(rune('0'+e.n)) }
	path := func(parts ...string) string { return filepath.Join(append([]string{c.stateDir}, parts...)...) }
	left := map[string]func() bool{}

	link, _, err := c.links.Put(sealedPart(links.PartPacket), sealedPart(links.PartPreview), now.Add(-links.Lifetime-24*time.Hour))
	must(t, err)
	left["expired share link"] = func() bool { return gone(path("links", link, "packet")) }

	held, _, err := c.links.Put(sealedPart(links.PartPacket), sealedPart(links.PartPreview), old)
	must(t, err)
	must(t, c.links.HoldByOwner(held, "R1", nil, old))
	left["held link past its year"] = func() bool { return gone(path("links-held", held)) }

	club, heldClub := id("c1"), id("c2")
	for _, made := range []struct {
		id string
		at time.Time
	}{{club, old}, {heldClub, old}} {
		_, err = c.clubs.Create(made.id, strings.Repeat("a", 64), strings.Repeat("b", 64), sealedPart(links.PartClubHeader), made.at)
		must(t, err)
	}
	must(t, c.clubs.HoldByOwner(heldClub, "R2", nil, old))
	left["expired club"] = func() bool { return gone(path("clubs", club, "header")) }
	left["held club past its year"] = func() bool { return gone(path("clubs-held", heldClub)) }

	ref := "OLDREPORT" + string(rune('0'+e.n))
	must(t, c.reports.Add(reports.Record{Ref: ref, LinkID: link, Category: reportrules.Copyright, At: now.AddDate(0, 0, -100)}))
	left["report past 90 days"] = func() bool {
		recs, err := reports.List(path("reports"))
		must(t, err)
		return len(recs) == 0
	}

	tied := id("d1")
	must(t, c.senders.Bind(tied, c.senders.Handle([]byte("key")), now.Add(-time.Hour)))
	left["sender tie of an ended link"] = func() bool { return gone(path("senders", "bindings", tied+".json")) }

	key := []byte(id("e1"))
	day := now.AddDate(-1, 0, 0).UTC().Format(store.DayFormat)
	must(t, c.installs.Register(key, store.Install{PublicKey: []byte("k"), CreatedDay: day, LastSeenDay: day}))
	left["idle install record"] = func() bool {
		_, err := c.installs.Get(key)
		return errors.Is(err, store.ErrNotFound)
	}

	month := path("tokens", "keys", "2020-01.pem")
	must(t, os.WriteFile(month, []byte("old"), 0o600))
	left["old token key month"] = func() bool { return gone(month) }

	must(t, os.WriteFile(path("abuse.log"), []byte(`{"hour":"2020-01-01T00","tag":"old"}`+"\n"), 0o600))
	left["old abuse log line"] = func() bool {
		data, err := os.ReadFile(path("abuse.log"))
		must(t, err)
		return len(data) == 0
	}
	return left
}

// story writes a story nobody has touched for longer than the idle limit and says whether the sweep ended it.
func (e *expired) story(tag string) func() bool {
	t := e.t
	t.Helper()
	dir := filepath.Join(e.c.stateDir, "stories", strings.Repeat(tag, stories.IDBytes))
	must(t, os.MkdirAll(filepath.Join(dir, "items"), 0o700))
	must(t, os.WriteFile(filepath.Join(dir, "meta.json"), []byte(`{"lastHour":1}`), 0o600))
	return func() bool {
		data, err := os.ReadFile(filepath.Join(dir, "meta.json"))
		return err == nil && strings.Contains(string(data), `"gone":true`)
	}
}

// transcript queues one a day old and says whether the sweep dropped it.
func (e *expired) transcript(tag string) func() bool {
	t := e.t
	t.Helper()
	key := strings.Repeat(tag, 64)
	must(t, e.c.maps.PutTranscript(maps.Transcript{EpisodeKey: key}, time.Now().Add(-24*time.Hour)))
	return func() bool { return !e.c.maps.HasTranscript(key) }
}

func check(t *testing.T, when string, left map[string]func() bool) {
	t.Helper()
	for name, deleted := range left {
		if !deleted() {
			t.Errorf("%s: the %s is still there", when, name)
		}
	}
}

// Every job serve runs on a clock: what each deletes, how often, at the start and again on each tick.
func TestCleanupsDeleteAtStartAndOnEveryTick(t *testing.T) {
	e := newExpired(t)
	spy := e.c.server.(*spyServer)
	// The relay cache's own sweep: its wait between sweeps is the one seam that shows it is running.
	running := make(chan struct{}, 1)
	e.c.cache = &relay.Cache{Sleep: func(ctx context.Context, _ time.Duration) error {
		select {
		case running <- struct{}{}:
		default:
		}
		<-ctx.Done()
		return ctx.Err()
	}}
	atStart := e.daily()
	story := e.story("ab")
	transcript := e.transcript("a")
	clock := newFakeClock(t)
	ctx, stop := context.WithCancel(context.Background())
	defer stop()

	e.c.start(ctx, clock.ticker)
	if !transcript() {
		t.Error("at start: the old transcript is still queued when start returns")
	}
	select {
	case <-running:
	case <-time.After(30 * time.Second):
		t.Error("the relay cache's idle sweep never started")
	}
	var asked []string
	for range 3 {
		select {
		case a := <-clock.asked:
			asked = append(asked, a)
		case <-time.After(30 * time.Second):
			t.Fatalf("only these jobs asked for a clock: %v", asked)
		}
	}
	for _, want := range []string{"stories 1h0m0s", "daily 24h0m0s", "hourly 1h0m0s"} {
		if !strings.Contains(strings.Join(asked, ","), want) {
			t.Errorf("no clock %q among %v", want, asked)
		}
	}
	// Each job takes a tick only after its start-up run, so the second tick means the first run is over.
	clock.tick("daily")
	clock.tick("stories")
	check(t, "at start", atStart)
	if !story() {
		t.Error("at start: the idle story was not swept")
	}
	if spy.flushed.Load() != 0 {
		t.Error("the hourly write ran before its first hour")
	}

	// Wait out the runs those ticks started before planting more.
	clock.tick("daily")
	clock.tick("stories")
	onTick, story, transcript := e.daily(), e.story("cd"), e.transcript("b")
	for _, job := range []string{"daily", "stories", "hourly"} {
		clock.tick(job)
		clock.tick(job)
	}
	check(t, "on a tick", onTick)
	if !story() {
		t.Error("on a tick: the idle story was not swept")
	}
	if !transcript() {
		t.Error("on a tick: the old transcript is still queued")
	}
	if spy.flushed.Load() == 0 {
		t.Error("on a tick: nothing was flushed")
	}
	if spy.forgot.Load() == 0 {
		t.Error("on a tick: the reporters of ended audience links were not forgotten")
	}
}

// A store serve opens but does not hand to the cleanups is never cleaned.
func TestCleanupsTakeEveryStoreTheServerHolds(t *testing.T) {
	e := newExpired(t)
	cache := &relay.Cache{}
	srv := &api.Server{
		Store: e.c.installs, Links: e.c.links, Clubs: e.c.clubs, Reports: e.c.reports, Senders: e.c.senders,
		Tokens: e.c.issuer, Stories: e.c.stories, MapStore: e.c.maps, Relay: &relay.Relay{Cache: cache},
	}
	got := cleanupsFor(srv, "state", 7)
	want := e.c
	want.stateDir, want.idleDays, want.server, want.cache = "state", 7, srv, cache
	if got != want {
		t.Errorf("cleanupsFor = %+v, want %+v", got, want)
	}
}

// serve itself starts the cleanups: a link past its 30 days is gone soon after the server starts.
func TestServeStartsTheCleanups(t *testing.T) {
	dir := t.TempDir()
	state, public := filepath.Join(dir, "state"), filepath.Join(dir, "public")
	must(t, config.Write(configPath(public), config.Default()))
	linkStore, err := links.OpenStore(filepath.Join(state, "links"))
	must(t, err)
	id, _, err := linkStore.Put(sealedPart(links.PartPacket), sealedPart(links.PartPreview), time.Now().Add(-links.Lifetime-24*time.Hour))
	must(t, err)
	packet := filepath.Join(state, "links", id, "packet")

	addr := freePort(t)
	cmd := exec.Command(os.Args[0])
	cmd.Env = append(os.Environ(), "SMSERVER_TEST_MAIN=1",
		"SMSERVER_TEST_ARGS=serve -listen "+addr+" -state "+state+" -public "+public)
	var out lockedBuffer
	cmd.Stdout, cmd.Stderr = &out, &out
	must(t, cmd.Start())
	defer cmd.Process.Kill()
	// Wait on the state itself; the deadline is only a ceiling (docs/testing.md, "Waiting in tests").
	started := false
	for deadline := time.Now().Add(30 * time.Second); time.Now().Before(deadline) && !(started && gone(packet)); {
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
	if !gone(packet) {
		t.Errorf("the expired link's packet is still there after the server started:\n%s", out.String())
	}
}
