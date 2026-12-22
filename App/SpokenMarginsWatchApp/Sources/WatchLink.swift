import Foundation
import WatchConnectivity
import WatchKit

/// The Watch's side of the contract with the phone (#2487 slice 1b; DESIGN section 4). It owns the WatchConnectivity
/// session from app launch (`WatchAppDelegate`), not from the first screen, so a background wake still hears the
/// phone's answer. The decisions are made by `WatchMarginLedger` and `WatchSessionModel` (WatchContractState.swift,
/// host-tested in SessionKit); this wraps them with the two lanes, the recordings on disk and a state file.
///
/// - A recording is kept until the phone answers "filed" for its id and bytes; then, and only then, it is deleted.
/// - Every message goes on the sure lane (`transferUserInfo`, `transferFile`); while the app is in front and the phone
///   is reachable it also goes on the fast lane (`sendMessage`), whose reply measures the clock.
/// - "Hello" on opening lists what the Watch holds; the reply answers what the phone already filed, and the rest is
///   sent again at once.
@MainActor
final class WatchLink: NSObject, ObservableObject {
    static let shared = WatchLink()

    @Published private(set) var ledger = WatchMarginLedger()
    @Published private(set) var model = WatchSessionModel()
    @Published private(set) var isReachable = false
    /// The Margin recorded last, whose state shows under Record.
    @Published private(set) var lastMarginId: String?
    /// The Mark tapped last, whose state trails the Mark row while it is news (#6527). Never `lastMarginId`, so the line
    /// above the buttons and the status slot keep speaking of spoken Margins.
    @Published private(set) var lastMarkId: String?
    /// The last "Your place" set on this Watch, for the row's trailing value, while that session runs (#6527).
    @Published private(set) var lastPlace: (sessionId: String, value: WatchPlaceValue)?
    /// The free bytes on the Watch's volume, last read (#6527 item 1). Nil until read, or when it can't be read.
    @Published private(set) var freeBytes: Int64?
    private var freeBytesReadAt: Date?

    private var seq = 0
    /// Messages made before WatchConnectivity finished activating, sent as soon as it has.
    private var beforeActivation: [WatchEnvelope] = []
    private var activated = false
    private var retryLoop: Task<Void, Never>?
    private var contentPendingObservation: NSKeyValueObservation?
    private var pendingRefreshTasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    private let files = WatchLinkFiles()

    /// The saved state is read off the main thread at launch. Until it is in, every change waits, so nothing is
    /// decided on an empty ledger and then overwritten.
    private var isLoaded = false
    private var waitingForLoad: [@MainActor () -> Void] = []
    /// WatchConnectivity finished activating (or failed to) and the phone's last application context was applied.
    private var activationApplied = false
    /// When the phone last answered a hello with a fresh board, by the Watch's clock.
    private var lastHelloReplyAt: Date?
    /// When the Watch last asked a reachable phone whether its old "playing" board still holds (#6523), by the Watch's clock.
    private var lastBoardAskAt: Date?
    /// True for a debug launch on sample data (`WatchDebugScreen`): nothing is read from or written to disk, and nothing
    /// is sent. Always false in a release build.
    private var isDebugSample = false

    private override init() {
        super.init()
        #if DEBUG
        // A debug launch with sample data (`WatchDebugScreen`) never reads, writes or sends the real state.
        if WatchDebugScreen.requested != nil {
            isDebugSample = true
            isLoaded = true
            return
        }
        #endif
        Task { [files] in
            let read = await files.loadState()
            if let saved = read?.state {
                ledger = saved.ledger
                model = saved.model
                seq = saved.seq
            }
            if let read, !read.lost.isEmpty {
                WatchDiagnostics.failed(read.keptAside == nil ? "stateUnreadable" : "stateUnreadableKeptAside")
            }
            isLoaded = true
            let waiting = waitingForLoad
            waitingForLoad = []
            for body in waiting { body() }
        }
    }

    private func whenLoaded(_ body: @escaping @MainActor () -> Void) {
        if isLoaded { body() } else { waitingForLoad.append(body) }
    }

    // MARK: Launch and opening

    /// Called at launch, foreground or background. Safe to call again.
    func activate() {
        whenLoaded { self.activateNow() }
    }

    private func activateNow() {
        guard !activated, !isDebugSample, WCSession.isSupported() else { return }
        activated = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
        // KVO calls this on whatever queue changed the value, which for WatchConnectivity is its own. Without @Sendable the
        // closure takes on this class's main-actor isolation and Swift's check at its top stops the app (#2964, #6524).
        contentPendingObservation = session.observe(\.hasContentPending, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.completeRefreshTasksIfDone() }
        }
        Task { await adoptOrphans() }
    }

    /// The app came to the front: say hello, send what is due, and keep retrying while it stays open.
    func appBecameActive() {
        activate()
        whenLoaded { self.becameActiveNow() }
    }

    private func becameActiveNow() {
        readFreeSpace(force: true)
        guard !isDebugSample else { return }
        sayHello()
        sendDiagnosticsIfDue()
        sendDue()
        retryLoop?.cancel()
        retryLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                self?.sendDue()
                self?.recheckPlayingBoardIfDue()
                self?.readFreeSpace() // at most every `WatchStorage.rereadAfter` (#6527)
            }
        }
    }

    func appWentToBackground() {
        retryLoop?.cancel()
        retryLoop = nil
    }

    /// A WatchConnectivity background wake: finished once the delivered content has been handled.
    func keep(_ task: WKWatchConnectivityRefreshBackgroundTask) {
        activate()
        pendingRefreshTasks.append(task)
        completeRefreshTasksIfDone()
    }

    private func completeRefreshTasksIfDone() {
        guard WCSession.default.activationState == .activated, !WCSession.default.hasContentPending else { return }
        let tasks = pendingRefreshTasks
        pendingRefreshTasks = []
        Task {
            await files.waitForWrites() // the answers it brought are saved before the app is suspended
            for task in tasks { task.setTaskCompletedWithSnapshot(false) }
        }
    }

    // MARK: Sessions

    func home(now: Date) -> WatchSessionModel.Home {
        model.home(now: now, phoneReachable: isReachable)
    }

    /// The item the phone is playing, when the board names one (#3494).
    func nowPlaying(now: Date) -> WatchNowPlaying? {
        model.nowPlaying(now: now, phoneReachable: isReachable)
    }

    /// The item Record aims a Margin at and pauses (#6523). With the phone in reach and a "playing" board too old to
    /// trust, asks the phone first and waits up to `WatchContract.playingBoardRecheckWait` for its answer; a phone app
    /// that crashed or was ended is woken by the question and answers with what it has now. No answer in time leaves the
    /// old board as unknown, so the Margin is not aimed by a clock that may have run on from a dead phone.
    func nowPlayingForRecord() async -> WatchNowPlaying? {
        if model.playingBoardNeedsRecheck(now: Date(), phoneReachable: isReachable) {
            let asked = Date()
            // No question went out (WatchConnectivity not ready, or the phone just left reach): nothing to wait for.
            if askForBoard(now: asked) {
                let deadline = asked.addingTimeInterval(WatchContract.playingBoardRecheckWait)
                // The phone's answer brings a board made just now, or one that names no playing item: either ends the wait.
                while Date() < deadline, !Task.isCancelled, model.playingBoardNeedsRecheck(now: Date(), phoneReachable: isReachable) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        return model.nowPlayingForRecord(now: Date(), phoneReachable: isReachable)
    }

    /// Returns once the Watch knows what the phone is doing, so a cold launch from the watch face never picks a target
    /// from an empty board (#5621). At once on a warm start. On a cold one, once the saved state is loaded and activation
    /// has applied the phone's last context, plus the answer to the opening hello when the phone is in reach. At once when
    /// WatchConnectivity is unsupported or failed, and never later than `ceiling` seconds.
    func whenReady(ceiling: TimeInterval) async {
        let asked = Date()
        if isLoaded, activationApplied || !WCSession.isSupported() { return } // a warm start
        let deadline = asked.addingTimeInterval(ceiling)
        var saidHello = false
        while Date() < deadline {
            if isLoaded, !WCSession.isSupported() { return }
            if isLoaded, activationApplied {
                let session = WCSession.default
                if session.activationState != .activated || !isReachable { return }
                if let reply = lastHelloReplyAt, reply >= asked { return }
                // Activation may have finished before the app was in front, when no hello went out: ask for a board once.
                if !saidHello {
                    saidHello = true
                    sayHello()
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func phoneTime(of watchTime: Date) -> Date {
        model.phoneTime(of: watchTime)
    }

    /// Play, pause or skip the phone's item. The fast lane only: a command that waited on the sure lane would arrive
    /// late and surprise the listener, so with the phone out of reach nothing is sent and nothing flips (#3494).
    /// True when it was sent.
    @discardableResult
    func sendTransport(_ transport: WatchTransport) -> Bool {
        guard isLoaded, isReachable, WCSession.isSupported(), WCSession.default.activationState == .activated else { return false }
        model.noteTransport(transport, now: Date())
        saveState()
        sendFast(.transport(transport))
        return true
    }

    func startSession(kind: WatchSessionKind) {
        whenLoaded { self.startSessionNow(kind: kind) }
    }

    private func startSessionNow(kind: WatchSessionKind) {
        let info = model.start(kind: kind, id: "live-\(UUID().uuidString.lowercased())", now: Date())
        saveState()
        send(.sessionStart(info))
    }

    /// Ends the session. `stoppedAt` is when the listener said it stopped, if earlier than now (#2709).
    func endSession(stoppedAt: Date? = nil) {
        whenLoaded { self.endSessionNow(stoppedAt: stoppedAt) }
    }

    private func endSessionNow(stoppedAt: Date?) {
        guard let ended = model.end(now: Date(), stoppedAt: stoppedAt) else { return }
        saveState()
        send(.sessionEnd(id: ended.id, endedAt: ended.endedAt, stoppedAt: ended.stoppedAt))
    }

    func resumeSession() {
        whenLoaded { self.resumeSessionNow() }
    }

    private func resumeSessionNow() {
        guard let id = model.resume(now: Date()) else { return }
        saveState()
        send(.sessionResume(id: id))
    }

    // MARK: Margins

    /// A finished recording, closed on disk: it is held until the phone files it.
    /// `resumesItemId` asks the phone to play that item again (#6695): set on Done when this recording paused it.
    func record(
        _ finished: WatchMarginCapture.Finished, id: String, wallStart: Date, itemTarget: WatchItemTarget? = nil, resumesItemId: String? = nil
    ) {
        whenLoaded { self.recordNow(finished, id: id, wallStart: wallStart, itemTarget: itemTarget, resumesItemId: resumesItemId) }
    }

    private func recordNow(
        _ finished: WatchMarginCapture.Finished, id: String, wallStart: Date, itemTarget: WatchItemTarget?, resumesItemId: String?
    ) {
        let transfer = WatchMarginTransfer(
            id: id, wallStart: wallStart, durationMs: WatchContract.milliseconds(seconds: finished.duration),
            sessionId: model.sessionIdForMargin(now: wallStart),
            clock: model.clock.flatMap { $0.isFresh(at: wallStart) ? $0 : nil },
            sha256: finished.sha256, itemTarget: itemTarget, resumesItemId: resumesItemId
        )
        ledger.record(transfer, fileName: finished.url.lastPathComponent, now: Date())
        lastMarginId = id
        saveState()
        sendDue()
    }

    /// A Mark: this moment, with no words, in the running session (#6527 item 3). Held and sent like a Margin, as a
    /// message rather than a file. The wrist tap is the screen's.
    func mark() {
        whenLoaded { self.markNow() }
    }

    private func markNow() {
        let now = Date()
        guard let sessionId = model.sessionIdForMargin(now: now) else { return } // the row shows only while a session runs
        let transfer = WatchMarginTransfer(
            id: "mark-\(UUID().uuidString.lowercased())", wallStart: now, durationMs: 0, sessionId: sessionId,
            clock: model.clock.flatMap { $0.isFresh(at: now) ? $0 : nil }
        )
        ledger.recordMark(transfer, now: now)
        lastMarkId = transfer.id
        saveState()
        sendDue()
    }

    /// "Your place" (#6527 item 4): the running session's source was at `clockMs` at `at`, the first crown turn (or when
    /// the screen opened). The Watch's own copy changes at once; the phone sets the session's clock as its Set does.
    func setClock(clockMs: Int, at: Date) {
        whenLoaded { self.setClockNow(clockMs: clockMs, at: at) }
    }

    private func setClockNow(clockMs: Int, at: Date) {
        guard let id = model.setClock(clockMs: clockMs, at: at, now: Date()) else { return }
        lastPlace = (id, WatchPlaceValue(ms: clockMs))
        saveState()
        send(.sessionClock(id: id, at: at, clockMs: clockMs))
    }

    /// The last place set for the session running now, for the row's trailing value.
    func lastPlaceValue(sessionId: String) -> WatchPlaceValue? {
        lastPlace?.sessionId == sessionId ? lastPlace?.value : nil
    }

    /// Reads the free space on the Watch's volume (#6527 item 1): at activation and after each Stop (`force`), and from
    /// Home's once-a-second redraw at most every `WatchStorage.rereadAfter`. Read off the main thread.
    func readFreeSpace(force: Bool = false) {
        let now = Date()
        if !force, let last = freeBytesReadAt, now.timeIntervalSince(last) < WatchStorage.rereadAfter { return }
        freeBytesReadAt = now
        #if DEBUG
        if isDebugSample { return } // the sample's own value stays
        #endif
        Task { [files] in
            let free = await files.freeBytes()
            self.freeBytes = free
        }
    }

    /// The free space read now, for Record's check before it starts.
    func freeBytesNow() async -> Int64? {
        #if DEBUG
        if isDebugSample { return freeBytes }
        #endif
        let free = await files.freeBytes()
        freeBytes = free
        freeBytesReadAt = Date()
        return free
    }

    func retry(_ id: String) {
        guard isLoaded else { return }
        ledger.retry(id)
        saveState()
        sendDue()
    }

    func delete(_ id: String) {
        guard isLoaded else { return }
        for transfer in WCSession.default.outstandingFileTransfers where transfer.file.metadata?[WatchMarginTransfer.Key.id] as? String == id {
            transfer.cancel()
        }
        guard let removed = ledger.remove(id) else { return }
        saveState()
        // A Mark has no recording: never a removal by its name (#6527).
        if let fileName = removed.recordingFileName { files.removeRecording(named: fileName) }
        send(.withdraw(id: id))
    }

    /// Hands every due Margin to WatchConnectivity: the file on the sure lane, its details on the fast lane.
    func sendDue() {
        guard isLoaded, WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        let inFlight = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?[WatchMarginTransfer.Key.id] as? String })
        let now = Date()
        guard let directory = WatchLinkFiles.recordingsDirectory() else { return }
        var sent = false
        // Which due Margins still have their recording on disk is decided in SessionKit, where a host test runs it (#6526).
        for (id, url) in WatchRecordingFolder.sendable(ledger.due(now: now, inFlight: inFlight), in: ledger, directory: directory) {
            guard let transfer = ledger.markSent(id, now: now) else { continue }
            session.transferFile(url, metadata: transfer.metadata)
            sendFast(.marginDetails(transfer))
            sent = true
        }
        // A Mark goes as a message on both lanes, never as a file (#6527).
        for id in ledger.dueMarks(now: now) {
            guard let transfer = ledger.markSent(id, now: now) else { continue }
            send(.mark(transfer))
            sent = true
        }
        if sent { saveState() }
    }

    // MARK: The lanes

    private func envelope(_ message: WatchMessage) -> WatchEnvelope {
        seq += 1
        return WatchEnvelope(seq: seq, sentAt: Date(), clock: model.clock, message: message)
    }

    /// The sure lane always; the fast lane as well when the phone is reachable.
    private func send(_ message: WatchMessage) {
        guard WCSession.isSupported() else { return }
        let wrapped = envelope(message)
        guard WCSession.default.activationState == .activated else {
            beforeActivation.append(wrapped)
            return
        }
        WCSession.default.transferUserInfo(wrapped.dictionary)
        sendFast(wrapped)
    }

    private func sendFast(_ message: WatchMessage) {
        sendFast(envelope(message))
    }

    private func sendFast(_ wrapped: WatchEnvelope, afterHello holding: [String]? = nil) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        let sentAt = wrapped.sentAt
        let isTransport = if case .transport = wrapped.message { true } else { false }
        // WatchConnectivity calls these on its own background queue. Without @Sendable the closure takes on this class's
        // main-actor isolation, and Swift's check at its top stops the app whenever the phone answers (#2964).
        WCSession.default.sendMessage(wrapped.dictionary, replyHandler: { @Sendable [weak self] dictionary in
            let receivedAt = Date()
            guard let reply = WatchPhoneReply(dictionary: dictionary) else { return }
            Task { @MainActor in self?.apply(reply, sentAt: sentAt, receivedAt: receivedAt, helloHolding: holding, isTransport: isTransport) }
        }, errorHandler: { @Sendable [weak self] _ in
            // A command that never arrived leaves the button drawn wrong and sends no board, so ask the phone what is true.
            guard isTransport else { return }
            Task { @MainActor in self?.sayHello() }
        })
    }

    /// The Watch's own record of launches and failures (#3506), whenever it holds something the phone hasn't seen.
    /// Sent on the sure lane and the fast lane like every message; the phone keeps only the latest.
    private func sendDiagnosticsIfDue() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        Task { [weak self] in
            // The file is read off the main thread; two calls close together may both send, and the phone keeps the latest.
            guard let report = await WatchDiagnostics.reportIfDue() else { return }
            self?.sendDiagnostics(report)
        }
    }

    private func sendDiagnostics(_ report: WatchDiagnosticsReport) {
        send(.diagnostics(report))
        WatchDiagnostics.didSend(report)
    }

    /// While the Watch app is in front, asks a reachable phone about an old "playing" board at most once per
    /// `WatchContract.playingBoardRecheckAfter`, so Home stops offering "On this episode" from a phone app that has since
    /// ended (#6523). The question wakes such an app, and its answer is the board it has now.
    private func recheckPlayingBoardIfDue() {
        let now = Date()
        guard model.playingBoardNeedsRecheck(now: now, phoneReachable: isReachable, lastAskedAt: lastBoardAskAt) else { return }
        askForBoard(now: now)
    }

    /// A hello holding nothing, on the fast lane only: the phone answers it with its board and nothing else. It names no
    /// held Margins and its reply skips the after-hello ledger step, so asking every 30 s never sends a Margin again; and it
    /// stays off the sure lane, which would queue a copy for every question asked while the phone stays silent. False
    /// when nothing was sent.
    @discardableResult
    private func askForBoard(now: Date) -> Bool {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            return false
        }
        lastBoardAskAt = now
        sendFast(envelope(.hello(holding: [])))
        return true
    }

    private func sayHello() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let holding = ledger.holdingIds
        let wrapped = envelope(.hello(holding: holding))
        WCSession.default.transferUserInfo(wrapped.dictionary)
        sendFast(wrapped, afterHello: holding)
    }

    // MARK: What the phone says

    private func apply(_ reply: WatchPhoneReply, sentAt: Date, receivedAt: Date, helloHolding: [String]?, isTransport: Bool) {
        if let stamp = WatchClockStamp.measure(sentAt: sentAt, phoneTime: reply.phoneTime, receivedAt: receivedAt) {
            model.clock = stamp
        }
        model.apply(reply.board, receivedAt: receivedAt, keepingNowPlaying: isTransport)
        for answer in reply.answers { apply(answer) }
        if let helloHolding {
            lastHelloReplyAt = receivedAt
            let answered = Set(reply.answers.map(\.receipt.captureId))
            let inFlight = Set(WCSession.default.outstandingFileTransfers.compactMap { $0.file.metadata?[WatchMarginTransfer.Key.id] as? String })
            ledger.unansweredAfterHello(answered: answered.intersection(helloHolding), inFlight: inFlight)
            sendDue()
        }
        saveState()
    }

    fileprivate func apply(_ answer: WatchMarginAnswer) {
        let refused = ledger.refusedIds
        let effect = ledger.apply(answer, now: Date())
        tapIfNewlyRefused(since: refused)
        // The ledger that no longer holds it is written before its recording goes, on the same serial queue: an app
        // ended between the two leaves a spare file, never a held Margin with no recording, which no send and no
        // hello could clear (#6521).
        saveState()
        switch effect {
        case .filed(let fileName):
            // No haptic: the listener is looking at the Watch after Stop, and the line above the buttons says it (#6552).
            files.removeRecording(named: fileName)
        case .filedMark, .willResend, .rejected, .ignored:
            break // a Mark has no recording to remove (#6527)
        }
    }

    fileprivate func apply(board: WatchBoard) {
        model.apply(board, receivedAt: Date())
        saveState()
    }

    /// One wrist tap when a Margin has just been refused and the app is in front; none for good news (#6551).
    private func tapIfNewlyRefused(since before: Set<String>) {
        guard !ledger.refusedIds.subtracting(before).isEmpty, WKApplication.shared().applicationState == .active else { return }
        WKInterfaceDevice.current().play(.failure)
    }

    fileprivate func transferFailed(id: String, error: String, code: String, phoneFull: Bool) {
        WatchDiagnostics.recorder.update { $0.failed("transferFailed", detail: code, at: Date()) }
        let refused = ledger.refusedIds
        ledger.transferFailed(id, error: error, phoneFull: phoneFull)
        tapIfNewlyRefused(since: refused)
        saveState()
    }

    fileprivate func reachabilityChanged(_ reachable: Bool) {
        isReachable = reachable
        if reachable, WKApplication.shared().applicationState == .active {
            sayHello()
            sendDue()
        }
    }

    #if DEBUG
    /// True on a debug launch with sample data: the recorder records nothing real then.
    var isSampleLaunch: Bool { isDebugSample }

    /// A debug launch's sample state (`WatchDebugScreen`): shown, never saved or sent.
    func installSample(
        ledger: WatchMarginLedger, model: WatchSessionModel, lastMarginId: String?, lastMarkId: String?,
        lastPlace: (sessionId: String, value: WatchPlaceValue)?, freeBytes: Int64?
    ) {
        guard isDebugSample else { return }
        self.ledger = ledger
        self.model = model
        self.lastMarginId = lastMarginId
        self.lastMarkId = lastMarkId
        self.lastPlace = lastPlace
        self.freeBytes = freeBytes
        freeBytesReadAt = Date()
    }
    #endif

    // MARK: Disk

    private func saveState() {
        if isDebugSample { return }
        files.save(WatchLinkState(ledger: ledger, model: model, seq: seq))
    }

    /// Recordings the first Watch build left behind after a failed transfer: it kept them but never sent them again.
    private func adoptOrphans() async {
        let known = ledger.recordingFileNames // a Mark names no recording (#6527)
        let orphans = await files.orphanRecordings(excluding: known)
        guard !orphans.isEmpty else { return }
        // Filed or deleted, and the app ended before its recording went (#6521): a spare file, not a Margin to send again.
        let spare = WatchRecordingFolder.spare(orphans, in: ledger)
        // Host-tested in SessionKit (#6526).
        WatchRecordingFolder.adopt(orphans, into: &ledger, now: Date())
        saveState()
        for name in spare { files.removeRecording(named: name) }
        sendDue()
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let board = WatchBoard(context: session.receivedApplicationContext)
        let reachable = session.isReachable
        if let error { WatchDiagnostics.failed("activationFailed", error: error) }
        Task { @MainActor in
            if let board { self.apply(board: board) }
            self.isReachable = reachable
            self.activationApplied = true
            let waiting = self.beforeActivation
            self.beforeActivation = []
            for wrapped in waiting {
                WCSession.default.transferUserInfo(wrapped.dictionary)
                self.sendFast(wrapped)
            }
            if WKApplication.shared().applicationState == .active {
                self.sayHello()
            }
            self.sendDiagnosticsIfDue() // a launch that dies later in the front still gets its record out
            self.sendDue()
            self.completeRefreshTasksIfDone()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.reachabilityChanged(reachable) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let board = WatchBoard(context: applicationContext) else { return }
        Task { @MainActor in self.apply(board: board) }
    }

    /// The phone's answers on the sure lane.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let answer = WatchMarginAnswer(userInfo: userInfo) else { return }
        Task { @MainActor in self.apply(answer) }
    }

    /// A finished transfer is not an answer: the recording stays until the phone says "filed" (#2531). A failed one
    /// goes back to "saved" and is sent again.
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard let error, let id = fileTransfer.file.metadata?[WatchMarginTransfer.Key.id] as? String else { return }
        let words = ListenerErrorText.message(for: error)
        let code = WatchDiagnosticsLog.errorCode(error)
        let phoneFull = (error as? WCError)?.code == .insufficientSpace
        Task { @MainActor in self.transferFailed(id: id, error: words, code: code, phoneFull: phoneFull) }
    }
}

/// The Watch's files: recordings, and the state file, written off the main thread on one serial queue, so writes land
/// in the order they were made.
final class WatchLinkFiles: @unchecked Sendable {
    typealias Orphan = WatchRecordingFolder.Orphan

    private let queue = DispatchQueue(label: "com.spokenmargins.watch.files", qos: .utility)

    static func recordingsDirectory() -> URL? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let directory = support.appending(path: "WatchMargins", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func recordingURL(named name: String) -> URL? {
        recordingsDirectory()?.appending(path: name)
    }

    private static func stateURL() -> URL? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        return support.appending(path: "WatchLinkState.json")
    }

    /// Read once at launch, on the files queue: a few kilobytes. What doesn't read is left out part by part, and the
    /// file is kept aside first, so the next save never writes over a ledger this build couldn't read (#6549).
    func loadState() async -> WatchLinkStateFile.Read? {
        await withCheckedContinuation { (done: CheckedContinuation<WatchLinkStateFile.Read?, Never>) in
            queue.async {
                guard let url = Self.stateURL() else {
                    done.resume(returning: nil)
                    return
                }
                done.resume(returning: WatchLinkStateFile.read(url))
            }
        }
    }

    func save(_ state: WatchLinkState) {
        queue.async {
            guard let url = Self.stateURL(), let data = try? WatchContractCoding.encoder.encode(state) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Returns once every write made before it has landed.
    func waitForWrites() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { done.resume() } }
    }

    func removeRecording(named name: String) {
        // Never an empty name or a folder: "" resolves to the recordings folder itself (#6527).
        guard WatchRecordingFolder.isRecordingName(name) else { return }
        queue.async {
            guard let url = Self.recordingURL(named: name) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The volume's available capacity, in bytes (#6527). `volumeAvailableCapacityForImportantUsage` is not available on
    /// watchOS, so this reads the plain available capacity; the thresholds are the same. Nil when it can't be read.
    func freeBytes() async -> Int64? {
        await withCheckedContinuation { (done: CheckedContinuation<Int64?, Never>) in
            queue.async {
                guard let directory = Self.recordingsDirectory(),
                      let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else {
                    done.resume(returning: nil)
                    return
                }
                done.resume(returning: Int64(capacity))
            }
        }
    }

    func orphanRecordings(excluding known: Set<String>) async -> [Orphan] {
        await withCheckedContinuation { (done: CheckedContinuation<[Orphan], Never>) in
            queue.async {
                guard let directory = Self.recordingsDirectory() else {
                    done.resume(returning: [])
                    return
                }
                let orphans = WatchRecordingFolder.orphanCandidates(in: directory, excluding: known)
                    .compactMap { url -> Orphan? in
                        guard let digest = WatchMarginCapture.digest(of: url) else { return nil }
                        let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                        return Orphan(url: url, createdAt: created, duration: WatchMarginCapture.duration(of: url), sha256: digest)
                    }
                done.resume(returning: orphans)
            }
        }
    }
}
