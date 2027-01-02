import SessionKit
import XCTest
@testable import SpokenMarginsApp

/// #7083: after Next Margin and a rewind, a quote link's note crossed in play shows its card (or the "1 note" sign, which
/// reads the same `floatingMarginCard`). Next Margin starts a moment that runs until the friend's Margin plays, and any
/// running moment used to silence every note. A real source plays, so the crossing is the app's own, not a set value.
@MainActor
final class LinkNoteAfterNextMarginAppTests: XCTestCase {
    func testANoteCrossedAfterNextMarginAndARewindShowsAndTheFriendsVoiceHidesIt() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, friendMarginAtMs: 27_000)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let itemId = model.selectedItem.id
        guard case .success(let link) = QuoteLink.parse(
            fragment: "episode=https%3A%2F%2Fa.example%2Fep.mp3&by=Claude&at=00:01&note=Opening&at2=00:08&note2=Second")
        else { return XCTFail("parse refused") }
        model.quoteLink.show(QuoteLinkArrival.Card(
            link: link, itemId: itemId, estimateMs: 1_000,
            state: QuoteLinkCardState(link: link, finding: .aboutHere(atMs: 1_000), isKept: false)))

        // What the Next Margin pill does before a lead-in (`MarginsTabSource.jump`).
        model.goToSharedMargin(SharedMarginRow(interjection: fixture.record, layer: fixture.layer, itemTitle: "Real source"))
        defer { model.endMarginMoment() }
        XCTAssertEqual(model.marginMoment?.phase, .leadIn, "Next Margin started the friend's moment")

        // A seek past the note raises nothing.
        model.seekMedia(toMediaTimeMs: 12_000)
        try await fixture.waitUntil("the source plays on past the note") {
            model.snapshot.status == .playing && (model.snapshot.currentMediaTimeMs ?? 0) >= 12_500
        }
        XCTAssertNil(model.silentMarginLanding, "a seek past the note raised it")

        model.seekMedia(toMediaTimeMs: 6_000)
        try await fixture.waitUntil("the source plays from before the note") {
            model.snapshot.status == .playing && (6_000..<8_000).contains(model.snapshot.currentMediaTimeMs ?? 0)
        }
        XCTAssertNil(model.floatingMarginCard, "the note is not reached yet")
        XCTAssertEqual(model.marginMoment?.phase, .leadIn, "the rewind leaves the moment running")
        try await fixture.waitUntil("the source is past the note") { (model.snapshot.currentMediaTimeMs ?? 0) >= 9_000 }
        XCTAssertEqual(model.marginMoment?.phase, .leadIn)
        XCTAssertEqual(model.floatingMarginCard?.subject, .linkNote(atMs: 8_000), "the crossed note shows no sign")
        guard case .comingUp? = model.pinnedMarginCard?.stage else {
            return XCTFail("the friend's countdown lost the slot: \(String(describing: model.pinnedMarginCard?.stage))")
        }

        // The friend's voice hides it, though the note's 30 s are not over.
        model.playMarginMomentNow()
        try await fixture.waitUntil("the friend's voice has the floor") { model.marginMoment?.isPlayingMargin == true }
        XCTAssertNotNil(model.shownSilentMarginLanding, "the case this guards: the note is still within its 30 s")
        XCTAssertNil(model.floatingMarginCard, "the note shows over the friend's voice")
    }
}
