import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// Lining up a live session that is already a Library item (#6301), against real SQLite: the Margins move, none is
/// created or deleted, Undo Line Up puts everything back, and lining up again works.
final class LiveSessionItemLineUpTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() throws -> SQLiteSessionStore {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("lineup-\(UUID().uuidString).sqlite").path
        return try SQLiteSessionStore(path: path)
    }

    private func session() -> LiveSession {
        LiveSession(
            id: "live-1", kind: .meeting, title: "Pilot planning", startedAt: t0, endedAt: t0.addingTimeInterval(3_600),
            margins: [
                LiveSessionMargin(id: "m0", text: "Ask Priya who owns the March date.", markedAt: t0.addingTimeInterval(750), sessionOffsetMs: 750_000),
                LiveSessionMargin(id: "m1", text: "Budget line moves to Q2.", markedAt: t0.addingTimeInterval(1_240), sessionOffsetMs: 1_240_000),
                LiveSessionMargin(id: "m2", text: "Follow up on the vendor call.", markedAt: t0.addingTimeInterval(1_990), sessionOffsetMs: 1_990_000),
            ]
        )
    }

    private func transcript() -> ImportedTranscript {
        ImportedTranscript(format: .webVTT, cues: [
            TranscriptCue(startMs: 0, endMs: 600_000, speaker: "Leo Park", text: "Welcome, let's start with the pilot."),
            TranscriptCue(startMs: 768_000, endMs: 800_000, speaker: "Priya Shah", text: "So who owns the March date, is that us or ops?"),
            TranscriptCue(startMs: 1_265_000, endMs: 1_300_000, speaker: "Leo Park", text: "We can push that budget line into Q2."),
            TranscriptCue(startMs: 2_000_000, endMs: 2_100_000, speaker: "Priya Shah", text: "Thanks all."),
        ])
    }

    /// A recording-less session saved as its notes, the way `saveLiveSession` does with no transcript.
    private func savedNotesItem(in store: SQLiteSessionStore) throws -> LiveSessionRecord {
        let live = session()
        let built = LiveSessionText.notes(live)
        let item = Item(id: "item-live-1", title: live.title, mediaType: "text", text: built.text, externalReference: "live-session",
                        status: "needs_listening_map", externalReferenceType: "manual", createdAt: t0)
        let linked = try LiveSessionWrites.saveTextItem(item, placed: built.placed, in: store)
        return LiveSessionRecord(itemId: item.id, session: live, transcript: nil, placed: built.placed,
                                 savedMarginIds: Dictionary(linked.map { ($0.liveId, $0.saved.id) }, uniquingKeysWith: { a, _ in a }))
    }

    /// A session saved with its recording, the way `saveLiveSession` does with a recording and no transcript.
    private func savedRecording(in store: SQLiteSessionStore) throws -> (LiveSessionRecord, Item) {
        let live = session()
        let item = Item(
            id: "audiobook-rec", title: "Pilot planning", mediaType: "audiobook", text: nil,
            externalReference: "file:///tmp/rec.mp4", status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///tmp/rec.mp4", durationMs: 3_600_000, nativeMediaId: "audiobook-audio-rec")
        )
        try store.seed(item: item)
        let estimate = live.margins.map { LiveSessionAlignment.Placed(id: $0.id, text: $0.text, offsetMs: $0.sessionOffsetMs) }
        let linked = try LiveSessionMarginPlacer.placeLinked(estimate, itemId: item.id, repository: store)
        let record = LiveSessionRecord(itemId: item.id, session: live, transcript: nil, placed: estimate,
                                       savedMarginIds: Dictionary(linked.map { ($0.liveId, $0.saved.id) }, uniquingKeysWith: { a, _ in a }))
        return (record, item)
    }

    private func margins(_ store: SQLiteSessionStore, itemId: String) throws -> [Interjection] {
        try store.loadSessions(itemId: itemId).flatMap { try store.loadInterjections(sessionId: $0.id) }.sorted { $0.id < $1.id }
    }

    private func placed(for record: LiveSessionRecord, in store: SQLiteSessionStore) throws -> [LiveSessionAlignment.Placed] {
        let active = Set(try margins(store, itemId: record.itemId).filter { $0.status == "active" }.map(\.sessionScopedId))
        let live = LiveSessionItemLineUp.session(of: record, activeMarginIds: active)
        return TranscriptAlignment.align(session: live, transcript: transcript()).placed
    }

    func testANotesItemTakesTheTranscriptAndEachMarginMovesOntoItsCue() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        let before = try margins(store, itemId: record.itemId)

        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)

        let text = try XCTUnwrap(try store.loadItem(id: record.itemId).text)
        XCTAssertTrue(text.hasPrefix("Leo Park: Welcome"), "the transcript is the item's text now")
        let after = try margins(store, itemId: record.itemId)
        XCTAssertEqual(after.map(\.id), before.map(\.id), "no Margin is created or deleted; each keeps its id")
        XCTAssertEqual(after.map(\.displayText), before.map(\.displayText), "each keeps its words")
        let links = try XCTUnwrap(record.savedMarginIds)
        func startOf(_ live: String) throws -> Int { try XCTUnwrap(after.first { $0.id == links[live] }).anchor.startChar }
        let priya = try XCTUnwrap(text.range(of: "Priya Shah: So who owns"))
        XCTAssertEqual(try startOf("m0"), text.distance(from: text.startIndex, to: priya.lowerBound))
        let leo = try XCTUnwrap(text.range(of: "Leo Park: We can push"))
        XCTAssertEqual(try startOf("m1"), text.distance(from: text.startIndex, to: leo.lowerBound))
        XCTAssertEqual(applied.linedUp, 3)
        XCTAssertEqual(applied.record.transcript, transcript())
        XCTAssertEqual(applied.undo.itemText, LiveSessionText.notes(session()).text)
    }

    func testUndoPutsEveryMarginBackAndLiningUpAgainWorks() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        let notesText = try store.loadItem(id: record.itemId).text
        let before = try margins(store, itemId: record.itemId)
        let placed = try placed(for: record, in: store)

        let first = try LiveSessionItemLineUp.apply(transcript: transcript(), placed: placed, record: record, repository: store)
        let linedUp = try margins(store, itemId: record.itemId)
        XCTAssertNotEqual(linedUp.map(\.anchor), before.map(\.anchor), "the line-up moved the Margins")

        let restored = try LiveSessionItemLineUp.undo(first.undo, record: first.record, repository: store)
        XCTAssertEqual(try store.loadItem(id: record.itemId).text, notesText, "the notes are the item's text again")
        let undone = try margins(store, itemId: record.itemId)
        XCTAssertEqual(undone.map(\.anchor), before.map(\.anchor), "every Margin is back where it was")
        XCTAssertEqual(undone.map(\.roughPercent), before.map(\.roughPercent))
        XCTAssertEqual(restored.transcript, record.transcript)
        XCTAssertEqual(restored.placed, record.placed)

        let again = try LiveSessionItemLineUp.apply(transcript: transcript(), placed: placed, record: restored, repository: store)
        XCTAssertEqual(try margins(store, itemId: record.itemId).map(\.anchor), linedUp.map(\.anchor), "lining up again lands the same")
        XCTAssertEqual(again.linedUp, 3)
    }

    func testTheListenersChangesAndADeletedMarginStayAsTheyAre() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        let links = try XCTUnwrap(record.savedMarginIds)
        var all = try margins(store, itemId: record.itemId)
        var starred = try XCTUnwrap(all.first { $0.id == links["m0"] })
        starred.isStarredForSharing = true
        starred.privateSharingNote = "For Ana"
        try store.saveInterjection(starred)
        var gone = try XCTUnwrap(all.first { $0.id == links["m2"] })
        gone.status = "deleted"
        try store.saveInterjection(gone)
        all = try margins(store, itemId: record.itemId)

        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)

        let after = try margins(store, itemId: record.itemId)
        XCTAssertEqual(after.count, all.count, "nothing created, nothing removed")
        let star = try XCTUnwrap(after.first { $0.id == links["m0"] })
        XCTAssertEqual(star.isStarredForSharing, true)
        XCTAssertEqual(star.privateSharingNote, "For Ana")
        XCTAssertEqual(after.first { $0.id == links["m2"] }?.status, "deleted", "a deleted Margin is not brought back")
        XCTAssertEqual(applied.linedUp, 2)
    }

    func testARecordingKeepsItsAudioAndEachMarginMovesToItsNewTime() throws {
        let store = try makeStore()
        let (record, item) = try savedRecording(in: store)
        let before = try margins(store, itemId: item.id)

        let placed = try placed(for: record, in: store)
        let applied = try LiveSessionItemLineUp.apply(transcript: transcript(), placed: placed, record: record, repository: store)

        XCTAssertEqual(try store.loadItem(id: item.id).media?.url, item.media?.url, "the recording stays what plays")
        XCTAssertTrue(try store.loadItem(id: item.id).text?.hasPrefix("Leo Park: Welcome") == true, "its transcript is the meeting's")
        XCTAssertNil(applied.undo.itemText)
        let links = try XCTUnwrap(record.savedMarginIds)
        let after = try margins(store, itemId: item.id)
        for spot in placed {
            let margin = try XCTUnwrap(after.first { $0.id == links[spot.id] })
            XCTAssertEqual(margin.anchor.mediaTimeMs, spot.offsetMs, "\(spot.id) moved to its new time")
        }
        _ = try LiveSessionItemLineUp.undo(applied.undo, record: applied.record, repository: store)
        XCTAssertEqual(try margins(store, itemId: item.id).map(\.anchor.mediaTimeMs), before.map(\.anchor.mediaTimeMs))
    }

    /// Margin ids are numbered per session, so another session of the item can hold a Margin with a linked Margin's
    /// bare id (#6435). Line Up moves only the placer's Margins, and a deleted linked Margin stays out even when the
    /// other session's same-id Margin is active.
    func testAnotherSessionsMarginWithTheSameIdIsNeverLinedUp() throws {
        let store = try makeStore()
        let (record, item) = try savedRecording(in: store)
        let links = try XCTUnwrap(record.savedMarginIds)
        let placerSession = LiveSessionMarginPlacer.sessionId(itemId: item.id)
        var other = try XCTUnwrap(store.loadSessions(itemId: item.id).first { $0.id == placerSession })
        other.id = "session-\(item.id)-other"
        try store.saveSession(other)
        for margin in try store.loadInterjections(sessionId: placerSession) {
            var copy = margin
            copy.sessionId = other.id
            copy.anchor.mediaTimeMs = 5_000
            try store.saveInterjection(copy)
        }
        var gone = try XCTUnwrap(try store.loadInterjections(sessionId: placerSession).first { $0.id == links["m2"] })
        gone.status = "deleted"
        try store.saveInterjection(gone)

        let placed = try placed(for: record, in: store)
        XCTAssertEqual(Set(placed.map(\.id)), ["m0", "m1"], "a deleted linked Margin stays out though another session's same id is active")
        let applied = try LiveSessionItemLineUp.apply(transcript: transcript(), placed: placed, record: record, repository: store)

        XCTAssertEqual(applied.linedUp, 2)
        let others = try store.loadInterjections(sessionId: other.id)
        XCTAssertEqual(others.count, 3)
        XCTAssertTrue(others.allSatisfy { $0.anchor.mediaTimeMs == 5_000 }, "another session's Margin was moved")
        let own = try store.loadInterjections(sessionId: placerSession)
        for spot in placed {
            XCTAssertEqual(try XCTUnwrap(own.first { $0.id == links[spot.id] }).anchor.mediaTimeMs, spot.offsetMs)
        }
    }

    /// A Margin the listener adds to a notes item after the line-up has its place in the transcript; Undo moves it in
    /// proportion into the notes text, never leaving it pointing past the notes or at the transcript's words.
    func testUndoMovesAMarginAddedAfterTheLineUpIntoTheNotes() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        let notesLength = try XCTUnwrap(try store.loadItem(id: record.itemId).text).count
        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)
        let transcriptLength = try XCTUnwrap(try store.loadItem(id: record.itemId).text).count
        let placerSession = LiveSessionMarginPlacer.sessionId(itemId: record.itemId)
        var added = try XCTUnwrap(try store.loadInterjections(sessionId: placerSession).first)
        added.id = "ij-added-after"
        added.anchor.startChar = transcriptLength - 1
        try store.saveInterjection(added)

        _ = try LiveSessionItemLineUp.undo(applied.undo, record: applied.record, repository: store)

        let undone = try XCTUnwrap(try store.loadInterjections(sessionId: placerSession).first { $0.id == added.id })
        XCTAssertLessThan(undone.anchor.startChar, notesLength, "the added Margin points inside the notes")
        XCTAssertNotEqual(undone.anchor.startChar, added.anchor.startChar, "the added Margin was moved, not left on the transcript's place")
        XCTAssertGreaterThan(undone.anchor.startChar, notesLength / 2, "it keeps its place in proportion: near the end")
    }

    /// Two sessions of a text item each hold a Margin with the same bare id at different places; Undo gives each its
    /// own place back (#6435).
    func testUndoGivesEachSessionsSameIdMarginItsOwnPlace() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        let placerSession = LiveSessionMarginPlacer.sessionId(itemId: record.itemId)
        var other = try XCTUnwrap(store.loadSessions(itemId: record.itemId).first { $0.id == placerSession })
        other.id = "session-\(record.itemId)-other"
        try store.saveSession(other)
        for margin in try store.loadInterjections(sessionId: placerSession) {
            var copy = margin
            copy.sessionId = other.id
            copy.anchor.startChar = 3
            try store.saveInterjection(copy)
        }
        let beforeOwn = try store.loadInterjections(sessionId: placerSession).map(\.anchor)
        let beforeOther = try store.loadInterjections(sessionId: other.id).map(\.anchor)
        XCTAssertNotEqual(beforeOwn.map(\.startChar), beforeOther.map(\.startChar))

        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)
        _ = try LiveSessionItemLineUp.undo(applied.undo, record: applied.record, repository: store)

        XCTAssertEqual(try store.loadInterjections(sessionId: placerSession).map(\.anchor), beforeOwn, "the placer's Margins are back")
        XCTAssertEqual(try store.loadInterjections(sessionId: other.id).map(\.anchor), beforeOther, "the other session's Margins are back")
    }

    func testTheListenersPlaceAndAFinishedSessionAreKept() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        var listened = try XCTUnwrap(store.loadSessions(itemId: record.itemId).first)
        listened.status = "completed"
        listened.position = Position(charOffset: 40)
        listened.completionPercent = 100
        try store.saveSession(listened)

        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)
        let after = try XCTUnwrap(store.loadSession(id: listened.id))
        XCTAssertEqual(after.status, "completed", "lining up doesn't reopen a finished item")
        XCTAssertEqual(after.completionPercent, 100)

        _ = try LiveSessionItemLineUp.undo(applied.undo, record: applied.record, repository: store)
        XCTAssertEqual(try XCTUnwrap(store.loadSession(id: listened.id)).position.charOffset, 40, "Undo puts the place back")
    }

    /// Review finding 1: a text item's own prepared narration is not a recording. Its text still takes the transcript,
    /// the stale narration is dropped, and Undo brings both back.
    func testATextItemWithPreparedNarrationIsLinedUpAsText() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        var item = try store.loadItem(id: record.itemId)
        // A real file: the engine drops narration whose file is gone by itself, which would hide the bug.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("narration-\(UUID().uuidString).m4a")
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let narration = ItemMedia(sourceType: .generatedTTSPrerendered, url: file.absoluteString, durationMs: 60_000)
        item.media = narration
        item.status = "audio_ready"
        try store.saveItem(item)
        XCTAssertFalse(LiveSessionItemLineUp.hasRecording(item))

        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)
        let lined = try store.loadItem(id: record.itemId)
        XCTAssertTrue(lined.text?.hasPrefix("Leo Park: Welcome") == true)
        XCTAssertNil(lined.media, "narration of the old text is dropped, to be prepared again")

        _ = try LiveSessionItemLineUp.undo(applied.undo, record: applied.record, repository: store)
        let back = try store.loadItem(id: record.itemId)
        XCTAssertEqual(back.media, narration)
        XCTAssertEqual(back.status, "audio_ready")
        XCTAssertEqual(back.text, item.text)
    }

    /// Review finding 2: a recording's earlier transcript comes back with Undo.
    func testUndoPutsBackARecordingsEarlierTranscript() throws {
        let store = try makeStore()
        let (record, item) = try savedRecording(in: store)
        let earlier = TranscriptTimeline(segments: [MediaTimelineSegment(id: "s1", startMs: 0, endMs: 5_000, text: "Transcribed on the phone.")], chapters: [], durationMs: 3_600_000)
        _ = try TranscriptTimelinePersister(repository: store, publisher: nil).persist(itemId: item.id, timeline: earlier)
        let before = try store.loadTranscriptTimeline(itemId: item.id)

        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)
        XCTAssertEqual(try store.loadTranscriptTimeline(itemId: item.id)?.timeline.segments.count, 4, "the meeting's transcript is the timeline")

        _ = try LiveSessionItemLineUp.undo(applied.undo, record: applied.record, repository: store)
        XCTAssertEqual(try store.loadTranscriptTimeline(itemId: item.id)?.timeline, before?.timeline)
        XCTAssertEqual(try store.loadItem(id: item.id).text, "Transcribed on the phone.")
    }

    /// Review finding 3: the Undo is saved before the first write, and a failed save writes nothing.
    func testAnUndoThatCantBeSavedLeavesTheItemAsItWas() throws {
        struct DiskFull: Error {}
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        let text = try store.loadItem(id: record.itemId).text
        let before = try margins(store, itemId: record.itemId)
        XCTAssertThrowsError(try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store,
            saveUndo: { _ in throw DiskFull() }))
        XCTAssertEqual(try store.loadItem(id: record.itemId).text, text)
        XCTAssertEqual(try margins(store, itemId: record.itemId).map(\.anchor), before.map(\.anchor))
    }

    /// Review finding 4: opening a session at a Margin's place can mark the item heard; the mark is put back as it was.
    func testTheItemsFinishedMarkIsPutBack() throws {
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        var item = try store.loadItem(id: record.itemId)
        item.sourceCompletedAt = Date(timeIntervalSince1970: 5)
        try store.saveItem(item)
        try LiveSessionItemLineUp.keepFinishedMark(nil, itemId: item.id, repository: store)
        XCTAssertNil(try store.loadItem(id: item.id).sourceCompletedAt)
        let heard = Date(timeIntervalSince1970: 9)
        try LiveSessionItemLineUp.keepFinishedMark(heard, itemId: item.id, repository: store)
        XCTAssertEqual(try store.loadItem(id: item.id).sourceCompletedAt, heard)
    }

    func testOnlyASessionSavedAsItsOwnItemIsOffered() throws {
        var record = LiveSessionRecord(itemId: "i", session: session(), transcript: nil, placed: [], savedMarginIds: ["m0": "ij-1"])
        XCTAssertTrue(LiveSessionItemLineUp.offers(record))
        record.laterSessions = []
        XCTAssertFalse(LiveSessionItemLineUp.offers(record), "an outside book's record holds many sessions")
        record.laterSessions = nil
        record.firstTextStart = 120
        XCTAssertFalse(LiveSessionItemLineUp.offers(record))
        XCTAssertFalse(LiveSessionItemLineUp.offers(
            LiveSessionRecord(itemId: "i", session: session(), transcript: nil, placed: [], savedMarginIds: nil)),
            "a record saved before the links has nothing to move")
        XCTAssertThrowsError(try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: [], record: record, repository: try makeStore())) {
            XCTAssertEqual($0 as? LiveSessionItemLineUp.Failure, .notOneSession)
        }
    }

    func testTheUndoFileRoundTripsAndIsNeverReadAsARecord() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lineup-undo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try makeStore()
        let record = try savedNotesItem(in: store)
        try record.save(in: directory)
        let applied = try LiveSessionItemLineUp.apply(
            transcript: transcript(), placed: try placed(for: record, in: store), record: record, repository: store)
        try applied.undo.save(in: directory)

        var loaded = try XCTUnwrap(LiveSessionItemLineUp.Undo.load(itemId: record.itemId, from: directory))
        XCTAssertEqual(loaded.takenAt.timeIntervalSince1970, applied.undo.takenAt.timeIntervalSince1970, accuracy: 0.001)
        loaded.takenAt = applied.undo.takenAt
        XCTAssertEqual(loaded, applied.undo)
        XCTAssertEqual(LiveSessionRecord.loadAll(from: directory).count, 1, "the undo file is not a record")
        LiveSessionItemLineUp.Undo.remove(itemId: record.itemId, from: directory)
        XCTAssertNil(LiveSessionItemLineUp.Undo.load(itemId: record.itemId, from: directory))
        XCTAssertNotNil(LiveSessionRecord.load(itemId: record.itemId, from: directory), "removing the undo leaves the record")
    }

    func testProportionalPlacesStayInsideTheText() {
        XCTAssertEqual(LiveSessionItemLineUp.proportional(50, from: 100, to: 300), 150)
        XCTAssertEqual(LiveSessionItemLineUp.proportional(100, from: 100, to: 300), 299)
        XCTAssertEqual(LiveSessionItemLineUp.proportional(-5, from: 100, to: 300), 0)
        XCTAssertEqual(LiveSessionItemLineUp.proportional(10, from: 0, to: 300), 0)
        XCTAssertEqual(LiveSessionItemLineUp.proportional(10, from: 100, to: 0), 0)
    }
}

/// The Line Up rows' words (#6301 Design): an uncertain place keeps "about", a match says its score and its words.
final class LiveSessionLineUpRowTests: XCTestCase {
    func testAUsedMatchShowsItsPlaceTheEstimateItMovedFromItsScoreAndTheSpeakersWords() {
        var placed = LiveSessionAlignment.Placed(id: "m0", text: "Ask Priya", offsetMs: 768_000)
        placed.source = .transcriptMatch
        placed.estimateMs = 750_000
        placed.matchMs = 768_000
        placed.matchScore = 0.92
        placed.matchText = "So who owns the March date"
        placed.matchSpeaker = "Priya Shah"
        let row = LiveSessionLineUpRow(placed)
        XCTAssertEqual(row.state, .matched)
        XCTAssertEqual(row.place, "12:48")
        XCTAssertEqual(row.from, "from about 12:30")
        XCTAssertEqual(row.stateLine, "Matched · 92%")
        XCTAssertEqual(row.said, "Priya Shah: So who owns the March date")
    }

    func testAPlaceWithoutAUsedMatchStaysApproximate() {
        let plain = LiveSessionLineUpRow(LiveSessionAlignment.Placed(id: "m2", text: "Vendor", offsetMs: 1_990_000))
        XCTAssertEqual(plain.state, .notFound)
        XCTAssertEqual(plain.place, "about 33:10")
        XCTAssertNil(plain.from)
        XCTAssertNil(plain.said)

        var disagreed = LiveSessionAlignment.Placed(id: "m3", text: "Deck", offsetMs: 2_400_000)
        disagreed.matchMs = 600_000
        disagreed.matchScore = 0.55
        disagreed.matchText = "the deck"
        let row = LiveSessionLineUpRow(disagreed)
        XCTAssertEqual(row.state, .setAside)
        XCTAssertTrue(row.place.hasPrefix("about "), "a match that wasn't used doesn't make the place exact")
        XCTAssertTrue(row.stateLine.contains("not used"))
        XCTAssertEqual(row.said, "the deck")

        var set = LiveSessionAlignment.Placed(id: "m4", text: "Mine", offsetMs: 90_000)
        set.source = .listener
        set.listenerMs = 90_000
        let mine = LiveSessionLineUpRow(set)
        XCTAssertEqual(mine.state, .listenerSet)
        XCTAssertEqual(mine.place, "1:30", "the listener's own place is not an estimate")
        XCTAssertEqual(mine.stateLine, "Where you set it")
    }
}
