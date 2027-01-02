import SessionKit
import XCTest

/// #305 audit (Codex P2 on f7f5ef7): a long byline truncated the one-line detail text before the
/// item's length, so a listener couldn't see how long an article was. The length now has its own
/// part of the line, and only the rest gives way.
final class LibraryRowDetailTests: XCTestCase {
    func testTheLengthIsKeptApartFromTheTextThatTruncates() {
        let detail = LibraryRowDetail(
            byline: "The New York Review of Books", kind: "Article",
            length: "about 25 min", listening: "40%", status: "Opening audio unavailable · Live voice available"
        )
        XCTAssertEqual(detail.length, "about 25 min")
        XCTAssertFalse(detail.rest.contains("min"), "the truncating part never carries the length: \(detail.rest)")
        XCTAssertEqual(detail.rest, "The New York Review of Books · Article · 40% · Opening audio unavailable · Live voice available")
        XCTAssertEqual(detail.restAfterLength, " · " + detail.rest)
    }

    func testTheFullLineLeadsWithTheLength() {
        let detail = LibraryRowDetail(byline: "arxiv.org", kind: "PDF", length: "about 1 hr 5 min", listening: nil, status: "Offline")
        XCTAssertEqual(detail.fullLine, "about 1 hr 5 min · arxiv.org · PDF · Offline")
    }

    func testAPodcastWithoutALengthIsJustTheRest() {
        let detail = LibraryRowDetail(byline: "Radiolab", kind: "Podcast", length: nil, listening: "Completed", status: nil)
        XCTAssertNil(detail.length)
        XCTAssertEqual(detail.rest, "Radiolab · Podcast · Completed")
        XCTAssertEqual(detail.restAfterLength, detail.rest)
        XCTAssertEqual(detail.fullLine, detail.rest)
    }

    func testEmptyPartsAreSkipped() {
        let detail = LibraryRowDetail(byline: "", kind: "Text", length: "", listening: nil, status: "")
        XCTAssertNil(detail.length)
        XCTAssertEqual(detail.rest, "Text")
        XCTAssertEqual(detail.fullLine, "Text")
    }

    /// #4649: the reason a search listed the row leads the part that truncates, so a long byline cuts itself, not the reason.
    func testTheMatchNoteLeadsTheRestAndNothingChangesWithout() {
        let with = LibraryRowDetail(byline: "A Very Long Publication Name", kind: "Article", length: "25 min", listening: nil,
                                    status: "Offline", matched: "From Sam and 2 friends")
        XCTAssertEqual(with.rest, "From Sam and 2 friends · A Very Long Publication Name · Article · Offline")
        XCTAssertEqual(with.fullLine, "25 min · " + with.rest)
        XCTAssertEqual(with.length, "25 min")
        let without = LibraryRowDetail(byline: "A Very Long Publication Name", kind: "Article", length: "25 min", listening: nil, status: "Offline")
        XCTAssertEqual(without.rest, "A Very Long Publication Name · Article · Offline")
        XCTAssertEqual(LibraryRowDetail(byline: nil, kind: "Text", length: nil, listening: nil, status: nil, matched: "").rest, "Text", "an empty note adds no separator")
    }

    /// #5473: on a collection's screen the place leads the line with the length, and neither truncates.
    func testThePlaceAndTheLengthFormTheLead() {
        let detail = LibraryRowDetail(byline: "The Atlantic", kind: "Article", length: "41 min", listening: nil, status: nil, place: "3")
        XCTAssertEqual(detail.lead, "3 · 41 min")
        XCTAssertEqual(detail.restAfterLead, " · The Atlantic · Article")
        XCTAssertEqual(detail.fullLine, "3 · 41 min · The Atlantic · Article")
        XCTAssertFalse(detail.rest.contains("3"), "the truncating part never carries the place: \(detail.rest)")
    }

    func testAPlaceWithNoLengthIsTheLeadAlone() {
        let detail = LibraryRowDetail(byline: "Radiolab", kind: "Podcast", length: nil, listening: nil, status: nil, place: "5")
        XCTAssertEqual(detail.lead, "5")
        XCTAssertEqual(detail.fullLine, "5 · Radiolab · Podcast")
        XCTAssertEqual(detail.restAfterLead, " · Radiolab · Podcast")
    }

    func testALengthWithNoPlaceReadsAsItDidBefore() {
        let detail = LibraryRowDetail(byline: "arxiv.org", kind: "PDF", length: "about 1 hr 5 min", listening: nil, status: "Offline")
        XCTAssertEqual(detail.lead, "about 1 hr 5 min")
        XCTAssertEqual(detail.restAfterLead, detail.restAfterLength)
        XCTAssertEqual(detail.fullLine, "about 1 hr 5 min · arxiv.org · PDF · Offline")
        let bare = LibraryRowDetail(byline: nil, kind: "Text", length: nil, listening: nil, status: nil, place: "")
        XCTAssertNil(bare.lead, "an empty place adds nothing")
        XCTAssertEqual(bare.restAfterLead, "Text")
    }

    /// #7148's Design: "2 min · Opening only · 404media.co", so a long source cuts itself, not the label.
    func testAKindThatLeadsComesBeforeTheByline() {
        let detail = LibraryRowDetail(byline: "404media.co", kind: FreeOpening.rowLabel, length: "2 min",
                                      listening: nil, status: nil, kindLeads: true)
        XCTAssertEqual(detail.fullLine, "2 min · Opening only · 404media.co")
    }
}
