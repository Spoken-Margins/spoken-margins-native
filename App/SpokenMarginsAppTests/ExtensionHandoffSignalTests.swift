import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #6529: the share card's ping reaches the app, and a drain leaves a Google Doc link the card may still swap for its Word
/// file. The rule is host-tested in SessionKit (`GoogleDocShareHoldTests`); this is the wiring on a real Darwin
/// notification and a real hand-off folder.
@MainActor
final class ExtensionHandoffSignalTests: XCTestCase {
    func testAPostFromAnyProcessReachesTheObserverOnMain() async {
        let heard = expectation(description: "ping heard")
        heard.assertForOverFulfill = false
        let observation = HandoffWrittenSignal.Observation {
            XCTAssertTrue(Thread.isMainThread)
            heard.fulfill()
        }
        defer { observation.cancel() }
        XCTAssertTrue(observation.isActive)
        HandoffWrittenSignal.post()
        await fulfillment(of: [heard], timeout: 10)
    }

    func testACancelledObservationHearsNothing() async {
        let unheard = expectation(description: "no ping after cancel")
        unheard.isInverted = true
        let observation = HandoffWrittenSignal.Observation { unheard.fulfill() }
        observation.cancel()
        XCTAssertFalse(observation.isActive)
        HandoffWrittenSignal.post()
        await fulfillment(of: [unheard], timeout: 1)
    }

    func testAFreshShareSheetDocLinkIsHeldAndOtherHandoffsAreNot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-hold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SourceLinkHandoffStore(baseDirectory: root)
        let doc = "https://docs.google.com/document/d/1AbC-dEf_GhIjKlMnOpQrStUvWxYz0123456789/edit"
        let docId = try store.save(SourceLinkHandoff(
            id: "source-link-doc", inputURL: doc, sourceSurface: "share_sheet", startSession: false))
        let pageId = try store.save(SourceLinkHandoff(
            id: "source-link-page", inputURL: "https://example.com/a", sourceSurface: "share_sheet", startSession: false))
        let listing = try store.pendingPayloads()
        XCTAssertEqual(Set(listing.map(\.id)), [docId, pageId])

        let now = Date()
        let held = GoogleDocShareHoldTimer.held(listing, store: store, now: now)
        XCTAssertEqual(Array(held.keys), [docId])
        XCTAssertGreaterThan(held[docId]!, now)

        let later = now.addingTimeInterval(GoogleDocShareHold.window + 1)
        XCTAssertTrue(GoogleDocShareHoldTimer.held(listing, store: store, now: later).isEmpty)
    }
}
