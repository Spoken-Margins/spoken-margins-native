package main

import (
	"testing"
	"time"
)

func TestTheDailyPurgeRunsJustAfterMidnightUTC(t *testing.T) {
	for _, c := range []struct{ now, want string }{
		{"2026-11-24T00:00:00Z", "10m0s"},
		{"2026-11-24T00:10:00Z", "24h0m0s"},
		{"2026-11-24T23:59:00Z", "11m0s"},
		{"2026-11-24T20:00:00-05:00", "23h10m0s"},
	} {
		now, err := time.Parse(time.RFC3339, c.now)
		if err != nil {
			t.Fatal(err)
		}
		if got := untilNextPurge(now).String(); got != c.want {
			t.Errorf("at %s: wait %s, want %s", c.now, got, c.want)
		}
	}
}
