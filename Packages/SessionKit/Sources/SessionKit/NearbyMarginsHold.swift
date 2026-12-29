import Foundation

/// Which rows the podcast Now view's Nearby Margins list holds (#7114). The list is chosen when the listener looks at
/// it or moves the source. After that, play only ever adds a row at the end: nothing listed leaves or moves by itself,
/// so a tap aimed at one Margin starts that one (a button moves only when the listener moved it, #6478).
///
/// The view asks `update` each time its body runs and draws what comes back, in that order.
public struct NearbyMarginsHold: Sendable {
    /// How long after a choice it is still made again, for what was loading when the screen opened.
    public static let openingWindow = ArrivalHoldLedger.openingWindow
    /// How long after the listener's move the playhead may take to show it.
    public static let moveWindow: TimeInterval = 0.4
    /// A reading this far ahead of the last one is a move: play alone cannot cover it between two readings.
    public static let playStep = 2.0
    /// Marks this close to the playhead are listed, and at most this many at a choice.
    public static let markReach = 120.0
    public static let markLimit = 2
    /// An answered mark is drawn as a mark until its Margin's row arrives, for at most this long.
    public static let markLinger: TimeInterval = 2

    /// A Margin, link note or mark that could be listed. Ids are `MarginIdentity` for the listener's own Margins and
    /// marks, so an answered mark keeps its place as a Margin. Positions are in seconds.
    public struct Candidate: Sendable, Equatable {
        public let id: String
        public let isMark: Bool
        public let position: Double
        /// When the listener made it; nil for anything that is not theirs.
        public let ownCreatedAt: Date?
        /// Its words are not written out yet.
        public let wordsPending: Bool
        public let hasPhoto: Bool

        public init(id: String, isMark: Bool = false, position: Double, ownCreatedAt: Date? = nil,
                    wordsPending: Bool = false, hasPhoto: Bool = false) {
            self.id = id
            self.isMark = isMark
            self.position = position
            self.ownCreatedAt = ownCreatedAt
            self.wordsPending = wordsPending
            self.hasPhoto = hasPhoto
        }
    }

    /// One listed row, and what of its height was fixed when it was listed.
    public struct Entry: Sendable, Equatable, Identifiable {
        public let id: String
        public internal(set) var isMark: Bool
        public internal(set) var position: Double
        /// Its words were pending when it was listed: the row keeps room for the most it can have.
        public internal(set) var reservesWords: Bool
        /// It had a photo when it was listed. One that arrives later shows at the next choice.
        public let showsPhoto: Bool
        var missingSince: Date?
        /// An answered mark whose Margin is not a candidate yet: its words are read when it is.
        var awaitsMargin = false

        init(_ candidate: Candidate) {
            id = candidate.id
            isMark = candidate.isMark
            position = candidate.position
            reservesWords = candidate.wordsPending
            showsPhoto = candidate.hasPhoto
        }
    }

    /// What the screen knows at this reading.
    public struct Reading: Sendable {
        /// The item and the file playing.
        public var source: String
        /// Bumped each time the screen appears, or the app comes back from the background.
        public var visit: Int
        /// A quote link's notes before Keep.
        public var linkNoteIDs: Set<String>
        /// `listenerMoveCount`: how often the listener has moved the source.
        public var moveCount: Int
        /// The source's place, or nil when its clock cannot be read.
        public var playhead: Double?
        public var now: Date
        /// Candidates are still being read, so a choice made now is made again.
        public var isLoading: Bool
        /// False while a card sits under the list, which a new row would push.
        public var mayGrow: Bool

        public init(source: String, visit: Int = 0, linkNoteIDs: Set<String> = [], moveCount: Int = 0,
                    playhead: Double?, now: Date, isLoading: Bool = false, mayGrow: Bool = true) {
            self.source = source
            self.visit = visit
            self.linkNoteIDs = linkNoteIDs
            self.moveCount = moveCount
            self.playhead = playhead
            self.now = now
            self.isLoading = isLoading
            self.mayGrow = mayGrow
        }
    }

    private struct Key: Equatable, Sendable {
        let source: String
        let visit: Int
        let linkNoteIDs: Set<String>
    }

    private var key: Key?
    private var entries: [Entry] = []
    private var chosenAt = Date.distantPast
    private var openUntil = Date.distantPast
    private var chosenWhileLoading = false
    private var seenMoveCount: Int?
    private var pendingMove: (since: Date, from: Double?)?
    private var lastPlayhead: Double?

    public init() {}

    /// When a lingering mark is due to leave, so a paused screen can look again.
    public var lingerEnds: Date? {
        entries.compactMap(\.missingSince).min()?.addingTimeInterval(Self.markLinger)
    }

    /// The rows to draw.
    ///
    /// - Parameters:
    ///   - candidates: what could be listed now. A Margin whose clock is still being read is not here.
    ///   - margins: every id still held as a Margin or link note, candidate or not. A listed row leaves only when its
    ///     id is gone from here and from `marks`.
    ///   - marks: every unanswered mark's id.
    ///   - deleted: ids the listener deleted, which leave at once.
    public mutating func update(_ reading: Reading, candidates: [Candidate], margins: Set<String>, marks: Set<String>,
                                deleted: Set<String> = []) -> [Entry] {
        let usable = candidates.filter { $0.position.isFinite }
        let next = Key(source: reading.source, visit: reading.visit, linkNoteIDs: reading.linkNoteIDs)
        if key?.source != next.source { // another item or file: none of this list is its
            entries = []
            lastPlayhead = nil
            pendingMove = nil
        }
        var choose = key != next || chosenWhileLoading || reading.now <= openUntil
        if let seenMoveCount, seenMoveCount != reading.moveCount {
            pendingMove = (reading.now, lastPlayhead)
        }
        seenMoveCount = reading.moveCount

        let playhead = reading.playhead.flatMap { $0.isFinite ? $0 : nil }
        if let playhead, let move = pendingMove {
            let moved = move.from.map { playhead < $0 || playhead > $0 + Self.playStep } ?? true
            if moved {
                choose = true
                openUntil = .distantPast // a new choice, with its own opening window
            }
            if moved || reading.now.timeIntervalSince(move.since) > Self.moveWindow { pendingMove = nil }
        }

        guard let playhead else { // unreadable is not 0:00: keep what is listed, choose nothing
            drop(margins: margins, marks: marks, deleted: deleted, now: reading.now)
            return entries
        }
        lastPlayhead = playhead

        if choose {
            // A choice still open (loading, or in its opening window) is the same choice made again: "made since"
            // counts from its first reading.
            let isNew = key != next || (reading.now > openUntil && !chosenWhileLoading)
            if isNew { chosenAt = reading.now }
            if isNew || reading.isLoading || chosenWhileLoading {
                openUntil = reading.now.addingTimeInterval(Self.openingWindow)
            }
            chosenWhileLoading = reading.isLoading
            key = next
            entries = Self.chosen(from: usable, playhead: playhead)
            return entries
        }
        drop(margins: margins, marks: marks, deleted: deleted, now: reading.now)
        refresh(from: usable)
        if reading.mayGrow { join(from: usable, playhead: playhead) }
        return entries
    }

    /// Today's nearest Margins in listening order, then the nearest marks by time.
    private static func chosen(from candidates: [Candidate], playhead: Double) -> [Entry] {
        let margins = candidates.filter { !$0.isMark }
        let byID = Dictionary(margins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = PlaybackNowMargins.rows(playhead: playhead, margins: margins.map {
            PlaybackNowMargins.Margin(id: $0.id, position: $0.position, origin: .own)
        })
        let marks = candidates.filter { $0.isMark && abs($0.position - playhead) <= markReach }
            .sorted { (abs($0.position - playhead), $0.id) < (abs($1.position - playhead), $1.id) }
            .prefix(markLimit)
            .sorted { ($0.position, $0.id) < ($1.position, $1.id) }
        return rows.compactMap { byID[$0.id] }.map(Entry.init) + marks.map(Entry.init)
    }

    private mutating func drop(margins: Set<String>, marks: Set<String>, deleted: Set<String>, now: Date) {
        entries = entries.compactMap { entry in
            var entry = entry
            if margins.contains(entry.id) {
                if entry.isMark { // answered: it keeps its place and is a Margin now
                    entry.isMark = false
                    entry.awaitsMargin = true
                }
                entry.missingSince = nil
                return entry
            }
            if deleted.contains(entry.id) { return nil }
            if marks.contains(entry.id) {
                entry.missingSince = nil
                return entry
            }
            guard entry.isMark else { return nil }
            let since = entry.missingSince ?? now
            entry.missingSince = since
            return now.timeIntervalSince(since) < Self.markLinger ? entry : nil
        }
    }

    /// A Margin placed at a new time keeps its row; only the position it is compared by moves.
    private mutating func refresh(from candidates: [Candidate]) {
        for index in entries.indices {
            if let now = candidates.first(where: { $0.id == entries[index].id && $0.isMark == entries[index].isMark }) {
                entries[index].position = now.position
                if entries[index].awaitsMargin {
                    entries[index].reservesWords = now.wordsPending
                    entries[index].awaitsMargin = false
                }
            }
        }
    }

    private mutating func join(from candidates: [Candidate], playhead: Double) {
        // With no Margin listed, nothing can move: take today's nearest, as at a choice (rows that loaded late).
        if !entries.contains(where: { !$0.isMark }) {
            let listed = Set(entries.map(\.id))
            entries += Self.chosen(from: candidates.filter { !$0.isMark && !listed.contains($0.id) }, playhead: playhead)
        }
        var listed = Set(entries.map(\.id))
        let nextPosition = candidates.filter { !$0.isMark && $0.position > playhead }.map(\.position).min()
        let latest = entries.filter { !$0.isMark }.map(\.position).max() ?? -.infinity
        var marginCount = entries.filter { !$0.isMark }.count
        for candidate in candidates.sorted(by: { ($0.position, $0.id) < ($1.position, $1.id) })
        where !listed.contains(candidate.id) {
            let madeSince = candidate.ownCreatedAt.map { $0 > chosenAt } ?? false
            let joins: Bool
            if candidate.isMark {
                joins = madeSince || (0...Self.markReach).contains(candidate.position - playhead)
            } else {
                joins = madeSince || candidate.position == nextPosition
                    || (candidate.position > latest && marginCount < PlaybackNowMargins.defaultLimit)
            }
            guard joins else { continue }
            entries.append(Entry(candidate))
            listed.insert(candidate.id)
            if !candidate.isMark { marginCount += 1 }
        }
    }
}
