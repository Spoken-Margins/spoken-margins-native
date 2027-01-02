import Foundation

/// Decides whether a link may leave the device in a shared packet, share link, Markdown export or log.
///
/// Paid podcast feeds (Patreon, Supercast, Substack and similar) are ordinary links with a
/// per-subscriber secret in the query, the path, the fragment or the userinfo. Anyone holding such a link can
/// listen as that subscriber. The policy drops the whole link rather than trimming it, because a
/// trimmed private link rarely still identifies the item and a missed secret is worse than a
/// missed match. The recipient then finds the item by title, show, GUID and duration.
///
/// The checks are heuristics, and a false alarm has a price too: the owner's own homemade podcast was held back from
/// friends over the shape of its address (#6555). So a private provider is named by host, and a public address is not
/// called private for a word inside a longer word, an episode label in a file name, or a file service's share link.
///
/// The web (`Web/src/packet/links.ts`) and the packet reader (`Contracts/tools/spoken_margins_format.py`) port these
/// rules. All of them are tested on one table, `Contracts/fixtures/link-policy/shareable-links.json`; change it first.
public enum ShareableLinkPolicy {
    /// Returns `value` unchanged when it is a web link that holds no access secret, otherwise nil.
    /// Packets additionally require https; their validator enforces that separately.
    public static func shareableLink(_ value: String?) -> String? {
        guard let value, isShareableLink(value) else { return nil }
        return value
    }

    /// Returns the GUID unchanged unless it is a link that fails ``shareableLink(_:)``.
    /// Plain GUIDs are the same for every subscriber, so they are safe to share and are the
    /// recipient's best way to find the episode in their own copy of a paid feed.
    public static func shareableEpisodeGUID(_ value: String?) -> String? {
        guard let value else { return nil }
        guard looksLikeLink(value) else { return value }
        return shareableLink(value)
    }

    /// Hosts whose links are all one subscriber's own. A host that also serves public feeds never goes here whole.
    /// Transistor's two are the subscriber's feed and subscribe page; its public feeds are on feeds.transistor.fm
    /// (https://developers.transistor.fm, `feed_url` and `subscribe_url` of a private podcast subscriber).
    private static let privateHostSuffixes = [
        "patreon.com", "patreonusercontent.com",
        "supercast.com", "supercast.tech",
        "supportingcast.fm",
        "memberful.com", "memberfulcontent.com",
        "subscribers.transistor.fm", "subscribe.transistor.fm"
    ]

    /// Public podcast feed hosts whose feed paths end in a hyphenless 32-hex identifier (#209).
    /// Only that exact shape is exempt there; every other check still applies. Scoped by host
    /// because the same shape elsewhere could be a private token.
    private static let publicHexIdentifierFeedHosts = ["rss.amperwave.net"]

    private static let privatePathMarkers: Set<String> = [
        "private", "premium", "paid", "subscriber", "subscribers",
        "member", "members", "patron", "patrons", "supporter", "supporters"
    ]

    private static let credentialQueryNameFragments = [
        "token", "auth", "key", "secret", "sig", "hash", "pass", "pwd",
        "session", "credential", "jwt", "expire", "policy", "hmac", "access"
    ]

    /// Ordinary words that happen to hold one of the fragments above (`monkey` holds `key`). Only a whole part of a
    /// name is excused (`author`, `episode_author`, `searchKeywords`): `authorization` and `authorkey` stay refused.
    private static let ordinaryNameWords: Set<String> = [
        "keyword", "keywords", "keyboard", "keyboards", "keynote", "keynotes", "keyframe", "keyframes",
        "monkey", "monkeys", "turkey", "donkey", "hockey", "jockey", "whiskey",
        "author", "authors", "passage", "passages", "passenger", "passengers", "compass", "passion",
        "hashtag", "hashtags", "design", "designs", "designer", "designers", "insight", "insights", "signal", "signals",
        "accessibility", "accessory", "accessories"
    ]

    /// File services whose share link carries an id or a key by design: the person who made the link chose to let
    /// anyone holding it open the file. Named by host, first path segment and parameter; the same parameter anywhere
    /// else, and any other parameter here, is judged as usual.
    private static let publicShareParameters: [(hosts: Set<String>, firstSegments: Set<String>, names: Set<String>)] = [
        // https://help.dropbox.com/share/force-download shows `/scl/fi/…?rlkey=…&dl=1`.
        (["dropbox.com", "www.dropbox.com", "dl.dropboxusercontent.com"], ["scl"], ["rlkey"]),
        // https://developers.google.com/workspace/drive/api/guides/resource-keys: a link-shared file's extra parameter.
        (["drive.google.com", "docs.google.com", "drive.usercontent.google.com"], ["uc", "open", "download", "file"], ["id", "resourcekey"]),
        // https://www.backblaze.com/apidocs/b2-download-file-by-id: a file in a private bucket needs an authorization too.
        (["f000.backblazeb2.com", "f001.backblazeb2.com", "f002.backblazeb2.com", "f003.backblazeb2.com", "f004.backblazeb2.com", "f005.backblazeb2.com"], ["b2api"], ["fileid"]),
        // Spotify's share button adds `si`, which says who shared the link and opens nothing.
        (["open.spotify.com"], ["episode", "show"], ["si"])
    ]

    /// Labels an episode's file name puts beside a number (`ep01`, `part2`, `v2`), and units after one (`21st`, `128kbps`).
    private static let numberedLabels: Set<String> = [
        "e", "ep", "eps", "episode", "s", "season", "series", "pt", "part", "v", "ver", "version", "vol", "volume",
        "ch", "chapter", "no", "num", "number", "day", "week", "take", "track", "mix", "edit", "draft", "final", "mp"
    ]
    /// Query names whose value is a title in words, so a word slug there is a title, not a token (`?title=our-family-stories-ep-12`).
    /// Any other name, `?s=` included, can carry anything, so its value stays under the plain shape rule.
    private static let titleQueryNames: Set<String> = ["title"]
    /// Query names whose hex value is a file's version, put there to refresh a cache (`episode.mp3?v=<hash>`, #6555).
    private static let versionQueryNames: Set<String> = ["v", "ver", "version"]
    /// Audio, video and transcript files a show serves, whose name may be the file's hash (#6555).
    private static let mediaFileExtensions: Set<String> = [
        "mp3", "m4a", "aac", "ogg", "oga", "opus", "wav", "flac", "mp4", "m4v", "webm", "vtt", "srt"
    ]
    private static let numberUnits: Set<String> = [
        "st", "nd", "rd", "th", "am", "pm", "s", "m", "h", "min", "mins", "k", "kb", "kbps", "hz", "khz"
    ]

    /// True for a Substack audio or transcript file, `api.substack.com/feed/podcast/<post>/<32 hex>.mp3` (#6555). Substack
    /// writes this one shape for every show: the hex in a public episode's address is the file's name, and a paid feed's
    /// episodes look the same. So the link itself passes ``shareableLink(_:)``, and only the show's feed says whether it
    /// may go: anything holding an item asks `AutomaticSourceAccess`, and a caller with a bare link and no item must not
    /// send one of these. Only the exact lowercase spelling Substack writes counts. A `/private/` path never does.
    public static func needsFeedVerdict(_ value: String?) -> Bool {
        guard let value, let components = URLComponents(string: value) else { return false }
        return isSubstackFile(host: components.host?.lowercased(), path: components.percentEncodedPath)
    }

    /// True when the link names private access outright: a user or password in it, a private provider's host, a private
    /// path word (`/members/`, `%70remium`) or a credential parameter (`?auth=`, `?accessToken=`). A long code in the
    /// path or a query value is not counted: that is only a guess from its shape, which ``shareableLink(_:)`` makes each
    /// time but which nothing should store for good (#6555, `AutomaticSourceAccess.keepingPrivateFeedMark`).
    public static func namesPrivateAccess(_ value: String?) -> Bool {
        guard let value, let components = URLComponents(string: value), looksLikeLink(value),
              let host = components.host?.lowercased(), !host.isEmpty else { return false }
        if components.user != nil || components.password != nil { return true }
        if privateHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        let segments = components.percentEncodedPath.split(separator: "/").map(String.init)
        if segments.contains(where: { segment in
            fullyDecoded(segment).split(separator: "/").contains { privatePathMarkers.contains(stem(of: $0).lowercased()) }
        }) {
            return true
        }
        let shareNames = publicShareParameters
            .first { $0.hosts.contains(host) && $0.firstSegments.contains(segments.first ?? "") }?.names ?? []
        return (components.percentEncodedQuery ?? "").split(separator: "&").contains { item in
            let name = fullyDecoded(String(item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]))
            return !shareNames.contains(name.lowercased()) && nameHoldsCredential(name)
        }
    }

    private static func isSubstackFile(host: String?, path: String) -> Bool {
        guard host == "api.substack.com" else { return false }
        var parts = path.split(separator: "/", omittingEmptySubsequences: false)[...]
        guard parts.starts(with: ["", "feed", "podcast"]) else { return false }
        parts = parts.dropFirst(3)
        var ending = ".mp3"
        if parts.first == "transcript" {
            parts = parts.dropFirst()
            ending = ".vtt"
        }
        guard parts.count == 2, let post = parts.first, let file = parts.last, file.hasSuffix(ending) else { return false }
        let name = file.dropLast(ending.count)
        return !post.isEmpty && post.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
            && name.utf8.count == 32
            && name.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }

    /// An address that URL readers disagree on (#6555 audit on b55b270): a browser reads `\` as `/` and drops tab and
    /// newline, so `https://cdn.example.net\members/e.mp3` reaches `/members/` while a stricter reader sees it as part of
    /// the host and never checks the path. Any `\`, control character or space as written, or a `\` or control character
    /// once decoded (`%5C`, `%0A`), makes the link private rather than guess which reading the server takes.
    private static func isAmbiguousAddress(_ value: String) -> Bool {
        func odd(_ scalar: Unicode.Scalar, spaceToo: Bool) -> Bool {
            scalar == "\\" || scalar.value < 0x20 || scalar.value == 0x7F || (spaceToo && scalar == " ")
        }
        return value.unicodeScalars.contains { odd($0, spaceToo: true) }
            || fullyDecoded(value).unicodeScalars.contains { odd($0, spaceToo: false) }
    }

    private static func isShareableLink(_ value: String) -> Bool {
        guard !isAmbiguousAddress(value), let components = URLComponents(string: value), looksLikeLink(value),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil else { return false }
        if privateHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return false
        }
        let allowsHexIdentifiers = publicHexIdentifierFeedHosts.contains(host)
        let segments = components.percentEncodedPath.split(separator: "/").map(String.init)
        let isSubstackFile = isSubstackFile(host: host, path: components.percentEncodedPath)
        for (index, segment) in segments.enumerated() where !isSubstackFile {
            if isPublicIdentifier(segments, at: index, host: host) { continue }
            if pathSegmentHoldsCredential(segment, allowsHexIdentifiers: allowsHexIdentifiers) { return false }
        }
        let shareNames = publicShareParameters
            .first { $0.hosts.contains(host) && $0.firstSegments.contains(segments.first ?? "") }?.names ?? []
        // Each name and value is decoded here, not by `queryItems`, which leaves a whole item
        // undecoded when one escape in it is malformed (`?%74oken=abc%zz`, #945).
        for item in (components.percentEncodedQuery ?? "").split(separator: "&") {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = fullyDecoded(String(pair[0]))
            if shareNames.contains(name.lowercased()) { continue }
            if nameHoldsCredential(name) { return false }
            if pair.count > 1, versionQueryNames.contains(name.lowercased()), isHexName(fullyDecoded(String(pair[1]))) { continue }
            if pair.count > 1, looksLikeSecret(fullyDecoded(String(pair[1])), allowsWordSlug: titleQueryNames.contains(name.lowercased())) {
                return false
            }
        }
        if let fragment = components.percentEncodedFragment, fragmentHoldsCredential(fragment) { return false }
        return true
    }

    /// One path segment, read after percent-decoding so `%70remium` is `premium` (#1050).
    private static func pathSegmentHoldsCredential(_ segment: String, allowsHexIdentifiers: Bool) -> Bool {
        let decoded = fullyDecoded(segment)
        // An encoded slash (`%2F`) keeps several segments inside one; a marker behind it still counts.
        let parts = decoded.split(separator: "/")
        for part in parts where privatePathMarkers.contains(stem(of: part).lowercased()) {
            return true
        }
        // An encoded URL inside a segment (anchor.fm) holds a long run of its own, which the secret
        // shape would mistake for a token, so it is judged whole. Any other segment is judged part by
        // part, as the path segments an encoded slash makes of it: that includes a token with a slash
        // before or after it (`TOKEN%2F`), which leaves one part, not several (#945).
        if !decoded.contains("://") {
            return parts.contains { part in
                let partStem = stem(of: part)
                if allowsHexIdentifiers, isHyphenlessUUID(partStem) { return false }
                return looksLikeSecret(partStem, allowsWordSlug: true)
            }
        }
        let wholeStem = stem(of: decoded[...])
        if allowsHexIdentifiers, isHyphenlessUUID(wholeStem) { return false }
        return looksLikeSecret(wholeStem)
    }

    /// The `#fragment` never reaches a server, but the link is copied into packets, notes, OPML,
    /// Readwise and the community map, so a secret kept there travels with it (#1050). Only a
    /// credential-looking fragment is refused: an ordinary anchor such as `#section-2` is on every
    /// public article. A fragment is read every way it is usually used, and any one reading is enough:
    /// - as a route when it holds `/` (`#/private/abc`, `#!/members/abc`), with the path's marker rules;
    /// - as path segments or a bare anchor, refused when one is a long opaque token (the path's length rule);
    /// - as a query string: every `name=value` pair, and every item after a `?`, with the query's
    ///   name and length rules (`#token=abc`, `#/access_token=abc&x=1`, `#/list?auth=abc`).
    private static func fragmentHoldsCredential(_ percentEncodedFragment: String) -> Bool {
        var fragment = fullyDecoded(percentEncodedFragment)
        // A browser consumes everything from ":~:" on as a text-fragment directive that quotes the
        // page (`#:~:text=Q%26A%20on%20passwords`). It holds no credential, and its quoted words
        // must not be read as names.
        if let directive = fragment.range(of: ":~:") { fragment = String(fragment[..<directive.lowerBound]) }
        if fragment.hasPrefix("!") { fragment.removeFirst() }
        let halves = fragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let head = halves[0]
        let tail = halves.count > 1 ? halves[1] : ""
        let segments = head.split(separator: "/")
        if head.contains("/"), segments.contains(where: { privatePathMarkers.contains(stem(of: $0).lowercased()) }) {
            return true
        }
        if segments.contains(where: { looksLikeSecret(stem(of: $0)) }) { return true }
        for item in head.split(separator: "&") where item.contains("=") && queryItemHoldsCredential(item) { return true }
        for item in tail.split(separator: "&") where queryItemHoldsCredential(item) { return true }
        return false
    }

    /// One `name=value` item, with the query's rules: a credential-like name, or a value that is a long opaque token.
    private static func queryItemHoldsCredential(_ item: Substring) -> Bool {
        let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if nameHoldsCredential(String(pair[0])) { return true }
        return pair.count > 1 && looksLikeSecret(String(pair[1]))
    }

    /// A parameter name that holds a credential fragment anywhere but inside an ordinary word. The words are taken out
    /// of the name and the rest is searched as one string, so nothing but those words is excused.
    private static func nameHoldsCredential(_ name: String) -> Bool {
        guard credentialQueryNameFragments.contains(where: name.lowercased().contains) else { return false }
        var rest = ""
        var word = ""
        func isOrdinary(_ part: String) -> Bool { ordinaryNameWords.contains(part.lowercased()) }
        func endWord() {
            guard !isOrdinary(word) else { rest += " "; word = ""; return }
            // `searchKeywords` is two parts: a capital after a small letter or a digit starts the next one.
            var part = ""
            for character in word {
                if let last = part.last, character.isUppercase, !last.isUppercase {
                    rest += isOrdinary(part) ? " " : part
                    part = ""
                }
                part.append(character)
            }
            rest += isOrdinary(part) ? " " : part
            word = ""
        }
        for character in name {
            if character.isASCII, character.isLetter || character.isNumber { word.append(character) } else { endWord(); rest.append(character) }
        }
        endWord()
        let searched = rest.lowercased()
        return credentialQueryNameFragments.contains(where: searched.contains)
    }

    /// A long path segment that a public service puts in every link of its kind, so its shape says nothing:
    /// - a Google Drive file id (`/file/d/<id>/view`), as in `publicShareParameters`;
    /// - a Git commit in a GitHub file link. A private repository's raw link needs a `token` as well;
    /// - a Spotify for Creators episode page, which ends the title's words with a short id (`…-We-Begin-e2r4t5y`);
    /// - a Wix site's audio file, `static.wixstatic.com/mp3/<6 hex>_<32 hex>.mp3`: the site's id and the file's;
    /// - a GitHub gist's id, `gist.githubusercontent.com/<user>/<32 hex>/raw/[<commit>/]<file>`. A secret gist is one
    ///   whose owner chose to let anyone holding the link read it, as with the file services above;
    /// - a Medium story, which ends the title's words with a 12-hex id (`…/@sam/how-we-made-it-1a2b3c4d5e6f`). Its friend
    ///   link's key is a query value (`?sk=`), judged as usual;
    /// - a Megaphone feed, `feeds.megaphone.fm/<network or show name><10 digits>`, all capitals or all small letters
    ///   (NASA's is `nationalaeronauticsandspaceadministration1776343825`, #7193).
    private static func isPublicIdentifier(_ segments: [String], at index: Int, host: String) -> Bool {
        let segment = segments[index]
        if isHexNamedMediaFile(segments, at: index, host: host) { return true }
        if host == "feeds.megaphone.fm" { return segments.count == 1 && isMegaphoneFeedName(segment) }
        if host == "medium.com" || host.hasSuffix(".medium.com") {
            guard index == segments.count - 1, let dash = segment.lastIndex(of: "-") else { return false }
            let identifier = segment[segment.index(after: dash)...]
            return (8...12).contains(identifier.utf8.count) && identifier.utf8.allSatisfy(isLowercaseHex)
                && dash > segment.startIndex && !pathSegmentHoldsCredential(String(segment[..<dash]), allowsHexIdentifiers: false)
        }
        switch host {
        case "static.wixstatic.com":
            guard index == 1, segments.count == 2, segments[0] == "mp3", segment.hasSuffix(".mp3") else { return false }
            let name = Array(segment.utf8.dropLast(4))
            return name.count == 39 && name[6] == UInt8(ascii: "_")
                && name[..<6].allSatisfy(isLowercaseHex) && name[7...].allSatisfy(isLowercaseHex)
        case "gist.githubusercontent.com", "gist.github.com":
            if index == 1 { return isGistID(segment) && (segments.count == 2 || segments[2] == "raw") }
            return index == 3 && segments[2] == "raw" && isGistID(segments[1]) && isCommit(segment)
        case "drive.google.com":
            return index == 2 && segments[0] == "file" && segments[1] == "d"
                && segment.utf8.allSatisfy { isASCIILetterOrDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }
        case "raw.githubusercontent.com":
            return index == 2 && isCommit(segment)
        case "github.com":
            return index == 3 && ["raw", "blob"].contains(segments[2]) && isCommit(segment)
        case "podcasters.spotify.com", "creators.spotify.com", "anchor.fm":
            guard index > 0, segments[index - 1] == "episodes", let dash = segment.lastIndex(of: "-") else { return false }
            let identifier = segment[segment.index(after: dash)...]
            return identifier.first == "e" && (5...10).contains(identifier.utf8.count) && identifier.utf8.allSatisfy(isASCIILetterOrDigit)
                && !pathSegmentHoldsCredential(String(segment[..<dash]), allowsHexIdentifiers: false)
        default:
            return false
        }
    }

    /// Letters of one case, then ten digits. A token mixes digits in among its letters, or mixes their case.
    private static func isMegaphoneFeedName(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count > 10, bytes.suffix(10).allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return false }
        let name = bytes.dropLast(10)
        return name.allSatisfy({ (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) })
            || name.allSatisfy({ (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) })
    }

    /// The last segment, an audio, video or transcript file named by its hash (`<32 hex>.mp3` on a CDN), as homemade
    /// shows' hosts name files (#6555 Design item 3: a long code in the address doesn't make a public show private). A paid
    /// episode's file can look the same; that is the Design's accepted cost, and the audio of a show whose feed is private
    /// stays out through `AutomaticSourceAccess` (#5340). Substack's own files are left to ``needsFeedVerdict(_:)``.
    private static func isHexNamedMediaFile(_ segments: [String], at index: Int, host: String) -> Bool {
        // `api.substack.com.` (a trailing dot) is the same host, so the dot can't move a Substack file out of its feed check.
        var bareHost = Substring(host)
        while bareHost.hasSuffix(".") { bareHost = bareHost.dropLast() }
        guard index == segments.count - 1, bareHost != "substack.com", !bareHost.hasSuffix(".substack.com") else { return false }
        let parts = segments[index].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, mediaFileExtensions.contains(parts[1].lowercased()) else { return false }
        return isHexName(String(parts[0]))
    }

    /// 32 to 64 lowercase hex digits: an MD5, SHA-1 or SHA-256 written as a name.
    private static func isHexName(_ value: String) -> Bool {
        (32...64).contains(value.utf8.count) && value.utf8.allSatisfy(isLowercaseHex)
    }

    private static func isGistID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy(isLowercaseHex)
    }

    private static func isLowercaseHex(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
    }

    private static func isCommit(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { hexValue($0) != nil }
    }

    private static func isASCIILetterOrDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"): true
        default: false
        }
    }

    /// The segment up to its first dot: `premium.rss` is the marker `premium`.
    private static func stem(of segment: Substring) -> String {
        segment.split(separator: ".", maxSplits: 1).first.map(String.init) ?? String(segment)
    }

    /// Percent-decodes `value` until it stops changing, at most three rounds. Some servers and
    /// proxies decode twice, so `%2570remium` can reach the origin as `premium`.
    ///
    /// Decoding is lenient, as a browser or a tolerant server is: an escape that is not two hex
    /// digits (`%zz`, a lone `%`) stays as written and the valid escapes around it still decode, so
    /// one bad escape cannot keep `%70remium.rss%zz` from being read as `premium.rss%zz` (#945).
    /// Bytes that are not valid UTF-8 after decoding become U+FFFD, which no check treats as a secret.
    private static func fullyDecoded(_ value: String) -> String {
        var current = value
        for _ in 0..<3 {
            let decoded = decodedOnce(current)
            guard decoded != current else { break }
            current = decoded
        }
        return current
    }

    private static func decodedOnce(_ value: String) -> String {
        let input = Array(value.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            if input[index] == UInt8(ascii: "%"), index + 2 < input.count,
               let high = hexValue(input[index + 1]), let low = hexValue(input[index + 2]) {
                output.append(high << 4 | low)
                index += 3
            } else {
                output.append(input[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    /// A long opaque run of letters and digits, as used for tokens, signatures and API keys.
    /// UUIDs are excluded: public podcast hosts (Simplecast, Omny, Art19) put them in every link.
    ///
    /// A `%` that is left after decoding is a stray one (`%zz`, a trailing `%`) or a literal percent
    /// sign. It is dropped first, so a bad escape beside a token cannot keep the token from being seen (#945).
    private static func looksLikeSecret(_ value: String, allowsWordSlug: Bool = false) -> Bool {
        let trimmed = value
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        guard trimmed.count >= 32, UUID(uuidString: trimmed) == nil else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard trimmed.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        if allowsWordSlug, isWordSlug(trimmed) { return false }
        return trimmed.contains(where: \.isLetter) && trimmed.contains(where: \.isNumber)
    }

    /// An article's address words in a path segment, such as `analyzing-sb-27-keeping-human-control` (#6277): three
    /// or more parts split by `-` or `_`, each all letters or all digits. A long slug with a bill number, a year or a
    /// news site's id (`biden-says-he-will-not-run-153512345`) was read as a token, so the listener's own article lost
    /// its "Open Original Source" link and packets lost its address. A random token almost never splits that way: its
    /// parts mix letters and digits (`aB3x-9Qz…`). Only path segments get this: a query value or an anchor stays under
    /// the plain shape rule, since a neutral name (`?s=`, `#…`) can carry anything. A word-style token of 32+ characters
    /// in a path (`correct-horse-battery-staple-8472-x`) is the accepted miss.
    ///
    /// An episode's file name also puts a label beside a number (`my-show-s01e01-the-first-one`, `…-ep12-final`,
    /// `…-55k-…`), so a part may be one of those (#6555). Two parts are enough when neither is a long number and the
    /// letters read as words (`ConversationsWithGrandma_20261201`): a word and a long number can be a member and their
    /// id, and random letters (`QzKxPmWn…_20261201`) are not words. One part is enough when it is words in camel case
    /// ending in a numbered label (`ConversationsWithGrandmaEpisode12`).
    private static func isWordSlug(_ value: String) -> Bool {
        let parts = value.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        if parts.count == 1 { return isCamelCaseLabel(parts[0]) }
        guard parts.count >= 3 || (parts.count == 2 && parts.allSatisfy { part in
            (part.count <= 14 || !part.allSatisfy(\.isNumber)) && (!part.allSatisfy(\.isLetter) || camelCaseWords(part) != nil)
        }) else { return false }
        return parts.allSatisfy { part in
            part.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
                || part.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
                || isNumberedLabel(part) || isCamelCaseLabel(part)
        }
    }

    /// The words of `ConversationsWithGrandma` or `ourFamily`, or nil when the letters don't read as words: each word is
    /// two or more ASCII letters, a capital only at its start, with a vowel (`y` counts). A random run of letters
    /// (`QzKxPm`) fails on a word with no vowel or on two capitals together.
    private static func camelCaseWords(_ value: some StringProtocol) -> [Substring]? {
        let letters = Substring(value)
        guard !letters.isEmpty, letters.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        var words: [Substring] = []
        var start = letters.startIndex
        for index in letters.indices where index != letters.startIndex && letters[index].isUppercase {
            words.append(letters[start..<index])
            start = index
        }
        words.append(letters[start...])
        for word in words {
            guard word.count >= 2, word.dropFirst().allSatisfy(\.isLowercase),
                  word.lowercased().contains(where: { "aeiouy".contains($0) }) else { return nil }
        }
        return words
    }

    /// Camel-case words that end in a numbered label and up to four digits: `ConversationsWithGrandmaEpisode12`.
    private static func isCamelCaseLabel(_ part: String) -> Bool {
        let digits = part.reversed().prefix(while: \.isNumber).count
        guard (1...4).contains(digits), part.utf8.allSatisfy({ $0 < 0x80 }),
              let words = camelCaseWords(part.dropLast(digits)), words.count >= 2,
              let label = words.last else { return false }
        return numberedLabels.contains(label.lowercased())
    }

    /// `ep01`, `21st`, `s01e01`, or the middle of a time stamp (`2026-12-21T17-04`).
    private static func isNumberedLabel(_ part: String) -> Bool {
        var runs: [String] = []
        for character in part.lowercased() {
            if let last = runs.last?.last, last.isNumber == character.isNumber { runs[runs.count - 1].append(character) } else { runs.append(String(character)) }
        }
        switch runs.count {
        case 2 where runs[0].first?.isLetter == true: return numberedLabels.contains(runs[0]) && runs[1].count <= 4
        case 2: return runs[0].count <= 5 && numberUnits.contains(runs[1])
        case 3: return runs[1] == "t" && runs[0].count == 2 && runs[2].count == 2
        case 4: return runs[0] == "s" && runs[1].count <= 3 && runs[2] == "e" && runs[3].count <= 3
        default: return false
        }
    }

    private static func isHyphenlessUUID(_ value: String) -> Bool {
        value.count == 32 && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }
    }

    private static func looksLikeLink(_ value: String) -> Bool {
        guard let scheme = URLComponents(string: value)?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
