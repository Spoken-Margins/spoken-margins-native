import Foundation

/// Why an AI put each entry in a list it made (#6467): one short line per entry, such as "Answers chapter 2: biology, not
/// minerals, drives fertility", shown under that entry's row on the collection so the listener can read the choice and
/// question it before playing.
///
/// A link list entry carries it as `"why"` (format rule 11). It is kept per collection, beside the `ItemCollection`, as a
/// record of its own kind (`collection_entry_whys`) under the collection's ID: an older build never reads that kind, so
/// it sees the collection as before, and nothing about the collection itself changes. Each line is keyed by the entry's
/// link, which the collection's `LibraryFolderRecord` member also keeps (`Member.address`) with the item it became, so a
/// line can be saved before its item lands and shows once it does.
///
/// The lines never leave the phone: no packet, export or share link reads this record kind, the same as stops.
public struct CollectionEntryWhys: Codable, Equatable, Sendable, Identifiable {
    public static let recordKind = "collection_entry_whys"
    /// A line longer than this is cut at a word, with "…". The prompts ask for under 15 words.
    public static let maxCharacters = 160

    /// The collection's ID.
    public let id: String
    /// Who wrote the lines: the list's `by`, cleaned, or nil for "your AI".
    public var by: String?
    /// Each entry's line, keyed by the entry's https link exactly as the list gave it (trimmed).
    public var whys: [String: String]
    public var updatedAt: Date

    public init(id: String, by: String? = nil, whys: [String: String], updatedAt: Date) {
        self.id = id
        self.by = by
        self.whys = whys
        self.updatedAt = updatedAt
    }

    /// A `"why"` value as the app keeps it: only a JSON string counts; newlines and runs of spaces become one space;
    /// characters that show nothing are dropped; cut at a word to `maxCharacters` with "…". Nil when nothing is left.
    public static func cleaned(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let text = oneLine(raw)
        guard !text.isEmpty else { return nil }
        guard text.count > maxCharacters else { return text }
        let head = text.prefix(maxCharacters - 1)
        let cut = head.lastIndex(of: " ").map { head[..<$0] } ?? head
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// `raw` as one line of AI-written text: NFC; newlines (`\r\n` too) and runs of spaces become one space; control and
    /// format characters that show nothing (zero-width spaces, direction overrides and isolates) are dropped. Kept: the
    /// zero-width joiner and non-joiner, which hold emoji sequences such as 👨‍👩‍👧 and Persian or Indic words together;
    /// the direction marks (U+200E, U+200F, U+061C), which keep a mixed Hebrew or Arabic and English line in order; and
    /// tag characters inside a flag sequence (🏴 then tags then U+E007F, as in 🏴󠁧󠁢󠁳󠁣󠁴󠁿), never loose ones, which can hide
    /// text. The writer's name (`StopLayerReply.cleanedBy`) is cleaned the same way. Empty when nothing is left.
    public static func oneLine(_ raw: String) -> String {
        let kept: Set<Unicode.Scalar> = ["\n", "\t", "\r", "\u{200D}", "\u{200C}", "\u{200E}", "\u{200F}", "\u{061C}"]
        var visible = String.UnicodeScalarView()
        var pendingTags = String.UnicodeScalarView()
        var inFlag = false
        for scalar in raw.precomposedStringWithCanonicalMapping.unicodeScalars {
            if inFlag, (0xE0020...0xE007E).contains(scalar.value) { pendingTags.append(scalar); continue }
            if inFlag, scalar.value == 0xE007F, !pendingTags.isEmpty {
                visible.append(contentsOf: pendingTags); visible.append(scalar)
                pendingTags = String.UnicodeScalarView(); inFlag = false
                continue
            }
            // A flag sequence that never closed keeps none of its tags.
            pendingTags = String.UnicodeScalarView()
            inFlag = scalar.value == 0x1F3F4
            let category = scalar.properties.generalCategory
            if category == .format || category == .control, !kept.contains(scalar) { continue }
            visible.append(scalar)
        }
        return String(visible)
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
    }

    /// The record to save after `list` arrived as collection `collectionID`: the list's lines over the ones already kept
    /// (`existing`), so a second arrival of the same list, or a newer one with the same title, updates the lines it
    /// carries and keeps the others. Nil when the list carries no line and nothing was kept, so nothing is written.
    public static func merging(
        _ list: LinkListFile, collectionID: String, into existing: CollectionEntryWhys?, now: Date
    ) -> CollectionEntryWhys? {
        var whys = existing?.whys ?? [:]
        for entry in list.entries where !entry.follow {
            if let why = entry.why { whys[entry.url] = why }
        }
        guard whys != (existing?.whys ?? [:]) else { return nil }
        let by = list.by ?? existing?.by
        return CollectionEntryWhys(id: collectionID, by: by, whys: whys, updatedAt: now)
    }

    /// The line for the collection's item `itemID`, found through the collection's folder record (`folder`), which says
    /// which entry link became which item. Nil when the item didn't come from one of the list's entries, or has no line.
    public func why(forItem itemID: String, folder: LibraryFolderRecord?) -> String? {
        guard let folder, !whys.isEmpty else { return nil }
        for member in folder.members where member.itemID == itemID && member.state != .removed {
            if let address = member.address, let why = whys[address] { return why }
        }
        return nil
    }

    /// What VoiceOver reads: "Why Claude chose it: Answers chapter 2."
    public static func accessibilityLabel(_ why: String, by: String?) -> String {
        "Why \(by ?? "your AI") chose it: \(why)"
    }

    /// The bold word that leads the line on screen.
    public static let label = "Why:"
}
