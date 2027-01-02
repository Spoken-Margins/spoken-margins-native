import Foundation
import SessionKit
import SessionKitPersistence

/// The listener's Margins and friends', written and spoken, on the iPhone app's own records.
///
/// A Margin id on this side of the bridge is "<session>::<id>" for the listener's own (ids repeat across sessions) and
/// "shared::<layer>::<id>" for a friend's, the ids the iPhone's Margins list uses. Text offsets are UTF-16 here and
/// Swift characters in the store.
enum MarginHandlers {
    struct Place: Codable, Sendable {
        var mediaTimeMs: Int?
        var charStart: Int?
        var charEnd: Int?
        var quote: String?
    }

    struct Row: Encodable {
        var id: String
        var itemId: String
        var itemTitle: String
        var place: Place
        var createdAt: Date
        var audioPath: String?
        var audioDurationMs: Int?
        var text: String?
        var transcribing = false
        var starred = false
        var senderName: String?
        var layerId: String?
        var replyToId: String?
        var heard = true
        var transcriptFailed = false
        var readAloud = true
        var context: String?
        /// A tapped point with no words yet (#6854).
        var mark = false
    }

    struct ListInput: Decodable { let itemId: String? }
    struct Mark: Decodable { let itemId: String; let place: Place }
    struct ID: Codable { let id: String }
    struct AddWritten: Decodable { let itemId: String; let place: Place; let text: String; let replyToId: String? }
    struct AddSpoken: Decodable { let itemId: String; let place: Place; let audioPath: String; let replyToId: String? }
    struct Edit: Decodable { let id: String; let text: String }
    struct Flag: Decodable { let id: String; let on: Bool }
    struct Word: Codable, Sendable { let text: String; let startMs: Int; let endMs: Int }
    struct Transcribed: Decodable {
        let id: String
        let text: String
        let words: [Word]
        let locale: String?
        /// The Margin was ended by saying "stop margin", so those words come off.
        let endedByPhrase: Bool
    }
    struct TranscribedReply: Encodable {
        /// Where to cut the recording so the spoken phrase is gone, when it was.
        var cutAtMs: Int?
    }
    struct Proposal: Codable { var text: String? }
    struct UseTidy: Decodable { let id: String; let text: String? }
    struct Pending: Encodable { let id: String; let audioPath: String }
    struct NamesAudio: Decodable { let audioPath: String }

    /// The words each Retry started from (#7241). A job with none recorded is a Margin's first, which started with no
    /// words. In memory only: no job outlives the process.
    private static let retryLock = NSLock()
    nonisolated(unsafe) private static var retryBases: [String: MarginWordsBasis] = [:]

    private static func jobBasis(_ id: String) -> MarginWordsBasis {
        retryLock.withLock { retryBases[id] ?? .untranscribed }
    }

    static let table: [String: CoreHandler] = [
        "margins.list": method { (input: ListInput) in try rows(itemId: input.itemId) },
        "margins.addWritten": method { (input: AddWritten) in
            let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw CoreFailure("empty_text", "Write something first.") }
            let id = try add(itemId: input.itemId, place: input.place, replyToId: input.replyToId) { engine, capture in
                try engine.saveWrittenInterjection(captureId: capture.id, text: text)
                return engine.lastSavedWrittenInterjection
            }
            return try row(id: id)
        },
        "margins.addSpoken": method { (input: AddSpoken) in
            let stored = try storedPath(input.audioPath)
            let id = try add(itemId: input.itemId, place: input.place, replyToId: input.replyToId) { engine, capture in
                try engine.saveSpokenInterjection(captureId: capture.id, audioRef: stored)
                return engine.lastSavedSpokenInterjection
            }
            return try row(id: id)
        },
        "margins.mark": method { (input: Mark) in
            let store = try CoreContext.current().store
            // Two presses within a second are one mark, as on iPhone (`SessionEngine.markRepeatWindow`).
            if let last = try store.loadUnansweredMarks().last(where: { $0.itemId == input.itemId }),
               Date().timeIntervalSince(last.createdAt) < 1 {
                return ID(id: "\(last.sessionId)::\(last.id)")
            }
            return try atPlace(itemId: input.itemId, place: input.place) { engine in
                let mark = try engine.markPlace()
                return ID(id: "\(mark.sessionId)::\(mark.id)")
            }
        },
        "margins.namesAudio": method { (input: NamesAudio) in
            let stored = try storedPath(input.audioPath)
            return try CoreContext.current().store.allMarginAudioPaths().contains(stored)
        },
        "margins.editText": method { (input: Edit) in
            let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw CoreFailure("empty_text", "Write something first.") }
            try update(input.id) { margin in
                if margin.captureKind == .written {
                    margin.transcript = text
                } else {
                    // The words heard stay in `transcript`; what is shown is the listener's correction.
                    margin.cleanedTranscript = text
                    margin.transcriptionStatus = "transcribed"
                }
                margin.displayText = text
                margin.tidyDecision = nil
                if margin.status == Interjection.markStatus {
                    margin.status = "active"
                    margin.mark?.answeredAt = Date()
                }
            }
            return Nothing()
        },
        "margins.setStarred": method { (input: Flag) in
            // The star shortlists the listener's own Margins for sharing; a friend's has none, as on iPhone.
            guard !input.id.hasPrefix("shared::") else { return Nothing() }
            try update(input.id) { $0.isStarredForSharing = input.on ? true : nil }
            return Nothing()
        },
        "margins.markHeard": method { (input: ID) in
            if let shared = sharedParts(input.id) {
                _ = try CoreContext.current().store.markImportedCommentaryInterjectionHeard(id: shared.id, at: Date())
            }
            return Nothing()
        },
        "margins.setReadAloud": method { (input: Flag) in
            let store = try CoreContext.current().store
            var friend = try importedMargin(input.id)
            friend.listenerReadAloud = input.on
            try store.saveImportedCommentaryInterjection(friend)
            return Nothing()
        },
        "margins.delete": method { (input: ID) in
            // A friend's Margin is hidden on this phone and nothing of theirs is removed, as on iPhone.
            if sharedParts(input.id) != nil {
                let margin = try importedMargin(input.id)
                let layer = try CoreContext.current().store.loadImportedCommentaryLayer(id: margin.layerId)
                var keeper = try hiddenSenders()
                _ = keeper.hideMargin(margin.id, senderLabel: layer?.displayLabel, text: margin.approvedTranscript)
                return Nothing()
            }
            let (session, margin) = try ownKey(input.id)
            try engine().deleteInterjection(interjectionId: margin, sessionId: session)
            return Nothing()
        },
        "margins.undoDelete": method { (input: ID) in
            if let shared = sharedParts(input.id) {
                var keeper = try hiddenSenders()
                keeper.unhideMargin(shared.id)
                return Nothing()
            }
            let (session, margin) = try ownKey(input.id)
            try engine().restoreInterjection(interjectionId: margin, sessionId: session)
            return Nothing()
        },
        "margins.transcribed": method { (input: Transcribed) in try transcribed(input) },
        "margins.transcriptionFailed": method { (input: ID) in
            let (session, margin) = try ownKey(input.id)
            try engine().transcriptionFailed(interjectionId: margin, sessionId: session, error: "no_words")
            return Nothing()
        },
        "margins.retryTranscription": method { (input: ID) in
            try update(input.id) { margin in
                guard margin.audioPath != nil, margin.captureKind != .written else { return }
                margin.transcriptionStatus = "pending"
            }
            let margin = try ownMargin(input.id)
            guard let path = margin.audioPath else { throw CoreFailure("no_recording", "This Margin has no recording.") }
            let basis = MarginWordsBasis(margin)
            retryLock.withLock { retryBases[input.id] = basis }
            return Pending(id: input.id, audioPath: try resolve(path).path)
        },
        // Call once at launch: words an earlier run was still waiting for now read as failed, with Retry (#942).
        "margins.settleTranscriptions": method { (_: Nothing) in
            try CoreContext.current().store.settleOrphanedTranscriptions(skippingMarginsSavedThisRun: true)
        },
        "margins.tidyProposal": method { (input: ID) in
            let margin = try ownMargin(input.id)
            guard margin.captureKind != .written, margin.tidyDecision == nil, let words = margin.displayText else {
                return Proposal()
            }
            let tidy = MarginTidy.fillerOnly(words)
            return Proposal(text: tidy == words ? nil : tidy)
        },
        "margins.useTidy": method { (input: UseTidy) in
            try update(input.id) { margin in
                if let text = input.text {
                    margin.cleanedTranscript = text
                    margin.displayText = text
                    margin.tidyDecision = MarginTidyDecision(choice: .usedTidy, source: .fillers, decidedAt: Date())
                } else {
                    margin.tidyDecision = MarginTidyDecision(choice: .keptOriginal, decidedAt: Date())
                }
            }
            return Nothing()
        },
    ].merging(MarginCaptureHandlers.table) { _, _ in preconditionFailure("two handlers share a method name") }

    /// The same file the friends and clubs screens write.
    private static func hiddenSenders() throws -> HiddenSendersKeeper {
        HiddenSendersKeeper(directory: try CoreContext.current().files.appendingPathComponent("SpokenMargins/Senders"))
    }

    // MARK: - Reading

    static func rows(itemId: String?) throws -> [Row] {
        let store = try CoreContext.current().store
        let items = try store.listItems().filter { itemId == nil || $0.id == itemId }
        let sessions = try itemId.map { try store.loadSessions(itemId: $0) } ?? store.loadSessions()
        let hidden = try hiddenSenders().current
        let entries = try MarginCollection.build(
            items: items, sessions: sessions,
            loadInterjections: { try store.loadInterjections(sessionId: $0) },
            loadImportedLayers: {
                hidden.visible(
                    try itemId.map { try store.loadImportedCommentaryLayers(itemId: $0) } ?? store.loadImportedCommentaryLayers())
            },
            loadImportedInterjections: { hidden.visible(try store.loadImportedCommentaryInterjections(layerId: $0)) })
        let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        // Which row a reply answers: a friend's Margin by its packet identity, or one of the listener's own that was sent.
        var parents: [MarginPacketIdentity: String] = [:]
        for entry in entries.privateRows {
            for identity in entry.interjection.sharedAs ?? [] { parents[identity] = entry.id }
        }
        for entry in entries.sharedRows {
            let identity = MarginPacketIdentity(
                packageDigest: entry.layer.packageDigest, packageScopedId: entry.interjection.packageScopedId)
            parents[identity] = entry.id
            for alias in entry.interjection.alsoSharedAs ?? [] { parents[alias] = entry.id }
        }

        let marks = try store.loadUnansweredMarks().compactMap { mark -> MarginCollection.PrivateEntry? in
            guard let item = byId[mark.itemId], item.deletedAt == nil else { return nil }
            return MarginCollection.PrivateEntry(interjection: mark, itemTitle: item.title, sessionDate: nil)
        }

        var rows = (entries.privateRows + marks).map { entry -> Row in
            let margin = entry.interjection
            let item = byId[margin.itemId]
            let isAudio = margin.anchor.mediaTimeMs != nil
            let text = item?.text
            var place = Place(mediaTimeMs: margin.anchor.mediaTimeMs)
            if !isAudio, margin.hasPlace, let text {
                place = textPlace(in: text, start: margin.anchor.startChar, end: margin.anchor.endChar)
            }
            return Row(
                id: entry.id, itemId: margin.itemId, itemTitle: entry.itemTitle, place: place, createdAt: margin.createdAt,
                audioPath: margin.audioPath.flatMap { try? resolve($0).path },
                text: margin.displayText,
                transcribing: margin.audioPath != nil && margin.transcriptionStatus == "pending",
                starred: margin.isStarredForSharing == true,
                replyToId: margin.replyTo.flatMap { parents[$0.parent] },
                transcriptFailed: margin.audioPath != nil && margin.transcriptionStatus == "failed",
                context: MarginCollection.sourceContext(anchorBefore: margin.anchor.anchorBefore, anchorAfter: margin.anchor.anchorAfter),
                mark: margin.status == Interjection.markStatus)
        }
        rows += entries.sharedRows.map { entry -> Row in
            let margin = entry.interjection
            let localId = entry.layer.itemId
            let evidence = margin.anchorEvidence
            var place = Place(mediaTimeMs: margin.resolution.localMediaTimeMs ?? evidence.mediaTimeMs)
            if let start = margin.resolution.localStartChar, let text = localId.flatMap({ byId[$0]?.text }) {
                place = textPlace(in: text, start: start, end: margin.resolution.localEndChar ?? start)
                place.mediaTimeMs = margin.resolution.localMediaTimeMs
            }
            if place.quote == nil { place.quote = evidence.exactText }
            let words = margin.approvedTranscript
            let placeholder = SharedMarginPlaceholderWords.matches(words)
            return Row(
                id: entry.id, itemId: localId ?? "", itemTitle: entry.itemTitle, place: place, createdAt: margin.createdAt,
                audioPath: margin.audioPath.flatMap { try? resolve($0).path },
                audioDurationMs: margin.audioDurationMs,
                text: placeholder ? margin.localTranscript : words,
                senderName: MarginReplyWords.senderName(entry.layer.displayLabel) ?? MarginReplyWords.unnamedSender,
                layerId: entry.layer.id,
                replyToId: margin.replyLinks?.first.flatMap { parents[$0.parent] },
                heard: !margin.isNewToListener,
                readAloud: margin.readAloudChoice,
                context: evidence.exactText)
        }
        // Newest first. One layer's Margins stamped the same second keep the order the store read them in, their packet's
        // (#7242): the player sorts these rows by place and time and keeps ties as given.
        return rows.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.createdAt != y.createdAt { return x.createdAt > y.createdAt }
            let (left, right) = (x.layerId ?? x.id, y.layerId ?? y.id)
            return left == right ? a.offset < b.offset : left > right
        }.map(\.element)
    }

    static func row(id: String) throws -> Row {
        let margin = try ownMargin(id)
        guard let row = try rows(itemId: margin.itemId).first(where: { $0.id == id }) else {
            throw CoreFailure("not_found", "That Margin isn't in the Library.")
        }
        return row
    }

    private static func textPlace(in text: String, start: Int, end: Int) -> Place {
        let count = text.count
        let from = text.index(text.startIndex, offsetBy: min(max(start, 0), count))
        let to = text.index(text.startIndex, offsetBy: min(max(end, start, 0), count))
        let quote = String(text[from..<to]).trimmingCharacters(in: .whitespacesAndNewlines)
        return Place(charStart: from.utf16Offset(in: text), charEnd: to.utf16Offset(in: text), quote: quote.isEmpty ? nil : quote)
    }

    /// The Swift character offset of a UTF-16 offset. One inside a character belongs to that character.
    static func characterOffset(utf16: Int, in text: String) -> Int {
        var index = String.Index(utf16Offset: min(max(utf16, 0), text.utf16.count), in: text)
        while index > text.startIndex, index < text.endIndex, index.samePosition(in: text) == nil {
            index = text.utf16.index(before: index)
        }
        return text.distance(from: text.startIndex, to: index)
    }

    // MARK: - Writing

    /// An engine with no audio and no recorder, the way the iPhone writes a Margin on an item that isn't playing (#1073).
    static func engine() throws -> SessionEngine {
        SessionEngine(
            profile: RuntimeCapabilityProfile(id: "android-margins", displayName: "Android Margins", capabilities: [:]),
            repository: try CoreContext.current().store)
    }

    /// Saves a new Margin at `place`. The engine builds the anchor, so it is the iPhone's anchor for that place. The
    /// session is put back afterwards: writing a Margin never moves where the listener is.
    static func add(
        itemId: String, place: Place, replyToId: String?,
        save: (SessionEngine, WrittenInterjectionCapture) throws -> Interjection?
    ) throws -> String {
        // A parent that is gone (removed since, or never a Margin here) must not cost the listener what they said.
        let reply: MarginReplyLink?
        do {
            reply = try replyToId.flatMap(replyLink)
        } catch is CoreFailure {
            reply = nil
        }
        return try atPlace(itemId: itemId, place: place) { engine in
            let capture = try engine.beginWrittenInterjection(replyTo: reply)
            do {
                guard let saved = try save(engine, capture) else { throw CoreFailure("not_saved", "The Margin wasn't saved.") }
                return "\(saved.sessionId)::\(saved.id)"
            } catch {
                _ = try? engine.cancelWrittenInterjection(captureId: capture.id)
                throw error
            }
        }
    }

    /// Runs `body` with an engine whose session is at `place`.
    private static func atPlace<T>(itemId: String, place: Place, _ body: (SessionEngine) throws -> T) throws -> T {
        let store = try CoreContext.current().store
        let item = try store.loadItem(id: itemId)
        guard item.deletedAt == nil else { throw CoreFailure("not_found", "That item is in Recently Deleted.") }

        let isAudio = item.media?.url != nil || item.mediaType == TargetType.transcriptBackedMedia.rawValue
            || item.mediaType == TargetType.browserOwnedMedia.rawValue
        let charOffset = isAudio ? 0 : characterOffset(utf16: place.charStart ?? 0, in: item.text ?? "")
        let existing = StoredSessionMargin.targetSession(in: try store.loadSessions(itemId: itemId))
        var session = existing ?? newSession(for: item, isAudio: isAudio, id: "session-\(itemId)-\(UUID().uuidString.lowercased())")
        session.position.charOffset = charOffset
        session.position.mediaTimeMs = isAudio ? max(0, place.mediaTimeMs ?? 0) : nil
        let kept = session
        session.status = "in_progress"
        session.phase = .itemPlayback
        session.completedAt = nil
        session.completionPercent = min(session.completionPercent, 99)
        session.currentTargetType = kept.currentTargetType
        if session.currentTargetType != .itemTextTTS && !isAudio {
            session.currentTargetType = .itemTextTTS
            session.currentTargetId = item.id
        }
        try store.saveSession(session)
        // What the session was, or a new one resting at the Margin's place, whatever happens below.
        defer { try? store.saveSession(existing ?? kept) }

        let engine = try engine()
        try engine.inspectSession(sessionId: session.id)
        return try body(engine)
    }

    private static func newSession(for item: Item, isAudio: Bool, id: String) -> Session {
        if isAudio, let paused = SessionEngine.pausedMediaSession(for: item, atMediaTimeMs: 0, now: Date()) { return paused }
        let now = Date()
        return Session(
            id: id, itemId: item.id, createdAt: now, updatedAt: now, completedAt: nil, status: "in_progress",
            phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: item.id,
            position: Position(charOffset: 0, chapterId: nil), completionPercent: 0, playbackRate: 1)
    }

    /// The link a reply to `parentId` carries. A friend's Margin, or the listener's own once it has been sent; one that
    /// never left the phone has nothing a packet could name, so the reply is an ordinary Margin.
    private static func replyLink(_ parentId: String) throws -> MarginReplyLink? {
        let store = try CoreContext.current().store
        if sharedParts(parentId) != nil {
            let parent = try importedMargin(parentId)
            guard let layer = try store.loadImportedCommentaryLayer(id: parent.layerId) else { return nil }
            return MarginReplyDraft(parent: parent, in: layer)?.link
        }
        let parent = try ownMargin(parentId)
        return parent.sharedAs?.first.map {
            MarginReplyLink.replying(to: $0, parentConversationId: parent.replyTo?.conversationId)
        }
    }

    private static func transcribed(_ input: Transcribed) throws -> TranscribedReply {
        let (session, margin) = try ownKey(input.id)
        var text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var words = input.words
        var cutAtMs: Int?
        if input.endedByPhrase {
            let spoken = words.map { MarginEndPhraseWord(text: $0.text, startMs: $0.startMs, endMs: $0.endMs) }
            if let cut = MarginEndPhrase.cut(text: text, words: spoken) {
                text = cut.text
                words = Array(words.prefix(cut.keptWordCount))
                cutAtMs = cut.cutAtMs
            }
        }
        let basis = jobBasis(input.id)
        let engine = try engine()
        if text.isEmpty {
            try engine.transcriptionFailed(interjectionId: margin, sessionId: session, error: "no_words")
        } else {
            let segments = words.enumerated().map { index, word in
                AlignedTranscriptSegment(id: "segment-\(index + 1)", text: word.text, startMs: word.startMs, endMs: word.endMs)
            }
            if segments.isEmpty {
                try engine.transcriptionCompleted(interjectionId: margin, sessionId: session, transcript: text, basedOn: basis)
            } else {
                try engine.transcriptionCompleted(
                    interjectionId: margin, sessionId: session,
                    alignedTranscript: AlignedInterjectionTranscript(text: text, localeIdentifier: input.locale, segments: segments),
                    basedOn: basis)
            }
        }
        return TranscribedReply(cutAtMs: engine.lastTranscriptionWasLate ? nil : cutAtMs)
    }

    // MARK: - Keys and files

    static func ownKey(_ id: String) throws -> (session: String, margin: String) {
        guard !id.hasPrefix("shared::"), let split = id.range(of: "::", options: .backwards) else {
            throw CoreFailure("not_yours", "That Margin isn't one of yours.")
        }
        return (String(id[..<split.lowerBound]), String(id[split.upperBound...]))
    }

    private static func ownMargin(_ id: String) throws -> Interjection {
        let (session, margin) = try ownKey(id)
        guard let stored = try CoreContext.current().store.loadInterjection(id: margin, sessionId: session) else {
            throw CoreFailure("not_found", "That Margin isn't in the Library.")
        }
        return stored
    }

    private static func update(_ id: String, _ mutate: (inout Interjection) -> Void) throws {
        let (session, margin) = try ownKey(id)
        guard try CoreContext.current().store.updateInterjection(id: margin, sessionId: session, mutate) != nil else {
            throw CoreFailure("not_found", "That Margin isn't in the Library.")
        }
    }

    private static func sharedParts(_ id: String) -> (layer: String, id: String)? {
        let parts = id.components(separatedBy: "::")
        guard parts.count == 3, parts[0] == "shared" else { return nil }
        return (parts[1], parts[2])
    }

    private static func importedMargin(_ id: String) throws -> ImportedCommentaryInterjection {
        guard let shared = sharedParts(id),
              let margin = try CoreContext.current().store.loadImportedCommentaryInterjections(layerId: shared.layer)
                .first(where: { $0.id == shared.id }) else {
            throw CoreFailure("not_found", "That Margin isn't in the Library.")
        }
        return margin
    }

    /// The path a Margin stores, relative to the app's files folder as the iPhone's is to Application Support.
    static func storedPath(_ absolute: String) throws -> String {
        let files = try CoreContext.current().files.standardizedFileURL.path + "/"
        let path = URL(fileURLWithPath: absolute).standardizedFileURL.path
        guard path.hasPrefix(files), FileManager.default.fileExists(atPath: path) else {
            throw CoreFailure("no_recording", "The recording isn't there.")
        }
        return String(path.dropFirst(files.count))
    }

    /// The file a stored path names (`SystemRecordingClient.audioURL(for:)` on iPhone).
    static func resolve(_ stored: String) throws -> URL {
        resolve(stored, files: try CoreContext.current().files)
    }

    static func resolve(_ stored: String, files: URL) -> URL {
        if stored.hasPrefix("/") { return URL(fileURLWithPath: stored) }
        if stored.hasPrefix("interjections/") { return files.appendingPathComponent("SpokenMargins").appendingPathComponent(stored) }
        return files.appendingPathComponent(stored)
    }
}
