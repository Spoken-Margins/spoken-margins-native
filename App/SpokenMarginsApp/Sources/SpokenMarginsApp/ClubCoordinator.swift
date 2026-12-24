import Combine
import Foundation
import SessionKit
import SessionKitPersistence

/// Whether this build offers book clubs (#1799). `SM_CLUB_CREATION` is set in project.yml (Debug) and the phone-build
/// config, when the app is built and never at run time; the server's `clubs` switch can only turn clubs off.
enum ClubsFeature {
    static var built: Bool {
        #if SM_CLUB_CREATION
        return true
        #else
        return false
        #endif
    }
}

/// A member's side of book clubs on the phone (#1799, Design on the issue): the check when the app comes to the front
/// or Following or the club screen is pulled, and Start, Join, Post, Mute, Leave and Report. The rules live in SessionKit
/// (`ClubPickup`, `ClubActions`, `ClubFeed`, `ClubWords`); this type wires them to the model, the import coordinator's
/// club path and the server switch. The model calls it with one line from each lifecycle hook.
@MainActor
final class ClubCoordinator: ObservableObject {
    /// The phone's club records, newest activity first. Loaded once the Library is open, and again after each check and
    /// action.
    @Published private(set) var records: [ClubRecord] = []
    /// What the last check said about the server, for the club screen's banner.
    @Published private(set) var connection: ClubFeed.Connection = .ok
    /// "Getting the club's Margins · 4 of 9" while a first read after joining runs, by club id.
    @Published private(set) var progress: [String: ClubCheckProgress] = [:]
    /// The server's switch, read with the config. Nil until the first read.
    @Published private(set) var switchedOn: Bool?

    /// An invite waiting for the Join sheet. The sheet shows once the Terms are out of the way, so a cold install holds
    /// the invite through them.
    @Published var pendingInvite: ClubInvite?
    /// A club link that can't open, for an alert.
    @Published var linkProblem: String?
    /// The club screen to push on Following.
    @Published var openClubId: String?
    /// The New book club sheet (from the Follow sheet, "Where should this go?" or an ended club's Start a new club).
    @Published var isStartSheetPresented = false
    /// "Where should your Margins go?" handed A book club to the New book club sheet (#6339): a club started there records
    /// A book club as the answer; closing the sheet without one records nothing.
    var marginDestinationAwaitsStart = false
    /// The "Continue" form of the sheet, from the club screen's "Clubs need your OK again." banner.
    @Published var isAgreeAgainPresented = false
    /// A club whose invite goes to the system share sheet: right after Start, or from Invite friends.
    @Published var inviteToShare: ClubInvite?
    /// "Posted to Thursday Readers", shown once on the club screen after a post.
    @Published var postedMessage: String?
    /// A sheet that hands off to a club sheet (Follow) is still up: the club sheet waits for it to close.
    @Published var holdsSheets = false

    private weak var model: Gate1AppModel?
    private var pickup: ClubPickup?
    private var actions: ClubActions?
    private var check: (id: Int, task: Task<Void, Never>)?
    private var checkCount = 0
    private var recordsRequested = false
    private let bridge = BridgeService.makeStore()
    /// The switch reads (`ClubSwitch`): one config fetch at a time, and read again while unread.
    private lazy var clubSwitch: ClubSwitch? = bridge.map { bridge in
        ClubSwitch(
            state: { await bridge.state(of: ServerService.clubs) },
            refreshConfig: { await bridge.refreshConfigOnly() }
        )
    }
    /// The club transport. Tests set a stand-in before the first check or tap.
    var send: ClubClient.Send = ClubTransport.send
    /// Builds one item's packet for a post. Nil uses the model's share packet builder; tests set a stand-in.
    var buildPacket: (@MainActor (_ itemId: String, _ marginIds: [String], _ clubId: String) async throws -> ClubOutgoingPacket)?

    init(model: Gate1AppModel) {
        self.model = model
    }

    // MARK: Links

    /// A club invite the app was opened with: a `/c/` link on either host, or the invitation page's hand-off. Returns
    /// false for anything else, so the share-link and other handlers still get it. Asked before share links, because
    /// `/c/` sits on the share hosts. Nothing is sent: Join does that.
    func open(_ url: URL) -> Bool {
        guard ClubsFeature.built else { return false }
        switch ClubIncomingLink.parse(url) {
        case .notAClubLink:
            return false
        case .incompleteOrDamaged:
            linkProblem = ClubWords.damagedLink
            return true
        case .invite(let invite):
            receive(invite)
            return true
        }
    }

    /// An invite from a link or the Follow sheet's paste card: the club if this phone is in it, else Join.
    func receive(_ invite: ClubInvite) {
        if records.contains(where: { $0.clubId == invite.id }) {
            openClub(invite.id)
        } else {
            pendingInvite = invite
            Task {
                // The records may not be loaded yet on a cold open: a club this phone is in opens rather than joining.
                await reloadRecords()
                if pendingInvite == invite, records.contains(where: { $0.clubId == invite.id }) {
                    pendingInvite = nil
                    openClub(invite.id)
                }
            }
        }
    }

    func openClub(_ clubId: String) {
        model?.requestedExperienceRoot = .sources
        openClubId = clubId
    }

    // MARK: Gates

    /// Whether Start shows (the Follow card, "A book club"): built in, and the server's switch read as on. Nil (not
    /// read yet) counts as off, so a switched-off server never offers clubs.
    var isOffered: Bool { ClubsFeature.built && switchedOn == true }

    /// Whether the listener agreed to the club words at the current version.
    var hasConsent: Bool { ServerSendConsent.hasConsented(to: .clubs) }

    /// Club consent is missing but the listener has clubs (a disclosure bump): "Clubs need your OK again."
    var needsConsentAgain: Bool { !hasConsent && !records.isEmpty }

    func recordConsent() {
        ServerSendConsent.record(.clubs)
        objectWillChange.send()
    }

    /// Reads the server's switch, fetching the config once when there is none or it's stale (as Share as Link does).
    /// A config that still can't be read (offline) leaves the switch unread rather than off: nothing is offered, and
    /// the check's own answer from the server says "offline", not "paused".
    func refreshSwitch() async {
        guard ClubsFeature.built, let clubSwitch else { switchedOn = false; return }
        apply(await clubSwitch.read())
    }

    /// Following and the Follow sheet, each time they show: reads the switch again while it is unread, so an offline
    /// first look doesn't hide Start for the rest of the launch (audit on dc9d695, finding 5).
    func readSwitchIfUnread() {
        guard ClubsFeature.built, let clubSwitch, switchedOn == nil else { return }
        Task { if let reading = await clubSwitch.readIfUnread() { apply(reading) } }
    }

    private func apply(_ reading: ClubSwitch.Reading) {
        switchedOn = reading.isOn
        guard let isOn = reading.isOn else { return }
        if case .off(.buildTooOld) = reading.state { connection = .buildTooOld }
        else if !isOn { connection = .paused }
    }

    // MARK: Checks

    /// The app came to the front. The switch is read for every build with clubs, so Start's offers ("A book club" in
    /// "Where should this go?", the Follow card) are right before Following is ever opened (audit on dc9d695, finding 5);
    /// the check runs at most every two minutes (the pickup's own throttle).
    func appBecameActive() {
        if ClubsFeature.built { Task { await refreshSwitch() } }
        startCheck(.becameActive)
    }

    /// Following's pull-to-refresh: always checks.
    func pullToRefresh() { startCheck(.pullToRefresh) }

    /// The club screen's pull, or the first read after joining: that club only. Awaitable for `.refreshable`.
    func refresh(clubId: String) async {
        await runningCheck()?.value
        startCheck(.pullToRefresh, only: clubId)
        await runningCheck()?.value
    }

    /// The app left the front: the check stops, every cursor where the last finished import left it.
    func appLeftFront() {
        check?.task.cancel()
        check = nil
        progress = [:]
    }

    private func runningCheck() -> Task<Void, Never>? { check?.task }

    private func startCheck(_ trigger: ClubPickup.Trigger, only clubId: String? = nil) {
        guard check == nil, let model, ClubsFeature.built, !model.isTermsOfUsePresented, hasConsent else { return }
        let pickup = self.pickup ?? makePickup()
        self.pickup = pickup
        checkCount += 1
        let id = checkCount
        let report: @Sendable (ClubCheckProgress) -> Void = { [weak self] update in
            Task { @MainActor in self?.progress[update.clubId] = update.done < update.total ? update : nil }
        }
        let task = Task { [weak self] in
            // A listener with no club still open (they left, or every club ended) sends nothing, not even the config read.
            await self?.reloadRecords()
            guard let self else { return }
            guard self.records.contains(where: { $0.isOpenForChecks && (clubId == nil || $0.clubId == clubId) }) else {
                if self.check?.id == id { self.check = nil }
                return
            }
            await self.refreshSwitch()
            let result = await pickup.check(trigger, only: clubId, progress: report)
            if self.check?.id == id { self.check = nil }
            self.progress = [:]
            if result.status == .checked {
                if self.switchedOn != false { self.connection = ClubFeed.connection(after: result.stoppedBy) }
                await self.reloadRecords()
                if !result.newMarginsByClub.isEmpty { self.model?.refreshMarginRows() }
            }
        }
        check = (id, task)
    }

    private func makePickup() -> ClubPickup {
        let importer = ClubAppImporter { [weak self] post in
            // The importer reads a file: the packet goes to Caches for the length of one import, then away, off the
            // main thread (up to 20 MB).
            let packet = post.packet
            let written = Task.detached(priority: .utility) { try ReplyBoxAnswerFile.write(packet) }
            guard let file = try? await written.value else { return .notNow }
            guard let self else {
                Task.detached(priority: .utility) { ReplyBoxAnswerFile.remove(file) }
                return .notNow
            }
            let outcome = await self.importPost(file, record: post.record)
            Task.detached(priority: .utility) { ReplyBoxAnswerFile.remove(file) }
            return outcome
        }
        return ClubPickup(
            client: ClubClient(send: consentedSend),
            store: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.openStore()
            },
            importer: importer,
            isAllowed: { [weak self] in
                await MainActor.run { self?.mayContactServer ?? false }
            },
            diagnostics: { [weak self] line in
                Task { @MainActor in self?.model?.diagnostics["lastClubPickup"] = line }
            }
        )
    }

    /// Club consent, the Terms, the build and the switch: nothing is sent without all four.
    private var mayContactServer: Bool {
        guard let model else { return false }
        return ClubsFeature.built && hasConsent && !model.isTermsOfUsePresented && switchedOn != false
    }

    /// Every club request goes through here: none leaves the phone without the club consent record at its current
    /// version. Start and Join record it first, on the listener's tap; a disclosure bump stops checks and posts until
    /// they agree again.
    private var consentedSend: ClubClient.Send {
        let send = self.send
        return { request, maximumBytes in
            guard ServerSendConsent.hasConsented(to: .clubs) else { throw URLError(.userAuthenticationRequired) }
            return try await send(request, maximumBytes)
        }
    }

    /// Report this Margin and Report this club go through the same consented send (#1799, Design "Report sheet").
    func makeReportActions() -> ClubReportActions {
        ClubReportActions(send: consentedSend, host: ProductServer.host)
    }

    private func makeActions() -> ClubActions {
        if let actions { return actions }
        let made = ClubActions(client: ClubClient(send: consentedSend), store: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.openStore()
        })
        actions = made
        return made
    }

    /// Waits for a cold launch's Library read, which runs off the main thread, instead of taking it over: a check that
    /// comes as the app turns active would otherwise make that read on the main thread after all (#3752).
    private func openStore() async throws -> SQLiteSessionStore {
        await model?.launchLibraryRead.settled()
        return try openStoreNow()
    }

    private func openStoreNow() throws -> SQLiteSessionStore {
        guard let model else { throw CancellationError() }
        model.bootstrapLibraryIfNeeded()
        return try model.requireStore()
    }

    private func importPost(_ file: URL, record: ClubRecord) async -> ClubImportOutcome {
        guard let model else { return .notNow }
        return await model.packageImport.stageClubPost(from: file, for: record)
    }

    // MARK: Records

    func loadRecordsIfNeeded() {
        // The switch, from the config every listener reads the same way (no club data, no identifier): each time
        // Following or the club screen shows while it is unread.
        readSwitchIfUnread()
        guard !recordsRequested else { return }
        recordsRequested = true
        Task { await reloadRecords() }
    }

    /// Start, Join and Post: the build, the Terms and a fresh read of the server's switch, as Share as Link does. Nil when
    /// they may go ahead, or the failure the sheet shows.
    private func isOpenForActions() async -> ClubClient.Failure? {
        await refreshSwitch()
        guard let model, ClubsFeature.built, !model.isTermsOfUsePresented else { return .disabled }
        // An unread switch means the config couldn't be fetched: the listener is offline, not paused.
        switch switchedOn {
        case true?: return nil
        case nil: return .offline
        case false?: return .disabled
        }
    }

    func reloadRecords() async {
        guard let store = try? await openStore() else { return }
        let loaded = (try? await StoreReader(store).read { try $0.loadClubs() }) ?? []
        records = loaded.sorted { ClubFeed.sortDate(of: $0) > ClubFeed.sortDate(of: $1) }
    }

    func record(_ clubId: String) -> ClubRecord? { records.first { $0.clubId == clubId } }

    /// Layers the clubs own: their Margins count on the club rows, never on a friend row too.
    var ownedLayerIds: Set<String> { records.reduce(into: Set<String>()) { $0.formUnion($1.ownedLayerIds) } }

    // MARK: Actions

    /// Start: consent, the club on the server, the record. The caller then presents the system share sheet.
    func start(name: String, yourName: String?) async throws -> ClubRecord {
        recordConsent()
        let label = yourName.flatMap(FriendName.usable)
        if let closed = await isOpenForActions() { throw ClubActionError(ClubActions.Failure.client(closed), joining: false) }
        do {
            let record = try await makeActions().start(name: name, creatorLabel: label)
            if marginDestinationAwaitsStart {
                marginDestinationAwaitsStart = false
                MarginDestinationQuestion().record(.club)
            }
            await reloadRecords()
            return record
        } catch {
            throw ClubActionError(error, joining: false)
        }
    }

    /// Join: consent, then the header, then the record and a first read of the club's posts.
    func join(_ invite: ClubInvite) async throws -> ClubRecord {
        recordConsent()
        if let closed = await isOpenForActions() { throw ClubActionError(ClubActions.Failure.client(closed), joining: true) }
        do {
            let record = try await makeActions().join(invite)
            // A friend's arrival: "Where should this go?" doesn't ask on top of it (Design, Join sheet, "Cold install").
            var arrival = FirstLaunchArrival()
            arrival.recordClubJoin()
            await reloadRecords()
            Task { await refresh(clubId: record.clubId) }
            return record
        } catch {
            throw ClubActionError(error, joining: true)
        }
    }

    /// Post: each ticked item's packet in turn. Returns what went and the failure that stopped the rest. `progress` gets
    /// each packet's number, from 1, as it is sent.
    func post(
        items: [(itemId: String, marginIds: [String])], to clubId: String,
        progress: @escaping @MainActor (Int) -> Void = { _ in }
    ) async -> ClubPostResult {
        guard let model else { return ClubPostResult(failure: .unexpected) }
        if let closed = await isOpenForActions() { return ClubPostResult(failure: closed) }
        let build = buildPacket ?? { [weak model] itemId, marginIds, clubId in
            guard let model else { throw CancellationError() }
            return try await model.buildClubPacket(itemId: itemId, marginIds: marginIds, clubId: clubId)
        }
        var packets: [ClubOutgoingPacket] = []
        for item in items {
            do {
                packets.append(try await build(item.itemId, item.marginIds, clubId))
            } catch ClubPacketError.nothingToPost {
                return ClubPostResult(notBuiltMessage: ClubWords.nothingToPost)
            } catch {
                return ClubPostResult.notBuilt(error)
            }
        }
        let result = await makeActions().post(packets, to: clubId) { index in
            Task { @MainActor in progress(index) }
        }
        // Each posted Margin is marked shared only once the server took its packet, so OwnMarginEchoes knows it.
        let posted = Set(result.postedItemIds)
        for packet in packets where posted.contains(packet.itemId) {
            model.recordClubPostShared(packet)
        }
        await reloadRecords()
        if result.message == nil, !posted.isEmpty, let name = record(clubId)?.name {
            postedMessage = ClubWords.posted(clubName: name)
        }
        return result
    }

    func leave(_ clubId: String) async {
        try? await makeActions().leave(clubId)
        await reloadRecords()
        model?.refreshMarginRows()
    }

    func setMuted(_ muted: Bool, clubId: String) async {
        try? await makeActions().setMuted(muted, clubId: clubId)
        await reloadRecords()
    }

    /// A friend's club Margin was reported (Design, "Report sheet": "the reported post is skipped and hidden"). The post
    /// is marked in the club's record, which leaves it off the club screen, and every Margin of its layer is hidden
    /// through the Hide-this-Margin store, as a reply box's report does, so it stops playing in the book, leaves every
    /// other screen, and stays hidden after Leave deletes the record. Then the banner.
    func finishMarginReport(_ completion: ReplyReportForm.Completion, layer: ImportedCommentaryLayer, clubId: String) async {
        guard let model else { return }
        guard completion.hidesAnswer else { return model.reportConfirmation(completion.banner) }
        if let record = record(clubId), let seq = ClubReportActions.post(carrying: layer, in: record) {
            try? await makeActions().markReported(post: seq, clubId: clubId)
            await reloadRecords()
        }
        await model.hideMargins(ofReportedLayer: layer.id)
        model.refreshMarginRows()
        model.reportConfirmation(completion.banner)
    }
}

/// A Start or Join that failed, with the words to show (`ClubWords.actionFailure`).
struct ClubActionError: Error, Equatable {
    let message: String
    let failure: ClubClient.Failure?

    init(_ error: Error, joining: Bool) {
        if let already = error as? ClubActionError {
            self = already
            return
        }
        let actionFailure = error as? ClubActions.Failure
        if case .client(let failure) = actionFailure { self.failure = failure } else { failure = nil }
        message = ClubWords.actionFailure(actionFailure, joining: joining)
    }
}

/// The pickup's importer, handed in as a closure so the pickup's actor holds no reference to the main-actor types.
private struct ClubAppImporter: ClubImporting {
    let importing: @Sendable (ClubIncomingPost) async -> ClubImportOutcome

    func importPost(_ post: ClubIncomingPost) async -> ClubImportOutcome { await importing(post) }
}
