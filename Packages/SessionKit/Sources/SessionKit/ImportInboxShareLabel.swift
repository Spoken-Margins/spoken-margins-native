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
        // Host and path only: never a user name, password, query or fragment, which can carry a token (review, #6461).
        let path = url.path.removingPercentEncoding ?? url.path
        source = Self.oneLine(readable + (path == "/" ? "" : path), limit: 200)
    }

    /// A host as a listener reads it: each `xn--` label decoded from Punycode (RFC 3492), so "xn--r8jz45g.jp" reads
    /// "例え.jp". A label that does not decode is kept as it is.
    static func unicodeHost(_ host: String) -> String {
        host.split(separator: ".", omittingEmptySubsequences: false).map { label -> String in
            guard label.hasPrefix("xn--"), let decoded = punycodeDecode(String(label.dropFirst(4))) else { return String(label) }
            return decoded
        }.joined(separator: ".")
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
