import Foundation
import SessionKit
import SessionKitPersistence

/// A Library bootstrap between its main-thread start and its Library read (#3752).
struct LibraryBootstrapStart {
    let store: SQLiteSessionStore
    let recordingDraftNotice: String?
    /// What was open when the start ran: a launch whose read comes back after something else opened or started an item
    /// leaves that alone rather than restore the last session over it.
    var activeItemIdAtStart = ""
}

/// A cold launch reads the Library off the main thread (#3752).
///
/// Build 39's Diagnostics showed the launch holding the main thread in two SQLite reads, the Library read (its shared-Margin
/// tallies) and the restored podcast's offline-ledger read, for 5 s and more, and once long enough that iOS killed the app
/// (`0x8BADF00D`, 2026-12-07). Both now run on a background thread; the main thread does the store's writes before them and
/// builds the screen from them after, in the same order as before.
///
/// While the read runs, the store is open and the Library still empty. A caller that needs the Library at once, such as a
/// link or a Shortcut that arrives then, calls `bootstrapLibraryIfNeeded()`, which takes the pending launch over and finishes
/// it on the main thread; the launch's own read is then dropped. Who waits for the first Library, such as the first-run
/// opening, waits on `settled()`.
@MainActor
final class LaunchLibraryRead {
    struct Result: Sendable {
        let snapshot: Swift.Result<LibraryReadSnapshot, Error>
        let protection: PodcastDownloadCoordinator.ActiveItemPrefetch.Ready?
    }

    fileprivate struct Pending {
        let id: UUID
        let start: LibraryBootstrapStart
        let afterward: () -> Void
    }

    private var pending: Pending?
    /// The launch's own task, for tests that must know the dropped read came back.
    private(set) var launchTask: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var afterTakeOver: (() -> Void)?

    var isReading: Bool { pending != nil }

    /// The early pill's item, read before the Library (#6181); shown only while the Library is loading.
    private(set) var resumePreview: LaunchResumePreview?
    /// What the listener tapped on the early pill, done once the Library is in.
    private(set) var resumeTap = LaunchResumeTap()

    /// The early pill while the Library loads; nil once it is in.
    var shownResumePreview: LaunchResumePreview? { isLoadingLibrary ? resumePreview : nil }

    fileprivate func showResumePreview(_ preview: LaunchResumePreview?, for id: UUID) {
        guard pending?.id == id else { return } // the read is already in, or was taken over: the real pill is up
        resumePreview = preview
    }

    func noteResumeTap(_ change: (inout LaunchResumeTap) -> Void) { change(&resumeTap) }

    /// The tap to act on, once: later callers get an empty one.
    func takeResumeTap() -> (preview: LaunchResumePreview?, tap: LaunchResumeTap) {
        defer { resumeTap = LaunchResumeTap(); resumePreview = nil }
        return (resumePreview, resumeTap)
    }

    /// Whether the Library tab should say it is still loading: the read is running, or a caller took it over and is
    /// finishing it now. The model publishes a change on both edges, since this object is not observed.
    var isLoadingLibrary: Bool { pending != nil || afterTakeOver != nil }

    /// Returns at once unless a launch's Library read is still running; then when it has been finished, by the launch or by a
    /// caller that took it over, and the launch's `afterward` has run.
    func settled() async {
        guard pending != nil || afterTakeOver != nil else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    fileprivate func setTask(_ task: Task<Void, Never>) { launchTask = task }

    fileprivate func begin(_ start: LibraryBootstrapStart, afterward: @escaping () -> Void) -> UUID {
        let id = UUID()
        pending = Pending(id: id, start: start, afterward: afterward)
        return id
    }

    /// The launch's read came back: its start, if no caller took it over meanwhile.
    fileprivate func finish(_ id: UUID) -> Pending? {
        guard let current = pending, current.id == id else { return nil }
        pending = nil
        return current
    }

    /// For `bootstrapLibraryIfNeeded()`: the pending launch, which the caller finishes now. Its `afterward` runs after
    /// that, through `runAfterTakeOver()`.
    func takePending() -> LibraryBootstrapStart? {
        guard let current = pending else { return nil }
        pending = nil
        afterTakeOver = current.afterward
        // A link, a Shortcut or an answer needed the Library now: what it opens wins over a tap on the early pill (#6181).
        resumeTap = LaunchResumeTap()
        resumePreview = nil
        return current.start
    }

    func runAfterTakeOver() {
        guard let afterward = afterTakeOver else { return }
        afterTakeOver = nil
        afterward()
        resumeWaiters()
    }

    fileprivate func resumeWaiters() {
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

extension Gate1AppModel {
    /// The cold launch's Library bootstrap (#3752): the store's writes on the main thread, the Library read and the restored
    /// podcast's ledger read on a background thread, then the rest on the main thread. `afterward` runs once the Library is
    /// in (at once when there was nothing to open), before anyone waiting on `launchLibraryRead.settled()` goes on.
    func bootstrapLibraryAtLaunch(afterward: @escaping () -> Void) {
        guard !launchLibraryRead.isReading else { return } // a second appearance: the first one's `afterward` runs
        guard let start = startLibraryBootstrap() else {
            afterward()
            return
        }
        let id = launchLibraryRead.begin(start, afterward: afterward)
        objectWillChange.send() // the Library tab shows its loading line, not the empty state, while the read runs (#3752)
        let store = start.store, hidden = hiddenSenders.current
        let task = Task { @MainActor [weak self] in
            // The early pill's small read, first, so the pill can show before the Library (#6181).
            let preview = await Task.detached(priority: .userInitiated) { try? LaunchResumePreview.read(store: store) }.value
            if let self {
                self.launchLibraryRead.showResumePreview(preview, for: id)
                if preview != nil { self.objectWillChange.send() }
            }
            // Debug only: a Test Desk run holds the Library read so it can tap the early pill (#6181).
            if let delay = UITestingHooks.launchLibraryReadDelaySeconds {
                try? await Task.sleep(for: .seconds(delay))
            }
            // Read again, once, when the Library rows were published while the read ran (a link handed off, a refresh):
            // the launch then shows what they showed, not an older read.
            var snapshot: Swift.Result<LibraryReadSnapshot, Error>
            var attempt = 0, readIsCurrent = false
            repeat {
                attempt += 1
                let revision = self?.libraryPresentationRevision
                snapshot = await Task.detached(priority: .userInitiated) {
                    Swift.Result { try LibraryReadSnapshot.read(store: store, hiddenSenders: hidden) }
                }.value
                readIsCurrent = self?.libraryPresentationRevision == revision
            } while !readIsCurrent && attempt < 2
            // The restored podcast's ledger read, which the main thread would otherwise make as it restores the session.
            var protection: PodcastDownloadCoordinator.ActiveItemPrefetch.Ready?
            if let self, case .success(let data) = snapshot,
               let itemId = Self.restoredSessionItemId(in: data),
               let prefetch = self.podcastDownloadCoordinator?.activeItemPrefetch(for: itemId) {
                protection = await Task.detached(priority: .userInitiated) { prefetch.read() }.value
            }
            guard let self, let pending = self.launchLibraryRead.finish(id) else { return } // taken over meanwhile
            self.objectWillChange.send() // even an empty Library's read changes no row, and the loading line must go
            MainThreadOperationLabels.shared.scoped("launch.bootstrapLibrary") {
                self.finishLibraryBootstrap(pending.start, read: LaunchLibraryRead.Result(snapshot: snapshot, protection: protection))
            }
            // Rows were published during both reads: the launch's may be older than them, so publish a fresh read now.
            if !readIsCurrent { self.refreshLibraryRowsInBackground(mustPublish: true) }
            pending.afterward()
            self.launchLibraryRead.resumeWaiters()
        }
        launchLibraryRead.setTask(task)
    }

    /// The item whose session the launch restores, by the rule `finishLibraryBootstrap` uses: the first resumable session
    /// of an item still in the Library. Only a guess for the prefetch: `finishLibraryBootstrap` decides again, and a
    /// prefetch for another item is not used.
    nonisolated static func restoredSessionItemId(in data: LibraryReadSnapshot) -> String? {
        let live = Set(data.liveItems.map(\.id))
        return data.sessions.first { SessionContinuation.isResumableSession($0) && live.contains($0.itemId) }?.itemId
    }
}

/// What the listener tapped on the early pill (#6181).
struct LaunchResumeTap: Equatable {
    var play = false
    var open = false
    var isEmpty: Bool { !play && !open }
}

extension Gate1AppModel {
    /// The early pill shown while the Library loads (#6181), when no session is up yet.
    var launchResumePreview: LaunchResumePreview? {
        hasActiveSession ? nil : launchLibraryRead.shownResumePreview
    }

    /// Play on the early pill: resume once the Library is in. A second tap takes it back.
    func launchResumePlayTapped() {
        guard launchResumePreview != nil else { return }
        launchLibraryRead.noteResumeTap { $0.play.toggle() }
        objectWillChange.send()
        actOnLaunchResumeTapWhenSettled()
    }

    /// The early pill's title: Now Playing once the Library is in.
    func launchResumeOpenTapped() {
        guard launchResumePreview != nil else { return }
        launchLibraryRead.noteResumeTap { $0.open = true }
        objectWillChange.send()
        actOnLaunchResumeTapWhenSettled()
    }

    private func actOnLaunchResumeTapWhenSettled() {
        Task { @MainActor [weak self] in
            await self?.launchLibraryRead.settled()
            guard let self else { return }
            // Labelled so a hang here names the pill's tap rather than `operation: none` (#2255).
            self.hangTelemetry.labels.scoped("launchResumeTap") { self.actOnLaunchResumeTap() }
        }
    }

    /// Acts on the early pill's taps, only on the session it showed: if the launch restored another, or something else
    /// started meanwhile, they are dropped rather than play what the listener didn't pick.
    private func actOnLaunchResumeTap() {
        let (preview, tap) = launchLibraryRead.takeResumeTap()
        guard let preview, !tap.isEmpty else { return }
        // A session killed mid-Margin comes back with its unfinished written Margin (or a recording) over the tabs while
        // `screen` stays .home: playing or opening Now Playing underneath it would disturb the listener's Margin.
        guard !recordingNavigationIsLocked else {
            diagnostics["launchResumeTap"] = "dropped_margin_in_progress"
            return
        }
        // Only on the session it showed, and only where the launch left the listener (the Library tabs).
        guard screen == .home,
              preview.tapStillApplies(restoredSessionId: snapshot.sessionId, restoredItemId: snapshot.itemId) else {
            diagnostics["launchResumeTap"] = "dropped_other_session"
            return
        }
        diagnostics["launchResumeTap"] = tap.play ? (tap.open ? "play_open" : "play") : "open"
        if tap.play, !activePlaybackIsPlaying { playPauseTapped() }
        if tap.open { openPlayback() }
    }
}

