import Foundation

/// What a saved live session keeps beside its Library item (#2481): the session, the transcript if one was
/// imported, and every Margin's position evidence. Plain fields in a JSON file next to the database; nothing
/// in the database changes.
public struct LiveSessionRecord: Codable, Equatable, Sendable {
    public var itemId: String
    public var session: LiveSession
    public var transcript: ImportedTranscript?
    public var placed: [LiveSessionAlignment.Placed]
    /// Each live Margin's id → the id of the Library Margin it was saved as, so the export follows the item's
    /// Margins as they are now (#2485 audit). Nil in a record saved before the link was kept.
    public var savedMarginIds: [String: String]?
    /// An outside book's later sessions (#1989), each appended after the one before. The first session stays in the
    /// top-level fields above, so a previous build still reads the file as one session and ignores this key. Nil for
    /// a session saved as its own item.
    public var laterSessions: [LaterSession]?
    /// Where the first session's block begins in an outside book's text (#1989), when it isn't the start: a book whose
    /// record was lost keeps its earlier text, and Resume must cut only this session's block. Nil means 0.
    public var firstTextStart: Int?

    /// One later session of an outside book: the same fields as the top level, plus where its block starts in the
    /// book's text, so Resume can take exactly that block back off (`OutsideBookAppend.takeOff`).
    public struct LaterSession: Codable, Equatable, Sendable {
        public var session: LiveSession
        public var placed: [LiveSessionAlignment.Placed]
        public var savedMarginIds: [String: String]?
        /// The character offset in the book's text where this session's block begins.
        public var textStart: Int

        public init(session: LiveSession, placed: [LiveSessionAlignment.Placed], savedMarginIds: [String: String]?, textStart: Int) {
            self.session = session
            self.placed = placed
            self.savedMarginIds = savedMarginIds
            self.textStart = textStart
        }
    }

    public init(
        itemId: String, session: LiveSession, transcript: ImportedTranscript?, placed: [LiveSessionAlignment.Placed],
        savedMarginIds: [String: String]? = nil
    ) {
        self.itemId = itemId
        self.session = session
        self.transcript = transcript
        self.placed = placed
        self.savedMarginIds = savedMarginIds
    }

    public static func remove(itemId: String, from directory: URL) {
        try? FileManager.default.removeItem(at: url(itemId: itemId, in: directory))
    }

    /// One of the item's Margins as it is now.
    public struct CurrentMargin: Equatable, Sendable {
        public var id: String
        public var text: String
        /// Where it sits in the recording, for an audio item.
        public var mediaTimeMs: Int?
        public var createdAt: Date
        /// The Margin's session. A record's links name only Margins in the item's live-session session
        /// (`LiveSessionMarginPlacer.placed`), so a Margin of another session that shares a bare id is never taken
        /// for the linked one (#6435). Nil means unknown and matches by id alone.
        public var sessionId: String?

        public init(id: String, text: String, mediaTimeMs: Int?, createdAt: Date, sessionId: String? = nil) {
            self.id = id
            self.text = text
            self.mediaTimeMs = mediaTimeMs
            self.createdAt = createdAt
            self.sessionId = sessionId
        }

        /// An active Margin of the item; nil for one that was deleted, and for a moved Margin with no place on the item
        /// (#4233): there is no place in the recording to line it up at, and `0` would be a made-up one.
        public init?(_ margin: Interjection) {
            guard margin.status == "active", margin.hasPlace else { return nil }
            let text = [margin.cleanedTranscript, margin.transcript, margin.displayText]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            self.init(
                id: margin.id, text: text ?? "", mediaTimeMs: margin.anchor.mediaTimeMs, createdAt: margin.createdAt,
                sessionId: margin.sessionId)
        }
    }

    /// The record as the item's Margins are now (#2485 audit): a Margin deleted from the item is left out, an
    /// edited one says what it says now, and one added after the session (a spoken Margin while replaying the
    /// recording) is added after the session's own. Nil for a record without the id links, so the caller uses
    /// the ordinary export instead of a stale one.
    public func current(_ margins: [CurrentMargin]) -> LiveSessionRecord? {
        guard let savedMarginIds else { return nil }
        let placerSession = LiveSessionMarginPlacer.sessionId(itemId: itemId)
        func isPlaced(_ margin: CurrentMargin) -> Bool { margin.sessionId == nil || margin.sessionId == placerSession }
        let byId = Dictionary(margins.filter(isPlaced).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = self
        (result.session, result.placed) = Self.currentPart(session, placed, links: savedMarginIds, byId: byId)
        var linked = Set(savedMarginIds.values)
        // An outside book's later sessions follow the item's Margins the same way (#1989). A Margin added to the book
        // some other way is added after the last session.
        if let later = laterSessions {
            result.laterSessions = later.map { part in
                var part = part
                if let links = part.savedMarginIds {
                    (part.session, part.placed) = Self.currentPart(part.session, part.placed, links: links, byId: byId)
                    linked.formUnion(links.values)
                }
                return part
            }
            for added in margins where !(isPlaced(added) && linked.contains(added.id)) {
                let text = added.text.isEmpty ? "Spoken Margin, no words yet" : added.text
                var placed = LiveSessionAlignment.Placed(id: added.id, text: text, offsetMs: added.mediaTimeMs ?? 0)
                placed.estimateMs = nil
                placed.addedLater = true
                guard var last = result.laterSessions?.popLast() else { break }
                last.session.margins.append(LiveSessionMargin(id: added.id, text: text, markedAt: added.createdAt))
                last.placed.append(placed)
                result.laterSessions?.append(last)
            }
            return result
        }
        for added in margins where !(isPlaced(added) && linked.contains(added.id)) {
            let text = added.text.isEmpty ? "Spoken Margin, no words yet" : added.text
            result.session.margins.append(LiveSessionMargin(id: added.id, text: text, markedAt: added.createdAt))
            var placed = LiveSessionAlignment.Placed(id: added.id, text: text, offsetMs: added.mediaTimeMs ?? 0)
            placed.estimateMs = nil
            placed.addedLater = true
            placed.listenerMs = added.mediaTimeMs
            placed.source = .listener
            result.placed.append(placed)
        }
        return result
    }

    private static func currentPart(
        _ session: LiveSession, _ placed: [LiveSessionAlignment.Placed], links: [String: String], byId: [String: CurrentMargin]
    ) -> (LiveSession, [LiveSessionAlignment.Placed]) {
        var session = session
        session.margins = session.margins.compactMap { margin in
            guard let savedId = links[margin.id], let now = byId[savedId] else { return nil }
            var margin = margin
            if !now.text.isEmpty { margin.text = now.text }
            return margin
        }
        let kept = Set(session.margins.map(\.id))
        let placed = placed.filter { kept.contains($0.id) }.map { placed in
            var placed = placed
            if let text = session.margins.first(where: { $0.id == placed.id })?.savedText { placed.text = text }
            return placed
        }
        return (session, placed)
    }

    public static func url(itemId: String, in directory: URL) -> URL {
        let safe = itemId.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return directory.appending(path: "LiveSessions", directoryHint: .isDirectory).appending(path: String(safe) + ".json")
    }

    public func save(in directory: URL) throws {
        let target = Self.url(itemId: itemId, in: directory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded().write(to: target, options: .atomic)
    }

    /// The record file's contents.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601withFractions
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public init(data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601withFractions
        self = try decoder.decode(LiveSessionRecord.self, from: data)
    }

    /// Every saved session's record under `directory` (the folder `save(in:)` writes to). A file that doesn't read is
    /// skipped and left alone.
    public static func loadAll(from directory: URL) -> [LiveSessionRecord] {
        let folder = directory.appending(path: "LiveSessions", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601withFractions
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? decoder.decode(LiveSessionRecord.self, from: $0) }
    }

    public static func load(itemId: String, from directory: URL) -> LiveSessionRecord? {
        guard let data = try? Data(contentsOf: url(itemId: itemId, in: directory)) else { return nil }
        return try? LiveSessionRecord(data: data)
    }
}

/// The live session as Markdown (#2481), the session's main export: a header (title, kind, date, start and
/// end positions), one section per Margin with every position the evidence gives and the matched transcript
/// line quoted, and optionally the transcript as an appendix.
public enum LiveSessionMarkdown {
    public static func render(_ record: LiveSessionRecord, includeTranscript: Bool = true, timeZone: TimeZone = .current) -> String {
        if record.session.bookItemId != nil || record.laterSessions != nil { return renderBook(record, timeZone: timeZone) }
        let session = record.session
        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines: [String] = ["# " + (title.isEmpty ? session.kind.sessionTitle : title), ""]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        lines.append("- Kind: \(session.kind.label)")
        if let about = session.sessionDescription, !about.isEmpty { lines.append("- About: \(about)") }
        var when = "- Date: \(formatter.string(from: session.statedStartedAt ?? session.startedAt))"
        if let end = session.endedAt {
            formatter.dateFormat = "HH:mm"
            when += " to \(formatter.string(from: end))"
            if let tapped = session.endTappedAt { when += ", told us at \(formatter.string(from: tapped))" }
        }
        lines.append(when)
        if LiveSessionAutoEnd.endedAutomatically(session) { lines.append("- Ended: automatically") }
        if let start = session.startPositionMs { lines.append("- Source clock at start: \(LiveSessionPositionMap.clock(start))") }
        if let end = session.endPositionMs { lines.append("- Ended at: \(LiveSessionPositionMap.clock(end))") }
        if let bracket = session.bracket { lines.append("- Where: \(bracket)") }
        // Evidence that disagrees is said, never settled silently (#2707).
        for conflict in LiveSessionPlaceMap.conflicts(in: session) { lines.append("- Check: " + conflict.description(timeZone: timeZone)) }
        if let check = LiveSessionPlaceMap.clockCheck(for: session) { lines.append("- Check: " + check.note) }
        lines.append("- Margins: \(session.margins.count)")

        let placedById = Dictionary(record.placed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The session's Margins in the order they were taken, then any added afterwards in recording order.
        let ordered = session.margins.sorted {
            let (lhs, rhs) = (placedById[$0.id]?.addedLater == true, placedById[$1.id]?.addedLater == true)
            if lhs != rhs { return rhs }
            return lhs ? (placedById[$0.id]?.offsetMs ?? 0) < (placedById[$1.id]?.offsetMs ?? 0) : $0.markedAt < $1.markedAt
        }
        for (number, margin) in ordered.enumerated() {
            let placed = placedById[margin.id]
            let exact = placed?.source == .transcriptMatch || placed?.addedLater == true
            // A session placed by page, percent or chapter is headed by that place and never by a time (#2707): the
            // session offset in `placed` is how far into the session the Margin was, not where in the source.
            let located = session.usesPlaces && !exact ? LiveSessionPlaceMap.located(margin, in: session) : nil
            let heading: String
            if session.usesPlaces && !exact {
                heading = located?.sentenceLabel ?? "Margin"
            } else {
                let at = placed.map { LiveSessionPositionMap.clock($0.offsetMs) }
                    ?? LiveSessionPositionMap.position(of: margin, in: session).map(\.label)
                heading = at.map { exact ? $0 : "About \($0)" } ?? "Margin"
            }
            lines += ["", "## \(number + 1). " + heading]
            lines += ["", margin.isBlindMark && margin.text.trimmingCharacters(in: .whitespaces).isEmpty ? "_Mark, no words._" : margin.savedText]
            if let place = margin.place, located?.basis != .said {
                lines += ["", "Where: \(place.label)."]
            } else if margin.place == nil, let note = margin.whereNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                lines += ["", "Where: \(note) or so."]
            }
            if let photo = margin.validPhoto {
                lines += ["", "Photo: \(photo.path) (\(margin.photoAltText ?? "Photo of the page"); stays on this phone)"]
            }
            lines += ["", "Position: " + evidence(margin: margin, placed: placed, session: session)]
            if let text = placed?.matchText {
                let speaker = placed?.matchSpeaker.map { "\($0): " } ?? ""
                lines += ["", "> " + speaker + text]
            }
        }
        if includeTranscript, let transcript = record.transcript, !transcript.cues.isEmpty {
            lines += ["", "## Appendix: transcript", ""]
            for cue in transcript.cues {
                let speaker = cue.speaker.map { "**\($0):** " } ?? ""
                lines.append("[\(LiveSessionPositionMap.clock(cue.startMs))] " + speaker + cue.text)
                lines.append("")
            }
            if lines.last == "" { lines.removeLast() }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// An outside book (#1989): one "## Tue 1 Dec · 41:20 → 1:31:40" section per session, oldest first, each Margin
    /// headed by where it was ("about 52:30", "page 118"), never a position the listener didn't give.
    static func renderBook(_ record: LiveSessionRecord, timeZone: TimeZone) -> String {
        let parts = OutsideBookAppend.parts(of: record)
        let first = record.session
        let title = first.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines: [String] = ["# " + (title.isEmpty ? first.kind.sessionTitle : title), ""]
        lines.append("- Kind: \(first.kind.label)")
        lines.append("- Sessions: \(parts.count)")
        lines.append("- Margins: \(parts.reduce(0) { $0 + $1.session.margins.count })")
        for part in parts {
            let session = part.session
            var heading = OutsideBookWords.day(session.statedStartedAt ?? session.startedAt, timeZone: timeZone)
            if let range = OutsideBookWords.range(of: session, joiner: " → ") { heading += " · " + range }
            lines += ["", "## " + heading]
            if session.margins.isEmpty { lines += ["", "_No Margins._"] }
            let placedById = Dictionary(part.placed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for margin in session.margins.sorted(by: { $0.markedAt < $1.markedAt }) {
                let words = margin.isBlindMark && margin.text.trimmingCharacters(in: .whitespaces).isEmpty ? "_Mark, no words._" : margin.savedText
                let place = placedById[margin.id]?.addedLater == true ? "Added later" : OutsideBookPlaces.label(for: margin, in: session)
                lines += ["", (place.map { "**\($0.prefix(1).uppercased() + $0.dropFirst()).** " } ?? "") + words]
                if let photo = margin.validPhoto {
                    lines += ["", "Photo: \(photo.path) (\(margin.photoAltText ?? "Photo of the page"); stays on this phone)"]
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "Transcript match 90% at 1:24:02 · you set 1:23:30 · estimate about 1:23:10", best evidence first.
    public static func evidence(margin: LiveSessionMargin, placed: LiveSessionAlignment.Placed?, session: LiveSession) -> String {
        if placed?.addedLater == true {
            return "Added after the session" + (placed?.listenerMs.map { ", at \(LiveSessionPositionMap.clock($0)) in the recording" } ?? "")
        }
        var parts: [String] = []
        if session.usesPlaces, placed?.matchMs == nil {
            // Placed by page, percent or chapter: say what the listener said and what is worked out, in their unit.
            if let place = margin.place { parts.append("you said \(place.label)") }
            if let estimate = LiveSessionPlaceMap.located(margin, in: session), estimate.basis == .estimate {
                parts.append("estimate \(estimate.label)")
            }
            parts.append("\(LiveSessionPositionMap.clock(margin.sessionOffsetMs)) into the session")
            let joined = parts.joined(separator: " · ")
            return joined.prefix(1).uppercased() + joined.dropFirst()
        }
        if let matchMs = placed?.matchMs {
            let score = placed?.matchScore.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
            // A match that disagreed with the other evidence is still shown, marked as not used (#2485 audit).
            let unused = placed?.source == .transcriptMatch ? "" : ", not used: it disagrees with the other evidence"
            parts.append("Transcript match\(score) at \(LiveSessionPositionMap.clock(matchMs))\(unused)")
        }
        if let listener = placed?.listenerMs ?? margin.listenerPositionMs {
            parts.append("you set \(LiveSessionPositionMap.clock(listener))")
        }
        if let estimate = placed?.estimateMs {
            parts.append("estimate about \(LiveSessionPositionMap.clock(estimate))")
        } else if let position = LiveSessionPositionMap.position(at: margin.markedAt, in: session) {
            parts.append("estimate \(position.label)")
        }
        parts.append("\(LiveSessionPositionMap.clock(margin.sessionOffsetMs)) into the session")
        let joined = parts.joined(separator: " · ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }
}
