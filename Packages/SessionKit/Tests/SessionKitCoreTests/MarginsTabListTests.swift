import Foundation
@testable import SessionKit
import XCTest

/// How the Margins tab and the arrival preview arrange the control centre's rows, and the Autoplay menu's wiring onto
/// the existing auto-play path (owner's prototype v3, part of #3216).
final class MarginsTabListTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)

    private func seedRows() -> [MarginsControlCenter.Row] {
        let own = MarginsTabUITestSeed.ownMargins(createdAt: t0) { "voice/\($0).m4a" }
        let layers = MarginsTabUITestSeed.layers(importedAt: t0)
        let friends = layers.flatMap { MarginsTabUITestSeed.friendMargins(layerId: $0.id, createdAt: t0) { "voice/\($0).m4a" } }
        return MarginsControlCenter.rows(
            itemId: UITestingLaunchSeed.podcastItemId, localMargins: own, layers: layers, importedMargins: friends)
    }

    /// A row id for one of your own seeded Margins: `.local` references carry the session-scoped id.
    private func ownId(_ name: String) -> String {
        let margin = MarginsTabUITestSeed.ownMargins(createdAt: t0) { "voice/\($0).m4a" }.first { $0.id == "own-ui-tab-\(name)" }!
        return "local-\(MarginsControlCenter.localReferenceId(margin))"
    }

    // MARK: Own rows

    /// The tab finds the Margin behind each own row by the row's reference. Keyed by the Margin's bare id it found none,
    /// so every own row lost its star, details and jump (merge onto main, #5658).
    func testEveryOwnRowFindsItsMarginByTheReferenceId() {
        let own = MarginsTabUITestSeed.ownMargins(createdAt: t0) { "voice/\($0).m4a" }
        let keyed = MarginsControlCenter.ownIndex(own) { $0 }
        let references = seedRows().compactMap { row -> String? in
            if case .local(let id) = row.reference { return id }
            return nil
        }
        XCTAssertEqual(references.count, own.count)
        for id in references { XCTAssertNotNil(keyed[id], "no own Margin for \(id)") }
    }

    // MARK: Threads

    func testRepliesSitUnderTheirThreadAndOnlyDeepRepliesSayWhoTheyAnswer() {
        let threads = MarginsTabList.threads(seedRows())
        XCTAssertEqual(threads.count, 7)
        let conversation = threads[1]
        XCTAssertEqual(conversation.entries.map(\.id), [
            ownId("sleep"), "imported-sam-ui-tab-reply", ownId("answer"), "imported-sam-ui-tab-tried",
        ])
        XCTAssertEqual(conversation.entries.map(\.isReply), [false, true, true, true])
        // Sam's reply sits right under your Margin; your answer is to Sam, Sam's answer to that is to You.
        let you = conversation.entries[0].row.senderLabel
        XCTAssertEqual(conversation.entries.map(\.replyTo), [nil, nil, "Sam", you])
        XCTAssertTrue(threads.filter { $0.id != conversation.id }.allSatisfy { $0.entries.count == 1 })
    }

    func testAListWithoutAThreadStartStillGroups() {
        let replyOnly = Array(seedRows()[2...3])
        XCTAssertEqual(MarginsTabList.threads(replyOnly).count, 1)
        XCTAssertEqual(MarginsTabList.threads([]).count, 0)
    }

    // MARK: Filter

    func testFilterKeepsWholeThreads() {
        let threads = MarginsTabList.threads(seedRows())
        let mine = MarginsTabList.filter(threads, .mine)
        XCTAssertEqual(mine.map(\.id), [ownId("sleep"), ownId("walk")])
        XCTAssertEqual(mine[0].entries.count, 4, "Sam's replies stay with your Margin")
        let shared = MarginsTabList.filter(threads, .shared)
        XCTAssertFalse(shared.map(\.id).contains(ownId("walk")))
        XCTAssertTrue(shared.map(\.id).contains(ownId("sleep")), "a thread with a friend's reply is shared too")
        XCTAssertEqual(MarginsTabList.filter(threads, .all), threads)
    }

    // MARK: Jump direction

    func testJumpPointsForwardOrBackFromThePlayhead() {
        let row = seedRows().first { $0.id == "imported-rae-ui-tab-guest" }! // 11:20, lead-in from 11:00
        XCTAssertEqual(MarginsTabList.jumpDirection(row, playheadMs: 0), .forward)
        XCTAssertEqual(MarginsTabList.jumpDirection(row, playheadMs: 659_999), .forward)
        XCTAssertEqual(MarginsTabList.jumpDirection(row, playheadMs: 660_000), .backward, "at its lead-in, a jump goes back to it")
        XCTAssertEqual(MarginsTabList.jumpDirection(row, playheadMs: 780_000), .backward)
    }

    // MARK: Arrival preview

    func testArrivalPreviewOnlyBeforeTheListenerHasAPlace() {
        let rows = seedRows()
        XCTAssertTrue(MarginsArrivalPreview.shows(rows, resumePlace: nil, hasFinishedSession: false))
        XCTAssertTrue(MarginsArrivalPreview.shows(rows, resumePlace: Position(charOffset: 0, mediaTimeMs: 0), hasFinishedSession: false))
        XCTAssertFalse(MarginsArrivalPreview.shows(rows, resumePlace: Position(charOffset: 0, mediaTimeMs: 780_000), hasFinishedSession: false), "Continue stays")
        XCTAssertFalse(MarginsArrivalPreview.shows(rows, resumePlace: Position(charOffset: 120), hasFinishedSession: false), "a text place counts")
        XCTAssertFalse(MarginsArrivalPreview.shows(rows, resumePlace: nil, hasFinishedSession: true))
        let allHeardOrMine = rows.filter { $0.hearing != .unheard }
        XCTAssertFalse(MarginsArrivalPreview.shows(allHeardOrMine, resumePlace: nil, hasFinishedSession: false))
    }

    func testWelcomeNamesEveryFriendWithSomethingUnheardAndCountsIt() {
        XCTAssertEqual(MarginsArrivalPreview.welcomeLine(seedRows()), "Sam and Rae left 5 Margins")
        let samOnly = seedRows().filter { $0.senderLabel == "Sam" && $0.hearing == .unheard }
        XCTAssertEqual(MarginsArrivalPreview.welcomeLine(Array(samOnly.prefix(1))), "Sam left 1 Margin")
    }

    /// A friend's label that names nobody reads "A friend" on the row, in "to …" and in the welcome, never a stand-in.
    /// Your own label is shown as it is.
    func testAFriendWhoseFileNamesNobodyReadsAsAFriend() {
        func row(_ id: String, _ label: String, depth: Int = 0, hearing: MarginsControlCenter.Hearing = .unheard)
            -> MarginsControlCenter.Row {
            MarginsControlCenter.Row(
                reference: .imported(id), depth: depth, senderLabel: label, hearing: hearing, words: .coming,
                leadIn: nil, timeMs: 1_000, isStarred: false, note: nil)
        }
        let unnamed = SharedPacketArrival.snapshotSenderLabel(nil)
        let table: [(label: String, shown: String)] = [
            ("Sam", "Sam"), (" Sam ", "Sam"), ("", "A friend"), ("   ", "A friend"), (unnamed, "A friend"),
            (unnamed.uppercased(), "A friend"), ("Someone", "A friend"), ("your  friend", "A friend"),
            ("Zoë", "Zoë"),
        ]
        for (label, shown) in table {
            XCTAssertEqual(row("a", label).shownName, shown, "label \(label.debugDescription)")
        }
        let yours = MarginsControlCenter.Row(
            reference: .local("y"), depth: 0, senderLabel: "You", hearing: .yours, words: .coming,
            leadIn: nil, timeMs: 1_000, isStarred: false, note: nil)
        XCTAssertEqual(yours.shownName, "You")

        let chain = [row("a", unnamed), row("b", "Sam", depth: 1), row("c", "Sam", depth: 2)]
        XCTAssertEqual(MarginsTabList.threads([row("a", "Sam"), row("b", unnamed, depth: 1), row("c", "Sam", depth: 2)])[0]
            .entries.map(\.replyTo), [nil, nil, "A friend"])
        XCTAssertEqual(MarginsArrivalPreview.welcomeLine(chain), "A friend and Sam left 3 Margins")
        XCTAssertEqual(MarginsArrivalPreview.welcomeLine([row("a", ""), row("b", unnamed)]), "A friend left 2 Margins")
    }

    // MARK: Autoplay menu on the existing auto-play path

    func testMenuValueRoundTripsThroughTheLayerSwitchAndThePreference() {
        for autoplay in MarginsControlCenter.Autoplay.allCases {
            let written = MarginsAutoplaySetting.writes(autoplay)
            XCTAssertEqual(MarginsAutoplaySetting.current(autoPlayOn: written.autoPlayOn, includesHeard: written.includesHeard), autoplay)
        }
        XCTAssertEqual(MarginsAutoplaySetting.current(autoPlayOn: false, includesHeard: true), .none)
    }

    func testUnheardGivesAHeardMarginTheToneAndChangesNothingElse() {
        typealias S = MarginsAutoplaySetting
        XCTAssertEqual(S.revealMode(.guided, heard: true, includesHeard: false), .companion)
        XCTAssertEqual(S.revealMode(.guided, heard: false, includesHeard: false), .guided)
        XCTAssertEqual(S.revealMode(.guided, heard: true, includesHeard: true), .guided)
        XCTAssertEqual(S.revealMode(.companion, heard: true, includesHeard: false), .companion)
        XCTAssertEqual(S.revealMode(.fresh, heard: true, includesHeard: false), .fresh)
        XCTAssertNil(S.revealMode(nil, heard: true, includesHeard: false))
        // The prompt style then does what the menu promises, through the one existing rule.
        let heardUnderUnheard = SharedMarginPromptStyle.style(revealMode: S.revealMode(.guided, heard: true, includesHeard: false), arrival: .crossed)
        XCTAssertNil(heardUnderUnheard.autoPlayAfterMs)
        XCTAssertFalse(heardUnderUnheard.pausesSource)
    }

    func testMenuShortWords() {
        XCTAssertEqual(MarginsControlCenter.Autoplay.allCases.map(\.shortTitle), ["Unheard", "All", "Off"])
    }
}

/// #6962: the "Link note" button opens the Margins tab at the note that is due.
final class LinkNoteScrollTargetTests: XCTestCase {
    private func thread(_ id: String, atMs: Int) -> MarginsTabList.Thread {
        var row = MarginsControlCenter.Row(
            reference: .imported(id), depth: 0, senderLabel: "AI", hearing: .unheard, words: .coming,
            leadIn: nil, timeMs: atMs, isStarred: false, note: nil)
        row.isLinkNote = true
        return MarginsTabList.threads([row])[0]
    }

    func testTheRequestedNoteIsFoundBeforeAndAfterKeep() {
        let threads = [thread("link:stop-1", atMs: 60_000), thread("link:stop-2", atMs: 1_865_000)]
        func target(_ requested: QuoteLinkNotes.Requested?) -> QuoteLinkNotes.ScrollTarget? {
            QuoteLinkNotes.scrollTarget(arriving: [], threads: threads, requested: requested)
        }
        let second = QuoteLinkNotes.ScrollTarget(scrollID: "imported-link:stop-2", rowID: "imported-link:stop-2")
        XCTAssertEqual(target(.init(id: "link:stop-2", atMs: 1_865_000)), second, "a kept note by its id")
        XCTAssertEqual(target(.init(id: QuoteLinkNotes.arrivingId(2), atMs: 1_865_000)), second,
                       "asked for before Keep, scrolled to after it")
        XCTAssertEqual(target(.init(id: QuoteLinkNotes.arrivingId(2), atMs: nil)), second, "a note with no time")
        XCTAssertEqual(target(nil), .init(scrollID: "imported-link:stop-1"), "no note named: the first, not washed")

        let arriving = [QuoteLinkNotes.Note(
            id: QuoteLinkNotes.arrivingId(2), number: 2, note: "The counterpoint", quote: nil, timeMs: 1_865_000, heard: false)]
        XCTAssertEqual(
            QuoteLinkNotes.scrollTarget(
                arriving: arriving, threads: threads, requested: .init(id: QuoteLinkNotes.arrivingId(2), atMs: 1_865_000)),
            .init(scrollID: QuoteLinkNotes.arrivingId(2), rowID: QuoteLinkNotes.arrivingId(2)), "still arriving: its own row")
    }

    /// #7101: two links kept on one episode both have a second stop.
    func testTheStopNumberPicksTheNoteAtItsPlaceAndThenTheNewestLink() {
        func target(_ threads: [MarginsTabList.Thread], atMs: Int?) -> String? {
            QuoteLinkNotes.scrollTarget(
                arriving: [], threads: threads, requested: .init(id: QuoteLinkNotes.arrivingId(2), atMs: atMs),
                linkLayers: ["newer", "older"])?.rowID
        }
        let apart = [thread("older:stop-2", atMs: 60_000), thread("newer:stop-2", atMs: 1_865_000)]
        XCTAssertEqual(target(apart, atMs: 60_000), "imported-older:stop-2", "the one at the asked place")
        XCTAssertEqual(target(apart, atMs: nil), "imported-newer:stop-2", "no time: the newest link")
        let together = [thread("older:stop-2", atMs: 60_000), thread("newer:stop-2", atMs: 60_000)]
        XCTAssertEqual(target(together, atMs: 60_000), "imported-newer:stop-2", "the same place: the newest link")
    }

    /// #7101: notes removed before the tap. Another link's note is never shown in their place.
    func testAnAskedNoteThatIsGoneGivesNothing() {
        let threads = [thread("other:stop-1", atMs: 60_000), thread("other:stop-3", atMs: 1_865_000)]
        XCTAssertNil(QuoteLinkNotes.scrollTarget(
            arriving: [], threads: threads, requested: .init(id: "gone:stop-2", atMs: 1_865_000)))
        // Another link's second stop at the same place, and with no time.
        for atMs in [1_865_000, nil] as [Int?] {
            XCTAssertNil(QuoteLinkNotes.scrollTarget(
                arriving: [], threads: [thread("other:stop-2", atMs: 1_865_000)],
                requested: .init(id: "gone:stop-2", atMs: atMs)), "asked at \(String(describing: atMs))")
        }
    }

    func testMoreAsksForTheFirstNoteAfterTheCueByName() throws {
        func first(_ fragment: String) throws -> QuoteLinkNotes.Requested? {
            guard case .success(let link) = QuoteLink.parse(
                fragment: "episode=https%3A%2F%2Fa.example%2Fep.mp3&by=Claude&" + fragment)
            else { throw CancellationError() }
            return QuoteLinkNotes.firstMore(link: link)
        }
        XCTAssertEqual(try first("at=00:30&note=Opening&at2=10:00&at3=20:00&note3=Third"),
                       .init(id: QuoteLinkNotes.arrivingId(3), atMs: 1_200_000), "a stop with no note is passed over")
        XCTAssertNil(try first("at=00:30&note=Opening"), "no other note")
        XCTAssertEqual(try first("at=00:30&note=Opening&q2=these+words&note2=Second"),
                       .init(id: QuoteLinkNotes.arrivingId(2), atMs: nil), "no time")
    }
}
