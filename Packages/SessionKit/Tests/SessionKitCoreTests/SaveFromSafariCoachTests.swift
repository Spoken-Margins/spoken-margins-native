import Foundation
import XCTest
@testable import SessionKit

/// #5837: "Save pages from Safari" counts as done on any share-extension save, read before the import, and the coach's
/// states after Try it.
final class SaveFromSafariCoachTests: XCTestCase {
    func testOnlyShareSheetArrivalsCount() {
        // The share extension's and the Safari extension's surfaces count, and so does every page-text handoff.
        XCTAssertTrue(ShareSetupRule.counts(.browserText))
        for surface in ["share_sheet", "share_sheet_pdf", "share_sheet_pdf_file", "safari_extension_pdf"] {
            XCTAssertTrue(ShareSetupRule.counts(.sourceLink(surface: surface)), surface)
        }
        // In-app doors never do: first-run Paste, the Add sheet, link lists, a lookalike, an empty surface.
        for surface in ["first_run_article", "add_sheet", "paste_and_go", "link_list", "Share_Sheet", " share_sheet", "share_sheet_x", ""] {
            XCTAssertFalse(ShareSetupRule.counts(.sourceLink(surface: surface)), surface)
        }
    }

    /// The case the old rule missed: the flag was set only after an import returned an item, so a link shared while
    /// offline (left waiting) never ticked the row.
    func testOfflineShareSheetLinkCountsBeforeItsImport() async {
        let arrivals: [String: ShareArrival] = [
            "source-link-1": .sourceLink(surface: "share_sheet"),
        ]
        var seenCalls = 0
        var importedBeforeSeen = false
        let report = await PendingHandoffDrain.run(
            payloadIDs: ["source-link-1"],
            importPayload: { _ in
                importedBeforeSeen = seenCalls == 0
                throw URLError(.notConnectedToInternet)
            },
            deletePayload: { _ in },
            quarantine: { _, _ in },
            network: { .offline },
            arrival: { arrivals[$0] },
            onShareSetupSeen: { _ in seenCalls += 1 }
        )
        XCTAssertEqual(report.outcomes.map(\.outcome), [.waitingForNetwork])
        XCTAssertTrue(report.shareSetupSeen)
        XCTAssertEqual(seenCalls, 1)
        XCTAssertFalse(importedBeforeSeen, "the setup counts when the payload is read, before the import")
    }

    func testFailedShareStillCountsAndInAppLinksDoNot() async {
        let arrivals: [String: ShareArrival] = [
            "a": .sourceLink(surface: "first_run_article"),
            "b": .sourceLink(surface: "share_sheet_pdf"),
            "c": .sourceLink(surface: "share_sheet"),
        ]
        var seenIDs: [String] = []
        let report = await PendingHandoffDrain.run(
            payloadIDs: ["a", "b", "c"],
            importPayload: { id in if id == "b" { throw URLError(.badServerResponse) } },
            deletePayload: { _ in },
            quarantine: { _, _ in },
            network: { .online },
            arrival: { arrivals[$0] },
            onShareSetupSeen: { seenIDs.append($0) }
        )
        XCTAssertTrue(report.shareSetupSeen)
        XCTAssertEqual(seenIDs, ["b", "c"], "each share-sheet payload by id, the in-app one never")

        let inAppOnly = await PendingHandoffDrain.run(
            payloadIDs: ["a"],
            importPayload: { _ in },
            deletePayload: { _ in },
            quarantine: { _, _ in },
            arrival: { arrivals[$0] }
        )
        XCTAssertFalse(inAppOnly.shareSetupSeen)
        // A drain with no arrival reader (every caller before #5837) reports nothing.
        let unread = await PendingHandoffDrain.run(payloadIDs: ["c"], importPayload: { _ in }, deletePayload: { _ in }, quarantine: { _, _ in })
        XCTAssertFalse(unread.shareSetupSeen)
    }

    /// The audit's case: a link waiting offline is read by every drain; only its first read is a new share.
    func testARereadPayloadIsNotANewShare() async {
        var ledger = ShareArrivalLedger()
        for _ in 0..<3 {
            _ = await PendingHandoffDrain.run(
                payloadIDs: ["waiting"],
                importPayload: { _ in throw URLError(.notConnectedToInternet) },
                deletePayload: { _ in },
                quarantine: { _, _ in },
                network: { .offline },
                arrival: { _ in .sourceLink(surface: "share_sheet_pdf") },
                onShareSetupSeen: { ledger.note($0) }
            )
        }
        XCTAssertEqual(ledger.count, 1)
        let atOpen = ledger.count
        _ = ledger.note("waiting") // a coach opened now, and the next drain reads the same link again
        XCTAssertEqual(ledger.count, atOpen, "a re-read never turns the coach to Saved")
        XCTAssertTrue(ledger.note("new-share"))
        XCTAssertGreaterThan(ledger.count, atOpen)
    }

    func testCoachStates() {
        typealias S = SaveFromSafariCoachState
        func reduce(_ result: S.SheetResult?, seen: Bool = false, item: Bool = false, online: Bool = true, at elapsed: Double = 0) -> S {
            S.reduce(sheetResult: result, arrivalSeen: seen, itemFound: item, online: online, elapsed: elapsed)
        }
        XCTAssertEqual(reduce(nil), .coaching)
        XCTAssertEqual(reduce(.cancelled), .notSaved(.notSent))
        XCTAssertEqual(reduce(.otherApp), .notSaved(.notSent))
        XCTAssertEqual(reduce(.ours), .saving)
        XCTAssertEqual(reduce(.ours, at: 14.9), .saving)
        XCTAssertEqual(reduce(.ours, at: 15), .notSaved(.extensionFailed))
        XCTAssertEqual(reduce(.ours, seen: true), .saved(.fetching))
        XCTAssertEqual(reduce(.ours, seen: true, at: 20), .saved(.later))
        XCTAssertEqual(reduce(.ours, seen: true, online: false), .saved(.offline))
        XCTAssertEqual(reduce(.ours, seen: true, item: true, online: false, at: 30), .saved(.ready))
        // Shared from real Safari while the coach was open, or a cancelled sheet followed by a Safari share.
        XCTAssertEqual(reduce(nil, seen: true, item: true), .saved(.ready))
        XCTAssertEqual(reduce(.cancelled, seen: true), .saved(.fetching))
        XCTAssertTrue(S.saved(.ready).canPlay)
        for state in [S.coaching, .saving, .saved(.fetching), .saved(.offline), .saved(.later), .notSaved(.notSent)] {
            XCTAssertFalse(state.canPlay, "\(state)")
        }
    }

    func testStepsKeepIOS26Labels() {
        let steps = SaveFromSafariCoach.steps
        XCTAssertEqual(steps.count, 4)
        XCTAssertEqual(SaveFromSafariCoach.spokenSteps.count, 4)
        XCTAssertTrue(steps[0].contains("•••"), "Share sits in Safari's ••• menu on iOS 26")
        XCTAssertTrue(steps[2].contains("✓"), "the Apps list closes with a checkmark, not Done")
        XCTAssertFalse(steps.joined().contains("Done"))
        XCTAssertEqual(SaveFromSafariCoach.steps(isPad: true).first, "Tap Share")
        XCTAssertEqual(Array(SaveFromSafariCoach.steps(isPad: true).dropFirst()), Array(steps.dropFirst()))
        XCTAssertEqual(SaveFromSafariCoach.spokenSteps(isPad: true).count, 4)
        // Help keeps #5305's five steps (ShareSheetHelpTests holds their words).
        XCTAssertEqual(ShareSheetHelp.steps.count, 5)
    }

    /// The audit's case on 2d01c5b: under Reduce Motion a tapped step 3 stayed lit through a cancelled Try it. Try it
    /// clears the tap (the sheet does), so Not saved shows step 2; a tap after Not saved wins again.
    func testLitStepOrder() {
        typealias C = SaveFromSafariCoach
        XCTAssertEqual(C.litStep(tapped: nil, notSaved: true, reduceMotion: true, loop: 2), 1)
        XCTAssertEqual(C.litStep(tapped: nil, notSaved: true, reduceMotion: false, loop: nil), 1, "AX sizes too")
        XCTAssertEqual(C.litStep(tapped: 3, notSaved: true, reduceMotion: true, loop: 2), 3, "a tap after Not saved")
        XCTAssertEqual(C.litStep(tapped: nil, notSaved: false, reduceMotion: true, loop: 2), 0)
        XCTAssertNil(C.litStep(tapped: nil, notSaved: false, reduceMotion: true, loop: nil))
        XCTAssertEqual(C.litStep(tapped: nil, notSaved: false, reduceMotion: false, loop: 2), 2)
        XCTAssertNil(C.litStep(tapped: nil, notSaved: false, reduceMotion: false, loop: nil))
    }

    func testPictureLoop() {
        XCTAssertEqual((0..<5).map { SaveFromSafariCoach.scene(elapsed: Double($0) * 3, afterTryIt: false) }, [0, 1, 2, 3, 0])
        XCTAssertEqual((0..<4).map { SaveFromSafariCoach.scene(elapsed: Double($0) * 3, afterTryIt: true) }, [1, 2, 1, 2])
        XCTAssertEqual(SaveFromSafariCoach.scene(elapsed: -1, afterTryIt: false), 0)
    }

    func testSamplePage() {
        XCTAssertEqual(SaveFromSafariCoach.samplePageURL.host(), "en.wikipedia.org")
        XCTAssertEqual(SaveFromSafariCoach.shareExtensionActivityType, "com.spokenmargins.native.share")
    }
}
