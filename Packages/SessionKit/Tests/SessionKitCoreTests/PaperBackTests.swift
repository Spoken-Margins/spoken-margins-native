import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// "Send the paper back" (#5603): when the player offers it, the end pill's order, "Fix the words", the "Their paper"
/// mark, and that a marked paper never reaches the notes folder or Readwise. Store-backed checks run on a real SQLite
/// file that is reopened the way a relaunch reopens it.
final class PaperBackTests: XCTestCase {
    private var paths: [String] = []
    private let now = Date(timeIntervalSince1970: 1_777_000_500)
    private let earlier = Date(timeIntervalSince1970: 1_777_000_000)
    private let later = Date(timeIntervalSince1970: 1_777_000_900)

    override func tearDown() {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
        paths = []
        super.tearDown()
    }

    // MARK: The offer's rule

    func testOfferedOnlyOnAMarkedDocumentWithAMarginNotYetSent() {
        func offers(marked: Bool = true, document: Bool = true, assignment: Bool = false, times: [Date] = [Date(timeIntervalSince1970: 1_777_000_100)], sent: Date? = nil) -> Bool {
            PaperBack.offers(isFeedbackPaper: marked, isDocument: document, isAssignment: assignment, ownMarginTimes: times, sentBackAt: sent)
        }
        XCTAssertTrue(offers(), "their paper, a Margin, never sent")
        XCTAssertFalse(offers(marked: false), "a listener's own reading keeps today's end pill")
        XCTAssertFalse(offers(document: false), "an article or podcast has no file to send back")
        XCTAssertFalse(offers(assignment: true), "never on a student's assignment sheet (#6007)")
        XCTAssertFalse(offers(times: []), "nothing to send")
        XCTAssertFalse(offers(times: [earlier], sent: now), "everything was sent")
        XCTAssertFalse(offers(times: [now], sent: now), "a Margin made the moment it was sent went with it")
        XCTAssertTrue(offers(times: [earlier, later], sent: now), "a Margin made after the last send")
    }

    func testADocumentIsAPDFOrAWordFile() {
        XCTAssertTrue(PaperBack.isDocument(mediaType: "pdf", sourceReference: "paper.pdf", sourceReferenceType: "file"))
        XCTAssertTrue(PaperBack.isDocument(mediaType: "text", sourceReference: "Draft 2.docx", sourceReferenceType: "file"))
        XCTAssertTrue(PaperBack.isDocument(mediaType: "text", sourceReference: " DRAFT.DOCX ", sourceReferenceType: "file"))
        XCTAssertTrue(PaperBack.isDocument(mediaType: "text", sourceReference: "notes.pdf.docx", sourceReferenceType: "file"))
        XCTAssertFalse(PaperBack.isDocument(mediaType: "text", sourceReference: "https://example.com/essay", sourceReferenceType: "url"))
        XCTAssertFalse(PaperBack.isDocument(mediaType: "text", sourceReference: "draft.doc", sourceReferenceType: "file"), "the export writes .docx only")
        XCTAssertFalse(PaperBack.isDocument(mediaType: "audio", sourceReference: nil, sourceReferenceType: nil))
    }

    func testFixedWordsAreTrimmedAndNothingIsSavedForEmptyOrUnchangedText() {
        XCTAssertEqual(PaperBack.fixedWords(" Say why the figures matter. ", replacing: "Say why the figure matter."), "Say why the figures matter.")
        XCTAssertNil(PaperBack.fixedWords("   \n ", replacing: "Words."), "empty is not a fix")
        XCTAssertNil(PaperBack.fixedWords("Words. ", replacing: " Words."), "unchanged is not a fix")
        XCTAssertEqual(PaperBack.fixedWords("One.\n\n\n\nTwo.", replacing: "One. Two."), "One.\n\nTwo.", "blank lines become one paragraph break")
        XCTAssertEqual(PaperBack.fixedWords("Ça va: naïve café.", replacing: "Ca va"), "Ça va: naïve café.")
    }

    // MARK: The end pill

    func testTheEndPillOffersRepliesFirstThenThePaperThenYourMargins() {
        XCTAssertEqual(NextMarginPillState.EndShare.decide(replyBack: nil, sessionId: "s", madeMarginsThisListen: true, offersPaperBack: true), .paperBack)
        XCTAssertEqual(NextMarginPillState.EndShare.decide(replyBack: nil, sessionId: "s", madeMarginsThisListen: true, offersPaperBack: false), .yourMargins)
        XCTAssertEqual(NextMarginPillState.EndShare.decide(replyBack: nil, sessionId: "s", madeMarginsThisListen: false, offersPaperBack: true), .paperBack,
                       "Margins from an earlier listen still go back")
        XCTAssertEqual(NextMarginPillState.EndShare.paperBack.title, "Send the paper back")
    }

    func testOnlyThePaperShowsWhilePausedAndEveryShareShowsAtTheEnd() {
        func resolve(_ share: NextMarginPillState.EndShare?, paused: Bool, end: Bool) -> NextMarginPillState {
            NextMarginPillState.resolve(isQuiet: false, nextSkip: nil, hasTimedMargins: false, reachedEnd: end,
                                        secondListen: nil, canStartSecondListen: false, endShare: share, isPaused: paused)
        }
        XCTAssertEqual(resolve(.paperBack, paused: true, end: false), .share(.paperBack), "\"when they finish or stop\"")
        XCTAssertEqual(resolve(.paperBack, paused: false, end: false), .hidden, "playing hides it")
        XCTAssertEqual(resolve(.paperBack, paused: false, end: true), .share(.paperBack))
        XCTAssertEqual(resolve(.yourMargins, paused: true, end: false), .hidden, "Share your Margins still waits for the end")
        XCTAssertEqual(resolve(.yourMargins, paused: false, end: true), .share(.yourMargins))
        XCTAssertEqual(NextMarginPillState.resolve(isQuiet: true, nextSkip: nil, hasTimedMargins: false, reachedEnd: true,
                                                   secondListen: nil, canStartSecondListen: false, endShare: .paperBack, isPaused: true),
                       .off, "a quiet listen keeps its pill")
    }

    // MARK: The mark and the stamp

    func testTheMarkAndTheSentStampSurviveARelaunchAndTheMarkComesOff() throws {
        let path = makePath()
        let (_, engine) = try makeEngine(path: path)

        try engine.setFeedbackPaper(itemId: "paper", true)
        try engine.markPaperSentBack(itemId: "paper")
        var reopened = try SQLiteSessionStore(path: path).loadItem(id: "paper")
        XCTAssertEqual(reopened.feedbackPaper, true)
        XCTAssertTrue(reopened.isKeptOutOfNotes)
        XCTAssertEqual(reopened.paperSentBackAt, now)
        XCTAssertEqual(reopened.title, "Draft 2", "nothing else on the item changes")

        try engine.setFeedbackPaper(itemId: "paper", false)
        reopened = try SQLiteSessionStore(path: path).loadItem(id: "paper")
        XCTAssertNil(reopened.feedbackPaper)
        XCTAssertFalse(reopened.isKeptOutOfNotes)
        XCTAssertNil(try engine.setFeedbackPaper(itemId: "missing", true), "an item that isn't there is left alone")
    }

    func testTheDetailCarriesTheMark() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        try engine.setFeedbackPaper(itemId: "paper", true)
        let detail = try ItemDetailLoader.load(
            id: "paper", store: store, snapshotItemId: nil, snapshotSessionId: nil, placementPasses: SharedMarginPlacementPasses())
        XCTAssertTrue(detail.feedbackPaper)
    }

    func testAnOlderBuildsItemWithoutTheFieldsDecodes() throws {
        let item = Item(id: "old", title: "Old", mediaType: "pdf", text: "", externalReference: nil, status: "ready")
        let json = try JSONEncoder().encode(item)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("feedbackPaper"), "unset fields are not written")
        let decoded = try JSONDecoder().decode(Item.self, from: json)
        XCTAssertNil(decoded.feedbackPaper)
        XCTAssertNil(decoded.paperSentBackAt)
    }

    // MARK: Fix the words

    func testFixingTheWordsChangesWhatTheCommentSaysAndKeepsTheTranscriptAndRecording() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        try store.saveInterjection(margin(words: "Say why the figure matter."))

        XCTAssertTrue(try engine.fixMarginWords(interjectionId: "m1", sessionId: "s1", text: " Say why the figures matter. ", basedOn: "Say why the figure matter."))

        let saved = try loaded(SQLiteSessionStore(path: path))
        XCTAssertEqual(saved.displayText, "Say why the figures matter.")
        XCTAssertEqual(saved.cleanedTranscript, "Say why the figures matter.")
        XCTAssertEqual(saved.transcript, "Say why the figure matter.", "the heard words are kept")
        XCTAssertEqual(saved.audioPath, "interjections/m1.m4a")
        XCTAssertEqual(saved.tidyDecision, MarginTidyDecision(choice: .usedTidy, source: nil, decidedAt: now))
        XCTAssertEqual(MarginTidyCardState.state(for: saved), .used, "its Tidy card offers Use my original words")
        XCTAssertEqual(MarginCommentPlan.commentWords(of: saved), "Say why the figures matter.", "the comment carries the fix")

        _ = try engine.useOriginalWords(interjectionId: "m1", sessionId: "s1")
        XCTAssertEqual(try loaded(SQLiteSessionStore(path: path)).displayText, "Say why the figure matter.", "undo puts the heard words back")
    }

    func testAFixMadeFromWordsThatChangedSinceWritesNothing() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        try store.saveInterjection(margin(words: "New transcript."))
        XCTAssertFalse(try engine.fixMarginWords(interjectionId: "m1", sessionId: "s1", text: "Fixed.", basedOn: "Old transcript."))
        XCTAssertFalse(try engine.fixMarginWords(interjectionId: "m1", sessionId: "s1", text: "  ", basedOn: "New transcript."))
        XCTAssertEqual(try loaded(SQLiteSessionStore(path: path)).displayText, "New transcript.")
    }

    func testAWrittenMarginsFixHasNoTidyAnswer() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        try store.saveInterjection(margin(words: "Typo hre.", kind: .written))
        XCTAssertTrue(try engine.fixMarginWords(interjectionId: "m1", sessionId: "s1", text: "Typo here.", basedOn: "Typo hre."))
        let saved = try loaded(SQLiteSessionStore(path: path))
        XCTAssertEqual(saved.displayText, "Typo here.")
        XCTAssertNil(saved.tidyDecision)
    }

    // MARK: Kept out of notes and Readwise

    func testAMarkedPaperNeverReachesTheNotesFolder() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        try store.saveInterjection(margin(words: "A comment for the student."))
        XCTAssertFalse(try MarginNoteComposer.compose(store: store, content: MarginNoteContent(scope: .all)).notes.isEmpty, "unmarked: today's note")

        try engine.setFeedbackPaper(itemId: "paper", true)
        XCTAssertEqual(try MarginNoteComposer.compose(store: store, content: MarginNoteContent(scope: .all)).notes, [])
        XCTAssertEqual(try GrownNotesComposer.items(store: store).map(\.id), [], "nor the grown notes (#6004)")
    }

    func testAMarkedPaperNeverReachesReadwise() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        try store.saveInterjection(margin(words: "A comment for the student."))
        XCTAssertEqual(try ReadwiseHighlightGatherer.highlights(sessions: store.loadSessions(), repository: store).count, 1)

        try engine.setFeedbackPaper(itemId: "paper", true)
        XCTAssertEqual(try ReadwiseHighlightGatherer.highlights(sessions: store.loadSessions(), repository: store), [])
    }

    // MARK: Helpers

    private func loaded(_ store: SQLiteSessionStore) throws -> Interjection {
        try XCTUnwrap(try store.loadInterjections(sessionId: "s1").first { $0.id == "m1" })
    }

    private func makePath() -> String {
        let path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-paper-back-\(UUID().uuidString).sqlite").path
        paths.append(path)
        return path
    }

    private func makeEngine(path: String) throws -> (SQLiteSessionStore, SessionEngine) {
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(Item(id: "paper", title: "Draft 2", mediaType: "text",
                                text: "The harvest failed. Hunger alone cannot explain the revolts.",
                                externalReference: "Draft 2.docx", status: "ready", externalReferenceType: "file"))
        try store.saveSession(Session(
            id: "s1", itemId: "paper", createdAt: earlier, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "paper", position: Position(), completionPercent: 0, playbackRate: 1
        ))
        let when = now
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone-tablet-online", displayName: "Phone / Tablet Online", capabilities: [
                "sync": ["canonical_persistence"],
                "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"],
            ]),
            repository: store,
            now: { when }
        )
        return (store, engine)
    }

    private func margin(words: String, kind: InterjectionCaptureKind? = nil) -> Interjection {
        Interjection(
            id: "m1", itemId: "paper", sessionId: "s1", targetType: .item, targetId: "paper",
            createdAt: earlier, roughPercent: 40,
            anchor: Anchor(anchorType: .text, startChar: 20, endChar: 40, anchorBefore: "The harvest failed.", anchorAfter: ""),
            audioPath: kind == .written ? nil : "interjections/m1.m4a", audioStatus: kind == .written ? "discarded" : "saved",
            transcriptionStatus: "transcribed", transcript: words, cleanedTranscript: nil, displayText: words, status: "active",
            captureKind: kind
        )
    }
}
