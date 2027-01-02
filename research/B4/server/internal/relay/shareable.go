package relay

// Shareable is the server's copy of the test that keeps a link out of a
// packet: SessionKit's ShareableLinkPolicy, ported to the web as
// shareableLink (Web/src/packet/links.ts). A link that could hold an access
// secret (a private feed host, a "premium" path, a token-like query or
// fragment, a user name or password) is not shareable, and the relay's cache
// never keeps it (#6458). Contracts/fixtures/link-policy/shareable-links.json
// holds the cases this port, the app, the web and the packet reader are tested
// against, so they can't drift; change them together (#6555).

import (
	"net/url"
	"regexp"
	"strings"
	"unicode/utf8"
)

var privateHostSuffixes = []string{
	"patreon.com", "patreonusercontent.com", "supercast.com", "supercast.tech", "supportingcast.fm", "memberful.com",
	"memberfulcontent.com", "subscribers.transistor.fm", "subscribe.transistor.fm",
}

var publicHexIdentifierFeedHosts = map[string]bool{"rss.amperwave.net": true}

var privatePathMarkers = map[string]bool{
	"private": true, "premium": true, "paid": true, "subscriber": true, "subscribers": true, "member": true,
	"members": true, "patron": true, "patrons": true, "supporter": true, "supporters": true,
}

var credentialQueryFragments = []string{
	"token", "auth", "key", "secret", "sig", "hash", "pass", "pwd", "session", "credential", "jwt", "expire", "policy",
	"hmac", "access",
}

// Ordinary words that hold a fragment above (`monkey` holds `key`), excused only as a whole part of a name (#6555).
var ordinaryNameWords = setOf(
	"keyword", "keywords", "keyboard", "keyboards", "keynote", "keynotes", "keyframe", "keyframes",
	"monkey", "monkeys", "turkey", "donkey", "hockey", "jockey", "whiskey",
	"author", "authors", "passage", "passages", "passenger", "passengers", "compass", "passion",
	"hashtag", "hashtags", "design", "designs", "designer", "designers", "insight", "insights", "signal", "signals",
	"accessibility", "accessory", "accessories",
)

// File services whose share link carries an id or a key by design, by host, first path segment and parameter (#6555).
var publicShareParameters = []struct{ hosts, firstSegments, names map[string]bool }{
	{setOf("dropbox.com", "www.dropbox.com", "dl.dropboxusercontent.com"), setOf("scl"), setOf("rlkey")},
	{setOf("drive.google.com", "docs.google.com", "drive.usercontent.google.com"), setOf("uc", "open", "download", "file"), setOf("id", "resourcekey")},
	{setOf("f000.backblazeb2.com", "f001.backblazeb2.com", "f002.backblazeb2.com", "f003.backblazeb2.com", "f004.backblazeb2.com", "f005.backblazeb2.com"), setOf("b2api"), setOf("fileid")},
	{setOf("open.spotify.com"), setOf("episode", "show"), setOf("si")},
}

var labelWords = []string{
	"e", "ep", "eps", "episode", "s", "season", "series", "pt", "part", "v", "ver", "version", "vol", "volume", "ch", "chapter",
	"no", "num", "number", "day", "week", "take", "track", "mix", "edit", "draft", "final", "mp",
}

// A query name whose value is a title in words; any other name's value stays under the plain shape rule.
var titleQueryNames = setOf("title")

// Audio, video and transcript files a show serves, whose name may be the file's hash (#6555). Matched in ASCII only, so
// `.ſrt` is not `.srt` (Go's (?i) would fold it).
var mediaFileExtensions = setOf("mp3", "m4a", "aac", "ogg", "oga", "opus", "wav", "flac", "mp4", "m4v", "webm", "vtt", "srt")

// Query names whose hex value is a file's version, put there to refresh a cache (`episode.mp3?v=<hash>`, #6555).
var versionQueryNames = setOf("v", "ver", "version")

var (
	uuidPattern      = regexp.MustCompile(`^(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
	tokenAlphabet    = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
	hyphenlessUUID   = regexp.MustCompile(`^[0-9a-fA-F]{32}$`)
	allLetters       = regexp.MustCompile(`^[A-Za-z]+$`)
	allDigits        = regexp.MustCompile(`^[0-9]+$`)
	longNumber       = regexp.MustCompile(`^[0-9]{15,}$`)
	hasLetter        = regexp.MustCompile(`[A-Za-z]`)
	hasDigit         = regexp.MustCompile(`[0-9]`)
	trimEqualsAround = regexp.MustCompile(`^=+|=+$`)
	camelCase        = regexp.MustCompile(`^[A-Za-z][a-z]+(?:[A-Z][a-z]+)*$`)
	vowel            = regexp.MustCompile(`(?i)[aeiouy]`)
	camelLabel       = regexp.MustCompile(`^([A-Za-z]+)([0-9]{1,4})$`)
	numberedLabel    = regexp.MustCompile(`(?i)^(?:(?:` + strings.Join(labelWords, "|") + `)[0-9]{1,4}|[0-9]{1,5}(?:st|nd|rd|th|am|pm|s|m|h|min|mins|k|kb|kbps|hz|khz)|s[0-9]{1,3}e[0-9]{1,3}|[0-9]{2}t[0-9]{2})$`)
	hexName          = regexp.MustCompile(`^[0-9a-f]{32,64}$`)
	hexNamedMedia    = regexp.MustCompile(`^[0-9a-f]{32,64}\.([A-Za-z0-9]+)$`)
	commitID         = regexp.MustCompile(`(?i)^[0-9a-f]{40}$`)
	gistID           = regexp.MustCompile(`^[0-9a-f]{32}$`)
	wixAudio         = regexp.MustCompile(`^[0-9a-f]{6}_[0-9a-f]{32}\.mp3$`)
	driveID          = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
	megaphoneFeed    = regexp.MustCompile(`^(?:[a-z]+|[A-Z]+)[0-9]{10}$`)
	mediumStory      = regexp.MustCompile(`^(.+)-[0-9a-f]{8,12}$`)
	spotifyEpisode   = regexp.MustCompile(`^(.*)-e[A-Za-z0-9]{4,9}$`)
	rawPathPattern   = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9+.-]*://[^/?#]*([^?#]*)`)
	substackFile     = regexp.MustCompile(`^/feed/podcast/(?:[0-9]+/[0-9a-f]{32}\.mp3|transcript/[0-9]+/[0-9a-f]{32}\.vtt)$`)
	oddAsWritten     = regexp.MustCompile(`[\\\x00-\x20\x7f]`)
	oddDecoded       = regexp.MustCompile(`[\\\x00-\x1f\x7f]`)
)

func setOf(values ...string) map[string]bool {
	m := make(map[string]bool, len(values))
	for _, v := range values {
		m[v] = true
	}
	return m
}

func hexValue(b byte) int {
	switch {
	case b >= '0' && b <= '9':
		return int(b - '0')
	case b >= 'a' && b <= 'f':
		return int(b-'a') + 10
	case b >= 'A' && b <= 'F':
		return int(b-'A') + 10
	}
	return -1
}

// decodedOnce undoes one layer of %XX, leaving a malformed escape as it is.
func decodedOnce(s string) string {
	var out []byte
	for i := 0; i < len(s); {
		if s[i] == '%' && i+2 < len(s) {
			hi, lo := hexValue(s[i+1]), hexValue(s[i+2])
			if hi >= 0 && lo >= 0 {
				out = append(out, byte(hi<<4|lo))
				i += 3
				continue
			}
		}
		out = append(out, s[i])
		i++
	}
	// The web decodes bytes as UTF-8 with replacement; Go strings keep the
	// bytes, which no rule below reads differently.
	return string(out)
}

func fullyDecoded(s string) string {
	current := s
	for i := 0; i < 3; i++ {
		next := decodedOnce(current)
		if next == current {
			break
		}
		current = next
	}
	return current
}

func looksLikeSecret(value string, allowsWordSlug bool) bool {
	trimmed := trimEqualsAround.ReplaceAllString(strings.ReplaceAll(value, "%", ""), "")
	if utf8.RuneCountInString(trimmed) < 32 || uuidPattern.MatchString(trimmed) {
		return false
	}
	if !tokenAlphabet.MatchString(trimmed) {
		return false
	}
	if allowsWordSlug && isWordSlug(trimmed) {
		return false
	}
	return hasLetter.MatchString(trimmed) && hasDigit.MatchString(trimmed)
}

// isWordSlug: an article's address words in a path segment (#6277), with episode labels and camel-case names (#6555).
// The same rule as ShareableLinkPolicy.swift's isWordSlug and links.ts's isWordSlug.
func isWordSlug(value string) bool {
	parts := nonEmpty(strings.FieldsFunc(value, func(r rune) bool { return r == '-' || r == '_' }))
	if len(parts) == 1 {
		return isCamelCaseLabel(parts[0])
	}
	if len(parts) < 2 {
		return false
	}
	if len(parts) == 2 {
		for _, p := range parts {
			if longNumber.MatchString(p) || (allLetters.MatchString(p) && camelCaseWords(p) == nil) {
				return false
			}
		}
	}
	for _, p := range parts {
		if !allLetters.MatchString(p) && !allDigits.MatchString(p) && !numberedLabel.MatchString(p) && !isCamelCaseLabel(p) {
			return false
		}
	}
	return true
}

// camelCaseWords: words of two or more letters, a capital only at a word's start, each with a vowel (`y` counts).
func camelCaseWords(letters string) []string {
	if !camelCase.MatchString(letters) {
		return nil
	}
	var words []string
	start := 0
	for i := 1; i < len(letters); i++ {
		if letters[i] >= 'A' && letters[i] <= 'Z' {
			words = append(words, letters[start:i])
			start = i
		}
	}
	words = append(words, letters[start:])
	for _, w := range words {
		if !vowel.MatchString(w) {
			return nil
		}
	}
	return words
}

func isCamelCaseLabel(part string) bool {
	m := camelLabel.FindStringSubmatch(part)
	if m == nil {
		return false
	}
	words := camelCaseWords(m[1])
	if len(words) < 2 {
		return false
	}
	last := strings.ToLower(words[len(words)-1])
	for _, w := range labelWords {
		if w == last {
			return true
		}
	}
	return false
}

func stem(segment string) string {
	if i := strings.Index(segment, "."); i >= 0 {
		return segment[:i]
	}
	return segment
}

func nonEmpty(parts []string) []string {
	var out []string
	for _, p := range parts {
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

func pathSegmentHoldsCredential(segment string, allowsHex bool) bool {
	decoded := fullyDecoded(segment)
	parts := nonEmpty(strings.Split(decoded, "/"))
	for _, p := range parts {
		if privatePathMarkers[strings.ToLower(stem(p))] {
			return true
		}
	}
	if !strings.Contains(decoded, "://") {
		for _, p := range parts {
			s := stem(p)
			if allowsHex && hyphenlessUUID.MatchString(s) {
				continue
			}
			if looksLikeSecret(s, true) {
				return true
			}
		}
		return false
	}
	whole := stem(decoded)
	if allowsHex && hyphenlessUUID.MatchString(whole) {
		return false
	}
	return looksLikeSecret(whole, false)
}

// nameHoldsCredential: a name holds a credential fragment once its ordinary words are taken out (`authorToken` still does).
func nameHoldsCredential(name string) bool {
	var rest strings.Builder
	excused := func(part string) string {
		if ordinaryNameWords[strings.ToLower(part)] {
			return " "
		}
		return part
	}
	isAlnum := func(c byte) bool { return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' }
	for i := 0; i < len(name); {
		if !isAlnum(name[i]) {
			rest.WriteByte(name[i])
			i++
			continue
		}
		j := i
		for j < len(name) && isAlnum(name[j]) {
			j++
		}
		word := name[i:j]
		if excused(word) == " " {
			rest.WriteString(" ")
		} else {
			for _, piece := range camelPieces(word) {
				rest.WriteString(excused(piece))
			}
		}
		i = j
	}
	lower := strings.ToLower(rest.String())
	for _, f := range credentialQueryFragments {
		if strings.Contains(lower, f) {
			return true
		}
	}
	return false
}

// camelPieces splits a run of letters and digits as /[A-Z]*[a-z0-9]+|[A-Z]+/g does in links.ts.
func camelPieces(word string) []string {
	var pieces []string
	isUpper := func(c byte) bool { return c >= 'A' && c <= 'Z' }
	for i := 0; i < len(word); {
		j := i
		for j < len(word) && isUpper(word[j]) {
			j++
		}
		k := j
		for k < len(word) && !isUpper(word[k]) {
			k++
		}
		if k > j {
			pieces = append(pieces, word[i:k])
			i = k
		} else {
			pieces = append(pieces, word[i:j])
			i = j
		}
	}
	return pieces
}

func queryItemHoldsCredential(item string) bool {
	eq := strings.Index(item, "=")
	name := item
	if eq >= 0 {
		name = item[:eq]
	}
	if nameHoldsCredential(name) {
		return true
	}
	return eq >= 0 && looksLikeSecret(item[eq+1:], false)
}

func fragmentHoldsCredential(encoded string) bool {
	fragment := fullyDecoded(encoded)
	if i := strings.Index(fragment, ":~:"); i >= 0 {
		fragment = fragment[:i]
	}
	fragment = strings.TrimPrefix(fragment, "!")
	head, tail := fragment, ""
	if q := strings.Index(fragment, "?"); q >= 0 {
		head, tail = fragment[:q], fragment[q+1:]
	}
	segments := nonEmpty(strings.Split(head, "/"))
	if strings.Contains(head, "/") {
		for _, s := range segments {
			if privatePathMarkers[strings.ToLower(stem(s))] {
				return true
			}
		}
	}
	for _, s := range segments {
		if looksLikeSecret(stem(s), false) {
			return true
		}
	}
	for _, item := range nonEmpty(strings.Split(head, "&")) {
		if strings.Contains(item, "=") && queryItemHoldsCredential(item) {
			return true
		}
	}
	for _, item := range nonEmpty(strings.Split(tail, "&")) {
		if queryItemHoldsCredential(item) {
			return true
		}
	}
	return false
}

// isPublicIdentifier: a long path segment a public service puts in every link of its kind: a file named by its hash,
// a Drive file id, a commit, a Spotify episode page, a Wix audio file, a gist's id, a Medium story's id (#6555).
func isPublicIdentifier(segments []string, index int, host string) bool {
	segment := segments[index]
	last := index == len(segments)-1
	// `api.substack.com.` (a trailing dot) is the same host, so the dot can't move a Substack file out of its feed check.
	bareHost := strings.TrimRight(host, ".")
	if last && bareHost != "substack.com" && !strings.HasSuffix(bareHost, ".substack.com") && isHexNamedMediaFile(segment) {
		return true
	}
	switch {
	case host == "medium.com" || strings.HasSuffix(host, ".medium.com"):
		m := mediumStory.FindStringSubmatch(segment)
		return last && m != nil && !pathSegmentHoldsCredential(m[1], false)
	case host == "feeds.megaphone.fm": // A network or show name in one case, then ten digits (#7193).
		return len(segments) == 1 && megaphoneFeed.MatchString(segment)
	case host == "static.wixstatic.com":
		return index == 1 && len(segments) == 2 && segments[0] == "mp3" && wixAudio.MatchString(segment)
	case host == "gist.githubusercontent.com" || host == "gist.github.com":
		if index == 1 {
			return gistID.MatchString(segment) && (len(segments) == 2 || segments[2] == "raw")
		}
		return index == 3 && segments[2] == "raw" && gistID.MatchString(segments[1]) && commitID.MatchString(segment)
	case host == "drive.google.com":
		return index == 2 && segments[0] == "file" && segments[1] == "d" && driveID.MatchString(segment)
	case host == "raw.githubusercontent.com":
		return index == 2 && commitID.MatchString(segment)
	case host == "github.com":
		return index == 3 && (segments[2] == "raw" || segments[2] == "blob") && commitID.MatchString(segment)
	case host == "podcasters.spotify.com" || host == "creators.spotify.com" || host == "anchor.fm":
		if index == 0 || segments[index-1] != "episodes" {
			return false
		}
		m := spotifyEpisode.FindStringSubmatch(segment)
		return m != nil && !pathSegmentHoldsCredential(m[1], false)
	}
	return false
}

func isHexNamedMediaFile(segment string) bool {
	m := hexNamedMedia.FindStringSubmatch(segment)
	return m != nil && mediaFileExtensions[strings.ToLower(m[1])]
}

// rawPath: the path as written, as Swift's URLComponents reads it, so `.`, `..` and `\` are never resolved away.
func rawPath(raw string) (string, bool) {
	m := rawPathPattern.FindStringSubmatch(raw)
	if m == nil || strings.Contains(m[1], "\\") {
		return "", false
	}
	return m[1], true
}

func isSubstackFile(host, path string) bool {
	return host == "api.substack.com" && substackFile.MatchString(path)
}

// isAmbiguousAddress: an address URL readers disagree on (a `\`, control character or space as written, or a `\` or
// control character once decoded). A browser reads `\` as `/` and drops tabs and newlines, so such a link is private.
func isAmbiguousAddress(raw string) bool {
	return oddAsWritten.MatchString(raw) || oddDecoded.MatchString(fullyDecoded(raw))
}

// NeedsFeedVerdict reports a Substack audio or transcript file (ShareableLinkPolicy.needsFeedVerdict, #6555): a paid
// episode's address looks the same as a public one, so only the show's feed can say whether it may go. The relay has
// no feed to ask, so it treats one as private and never caches it.
func NeedsFeedVerdict(raw string) bool {
	path, ok := rawPath(raw)
	if !ok {
		return false
	}
	u, err := url.Parse(raw)
	return err == nil && isSubstackFile(strings.ToLower(u.Hostname()), path)
}

// Cacheable reports whether the relay may keep raw: Shareable, and not a file only a feed can vouch for.
func Cacheable(raw string) bool {
	return Shareable(raw) && !NeedsFeedVerdict(raw)
}

// Shareable reports whether raw is an http(s) link holding no access secret.
func Shareable(raw string) bool {
	if raw == "" || isAmbiguousAddress(raw) {
		return false
	}
	u, err := url.Parse(raw)
	if err != nil {
		return false
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return false
	}
	host := strings.ToLower(u.Hostname())
	if host == "" || u.User != nil || u.Opaque != "" {
		return false
	}
	for _, suffix := range privateHostSuffixes {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return false
		}
	}
	allowsHex := publicHexIdentifierFeedHosts[host]
	path, ok := rawPath(raw)
	if !ok {
		return false
	}
	segments := nonEmpty(strings.Split(path, "/"))
	if !isSubstackFile(host, path) {
		for index, segment := range segments {
			if !isPublicIdentifier(segments, index, host) && pathSegmentHoldsCredential(segment, allowsHex) {
				return false
			}
		}
	}
	var shareNames map[string]bool
	for _, p := range publicShareParameters {
		if p.hosts[host] && len(segments) > 0 && p.firstSegments[segments[0]] {
			shareNames = p.names
			break
		}
	}
	for _, item := range nonEmpty(strings.Split(u.RawQuery, "&")) {
		eq := strings.Index(item, "=")
		name := item
		if eq >= 0 {
			name = item[:eq]
		}
		name = fullyDecoded(name)
		lower := strings.ToLower(name)
		if shareNames[lower] {
			continue
		}
		if nameHoldsCredential(name) {
			return false
		}
		if eq >= 0 && versionQueryNames[lower] && hexName.MatchString(fullyDecoded(item[eq+1:])) {
			continue
		}
		if eq >= 0 && looksLikeSecret(fullyDecoded(item[eq+1:]), titleQueryNames[lower]) {
			return false
		}
	}
	if frag := u.EscapedFragment(); frag != "" && fragmentHoldsCredential(frag) {
		return false
	}
	return true
}
