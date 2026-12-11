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
        arrival.reading("a", sourceURL: "https://example.com/slow", title: "A Slow Read")
        XCTAssertEqual(arrival.shown?.hero.host, "example.com")
        arrival.added("a", itemId: "item-1")
        XCTAssertEqual(arrival.shown?.hero.state, .ready)
        XCTAssertEqual(arrival.shown?.hero.itemId, "item-1")
        XCTAssertEqual(arrival.itemIds, ["item-1"])
        XCTAssertTrue(arrival.shows(id: "item-1"))
        XCTAssertTrue(arrival.shows(id: "a"))
        XCTAssertFalse(arrival.shows(id: "other"))
    }

    /// #6147: the launch's look in the handoff folders shows Loading cards before any drain listed, under the drain's
    /// own ids, and never undoes what a drain already reported.
    func testExpectedSharesLoadAndKeepWhatADrainSaid() {
        var arrival = FirstRunArrival()
        arrival.listed(["text:a"])
        arrival.added("text:a", itemId: "item-a")
        arrival.listed(["text:c"])
        arrival.failed("text:c", reason: "Unreadable")
        arrival.expected(["text:a", "text:b", "text:c"], fileDates: ["text:b": Date(timeIntervalSince1970: 1)])
        XCTAssertEqual(arrival.shown?.hero.itemId, "item-a", "a ready card stays the card")
        XCTAssertEqual(arrival.shown?.others.map(\.id), ["text:b"])
        XCTAssertEqual(arrival.shown?.others.first?.state, .loading)
        XCTAssertEqual(arrival.shown?.failureLine, "1 couldn't come in: Unreadable", "a failure the drain reported stays one")

        var fresh = FirstRunArrival()
        fresh.expected(["link:x"])
        XCTAssertEqual(fresh.shown?.hero.state, .loading)
        XCTAssertEqual(fresh.shown?.heading, "You sent this")
        fresh.listed(["link:x"])
        fresh.added("link:x", itemId: "item-x")
        XCTAssertEqual(fresh.shown?.hero.id, "link:x", "the drain carries on the same card")
        XCTAssertEqual(fresh.shown?.others, [])
        fresh.expected([])
        XCTAssertEqual(fresh.shown?.hero.state, .ready)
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

    /// The audit on 050aaa1: the drain imports every link before any page, so import order made a 9:00 page the card
    /// over a 9:05 link. The card is the newest by handoff file date.
    func testTheCardIsTheNewestByHandoffFileDate() {
        let nine = Date(timeIntervalSince1970: 1_800_000_000)
        var arrival = FirstRunArrival()
        arrival.listed(["link:l"], fileDates: ["link:l": nine.addingTimeInterval(300)])
        arrival.listed(["text:t"], fileDates: ["text:t": nine])
        arrival.added("link:l", itemId: "link-item")
        arrival.added("text:t", itemId: "page-item")
        XCTAssertEqual(arrival.shown?.hero.itemId, "link-item", "the 9:05 link, not the page imported after it")
        XCTAssertEqual(arrival.shown?.others.map(\.itemId), ["page-item"])
        XCTAssertEqual(arrival.itemIds, ["link-item", "page-item"])
    }

    func testAShareWithNoFileDateIsDatedWhenReported() {
        let nine = Date(timeIntervalSince1970: 1_800_000_000)
        var arrival = FirstRunArrival()
        arrival.listed(["text:t"], fileDates: ["text:t": nine])
        arrival.added("text:t", itemId: "page")
        arrival.added("item:audio", itemId: "audio", now: nine.addingTimeInterval(-60))
        XCTAssertEqual(arrival.shown?.hero.itemId, "page")
        arrival.added("item:late", itemId: "late", now: nine.addingTimeInterval(60))
        XCTAssertEqual(arrival.shown?.hero.itemId, "late")
    }

    func testTheSameItemSharedTwiceTakesTheNewerDate() {
        let nine = Date(timeIntervalSince1970: 1_800_000_000)
        var arrival = FirstRunArrival()
        arrival.listed(["a", "b", "c"], fileDates: ["a": nine.addingTimeInterval(120), "b": nine.addingTimeInterval(60), "c": nine])
        arrival.added("a", itemId: "same"); arrival.added("c", itemId: "other"); arrival.added("b", itemId: "same")
        XCTAssertEqual(arrival.shown?.hero.itemId, "same")
        XCTAssertEqual(arrival.shown?.others.map(\.itemId), ["other"])
    }

    /// The audit on 050aaa1: a refusal's card read "Couldn't read it: That Google Doc is private…". The Design gives a
    /// refusal its banner's text, and only a quarantine the "Couldn't read it: " prefix.
    func testARefusalReadsItsBannerTextAndAQuarantineItsReason() {
        XCTAssertEqual(
            FirstRunArrivalWords.statusLine(for: .failed(reason: "private", refusal: "That Google Doc is private, so it wasn't added.")),
            "That Google Doc is private, so it wasn't added.")
        XCTAssertEqual(
            FirstRunArrivalWords.statusLine(for: .failed(reason: "Talk.mp3 is too long.", refusal: "Talk.mp3 couldn't be added: Talk.mp3 is too long.")),
            "Talk.mp3 couldn't be added: Talk.mp3 is too long.")
        XCTAssertEqual(FirstRunArrivalWords.statusLine(for: .failed(reason: " The site didn't send any text. ")),
                       "Couldn't read it: The site didn't send any text.")
        XCTAssertEqual(FirstRunArrivalWords.statusLine(for: .offline), FirstRunArrivalWords.offlineLine)
        XCTAssertNil(FirstRunArrivalWords.statusLine(for: .loading))
        XCTAssertNil(FirstRunArrivalWords.statusLine(for: .ready))
        var arrival = FirstRunArrival()
        arrival.failed("link:doc", reason: "private", refusal: "That Google Doc is private, so it wasn't added.")
        XCTAssertEqual(arrival.shown?.hero.state, .failed(reason: "private", refusal: "That Google Doc is private, so it wasn't added."))
    }

    /// The audit on 050aaa1: Skip or a tile's sound dropped the private Google Doc's banner because the card had said
    /// it, and with it Show how, the only way to its copy steps (the payload is deleted, so no Import Inbox entry).
    func testABannerWithAnActionTheCardLacksIsNeverDropped() {
        var arrival = FirstRunArrival()
        arrival.failed("link:doc", reason: "private", refusal: "That Google Doc is private, so it wasn't added.")
        arrival.listed(["text:t"]); arrival.added("text:t", itemId: "page")
        XCTAssertFalse(arrival.dropsBanner(about: ["link:doc"], carriesOwnAction: true))
        XCTAssertTrue(arrival.dropsBanner(about: ["link:doc"], carriesOwnAction: false))
        XCTAssertTrue(arrival.dropsBanner(about: ["page"], carriesOwnAction: false))
        XCTAssertFalse(arrival.dropsBanner(about: ["page", "elsewhere"], carriesOwnAction: false))
        XCTAssertFalse(arrival.dropsBanner(about: [], carriesOwnAction: false), "a banner about nothing the card shows posts")
    }

    /// The audit on 050aaa1: Loading drew no source line until the drain read the handoff's host, so the title and
    /// Play moved down when it came. A bar holds the line's place.
    func testLoadingHoldsTheSourceLinesPlace() {
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: nil, loading: true, problem: false), .placeholder)
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: "", loading: true, problem: false), .placeholder)
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: "example.com", loading: true, problem: false), .text("example.com"))
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: "example.com", loading: false, problem: false), .text("example.com"))
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: nil, loading: false, problem: false), .hidden, "a file has no source line")
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: "example.com", loading: false, problem: true), .hidden)
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: nil, loading: true, problem: true), .hidden)
        XCTAssertEqual(FirstRunArrivalWords.sourceSlot(source: nil, loading: true, problem: false, sourceless: true), .hidden,
                       "a file shared as a link has no source line at Ready, so Loading holds no bar for one")
    }

    /// The audit on 4e62015: before the item was ready the card showed the handoff's raw host ("www.theguardian.com",
    /// capitals and all), which became "theguardian.com" at Ready. The reducer takes the URL and says the host as the
    /// source line does, so no drain can hand it a raw one.
    func testReadingSaysTheHostAsTheSourceLineDoes() {
        let rows: [(name: String, sourceURL: String?, host: String?, sourceless: Bool)] = [
            ("www", "https://www.theguardian.com/world/2026/a", "theguardian.com", false),
            ("capitals", "https://WWW.Example.COM/a", "example.com", false),
            ("trailing dot", "https://example.com./a", "example.com", false),
            ("www and trailing dot", "https://www.example.com./a", "example.com", false),
            ("no www", "https://news.example.org/a", "news.example.org", false),
            ("plain http", "http://www.example.com", "example.com", false),
            ("surrounding whitespace", "  https://www.example.com/a \n", "example.com", false),
            ("shared text with a link in it", "Read this https://www.example.com/a please", "example.com", false),
            ("a file", "file:///tmp/a.pdf", nil, true),
            ("not a web scheme", "mailto:someone@example.com", nil, true),
            ("empty", "", nil, false),
            ("none", nil, nil, false),
        ]
        for row in rows {
            var arrival = FirstRunArrival()
            arrival.listed(["a"])
            arrival.reading("a", sourceURL: row.sourceURL, title: nil)
            let hero = arrival.shown?.hero
            XCTAssertEqual(hero?.host, row.host, row.name)
            XCTAssertEqual(hero?.isSourceless, row.sourceless, row.name)
            XCTAssertEqual(hero?.host, FirstRunArrivalWords.sourceLine(sourceURL: row.sourceURL), "\(row.name): Loading and Ready agree")
        }
        var offline = FirstRunArrival()
        offline.reading("a", sourceURL: "https://www.theguardian.com/a", title: nil)
        offline.waiting("a")
        XCTAssertEqual(FirstRunArrivalWords.pendingTitle(title: nil, host: offline.shown?.hero.host), "A page from theguardian.com")
    }

    func testWords() {
        XCTAssertEqual(FirstRunArrivalWords.sourceLine(sourceURL: "https://www.Example.com/a"), "example.com")
        XCTAssertNil(FirstRunArrivalWords.sourceLine(sourceURL: "file:///tmp/a.pdf"))
        XCTAssertNil(FirstRunArrivalWords.sourceLine(sourceURL: nil))
        XCTAssertEqual(FirstRunArrivalWords.sourceLine(sourceURL: "https://www.example.com./a"), "example.com")
        XCTAssertEqual(FirstRunArrivalWords.sourceLine(sourceURL: "See https://www.example.com/a"), "example.com")
        // A share-extension page: no source URL, its address in the source reference (Test Desk on ff57dea).
        XCTAssertEqual(FirstRunArrivalWords.readySourceLine(
            sourceURL: nil, sourceReference: "https://www.tidewater-review.example/slow", pendingHost: nil), "tidewater-review.example")
        XCTAssertEqual(FirstRunArrivalWords.readySourceLine(
            sourceURL: "https://a.example/x", sourceReference: "https://b.example/y", pendingHost: "c.example"), "a.example")
        XCTAssertEqual(FirstRunArrivalWords.readySourceLine(
            sourceURL: nil, sourceReference: "file:///tmp/a.pdf", pendingHost: "c.example"), "c.example")
        XCTAssertNil(FirstRunArrivalWords.readySourceLine(sourceURL: nil, sourceReference: "/tmp/a.pdf", pendingHost: nil))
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
