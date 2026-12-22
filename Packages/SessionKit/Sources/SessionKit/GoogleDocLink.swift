import Foundation

/// A Google Docs document link, and what Google's export answered for it (#2998).
///
/// Meet's Gemini notes reach a listener as a link to a Google Doc, not as text. A Doc link is tried once as a Word export,
/// with no cookies, on the listener's own share or tap: an open Doc ("anyone with the link") comes back as a `.docx` and is
/// added like any Word file; a private one gets the copy steps ("Send a copy" from Google Docs). Never for a feed item.
///
/// Foundation-only: the share extension compiles this file by path (`project.yml`), as it does `TranscriptHandoffFolder`.
public struct GoogleDocLink: Equatable, Sendable {
    /// The document's id, from `/document/d/<id>`.
    public var id: String

    /// The cap on an export: the transcript cap, so a Word file that arrives this way meets the same limit as one shared
    /// from Files. The download stops as soon as it passes this, with or without a `Content-Length`.
    public static let maximumExportBytes = TranscriptHandoffFolder.maximumBytes

    public init?(id: String) {
        guard Self.isDocumentID(id) else { return nil }
        self.id = id
    }

    /// The Doc's own page, which the Google Docs app opens (Open in Google Docs).
    public var documentURL: URL { URL(string: "https://docs.google.com/document/d/\(id)/edit")! }

    /// Google's Word export of the Doc.
    public var exportURL: URL { URL(string: "https://docs.google.com/document/d/\(id)/export?format=docx")! }

    /// The Doc a link names, or nil. Takes what a listener pastes or shares: surrounding whitespace, no scheme, `http:`,
    /// any capitalisation of the host, `/u/<n>/` accounts, and any suffix (`/edit`, `/view`, `/mobilebasic`, a query, a
    /// heading fragment). Google's own redirect link (`google.com/url?q=`) and an Outlook Safe Link are unwrapped first.
    /// A published Doc (`/pub`, `/d/e/…/pub`) is an ordinary public web page and is not a Doc link here; nor are Sheets,
    /// Slides, Drive files or a lookalike host.
    public static func parse(_ text: String) -> GoogleDocLink? {
        guard var url = webURL(text) else { return nil }
        for _ in 0..<3 {
            guard let inner = unwrapped(url) else { break }
            url = inner
        }
        guard url.host?.lowercased() == "docs.google.com" else { return nil }
        var parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.first == "document" else { return nil }
        parts.removeFirst()
        // `/document/u/1/d/<id>`: the signed-in account's index.
        if parts.count >= 2, parts[0] == "u", Int(parts[1]) != nil { parts.removeFirst(2) }
        guard parts.count >= 2, parts[0] == "d" else { return nil }
        let id = parts[1]
        // `/document/d/e/<published id>/pub`: a published copy, read as a web page.
        guard id != "e" else { return nil }
        let rest = parts.dropFirst(2).map { $0.lowercased() }
        guard !rest.contains(where: { $0 == "pub" || $0 == "pubhtml" }) else { return nil }
        return GoogleDocLink(id: id)
    }

    private static func isDocumentID(_ id: String) -> Bool {
        guard id.count >= 10, id.count <= 200 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII || scalar == "-" || scalar == "_"
        }
    }

    private static func webURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        let lower = trimmed.lowercased()
        let withScheme: String
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            withScheme = trimmed
        } else if lower.contains("://") {
            return nil
        } else {
            withScheme = "https://" + trimmed
        }
        guard let url = URL(string: withScheme), url.host != nil else { return nil }
        return url
    }

    /// The link inside a Google redirect link or an Outlook Safe Link.
    private static func unwrapped(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let key: String
        if (host == "google.com" || host == "www.google.com"), url.path == "/url" {
            key = "q"
        } else if host == "safelinks.protection.outlook.com" || host.hasSuffix(".safelinks.protection.outlook.com") {
            key = "url"
        } else {
            return nil
        }
        guard let value = items.first(where: { $0.name == key })?.value else { return nil }
        return webURL(value)
    }
}

/// What Google's export answered for a Doc (#2998). Decided from the status, the redirects and the headers only: the body
/// of a refusal is never read or kept.
public enum GoogleDocExportOutcome: Equatable, Sendable {
    /// A Word file came back, named by its `Content-Disposition`.
    case file(name: String)
    /// Google wants a sign-in (or a company sign-on, or the Doc is gone, which looks the same without a sign-in): show the
    /// copy steps. A Doc that can't be told from a private one is treated as private; the Google Docs app shows the truth.
    case needsSignIn
    /// A rate limit or a server fault: "Google didn't answer just now", with Retry.
    case unavailable
    /// Over `GoogleDocLink.maximumExportBytes`.
    case tooLarge

    /// The name used when Google sends none.
    public static let fallbackFileName = "Google Doc.docx"

    /// Whether the download may follow a redirect to `url`: `https` only, to Google Docs itself or to Google's file host
    /// (`*.googleusercontent.com`). Anything else (a sign-in page, a company sign-on, an `http:` hop) is not followed;
    /// `classify` then reads the refused hop as its answer.
    public static func followsRedirect(to url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "docs.google.com" || host == "googleusercontent.com" || host.hasSuffix(".googleusercontent.com")
    }

    /// - Parameters:
    ///   - status: the last response's HTTP status (a refused redirect's 3xx included).
    ///   - redirectHosts: the hosts of every redirect target, in order, the refused one last.
    ///   - finalURL: the last URL asked for or refused.
    ///   - contentType: the last response's `Content-Type`.
    ///   - headers: the last response's headers (only `Content-Disposition` and `Content-Length` are read).
    public static func classify(
        status: Int,
        redirectHosts: [String],
        finalURL: URL?,
        contentType: String?,
        headers: [String: String]
    ) -> GoogleDocExportOutcome {
        if let finalURL, isRateLimitPage(finalURL) { return .unavailable }
        for host in redirectHosts.map({ $0.lowercased() }) {
            if host == "docs.google.com" || host == "googleusercontent.com" || host.hasSuffix(".googleusercontent.com") { continue }
            // accounts.google.com, a Workspace sign-on (Okta, Microsoft), or anything else that isn't the file.
            return .needsSignIn
        }
        if let finalURL, finalURL.scheme?.lowercased() == "http" { return .needsSignIn }
        switch status {
        case 200..<300:
            if let length = header("Content-Length", in: headers).flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
               length > GoogleDocLink.maximumExportBytes {
                return .tooLarge
            }
            let type = (contentType ?? header("Content-Type", in: headers) ?? "").lowercased()
            // A sign-in or an error page dressed as a 200.
            if type.contains("text/html") || type.contains("application/xhtml") { return .needsSignIn }
            return .file(name: fileName(fromContentDisposition: header("Content-Disposition", in: headers)))
        case 300..<400:
            // A redirect with no target we were told about: nothing to read.
            return .needsSignIn
        case 429, 500..<600:
            return .unavailable
        default:
            // 401, 403, 404, 410 and the rest: without a sign-in a private Doc and a missing one look the same.
            return .needsSignIn
        }
    }

    /// `google.com/sorry/…`, Google's "unusual traffic" page.
    private static func isRateLimitPage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let isGoogle = host == "google.com" || host == "www.google.com" || host == "ipv4.google.com"
        return isGoogle && (url.path == "/sorry" || url.path.hasPrefix("/sorry/"))
    }

    private static func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The file name a `Content-Disposition` gives: `filename*` (RFC 5987, UTF-8) first, then `filename`, else
    /// `fallbackFileName`. Folders are stripped and a name with no extension gets `.docx`.
    public static func fileName(fromContentDisposition value: String?) -> String {
        guard let value else { return fallbackFileName }
        var plain: String?
        var extended: String?
        for raw in splitParameters(value) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            guard let equals = part.firstIndex(of: "=") else { continue }
            let key = part[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var argument = part[part.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if key == "filename*" {
                // charset'language'percent-encoded
                let pieces = argument.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                if pieces.count == 3, pieces[0].lowercased() == "utf-8" {
                    extended = String(pieces[2]).removingPercentEncoding
                }
            } else if key == "filename" {
                if argument.hasPrefix("\""), argument.hasSuffix("\""), argument.count >= 2 {
                    argument = String(argument.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
                }
                plain = argument
            }
        }
        return cleaned(extended) ?? cleaned(plain) ?? fallbackFileName
    }

    private static func splitParameters(_ value: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quoted = false
        for character in value {
            if character == "\"" { quoted.toggle() }
            if character == ";" && !quoted {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        return parts
    }

    private static func cleaned(_ name: String?) -> String? {
        guard var name else { return nil }
        // A slash is never a folder here: it becomes `_`, so a date like 2026/12/03 keeps the whole name (and its short title).
        name = name.replacingOccurrences(of: "\\", with: "_").replacingOccurrences(of: "/", with: "_")
        name = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined()
            .trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let ext = (name as NSString).pathExtension
        if ext.isEmpty || ext.count > 5 || !ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { name += ".docx" }
        return name
    }
}

/// How long the app leaves a Google Doc link from the share sheet alone, so a Doc is added once (#6529).
///
/// The share card writes the link hand-off first, so swiping the card away loses nothing, then waits up to
/// `exportCeiling` for Google's Word export and swaps the link for the Word file. An app drain in that window (the app
/// beside Safari on an iPad, or any activation) would fetch the link while the card saves the Word file: two items. So the
/// app skips such a link until `window` has passed since it was written; by then the card has replaced it, deleted it,
/// or left it for the app. Foundation-only: the share extension compiles this file and reads `exportCeiling` from here.
public enum GoogleDocShareHold {
    /// The longest the share card waits for Google before it leaves the link for the app.
    public static let exportCeiling: TimeInterval = 8

    /// The ceiling, plus time for the card to copy a 10 MB export into the App Group and delete the link.
    public static let window: TimeInterval = exportCeiling + 6

    /// The share-sheet surface the card writes a Doc link under (`SourceLinkHandoff.sourceSurface`).
    public static let shareSheetSurface = "share_sheet"

    /// When the app may fetch this hand-off, or nil when it may now. Only a Google Doc link the share sheet wrote is held;
    /// a link opened in the app, from Safari's toolbar or from a feed is never held. A file date ahead of the clock by more
    /// than the window (a clock change) holds nothing, so a hand-off can't be stuck.
    public static func heldUntil(sourceSurface: String, inputURL: String, writtenAt: Date, now: Date) -> Date? {
        guard sourceSurface == shareSheetSurface, GoogleDocLink.parse(inputURL) != nil else { return nil }
        let age = now.timeIntervalSince(writtenAt)
        guard age > -window, age < window else { return nil }
        return writtenAt.addingTimeInterval(window)
    }
}
