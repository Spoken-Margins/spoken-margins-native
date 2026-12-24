import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// #6854: a silent mark saves a place without touching playback, stays out of every reader of Margins until it is
/// answered, and keeps the passage around a late tap.
final class SilentMarkTests: XCTestCase {
    private var paths: [String] = []

    override func tearDown() {
        for path in paths {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        paths = []
        super.tearDown()
    }

    private final class Clock: @unchecked Sendable {
        var time = 1_000.0
        func now() -> Date { Date(timeIntervalSince1970: time) }
    }

    private let text = "We study how robots learn by doing. Data is the hard part of it. "
        + "More robots always beats a better model. Nobody has shown the opposite yet."

    private func makeStore() throws -> SQLiteSessionStore {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("marks-\(UUID().uuidString).sqlite").path
        paths.append(path)
        return try SQLiteSessionStore(path: path)
    }

    private func playingEngine(_ store: SQLiteSessionStore, clock: Clock) throws -> (SessionEngine, String) {
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "phone-tablet-online", displayName: "Phone",
                capabilities: ["sync": ["canonical_persistence"], "playback": ["realtime_tts"], "timeline": ["chapter_timing"]]),
            repository: store, now: { clock.now() })
        try store.saveItem(Item(id: "article", title: "Robots", mediaType: "article", text: text,
                                 externalReference: nil, status: "ready"))
        let snapshot = try engine.startSession(itemId: "article")
        return (engine, try XCTUnwrap(snapshot.sessionId))
    }

    func testAMarkSavesWithoutPausingAndNoReaderOfMarginsSeesIt() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, sessionId) = try playingEngine(store, clock: clock)
        let before = engine.snapshot
        let mark = try engine.markPlace()

        XCTAssertEqual(engine.snapshot.status, before.status, "a mark never pauses")
        XCTAssertEqual(engine.snapshot.phase, before.phase)
        XCTAssertEqual(try store.activeInterjectionCount(sessionId: sessionId), 0)
        XCTAssertEqual(try store.loadInterjections(sessionId: sessionId).filter { $0.status == "active" }, [])
        XCTAssertEqual(try store.loadUnansweredMarks().map(\.id), [mark.id])
        XCTAssertFalse(mark.hasWordsForTest)
    }

    func testTwoTapsWithinASecondAreOneMarkAndTwoApartStayTwo() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        let first = try engine.markPlace()
        clock.time += 0.5
        XCTAssertEqual(try engine.markPlace(stance: .agree).id, first.id)
        XCTAssertEqual(try store.loadUnansweredMarks().first?.mark?.stance, .agree)
        clock.time += 5
        XCTAssertNotEqual(try engine.markPlace().id, first.id)
        XCTAssertEqual(try store.loadUnansweredMarks().count, 2)
    }

    func testAWrittenAnswerFillsTheSameRecordAndDeleteThenUndoKeepsAMarkAMark() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, sessionId) = try playingEngine(store, clock: clock)
        let mark = try engine.markPlace(stance: .disagree)

        try engine.deleteInterjection(interjectionId: mark.id, sessionId: sessionId)
        XCTAssertEqual(try store.loadUnansweredMarks(), [])
        try engine.restoreInterjection(interjectionId: mark.id, sessionId: sessionId)
        XCTAssertEqual(try store.loadUnansweredMarks().map(\.id), [mark.id])

        clock.time += 100
        try engine.answerMark(id: mark.id, sessionId: sessionId, text: "A better model needs fewer robots.")
        let saved = try XCTUnwrap(store.loadInterjections(sessionId: sessionId).first)
        XCTAssertEqual(saved.id, mark.id)
        XCTAssertEqual(saved.status, "active")
        XCTAssertEqual(saved.displayText, "A better model needs fewer robots.")
        XCTAssertEqual(saved.mark?.stance, .disagree)
        XCTAssertEqual(saved.createdAt, mark.createdAt)
        XCTAssertEqual(saved.mark?.answeredAt, clock.now())
        XCTAssertEqual(try store.loadUnansweredMarks(), [])
    }

    func testAMarkDecodesWithoutItsStanceWhenALaterBuildAddsOne() throws {
        let record = try JSONDecoder().decode(MarginMark.self, from: Data(#"{"stance":"unsure","tappedAtMs":5}"#.utf8))
        XCTAssertNil(record.stance)
        XCTAssertEqual(record.stanceValue, "unsure", "and keeps it when saved again")
    }

    // MARK: - The passage around a late tap

    private func segment(_ id: String, _ start: Int, _ end: Int, _ text: String) -> MediaTimelineSegment {
        MediaTimelineSegment(id: id, startMs: start, endMs: end, text: text)
    }

    private var segments: [MediaTimelineSegment] {
        [segment("a", 0, 3_000, "one two three four five"),
         segment("b", 3_000, 6_000, "six seven eight nine ten"),
         segment("c", 6_000, 7_000, "Yeah, right."),
         segment("d", 7_000, 10_000, "eleven twelve thirteen fourteen fifteen"),
         segment("e", 10_000, 13_000, "sixteen seventeen eighteen nineteen twenty"),
         segment("f", 13_000, 16_000, "the line being spoken right now"),
         segment("g", 16_000, 19_000, "a line nobody has heard yet")]
    }

    func testThePassageKeepsFourFullLinesAndTheOneBeingSpoken() {
        let lines = MarkPassage.lines(in: segments, tappedAtMs: 14_000)
        XCTAssertEqual(lines.map(\.startMs), [0, 3_000, 7_000, 10_000, 13_000], "the filler line is not one of the four")
    }

    func testTheGuessIsTheLastFullLineThatEndedBeforeTheDelay() {
        for (late, expected) in [(13_500, 7_000), (14_000, 10_000), (15_000, 10_000)] {
            let lines = MarkPassage.lines(in: segments, tappedAtMs: late)
            let guess = MarkPassage.guess(lines, tappedAtMs: late)
            XCTAssertEqual(guess.map { lines[$0].startMs }, expected, "tap at \(late)")
        }
        let early = MarkPassage.lines(in: segments, tappedAtMs: 1_000)
        XCTAssertEqual(MarkPassage.guess(early, tappedAtMs: 1_000), 0, "only the line being spoken")
        XCTAssertNil(MarkPassage.guess([], tappedAtMs: 1_000))
    }

    func testAChosenLineSurvivesLateWordsAndTeachesTheDelay() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, sessionId) = try playingEngine(store, clock: clock)
        let mark = try engine.markPlace()
        try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: MarkLineSource(text: text))
        var stored = try XCTUnwrap(store.loadUnansweredMarks().first)
        XCTAssertFalse(try XCTUnwrap(stored.mark?.lines).isEmpty)

        try engine.chooseMarkLine(0, id: mark.id, sessionId: sessionId)
        try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: MarkLineSource(text: text))
        stored = try XCTUnwrap(store.loadUnansweredMarks().first)
        XCTAssertEqual(stored.mark?.markedLine, 0)
        XCTAssertEqual(stored.anchor.startChar, stored.mark?.lines?.first?.startChar)

        XCTAssertEqual(MarkPassage.learnedDelayMs(from: []), MarkPassage.defaultDelayMs)
        XCTAssertEqual(MarkPassage.learnedDelayMs(from: [3_000, 9_000_000, 4_000]), 4_000)
    }

    /// The words for the passage can land after the answer (a spoken answer's own transcription asks for them again).
    func testTheAnswersLineStaysWhenThePassageWordsComeAgainOrLate() throws {
        for linesFirst in [true, false] {
            let store = try makeStore(), clock = Clock()
            let (engine, sessionId) = try playingEngine(store, clock: clock)
            let mark = try engine.markPlace()
            let source = MarkLineSource(segments: segments)
            func stored() throws -> Interjection {
                try XCTUnwrap(store.loadInterjections(sessionId: sessionId).first { $0.id == mark.id })
            }
            var record = try stored()
            record.mark?.tappedAtMs = 14_000
            record.mark?.lines = nil // a mark on audio has no passage until the words arrive
            record.mark?.markedLine = nil
            try store.saveInterjection(record)
            if linesFirst { try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: source) }
            try engine.answerMark(id: mark.id, sessionId: sessionId, text: "one two three four five")
            try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: source)
            try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: source)
            let lines = try XCTUnwrap(stored().mark?.lines)
            XCTAssertEqual(lines[try XCTUnwrap(stored().mark?.markedLine)].startMs, 0, "lines first: \(linesFirst)")
        }
    }

    /// An answer that names no line keeps the line it had, even once the learned delay has changed.
    func testAnAnsweredMarkKeepsItsLineWhenTheDelayChanges() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, sessionId) = try playingEngine(store, clock: clock)
        let mark = try engine.markPlace()
        var record = try XCTUnwrap(store.loadUnansweredMarks().first)
        record.mark?.tappedAtMs = 14_000
        record.mark?.lines = nil
        record.mark?.markedLine = nil
        try store.saveInterjection(record)
        let source = MarkLineSource(segments: segments)
        try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: source)
        let before = try XCTUnwrap(store.loadUnansweredMarks().first?.mark?.markedLine)
        try engine.answerMark(id: mark.id, sessionId: sessionId, text: "Zebras.")
        try engine.fillMarkLines(id: mark.id, sessionId: sessionId, from: source, delayMs: 9_000)
        let after = try XCTUnwrap(store.loadInterjections(sessionId: sessionId).first { $0.id == mark.id })
        XCTAssertEqual(after.mark?.markedLine, before)
    }

    func testARoundLeftForLaterOffersOnlyWhatIsLeftOfIt() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        var made: [Interjection] = []
        for _ in 0..<8 {
            clock.time += 10
            made.append(try engine.markPlace())
        }
        let now = clock.now()
        let first = MarkRound.offered(made, now: now, lastFinished: nil).map(\.id)
        let left = Array(first.dropFirst(2))
        XCTAssertEqual(MarkRound.offered(made.filter { !first.prefix(2).contains($0.id) }, now: now, lastFinished: nil,
                                         pending: first).map(\.id), left)
        XCTAssertEqual(MarkRound.offered(made, now: now, lastFinished: nil, pending: ["gone"]).count, MarkRound.size)
        // Finished, then "Keep going", then "Later": the second round's rest is still offered.
        XCTAssertEqual(MarkRound.offered(made, now: now, lastFinished: now, pending: left).map(\.id), left)
        XCTAssertEqual(MarkRound.offered(made, now: now, lastFinished: now, pending: ["gone"]).count, 0)
    }

    func testAMarkMadeWhileAMarginPlaysSitsAtThatMarginsPlace() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        try store.saveItem(Item(id: "episode", title: "Episode", mediaType: "podcast", text: nil, externalReference: nil,
                                status: "ready", media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/e.mp3",
                                                                 durationMs: 600_000)))
        _ = try engine.startSession(itemId: "episode")
        let there = try engine.markPlace(atMediaTimeMs: 2_000)
        XCTAssertEqual(there.anchor.mediaTimeMs, 2_000)
        XCTAssertEqual(engine.placeOfMargin(id: there.id, sessionId: there.sessionId), 2_000)
    }

    func testTheRoundAsksAtMostFiveDisagreementsAndQuestionsFirstOnceAWeek() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        var made: [Interjection] = []
        for stance in [MarkStance?.none, .agree, .disagree, nil, .question, .agree, nil] {
            clock.time += 10
            made.append(try engine.markPlace(stance: stance))
        }
        let now = clock.now()
        XCTAssertEqual(MarkRound.offered(made, now: now, lastFinished: nil).map(\.id),
                       [made[4], made[2], made[5], made[1], made[6]].map(\.id))
        XCTAssertEqual(MarkRound.offered(made, now: now, lastFinished: now.addingTimeInterval(-6 * 86_400)), [])
        XCTAssertEqual(MarkRound.waiting(made, now: now.addingTimeInterval(29 * 86_400)), [], "four weeks")
    }
}

private extension Interjection {
    var hasWordsForTest: Bool { !(displayText ?? transcript ?? "").isEmpty }
}

extension SilentMarkTests {
    func testAMarkOnTextHasItsSentencesAtOnce() throws {
        let lines = MarkPassage.lines(inText: "We study how robots learn by doing. Data is the hard part of it. "
            + "More robots always beats a better model. Nobody has shown it.", at: 67)
        XCTAssertEqual(lines.lines.last?.text, "More robots always beats a better model.")
        XCTAssertEqual(lines.guess.map { lines.lines[$0].text }, "Data is the hard part of it.", "barely into the next one")
    }
}

extension SilentMarkTests {
    func testAnAnswerByVoiceFlagsTheMicrophoneAndCountsFromTheAnswer() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, sessionId) = try playingEngine(store, clock: clock)
        let mark = try engine.markPlace()
        clock.time += 3 * 86_400
        try engine.beginMarkAnswer(id: mark.id, sessionId: sessionId)
        XCTAssertTrue(engine.isAnsweringMark)
        let saved = try engine.finishMarkAnswer()
        XCTAssertFalse(engine.isAnsweringMark)
        XCTAssertEqual(saved.status, "active")
        XCTAssertEqual(saved.countedAt, clock.now())
        XCTAssertEqual(saved.createdAt, mark.createdAt)
    }
}

extension SilentMarkTests {
    func testTheAnswerPicksALineOnlyWhenOneClearlyFits() {
        let lines = [MarkLine(text: "Data is the hard part of learning."), MarkLine(text: "More robots always beats a better model.")]
        XCTAssertEqual(MarkPassage.line(matching: "I doubt MORE ROBOTS help", in: lines), 1)
        XCTAssertNil(MarkPassage.line(matching: "robots", in: lines), "one shared word is not enough")
        XCTAssertNil(MarkPassage.line(matching: "hard data, more robots", in: lines), "a tie picks nothing")
        XCTAssertNil(MarkPassage.line(matching: "", in: lines))
    }
}

extension SilentMarkTests {
    private var pointLink: MarginReplyLink {
        MarginReplyLink.replying(
            to: MarginPacketIdentity(packageDigest: ImportedCommentaryLayer.aiStopsDigestPrefix + "set", packageScopedId: "stop-1"),
            parentConversationId: nil)
    }

    func testOnlyExactlyAgreeDisagreeQuestionWithNoDefaultIsAPoint() {
        let table: [([String], String?, Bool)] = [
            (["Agree", "Disagree", "Question"], nil, true),
            (["question", "AGREE", "disagree."], nil, true),
            (["Agree", "Disagree", "Question"], "Agree", false),
            (["Agree", "Disagree"], nil, false),
            (["Agree", "Disagree", "Question", "Unsure"], nil, false),
            (["Agreed", "Disagree", "Question"], nil, false),
            ([], nil, false),
        ]
        for (options, standing, isPoint) in table {
            XCTAssertEqual(StopDecision(id: "a", options: options, defaultOption: standing).isPointCheck, isPoint, "\(options)")
        }
        let point = StopDecision(id: "a", options: ["Agree", "Disagree", "Question"])
        XCTAssertEqual(point.pointStance("disagree"), .disagree)
        XCTAssertNil(point.pointStance("I disagree with all of it"))
    }

    func testATappedPointIsAMarginWithItsStanceAndIsAskedAboutUntilTheWordsArrive() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        try store.saveItem(Item(id: "other", title: "Never opened", mediaType: "article", text: text,
                                externalReference: nil, status: "ready"))
        let before = engine.snapshot
        let saved = try engine.savePointAnswer(
            itemId: "other", replyTo: pointLink, stance: .disagree, quote: "Data is the hard part of it.",
            startChar: 37, mediaTimeMs: nil, durationMs: nil)
        XCTAssertEqual(engine.snapshot.itemId, before.itemId, "what is open stays open")
        XCTAssertEqual(engine.snapshot.status, before.status)
        XCTAssertEqual(saved.status, "active")
        XCTAssertNotNil(saved.answersStop)
        XCTAssertEqual(saved.mark?.stance, .disagree)
        XCTAssertEqual(saved.mark?.markedText, "Data is the hard part of it.")
        XCTAssertEqual(saved.displayText, "Disagree")
        XCTAssertEqual(try store.loadUnansweredMarks(), [], "it is a Margin, so no mark list shows it too")
        var waiting = MarkRound.pointsAwaitingWords(try store.loadStopAnswers())
        XCTAssertEqual(waiting.map(\.id), [saved.id])
        XCTAssertEqual(MarkRound.waiting(waiting, now: clock.now()).map(\.id), [saved.id])

        clock.time += 60
        try engine.answerMark(id: saved.id, sessionId: saved.sessionId, text: "Models matter more.")
        let explained = try XCTUnwrap(try store.loadStopAnswers().first)
        XCTAssertEqual(explained.displayText, "Models matter more.")
        XCTAssertEqual(DecisionAnswers.answer(explained).words, "Disagree. Models matter more.")
        waiting = MarkRound.pointsAwaitingWords(try store.loadStopAnswers())
        XCTAssertEqual(waiting, [])
    }

    func testAMarkOnAnItemInRecentlyDeletedIsNeitherListedNorAskedAbout() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        let mark = try engine.markPlace()
        try engine.savePointAnswer(itemId: "article", replyTo: pointLink, stance: .question, quote: "",
                                   startChar: 0, mediaTimeMs: nil, durationMs: nil)
        try store.moveItemToTrash(id: "article")
        XCTAssertEqual(try store.loadUnansweredMarks(), [])
        XCTAssertEqual(try store.loadStopAnswers(), [])
        try store.restoreItem(id: "article")
        XCTAssertEqual(try store.loadUnansweredMarks().map(\.id), [mark.id])
        XCTAssertEqual(try store.loadStopAnswers().count, 1)
    }

    func testDeletingThenUndoingATappedPointLeavesItAMargin() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        let saved = try engine.savePointAnswer(itemId: "article", replyTo: pointLink, stance: .question, quote: "",
                                               startChar: 0, mediaTimeMs: nil, durationMs: nil)
        try engine.deleteInterjection(interjectionId: saved.id, sessionId: saved.sessionId)
        try engine.restoreInterjection(interjectionId: saved.id, sessionId: saved.sessionId)
        XCTAssertEqual(try store.loadStopAnswers().map(\.status), ["active"])
    }

    func testANewerAnswerToTheSamePointEndsTheQuestionAndAgreeNeverAsks() throws {
        let store = try makeStore(), clock = Clock()
        let (engine, _) = try playingEngine(store, clock: clock)
        func tap(_ stance: MarkStance) throws {
            clock.time += 10
            try engine.savePointAnswer(itemId: "article", replyTo: pointLink, stance: stance, quote: "",
                                       startChar: 0, mediaTimeMs: nil, durationMs: nil)
        }
        try tap(.question)
        XCTAssertEqual(MarkRound.pointsAwaitingWords(try store.loadStopAnswers()).count, 1)
        try tap(.agree)
        XCTAssertEqual(MarkRound.pointsAwaitingWords(try store.loadStopAnswers()), [])
    }
}
