import Foundation

/// The notes "Link notes for Obsidian" writes into a notes folder (#4727): Margin notes that link to their source,
/// source notes that link to their publisher, and publisher and person notes for those links to land on.
///
/// Every note carries `tags: [spoken-margins]` and a `spoken_margins_note` property with its writer id, so the app can
/// recognise its own file if its journal is lost. Links are written twice: as a property (`parent:`, `publisher:`,
/// `people:`) the way many vaults link, and inline in the body so Obsidian's backlinks count them. Nothing here is used
/// by plain notes, exports or packets.
public enum LinkedMarginNote {
    /// One Margin note: its name and Markdown.
    public struct Rendered: Equatable, Sendable {
        public var fileName: String
        public var markdown: String
        /// `AutomaticMarginWriter.linkedStyle`, or `linkedPlaceStyle` while a spoken Margin has no words to name it by.
        public var nameStyle: String
    }

    /// A Margin's place, as the note's line says it: "12:34", "40%", or nil with no place saved.
    static func position(_ margin: ExportInterjection) -> String? {
        guard margin.hasPlace else { return nil }
        return margin.mediaTimeMs.map(MarginDeepLink.clockPosition(ms:)) ?? "\(margin.roughPercent)%"
    }

    /// The Margin's words for its note: the transcript, or the line a spoken Margin shows until it has one.
    static func words(_ margin: ExportInterjection) -> String {
        SessionExportMarkdownRenderer.marginText(margin)
    }

    /// The words with the block id on the last paragraph, so `[[Note#^m-…]]` points at the Margin.
    static func withBlockID(_ text: String, marginID: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty ? SessionExportMarkdownRenderer.transcriptNotAvailableYet : trimmed)
            + " ^" + VaultNoteNames.blockID(marginID: marginID)
    }

    /// The line under a Margin's heading: where it came from and the way back to it.
    static func fromLine(sourceLink: String?, margin: ExportInterjection) -> String {
        let onSource = margin.targetType == InterjectionTargetType.item.rawValue
        let place: String
        if !onSource { place = "on an AI reply" } else if let position = position(margin) { place = "at " + position } else {
            place = SessionExportMarkdownRenderer.noPlaceSaved
        }
        // "From [[Source]] at 12:34" in a Margin note; "At 12:34" under a Margin's heading in a source note.
        let line = sourceLink.map { "From \($0)" + (place.hasPrefix("at ") ? " " : ", ") + place }
            ?? place.prefix(1).uppercased() + place.dropFirst()
        let deepLink = MarginDeepLink(sessionId: margin.sessionId, marginId: margin.id).url.absoluteString
        return line + " · [Open in Spoken Margins](\(deepLink))"
    }

    /// A Margin note. `export` holds exactly this one Margin, shaped by the destination's choices.
    public static func margin(
        export: SessionExport, createdAt: Date, noteID: String, sourceStem: String, person: String?
    ) -> Rendered? {
        guard let margin = export.interjections.first, export.interjections.count == 1 else { return nil }
        let created = ISO8601DateFormatter().string(from: createdAt)
        let named = VaultNoteNames.marginTitle(
            text: margin.transcript, hasPlace: margin.hasPlace, mediaTimeMs: margin.mediaTimeMs, roughPercent: margin.roughPercent
        )
        let base = MarginNoteFrontmatter(export: export, margin: margin, created: created)
        var properties: [(String, String)] = [
            ("title", MarginNoteFrontmatter.quoted(named.title)),
            ("parent", MarginNoteFrontmatter.quoted(VaultNoteNames.link(sourceStem))),
        ]
        if let person { properties.append(("people", "[" + MarginNoteFrontmatter.quoted(VaultNoteNames.link(person)) + "]")) }
        // Everything plain notes carry after their title, in the same order and form.
        properties += base.lines.dropFirst(2).dropLast(2).compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), String(line[line.index(colon, offsetBy: 2)...]))
        }
        properties.insert(("spoken_margins_note", MarginNoteFrontmatter.quoted(noteID)), at: properties.count - 1)
        var lines = frontmatter(properties)
        lines += ["# " + named.title, "", fromLine(sourceLink: VaultNoteNames.link(sourceStem), margin: margin)]
        if let person { lines += ["About " + VaultNoteNames.link(person)] }
        // The same line plain notes and the handoff carry, so every note form ties an answer to its question (#6346).
        if let reply = ExportReplyLink.line(margin, among: []) { lines.append(reply) }
        lines += ["", withBlockID(words(margin), marginID: margin.id), ""]
        let before = margin.hasPlace ? SpeechTextNormalizer.removingLinkTitleRemnants(from: margin.anchorBefore) : ""
        let after = margin.hasPlace ? SpeechTextNormalizer.removingLinkTitleRemnants(from: margin.anchorAfter) : ""
        if !before.isEmpty { lines += ["## Context before", "", before, ""] }
        if !after.isEmpty { lines += ["## Context after", "", after, ""] }
        return Rendered(
            fileName: VaultNoteNames.marginStem(sourceStem: sourceStem, marginTitle: named.title) + ".md",
            markdown: lines.joined(separator: "\n"),
            nameStyle: named.fromWords ? AutomaticMarginWriter.linkedStyle : AutomaticMarginWriter.linkedPlaceStyle
        )
    }

    /// A source note. With `margins` (the "one note per source" shape) it also holds every Margin, in listening order,
    /// each with its block id; without, it holds only where the source is from, so a listener's own additions are never
    /// at risk of a rewrite.
    public static func source(
        itemID: String, title: String, externalReference: String?, author: String?, noteID: String, stem: String, publisherStem: String?,
        margins: [(margin: ExportInterjection, person: String?)]? = nil, completedAt: Date? = nil,
        stanceLines: [String: String] = [:]
    ) -> String {
        var properties: [(String, String)] = [("title", MarginNoteFrontmatter.quoted(title))]
        if let publisherStem { properties.append(("publisher", MarginNoteFrontmatter.quoted(VaultNoteNames.link(publisherStem)))) }
        if let source = ShareableLinkPolicy.shareableLink(externalReference) {
            properties.append(("source", MarginNoteFrontmatter.quoted(source)))
        }
        if let author { properties.append(("author", MarginNoteFrontmatter.quoted(author))) }
        if let completedAt, let margins {
            properties.append(("created", ISO8601DateFormatter().string(from: completedAt)))
            properties.append(("margin_count", String(margins.count)))
        }
        properties += [
            ("item_id", MarginNoteFrontmatter.quoted(itemID)),
            ("spoken_margins_note", MarginNoteFrontmatter.quoted(noteID)),
            ("tags", "[spoken-margins]"),
        ]
        var lines = frontmatter(properties) + ["# " + title, ""]
        if let publisherStem { lines += ["From " + VaultNoteNames.link(publisherStem), ""] }
        // Two listens' Margins can share an id (#7232). The first keeps the block id it always had.
        var seen: [String: Int] = [:]
        for entry in margins ?? [] {
            let earlier = seen[entry.margin.id, default: 0]
            seen[entry.margin.id] = earlier + 1
            let named = VaultNoteNames.marginTitle(
                text: entry.margin.transcript, hasPlace: entry.margin.hasPlace,
                mediaTimeMs: entry.margin.mediaTimeMs, roughPercent: entry.margin.roughPercent
            )
            lines += ["## " + named.title, "", fromLine(sourceLink: nil, margin: entry.margin)]
            if let person = entry.person { lines += ["About " + VaultNoteNames.link(person)] }
            let blockName = earlier == 0 ? entry.margin.id : "\(entry.margin.id)#\(earlier + 1)"
            lines += ["", withBlockID(words(entry.margin), marginID: blockName), ""]
            if let stance = stanceLines[entry.margin.id] { lines += [stance, ""] }
        }
        return lines.joined(separator: "\n")
    }

    /// A publisher's note: a hub for its sources.
    public static func publisher(name: String, noteID: String) -> String {
        (frontmatter([
            ("title", MarginNoteFrontmatter.quoted(name)),
            ("type", "publisher"),
            ("spoken_margins_note", MarginNoteFrontmatter.quoted(noteID)),
            ("tags", "[spoken-margins]"),
        ]) + ["# " + name, ""]).joined(separator: "\n")
    }

    /// A person's or organization's note, with the other spellings found as `aliases`.
    public static func person(name: String, kind: VaultName.Kind, aliases: [String], noteID: String) -> String {
        var properties: [(String, String)] = [("title", MarginNoteFrontmatter.quoted(name)), ("type", kind.rawValue)]
        if !aliases.isEmpty { properties.append(("aliases", "[" + aliases.map(MarginNoteFrontmatter.quoted).joined(separator: ", ") + "]")) }
        properties += [("spoken_margins_note", MarginNoteFrontmatter.quoted(noteID)), ("tags", "[spoken-margins]")]
        return (frontmatter(properties) + ["# " + name, ""]).joined(separator: "\n")
    }

    static func frontmatter(_ properties: [(String, String)]) -> [String] {
        ["---"] + properties.map { "\($0.0): \($0.1)" } + ["---", ""]
    }
}
