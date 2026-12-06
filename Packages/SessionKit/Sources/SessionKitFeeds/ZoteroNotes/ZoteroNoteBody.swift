import Foundation
import SessionKit

// #4342: the note one Margin becomes in Zotero, a child note on its paper's entry:
//
//     <p><strong>p. 14</strong>: {words}</p>
//     <blockquote><p>{passage}</p></blockquote>
//     <p>Spoken Margin · 22 Nov 2026 · Spoken Margins ref {ref}</p>
//
// The `ref` on the last line is how the app knows its own notes again after a lost write or a reinstall.

public struct ZoteroNoteBody: Equatable, Sendable {
    /// Every note the app writes carries this tag, and only notes with it are ever adopted.
    public static let tag = "Spoken Margins"
    /// Words and passage are each cut past this many characters, ending "…".
    public static let textLimit = 20_000

    /// The note's `note` field.
    public var html: String
    /// What the note says (`ZoteroNotePlainText.plain(html)`).
    public var plain: String
    /// SHA-256 of `plain`: what the ledger compares, so a change in markup alone is no change.
    public var digest: String

    public init(margin: ZoteroMargin) {
        var lines: [String] = []
        let words = Self.escape(Self.cut(margin.words))
        if let page = margin.page {
            lines.append("<p><strong>p. \(page)</strong>: \(words)</p>")
        } else {
            lines.append("<p>\(words)</p>")
        }
        let passage = margin.passage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !passage.isEmpty {
            lines.append("<blockquote><p>\(Self.escape(Self.cut(passage)))</p></blockquote>")
        }
        var footer = [margin.isWritten ? "Written Margin" : "Spoken Margin"]
        if let date = margin.recordedAt { footer.append(Self.dateText(date)) }
        footer.append("Spoken Margins ref \(margin.ref)")
        lines.append("<p>\(footer.joined(separator: " \u{00B7} "))</p>")
        html = lines.joined(separator: "\n")
        plain = ZoteroNotePlainText.plain(html)
        digest = ListeningEdition.digest(plain)
    }

    /// The first 12 hex characters of SHA-256 of `"<sessionId>:<marginId>"`.
    public static func ref(sessionId: String, marginId: String) -> String {
        String(ListeningEdition.digest(sessionId + ":" + marginId).prefix(12))
    }

    /// The ref a note's plain text carries as the app writes it ("Spoken Margins ref 0123456789ab", not followed by
    /// another hex digit); nil when it carries none.
    public static func ref(inPlainText plain: String) -> String? {
        guard let range = plain.range(of: #"Spoken Margins ref [0-9a-f]{12}(?![0-9a-fA-F])"#, options: .regularExpression) else {
            return nil
        }
        return String(plain[range].suffix(12))
    }

    /// "22 Nov 2026", the same in every locale and every time zone: the day is taken in UTC, so a listener who travels
    /// doesn't see every note rewritten with a different date.
    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")!
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    static func cut(_ text: String) -> String {
        text.count <= textLimit ? text : String(text.prefix(textLimit - 1)) + "\u{2026}"
    }

    /// HTML-escaped, with each line break as `<br>`.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        // "\r\n" is one Character in Swift, so each break is one case here.
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\r\n", "\n", "\r", "\u{2028}": out += "<br>"
            default: out.append(character)
            }
        }
        return out
    }
}
