package links

import "testing"

func TestAnAudiencePageSaysTheDaysLeft(t *testing.T) {
	for _, c := range []struct {
		days, left int
		want       string
	}{
		{15, 15, "These Margins are here for 15 days."},
		{15, 0, "These Margins are here for 15 days."},
		{15, 9, "These Margins are here for 9 more days."},
		{15, 1, "These Margins are here until tomorrow."},
	} {
		if got := audienceDays(c.days, c.left); got != c.want {
			t.Errorf("audienceDays(%d, %d) = %q, want %q", c.days, c.left, got, c.want)
		}
	}
}
