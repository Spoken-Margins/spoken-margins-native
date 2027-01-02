import AVFoundation
import SessionKit
import SessionKitAudio
import SwiftUI

/// #7152: one spoken Margin's recording and its timed words, all the comparison needs of it.
struct PauseComparisonMargin: Equatable, Sendable {
    let recordingPath: String
    let words: AlignedInterjectionTranscript

    init(recordingPath: String, words: AlignedInterjectionTranscript) {
        self.recordingPath = recordingPath
        self.words = words
    }

    /// Nil for a written Margin, or one with no word times: a share can't take anything out of those either. `heard` is
    /// for words just saved, which this copy of the Margin doesn't have yet.
    init?(_ interjection: Interjection, heard: AlignedInterjectionTranscript? = nil) {
        guard let path = interjection.audioPath, let words = heard ?? interjection.alignedTranscript else { return nil }
        self.init(recordingPath: path, words: words)
    }
}

struct PauseComparisonRequest: Identifiable {
    enum Source {
        case practice
        case margin(PauseComparisonMargin)
        /// The share screen's picked Margins: the one with the most to take out, or a practice when none has any.
        case bestOf([PauseComparisonMargin])
    }

    let id = UUID()
    let source: Source
}

/// What the comparison borrows from the app. The first three are the share's own (`shareMarginSilenceAnalysisHandler`,
/// `shareMarginAudioCleanupHandler`, the Margin transcriber), so what is heard here is what a share would send.
struct PauseComparisonServices {
    let analyze: ShareMarginSilenceAnalysisHandler
    let render: ShareMarginAudioCleanupHandler
    let transcribe: AlignedInterjectionTranscriptionHandler?
    let pauseOtherAudio: @MainActor () -> Void
    let microphoneIsAllowed: @MainActor () async -> Bool
    /// The stored first-share answer; nil while it was never given.
    let answer: @MainActor () -> Bool?
    /// Stores the answer. The share screen replaces it with its own command, which also applies it to the open share.
    var record: @MainActor (Bool) -> Void
    let heardBoth: @MainActor () -> Void
}

/// The file work, all off the main thread. A practice recording and every cleaned copy live in one temporary folder per
/// open sheet, deleted when it closes; `sweep` at launch removes what a killed app left.
enum PauseComparisonFiles {
    static let barCount = 53

    struct Prepared: Sendable {
        let comparison: MarginPauseComparison
        let bars: [MarginPauseComparison.Bar]
        let original: URL
        let cleaned: URL
    }

    enum Outcome: Sendable {
        case ready(Prepared)
        /// Both versions would sound the same.
        case nothing(MarginPauseComparison, [MarginPauseComparison.Bar])
    }

    private static var root: URL { FileManager.default.temporaryDirectory.appending(path: "PauseComparison", directoryHint: .isDirectory) }

    static func newFolder() -> URL { root.appending(path: UUID().uuidString, directoryHint: .isDirectory) }

    static func sweep() { try? FileManager.default.removeItem(at: root) }

    static func create(_ folder: URL) async throws {
        try await Task.detached { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }.value
    }

    static func remove(_ folder: URL) {
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Nil when the recording can't be found or read.
    static func comparison(of margin: PauseComparisonMargin, analyze: @escaping ShareMarginSilenceAnalysisHandler) async -> MarginPauseComparison? {
        await Task.detached(priority: .utility) { () -> MarginPauseComparison? in
            guard let url = resolve(margin.recordingPath), let read = try? SpokenNoteSilentFlags.levels(url: url) else { return nil }
            return MarginPauseComparison(decisions: decisions(url: url, words: margin.words, analyze: analyze), durationMs: read.durationMs)
        }.value
    }

    static func prepare(
        _ margin: PauseComparisonMargin, in folder: URL,
        analyze: @escaping ShareMarginSilenceAnalysisHandler, render: @escaping ShareMarginAudioCleanupHandler
    ) async throws -> Outcome {
        try await Task.detached(priority: .userInitiated) { () -> Outcome in
            guard let url = resolve(margin.recordingPath) else { throw CocoaError(.fileNoSuchFile) }
            let read = try SpokenNoteSilentFlags.levels(url: url)
            let edits = decisions(url: url, words: margin.words, analyze: analyze)
            let comparison = MarginPauseComparison(decisions: edits, durationMs: read.durationMs)
            let bars = comparison.bars(levelsDB: read.levelsDB, count: barCount)
            guard comparison.isAudible else { return .nothing(comparison, bars) }
            let cleaned = folder.appending(path: "without-pauses-\(UUID().uuidString).m4a")
            _ = try await render(url, cleaned, edits)
            return .ready(Prepared(comparison: comparison, bars: bars, original: url, cleaned: cleaned))
        }.value
    }

    /// As a share does it: when the sound can't be analysed, the gaps between words still count.
    private static func decisions(
        url: URL, words: AlignedInterjectionTranscript, analyze: ShareMarginSilenceAnalysisHandler
    ) -> [InterjectionCleanupDecision] {
        ShareCleanupDecisions.combined(aligned: words, acousticPauses: (try? analyze(url, words)) ?? [])?.decisions ?? []
    }

    private static func resolve(_ path: String) -> URL? {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return Gate1AppModel.resolvedInterjectionAudioURL(for: path, applicationSupportDirectory: support)
    }
}

/// Plays one file at a time and says how far it is. Ends early, as not finished, on an interruption or when the
/// headphones go away.
@MainActor
final class PauseComparisonPlayer {
    private let audio = LiveSessionMarginAudioPlayer()
    private var generation = 0
    private var holdsSession = false
    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// `ended` is called once, unless `stop` or another `play` comes first: true when the file played to its end.
    func play(_ url: URL, progress: @escaping @MainActor (Int) -> Void, ended: @escaping @MainActor (_ finished: Bool) -> Void) {
        cancel()
        let mine = generation
        holdsSession = true
        task = Task { [weak self, audio] in
            guard !Task.isCancelled else { return }
            guard let started = try? await audio.start(url: url, generation: mine) else {
                self?.finish(mine, false, ended)
                return
            }
            guard let self, self.generation == mine else {
                // Stopped while it was starting, so the stop may have run before there was a player to stop.
                await audio.end(generation: mine + 1)
                return
            }
            let player = started.player
            self.observe { [weak self] in self?.finish(mine, false, ended) }
            var last = 0.0
            while self.generation == mine {
                guard player.isPlaying else {
                    // A finished player's clock is back at zero, so the last reading decides.
                    self.finish(mine, last >= player.duration - 0.3, ended)
                    return
                }
                last = max(last, player.currentTime)
                progress(Int(last * 1_000))
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            }
        }
    }

    func stop() {
        cancel()
        guard holdsSession else { return }
        holdsSession = false
        let stopped = generation
        Task { [audio] in await audio.end(generation: stopped) }
    }

    /// The session stays ours: the caller stops, or plays the next file without letting another app's audio in between.
    private func finish(_ mine: Int, _ finished: Bool, _ ended: @MainActor (Bool) -> Void) {
        guard generation == mine else { return }
        cancel()
        ended(finished)
    }

    private func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private func observe(_ interrupted: @escaping @MainActor () -> Void) {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in interrupted() }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                Task { @MainActor in interrupted() }
            }
        ]
    }
}

/// The sheet's state: a practice recording, or a real Margin, then both versions and the choice.
@MainActor
final class PauseComparisonModel: ObservableObject {
    enum Version: Hashable { case original, cleaned }

    enum Stage: Equatable {
        case practice, recording, preparing, ready, nothing, failed, missing
        case needsMicrophone, needsSpeech
    }

    @Published private(set) var stage: Stage
    @Published private(set) var comparison: MarginPauseComparison?
    @Published private(set) var bars: [MarginPauseComparison.Bar] = []
    @Published private(set) var playing: Version?
    /// How far the version playing is, on the recording's own clock, so one picture serves both.
    @Published private(set) var headMs = 0
    /// The gold bars are gone from the picture.
    @Published private(set) var isClosedUp = false
    @Published private(set) var heard: Set<Version> = []
    @Published private(set) var answer: Bool?
    @Published private(set) var answeredHere = false
    /// A line under the picture after something went wrong and the listener can simply try again.
    @Published private(set) var notice: String?
    @Published private(set) var liveHeights: [Double] = []
    @Published private(set) var recordedMs = 0

    private let services: PauseComparisonServices
    private let source: PauseComparisonRequest.Source
    private let folder = PauseComparisonFiles.newFolder()
    private let player = PauseComparisonPlayer()
    private let recorder = SystemSpokenNoteTakeRecorder()
    private var prepared: PauseComparisonFiles.Prepared?
    private var lastMargin: PauseComparisonMargin?
    private var playsBoth = false
    private var closingUp: Task<Void, Never>?
    private var meter: Task<Void, Never>?
    private var hasBegun = false
    private var isStarting = false
    /// The app was left while the microphone was starting.
    private var leftWhileStarting = false
    /// The share screen's Margins not tried yet.
    private var candidates: [PauseComparisonMargin] = []
    private var isClosed = false

    init(request: PauseComparisonRequest, services: PauseComparisonServices) {
        source = request.source
        self.services = services
        if case .practice = request.source { stage = .practice } else { stage = .preparing }
        answer = services.answer()
    }

    var hasHeardBoth: Bool { heard.count == 2 }
    /// The recording compared is a practice one, which nobody keeps.
    private(set) var practiceMargin = false

    func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        switch source {
        case .practice:
            break
        case .margin(let margin):
            prepare(margin)
        case .bestOf(let margins):
            candidates = margins
            prepareNextBest()
        }
    }

    /// The share screen's Margin with the most to take out by its words. The sound can disagree, so the next one gets a turn;
    /// with none left, the practice shows what it means instead.
    private func prepareNextBest() {
        guard let index = MarginPauseComparison.mostToTakeOut(candidates.map(\.words)) else {
            candidates = []
            stage = .practice
            return
        }
        prepare(candidates.remove(at: index))
    }

    /// The sheet has gone: everything stops and the practice recording is deleted.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        silence()
        if stage == .recording {
            stopMeter()
            Task { [recorder, folder] in
                _ = try? await recorder.end()
                PauseComparisonFiles.remove(folder)
            }
        } else {
            PauseComparisonFiles.remove(folder)
        }
    }

    func leftTheApp() {
        silence()
        leftWhileStarting = isStarting
        if stage == .recording { finishPractice() }
    }

    /// Back from Settings, or a permission answered: the practice is offered again.
    func cameBack() {
        switch stage {
        case .needsSpeech where SpeechRecognitionAccess.isAuthorized: stage = .practice
        case .needsMicrophone where MarginMicrophoneAccess.systemStatus() == .granted: stage = .practice
        default: break
        }
    }

    // MARK: Making the other version

    private func prepare(_ margin: PauseComparisonMargin) {
        lastMargin = margin
        prepared = nil
        heard = []
        isClosedUp = false
        headMs = 0
        notice = nil
        stage = .preparing
        Task {
            do {
                let outcome = try await PauseComparisonFiles.prepare(margin, in: folder, analyze: services.analyze, render: services.render)
                guard !isClosed else { return PauseComparisonFiles.remove(folder) }
                switch outcome {
                case .ready(let prepared):
                    self.prepared = prepared
                    comparison = prepared.comparison
                    bars = prepared.bars
                    stage = .ready
                case .nothing(let comparison, let bars):
                    if case .bestOf = source, !practiceMargin { return prepareNextBest() }
                    self.comparison = comparison
                    self.bars = bars
                    stage = .nothing
                }
            } catch {
                guard !isClosed else { return PauseComparisonFiles.remove(folder) }
                if case .bestOf = source, !practiceMargin, !candidates.isEmpty { return prepareNextBest() }
                stage = (error as? CocoaError)?.code == .fileNoSuchFile ? .missing : .failed
            }
        }
    }

    func retry() {
        if let lastMargin { prepare(lastMargin) }
    }

    // MARK: Playing

    func hearBoth() {
        guard prepared != nil else { return }
        silence()
        isClosedUp = false
        playsBoth = true
        play(.original)
    }

    func toggle(_ version: Version) {
        let wasPlaying = playing == version
        silence()
        guard !wasPlaying else { return }
        withMotion(.easeInOut(duration: 0.4)) { isClosedUp = version == .cleaned }
        play(version)
    }

    func silence() {
        closingUp?.cancel()
        closingUp = nil
        playsBoth = false
        player.stop()
        playing = nil
        headMs = 0
    }

    private func play(_ version: Version) {
        guard let prepared else { return }
        services.pauseOtherAudio()
        notice = nil
        playing = version
        headMs = 0
        player.play(version == .original ? prepared.original : prepared.cleaned) { [weak self] ms in
            self?.headMs = version == .original ? ms : prepared.comparison.originalMs(atCleanedMs: ms)
        } ended: { [weak self] finished in
            self?.played(version, finished: finished)
        }
    }

    private func played(_ version: Version, finished: Bool) {
        guard finished else {
            // Nothing was heard at all: say so, or the button would only flip back.
            if headMs == 0 { notice = MarginPauseWords.playFailed }
            return silence()
        }
        heard.insert(version)
        if hasHeardBoth { services.heardBoth() }
        guard version == .original, playsBoth else { return silence() }
        // The gold closes up, then the other version. `playing` stays set, so the button still says Pause.
        withMotion(.easeInOut(duration: 0.8)) { isClosedUp = true }
        closingUp = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(900))) != nil, !Task.isCancelled, let self else { return }
            self.play(.cleaned)
        }
    }

    // MARK: The choice

    func choose(_ takesOut: Bool) {
        silence()
        services.record(takesOut)
        answer = takesOut
        answeredHere = true
    }

    // MARK: Practice

    func practiceAgain() {
        silence()
        notice = nil
        liveHeights = []
        recordedMs = 0
        // Or the last take's picture stands in for the new one while it is made.
        bars = []
        comparison = nil
        stage = .practice
    }

    func startPractice() {
        guard stage == .practice, !isStarting else { return }
        // Asked with its reason first; the microphone's own question needs none beside a record button.
        guard SpeechRecognitionAccess.isAuthorized else { return stage = .needsSpeech }
        isStarting = true
        leftWhileStarting = false
        notice = nil
        liveHeights = []
        recordedMs = 0
        Task {
            defer { isStarting = false }
            guard await services.microphoneIsAllowed() else {
                if !isClosed { stage = .needsMicrophone }
                return
            }
            guard !isClosed else { return }
            services.pauseOtherAudio()
            do {
                try await PauseComparisonFiles.create(folder)
                recorder.setStoppedBySystemHandler { [weak self] in Task { @MainActor in self?.finishPractice() } }
                try await recorder.begin(writingTo: practiceURL)
            } catch {
                if isClosed { PauseComparisonFiles.remove(folder) } else { notice = MarginPauseWords.recordingFailed }
                return
            }
            // Closed while the microphone was starting.
            guard !isClosed else {
                _ = try? await recorder.end()
                return PauseComparisonFiles.remove(folder)
            }
            guard !leftWhileStarting else {
                _ = try? await recorder.end()
                if isClosed { PauseComparisonFiles.remove(folder) }
                return
            }
            stage = .recording
            startMeter()
        }
    }

    func finishPractice() {
        guard stage == .recording else { return }
        stopMeter()
        stage = .preparing
        Task {
            let recorded = (try? await recorder.end()) ?? 0
            var words: AlignedInterjectionTranscript?
            if recorded > 0, !isClosed, let transcribe = services.transcribe { words = try? await transcribe(practiceURL.path) }
            guard !isClosed else { return PauseComparisonFiles.remove(folder) }
            guard let heard = words, !heard.segments.isEmpty else {
                stage = .practice
                notice = words == nil ? MarginPauseWords.wordsNotRead : MarginPauseWords.wordsFailed
                return
            }
            practiceMargin = true
            prepare(PauseComparisonMargin(recordingPath: practiceURL.path, words: heard))
        }
    }

    private var practiceURL: URL { folder.appending(path: "practice.m4a") }

    private func startMeter() {
        meter = Task { [weak self] in
            while let self, self.stage == .recording {
                if let reading = self.recorder.meter() {
                    self.recordedMs = reading.elapsedMs
                    self.liveHeights.append(MarginPauseComparison.liveHeight(levelDB: reading.levelDB))
                }
                guard self.recordedMs < MarginPauseWords.practiceStopsAtMs else { return self.finishPractice() }
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            }
        }
    }

    private func stopMeter() {
        meter?.cancel()
        meter = nil
    }
}
