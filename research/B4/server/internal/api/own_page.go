package api

import (
	"net/http"
	"net/url"
	"strings"
)

// fromOwnPage lets a report through from this server's own page or from an app, and answers 403
// origin_refused to a form on another site. Nothing of ours posts a report across sites: the apps and the web
// app open the share page, whose form posts to the host it came from.
//
// A current browser says where a request came from in Sec-Fetch-Site. An older one sends only Origin, which
// is "null" for our own form (the page's policy is no-referrer), so that is let through; so is a request with
// neither, which is an app.
//
// The opened mark (POST /l/{id}/opened) is not checked here: the web app posts it from its own origin.
func fromOwnPage(w http.ResponseWriter, r *http.Request) bool {
	ok := true
	if site := r.Header.Get("Sec-Fetch-Site"); site != "" {
		ok = site == "same-origin" || site == "none"
	} else if origin := r.Header.Get("Origin"); origin != "" && origin != "null" {
		u, err := url.Parse(origin)
		ok = err == nil && strings.EqualFold(u.Host, r.Host)
	}
	if !ok {
		fail(w, http.StatusForbidden, "origin_refused")
	}
	return ok
}
