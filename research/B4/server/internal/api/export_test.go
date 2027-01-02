package api

import "net/http"

type patterns []string

func (p *patterns) HandleFunc(pattern string, _ func(http.ResponseWriter, *http.Request)) {
	*p = append(*p, pattern)
}

// RoutePatterns is every pattern Handler registers, the optional ones included.
func RoutePatterns() []string {
	var p patterns
	(&Server{LinkOrigins: []string{"https://app.example"}}).routes(&p)
	return p
}
