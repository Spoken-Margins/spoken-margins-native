import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitSharing
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// #7152: hear a Margin without its pauses. Real audio files, the share's real analysis and render; only the words are given.
@MainActor
final class PauseComparisonAppTests: XCTestCase {
    private var folder: URL!
    private var saved: [String: Any?] = [:]
    private let keys = [ShareAutoCleanPreference.decisionRecordedKey, ShareAutoCleanPreference.enabledKey, GettingStarted.heardPausesKey,
                        MarginWayTipController.storageKey]

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appending(path: "PauseComparisonAppTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for key in keys {
            saved[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    /// A tone for each spoken stretch, silence between.
    private func recording(spoken: [ClosedRange<Double>], seconds: Double) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 16_000)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for frame in 0..<Int(buffer.frameLength) {
            let time = Double(frame) / 16_000
            samples[frame] = spoken.contains { $0.contains(time) } ? Float(0.4 * sin(time * 2 * .pi * 220)) : 0
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    private func words(_ spoken: [ClosedRange<Double>]) -> AlignedInterjectionTranscript {
        AlignedInterjectionTranscript(text: "words", segments: spoken.enumerated().map {
            .init(id: "w\($0.offset)", text: "word", startMs: Int($0.element.lowerBound * 1_000), endMs: Int($0.element.upperBound * 1_000))
        })
    }

    private func prepare(_ margin: PauseComparisonMargin) async throws -> PauseComparisonFiles.Outcome {
        try await PauseComparisonFiles.prepare(
            margin, in: folder,
            analyze: { try InterjectionSilenceDetector.proposePauseEdits(sourceURL: $0, alignedTranscript: $1) },
            render: { try await InterjectionAudioCleanupRenderer.render(sourceURL: $0, destinationURL: $1, decisions: $2) })
    }

    func testTheOtherVersionIsShorterMatchesTheShareAndLeavesTheRecordingAlone() async throws {
        let spoken = [0.2...1.2, 4.2...5.4]
        let url = try recording(spoken: spoken, seconds: 5.6)
        let before = try Data(contentsOf: url)
        guard case .ready(let made) = try await prepare(.init(recordingPath: url.path, words: words(spoken))) else {
            return XCTFail("a three-second pause must be found")
        }
        XCTAssertTrue(made.comparison.isWorthOffering)
        let cleaned = try await AVURLAsset(url: made.cleaned).load(.duration).seconds * 1_000
        XCTAssertEqual(cleaned, Double(made.comparison.cleanedDurationMs), accuracy: 150, "the length shown is the length heard")
        XCTAssertTrue(made.bars.contains(where: \.isCut))
        XCTAssertEqual(try Data(contentsOf: url), before, "the recording is never changed")
    }

    func testASmoothRecordingSaysThereWasNothing() async throws {
        let spoken = [0.1...2.0]
        let url = try recording(spoken: spoken, seconds: 2.1)
        guard case .nothing = try await prepare(.init(recordingPath: url.path, words: words(spoken))) else {
            return XCTFail("nothing to take out")
        }
    }

    func testTheOfferTakesItsTurnAndIsGoneOnceAnsweredOrDismissed() throws {
        let suite = "PauseComparisonAppTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = MarginWayTipContext(liveActivitiesOn: true, doublePressStillSkips: true, isPhone: true, watchAppReady: false)
        let worth = MarginPauseComparison(
            decisions: [.init(id: "p", kind: .longPause, startMs: 1_000, endMs: 4_000, accepted: true)], durationMs: 6_000)
        let margin = PauseComparisonMargin(recordingPath: "a.m4a", words: words([0...1]))

        let tips = MarginWayTipController(defaults: defaults, day: { "1" })
        tips.marginSaved(hadSavedBefore: false)
        tips.offerPauses(worth, in: margin, hasAnsweredShareQuestion: true)
        XCTAssertFalse(tips.isArmed, "already answered")
        tips.offerPauses(worth, in: margin, hasAnsweredShareQuestion: false)
        tips.leave()
        XCTAssertFalse(tips.isArmed, "the listener left that Margin, and the first Margin earns no other tip")

        tips.offerPauses(worth, in: margin, hasAnsweredShareQuestion: false)
        tips.present(in: context)
        XCTAssertEqual(tips.current, .hearPauses, "the first Margin may earn it")
        XCTAssertEqual(tips.pausesMargin, margin)
        tips.dismiss()
        XCTAssertFalse(tips.mayStillOfferPauses)
        tips.offerPauses(worth, in: margin, hasAnsweredShareQuestion: false)
        XCTAssertFalse(tips.isArmed, "its ✕ is for good")

        let others = MarginWayTipController(defaults: try XCTUnwrap(UserDefaults(suiteName: suite + ".b")), day: { "1" })
        defer { UserDefaults.standard.removePersistentDomain(forName: suite + ".b") }
        others.offerPauses(worth, in: margin, hasAnsweredShareQuestion: false)
        others.shareQuestionAnswered()
        XCTAssertFalse(others.isArmed, "answered on the share screen while it waited")
        XCTAssertFalse(others.mayStillOfferPauses)
    }

    /// #6478: "Pause" becomes "Hear both again" when playback ends by itself, so both must be the same size.
    func testTheBottomButtonKeepsItsHeightWhateverItSays() {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5] {
            for width in [200.0, 280, 335] {
                let heights = PauseReadyButton.Kind.allCases.map { kind in
                    UIHostingController(rootView: PauseReadyButton(kind: kind, action: {}).dynamicTypeSize(size))
                        .sizeThatFits(in: CGSize(width: width, height: 2_000)).height
                }
                XCTAssertGreaterThanOrEqual(heights[0], 44)
                for height in heights { XCTAssertEqual(height, heights[0], accuracy: 0.5, "\(size) at \(width): \(heights)") }
            }
        }
    }

    func testTryAnotherClearsTheLastTakesPicture() async throws {
        let spoken = [0.0...3.0]
        let url = try recording(spoken: spoken, seconds: 3)
        let model = PauseComparisonModel(
            request: PauseComparisonRequest(source: .margin(.init(recordingPath: url.path, words: words(spoken)))),
            services: Gate1AppModel().pauseComparisonServices)
        model.begin()
        let deadline = ContinuousClock.now + .seconds(20)
        while model.stage == .preparing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.stage, .nothing)
        XCTAssertFalse(model.bars.isEmpty)
        model.practiceAgain()
        XCTAssertTrue(model.bars.isEmpty, "the next take must not be drawn as this one")
        XCTAssertNil(model.comparison)
        model.close()
    }

    func testAMarginWhoseRecordingIsGoneSaysSo() async throws {
        let model = PauseComparisonModel(
            request: PauseComparisonRequest(source: .margin(.init(recordingPath: "/nowhere/\(UUID().uuidString).m4a", words: words([0...1])))),
            services: Gate1AppModel().pauseComparisonServices)
        model.begin()
        let deadline = ContinuousClock.now + .seconds(20)
        while model.stage == .preparing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.stage, .missing)
        model.close()
    }

    func testTheChoiceIsTheFirstShareAnswerAndTicksTheRow() {
        let model = Gate1AppModel()
        XCTAssertFalse(model.gettingStartedTicks.contains(.pauses))
        XCTAssertNil(model.pauseComparisonServices.answer())

        model.pauseComparisonServices.record(true)
        XCTAssertTrue(ShareAutoCleanPreference.hasRecordedDecision)
        XCTAssertTrue(ShareAutoCleanPreference.isEnabled)
        XCTAssertFalse(model.sharingState.needsAutoCleanDecision, "the share screen doesn't ask again")
        XCTAssertTrue(InterjectionSharingState().autoCleanSelectedEnabled, "the next share opens with it")
        XCTAssertTrue(model.gettingStartedTicks.contains(.pauses))

        model.pauseComparisonServices.record(false)
        XCTAssertEqual(model.pauseComparisonServices.answer(), false)
        XCTAssertFalse(InterjectionSharingState().autoCleanSelectedEnabled)
    }

    func testHearingBothTicksTheRowWithoutAnswering() {
        let model = Gate1AppModel()
        model.pauseComparisonServices.heardBoth()
        XCTAssertTrue(model.gettingStartedTicks.contains(.pauses))
        XCTAssertNil(model.pauseComparisonServices.answer())
    }
}
