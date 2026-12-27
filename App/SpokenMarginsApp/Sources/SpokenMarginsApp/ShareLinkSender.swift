import Combine
import os
import SwiftUI
import SessionKit
import SessionKitSharing
import WebKit

// "Share link", the sender screen's main Share button in a build that makes links (#487, #3750). The rules, the
// sealing and the upload live in SessionKit (`ShareLinkClient`, `ShareLinkPreviewBuilder`, `ShareLinkSealing`); this
// file only gathers what they need, asks the share sheet to carry the link, and shows one line when no link could be
// made.
//
// Link creation exists only in a build made to have it (`SM_SHARE_LINK_CREATION`, project.yml): the owner's call is
// that a gated feature is switched on by a new build, never by a server or a device setting (2026-10-17). In every
// other build this file compiles to nothing. The server's `links` switch can only turn creation off.

#if SM_SHARE_LINK_CREATION

/// The one attested client of the app (#4137). A static, so every sender screen asks the same one; it holds no key until
/// the first attested request after the listener agreed, so creating it at first use makes nothing.
enum ShareLinkAttestation {
    static let client = AttestedServerClient(
        provider: AppAttestDeviceProvider(),
        consent: { ServerSendConsent.hasConsented(to: .shareLinks, repliesOffered: LinkReplies.offered) },
        post: AttestedTransport.post
    )
}

@MainActor
final class ShareLinkSender: ObservableObject {
    enum State: Equatable {
        case idle
        case making
        /// The link to share. `companionFile` is the packet to put in the same message when the item has no web
        /// address, so the friend can import the item itself (owner, 2026-10-20). `packet` is the file the link was
        /// made from, for the share signal.
        case ready(URL, companionFile: URL?, packet: URL)
        /// The listener hasn't agreed to the upload yet (#2842). The screen asks; nothing has been sealed or sent.
        case needsConsent
        /// No link was made; the file share is still there. Holds why, which gives the one line to show and what "Share
        /// link" does afterwards (#4134).
        case useFile(ShareLinkFallback)
    }

    /// What "Share link" does while this screen shows its state (#4134): a refusal a retry won't pass disables it, and a
    /// build below the server's minimum hides it.
    var shareLinkAfterwards: ShareLinkButtonAfterFallback {
        if case .useFile(let fallback) = state { return fallback.shareLinkAfterwards }
        return .enabled
    }

    /// Whether a Share tap may make a link now, with links `offered` by the server and this build. Every route that would
    /// make one reads this (#4134 audit), so a paused or ended sender's taps send the file instead (#1728).
    func makesLink(offered: Bool) -> Bool {
        standing.makesLink(offered: offered, afterwards: shareLinkAfterwards)
    }

    /// Which pinned bar Share Margins draws (#1728 Design).
    func barState(isLinkOffered: Bool) -> ShareLinkBarState {
        ShareLinkBarState.resolve(
            standing: standing, afterwards: shareLinkAfterwards, isLinkOffered: isLinkOffered, noticePending: showsTakedownNotice)
    }

    /// Refuse mode, from this build's Info.plist (#4134). The key is absent today, which is off; it is set in Release only,
    /// with the App Attest entitlement, so Debug and Simulator builds keep making links.
    private static let faultPolicy = ShareLinkFaultPolicy.fromInfoPlist(Bundle.main.infoDictionary)

    @Published private(set) var state: State = .idle
    /// Shown while the link is made and after, when the share will carry the file too.
    @Published private(set) var companionNote: String?
    /// What the background play check says about the link the screen shows (#4454), or nil when there is nothing to say.
    @Published private(set) var playCheckLine: ShareLinkPlayCheck.Line?
    /// Why the shared item's audio stayed on the phone, read from the item when the check says the episode won't play
    /// (#6109), and whether its feed can be read again.
    @Published private(set) var repairCause: ShareLinkRepair.Cause?
    @Published private(set) var canCheckFeed = false
    /// What "Check the feed again" found, or that it is running.
    @Published private(set) var repairResult: ShareLinkRepair.Result?
    /// "Check the feed again" reads still running. Only a read's own end lowers it: `reset()` clears the line and its
    /// result while the read goes on, and a send made then must still wait for it (audit on #6681).
    @Published private(set) var feedReadsInFlight = 0
    /// Set by the screen: reads the item's cause, and reads its feed again. Neither runs on the main actor's time.
    var repairLookup: ShareLinkRepairLookup?
    /// A link this install made was taken down after a report (#2239). One line, no button, kept until a screen has
    /// shown it: the server marks it shown the moment it sends it.
    @Published private(set) var showsTakedownNotice: Bool
    /// The sender's standing for links as the server last gave it (#1728), read from `standingMemory` at init and after
    /// every answer. A reinstall starts it open; the strike comes back from Apple's bits at the next check.
    @Published private(set) var standing: ShareLinkLinkStanding
    /// The last change to `standing` came from a Share tap's answer, so the bar morphs and VoiceOver hears it; a change
    /// from the quiet check or a later visit only cross-fades.
    private(set) var standingChangedByTap = false
    private let standingMemory: ShareLinkStandingMemory
    private let deviceCheck: DeviceCheckTokenProviding
    private let now: () -> Date
    private let bridge = BridgeService.makeStore()
    private let noticeStore = ShareLinkTakedownNoticeStore()
    private var noticeDrawn = false
    /// One App Attest identity per install, made only after the listener agreed (`AttestedServerClient`). The client is
    /// the app's, not this screen's: a second sender screen (iPad windows) or a tap right after `reset` shares its key
    /// and its send order (#4137).
    private let attested = ShareLinkAttestation.client
    /// Only the newest request's answer reaches the screen; `reset` voids the one in flight (#3751 audit).
    private var requests = ShareLinkRequests()
    private let playChecker = ShareLinkPlayChecker.shared
    private(set) var playCheckLinkID: String?
    private var playCheckObservation: AnyCancellable?
    /// The record kept once the share sheet says the link was sent (#5275). A cancelled sheet keeps nothing.
    private(set) var pendingSentLink: SentShareLink?
    /// The manage secret of that link (#6274), kept with its record only when the share sheet says it was sent.
    private var pendingManageSecret: ShareLinkManageSecret?
    /// A problem found while the share sheet was open is announced when the sheet closes, once.
    private var announcementWaitsForSheet = false
    private var announcedLinkID: String?
    /// The shared item's cause for the link on screen (#6109), looked up as soon as the link is made, so it is known
    /// before the check says the episode won't play and neither the line nor VoiceOver ever says the fallback "no public
    /// audio link" for a blocked or private episode (audit on #6649). `found` stays nil until `done`, and after it when
    /// the item couldn't be read.
    private var causeLookup: (linkID: String, done: Bool, found: ShareLinkRepairLookup.Found?)?
    /// A missing-audio problem waits for its cause before it is announced.
    private var announcementWaitsForCause = false
    /// The text the share sheet hands over (#5264): the sentence for this share, then the link. Kept current here, on
    /// the main actor, whenever it could change; the sheet's item source reads it at the moment a destination is
    /// picked, so a finished check reaches the send and nothing ever waits on the check.
    var messageBox: ShareLinkMessageBox { message.box }
    /// Keeps `messageBox` current from the link, the packet's facts and the check's outcomes as they are published.
    private let message: ShareLinkMessageWriter
    private static let companionLine = "This has no public web page, so the file goes in the same message as the link."

    init(
        standingMemory: ShareLinkStandingMemory = .standard,
        deviceCheck: DeviceCheckTokenProviding = DeviceCheckTokenProvider(),
        now: @escaping () -> Date = Date.init
    ) {
        self.standingMemory = standingMemory
        self.deviceCheck = deviceCheck
        self.now = now
        standing = standingMemory.current(now: now())
        showsTakedownNotice = noticeStore.isPending
        message = ShareLinkMessageWriter(outcomes: ShareLinkPlayChecker.shared.$outcomes.eraseToAnyPublisher())
        playCheckObservation = playChecker.$outcomes.sink { [weak self] outcomes in
            self?.playOutcomesChanged(outcomes)
        }
    }

    /// Whether to show the button at all. The cached config decides; with none, or a stale one, the sender's own
    /// screen asks the server once (our server, no one else's) so a fresh install can offer the button.
    func isOffered() async -> Bool {
        if ShareLinkUITestSeed.isOn { return true }
        guard let bridge else { return false }
        var links = await bridge.state(of: ServerService.links)
        if links == .off(.noConfig) || links == .off(.staleConfig) {
            await bridge.refreshConfigOnly()
            links = await bridge.state(of: ServerService.links)
        }
        // Below the server's minimum build the button stays hidden, but the screen says to update instead of nothing
        // (#4134). Only an idle screen takes the line, so it never replaces a link or a line already on show.
        if case .off(.buildTooOld) = links, state == .idle { state = .useFile(.updateNeeded) }
        return links.isOn
    }

    /// The shared item in the sender's Library, kept for the consent alert's agreeing tap. A reply box's record names it,
    /// so only answers placed on it get in (#4675).
    private var itemId: String?
    /// Where a reply box's record is kept once the server made the box.
    private weak var replyBoxes: ReplyBoxCoordinator?

    /// Seals and uploads the packet at `packageURL`, the file the sender would otherwise share. `isSpokenNote` says
    /// whether the shared item is a Spoken Note, which the packet's item type alone can't tell (#5264). `itemId` is the
    /// item the packet was made from; in a build whose links take answers (`LinkReplies`) the link gets a reply box for
    /// it, kept by `replyBoxes`. The same item gets "Link sent" under it on the Margins tab (#5275).
    func makeLink(packageURL: URL, isSpokenNote: Bool, itemId: String?, replyBoxes: ReplyBoxCoordinator?) {
        guard state != .making, shareLinkAfterwards.allowsShareLink, standing.allowsLinks else { return }
        self.itemId = itemId
        self.replyBoxes = replyBoxes
        // Before anything is read, sealed or sent, and before any key is made: the first link asks (#2842).
        guard ServerSendConsent.hasConsented(to: .shareLinks, repliesOffered: LinkReplies.offered) else {
            state = .needsConsent
            return
        }
        // Before the new link replaces it: the screen's current link's verdict carries over until the new one's own
        // check says plays or cannot (#5264).
        message.newLink(replacingLinkID: playCheckLinkID)
        // The previous link's card is for the previous link; the new one gets its own when it exists (#5625).
        messageBox.card = nil
        state = .making
        let ticket = requests.begin()
        let bridge = self.bridge
        Task {
            // The packet is read, sealed and posted off the main thread: it can be 20 MB.
            let prepared = await Task.detached(priority: .userInitiated) { () -> Result<PreparedPacket, ShareLinkFallback> in
                Self.prepare(packageURL: packageURL)
            }.value
            guard requests.accepts(ticket) else { return }
            let packet: Data
            let preview: ShareLinkPreview
            let packageDigest: String?
            let card: ShareLinkCard
            let needsCompanionFile: Bool
            switch prepared {
            case .success(let made):
                (packet, preview, packageDigest, card) = (made.packet, made.preview, made.digest, made.card)
                needsCompanionFile = made.needsCompanionFile
                message.prepared(facts: made.facts, isSpokenNote: isSpokenNote)
                companionNote = needsCompanionFile ? Self.companionLine : nil
            case .failure(let fallback):
                state = .useFile(fallback)
                return
            }
            let result: ShareLinkResult
            // A fresh secret per link, so the sender can withdraw it (#6274); only its hash leaves the phone now.
            var manageSecret: ShareLinkManageSecret?
            if let seeded = ShareLinkUITestSeed.madeLink() {
                // The Test Desk's offline link: nothing is sealed, sent or kept (#6109).
                result = .link(seeded, expiresAt: nil)
            } else {
                var linksState = ServerFeatureState.off(.noConfig)
                if let bridge {
                    // A fresh switch, not a cached one: the sender is waiting and the request is theirs.
                    await bridge.refreshConfigOnly()
                    linksState = await bridge.state(of: ServerService.links)
                }
                guard requests.accepts(ticket) else { return }
                let client = makeClient()
                // A build whose links take answers sends a fresh reply box with the link (#4675); any other build sends exactly
                // today's request. The box is kept only when the server says it made it, and only with the item and the
                // uploaded package's digest to admit answers by.
                let replyBox: ReplyBox? = LinkReplies.offered && itemId != nil && packageDigest != nil && replyBoxes != nil
                    ? ReplyBox.random() : nil
                let made = await client.makeLink(
                    packet: packet, preview: preview, linksState: linksState, faultPolicy: Self.faultPolicy, replyBox: replyBox,
                    manageSecret: .random())
                manageSecret = made.manageSecret
                // Before the ticket guards: a stale answer still tells the bar the sender's standing (#1728).
                readStanding(byTap: true)
                if let itemId, let packageDigest, let record = made.replyBoxRecord(itemId: itemId, sharedPackageDigest: packageDigest) {
                    // The box's key lives only in this record: the link is offered once it is saved, and not at all if
                    // the save fails (#6185).
                    let kept = await replyBoxes?.keep(record) ?? false
                    result = ReplyBoxKeeping.result(made.result, boxKept: kept)
                } else {
                    result = made.result
                }
            }
            // The listener went back or changed the selection meanwhile: this link is for a packet the screen no
            // longer shows, so no sheet opens for it.
            guard requests.accepts(ticket) else { return }
            switch result {
            case .link(let url, let expiresAt):
                // The item's picture link, from the Library's own record (a file read); the picture loads only when Messages asks (#5625).
                var artworkURL: URL?
                // The offline seed's card draws no picture, so nothing is fetched from the publisher either.
                if let itemId, !ShareLinkUITestSeed.isOn {
                    await ItemArtworkModel.shared.loadIfNeeded()
                    artworkURL = ItemArtworkModel.shared.url(forItem: itemId)
                }
                guard requests.accepts(ticket) else { return }
                messageBox.card = ShareLinkMessageCard(card: card, link: url, artworkURL: artworkURL)
                pendingSentLink = itemId.flatMap { SentShareLink(link: url, serverExpiresAt: expiresAt, itemID: $0, createdAt: Date()) }
                pendingManageSecret = pendingSentLink == nil ? nil : manageSecret
                // The check starts first so its id is known, then the text is written, all before the sheet opens:
                // the sheet never sees an empty or stale text. The check runs beside the sheet and never delays it (#4454).
                playCheckLinkID = ShareLinkUITestSeed.isOn
                    ? playChecker.seed(link: url, outcome: .problem(.noEpisodeAudio))
                    : playChecker.check(link: url, title: preview.source.title, packetBytes: packet.count)
                announcedLinkID = nil
                announcementWaitsForCause = false
                // A cause or feed-check result belongs to the link it was found for; the new link reads its own.
                clearRepair()
                if let playCheckLinkID { startCauseLookup(linkID: playCheckLinkID) }
                message.linkReady(url, linkID: playCheckLinkID)
                state = .ready(url, companionFile: needsCompanionFile ? packageURL : nil, packet: packageURL)
                playOutcomesChanged(playChecker.outcomes)
            case .useFile(let fallback):
                // No link, so nothing goes with it: the file share beside the button is the way.
                companionNote = nil
                state = .useFile(fallback)
            case .needsConsent:
                companionNote = nil
                state = .needsConsent
            }
        }
    }

    /// The one client every link and quiet check goes through: consent, the sender check with Apple's DeviceCheck token
    /// when the server asks (#1728), the takedown notice and the remembered standing.
    private func makeClient() -> ShareLinkClient {
        let attested = self.attested
        let noticeStore = self.noticeStore
        let deviceCheck = self.deviceCheck
        return ShareLinkClient(
            consent: { ServerSendConsent.hasConsented(to: .shareLinks, repliesOffered: LinkReplies.offered) },
            senderCheck: { await ShareLinkSenderCheck.check(using: attested, deviceCheck: deviceCheck) },
            takedownNotice: { [weak self] in
                // Kept first, so a notice the screen never gets to show is not lost.
                noticeStore.setPending()
                guard let sender = self else { return }
                Task { @MainActor in sender.showsTakedownNotice = true }
            },
            standingMemory: standingMemory,
            post: ShareLinkTransport.postWithHeaders
        )
    }

    private func readStanding(byTap: Bool) {
        let read = standingMemory.current(now: now())
        guard read != standing else { return }
        standingChangedByTap = byTap
        standing = read
    }

    /// The sheet opened with links offered. A paused or ended phone whose last check is a day old asks once, quietly, so a
    /// pause or end cleared on the server comes back without the sender doing anything; any phone re-reads the memory,
    /// so a pause whose date passed reads as open. Only with the current link consent (#1728 Design, flow 6).
    func refreshStandingIfDue() async {
        readStanding(byTap: false)
        let consented = ServerSendConsent.hasConsented(to: .shareLinks, repliesOffered: LinkReplies.offered)
        guard state == .idle, standingMemory.needsQuietCheck(now: now(), hasConsent: consented), let bridge else { return }
        let links = await bridge.state(of: ServerService.links)
        await makeClient().refreshStanding(linksState: links)
        readStanding(byTap: false)
    }

    /// The takedown line was drawn on the sender screen. Only then may it be cleared: a screen that never drew it
    /// (links not offered, or left before the switch was read) leaves it for the next one.
    func takedownNoticeWasDrawn() {
        // Only a notice on show can be drawn: the paused row reports itself drawn whether or not one is pending.
        guard showsTakedownNotice else { return }
        noticeDrawn = true
    }

    /// The sender screen has gone. If it had the takedown line on show, the server won't say it again, so neither will we.
    func takedownNoticeWasShown() {
        guard showsTakedownNotice, noticeDrawn else { return }
        noticeDrawn = false
        noticeStore.clear()
        showsTakedownNotice = false
    }

    /// Back to idle, and a link still being made is dropped when it arrives. The screen's selection changed, so the
    /// check's line, which is about the link that was made, goes too.
    func reset() {
        requests.cancel()
        // The selection changed, so the previous link's verdict is about something else (#5264).
        message.selectionChanged()
        // A line that took "Share link" away stays for as long as this sheet is open: going back to the selection
        // doesn't make a refusal pass (#4134). A new sheet is a new sender and tries once more.
        if !shareLinkAfterwards.allowsShareLink {
            companionNote = nil
            playCheckLinkID = nil
            playCheckLine = nil
            clearRepair()
            forgetCause()
            announcementWaitsForSheet = false
            return
        }
        state = .idle
        companionNote = nil
        playCheckLinkID = nil
        playCheckLine = nil
        clearRepair()
        forgetCause()
        announcementWaitsForSheet = false
    }

    /// The share sheet closed. The link stays the one the screen shows, so its check's line stays; only the sheet's own
    /// state goes, and a problem the check found meanwhile is announced now.
    func closeSheet() {
        requests.cancel()
        state = .idle
        companionNote = nil
        if announcementWaitsForSheet {
            announcementWaitsForSheet = false
            announceProblemIfNeeded()
        }
    }

    private func playOutcomesChanged(_ outcomes: [String: ShareLinkPlayCheck.Outcome]) {
        guard let id = playCheckLinkID, let outcome = outcomes[id] else {
            playCheckLine = nil
            clearRepair()
            return
        }
        let line = ShareLinkPlayCheck.line(for: outcome)
        if line?.reason.map(ShareLinkRepair.isRepairable) != true { clearRepair() }
        playCheckLine = line
        if let line { lookUpRepairCause(for: line, linkID: id) }
        guard playCheckLine?.isAnnounced == true, announcedLinkID != id else { return }
        if case .ready = state {
            announcementWaitsForSheet = true
        } else {
            announceProblemIfNeeded()
        }
    }

    // MARK: Naming the cause, and "Check the feed again" (#6109)

    /// The line the screen draws: the check's, with its remedy replaced by the cause the app knows, or by what the
    /// feed check found. A fixed item's line says so plainly, with no warning.
    var shownPlayCheckLine: ShareLinkPlayCheck.Line? {
        playCheckLine.map { ShareLinkRepair.shown($0, cause: repairCause, result: repairResult) }
    }

    /// Whether the line offers "Check the feed again" now.
    var offersFeedCheck: Bool {
        guard canCheckFeed, let repairCause, ShareLinkRepair.offersFeedCheck(repairCause) else { return false }
        guard let repairResult else { return true }
        return repairResult == .checking || repairResult.offersCheckAgain
    }

    var isCheckingFeed: Bool { repairResult == .checking }

    /// True from a "Check the feed again" tap until that read returns, whatever happened to the line meanwhile. A lift
    /// the read saves changes the shared item, so a send waits on this, not on `isCheckingFeed` (audit on #6681).
    var isReadingFeed: Bool { feedReadsInFlight > 0 }

    func checkFeedAgain() {
        guard offersFeedCheck, !isCheckingFeed, let itemId, let repairLookup, let linkID = playCheckLinkID else { return }
        repairResult = .checking
        feedReadsInFlight += 1
        Task { @MainActor [weak self] in
            // A lift is reported to the sheet inside `checkFeed` (packet made again on the next share); this guard
            // only decides whether the line and the announcement still belong to the link on screen.
            let result = await repairLookup.checkFeed(itemId)
            guard let self else { return }
            // The read is over whether or not its line is still on show: a send held for it may go now.
            self.feedReadsInFlight = max(0, self.feedReadsInFlight - 1)
            guard self.playCheckLinkID == linkID, self.repairResult == .checking else { return }
            self.repairResult = result
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: ShareLinkRepair.line(for: result))
            #endif
        }
    }

    private func lookUpRepairCause(for line: ShareLinkPlayCheck.Line, linkID: String) {
        guard ShareLinkRepair.announcementWaitsForCause(line) else { return }
        startCauseLookup(linkID: linkID)
        applyCause()
    }

    /// Reads the shared item's cause once per link; the line takes it when the check says the episode won't play.
    private func startCauseLookup(linkID: String) {
        guard causeLookup?.linkID != linkID else { return }
        guard let itemId, let repairLookup else {
            causeLookup = nil
            return
        }
        causeLookup = (linkID, false, nil)
        Task { @MainActor [weak self] in
            let found = await repairLookup.cause(itemId)
            guard let self, self.causeLookup?.linkID == linkID else { return }
            self.causeLookup = (linkID, true, found)
            self.applyCause()
        }
    }

    /// Gives a missing-audio line its cause once both are in, then says the problem if it waited for the cause.
    private func applyCause() {
        guard let id = playCheckLinkID, let lookup = causeLookup, lookup.linkID == id, lookup.done else { return }
        if let line = playCheckLine, ShareLinkRepair.announcementWaitsForCause(line), repairCause == nil,
           let found = lookup.found {
            repairCause = found.cause
            canCheckFeed = found.canCheckFeed
        }
        guard announcementWaitsForCause else { return }
        announcementWaitsForCause = false
        if case .ready = state {
            announcementWaitsForSheet = true
        } else {
            announceProblemIfNeeded()
        }
    }

    private func forgetCause() {
        causeLookup = nil
        announcementWaitsForCause = false
    }

    private func clearRepair() {
        repairCause = nil
        canCheckFeed = false
        repairResult = nil
    }

    /// Only a problem is announced, once, and only while the line is drawn: with none drawn, the banner says it.
    private func announceProblemIfNeeded() {
        guard let id = playCheckLinkID, announcedLinkID != id, let line = playCheckLine, line.isAnnounced,
              playChecker.isLineDrawn(for: id), !playChecker.bannerWasShown(for: id) else { return }
        // A missing-audio problem is said with its cause, never the fallback words the screen won't show (audit on
        // #6649): while the item is still being read, the announcement waits for it.
        if ShareLinkRepair.announcementWaitsForCause(line), let lookup = causeLookup, lookup.linkID == id, !lookup.done {
            announcementWaitsForCause = true
            return
        }
        announcedLinkID = id
        let spoken = ShareLinkRepair.shown(line, cause: repairCause, result: repairResult)
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: spoken.accessibilityLabel)
        #else
        _ = spoken
        #endif
    }

    /// The share sheet reported the link sent: keep its record, which holds the id and opened-token, never the link
    /// (#5275).
    func recordShared() {
        guard let record = pendingSentLink else { return }
        let secret = pendingManageSecret
        pendingSentLink = nil
        pendingManageSecret = nil
        SentLinkStatus.shared.add(record, secret: secret)
    }

    /// The listener tapped the agreeing button on the consent alert: remember it, then make the link they asked for.
    func agreeAndMakeLink(packageURL: URL, isSpokenNote: Bool) {
        ServerSendConsent.record(.shareLinks, repliesOffered: LinkReplies.offered)
        state = .idle
        makeLink(packageURL: packageURL, isSpokenNote: isSpokenNote, itemId: itemId, replyBoxes: replyBoxes)
    }

    private struct PreparedPacket: Sendable {
        let packet: Data
        let preview: ShareLinkPreview
        /// The facts the share sentence needs (#5264).
        let facts: ShareLinkMessage.Facts
        /// The words on the card Messages draws for the link (#5625).
        let card: ShareLinkCard
        /// The package's content digest, which an answer's parent must name (#4675). Nil when the manifest has none.
        let digest: String?
        /// Whether the file goes in the same message as the link: only when the friend has no page and no public audio
        /// to play from the link (#6206).
        let needsCompanionFile: Bool
    }

    /// The packet's bytes, the preview read from it, the facts the sentence needs and its digest, from one read of the
    /// archive. The audio the read extracts is only for the read, and goes.
    nonisolated private static func prepare(packageURL: URL) -> Result<PreparedPacket, ShareLinkFallback> {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("share-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            let packet = try Data(contentsOf: packageURL)
            let package = try SpokenMarginsPackageArchive.read(from: packageURL, extractingAssetsTo: scratch)
            let preview = try ShareLinkPacketPreview.preview(of: package)
            return .success(PreparedPacket(
                packet: packet, preview: preview, facts: ShareLinkPacketPreview.facts(of: package, preview: preview),
                card: ShareLinkPacketPreview.card(of: package, preview: preview),
                digest: package.manifest.contentDigest,
                needsCompanionFile: ShareLinkPacketPreview.needsCompanionFile(of: package, preview: preview)))
        } catch ShareLinkPreviewBuilder.Failure.nothingToSay {
            return .failure(.nothingToSay)
        } catch {
            return .failure(.failed)
        }
    }
}

/// The consent alert and the link's share sheet, attached to the sender screen whose Share button makes the link
/// (#3750). The screen resets the sender when the listener goes back to the selection or the packet changes, so a
/// link opens only for the packet on screen (#3751 audit).
struct ShareLinkPresentation: ViewModifier {
    @ObservedObject var sender: ShareLinkSender
    let packageURL: URL?
    /// Whether the shared item is a Spoken Note, for the sentence beside the link (#5264).
    let isSpokenNote: Bool
    /// The link's share sheet sent it: the same share signal the file sheet records (#483).
    let onShared: (URL) -> Void

    func body(content: Content) -> some View {
        content
            // Learn More closes the alert, which resets the sender; the agreeing tap in the full words still makes the
            // link, because the sender keeps the item it was asked for.
            .modifier(ShareLinkConsentPrompt(
                isPresented: Binding(
                    get: { sender.state == .needsConsent },
                    set: { if !$0, sender.state == .needsConsent { sender.reset() } }
                ),
                onAgree: {
                    if let packageURL { sender.agreeAndMakeLink(packageURL: packageURL, isSpokenNote: isSpokenNote) } else { sender.reset() }
                },
                onDecline: { sender.reset() }
            ))
            .trackedSheet(isPresented: Binding(
                get: { if case .ready = sender.state { return true } else { return false } },
                set: { if !$0 { sender.closeSheet() } }
            )) {
                if case .ready(_, let file, let packet) = sender.state {
                    ShareLinkActivityView(message: sender.messageBox, companionFile: file) {
                        sender.recordShared()
                        onShared(packet)
                    }
                        .presentationDetents([.medium, .large])
                }
            }
    }
}

/// The question before a listener's first share link (#2842): a short alert with one line per fact, and Learn More
/// for the full words (`ShareLinkConsentCopy.message`) with the same two answers. Both places that ask use it, so the
/// words and buttons can't drift apart.
struct ShareLinkConsentPrompt: ViewModifier {
    @Binding var isPresented: Bool
    let onAgree: () -> Void
    let onDecline: () -> Void
    @State private var showsDetails = false
    /// Agreeing in the full words acts once that sheet has gone, so the link's own share sheet never meets it closing.
    @State private var agreedInDetails = false

    func body(content: Content) -> some View {
        content
            .alert(ShareLinkConsentCopy.title, isPresented: $isPresented) {
                Button(ShareLinkConsentCopy.accept) { onAgree() }
                    .accessibilityIdentifier("build23.sender.share.link.consent.agree")
                Button(ShareLinkConsentCopy.learnMore) { showsDetails = true }
                    .accessibilityIdentifier("build23.sender.share.link.consent.learnMore")
                Button(ShareLinkConsentCopy.decline, role: .cancel) { onDecline() }
                    .accessibilityIdentifier("build23.sender.share.link.consent.decline")
            } message: {
                Text(ShareLinkConsentCopy.summary(repliesOffered: LinkReplies.offered))
            }
            .trackedSheet(isPresented: $showsDetails, onDismiss: {
                if agreedInDetails {
                    agreedInDetails = false
                    onAgree()
                } else {
                    onDecline()
                }
            }) {
                ShareLinkConsentDetails(
                    onAgree: { agreedInDetails = true; showsDetails = false },
                    onDecline: { showsDetails = false }
                )
            }
    }
}

/// The full share-link words behind Learn More, with the alert's two answers.
private struct ShareLinkConsentDetails: View {
    let onAgree: () -> Void
    let onDecline: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(ShareLinkConsentCopy.message(repliesOffered: LinkReplies.offered))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("build23.sender.share.link.consent.details")
            }
            .miniPlayerKeepOut()
            .navigationTitle(ShareLinkConsentCopy.detailsTitle)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(ShareLinkConsentCopy.accept, action: onAgree)
                        .filledActionButton()
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("build23.sender.share.link.consent.details.agree")
                    Button(ShareLinkConsentCopy.decline, action: onDecline)
                        .accessibilityIdentifier("build23.sender.share.link.consent.details.decline")
                }
                .padding()
                .background(.bar)
            }
        }
    }
}

/// The lines under the Share button while and after a link is made: the companion-file note, or why no link was made
/// and the file is the way. Drawn from the sender's state alone, so a test can render each state (#487, #3750).
struct ShareLinkStatusLines: View {
    let state: ShareLinkSender.State
    let companionNote: String?
    /// A link this install made was taken down after a report (#2239): one line, never a button.
    var showsTakedownNotice = false
    /// Called when the takedown line appears on screen.
    var onTakedownNoticeDrawn: () -> Void = {}
    /// What the background play check says about the link (#4454). It goes last, below the lines about the link itself.
    var playCheckLine: ShareLinkPlayCheck.Line?
    /// The link that line is about, so the checker knows which link's line is on screen.
    var playCheckLinkID: String?
    /// "Check the feed again" under the play check's line (#6109): shown when the item's feed blocked its audio.
    var offersFeedCheck = false
    var isCheckingFeed = false
    var onCheckFeed: () -> Void = {}
    /// Drawn in scrolling content (#5411): the takedown line and the play check's line count as on screen only once they
    /// are scrolled into view. The takedown line is cleared for good once seen, and a play-check problem that arrives
    /// while the sender has scrolled away still goes to the banner.
    var inScrollingContent = false

    /// Whether there is anything to draw, so the screen leaves no gap above its button when there isn't.
    var hasLines: Bool {
        if showsTakedownNotice { return true }
        if companionNote != nil { return true }
        if case .useFile = state { return true }
        return playCheckLine != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsTakedownNotice {
                // The only thing the sender is ever told (#1728 Design, state D): a flag and body colour so it isn't
                // missed, leading-aligned, wrapping and never truncated. The full stop is the view's: the constant
                // matches the server's `SenderNotice`.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "flag")
                        .foregroundStyle(AppColors.ochreText)
                        .accessibilityHidden(true)
                    Text(ShareLinkTakedownNotice.text + ".")
                        .foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("build23.sender.share.link.takedown")
                .modifier(ShareLinkDrawnWhenSeen(inScrollingContent: inScrollingContent, onSeen: onTakedownNoticeDrawn))
            }
            if let companionNote {
                Text(companionNote)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("build23.sender.share.link.companion")
            }
            if case .useFile(let fallback) = state {
                ShareLinkFallbackLine(message: fallback.message)
            }
            if let playCheckLine {
                ShareLinkPlayCheckLineView(line: playCheckLine, linkID: playCheckLinkID, inScrollingContent: inScrollingContent)
            }
            if offersFeedCheck {
                ShareLinkFeedCheckButton(isChecking: isCheckingFeed, action: onCheckFeed)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Check the feed again" (#6109): under the line that names the feed block, full width on the bar's own axis, so it
/// lines up with Share link. A bordered capsule, not filled: Share link stays the screen's one filled button. While the
/// feed is read it says so and can't be tapped twice.
struct ShareLinkFeedCheckButton: View {
    let isChecking: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isChecking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: ShareLinkRepair.checkSystemImage).accessibilityHidden(true)
                }
                Text(isChecking ? ShareLinkRepair.checkingTitle : ShareLinkRepair.checkTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(AppColors.evergreen)
        .disabled(isChecking)
        .accessibilityHint(ShareLinkRepair.checkHint)
        .accessibilityIdentifier("build23.sender.share.link.repair")
    }
}

/// What the sender needs from the app to name a cause and read a feed again (#6109). The screen builds it from the
/// model; a test can hand in its own.
@MainActor
struct ShareLinkRepairLookup {
    struct Found: Equatable {
        let cause: ShareLinkRepair.Cause
        let canCheckFeed: Bool
    }

    let cause: (String) async -> Found?
    /// Reads the feed again. When it takes the block off, it also tells the sheet at once (the next share makes the
    /// packet again), even if the link it was asked for is no longer on screen.
    let checkFeed: (String) async -> ShareLinkRepair.Result
}

/// Reports a line as seen (#5411). In the pinned bar a line on screen is seen, so it reports on appearing. In scrolling
/// content a non-lazy stack makes every row appear when laid out, below the fold included, so it reports only once at
/// least half the line has been scrolled into view.
struct ShareLinkDrawnWhenSeen: ViewModifier {
    let inScrollingContent: Bool
    let onSeen: () -> Void

    func body(content: Content) -> some View {
        if inScrollingContent {
            content.onScrollVisibilityChange(threshold: 0.5) { visible in
                if visible { onSeen() }
            }
        } else {
            content.onAppear(perform: onSeen)
        }
    }
}

/// Why no link was made, in the pinned bar above "Share link". From AX1 it keeps to two lines with "More", which opens
/// the whole message (#3839's rule for the pinned bar; #4134 adds lines long enough to need it).
struct ShareLinkFallbackLine: View {
    let message: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsFullText = false

    private var isLimited: Bool { typeSize >= .accessibility1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .lineLimit(isLimited ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("build23.sender.share.link.fallback")
            if isLimited {
                Button(ShareReviewCardWords.more) { showsFullText = true }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHint("Shows the whole message")
                    .accessibilityIdentifier("build23.sender.share.link.fallback.more")
            }
        }
        .trackedSheet(isPresented: $showsFullText) {
            VStack(alignment: .leading, spacing: 16) {
                Text(message)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Done") { showsFullText = false }
                    .filledActionButton()
                Spacer(minLength: 0)
            }
            .padding(24)
            .presentationDetents([.medium, .large])
        }
    }
}

// MARK: - The background play check (#4454)
//
// After a link is made, the sender's phone loads that link in a hidden web view, with throwaway storage, and the web
// app answers "would this play in a browser?" with one message (`ShareLinkPlayCheck`). Nothing plays: the view never
// makes a media element, and the audio check is a 1 KB range read the app makes itself. The page cannot read a
// publisher (CORS) and our relay must never see the item's address, so the web app asks this view for the reads the
// owner agreed to, through `smPlayCheckRead`: one Substack post page and the first 1 KB of the audio (2026-11-17), and for
// an Apple Podcasts episode Apple's lookup and the one feed it names (2026-11-23, #4783). Once per link, with no cookies,
// never through our server.

/// The one check's hidden web view. It loads the link once, lets nothing else load, answers the page's reads, and
/// reports what happens as `ShareLinkPlayCheck.Event`s. `stop()` ends it for good.
@MainActor
final class ShareLinkPlayCheckRunner: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    private static let probeHandlerName = "smPlayCheck"
    private static let readHandlerName = "smPlayCheckRead"

    private let link: URL
    private let onEvent: (ShareLinkPlayCheck.Event) -> Void
    private var webView: WKWebView?
    /// Asks the checker's per-link budget, so a check run again for the same link has no second page or audio read.
    private let allowRead: @MainActor (ShareLinkPlayCheck.ReadRequest) -> Bool
    /// Hands Apple's lookup answer to the same budget: the only feeds this link's check may then read are the ones it names.
    private let noteLookupAnswer: @MainActor (Data) -> Void
    private var isStopped = false
    private let probe = ShareLinkPlayCheckProbeHandler()

    init(
        link: URL,
        allowRead: @escaping @MainActor (ShareLinkPlayCheck.ReadRequest) -> Bool,
        noteLookupAnswer: @escaping @MainActor (Data) -> Void,
        onEvent: @escaping (ShareLinkPlayCheck.Event) -> Void
    ) {
        self.link = link
        self.allowRead = allowRead
        self.noteLookupAnswer = noteLookupAnswer
        self.onEvent = onEvent
        super.init()
        probe.onMessage = { [weak self] message in self?.probeMessage(message) }
    }

    func start() async {
        guard let host = link.host, ShareLinkURL.isOnShareHost(link) else {
            send(.message(.couldNotReach(offline: false)))
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.add(probe, name: Self.probeHandlerName)
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: Self.readHandlerName)
        do {
            // Everything is blocked but the link's host, the web listener's (the page the link's page sends a browser to,
            // and its files) and the link servers' (the packet): `ShareLinkPlayCheck.pageHosts`.
            let hosts = ShareLinkPlayCheck.pageHosts(for: link)
            guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "spoken-margins-play-check.v2.\(host.lowercased())",
                encodedContentRuleList: Self.contentRules(hosts: hosts)
            ) else {
                send(.message(.couldNotReach(offline: false)))
                return
            }
            configuration.userContentController.add(rules)
        } catch {
            send(.message(.couldNotReach(offline: false)))
            return
        }
        // The check may have ended (a time limit, the background) while the rules compiled.
        guard !isStopped else {
            configuration.userContentController.removeAllScriptMessageHandlers()
            return
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        webView.load(URLRequest(url: link, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    /// Ends the check: the page stops, and the handlers that hold this object go.
    func stop() {
        isStopped = true
        guard let webView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.probeHandlerName)
        controller.removeScriptMessageHandler(forName: Self.readHandlerName, contentWorld: .page)
        controller.removeAllContentRuleLists()
        self.webView = nil
    }

    private func send(_ event: ShareLinkPlayCheck.Event) {
        guard !isStopped else { return }
        onEvent(event)
    }

    /// Block everything, then allow each of `hosts`. A host is escaped as a regular expression.
    nonisolated static func contentRules(hosts: [String]) -> String {
        let allowed = hosts.map { host in
            let escaped = host.replacingOccurrences(of: ".", with: "\\\\.")
            return #"{"trigger":{"url-filter":"^https://\#(escaped)/"},"action":{"type":"ignore-previous-rules"}}"#
        }
        return "[" + ([#"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#] + allowed).joined(separator: ",") + "]"
    }

    // MARK: Messages from the page

    private func probeMessage(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, isFromLink(message.frameInfo),
              let parsed = ShareLinkPlayCheck.Message(body: message.body) else { return }
        send(.message(parsed))
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard !isStopped, message.frameInfo.isMainFrame, isFromLink(message.frameInfo),
              let request = ShareLinkPlayCheck.ReadRequest(body: message.body),
              allowRead(request) else { return (nil, ShareLinkPlayCheck.readRefusedMessage) }
        do {
            switch request {
            case .page(let url):
                return (try await Self.readText(url, accept: "text/html, application/xhtml+xml", maximumBytes: request.maximumTextBytes).reply, nil)
            case .appleLookup(let url):
                let read = try await Self.readText(url, accept: "application/json, text/javascript;q=0.9", maximumBytes: request.maximumTextBytes)
                if let body = read.body { noteLookupAnswer(body) }
                return (read.reply, nil)
            case .feed(let url):
                return (try await Self.readText(url, accept: "application/rss+xml, application/xml;q=0.9, text/xml;q=0.8", maximumBytes: request.maximumTextBytes).reply, nil)
            case .audioStart(let url):
                return (try await Self.readAudioStart(url), nil)
            }
        } catch {
            // Any failure rejects the page's call: the web app says "couldn't check", never a warning about the link.
            return (nil, "The read failed.")
        }
    }

    /// A message from the link's page or from the web listener's page it sends the view on to.
    private func isFromLink(_ frame: WKFrameInfo) -> Bool {
        ShareLinkPlayCheck.isCheckPageHost(frame.securityOrigin.host, link: link)
    }

    // MARK: The reads: the app's own network stack, no cookies, no cache, a byte cap, https only

    nonisolated private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    nonisolated private static func makeRequest(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }

    /// A post's page, Apple's lookup answer or a show's feed, as `{ status, url, body }`, and the body's bytes. The body is
    /// for a 2xx only, and never over `maximumBytes` (a feed's is higher than a page's): a larger one answers `{ status, url, tooLarge: true }` with no body,
    /// which the page reads as its own size cap (`ReadTooLarge` in `Web/src/sources/read.ts`), so the sender's line says what
    /// a friend's browser, which stops at the same size, would say.
    nonisolated static func readText(_ url: URL, accept: String, maximumBytes: Int) async throws -> (reply: [String: Any], body: Data?) {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(
            for: makeRequest(url, accept: accept), delegate: HTTPSOnlyRedirects()
        )
        guard let http = response as? HTTPURLResponse, let finalURL = http.url, finalURL.scheme?.lowercased() == "https" else {
            throw URLError(.badServerResponse)
        }
        var reply: [String: Any] = ["status": http.statusCode, "url": finalURL.absoluteString]
        guard (200..<300).contains(http.statusCode) else { return (reply, nil) }
        let tooLarge: (reply: [String: Any], body: Data?) = (reply.merging(["tooLarge": true]) { $1 }, nil)
        if http.expectedContentLength > Int64(maximumBytes) { return tooLarge }
        var data = Data()
        var chunk = [UInt8]()
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count >= 16_384 {
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                if data.count > maximumBytes { return tooLarge }
            }
        }
        data.append(contentsOf: chunk)
        guard data.count <= maximumBytes else { return tooLarge }
        reply["body"] = String(decoding: data, as: UTF8.self)
        return (reply, data)
    }

    /// The start of an episode's audio, as `{ status, contentType }`: a range read of the first bytes, which are read and
    /// dropped. No audio ever reaches the page.
    nonisolated static func readAudioStart(_ url: URL) async throws -> [String: Any] {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        var request = makeRequest(url, accept: "audio/*, video/*;q=0.9, */*;q=0.5")
        request.setValue("bytes=0-\(ShareLinkPlayCheck.audioStartBytes - 1)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: request, delegate: HTTPSOnlyRedirects())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var read = 0
        for try await _ in bytes {
            read += 1
            if read >= ShareLinkPlayCheck.audioStartBytes { break }
        }
        var reply: [String: Any] = ["status": http.statusCode]
        if let type = http.value(forHTTPHeaderField: "Content-Type") { reply["contentType"] = type }
        return reply
    }

    // MARK: Navigation: the link, once, and nothing else

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The link, and the one hop its page makes to the same link on the web listener's host (#4783: without the hop the
        // check never ran on a real link). A later address (a Report link, an outside link, a pop-up) is never followed.
        guard let url = navigationAction.request.url else { return .cancel }
        return ShareLinkPlayCheck.mayNavigate(to: url, from: link) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            switch http.statusCode {
            case 404, 410:
                send(.message(.linkDidNotOpen(.linkBroken)))
                return .cancel
            case 500...599:
                send(.message(.couldNotReach(offline: false)))
                return .cancel
            default:
                break
            }
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    /// A load that failed for the network's reasons. One we cancelled ourselves (a policy decision) is not a failure.
    private func loadFailed(_ error: Error) {
        guard let urlError = error as? URLError, urlError.code != .cancelled else { return }
        send(.message(.couldNotReach(offline: urlError.code == .notConnectedToInternet)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        send(.processEnded)
    }
}

/// The probe's messages, kept apart from the runner so the web view's strong hold on its handler is not a hold on the check.
@MainActor
fileprivate final class ShareLinkPlayCheckProbeHandler: NSObject, WKScriptMessageHandler {
    var onMessage: ((WKScriptMessage) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage?(message)
    }
}

/// A read stays on https: a redirect to anything else is refused, so the read ends where the publisher's own answer does.
private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(ShareLinkPlayCheck.ReadRequest.isReadableAddress) == true ? request : nil)
    }
}

/// Runs the checks one at a time, in the order `ShareLinkPlayCheck.Queue` says, and keeps the results in memory for the
/// session. The app's own, so a check goes on after the sender screen has closed and a problem found then reaches the
/// banner. Nothing is stored: a restart forgets every result.
@MainActor
final class ShareLinkPlayChecker: ObservableObject {
    static let shared = ShareLinkPlayChecker()

    private struct Job {
        let link: URL
        let title: String
        let packetBytes: Int
    }

    /// The outcome for each link made this session, by `ShareLinkPlayCheck.linkID(for:)`.
    @Published private(set) var outcomes: [String: ShareLinkPlayCheck.Outcome] = [:]
    /// Where a problem found with no sender screen showing goes: the app's warning banner. The sharing coordinator sets it.
    var showWarning: @MainActor (_ text: String, _ title: String) -> Void = { _, _ in }
    /// Where the Diagnostics line goes. Codes and counts only, never a URL, id or title.
    var recordDiagnostic: @MainActor (String, [String: String]) -> Void = { _, _ in }

    /// The app's own network view once `connect(to:)` has joined it; until then, one of its own.
    fileprivate(set) var connectivity = ConnectivityMonitor()
    private var readBudgets: [String: ShareLinkPlayCheck.ReadBudget] = [:]
    private var drawnLines: [String: Int] = [:]
    private var bannered: Set<String> = []
    private var queue = ShareLinkPlayCheck.Queue()
    private var jobs: [String: Job] = [:]
    private var runner: ShareLinkPlayCheckRunner?
    private var startedAt: ContinuousClock.Instant?
    private var timeLimit: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?

    /// A sender screen drew the line for this link, or took it away. A problem found while no screen draws its line goes
    /// to the banner, so it is never lost; one found while the line is drawn is read there and announced.
    func lineDrawn(_ id: String?) {
        guard let id else { return }
        drawnLines[id, default: 0] += 1
    }

    func lineHidden(_ id: String?) {
        guard let id, let count = drawnLines[id] else { return }
        drawnLines[id] = count > 1 ? count - 1 : nil
    }

    func isLineDrawn(for id: String) -> Bool { drawnLines[id] != nil }

    /// Whether the banner already said this link's problem, so the line is not announced as well.
    func bannerWasShown(for id: String) -> Bool { bannered.contains(id) }

    /// Starts the check for a link just made, or asks for it to wait. Returns the link's key for its line. The phone's
    /// network state is read first: the monitor's first report can lag the first link by a moment, and a check must not
    /// start on a guess that the phone is online.
    @discardableResult
    func check(link: URL, title: String, packetBytes: Int) -> String? {
        guard let id = ShareLinkPlayCheck.linkID(for: link) else { return nil }
        startWatchingTheNetworkAndTheBackground()
        jobs[id] = Job(link: link, title: title, packetBytes: packetBytes)
        Task { [weak self] in
            await self?.waitForFirstNetworkReport()
            self?.admit(id)
        }
        return id
    }

    private func waitForFirstNetworkReport() async {
        var waited = 0
        while !connectivity.hasReported, waited < 20 {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
    }

    private func admit(_ id: String) {
        guard jobs[id] != nil else { return }
        let network = ShareLinkPlayCheck.Network(isOnline: !connectivity.isOffline, isLowDataMode: connectivity.isConstrained)
        switch queue.request(linkID: id, network: network) {
        case .start:
            begin(id)
        case .wait(let replaced):
            if let replaced { jobs[replaced] = nil }
        case .alreadyKnown:
            break
        }
        publish()
    }

    private func startWatchingTheNetworkAndTheBackground() {
        connectivity.start()
        guard backgroundObserver == nil else { return }
        #if canImport(UIKit)
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.enteredBackground() }
        }
        #endif
    }

    private func publish() {
        outcomes = queue.sessions.mapValues(\.outcome).merging(seededOutcomes) { checked, _ in checked }
    }

    /// Outcomes set by `ShareLinkUITestSeed` for its made links, which no check reads (#6109). Empty in every real use.
    private var seededOutcomes: [String: ShareLinkPlayCheck.Outcome] = [:]

    /// Gives a seeded link its outcome at once, without loading anything. Returns the link's key, as `check` does.
    func seed(link: URL, outcome: ShareLinkPlayCheck.Outcome) -> String? {
        guard let id = ShareLinkPlayCheck.linkID(for: link) else { return nil }
        seededOutcomes[id] = outcome
        publish()
        return id
    }

    private func begin(_ id: String) {
        guard let job = jobs[id] else { return }
        startedAt = .now
        // One of each read for each link, however many times its check runs.
        let runner = ShareLinkPlayCheckRunner(
            link: job.link,
            allowRead: { [weak self] request in self?.allowRead(request, for: id) ?? false },
            noteLookupAnswer: { [weak self] body in self?.readBudgets[id, default: ShareLinkPlayCheck.ReadBudget()].noteLookupAnswer(body) },
            onEvent: { [weak self] event in self?.handle(event, for: id) }
        )
        self.runner = runner
        timeLimit?.cancel()
        timeLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ShareLinkPlayCheck.timeLimit))
            guard !Task.isCancelled else { return }
            self?.handle(.timedOut, for: id)
        }
        Task { await runner.start() }
    }

    private func allowRead(_ request: ShareLinkPlayCheck.ReadRequest, for id: String) -> Bool {
        readBudgets[id, default: ShareLinkPlayCheck.ReadBudget()].allow(request)
    }

    private func handle(_ event: ShareLinkPlayCheck.Event, for id: String) {
        guard queue.running == id else { return }
        let next = queue.apply(event, to: id)
        publish()
        guard queue.running != id else { return }
        finished(id)
        if let next { begin(next) }
    }

    /// The phone locked or the sender switched app: the check does no background work, so it ends here.
    private func enteredBackground() {
        let running = queue.running
        queue.enteredBackground()
        publish()
        if let running { finished(running) }
    }

    private func finished(_ id: String) {
        timeLimit?.cancel()
        timeLimit = nil
        runner?.stop()
        runner = nil
        guard let job = jobs[id], let outcome = queue.outcome(for: id) else { return }
        let milliseconds = startedAt.map { Int($0.duration(to: .now) / .milliseconds(1)) } ?? 0
        recordDiagnostic("share.playcheck", ShareLinkPlayCheck.diagnosticFields(for: outcome, milliseconds: milliseconds, packetBytes: job.packetBytes))
        if !isLineDrawn(for: id), let text = ShareLinkPlayCheck.bannerText(for: outcome, title: job.title) {
            bannered.insert(id)
            showWarning(text, job.title)
        }
    }
}

extension ShareLinkPlayChecker {
    /// Joins the checker to the app: a problem found with no sender screen showing becomes a warning banner, and every
    /// finished check leaves one Diagnostics line. The model is held weakly.
    func connect(to model: Gate1AppModel) {
        connectivity = model.connectivity
        showWarning = { [weak model] text, title in
            model?.presentFeedback(UserFeedbackEvent(kind: .warning, message: text).naming(title))
        }
        recordDiagnostic = { [weak model] kind, fields in
            model?.recordDeveloperDiagnostic(kind, fields)
        }
    }
}

/// The check's line under Share link (#4454): one element for VoiceOver, wrapping text, an icon that is never the only
/// signal. A problem has a heading and a remedy; every other line has only a heading.
struct ShareLinkPlayCheckLineView: View {
    let line: ShareLinkPlayCheck.Line
    let linkID: String?
    /// Counts as drawn only while scrolled into view, not merely while in the view tree (#5411).
    var inScrollingContent = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isScrolledIntoView = false

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(line.heading)
                    .font(line.kind == .warning ? .subheadline.weight(.semibold) : .subheadline)
                    .foregroundStyle(line.kind == .warning ? AppColors.warningText : AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let remedy = line.remedy {
                    Text(remedy)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.accessibilityLabel)
        .accessibilityIdentifier("build23.sender.share.link.playcheck")
        // The checker needs to know which link's line a screen is drawing, to send a problem to the banner when none is.
        .onAppear { if counts { ShareLinkPlayChecker.shared.lineDrawn(linkID) } }
        .onChange(of: linkID) { old, new in
            guard counts else { return }
            ShareLinkPlayChecker.shared.lineHidden(old)
            ShareLinkPlayChecker.shared.lineDrawn(new)
        }
        .onScrollVisibilityChange(threshold: 0.5) { visible in
            guard inScrollingContent, visible != isScrolledIntoView else { return }
            isScrolledIntoView = visible
            if visible {
                ShareLinkPlayChecker.shared.lineDrawn(linkID)
            } else {
                ShareLinkPlayChecker.shared.lineHidden(linkID)
            }
        }
        .onDisappear {
            guard counts else { return }
            ShareLinkPlayChecker.shared.lineHidden(linkID)
            // A late "not visible" after the line left the tree must not take the count down a second time.
            isScrolledIntoView = false
        }
    }

    /// Whether the line is counted as drawn now: always in the bar, only while scrolled into view in scrolling content.
    private var counts: Bool { !inScrollingContent || isScrolledIntoView }

    @ViewBuilder
    private var icon: some View {
        switch line.kind {
        case .checking:
            ProgressView().controlSize(.small)
        case .checked:
            Image(systemName: "checkmark.circle").foregroundStyle(AppColors.secondaryText).accessibilityHidden(true)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppColors.warningText).accessibilityHidden(true)
        case .notChecked:
            EmptyView()
        }
    }
}

/// The share text, readable from any thread (#5264). The sender writes it on the main actor; the share sheet's item
/// source reads it when iOS asks, and reading waits on nothing but the lock.
final class ShareLinkMessageBox: Sendable {
    private struct Contents {
        var text = ""
        var sentence = ""
        var card: ShareLinkMessageCard?
    }

    private let storage = OSAllocatedUnfairLock(initialState: Contents())

    init(text: String = "", sentence: String = "", card: ShareLinkMessageCard? = nil) {
        storage.withLock { $0 = Contents(text: text, sentence: sentence, card: card) }
    }

    /// The sentence, a blank line, then the whole link: what every destination but Messages gets (#3787).
    var text: String {
        get { storage.withLock { $0.text } }
        set { storage.withLock { $0.text = newValue } }
    }

    /// The sentence alone, for Messages when the link goes beside it as its own item with a card (#5625).
    var sentence: String {
        get { storage.withLock { $0.sentence } }
        set { storage.withLock { $0.sentence = newValue } }
    }

    /// The card Messages draws for the link, set when the link is made; nil while there is none (#5625).
    var card: ShareLinkMessageCard? {
        get { storage.withLock { $0.card } }
        set { storage.withLock { $0.card = newValue } }
    }

    /// Messages is the one destination that takes the link apart from the sentence: it draws the URL item's card from
    /// the phone's metadata (#5625). Everywhere else the two stay one text, so no app can keep one and drop the other.
    static func splitsLink(for activityType: UIActivity.ActivityType?) -> Bool {
        activityType == .message
    }

    /// What the text item hands a destination: the sentence alone when Messages gets the link as its own item.
    func textItem(for activityType: UIActivity.ActivityType?) -> String {
        storage.withLock { contents in
            Self.splitsLink(for: activityType) && contents.card != nil && !contents.sentence.isEmpty
                ? contents.sentence : contents.text
        }
    }
}

/// Writes the share text into its box (#5264): the sentence for the link the screen made, from the packet's facts and
/// the check's outcome, kept current as outcomes are published.
///
/// It reads outcomes only from the values its subscription delivers, never from the checker's property: a `@Published`
/// subscriber runs in the property's `willSet`, when the property still holds the old value, so reading it there
/// leaves the text one outcome behind and a check that finishes while the sheet is open never reaches the send.
@MainActor
final class ShareLinkMessageWriter {
    let box: ShareLinkMessageBox
    private var latest: [String: ShareLinkPlayCheck.Outcome] = [:]
    private var subscription: AnyCancellable?
    private var facts: ShareLinkMessage.Facts?
    private var kind: ShareLinkMessage.SharedKind?
    private var link: URL?
    private var linkID: String?
    /// The verdict of the screen's previous link, used while the newest link's own check reads as unknown.
    private var carried = ShareLinkMessage.CarriedVerdict()

    init(box: ShareLinkMessageBox = ShareLinkMessageBox(), outcomes: AnyPublisher<[String: ShareLinkPlayCheck.Outcome], Never>) {
        self.box = box
        subscription = outcomes.sink { [weak self] outcomes in
            self?.latest = outcomes
            self?.write()
        }
    }

    /// A new link is about to be made on the same selection; `previous` is the link the screen shows now. Its verdict
    /// carries over, and the box keeps the old text until the new link exists (nothing reads it while no sheet is open).
    func newLink(replacingLinkID previous: String?) {
        carried.newLink(replacing: previous.flatMap { latest[$0] })
        link = nil
        linkID = nil
    }

    /// The packet the link is made from has been read.
    func prepared(facts: ShareLinkMessage.Facts, isSpokenNote: Bool) {
        self.facts = facts
        kind = ShareLinkMessage.SharedKind(itemType: facts.itemType, isSpokenNote: isSpokenNote)
    }

    /// The link exists. Called before the sheet opens, so the sheet never sees an empty or stale text.
    func linkReady(_ url: URL, linkID: String?) {
        link = url
        self.linkID = linkID
        write()
    }

    /// The selection changed, so the previous link's verdict is about something else.
    func selectionChanged() {
        carried.clear()
    }

    private func write() {
        guard let link, let facts, let kind else { return }
        let playability = carried.playability(newest: linkID.flatMap { latest[$0] })
        box.sentence = ShareLinkMessage.chooseSentence(
            item: kind, notes: facts.notes, hasAudioOrPage: facts.hasAudioOrPage, playability: playability
        )
        box.text = ShareLinkMessage.text(
            for: link, item: kind, notes: facts.notes, hasAudioOrPage: facts.hasAudioOrPage, playability: playability
        )
    }
}

#if canImport(UIKit)
/// The share sheet's text item. It hands over the box's current text both as the placeholder and for whichever
/// destination is picked, so the sentence chosen from a check that finished while the sheet was open reaches the send.
final class ShareLinkMessageItemSource: NSObject, UIActivityItemSource {
    let box: ShareLinkMessageBox

    init(box: ShareLinkMessageBox) {
        self.box = box
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        box.text
    }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        box.textItem(for: activityType)
    }
}

struct ShareLinkActivityView: UIViewControllerRepresentable {
    let message: ShareLinkMessageBox
    /// The `.spokenmargins` file for an item with no web address: the same share, so one message holds both.
    let companionFile: URL?
    var onShared: () -> Void = {}

    func makeUIViewController(context: Context) -> UIActivityViewController {
        makeController()
    }

    /// The sheet itself, apart from SwiftUI's context so a test can check what it carries and what it reports.
    func makeController() -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: Self.activityItems(message: message, companionFile: companionFile), applicationActivities: nil)
        // The link item is there for Messages' card only; a reading list would get the sentence without the link.
        if message.card != nil { controller.excludedActivityTypes = [.addToReadingList] }
        controller.completionWithItemsHandler = { _, completed, _, _ in
            if completed { onShared() }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}

    /// What the sheet carries (#3787): one text holding the sentence and the link, served by an item source that reads
    /// the sender's box when asked (#5264), then the companion file if there is one. A test reads this;
    /// `UIActivityViewController` doesn't give its items back.
    /// With a card (#5625), the link also goes as its own item that only Messages takes, so Messages draws the episode's
    /// card from the phone instead of our generic page.
    static func activityItems(message: ShareLinkMessageBox, companionFile: URL?) -> [Any] {
        var items: [Any] = [ShareLinkMessageItemSource(box: message)]
        if let card = message.card { items.append(ShareLinkCardItemSource(box: message, card: card)) }
        if let companionFile { items.append(SpokenMarginsPackageActivityItem(packageURL: companionFile)) }
        return items
    }
}
#endif

#endif
