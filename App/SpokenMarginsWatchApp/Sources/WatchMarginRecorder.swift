import AVFoundation
import CryptoKit
import Foundation
import WatchKit

/// Records a spoken Margin on the Watch (#2487). During a phone call the call holds the iPhone's microphone, but the
/// Watch's microphone still records. A finished recording is handed to `WatchLink`, which keeps it until the phone
/// says "filed" (slice 1b, #2531).
@MainActor
final class WatchMarginRecorder: ObservableObject {
    enum State: Equatable {
        case idle
        case recording(since: Date)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// What this recording was aimed at and whether the Watch paused the phone's item (#3494). Nil while idle.
    @Published private(set) var plan: WatchRecordingPlan?
    /// An item was loaded when this recording began, so the listener chose a target and the screen names it.
    @Published private(set) var choiceWasShown = false

    /// The microphone level while recording, for the level bars beside the clock (#5621). Not published: the bars read it
    /// on their own fast timeline, so Home's once-a-second redraw is not touched.
    let level = WatchRecordingLevel()

    private let capture = WatchMarginCapture()
    private let link: WatchLink
    private var currentId: String?
    /// True while a start or stop is still with the capture actor, so a second tap waits its turn.
    private var isSwitching = false
    private var levelPoll: Task<Void, Never>?

    init(link: WatchLink = .shared) {
        self.link = link
    }

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    /// Starts, or stops if already recording. `target` is where a new recording is aimed.
    func toggle(target: WatchRecordingTarget) {
        guard !isSwitching else { return }
        isSwitching = true
        Task {
            if isRecording { await stop() } else { await start(target: target) }
            isSwitching = false
        }
    }

    /// Throws the recording away and returns to the first screen, ready to try again (#3494).
    func discardRecording() {
        guard !isSwitching, isRecording else { return }
        isSwitching = true
        Task {
            await discard()
            isSwitching = false
        }
    }

    /// A tap on the watch-face complication (#5621): start a Margin on what the listener is hearing now, or, when one is
    /// already recording or a start or stop is in flight, only show it. It waits (at most 1.5 s) until the Watch knows
    /// what the phone is doing, holding the switching gate the whole time so a second tap can't start another.
    func startFromOneTap() {
        guard WatchOneTapAction.decide(isRecording: isRecording, isSwitching: isSwitching) == .start else { return }
        isSwitching = true
        Task {
            await link.whenReady(ceiling: 1.5)
            let now = Date()
            let playing = link.nowPlayingForOneTap(now: now)
            let target = WatchRecordingTarget.forOneTap(nowPlaying: playing, sessionRuns: link.home(now: now).session != nil)
            await start(target: target, oneTapNowPlaying: playing)
            isSwitching = false
        }
    }

    /// `oneTapNowPlaying` is the item a complication tap judged by (#5621), so a stale board it ignored is not paused or
    /// named either. Home's buttons leave it out and use the board as Home shows it.
    func start(target: WatchRecordingTarget = .session, oneTapNowPlaying: WatchNowPlaying?? = nil) async {
        guard !isRecording else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            state = .failed("Spoken Margins can't use the microphone. Turn it on in the Watch app on your iPhone.")
            return
        }
        // What the tap judged by (Home's item, or the one tap's), then checked with a reachable phone when the board says
        // "playing" but is old: a phone app that ended while playing must not get the Margin aimed by a clock that ran on,
        // nor a pause and later a Play (#6523). Never an item the tap didn't see. Asked before recording starts, so the
        // pause still goes out as the recording begins; the switching gate is held meanwhile, so a second tap waits.
        let judged = oneTapNowPlaying ?? link.nowPlaying(now: Date())
        let nowPlaying = judged == nil ? nil : await link.nowPlayingForRecord()
        let id = UUID().uuidString.lowercased()
        do {
            // The "speak now" cue, before the record category is set, so a recording can't mute it or catch its tone (#5621).
            WKInterfaceDevice.current().play(.start)
            try await capture.start(id: id)
            currentId = id
            let now = Date()
            // Record pauses the phone's item, as a Margin on the phone does (#3494).
            var plan = WatchRecordingPlan.begin(target: target, nowPlaying: nowPlaying, phoneNow: link.phoneTime(of: now))
            // A pause that never left the Watch (the phone out of reach) is not ours to undo later with a Play.
            if let pause = plan.pauseOnStart, !link.sendTransport(pause) { plan.pausedPhone = false }
            self.plan = plan
            choiceWasShown = nowPlaying != nil
            state = .recording(since: now)
            pollLevel()
        } catch {
            WatchDiagnostics.failed("recordingStartFailed", error: error)
            state = .failed(ListenerErrorText.line(prefix: "Couldn't start recording:", error: error))
        }
    }

    func stop() async {
        guard case .recording(let since) = state, let id = currentId else { return }
        let plan = self.plan
        currentId = nil
        state = .idle
        self.plan = nil
        stopPollingLevel()
        let finished = await capture.stop()
        playStopHaptics()
        // Done plays the paused item again through the Margin itself (#6695): its details on the fast lane and its file
        // on the sure lane both carry the item, and the phone resumes on the first to arrive. A bare Play went on the
        // fast lane once, and was lost whenever a locked phone couldn't take it at that moment.
        let resumesItemId = plan?.resumeItemOnDone(nowPlaying: link.nowPlaying(now: Date()))
        guard let finished else {
            resumePhone(after: plan) // no Margin to carry it
            WatchDiagnostics.failed("recordingNotSaved")
            state = .failed("The recording didn't save.")
            return
        }
        link.record(finished, id: id, wallStart: since, itemTarget: plan?.itemTarget, resumesItemId: resumesItemId)
    }

    func discard() async {
        guard case .recording = state else { return }
        let plan = self.plan
        currentId = nil
        state = .idle
        self.plan = nil
        stopPollingLevel()
        await capture.discard()
        resumePhone(after: plan)
    }

    /// Two clicks, a quarter second apart: the recording stopped (#5621). Discard plays none.
    private func playStopHaptics() {
        WKInterfaceDevice.current().play(.click)
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            WKInterfaceDevice.current().play(.click)
        }
    }

    /// Reads the microphone level about eight times a second while recording.
    private func pollLevel() {
        levelPoll?.cancel()
        levelPoll = Task { [capture, level] in
            while !Task.isCancelled {
                if let power = await capture.averagePower(), !Task.isCancelled { level.fraction = WatchLevelMeter.fraction(averagePower: Double(power)) }
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }

    private func stopPollingLevel() {
        levelPoll?.cancel()
        levelPoll = nil
        level.fraction = 0
    }

    /// Plays the phone's item again, but only if this recording paused it (#3494).
    private func resumePhone(after plan: WatchRecordingPlan?) {
        guard let plan, let play = plan.resumeOnEnd(nowPlaying: link.nowPlaying(now: Date())) else { return }
        link.sendTransport(play)
    }
}

/// The Watch's microphone and recording files (#2487). Activating the audio session, starting and stopping the
/// recorder block, so they run on this actor, off the main thread. It also closes the file and computes its checksum,
/// so "Saved on Watch" means the bytes are on disk.
actor WatchMarginCapture {
    struct Finished: Sendable {
        var url: URL
        var duration: TimeInterval
        var sha256: String
    }

    private var recorder: AVAudioRecorder?
    private var url: URL?

    func start(id: String) throws {
        guard recorder == nil else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        guard let directory = WatchLinkFiles.recordingsDirectory() else { throw CaptureError.noFolder }
        let url = directory.appending(path: "\(id).\(WatchRecordingFolder.recordingExtension)")
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 22_050,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
            ])
        } catch {
            // The Watch says "Couldn't start recording", so whatever the recorder left must not be adopted later (#6550).
            WatchRecordingFolder.keepIfSaved(url, sha256: nil)
            throw error
        }
        recorder.isMeteringEnabled = true // the level bars beside the clock (#5621)
        guard recorder.record() else {
            recorder.stop() // its audio queue may be running; freed unstopped, it crashes (#3633)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            WatchRecordingFolder.keepIfSaved(url, sha256: nil) // never adopted and sent later (#6550)
            throw CaptureError.wouldNotStart
        }
        self.recorder = recorder
        self.url = url
    }

    /// The microphone's average power in decibels just now, for the level bars. Nil when nothing is recording.
    func averagePower() -> Float? {
        guard let recorder, recorder.isRecording else { return nil }
        recorder.updateMeters()
        return recorder.averagePower(forChannel: 0)
    }

    /// Stops the recorder, releases the microphone and checksums the closed file. Nil when nothing was recording or
    /// the file can't be read; then the file is removed, because the Watch says "The recording didn't save" and the
    /// next launch's adoption would otherwise send it to the phone anyway (#6550).
    func stop() -> Finished? {
        guard let recorder, let url else { return nil }
        let duration = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        self.url = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard let sha256 = WatchRecordingFolder.keepIfSaved(url, sha256: Self.digest(of: url)) else { return nil }
        return Finished(url: url, duration: duration, sha256: sha256)
    }

    /// Stops the recorder and deletes what it wrote: a recording the listener threw away is never kept or sent.
    func discard() {
        guard let recorder, let url else { return }
        recorder.stop()
        self.recorder = nil
        self.url = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        try? FileManager.default.removeItem(at: url)
    }

    /// The file's SHA-256, lower-case hex, as the phone's inbox computes it.
    nonisolated static func digest(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func duration(of url: URL) -> TimeInterval {
        (try? AVAudioPlayer(contentsOf: url).duration) ?? 0
    }

    private enum CaptureError: LocalizedError {
        case wouldNotStart
        case noFolder
        var errorDescription: String? {
            switch self {
            case .wouldNotStart: "The microphone didn't start."
            case .noFolder: "The Watch has no room for the recording."
            }
        }
    }
}

/// The latest microphone level, 0 (silence) to 1 (loud speech), as `WatchLevelMeter` maps it (#5621). A plain holder,
/// not observable: the level bars read it on their own timeline.
@MainActor
final class WatchRecordingLevel {
    var fraction: Double = 0
}
