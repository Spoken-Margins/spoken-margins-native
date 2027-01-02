import Foundation

/// #359: the words a Library row uses for what an item is and where it came from.
/// A row used to show the stored media type ("Transcript Backed Media") and a raw
/// URL as its byline, and the two PDF readers differed only by an unlabelled icon.
public enum LibraryRowWording {
    /// The kind the Library filter sorts an item under.
    public static func contentType(
        mediaType: String,
        sourceReference: String?,
        sourceReferenceType: String?
    ) -> LibraryContentTypeFilter {
        // A meeting transcript is text whatever its file is called ("notes.pdf.txt" is still a transcript) (#2997).
        if sourceReferenceType == TranscriptItemText.referenceType { return .text }
        // An audiobook heard in another app is a text item holding its notes, but it files under Audiobook (#1989
        // Design, screen 8). A paper book stays Text.
        if sourceReferenceType == OutsideBook.audiobookReferenceType { return .audiobook }
        if sourceReference?.lowercased().contains(".pdf") == true { return .pdf }
        switch mediaType.lowercased() {
        case "pdf": return .pdf
        case "epub": return .epub
        case "article", TargetType.browserOwnedMedia.rawValue: return .article
        case "podcast", TargetType.transcriptBackedMedia.rawValue: return .podcast
        case "audiobook": return .audiobook
        default:
            return sourceReferenceType == "url" ? .article : .text
        }
    }

    /// Whether an item is a PDF by the Library filter's own rule. One helper, so every menu, sheet and screen that
    /// only makes sense for a PDF (Export PDF with Margins, the Paper note, #4338, #4340) agrees with the "PDF" filter.
    public static func isPDF(mediaType: String, sourceReference: String?, sourceReferenceType: String?) -> Bool {
        contentType(mediaType: mediaType, sourceReference: sourceReference, sourceReferenceType: sourceReferenceType) == .pdf
    }

    /// The kind in words, matching the Library filter's names so a listener can
    /// filter by what a row says. `usesNewReader` marks a PDF read through the
    /// structured-document reader, so it can be told apart from an older import
    /// of the same file.
    public static func kindLabel(
        mediaType: String,
        sourceReference: String?,
        sourceReferenceType: String?,
        usesNewReader: Bool
    ) -> String {
        if mediaType.lowercased() == "guided_tour" { return "Guided tour" }
        if SpokenNoteItem.isSpokenNote(mediaType: mediaType) { return "Spoken note" }
        if sourceReferenceType == TranscriptItemText.referenceType { return "Transcript" }
        switch contentType(mediaType: mediaType, sourceReference: sourceReference, sourceReferenceType: sourceReferenceType) {
        case .pdf:
            // The app reads a PDF through the new reader only when it's stored as "pdf".
            return usesNewReader && mediaType.lowercased() == "pdf" ? "PDF, new reader" : "PDF"
        case .epub: return "EPUB"
        case .article: return "Article"
        case .podcast: return "Podcast"
        case .audiobook: return "Audiobook"
        case .text, .all: return "Text"
        }
    }

    /// Who or where an item is from, or nil when there's nothing worth showing.
    /// A web address shows as its site ("arxiv.org"), never as the raw URL.
    public static func byline(sourceTitle: String?, author: String?, title: String) -> String? {
        for candidate in [sourceTitle, author] {
            guard let value = readableName(candidate) else { continue }
            if value.caseInsensitiveCompare(title) != .orderedSame { return value }
        }
        return nil
    }

    /// A source or author name as a listener may see it, or nil when there is nothing readable. A web address
    /// becomes its site ("arxiv.org"); any other address (`note://…`, `bundled://…`, `file://…`) is an internal
    /// reference, never a name, so it gives nil (#5345: a spoken note's player showed `note://<id>`).
    public static func readableName(_ candidate: String?) -> String? {
        guard var value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix("[["), value.hasSuffix("]]") {
            value = String(value.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if isAddress(value) { return webSiteName(value) }
        return value.isEmpty ? nil : value
    }

    /// A URL of any scheme ("https://…", "file://…", "bundled://…") or a bare "www." address.
    private static func isAddress(_ value: String) -> Bool {
        !value.contains(" ") && (value.contains("://") || value.lowercased().hasPrefix("www."))
    }

    /// The Library row's count of the listener's own Margins: "1 Margin", "3 Margins". Nil for none, so a row with
    /// no Margins stays quiet (#2394). The words carry it; the row adds an icon, never a colour alone.
    public static func marginCountLine(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 Margin" : "\(count) Margins"
    }

    /// The site of a web address, without "www."; nil for any other kind of address.
    private static func webSiteName(_ value: String) -> String? {
        let lowered = value.lowercased()
        let web = lowered.hasPrefix("www.") ? "https://\(value)" : value
        guard lowered.hasPrefix("www.") || lowered.hasPrefix("http://") || lowered.hasPrefix("https://"),
              let host = URL(string: web)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Where a row stands in an ordered list, a collection's screen (#5473): "3" on screen, "3 of 8" to VoiceOver.
public struct LibraryRowPlace: Equatable, Sendable {
    public let visible: String
    public let spoken: String

    public init(visible: String, spoken: String) {
        self.visible = visible
        self.spoken = spoken
    }
}

/// A Library row's detail line, split so the item's length never truncates (#305 audit).
/// The row shows its `lead` (a collection's place number and the length, #5473) in its own text with room kept for it,
/// then `rest` on the same line, which is what gives way to a long byline or status.
public struct LibraryRowDetail: Equatable, Sendable {
    /// "about 25 min" for a text item; nil when there's no length to show (podcasts).
    public let length: String?
    /// The item's place in a collection, "3"; nil in the Library, where rows have no order of their own (#5473).
    public let place: String?
    /// The match note, byline, kind, listening progress and status, joined with " · ".
    public let rest: String

    /// - Parameter matched: why a search listed the row when its title, source and author do not match, "From Sam and
    ///   2 friends" (#4649). It leads `rest`, so a long byline cuts itself, not the reason.
    /// - Parameter place: the row's place in a collection (#5473). It goes before the length in `lead`.
    /// - Parameter kindLeads: the kind says something the row must not lose, "Opening only" (#7148), so it goes before
    ///   the byline and a long source name cuts itself.
    public init(
        byline: String?, kind: String, length: String?, listening: String?, status: String?, matched: String? = nil,
        place: String? = nil, draft: String? = nil, kindLeads: Bool = false
    ) {
        self.length = Self.nonEmpty(length)
        self.place = Self.nonEmpty(place)
        let source: [String?] = kindLeads ? [kind, byline] : [byline, kind]
        rest = ([matched] + source + [draft, listening, status]).compactMap(Self.nonEmpty)
            .joined(separator: Self.separator)
    }

    /// "Draft 2" on a row whose document has several drafts, "New draft?" on one the listener is asked about (#5523), or
    /// nil. It follows the kind: "19 min · Text · Draft 2".
    public static func draftLabel(draftNumber: Int?, asked: Bool) -> String? {
        if let draftNumber { return "Draft \(draftNumber)" }
        return asked ? "New draft?" : nil
    }

    /// The part of the line that never truncates: the place and the length, "3 · 41 min"; nil when neither is there.
    public var lead: String? {
        let parts = [place, length].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: Self.separator)
    }

    /// The whole line as one string, for sizes where the row wraps instead of truncating. It starts with the lead.
    public var fullLine: String {
        [lead, rest].compactMap(Self.nonEmpty).joined(separator: Self.separator)
    }

    /// The text that follows the length on the line: " · " and the rest, or nothing.
    public var restAfterLength: String {
        guard length != nil, !rest.isEmpty else { return rest }
        return Self.separator + rest
    }

    /// The text that follows the lead on the line: " · " and the rest, or the rest alone when there is no lead.
    public var restAfterLead: String {
        guard lead != nil, !rest.isEmpty else { return rest }
        return Self.separator + rest
    }

    static let separator = " · "

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
