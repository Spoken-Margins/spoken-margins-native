package fairslots

import (
	"context"
	"testing"
	"time"
)

func TestOneNetworkSharesAQuietPoolButNotABusyOne(t *testing.T) {
	p := &Pool{Total: 8, PerKey: 6}
	a, b := Client{Key: "a"}, Client{Key: "b"}
	var free []func()
	for i := range 4 {
		r, ok := p.Try(a)
		if !ok {
			t.Fatalf("slot %d of a quiet pool refused", i+1)
		}
		free = append(free, r)
	}
	if _, ok := p.Try(a); ok {
		t.Fatal("a network holding slots got another from a half-full pool")
	}
	if _, ok := p.Try(b); !ok {
		t.Fatal("a network holding none was refused while slots were free")
	}
	free[0]()
	free[0]() // a second release gives nothing back
	if p.Used() != 4 {
		t.Fatalf("used %d, want 4", p.Used())
	}
}

func TestCaps(t *testing.T) {
	p := &Pool{Total: 40, PerKey: 2, PerWide: 3, Reserve: 37}
	for i, c := range []struct {
		who  Client
		want bool
	}{
		{Client{Key: "a", Wide: "w"}, true},
		{Client{Key: "a", Wide: "w"}, true},
		{Client{Key: "a", Wide: "w"}, false}, // PerKey
		{Client{Key: "b", Wide: "w"}, true},
		{Client{Key: "c", Wide: "w"}, false}, // PerWide
		{Client{Key: "d"}, false},            // only Reserve is left
		{Client{Key: "d", Known: true}, true},
	} {
		if _, ok := p.Try(c.who); ok != c.want {
			t.Errorf("take %d by %+v: %v, want %v", i+1, c.who, ok, c.want)
		}
	}
}

func TestTakeWaitsForARelease(t *testing.T) {
	p := &Pool{Total: 1}
	release, _ := p.Try(Client{Key: "a"})
	if _, ok := p.Take(context.Background(), Client{Key: "b"}, time.Millisecond); ok {
		t.Fatal("took a slot from a full pool")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, ok := p.Take(ctx, Client{Key: "b"}, time.Hour); ok {
		t.Fatal("took a slot for a caller who left")
	}
	got := make(chan bool, 1)
	go func() { _, ok := p.Take(context.Background(), Client{Key: "b"}, time.Minute); got <- ok }()
	release()
	if !<-got {
		t.Fatal("a waiting caller did not get the freed slot")
	}
}
