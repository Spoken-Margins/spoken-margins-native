import Foundation
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// The draft rules of #5523 on their own: which import is a new draft, the same text, or a question; which Margins sit
/// on a revised passage; where a written-over item's Margins are now; and the banner words.
final class DraftRulesTests: XCTestCase {
    private let a = DraftReimportTests.draftA
    private let b = DraftReimportTests.draftB

    private func candidate(_ id: String, title: String = "The Long Way Round", file: String? = "the-long-way-round",
                           text: String, createdAt: Double = 0, deleted: Bool = false) -> DraftCandidate {
        DraftCandidate(id: id, title: title, fileNameStem: file, text: text,
                       createdAt: Date(timeIntervalSince1970: createdAt), isDeleted: deleted)
    }

    private func decide(_ text: String, title: String = "The Long Way Round", file: String? = "the-long-way-round",
                        _ candidates: [DraftCandidate], links: [DraftLink] = []) -> DraftMatch.Decision {
        let members = candidates.map { DraftChainMember(id: $0.id, createdAt: $0.createdAt, isDeleted: $0.isDeleted) }
        return DraftMatch.decide(text: text, title: title, fileNameStem: file, candidates: candidates,
                                 chains: DraftChains(links: links, members: members))
    }

    // MARK: DraftMatch, a table of neighbouring inputs

    func testIdenticalWordsAreAlreadyHereWhateverTheSpacingQuotesCaseOrNormalization() {
        let original = "Café “quotes” and   spaces.\nThe end."
        let variants = [
            "Café \"quotes\" and spaces. The end.",
            "CAFÉ quotes AND spaces the end",
            "Cafe\u{301} “quotes” and spaces.\n\n\nThe end.", // decomposed é
            "  Café quotes and spaces. The end.  ",
        ]
        for variant in variants {
            XCTAssertEqual(decide(variant, [candidate("x", text: original)]), .alreadyHere(itemId: "x"), variant)
        }
    }

    func testTheSameTextUnderAnotherTitleIsStillAlreadyHere() {
        XCTAssertEqual(decide(a, title: "Something else", file: "other", [candidate("x", text: a)]), .alreadyHere(itemId: "x"))
    }

    func testTitleVariantsMatch() {
        for title in ["the long way round", "THE LONG WAY ROUND", "  The Long Way Round  ", "The Long Way Round!",
                      "The Long  Way Round", "The Lóng Way Round"] {
            XCTAssertEqual(decide(b, title: title, file: nil, [candidate("x", file: nil, text: a)]), .newDraft(of: "x"), title)
        }
    }

    func testTheSameFileNameWithAnotherHeadingMatches() {
        XCTAssertEqual(decide(b, title: "A new heading", file: "the-long-way-round", [candidate("x", text: a)]), .newDraft(of: "x"))
    }

    func testAListenerRenamedTitleIsFoundByTheFileName() {
        XCTAssertEqual(decide(b, [candidate("x", title: "My trip", text: a)]), .newDraft(of: "x"))
    }

    func testAnUnrelatedDocumentWithTheSameTitleAsks() {
        XCTAssertEqual(decide(DraftReimportTests.unrelated, [candidate("x", text: a)]), .ask(about: "x"))
    }

    func testAHeavyRewriteAsks() {
        let rewrite = "# The Long Way Round\n\nIt was dark when we set off and nobody talked. The road went up by the lighthouse. We got to the village at midday. Coming home was slow."
        XCTAssertEqual(decide(rewrite, [candidate("x", text: a)]), .ask(about: "x"))
    }

    func testNoMatchingNameIsSeparate() {
        XCTAssertEqual(decide(DraftReimportTests.unrelated, title: "Other", file: "other", [candidate("x", text: a)]), .separate)
    }

    /// #6006: the same words under another name ask, never link silently.
    func testNoMatchingNameButTheSameWordsAsks() {
        XCTAssertEqual(decide(b, title: "Other", file: "other", [candidate("x", text: a)]), .askSimilar(about: "x"))
    }

    func testEmptyTextIsSeparate() {
        XCTAssertEqual(decide("  \n ", [candidate("x", text: a)]), .separate)
    }

    func testARecentlyDeletedCandidateStillCounts() {
        XCTAssertEqual(decide(b, [candidate("x", text: a, deleted: true)]), .newDraft(of: "x"))
        XCTAssertEqual(decide(a, [candidate("x", text: a, deleted: true)]), .alreadyHere(itemId: "x"))
    }

    func testALiveCopyIsReopenedBeforeADeletedOne() {
        XCTAssertEqual(decide(a, [candidate("old", text: a, createdAt: 0, deleted: true), candidate("live", text: a, createdAt: 9)]),
                       .alreadyHere(itemId: "live"))
    }

    func testOnlyTheNewestDraftIsACandidate() {
        let link = DraftLink(itemId: "two", previousItemId: "one", state: .linked, decidedBy: .match)
        let third = b + "\n\nOne more line."
        XCTAssertEqual(decide(third, [candidate("one", text: a, createdAt: 0), candidate("two", text: b, createdAt: 1)], links: [link]),
                       .newDraft(of: "two"))
    }

    func testAfterKeepSeparateTheMostSimilarOfTwoSameTitledDocumentsWins() {
        let link = DraftLink(itemId: "other", previousItemId: "one", state: .separate, decidedBy: .listener)
        let candidates = [candidate("one", text: a, createdAt: 0), candidate("other", text: DraftReimportTests.unrelated, createdAt: 1)]
        XCTAssertEqual(decide(b, candidates, links: [link]), .newDraft(of: "one"))
        XCTAssertEqual(decide(DraftReimportTests.unrelated + "\n\nAnd a last tip.", candidates, links: [link]), .newDraft(of: "other"))
    }

    func testTheSimilarityCheckIsQuickOnALongText() {
        let paragraph = "The coast road climbs past the old lighthouse and the shuttered hotel, and from the top you can see the bay. "
        var long = ""
        var counter = 0
        while long.count < 200_000 { long += paragraph + "Line \(counter). "; counter += 1 }
        let folded = TextFolding.folded(long)
        let incoming = DraftMatch.shingles(ofFolded: folded)
        let start = Date()
        _ = DraftMatch.shingles(ofFolded: folded).intersection(incoming).count
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.5, "comparing five-word runs of 200,000 characters took \(elapsed) s")
    }

    func testFileNameStems() {
        XCTAssertEqual(DraftMatch.fileNameStem("shared-file://share-sheet/the-long-way-round.md"), "the-long-way-round")
        XCTAssertEqual(DraftMatch.fileNameStem("shared-file://share-sheet/My%20Draft%20v2.txt"), "My Draft v2")
        XCTAssertEqual(DraftMatch.fileNameStem("notes.md"), "notes")
        XCTAssertNil(DraftMatch.fileNameStem("https://example.com/notes.md"))
        XCTAssertNil(DraftMatch.fileNameStem(nil))
        XCTAssertNil(DraftMatch.fileNameStem(""))
    }

    // MARK: DraftChains

    func testAnAskedLinkIsNotADraft() {
        let chains = DraftChains(
            links: [DraftLink(itemId: "b", previousItemId: "a", state: .asked, decidedBy: .match)],
            members: [.init(id: "a", createdAt: nil, isDeleted: false), .init(id: "b", createdAt: nil, isDeleted: false)])
        XCTAssertNil(chains.number(of: "b"))
        XCTAssertEqual(chains.askedAbout("b"), "a")
        XCTAssertFalse(chains.isOlderDraft("a"))
    }

    func testAnOlderDraftShowsAgainWhenTheNewerIsDeleted() {
        let chains = DraftChains(
            links: [DraftLink(itemId: "b", previousItemId: "a", state: .linked, decidedBy: .match)],
            members: [.init(id: "a", createdAt: nil, isDeleted: false), .init(id: "b", createdAt: nil, isDeleted: true)])
        XCTAssertFalse(chains.isOlderDraft("a"))
        XCTAssertEqual(chains.newestLiveDraft(of: "b"), "a")
        XCTAssertEqual(chains.number(of: "a"), 1, "numbers count Recently Deleted drafts")
    }

    func testListenerLinkRecordsEarlierDrafts() {
        let links = [DraftLink(itemId: "b", previousItemId: "a", state: .linked, decidedBy: .match)]
        let link = DraftLinkEdit.link("c", to: "b", links: links)
        XCTAssertEqual(link.previousItemId, "b")
        XCTAssertEqual(link.earlierItemIds, ["a"])
        XCTAssertEqual(link.decidedBy, .listener)
    }

    func testSeparatingTheFirstDraftLeavesTheRestTogether() {
        let links = [DraftLink(itemId: "b", previousItemId: "a", state: .linked, decidedBy: .match),
                     DraftLink(itemId: "c", previousItemId: "b", state: .linked, decidedBy: .match)]
        let changed = DraftLinkEdit.separate("a", links: links)
        var all = Dictionary(uniqueKeysWithValues: links.map { ($0.itemId, $0) })
        for link in changed { all[link.itemId] = link }
        let chains = DraftChains(links: Array(all.values), members: ["a", "b", "c"].enumerated().map {
            .init(id: $1, createdAt: Date(timeIntervalSince1970: Double($0)), isDeleted: false)
        })
        XCTAssertNil(chains.number(of: "a"))
        XCTAssertEqual(chains.drafts(of: "c").map(\.id), ["b", "c"])
    }

    // MARK: DraftRevision

    private func margin(_ id: String, at phrase: String, in text: String, length: Int = 0) -> Interjection {
        let start = text.distance(from: text.startIndex, to: text.range(of: phrase)!.lowerBound)
        let end = length > 0 ? start + length : SentenceEdge.nextEnd(in: Array(text), after: start)
        return Interjection(
            id: id, itemId: "item", sessionId: "s", targetType: .item, targetId: "item", createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: start, endChar: end, anchorBefore: "",
                           anchorAfter: String(text.dropFirst(start).prefix(200))),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "none", transcript: nil, cleanedTranscript: nil,
            displayText: "note", status: "active")
    }

    func testRevisedPassages() {
        let unchanged = margin("unchanged", at: "Nobody spoke", in: a)
        let reworded = margin("reworded", at: "The coast road", in: a)
        let deleted = margin("deleted", at: "The way back", in: a)
        let laterWithoutLastLine = b.replacingOccurrences(of: "The way back took twice as long, because we stopped at every bend to look at the sea. ", with: "")
        let revised = DraftRevision.revisedMarginIds(margins: [unchanged, reworded, deleted], earlierText: a, laterText: laterWithoutLastLine)
        XCTAssertEqual(revised, ["reworded", "deleted"])
    }

    func testAMovedPassageIsNotRevised() {
        let moved = margin("moved", at: "By noon", in: a)
        let reordered = "By noon we had reached the village, where the baker remembered my mother and gave us bread for nothing.\n\n" + a
            .replacingOccurrences(of: "By noon we had reached the village, where the baker remembered my mother and gave us bread for nothing.", with: "")
        XCTAssertEqual(DraftRevision.revisedMarginIds(margins: [moved], earlierText: a, laterText: reordered), [])
    }

    func testAShortSentenceTakesInTheNextOne() {
        let text = "Yes. The rest of the paragraph carries on here at length."
        let short = margin("short", at: "Yes.", in: text, length: 4)
        // "Yes" alone is in the later text, but the sentence after it changed.
        XCTAssertEqual(DraftRevision.revisedMarginIds(margins: [short], earlierText: text, laterText: "Yes. Something else entirely now."), ["short"])
        XCTAssertEqual(DraftRevision.revisedMarginIds(margins: [short], earlierText: text, laterText: "Intro. " + text), [])
    }

    func testOnlyTextMarginsAreChecked() {
        var media = margin("media", at: "The coast road", in: a)
        media.anchor.anchorType = .media
        XCTAssertEqual(DraftRevision.revisedMarginIds(margins: [media], earlierText: a, laterText: "nothing alike"), [])
    }

    // MARK: MarginPlacementCheck

    private let shared = "shared-file://share-sheet/the-long-way-round.md"

    func testPlacements() {
        let placed = margin("placed", at: "Nobody spoke", in: a)
        let moved = margin("moved", at: "By noon", in: a)
        let missing = margin("missing", at: "The coast road", in: a)
        // Draft B with a long new paragraph before "By noon": that passage moves well past the check's 80 characters.
        let written = b.replacingOccurrences(
            of: "By noon",
            with: "A whole new paragraph went in here, long enough to push everything after it far along the text. By noon")
        // The Margins keep draft A's offsets, read against the new text, as the written-over item has them.
        let result = MarginPlacementCheck.placements(margins: [placed, moved, missing], text: written, externalReference: shared)
        XCTAssertNil(result["placed"])
        XCTAssertEqual(result["missing"], .missing, "the coast road sentence was reworded")
        guard case .moved(let offset)? = result["moved"] else { return XCTFail("expected moved, got \(String(describing: result["moved"]))") }
        let expected = written.distance(from: written.startIndex, to: written.range(of: "By noon")!.lowerBound)
        XCTAssertEqual(offset, expected)
    }

    func testAKeyFoundTwiceIsMissing() {
        let text = "Same line here again and again. Other words. Same line here again and again."
        var twice = margin("twice", at: "Other words", in: text)
        twice.anchor.anchorAfter = "Same line here again and again."
        twice.anchor.startChar = 200
        XCTAssertEqual(MarginPlacementCheck.placements(margins: [twice], text: text, externalReference: shared)["twice"], .missing)
    }

    func testEmptyContextAndOtherAnchorsArePlaced() {
        var empty = margin("empty", at: "Nobody", in: a)
        empty.anchor.anchorAfter = ""
        var media = margin("media", at: "Nobody", in: a)
        media.anchor.anchorType = .media
        media.anchor.startChar = 9_999
        XCTAssertEqual(MarginPlacementCheck.placements(margins: [empty, media], text: "unrelated", externalReference: shared), [:])
    }

    func testItemsOutsideTheShareRouteAreAlwaysPlaced() {
        let gone = margin("gone", at: "The coast road", in: a)
        for reference in ["https://example.com/a", "notes.md", nil] as [String?] {
            XCTAssertEqual(MarginPlacementCheck.placements(margins: [gone], text: "unrelated text", externalReference: reference), [:])
        }
    }

    /// No false "missing": every Margin made on unchanged text is placed, in every Markdown text fixture.
    func testUnchangedTextNeverMarksAMarginMissing() throws {
        let folder = try TestInputs.directory(.contracts).appendingPathComponent("fixtures/chapters")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.sorted()
        XCTAssertGreaterThan(names.count, 5, "fixture check: the chapter fixtures were found")
        let engine = SessionEngine(profile: .init(id: "x", displayName: "x", capabilities: [:]), repository: InMemorySessionRepository())
        var checked = 0
        for name in names + ["draftA"] {
            let raw = name == "draftA" ? a : try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let text = try ObsidianMarkdownParser.parse(fileName: name, contents: raw, fallbackTitle: name, sourceURL: nil).text
            let characters = Array(text)
            guard characters.count > 40 else { continue }
            var margins: [Interjection] = []
            var start = 0
            while start < characters.count - 1, margins.count < 80 {
                let anchor = engine.textAnchor(in: text, startingAt: start)
                margins.append(Interjection(
                    id: "m\(margins.count)", itemId: "i", sessionId: "s", targetType: .item, targetId: "i", createdAt: Date(),
                    roughPercent: 0, anchor: anchor, audioPath: nil, audioStatus: "none", transcriptionStatus: "none",
                    transcript: nil, cleanedTranscript: nil, displayText: nil, status: "active"))
                start = max(anchor.endChar, start + 1)
            }
            let index = FoldedTextIndex(text)
            let result = MarginPlacementCheck.placements(margins: margins, text: text, externalReference: shared)
            let missing = result.filter { $0.value == .missing }.keys.sorted()
            // A sentence that occurs twice in one text can't be told apart; that is the rule's one honest "missing".
            let repeated = missing.filter { id in
                let after = margins.first { $0.id == id }!.anchor.anchorAfter
                var key = TextFolding.folded(SentenceEdge.firstSentence(of: after))
                if key.count < MarginPlacementCheck.minimumKeyLength {
                    key = TextFolding.folded(SentenceEdge.firstSentence(of: after, sentences: 2))
                }
                return index.rawOffsets(of: key).count > 1
            }
            XCTAssertEqual(missing, repeated, "\(name): a Margin on unchanged text read as missing")
            XCTAssertEqual(result.filter { if case .moved = $0.value { return true }; return false }.count, 0,
                           "\(name): a Margin on unchanged text read as moved")
            checked += margins.count
        }
        XCTAssertGreaterThan(checked, 50, "fixture check: Margins were made")
    }

    // MARK: Banner words

    func testBannerWords() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        func message(_ outcome: ImportOutcome) -> String? {
            AddedToLibraryConfirmation.message(for: outcome, title: "The Long Way Round", now: now, calendar: calendar, locale: locale)
        }
        XCTAssertNil(message(.added))
        XCTAssertEqual(message(.newDraft(number: 2, previousItemId: "a")), "Added draft 2 of The Long Way Round. Draft 1 is kept.")
        XCTAssertEqual(message(.alreadyHere), "The Long Way Round is already in your Library, word for word.")
        XCTAssertEqual(message(.asked(otherItemId: "a", otherAddedAt: now)), "Added The Long Way Round. Same title as one from today.")
        XCTAssertEqual(message(.asked(otherItemId: "a", otherAddedAt: now.addingTimeInterval(-86_400))),
                       "Added The Long Way Round. Same title as one from yesterday.")
        let older = message(.asked(otherItemId: "a", otherAddedAt: now.addingTimeInterval(-6 * 86_400))) ?? ""
        XCTAssertTrue(older.hasPrefix("Added The Long Way Round. Same title as one from "), older)
        XCTAssertFalse(older.contains("today") || older.contains("yesterday"), older)
        XCTAssertEqual(message(.asked(otherItemId: "a", otherAddedAt: nil)), "Added The Long Way Round. Same title as one already in your Library.")
        XCTAssertEqual(AddedToLibraryConfirmation.action(for: .newDraft(number: 2, previousItemId: "a")), .keepSeparate)
        XCTAssertEqual(AddedToLibraryConfirmation.action(for: .alreadyHere), .open)
        XCTAssertNil(AddedToLibraryConfirmation.action(for: .added))
        XCTAssertEqual(AddedToLibraryConfirmation.symbol(for: .alreadyHere), "equal.circle")
    }

    func testBatchWords() {
        XCTAssertEqual(AddedToLibraryConfirmation.filesImportedMessage(imported: 3, alreadyHere: 0, failed: 0), "Imported 3 source files.")
        XCTAssertEqual(AddedToLibraryConfirmation.filesImportedMessage(imported: 1, alreadyHere: 2, failed: 0),
                       "Imported 1 source file. 2 already in your Library.")
        XCTAssertEqual(AddedToLibraryConfirmation.filesImportedMessage(imported: 2, alreadyHere: 0, failed: 1), "Imported 2 source files. 1 failed.")
        XCTAssertEqual(AddedToLibraryConfirmation.filesImportedMessage(imported: 0, alreadyHere: 0, failed: 2), "Imported 0 source files. 2 failed.")
        XCTAssertEqual(AddedToLibraryConfirmation.filesImportedMessage(imported: 0, alreadyHere: 2, failed: 1), "2 already in your Library. 1 failed.")
    }

    /// Two or more files that were all already here once showed an empty banner (Files) or "Added 2 to Library." (share
    /// sheet). Both routes now pick the banner here.
    func testABatchThatWasAllAlreadyHereGetsTheAlreadyHereBanner() {
        typealias C = AddedToLibraryConfirmation
        XCTAssertEqual(C.batchBanner(outcomes: [.alreadyHere, .alreadyHere]), .single(index: 0, outcome: .alreadyHere))
        XCTAssertEqual(C.batchBanner(outcomes: [.alreadyHere, .alreadyHere, .alreadyHere]), .single(index: 0, outcome: .alreadyHere))
        XCTAssertEqual(C.batchBanner(outcomes: [.alreadyHere]), .single(index: 0, outcome: .alreadyHere))
        XCTAssertEqual(C.batchBanner(outcomes: [.newDraft(number: 2, previousItemId: "a")]),
                       .single(index: 0, outcome: .newDraft(number: 2, previousItemId: "a")))
        // A failure beside them is still said.
        XCTAssertEqual(C.batchBanner(outcomes: [.alreadyHere, .alreadyHere], failed: 1), .counted(added: 0, alreadyHere: 2))
        XCTAssertEqual(C.batchBanner(outcomes: [.alreadyHere], failed: 1), .counted(added: 0, alreadyHere: 1))
    }

    func testABatchCountsAlreadyHereApartFromAdded() {
        typealias C = AddedToLibraryConfirmation
        XCTAssertEqual(C.batchBanner(outcomes: [.added, .alreadyHere]), .counted(added: 1, alreadyHere: 1))
        XCTAssertEqual(C.batchBanner(outcomes: [.newDraft(number: 2, previousItemId: "a"), .asked(otherItemId: "b", otherAddedAt: nil), .added]),
                       .counted(added: 3, alreadyHere: 0))
        XCTAssertEqual(C.message(addedCount: 1, alreadyHere: 1, nowPlayingIsEmpty: true), "Added 1 to Library. 1 already in your Library.")
        XCTAssertEqual(C.message(addedCount: 2, alreadyHere: 3, nowPlayingIsEmpty: false),
                       "Added 2 to Library. 3 already in your Library.")
        XCTAssertEqual(C.message(addedCount: 2, alreadyHere: 0, nowPlayingIsEmpty: true), "Added 2 to Library.")
    }

    func testMissingPassagesSortLast() {
        var drafts = DraftDetail()
        let rows = ["a", "gone", "friend", "b", "gone2"]
        let ids: (String) -> String? = { $0 == "friend" ? nil : $0 }
        XCTAssertEqual(drafts.missingLast(rows, marginId: ids), rows, "nothing missing: unchanged")
        drafts.placements = ["gone": .missing, "gone2": .missing, "b": .moved(offset: 3)]
        XCTAssertEqual(drafts.missingLast(rows, marginId: ids), ["a", "friend", "b", "gone", "gone2"])
    }

    func testMiniPlayerAndMarginsTabWords() {
        XCTAssertEqual(DraftDetail.playingPrefix(2), "Draft 2 ·")
        XCTAssertEqual(DraftDetail.groupLineSuffix(3), " · Draft 3")
        XCTAssertEqual(DraftDetail.groupLineSuffix(nil), "")
        XCTAssertEqual(DraftDetail.spokenSuffix(1), ", draft 1")
        XCTAssertEqual(DraftDetail.spokenSuffix(nil), "")
    }

    func testRowWords() {
        XCTAssertEqual(LibraryRowDetail.draftLabel(draftNumber: 2, asked: false), "Draft 2")
        XCTAssertEqual(LibraryRowDetail.draftLabel(draftNumber: nil, asked: true), "New draft?")
        XCTAssertNil(LibraryRowDetail.draftLabel(draftNumber: nil, asked: false))
        let detail = LibraryRowDetail(byline: nil, kind: "Text", length: "19 min", listening: nil, status: nil, draft: "Draft 2")
        XCTAssertEqual(detail.fullLine, "19 min · Text · Draft 2")
    }

    func testMarginLines() {
        let m = margin("m", at: "Nobody", in: a)
        XCTAssertEqual(MarginPlacePresentation.itemScreenLine(for: m, revisedIn: 2), "At 0% · Revised in draft 2")
        XCTAssertEqual(MarginPlacePresentation.itemScreenLine(for: m, placement: .missing), "Passage not in this text")
        XCTAssertEqual(MarginPlacePresentation.itemScreenLine(for: m), "At 0%")
        XCTAssertFalse(MarginPlacePresentation.offersGoToMoment(m, placement: .missing))
        XCTAssertTrue(MarginPlacePresentation.offersGoToMoment(m, placement: .moved(offset: 4)))
        XCTAssertEqual(MarginPlacePresentation.readingLine(place: "At 40% · 3 min", revisedIn: 3, placement: .placed),
                       "At 40% · 3 min · Revised in draft 3")
        XCTAssertEqual(MarginPlacePresentation.readingLine(place: "At 40%", revisedIn: 3, placement: .missing), "Passage not in this text")
        XCTAssertEqual(MarginPlacePresentation.readingLine(place: "At 40%", revisedIn: nil, placement: .moved(offset: 9)), "At 40%")
    }
}
