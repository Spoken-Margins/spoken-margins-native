import Foundation
import SessionKit
import SessionKitAudio
#if canImport(UIKit)
import UIKit
#endif

/// Shorter pauses (#4779) and Without ums (#5342) for spoken notes: the listener's one choice for the app, and the job
/// that makes a note's version. The job runs off the main actor (`SpokenNoteCleanPipeline`), one note at a time, newest first. When a
/// version is ready and the note is the open session, it moves the note onto that file at the same moment
/// (`Gate1AppModel.switchSpokenNoteVersion`); a move held by a recording, a skim or the app being in the background
/// waits and is tried again when that clears. Nothing here plays audio or writes the takes.
@MainActor
final class SpokenNoteCleanCoordinator: ObservableObject {
    @Published private(set) var version: SpokenNoteAudioVersion
    /// By version and note id (`key`), for a note whose version was asked for this launch. Shorter pauses and Without
    /// ums are separate files, so each keeps its own state.
    @Published private(set) var states: [String: SpokenNoteCleanState] = [:]
    /// The note screen records a take: set by that screen, read by the version-change block.
    @Published var takeIsRecording = false
    /// A start of a note the Play path has already given the chosen version, so `startItem` lets it through once.
    var routingItemId: String?

    private let defaults: UserDefaults
    private var job: (id: UUID, noteId: String, version: SpokenNoteAudioVersion, work: Task<Result<(SpokenNoteCleanLayout, Int), Error>, Never>)?
    private var pendingStart: (itemId: String, ms: Int)?
    /// A note waiting for the phone to cool, or for the app to come back after the system stopped its export.
    private var waitingNoteId: String?
    /// A move of the open note onto the chosen version, held until nothing blocks it.
    private var pendingMoveNoteId: String?
    private var moveRetry: Task<Void, Never>?
    /// When the running job's render started or last moved; nil until its render starts (#5879).
    private var renderAdvancedAt: Date?
    /// The running job's own last report, which the stall clock follows. After a fresh start the percent shown is the
    /// old job's, so the new job can move for a while below it without the line changing.
    private var lastReportedFraction = 0.0
    /// Looks every few seconds for a render that stopped moving while the note plays (`SpokenNoteCleanStall`).
    private var stallWatch: Task<Void, Never>?
    /// Fresh starts each version of each note (`key`) has had for a stall, until its job ends.
    private var stallRestarts: [String: Int] = [:]
    private var observers: [NSObjectProtocol] = []
    private weak var app: Gate1AppModel?
    /// Names the step for the hang probe when one of this coordinator's tasks holds the main thread (#2255).
    private static let labels = MainThreadOperationLabels.shared
    /// Starts routed from `startItem` through the Play path (the Library's Continue, a relaunch).
    private let routedPlay = SpokenNoteWholePlayModel()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.version = SpokenNoteAudioVersion.stored(in: defaults)
    }

    func attach(_ app: Gate1AppModel) {
        guard self.app == nil else { return }
        self.app = app
        let center = NotificationCenter.default
        let labels = Self.labels
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in labels.scoped("spokenNoteClean.thermalChanged") { self?.resumeWaiting() } }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                labels.scoped("spokenNoteClean.becameActive") {
                    self?.resumeWaiting()
                    self?.tryPendingMove()
                }
            }
        })
    }

    /// What the control and Now show for a note.
    func state(noteId: String) -> SpokenNoteCleanState {
        version == .asRecorded ? .asRecorded : (states[Self.key(noteId, version)] ?? .untilPlayed)
    }

    private static func key(_ noteId: String, _ version: SpokenNoteAudioVersion) -> String { "\(version.rawValue)|\(noteId)" }

    /// The listener chose a version. Choices made quickly one after another end on the last one: each move re-reads
    /// the choice before it restarts anything.
    func choose(_ chosen: SpokenNoteAudioVersion, playingNoteId: String?) {
        guard chosen != version else { return }
        version = chosen
        chosen.store(in: defaults)
        pendingMoveNoteId = nil
        switch chosen {
        case .asRecorded:
            cancelJobForChoice() // the job stops; what it made so far stays for next time
            waitingNoteId = nil
            if let playingNoteId { requestMove(noteId: playingNoteId) }
        case .shorterPauses, .withoutUms:
            if let job, job.version != chosen { cancelJobForChoice() } // the other made version's job; what it made stays
            if let playingNoteId {
                // Off the other made version at once: the note plays as recorded until this one is ready, as the
                // caption says, and moves onto it when it is (`finished`). From the recording this changes nothing.
                requestMove(noteId: playingNoteId)
                makeVersion(noteId: playingNoteId)
            }
        }
    }

    /// A note started playing. With a made version chosen, it is made (or found made) and moved to.
    func notePlaybackStarted(noteId: String) {
        guard version.isMade else { return }
        if case .ready = states[Self.key(noteId, version)] { return }
        makeVersion(noteId: noteId)
    }

    func tryAgain(noteId: String) {
        states[Self.key(noteId, version)] = nil
        stallRestarts[Self.key(noteId, version)] = nil
        makeVersion(noteId: noteId)
    }

    /// The start time for the next session of `itemId`, set by a version change; read once.
    func takePendingStartMs(itemId: String) -> Int {
        guard let pending = pendingStart, pending.itemId == itemId else { return 0 }
        pendingStart = nil
        return pending.ms
    }

    func setPendingStart(itemId: String, ms: Int) {
        pendingStart = (itemId, ms)
    }

    /// A start from `startItem` for a note whose item names the version not chosen: played through the Play path.
    func routeStart(noteId: String, itemId: String, app: Gate1AppModel) {
        // A note that can't be got ready goes on with the file its item names, as the start did before it was routed.
        routedPlay.play(noteId: noteId, app: app, ifNotReady: { [weak app] in
            guard let app else { return }
            app.spokenNoteClean.routingItemId = itemId
            app.startItem(id: itemId)
        })
    }

    // MARK: Moving the open note

    private func requestMove(noteId: String) {
        pendingMoveNoteId = noteId
        tryPendingMove()
    }

    private func tryPendingMove() {
        guard let noteId = pendingMoveNoteId, let app else { return }
        guard app.spokenNoteIsOpenSession(noteId: noteId) || app.spokenNoteVersionChangeIsBlocked else {
            pendingMoveNoteId = nil // the note isn't playing now: its next start attaches the chosen version
            return
        }
        // A move while the app is in the background would restart what the listener hears with no one looking.
        guard UIApplication.shared.applicationState == .active else { return }
        let target = version
        Task {
            let outcome = await app.switchSpokenNoteVersion(noteId: noteId, to: target)
            guard pendingMoveNoteId == noteId else { return }
            Self.labels.scoped("spokenNoteClean.moveOutcome") {
                switch outcome {
                case .settled:
                    pendingMoveNoteId = nil
                    moveRetry?.cancel()
                    moveRetry = nil
                case .blocked:
                    scheduleMoveRetry()
                }
            }
        }
    }

    /// A blocked move is tried again every second while it waits; recordings and skims end at the listener's pace, and
    /// nothing here is told when, so it looks again.
    private func scheduleMoveRetry() {
        guard moveRetry == nil else { return }
        moveRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.moveRetry = nil
            Self.labels.scoped("spokenNoteClean.moveRetry") { self.tryPendingMove() }
        }
    }

    // MARK: The job

    private static var isHot: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    private func resumeWaiting() {
        guard let noteId = waitingNoteId, version.isMade else { return }
        if Self.isHot { return }
        if UIApplication.shared.applicationState != .active, app?.snapshot.status.isPlaybackActive != true { return }
        waitingNoteId = nil
        makeVersion(noteId: noteId)
    }

    private func cancelJob() {
        if let job {
            job.work.cancel()
            // A cancelled job's progress isn't this version's state any more; it is asked again at the next play.
            switch states[Self.key(job.noteId, job.version)] {
            case .making, .needsPause: states[Self.key(job.noteId, job.version)] = nil
            default: break
            }
        }
        job = nil
        endStallWatch()
    }

    /// A job the listener's choice cancelled starts its stall count afresh next time; a fresh start after a stall
    /// keeps it (`checkStall`).
    private func cancelJobForChoice() {
        if let job { stallRestarts[Self.key(job.noteId, job.version)] = nil }
        cancelJob()
    }

    /// - Parameter keepingShown: a fresh start after a stall (#5879) keeps the percent the listener already saw; the
    ///   job's progress shows again once it passes it (it reuses the saved cuts, so it gets there quickly).
    private func makeVersion(noteId: String, keepingShown: Double = 0) {
        let version = version
        guard version.isMade else { return }
        let key = Self.key(noteId, version)
        if let running = job {
            if running.noteId == noteId, running.version == version { return }
            cancelJobForChoice() // newest first; the cancelled job stops at its next step and removes its half-made file
        }
        if Self.isHot {
            states[key] = .hot
            waitingNoteId = noteId
            return
        }
        guard let app, let support = try? app.applicationSupportDirectory(),
              let noteStore = SpokenNoteStarter.store(noteId: noteId, in: support) else {
            states[key] = .failed(.other)
            return
        }
        let folder = noteStore.folderURL
        states[key] = .making(fraction: keepingShown)
        let id = UUID()
        // Held here so a cancel reaches the pipeline itself, not a task that only waits on it. Every job is one the
        // listener asked for and is waiting on, mostly with the note playing, so it runs at their priority: at
        // `.utility` a render could sit still under playback until the note was paused (#5879). The heat check above
        // still holds it on a hot phone.
        let work = Task.detached(priority: .userInitiated) { () -> Result<(SpokenNoteCleanLayout, Int), Error> in
            do {
                guard let recorded = SpokenNoteWholePlayback.recordedLayout(inFolder: folder) else {
                    throw SpokenNoteWholePlayback.PrepareError.noAudio
                }
                let layout = try await SpokenNoteCleanPipeline().run(
                    requested: recorded.requested, noteFolder: folder, version: version
                ) { fraction in
                    Task { @MainActor in self.progress(jobId: id, key: key, fraction: fraction) }
                } renderStarted: {
                    Task { @MainActor in self.renderStarted(jobId: id) }
                }
                return .success((layout, recorded.durationMs))
            } catch {
                return .failure(error)
            }
        }
        job = (id, noteId, version, work)
        startStallWatch(jobId: id)
        // The coordinator lives as long as the app model, and is main-actor isolated, so the wait holds it plainly.
        Task {
            let outcome = await work.value
            Self.labels.scoped("spokenNoteClean.finished") {
                self.finished(jobId: id, noteId: noteId, version: version, outcome: outcome)
            }
        }
    }

    private func progress(jobId: UUID, key: String, fraction: Double) {
        guard job?.id == jobId else { return }
        if fraction > lastReportedFraction {
            lastReportedFraction = fraction
            if renderAdvancedAt != nil { renderAdvancedAt = Date() }
        }
        let shown: Double
        switch states[key] {
        case .making(let current), .needsPause(let current): shown = current
        default: return
        }
        guard fraction > shown else { return }
        // A job that moves again, paused or not, is no longer stuck.
        states[key] = .making(fraction: fraction)
    }

    // MARK: Stalls (#5879)

    private func renderStarted(jobId: UUID) {
        guard job?.id == jobId else { return }
        renderAdvancedAt = Date()
    }

    private func startStallWatch(jobId: UUID) {
        endStallWatch()
        stallWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                Self.labels.scoped("spokenNoteClean.stallWatch") { self.checkStall(jobId: jobId) }
            }
        }
    }

    private func endStallWatch() {
        stallWatch?.cancel()
        stallWatch = nil
        renderAdvancedAt = nil
        lastReportedFraction = 0
    }

    private func checkStall(jobId: UUID) {
        guard let job, job.id == jobId else { return }
        let key = Self.key(job.noteId, job.version)
        let restarts = stallRestarts[key] ?? 0
        let isPlaying = app?.snapshot.status.isPlaybackActive == true
        // Paused, the ask is done: the line goes back to the percent, and the job is left to finish.
        if !isPlaying, case .needsPause(let shown) = states[key] { states[key] = .making(fraction: shown) }
        let verdict = SpokenNoteCleanStall.verdict(
            secondsSinceAdvance: renderAdvancedAt.map { Date().timeIntervalSince($0) },
            isPlaying: isPlaying, restarts: restarts
        )
        switch verdict {
        case .moving:
            return
        case .restart:
            guard case .making(let shown) = states[key] else { return }
            stallRestarts[key] = restarts + 1
            let noteId = job.noteId
            cancelJob()
            makeVersion(noteId: noteId, keepingShown: shown)
        case .askToPause:
            // The job goes on: a pause lets it finish, and it moves the note onto the version when it does.
            if case .making(let shown) = states[key] { states[key] = .needsPause(fraction: shown) }
        }
    }

    private func finished(
        jobId: UUID, noteId: String, version: SpokenNoteAudioVersion, outcome: Result<(SpokenNoteCleanLayout, Int), Error>
    ) {
        let key = Self.key(noteId, version)
        guard job?.id == jobId else { return } // a cancelled job's late answer is not this note's state
        job = nil
        endStallWatch()
        stallRestarts[key] = nil
        switch outcome {
        case .success(let (layout, recordedMs)):
            if layout.result == .interrupted {
                // The system stopped the export in the background: not a failure. It starts again with the app in front.
                waitingNoteId = noteId
                return
            }
            states[key] = SpokenNoteCleanState.from(result: layout.result, recordedMs: recordedMs, versionMs: layout.durationMs)
            if layout.result.hasAudio, self.version == version { requestMove(noteId: noteId) }
        case .failure(let error):
            if error is CancellationError { states[key] = nil; return }
            states[key] = .failed(.other)
        }
    }
}
