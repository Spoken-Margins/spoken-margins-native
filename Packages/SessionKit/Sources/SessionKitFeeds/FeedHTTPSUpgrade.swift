import Foundation

/// The follow path loads only https: the app has no App Transport Security exception, and redirects stay on https
/// (#3817). Feeds still name plain http addresses: a Blogger feed sends its readers on to
/// `http://feeds.feedburner.com/...`, and FeedBurner's copy calls itself `http://www.blogger.com/feeds/...` in its
/// Atom `rel="self"` link. Each of those is asked for over https instead, never over http, so a host with no https
/// fails visibly rather than the follow quietly downgrading (#6442). OPML import applies the same rule.
enum FeedHTTPSUpgrade {
    /// `url` with an http scheme moved to https; any other address unchanged. An explicit port 80 is dropped,
    /// since it names the http port.
    static func url(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        components.scheme = "https"
        if components.port == 80 { components.port = nil }
        return components.url ?? url
    }

    static func string(_ raw: String) -> String {
        guard let parsed = URL(string: raw) else { return raw }
        return url(parsed).absoluteString
    }

    /// The http address an https canonical replaced: what a show followed before #6442 may be stored under.
    static func httpTwin(_ raw: String) -> String? {
        guard var components = URLComponents(string: raw), components.scheme?.lowercased() == "https" else { return nil }
        components.scheme = "http"
        return components.string
    }
}
