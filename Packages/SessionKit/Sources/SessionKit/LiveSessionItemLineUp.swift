import Foundation

/// Lines up a live session that is already a Library item (#6301): the listener opens the saved session's item, picks
/// the meeting's transcript, and its Margins move to where the transcript puts them. The running session's own Line Up
/// (`LiveSessionLineUpView` before Save) makes a new item; this moves the Margins of the item that exists.
///
/// - An item with a recording keeps its recording, takes the transcript as its timeline, and each Margin moves to its
///   new time.
/// - A text item (the session's notes, or an earlier transcript) takes the transcript as its text, and each Margin
///   moves onto its cue (`LiveSessionText.transcript`). A Margin added to the item after the session keeps its place
///   in proportion to the text.
///
/// No Margin is created or deleted: each keeps its id, words, recording, star, notes and shares; only its anchor and
/// rough percent change. Before anything is written, an `Undo` keeps every Margin's anchor, the item's text, status,
/// narration and transcript, each session's place and the record's transcript and placements, and the caller saves
/// it (`saveUndo`) inside the same transaction, so a line-up is never on the item without its Undo. Undo Line Up puts
/// them all back. Lining up again replaces the undo with the state before that line-up.
public enum LiveSessionItemLineUp {
    public typealias Repository = SessionRepository & StructuredDocumentRepository

    public enum Failure: Error, Equatable {
        case itemNotFound
        /// The item holds more than one session (an outside book, #1989) or a record without its Margin links.
        case notOneSession
        case nothingToUndo
    }

    // MARK: What is offered

    /// Whether the record's item offers Line Up: a session saved as its own item, with the links from its live
    /// Margins to the item's Margins. An outside book holds many sessions in one text and is left out.
    public static func offers(_ record: LiveSessionRecord) -> Bool {
        record.laterSessions == nil && !(record.savedMarginIds ?? [:]).isEmpty && record.firstTextStart == nil
    }

    /// The session to line up: the record's session with only the Margins still on the item (`activeMarginIds`, the
    /// `Interjection.sessionScopedId` of each of the item's active Margins, so another session's Margin with the same
    /// bare id never counts, #6435). A Margin deleted from the item is not lined up and not brought back.
    public static func session(of record: LiveSessionRecord, activeMarginIds: Set<String>) -> LiveSession {
        var session = record.session
        let links = record.savedMarginIds ?? [:]
        session.margins = session.margins.filter { margin in
            guard let saved = links[margin.id] else { return false }
            return activeMarginIds.contains(LiveSessionMarginPlacer.savedKey(itemId: record.itemId, savedId: saved))
        }
        return session
    }

    /// Whether the item plays a recording of the session (an imported file or a stream), rather than its text. A
    /// text item's own prepared narration is not a recording: lining it up changes its text.
    public static func hasRecording(_ item: Item) -> Bool {
        guard let media = item.media, media.url != nil else { return false }
        return media.sourceType == .nativeMediaFile || media.sourceType == .remoteStream
    }

    /// The transcript as the recording's timeline: one segment per cue, "Speaker: words".
    public static func timeline(for transcript: ImportedTranscript) -> TranscriptTimeline {
        let segments = transcript.cues.enumerated().map { index, cue in
            MediaTimelineSegment(
                id: "cue-\(index + 1)",
                startMs: cue.startMs,
                endMs: max(cue.endMs ?? cue.startMs + 1_000, cue.startMs + 1),
                text: cue.speaker.map { "\($0): \(cue.text)" } ?? cue.text
            )
        }
        return TranscriptTimeline(segments: segments, chapters: [], durationMs: transcript.durationMs)
    }

    // MARK: Undo

    /// What Undo Line Up puts back. Kept beside the record as `<item>.lineup-undo` (not `.json`, so
    /// `LiveSessionRecord.loadAll` never reads it as a record, in this build or an earlier one).
    public struct Undo: Codable, Equatable, Sendable {
        public struct MarginPlace: Codable, Equatable, Sendable {
            public var id: String
            public var sessionId: String
            public var anchor: Anchor
            public var roughPercent: Int
            public var anchorContextStatus: AnchorContextStatus?
        }

        public struct SessionPlace: Codable, Equatable, Sendable {
            public var id: String
            public var position: Position
        }

        public var itemId: String
        public var takenAt: Date
        /// The item's text before the line-up; nil for an item with a recording, whose text is not changed.
        public var itemText: String?
        /// A text item's prepared narration, dropped by the line-up because it reads the old text (nil when none).
        public var itemNarration: ItemMedia?
        /// The item's status, transcript id and finished mark before the line-up.
        public var itemStatus: String?
        public var itemTranscriptId: String?
        public var itemSourceCompletedAt: Date?
        /// A recording's transcript before the line-up, put back by Undo; nil when it had none (then the new
        /// transcript stays: it moves no Margin).
        public var itemTranscript: SourceTranscriptTimeline?
        public var transcript: ImportedTranscript?
        public var placed: [LiveSessionAlignment.Placed]
        public var margins: [MarginPlace]
        public var sessions: [SessionPlace]

        public static func url(itemId: String, in directory: URL) -> URL {
            LiveSessionRecord.url(itemId: itemId, in: directory).deletingPathExtension().appendingPathExtension("lineup-undo")
        }

        public func save(in directory: URL) throws {
            let target = Self.url(itemId: itemId, in: directory)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601withFractions
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(self).write(to: target, options: .atomic)
        }

        public static func load(itemId: String, from directory: URL) -> Undo? {
            guard let data = try? Data(contentsOf: url(itemId: itemId, in: directory)) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601withFractions
            return try? decoder.decode(Undo.self, from: data)
        }

        public static func remove(itemId: String, from directory: URL) {
            try? FileManager.default.removeItem(at: url(itemId: itemId, in: directory))
        }
    }

    // MARK: Line up

    public struct Applied: Sendable {
        /// The record with the new transcript and placements, for the caller to save.
        public var record: LiveSessionRecord
        /// What Undo Line Up puts back, for the caller to save before it saves `record`.
        public var undo: Undo
        /// How many of the session's Margins moved onto a new place.
        public var linedUp: Int
    }

    /// Moves the item's Margins to `placed` (from `TranscriptAlignment.align` on `session(of:activeMarginIds:)`).
    /// Runs in one store transaction when the store has them; `saveUndo` runs inside it before the first write, so a
    /// failed save writes nothing. The caller saves `record` after.
    public static func apply(
        transcript: ImportedTranscript,
        placed: [LiveSessionAlignment.Placed],
        record: LiveSessionRecord,
        repository: Repository,
        saveUndo: (Undo) throws -> Void = { _ in },
        now: @escaping () -> Date = Date.init
    ) throws -> Applied {
        guard offers(record) else { throw Failure.notOneSession }
        return try inTransaction(repository) {
            guard let item = try? repository.loadItem(id: record.itemId), item.deletedAt == nil else { throw Failure.itemNotFound }
            let hasMedia = hasRecording(item)
            let sessions = try repository.loadSessions(itemId: item.id)
            let margins = try sessions.flatMap { try repository.loadInterjections(sessionId: $0.id) }.filter { $0.status == "active" }
            let undo = Undo(
                itemId: item.id, takenAt: now(), itemText: hasMedia ? nil : (item.text ?? ""),
                itemNarration: hasMedia ? nil : item.media,
                itemStatus: item.status, itemTranscriptId: item.transcriptId, itemSourceCompletedAt: item.sourceCompletedAt,
                itemTranscript: hasMedia ? try repository.loadTranscriptTimeline(itemId: item.id) : nil,
                transcript: record.transcript, placed: record.placed,
                margins: margins.map {
                    Undo.MarginPlace(id: $0.id, sessionId: $0.sessionId, anchor: $0.anchor, roughPercent: $0.roughPercent,
                                     anchorContextStatus: $0.anchorContextStatus)
                },
                sessions: sessions.map { Undo.SessionPlace(id: $0.id, position: $0.position) }
            )
            try saveUndo(undo)
            let links = record.savedMarginIds ?? [:]
            var finalPlaced = placed
            var oldLength = 0
            var newLength = 0
            if !hasMedia {
                let built = LiveSessionText.transcript(transcript, placed: placed)
                finalPlaced = built.placed
                var changed = item
                oldLength = (item.text ?? "").count
                newLength = built.text.count
                changed.text = built.text
                // Narration prepared from the old text no longer reads it; it is prepared again from the new text.
                changed.media = nil
                if item.media?.sourceType == .generatedTTSPrerendered {
                    try PreparedNarrationFallback.markPreparedAudioForRepreparation(itemId: item.id, repository: repository)
                }
                if changed.status == "ready" || changed.status == "audio_ready" { changed.status = "needs_listening_map" }
                try repository.saveItem(changed)
            } else {
                // The recording takes the transcript as its timeline first, so each Margin is anchored against it.
                _ = try TranscriptTimelinePersister(repository: repository, publisher: nil)
                    .persist(itemId: item.id, timeline: timeline(for: transcript))
            }
            let byLive = Dictionary(finalPlaced.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Keyed by `Interjection.sessionScopedId`: a link names a Margin in the placer's session, and another
            // session of the item can hold a Margin with the same bare id (#6435).
            var targets: [String: Target] = [:]
            for (liveId, savedId) in links {
                guard let spot = byLive[liveId] else { continue }
                targets[LiveSessionMarginPlacer.savedKey(itemId: item.id, savedId: savedId)] = hasMedia ? .media(max(0, spot.offsetMs)) : .text(max(0, spot.charOffset ?? 0))
            }
            let linedUp = targets.count
            if !hasMedia {
                // A Margin added to the item after the session keeps its place in proportion to the text.
                for margin in margins where targets[margin.sessionScopedId] == nil {
                    targets[margin.sessionScopedId] = .text(proportional(margin.anchor.startChar, from: oldLength, to: newLength))
                }
            }
            try reanchor(margins, to: targets, itemId: item.id, repository: repository, now: now)
            try restorePlaces(
                sessions.map { session in
                    var position = session.position
                    if !hasMedia { position.charOffset = proportional(position.charOffset, from: oldLength, to: newLength) }
                    return Undo.SessionPlace(id: session.id, position: position)
                },
                repository: repository
            )
            try keepFinishedMark(item.sourceCompletedAt, itemId: item.id, repository: repository)
            var lined = record
            lined.transcript = transcript
            lined.placed = finalPlaced
            return Applied(record: lined, undo: undo, linedUp: linedUp)
        }
    }

    /// Puts back what `undo` kept: the item's text, every Margin's anchor and each session's place. A Margin added to a
    /// text item since the line-up keeps its place in proportion to the text. Returns the record as it was before.
    public static func undo(
        _ undo: Undo, record: LiveSessionRecord, repository: Repository, now: @escaping () -> Date = Date.init
    ) throws -> LiveSessionRecord {
        try inTransaction(repository) {
            guard var item = try? repository.loadItem(id: undo.itemId), item.deletedAt == nil else { throw Failure.itemNotFound }
            let sessions = try repository.loadSessions(itemId: item.id)
            let margins = try sessions.flatMap { try repository.loadInterjections(sessionId: $0.id) }
            // Keyed by `Interjection.sessionScopedId`: Margin ids are numbered per session, so two sessions of the item
            // can each hold `ij-001`, and each gets back only its own place (#6435).
            let kept = Dictionary(
                undo.margins.map { (Interjection.sessionScopedId(sessionId: $0.sessionId, id: $0.id), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            if let text = undo.itemText {
                let oldLength = (item.text ?? "").count
                item.text = text
                item.media = undo.itemNarration
                if let status = undo.itemStatus { item.status = status }
                try repository.saveItem(item)
                var added: [String: Target] = [:]
                for margin in margins where margin.status == "active" && kept[margin.sessionScopedId] == nil {
                    added[margin.sessionScopedId] = .text(proportional(margin.anchor.startChar, from: oldLength, to: text.count))
                }
                try reanchor(margins, to: added, itemId: item.id, repository: repository, now: now)
            }
            for var margin in margins {
                guard let place = kept[margin.sessionScopedId] else { continue }
                margin.anchor = place.anchor
                margin.roughPercent = place.roughPercent
                margin.anchorContextStatus = place.anchorContextStatus
                try repository.saveInterjection(margin)
            }
            if undo.itemText == nil, let earlier = undo.itemTranscript {
                try repository.saveTranscriptTimeline(earlier)
                var current = try repository.loadItem(id: undo.itemId)
                current.text = SessionEngine.normalizedSourceTranscriptTimeline(earlier.timeline).text
                current.transcriptId = undo.itemTranscriptId ?? earlier.id
                if let status = undo.itemStatus { current.status = status }
                try repository.saveItem(current)
            }
            try restorePlaces(undo.sessions, repository: repository)
            try keepFinishedMark(undo.itemSourceCompletedAt, itemId: undo.itemId, repository: repository)
            var restored = record
            restored.transcript = undo.transcript
            restored.placed = undo.placed
            return restored
        }
    }

    // MARK: Writing places

    enum Target: Equatable {
        case media(Int)
        case text(Int)
    }

    static func proportional(_ offset: Int, from oldLength: Int, to newLength: Int) -> Int {
        guard oldLength > 0, newLength > 0 else { return 0 }
        let clamped = min(max(0, offset), oldLength)
        return min(newLength - 1, Int((Double(clamped) / Double(oldLength) * Double(newLength)).rounded(.down)))
    }

    /// Gives each Margin in `targets` (keyed by `Interjection.sessionScopedId`) the anchor a new Margin at that place would get: the engine opens the Margin's
    /// own session at the place and builds a written capture there, which is cancelled. The anchor is the engine's
    /// (`buildAnchor`), so it matches a Margin taken while listening, on a recording with or without a transcript and on
    /// text. Each session is put back as it was; the caller then sets its place.
    static func reanchor(
        _ margins: [Interjection], to targets: [String: Target], itemId: String, repository: Repository, now: @escaping () -> Date
    ) throws {
        guard !targets.isEmpty else { return }
        let item = try repository.loadItem(id: itemId)
        let durationMs = item.media?.durationMs
        let textLength = item.text?.count ?? 0
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "live-session-line-up", displayName: "Live session line-up", capabilities: [:]),
            repository: repository,
            now: now
        )
        for var margin in margins {
            guard let target = targets[margin.sessionScopedId], let original = try repository.loadSession(id: margin.sessionId) else { continue }
            // The capture needs an open session at the place; a finished one is opened for it and put back whole after.
            var session = original
            session.status = "in_progress"
            session.phase = .itemPlayback
            session.completedAt = nil
            defer { try? repository.saveSession(original) }
            switch target {
            case .media(let ms):
                let time = durationMs.map { min(ms, max(0, $0 - 1)) } ?? ms
                session.position = Position(charOffset: 0, mediaTimeMs: time)
            case .text(let offset):
                session.position = Position(charOffset: min(max(0, offset), max(0, textLength - 1)))
            }
            try repository.saveSession(session)
            _ = try engine.inspectSession(sessionId: session.id)
            let capture = try engine.beginWrittenInterjection()
            _ = try? engine.cancelWrittenInterjection(captureId: capture.id)
            margin.anchor = capture.anchor
            margin.roughPercent = capture.roughPercent
            if margin.captureKind == .written || margin.audioPath == nil {
                // As `saveWrittenInterjection` sets it: a written Margin waits for no context job.
                margin.anchorContextStatus = capture.anchor.mediaTimeMs == nil
                    || !capture.anchor.anchorBefore.isEmpty || !capture.anchor.anchorAfter.isEmpty ? .ready : .unavailable
            } else {
                margin.anchorContextStatus = Interjection.contextStatus(for: capture.anchor)
            }
            try repository.saveInterjection(margin)
        }
    }

    /// Opening a session at a Margin's place can mark the item heard (`persistSession` at the listened percent): the
    /// item's finished mark is put back as it was.
    static func keepFinishedMark(_ mark: Date?, itemId: String, repository: Repository) throws {
        var item = try repository.loadItem(id: itemId)
        guard item.sourceCompletedAt != mark else { return }
        item.sourceCompletedAt = mark
        try repository.saveItem(item)
    }

    static func restorePlaces(_ places: [Undo.SessionPlace], repository: Repository) throws {
        for place in places {
            guard var session = try repository.loadSession(id: place.id) else { continue }
            session.position = place.position
            try repository.saveSession(session)
        }
    }

    private static func inTransaction<T>(_ repository: Repository, _ body: () throws -> T) throws -> T {
        if let store = repository as? any SessionRepositoryTransaction {
            return try store.withSessionTransaction(body)
        }
        return try body()
    }
}

/// The words on one row of the Line Up screen (#6301 Design), for the running session's Line Up and the item's: the
/// new place large, the old estimate beside it, then the match in words with its score, and the matched words with
/// their speaker. A place that is not a used transcript match keeps "about".
public struct LiveSessionLineUpRow: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The transcript match placed it.
        case matched
        /// A match was found but disagreed with the other evidence, so it was not used.
        case setAside
        /// The listener set the place during the session, and it is kept.
        case listenerSet
        /// No match: the place is the estimate (or the listener's own), shifted by the nudge.
        case notFound
    }

    public var place: String
    /// "from about 12:31", when a used match moved the Margin off its estimate.
    public var from: String?
    public var state: State
    public var stateLine: String
    /// "Priya Shah: so who owns the March date", the matched words with their speaker.
    public var said: String?

    public init(_ placed: LiveSessionAlignment.Placed) {
        let clock = LiveSessionPositionMap.clock(placed.offsetMs)
        let score = placed.matchScore.map { " · \(Int(($0 * 100).rounded()))%" } ?? ""
        if placed.source == .transcriptMatch {
            state = .matched
            place = clock
            if let estimate = placed.estimateMs, estimate != placed.offsetMs {
                from = "from about \(LiveSessionPositionMap.clock(estimate))"
            }
            stateLine = "Matched" + score
        } else if placed.source == .listener {
            state = .listenerSet
            place = clock
            stateLine = "Where you set it" + (placed.matchMs == nil ? "" : " · the transcript disagrees")
        } else if let matchMs = placed.matchMs {
            state = .setAside
            place = "about \(clock)"
            stateLine = "Found at \(LiveSessionPositionMap.clock(matchMs))\(score), not used: it disagrees with the other evidence"
        } else {
            state = .notFound
            place = "about \(clock)"
            stateLine = "Not in the transcript · stays approximate"
        }
        let words = placed.matchText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        said = words.isEmpty ? nil : (placed.matchSpeaker.map { "\($0): " } ?? "") + words
    }
}
