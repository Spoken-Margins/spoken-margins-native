import Foundation
import SessionKitPersistence
import XCTest
@testable import SessionKit

/// #5593: missed tries to end a spoken Margin. The save cut takes every repeat of the phrase and a clipped last opener
/// from a Margin the phrase ended; anything else is asked about on the Margin sheet (`MarginEndAttemptTail`). Each row
/// is the Design's table; ordinary speech that holds "and margin" is never cut and never asked about.
final class MarginEndAttemptTailTests: XCTestCase {
    /// One word, and the quiet before it.
    private typealias Spoken = (word: String, pauseBeforeMs: Int)

    /// Words 300 ms long, each `pauseBeforeMs` after the one before (100 ms when not given).
    private func timed(_ spoken: [Spoken]) -> [AlignedTranscriptSegment] {
        var at = 0
        return spoken.enumerated().map { index, item in
            at += item.pauseBeforeMs
            defer { at += 300 }
            return AlignedTranscriptSegment(id: "w\(index)", text: item.word, startMs: at, endMs: at + 300)
        }
    }

    private func plain(_ words: String, pause: Int = 100) -> [Spoken] {
        words.split(separator: " ").map { (String($0), pause) }
    }

    private func words(_ segments: [AlignedTranscriptSegment]) -> [MarginEndPhraseWord] {
        segments.map { MarginEndPhraseWord(text: $0.text, startMs: $0.startMs, endMs: $0.endMs) }
    }

    private func text(_ segments: [AlignedTranscriptSegment]) -> String { segments.map(\.text).joined(separator: " ") }

    /// The owner's own Margin (2026-12-01): "And margin?" twice and a clipped "And", 0.7 s apart.
    private var ownersTail: [AlignedTranscriptSegment] {
        timed(plain("We kept the turbines going.") + [("And", 700), ("margin?", 100), ("And", 700), ("margin?", 100), ("And", 700)])
    }

    // MARK: The Design's table

    func testRow1And2TheOwnersTailIsCutAtSaveAndAskedAboutWhenNotCut() throws {
        let segments = ownersTail
        let cut = try XCTUnwrap(MarginEndPhrase.cut(text: text(segments), words: words(segments)))
        XCTAssertEqual(cut.text, "We kept the turbines going.")
        XCTAssertEqual(cut.keptWordCount, 5)
        XCTAssertNil(MarginEndAttemptTail.find(text: cut.text, segments: Array(segments.prefix(cut.keptWordCount))),
                     "row 1: nothing left to ask about once the save cut ran")

        let tail = try XCTUnwrap(MarginEndAttemptTail.find(text: text(segments), segments: segments), "row 2: Save keeps all, the sheet asks")
        XCTAssertEqual(tail.text, "And margin? And margin? And")
        XCTAssertEqual(tail.tokens, ["and", "margin", "and", "margin", "and"])
        XCTAssertEqual(tail.cut.text, "We kept the turbines going.")
    }

    func testRow3OnePhraseTryIsAskedAbout() throws {
        let segments = timed(plain("We kept going.") + [("stop", 500), ("margin", 100)])
        XCTAssertEqual(MarginEndAttemptTail.find(text: text(segments), segments: segments)?.text, "stop margin")
    }

    func testRow4RepeatsUpToEightSecondsApartAreCutTogether() throws {
        let segments = timed(plain("We kept going.") + [("stop", 500), ("margin", 100), ("stop", 3_000), ("margin", 100)])
        XCTAssertEqual(MarginEndPhrase.cut(text: text(segments), words: words(segments))?.text, "We kept going.")
    }

    func testRow5ATryMoreThanEightSecondsBeforeIsKeptAndAskedAbout() throws {
        let segments = timed(plain("We kept going.") + [("And", 600), ("margin.", 100), ("stop", 9_000), ("margin", 100)])
        let cut = try XCTUnwrap(MarginEndPhrase.cut(text: text(segments), words: words(segments)))
        XCTAssertEqual(cut.text, "We kept going. And margin.")
        let kept = Array(segments.prefix(cut.keptWordCount))
        XCTAssertEqual(MarginEndAttemptTail.find(text: cut.text, segments: kept)?.text, "And margin.")
    }

    func testRows6To8And11And15OrdinarySpeechIsNeitherCutNorAsked() {
        let rows: [(String, [AlignedTranscriptSegment])] = [
            ("6", timed(plain("revenue and margin are important"))),
            ("7", timed(plain("we protect our margins."))),
            ("8 one near miss", timed(plain("We cut costs.") + [("And", 600), ("margins?", 100)])),
            ("11", timed(plain("it goes") + [("in", 600), ("the", 100), ("margin", 100)])),
            ("15", timed(plain("We kept going and"))),
            ("and margin said straight on", timed(plain("Watch revenue and margin"))),
        ]
        for (name, segments) in rows {
            XCTAssertNil(MarginEndAttemptTail.find(text: text(segments), segments: segments), "row \(name)")
            XCTAssertNil(MarginEndPhrase.cut(text: text(segments), words: words(segments)), "row \(name)")
        }
    }

    func testRow9TwoNearMissesAreAskedAboutButNeverCutAtSave() throws {
        let segments = timed(plain("We cut costs.") + [("And", 600), ("margins?", 100), ("And", 600), ("margins?", 100)])
        XCTAssertEqual(MarginEndAttemptTail.find(text: text(segments), segments: segments)?.text, "And margins? And margins?")
        XCTAssertNil(MarginEndPhrase.cut(text: text(segments), words: words(segments)))
    }

    func testRow10ThePhraseAloneLeavesNothing() {
        let segments = timed(plain("stop margin", pause: 1_200))
        XCTAssertNil(MarginEndAttemptTail.find(text: text(segments), segments: segments))
        XCTAssertNil(MarginEndPhrase.cut(text: text(segments), words: words(segments)))
    }

    func testRows12To14TheWordsBeforeThePhraseStay() throws {
        let rows: [([AlignedTranscriptSegment], String)] = [
            (timed(plain("That was the gross margin.") + [("stop", 500), ("margin", 100)]), "That was the gross margin."),
            (timed(plain("Right where it should end.") + [("stop", 500), ("margin", 100)]), "Right where it should end."),
            (timed(plain("We kept going.") + [("STOP-MARGIN!", 500)]), "We kept going."),
        ]
        for (segments, kept) in rows {
            XCTAssertEqual(MarginEndPhrase.cut(text: text(segments), words: words(segments))?.text, kept)
        }
    }

    func testAClippedOpenerCountsOnlyAfterAPhraseAndOnlyAsTheLastWord() {
        // "and" after a near miss is not a clipped try; neither is one after ordinary words.
        let afterNearMiss = timed(plain("We cut costs.") + [("And", 600), ("margins?", 100), ("And", 700)])
        XCTAssertNil(MarginEndPhrase.cut(text: text(afterNearMiss), words: words(afterNearMiss)))
        // A clipped opener inside one word with the phrase ("margin-and") is not its own word.
        let joined = timed(plain("We kept going.") + [("stop", 500), ("margin-and", 100)])
        XCTAssertNil(MarginEndPhrase.cut(text: text(joined), words: words(joined)))
    }

    func testTheLiveRuleStillTakesOnlyRepeatsWithinTheConfirmingSecond() throws {
        // `trailingPhrase` (the live rule) is unchanged: a repeat 3 s later is a new phrase, not part of the run.
        let segments = timed(plain("We kept going.") + [("stop", 500), ("margin", 100), ("stop", 3_000), ("margin", 100)])
        let match = try XCTUnwrap(MarginEndPhrase.trailingPhrase(in: words(segments)))
        XCTAssertEqual(match.firstWordIndex, 5)
    }

    // MARK: When the sheet asks

    private func margin(_ segments: [AlignedTranscriptSegment], id: String = "m1") -> Interjection {
        let spoken = text(segments)
        var margin = Interjection(
            id: id, itemId: "item-text", sessionId: "session-A", targetType: .item, targetId: "item-text",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), roughPercent: 40,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 7, anchorBefore: "Source.", anchorAfter: ""),
            audioPath: "interjections/\(id).m4a", audioStatus: "saved", transcriptionStatus: "transcribed",
            transcript: spoken, cleanedTranscript: nil, displayText: spoken, status: "active"
        )
        margin.alignedTranscript = AlignedInterjectionTranscript(text: spoken, segments: segments)
        return margin
    }

    func testTheSheetAsksOnlyAboutAnActiveSpokenMarginWithWordsAndItsRecording() {
        let base = margin(ownersTail)
        XCTAssertNotNil(MarginEndAttemptTail.find(interjection: base, audioFileExists: true))
        XCTAssertNil(MarginEndAttemptTail.find(interjection: base, audioFileExists: false), "no recording to keep aligned")
        var cases: [(String, Interjection)] = []
        var written = base; written.captureKind = .written; cases.append(("written", written))
        var deleted = base; deleted.status = "deleted"; cases.append(("deleted", deleted))
        var pending = base; pending.transcriptionStatus = "pending"; cases.append(("pending", pending))
        var untimed = base; untimed.alignedTranscript = nil; cases.append(("no word timings", untimed))
        var noAudio = base; noAudio.audioPath = nil; cases.append(("no audio path", noAudio))
        for (name, item) in cases {
            XCTAssertNil(MarginEndAttemptTail.find(interjection: item, audioFileExists: true), name)
        }
    }

    func testLeaveInIsRememberedUntilTheTailsWordsChange() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "leave-ins-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "leave-ins.json")
        let base = margin(ownersTail)
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: base, audioFileExists: true))
        MarginEndTailLeaveIns(fileURL: file).leaveIn(sessionId: "session-A", interjectionId: "m1", tailTokens: tail.tokens)

        let relaunched = MarginEndTailLeaveIns(fileURL: file)
        XCTAssertNil(MarginEndAttemptTail.find(interjection: base, audioFileExists: true, leftIn: relaunched.all), "survives a relaunch")
        // A Retry Transcription that writes another tail asks again.
        let retried = margin(timed(plain("We kept the turbines going.") + [("stop", 700), ("margin", 100)]))
        XCTAssertNotNil(MarginEndAttemptTail.find(interjection: retried, audioFileExists: true, leftIn: relaunched.all))
        // Another Margin with the same words is asked about too.
        XCTAssertNotNil(MarginEndAttemptTail.find(interjection: margin(ownersTail, id: "m2"), audioFileExists: true, leftIn: relaunched.all))
    }

    // MARK: What Remove writes

    func testRemoveTrimsTheTranscriptItsTimingsAndTheShownWords() throws {
        let base = margin(ownersTail)
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: base, audioFileExists: true))
        let after = try XCTUnwrap(tail.wordsAfterRemoving(from: .init(base)))
        XCTAssertEqual(after.transcript, "We kept the turbines going.")
        XCTAssertEqual(after.displayText, "We kept the turbines going.")
        XCTAssertEqual(after.alignedTranscript?.segments.map(\.text), ["We", "kept", "the", "turbines", "going."])
        XCTAssertEqual(after.alignedTranscript?.text, "We kept the turbines going.")
        XCTAssertNil(after.cleanedTranscript)
        XCTAssertLessThanOrEqual(tail.cut.cutAtMs, ownersTail[5].startMs)
        XCTAssertGreaterThanOrEqual(tail.cut.cutAtMs, ownersTail[4].endMs)
    }

    func testATidyTextInUseIsTrimmedWhenItsEndMatchesAndLeftAloneWhenNot() throws {
        var used = margin(ownersTail)
        used.cleanedTranscript = "We kept the turbines going. And margin? And margin?"
        used.displayText = used.cleanedTranscript
        used.tidyDecision = MarginTidyDecision(choice: .usedTidy, source: .fillers, decidedAt: Date(timeIntervalSince1970: 1))
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: used, audioFileExists: true))
        XCTAssertEqual(tail.tidy, .init(kept: "We kept the turbines going.", text: "And margin? And margin?"))
        let after = try XCTUnwrap(tail.wordsAfterRemoving(from: .init(used)))
        XCTAssertEqual(after.cleanedTranscript, "We kept the turbines going.")
        XCTAssertEqual(after.displayText, "We kept the turbines going.")
        XCTAssertEqual(after.transcript, "We kept the turbines going.")

        var otherEnd = used
        otherEnd.cleanedTranscript = "We kept the turbines running."
        otherEnd.displayText = otherEnd.cleanedTranscript
        let unmatched = try XCTUnwrap(MarginEndAttemptTail.find(interjection: otherEnd, audioFileExists: true))
        XCTAssertNil(unmatched.tidy)
        let kept = try XCTUnwrap(unmatched.wordsAfterRemoving(from: .init(otherEnd)))
        XCTAssertEqual(kept.cleanedTranscript, "We kept the turbines running.", "an approved tidy is never wiped")
        XCTAssertEqual(kept.displayText, "We kept the turbines running.")
        XCTAssertEqual(kept.transcript, "We kept the turbines going.", "the transcript and the recording still lose the tries")

        // A used tidy shown with no `displayText` (the shown words fall back to it) is not swapped for the transcript.
        var noDisplay = otherEnd
        noDisplay.displayText = nil
        let fallback = try XCTUnwrap(MarginEndAttemptTail.find(interjection: noDisplay, audioFileExists: true))
        let afterFallback = try XCTUnwrap(fallback.wordsAfterRemoving(from: .init(noDisplay)))
        XCTAssertNil(afterFallback.displayText)
        XCTAssertEqual(afterFallback.cleanedTranscript, "We kept the turbines running.")
    }

    func testRemoveAndUndoGoThroughTheStoreAndAStaleTailWritesNothing() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "end-tail-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (store, engine) = try makeEngine(path: path)
        let base = margin(ownersTail)
        try store.saveInterjection(base)
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: base, audioFileExists: true))
        let before = MarginEndAttemptTail.Words(base)

        XCTAssertTrue(try engine.removeEndTail(interjectionId: "m1", sessionId: "session-A", tail: tail, before: before))
        let removed = try XCTUnwrap(try SQLiteSessionStore(path: path).loadInterjections(sessionId: "session-A").first)
        XCTAssertEqual(removed.transcript, "We kept the turbines going.")
        XCTAssertEqual(removed.alignedTranscript?.segments.count, 5)
        XCTAssertEqual(removed.audioPath, base.audioPath)
        XCTAssertFalse(try engine.removeEndTail(interjectionId: "m1", sessionId: "session-A", tail: tail, before: before),
                       "a second tap writes nothing")

        XCTAssertTrue(try engine.putBackEndTail(interjectionId: "m1", sessionId: "session-A", before: before, after: MarginEndAttemptTail.Words(removed)))
        let restored = try XCTUnwrap(try SQLiteSessionStore(path: path).loadInterjections(sessionId: "session-A").first)
        XCTAssertEqual(restored, base, "Undo puts every field back")

        // Words that changed since the tail was found (a transcription landed) are never cut by it.
        _ = try store.updateInterjection(id: "m1", sessionId: "session-A") { $0.transcript = "Heard again" }
        XCTAssertFalse(try engine.removeEndTail(interjectionId: "m1", sessionId: "session-A", tail: tail, before: before))
        XCTAssertEqual(try store.loadInterjections(sessionId: "session-A").first?.transcript, "Heard again")
    }

    private func makeEngine(path: String) throws -> (SQLiteSessionStore, SessionEngine) {
        let store = try SQLiteSessionStore(path: path)
        let item = Item(id: "item-text", title: "Text", mediaType: "text", text: "Source.", externalReference: nil, status: "ready")
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "session-A", itemId: item.id, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
            currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1
        ))
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone-tablet-online", displayName: "Phone / Tablet Online", capabilities: [
                "sync": ["canonical_persistence"],
                "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"],
            ]),
            repository: store,
            now: { Date(timeIntervalSince1970: 1_700_000_500) }
        )
        return (store, engine)
    }
}
