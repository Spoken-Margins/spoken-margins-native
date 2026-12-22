package quote

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

// repoFile walks up from the package directory to the repository root (the
// folder holding Contracts/) and returns rel inside it.
func repoFile(t *testing.T, rel string) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "Contracts")); err == nil {
			return filepath.Join(dir, rel)
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			t.Fatalf("no Contracts/ above the package directory")
		}
		dir = parent
	}
}

// The same table and the same checks as SessionKit's
// QuoteLinkTests.testEveryMatchCaseInTheSharedTable.
func TestEveryMatchCaseInTheSharedTable(t *testing.T) {
	data, err := os.ReadFile(repoFile(t, "Contracts/fixtures/quote-link/match-cases.json"))
	if err != nil {
		t.Fatal(err)
	}
	var table struct {
		Heard map[string][]Word `json:"heard"`
		Cases []struct {
			Name        string `json:"name"`
			Heard       string `json:"heard"`
			Quote       string `json:"quote"`
			Expect      string `json:"expect"`
			StartMs     *int   `json:"startMs"`
			ToleranceMs *int   `json:"toleranceMs"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(data, &table); err != nil {
		t.Fatal(err)
	}
	if len(table.Cases) < 10 {
		t.Fatalf("only %d cases", len(table.Cases))
	}
	for _, row := range table.Cases {
		heard, ok := table.Heard[row.Heard]
		if !ok {
			t.Fatalf("%s: no heard set %q", row.Name, row.Heard)
		}
		got := Find(row.Quote, heard)
		if string(got.Kind) != row.Expect {
			t.Errorf("%s: expected %s, got %+v", row.Name, row.Expect, got)
			continue
		}
		switch got.Kind {
		case Found:
			if row.StartMs == nil {
				t.Fatalf("%s: no startMs", row.Name)
			}
			tolerance := 400
			if row.ToleranceMs != nil {
				tolerance = *row.ToleranceMs
			}
			if d := got.StartMs - *row.StartMs; d > tolerance || -d > tolerance {
				t.Errorf("%s: at %d, want %d", row.Name, got.StartMs, *row.StartMs)
			}
			if got.Score < MinScore {
				t.Errorf("%s: score %v", row.Name, got.Score)
			}
		case Ambiguous:
			if len(got.Starts) < 2 {
				t.Errorf("%s: starts %v", row.Name, got.Starts)
			}
		}
	}
}

func TestNumbersReadTheWayTheyAreSaid(t *testing.T) {
	for _, c := range []struct {
		in   string
		want []string
	}{
		{"In 1999", []string{"in", "nineteen", "ninety", "nine"}},
		{"2024", []string{"twenty", "twenty", "four"}},
		{"2005", []string{"two", "thousand", "five"}},
		{"1905", []string{"nineteen", "oh", "five"}},
		{"1900", []string{"nineteen", "hundred"}},
		{"120 and 7", []string{"one", "hundred", "twenty", "seven"}},
		{"40%", []string{"forty", "percent"}},
		{"12,500", []string{"twelve", "thousand", "five", "hundred"}},
		{"0412345678", []string{"zero", "four", "one", "two", "three", "four", "five", "six", "seven", "eight"}},
		{"Don’t STOP — café", []string{"dont", "stop", "cafe"}},
	} {
		if got := Tokens(c.in); !reflect.DeepEqual(got, c.want) {
			t.Errorf("Tokens(%q) = %v, want %v", c.in, got, c.want)
		}
	}
}

// Neighbours of a number with a thousands comma or a decimal point (#6376
// audit item 6): the same rows as SessionKit's
// QuoteLinkTests.testGroupedAndDecimalNumbers.
func TestGroupedAndDecimalNumbers(t *testing.T) {
	for _, c := range []struct {
		in   string
		want []string
	}{
		{"1,000", []string{"one", "thousand"}},
		{"1,999 people", []string{"one", "thousand", "nine", "hundred", "ninety", "nine", "people"}},
		{"999,999", []string{"nine", "hundred", "ninety", "nine", "thousand", "nine", "hundred", "ninety", "nine"}},
		{"1,000,000", []string{"one", "zero", "zero", "zero", "zero", "zero", "zero"}},
		{"3.5", []string{"three", "point", "five"}},
		{"3.14.", []string{"three", "point", "one", "four"}},
		{"1,000.5", []string{"one", "thousand", "point", "five"}},
		{"2024.5", []string{"twenty", "twenty", "four", "point", "five"}},
		{"in 1999.", []string{"in", "nineteen", "ninety", "nine"}},
		{"1, 2", []string{"one", "two"}},
		{"12,50", []string{"twelve", "fifty"}},
		{"1234,567", []string{"twelve", "thirty", "four", "five", "hundred", "sixty", "seven"}},
		{"v2.0", []string{"v2", "zero"}},
		{"3.5x", []string{"three", "5x"}},
		{"１,０００", []string{"one", "thousand"}},
	} {
		if got := Tokens(c.in); !reflect.DeepEqual(got, c.want) {
			t.Errorf("Tokens(%q) = %v, want %v", c.in, got, c.want)
		}
	}
}

// Neighbouring inputs for the fold (AGENTS.md: a table for a matching bug).
func TestFoldNeighbours(t *testing.T) {
	for _, c := range []struct {
		in   string
		want []string
	}{
		{"ÉNERGIE", []string{"energie"}},
		{"e\u0301nergie", []string{"energie"}}, // decomposed accent
		{"Ｆａｓｔ　ｔａｋｅｏｆｆ", []string{"fast", "takeoff"}},
		{"Łódź Straße", []string{"łodz", "strasse"}},
		{"rock & roll", []string{"rock", "roll"}},
		{"o'clock 'quoted'", []string{"oclock", "quoted"}},
		{"  ", nil},
		{"", nil},
		{"uh um er ah and", nil},
		{"x²", []string{"x2"}},
	} {
		if got := Tokens(c.in); !reflect.DeepEqual(got, c.want) {
			t.Errorf("Tokens(%q) = %v, want %v", c.in, got, c.want)
		}
	}
}

func TestSame(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"wall", "walls", true},
		{"assumption", "assumptions", true},
		{"automated", "automatic", true}, // two edits at 9 letters
		{"cat", "cut", false},            // under 4 letters
		{"fast", "last", true},
		{"fast", "slow", false},
	} {
		if got := same(c.a, c.b); got != c.want {
			t.Errorf("same(%q, %q) = %v", c.a, c.b, got)
		}
	}
}
