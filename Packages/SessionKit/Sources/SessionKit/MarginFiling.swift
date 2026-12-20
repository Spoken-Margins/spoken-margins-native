import Foundation

/// Where one of the listener's Margins is filed (#6061): the project the phone suggested for it, and the project the
/// listener filed it in, or their "Not filed".
///
/// A suggestion delivers nothing. Only the listener's act (File all, or a pick in the chip's menu) files a Margin, and only
/// a filed Margin is written into a project's folder.
public struct MarginFiling: Codable, Equatable, Sendable {
    /// The Margin's `Interjection.sessionScopedId` ("<session>::<id>"): a Margin id alone repeats across listening passes.
    public var marginID: String
    public var sessionID: String
    public var itemID: String
    /// The project the on-device model picked, or nil when it found none (or hasn't been asked).
    public var suggestedProjectID: String?
    /// The project list the model was asked against (`MarginProjectSuggestion.projectsKey`); nil until asked. A Margin
    /// still unanswered is asked again when the list changes.
    public var askedProjectsKey: String?
    /// The project the listener filed it in.
    public var filedProjectID: String?
    /// The listener chose "Not filed": no suggestion is offered for it again.
    public var declined: Bool
    public var filedAt: Date?

    public init(
        marginID: String, sessionID: String, itemID: String, suggestedProjectID: String? = nil, askedProjectsKey: String? = nil,
        filedProjectID: String? = nil, declined: Bool = false, filedAt: Date? = nil
    ) {
        self.marginID = marginID
        self.sessionID = sessionID
        self.itemID = itemID
        self.suggestedProjectID = suggestedProjectID
        self.askedProjectsKey = askedProjectsKey
        self.filedProjectID = filedProjectID
        self.declined = declined
        self.filedAt = filedAt
    }

    /// The listener has answered: filed, or "Not filed".
    public var isAnswered: Bool { filedProjectID != nil || declined }

    /// What the chip under the Margin shows.
    public enum ChipState: Equatable, Sendable {
        case suggested(projectID: String)
        case filed(projectID: String)
        /// No suggestion: no model, no words yet, none fitted, or "Not filed".
        case none
    }

    public var chipState: ChipState {
        if let filedProjectID { return .filed(projectID: filedProjectID) }
        if !declined, let suggestedProjectID { return .suggested(projectID: suggestedProjectID) }
        return .none
    }
}

/// Every filing, by Margin id (#6061). Kept in `MarginFilings.json`, never in SQLite and never in a packet, so the last
/// shipped build opens the database unchanged and a shared Margin carries nothing about the sender's projects.
public struct MarginFilingBook: Codable, Equatable, Sendable {
    public var filings: [String: MarginFiling]
    /// When the first project was made. Margins recorded from then on are asked about as their words arrive; older ones
    /// only when shown on screen, so the first project never runs the model over the whole Library.
    public var startedAt: Date?

    public init(filings: [String: MarginFiling] = [:], startedAt: Date? = nil) {
        self.filings = filings
        self.startedAt = startedAt
    }

    public func filing(_ marginID: String) -> MarginFiling? { filings[marginID] }

    public func chipState(_ marginID: String) -> MarginFiling.ChipState { filings[marginID]?.chipState ?? .none }

    /// Whether the model should be asked about this Margin against `projectsKey`: never once the listener answered, and
    /// again only when the projects changed since it was last asked.
    public func needsAsk(_ marginID: String, projectsKey: String) -> Bool {
        guard let filing = filings[marginID] else { return true }
        if filing.isAnswered { return false }
        return filing.askedProjectsKey != projectsKey
    }

    /// Whether the phone asks about this Margin at all: one made since the first project, or an older one once its chip
    /// was shown on screen. Nothing is asked before the first project. The asking pass and the File all bar's waiting
    /// count both read this, so the bar never waits for a Margin the phone will never ask about (audit on 31ae877).
    public func willAsk(createdAt: Date, shown: Bool) -> Bool {
        guard let startedAt else { return false }
        return createdAt >= startedAt || shown
    }

    /// Records the model's answer. An answer that comes back after the listener filed or declined changes nothing.
    public mutating func recordSuggestion(
        marginID: String, sessionID: String, itemID: String, projectID: String?, projectsKey: String
    ) {
        var filing = filings[marginID] ?? MarginFiling(marginID: marginID, sessionID: sessionID, itemID: itemID)
        guard !filing.isAnswered else { return }
        filing.suggestedProjectID = projectID
        filing.askedProjectsKey = projectsKey
        filings[marginID] = filing
    }

    /// Files the Margin in `projectID`, or un-files it ("Not filed") when nil. Returns the sessions whose project notes must
    /// be rebuilt: this Margin's, when its filed project changed.
    @discardableResult
    public mutating func file(
        marginID: String, sessionID: String, itemID: String, in projectID: String?, now: Date = Date()
    ) -> Set<String> {
        var filing = filings[marginID] ?? MarginFiling(marginID: marginID, sessionID: sessionID, itemID: itemID)
        let before = filing.filedProjectID
        filing.filedProjectID = projectID
        filing.declined = projectID == nil
        filing.filedAt = projectID == nil ? nil : now
        filings[marginID] = filing
        return before == projectID ? [] : [filing.sessionID]
    }

    /// The Margins among `marginIDs` that carry a suggestion the listener hasn't answered, in the order given.
    public func pending(_ marginIDs: [String]) -> [MarginFiling] {
        marginIDs.compactMap { id in
            guard let filing = filings[id], !filing.isAnswered, filing.suggestedProjectID != nil else { return nil }
            return filing
        }
    }

    /// File all (#6061): files each pending Margin among `marginIDs` in its suggested project. Returns what Undo needs
    /// (each Margin's filing before) and the sessions to rebuild.
    public mutating func fileAllSuggested(_ marginIDs: [String], now: Date = Date()) -> (undo: [MarginFiling], sessions: Set<String>) {
        var undo: [MarginFiling] = []
        var sessions: Set<String> = []
        for filing in pending(marginIDs) {
            guard let project = filing.suggestedProjectID else { continue }
            undo.append(filing)
            sessions.formUnion(file(marginID: filing.marginID, sessionID: filing.sessionID, itemID: filing.itemID, in: project, now: now))
        }
        return (undo, sessions)
    }

    /// Puts filings back as they were before File all or a pick. Returns the sessions to rebuild.
    @discardableResult
    public mutating func restore(_ before: [MarginFiling]) -> Set<String> {
        var sessions: Set<String> = []
        for old in before {
            if filings[old.marginID]?.filedProjectID != old.filedProjectID { sessions.insert(old.sessionID) }
            filings[old.marginID] = old
        }
        return sessions
    }

    /// The Margins filed in this project: what its folder writes.
    public func filedMarginIDs(project projectID: String) -> Set<String> {
        Set(filings.values.filter { $0.filedProjectID == projectID }.map(\.marginID))
    }

    /// How many Margins are filed in each project.
    public func filedCounts() -> [String: Int] {
        filings.values.reduce(into: [:]) { counts, filing in
            if let project = filing.filedProjectID { counts[project, default: 0] += 1 }
        }
    }

    /// The Margins most recently filed in this project, newest first: the examples that teach the model.
    public func recentlyFiled(project projectID: String, limit: Int) -> [MarginFiling] {
        Array(filings.values.filter { $0.filedProjectID == projectID }
            .sorted { ($0.filedAt ?? .distantPast, $0.marginID) > ($1.filedAt ?? .distantPast, $1.marginID) }
            .prefix(limit))
    }

    /// A project was removed: its filings and suggestions go, so its Margins show a new suggestion or "File…". Its notes
    /// stay in the folder. Returns the sessions it held.
    @discardableResult
    public mutating func removeProject(_ projectID: String) -> Set<String> {
        var sessions: Set<String> = []
        for (id, var filing) in filings where filing.filedProjectID == projectID || filing.suggestedProjectID == projectID {
            if filing.filedProjectID == projectID { sessions.insert(filing.sessionID); filing.filedProjectID = nil; filing.filedAt = nil }
            if filing.suggestedProjectID == projectID { filing.suggestedProjectID = nil }
            filing.askedProjectsKey = nil
            filings[id] = filing
        }
        return sessions
    }

    /// How many of `marginIDs` are still waiting for the phone's suggestion against these projects: Margins the model can
    /// read and will ask about (`askable`, see `willAsk`) that it hasn't answered and the listener hasn't filed or
    /// declined. The File all bar keeps room for them when the screen opens (`MarginFilingBarHold`).
    public func waitingForSuggestion(_ marginIDs: [String], askable: Set<String>, projectsKey: String) -> Int {
        marginIDs.reduce(0) { count, id in
            count + (askable.contains(id) && needsAsk(id, projectsKey: projectsKey) ? 1 : 0)
        }
    }

    /// "Project · N filed": the Margins filed in this project that still exist. `live` is every Margin the Library holds,
    /// nil before it has been read; a deleted Margin's filing stays in the file (it is harmless) but is not counted.
    public func filedCount(project projectID: String, live: Set<String>?) -> Int {
        filings.values.reduce(0) { count, filing in
            guard filing.filedProjectID == projectID, live.map({ $0.contains(filing.marginID) }) ?? true else { return count }
            return count + 1
        }
    }

    /// Margins deleted from the Library are forgotten.
    public mutating func forget(except liveMarginIDs: Set<String>) {
        filings = filings.filter { liveMarginIDs.contains($0.key) }
    }
}

/// What a project's delivery pass may do (#6061, audit on #6636). Until `MarginFilings.json` has been read, and for good
/// when it exists but can't be read, the book in memory is empty: a pass then would see no filed Margins at all. So the
/// pass waits, and commits nothing, until the listener's filings are in; the listener's project notes are never rebuilt
/// from an empty guess.
public enum MarginProjectDelivery: Equatable, Sendable {
    /// Leave the project's folder alone this pass and keep its planner as it is.
    case wait
    /// Write only these Margins (session-scoped ids).
    case write(only: Set<String>)

    public static func decide(book: MarginFilingBook, bookRead: Bool, projectID: String) -> MarginProjectDelivery {
        guard bookRead else { return .wait }
        return .write(only: book.filedMarginIDs(project: projectID))
    }
}

/// How the File all bar keeps its place (#6061; AGENTS.md "A button moves only when the listener moved it", #6478).
///
/// Whether the bar has room is decided once, when the screen appears: room when a bar is due, or when two or more shown
/// Margins are still waiting for the phone's suggestion (the Design's main flow: a meeting's Margins are opened while
/// their suggestions are still being worked out). In that room the card says the phone is suggesting, then becomes the
/// bar when the suggestions are in, or says nothing is left to file. The card has one fixed shape (each line one line,
/// the button's place kept), so changing what it says never moves a row. A screen that opened with nothing waiting
/// gets no bar this visit. Only the listener's own File all takes the room away. (Design addendum on #6061, after the
/// audit on 6b28604.)
public struct MarginFilingBarHold: Equatable, Sendable {
    public enum Display: Equatable, Sendable {
        /// No card and no room.
        case none
        /// The bar: File N as suggested, with File all.
        case bar(MarginFilingBar)
        /// The room, while the phone works out suggestions for this many shown Margins.
        case finding(waiting: Int)
        /// The room, with nothing left to file as suggested.
        case settled
    }

    /// Margins that must be waiting or suggested for a card to be worth its room: the bar's own threshold.
    public static let minimum = 2

    public private(set) var hasRoom: Bool

    /// The screen appeared with `current` due and `waiting` shown Margins still waiting for a suggestion.
    public init(appearing current: MarginFilingBar?, waiting: Int) {
        hasRoom = current != nil || waiting >= Self.minimum
    }

    /// What the room shows now.
    public func display(current: MarginFilingBar?, waiting: Int) -> Display {
        guard hasRoom else { return .none }
        if let current { return .bar(current) }
        if waiting > 0 { return .finding(waiting: waiting) }
        return .settled
    }

    /// The listener tapped File all: the card and its room go, which the listener caused.
    public mutating func listenerFiledAll() {
        hasRoom = false
    }
}

/// `MarginFilingBook` as one JSON file in Application Support (#6061). A file that can't be read is never replaced by a
/// guess: `load` throws and the caller files nothing until it can be read.
public struct MarginFilingStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultFileURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpokenMargins/MarginFilings.json")
    }

    private struct FileContents: Codable {
        var version = 1
        var book: MarginFilingBook
    }

    public func load() throws -> MarginFilingBook {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return MarginFilingBook() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(FileContents.self, from: Data(contentsOf: fileURL)).book
    }

    public func save(_ book: MarginFilingBook) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(FileContents(book: book)).write(to: fileURL, options: .atomic)
    }
}

/// The File all bar (#6061): shown when two or more shown Margins carry a suggestion the listener hasn't answered.
public struct MarginFilingBar: Equatable, Sendable {
    public var marginIDs: [String]
    /// Per project, in the listener's project order: (name, how many).
    public var counts: [(name: String, count: Int)]

    public init(marginIDs: [String], counts: [(name: String, count: Int)]) {
        self.marginIDs = marginIDs
        self.counts = counts
    }

    public static func == (lhs: MarginFilingBar, rhs: MarginFilingBar) -> Bool {
        lhs.marginIDs == rhs.marginIDs && lhs.counts.map(\.name) == rhs.counts.map(\.name) && lhs.counts.map(\.count) == rhs.counts.map(\.count)
    }

    public var title: String { MarginFilingWords.barTitle(count: marginIDs.count) }
    public var countsLine: String { MarginFilingWords.barCounts(counts) }
    public var accessibilityLabel: String { MarginFilingWords.barAccessibility(count: marginIDs.count, counts: counts) }

    /// Nil when fewer than two Margins wait, or a suggested project no longer exists.
    public static func decide(book: MarginFilingBook, shown marginIDs: [String], projects: [(id: String, name: String)]) -> MarginFilingBar? {
        let known = Set(projects.map(\.id))
        let pending = book.pending(marginIDs).filter { $0.suggestedProjectID.map(known.contains) ?? false }
        guard pending.count >= 2 else { return nil }
        var tally: [String: Int] = [:]
        for filing in pending { if let project = filing.suggestedProjectID { tally[project, default: 0] += 1 } }
        let counts = projects.compactMap { project in tally[project.id].map { (name: project.name, count: $0) } }
        return MarginFilingBar(marginIDs: pending.map(\.marginID), counts: counts)
    }
}
