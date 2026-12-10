import Foundation

// #4342: what a Zotero note says, without its HTML. Zotero rewrites a note's markup when it saves it (it wraps it in a
// `<div data-schema-version>`, may turn `&quot;` into `"`), so the app compares notes by these words, never by markup.

public enum ZoteroNotePlainText {
    /// Tags become spaces, entities are unescaped, and runs of whitespace collapse to one space, trimmed.
    public static func plain(_ html: String) -> String {
        var out = ""
        out.reserveCapacity(html.count)
        var inTag = false
        for character in html {
            if inTag {
                if character == ">" { inTag = false; out.append(" ") }
            } else if character == "<" {
                inTag = true
            } else {
                out.append(character)
            }
        }
        return collapse(unescape(out))
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "hellip": "\u{2026}",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}",
        "rdquo": "\u{201D}", "middot": "\u{00B7}",
    ]

    /// `&name;`, `&#123;` and `&#x7B;`. An `&` that starts none of these stays as it is.
    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                out.append(character)
                index = text.index(after: index)
                continue
            }
            let body = text[text.index(after: index)..<semicolon]
            var replacement: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                replacement = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if body.hasPrefix("#") {
                replacement = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[String(body)]
            }
            if let replacement {
                out += replacement
                index = text.index(after: semicolon)
            } else {
                out.append(character)
                index = text.index(after: index)
            }
        }
        return out
    }
}
