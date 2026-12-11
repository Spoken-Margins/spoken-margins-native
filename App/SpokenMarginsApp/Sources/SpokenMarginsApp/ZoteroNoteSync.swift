import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

/// "Send Margins to Zotero" (#4342): one pass when it's turned on, then one a minute while the app is active, each
/// making the listener's Margins on papers child notes on their entries in My Library.
///
/// The rules are SessionKit's (`ZoteroMarginGatherer`, `ZoteroNoteSyncPass`, `ZoteroSyncReport`), host-tested; this
/// object runs them off the main actor and publishes one `Snapshot` the screens draw, only when it changes. The
/// sent-ledger is a file in Application Support, as Readwise's is, so the database is untouched.
///
/// Ownership (Design, Build decision 1): `PaperSourcesState` owns the connection and the key's access and tells this
/// object when either changes; this object owns sending, the refused key and the snapshot. A key Zotero refused stops
/// the passes until a different key is saved: the Readwise digest rule (`ReadwiseHighlightSync.sendPass`). The key is
/// held in memory and the Keychain only; it is never logged, put in the ledger, a caption or Diagnostics.
@MainActor
final class ZoteroNoteSync: ObservableObject {
    static let shared = ZoteroNoteSync()

    nonisolated static let enabledKey = "zoteroNotesEnabled"
    nonisolated static let refusedKeyDigestKey = "zoteroRejectedKeyDigest"
    nonisolated static let keyAccessKey = "zoteroKeyAccess"
    /// The user ID whose first-send question an empty pass settled while the switch was on (#4342 audits on 0b2ddba
    /// and 7be33ef). Kept beside the switch, never in the ledger: it lasts only while the switch stays on for that
    /// account, so a later turn-on with Margins waiting still asks.
    nonisolated static let firstSendSettledKey = "zoteroFirstSendSettledUserID"

    /// Everything the Zotero page, Skipped, the Notes & Files row and the Settings card draw.
    struct Snapshot: Equatable {
        var pageState: ZoteroPageState = .notConnected
        var enabled = false
        /// Nil until the first ledger read finished: the caption is empty and the preview hidden, never the empty state.
        var report: ZoteroSyncReport?
        var caption: ZoteroCaption = .none
        /// A pass is running.
        var isSending = false
        /// The first-send question, waiting for an answer.
        var firstSend: ZoteroFirstSend?

        var skipped: ZoteroSkipped { report?.skipped ?? ZoteroSkipped() }
        var preview: ZoteroPreview? { report?.preview }
        /// While sending is on, once a note was sent or when nothing is on any paper (then faint).
        var showsPreview: Bool { enabled && pageState == .sending && (report?.showsPreview ?? false) }
        /// "Margins go out to" lists Zotero, and the Settings card counts it, while sending is on.
        var isOn: Bool { enabled && pageState != .notConnected }
        /// Sending is on, but the key can't add notes or Zotero stopped taking it.
        var isPaused: Bool { enabled && (pageState == .readOnly || pageState == .refused) }
        var destinationSummary: (text: String, isFailure: Bool) {
            (report ?? ZoteroSyncReport(account: ZoteroLedgerAccount())).destinationSummary(pageState: pageState)
        }
    }

    @Published private(set) var snapshot = Snapshot()
    private(set) var enabled: Bool
    /// A pass is running. Set before the first suspension, so a second pass can't start beside it.
    private(set) var isSending = false

    private var apiKey: String?
    private var keyDigest: String?
    private var userID: Int?
    private var access: ZoteroKeyAccess?
    private var refusedKeyDigest: String?
    private var account: ZoteroLedgerAccount?
    private var ledgerUnreadable = false
    private var progress: ZoteroPassProgress?
    private var lastOutcome: ZoteroPassOutcome?
    private var firstSend: ZoteroFirstSend?
    /// Zotero asked to wait (429 `Retry-After`, or `Backoff`): no pass before this.
    private var notBefore: Date?
    private var storeProvider: (@MainActor () -> SQLiteSessionStore?)?
    private var loop: Task<Void, Never>?
    /// Cancels the running pass's detached work, so `stop()` and Disconnect end it before its next batch.
    private var cancelWork: (() -> Void)?
    /// Bumped when the connection ends or changes account, so a pass or a ledger read that finishes after it writes nothing.
    private var epoch = 0
    /// The Keychain read of the connection kept from the last run, done once off the main thread (`loadCredentials`).
    private var credentialsLoad: Task<Void, Never>?
    /// Bumped by `connectionChanged`, so a Keychain read that finishes after a Connect or Disconnect never overwrites it.
    private var connectionGeneration = 0

    private let transport: ZoteroNotesAPI.Transport
    private let credentials: ZoteroCredentialStore
    private let ledger: ZoteroSentLedger
    private let defaults: UserDefaults

    /// The quiet check of a key kept from before #4342, whose access isn't known. `PaperSourcesState` sets it.
    var checkKeyIfUnknown: (@MainActor () async -> Void)?

    /// - Parameters:
    ///   - transport: nil for the live session (or, in Debug, `-ZoteroFakeServer YES`'s fake).
    ///   - ledgerURL: nil for `Application Support/SpokenMargins/ZoteroSentLedger.json`.
    init(
        transport: ZoteroNotesAPI.Transport? = nil, credentials: ZoteroCredentialStore = .keychain, ledgerURL: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.transport = transport ?? Self.liveTransport()
        self.credentials = credentials
        self.ledger = ZoteroSentLedger(fileURL: ledgerURL ?? ZoteroSentLedger.fileURL(applicationSupport: URL.applicationSupportDirectory))
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.enabledKey)
        refusedKeyDigest = defaults.string(forKey: Self.refusedKeyDigestKey)
        // No Keychain read here: `init` runs on the main thread when the app becomes active. The kept connection is
        // read off it by `loadCredentials`, which `start`, `reloadLedger` and `sendPass` await.
        publish()
    }

    /// Reads the connection kept from the last run from the Keychain, once, off the main thread, and publishes it on
    /// the main actor; kept in step by `connectionChanged` afterwards. A Connect or Disconnect that finished first wins.
    func loadCredentials() async {
        if let credentialsLoad { return await credentialsLoad.value }
        let credentials = credentials, generation = connectionGeneration
        let load = Task { [weak self] in
            let kept = await Task.detached(priority: .userInitiated) { () -> (connection: ZoteroConnection, key: String)? in
                guard let connection = credentials.connection(), let key = credentials.apiKey() else { return nil }
                return (connection, key)
            }.value
            guard let self, generation == self.connectionGeneration, let kept else { return }
            self.apiKey = kept.key
            self.keyDigest = ListeningEdition.digest(kept.key)
            self.userID = kept.connection.userID
            self.access = Self.storedAccess(in: self.defaults)
            self.publish()
        }
        credentialsLoad = load
        await load.value
    }

    // MARK: The key's access, kept in UserDefaults

    nonisolated static func storedAccess(in defaults: UserDefaults) -> ZoteroKeyAccess? {
        guard let data = defaults.data(forKey: keyAccessKey) else { return nil }
        return try? JSONDecoder().decode(ZoteroKeyAccess.self, from: data)
    }

    /// Sending to Zotero is switched on for a connected key, read from UserDefaults alone, so "Where your Margins go"
    /// counts Zotero as a place Margins go without waking the sync (#4342 audit on e10e4ac, the sibling of Readwise's
    /// `ReadwiseHighlightSync.isEnabledStored`). A paused key still counts: the row says "Zotero paused", never "In the app".
    nonisolated static func isSendingStored(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey) && storedAccess(in: defaults) != nil
    }

    nonisolated static func store(access: ZoteroKeyAccess?, in defaults: UserDefaults) {
        if let access, let data = try? JSONEncoder().encode(access) {
            defaults.set(data, forKey: keyAccessKey)
        } else {
            defaults.removeObject(forKey: keyAccessKey)
        }
    }

    // MARK: Turning it on and off

    /// Called when the app becomes active. Starts the loop if sending is on.
    func start(store: @escaping @MainActor () -> SQLiteSessionStore?) {
        storeProvider = store
        startLoop()
        let epoch = epoch
        Task {
            await loadCredentials()
            await reloadLedger()
            if let checkKeyIfUnknown { await checkKeyIfUnknown() }
            // The kept key is known only now. A `stop()` meanwhile (the app left the foreground) bumped the epoch: no loop.
            if epoch == self.epoch { startLoop() }
        }
    }

    /// Called when the app leaves the foreground, and when sending is turned off or the key is forgotten.
    func stop() {
        // A pass between its gather and its first request sees this and sends nothing.
        epoch += 1
        loop?.cancel()
        loop = nil
        cancelWork?()
        cancelWork = nil
    }

    /// The switch. Turning it on twice runs one pass; turning it off leaves every note in Zotero.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        defaults.set(on, forKey: Self.enabledKey)
        if on {
            lastOutcome = nil
            startLoop()
        } else {
            stop()
            firstSend = nil
            progress = nil
            defaults.removeObject(forKey: Self.firstSendSettledKey)
        }
        publish()
    }

    /// The first-send dialog's answer. Send records it for this account and starts the pass; Cancel turns sending off.
    func answerFirstSend(send: Bool) {
        guard firstSend != nil else { return }
        firstSend = nil
        guard send, let userID else {
            setEnabled(false)
            return
        }
        publish()
        let ledger = ledger, epoch = epoch
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try ledger.recordFirstSendAnswered(userID: userID) }.value
            } catch {
                guard epoch == self.epoch else { return }
                ledgerUnreadable = true
                publish()
                return
            }
            guard epoch == self.epoch else { return }
            account?.firstSendAnswered = true
            await sendPass()
        }
    }

    /// The connection changed: Connect, a replaced key, the quiet key check, or Disconnect (a nil key). A different key
    /// clears the refusal; a different account reads its own ledger; no key stops sending and turns it off. The ledger
    /// stays on disk, one account per user ID.
    func connectionChanged(apiKey newKey: String?, userID newUserID: Int?, access newAccess: ZoteroKeyAccess?) {
        connectionGeneration += 1
        let newDigest = newKey.map(ListeningEdition.digest)
        let accountChanged = newUserID != userID
        let keyChanged = newDigest != keyDigest
        apiKey = newKey
        keyDigest = newDigest
        userID = newUserID
        access = newAccess
        if keyChanged, refusedKeyDigest != nil, refusedKeyDigest != newDigest {
            refusedKeyDigest = nil
            defaults.removeObject(forKey: Self.refusedKeyDigestKey)
        }
        if newKey == nil || newUserID == nil {
            stop()
            epoch += 1
            enabled = false
            defaults.set(false, forKey: Self.enabledKey)
            refusedKeyDigest = nil
            defaults.removeObject(forKey: Self.refusedKeyDigestKey)
            defaults.removeObject(forKey: Self.firstSendSettledKey)
            account = nil
            ledgerUnreadable = false
            resetPassState()
        } else if accountChanged || keyChanged {
            // The running pass sends with the old key or to the old account: end it, and start again with the new one.
            stop()
            epoch += 1
            if accountChanged { account = nil; ledgerUnreadable = false }
            resetPassState()
            Task { await reloadLedger() }
            startLoop()
        } else {
            startLoop()
        }
        publish()
    }

    private func resetPassState() {
        progress = nil
        lastOutcome = nil
        firstSend = nil
        notBefore = nil
    }

    // MARK: Skipped's Add DOI

    /// A DOI typed on Skipped, kept only in the ledger. False, writing nothing, when it isn't a DOI. The paper is
    /// searched at once.
    func addDOI(_ raw: String, itemId: String) async -> Bool {
        guard let userID, ZoteroPaperReader.normalizedDOI(raw) != nil else { return false }
        let ledger = ledger, epoch = epoch
        let added = (try? await Task.detached(priority: .userInitiated) {
            try ledger.addDOI(raw, itemId: itemId, userID: userID)
        }.value) ?? false
        guard added, epoch == self.epoch else { return added }
        await reloadLedger()
        Task { await sendPass() }
        return true
    }

    // MARK: The pass

    private func startLoop() {
        guard enabled, loop == nil, storeProvider != nil, apiKey != nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sendPass()
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
    }

    /// Reads this account's ledger off the main actor (it grows with every note sent).
    func reloadLedger() async {
        await loadCredentials()
        guard let userID else { return }
        let ledger = ledger, epoch = epoch
        do {
            let read = try await Task.detached(priority: .utility) { try ledger.account(userID: userID) }.value
            guard epoch == self.epoch, userID == self.userID else { return }
            account = read
            ledgerUnreadable = false
        } catch {
            guard epoch == self.epoch, userID == self.userID else { return }
            ledgerUnreadable = true
        }
        publish()
    }

    func sendPass() async {
        await loadCredentials()
        guard enabled, !isSending, firstSend == nil, let store = storeProvider?(),
              let key = apiKey, let keyDigest, let userID, access?.canSendNotes == true, keyDigest != refusedKeyDigest
        else { return }
        if let notBefore, Date() < notBefore { return }
        isSending = true
        publish()
        defer {
            isSending = false
            progress = nil
            cancelWork = nil
            publish()
        }
        let epoch = epoch
        let ledger = ledger, credentials = credentials, transport = transport

        // Gathering, the DOI reading and the ledger read run off the main actor.
        let gather = Task.detached(priority: .utility) { () throws -> (ZoteroGathering, ZoteroLedgerAccount) in
            let gathering = try ZoteroMarginGatherer.gather(sessions: try store.loadSessions(), repository: store)
            return (gathering, try ledger.account(userID: userID))
        }
        cancelWork = { gather.cancel() }
        let gathering: ZoteroGathering
        do {
            let (gathered, read) = try await gather.value
            guard epoch == self.epoch, enabled else { return }
            gathering = gathered
            account = read
            ledgerUnreadable = false
            let settled = defaults.object(forKey: Self.firstSendSettledKey) as? Int == userID
            switch ZoteroFirstSend.decision(account: read, gathering: gathered, settledWhileOn: settled) {
            case .ask:
                firstSend = ZoteroFirstSend(gathering: gathered)
                return
            case .settleWithoutAsking:
                // Switched on with nothing to send: a Margin added while the switch stays on is sent by the loop,
                // not held behind a dialog that only Settings › Zotero shows.
                defaults.set(userID, forKey: Self.firstSendSettledKey)
            case .send:
                break
            }
        } catch ZoteroSentLedger.LedgerError.unreadable {
            if epoch == self.epoch { ledgerUnreadable = true }
            return
        } catch {
            return
        }

        let api = ZoteroNotesAPI(transport: transport, apiKey: key, userID: userID)
        let work = Task.detached(priority: .utility) { () throws -> (ZoteroPassOutcome, ZoteroLedgerAccount?) in
            let outcome = try await ZoteroNoteSyncPass.run(
                gathering: gathering, api: api, ledger: ledger,
                // Disconnect or a new key ends the pass before its next batch.
                keyIsCurrent: { credentials.apiKey() == key },
                progress: { step in Task { @MainActor [weak self] in self?.passProgressed(step, epoch: epoch) } }
            )
            return (outcome, try? ledger.account(userID: userID))
        }
        cancelWork = { work.cancel() }
        do {
            // stop() cancels the loop; this carries that into the detached pass so no further batch goes out.
            let (outcome, read) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard epoch == self.epoch else { return }
            lastOutcome = outcome
            if let read { account = read }
            ledgerUnreadable = false
            switch outcome.stop {
            case .keyRefused?:
                refusedKeyDigest = keyDigest
                defaults.set(keyDigest, forKey: Self.refusedKeyDigestKey)
            case let stop? where stop.wait != nil:
                notBefore = Date().addingTimeInterval(stop.wait ?? 0)
            default:
                notBefore = nil
            }
        } catch is CancellationError {
            return
        } catch ZoteroSentLedger.LedgerError.unreadable {
            if epoch == self.epoch { ledgerUnreadable = true }
        } catch {
            return
        }
    }

    private func passProgressed(_ step: ZoteroPassProgress, epoch: Int) {
        guard isSending, epoch == self.epoch else { return }
        progress = step
        publish()
    }

    // MARK: The snapshot

    private func publish() {
        let pageState = ZoteroPageState.resolve(keyDigest: keyDigest, userID: userID, access: access, refusedKeyDigest: refusedKeyDigest)
        let report = account.map(ZoteroSyncReport.init(account:))
        let next = Snapshot(
            pageState: pageState, enabled: enabled, report: report,
            caption: ZoteroSyncReport.caption(
                enabled: enabled, report: report, ledgerUnreadable: ledgerUnreadable, sending: progress, lastOutcome: lastOutcome
            ),
            isSending: isSending, firstSend: firstSend
        )
        if next != snapshot { snapshot = next }
    }

    // MARK: Transport

    /// No cookies, no cache, and no redirect followed, so the key never goes anywhere but api.zotero.org.
    nonisolated static func liveTransport() -> ZoteroNotesAPI.Transport {
        #if DEBUG
        if let fake = ZoteroFakeServerLaunch.server { return fake.transport }
        #endif
        let session = URLSession(configuration: .ephemeral, delegate: ReadLaterSessionDelegate(), delegateQueue: nil)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }
}

#if DEBUG
/// `-ZoteroFakeServer YES` answers every Zotero notes call, and the key check, from `FakeZoteroServer` (keys `fakekey`
/// and `fakereadkey`), so the screens can be captured without an account. `-ZoteroFakeLibraryDOIs a,b` puts one
/// entry per DOI in its My Library. Collections still go to the real API, and fail; the connection stays.
enum ZoteroFakeServerLaunch {
    static let server: FakeZoteroServer? = {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "ZoteroFakeServer") else { return nil }
        let dois = (defaults.string(forKey: "ZoteroFakeLibraryDOIs") ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return FakeZoteroServer(seedDOIs: dois)
    }()
}
#endif
