import Foundation

/// A web address another app handed over, as the address the app opens (#6533). The app has no App Transport Security
/// exception, so only https is fetched: `http` and the podcast subscription schemes become `https`.
///
/// The share extension doesn't link SessionKit. It compiles this file directly (project.yml), so it stays
/// Foundation-only and uses nothing else from SessionKit.
public struct SecureWebLink: Equatable, Sendable {
    /// The https address to open.
    public let url: URL
    /// The plain `http` page as it was shared, for the Import Inbox's "Open in Safari". Nil for an `https` link, a
    /// subscription link, and anything Safari can't hand back as a page (`isFeedOrAudio`, or a user name or password).
    public let safariAddress: String?
    /// The link was shared as plain `http`, so https was never its own claim: a direct audio link is asked first.
    public let wasPlainHTTP: Bool

    public static let subscriptionSchemes: Set<String> = ["feed", "itpc", "pcast", "podcast", "podcasts"]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aiff", "flac", "ogg", "opus"]
    private static let feedExtensions: Set<String> = ["rss", "xml", "atom", "rdf"]

    /// Nil for any other scheme, and for an address without a host.
    public init?(_ url: URL) {
        self.init(url.absoluteString)
    }

    public init?(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = address.firstIndex(of: ":") else { return nil }
        let scheme = address[..<colon].lowercased()
        let shared: URL?
        if Self.subscriptionSchemes.contains(scheme) {
            shared = Self.subscriptionTarget(String(address[address.index(after: colon)...]))
        } else {
            shared = URL(string: address)
        }
        guard let shared, let host = shared.host, !host.isEmpty, let secure = Self.secureURL(for: shared) else { return nil }
        url = secure
        wasPlainHTTP = scheme == "http"
        safariAddress = wasPlainHTTP && Self.canOpenInSafari(shared) ? shared.absoluteString : nil
    }

    /// `feed://a.example/f`, `feed:a.example/f` and `feed:https://a.example/f` all name the web address after them.
    private static func subscriptionTarget(_ rest: String) -> URL? {
        var rest = rest
        while rest.hasPrefix("/") { rest.removeFirst() }
        let lower = rest.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: rest) }
        return rest.isEmpty ? nil : URL(string: "https://" + rest)
    }

    /// The address to fetch: `https` as it is, `http` at the same host and path, nil for anything else.
    public static func secureURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "https" { return url }
        guard scheme == "http", var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        components.scheme = "https"
        if components.port == 80 { components.port = nil }

        // BBC Media Selector includes the redirect protocol in its path. Changing only the
        // URL scheme still produces an HTTP redirect, so request its HTTPS redirect chain.
        let host = components.host?.lowercased() ?? ""
        if (host == "bbc.co.uk" || host.hasSuffix(".bbc.co.uk")),
           components.percentEncodedPath.contains("/mediaselector/"),
           components.percentEncodedPath.contains("/proto/http/") {
            components.percentEncodedPath = components.percentEncodedPath.replacingOccurrences(
                of: "/proto/http/",
                with: "/proto/https/"
            )
        }
        return components.url
    }

    /// Whether Safari's share of this address could bring a page's text back: not for one with a user name or
    /// password, which is never written anywhere new, nor for a feed or an audio file.
    private static func canOpenInSafari(_ url: URL) -> Bool {
        url.user == nil && url.password == nil && !isFeedOrAudio(url)
    }

    /// Whether the address uses a podcast subscription scheme, which names a feed.
    public static func isSubscription(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = address.firstIndex(of: ":") else { return false }
        return subscriptionSchemes.contains(address[..<colon].lowercased())
    }

    /// An address that names a feed or an audio file rather than a page.
    public static func isFeedOrAudio(_ url: URL) -> Bool {
        if isDirectAudio(url) || feedExtensions.contains(url.pathExtension.lowercased()) { return true }
        let parts = url.path.lowercased().split(separator: "/")
        if parts.contains("feed") || parts.contains("rss") { return true }
        let host = url.host?.lowercased() ?? ""
        if host.hasPrefix("feeds.") || host.hasPrefix("feed.") { return true }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { $0.name.lowercased() == "feed" }
    }

    /// An audio file named in the path or in a query value, as `PublicPodcastLinkResolver` reads it (#3345): the
    /// resolver adds one without any fetch.
    public static func isDirectAudio(_ url: URL) -> Bool {
        if audioExtensions.subtracting(["m4b"]).contains(url.pathExtension.lowercased()) { return true }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { item in
            guard let value = item.value else { return false }
            let path = value.split(separator: "?", maxSplits: 1).first.map(String.init) ?? value
            return audioExtensions.subtracting(["m4b"]).contains((path as NSString).pathExtension.lowercased())
        }
    }

    // MARK: A site that can't be opened over https

    /// The Import Inbox's reason, and the banner's.
    public static let notSecureReason = "This link couldn't be opened securely (over https)."
    /// The same, as the Add sheet's Safari offer finishes its sentence (`OpenInSafariOffer.message`).
    public static let notSecureOfferReason = "it couldn't be opened securely (over https)."

    /// Failures a retry can't change: no TLS, a bad certificate, or an https address that sends the app to http.
    public static let notSecureURLErrorCodes: Set<URLError.Code> = [
        .secureConnectionFailed,
        .serverCertificateHasBadDate,
        .serverCertificateUntrusted,
        .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid,
        .appTransportSecurityRequiresSecureConnection,
    ]

    /// Whether two addresses name the same page whatever their scheme: host (without `www.`), port, path (without a
    /// trailing slash) and query.
    public static func isSamePage(_ first: String, _ second: String) -> Bool {
        guard let first = pageKey(first), let second = pageKey(second) else { return false }
        return first == second
    }

    private static func pageKey(_ address: String) -> [String]? {
        guard let link = SecureWebLink(address),
              let components = URLComponents(url: link.url, resolvingAgainstBaseURL: false),
              var host = components.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        return [host, components.port.map(String.init) ?? "", path, components.percentEncodedQuery ?? ""]
    }
}

/// What the app says in place of the system's TLS sentence (#6533).
public struct SecureWebLinkFailure: Error, LocalizedError, Equatable, Sendable {
    public init() {}
    public var errorDescription: String? { SecureWebLink.notSecureReason }
}

/// The failed shares whose "Open in Safari" was tapped since the app started (#6533). The page Safari shares back
/// answers its own row, and only then: a row never tapped stays.
public struct SafariOpenedShares: Sendable {
    private var addresses: [String: String] = [:]

    public init() {}

    public mutating func opened(payloadID: String, address: String) {
        addresses[payloadID] = address
    }

    /// The rows a page at `pageAddress` answers, forgotten as they are returned.
    public mutating func answered(byPageAt pageAddress: String) -> [String] {
        let ids = addresses.filter { SecureWebLink.isSamePage($0.value, pageAddress) }.keys.sorted()
        for id in ids { addresses[id] = nil }
        return ids
    }
}
