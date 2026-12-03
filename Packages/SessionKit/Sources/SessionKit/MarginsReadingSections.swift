import Foundation

/// The reading view's page (#5685): every Margin of an item in full, in source order, under the item's own headings.
/// The owner: "no way that I can quickly scroll through everything" (2026-12-02).
///
/// Headings are `ItemNotebook`'s (chapters, else scenes, else every 10 minutes or 10 paragraphs, then "At the end" and
/// "Not placed yet"). Under each, the threads of the Margins tab (`MarginsTabList.threads`), each placed by its first
/// Margin, so a reply stays with what it answers. Pure: the app passes the rows it already has.
public enum MarginsReadingSections {
    /// One heading and the threads under it.
    public struct Section: Equatable, Sendable, Identifiable {
        public let id: String
        public let kind: ItemNotebook.Section.Kind
        public let title: String
        /// Where the section runs, in words ("12:00–24:30", "Paragraphs 1–6"); nil when the title already says it.
        public let range: String?
        public let threads: [MarginsTabList.Thread]
    }

    public static let notPlacedYetId = "not-placed-yet"
    public static let notPlacedYetTitle = "Not placed yet"

    /// The notebook id an `ItemNotebook.Entry` carries for a row: a friend's Margin's own id, and for the listener's own
    /// the Margin's id inside its session (a `.local` reference carries `sessionId::id`).
    public static func notebookId(for row: MarginsControlCenter.Row) -> String {
        switch row.reference {
        case .imported(let id): return id
        case .local(let scoped):
            guard let range = scoped.range(of: "::", options: .backwards) else { return scoped }
            return String(scoped[range.upperBound...])
        }
    }

    /// The sections, in the notebook's order, holding only headings with a thread under them. A thread whose first
    /// Margin the notebook doesn't list (a Margin on an AI reply, or one read before the notebook) goes under
    /// "Not placed yet", last, so no Margin is ever left off the page.
    public static func build(
        notebook: ItemNotebook, threads: [MarginsTabList.Thread], unit: ItemNotebook.Unit = .media,
        end: Int? = nil, paragraphStarts: [Int] = []
    ) -> [Section] {
        // Where each notebook Margin sits: its section and its order there.
        var place: [String: (section: Int, order: Int)] = [:]
        for (sectionIndex, section) in notebook.sections.enumerated() {
            for (order, entry) in section.entries.enumerated() where place[entry.marginID] == nil {
                place[entry.marginID] = (sectionIndex, order)
            }
        }
        var bySection: [Int: [(order: Int, index: Int, thread: MarginsTabList.Thread)]] = [:]
        var unplaced: [MarginsTabList.Thread] = []
        for (index, thread) in threads.enumerated() {
            if let found = place[notebookId(for: thread.root.row)] {
                bySection[found.section, default: []].append((found.order, index, thread))
            } else {
                unplaced.append(thread)
            }
        }
        var sections: [Section] = []
        var notPlaced: [MarginsTabList.Thread] = []
        for (sectionIndex, section) in notebook.sections.enumerated() {
            let held = (bySection[sectionIndex] ?? []).sorted { ($0.order, $0.index) < ($1.order, $1.index) }.map(\.thread)
            if section.kind == .notPlacedYet { notPlaced = held; continue }
            guard !held.isEmpty else { continue }
            let nextStart = notebook.sections[(sectionIndex + 1)...].lazy.compactMap(\.start).first
            sections.append(Section(
                id: section.id, kind: section.kind, title: section.title,
                range: range(of: section, nextStart: nextStart, unit: unit, end: end, paragraphStarts: paragraphStarts),
                threads: held))
        }
        let lastThreads = notPlaced + unplaced
        if !lastThreads.isEmpty {
            sections.append(Section(id: notPlacedYetId, kind: .notPlacedYet, title: notPlacedYetTitle, range: nil, threads: lastThreads))
        }
        return sections
    }

    /// "12:00–24:30" for a chapter or scene of media, "Paragraphs 1–6" (or "Paragraph 4") for text with paragraphs;
    /// nil for a 10-minute or 10-paragraph span, whose title is already its range, and for the last two kinds.
    static func range(
        of section: ItemNotebook.Section, nextStart: Int?, unit: ItemNotebook.Unit, end: Int?, paragraphStarts: [Int]
    ) -> String? {
        guard section.kind == .chapter || section.kind == .scene, let start = section.start else { return nil }
        let stop = nextStart ?? end
        switch unit {
        case .media:
            guard let stop, stop > start else { return nil }
            return "\(clock(start))–\(clock(stop))"
        case .text:
            let starts = paragraphStarts.sorted()
            guard !starts.isEmpty else { return nil }
            let first = (starts.lastIndex { $0 <= start } ?? 0) + 1
            let last = stop.map { stop in max(first, (starts.lastIndex { $0 < stop } ?? 0) + 1) } ?? starts.count
            return first == last ? "Paragraph \(first)" : "Paragraphs \(first)–\(last)"
        }
    }

    /// m:ss, or h:mm:ss past an hour.
    public static func clock(_ ms: Int) -> String {
        let seconds = max(0, ms / 1_000)
        if seconds >= 3_600 { return String(format: "%d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// How many Margins the item screen's section shows before its "Read all" row.
    public static let itemScreenRowCount = 3

    /// The item screen section's last row: "6 more · Read all 9 ›" when the section can't show them all, else
    /// "Read in full ›" (the rows are cut to two lines).
    public static func itemScreenReadAllTitle(total: Int) -> String {
        total > itemScreenRowCount ? "\(total - itemScreenRowCount) more · Read all \(total) ›" : "Read in full ›"
    }

    /// How many Margins the reading view lists for each of `itemIds`: the Margins tab's "Read all N" (#5685). The reading
    /// view lists one row per Margin (`MarginsControlCenter.rows`: threads only order and indent them), so this counts
    /// the same Margins without building any threads: the listener's own active Margins, by the id their rows carry,
    /// and each friend's Margin on a layer that isn't deleted, by its id. The tab asks on every model publish, for every
    /// item it shows. Hidden senders are already out of the lists the app passes, as they are out of the reading view's.
    public static func readingCounts(
        itemIds: Set<String>,
        localMargins: [Interjection],
        shared: [(layer: ImportedCommentaryLayer, margin: ImportedCommentaryInterjection)]
    ) -> [String: Int] {
        guard !itemIds.isEmpty else { return [:] }
        var margins: [String: Set<MarginReference>] = [:]
        for margin in localMargins where margin.status == "active" && itemIds.contains(margin.itemId) {
            margins[margin.itemId, default: []].insert(.local(MarginsControlCenter.localReferenceId(margin)))
        }
        for entry in shared {
            guard entry.layer.deletedAt == nil, entry.margin.layerId == entry.layer.id,
                  let itemId = entry.layer.itemId, itemIds.contains(itemId) else { continue }
            margins[itemId, default: []].insert(.imported(entry.margin.id))
        }
        return Dictionary(uniqueKeysWithValues: itemIds.map { ($0, margins[$0]?.count ?? 0) })
    }

    /// An item group's last row on the Margins tab: "Read all 9 ›".
    public static func tabReadAllTitle(total: Int) -> String { "Read all \(max(0, total)) ›" }

    /// A friend's row on the item screen: "Sam · 8:42", or the friend's place in words on an article or PDF, or the
    /// name alone when the Margin has no place yet.
    public static func friendPlaceLine(name: String, timeMs: Int?, placeText: String?) -> String {
        if let timeMs { return "\(name) · \(clock(timeMs))" }
        if let placeText, !placeText.isEmpty { return "\(name) · \(placeText)" }
        return name
    }

    /// The eyebrow over the title (Design, builder answer 12): "1 MARGIN" or "9 MARGINS", then who they are from:
    /// "· FROM YOU", "· FROM SAM", "· FROM YOU AND SAM", "· FROM FRIENDS", "· FROM YOU AND FRIENDS".
    public static func eyebrow(_ rows: [MarginsControlCenter.Row]) -> String {
        let count = "\(rows.count) \(rows.count == 1 ? "MARGIN" : "MARGINS")"
        let hasYours = rows.contains { $0.isYours }
        var friends: [String] = []
        for row in rows where !row.isYours && !friends.contains(row.shownName) { friends.append(row.shownName) }
        let friendWord: String? = switch friends.count {
        case 0: nil
        case 1: friends[0]
        default: "friends"
        }
        let from: String? = switch (hasYours, friendWord) {
        case (true, nil): "you"
        case (true, let friend?): "you and \(friend)"
        case (false, let friend?): friend
        case (false, nil): nil
        }
        guard let from else { return count }
        return "\(count) · FROM \(from.uppercased())"
    }
}

extension ItemNotebook {
    /// The notebook for an open item: chapters (text or media), else the listening map's scenes, else spans; the
    /// item's own active Margins and its friends' visible ones. A hidden sender's layer and a hidden Margin are left out,
    /// as the Margins list leaves them out (`MarginsControlCenter.rows(item:)`).
    /// `ownMargins` replaces `item.interjections`, which holds only the open session's Margins: a Margin made in an
    /// earlier listen of the item (before "Start from the beginning" or "Episode first" began a new one) is on the
    /// Margins list but not there, and fell under "Not placed yet" with its time showing (Test Desk, #5717).
    public static func build(
        item: ItemDetailState, hiddenSenders: HiddenSenders = HiddenSenders(), ownMargins: [Interjection]? = nil
    ) -> ItemNotebook {
        let layers = hiddenSenders.visible(item.importedCommentaryLayers.filter { $0.deletedAt == nil })
        let unit = readingUnit(item)
        let chapters: [Heading]
        let scenes: [Heading]
        switch unit {
        case .media:
            chapters = item.mediaChapters.map(Heading.init)
            scenes = item.listeningMapScenes.map(Heading.init)
        case .text:
            chapters = item.chapters.map { Heading($0) }
            scenes = []
        }
        return build(
            unit: unit, chapters: chapters, scenes: scenes, paragraphStarts: paragraphStarts(item.text),
            end: unit == .media ? item.mediaDurationMs : (item.text.isEmpty ? nil : item.text.count),
            ownMargins: (ownMargins ?? item.interjections).filter { $0.status == "active" },
            sharedMargins: layers.flatMap { hiddenSenders.visible(item.importedCommentaryInterjections[$0.id] ?? []) },
            senderNames: senderNames(from: layers))
    }

    /// Media when the item plays as media (it has a duration, or opens on its audio); text otherwise.
    public static func readingUnit(_ item: ItemDetailState) -> Unit {
        item.mediaDurationMs != nil || item.isNativeAudio || item.startsOnMedia ? .media : .text
    }

    /// Where each paragraph of `text` starts, in characters, on the rule the rows' "Paragraph 4" uses
    /// (`MarginPlaceIndex`): a run of text between line breaks, blank lines not counted.
    public static func paragraphStarts(_ text: String) -> [Int] {
        MarginPlaceIndex.computeParagraphStarts(in: text, upTo: .max)
    }
}
