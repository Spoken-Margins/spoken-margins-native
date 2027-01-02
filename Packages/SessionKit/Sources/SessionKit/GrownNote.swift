import Foundation

/// "Grow your notes" (#6004): the notes a folder set up from the first-Margin sheet holds.
///
/// A note per item grows from the first Margin: one paragraph per Margin, the listener's words first, the place as a
/// link back into the app. A note per Margin is one file per Margin plus one source note for the item. Both carry only
/// three properties (`source`, the tag, and the writer id), so the words are the first thing in the body.
///
/// These notes have their own destination type, store file, journal and writer (`GrownNotesWriter`), so folders set up
/// before keep their code and their bytes, and an older build never sees one of these folders.
public enum GrownNotesShape: String, Codable, CaseIterable, Sendable {
    /// All of an item's Margins share one note (the default).
    case item
    /// Each Margin gets its own note, linked to its item's note.
    case margin
}

/// Where a filed Margin lives instead of here (#6062): the project's note for the item, by its path in the vault.
public struct GrownFiledLink: Equatable, Hashable, Sendable {
    /// The project's name.
    public var label: String
    /// Path inside the vault, without `.md`.
    public var path: String
    /// The project's note has the Margin's words, not only its "Hear this Margin" line.
    public var holdsWords: Bool

    public init(label: String, path: String, holdsWords: Bool = true) {
        self.label = label
        self.path = path
        self.holdsWords = holdsWords
    }

    var markdown: String {
        "[[" + path + "|" + label.components(separatedBy: CharacterSet(charactersIn: "[]|")).joined() + "]]"
    }
}

/// One Margin as a grown note holds it.
public struct GrownMargin: Equatable, Sendable {
    public var id: String
    public var sessionId: String
    /// The words, or nil while a spoken Margin has none (still being made, or Speech Recognition declined).
    public var words: String?
    public var hasPlace: Bool
    public var mediaTimeMs: Int?
    public var roughPercent: Int
    /// False for a Margin on an AI reply rather than the source.
    public var onSource: Bool
    /// The passage before the Margin, for a note per Margin with Context on. Empty when there is none.
    public var contextBefore: String
    /// Its vault tags and note links as one line (#6062); nil when it has none for this folder's vault.
    public var tagsLine: String?
    /// "Stance: Disagree" on a mark the listener answered (#6854).
    public var stanceLine: String?
    /// Non-empty when the Margin is filed in a project of the same vault: the note says where instead of its words.
    public var filedIn: [GrownFiledLink] = []
    /// When it was recorded: of two Margins that share an id, the first recorded was written first.
    public var recordedAt = Date.distantPast

    /// What every grown-notes record, plan and lookup names this Margin by (#7232): `id` alone repeats across sessions.
    public var key: String { Interjection.sessionScopedId(sessionId: sessionId, id: id) }

    public init(
        id: String, sessionId: String, words: String?, hasPlace: Bool = true, mediaTimeMs: Int? = nil, roughPercent: Int = 0,
        onSource: Bool = true, contextBefore: String = "", tagsLine: String? = nil, filedIn: [GrownFiledLink] = [],
        stanceLine: String? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.words = words
        self.hasPlace = hasPlace
        self.mediaTimeMs = mediaTimeMs
        self.roughPercent = roughPercent
        self.onSource = onSource
        self.contextBefore = contextBefore
        self.tagsLine = tagsLine
        self.stanceLine = stanceLine
        self.filedIn = filedIn
    }

    /// The words, trimmed, or nil when there are none worth writing.
    public var usableWords: String? {
        let trimmed = (words ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The place as the note's link says it: "12:34", "40%", "No place saved" or "On an AI reply".
    public var placeText: String {
        guard onSource else { return "On an AI reply" }
        guard hasPlace else { return SessionExportMarkdownRenderer.noPlaceSaved.prefix(1).uppercased() + SessionExportMarkdownRenderer.noPlaceSaved.dropFirst() }
        return mediaTimeMs.map(MarginDeepLink.clockPosition(ms:)) ?? "\(roughPercent)%"
    }

    /// The way back to this Margin in the app.
    public var deepLink: String { MarginDeepLink(sessionId: sessionId, marginId: id).url.absoluteString }
}

/// One item and its Margins, in listening order (placed source Margins by place, then unplaced ones, then Margins on an
/// AI reply).
public struct GrownItem: Equatable, Sendable {
    public var id: String
    public var title: String
    /// The item's shareable page, never its media file or a private feed link.
    public var source: String?
    /// Who publishes it ("Harbor Review"); nil when nothing readable is known.
    public var publisher: String?
    public var margins: [GrownMargin]

    public init(id: String, title: String, source: String?, publisher: String?, margins: [GrownMargin]) {
        self.id = id
        self.title = title
        self.source = ShareableLinkPolicy.shareableLink(source)
        self.publisher = publisher
        self.margins = margins
    }
}

/// What Screen 1's paper shows. Drawn from the same values the file is written from, so it can't promise another note.
public struct GrownNotePreview: Equatable, Sendable {
    public var title: String
    /// The words, or "Hear this Margin, 12:34" when there are none.
    public var words: String
    public var hasWords: Bool
    public var place: String
    /// "From Harbor Review"; nil with no publisher.
    public var from: String?
}

public enum GrownNote {
    public static let tag = "spoken-margins"
    public static let moreSuffix = " – more"

    // MARK: Ids

    /// The item's note: in a note per item it holds the Margins; in a note per Margin it is the source note. One record,
    /// so switching shapes fills this note in instead of making a second one.
    public static func itemNoteID(_ itemID: String) -> String { "grown:item:" + itemID }
    /// The n-th "– more" note (n from 1) after the item's note was edited, moved or deleted.
    public static func moreNoteID(_ itemID: String, _ n: Int) -> String { "grown:item:\(itemID):more:\(n)" }
    public static func marginNoteID(_ marginKey: String) -> String { "grown:margin:" + marginKey }
    /// A Margin's second note, when its first closed (edited, moved or deleted) before its words arrived.
    public static func laterMarginNoteID(_ marginKey: String) -> String { "grown:margin:" + marginKey + ":later" }

    // MARK: Names

    /// The item note's stem: the title made file-safe, or "Untitled".
    public static func itemStem(title: String) -> String {
        let stem = VaultNoteNames.stem(title)
        return stem.isEmpty ? "Untitled" : stem
    }

    /// Whether the file name had to drop characters, in which case the note gets a `title:` property.
    static func needsTitleProperty(title: String) -> Bool {
        itemStem(title: title) != title.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    public static func moreStem(title: String, n: Int) -> String {
        itemStem(title: title) + moreSuffix + (n > 1 ? " \(n)" : "")
    }

    /// `The Quiet Engine – Idle time is not wasted time`, or `The Quiet Engine – Margin at 12m34s` without words.
    public static func marginStem(title: String, margin: GrownMargin) -> (stem: String, fromWords: Bool) {
        let named = VaultNoteNames.marginTitle(
            text: margin.usableWords, hasPlace: margin.hasPlace && margin.onSource, mediaTimeMs: margin.mediaTimeMs,
            roughPercent: margin.roughPercent
        )
        return (VaultNoteNames.marginStem(sourceStem: itemStem(title: title), marginTitle: named.title), named.fromWords)
    }

    // MARK: Preview

    /// Whether the paper must be read again because the Margin changed under it: its transcription status (pending to
    /// failed brings "Turn it into text") or its words (arriving after "Turn it into text"). Other changes, such as a
    /// star or a share, leave the paper as it is.
    public static func paperChanged(from old: Interjection, to new: Interjection) -> Bool {
        old.transcriptionStatus != new.transcriptionStatus || old.transcript != new.transcript
            || old.cleanedTranscript != new.cleanedTranscript || old.displayText != new.displayText
    }

    public static func preview(item: GrownItem, margin: GrownMargin) -> GrownNotePreview {
        let words = margin.usableWords
        return GrownNotePreview(
            title: itemStem(title: item.title),
            words: words ?? hearLine(margin),
            hasWords: words != nil,
            place: margin.placeText,
            from: item.publisher.map { "From " + $0 }
        )
    }

    /// "Hear this Margin, 12:34": the line a Margin with no words holds.
    public static func hearLine(_ margin: GrownMargin) -> String {
        "Hear this Margin, " + (margin.onSource && margin.hasPlace ? margin.placeText : (margin.placeText.prefix(1).lowercased() + margin.placeText.dropFirst()))
    }

    // MARK: Rendering

    static func properties(item: GrownItem, noteID: String, title: String?) -> [String] {
        var lines = ["---"]
        if let title { lines.append("title: " + MarginNoteFrontmatter.quoted(title)) }
        if let source = item.source { lines.append("source: " + MarginNoteFrontmatter.quoted(source)) }
        lines.append("tags: [\(tag)]")
        lines.append(AutomaticMarginWriter.ownerMarker(noteID: noteID))
        lines += ["---", ""]
        return lines
    }

    static func name(_ stem: String, linksNotes: Bool) -> String {
        linksNotes ? VaultNoteNames.link(stem) : stem
    }

    /// One Margin's paragraph in an item note: the words, then the place as the link (with the block id when links are on).
    static func paragraph(_ margin: GrownMargin, linksNotes: Bool, repeatsID: Bool = false) -> String {
        // The oldest listen keeps the id it always had, so a link the listener made still opens its paragraph.
        let blockID = linksNotes ? " ^" + VaultNoteNames.blockID(marginID: repeatsID ? margin.key : margin.id) : ""
        let tags = [margin.stanceLine, margin.tagsLine].compactMap { $0.map { $0 + "\n" } }.joined()
        guard let words = margin.usableWords else {
            return tags + "[\(hearLine(margin))](\(margin.deepLink))" + blockID
        }
        return words + "\n" + tags + "[\(margin.placeText)](\(margin.deepLink))" + blockID
    }

    /// The one line a note holds in place of the Margins filed elsewhere in the vault, or nil when none is.
    static func filedLine(_ margins: [GrownMargin]) -> String? {
        var seen: Set<String> = []
        let links = margins.flatMap(\.filedIn).filter { seen.insert($0.path).inserted }
        return links.isEmpty ? nil : "Filed in " + links.map(\.markdown).joined(separator: " · ")
    }

    /// An item note's paragraphs: the "Filed in" line first, then each Margin that is still here.
    private static func body(_ margins: [GrownMargin], linksNotes: Bool) -> [String] {
        var lines: [String] = []
        if let filed = filedLine(margins) { lines += [filed, ""] }
        let oldest = Dictionary(margins.map { ($0.id, $0) }, uniquingKeysWith: {
            ($0.recordedAt, $0.key) <= ($1.recordedAt, $1.key) ? $0 : $1
        })
        for margin in margins where margin.filedIn.isEmpty {
            lines += [paragraph(margin, linksNotes: linksNotes, repeatsID: margin.key != oldest[margin.id]?.key), ""]
        }
        return lines
    }

    /// An item note (or its `n`-th "– more" note, n ≥ 1), holding `margins` in the order given.
    public static func itemNote(item: GrownItem, margins: [GrownMargin], linksNotes: Bool, more n: Int? = nil) -> String {
        let noteID = n.map { moreNoteID(item.id, $0) } ?? itemNoteID(item.id)
        var lines = properties(item: item, noteID: noteID, title: needsTitleProperty(title: item.title) ? item.title : nil)
        lines += body(margins, linksNotes: linksNotes)
        if n != nil {
            lines += ["More from " + name(itemStem(title: item.title), linksNotes: linksNotes), ""]
        } else if let publisher = item.publisher {
            lines += ["From " + name(publisher, linksNotes: linksNotes), ""]
        }
        return lines.joined(separator: "\n")
    }

    /// A Margin note as its item's note lists it (#5552): the file's name, and the Margin it holds.
    public struct ListEntry: Equatable, Sendable {
        public var stem: String
        public var margin: GrownMargin

        public init(stem: String, margin: GrownMargin) {
            self.stem = stem
            self.margin = margin
        }
    }

    public static let listWordsLimit = 80

    static func listLine(_ entry: ListEntry) -> String {
        let margin = entry.margin
        let words = (margin.usableWords ?? "").components(separatedBy: CharacterSet(charactersIn: "[]|"))
            .joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let place: String? = margin.onSource && margin.hasPlace ? margin.placeText : (margin.onSource ? nil : margin.placeText)
        if words.isEmpty {
            return "- [[\(entry.stem)|" + (margin.onSource && margin.hasPlace ? "Margin at \(margin.placeText)" : "Margin") + "]]"
        }
        return "- [[\(entry.stem)|\(VaultNoteNames.cut(words, limit: listWordsLimit))]]" + (place.map { " · " + $0 } ?? "")
    }

    /// The source note a note per Margin links to: any Margins it already held when the listener switched shapes
    /// (rule 8: Margins already in a note stay there), a line for each Margin note, and where the item is from.
    public static func sourceNote(
        item: GrownItem, holding margins: [GrownMargin] = [], listing: [ListEntry] = [], linksNotes: Bool
    ) -> String {
        var lines = properties(item: item, noteID: itemNoteID(item.id), title: needsTitleProperty(title: item.title) ? item.title : nil)
        lines += body(margins, linksNotes: linksNotes)
        if !listing.isEmpty { lines += listing.map(listLine) + [""] }
        if let publisher = item.publisher { lines += ["From " + name(publisher, linksNotes: linksNotes), ""] }
        return lines.joined(separator: "\n")
    }

    /// A note per Margin: the words, then `From [[Item]] at [12:34](…) ^m-…` in the same paragraph, then with Context on
    /// the passage before it as one quote.
    public static func marginNote(
        item: GrownItem, margin: GrownMargin, linksNotes: Bool, includesContext: Bool, noteID: String? = nil
    ) -> String {
        var lines = properties(item: item, noteID: noteID ?? marginNoteID(margin.key), title: nil)
        let blockID = linksNotes ? " ^" + VaultNoteNames.blockID(marginID: margin.id) : ""
        let source = name(itemStem(title: item.title), linksNotes: linksNotes)
        let place = margin.onSource && margin.hasPlace ? "at" : "·"
        if !margin.filedIn.isEmpty {
            // Its words are in the project's note: this note keeps its name, so links to it still work.
            let at = margin.onSource && margin.hasPlace ? " at [\(margin.placeText)](\(margin.deepLink))" : " · [\(margin.placeText)](\(margin.deepLink))"
            lines += [(filedLine([margin]) ?? "") + at, ""]
            return lines.joined(separator: "\n")
        }
        if let words = margin.usableWords {
            lines.append(words)
            if let stance = margin.stanceLine { lines.append(stance) }
            if let tags = margin.tagsLine { lines.append(tags) }
            lines.append("From \(source) \(place) [\(margin.placeText)](\(margin.deepLink))" + blockID)
        } else {
            if let tags = margin.tagsLine { lines.append(tags) }
            lines.append("From \(source) \(place) [\(hearLine(margin))](\(margin.deepLink))" + blockID)
        }
        lines.append("")
        let before = SpeechTextNormalizer.removingLinkTitleRemnants(from: margin.contextBefore)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if includesContext, margin.hasPlace, margin.onSource, !before.isEmpty {
            lines += ["> " + before.components(separatedBy: .newlines).joined(separator: " "), ""]
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Opening

    /// `obsidian://open?vault=<vault>&file=<path in the vault, no .md>`, percent-encoded. Without a path, the vault only.
    public static func obsidianURL(vault: String, pathInVault: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        var items = [URLQueryItem(name: "vault", value: vault)]
        if let path = pathInVault, !path.isEmpty {
            items.append(URLQueryItem(name: "file", value: path.hasSuffix(".md") ? String(path.dropLast(3)) : path))
        }
        components.queryItems = items
        // URLComponents leaves "&", "=", "+" and "/" alone in query values; a vault or note name may hold any of them.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        components.percentEncodedQuery = items.map { item in
            item.name + "=" + (item.value ?? "").addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&")
        return components.url
    }

    /// `shareddocuments://` plus the file's path, which opens the Files app on it.
    public static func filesURL(for file: URL) -> URL? {
        URL(string: "shareddocuments://" + (file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path))
    }
}
