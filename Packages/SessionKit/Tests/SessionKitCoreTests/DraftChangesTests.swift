import Foundation
import XCTest
@testable import SessionKit

/// "Hear what changed" (#6006): which passages of a new draft changed against the draft before it, what plays for each,
/// which earlier Margins asked for each, the run that plays them, and the draft rules for pastes and PDFs.
final class DraftChangesTests: XCTestCase {
    private let earlier = """
    The towpath runs east from the lock. It is four miles to the village. \
    The canal was dug in 1790 by men from the north. They worked for nine years. \
    Every March the water rises over the path. The village plans its year around it. \
    Mara found the boat where her father had left it. She tied the line twice.
    """

    private func passage(_ phrase: String, in text: String) -> String {
        let chars = Array(text)
        let range = changeRange(of: phrase, in: text)
        return String(chars[range])
    }

    private func changeRange(of phrase: String, in text: String) -> Range<Int> {
        let start = text.distance(from: text.startIndex, to: text.range(of: phrase)!.lowerBound)
        return start..<(start + phrase.count)
    }

    private func offset(of phrase: String, in text: String) -> Int { changeRange(of: phrase, in: text).lowerBound }

    private func margin(_ id: String, at phrase: String, in text: String, spoken: Bool = false) -> Interjection {
        let start = offset(of: phrase, in: text)
        let end = SentenceEdge.nextEnd(in: Array(text), after: start)
        return Interjection(
            id: id, itemId: "draft1", sessionId: "s", targetType: .item, targetId: "draft1", createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: start, endChar: end, anchorBefore: "",
                           anchorAfter: String(text.dropFirst(start).prefix(200))),
            audioPath: spoken ? "margin.m4a" : nil, audioStatus: spoken ? "ready" : "none", transcriptionStatus: "none",
            transcript: spoken ? "Do we need the whole history?" : nil, cleanedTranscript: nil,
            displayText: spoken ? nil : "Cut this?", status: "active")
    }

    // MARK: Added, removed, moved, lightly edited

    func testANewSentenceIsANewPassageAndPlaysWithTheSentenceBefore() {
        let later = earlier.replacingOccurrences(
            of: "They worked for nine years. ", with: "They worked for nine years. Three of them drowned in the cut. ")
        let changes = DraftChanges.compare(earlier: earlier, later: later)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].kind, .added)
        XCTAssertEqual(String(Array(later)[changes[0].start..<changes[0].end]), "Three of them drowned in the cut.")
        XCTAssertEqual(changes[0].playStart, offset(of: "They worked", in: later))
        XCTAssertEqual(changes[0].playEnd, changes[0].end)
    }

    func testARemovedSentenceIsACutThatPlaysTheSentencesEitherSideOfTheSeam() {
        let later = earlier.replacingOccurrences(of: "They worked for nine years. ", with: "")
        let changes = DraftChanges.compare(earlier: earlier, later: later)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].kind, .cut)
        XCTAssertEqual(changes[0].start, changes[0].end)
        let played = String(Array(later)[changes[0].playStart..<changes[0].playEnd])
        XCTAssertEqual(played, "The canal was dug in 1790 by men from the north. Every March the water rises over the path.")
    }

    func testAMovedSentenceIsMovedHere() {
        let later = earlier
            .replacingOccurrences(of: "She tied the line twice.", with: "")
            .replacingOccurrences(of: "The towpath runs east", with: "She tied the line twice. The towpath runs east")
        let changes = DraftChanges.compare(earlier: earlier, later: later)
        XCTAssertEqual(changes.map(\.kind), [.moved])
        XCTAssertEqual(changes[0].start, 0)
    }

    func testALightEditIsRewrittenNotANewPassage() {
        let later = earlier.replacingOccurrences(of: "It is four miles to the village.", with: "It is five miles to the village.")
        let changes = DraftChanges.compare(earlier: earlier, later: later)
        XCTAssertEqual(changes.map(\.kind), [.rewritten])
        XCTAssertEqual(passage("It is five miles to the village.", in: later), String(Array(later)[changes[0].start..<changes[0].end]))
    }

    func testAOneWordEditInAShortSentenceIsStillRewritten() {
        let later = earlier.replacingOccurrences(of: "She tied the line twice.", with: "She tied it twice.")
        XCTAssertEqual(DraftChanges.compare(earlier: earlier, later: later).map(\.kind), [.rewritten])
    }

    func testNeighbouringChangesWithOneUnchangedSentenceBetweenAreOneChange() {
        let later = earlier
            .replacingOccurrences(of: "It is four miles", with: "It is five miles")
            .replacingOccurrences(of: "They worked for nine years.", with: "They worked for nearly nine long years.")
        // Changed, unchanged ("The canal was dug…"), changed: one change.
        let changes = DraftChanges.compare(earlier: earlier, later: later)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].kind, .rewritten)
    }

    func testChangesFarApartStaySeparateAndInOrder() {
        let later = earlier
            .replacingOccurrences(of: "It is four miles", with: "It is five miles")
            .replacingOccurrences(of: "She tied the line twice.", with: "She tied the line three times.")
        let changes = DraftChanges.compare(earlier: earlier, later: later)
        XCTAssertEqual(changes.count, 2)
        XCTAssertLessThan(changes[0].playEnd, changes[1].playStart + 1)
    }

    // MARK: Not changes

    func testPunctuationCaseAndSpacingAloneAreNoChange() {
        let later = earlier.uppercased().replacingOccurrences(of: ". ", with: ".  ")
        XCTAssertEqual(DraftChanges.compare(earlier: earlier, later: later), [])
    }

    func testAPDFsReflowedLinesAndHyphenatedLineBreaksAreNoChange() {
        let reflowed = """
        The towpath runs east from the lock. It is four miles to the vil-
        lage. The canal was dug in 1790 by men from the north. They worked
        for nine years. Every March the water rises over the path. The village
        plans its year around it. Mara found the boat where her father had left
        it. She tied the line twice.
        """
        XCTAssertEqual(DraftChanges.compare(earlier: earlier, later: reflowed), [])
    }

    func testRepeatedSentencesPairInOrder() {
        let text = "Yes. The tide came in. Yes. The tide went out."
        XCTAssertEqual(DraftChanges.compare(earlier: text, later: text), [])
        let later = "Yes. The tide came in. Yes. The tide went out. Yes."
        XCTAssertEqual(DraftChanges.compare(earlier: text, later: later).map(\.kind), [.added])
    }

    // MARK: The Margins that asked

    func testARevisedMarginIsAttachedToTheChangeThatRewroteItsPassage() {
        let asked = margin("asked", at: "The canal was dug", in: earlier, spoken: true)
        let untouched = margin("untouched", at: "Mara found the boat", in: earlier)
        let later = earlier.replacingOccurrences(
            of: "The canal was dug in 1790 by men from the north.", with: "The canal was dug in 1790.")
        let plan = DraftChanges.plan(earlierId: "draft1", earlierNumber: 1, earlierText: earlier,
                                     earlierMargins: [asked, untouched], laterText: later)
        XCTAssertEqual(plan.revisedMarginIds, ["asked"])
        XCTAssertEqual(plan.changes.map(\.askingMarginIds), [["asked"]])
        XCTAssertEqual(plan.askingMargins["asked"]?.isSpoken, true)
        XCTAssertEqual(plan.askingMargins["asked"]?.words, "Do we need the whole history?")
        XCTAssertEqual(plan.earlierMarginCount, 2)
        XCTAssertEqual(plan.stripMarks.map(\.asked), [true])
        XCTAssertEqual(plan.stripAccessibilityLabel, "1 change, 1 Margin on revised passages")
    }

    func testAMarginOnACutPassageIsAttachedToTheCut() {
        let asked = margin("asked", at: "They worked", in: earlier)
        let later = earlier.replacingOccurrences(of: "They worked for nine years. ", with: "")
        let plan = DraftChanges.plan(earlierId: "d1", earlierNumber: 1, earlierText: earlier, earlierMargins: [asked], laterText: later)
        XCTAssertEqual(plan.changes.map(\.kind), [.cut])
        XCTAssertEqual(plan.changes[0].askingMarginIds, ["asked"])
        XCTAssertEqual(plan.askingMargins["asked"]?.isSpoken, false)
    }

    // MARK: The offer

    func testTheRunIsOfferedForSomeChangesButNotForARewriteOrNoChange() {
        let small = earlier.replacingOccurrences(of: "four miles", with: "five miles")
        XCTAssertTrue(DraftChanges.plan(earlierId: "a", earlierNumber: 1, earlierText: earlier, earlierMargins: [], laterText: small).isOffered)
        XCTAssertFalse(DraftChanges.plan(earlierId: "a", earlierNumber: 1, earlierText: earlier, earlierMargins: [], laterText: earlier).isOffered)
        let rewrite = "Nothing of the old draft is left. A new story starts here. It has its own boat and its own river."
        XCTAssertFalse(DraftChanges.plan(earlierId: "a", earlierNumber: 1, earlierText: earlier, earlierMargins: [], laterText: rewrite).isOffered)
    }

    func testMinutesAreAtLeastOneAndShrinkAtHigherSpeed() {
        let longEarlier = Array(repeating: earlier, count: 30).joined(separator: "\n\n")
        let added = (1...40).map { "This is new sentence number \($0) and it says a good deal more than before." }.joined(separator: " ")
        let later = longEarlier + "\n\n" + added
        let plan = DraftChanges.plan(earlierId: "a", earlierNumber: 1, earlierText: longEarlier, earlierMargins: [], laterText: later)
        XCTAssertGreaterThanOrEqual(plan.minutes(playbackSpeed: 1), 2)
        XCTAssertLessThan(plan.minutes(playbackSpeed: 2), plan.minutes(playbackSpeed: 1))
        XCTAssertEqual(plan.buttonTitle(), "Hear what changed · \(plan.minutes()) min")
    }

    /// About 8,000 sentences, most of them repeats: one renamed heading is one change. The comparison is a table lookup and
    /// a longest increasing run, close to linear; no clock is read here (#4573).
    func testAVeryLongDraftWithRepeatsFindsTheOneChange() {
        let paragraph = (1...20).map { "Sentence \($0) of a long chapter about rivers, boats and the people on them." }.joined(separator: " ")
        let long = (1...400).map { "Chapter \($0). " + paragraph }.joined(separator: "\n\n") // about 8,000 sentences
        let later = long.replacingOccurrences(of: "Chapter 200. ", with: "Chapter two hundred, renamed. ")
        let changes = DraftChanges.compare(earlier: long, later: later)
        XCTAssertEqual(changes.count, 1)
    }

    // MARK: The run

    func testARunStartedPastItsFirstChangeWaitsForItsOwnBackwardSeek() {
        var run = DraftChangesRun(itemId: "d2", changes: [change(100, 200), change(1_000, 1_100)])!
        XCTAssertEqual(run.start(), .goTo(index: 0, offset: 100))
        XCTAssertEqual(run.observe(offset: 5_000), .keepPlaying, "a stale tick from before the seek")
        XCTAssertEqual(run.observe(offset: 120), .keepPlaying)
        XCTAssertEqual(run.index, 0)
    }

    func testTheDraftEndingUnderTheLastChangeFinishesTheRun() {
        var run = DraftChangesRun(itemId: "d2", changes: [change(100, 200), change(1_000, 1_100)])!
        _ = run.start()
        XCTAssertFalse(run.sourceEnded(), "not on the last change yet")
        XCTAssertEqual(run.next(), .goTo(index: 1, offset: 1_000))
        XCTAssertTrue(run.sourceEnded())
        XCTAssertTrue(run.isFinished)
        XCTAssertEqual(run.title, "That's all 2 changes")
    }

    private func change(_ start: Int, _ end: Int, kind: DraftChange.Kind = .rewritten) -> DraftChange {
        DraftChange(kind: kind, start: start, end: end, playStart: start, playEnd: end)
    }

    func testTheRunGoesToEachChangeAndFinishesAfterTheLast() {
        var run = DraftChangesRun(itemId: "d2", changes: [change(100, 200), change(1_000, 1_100)])!
        XCTAssertEqual(run.start(), .goTo(index: 0, offset: 100))
        XCTAssertEqual(run.eyebrow, "What changed · 1 of 2")
        XCTAssertEqual(run.observe(offset: 0), .keepPlaying, "the seek has not shown yet")
        XCTAssertEqual(run.observe(offset: 100), .keepPlaying)
        XCTAssertEqual(run.observe(offset: 190), .keepPlaying)
        XCTAssertEqual(run.observe(offset: 205), .goTo(index: 1, offset: 1_000))
        XCTAssertEqual(run.observe(offset: 1_050), .keepPlaying)
        XCTAssertEqual(run.observe(offset: 1_101), .finish)
        XCTAssertTrue(run.isFinished)
        XCTAssertEqual(run.title, "That's all 2 changes")
    }

    func testNextChangeGoesNowAndFinishesAfterTheLast() {
        var run = DraftChangesRun(itemId: "d2", changes: [change(100, 200), change(1_000, 1_100)])!
        _ = run.start()
        XCTAssertEqual(run.next(), .goTo(index: 1, offset: 1_000))
        XCTAssertEqual(run.announcement, "Change 2 of 2, rewritten")
        XCTAssertEqual(run.next(), .finish)
    }

    func testAJumpOutsideEveryChangeLeavesTheRunAndIntoAnotherChangeFollowsIt() {
        var run = DraftChangesRun(itemId: "d2", changes: [change(100, 200), change(1_000, 1_100), change(2_000, 2_100)])!
        _ = run.start()
        XCTAssertEqual(run.observe(offset: 120), .keepPlaying)
        XCTAssertEqual(run.observe(offset: 2_010), .keepPlaying)
        XCTAssertEqual(run.index, 2)
        XCTAssertEqual(run.observe(offset: 500), .leave)
    }

    func testChangesThatTouchFlowWithoutASeek() {
        var run = DraftChangesRun(itemId: "d2", changes: [change(100, 200), change(200, 300)])!
        _ = run.start()
        _ = run.observe(offset: 150)
        XCTAssertEqual(run.observe(offset: 210), .keepPlaying)
        XCTAssertEqual(run.index, 1)
    }

    func testNoRunWithNothingToPlay() {
        XCTAssertNil(DraftChangesRun(itemId: "d2", changes: []))
    }

    // MARK: Draft rules for pastes and PDFs

    private func candidate(_ id: String, title: String, text: String, pdf: Bool = false) -> DraftCandidate {
        DraftCandidate(id: id, title: title, fileNameStem: nil, text: text, createdAt: Date(timeIntervalSince1970: 0),
                       isDeleted: false, isPDF: pdf)
    }

    private func decide(_ text: String, title: String, _ candidates: [DraftCandidate], pdf: Bool = false) -> DraftMatch.Decision {
        let members = candidates.map { DraftChainMember(id: $0.id, createdAt: $0.createdAt, isDeleted: $0.isDeleted) }
        return DraftMatch.decide(text: text, title: title, fileNameStem: nil, candidates: candidates,
                                 chains: DraftChains(links: [], members: members), isPDF: pdf)
    }

    func testAPasteUnderAnotherNameWithMostOfTheWordsIsAskedAboutNeverLinked() {
        let later = earlier.replacingOccurrences(of: "four miles", with: "five miles")
        XCTAssertEqual(decide(later, title: "Chapter 3, tighter", [candidate("d1", title: "The Long Way Round", text: earlier)]),
                       .askSimilar(about: "d1"))
    }

    func testAPasteSharingFewWordsWithAnythingIsSeparate() {
        let other = "A different essay entirely, about bees and the long winter they sleep through."
        XCTAssertEqual(decide(other, title: "Bees", [candidate("d1", title: "The Long Way Round", text: earlier)]), .separate)
    }

    func testAPDFIsOnlyEverAskedAboutNeverLinkedOrReopened() {
        let revised = earlier.replacingOccurrences(of: "four miles", with: "five miles")
        // Same title, mostly the same words: a text file would be linked; a PDF is asked about.
        XCTAssertEqual(decide(revised, title: "Canal", [candidate("p1", title: "Canal", text: earlier, pdf: true)], pdf: true),
                       .ask(about: "p1"))
        // The very same words: a text file is reopened; a PDF is a new item, asked about (#6014).
        XCTAssertEqual(decide(earlier, title: "Canal", [candidate("p1", title: "Canal", text: earlier, pdf: true)], pdf: true),
                       .ask(about: "p1"))
        // A text draft of a PDF is asked about too.
        XCTAssertEqual(decide(revised, title: "Canal", [candidate("p1", title: "Canal", text: earlier, pdf: true)]),
                       .ask(about: "p1"))
    }

    func testPastesAndFilePDFsTakePartButWebPagesDoNot() {
        func item(_ type: String, _ media: String) -> Item {
            Item(id: "x", title: "t", mediaType: media, text: "t", externalReference: nil, status: "ready", externalReferenceType: type)
        }
        XCTAssertTrue(DraftMatch.takesPart(item("file", "text")))
        XCTAssertTrue(DraftMatch.takesPart(item("file", "pdf")))
        XCTAssertFalse(DraftMatch.takesPart(item("url", "text")))
        XCTAssertFalse(DraftMatch.takesPart(item("url", "pdf")))
        XCTAssertFalse(DraftMatch.takesPart(item("file", "audio")))
        // A PDF fetched from the web is filed as "file" too, but it is someone else's paper (review on #6006).
        func pdf(_ reference: String?) -> Item {
            Item(id: "x", title: "t", mediaType: "pdf", text: "t", externalReference: reference, status: "ready", externalReferenceType: "file")
        }
        XCTAssertFalse(DraftMatch.takesPart(pdf("https://arxiv.org/pdf/1234.pdf")))
        XCTAssertFalse(DraftMatch.takesPart(pdf("HTTP://example.com/current.pdf")))
        XCTAssertTrue(DraftMatch.takesPart(pdf("shared-file://Paper.pdf")))
        XCTAssertTrue(DraftMatch.takesPart(pdf(nil)))
    }

    /// A draft that grew keeps the earlier draft's words: under another name it is still asked about (audit on #6483).
    func testADraftThatGrewUnderAnotherNameIsAskedAbout() {
        let grown = earlier + "\n\n" + earlier.replacingOccurrences(of: "canal", with: "towpath")
        XCTAssertEqual(decide(grown, title: "Chapter 3, longer", [candidate("d1", title: "The Long Way Round", text: earlier)]),
                       .askSimilar(about: "d1"))
    }

    /// The same PDF file shared again while its reader holds it, with a newer extraction's words: it gets an edition of its
    /// own, but the same bytes are the same PDF (#6014), never a question about being a new draft of itself (audit on #6483).
    func testTheSamePDFSharedAgainWhileItsReaderHoldsItIsNotAskedAbout() throws {
        func document(_ body: String, version: Int) -> StructuredDocument {
            StructuredDocumentBuilder.build(lines: [
                .init(text: "Paper", role: .title, pageIndex: 0),
                .init(text: body, role: .body, pageIndex: 0),
            ], engine: "test", version: version, pageCount: 1, sourceSHA256: String(repeating: "cd", count: 32))
        }
        let older = document("We measured sleep in children over two winters in four towns.", version: 1)
        let newer = document("We measured sleep in children over two winters, in four towns.", version: 2)
        let repository = InMemorySessionRepository()
        func handoff(_ doc: StructuredDocument) -> BrowserTextHandoff {
            BrowserTextHandoff(captureMode: .markdownFile, source: .init(url: "shared-file://share-sheet/Paper.pdf", title: "Paper"),
                               text: doc.text, contentFormat: .plainText)
        }
        let first = BrowserTextImporter(repository: repository, openItemIds: [], isPlaybackActive: false, publisherPlayback: [:])
        guard case .records(let item, _, _, _) = try first.outcomeAndPersist(handoff(older), structuredDocument: older, upgrade: .skip) else {
            return XCTFail("expected records")
        }
        let held = BrowserTextImporter(repository: repository, openItemIds: [item.id], isPlaybackActive: true, publisherPlayback: [:])
        let again = try held.outcomeAndPersistWithDraft(handoff(newer), structuredDocument: newer, upgrade: .skip)
        guard case .records(let edition, _, _, _) = again.outcome else { return XCTFail("expected records") }
        XCTAssertNotEqual(edition.id, item.id, "the held reader keeps its row; the newer words get an edition")
        XCTAssertNil(again.draft?.link, "no draft question about the same file")
    }

    /// A live session's transcript is "manual" text too, but it is no one's draft; only text pasted in the app is.
    func testOnlyTextPastedInTheAppTakesPartNotALiveSessionsTranscript() {
        func manual(_ reference: String?) -> Item {
            Item(id: "x", title: "t", mediaType: "text", text: "t", externalReference: reference, status: "ready", externalReferenceType: "manual")
        }
        XCTAssertTrue(DraftMatch.takesPart(manual(DraftMatch.manualPasteReference)))
        XCTAssertFalse(DraftMatch.takesPart(manual("live-session")))
        XCTAssertFalse(DraftMatch.takesPart(manual(nil)))
        XCTAssertFalse(DraftMatch.takesPart(referenceType: "file", mediaType: "pdf", reference: "https://arxiv.org/pdf/1.pdf"))
    }

    func testTheChangesCardWaitsForAFriendsCardOrAFootnoteAndHoldsTheSlotFromTheSpeechAsk() {
        XCTAssertTrue(NowPinnedSlot(friendsMarginCardShowing: false, footnoteCardShowing: false, recordingIsLocked: false).isFreeForDraftChanges)
        XCTAssertFalse(NowPinnedSlot(friendsMarginCardShowing: true, footnoteCardShowing: false, recordingIsLocked: false).isFreeForDraftChanges)
        XCTAssertFalse(NowPinnedSlot(friendsMarginCardShowing: false, footnoteCardShowing: true, recordingIsLocked: false).isFreeForDraftChanges)
        XCTAssertFalse(NowPinnedSlot(friendsMarginCardShowing: false, footnoteCardShowing: false, recordingIsLocked: false,
                                     draftChangesCardShowing: true).isFreeForSpeechAsk)
    }

    func testTheAskedForWordsBannerNamesTheOtherDocument() {
        XCTAssertEqual(AddedToLibraryConfirmation.message(for: .askedSimilar(otherItemId: "d1", otherTitle: "The Long Way Round"),
                                                          title: "Chapter 3, tighter"),
                       "Added Chapter 3, tighter. It reads like a new draft of The Long Way Round.")
        XCTAssertEqual(AddedToLibraryConfirmation.action(for: .askedSimilar(otherItemId: "d1", otherTitle: "x")), .open)
    }

    func testALinkWithAReasonRoundTripsAndOneWithoutReadsAsSameTitle() throws {
        let link = DraftLink(itemId: "b", previousItemId: "a", state: .asked, decidedBy: .match,
                             at: Date(timeIntervalSince1970: 0), reason: .similarWords)
        let data = try JSONEncoder().encode(link)
        XCTAssertEqual(try JSONDecoder().decode(DraftLink.self, from: data).reason, .similarWords)
        let old = #"{"itemId":"b","previousItemId":"a","state":"asked","decidedBy":"match","at":0}"#
        XCTAssertNil(try JSONDecoder().decode(DraftLink.self, from: Data(old.utf8)).reason)
        let question = DraftDetail.Question(otherId: "a", otherTitle: "A", otherAddedAt: nil, otherTextCharacterCount: nil,
                                            otherMarginCount: 0, wouldBeNumber: 2, reason: .similarWords, sameWordsShare: 0.816)
        XCTAssertEqual(question.eyebrow, "Looks like a new draft")
        XCTAssertEqual(question.sameWordsLine, "82% the same words")
        // A same-title question says what is true at any share: a PDF is asked about however close it is (audit on #6483).
        func line(_ share: Double?) -> String {
            DraftDetail.Question(otherId: "d1", otherTitle: "Thesis", otherAddedAt: nil, otherTextCharacterCount: 10,
                                 otherMarginCount: 0, wouldBeNumber: 2, sameWordsShare: share).sameWordsLine
        }
        XCTAssertEqual(line(0.95), "95% the same words")
        XCTAssertEqual(line(0.05), "mostly new words")
        XCTAssertEqual(line(nil), "mostly new words")
    }

    // MARK: The item screen's buttons

    func testAnUnheardDraftLeadsWithWhatChangedAndAHeardOneOffersItSecond() {
        let choice = ItemListeningChoices.DraftChangesChoice(title: "Hear what changed · 4 min", accessibilityLabel: "Hear what changed")
        let unheard = ItemListeningChoices(unheardFriendMargins: [], hasFinishedSession: false, hasContinuationSession: false,
                                           isPreparingAudio: false, draftChanges: choice)
        XCTAssertEqual(unheard.primaryAction, .hearChanges)
        XCTAssertEqual(unheard.primaryTitle, "Hear what changed · 4 min")
        XCTAssertEqual(unheard.secondaryTitle, "Play the whole draft")
        XCTAssertEqual(unheard.secondaryAction, .play)
        let started = ItemListeningChoices(unheardFriendMargins: [], hasFinishedSession: false, hasContinuationSession: true,
                                           isPreparingAudio: false, draftChanges: choice)
        XCTAssertEqual(started.primaryTitle, "Continue")
        XCTAssertEqual(started.secondaryAction, .hearChanges)
        let preparing = ItemListeningChoices(unheardFriendMargins: [], hasFinishedSession: false, hasContinuationSession: false,
                                             isPreparingAudio: true, draftChanges: choice)
        XCTAssertEqual(preparing.primaryAction, .play)
        XCTAssertNil(preparing.secondaryAction)
    }
}
