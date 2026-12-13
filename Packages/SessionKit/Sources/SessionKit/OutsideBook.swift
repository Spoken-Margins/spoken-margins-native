import Foundation

/// An outside book (#1989): an audiobook playing in another app, or a paper book, kept as one Library item that every
/// session on it is appended to. The item is an ordinary text item (`mediaType "text"`), so a previous build opens it
/// as a Text item; only `externalReferenceType` and `author` say it is a book. Nothing in the database changes.
public enum OutsideBook {
    public static let audiobookReferenceType = "elsewhere-audiobook"
    public static let paperReferenceType = "elsewhere-paper"
    public static let externalReference = "live-session-book"

    /// Only audiobooks and paper books recur as one thing; a meeting or "something else" stays its own item.
    public static func isBookKind(_ kind: ElsewhereKind) -> Bool { kind == .audiobook || kind == .paper }

    /// The book's kind, or nil for an item that isn't an outside book (including an earlier "Audiobook session" item).
    public static func kind(of item: Item) -> ElsewhereKind? { kind(referenceType: item.externalReferenceType) }

    public static func kind(referenceType: String?) -> ElsewhereKind? {
        switch referenceType {
        case audiobookReferenceType: .audiobook
        case paperReferenceType: .paper
        default: nil
        }
    }

    public static func referenceType(for kind: ElsewhereKind) -> String? {
        switch kind {
        case .audiobook: audiobookReferenceType
        case .paper: paperReferenceType
        case .meeting, .other: nil
        }
    }

    /// A new, empty book. Its text is filled by the first session's block.
    public static func makeItem(id: String, kind: ElsewhereKind, title: String, author: String?, createdAt: Date) -> Item? {
        guard let type = referenceType(for: kind) else { return nil }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAuthor = author?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Item(
            id: id,
            title: trimmedTitle.isEmpty ? (kind == .paper ? "Paper book" : "Audiobook") : trimmedTitle,
            mediaType: "text",
            text: "",
            externalReference: externalReference,
            status: "needs_listening_map",
            externalReferenceType: type,
            author: (trimmedAuthor?.isEmpty ?? true) ? nil : trimmedAuthor,
            createdAt: createdAt
        )
    }

    /// "Audiobook · another app" or "Paper book", the book page's eyebrow.
    public static func eyebrow(for kind: ElsewhereKind) -> String {
        kind == .audiobook ? "Audiobook · another app" : kind.label
    }

    /// The first letter of the title for the generated cover, or "·" for a title with none.
    public static func monogram(_ title: String) -> String {
        title.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "·"
    }
}

extension LiveSession {
    /// True for a session that End appended to its outside book (#1989): saved, and saved into its book. Resume still
    /// reopens it within its window, unlike any other saved session.
    public var isAppendedToBook: Bool { bookItemId != nil && savedItemId == bookItemId }
}

/// Where the listener stopped in a book at the end of a session (#1989): a clock for an audiobook, a page (or chapter
/// or percent) for a paper book. `isEstimate` is true when the app worked it out and the listener didn't say it.
public struct OutsideBookStop: Codable, Equatable, Sendable {
    public var positionMs: Int?
    public var place: LiveSessionPlace?
    public var isEstimate: Bool

    public init(positionMs: Int? = nil, place: LiveSessionPlace? = nil, isEstimate: Bool = false) {
        self.positionMs = positionMs
        self.place = place
        self.isEstimate = isEstimate
    }

    /// The stop a session ended at, or nil when the listener gave none and nothing could be worked out. A paper book
    /// never stops at a clock.
    public static func from(_ session: LiveSession) -> OutsideBookStop? {
        if session.kind != .paper, let ms = session.endPositionMs {
            return OutsideBookStop(positionMs: ms, isEstimate: session.endPositionIsEstimate == true)
        }
        if let place = session.endPlace, !(session.kind == .paper && place.unit == .time) {
            return OutsideBookStop(place: place, isEstimate: session.endPositionIsEstimate == true)
        }
        return nil
    }

    /// "41:20", "about 1:31:40", "page 131".
    public var label: String {
        if let positionMs { return (isEstimate ? "about " : "") + LiveSessionPositionMap.clock(positionMs) }
        if let place { return (isEstimate ? "about " : "") + place.label }
        return ""
    }

    /// What the start field is prefilled with on Pick up: "41:20", "131". The "about" tag is drawn beside it, never typed.
    public var fieldText: String {
        if let positionMs { return LiveSessionPositionMap.clock(positionMs) }
        guard let place else { return "" }
        return place.unit == .page ? place.label.replacingOccurrences(of: "page ", with: "") : place.label
    }
}

/// The End sheet's Book menu, for a session that has no book yet (#1989, #5882). It shows the choice and a "⌄";
/// VoiceOver hears "Book" as the label and the choice as the value, never the "⌄".
public enum OutsideBookMenuWords {
    public static let accessibilityLabel = "Book"
    public static let notABook = "Not a book"

    /// "Choose ⌄" until the listener picks, then "The Tide Clock ⌄".
    public static func visibleLabel(chosen: String?) -> String {
        "\(chosen?.nonEmpty ?? "Choose") ⌄"
    }

    /// "Not chosen" until the listener picks, then the book's title (or "Not a book").
    public static func accessibilityValue(chosen: String?) -> String {
        chosen?.nonEmpty ?? "Not chosen"
    }
}

/// The words around an outside book (#1989), in one place so the start screen, the sheets, the book page, the Library
/// row and the Markdown say the same thing. Anything the listener didn't say reads "about"; a paper book never shows a
/// clock.
public enum OutsideBookWords {
    /// "Tue 1 Dec".
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: date)
    }

    /// "Audiobook · stopped at 41:20", "Paper book · stopped at page 131", or "Audiobook" before any stop.
    public static func pickUpFootnote(kind: ElsewhereKind, stop: OutsideBookStop?) -> String {
        guard let stop, !stop.label.isEmpty else { return kind.label }
        return "\(kind.label) · stopped at \(stop.label)"
    }

    /// "The Tide Clock, audiobook, stopped at 41:20. Opens the start."
    public static func pickUpAccessibility(title: String, kind: ElsewhereKind, stop: OutsideBookStop?) -> String {
        var words = "\(title), \(kind.label.lowercased())"
        if let stop, !stop.label.isEmpty { words += ", stopped at \(stop.label)" }
        return words + ". Opens the start."
    }

    /// The Library row's detail line: "Ines Harrow · Audiobook · at 1:31:40", "Paper book · at page 131".
    public static func libraryDetail(author: String?, kind: ElsewhereKind, stop: OutsideBookStop?) -> String {
        var parts: [String] = []
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty { parts.append(author) }
        parts.append(kind.label)
        if let stop, !stop.label.isEmpty { parts.append("at \(stop.label)") }
        return parts.joined(separator: " · ")
    }

    /// The start sheet's button: "Start at 0:00", "Start at page 40", or "Start" when the field is blank or unreadable.
    public static func startButton(kind: ElsewhereKind, fieldText: String) -> String {
        guard let place = startPlace(kind: kind, fieldText: fieldText) else { return "Start" }
        return "Start at \(place)"
    }

    /// The End sheet's button: "End at about 1:23:10" while the prefilled estimate is untouched, "End at 1:31:40" once
    /// typed, "End" when blank.
    public static func endButton(kind: ElsewhereKind, fieldText: String, isEstimate: Bool) -> String {
        guard let place = startPlace(kind: kind, fieldText: fieldText) else { return "End" }
        return "End at " + (isEstimate ? "about " : "") + place
    }

    private static func startPlace(kind: ElsewhereKind, fieldText: String) -> String? {
        let read = OutsideBookField.read(kind: kind, text: fieldText)
        if let ms = read.positionMs { return LiveSessionPositionMap.clock(ms) }
        return read.place?.label
    }

    /// A session's range: "41:20 to 1:31:40", "pages 112 to 131", "41:20 to about 1:23:10", "from page 40", or nil when
    /// the listener said nothing. `joiner` is " to " in sentences and " → " in a header's footnote.
    public static func range(of session: LiveSession, joiner: String = " to ") -> String? {
        let start = startLabel(session)
        let end = OutsideBookStop.from(session).map(\.label) ?? session.endWhere?.nonEmpty
        if session.kind == .paper, let startPage = session.startPlace, let endPlace = session.endPlace,
           startPage.unit == .page, endPlace.unit == .page {
            let from = startPage.label.replacingOccurrences(of: "page ", with: "")
            let to = endPlace.label.replacingOccurrences(of: "page ", with: "")
            return from == to ? startPage.label : "pages \(from)\(joiner)\(to)"
        }
        switch (start, end) {
        case let (start?, end?): return start == end ? start : "\(start)\(joiner)\(end)"
        case let (start?, nil): return "from \(start)"
        case let (nil, end?): return "up to \(end)"
        case (nil, nil): return nil
        }
    }

    private static func startLabel(_ session: LiveSession) -> String? {
        if session.kind != .paper, let ms = session.startPositionMs { return LiveSessionPositionMap.clock(ms) }
        if let place = session.startPlace, !(session.kind == .paper && place.unit == .time) { return place.label }
        return session.startWhere?.nonEmpty
    }

    /// The text block's heading: "Tue 1 Dec, 41:20 to 1:31:40." or "Tue 1 Dec."
    public static func blockHeading(_ session: LiveSession, timeZone: TimeZone = .current) -> String {
        let day = day(session.statedStartedAt ?? session.startedAt, timeZone: timeZone)
        let heading = range(of: session).map { "\(day), \($0)." } ?? "\(day)."
        return LiveSessionAutoEnd.endedAutomatically(session) ? "\(heading) \(LiveSessionAutoEnd.words)." : heading
    }

    /// A session header's footnote on the book page: "41:20 → 1:31:40", or "No Margins" for a session without any.
    public static func headerFootnote(_ session: LiveSession) -> String {
        if session.margins.isEmpty { return range(of: session, joiner: " → ").map { "\($0) · No Margins" } ?? "No Margins" }
        return range(of: session, joiner: " → ") ?? ""
    }

    /// "Tue 1 Dec · 0:00 → 41:20 · 5 Margins", an older session's one row.
    public static func olderSessionRow(_ session: LiveSession, marginCount: Int, timeZone: TimeZone = .current) -> String {
        var parts = [day(session.statedStartedAt ?? session.startedAt, timeZone: timeZone)]
        if let range = range(of: session, joiner: " → ") { parts.append(range) }
        parts.append(MarginCountText.count(marginCount))
        return parts.joined(separator: " · ")
    }

    /// "Moved in · from a quick session · 1 Margin" (Design, screen 7): the source each moved Margin keeps
    /// (`MovedMarginOrigin.fromLiveSessionTitle`). One source by name, a quick session as such, several as "from 2
    /// sessions", and no origin at all as "from another session".
    public static func movedInRow(sourceTitles: [String?], marginCount: Int) -> String {
        let named = Set(sourceTitles.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
        let from: String
        switch named.count {
        case 0: from = "from another session"
        case 1:
            let title = named.first ?? ""
            from = title.isEmpty || title == "Quick session" ? "from a quick session" : "from “\(title)”"
        default: from = "from \(named.count) sessions"
        }
        return ["Moved in", from, MarginCountText.count(marginCount)].joined(separator: " · ")
    }
}

/// The start and End sheets' one big field (#1989), read the way the existing fields are (`LiveSessionWhere`): a clock
/// for an audiobook ("41:20", "2" for two minutes), a page for a paper book ("131", "p. 131"). Chapter and percent still
/// read.
public enum OutsideBookField {
    public static func read(kind: ElsewhereKind, text: String, chapterText: String = "") -> LiveSessionWhere {
        if kind == .paper {
            return LiveSessionWhere.interpret(clockText: "", whereText: text, kind: .paper)
        }
        return LiveSessionWhere.interpret(clockText: text, whereText: chapterText, kind: kind)
    }
}

/// Where each Margin on an outside book was (#1989), as its card's first line: "about 52:30" when worked out, "52:30"
/// or "page 118" when said (typed, spoken or read from a page photo the listener kept), never a clock for paper.
public enum OutsideBookPlaces {
    public static func label(for margin: LiveSessionMargin, in session: LiveSession) -> String? {
        if session.kind == .paper {
            if let said = margin.place, said.unit != .time { return said.label }
            if let located = LiveSessionPlaceMap.located(margin, in: session), located.place.unit != .time { return located.label }
            return margin.whereNote?.nonEmpty.map { "\($0) or so" }
        }
        // An audiobook: a clock the listener said or slid to wins, then the worked-out estimate.
        if let said = margin.place, said.unit == .time { return said.label }
        let clock: String? = {
            if let listener = margin.listenerPositionMs { return LiveSessionPositionMap.clock(listener) }
            return LiveSessionPositionMap.position(at: margin.markedAt, in: session).map(\.label)
        }()
        let chapter = margin.place.flatMap { $0.unit == .time ? nil : $0.label }
        switch (chapter, clock) {
        case let (chapter?, clock?): return "\(chapter), \(clock)"
        case let (chapter?, nil): return chapter
        case let (nil, clock?): return clock
        case (nil, nil): return margin.whereNote?.nonEmpty.map { "\($0) or so" }
        }
    }
}

extension OutsideBookPlaces {
    /// Every session's Margin labels, keyed by the saved Margin's id: the Margins tab's place line for a book (#1989).
    public static func labelsBySavedMarginId(_ record: LiveSessionRecord) -> [String: String] {
        var labels: [String: String] = [:]
        for part in OutsideBookAppend.parts(of: record) {
            guard let links = part.savedMarginIds else { continue }
            for margin in part.session.margins {
                guard let savedId = links[margin.id], let label = label(for: margin, in: part.session) else { continue }
                labels[savedId] = label
            }
        }
        return labels
    }
}

/// The End sheet's prefilled answer (#1989): for an audiobook, the start plus the time since, at 1× (DESIGN.md §2.5);
/// for a paper book, the furthest page the listener said in the session. Nil when there is nothing to go on.
public enum OutsideBookEndEstimate {
    public static func estimate(for session: LiveSession, at now: Date) -> OutsideBookStop? {
        if session.kind == .paper {
            let said = ([session.startPlace] + session.margins.map(\.place)).compactMap { $0 }.filter { $0.unit == .page }
            return said.max { $0.value < $1.value }.map { OutsideBookStop(place: $0, isEstimate: true) }
        }
        guard let start = session.startPositionMs else { return nil }
        let elapsed = max(0, Int((now.timeIntervalSince(session.startedAt) * 1_000).rounded()))
        return OutsideBookStop(positionMs: start + elapsed, isEstimate: true)
    }

    /// A book session that ended with no End sheet (from the Watch or the Lock Screen card) gets the sheet's estimate as
    /// its stop, marked as an estimate (#1989 Design). A stop already said, or a session still running, is left alone.
    public static func applyIfUnknown(to session: inout LiveSession) {
        guard OutsideBook.isBookKind(session.kind), let ended = session.endedAt,
              session.endPositionMs == nil, session.endPlace == nil,
              let stop = estimate(for: session, at: ended) else { return }
        if let place = stop.place {
            session.endPlace = place
            session.endWhere = place.sentenceLabel
        } else if let ms = stop.positionMs {
            session.endPositionMs = ms
        } else {
            return
        }
        session.endPositionIsEstimate = true
    }
}

/// Appending a session to its book (#1989). A book's text is its sessions' blocks, one after another, each a heading
/// line and then today's Margin lines; a session's Margins sit on its own lines. Only the last block ever changes:
/// End appends one, and Resume takes the last one back off. Earlier text, and so every earlier Margin's place, never
/// moves.
public enum OutsideBookAppend {
    public struct Plan: Equatable, Sendable {
        /// The book's whole text after the append.
        public var text: String
        /// This session's Margins, placed at their lines in `text`.
        public var placed: [LiveSessionAlignment.Placed]
        /// Where this session's block begins in `text`.
        public var textStart: Int
        /// Saved Margin ids of an earlier copy of this same session that was taken off first (a second End, or an End
        /// after a Resume whose take-off didn't run). The caller deletes them from the book.
        public var replacedSavedMarginIds: [String]
        /// The replaced copy's live Margin id → saved Margin id, so the caller can keep a saved Margin the listener
        /// changed instead of re-creating it.
        public var replacedLinks: [String: String] = [:]
        /// The record as it is before this session's saved Margin ids are known; `record(with:)` adds them.
        public var recordWithoutLinks: LiveSessionRecord
    }

    public struct TakeOff: Equatable, Sendable {
        public var text: String
        /// Nil when the book has no session left.
        public var record: LiveSessionRecord?
        public var removedSavedMarginIds: [String]
        public var removedSession: LiveSession?
        /// The removed session's live Margin id → saved Margin id.
        public var removedLinks: [String: String] = [:]

        public init(text: String, record: LiveSessionRecord?, removedSavedMarginIds: [String], removedSession: LiveSession?) {
            self.text = text
            self.record = record
            self.removedSavedMarginIds = removedSavedMarginIds
            self.removedSession = removedSession
        }
    }

    /// The book's sessions in order, with where each block starts. The first one starts at 0.
    public static func parts(of record: LiveSessionRecord) -> [LiveSessionRecord.LaterSession] {
        [LiveSessionRecord.LaterSession(session: record.session, placed: record.placed, savedMarginIds: record.savedMarginIds, textStart: record.firstTextStart ?? 0)]
            + (record.laterSessions ?? [])
    }

    /// Takes the last session's block off, when it is `sessionId`'s. Anything else is left exactly as it is: only the
    /// last session can be taken off, since only one session runs at a time and Resume is refused once another starts.
    public static func takeOff(sessionId: String, bookText: String, record: LiveSessionRecord?) -> TakeOff {
        let unchanged = TakeOff(text: bookText, record: record, removedSavedMarginIds: [], removedSession: nil)
        guard let record else { return unchanged }
        var all = parts(of: record)
        guard let last = all.last, last.session.id == sessionId else { return unchanged }
        all.removeLast()
        let cut = min(max(0, last.textStart), bookText.count)
        var text = String(bookText.prefix(cut))
        while text.hasSuffix("\n") { text.removeLast() }
        let removed = (last.savedMarginIds ?? [:]).values.sorted()
        guard let first = all.first else {
            var off = TakeOff(text: text, record: nil, removedSavedMarginIds: removed, removedSession: last.session)
            off.removedLinks = last.savedMarginIds ?? [:]
            return off
        }
        var kept = record
        kept.session = first.session
        kept.placed = first.placed
        kept.savedMarginIds = first.savedMarginIds
        kept.firstTextStart = first.textStart == 0 ? nil : first.textStart
        let later = Array(all.dropFirst())
        kept.laterSessions = later.isEmpty ? nil : later
        var off = TakeOff(text: text, record: kept, removedSavedMarginIds: removed, removedSession: last.session)
        off.removedLinks = last.savedMarginIds ?? [:]
        return off
    }

    /// The book's text and record with `session` appended. A copy of the same session already at the end is replaced,
    /// so a double End writes it once.
    public static func plan(
        bookItemId: String, bookTitle: String, bookText: String, record: LiveSessionRecord?, session: LiveSession,
        timeZone: TimeZone = .current
    ) -> Plan {
        let off = takeOff(sessionId: session.id, bookText: bookText, record: record)
        var named = session
        named.title = bookTitle
        named.bookItemId = bookItemId
        let separator = off.text.isEmpty ? "" : "\n\n"
        let start = off.text.count + separator.count
        let block = LiveSessionText.notes(named, heading: OutsideBookWords.blockHeading(named, timeZone: timeZone))
        let placed = block.placed.map { margin -> LiveSessionAlignment.Placed in
            var margin = margin
            margin.charOffset = (margin.charOffset ?? 0) + start
            return margin
        }
        let newRecord: LiveSessionRecord
        if var existing = off.record {
            existing.laterSessions = (existing.laterSessions ?? []) + [
                LiveSessionRecord.LaterSession(session: named, placed: placed, savedMarginIds: nil, textStart: start),
            ]
            newRecord = existing
        } else {
            var fresh = LiveSessionRecord(itemId: bookItemId, session: named, transcript: nil, placed: placed)
            // A book with text but no record (its file was lost): this block starts after that text, never at 0.
            fresh.firstTextStart = start == 0 ? nil : start
            newRecord = fresh
        }
        var plan = Plan(
            text: off.text + separator + block.text, placed: placed, textStart: start,
            replacedSavedMarginIds: off.removedSavedMarginIds, recordWithoutLinks: newRecord
        )
        plan.replacedLinks = off.removedLinks
        return plan
    }

    /// "Change Where I Stopped…" on a session header (#1989 Design, screen 7): the session's stop becomes what the
    /// listener says, kept as said, and its Margins' places are worked out again from it (they are read from the session
    /// whenever they are shown). The book's text is left alone: it is the notes, and nothing places by it but the Margins'
    /// own lines. Nil when the record has no such session or the stop is before the start.
    public static func changeStop(sessionId: String, to read: LiveSessionWhere, in record: LiveSessionRecord) -> LiveSessionRecord? {
        func changed(_ session: LiveSession) -> LiveSession? {
            var session = session
            if session.kind == .paper {
                guard let place = read.place else { return nil }
                if let start = session.startPlace, start.unit == place.unit, place.value < start.value { return nil }
                session.endPlace = place
                session.endWhere = place.sentenceLabel
            } else {
                guard let ms = read.positionMs else { return nil }
                if let start = session.startPositionMs, ms < start { return nil }
                session.endPositionMs = ms
            }
            session.endPositionIsEstimate = nil
            return session
        }
        var record = record
        if record.session.id == sessionId {
            guard let session = changed(record.session) else { return nil }
            record.session = session
            return record
        }
        guard var later = record.laterSessions, let index = later.firstIndex(where: { $0.session.id == sessionId }),
              let session = changed(later[index].session) else { return nil }
        later[index].session = session
        record.laterSessions = later
        return record
    }

    /// The planned record with this session's live → saved Margin links filled in.
    public static func record(_ plan: Plan, links: [String: String]) -> LiveSessionRecord {
        var record = plan.recordWithoutLinks
        if var later = record.laterSessions, !later.isEmpty {
            later[later.count - 1].savedMarginIds = links
            record.laterSessions = later
        } else {
            record.savedMarginIds = links
        }
        return record
    }
}

/// The small index the start screen's Pick up list and the Library rows read (#1989), kept at `LiveSessions/books.json`
/// so neither has to open every record. It is rebuilt from the items and records when missing. A previous build's
/// `LiveSessionRecord.loadAll` skips it, since it doesn't read as a record.
public struct OutsideBookIndex: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var itemId: String
        public var kind: ElsewhereKind
        public var title: String
        public var author: String?
        public var stop: OutsideBookStop?
        /// When the newest session on it ended; nil for a book with no session yet.
        public var lastEndedAt: Date?
        public var isFinished: Bool
        public var sessionCount: Int
        public var marginCount: Int

        public var id: String { itemId }

        public init(
            itemId: String, kind: ElsewhereKind, title: String, author: String? = nil, stop: OutsideBookStop? = nil,
            lastEndedAt: Date? = nil, isFinished: Bool = false, sessionCount: Int = 0, marginCount: Int = 0
        ) {
            self.itemId = itemId
            self.kind = kind
            self.title = title
            self.author = author
            self.stop = stop
            self.lastEndedAt = lastEndedAt
            self.isFinished = isFinished
            self.sessionCount = sessionCount
            self.marginCount = marginCount
        }
    }

    public var books: [Entry]

    public init(books: [Entry] = []) { self.books = books }

    public static let pickUpLimit = 3

    /// The books to pick up, newest session end first, at most three; a finished book is left out.
    public func pickUp(limit: Int = OutsideBookIndex.pickUpLimit) -> [Entry] {
        Array(
            books.filter { !$0.isFinished }
                .sorted { ($0.lastEndedAt ?? .distantPast, $0.itemId) > ($1.lastEndedAt ?? .distantPast, $1.itemId) }
                .prefix(limit)
        )
    }

    public func entry(itemId: String) -> Entry? { books.first { $0.itemId == itemId } }

    /// The entry for one book, from its item and its record. Nil for an item that isn't an outside book or is deleted.
    public static func entry(for item: Item, record: LiveSessionRecord?) -> Entry? {
        guard item.deletedAt == nil, let kind = OutsideBook.kind(of: item) else { return nil }
        let parts = record.map(OutsideBookAppend.parts(of:)) ?? []
        let last = parts.last?.session
        return Entry(
            itemId: item.id, kind: kind, title: item.title, author: item.author,
            stop: last.flatMap(OutsideBookStop.from), lastEndedAt: last?.endedAt,
            isFinished: item.sourceCompletedAt != nil, sessionCount: parts.count,
            marginCount: parts.reduce(0) { $0 + ($1.savedMarginIds?.count ?? $1.session.margins.count) }
        )
    }

    /// Replaces (or adds) one book's entry; nil removes it.
    public mutating func update(itemId: String, with entry: Entry?) {
        books.removeAll { $0.itemId == itemId }
        if let entry { books.append(entry) }
    }

    public static func rebuild(items: [Item], records: [LiveSessionRecord]) -> OutsideBookIndex {
        let byItem = Dictionary(records.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first })
        return OutsideBookIndex(books: items.compactMap { entry(for: $0, record: byItem[$0.id]) })
    }

    public static func url(in directory: URL) -> URL {
        directory.appending(path: "LiveSessions", directoryHint: .isDirectory).appending(path: "books.json")
    }

    /// Nil when the file is missing or doesn't read: the caller rebuilds it.
    public static func load(from directory: URL) -> OutsideBookIndex? {
        guard let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601withFractions
        return try? decoder.decode(OutsideBookIndex.self, from: data)
    }

    public func save(in directory: URL) throws {
        let target = Self.url(in: directory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601withFractions
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: target, options: .atomic)
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
