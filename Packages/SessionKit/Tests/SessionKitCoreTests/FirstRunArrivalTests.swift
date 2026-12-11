import XCTest
@testable import SessionKit

/// #5626: what the pick shows for shares that arrived before the first launch.
final class FirstRunArrivalTests: XCTestCase {
    func testNothingListedShowsThePlainPick() {
        XCTAssertNil(FirstRunArrival().shown)
    }

    func testOneShareLoadsThenIsReady() {
        var arrival = FirstRunArrival()
        arrival.listed(["a"])
        XCTAssertEqual(arrival.shown?.hero.state, .loading)
        XCTAssertEqual(arrival.shown?.heading, "You sent this")
        arrival.reading("a", host: "example.com", title: "A Slow Read")
        XCTAssertEqual(arrival.shown?.hero.host, "example.com")
        arrival.added("a", itemId: "item-1")
        XCTAssertEqual(arrival.shown?.hero.state, .ready)
        XCTAssertEqual(arrival.shown?.hero.itemId, "item-1")
        XCTAssertEqual(arrival.itemIds, ["item-1"])
        XCTAssertTrue(arrival.shows(id: "item-1"))
        XCTAssertTrue(arrival.shows(id: "a"))
        XCTAssertFalse(arrival.shows(id: "other"))
    }

    func testThreeSharesAreACardAndTwoRows() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b", "c"])
        arrival.added("a", itemId: "1"); arrival.added("b", itemId: "2"); arrival.added("c", itemId: "3")
        let shown = arrival.shown
        XCTAssertEqual(shown?.hero.itemId, "3", "the newest added is the card")
        XCTAssertEqual(shown?.others.map(\.itemId), ["2", "1"])
        XCTAssertEqual(shown?.moreCount, 0)
        XCTAssertEqual(shown?.heading, "You sent these")
    }

    func testFiveSharesCountTheRest() {
        var arrival = FirstRunArrival()
        let ids = ["a", "b", "c", "d", "e"]
        arrival.listed(ids)
        for (index, id) in ids.enumerated() { arrival.added(id, itemId: "item-\(index)") }
        XCTAssertEqual(arrival.shown?.others.count, 2)
        XCTAssertEqual(arrival.shown?.moreCount, 2)
        XCTAssertEqual(FirstRunArrival.moreLine(2), "And 2 more in your Library.")
        XCTAssertNil(FirstRunArrival.moreLine(0))
    }

    func testTheSamePageSharedTwiceIsOneCard() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b"])
        arrival.added("a", itemId: "same"); arrival.added("b", itemId: "same")
        XCTAssertEqual(arrival.shown?.others, [])
        XCTAssertEqual(arrival.shown?.heading, "You sent this")
    }

    func testALinkKeptForTheNetworkIsOffline() {
        var arrival = FirstRunArrival()
        arrival.listed(["a"])
        arrival.waiting("a")
        XCTAssertEqual(arrival.shown?.hero.state, .offline)
    }

    func testAFailureIsTheCardWithItsReason() {
        var arrival = FirstRunArrival()
        arrival.listed(["a"])
        arrival.failed("a", reason: "The page had no text.")
        XCTAssertEqual(arrival.shown?.hero.state, .failed(reason: "The page had no text."))
        XCTAssertNil(arrival.shown?.failureLine)
    }

    func testAFailureBesideAReadyCardIsOneLine() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b"])
        arrival.added("a", itemId: "1")
        arrival.failed("b", reason: "No text.")
        let shown = arrival.shown
        XCTAssertEqual(shown?.hero.itemId, "1")
        XCTAssertEqual(shown?.others, [], "a failure gets no row")
        XCTAssertEqual(shown?.failureLine, "1 couldn't come in: No text.")
        XCTAssertEqual(shown?.heading, "You sent this")
    }

    func testOnlyFailuresShowTheNewestFailure() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b"])
        arrival.failed("a", reason: "first"); arrival.failed("b", reason: "second")
        XCTAssertEqual(arrival.shown?.hero.id, "b")
        XCTAssertEqual(arrival.shown?.others, [])
    }

    func testADroppedCardFallsBackToTheNextThenToThePick() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b"])
        arrival.dropped("b")
        XCTAssertEqual(arrival.shown?.hero.id, "a")
        arrival.endPass(listed: ["a"], settled: [])
        XCTAssertNil(arrival.shown, "nothing stays loading after a pass that gave it no outcome")
    }

    func testAPassLeavesSettledSharesAlone() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b"])
        arrival.waiting("a")
        arrival.added("b", itemId: "2")
        arrival.endPass(listed: ["a", "b"], settled: ["a", "b"])
        XCTAssertEqual(arrival.shown?.hero.itemId, "2")
        XCTAssertEqual(arrival.shown?.others.map(\.state), [.offline])
    }

    func testAFailedShareListedAgainIsLoading() {
        var arrival = FirstRunArrival()
        arrival.listed(["a"])
        arrival.waiting("a")
        arrival.listed(["a"])
        XCTAssertEqual(arrival.shown?.hero.state, .loading)
    }

    func testAShareReportedOnlyByItsItemShows() {
        var arrival = FirstRunArrival()
        arrival.added("item:audio-1", itemId: "audio-1")
        XCTAssertEqual(arrival.shown?.hero.itemId, "audio-1")
    }

    func testAccessibilitySizesDropTheRowsIntoTheCount() {
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b", "c"])
        arrival.added("a", itemId: "1"); arrival.added("b", itemId: "2"); arrival.added("c", itemId: "3")
        let shown = arrival.shown(accessibilitySize: true)
        XCTAssertEqual(shown?.others, [])
        XCTAssertEqual(shown?.moreCount, 2)
    }

    func testWords() {
        XCTAssertEqual(FirstRunArrivalWords.sourceLine(sourceURL: "https://www.Example.com/a"), "example.com")
        XCTAssertNil(FirstRunArrivalWords.sourceLine(sourceURL: "file:///tmp/a.pdf"))
        XCTAssertNil(FirstRunArrivalWords.sourceLine(sourceURL: nil))
        XCTAssertEqual(FirstRunArrivalWords.kindLine(kind: "Article", length: "14 min"), "Article · 14 min")
        XCTAssertEqual(FirstRunArrivalWords.kindLine(kind: "PDF", length: nil), "PDF")
        XCTAssertEqual(FirstRunArrivalWords.pendingTitle(title: nil, host: "example.com"), "A page from example.com")
        XCTAssertEqual(FirstRunArrivalWords.pendingTitle(title: "T", host: "example.com"), "T")
        XCTAssertEqual(
            FirstRunArrivalWords.accessibilityLabel(
                heading: "You sent this", title: "The Case for Reading Slowly", source: "tidewater-review.com",
                kind: "Article", spokenLength: "about 14 minutes"),
            "You sent this: The Case for Reading Slowly, tidewater-review.com, article, about 14 minutes.")
    }
}
