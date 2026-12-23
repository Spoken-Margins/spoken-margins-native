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
        /// Nothing went wrong, but the listener should know why nothing is recording (#6707): a complication tap with
        /// nothing playing, or a recording thrown away because no voice was heard. Kept until the next start or until
        /// the app leaves the front, never on a timer, so the buttons don't move under a finger when it goes (#6478).
        case notice(String)
    }

    @Published private(set) var state: State = .idle
    /// What this recording was aimed at and whether the Watch paused the phone's item (#3494). Nil while idle.
    @Published private(set) var plan: WatchRecordingPlan?
    /// An item was loaded when this recording began, so the listener chose a target and the screen names it.
    @Published private(set) var choiceWasShown = false
    /// This recording shows the one-time note about other voices in place of the meeting hint (#6527 item 6). Fixed when
    /// the recording starts, so the lines never change under the listener.
    @Published private(set) var showsVoicesNote = false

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
        watchForCuts()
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
    ///
    /// It records at once only while the phone's item is playing, by a board the Watch trusts, or a session runs
    /// (#6707). Otherwise it opens Home with a note, and Home's own Record starts the Margin: a brush of the complication
    /// with nothing to hear no longer records.
    func startFromOneTap() {
        guard WatchOneTapAction.decide(isRecording: isRecording, isSwitching: isSwitching) == .start else { return }
        isSwitching = true
        Task {
            await link.whenReady(ceiling: 1.5)
            // A "playing" board made long ago is checked with a reachable phone first (#6523); one that stays unconfirmed
            // counts as nothing playing.
            let playing = await link.nowPlayingForRecord()
            let now = Date()
            let sessionRuns = link.home(now: now).session != nil
            let decision = WatchOneTapStart.decide(
                itemIsPlaying: playing?.isPlaying == true, itemLoaded: link.nowPlaying(now: now) != nil, sessionRuns: sessionRuns)
            switch decision {
            case .record:
                let target = WatchRecordingTarget.forOneTap(nowPlaying: playing, sessionRuns: sessionRuns)
                await start(target: target, oneTapNowPlaying: playing)
            case .openHome(let note):
                if !isRecording { state = .notice(note) }
            }
            isSwitching = false
        }
    }

    /// The app left the front: a notice has been read or missed, and Home opens clean next time.
    /// A cut-short note stays until the next start (#6434): a call that takes the app from the front right after the cut
    /// must not wipe the only word the listener gets on the screen.
    func clearNotice() {
        if case .notice(let words) = state, words != WatchRecordingCut.note { state = .idle }
    }

    /// `oneTapNowPlaying` is the item a complication tap judged by (#5621), so a stale board it ignored is not paused or
    /// named either. Home's buttons leave it out and use the board as Home shows it.
    func start(target: WatchRecordingTarget = .session, oneTapNowPlaying: WatchNowPlaying?? = nil) async {
        guard !isRecording else { return }
        #if DEBUG
        // A sample-data launch writes no recording: one would be adopted and sent to the phone on the next real launch.
        if link.isSampleLaunch {
            state = .failed("Sample screen: nothing is recorded.")
            return
        }
        #endif
        // A full Watch records nothing (#6527 item 1): Record is drawn dimmed, and a tap says why, through the same failed
        // line any start failure uses, with a failure tap on the wrist. The free space is read now, not from Home's last read.
        if WatchStorage.refusesRecording(freeBytes: await link.freeBytesNow()) {
            WKInterfaceDevice.current().play(.failure)
            state = .failed(WatchStorage.fullWords)
            return
        }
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
            showsVoicesNote = target == .session
                && link.home(now: now).session?.kind.showsVoicesNote(alreadyShown: WatchVoicesNote.wasShown) == true
            state = .recording(since: now)
            pollLevel(startedAt: now)
            WatchCutShortNotice.prepare() // a cut can only be told by notification once this has asked (#6434)
        } catch {
            WatchDiagnostics.failed("recordingStartFailed", error: error)
            state = .failed(ListenerErrorText.line(prefix: "Couldn't start recording:", error: error))
        }
    }

    /// `cutShort`: a call, Siri or the system ended the take, not the listener's Stop (#6434). It is closed and filed the
    /// same way; the wrist gets three taps instead of two clicks, and the listener is told with one tap to record again.
    func stop(cutShort: Bool = false) async {
        guard case .recording(let since) = state, let id = currentId else { return }
        let plan = self.plan
        currentId = nil
        state = .idle
        self.plan = nil
        stopPollingLevel()
        recordingEnded()
        let finished = await capture.stop()
        if !cutShort { playStopHaptics() }
        link.readFreeSpace(force: true)
        // Done plays the paused item again through the Margin itself (#6695): its details on the fast lane and its file
        // on the sure lane both carry the item, and the phone resumes on the first to arrive. A bare Play went on the
        // fast lane once, and was lost whenever a locked phone couldn't take it at that moment.
        // A cut never plays the item again: a call or Siri has the phone, and the listener hasn't finished (#6434).
        let resumesItemId = cutShort ? nil : plan?.resumeItemOnDone(nowPlaying: link.nowPlaying(now: Date()))
        guard let finished else {
            if cutShort { playStopHaptics() } else { resumePhone(after: plan) } // no Margin to carry it
            WatchDiagnostics.failed("recordingNotSaved")
            state = .failed("The recording didn't save.")
            return
        }
        link.record(finished, id: id, wallStart: since, itemTarget: plan?.itemTarget, resumesItemId: resumesItemId)
        if cutShort {
            // Told only once the take is safely kept (#6434).
            WatchCutShortNotice.cutShort(target: plan?.target ?? .session)
            if case .idle = state { state = .notice(WatchRecordingCut.note) }
        }
    }

    func discard() async {
        guard case .recording = state else { return }
        let plan = self.plan
        currentId = nil
        state = .idle
        self.plan = nil
        stopPollingLevel()
        recordingEnded() // Discard, and the silent-start discard (#6707), count as seeing the note
        await capture.discard()
        resumePhone(after: plan)
    }

    /// The recording ended by any route: once the voices note has been on screen, it never shows again (#6527).
    private func recordingEnded() {
        var real = true
        #if DEBUG
        real = !link.isSampleLaunch // a sample screen never sets the real flag
        #endif
        if showsVoicesNote, real { WatchVoicesNote.wasShown = true }
        showsVoicesNote = false
    }

    #if DEBUG
    /// A debug launch's recording screen with sample data (`WatchDebugScreen`): the screen as it looks while recording,
    /// with no microphone, no file and nothing sent.
    func showSampleRecording(target: WatchRecordingTarget, voicesNote: Bool, since: Date) {
        plan = WatchRecordingPlan(target: target)
        choiceWasShown = false
        showsVoicesNote = voicesNote
        state = .recording(since: since)
    }

    /// A debug launch's failed line, as after a tap on a full Watch's Record.
    func showSampleFailure(_ message: String) {
        state = .failed(message)
    }
    #endif

    /// Two clicks, a quarter second apart: the recording stopped (#5621). Discard plays none.
    private func playStopHaptics() {
        WKInterfaceDevice.current().play(.click)
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            WKInterfaceDevice.current().play(.click)
        }
    }

    /// Reads the microphone level about eight times a second while recording, for the level bars and to throw away a
    /// recording that has heard no voice at all (#6707).
    private func pollLevel(startedAt: Date) {
        levelPoll?.cancel()
        levelPoll = Task { [weak self, capture, level] in
            var silence = WatchSilentStart(startedAt: startedAt)
            var reportedLostTrack = false
            while !Task.isCancelled {
                let power = await capture.averagePower().map(Double.init)
                if Task.isCancelled { return }
                // The recorder stopped under a screen that still says "Recording" (#6434): whatever stopped it, the take
                // is closed and kept now, not at a later Stop.
                if power == nil, !(await capture.isCapturing()) {
                    if Task.isCancelled { return }
                    self?.heard(.recorderStopped)
                    return
                }
                if let power { level.fraction = WatchLevelMeter.fraction(averagePower: power) }
                let now = Date()
                silence.hear(averagePower: power, at: now)
                if silence.lostTrack, !reportedLostTrack, !silence.heardVoice {
                    reportedLostTrack = true
                    WatchDiagnostics.noted("silentStartUnjudged", detail: Self.decibels(silence.loudest))
                }
                if silence.discards(now: now) {
                    self?.throwAwaySilentStart(loudest: silence.loudest)
                    return
                }
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }

    /// Listens for what ends a take without the listener (#6434): a call, Siri or an alarm taking the microphone, and the
    /// audio services being reset. The observers live as long as the app's one recorder.
    private func watchForCuts() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { @Sendable [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let began = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began
            Task { @MainActor in self?.heard(began ? .interruptionBegan : .interruptionEnded) }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { @Sendable [weak self] _ in
            Task { @MainActor in self?.heard(.mediaServicesReset) }
        }
    }

    /// A signal that may have ended the take: closed, kept and filed now, through Stop's own path (#6434).
    private func heard(_ signal: WatchRecordingCut.Signal) {
        guard WatchRecordingCut.closesTake(signal, isRecording: isRecording, isSwitching: isSwitching) else { return }
        isSwitching = true
        WatchDiagnostics.noted("recordingCutShort", detail: "\(signal)")
        Task {
            await stop(cutShort: true)
            isSwitching = false
        }
    }

    /// A tap on the "Margin cut short" notification opened the app (#6434): record again, aimed where the cut one was.
    /// Waits (at most 1.5 s) until the Watch knows what the phone is doing, as the complication's tap does, so a cold
    /// launch from the notification still aims an episode Margin at its item.
    func recordAgainAfterCut(target: WatchRecordingTarget) {
        guard !isRecording, !isSwitching else { return }
        isSwitching = true
        Task {
            await link.whenReady(ceiling: 1.5)
            await start(target: target)
            isSwitching = false
        }
    }

    /// No voice since the start: throw the recording away, play the phone's item again if this paused it, and say why.
    private func throwAwaySilentStart(loudest: Double?) {
        guard isRecording, !isSwitching else { return }
        isSwitching = true
        Task {
            await discard()
            WKInterfaceDevice.current().play(.failure)
            WatchDiagnostics.noted("silentStartDiscarded", detail: Self.decibels(loudest))
            if case .idle = state { state = .notice(WatchSilentStart.discardedNote) }
            isSwitching = false
        }
    }

    /// A level for Diagnostics, whole decibels: a number, never anything the listener said.
    private static func decibels(_ value: Double?) -> String {
        value.map { "loudest=\(Int($0.rounded()))dB" } ?? "loudest=none"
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

    /// Whether the recorder is still recording: false once a call, Siri or the system stopped it (#6434).
    func isCapturing() -> Bool {
        recorder?.isRecording == true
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
        // A recorder the system already stopped (a call, Siri, a reset) may report no time: read the closed file (#6434).
        return Finished(url: url, duration: duration > 0 ? duration : Self.duration(of: url), sha256: sha256)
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

/// Whether the one-time note about other voices has been on screen on this Watch (#6527 item 6), kept in the Watch's
/// own defaults. Absent on a Watch upgraded from an earlier build, so the note shows once there too.
enum WatchVoicesNote {
    static let defaultsKey = "WatchVoicesNoteShown"

    @MainActor static var wasShown: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

/// The latest microphone level, 0 (silence) to 1 (loud speech), as `WatchLevelMeter` maps it (#5621). A plain holder,
/// not observable: the level bars read it on their own timeline.
@MainActor
final class WatchRecordingLevel {
    var fraction: Double = 0
}
