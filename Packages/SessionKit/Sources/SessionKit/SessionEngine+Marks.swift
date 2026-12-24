import Foundation

/// Why a mark was not saved.
public enum MarkRefusal: Error, Equatable {
    /// Nothing is open, or a Margin is being recorded or written.
    case unavailable
}

/// What a mark's lines and marked line were chosen from. Lets a reader of the store work off the main thread.
public struct MarkLineSource: Sendable {
    public var segments: [MediaTimelineSegment]?
    public var text: String?

    public init(segments: [MediaTimelineSegment]? = nil, text: String? = nil) {
        self.segments = segments
        self.text = text
    }
}

extension SessionEngine {
    /// Two taps closer than this are one mark: a double tap, or one press delivered twice.
    static let markRepeatWindow: TimeInterval = 1

    /// Saves the place playing now and changes nothing else: no pause, no seek, no session write, no published
    /// status. Returns the mark, which is the last one when this tap repeats it.
    @discardableResult
    public func markPlace(stance: MarkStance? = nil, atMediaTimeMs place: Int? = nil) throws -> Interjection {
        guard let session = currentSession, pendingWrittenInterjection == nil,
              session.phase != .recordingInterjection,
              !ListenBackItem.isListenBack(itemId: session.itemId) else {
            throw MarkRefusal.unavailable
        }
        let time = now()
        if let last = lastMark, last.sessionId == session.id, time.timeIntervalSince(last.createdAt) < Self.markRepeatWindow,
           var stored = try loadInterjection(last.id, inSession: last.sessionId), stored.isUnansweredMark {
            if let stance, stored.mark?.stance != stance {
                try setMarkStance(stance, id: stored.id, sessionId: stored.sessionId)
                stored.mark?.stance = stance
            }
            return stored
        }
        let target = currentInterjectionTarget(for: session)
        var anchor = buildAnchor(for: session, targetType: target.type, targetId: target.id)
        if anchor.mediaTimeMs != nil, let place { anchor.mediaTimeMs = place }
        var mark = Interjection(
            id: "ij-mark-\(UUID().uuidString)",
            itemId: session.itemId,
            sessionId: session.id,
            targetType: target.type,
            targetId: target.id,
            createdAt: time,
            roughPercent: interjectionPercent(for: session, targetType: target.type, targetId: target.id, anchor: anchor),
            anchor: anchor,
            audioPath: nil,
            audioStatus: "discarded",
            transcriptionStatus: "transcribed",
            transcript: nil,
            cleanedTranscript: nil,
            displayText: nil,
            status: Interjection.markStatus,
            anchorContextStatus: anchor.mediaTimeMs == nil ? .ready : Interjection.contextStatus(for: anchor),
            captureKind: .written,
            mark: MarginMark(stance: stance, tappedAtMs: anchor.mediaTimeMs,
                             tappedAtChar: anchor.mediaTimeMs == nil ? anchor.startChar : nil)
        )
        // An item read from its own text has its words in hand. Audio gets them later, off the main thread.
        if anchor.mediaTimeMs == nil, target.type == .item, let text = currentItem?.text, !text.isEmpty {
            mark.fillMarkLines(from: MarkLineSource(text: text), delayMs: markDelayMs)
        }
        try repository.saveInterjection(mark)
        keepHeardWords(for: mark)
        lastMark = mark
        return mark
    }

    /// Where a Margin of the open item sits on the recording; nil for one of another item.
    public func placeOfMargin(id: String, sessionId: String) -> Int? {
        guard let margin = try? loadInterjection(id, inSession: sessionId), margin.itemId == currentSession?.itemId else { return nil }
        return margin.anchor.mediaTimeMs
    }

    /// A stream can't be cut after the fact, so the player is asked to keep the audio around this place (#6854).
    func keepHeardWords(for interjection: Interjection) {
        guard interjection.targetType == .item, let anchorMs = interjection.anchor.mediaTimeMs else { return }
        _ = audio.captureHeardAudio(PostResumeAudioSampleRequest(
            interjectionId: interjection.id, sessionId: interjection.sessionId, itemId: interjection.itemId,
            anchorMediaTimeMs: anchorMs, targetDurationMs: 60_000))
    }

    /// The marks of one item still unanswered, for the player's lists.
    public func unansweredMarks(sessionId: String) throws -> [Interjection] {
        try repository.loadInterjections(sessionId: sessionId).filter(\.isUnansweredMark)
    }

    public func setMarkStance(_ stance: MarkStance?, id: String, sessionId: String) throws {
        try updateInterjection(id, sessionId: sessionId) { interjection in
            // A tapped point's words are its stance, so they follow it until the listener says more.
            if interjection.isOpenPoint, let stance {
                interjection.transcript = stance.title
                interjection.displayText = stance.title
            }
            interjection.mark?.stance = stance
        }
    }

    /// A choice tapped on an AI's point while its card showed: the answer just saved also keeps the stance and the
    /// source's words, as a mark does.
    public func keepPoint(_ stance: MarkStance, quote: String, id: String, sessionId: String) throws {
        try updateInterjection(id, sessionId: sessionId) { interjection in
            interjection.mark = Self.pointMark(
                stance, quote: quote, startChar: interjection.anchor.startChar, mediaTimeMs: interjection.anchor.mediaTimeMs)
        }
    }

    static func pointMark(_ stance: MarkStance, quote: String, startChar: Int, mediaTimeMs: Int?) -> MarginMark {
        var mark = MarginMark(stance: stance, tappedAtMs: mediaTimeMs, tappedAtChar: mediaTimeMs == nil ? startChar : nil)
        if !quote.isEmpty {
            mark.lines = [MarkLine(text: quote, startMs: mediaTimeMs, startChar: mediaTimeMs == nil ? startChar : nil)]
            mark.markedLine = 0
            mark.listenerChoseLine = true
        }
        return mark
    }

    /// A choice tapped on an AI's point without listening: the listener's own Margin at the point's place, linked to it.
    /// Nothing plays or moves. An item never opened gets a session to hold it.
    @discardableResult
    public func savePointAnswer(
        itemId: String, replyTo: MarginReplyLink, stance: MarkStance, quote: String,
        startChar: Int?, mediaTimeMs: Int?, durationMs: Int?
    ) throws -> Interjection {
        guard replyTo.namesAStop else { throw SessionKitError.invalidCommandForState("savePointAnswer") }
        let item = try repository.loadItem(id: itemId)
        let time = now()
        let session: Session
        if let current = currentSession, current.itemId == itemId {
            session = current
        } else if let latest = StoredSessionMargin.targetSession(
            in: try (repository as? any StructuredDocumentRepository)?.loadSessions(itemId: itemId) ?? []) {
            session = latest
        } else {
            let type = Self.targetType(of: item)
            session = Session(
                id: nextSessionId(itemId: itemId), itemId: itemId, createdAt: time, updatedAt: time, status: "in_progress",
                phase: .itemPlayback, currentTargetType: type, currentTargetId: Self.targetId(of: item, targetType: type),
                position: Position(charOffset: 0, chapterId: nil), completionPercent: 0, playbackRate: 1)
            try repository.saveSession(session)
        }
        let length = item.text?.count ?? 0
        let percent: Int
        if let mediaTimeMs, let durationMs, durationMs > 0 {
            percent = mediaTimeMs * 100 / durationMs
        } else if let startChar, length > 0 {
            percent = startChar * 100 / length
        } else {
            percent = 0
        }
        let answer = Interjection(
            id: "ij-point-\(UUID().uuidString)",
            itemId: itemId,
            sessionId: session.id,
            targetType: .item,
            targetId: itemId,
            createdAt: time,
            roughPercent: min(100, max(0, percent)),
            anchor: Anchor(
                anchorType: mediaTimeMs == nil ? .text : .media, startChar: startChar ?? 0, endChar: startChar ?? 0,
                anchorBefore: "", anchorAfter: "", mediaTimeMs: mediaTimeMs),
            audioPath: nil,
            audioStatus: "discarded",
            transcriptionStatus: "transcribed",
            transcript: stance.title,
            cleanedTranscript: nil,
            displayText: stance.title,
            status: "active",
            anchorContextStatus: .ready,
            captureKind: .written,
            replyTo: replyTo,
            mark: Self.pointMark(stance, quote: quote, startChar: startChar ?? 0, mediaTimeMs: mediaTimeMs)
        )
        try repository.saveInterjection(answer)
        return answer
    }

    /// Fills the passage of a mark from words read off the main thread. A line the listener chose stays chosen.
    public func fillMarkLines(id: String, sessionId: String, from source: MarkLineSource, delayMs: Int = MarkPassage.defaultDelayMs) throws {
        try updateInterjection(id, sessionId: sessionId) { interjection in
            interjection.fillMarkLines(from: source, delayMs: delayMs)
        }
    }

    /// The listener tapped the line they meant. The Margin's place moves to it. Returns how long after that line
    /// ended the tap came, which teaches the next guess.
    @discardableResult
    public func chooseMarkLine(_ index: Int, id: String, sessionId: String) throws -> Int? {
        var delay: Int?
        try updateInterjection(id, sessionId: sessionId) { interjection in
            guard let lines = interjection.mark?.lines, lines.indices.contains(index) else { return }
            interjection.mark?.listenerChoseLine = true
            interjection.moveMark(to: index)
            if let tapped = interjection.mark?.tappedAtMs, let end = lines[index].endMs, tapped >= end {
                delay = tapped - end
            }
        }
        return delay
    }

    /// "Don't ask about this one". The mark stays where it is.
    public func leaveMark(id: String, sessionId: String) throws {
        let time = now()
        try updateInterjection(id, sessionId: sessionId) { $0.mark?.leftAt = time }
    }

    /// The listener wrote what they meant: the same record becomes an ordinary Margin.
    public func answerMark(id: String, sessionId: String, text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SessionKitError.invalidCommandForState("answerMark")
        }
        let time = now()
        try updateInterjection(id, sessionId: sessionId) { interjection in
            guard interjection.isUnansweredMark || interjection.isOpenPoint else { return }
            interjection.status = "active"
            interjection.transcript = text
            interjection.displayText = text
            interjection.mark?.answeredAt = time
            interjection.takeLineFromAnswer(text)
        }
    }
}

extension Interjection {
    mutating func fillMarkLines(from source: MarkLineSource, delayMs: Int) {
        guard var record = mark, record.listenerChoseLine != true else { return }
        // Once answered, the listener's words chose the line. Later words for the passage must not move it back.
        if record.answeredAt != nil, record.lines != nil { return }
        let found: (lines: [MarkLine], guess: Int?)
        if let segments = source.segments, let tapped = record.tappedAtMs {
            let lines = MarkPassage.lines(in: segments, tappedAtMs: tapped)
            found = (lines, MarkPassage.guess(lines, tappedAtMs: tapped, delayMs: delayMs))
        } else if let text = source.text, let offset = record.tappedAtChar {
            found = MarkPassage.lines(inText: text, at: offset)
        } else {
            return
        }
        guard !found.lines.isEmpty, let guess = found.guess else { return }
        record.lines = found.lines
        mark = record
        moveMark(to: guess)
        if let answer = displayText ?? transcript { takeLineFromAnswer(answer) } // answered before the words came
    }

    /// What the listener said moves the highlight to the line it is about. A line they tapped stays.
    mutating func takeLineFromAnswer(_ answer: String) {
        guard let record = mark, record.answeredAt != nil, record.listenerChoseLine != true, let lines = record.lines,
              let index = MarkPassage.line(matching: answer, in: lines) else { return }
        moveMark(to: index)
    }

    /// Makes line `index` the marked one: the anchor's place and the words either side of it.
    mutating func moveMark(to index: Int) {
        guard let lines = mark?.lines, lines.indices.contains(index) else { return }
        mark?.markedLine = index
        let line = lines[index]
        anchor.anchorBefore = lines[..<index].map(\.text).joined(separator: " ")
        anchor.anchorAfter = lines[index...].map(\.text).joined(separator: " ")
        if let startMs = line.startMs {
            anchor.anchorType = .transcript
            anchor.mediaTimeMs = startMs
        }
        if let startChar = line.startChar {
            anchor.startChar = startChar
            anchor.endChar = startChar + line.text.count
        }
        anchorContextStatus = .ready
    }
}

extension Interjection {
    /// A mark answered by voice: the same record, now a spoken Margin waiting for its words.
    mutating func takeSpokenAnswer(audioRef: String, at time: Date) {
        status = "active"
        captureKind = .audio
        // A tapped point's words were its stance; what is said now takes their place.
        transcript = nil
        cleanedTranscript = nil
        displayText = nil
        audioPath = audioRef
        audioStatus = "saved"
        transcriptionStatus = "pending"
        mark?.answeredAt = time
    }
}

extension SessionEngine {
    /// The microphone is taking what the listener meant by a mark: nothing may play or record until it ends.
    public var isAnsweringMark: Bool { answeringMark != nil }

    /// Starts recording what the listener meant by a mark. Needs no open item. The caller pauses whatever plays.
    public func beginMarkAnswer(id: String, sessionId: String) throws {
        guard answeringMark == nil, pendingWrittenInterjection == nil,
              currentSession?.phase != .recordingInterjection,
              let mark = try loadInterjection(id, inSession: sessionId), mark.isUnansweredMark || mark.isOpenPoint else {
            throw MarkRefusal.unavailable
        }
        do {
            try recorder.beginRecording()
        } catch {
            try? recorder.cancelRecording()
            throw error
        }
        var draft = RecordingDraft(
            sessionId: mark.sessionId, itemId: mark.itemId, targetType: mark.targetType, targetId: mark.targetId,
            createdAt: now(), roughPercent: mark.roughPercent, anchor: mark.anchor,
            audioRef: recorder.recordingInProgressRef())
        draft.answersMarkId = mark.id
        answeringMark = draft
        try? recordingDraftJournal?.write(draft)
    }

    /// Ends the answer and returns the Margin the mark became. A failed save keeps the draft, so a launch recovers it.
    @discardableResult
    public func finishMarkAnswer() throws -> Interjection {
        guard var draft = answeringMark, let markId = draft.answersMarkId else { throw MarkRefusal.unavailable }
        // However this ends, the recording is over: a failure must not block the next one.
        defer { answeringMark = nil }
        let ref = try recorder.finishRecording(audioRef: nil)
        draft.audioRef = ref
        draft.state = .closed
        try? recordingDraftJournal?.write(draft)
        let time = now()
        try updateInterjection(markId, sessionId: draft.sessionId) { $0.takeSpokenAnswer(audioRef: ref, at: time) }
        try? recordingDraftJournal?.remove(id: draft.id)
        guard let saved = try loadInterjection(markId, inSession: draft.sessionId) else { throw MarkRefusal.unavailable }
        return saved
    }

    public func cancelMarkAnswer() throws {
        guard let draft = answeringMark else { return }
        answeringMark = nil
        try? recordingDraftJournal?.remove(id: draft.id)
        try recorder.cancelRecording()
    }
}
