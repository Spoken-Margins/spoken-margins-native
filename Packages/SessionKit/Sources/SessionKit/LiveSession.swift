import Foundation

/// What a live session is about (#1989, #2481): something played or read outside the app.
public enum ElsewhereKind: String, Codable, CaseIterable, Sendable {
    case meeting
    case audiobook
    case paper
    case other

    public var label: String {
        switch self {
        case .meeting: "Meeting"
        case .audiobook: "Audiobook"
        case .paper: "Paper book"
        case .other: "Lecture, video or something else"
        }
    }

    /// The order the kinds are offered in, on the start screen, the Kind menu and the Watch (#5628 Design, Default 9).
    public static let shownOrder: [ElsewhereKind] = [.audiobook, .paper, .meeting, .other]

    /// The kind's picture on the start tiles and in the Kind menu.
    public var systemImage: String {
        switch self {
        case .meeting: "person.2"
        case .audiobook: "headphones"
        case .paper: "book"
        case .other: "sparkles"
        }
    }

    /// A session's title when the listener gave none (#5628 Design, Default 8): "Meeting session", and "Live session" for
    /// the fourth kind, whose full name is too long to repeat in a title.
    public var sessionTitle: String {
        self == .other ? "Live session" : "\(label) session"
    }
}

/// A live session (#1989, generalised in #2481): Margins taken while something plays or is read outside the
/// app (a meeting, an audiobook in another app, a paper book), with nothing recorded. The app knows only when
/// each Margin was taken and what the listener tells it about where they were; it never claims a position it
/// doesn't have. A meeting can later be lined up with its transcript (`TranscriptAlignment`) or recording.
public struct LiveSession: Codable, Equatable, Sendable {
    public var id: String
    public var kind: ElsewhereKind
    public var title: String
    public var startedAt: Date
    /// When it stopped, as the listener said (#2709). The tap time when they ended it at once.
    public var endedAt: Date?
    /// When the listener tapped End, kept only when they said it stopped earlier (`LiveSessionEnd`). Nil for a
    /// session from an earlier build and for one ended at once; either reads as ended at `endedAt`.
    public var endTappedAt: Date?
    /// "Where are you now?" as a time in the source when the session started and ended: 0:00 at the start of
    /// an audiobook, 2:00 when the meeting clock shows two minutes. The main field; `LiveSessionPositionMap`
    /// turns it into each Margin's approximate position.
    public var startPositionMs: Int?
    public var endPositionMs: Int?
    /// "Where I am" as a chapter or page (#1989), the only option for a paper book.
    public var startWhere: String?
    public var endWhere: String?
    /// The same "where I am" read as a page, percent or chapter (#2707), when the words were readable as one. The
    /// clock stays in `startPositionMs`, so these hold only the other units. Optional, so a session from an earlier
    /// build reads unchanged and an earlier build reading one ignores them (it still has `startWhere`).
    public var startPlace: LiveSessionPlace?
    public var endPlace: LiveSessionPlace?
    public var margins: [LiveSessionMargin]
    /// True for a quick session (#2487 slice 1a): one the phone made for a Margin taken with no session running.
    /// Its span runs from its first Margin to its last. Optional, so `current.json` from an earlier build still
    /// reads, and an earlier build reading this one ignores it.
    public var isQuick: Bool?
    /// The Library item this session was saved as. A saved session stays in the session store, so a late copy of
    /// one of its Margins is still known, but takes no new Margins.
    public var savedItemId: String?
    /// The device that started it, "phone" or "watch" (#2487 slice 1b; WATCH.md 3.1). Nil reads as the phone. Like
    /// the fields below it is optional, so an earlier build reads the session and ignores it.
    public var ownerDevice: String?
    /// Why it ended, when not by the listener on the phone: `LiveSessionWatchSessions.EndReason`.
    public var endReason: String?
    /// The end in plain words, when the phone ended a session the Watch started: "Lecture ended at 10:20, when you
    /// started Meeting on iPhone". The Watch shows it.
    public var endNote: String?
    /// When Resume last reopened it (DESIGN section 2 point 6).
    public var resumedAt: Date?
    /// What the listener says this session is about (#3491), in their words. Optional, so a session from an earlier
    /// build reads unchanged and an earlier build reading one ignores it.
    public var sessionDescription: String?
    /// The start time the listener says the session had, when they corrected it (#3491). For display and export
    /// only: `startedAt` stays the tap time, because the clock, each Margin's offset, filing and store order all
    /// run from it. Optional for the same reason as `sessionDescription`.
    public var statedStartedAt: Date?
    /// The outside book this session is on (#1989): the Library item an audiobook or paper-book session is appended to
    /// when it ends (`OutsideBookAppend`). Optional, so a session from an earlier build reads unchanged and an earlier
    /// build reading one ignores it (it saves the session as its own item, as before).
    public var bookItemId: String?
    /// True when the stop (`endPositionMs`, or `endPlace` for a paper book) is the estimate the End sheet filled in and the listener left as it was (#1989), so
    /// every screen says "about". Nil or false: the listener said it. Optional for the same reason as `bookItemId`.
    public var endPositionIsEstimate: Bool?
    /// The author typed on the New sheet, for a book that End creates (#1989). Read only when the book doesn't exist yet.
    public var bookAuthor: String?
    /// When the source's clock was last set while the session ran (the Session pane's Set, or "Your place" on the Watch,
    /// #6527), by the phone's clock. A Watch Set older than this is ignored, and a screen save that hasn't seen a newer one
    /// keeps the newer clock. Optional, so a session from an earlier build reads unchanged and an earlier build reading
    /// one ignores it.
    public var sourceClockSetAt: Date?

    public init(
        id: String, kind: ElsewhereKind = .meeting, title: String = "", startedAt: Date, endedAt: Date? = nil,
        startPositionMs: Int? = nil, endPositionMs: Int? = nil,
        startWhere: String? = nil, endWhere: String? = nil, margins: [LiveSessionMargin] = [],
        isQuick: Bool? = nil, savedItemId: String? = nil
    ) {
        self.isQuick = isQuick
        self.savedItemId = savedItemId
        self.startPositionMs = startPositionMs
        self.endPositionMs = endPositionMs
        self.id = id
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.startWhere = startWhere
        self.endWhere = endWhere
        self.margins = margins
    }

    /// When the app was told it ended: the tap time if the listener said it stopped earlier, else `endedAt`. Windows
    /// that run "after End" (the Watch's Resume, how long its end note shows) count from here, so ending a session
    /// 30 minutes late doesn't use up the listener's Resume window.
    public var endHeardAt: Date? { endTappedAt ?? endedAt }

    /// A Margin taken at `markedAt`, with its offset into the session.
    public func margin(id: String, text: String, markedAt: Date, whereNote: String? = nil, isBlindMark: Bool = false) -> LiveSessionMargin {
        LiveSessionMargin(
            id: id, text: text, markedAt: markedAt,
            sessionOffsetMs: max(0, Int((markedAt.timeIntervalSince(startedAt) * 1_000).rounded())),
            whereNote: whereNote, isBlindMark: isBlindMark
        )
    }

    /// "Chapter 4 to Chapter 6", "From page 30", or nil: only what the listener said, never a position.
    public var bracket: String? {
        func trimmed(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        let start = trimmed(startWhere)
        let end = trimmed(endWhere)
        switch (start, end) {
        case let (start?, end?): return start == end ? start : "\(start) to \(end)"
        case let (start?, nil): return "From \(start)"
        case let (nil, end?): return "Up to \(end)"
        case (nil, nil): return nil
        }
    }

    /// Adds blind marks (from the Lock Screen), skipping any already here, in time order.
    /// Returns how many were added.
    @discardableResult
    public mutating func mergeMarks(_ times: [Date]) -> Int {
        let known = Set(margins.filter(\.isBlindMark).map { $0.markedAt.timeIntervalSince1970 })
        let fresh = times
            .filter { !known.contains($0.timeIntervalSince1970) }
            .reduce(into: [Date]()) { if !$0.contains($1) { $0.append($1) } }
        for time in fresh {
            margins.append(margin(id: "mark-\(Int(time.timeIntervalSince1970 * 1_000))", text: "", markedAt: time, isBlindMark: true))
        }
        margins.sort { $0.markedAt < $1.markedAt }
        return fresh.count
    }
}

public struct LiveSessionMargin: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// Empty for a blind mark the listener hasn't written on yet.
    public var text: String
    /// The wall-clock moment it was taken.
    public var markedAt: Date
    /// How far into the session it was taken.
    public var sessionOffsetMs: Int
    /// The listener's "where I am" (chapter, page, slide), if they gave one.
    public var whereNote: String?
    public var isBlindMark: Bool
    /// A source position the listener slid to by hand while taking the Margin. It is never moved
    /// automatically; a transcript anchor that disagrees is only offered as a suggestion.
    public var listenerPositionMs: Int?
    /// A spoken Margin's recording (#2487), named the way the app's Margin recorder names it
    /// ("SpokenMargins/interjections/…"). `text` then holds its on-device transcript, empty until it is transcribed.
    /// Nil for a written Margin or a Mark. Optional, so a session saved by an earlier build still reads.
    public var audioPath: String?
    /// How long the spoken Margin is.
    public var durationMs: Int?
    /// Where it was spoken: "phone" or "watch". Nil for a written Margin or a Mark.
    public var spokenOn: String?
    /// How it came to be filed here, when not simply during the session (#2487 slice 1a): "after the session
    /// ended" or "moved from a quick session". Evidence for the listener and the export; never used to place it.
    public var filingNote: String?
    /// Where the listener said they were, in the unit they used (#2707): "page 118" typed in the Margin, or said in it
    /// and kept with one tap. Never converted to another unit. Optional, so an earlier build ignores it.
    public var place: LiveSessionPlace?
    /// True once the listener turned down the place heard in this Margin's words, so it isn't offered again.
    public var declinedHeardPlace: Bool?
    /// When the recording device's own clock said it was taken, before correcting for that clock (#2487 slice 1b;
    /// DESIGN section 4 point 8). `markedAt` is the corrected time. Nil for a Margin taken on the phone.
    public var deviceMarkedAt: Date?
    /// How its time was corrected, when worth saying: "Watch clock 2.4 s ahead, corrected" or "Watch clock, not
    /// checked". Evidence for the listener and the export; never used to place it.
    public var clockNote: String?
    /// A photo of the page this Margin is about (#2708), kept on this phone only. Optional, so a session saved by an
    /// earlier build still reads; it is never written into a packet or a share link.
    public var photo: LiveSessionPhoto?
    /// The page number read from this Margin's photo (#2708), offered to the listener as a checkpoint and never kept
    /// until they say so. Only the number is stored; the words recognised in the photo are thrown away. Optional, so an
    /// earlier build ignores it.
    public var photoPlace: LiveSessionPlace?
    /// True once the photo has been read for a page number, whether or not it had one, so it is read once.
    public var photoRead: Bool?
    /// What our own player was playing when this Margin was taken, kept when filing put it in a session instead of on that
    /// item (#4233, PR 5). Only a later move onto that item reads it; filing never does. Optional, so a session saved by an
    /// earlier build still reads, and an earlier build re-saving the session drops only this hint.
    public var playingThen: LiveSessionPlayingThen?

    public init(
        id: String, text: String, markedAt: Date, sessionOffsetMs: Int = 0, whereNote: String? = nil, isBlindMark: Bool = false,
        listenerPositionMs: Int? = nil, audioPath: String? = nil, durationMs: Int? = nil, spokenOn: String? = nil
    ) {
        self.audioPath = audioPath
        self.durationMs = durationMs
        self.spokenOn = spokenOn
        self.listenerPositionMs = listenerPositionMs
        self.id = id
        self.text = text
        self.markedAt = markedAt
        self.sessionOffsetMs = sessionOffsetMs
        self.whereNote = whereNote
        self.isBlindMark = isBlindMark
    }

    /// What the saved Margin says: the listener's words, or "Mark" for a blind mark left blank.
    public var savedText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty else { return trimmed }
        return isSpoken ? "Spoken Margin" : "Mark"
    }

    public var isSpoken: Bool { audioPath != nil }

    /// The spoken Margin's transcript, when it has one.
    public var spokenTranscript: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isSpoken && !trimmed.isEmpty ? trimmed : nil
    }
}

/// The item our own player was playing when a Margin that went into a live session was taken (#4233 Design 2.9.1).
/// It outlives the player's in-memory runs, which are lost at relaunch. It is evidence, never a place: a move onto
/// `itemId` may use `positionMs` only when the item has a media clock and the position is inside it.
public struct LiveSessionPlayingThen: Codable, Equatable, Sendable {
    /// Where the item and position came from.
    public enum Source: String, Codable, Equatable, Sendable {
        /// The player's own record of playing the item.
        case playerRun
        /// The item the listener chose on the Watch ("On this episode"), with the position the Watch saw, if any.
        case watchTarget
        /// A source this build doesn't know (a later build's), read so the session still opens.
        case unknown

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Source(rawValue: raw) ?? .unknown
        }
    }

    public var itemId: String
    /// Nil when nothing said where on the item it was (a Watch target with no position).
    public var positionMs: Int?
    public var source: Source
    /// The file that played, whose clock `positionMs` is on: a spoken note's Shorter pauses version runs on its own
    /// (#4779). Nil when not known (a Watch's own position, or a hint saved before it was kept). An optional key, so a
    /// build that doesn't know it still opens the session.
    public var playingMediaURL: String?

    public init(itemId: String, positionMs: Int?, source: Source, playingMediaURL: String? = nil) {
        self.itemId = itemId
        self.positionMs = positionMs
        self.source = source
        self.playingMediaURL = playingMediaURL
    }
}

/// The open live session, kept as one JSON file so it survives the app closing.
public enum LiveSessionStore {
    public static func url(in directory: URL) -> URL {
        directory.appending(path: "LiveSession", directoryHint: .isDirectory).appending(path: "current.json")
    }

    public static func load(from directory: URL) -> LiveSession? {
        guard let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601withFractions
        return try? decoder.decode(LiveSession.self, from: data)
    }

    public static func save(_ session: LiveSession, in directory: URL) throws {
        let target = url(in: directory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601withFractions
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(session).write(to: target, options: .atomic)
    }

    public static func remove(from directory: URL) {
        try? FileManager.default.removeItem(at: url(in: directory))
    }
}

extension JSONEncoder.DateEncodingStrategy {
    /// ISO 8601 with milliseconds: Margin times need more than whole seconds. The format style truncates, and a
    /// millisecond read back sits a hair under itself, so a date saved again lost a millisecond. The date is rounded to
    /// the nearest millisecond first, and the fraction written from that whole number; the text has the same shape.
    static var iso8601withFractions: Self {
        .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let ms = Int64((date.timeIntervalSince1970 * 1_000).rounded())
            let (seconds, fraction) = ms.quotientAndRemainder(dividingBy: 1_000)
            let (whole, rest) = fraction < 0 ? (seconds - 1, fraction + 1_000) : (seconds, fraction)
            let text = Date.ISO8601FormatStyle().format(Date(timeIntervalSince1970: TimeInterval(whole)))
            try container.encode(text.dropLast() + String(format: ".%03lldZ", rest))
        }
    }
}

extension JSONDecoder.DateDecodingStrategy {
    static var iso8601withFractions: Self {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let parsed = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
                ?? (try? Date.ISO8601FormatStyle().parse(text))
            guard let parsed else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            // Back on the millisecond the text names, not a hair under it.
            return Date(timeIntervalSince1970: (parsed.timeIntervalSince1970 * 1_000).rounded() / 1_000)
        }
    }
}

/// Lines a live session up with a recording: each Margin lands at (its wall-clock time minus the recording's
/// start), plus a nudge the listener sets by ear.
public enum LiveSessionAlignment {
    public enum StartSource: String, Codable, Equatable, Sendable {
        /// The recording's own creation date (AVAsset metadata).
        case metadata
        /// The file's creation date, which can be when it was downloaded rather than recorded.
        case fileDate
        /// Neither was usable, so the recording is taken to start when the session did.
        case sessionStart
    }

    /// Which evidence a Margin is placed by in the player: a transcript match (only confident ones are kept),
    /// else the listener's own setting, else the estimate. The others stay alongside it.
    public enum PositionSource: String, Codable, Equatable, Sendable {
        case transcriptMatch
        case listener
        case estimate
    }

    public static func best(estimateMs: Int, listenerMs: Int?, matchMs: Int?) -> (offsetMs: Int, source: PositionSource) {
        if let matchMs { return (matchMs, .transcriptMatch) }
        if let listenerMs { return (listenerMs, .listener) }
        return (estimateMs, .estimate)
    }

    public enum Clamp: String, Codable, Equatable, Sendable {
        case beforeStart
        case afterEnd
    }

    public struct Placed: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var text: String
        /// Where the Margin sits in the recording, within it.
        public var offsetMs: Int
        /// Set when the Margin's own time fell outside the recording and was moved to its edge.
        public var clamp: Clamp?
        /// Where it sits in the item's text, for an item with no audio (a transcript or session notes).
        public var charOffset: Int?
        /// Which evidence `offsetMs` came from.
        public var source: PositionSource = .estimate
        // Every piece of position evidence, kept side by side (owner, 2026-10-22): none is thrown away.
        /// The start/end estimate ("about").
        public var estimateMs: Int?
        /// The listener's own setting, if they slid it.
        public var listenerMs: Int?
        /// The transcript match: where, the cue's words and speaker, and how sure (0...1).
        public var matchMs: Int?
        public var matchText: String?
        public var matchSpeaker: String?
        public var matchScore: Double?
        /// A spoken Margin's recording and transcript (#2487); the placer writes it as a spoken Margin.
        public var audioPath: String?
        public var transcript: String?
        /// A Margin added to the item after the session, placed where the listener took it in the recording.
        public var addedLater: Bool?

        public init(id: String, text: String, offsetMs: Int, clamp: Clamp? = nil, charOffset: Int? = nil) {
            self.id = id
            self.text = text
            self.offsetMs = offsetMs
            self.clamp = clamp
            self.charOffset = charOffset
            self.estimateMs = offsetMs
        }
    }

    /// The recording's start: its metadata date, else the file's date, else the session's start. A date more
    /// than a day from the session is ignored as not belonging to this recording session (a copied or
    /// re-exported file carries the copy's date).
    public static func recordingStart(
        metadataCreationDate: Date?, fileCreationDate: Date?, session: LiveSession, plausibleWindow: TimeInterval = 86_400
    ) -> (date: Date, source: StartSource) {
        func plausible(_ date: Date?) -> Date? {
            guard let date, abs(date.timeIntervalSince(session.startedAt)) <= plausibleWindow else { return nil }
            return date
        }
        if let date = plausible(metadataCreationDate) { return (date, .metadata) }
        if let date = plausible(fileCreationDate) { return (date, .fileDate) }
        return (session.startedAt, .sessionStart)
    }

    /// Places every Margin. `nudgeMs` moves the recording's start later (positive) or earlier (negative), so a
    /// positive nudge moves every Margin earlier in the recording. Margins outside the recording are clamped
    /// to its first or last moment and marked, never dropped. `durationMs` nil leaves the end unclamped.
    public static func place(
        _ margins: [LiveSessionMargin], recordingStart: Date, nudgeMs: Int = 0, durationMs: Int?
    ) -> [Placed] {
        let start = recordingStart.addingTimeInterval(Double(nudgeMs) / 1_000)
        return margins
            .sorted { $0.markedAt < $1.markedAt }
            .map { margin in
                let raw = Int((margin.markedAt.timeIntervalSince(start) * 1_000).rounded())
                var offset = raw
                var clamp: Clamp?
                if raw < 0 {
                    offset = 0
                    clamp = .beforeStart
                } else if let durationMs, durationMs > 0, raw >= durationMs {
                    offset = durationMs - 1
                    clamp = .afterEnd
                }
                var placed = Placed(id: margin.id, text: margin.savedText, offsetMs: offset, clamp: clamp)
                placed.audioPath = margin.audioPath
                placed.transcript = margin.spokenTranscript
                return placed
            }
    }
}
