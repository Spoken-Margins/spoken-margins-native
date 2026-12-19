// Package quote finds where a quoted passage starts in words heard from
// audio (#6376). It is a port of SessionKit's QuoteHeardMatch
// (Packages/SessionKit/Sources/SessionKit/QuoteHeardMatch.swift), which is
// the source of truth, and follows docs/quote-links.md, "Finding the quote
// in audio". Both read Contracts/fixtures/quote-link/match-cases.json in
// their tests, so a change to the rule changes both or fails one.
//
// Pure: no I/O, no logging. Nothing here writes a file.
package quote

import (
	"math"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Word is one heard word with its time in the listener's copy.
type Word struct {
	Text    string `json:"text"`
	StartMs int    `json:"startMs"`
}

// Kind is the outcome's name, as the API answers it.
type Kind string

const (
	Found     Kind = "found"
	Ambiguous Kind = "ambiguous"
	NotHeard  Kind = "notHeard"
	TooShort  Kind = "tooShort"
)

// Outcome is Found with StartMs and Score, Ambiguous with Starts (two or
// more), NotHeard or TooShort.
type Outcome struct {
	Kind    Kind
	StartMs int
	Score   float64
	Starts  []int
}

const (
	MinQuoteTokens          = 6
	SamePlaceMs             = 10_000
	RivalMargin             = 0.1
	BackOffPerMissedTokenMs = 300
	MaxHeadGap              = 1
	MinHeadRun              = 3
)

// MinScore is a variable so the products below are float64 arithmetic at run
// time, the same rounding as the Swift Double.
var MinScore = 2.0 / 3.0

var dropped = map[string]bool{"and": true, "uh": true, "um": true, "er": true, "ah": true}

// stopWords never count as a quote's content words even at 4 letters or more.
var stopWords = func() map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(`that this with from have were they them then than there their what when
		which will would could should about into just like your youre know some
		been more very also really thing things kind sort dont thats because where
		these those only even much well here over`) {
		m[w] = true
	}
	return m
}()

type heardToken struct {
	token   string
	startMs int
}

type pair struct{ q, h int }

// Find looks for quote in heard.
func Find(quote string, heard []Word) Outcome {
	quoteTokens := Tokens(quote)
	if len(quoteTokens) < MinQuoteTokens {
		return Outcome{Kind: TooShort}
	}
	var heardTokens []heardToken
	for _, w := range heard {
		for _, t := range Tokens(w.Text) {
			heardTokens = append(heardTokens, heardToken{t, w.StartMs})
		}
	}
	if len(heardTokens) == 0 {
		return Outcome{Kind: NotHeard}
	}
	firstMs := heardTokens[0].startMs
	n := len(quoteTokens)
	span := n + max(3, n/4)
	content := map[int]bool{}
	for i, t := range quoteTokens {
		if isContent(t) {
			content[i] = true
		}
	}
	contentNeeded := 0
	if len(content) > 0 {
		contentNeeded = int(math.Ceil(float64(len(content)) * MinScore))
	}
	needed := int(math.Ceil(float64(n) * MinScore))
	head := quoteTokens[:min(3, n)]

	type place struct {
		startMs int
		score   float64
	}
	var candidates []place
	for start := range heardTokens {
		// A place starts on a heard token that matches one of the quote's first tokens.
		opens := false
		for _, q := range head {
			if same(q, heardTokens[start].token) {
				opens = true
				break
			}
		}
		if !opens {
			continue
		}
		end := min(len(heardTokens), start+span)
		window := make([]string, 0, end-start)
		for _, ht := range heardTokens[start:end] {
			window = append(window, ht.token)
		}
		pairs := droppingLooseHead(alignment(quoteTokens, window))
		matchedContent := 0
		for _, p := range pairs {
			if content[p.q] {
				matchedContent++
			}
		}
		if len(pairs) < needed || matchedContent < contentNeeded || len(pairs) == 0 {
			continue
		}
		first := pairs[0]
		at := heardTokens[start+first.h].startMs - first.q*BackOffPerMissedTokenMs
		candidates = append(candidates, place{max(firstMs, at), float64(len(pairs)) / float64(n)})
	}
	if len(candidates) == 0 {
		return Outcome{Kind: NotHeard}
	}

	// Candidates within SamePlaceMs of each other are one place; keep each place's best.
	sort.SliceStable(candidates, func(i, j int) bool { return candidates[i].startMs < candidates[j].startMs })
	var places []place
	for _, c := range candidates {
		if len(places) > 0 && c.startMs-places[len(places)-1].startMs < SamePlaceMs {
			if c.score > places[len(places)-1].score {
				places[len(places)-1] = c
			}
		} else {
			places = append(places, c)
		}
	}
	sort.SliceStable(places, func(i, j int) bool {
		a, b := places[i], places[j]
		return a.score > b.score || (a.score == b.score && a.startMs < b.startMs)
	})
	best := places[0]
	if len(places) > 1 && places[1].score >= best.score-RivalMargin {
		var starts []int
		for _, p := range places {
			if p.score >= best.score-RivalMargin {
				starts = append(starts, p.startMs)
			}
		}
		sort.Ints(starts)
		return Outcome{Kind: Ambiguous, Starts: starts}
	}
	return Outcome{Kind: Found, StartMs: best.startMs, Score: best.score}
}

// MARK: - Tokens

func isApostrophe(r rune) bool { return r == '\'' || r == '’' || r == '‘' || r == 'ʼ' }

func isLetterOrDigit(r rune) bool { return unicode.IsLetter(r) || unicode.IsNumber(r) }

// joinApostrophes removes an apostrophe that has a letter or digit on both
// sides in the original text (the Swift lookbehind/lookahead).
func joinApostrophes(s string) string {
	runes := []rune(s)
	var b strings.Builder
	b.Grow(len(s))
	for i, r := range runes {
		if isApostrophe(r) && i > 0 && i+1 < len(runes) && isLetterOrDigit(runes[i-1]) && isLetterOrDigit(runes[i+1]) {
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

// Tokens turns text into the matcher's tokens (docs/quote-links.md, "Tokens").
func Tokens(text string) []string {
	joined := joinApostrophes(text)
	joined = strings.ReplaceAll(joined, "%", " percent ")
	joined = strings.ReplaceAll(joined, "&", " and ")
	pieces := strings.FieldsFunc(spellGroupedAndDecimalNumbers(fold(joined)), func(r rune) bool { return !isLetterOrDigit(r) })
	var result []string
	for _, token := range pieces {
		if allASCIIDigits(token) {
			result = append(result, numberWords(token)...)
		} else if !dropped[token] {
			result = append(result, token)
		}
	}
	return result
}

func allASCIIDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func isContent(token string) bool {
	return utf8.RuneCountInString(token) >= 4 && !stopWords[token]
}

// same: equal; one edit apart at 4 letters or more (two at 8 or more); or one
// starts the other and the shorter has 5 letters.
func same(a, b string) bool {
	if a == b {
		return true
	}
	ar, br := []rune(a), []rune(b)
	shorter := min(len(ar), len(br))
	if shorter >= 5 && (strings.HasPrefix(a, b) || strings.HasPrefix(b, a)) {
		return true
	}
	if shorter < 4 {
		return false
	}
	allowed := 1
	if shorter >= 8 {
		allowed = 2
	}
	if d := len(ar) - len(br); d > allowed || -d > allowed {
		return false
	}
	return editDistance(ar, br, allowed) <= allowed
}

// droppingLooseHead drops leading runs of fewer than MinHeadRun matches that
// are cut off from the next match by more than MaxHeadGap extra heard words.
func droppingLooseHead(pairs []pair) []pair {
	s := 0
	for {
		runEnd := s
		for runEnd+1 < len(pairs) && pairs[runEnd+1].h-pairs[runEnd].h <= pairs[runEnd+1].q-pairs[runEnd].q+MaxHeadGap {
			runEnd++
		}
		runLength := runEnd - s + 1
		if runLength >= MinHeadRun || runEnd+1 >= len(pairs) {
			return pairs[s:]
		}
		s = runEnd + 1
	}
}

// alignment is the longest in-order matching of quote tokens to heard tokens.
// Of equally long matchings it takes each word's latest heard place.
func alignment(quote, heard []string) []pair {
	n, m := len(quote), len(heard)
	if n == 0 || m == 0 {
		return nil
	}
	table := make([][]int, n+1)
	for i := range table {
		table[i] = make([]int, m+1)
	}
	for i := 1; i <= n; i++ {
		for j := 1; j <= m; j++ {
			if same(quote[i-1], heard[j-1]) {
				table[i][j] = table[i-1][j-1] + 1
			} else {
				table[i][j] = max(table[i-1][j], table[i][j-1])
			}
		}
	}
	var pairs []pair
	i, j := n, m
	for i > 0 && j > 0 {
		if same(quote[i-1], heard[j-1]) && table[i][j] == table[i-1][j-1]+1 {
			pairs = append(pairs, pair{i - 1, j - 1})
			i--
			j--
		} else if table[i-1][j] >= table[i][j-1] {
			i--
		} else {
			j--
		}
	}
	for l, r := 0, len(pairs)-1; l < r; l, r = l+1, r-1 {
		pairs[l], pairs[r] = pairs[r], pairs[l]
	}
	return pairs
}

func editDistance(a, b []rune, limit int) int {
	if len(a) == 0 {
		return len(b)
	}
	previous := make([]int, len(b)+1)
	for j := range previous {
		previous[j] = j
	}
	for i := 1; i <= len(a); i++ {
		current := make([]int, len(b)+1)
		current[0] = i
		rowBest := current[0]
		for j := 1; j <= len(b); j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}
			current[j] = min(previous[j]+1, current[j-1]+1, previous[j-1]+cost)
			rowBest = min(rowBest, current[j])
		}
		if rowBest > limit {
			return limit + 1
		}
		previous = current
	}
	return previous[len(b)]
}

// MARK: - Numbers

var ones = []string{"zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
	"twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"}
var tens = []string{"", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"}

// spellGroupedAndDecimalNumbers writes a number with thousands commas or a
// decimal point as said: "1,000" is "one thousand" (never read as a year),
// "3.5" is "three point five", the digits after the point one by one. The
// split would otherwise cut it into two numbers ("one zero"). Only a number
// standing alone (no letter or digit touching it) changes. It is
// QuoteHeardMatch.spellingGroupedAndDecimalNumbers in SessionKit.
func spellGroupedAndDecimalNumbers(s string) string {
	runes := []rune(s)
	n := len(runes)
	isDigit := func(i int) bool { return i >= 0 && i < n && runes[i] >= '0' && runes[i] <= '9' }
	isWord := func(i int) bool { return i >= 0 && i < n && isLetterOrDigit(runes[i]) }
	digitsByOne := func(digits string) []string {
		out := make([]string, 0, len(digits))
		for i := 0; i < len(digits); i++ {
			out = append(out, ones[digits[i]-'0'])
		}
		return out
	}
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < n; {
		if !isDigit(i) || isWord(i-1) {
			b.WriteRune(runes[i])
			i++
			continue
		}
		j := i
		for isDigit(j) {
			j++
		}
		whole := string(runes[i:j])
		grouped := false
		if len(whole) <= 3 {
			for j < n && runes[j] == ',' && isDigit(j+1) && isDigit(j+2) && isDigit(j+3) && !isDigit(j+4) {
				whole += string(runes[j+1 : j+4])
				j += 4
				grouped = true
			}
		}
		fraction := ""
		end := j
		if j < n && runes[j] == '.' && isDigit(j+1) {
			end = j + 1
			for isDigit(end) {
				end++
			}
			fraction = string(runes[j+1 : end])
		}
		if (!grouped && fraction == "") || isWord(end) {
			b.WriteString(string(runes[i:j]))
			i = j
			continue
		}
		var words []string
		switch {
		case grouped && len(whole) <= 6:
			value := 0
			for k := 0; k < len(whole); k++ {
				value = value*10 + int(whole[k]-'0')
			}
			words = spoken(value)
		case grouped:
			words = digitsByOne(whole)
		default:
			words = numberWords(whole)
		}
		if fraction != "" {
			words = append(append(words, "point"), digitsByOne(fraction)...)
		}
		b.WriteString(" " + strings.Join(words, " ") + " ")
		i = end
	}
	return b.String()
}

// numberWords is a run of ASCII digits as the words a speaker says.
func numberWords(digits string) []string {
	if len(digits) > 6 {
		out := make([]string, 0, len(digits))
		for i := 0; i < len(digits); i++ {
			out = append(out, ones[digits[i]-'0'])
		}
		return out
	}
	value := 0
	for i := 0; i < len(digits); i++ {
		value = value*10 + int(digits[i]-'0')
	}
	if len(digits) == 4 && digits[0] != '0' {
		if (value >= 1100 && value <= 1999) || (value >= 2010 && value <= 2099) {
			low := value % 100
			out := under100(value / 100)
			switch {
			case low == 0:
				return append(out, "hundred")
			case low < 10:
				return append(append(out, "oh"), under100(low)...)
			default:
				return append(out, under100(low)...)
			}
		}
	}
	return spoken(value)
}

func spoken(value int) []string {
	if value < 1_000 {
		return under1000(value)
	}
	out := append(under1000(value/1_000), "thousand")
	if rest := value % 1_000; rest != 0 {
		out = append(out, under1000(rest)...)
	}
	return out
}

func under1000(value int) []string {
	if value < 100 {
		return under100(value)
	}
	out := []string{ones[value/100], "hundred"}
	if rest := value % 100; rest != 0 {
		out = append(out, under100(rest)...)
	}
	return out
}

func under100(value int) []string {
	if value < 20 {
		return []string{ones[value]}
	}
	if value%10 == 0 {
		return []string{tens[value/10]}
	}
	return []string{tens[value/10], ones[value%10]}
}
