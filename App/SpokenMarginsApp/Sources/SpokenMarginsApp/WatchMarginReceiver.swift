import Foundation
import SessionKit
import SessionKitPersistence

#if canImport(WatchConnectivity)
@preconcurrency import WatchConnectivity
#endif

/// Takes in spoken Margins recorded on the Apple Watch and Marks from the Lock Screen, and files every one of them
/// somewhere the listener can see (#2487 slice 1a).
///
/// iOS deletes a received file when the delegate call returns, so each one is moved at once into a landing folder in
/// the app's own container, with its metadata beside it (`receive(fileAt:metadata:)`). A filing pass on
/// `LiveSessionFileWorker` then stores it in `WatchMarginInbox`, files it by `LiveSessionFiling` (the session whose
/// span holds it, a named session within 30 minutes of its end, else a quick session), and only then answers the Watch
/// with a `WatchMarginAnswer`. The Watch build before slice 1b ignores the answer. Nothing waits for a session any
/// more: the hidden inbox is gone, and what an earlier build left in it files on the first pass.
///
/// At launch (`activate`) it restores the running session from the store and tells the Watch about it
/// (`updateApplicationContext`), so the Watch shows "about 12:40" without the session screen being opened.
///
/// Slice 1b: the Watch's other messages (hello, start, end, resume, a Margin's details, withdraw) arrive on both lanes,
/// `sendMessage` with a reply and `transferUserInfo`. `handle(_:)` applies each on the worker, in order with the
/// filing passes, and the reply carries the phone's clock, the board and answers for what is already filed. Answers
/// always go on the sure lane as well.
@MainActor
final class WatchMarginReceiver: NSObject {
    static let shared = WatchMarginReceiver(files: .shared)

    let files: LiveSessionFileWorker
    /// The on-device transcription, replaceable in tests (which must not ask for speech recognition).
    var transcribe: @Sendable (String) async -> String? = { await LiveSessionSpokenMargins.transcribe(audioPath: $0, for: .watchMargin) }
    /// Waiting Lock Screen Marks by key. Each leaves the queue only once it is saved or refused (#7237).
    var waitingMarks: () -> [String: Date] = { LiveSessionMarkQueue.waiting() }
    var removeMarks: ([String]) -> Void = { LiveSessionMarkQueue.remove($0) }
    /// True while a pass that has yet to read the Marks is queued, so the 500 ms poll doesn't queue more behind it.
    private var markPassQueued = false
    /// Live-session Resume taps taken from their queue and not yet applied: the next filing of Marks applies them first, whichever pass
    /// it is, so a pass already under way can't file a Mark ahead of the Resume tapped before it.
    private var heldSessionTaps: [(sessionId: String, at: Date)] = []
    /// Waiting Resumes tapped on the Lock Screen card (#2883), removed as they are read.
    var drainResumes: () -> [(sessionId: String, at: Date)] = { LiveSessionResumeQueue.drain() }
    /// What was last sent to the Watch as the session state, kept for the launch check and tests.
    private(set) var lastPublishedContext: [String: Any]?
    /// The last board sent, kept for tests.
    private(set) var lastBoard: WatchBoard?
    /// The item the player has loaded, put on every board sent to the Watch (#3494).
    private(set) var nowPlaying: WatchNowPlaying?
    /// Runs a transport command from the Watch. Replaceable in tests, which have no player.
    var runTransport: (WatchTransport) -> Void = { PlayerRunController.runWatchTransport($0) }
    /// Plays the item a Watch Margin paused again, when it asks to (#6695); the argument names the lane. Replaceable in tests.
    var resumeAfterMargin: (WatchMarginTransfer, String) -> Void = { PlayerRunController.resumeAfterWatchMargin($0, lane: $1) }
    /// How long after a transport command the board goes out once more. Replaceable in tests.
    var transportSettle: Duration = .milliseconds(1_500)
    /// Answers handed to WatchConnectivity, newest last (at most 50), kept for tests and diagnostics.
    private(set) var sentAnswers: [WatchMarginAnswer] = []
    /// Passes run one after another, so each Margin is filed once.
    private var lastPass: Task<Void, Never>?
    /// The Library's store, for finishing a move of live Margins cut short (#4233); nil until the model has one.
    var movedMarginStore: () -> SQLiteSessionStore? = { PlayerRunController.store }
    /// True once this launch has finished any such move, which it does before its first filing pass with a store.
    private var reconciledMovedMargins = false
    private var resumeObserver: NSObjectProtocol?
    /// Called on the main actor whenever the Watch's pairing state changes: the session finished activating, or a
    /// Watch was paired, unpaired or got the app (#4563). Activation starts in `didFinishLaunching`
    /// (`SpokenMarginsApp.swift:35`), before any listener is set, so a caller sets this and then reads
    /// `currentPairingState()` once.
    var onPairingChange: ((WatchPairingState) -> Void)?

    /// Whether this device can have a paired Watch at all: false on an iPad, and where WatchConnectivity is missing.
    static var watchSupported: Bool {
        #if canImport(WatchConnectivity)
        return WCSession.isSupported()
        #else
        return false
        #endif
    }

    /// The Watch's pairing state right now. `.none` where WatchConnectivity is missing or unsupported.
    func currentPairingState() -> WatchPairingState {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else { return .none }
        return Self.pairingState(WCSession.default, activation: WCSession.default.activationState)
        #else
        return .none
        #endif
    }

    init(files: LiveSessionFileWorker) {
        self.files = files
    }

    /// Called at launch, so a transfer that woke the app in the background is delivered and the running session is
    /// restored and sent to the Watch.
    func activate() {
        #if canImport(WatchConnectivity)
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        #endif
        // A Resume tapped on the Lock Screen card is applied at once while the app is running (#2883); one tapped while
        // it was not waits in the queue, which the pass below reads.
        if resumeObserver == nil {
            resumeObserver = NotificationCenter.default.addObserver(forName: LiveSessionResumeQueue.requested, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { WatchMarginReceiver.shared.processInbox() }
            }
        }
        processInbox()
    }

    /// Files waiting Watch Margins and Lock Screen Marks, answers the Watch, transcribes what was filed and sends the
    /// running session's state to the Watch. Returns the pass, which runs after any pass already under way.
    @discardableResult
    func processInbox() -> Task<Void, Never> {
        let previous = lastPass
        let pass = Task { [weak self] in
            await previous?.value
            await self?.runPass()
        }
        lastPass = pass
        return pass
    }

    /// The player's loaded item changed in a way the Watch could not predict: sends the board again with it (#3494).
    func nowPlayingChanged(_ next: WatchNowPlaying?) {
        nowPlaying = next
        // Not queued behind a filing pass: that may be waiting for speech recognition, and the Watch is watching the time.
        let files = files
        Task { [weak self] in
            let board = await files.watchBoard()
            self?.publish(board: board)
        }
    }

    /// Sends the board once more shortly after a transport command, so the last word the Watch hears is the player's state
    /// after the command: a reply and a board can arrive in either order, and a command the player refused changes nothing
    /// that would send one. Without it the Watch could keep a wrong play state, and Record would then not pause, or Stop
    /// would start an item the listener had paused (#3494).
    private func republishAfterTransport() {
        let settle = transportSettle
        Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard let self else { return }
            self.nowPlayingChanged(self.nowPlaying)
        }
    }

    /// Files Lock Screen Marks now, if any are waiting. Cheap when none are.
    func fileWaitingMarks() {
        heldSessionTaps += drainResumes()
        guard !markPassQueued, !heldSessionTaps.isEmpty || !waitingMarks().isEmpty else { return }
        markPassQueued = true
        let previous = lastPass
        let pass = Task { [weak self] in
            await previous?.value
            if await self?.fileMarks() == true { self?.announceChange() }
        }
        lastPass = pass
    }

    /// Applies Resumes, then files the waiting Marks. Returns true when something changed.
    private func fileMarks() async -> Bool {
        markPassQueued = false
        return await LiveSessionMarkFiling.run(
            files: files,
            waiting: waitingMarks,
            remove: removeMarks,
            // A Resume tapped before a Mark opens the session the Mark belongs in.
            applyResumes: {
                let resumes = self.heldSessionTaps + self.drainResumes()
                self.heldSessionTaps = []
                return await self.apply(resumes)
            },
            playerRuns: { PlayerRunController.runs() },
            filesAttached: { PlayerRunController.filesAttached() },
            prepare: { await PlayerRunController.prepareForPlacement() },
            // A Mark has no recording, so a failed item write has nothing to report: it falls back to a quick session.
            placeOnItem: { PlayerRunController.fileOntoPlayerItem($0, onFailure: { _ in }) })
    }

    /// Applies Resumes the Lock Screen card noted, judged at the time of each tap. A Resume the rules refuse removes the
    /// card that offered it. Returns true when a session ran again.
    private func apply(_ requests: [(sessionId: String, at: Date)]) async -> Bool {
        guard !requests.isEmpty else { return false }
        let result = await files.applyResumes(requests.map { LiveSessionFileWorker.ResumeRequest(sessionId: $0.sessionId, at: $0.at) })
        for session in result.resumed {
            OutsideBookBridge.resumed(session)
            await LiveSessionActivities.showRunning(session)
        }
        for id in result.refused { await LiveSessionActivities.end(sessionId: id) }
        return !result.resumed.isEmpty
    }

    private func runPass() async {
        await transcribe(await fileWaiting().filed)
    }

    /// Files what is waiting and answers the Watch, without transcribing. Returns what was filed, for transcribing, and
    /// the answers it sent, so a fast-lane reply can carry them too (#6552).
    private func fileWaiting() async -> (filed: [LiveSessionFileWorker.FiledMargin], answers: [WatchMarginAnswer]) {
        if !reconciledMovedMargins, let store = movedMarginStore() {
            // Before the inbox is filed, so the Library row, the Watch and the screen never see a moved Margin twice.
            reconciledMovedMargins = await LiveMarginMoving.reconcileAtLaunch(store: store, files: files)
        }
        var changed = await fileMarks()
        let pass = await files.fileWatchInbox(playerRuns: PlayerRunController.runs(), filesAttached: PlayerRunController.filesAttached())
        changed = pass.changed || changed
        let placed = await placeOnPlayerItems(pass.placements)
        changed = placed.changed || changed
        let answers = pass.answers + placed.answers
        send(answers)
        publish(board: await files.watchBoard())
        if changed { announceChange() }
        if !(pass.filed + placed.filed).isEmpty { MarginWayTipController.shared.used(.watch) } // #6809
        return (pass.filed + placed.filed, answers)
    }

    /// Writes each Margin the filing rule put on the item our player was playing (#2542), and only then clears and answers
    /// the Watch's copy. One the item can't take is filed by the rest of the rule and answered with where it really went. One
    /// that can't be filed at all stays in the landing folder for the next pass, nothing lost; when that is for want of
    /// space, the Watch is told (#6551).
    private func placeOnPlayerItems(
        _ placements: [LiveSessionFileWorker.PlayerPlacement]
    ) async -> (changed: Bool, answers: [WatchMarginAnswer], filed: [LiveSessionFileWorker.FiledMargin]) {
        var result: (changed: Bool, answers: [WatchMarginAnswer], filed: [LiveSessionFileWorker.FiledMargin]) = (false, [], [])
        // A launch by the Watch's own transfer has no Library open yet: open it, or wait for the screen's, before writing
        // onto the item, rather than fall back to a quick session (#6522).
        if !placements.isEmpty { await PlayerRunController.prepareForPlacement() }
        for placement in placements {
            var itemError: (any Error)?
            if PlayerRunController.fileOntoPlayerItem(placement, onFailure: { itemError = $0 }) {
                result.changed = true
                if let answer = await files.completePlacement(placement) { result.answers.append(answer) }
                continue
            }
            let quick = await files.quickSessionAttempt(placement)
            if let session = quick.session {
                result.changed = true
                if let answer = await files.completePlacement(placement, in: session) { result.answers.append(answer) }
                if let audioPath = placement.audioPath {
                    result.filed.append(LiveSessionFileWorker.FiledMargin(marginId: placement.marginId, audioPath: audioPath))
                }
            } else if let answer = await files.refusePlacement(placement, errors: [itemError, quick.error].compactMap { $0 }) {
                result.answers.append(answer)
            }
        }
        return result
    }

    private func transcribe(_ filed: [LiveSessionFileWorker.FiledMargin]) async {
        for margin in filed {
            guard let text = await transcribe(margin.audioPath) else { continue }
            let id = margin.marginId
            await LiveSessionSpokenMargins.updateStored(in: files, marginId: id) { $0.setTranscript(text, forMarginId: id) }
        }
    }

    private func announceChange() {
        NotificationCenter.default.post(name: LiveSessionSpokenMargins.changedOnDisk, object: nil)
    }

    /// What `session(_:didReceive:)` does with a received file: moves it into the landing folder before iOS deletes it.
    /// Returns false when it isn't a Watch Margin or couldn't be moved; a move that failed for want of space is answered
    /// with a refusal (#6551).
    nonisolated func receive(fileAt url: URL, metadata: [String: Any]?) -> Bool {
        guard let transfer = WatchMarginTransfer(metadata: metadata) else { return false }
        do {
            try files.storeIncoming(fileAt: url, transfer: transfer)
        } catch {
            Task { @MainActor in self.refuseUnlanded(transfer, error: error) }
            return false
        }
        return true
    }

    /// Tells the Watch a Margin couldn't be kept, after any filing pass under way, when the reason is one it can act on.
    @discardableResult
    func refuseUnlanded(_ transfer: WatchMarginTransfer, error: any Error) -> Task<Void, Never> {
        let previous = lastPass
        let files = files
        let pass = Task { [weak self] in
            await previous?.value
            if let answer = await files.refuseUnlanded(transfer, error: error) { self?.send([answer]) }
        }
        lastPass = pass
        return pass
    }

    /// Applies a message from the Watch, after any filing pass under way, and returns the reply. Waiting Margins are
    /// filed first, so one whose file has just landed is answered as filed; transcribing them waits until the reply
    /// is out, so the fast lane answers in a second, not after speech recognition.
    @discardableResult
    func handle(_ envelope: WatchEnvelope, fastLane: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) -> Task<WatchPhoneReply, Never> {
        // A transport command runs at once, before any filing pass under way: a pause that waits is a pause that is late (#3494).
        // The sure lane repeats every message and may deliver a late copy, so only the fast lane runs one (#3494).
        if fastLane, let transport = envelope.transportToRun(now: now()) {
            runTransport(transport)
            republishAfterTransport()
        }
        // Done on the Watch plays the paused item again on the first news of the Margin, also at once (#6695).
        if case .marginDetails(let margin) = envelope.message, margin.resumesItemId != nil {
            resumeAfterMargin(margin, fastLane ? "details" : "details_sure")
            republishAfterTransport()
        }
        // The Watch's own record (#3506) goes to a file for the Diagnostics export; it is small and not a session change.
        if case .diagnostics(let report) = envelope.message, let file = WatchDiagnosticsStore.defaultFileURL {
            // A small file write, off the main thread; an older copy arriving late never replaces a newer one.
            Task.detached(priority: .utility) { WatchDiagnosticsStore.save(report, to: file) }
        }
        let previous = lastPass
        let files = files
        let work = Task { [weak self] () -> (WatchPhoneReply, [LiveSessionFileWorker.FiledMargin]) in
            await previous?.value
            // Deleted on the Watch: a copy the phone landed and couldn't file goes before the pass could file it (#6551).
            if case .withdraw(let id) = envelope.message { await files.dropLandedWatchMargin(id: id) }
            let waiting: (filed: [LiveSessionFileWorker.FiledMargin], answers: [WatchMarginAnswer]) =
                await self?.fileWaiting() ?? (filed: [], answers: [])
            let filed = waiting.filed
            // A Margin deleted on the Watch may already be on the item it was playing (#2542). One the phone filed there
            // and answered stays: the Watch only showed it as still waiting, so Delete lets go of the Watch's copy (#6521).
            if case .withdraw(let id) = envelope.message, !(await files.keepsOnItem(watchMarginId: id)) {
                await PlayerRunController.withdrawWatchMargin(id: id)
            }
            var reply = await files.applyWatch(envelope, now: now())
            guard let self else { return (reply, filed) }
            reply.board = reply.board.with(nowPlaying: self.nowPlaying)
            self.send(reply.answers)
            // The pass's own answers (an episode placement's "filed", with its place) ride the fast lane too; they
            // already went on the sure lane in `fileWaiting` (#6552).
            reply = reply.adding(waiting.answers)
            self.publish(board: reply.board)
            // A reminder set for "it's still going" must not arrive for a session the Watch has ended (#2709).
            if case .sessionEnd = envelope.message { LiveSessionStillGoingReminder.cancel() }
            switch envelope.message {
            case .sessionStart, .sessionEnd, .sessionResume, .withdraw, .mark, .sessionClock:
                self.announceChange()
                LiveSessionBoard.shared.refresh()
            case .hello, .marginDetails, .transport, .diagnostics:
                break // a transport command was run on arrival, above (#3494)
            }
            return (reply, filed)
        }
        lastPass = Task { [weak self] in
            let (_, filed) = await work.value
            await self?.transcribe(filed)
        }
        return Task { await work.value.0 }
    }

    /// The session state the Watch is sent: the board, plus the running session's start and title under the keys the
    /// Watch build before slice 1b reads.
    static func context(for board: WatchBoard) -> [String: Any] {
        var context: [String: Any] = [:]
        if let data = board.encoded { context[WatchContract.boardKey] = data }
        guard let session = board.running else { return context }
        context[WatchLiveSessionContext.startedAt] = session.startedAt.timeIntervalSince1970
        context[WatchLiveSessionContext.title] = session.title
        context[WatchLiveSessionContext.id] = session.id
        context[WatchLiveSessionContext.kind] = session.kind.rawValue
        if let start = session.startPositionMs { context[WatchLiveSessionContext.startPositionMs] = start }
        return context
    }

    /// Sends the phone's view of the session to the Watch.
    func publish(board: WatchBoard) {
        let board = board.with(nowPlaying: nowPlaying)
        let context = Self.context(for: board)
        lastBoard = board
        lastPublishedContext = context
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled else { return }
        try? WCSession.default.updateApplicationContext(context)
        #endif
    }

    /// Answers each Margin on the sure lane, which queues while the Watch is away.
    private func send(_ answers: [WatchMarginAnswer]) {
        guard !answers.isEmpty else { return }
        sentAnswers = Array((sentAnswers + answers).suffix(50))
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled else { return }
        for answer in answers {
            let info = answer.userInfo
            if !info.isEmpty { WCSession.default.transferUserInfo(info) }
        }
        #endif
    }
}

/// The application-context keys the phone sends the Watch. The Watch app's `WatchLiveSessionContext` must match;
/// the Watch build before slice 1b reads only the first three.
enum WatchLiveSessionContext {
    static let startedAt = "liveSessionStartedAt"
    static let startPositionMs = "liveSessionStartPositionMs"
    static let title = "liveSessionTitle"
    static let id = "liveSessionId"
    static let kind = "liveSessionKind"
}

#if canImport(WatchConnectivity)
/// WatchConnectivity's reply block, carried across to the main actor.
private struct ReplyHandler: @unchecked Sendable {
    let send: ([String: Any]) -> Void
}

extension WatchMarginReceiver: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let pairing = Self.pairingState(session, activation: activationState)
        Task { @MainActor in
            self.onPairingChange?(pairing)
            self.processInbox()
        }
    }

    /// The Watch was paired or unpaired, or its Spoken Margins app was installed or removed (#4563).
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let pairing = Self.pairingState(session, activation: session.activationState)
        Task { @MainActor in self.onPairingChange?(pairing) }
    }

    /// Builds the pairing state from the session's own flags, on whichever queue the callback runs.
    nonisolated static func pairingState(_ session: WCSession, activation: WCSessionActivationState) -> WatchPairingState {
        WatchPairingState(
            supported: WCSession.isSupported(),
            activated: activation == .activated,
            paired: session.isPaired,
            appInstalled: session.isWatchAppInstalled)
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // after switching watches
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard receive(fileAt: file.fileURL, metadata: file.metadata) else { return }
        // The sure lane's copy of Done (#6695): the file can reach a locked phone when the fast lane's details could not.
        let margin = WatchMarginTransfer(metadata: file.metadata)
        Task { @MainActor in
            if let margin, margin.resumesItemId != nil {
                self.resumeAfterMargin(margin, "file")
                self.republishAfterTransport()
            }
            if let margin { await self.files.watchMarginArrived(captureId: margin.captureId) }
            self.processInbox()
        }
    }

    /// The sure lane: answers go back on it too.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let envelope = WatchEnvelope(dictionary: userInfo) else { return }
        Task { @MainActor in self.handle(envelope, fastLane: false) }
    }

    /// The fast lane: the reply carries the phone's clock, the board and any answers.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let envelope = WatchEnvelope(dictionary: message) else {
            replyHandler([:])
            return
        }
        let reply = ReplyHandler(send: replyHandler)
        Task { @MainActor in
            let answer = await self.handle(envelope).value
            reply.send(answer.dictionary)
        }
    }
}
#endif
