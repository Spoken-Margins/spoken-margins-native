import Foundation

/// What an Import Inbox row says for a share that could not be added (#6461): a title from what the share was, and a
/// source line a listener can read.
///
/// Before, every such row was titled "Podcast or audio link", whatever was shared, and its source line was the
/// handoff's raw input, which for a PDF shared from Files is a path inside the app's container. A file is now named by
/// its file name and described in words; a web link shows its host (in Unicode) and path only. No file path, user
/// name, password or query is ever returned.
public struct ImportInboxShareLabel: Equatable, Sendable {
    public let title: String
    public let source: String

    /// Surfaces that hand off a PDF (`SourceLinkHandoff`'s `sourceSurface`).
    static let pdfSurfaces: Set<String> = ["share_sheet_pdf", "share_sheet_pdf_file", "safari_extension_pdf"]

    public init(inputURL: String, sourceSurface: String) {
        let input = inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let saysPDF = Self.pdfSurfaces.contains(sourceSurface)
        if input.hasPrefix("/") || input.lowercased().hasPrefix("file:") {
            let url = input.hasPrefix("/") ? URL(fileURLWithPath: input) : URL(string: input)
            let isPDF = saysPDF || url?.pathExtension.lowercased() == "pdf"
            let name = (url.map { $0.hasDirectoryPath ? "" : $0.lastPathComponent } ?? "")
            let shown = Self.oneLine(name == "/" ? "" : name)
            title = shown.isEmpty ? (isPDF ? "Shared PDF" : "Shared file") : shown
            source = isPDF ? "PDF shared from another app" : "File shared from another app"
            return
        }
        guard let url = URL(string: input), let scheme = url.scheme?.lowercased() else {
            title = "Something you shared"
            source = ""
            return
        }
        guard scheme == "https" || scheme == "http", let rawHost = url.host, !rawHost.isEmpty else {
            title = "Shared link"
            source = ""
            return
        }
        let readable = Self.unicodeHost(rawHost.lowercased())
        let host = readable.hasPrefix("www.") ? String(readable.dropFirst(4)) : readable
        if host == "docs.google.com" {
            title = "Google Doc"
        } else if saysPDF || url.pathExtension.lowercased() == "pdf" {
            title = Self.oneLine("PDF from \(host)")
        } else {
            title = Self.oneLine("Link from \(host)")
        }
        source = Self.hostAndPath(url, readableHost: readable)
    }

    /// The row for a web page captured in Safari or the share sheet that could not be added (#6750): the page's own
    /// title, and a source line only when the page has a web address. Safari's error page has a `data:text/html,`
    /// address, and `about:`, `blob:` and `file:` addresses name nothing a listener could open either, so those rows
    /// show no source line rather than the raw address.
    public init(pageURL: String, pageTitle: String) {
        let input = pageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = ""
        if let url = URL(string: input), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
           let rawHost = url.host, !rawHost.isEmpty {
            let readable = Self.unicodeHost(rawHost.lowercased())
            host = readable.hasPrefix("www.") ? String(readable.dropFirst(4)) : readable
            source = Self.hostAndPath(url, readableHost: readable)
        } else {
            source = ""
        }
        let shown = Self.titleLine(pageTitle)
        title = shown.isEmpty ? (host.isEmpty ? "Shared page" : Self.oneLine("Page from \(host)")) : shown
    }

    /// A page's title on one line, as the page wrote it otherwise (review, #6750): only control characters (Cc), such as
    /// a newline or a tab, become spaces, so a joined emoji, a soft hyphen or a Persian or Indic joiner stays whole.
    static func titleLine(_ text: String, limit: Int = 200) -> String {
        var cleaned = ""
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            let isSpace = scalar.properties.generalCategory == .control || scalar.properties.isWhitespace
            if isSpace {
                if !lastWasSpace { cleaned.unicodeScalars.append(" ") }
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
            lastWasSpace = isSpace
        }
        if cleaned.hasSuffix(" ") { cleaned.removeLast() }
        return cleaned.count > limit ? String(cleaned.prefix(limit - 1)) + "\u{2026}" : cleaned
    }

    /// Host and path only: never a user name, password, query or fragment, which can carry a token (review, #6461).
    static func hostAndPath(_ url: URL, readableHost: String) -> String {
        let path = url.path.removingPercentEncoding ?? url.path
        return oneLine(readableHost + (path == "/" ? "" : path), limit: 200)
    }

    /// A host as a listener reads it: each `xn--` label decoded from Punycode (RFC 3492), so "xn--r8jz45g.jp" reads
    /// "例え.jp". A label that does not decode, or decodes to something that could pass for another name
    /// (`isReadableLabel`), is kept as written.
    static func unicodeHost(_ host: String) -> String {
        host.split(separator: ".", omittingEmptySubsequences: false).map { label -> String in
            guard label.hasPrefix("xn--"), let decoded = punycodeDecode(String(label.dropFirst(4))), isReadableLabel(decoded) else {
                return String(label)
            }
            return decoded
        }.joined(separator: ".")
    }

    /// True when a decoded label is safe to show in place of its `xn--` form (second review, #6461): every scalar is a
    /// letter, a combining mark, a digit or a hyphen, and its letters are all one script, Japanese (Han, Hiragana,
    /// Katakana) and Korean (Hangul, Han) counting as one. So control characters, a full-width slash, a one-dot leader or a
    /// Cyrillic "а" among Latin letters keep the `xn--` form. Scripts are told by Unicode block ranges, since Swift
    /// exposes no script property; a letter outside the listed blocks keeps the `xn--` form too.
    static func isReadableLabel(_ label: String) -> Bool {
        guard !label.isEmpty else { return false }
        var scripts = Set<String>()
        for scalar in label.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber:
                continue
            case .dashPunctuation where scalar == "-":
                continue
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                guard let script = script(of: scalar) else { return false }
                scripts.insert(script)
            default:
                return false
            }
        }
        if scripts.count <= 1 { return true }
        return scripts.isSubset(of: ["Han", "Hiragana", "Katakana"]) || scripts.isSubset(of: ["Hangul", "Han"])
    }

    private static func script(of scalar: Unicode.Scalar) -> String? {
        let ranges: [(String, ClosedRange<UInt32>)] = [
            ("Latin", 0x0041...0x005A), ("Latin", 0x0061...0x007A), ("Latin", 0x00C0...0x024F), ("Latin", 0x1E00...0x1EFF),
            ("Latin", 0x2C60...0x2C7F), ("Latin", 0xA720...0xA7FF), ("Latin", 0xAB30...0xAB6F),
            ("Greek", 0x0370...0x03FF), ("Greek", 0x1F00...0x1FFF),
            ("Cyrillic", 0x0400...0x052F), ("Cyrillic", 0x1C80...0x1C8F), ("Cyrillic", 0x2DE0...0x2DFF), ("Cyrillic", 0xA640...0xA69F),
            ("Armenian", 0x0530...0x058F), ("Hebrew", 0x0590...0x05FF),
            ("Arabic", 0x0600...0x06FF), ("Arabic", 0x0750...0x077F), ("Arabic", 0x08A0...0x08FF),
            ("Devanagari", 0x0900...0x097F), ("Bengali", 0x0980...0x09FF), ("Tamil", 0x0B80...0x0BFF), ("Thai", 0x0E00...0x0E7F),
            ("Georgian", 0x10A0...0x10FF),
            ("Hangul", 0x1100...0x11FF), ("Hangul", 0x3130...0x318F), ("Hangul", 0xAC00...0xD7AF),
            ("Hiragana", 0x3040...0x309F), ("Katakana", 0x30A0...0x30FF), ("Katakana", 0x31F0...0x31FF),
            ("Han", 0x3400...0x4DBF), ("Han", 0x4E00...0x9FFF), ("Han", 0xF900...0xFAFF), ("Han", 0x20000...0x2FFFF),
        ]
        return ranges.first { $0.1.contains(scalar.value) }?.0
    }

    /// RFC 3492 decoding of one label's ASCII form (without "xn--"), or nil when it is not valid Punycode.
    static func punycodeDecode(_ input: String) -> String? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        var output: [UInt32] = []
        let scalars = Array(input.unicodeScalars)
        var rest = scalars[...]
        if let delimiter = scalars.lastIndex(of: "-") {
            for scalar in scalars[..<delimiter] {
                guard scalar.isASCII else { return nil }
                output.append(scalar.value)
            }
            rest = scalars[(delimiter + 1)...]
        }
        func digit(_ scalar: Unicode.Scalar) -> Int? {
            switch scalar.value {
            case 0x30...0x39: return Int(scalar.value) - 22
            case 0x41...0x5A: return Int(scalar.value) - 0x41
            case 0x61...0x7A: return Int(scalar.value) - 0x61
            default: return nil
            }
        }
        func adapt(_ delta: Int, _ count: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / count
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 { delta /= base - tMin; k += base }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        var n = 128, i = 0, bias = 72
        var index = rest.startIndex
        while index < rest.endIndex {
            let oldI = i
            var w = 1
            var k = base
            while true {
                guard index < rest.endIndex, let d = digit(rest[index]) else { return nil }
                index += 1
                let (product, overflow) = d.multipliedReportingOverflow(by: w)
                guard !overflow, i <= Int(Int32.max) - product else { return nil }
                i += product
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if d < t { break }
                w *= base - t
                guard w <= Int(Int32.max) else { return nil }
                k += base
            }
            bias = adapt(i - oldI, output.count + 1, oldI == 0)
            n += i / (output.count + 1)
            guard n <= 0x10FFFF else { return nil }
            i %= output.count + 1
            output.insert(UInt32(n), at: i)
            i += 1
        }
        var text = ""
        for value in output {
            guard let scalar = Unicode.Scalar(value) else { return nil }
            text.unicodeScalars.append(scalar)
        }
        return text.isEmpty ? nil : text
    }

    /// One line of at most 60 characters: control characters become spaces, runs of space collapse.
    static func oneLine(_ text: String, limit: Int = 60) -> String {
        let cleaned = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.count > limit ? String(cleaned.prefix(limit - 1)) + "\u{2026}" : cleaned
    }
}
