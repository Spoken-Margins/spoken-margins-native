import Foundation
import SessionKit
import SessionKitPersistence

/// Where the listener is in an item: the sessions the iPhone app reads and writes, so a place, a percentage and
/// "finished" mean the same on both. The player calls `listening.place` before it starts and `listening.save` while
/// it plays; neither moves any audio.
enum ListeningHandlers {
    struct ItemID: Decodable { let itemId: String }
    struct Place: Encodable {
        var sessionId: String?
        /// Set for a recording.
        var mediaTimeMs: Int?
        /// Set for text read aloud: UTF-16, in the item's own text.
        var charStart: Int?
        var percent = 0
        var speed: Double?
        var finished = false
    }
    struct Save: Decodable {
        let itemId: String
        var sessionId: String?
        var mediaTimeMs: Int?
        var charStart: Int?
        /// The player's measure of the recording's length.
        var durationMs: Int?
        var speed: Double?
        /// The source played to its end.
        var ended: Bool?
    }
    struct History: Encodable {
        let id: String
        let createdAt: Date?, updatedAt: Date?
        let percent: Int, finished: Bool, mediaTimeMs: Int?, marginCount: Int
        /// Set for a text session: UTF-16.
        var charStart: Int?
    }

    static let table: [String: CoreHandler] = [
        "listening.place": method { (input: ItemID) in try place(itemId: input.itemId, store: CoreContext.current().store) },
        "listening.save": method { (input: Save) in
            let store = try CoreContext.current().store
            return try ItemWrites.lock.withLock { try save(input, store: store, now: Date()) }
        },
        "listening.sessions": method { (input: ItemID) in
            let store = try CoreContext.current().store
            let margins = try store.activeInterjectionCountsBySession()
            let item = try store.loadItem(id: input.itemId)
            let offsets = targetType(of: item) == .itemTextTTS ? LibraryTextOffsets(item.text ?? "") : nil
            return try store.loadSessions(itemId: input.itemId).map {
                History(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt, percent: $0.completionPercent,
                        finished: $0.status == "finished", mediaTimeMs: $0.position.mediaTimeMs, marginCount: margins[$0.id] ?? 0,
                        charStart: offsets?.utf16($0.position.charOffset))
            }
        },
    ]

    private static func targetType(of item: Item) -> TargetType {
        if item.mediaType == TargetType.transcriptBackedMedia.rawValue || item.media?.url != nil { return .transcriptBackedMedia }
        if item.mediaType == TargetType.browserOwnedMedia.rawValue { return .browserOwnedMedia }
        return .itemTextTTS
    }

    /// What Continue does on this item (`SessionContinuation`, `ItemFinishedRule`): the saved place, or the beginning
    /// when there is none or the last listen reached its end.
    static func place(itemId: String, store: SQLiteSessionStore) throws -> Place {
        let item = try store.loadItem(id: itemId)
        let sessions = try store.loadSessions(itemId: itemId)
        var place = Place(finished: ItemFinishedRule.isFinished(item, sessions: sessions))
        let isText = targetType(of: item) == .itemTextTTS
        let last = SessionContinuation.preferredContinuationSession(
            in: ItemFinishedRule.continuationSessions(item, sessions: sessions))
        place.speed = (last ?? sessions.first)?.playbackRate
        guard let last, SessionContinuation.continueResumes(last) else {
            if isText { place.charStart = 0 } else { place.mediaTimeMs = 0 }
            return place
        }
        place.sessionId = last.id
        place.percent = last.completionPercent
        if isText {
            place.charStart = LibraryTextOffsets(item.text ?? "").utf16(last.position.charOffset)
        } else {
            place.mediaTimeMs = last.position.mediaTimeMs ?? 0
        }
        return place
    }

    static func save(_ input: Save, store: SQLiteSessionStore, now: Date) throws -> Place {
        var item = try store.loadItem(id: input.itemId)
        let type = targetType(of: item)
        var session: Session
        if let id = input.sessionId, let known = try store.loadSession(id: id), known.itemId == item.id {
            session = known
        } else if let open = SessionContinuation.preferredContinuationSession(
            in: ItemFinishedRule.continuationSessions(item, sessions: try store.loadSessions(itemId: item.id))),
                  SessionContinuation.continueResumes(open) {
            session = open
        } else {
            let text = type == .itemTextTTS
            session = Session(
                id: "session-\(item.id)-\(UUID().uuidString.lowercased())", itemId: item.id, createdAt: now, updatedAt: now,
                status: "in_progress", phase: .itemPlayback, currentTargetType: type,
                currentTargetId: text ? item.id : item.media?.nativeMediaId ?? item.media?.url ?? item.id,
                position: text ? Position(charOffset: 0) : Position(charOffset: 0, mediaTimeMs: 0),
                completionPercent: 0, playbackRate: 1)
        }
        let ended = input.ended == true
        if let speed = input.speed { session.playbackRate = speed }
        var measured = true
        var place = Place(sessionId: session.id)

        if type == .itemTextTTS {
            let offsets = LibraryTextOffsets(item.text ?? "")
            if let start = input.charStart {
                session.position.charOffset = offsets.character(utf16: start)
                session.completionPercent = percent(session.position.charOffset, of: offsets.characterCount)
            }
            if ended { session.position.charOffset = offsets.characterCount }
            place.charStart = offsets.utf16(session.position.charOffset)
        } else {
            let duration = input.durationMs.flatMap { $0 > 0 ? $0 : nil } ?? item.media?.durationMs.flatMap { $0 > 0 ? $0 : nil }
            if let time = input.mediaTimeMs {
                let time = max(0, duration.map { min(time, $0) } ?? time)
                session.position.mediaTimeMs = time
                if let timeline = try store.loadTranscriptTimeline(itemId: item.id)?.timeline, !timeline.segments.isEmpty {
                    let resolved = MediaTimelineAnchorResolver.resolve(
                        mediaTimeMs: time, timeline: timeline, playbackRateObserved: session.playbackRate)
                    session.position.charOffset = resolved.startChar
                    session.position.segmentIndex = timeline.segments.firstIndex { $0.id == resolved.transcriptSegmentId }
                    session.position.chapterId = resolved.chapterId
                }
                // A percent of an unknown length is no measure: an unknown length once read any seek as 100% (#293).
                if let duration { session.completionPercent = percent(time, of: duration) } else { measured = false }
            }
            if ended, let duration { session.position.mediaTimeMs = duration }
            place.mediaTimeMs = session.position.mediaTimeMs
            // A feed that gave no length learns it from the player, as the iPhone does.
            if let duration, var media = item.media, (media.durationMs ?? 0) <= 0 {
                media.durationMs = duration
                item.media = media
                try store.saveItem(item)
            }
        }

        if ended {
            session.completionPercent = 100
            session.status = "finished"
            session.phase = .finished
            session.completedAt = session.completedAt ?? now
        } else {
            session.status = "in_progress"
            session.phase = .itemPlayback
        }
        session.updatedAt = now
        try store.saveSession(session)

        if session.completionPercent >= ItemFinishedRule.listenedPercent, measured, item.sourceCompletedAt == nil,
           !ItemFinishedRule.countedSessions(item, sessions: [session]).isEmpty {
            item.sourceCompletedAt = now
            try store.saveItem(item)
        }
        if var download = try store.loadPodcastDownload(itemId: item.id) {
            download.lastPlayedAt = now
            try store.savePodcastDownload(download)
        }
        place.percent = session.completionPercent
        place.speed = session.playbackRate
        place.finished = item.sourceCompletedAt != nil || session.completionPercent >= ItemFinishedRule.listenedPercent
        return place
    }

    private static func percent(_ part: Int, of whole: Int) -> Int {
        guard whole > 0 else { return 0 }
        return max(0, min(100, Int(Double(part) / Double(whole) * 100)))
    }
}
