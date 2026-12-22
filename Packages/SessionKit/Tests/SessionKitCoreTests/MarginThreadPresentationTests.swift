import Foundation
import SessionKit
import XCTest

/// Replies under the Margin they answer, and the Margin to name before a reply plays (#473).
final class MarginThreadPresentationTests: XCTestCase {
    private let digestA = String(repeating: "a", count: 64)
    private let digestB = String(repeating: "b", count: 64)
    private let digestC = String(repeating: "c", count: 64)
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)

    private var layerA: ImportedCommentaryLayer { layer("layer-a", digest: digestA, label: "Ana") }
    private var layerB: ImportedCommentaryLayer { layer("layer-b", digest: digestB, label: "Ben") }

    func testRepliesShowIndentedUnderTheirParentWithTheSendersLabel() {
        let aId = MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-1")
        let link = MarginReplyLink.replying(to: aId, parentConversationId: nil)
        let rows = MarginThreadPresentation.rows(
            itemId: "item",
            localMargins: [local("mine", at: 5_000, offset: 1)],
            layers: [layerA, layerB],
            importedMargins: [
                imported("a2", layer: "layer-a", scoped: "a-2", time: 90_000, offset: 2),
                imported("b1", layer: "layer-b", scoped: "b-1", time: nil, offset: 5, links: [link]),
                imported("a1", layer: "layer-a", scoped: "a-1", time: 30_000, offset: 3),
            ]
        )
        XCTAssertEqual(rows.map(\.reference), [.local("session::mine"), .imported("a1"), .imported("b1"), .imported("a2")])
        XCTAssertEqual(rows.map(\.depth), [0, 0, 1, 0])
        XCTAssertEqual(rows.map(\.senderLabel), ["you", "Ana", "Ben", "Ana"])
        XCTAssertEqual(rows.map(\.note), [nil, nil, nil, nil])
    }

    func testAReplyWhosePacketHasNotArrivedStandsAloneAndSaysSo() {
        let missing = MarginReplyLink.replying(to: .init(packageDigest: digestC, packageScopedId: "c-1"), parentConversationId: nil)
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [], layers: [layerB],
            importedMargins: [imported("b1", layer: "layer-b", scoped: "b-1", time: 10_000, offset: 0, links: [missing])]
        )
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].depth, 0)
        XCTAssertEqual(rows[0].note, "Reply to a Margin that isn't on this phone")
    }

    func testRepliesToRepliesNestAndSiblingsGoOldestFirst() {
        let a1 = MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-1")
        let toA1 = MarginReplyLink.replying(to: a1, parentConversationId: nil)
        let b1 = MarginPacketIdentity(packageDigest: digestB, packageScopedId: "b-1")
        let toB1 = MarginReplyLink.replying(to: b1, parentConversationId: toA1.conversationId)
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [], layers: [layerA, layerB],
            importedMargins: [
                imported("b2", layer: "layer-b", scoped: "b-2", time: nil, offset: 9, links: [toA1]),
                imported("b3", layer: "layer-b", scoped: "b-3", time: nil, offset: 7, links: [toB1]),
                imported("b1", layer: "layer-b", scoped: "b-1", time: nil, offset: 4, links: [toA1]),
                imported("a1", layer: "layer-a", scoped: "a-1", time: 20_000, offset: 1),
            ]
        )
        XCTAssertEqual(rows.map(\.reference), [.imported("a1"), .imported("b1"), .imported("b3"), .imported("b2")])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 1])
    }

    func testTheListenersOwnReplyThreadsUnderTheSharedMargin() {
        let a1 = MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-1")
        let mine = local("mine", at: 31_000, offset: 5).answering(
            imported("a1", layer: "layer-a", scoped: "a-1", time: 30_000, offset: 1), in: layerA
        )
        XCTAssertEqual(mine.replyTo?.parent, a1)
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [mine], layers: [layerA],
            importedMargins: [imported("a1", layer: "layer-a", scoped: "a-1", time: 30_000, offset: 1)]
        )
        XCTAssertEqual(rows.map(\.reference), [.imported("a1"), .local("session::mine")])
        XCTAssertEqual(rows.map(\.depth), [0, 1])
    }

    func testTwoPacketsNamingEachOtherAsParentStillShowBothMargins() {
        let toB = MarginReplyLink.replying(to: .init(packageDigest: digestB, packageScopedId: "b-1"), parentConversationId: "c")
        let toA = MarginReplyLink.replying(to: .init(packageDigest: digestA, packageScopedId: "a-1"), parentConversationId: "c")
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [], layers: [layerA, layerB],
            importedMargins: [
                imported("a1", layer: "layer-a", scoped: "a-1", time: nil, offset: 1, links: [toB]),
                imported("b1", layer: "layer-b", scoped: "b-1", time: nil, offset: 2, links: [toA]),
            ]
        )
        XCTAssertEqual(Set(rows.map(\.reference)), [.imported("a1"), .imported("b1")])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.note), [nil, nil], "each parent is here, so neither is a Reply to a Margin that isn't on this phone")
    }

    func testDeletedMarginsAndLayersAndOtherItemsStayOut() {
        var gone = layerB
        gone.deletedAt = t0
        var deleted = local("deleted", at: 1_000, offset: 1)
        deleted.status = "deleted"
        var elsewhere = local("elsewhere", at: 1_000, offset: 1)
        elsewhere.itemId = "other-item"
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [deleted, elsewhere], layers: [layerA, gone],
            importedMargins: [
                imported("a1", layer: "layer-a", scoped: "a-1", time: 1_000, offset: 1),
                imported("b1", layer: "layer-b", scoped: "b-1", time: 1_000, offset: 1),
            ]
        )
        XCTAssertEqual(rows.map(\.reference), [.imported("a1")])
    }

    func testAReplyNamesItsParentFirst() {
        let a1 = MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-1")
        let link = MarginReplyLink.replying(to: a1, parentConversationId: nil)
        let imports = [
            imported("a1", layer: "layer-a", scoped: "a-1", time: 30_000, offset: 1, text: "This is the key claim"),
            imported("b1", layer: "layer-b", scoped: "b-1", time: nil, offset: 2, links: [link]),
        ]
        let context = MarginThreadPresentation.parentContext(
            of: .imported("b1"), itemId: "item", localMargins: [], layers: [layerA, layerB], importedMargins: imports
        )
        XCTAssertEqual(context, .init(
            parent: .imported("a1"), senderLabel: "Ana", text: "This is the key claim", place: .clock(ms: 30_000, approximate: false)
        ))
        XCTAssertNil(MarginThreadPresentation.parentContext(
            of: .imported("a1"), itemId: "item", localMargins: [], layers: [layerA, layerB], importedMargins: imports
        ), "a Margin that starts a thread has nothing to play first")
        XCTAssertNil(MarginThreadPresentation.parentContext(
            of: .imported("b1"), itemId: "item", localMargins: [], layers: [layerB], importedMargins: [imports[1]]
        ), "a missing parent can't be played")
    }

    /// #5453: two listening passes each hold a voice Margin "ij-002" with no words, at 1:03 and at 1:58 on the replay. A
    /// friend's reply to the first must name 1:03, or the two read the same on the reply's detail sheet.
    func testAReplyNamesThePassItAnswers() throws {
        func pass(_ session: String, at ms: Int, digest: String) -> Interjection {
            var margin = local("ij-002", at: ms, offset: Double(ms) / 1_000)
            margin.sessionId = session
            margin.transcript = ""
            margin.displayText = nil
            margin.sharedAs = [MarginPacketIdentity(packageDigest: digest, packageScopedId: "ij-002")]
            return margin
        }
        let margins = [pass("pass-1", at: 63_000, digest: digestA), pass("pass-2", at: 118_000, digest: digestB)]
        func reply(to digest: String) -> ImportedCommentaryInterjection {
            imported("r1", layer: "layer-c", scoped: "r-1", time: 64_000, offset: 200, links: [
                MarginReplyLink(conversationId: "c", parentPackageDigest: digest, parentPackageScopedId: "ij-002"),
            ])
        }
        let sam = layer("layer-c", digest: digestC, label: "Sam")
        let first = try XCTUnwrap(MarginThreadPresentation.parentContext(
            of: .imported("r1"), itemId: "item", localMargins: margins, layers: [sam], importedMargins: [reply(to: digestA)]))
        XCTAssertEqual(first.parent, .local("pass-1::ij-002"))
        XCTAssertEqual(first.place, .clock(ms: 63_000, approximate: false))
        XCTAssertEqual(MarginReplyWords.parentHeading(first), "Your Margin at 1:03")
        XCTAssertNil(MarginReplyWords.parentWords(first), "a voice Margin with no words shows the heading alone")
        let second = try XCTUnwrap(MarginThreadPresentation.parentContext(
            of: .imported("r1"), itemId: "item", localMargins: margins, layers: [sam], importedMargins: [reply(to: digestB)]))
        XCTAssertEqual(MarginReplyWords.parentHeading(second), "Your Margin at 1:58")
    }

    /// The parent's place: none for a Margin with no place (#4233) or a response, the row's paragraph on a text, and
    /// "about" for a friend's Margin placed by a best guess.
    func testTheParentsPlaceFollowsWhatTheListenerSeesForIt() throws {
        func context(of margins: [Interjection], places: [String: MarginPlaces.Place] = [:]) throws -> MarginThreadPresentation.ParentContext {
            let link = MarginReplyLink(conversationId: "c", parentPackageDigest: digestA, parentPackageScopedId: "mine")
            return try XCTUnwrap(MarginThreadPresentation.parentContext(
                of: .imported("r1"), itemId: "item", localMargins: margins, layers: [layerB],
                importedMargins: [imported("r1", layer: "layer-b", scoped: "r-1", time: 1_000, offset: 9, links: [link])],
                localPlaces: places))
        }
        var mine = local("mine", at: 0, offset: 1)
        mine.sharedAs = [MarginPacketIdentity(packageDigest: digestA, packageScopedId: "mine")]
        XCTAssertEqual(MarginReplyWords.parentHeading(try context(of: [mine])), "Your Margin at 0:00", "a placed Margin at the start")

        var unplaced = mine
        unplaced.movedOrigin = MovedMarginOrigin(
            marginId: "mine", itemId: "item", sessionId: "session", liveMarginId: "live-mine", fromLiveSessionId: "live-quick",
            fromLiveSessionTitle: "Quick session", markedAt: unplaced.createdAt,
            movedAt: unplaced.createdAt.addingTimeInterval(60), placeKnown: false)
        XCTAssertNil(try context(of: [unplaced]).place)
        XCTAssertEqual(MarginReplyWords.parentHeading(try context(of: [unplaced])), "Your Margin")

        var onText = mine
        onText.anchor = Anchor(anchorType: .text, startChar: 400, endChar: 420, anchorBefore: "", anchorAfter: "")
        onText.roughPercent = 40
        XCTAssertEqual(MarginReplyWords.parentHeading(try context(of: [onText])), "Your Margin at 40%")
        let places = [onText.sessionScopedId: MarginPlaces.Place(chapterName: "Ch. 2", paragraph: 3)]
        XCTAssertEqual(MarginReplyWords.parentHeading(try context(of: [onText], places: places)), "Your Margin at paragraph 3")
        let meeting = [onText.sessionScopedId: MarginPlaces.Place(chapterName: nil, paragraph: 3, meetingClockMs: 1_263_000)]
        XCTAssertEqual(try context(of: [onText], places: meeting).place, .clock(ms: 1_263_000, approximate: false))

        var response = mine
        response.targetType = .assistantTurn
        XCTAssertNil(try context(of: [response]).place, "a response isn't a place in the source")

        let toA1 = MarginReplyLink.replying(to: MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-1"), parentConversationId: nil)
        for (evidence, expected) in [
            (AnchorResolutionEvidenceClass.exactEdition, "Ana's Margin at 21:03"),
            (.transcriptVerified, "Ana's Margin at 21:03"),
            (.mapInterpolated, "Ana's Margin at about 21:03"),
            (.timestampFallback, "Ana's Margin at about 21:03"),
            (.articleTextVerified, "Ana's Margin"),
            (.unresolved, "Ana's Margin"),
        ] {
            var parent = imported("a1", layer: "layer-a", scoped: "a-1", time: 1_263_000, offset: 1)
            parent.resolution = ImportedAnchorResolution(evidenceClass: evidence, localMediaTimeMs: 1_263_000)
            let friend = try XCTUnwrap(MarginThreadPresentation.parentContext(
                of: .imported("b1"), itemId: "item", localMargins: [], layers: [layerA, layerB],
                importedMargins: [parent, imported("b1", layer: "layer-b", scoped: "b-1", time: nil, offset: 2, links: [toA1])]))
            XCTAssertEqual(MarginReplyWords.parentHeading(friend), expected, "\(evidence)")
        }
    }

    /// #6752: a friend's Margins matched in an article's text, with no clock to time them, sharing one `createdAt` (the
    /// sharing kit's kit-4 packet). Their ids run against the text, so the old `createdAt`-then-id order started
    /// "Start with unheard Margins" at the last one. They follow the text; one with no passage goes after them.
    func testAFriendsTextMatchedMarginsWithNoTimeFollowTheText() {
        func onText(_ id: String, char: Int?, links: [MarginReplyLink]? = nil) -> ImportedCommentaryInterjection {
            var margin = imported(id, layer: "layer-a", scoped: id, time: nil, offset: 0, links: links)
            margin.resolution = char.map { ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: $0) }
                ?? ImportedAnchorResolution(evidenceClass: .unresolved)
            return margin
        }
        let toThird = MarginReplyLink.replying(
            to: MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-third"), parentConversationId: nil)
        // Your own untimed Margin on the text, made before the packet came, sits at its passage among Dee's.
        var mine = local("mine", at: 0, offset: -60)
        mine.anchor = Anchor(anchorType: .text, startChar: 1_000, endChar: 1_040, anchorBefore: "", anchorAfter: "")
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [mine], layers: [layerA],
            importedMargins: [
                onText("a-third", char: 3_900),
                onText("b-second", char: 1_100),
                onText("c-first", char: 820),
                onText("a-lost", char: nil),
                onText("z-reply", char: 100, links: [toThird]),
            ]
        )
        XCTAssertEqual(
            rows.map(\.reference),
            [.imported("c-first"), .local("session::mine"), .imported("b-second"), .imported("a-third"), .imported("z-reply"),
             .imported("a-lost")])
        XCTAssertEqual(rows.map(\.depth), [0, 0, 0, 0, 1, 0], "the reply stays under its parent, not at its own passage")
        let margins = [onText("a-third", char: 3_900), onText("b-second", char: 1_100), onText("c-first", char: 820)]
        let control = MarginsControlCenter.rows(itemId: "item", localMargins: [], layers: [layerA], importedMargins: margins)
        XCTAssertEqual(MarginsArrivalPreview.startWithUnheard(control) { _ in true }?.reference, .imported("c-first"))
    }

    /// #6775: on an article read aloud on the device, a friend's six Margins placed in the text have no time, so the Next
    /// Margin pill counted none of them. On the narration clock it counts to the next passage ahead, in narration time at
    /// 1x, the clock the friend card's countdown uses there. Ids are shuffled against the text and share one `createdAt`.
    func testNextMarginCountsDownToAFriendsTextPlacedMarginsOnNarration() throws {
        func onText(_ id: String, char: Int?) -> ImportedCommentaryInterjection {
            var margin = imported(id, layer: "layer-a", scoped: id, time: nil, offset: 0)
            margin.resolution = char.map { ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: $0) }
                ?? ImportedAnchorResolution(evidenceClass: .unresolved)
            return margin
        }
        let margins = [
            onText("f-1308", char: 1_308), onText("b-544", char: 544), onText("e-2167", char: 2_167),
            onText("a-1950", char: 1_950), onText("d-820", char: 820), onText("c-1600", char: 1_600),
            onText("g-lost", char: nil),
        ]
        let rows = MarginsControlCenter.rows(itemId: "item", localMargins: [], layers: [layerA], importedMargins: margins)
        XCTAssertEqual(rows.map(\.timeMs), Array(repeating: nil, count: 7), "no clock times them on text read aloud")
        XCTAssertEqual(rows.map(\.textPlace), [544, 820, 1_308, 1_600, 1_950, 2_167, nil])

        let clock = MarginMomentClock.liveNarration
        let playhead = try XCTUnwrap(clock.playhead(mediaTimeMs: nil, textStart: 900))
        XCTAssertNil(NextMarginSkip.next(playheadMs: 0, rows: rows, autoplay: .all), "the bug: on media time none is ahead")
        let skip = try XCTUnwrap(NextMarginSkip.next(playheadMs: playhead, rows: rows, autoplay: .all, clock: clock))
        XCTAssertEqual(skip.firstToPlay, .imported("f-1308"))
        XCTAssertEqual(skip.marginTimeMs, clock.position(forTextOffset: 1_308))
        XCTAssertEqual(skip.msUntilMargin, clock.position(forTextOffset: 1_308) - clock.position(forTextOffset: 900))
        XCTAssertEqual(skip.msUntilMargin, 29_143, "408 characters at 14 a second")
        XCTAssertEqual(skip.countdown, "0:30")
        XCTAssertEqual(skip.action, .seekToLeadIn)
        XCTAssertGreaterThanOrEqual(skip.destinationMs, playhead, "the press never moves the reading back")
        // The pill shows the countdown, and once past the last one "nothing ahead" means past the last Margin.
        XCTAssertTrue(MarginsControlCenter.hasClockPlaces(rows, on: clock))
        XCTAssertFalse(MarginsControlCenter.hasClockPlaces(rows, on: .media))
        XCTAssertEqual(NextMarginPillState.resolve(
            isQuiet: false, nextSkip: skip, hasTimedMargins: true, reachedEnd: false, secondListen: nil,
            canStartSecondListen: false), .next(skip))
        XCTAssertNil(NextMarginSkip.next(
            playheadMs: clock.position(forTextOffset: 2_167), rows: rows, autoplay: .all, clock: clock),
            "the Margin with no passage is never next")
        // The pane's jump arrows: behind the reading goes back, ahead goes forward.
        XCTAssertEqual(MarginsTabList.jumpDirection(rows[0], playheadMs: playhead, clock: clock), .backward)
        XCTAssertEqual(MarginsTabList.jumpDirection(rows[2], playheadMs: playhead, clock: clock), .forward)
        XCTAssertEqual(MarginsTabList.jumpDirection(rows[6], playheadMs: playhead, clock: clock), .forward, "no place reads forward")
    }

    /// Audit on f139d25 (#6775): on an article written over before #5523, your own Margin's passage moved from character
    /// 1 000 to 2 000, and its moment plays at 2 000 (`placedForPositions`). The pill counted to the stored 1 000, so with
    /// the reading at 1 200 it skipped a Margin still ahead. It counts to where the moment plays; a missing one has none.
    func testOnAWrittenOverArticleNextMarginCountsToYourMarginsNewPlace() throws {
        func onText(_ id: String, char: Int) -> Interjection {
            var margin = local(id, at: 0, offset: Double(char))
            margin.anchor = Anchor(anchorType: .text, startChar: char, endChar: char + 40, anchorBefore: "", anchorAfter: "")
            return margin
        }
        let moved = onText("moved", char: 1_000), gone = onText("gone", char: 1_500), still = onText("still", char: 3_000)
        var drafts = DraftDetail()
        drafts.placements = ["moved": .moved(offset: 2_000), "gone": .missing]
        let stored = MarginsControlCenter.rows(itemId: "item", localMargins: [moved, gone, still], layers: [], importedMargins: [])
        let rows = MarginsControlCenter.placingOwnRows(stored, localMargins: [moved, gone, still], drafts: drafts)
        XCTAssertEqual(stored.map(\.textPlace), [1_000, 1_500, 3_000])
        XCTAssertEqual(rows.map(\.textPlace), [2_000, nil, 3_000])
        XCTAssertEqual(MarginsControlCenter.placingOwnRows(stored, localMargins: [moved, gone, still], drafts: DraftDetail()), stored,
                       "an item never written over is untouched")

        let clock = MarginMomentClock.liveNarration
        let skip = try XCTUnwrap(NextMarginSkip.next(
            playheadMs: clock.position(forTextOffset: 1_200), rows: rows, autoplay: .all, clock: clock))
        XCTAssertEqual(skip.firstToPlay, .local("session::moved"))
        XCTAssertEqual(skip.marginTimeMs, clock.position(forTextOffset: 2_000), "where its moment plays it")
        XCTAssertEqual(MarginsTabList.jumpDirection(rows[0], playheadMs: clock.position(forTextOffset: 1_200), clock: clock), .forward)
    }

    func testAnUnnamedSenderReadsAsSomeone() {
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [], layers: [layer("layer-x", digest: digestC, label: "  ")],
            importedMargins: [imported("x1", layer: "layer-x", scoped: "x-1", time: 1, offset: 0)]
        )
        XCTAssertEqual(rows.map(\.senderLabel), ["Someone"])
    }

    // MARK: Fixtures

    private func layer(_ id: String, digest: String, label: String?) -> ImportedCommentaryLayer {
        var layer = ImportedCommentaryLayer(
            id: id, itemId: "item", packageDigest: digest, packageId: id, itemIdentity: item, displayLabel: label, importedAt: t0
        )
        layer.isEnabled = true
        return layer
    }

    private var item: SharedItemIdentity { SharedItemIdentity(itemType: .podcast, canonicalURL: "https://example.com/a", title: "A") }

    private func local(_ id: String, at timeMs: Int, offset: TimeInterval) -> Interjection {
        var anchor = Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "")
        anchor.mediaTimeMs = timeMs
        return Interjection(
            id: id, itemId: "item", sessionId: "session", targetType: .item, targetId: "item",
            createdAt: t0.addingTimeInterval(offset), roughPercent: 0, anchor: anchor,
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Mine \(id)",
            cleanedTranscript: nil, displayText: "Mine \(id)", status: "active", captureKind: .written
        )
    }

    func testAListFilteredToOneSendersMarginKeepsTheWholeConversation() {
        let a1 = MarginPacketIdentity(packageDigest: digestA, packageScopedId: "a-1")
        let toA1 = MarginReplyLink.replying(to: a1, parentConversationId: nil)
        let rows = MarginThreadPresentation.rows(
            itemId: "item", localMargins: [local("mine", at: 5_000, offset: 6)], layers: [layerA, layerB],
            importedMargins: [
                imported("a1", layer: "layer-a", scoped: "a-1", time: 20_000, offset: 1),
                imported("b1", layer: "layer-b", scoped: "b-1", time: nil, offset: 4, links: [toA1]),
                imported("b9", layer: "layer-b", scoped: "b-9", time: 90_000, offset: 3),
            ]
        )
        let kept = MarginThreadPresentation.threads(in: rows) { $0.reference == .imported("b1") }
        XCTAssertEqual(kept.map(\.reference), [.imported("a1"), .imported("b1")], "the reply keeps its parent; the other threads go")
        XCTAssertEqual(MarginThreadPresentation.threads(in: rows) { _ in false }, [])
        XCTAssertEqual(MarginThreadPresentation.threads(in: [], containing: { _ in true }), [])
    }

    func testTheReplyDraftNamesTheMarginItAnswers() {
        let parent = imported("a1", layer: "layer-a", scoped: "a-1", time: 20_000, offset: 1, text: "The author never says why.")
        let draft = MarginReplyDraft(parent: parent, in: layerA)!
        XCTAssertEqual(draft.link, parent.replyLink(in: layerA))
        XCTAssertEqual(draft.caption, "Replying to Ana: \u{201C}The author never says why.\u{201D}")
        let long = imported("a2", layer: "layer-a", scoped: "a-2", time: nil, offset: 2, text: String(repeating: "word ", count: 60))
        XCTAssertTrue(MarginReplyDraft(parent: long, in: layerA)!.caption.hasSuffix("…\u{201D}"))
        let blank = imported("a3", layer: "layer-a", scoped: "a-3", time: nil, offset: 3, text: "  ")
        XCTAssertEqual(MarginReplyDraft(parent: blank, in: layerA)!.caption, "Replying to Ana's Margin", "no words, no sender time")
    }

    private func imported(
        _ id: String, layer: String, scoped: String, time: Int?, offset: TimeInterval,
        links: [MarginReplyLink]? = nil, text: String? = nil
    ) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: layer, packageScopedId: scoped, createdAt: t0.addingTimeInterval(offset),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: text ?? "Words \(id)",
            resolution: ImportedAnchorResolution(evidenceClass: time == nil ? .unresolved : .exactEdition, localMediaTimeMs: time),
            replyLinks: links
        )
    }
}
