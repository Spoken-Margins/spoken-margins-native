package links

import (
	"errors"
	"html/template"
	"io"
	"net/url"
	"regexp"
	"strings"

	"spokenmargins.dev/bridge/internal/weborigin"
)

// The landing page holds no Margin, excerpt or title: the preview is sealed (#805), so the server
// can't read it. The page is a shell; share-link-page.mjs fetches /l/<id>/preview, opens it with the
// key in location.hash, checks it (the excerpt ceilings, a title, at least one Margin) and fills in
// the Margins as text. The install link and the report form stay server-rendered, so they work
// without the key and without JavaScript.
//
// With a web app origin configured (-links-web-url, #2168) the same script instead sends a browser that has the key
// to the web app's page for this link, which plays the episode with the Margins. A link with no key, or one a
// messaging app cut short, goes too, and the web app says "This link is cut off" (#3355); the key is never checked
// here. The key stays in the address's # part and goes only to the web app's own page. "?report" keeps the browser
// here, on the report form, which is closed (a details element, so it works without JavaScript) until the address
// asks for it.

// InstallURL must be a real app listing, a TestFlight invitation or a path on the page's own host (the join guide,
// "/join/", #3783), supplied by the owner, never a guessed listing or an arbitrary redirect on the page.
func ValidInstallURL(raw string) bool {
	if strings.HasPrefix(raw, "/") {
		return sameHostPath.MatchString(raw) && !strings.Contains(raw, "//") && !strings.Contains(raw, "..")
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || u.Port() != "" {
		return false
	}
	return (u.Host == "testflight.apple.com" && strings.HasPrefix(u.Path, "/join/") && len(strings.TrimPrefix(u.Path, "/join/")) > 0) ||
		(u.Host == "apps.apple.com" && strings.Contains(u.Path, "/id"))
}

// sameHostPath is the shape of a page on the link's own host: the way PolicyLinks are written, no host, no query, no
// fragment and nothing a browser would read as another site ("//evil.test", "/\\evil.test").
var sameHostPath = regexp.MustCompile(`^/[A-Za-z0-9._~/-]*$`)

var landing = template.Must(template.New("landing").Parse(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><title>Shared Margins — Spoken Margins</title>
{{.PreviewTags}}
<style>body{font:17px/1.6 system-ui,sans-serif;margin:0;background:#faf9f6;color:#252524}main{max-width:42rem;margin:auto;padding:1.5rem}article{margin:2rem 0;padding:1rem;background:white;border:1px solid #ddd;border-radius:.7rem}blockquote{margin:1rem 0;border-left:3px solid #aaa;padding-left:1rem}p{white-space:pre-wrap;overflow-wrap:anywhere}a{color:#305d78}button,select{font:inherit;padding:.5rem;max-width:100%}small{color:#555}</style>
<script type="module" src="/l/share-link-page.mjs"></script></head>
<body><main><header><p>Spoken Margins</p><h1>Shared Margins</h1><p>These Margins are available for 30 days. Source audio is not served here.</p></header>
<section id="margins" data-link="{{.ID}}"{{if .WebURL}} data-web="{{.WebURL}}"{{end}}><p id="status" role="status"></p><noscript><p>Turn on JavaScript to read these Margins. They are sealed, and only your browser can open them with the key in the link.</p></noscript></section>
<p><a href="{{.InstallURL}}" rel="noreferrer noopener">Get Spoken Margins</a></p>
<details id="report"><summary>Report this link</summary><form method="post" action="/l/{{.ID}}/report"><h2>Report this link</h2><p>Anyone can report this link. It is taken down at once and nobody reads what it held.</p><p><label for="category">What is wrong?</label> <select id="category" name="category" required><option value="" selected disabled>Choose one</option><option value="intimate_images">Intimate content shared without consent</option><option value="abuse_material">Child sexual abuse material</option><option value="harassment">Harassment or defamation</option><option value="hateful_conduct">Hateful conduct</option><option value="copyright">Copyright (see the copyright page for a formal notice)</option><option value="other">Other</option></select></p><p><label for="link">Only for child sexual abuse material: paste the full link from the address bar, including the part after the #. Leave this empty for everything else.</label> <input id="link" name="link" type="text" maxlength="2048" autocomplete="off"></p> <button type="submit">Report this link</button></form></details>
<footer><p>{{range $i, $l := .Policies}}{{if $i}} · {{end}}<a href="{{$l.Path}}">{{$l.Title}}</a>{{end}}</p></footer>
</main></body></html>`))

// PolicyLink is a published policy page that every share page, and the reporter's acknowledgement,
// links from its footer (#2238). The paths are on the same host as the link.
type PolicyLink struct{ Title, Path string }

var PolicyLinks = []PolicyLink{
	{"Content policy", "/content-policy/"},
	{"Copyright and DMCA", "/copyright/"},
	{"Privacy Policy", "/privacy/"},
	{"Terms of Use", "/terms/"},
}

// pageWebOrigin is the shape the page's script follows (share-link-page.mjs checks the same): a plain host, no
// punctuation weborigin.Valid would let through.
var pageWebOrigin = regexp.MustCompile(`^https?://[a-z0-9.-]+(:[0-9]{1,5})?$`)

// ValidWebOrigin reports whether s may be the web app origin a share page hands browsers to.
func ValidWebOrigin(s string) bool { return weborigin.Valid(s) && pageWebOrigin.MatchString(s) }

// Render writes the landing page shell for one link. webURL is the web app's origin, or empty for none.
func Render(w io.Writer, id string, installURL string, webURL string) error {
	if !ValidID(id) || !ValidInstallURL(installURL) || (webURL != "" && !ValidWebOrigin(webURL)) {
		return errors.New("links: invalid page configuration")
	}
	return landing.Execute(w, struct {
		ID          string
		InstallURL  string
		WebURL      string
		Policies    []PolicyLink
		PreviewTags template.HTML
	}{id, installURL, webURL, PolicyLinks, PreviewTags})
}

// Unavailable is why a share page has nothing to show. Not found, expired and taken down share one
// wording (the 2026-10-20 rule: never name the category of a takedown), so a friend cannot tell them apart.
type Unavailable int

const (
	UnavailableGone Unavailable = iota
	UnavailablePaused
	UnavailableError
)

var unavailableWords = map[Unavailable]struct{ Heading, Body string }{
	UnavailableGone:   {"This link isn't available", "It may have expired, or been removed. Ask your friend to share it again."},
	UnavailablePaused: {"Shared links are paused", "Try this link again later, or ask your friend to send the Margins another way."},
	UnavailableError:  {"Something went wrong", "Try this link again in a moment."},
}

var unavailable = template.Must(template.New("unavailable").Parse(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><title>{{.Heading}} — Spoken Margins</title>
{{.PreviewTags}}
<style>body{font:17px/1.6 system-ui,sans-serif;margin:0;background:#faf9f6;color:#252524}main{max-width:42rem;margin:auto;padding:1.5rem}a{color:#305d78}small{color:#555}</style></head>
<body><main><header><p>Spoken Margins</p><h1>{{.Heading}}</h1></header><p>{{.Body}}</p><p><a href="/friends/#wont-open">Get help</a></p>{{if .InstallURL}}<p><a href="{{.InstallURL}}" rel="noreferrer noopener">Get Spoken Margins</a></p>{{end}}
<footer><p>{{range $i, $l := .Policies}}{{if $i}} · {{end}}<a href="{{$l.Path}}">{{$l.Title}}</a>{{end}}</p></footer>
</main></body></html>`))

// OffersIPhoneInstall says whether a browser whose User-Agent header is userAgent is offered the install link on
// the unavailable page. The link goes to the join guide, TestFlight or the App Store, which are for Apple devices, so a
// browser that says it is Android is not offered it (#3799). The header is read for this one answer and never
// kept.
func OffersIPhoneInstall(userAgent string) bool {
	return !strings.Contains(strings.ToLower(userAgent), "android")
}

// RenderUnavailable writes the plain page a browser gets when a share link can't be shown. The install link
// is left out when it isn't a valid one, as it is when the service is off for that reason. "Get help" opens the
// site's page for someone who was sent Margins at "The link or file won't open" (#5268), as the web listener's
// stuck cards do; a friend whose link has expired lands here and never reaches the web listener.
func RenderUnavailable(w io.Writer, reason Unavailable, installURL string) error {
	words, ok := unavailableWords[reason]
	if !ok {
		return errors.New("links: unknown unavailable reason")
	}
	if !ValidInstallURL(installURL) {
		installURL = ""
	}
	return unavailable.Execute(w, struct {
		Heading, Body, InstallURL string
		Policies                  []PolicyLink
		PreviewTags               template.HTML
	}{words.Heading, words.Body, installURL, PolicyLinks, PreviewTags})
}
