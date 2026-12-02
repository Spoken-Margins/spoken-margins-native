import Foundation
import XCTest
import SessionKit
import SessionKitSharing

/// #969: one Margin's steps in "Prepare All Included", driven through the real `BulkPreparationRun`, with real files
/// for the recording and the cleaned copy. A step that must wait (the pause analysis, the render) parks on a gate the
/// test opens, so "Cancel lands while the render is out" is exact; waits are on state, with a deadline as a ceiling.
@MainActor
final class BulkShareDraftPreparationTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bulk-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("recording".utf8).write(to: folder.appendingPathComponent("margin.m4a"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: One Margin, start to end

    func testAMarginWithItsRecordingIsCleanedAndCounted() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        let renders = Recorder()
        let preparation = BulkShareDraftPreparation(
            analyze: { _, _ in [pause] },
            render: { _, destination, decisions in
                renders.add(decisions.map(\.id).joined(separator: ","))
                try Data("cleaned".utf8).write(to: destination)
                return 1_234
            },
            discardStaleCopy: { _ in XCTFail("nothing is stale") }
        )
        host.preparation = preparation
        host.startLikeTheSwitch()
        try await waitUntil("the run completes") { host.log.contains(.completed) }

        let result = try XCTUnwrap(host.bulkShareDrafts.first)
        XCTAssertEqual(host.log, [.finishedOne(prepared: true), .completed])
        XCTAssertTrue(result.currentEditState.automaticCleanupEnabled)
        XCTAssertEqual(result.editHistoryIndex, 1, "turning cleanup on is one edit the sender can undo")
        XCTAssertEqual(result.acousticPauseDecisions, [pause])
        XCTAssertEqual(result.representationChoice, .cleaned)
        XCTAssertEqual(result.cleanedAudioDurationMs, 1_234)
        let cleaned = try XCTUnwrap(result.cleanedAudioURL)
        XCTAssertEqual(cleaned.lastPathComponent, "cleaned-session--a.m4a", "named by pass and Margin, so two passes' ij-001 never share a copy (#4688)")
        XCTAssertTrue(cleaned.path.hasPrefix(folder.path), "the copy goes in the folder the host gave")
        XCTAssertEqual(try String(contentsOf: cleaned, encoding: .utf8), "cleaned")
        XCTAssertFalse(result.isAnalyzingPauses)
        XCTAssertFalse(result.isPreparingCleanup)
        XCTAssertNil(result.preparationMessage)
        XCTAssertGreaterThan(result.renderGeneration, 0, "every change of the words and the render itself move it")
        XCTAssertEqual(host.bulkAutomaticallyCleanedDraftIDs, [a])
        XCTAssertEqual(renders.values.count, 1)
        XCTAssertTrue(try XCTUnwrap(renders.values.first).contains("acoustic"), "the render gets the pauses the analysis found")
        XCTAssertTrue(host.failures.isEmpty)
    }

    /// Each way one Margin falls back: what the row says, what goes instead, and what the support report keeps.
    /// The reason never reaches the row (#3853). A failed long-pause check alone still makes the voice without ums, so
    /// the run counts it prepared (#5462).
    func testEachFallbackSaysOneThingOnTheRowAndKeepsItsReasonOffIt() async throws {
        struct Row {
            let name: String
            var recordingGone = false
            var analysisFails = false
            var renderFails = false
            var noStorage = false
            let message: String
            let choice: ShareMarginRepresentationChoice
            let failure: String?
            var prepared = false
        }
        let gone = ShareCleanupWords.Failure.recordingMissing.message
        let pause = ShareCleanupWords.Failure.pauseAnalysisUnavailable.message
        let voice = ShareCleanupWords.Failure.voiceNotPrepared.message
        let rows = [
            Row(name: "recording gone", recordingGone: true, message: gone, choice: .textOnly, failure: nil),
            Row(name: "pause analysis fails", analysisFails: true, message: pause, choice: .cleaned, failure: "pause_analysis:",
                prepared: true),
            Row(name: "render fails", renderFails: true, message: voice, choice: .original, failure: "render:"),
            Row(name: "analysis and render fail", analysisFails: true, renderFails: true,
                message: "\(voice) \(pause)", choice: .original, failure: "render:"),
            Row(name: "no storage", noStorage: true, message: voice, choice: .original, failure: "render_storage_unavailable"),
        ]
        for row in rows {
            var margin = draft("a")
            if row.recordingGone { margin.interjection.audioPath = "gone.m4a" }
            let host = Host(folder: folder, drafts: [margin])
            host.noStorage = row.noStorage
            let analysisFails = row.analysisFails, renderFails = row.renderFails
            host.preparation = BulkShareDraftPreparation(
                analyze: { _, _ in
                    if analysisFails { throw NSError(domain: "secret-reason", code: 7) }
                    return []
                },
                render: { _, destination, _ in
                    if renderFails { throw NSError(domain: "secret-reason", code: 8) }
                    try Data("cleaned".utf8).write(to: destination)
                    return 10
                },
                discardStaleCopy: { _ in XCTFail("nothing is stale") }
            )
            host.startLikeTheSwitch()
            try await waitUntil(row.name) { host.log.contains(.completed) }

            let result = try XCTUnwrap(host.bulkShareDrafts.first, row.name)
            XCTAssertEqual(host.log, [.finishedOne(prepared: row.prepared), .completed], row.name)
            XCTAssertEqual(result.preparationMessage, row.message, row.name)
            XCTAssertFalse(result.preparationMessage?.contains("secret-reason") ?? false, row.name)
            XCTAssertEqual(result.representationChoice, row.choice, row.name)
            XCTAssertFalse(result.isAnalyzingPauses, row.name)
            XCTAssertFalse(result.isPreparingCleanup, row.name)
            if let failure = row.failure {
                XCTAssertTrue(host.failures.contains { $0.hasPrefix(failure) }, "\(row.name): \(host.failures)")
            } else {
                XCTAssertTrue(host.failures.isEmpty, row.name)
            }
            XCTAssertTrue(host.failureInterjections.allSatisfy { $0 == "a" }, row.name)
        }
    }

    /// #5462: a pause analysis that fails leaves the word-timing pause struck in the edits, and the voice still goes
    /// Without ums with it cut, so the card counts it above "Some long pauses may stay". A later run whose analysis works
    /// counts its own pauses.
    func testAFailedPauseAnalysisCountsTheWordGapPausesItCut() async throws {
        let analyses = Recorder()
        let host = Host(folder: folder, drafts: [draft("a")])
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in
                analyses.add("analysis")
                if analyses.values.count == 1 { throw NSError(domain: "secret-reason", code: 7) }
                return [pause]
            },
            render: { _, destination, _ in
                try Data("cleaned".utf8).write(to: destination)
                return 10
            },
            discardStaleCopy: { _ in }
        )
        host.startLikeTheSwitch()
        try await waitUntil("the run completes") { host.log.contains(.completed) }

        var result = try XCTUnwrap(host.bulkShareDrafts.first)
        let struck = (result.cleanup?.decisions ?? []).filter { $0.kind == .longPause && $0.accepted }.count
        XCTAssertEqual(struck, 1, "the word timing's long pause is still struck, so the card's tokens count one")
        XCTAssertEqual(result.representationChoice, .cleaned)
        XCTAssertEqual(result.preparationMessage, ShareCleanupWords.Failure.pauseAnalysisUnavailable.message)
        XCTAssertTrue(result.pauseAnalysisFailed)
        XCTAssertTrue(
            host.log.contains(.finishedOne(prepared: true)),
            "the voice without ums was made, so the sheet's result line counts it changed, not \"goes as it is\"")
        XCTAssertEqual(
            ShareCardCleanupSummary.pausesShortened(marked: struck, displayedVersion: result.representationChoice),
            1, "a cleaned Margin whose pause analysis failed claims the word-gap pause its voice cut")

        host.run.start(ids: [a], host: host)
        try await waitUntil("the second run completes") { host.log.filter { $0 == .completed }.count == 2 }

        result = try XCTUnwrap(host.bulkShareDrafts.first)
        let found = (result.cleanup?.decisions ?? []).filter { $0.kind == .longPause && $0.accepted }.count
        XCTAssertFalse(result.pauseAnalysisFailed, "a run whose analysis works clears the failure")
        XCTAssertEqual(
            ShareCardCleanupSummary.pausesShortened(marked: found, displayedVersion: result.representationChoice),
            1)
    }

    /// #5312: the words step that clears the failure line clears the pause failure with it, so a card never hides its
    /// pauses with no line saying why.
    func testTheWordsStepClearsThePauseFailureWithItsLine() throws {
        var margin = draft("a")
        margin.preparationMessage = ShareCleanupWords.Failure.pauseAnalysisUnavailable.message
        margin.pauseAnalysisFailed = true
        let host = Host(folder: folder, drafts: [margin])

        XCTAssertTrue(BulkShareDraftPreparation.applyTextStep(for: a, host: host))
        let result = try XCTUnwrap(host.bulkShareDrafts.first)
        XCTAssertNil(result.preparationMessage)
        XCTAssertFalse(result.pauseAnalysisFailed)
    }

    /// A Margin that is no longer in the sheet when its turn comes is a fallback, and nothing else happens.
    func testAMarginThatLeftTheSheetIsAFallback() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in XCTFail("no analysis"); return [] },
            render: { _, _, _ in XCTFail("no render"); return 0 }
        )
        host.run.start(ids: ["missing"], host: host)
        try await waitUntil("the run completes") { host.log.contains(.completed) }
        XCTAssertEqual(host.log, [.finishedOne(prepared: false), .completed])
        XCTAssertTrue(host.bulkAutomaticallyCleanedDraftIDs.isEmpty)
    }

    // MARK: The stale-work rule

    /// Cancel while the cleaned copy is being written: the copy is deleted, the draft never points at it, the
    /// Margin is not counted, and the automatic edit is taken back so the Margin can be prepared again.
    func testCancelDuringTheRenderDeletesTheCopyAndRollsTheMarginBack() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        let gate = RenderGate()
        let discarded = Recorder()
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in [] },
            render: { _, destination, _ in
                try Data("cleaned".utf8).write(to: destination)
                await gate.park()
                return 10
            },
            discardStaleCopy: { url in
                discarded.add(url.path)
                try? FileManager.default.removeItem(at: url)
            }
        )
        host.startLikeTheSwitch()
        try await waitUntil("the render is out") { await gate.isParked }
        XCTAssertTrue(try XCTUnwrap(host.bulkShareDrafts.first).isPreparingCleanup)

        host.run.invalidateAndCancel()
        BulkShareDraftPreparation.rollBackInFlightDrafts(host: host)
        let rolledBack = try XCTUnwrap(host.bulkShareDrafts.first)
        XCTAssertFalse(rolledBack.isPreparingCleanup)
        XCTAssertFalse(rolledBack.currentEditState.automaticCleanupEnabled, "the automatic edit is taken back at once")
        XCTAssertTrue(BulkShareDraftPreparation.isEligible(rolledBack), "the Margin can be prepared again")

        await gate.open()
        try await waitUntil("the stale copy is deleted") { !discarded.values.isEmpty }
        let copy = try XCTUnwrap(discarded.values.first)
        XCTAssertTrue(copy.hasSuffix("cleaned-session--a.m4a"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy))
        XCTAssertNil(try XCTUnwrap(host.bulkShareDrafts.first).cleanedAudioURL)
        XCTAssertTrue(host.log.isEmpty, "a cancelled run counts nothing and never completes")
    }

    /// A hand edit while the copy was being made (#4647): the copy is for words that no longer go, so it is deleted, and
    /// the Margin goes again at the end of the run with its words as they are now. Nothing is counted as failed and the
    /// total doesn't move.
    func testAHandEditDuringTheRenderSendsTheMarginAgainWithTheEditedWords() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        let gate = RenderGate()
        let discarded = Recorder()
        let renders = Recorder()
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in [] },
            render: { _, destination, decisions in
                renders.add(decisions.filter(\.accepted).map(\.id).sorted().joined(separator: ","))
                try Data("cleaned".utf8).write(to: destination)
                await gate.park()
                return 10
            },
            discardStaleCopy: { url in
                discarded.add(url.path)
                try? FileManager.default.removeItem(at: url)
            }
        )
        host.startLikeTheSwitch()
        try await waitUntil("the render is out") { await gate.isParked }
        // The sender takes "Keep" out while its voice is being made: no render of its own, the run's render is stale.
        XCTAssertFalse(host.bulkShareDrafts[0].toggleWord(segmentID: "keep", hasOriginalAudio: true, renderCleanedAudio: false))

        await gate.open()
        try await waitUntil("the run completes") { host.log.contains(.completed) }
        XCTAssertEqual(host.log, [.finishedOne(prepared: true), .completed], "counted once, when it finally finishes")
        XCTAssertEqual(host.outcomes, [.requeued, .prepared])
        XCTAssertEqual(discarded.values.count, 1, "the copy for the old words is deleted")
        XCTAssertEqual(renders.values.count, 2)
        XCTAssertNotEqual(renders.values.first, renders.values.last, "the second render is of the edited words")
        let result = try XCTUnwrap(host.bulkShareDrafts.first)
        XCTAssertNotNil(result.cleanedAudioURL)
        XCTAssertEqual(result.representationChoice, .cleaned)
        XCTAssertFalse(result.approvedTranscript.contains("Keep"))
        XCTAssertFalse(result.isPreparingCleanup)
    }

    /// "Undo all edits" while the copy was being made: it goes again, finds nothing to remove and renders nothing. Its
    /// words are not cleaned again (the run never does the text step), and it goes As recorded.
    func testUndoAllEditsDuringTheRenderLeavesTheMarginAsRecorded() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        let gate = RenderGate()
        let renders = Recorder()
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in [] },
            render: { _, destination, _ in
                renders.add("render")
                try Data("cleaned".utf8).write(to: destination)
                await gate.park()
                return 10
            },
            discardStaleCopy: { url in try? FileManager.default.removeItem(at: url) }
        )
        host.startLikeTheSwitch()
        try await waitUntil("the render is out") { await gate.isParked }
        host.bulkShareDrafts[0].restoreOriginal(hasOriginalAudio: true)

        await gate.open()
        try await waitUntil("the run completes") { host.log.contains(.completed) }
        let result = try XCTUnwrap(host.bulkShareDrafts.first)
        XCTAssertEqual(renders.values.count, 1, "nothing left to render the second time")
        XCTAssertFalse(result.currentEditState.automaticCleanupEnabled, "the undone cleanup is not redone")
        XCTAssertNil(result.cleanup)
        XCTAssertNil(result.cleanedAudioURL)
        XCTAssertEqual(result.representationChoice, .original)
        XCTAssertEqual(host.log, [.finishedOne(prepared: true), .completed])
    }

    // MARK: Leaving the run (#4647)

    func testAMarginSwitchedOutBeforeItsTurnIsSkippedWithoutAnalysis() async throws {
        let host = Host(folder: folder, drafts: [draft("a"), draft("b")])
        let gate = RenderGate()
        let analysed = Recorder()
        host.preparation = BulkShareDraftPreparation(
            analyze: { source, _ in analysed.add(source.lastPathComponent); return [] },
            render: { _, destination, _ in
                try Data("cleaned".utf8).write(to: destination)
                await gate.park()
                return 10
            },
            discardStaleCopy: { _ in }
        )
        host.startLikeTheSwitch()
        try await waitUntil("a's render is out") { await gate.isParked }
        host.bulkShareDrafts[1].setIncluded(false)
        XCTAssertTrue(host.run.skip(id: b))
        await gate.open()
        try await waitUntil("the run completes") { host.log.contains(.completed) }
        XCTAssertEqual(host.log, [.skipped, .finishedOne(prepared: true), .completed])
        XCTAssertEqual(analysed.values.count, 1, "b was never analysed")
        XCTAssertNil(host.bulkShareDrafts[1].cleanedAudioURL)
    }

    func testAMarginSwitchedOutDuringItsAnalysisGetsNothingWritten() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        let gate = AnalysisGate()
        defer { gate.open() }
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in
                gate.parkUntilOpened()
                return [pause]
            },
            render: { _, _, _ in XCTFail("no render for a Margin that left"); return 0 },
            discardStaleCopy: { _ in }
        )
        host.startLikeTheSwitch()
        try await waitUntil("the analysis is out") { gate.isParked }
        host.bulkShareDrafts[0].setIncluded(false)
        gate.open()
        try await waitUntil("the run completes") { host.log.contains(.completed) }
        XCTAssertEqual(host.log, [.skipped, .completed])
        XCTAssertTrue(host.bulkShareDrafts[0].acousticPauseDecisions.isEmpty, "the late analysis is not written")
        XCTAssertFalse(host.bulkShareDrafts[0].isAnalyzingPauses)
    }

    /// A sender's pick holds: As recorded or Words only picked while the voice is made keeps going as picked, and the
    /// Margin leaves the run uncounted. The copy is kept, so Without ums can be picked later without a wait.
    func testAPickMadeDuringTheRenderHoldsWhenTheRenderLands() async throws {
        for pick in [ShareMarginRepresentationChoice.original, .textOnly] {
            let host = Host(folder: folder, drafts: [draft("a")])
            let gate = RenderGate()
            host.preparation = BulkShareDraftPreparation(
                analyze: { _, _ in [] },
                render: { _, destination, _ in
                    try Data("cleaned".utf8).write(to: destination)
                    await gate.park()
                    return 10
                },
                discardStaleCopy: { _ in XCTFail("the copy is current") }
            )
            host.startLikeTheSwitch()
            try await waitUntil("the render is out") { await gate.isParked }
            host.bulkShareDrafts[0].setRepresentation(pick, hasOriginalAudio: true)
            await gate.open()
            try await waitUntil("the run completes") { host.log.contains(.completed) }
            let result = try XCTUnwrap(host.bulkShareDrafts.first)
            XCTAssertEqual(result.representationChoice, pick, "\(pick)")
            XCTAssertNotNil(result.cleanedAudioURL, "\(pick)")
            XCTAssertEqual(host.log, [.skipped, .completed], "\(pick)")
        }
    }

    /// Switched out while its voice is made, then back in: it goes Without ums, the voice its cleaned words describe,
    /// not As recorded with ums next to words that leave them out. A Without ums pick holds the same way.
    func testAMarginSwitchedOutDuringTheRenderGoesWithoutUmsWhenSwitchedBackIn() async throws {
        for picksWithoutUms in [false, true] {
            let host = Host(folder: folder, drafts: [draft("a")])
            let gate = RenderGate()
            host.preparation = BulkShareDraftPreparation(
                analyze: { _, _ in [] },
                render: { _, destination, _ in
                    try Data("cleaned".utf8).write(to: destination)
                    await gate.park()
                    return 10
                },
                discardStaleCopy: { _ in XCTFail("the copy is current") }
            )
            if picksWithoutUms { host.bulkShareDrafts[0].recordPick(.cleaned) }
            host.startLikeTheSwitch()
            try await waitUntil("the render is out") { await gate.isParked }
            host.bulkShareDrafts[0].setIncluded(false)
            await gate.open()
            try await waitUntil("the run completes") { host.log.contains(.completed) }
            XCTAssertEqual(host.log, [.skipped, .completed], "a left-out Margin is not counted")
            host.bulkShareDrafts[0].setIncluded(true)
            XCTAssertFalse(BulkShareDraftPreparation.includePass(id: a, host: host), "its voice is already made")
            let result = try XCTUnwrap(host.bulkShareDrafts.first)
            XCTAssertEqual(result.representationChoice, .cleaned, "pick: \(picksWithoutUms)")
            XCTAssertNotNil(result.cleanedAudioURL)
        }
    }

    func testAWordsOnlyPickSurvivesUndoBackToNoEdits() throws {
        var margin = draft("a")
        _ = margin.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        margin.setRepresentation(.textOnly, hasOriginalAudio: true)
        _ = margin.undoEdit(hasOriginalAudio: true, renderCleanedAudio: false)
        XCTAssertNil(margin.cleanup)
        XCTAssertEqual(margin.representationChoice, .textOnly)
        _ = margin.redoEdit(hasOriginalAudio: true, renderCleanedAudio: false)
        margin.restoreOriginal(hasOriginalAudio: true)
        XCTAssertEqual(margin.representationChoice, .textOnly, "Undo all edits keeps Words only too")
        XCTAssertEqual(margin.senderPickedVersion, .textOnly)
    }

    func testAWithoutUmsPickIsKeptWithoutChangingWhatGoesAndForgottenWhenNoEditsAreLeft() {
        var margin = draft("a")
        _ = margin.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        let generation = margin.renderGeneration
        margin.recordPick(.cleaned)
        XCTAssertEqual(margin.senderPickedVersion, .cleaned)
        XCTAssertEqual(margin.representationChoice, .original, "no file yet, so what goes now is unchanged")
        margin.setRepresentation(.cleaned, hasOriginalAudio: true)
        XCTAssertEqual(margin.representationChoice, .original, "Without ums can't go before its file exists")
        margin.restoreOriginal(hasOriginalAudio: true)
        XCTAssertNil(margin.senderPickedVersion)
        XCTAssertGreaterThan(margin.renderGeneration, generation, "Undo all edits makes a render still out stale")
    }

    // MARK: Words first, voices after (#4647)

    func testTheStartPassCleansEveryEligibleMarginsWordsButQueuesOnlyThoseWithoutAPick() {
        var asRecorded = draft("b")
        asRecorded.setRepresentation(.original, hasOriginalAudio: true)
        var wordsOnly = draft("c")
        wordsOnly.setRepresentation(.textOnly, hasOriginalAudio: true)
        var excluded = draft("d")
        excluded.isIncluded = false
        var noTiming = draft("e")
        noTiming.interjection.alignedTranscript = nil
        let host = Host(folder: folder, drafts: [draft("a"), asRecorded, wordsOnly, excluded, noTiming])

        XCTAssertEqual(BulkShareDraftPreparation.startPass(host: host), [a])
        XCTAssertEqual(host.bulkAutomaticallyCleanedDraftIDs, [a, b, c])
        for index in 0...2 {
            XCTAssertTrue(host.bulkShareDrafts[index].currentEditState.automaticCleanupEnabled)
            XCTAssertEqual(host.bulkShareDrafts[index].approvedTranscript, "Keep going.", "cleaned words show at once")
            XCTAssertNil(host.bulkShareDrafts[index].cleanedAudioURL, "no voice yet")
        }
        XCTAssertEqual(host.bulkShareDrafts[2].representationChoice, .textOnly, "Words only holds")
        XCTAssertFalse(host.bulkShareDrafts[3].currentEditState.automaticCleanupEnabled)
        XCTAssertFalse(host.bulkShareDrafts[4].currentEditState.automaticCleanupEnabled)
    }

    func testTheIncludePassTouchesOnlyThatMargin() {
        var other = draft("b")
        other.isIncluded = false
        let host = Host(folder: folder, drafts: [draft("a"), other])
        XCTAssertFalse(BulkShareDraftPreparation.includePass(id: b, host: host), "not included")
        host.bulkShareDrafts[1].setIncluded(true)
        XCTAssertTrue(BulkShareDraftPreparation.includePass(id: b, host: host))
        XCTAssertEqual(host.bulkAutomaticallyCleanedDraftIDs, [b])
        XCTAssertFalse(host.bulkShareDrafts[0].currentEditState.automaticCleanupEnabled, "a is not swept up")
        XCTAssertTrue(host.bulkShareDrafts[1].currentEditState.automaticCleanupEnabled)
    }

    func testAskingForAVoiceQueuesItOnceAndNotWhenItIsAlreadyMade() {
        var made = draft("b")
        _ = made.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        made.cleanedAudioURL = URL(fileURLWithPath: "/tmp/cleaned.m4a")
        let host = Host(folder: folder, drafts: [draft("a"), made])
        XCTAssertTrue(BulkShareDraftPreparation.needsVoice(a, pending: [], host: host))
        XCTAssertFalse(BulkShareDraftPreparation.needsVoice(a, pending: [a], host: host))
        XCTAssertFalse(BulkShareDraftPreparation.needsVoice(b, pending: [], host: host))
        XCTAssertFalse(BulkShareDraftPreparation.needsVoice("gone", pending: [], host: host))
    }

    func testCancelUndoesTheWordsOfQueuedMarginsAndKeepsTheSendersOwnEdits() {
        let host = Host(folder: folder, drafts: [draft("a"), draft("b"), draft("c")])
        _ = BulkShareDraftPreparation.startPass(host: host)
        // b got a hand edit after its automatic cleanup; c already finished.
        _ = host.bulkShareDrafts[1].toggleWord(segmentID: "keep", hasOriginalAudio: true, renderCleanedAudio: false)

        BulkShareDraftPreparation.rollBackInFlightDrafts(host: host, pending: [a, b])

        XCTAssertFalse(host.bulkShareDrafts[0].currentEditState.automaticCleanupEnabled)
        XCTAssertNil(host.bulkShareDrafts[0].cleanup, "words back as recorded")
        XCTAssertFalse(host.bulkShareDrafts[1].currentEditState.automaticCleanupEnabled)
        XCTAssertEqual(host.bulkShareDrafts[1].currentEditState.manuallyDeletedSegmentIds, ["keep"], "the hand edit stays")
        XCTAssertTrue(host.bulkShareDrafts[2].currentEditState.automaticCleanupEnabled, "a finished Margin keeps its cleanup")
        XCTAssertEqual(host.bulkAutomaticallyCleanedDraftIDs, [c])
    }

    /// Cancel while the pause analysis is out: it can't be stopped, so its result is dropped when it lands, and no
    /// render starts for that Margin.
    func testCancelDuringThePauseAnalysisDropsItsResultAndRendersNothing() async throws {
        let host = Host(folder: folder, drafts: [draft("a")])
        let gate = AnalysisGate()
        defer { gate.open() }
        let renders = Recorder()
        host.preparation = BulkShareDraftPreparation(
            analyze: { _, _ in
                gate.parkUntilOpened()
                return [pause]
            },
            render: { _, _, _ in renders.add("render"); return 10 },
            discardStaleCopy: { _ in XCTFail("no copy was written") }
        )
        host.startLikeTheSwitch()
        try await waitUntil("the analysis is out") { gate.isParked }
        XCTAssertTrue(try XCTUnwrap(host.bulkShareDrafts.first).isAnalyzingPauses)

        host.run.invalidateAndCancel()
        BulkShareDraftPreparation.rollBackInFlightDrafts(host: host)
        gate.open()
        try await waitUntil("the late result has come back to the host") { host.returned == [a] }

        let result = try XCTUnwrap(host.bulkShareDrafts.first)
        XCTAssertTrue(result.acousticPauseDecisions.isEmpty, "the late analysis is not applied")
        XCTAssertFalse(result.isAnalyzingPauses)
        XCTAssertFalse(result.currentEditState.automaticCleanupEnabled)
        XCTAssertTrue(renders.values.isEmpty)
        XCTAssertTrue(host.log.isEmpty)
    }

    // MARK: Cancel and the switch

    func testRollBackTakesBackOnlyTheAutomaticEditOfMarginsInFlight() {
        var inFlight = draft("a")
        _ = inFlight.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        inFlight.isAnalyzingPauses = true
        var done = draft("b")
        _ = done.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        var manualOnly = draft("c")
        _ = manualOnly.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.manuallyDeletedSegmentIds = ["keep"] }
        manualOnly.isPreparingCleanup = true
        let host = Host(folder: folder, drafts: [inFlight, done, manualOnly])

        BulkShareDraftPreparation.rollBackInFlightDrafts(host: host)

        let drafts = host.bulkShareDrafts
        XCTAssertFalse(drafts[0].currentEditState.automaticCleanupEnabled)
        XCTAssertEqual(drafts[0].editHistoryIndex, 0)
        XCTAssertTrue(drafts[0].canRedoEdit, "taken back as an undo, so redo still has it")
        XCTAssertTrue(drafts[1].currentEditState.automaticCleanupEnabled, "a Margin already done keeps its cleanup")
        XCTAssertEqual(drafts[2].currentEditState.manuallyDeletedSegmentIds, ["keep"], "a manual edit is not an automatic one")
        XCTAssertTrue(drafts.allSatisfy { !$0.isAnalyzingPauses && !$0.isPreparingCleanup })
    }

    func testTurningTheSwitchOffTakesCleanupOffEveryMarginTheRunCleaned() {
        var cleaned = draft("a")
        _ = cleaned.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        var byHand = draft("b")
        _ = byHand.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        let host = Host(folder: folder, drafts: [cleaned, byHand])
        host.bulkAutomaticallyCleanedDraftIDs = [a, "gone"]

        BulkShareDraftPreparation.undoAutomaticCleanup(host: host)

        XCTAssertFalse(host.bulkShareDrafts[0].currentEditState.automaticCleanupEnabled)
        XCTAssertEqual(host.bulkShareDrafts[0].editHistoryIndex, 2, "a new edit, so the sender can undo it")
        XCTAssertTrue(host.bulkShareDrafts[1].currentEditState.automaticCleanupEnabled, "one cleaned by hand stays")
        XCTAssertTrue(host.bulkAutomaticallyCleanedDraftIDs.isEmpty)
    }

    func testEligibility() {
        var excluded = draft("a"); excluded.isIncluded = false
        var noWords = draft("b"); noWords.interjection.alignedTranscript = nil
        var alreadyCleaned = draft("c")
        _ = alreadyCleaned.recordEdit(hasOriginalAudio: true, renderCleanedAudio: false) { $0.automaticCleanupEnabled = true }
        XCTAssertTrue(BulkShareDraftPreparation.isEligible(draft("d")))
        XCTAssertFalse(BulkShareDraftPreparation.isEligible(excluded))
        XCTAssertFalse(BulkShareDraftPreparation.isEligible(noWords))
        XCTAssertFalse(BulkShareDraftPreparation.isEligible(alreadyCleaned))
    }

    // MARK: Helpers

    /// The draft id of `draft("a")`: drafts are keyed by session and Margin id (#4688).
    private let a = Interjection.sessionScopedId(sessionId: "session", id: "a")
    private let b = Interjection.sessionScopedId(sessionId: "session", id: "b")
    private let c = Interjection.sessionScopedId(sessionId: "session", id: "c")

    private func draft(_ id: String) -> ShareInterjectionDraft {
        let text = "um Keep going."
        var interjection = Interjection(
            id: id, itemId: "item", sessionId: "session", targetType: .item, targetId: "item",
            createdAt: Date(timeIntervalSince1970: 1_790_000_000), roughPercent: 10,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0,
                           anchorBefore: "Before", anchorAfter: "After", mediaTimeMs: 1_000),
            audioPath: "margin.m4a", audioStatus: "saved", transcriptionStatus: "complete", transcript: text,
            cleanedTranscript: "Keep going.", displayText: "Display", status: "active"
        )
        interjection.alignedTranscript = AlignedInterjectionTranscript(text: text, segments: [
            .init(id: "filler", text: "um", startMs: 0, endMs: 200),
            .init(id: "keep", text: "Keep", startMs: 300, endMs: 500),
            .init(id: "last", text: "going.", startMs: 1_600, endMs: 2_000)
        ])
        return ShareInterjectionDraft(interjection: interjection, approvedTranscript: text,
                                      representationChoice: .original, anchorBefore: "Before", anchorAfter: "After")
    }

    /// The deadline is only a ceiling for work that never gets there.
    private func waitUntil(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !(await condition()) {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

private let pause = InterjectionCleanupDecision(id: "acoustic", kind: .longPause, startMs: 700, endMs: 1_500)

/// The model's part, as the app plays it: drafts in one array, recordings in a folder.
@MainActor
private final class Host: BulkShareDraftHost, BulkPreparationHost {
    enum Event: Equatable {
        case finishedOne(prepared: Bool)
        case skipped
        case completed
    }

    let folder: URL
    let run = BulkPreparationRun()
    var preparation: BulkShareDraftPreparation?
    var bulkShareDrafts: [ShareInterjectionDraft]
    var bulkAutomaticallyCleanedDraftIDs: Set<String> = []
    var noStorage = false
    private(set) var log: [Event] = []
    private(set) var failures: [String] = []
    private(set) var failureInterjections: [String] = []
    /// The items whose preparation has come back, stale or not.
    private(set) var returned: [String] = []
    private(set) var outcomes: [BulkPreparationOutcome] = []
    private(set) var pending: Set<String> = []

    init(folder: URL, drafts: [ShareInterjectionDraft]) {
        self.folder = folder
        self.bulkShareDrafts = drafts
    }

    func bulkShareAudioURL(forAudioPath path: String) -> URL? {
        let url = folder.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func bulkShareRevisionFolder() -> URL? {
        guard !noStorage else { return nil }
        let revision = folder.appendingPathComponent("ShareRevisions/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: revision, withIntermediateDirectories: true)
        return revision
    }

    func recordBulkShareCleanupFailure(_ reason: String, for interjection: Interjection) {
        failures.append(reason)
        failureInterjections.append(interjection.id)
    }

    func prepareForBulkRun(itemID: String, ticket: BulkPreparationTicket) async -> BulkPreparationOutcome {
        guard let preparation else { return .fellBack }
        let outcome = await preparation.prepare(itemID, ticket: ticket, host: self)
        returned.append(itemID)
        outcomes.append(outcome)
        return outcome
    }

    func bulkRunDidFinishOne(_ outcome: BulkPreparationOutcome) {
        switch outcome {
        case .prepared: log.append(.finishedOne(prepared: true))
        case .fellBack: log.append(.finishedOne(prepared: false))
        case .skipped: log.append(.skipped)
        case .requeued: XCTFail("a requeued Margin is never reported")
        }
    }

    func bulkRunPendingDidChange(_ pending: Set<String>) { self.pending = pending }

    /// Starts a run the way the app does: the words first, then the voices of those that want one.
    func startLikeTheSwitch() {
        run.start(ids: BulkShareDraftPreparation.startPass(host: self), host: self)
    }

    func bulkRunDidComplete() { log.append(.completed) }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func add(_ value: String) {
        lock.lock(); stored.append(value); lock.unlock()
    }

    var values: [String] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }
}

/// Holds an async render until the test opens it.
private actor RenderGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    var isParked: Bool { continuation != nil }

    func park() async {
        guard !opened else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

/// Holds the synchronous pause analysis (it runs on a detached task's thread) until the test opens it.
private final class AnalysisGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var parked = false
    private var returned = false

    var isParked: Bool { lock.lock(); defer { lock.unlock() }; return parked }
    var hasReturned: Bool { lock.lock(); defer { lock.unlock() }; return returned }

    func parkUntilOpened() {
        lock.lock(); parked = true; lock.unlock()
        semaphore.wait()
        lock.lock(); returned = true; lock.unlock()
    }

    func open() { semaphore.signal() }
}
