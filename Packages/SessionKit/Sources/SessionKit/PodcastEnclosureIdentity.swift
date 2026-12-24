import Foundation

/// Compares podcast enclosure URLs by the file they finally point at.
///
/// Feeds wrap the same audio file in analytics redirects (Podtrac, swap.fm, Chartable, Podsights and others) and
/// add tracking query strings, and the wrapping differs between a sender's copy and a recipient's lookup. Two
/// enclosures that unwrap to the same host and path are the same episode file.
public enum PodcastEnclosureIdentity {
    /// Redirect prefixes as `host/path-prefix` followed by the number of opaque path segments to drop after it.
    private static let redirectPrefixes: [(prefix: String, opaqueSegments: Int)] = [
        ("podtrac.com/pts/redirect.mp3", 0),
        ("dts.podtrac.com/redirect.mp3", 0),
        ("dts.podtrac.com/redirect.m4a", 0),
        ("www.podtrac.com/pts/redirect.mp3", 0),
        ("tracking.swap.fm/track", 1),
        ("chtbl.com/track", 1),
        ("pdst.fm/e", 0),
        ("pscrb.fm/rss/p", 0),
        ("verifi.podscribe.com/rss/p", 0),
        ("arttrk.com/p", 1),
        ("pfx.vpixl.com", 1),
        ("mgln.ai/e", 1),
        ("claritaspod.com/measure", 0),
        ("op3.dev/e", 0),
        ("prfx.byspotify.com/e", 0),
        ("prefix.up.audio/s", 0)
    ]

    public static func key(_ value: String?) -> String? {
        guard let value, let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        var remainder = host + components.path
        var unwrapped = true
        while unwrapped {
            unwrapped = false
            for (prefix, opaqueSegments) in redirectPrefixes where remainder.lowercased().hasPrefix(prefix + "/") {
                var segments = remainder.dropFirst(prefix.count + 1).split(separator: "/", omittingEmptySubsequences: true)
                guard segments.count > opaqueSegments + 1 else { break }
                segments.removeFirst(opaqueSegments)
                var next = segments.joined(separator: "/")
                for scheme in ["https:/", "http:/", "https:", "http:"] where next.lowercased().hasPrefix(scheme) {
                    next = String(next.dropFirst(scheme.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                }
                remainder = next
                unwrapped = true
                break
            }
        }
        guard let slash = remainder.firstIndex(of: "/") else { return remainder.lowercased() + fileNamedInQuery(components) }
        let finalHost = remainder[..<slash].lowercased()
        var path = String(remainder[slash...])
        while path.hasSuffix("/") && path.count > 1 { path.removeLast() }
        return finalHost + path + fileNamedInQuery(components)
    }

    private static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "mp4", "aac", "opus", "ogg", "oga", "flac", "wav"]

    /// Some hosts serve every episode through one script and name the file in the query
    /// (`hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4777/hpr4777.mp3`). Dropping the whole query made every
    /// episode and every edition (MP3, Opus, Ogg) of that show "the same file" (#5286). A query value that ends in an
    /// audio file's extension is the file, so it stays in the key; tracking parameters never look like that and are
    /// still dropped.
    private static func fileNamedInQuery(_ components: URLComponents) -> String {
        let files = (components.queryItems ?? []).compactMap { item -> String? in
            guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            let path = value.split(separator: "?", maxSplits: 1).first.map(String.init) ?? value
            guard let dot = path.lastIndex(of: "."),
                  audioExtensions.contains(path[path.index(after: dot)...].lowercased()) else { return nil }
            return item.name.lowercased() + "=" + path
        }
        return files.isEmpty ? "" : "?" + files.sorted().joined(separator: "&")
    }

    /// Whether the key names one audio file: its path ends in an audio file's extension, or the query named the file.
    /// A key whose query was dropped and whose path is a script (`dl.php?id=1`, `dl.php?id=2`) names every episode the
    /// script serves, so the key alone can't say two links are one episode (#6291).
    public static func namesOneFile(_ value: String?) -> Bool {
        guard let key = key(value) else { return false }
        if key.contains("?") { return true }
        guard let dot = key.lastIndex(of: "."), let slash = key.lastIndex(of: "/"), dot > slash else { return false }
        return audioExtensions.contains(key[key.index(after: dot)...].lowercased())
    }

    public static func sameFile(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = key(lhs), let right = key(rhs) else { return false }
        return left == right
    }
}
