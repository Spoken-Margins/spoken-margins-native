package relay

// Shareable is the server's copy of the test that keeps a link out of a
// packet: SessionKit's ShareableLinkPolicy, ported to the web as
// shareableLink (Web/src/packet/links.ts). A link that could hold an access
// secret (a private feed host, a "premium" path, a token-like query or
// fragment, a user name or password) is not shareable, and the relay's cache
// never keeps it (#6458). Contracts/fixtures/link-policy/shareable-links.json
// holds the cases both this port and the web's are tested against, so they
// can't drift; change all three together.

import (
	"net/url"
	"regexp"
	"strings"
	"unicode/utf8"
)

var privateHostSuffixes = []string{
	"patreon.com", "patreonusercontent.com", "supercast.com", "supercast.tech", "supportingcast.fm", "memberful.com",
	"memberfulcontent.com",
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

var (
	uuidPattern      = regexp.MustCompile(`^(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
	tokenAlphabet    = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
	hyphenlessUUID   = regexp.MustCompile(`^[0-9a-fA-F]{32}$`)
	allLetters       = regexp.MustCompile(`^[A-Za-z]+$`)
	allDigits        = regexp.MustCompile(`^[0-9]+$`)
	hasLetter        = regexp.MustCompile(`[A-Za-z]`)
	hasDigit         = regexp.MustCompile(`[0-9]`)
	trimEqualsAround = regexp.MustCompile(`^=+|=+$`)
)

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

// isWordSlug: three or more parts split by - or _, each all letters or all
// digits, such as an article's address words (#6277).
func isWordSlug(value string) bool {
	var parts []string
	for _, p := range strings.FieldsFunc(value, func(r rune) bool { return r == '-' || r == '_' }) {
		if p != "" {
			parts = append(parts, p)
		}
	}
	if len(parts) < 3 {
		return false
	}
	for _, p := range parts {
		if !allLetters.MatchString(p) && !allDigits.MatchString(p) {
			return false
		}
	}
	return true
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

func nameHoldsCredential(name string) bool {
	for _, f := range credentialQueryFragments {
		if strings.Contains(name, f) {
			return true
		}
	}
	return false
}

func queryItemHoldsCredential(item string) bool {
	eq := strings.Index(item, "=")
	name := item
	if eq >= 0 {
		name = item[:eq]
	}
	if nameHoldsCredential(strings.ToLower(name)) {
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

// Shareable reports whether raw is an http(s) link holding no access secret.
func Shareable(raw string) bool {
	if raw == "" {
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
	for _, segment := range nonEmpty(strings.Split(u.EscapedPath(), "/")) {
		if pathSegmentHoldsCredential(segment, allowsHex) {
			return false
		}
	}
	for _, item := range nonEmpty(strings.Split(u.RawQuery, "&")) {
		eq := strings.Index(item, "=")
		name := item
		if eq >= 0 {
			name = item[:eq]
		}
		if nameHoldsCredential(strings.ToLower(fullyDecoded(name))) {
			return false
		}
		if eq >= 0 && looksLikeSecret(fullyDecoded(item[eq+1:]), false) {
			return false
		}
	}
	if frag := u.EscapedFragment(); frag != "" && fragmentHoldsCredential(frag) {
		return false
	}
	return true
}
