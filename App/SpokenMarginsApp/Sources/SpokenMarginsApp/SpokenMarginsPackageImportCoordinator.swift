import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing

/// The "review, confirm, place a shared packet" flow, moved out of `Gate1AppModel+PackageImport.swift` (T5, #963).
/// It owns the three pieces of import state and everything that touches the packet's files; the model keeps
/// forwarders under today's names, the four task launch shells, and the publication of the state to views.
///
/// The coordinator reaches the app only through `Environment`, so its tests run with a real SQLite store and real
/// packet files but without a `Gate1AppModel`.
/// - Success keeps `SpokenMargins/IncomingPackages/<uuid>/assets` while any imported layer or Margin names it. The
///   folder is removed by `cancel`, a failed stage, duplicate staging, a Listening Map import, and the end of a
///   confirm that saved nothing naming it, such as a resend or repair with nothing new (#3409); by permanent delete,
///   for the folders the deleted item's rows named (#3406); and by the launch sweep for a folder an app kill left
///   behind (#2154). Every one of them goes through `IncomingPackageSweep`, so none removes a folder an imported layer
///   or Margin still names, and none removes a folder a review, restore or stage owns. The one removal outside the
///   sweep is the restore-audio task's own (`Gate1AppModel+PackageImport`): its folder is a private extraction no row
///   names, removed when the restore ends. The launch sweep reclaims it if the app is killed first.
/// - One review shows at a time (#2122). A packet opened while one is showing, or importing, waits behind it in
///   `PacketReviewQueue` and comes up when that one is imported or cancelled; it is never replaced or dropped.
/// - The file a packet was opened from is released (the Share inbox copy deleted) only when the packet is imported,
///   cancelled or already in the library, never when its review opens, so a packet survives the app being killed
///   before Import (#2123).
/// - `confirm` works on the review captured when it began. Its success ends only that review, and its error is
///   shown only while that review is still the one showing.
@MainActor
final class SpokenMarginsPackageImportCoordinator {
    /// Opens tapped share links into this flow (#488); the model reaches it as `shareLinkOpener`.
    let shareLinkOpener = ShareLinkOpener()
    /// The sheet that says a friend's link or file could not be opened (#3801); the model reaches it as `packetOpenFailures`.
    let openFailures = PacketOpenFailurePresenter()
    /// What the flow needs from the app. The live one is `Environment.live(model:)`.
    struct Environment {
        var requireStore: @MainActor () throws -> SQLiteSessionStore
        var applicationSupportDirectory: @MainActor () throws -> URL
        var bootstrapLibrary: @MainActor () -> Void
        var recordDiagnostic: @MainActor (_ key: String, _ value: String) -> Void
        var reportSuccess: @MainActor (String) -> Void
        var reportConfirmation: @MainActor (String) -> Void
        var reportFailureMessage: @MainActor (String) -> Void
        /// A friend's file that could not be opened, with the words of the failure sheet (#3801).
        var presentOpenFailure: @MainActor (PacketOpenFailureSheetContent) -> Void
        var reportFailure: @MainActor (_ error: Error, _ context: String) -> Void
        var openItem: @MainActor (String) -> Void
        /// Makes the imported item the open one: active id, item detail, then the item screen, in that order. The Library
        /// rows are already up to date (`refreshImportedLibrary` runs first), so this reads one item and no more (#2256).
        var showImportedItem: @MainActor (_ itemId: String, _ store: SQLiteSessionStore) throws -> Void
        var recordPacketImport: @MainActor (_ itemId: String?, _ packetId: String, _ marginCount: Int) -> Void
        var localAudiobookDigest: @MainActor (Item) -> String?
        var ownedAudiobookURL: @MainActor (Item) -> URL?
        var validatedLocalURL: @MainActor (_ itemId: String) -> URL?
        var registerRemoteDownload: @MainActor (_ itemId: String, _ remoteURL: URL) -> Void
        var resolvePodcastCommentary: @MainActor (_ itemId: String, _ localURL: URL) -> Void
        var acquirePodcast: @MainActor (SharedItemIdentity) async throws -> String
        var acquireArticle: @MainActor (SharedItemIdentity) async throws -> String
        var offlineLedger: @MainActor (_ store: SQLiteSessionStore, _ rootDirectory: URL) -> OfflineStorageLedger
        var summaryBridgeAssetID: @MainActor (_ itemId: String, _ proposalId: String, _ sceneId: String, _ suppliedAssetId: String?) -> String
        var selectedItemID: @MainActor () -> String
        var refreshSelectedItem: @MainActor () -> Void
        var prepareLocalAudioBridges: @MainActor (_ itemId: String) -> Void
        /// True once, when a UI test forces the first shared source to miss.
        var consumeForcedSourceMiss: @MainActor () -> Bool
        /// The views' copy of the state. Called synchronously, once per change, in the order the changes happen.
        var publishReview: @MainActor (SpokenMarginsPackageImportReview?) -> Void
        var publishIsImporting: @MainActor (Bool) -> Void
        var publishError: @MainActor (String?) -> Void
        /// Saves a shared Listening Map for a text item and tells a running session about it. Nil saves straight to the store.
        var attachListeningMap: (@MainActor (ListeningMap) async throws -> Void)? = nil
        /// True while a Margin is being recorded or written: the listener's position is held (`recordingNavigationIsLocked`).
        var navigationIsLocked: @MainActor () -> Bool = { false }
        /// Brings the Library rows up to date with an item an import added, without opening it. It reads off the main
        /// thread and returns once the rows are on screen, so the callers after it can read them (#2256).
        var refreshImportedLibrary: @MainActor (_ store: SQLiteSessionStore) async throws -> Void = { _ in }
        /// Re-reads the open item off the main thread, so its friend cards and Margins show an answer that a reply box's
        /// quiet import put on it (#4675). Nothing else changes: no navigation, no playback.
        var refreshSelectedItemQuietly: @MainActor () -> Void = {}
        /// Names main-thread work for the hang probe. `stage` no longer has any (#2510).
        var labels = MainThreadOperationLabels()
    }

    enum StageResult {
        /// `needsNewerApp`: the file is fine but uses something this version doesn't know, so the caller keeps
        /// it for the listener to open after updating (#1983).
        case rejected(needsNewerApp: Bool)
        case staged
        /// An already-imported listening package on owned audio. The caller launches the task that places it
        /// and removes `directory` when that task ends.
        case restoreAudio(RestoreAudio)
    }

    struct RestoreAudio {
        let item: Item
        let contents: VerifiedSpokenMarginsPackage
        let directory: URL
    }

    private let environment: Environment
    private var isAdoptingFromViews = false
    private var didSweepOrphanedFolders = false
    /// Folders handed to a restore-audio task that has not finished with them; the sweep leaves them alone.
    private var restoringFolders: Set<String> = []
    /// Folders `stage` has created and not yet handed to the queue, a restore or the bin. The sweep leaves them
    /// alone, so a stage that ever suspends between creating its folder and offering it cannot lose the folder
    /// to a sweep that listed it meanwhile.
    private var stagingFolders: Set<String> = []

    /// Told to the listener when a packet waits behind the one already showing (#2122).
    static let waitingMessage = "Another shared packet is waiting. It opens after you finish this one."

    private var queue = PacketReviewQueue<SpokenMarginsPackageImportReview>() {
        didSet {
            guard queue.showing?.id != oldValue.showing?.id, !isAdoptingFromViews else { return }
            environment.publishReview(queue.showing)
        }
    }
    var review: SpokenMarginsPackageImportReview? { queue.showing }
    private(set) var isImporting = false {
        didSet { if !isAdoptingFromViews { environment.publishIsImporting(isImporting) } }
    }
    private(set) var importError: String? {
        didSet { if !isAdoptingFromViews { environment.publishError(importError) } }
    }

    init(environment: Environment) {
        self.environment = environment
        openFailures.cancelRunningOpen = { [shareLinkOpener] in shareLinkOpener.cancel() }
    }

    // MARK: Background staging

    /// Stages started from entry points that cannot wait (a system URL, a Add Source return), by id so a finished
    /// one drops out. Tests wait on them with `waitForStaging`.
    private var launched: [UUID: Task<Void, Never>] = [:]

    func launch(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        launched[id] = Task { @MainActor [weak self] in
            await work()
            self?.launched[id] = nil
        }
    }

    func waitForStaging() async {
        while let task = launched.values.first { await task.value; await Task.yield() }
    }

    func launchRefreshAfterAddingSource() {
        launch { [weak self] in await self?.refreshAfterAddingSource() }
    }

    // MARK: State written by the views

    /// The sheet binding (or a test) wrote the model's property. Keeps this copy in step without publishing it back,
    /// and without the cleanup `cancel()` does: a bare write of nil has never removed the extraction folder.
    func adoptReviewFromViews(_ value: SpokenMarginsPackageImportReview?) {
        guard value?.id != review?.id else { return }
        isAdoptingFromViews = true
        queue.replaceShowing(with: value)
        isAdoptingFromViews = false
    }

    func adoptIsImportingFromViews(_ value: Bool) {
        guard value != isImporting else { return }
        isAdoptingFromViews = true
        isImporting = value
        isAdoptingFromViews = false
    }

    func adoptErrorFromViews(_ value: String?) {
        guard value != importError else { return }
        isAdoptingFromViews = true
        importError = value
        isAdoptingFromViews = false
    }

    // MARK: Stage

    /// Creates `root`, copies the packet into it and reads the archive, on a background thread (#2510). The same
    /// steps in the same order as before; only the thread changes. The caller holds the security-scoped access to
    /// `sourceURL` for the whole call, and removes `root` itself if this throws.
    nonisolated private static func copyAndRead(from sourceURL: URL, into root: URL) async throws -> VerifiedSpokenMarginsPackage {
        try await Task.detached(priority: .userInitiated) {
            let copiedPackage = root.appending(path: "package.spokenmargins")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceURL, to: copiedPackage)
            return try SpokenMarginsPackageArchive.read(
                from: copiedPackage,
                extractingAssetsTo: root.appending(path: "assets", directoryHint: .isDirectory)
            )
        }.value
    }

    /// Copies the packet into its own folder under Application Support, verifies it and either opens an item it
    /// already belongs to or shows it for review. `releaseSource` runs once the packet no longer needs the file it
    /// came from: now for a packet already in the library, otherwise when its review is imported or cancelled. A
    /// rejected packet never calls it; the caller decides what happens to that file.
    ///
    /// The Library is searched for the packet's item, and for an earlier import of it, off the main actor (#2507):
    /// matching hashes every item's text. The copy of the packet and the read of its archive run off the main actor
    /// too (#2510): both scale with the packet. The staging folder is registered in `stagingFolders` from its creation to the end of the call,
    /// so the launch sweep and a second `stage` that runs while this one waits leave it alone.
    func stage(
        from sourceURL: URL, announcesRejection: Bool = true, shownOnAnEarlierLaunch: Bool = false,
        shareLinkId: String? = nil,
        releaseSource: (@MainActor () -> Void)? = nil
    ) async -> StageResult {
        var workingDirectory: URL?
        do {
            environment.bootstrapLibrary()
            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }
            let root = try environment.applicationSupportDirectory()
                .appending(path: "SpokenMargins/IncomingPackages/\(UUID().uuidString)", directoryHint: .isDirectory)
            workingDirectory = root
            stagingFolders.insert(root.lastPathComponent)
            defer { stagingFolders.remove(root.lastPathComponent) } // by then queue, restoringFolders or the bin owns it
            let copiedPackage = root.appending(path: "package.spokenmargins")
            let contents = try await Self.copyAndRead(from: sourceURL, into: root)
            guard let digest = contents.manifest.contentDigest else {
                throw SpokenMarginsPackageArchiveError.invalidDigest
            }
            let store = try environment.requireStore()
            let duplicate = try await lookUpDuplicate(digest: digest, store: store)
            let duplicateCheck = duplicate.check
            if case .alreadyImported(let itemId) = duplicateCheck {
                // The item's screen is the answer; nothing more is said (#3291). A link this arrived through is still
                // kept, so a packet first opened from a file can be reported from its link (#2846).
                if let shareLinkId {
                    _ = try? await StoreReader(store).read { store in
                        try ImportedMarginResends.rememberShareLink(shareLinkId, onLayerWithDigest: digest, repository: store)
                    }
                }
                environment.openItem(itemId)
                releaseSource?()
                if let item = duplicate.item, item.mediaType == "audiobook" {
                    restoringFolders.insert(root.lastPathComponent)
                    return .restoreAudio(RestoreAudio(item: item, contents: contents, directory: root))
                }
                if let localURL = environment.validatedLocalURL(itemId) {
                    environment.resolvePodcastCommentary(itemId, localURL)
                }
                environment.recordDiagnostic("lastSpokenMarginsPackageImport", "duplicate:\(digest)")
                await removeFolderIfNothingNamesIt(root) // the duplicate's copy and extracted assets (#2510)
                return .staged
            }
            var staged = try await makeReview(packageURL: copiedPackage, extractionDirectory: root, contents: contents,
                                              store: store, releaseSource: releaseSource, shareLinkId: shareLinkId)
            // Decided once, on arrival: a review re-matched after Add Source keeps the sheet the listener is in.
            staged.opensDirectly = SharedPacketArrival.route(
                isListeningMap: staged.isListeningMap, requiresRecipientItem: staged.requiresRecipientItem,
                shownOnAnEarlierLaunch: shownOnAnEarlierLaunch) == .openItem
            if review == nil { importError = nil }
            if case .waiting = queue.offer(staged) {
                environment.recordDiagnostic("lastSpokenMarginsPackageImport", "queued:\(digest)")
                environment.reportConfirmation(Self.waitingMessage)
                return .staged
            }
            environment.recordDiagnostic("lastSpokenMarginsPackageImport",
                duplicateCheck == .review(isRepair: true) ? "repair_previewed:\(digest)" : "previewed:\(digest)")
            return .staged
        } catch {
            if let workingDirectory { await removeFolderIfNothingNamesIt(workingDirectory) } // (#2510)
            // The caller went away while the Library was searched (a replaced share link): nothing to tell the listener.
            if error is CancellationError { return .rejected(needsNewerApp: false) }
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "rejected:\(SharedMarginsImportMessage.diagnosticDetail(error))")
            // A kept file is tried again at launch; the caller says when the listener has already been told.
            if announcesRejection {
                // A file the archive refuses gets the failure sheet; other staging failures keep the banner (#3801).
                if let archiveError = error as? SpokenMarginsPackageArchiveError {
                    environment.presentOpenFailure(PacketOpenFailureSheetContent(archiveError.listenerOutcome))
                } else {
                    environment.reportFailureMessage(SharedMarginsImportMessage.userFacing(error))
                }
            }
            return .rejected(needsNewerApp: (error as? SpokenMarginsPackageArchiveError)?.listenerOutcome == .needsNewerApp)
        }
    }

    // MARK: Quiet import (#4675)

    /// A reply box's answer (`docs/design/reply-mailbox.md` piece 7): the `stage` and `confirm` steps with none of their
    /// output. It never offers the packet to the review queue and never shows the waiting message, the duplicate-open,
    /// the imported item, confirm's banners, the open-failure sheet or a restore: banner C, which the reply box
    /// coordinator builds from the outcome, is the only thing the listener sees. It never touches playback. Only an
    /// answer the matcher places on the record's shared item gets in (`ReplyBoxQuietImport`); anything else is a silent
    /// drop with a Diagnostics line. The caller owns `sourceURL` and removes it afterwards.
    func stageQuietly(from sourceURL: URL, for record: ReplyBoxRecord) async -> ReplyBoxImportOutcome {
        guard !Task.isCancelled else { return .notNow }
        environment.bootstrapLibrary()
        guard let store = try? environment.requireStore(),
              let support = try? environment.applicationSupportDirectory() else { return .notNow }
        let root = support.appending(path: "SpokenMargins/IncomingPackages/\(UUID().uuidString)", directoryHint: .isDirectory)
        stagingFolders.insert(root.lastPathComponent)
        defer { stagingFolders.remove(root.lastPathComponent) }
        func drop(_ reason: ReplyBoxAdmission.DropReason, _ detail: String) async -> ReplyBoxImportOutcome {
            environment.recordDiagnostic("lastReplyBoxImport", "dropped:\(reason.code):\(detail)")
            await removeFolderIfNothingNamesIt(root)
            return .dropped(reason)
        }
        let contents: VerifiedSpokenMarginsPackage
        do {
            contents = try await Self.copyAndRead(from: sourceURL, into: root)
        } catch {
            if error is CancellationError { await removeFolderIfNothingNamesIt(root); return .notNow }
            return await drop(.unreadable, SharedMarginsImportMessage.diagnosticDetail(error))
        }
        do {
            guard let digest = contents.manifest.contentDigest else { return await drop(.unreadable, "no_digest") }
            var earlier: ReplyBoxQuietImport.EarlierImport?
            if case .alreadyImported(let itemId) = try await lookUpDuplicate(digest: digest, store: store).check,
               let layerId = try await StoreReader(store).read({ try $0.loadImportedCommentaryLayer(packageDigest: digest)?.id }) {
                earlier = ReplyBoxQuietImport.EarlierImport(layerId: layerId, itemId: itemId)
            }
            var matchingItemId: String?
            if earlier == nil { matchingItemId = try await lookUpSourceMatch(for: contents, store: store).itemId }
            let review = SpokenMarginsPackageImportReview(
                packageURL: root.appending(path: "package.spokenmargins"), extractionDirectory: root,
                contents: contents, matchingItemId: matchingItemId
            )
            let decision = ReplyBoxQuietImport.decide(
                record: record, earlier: earlier, matchingItemId: matchingItemId, isListeningMap: review.isListeningMap,
                requiresRecipientItem: review.requiresRecipientItem,
                parentPackageDigests: contents.conversations.flatMap { $0.replies.map(\.parentPackageDigest) }
            )
            let itemId: String
            switch decision {
            case .drop(let reason):
                return await drop(reason, digest)
            case .alreadyIn(let layerId):
                await removeFolderIfNothingNamesIt(root)
                let title = try? await StoreReader(store).read { try $0.loadItem(id: record.itemId).title }
                return .imported(ReplyBoxImported(
                    layerId: layerId, senderLabel: contents.manifest.senderDisplayLabel, itemTitle: title ?? "", newMarginCount: 0))
            case .importOnto(let shared):
                itemId = shared
            }
            guard !Task.isCancelled else { await removeFolderIfNothingNamesIt(root); return .notNow }
            let committed = try await commit(contents, itemId: itemId, shareLinkId: nil, store: store)
            // From here the answer is in the Library: whatever happens next, a cancellation included, the outcome is
            // `.imported`. Returning `.notNow` would leave the post for the next check, which finds it already in
            // (`newMarginCount` 0), and banner C would never say it arrived.
            // The Library row's new-Margins dot and the open item's cards; nothing opens and nothing plays.
            try? await environment.refreshImportedLibrary(store)
            if environment.selectedItemID() == itemId { environment.refreshSelectedItemQuietly() }
            do {
                if let item = committed.item, let admission = committed.localAudioAdmission {
                    try await placeOnOwnedAudio(item, contents: contents, admission: admission)
                } else if let localURL = environment.validatedLocalURL(itemId) {
                    environment.resolvePodcastCommentary(itemId, localURL)
                }
            } catch {
                // The Margins are saved; placing them on the listener's own audio can be done again by a restore.
                let detail = error is CancellationError ? "cancelled" : SafeErrorText.describe(error)
                environment.recordDiagnostic("lastReplyBoxImportPlacement", "not_placed:\(committed.layerId):\(detail)")
            }
            environment.recordDiagnostic("lastReplyBoxImport", "imported:\(committed.layerId):\(committed.newMarginCount)")
            await removeFolderIfNothingNamesIt(root)
            return .imported(ReplyBoxImported(
                layerId: committed.layerId, senderLabel: contents.manifest.senderDisplayLabel,
                itemTitle: committed.item?.title ?? "", newMarginCount: committed.newMarginCount
            ))
        } catch {
            if error is CancellationError { await removeFolderIfNothingNamesIt(root); return .notNow }
            return await drop(.rejected, SafeErrorText.describe(error))
        }
    }

    /// A book club post (#1799, Design "Imports"): like a reply box's answer, quiet, with no review, sheet, navigation
    /// or playback. Unlike an answer it may land on any item: one the matcher finds, or a new one from the text the
    /// packet carries, so the item arrives in the Library with the unread dot. A Listening Map, which would need the
    /// review sheet, is a drop; a post on a book the listener supplies, or on an episode or article that would have to
    /// be fetched, waits until the listener has it (`ClubImportPlacement.itemSource`, #5827). It merges only into
    /// layers this club owns. The caller owns `sourceURL` and removes it afterwards.
    func stageClubPost(from sourceURL: URL, for record: ClubRecord) async -> ClubImportOutcome {
        guard !Task.isCancelled else { return .notNow }
        environment.bootstrapLibrary()
        guard let store = try? environment.requireStore(),
              let support = try? environment.applicationSupportDirectory() else { return .notNow }
        let root = support.appending(path: "SpokenMargins/IncomingPackages/\(UUID().uuidString)", directoryHint: .isDirectory)
        stagingFolders.insert(root.lastPathComponent)
        defer { stagingFolders.remove(root.lastPathComponent) }
        func drop(_ reason: ClubDropReason, _ detail: String) async -> ClubImportOutcome {
            environment.recordDiagnostic("lastClubImport", "dropped:\(reason.code):\(detail)")
            await removeFolderIfNothingNamesIt(root)
            return .dropped(reason)
        }
        let contents: VerifiedSpokenMarginsPackage
        do {
            contents = try await Self.copyAndRead(from: sourceURL, into: root)
        } catch {
            if error is CancellationError { await removeFolderIfNothingNamesIt(root); return .notNow }
            return await drop(.unreadable, SharedMarginsImportMessage.diagnosticDetail(error))
        }
        let senderId = SenderID.valid(contents.senderIdentities.first?.senderId)
        let senderLabel = contents.manifest.senderDisplayLabel
        do {
            guard let digest = contents.manifest.contentDigest else { return await drop(.unreadable, "no_digest") }
            let reader = StoreReader(store)
            let earlier = try await reader.read { try $0.loadImportedCommentaryLayer(packageDigest: digest) }
            let clubs = (try? await reader.read { try $0.loadClubs() }) ?? []
            if let earlier, earlier.deletedAt == nil, let itemId = earlier.itemId {
                // Already in, from an earlier fetch (before a Leave, too): the club takes that layer unless another owns it.
                await removeFolderIfNothingNamesIt(root)
                return .imported(ClubImported(
                    layerId: ClubImportPlacement.claimedLayerId(.duplicate(existingLayerId: earlier.id), record: record, otherClubs: clubs),
                    packageDigest: digest, itemId: itemId, senderId: senderId, senderLabel: senderLabel, newMarginCount: 0
                ))
            }
            let matchingItemId = try await lookUpSourceMatch(for: contents, store: store).itemId
            if let senderId, senderId == HiddenSendersKeeper.clubSenderID(clubId: record.clubId) {
                // The listener's own post, met again after Leave and joining again: theirs, never a friend's.
                await removeFolderIfNothingNamesIt(root)
                return .imported(ClubImported(
                    layerId: nil, packageDigest: digest, itemId: matchingItemId ?? "", senderId: senderId,
                    senderLabel: senderLabel, newMarginCount: 0, isOwn: true
                ))
            }
            let review = SpokenMarginsPackageImportReview(
                packageURL: root.appending(path: "package.spokenmargins"), extractionDirectory: root,
                contents: contents, matchingItemId: matchingItemId
            )
            guard !review.isListeningMap else { return await drop(.needsReview, digest) }
            if review.requiresRecipientItem {
                // A book the listener supplies and doesn't have yet: the post waits and imports once their copy is in.
                environment.recordDiagnostic("lastClubImport", "waiting_for_item:\(digest)")
                await removeFolderIfNothingNamesIt(root)
                return .waitingForItem
            }
            let postItemId: String
            switch ClubImportPlacement.itemSource(
                matchingItemId: matchingItemId, transportKind: contents.manifest.itemTransport.kind,
                itemType: contents.manifest.item.itemType
            ) {
            case .existing(let itemId):
                postItemId = itemId
            case .embeddedText:
                guard !Task.isCancelled else { await removeFolderIfNothingNamesIt(root); return .notNow }
                postItemId = try await installEmbeddedItem(from: contents, store: store)
            case .waitForListenersCopy:
                environment.recordDiagnostic("lastClubImport", "waiting_for_item:\(digest)")
                await removeFolderIfNothingNamesIt(root)
                return .waitingForItem
            }
            guard !Task.isCancelled else { await removeFolderIfNothingNamesIt(root); return .notNow }
            let committed = try await commit(
                contents, itemId: postItemId, shareLinkId: nil, store: store,
                mergeScope: ClubImportPlacement.scope(for: record)
            )
            // From here the post is in the Library: whatever happens next, the outcome is `.imported`.
            let landed: ImportedCommentaryLayer? =
                (try? await reader.read { try $0.loadImportedCommentaryLayer(id: committed.layerId) }) ?? nil
            let landedItemId = landed?.itemId
            try? await environment.refreshImportedLibrary(store)
            let itemId = committed.item?.id ?? landedItemId
            if let itemId, environment.selectedItemID() == itemId { environment.refreshSelectedItemQuietly() }
            do {
                if let item = committed.item, let admission = committed.localAudioAdmission {
                    try await placeOnOwnedAudio(item, contents: contents, admission: admission)
                } else if let itemId, let localURL = environment.validatedLocalURL(itemId) {
                    environment.resolvePodcastCommentary(itemId, localURL)
                }
            } catch {
                let detail = error is CancellationError ? "cancelled" : SafeErrorText.describe(error)
                environment.recordDiagnostic("lastClubImportPlacement", "not_placed:\(committed.layerId):\(detail)")
            }
            environment.recordDiagnostic("lastClubImport", "imported:\(committed.layerId):\(committed.newMarginCount)")
            await removeFolderIfNothingNamesIt(root)
            guard let itemId else { return .dropped(.rejected) }
            // A new layer is the club's. A layer the listener deleted that held this same packet before is repaired in
            // place, and the club takes it unless another club owns it. A post whose Margins are all held in another
            // layer of the sender's leaves them there, so they count once (#1799, Design "Friend rows").
            let claimed = ClubImportPlacement.claimedLayerId(
                committed: committed.layerId, layerDigest: landed?.packageDigest, packetDigest: digest,
                record: record, otherClubs: clubs
            )
            return .imported(ClubImported(
                layerId: claimed,
                packageDigest: digest, itemId: itemId, senderId: senderId, senderLabel: senderLabel,
                newMarginCount: committed.newMarginCount
            ))
        } catch {
            if error is CancellationError { await removeFolderIfNothingNamesIt(root); return .notNow }
            return await drop(.rejected, SafeErrorText.describe(error))
        }
    }

    // MARK: Backup import (#4719)

    /// One packet from the web's "Back up all Margins" `.zip`: the `stage` and `confirm` steps with no sheet, no
    /// navigation, no playback and no banner of their own, so a backup of thirty episodes is one step and one summary
    /// (`MarginsBackupImport`). A packet already in the Library adds nothing. A packet that needs the listener (its source
    /// isn't in the packet and can't be fetched, it is a Listening Map, or it is an audiobook's packet already in, whose
    /// audio a restore places) comes back `.needsReview`, and the caller stages it after the summary. Opening the backup
    /// is the listener's action, so an episode or article is fetched as a tapped packet's would be. The caller owns
    /// `sourceURL` and removes it afterwards.
    func stageFromBackup(
        from sourceURL: URL, name: String, owner: @MainActor () async -> MarginsBackupOwner
    ) async -> MarginsBackupImportOutcome {
        // A review the listener is importing commits too; `commit` takes one writer at a time (#2509).
        while isImporting {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return .failed(title: name, reason: "The import was stopped.") }
        }
        environment.bootstrapLibrary()
        guard let store = try? environment.requireStore(),
              let support = try? environment.applicationSupportDirectory() else {
            return .failed(title: name, reason: "The Library isn’t open yet. Open the backup again in a moment.")
        }
        let root = support.appending(path: "SpokenMargins/IncomingPackages/\(UUID().uuidString)", directoryHint: .isDirectory)
        stagingFolders.insert(root.lastPathComponent)
        defer { stagingFolders.remove(root.lastPathComponent) }
        let contents: VerifiedSpokenMarginsPackage
        do {
            contents = try await Self.copyAndRead(from: sourceURL, into: root)
        } catch {
            await removeFolderIfNothingNamesIt(root)
            environment.recordDiagnostic("lastBackupPacketImport", "rejected:\(SharedMarginsImportMessage.diagnosticDetail(error))")
            return .failed(title: name, reason: SharedMarginsImportMessage.userFacing(error))
        }
        let title = contents.manifest.item.title.isEmpty ? name : contents.manifest.item.title
        do {
            guard let digest = contents.manifest.contentDigest else { throw SpokenMarginsPackageArchiveError.invalidDigest }
            // Before the duplicate check: a packet an earlier build added as a friend's still becomes the listener's (#7233).
            if OwnMarginBackupRestore.mayBeOwn(contents) {
                switch await owner() {
                case .friends: break
                case .leaveOut:
                    await removeFolderIfNothingNamesIt(root)
                    return .leftOut
                case .mine:
                    let outcome = try await restoreOwn(contents, title: title, store: store, support: support)
                    await removeFolderIfNothingNamesIt(root)
                    return outcome
                }
            }
            let duplicate = try await lookUpDuplicate(digest: digest, store: store)
            if case .alreadyImported(let existingItemId) = duplicate.check {
                await removeFolderIfNothingNamesIt(root)
                environment.recordDiagnostic("lastBackupPacketImport", "duplicate:\(digest)")
                // An audiobook's packet places its Margins on the listener's own audio again, which `stage` does.
                return duplicate.item?.mediaType == "audiobook" ? .needsReview : .alreadyIn(itemId: existingItemId)
            }
            let matchingItemId = try await lookUpSourceMatch(for: contents, store: store).itemId
            let review = SpokenMarginsPackageImportReview(
                packageURL: root.appending(path: "package.spokenmargins"), extractionDirectory: root,
                contents: contents, matchingItemId: matchingItemId
            )
            if review.isListeningMap || review.requiresRecipientItem {
                // The sheet that asks for the source, or shows the map, comes up as for any packet opened by itself.
                await removeFolderIfNothingNamesIt(root)
                return .needsReview
            }
            let itemId: String
            switch PackageImportPolicy.itemSource(
                matchingItemId: matchingItemId, transportKind: contents.manifest.itemTransport.kind,
                itemType: contents.manifest.item.itemType
            ) {
            case .existing(let matchingId): itemId = matchingId
            case .embeddedText: itemId = try await installEmbeddedItem(from: contents, store: store)
            case .acquirePodcast: itemId = try await environment.acquirePodcast(contents.manifest.item)
            case .acquireArticle: itemId = try await environment.acquireArticle(contents.manifest.item)
            }
            let committed = try await commit(contents, itemId: itemId, shareLinkId: nil, store: store)
            // From here the Margins are in the Library: the Library rows update; nothing opens and nothing plays.
            try? await environment.refreshImportedLibrary(store)
            if environment.selectedItemID() == itemId { environment.refreshSelectedItemQuietly() }
            do {
                if let item = committed.item, item.media?.sourceType == .remoteStream,
                   let rawURL = item.media?.url, let remoteURL = URL(string: rawURL) {
                    environment.registerRemoteDownload(itemId, remoteURL)
                }
                if let item = committed.item, let admission = committed.localAudioAdmission {
                    try await placeOnOwnedAudio(item, contents: contents, admission: admission)
                } else if let localURL = environment.validatedLocalURL(itemId) {
                    environment.resolvePodcastCommentary(itemId, localURL)
                }
            } catch {
                // The Margins are saved; placing them on the listener's own audio can be done again by a restore.
                environment.recordDiagnostic("lastBackupPacketPlacement", "not_placed:\(committed.layerId):\(SafeErrorText.describe(error))")
            }
            environment.recordDiagnostic("lastBackupPacketImport", "imported:\(committed.layerId):\(committed.newMarginCount)")
            await removeFolderIfNothingNamesIt(root)
            return .added(itemId: itemId, newMarginCount: committed.newMarginCount)
        } catch {
            await removeFolderIfNothingNamesIt(root)
            environment.recordDiagnostic("lastBackupPacketImport", "failed:\(SafeErrorText.describe(error))")
            return .failed(title: title, reason: SharedMarginsImportMessage.userFacing(error))
        }
    }

    /// One backup packet the listener says is theirs: their own Margins on the Library item it is about
    /// (`OwnMarginBackupRestore`). The item is found or fetched as for any packet. One that can't be is reported, never
    /// staged for the usual sheet, which would add these Margins as a friend's.
    private func restoreOwn(
        _ contents: VerifiedSpokenMarginsPackage, title: String, store: SQLiteSessionStore, support: URL
    ) async throws -> MarginsBackupImportOutcome {
        let matchingItemId = try await lookUpSourceMatch(for: contents, store: store).itemId
        let transport = contents.manifest.itemTransport.kind
        let itemId: String
        switch PackageImportPolicy.itemSource(
            matchingItemId: matchingItemId, transportKind: transport, itemType: contents.manifest.item.itemType
        ) {
        case .existing(let matchingId): itemId = matchingId
        case _ where matchingItemId == nil && transport == .recipientSupplied:
            return .failed(title: title, reason: "Add it to your Library, then open the backup again.")
        case .embeddedText: itemId = try await installEmbeddedItem(from: contents, store: store)
        case .acquirePodcast: itemId = try await environment.acquirePodcast(contents.manifest.item)
        case .acquireArticle: itemId = try await environment.acquireArticle(contents.manifest.item)
        }
        // The question, or the fetch, took a while: a review the listener is importing commits alone (#2509).
        while isImporting { try await Task.sleep(for: .milliseconds(200)) }
        let item = try await StoreReader(store).read { try $0.loadItem(id: itemId) }
        if item.mediaType == "audiobook" { _ = try await verifyLocalAudioForImport(item, contents: contents) }
        let audiobookDigest = environment.localAudiobookDigest(item)
        let restored = try await StoreReader(store).read { store in
            try OwnMarginBackupRestore.restore(
                contents, itemId: itemId,
                localItem: SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: audiobookDigest),
                repository: store, supportDirectory: support)
        }
        try? await environment.refreshImportedLibrary(store)
        if environment.selectedItemID() == itemId { environment.refreshSelectedItemQuietly() }
        if item.media?.sourceType == .remoteStream, let rawURL = item.media?.url, let remoteURL = URL(string: rawURL) {
            environment.registerRemoteDownload(itemId, remoteURL)
        }
        environment.recordDiagnostic("lastBackupPacketImport", "own:\(restored.added):\(restored.kept)")
        return restored.added > 0
            ? .added(itemId: itemId, newMarginCount: restored.added) : .alreadyIn(itemId: itemId)
    }

    /// The model's restore-audio task: places an already-imported listening package on the listener's audio.
    func restoreAudio(_ restore: RestoreAudio) async {
        defer { restoringFolders.remove(restore.directory.lastPathComponent) }
        do {
            try await placeOnOwnedAudio(
                restore.item, contents: restore.contents,
                admission: verifyLocalAudioForImport(restore.item, contents: restore.contents))
            environment.reportSuccess("Restored this listening package. Playback has not started.")
        } catch {
            environment.reportFailure(error, "Restoring listening package failed")
        }
    }

    // MARK: Launch sweep

    /// Removes the staged folders an app kill left behind (#2154): each launch reopens a packet that waits in the
    /// Share inbox into a fresh folder, so the one the killed run made would otherwise stay for good. It runs once,
    /// before the first stage of the run, and leaves any folder a review or restore here owns and any folder an
    /// imported layer or Margin names (those play from it). It opens the Library only when a folder is there to
    /// check, and tries again if the Library won't open.
    ///
    /// The directory listing and the removals run on a background thread (#2507, #2510), so the call returns at
    /// once and a staged packet may be opened while it works. The sweep lists the folders first, and only those it
    /// listed are candidates; the folders a review or restore owns are read on the main actor after the listing,
    /// so a packet staged in the meantime is either in the listing and owned, or not in it and never touched.
    /// That is safe only because `stage` registers its folder in `stagingFolders` from the moment it creates it
    /// until the queue, a restore or the bin owns it, and the sweep keeps those too. `stage` is async since #2507, so
    /// it suspends between the two while the Library is searched; do not drop that set.
    func sweepOrphanedFoldersOnce() {
        guard !didSweepOrphanedFolders, sweepTask == nil,
              let support = try? environment.applicationSupportDirectory() else { return }
        let incoming = support.appending(path: "SpokenMargins/IncomingPackages", directoryHint: .isDirectory)
        sweepTask = Task { [weak self] in
            await self?.sweepOrphanedFolders(in: incoming)
            self?.sweepTask = nil
        }
    }

    /// The folders a review, a restore or a `stage` in flight owns. No sweep, launch or delete-time, removes these (#3406).
    var foldersInUse: Set<String> {
        let owned = Set(([queue.showing].compactMap { $0 } + queue.waiting).map { $0.extractionDirectory.lastPathComponent })
        return owned.union(restoringFolders).union(stagingFolders)
    }

    /// The running sweep, so a test (or a caller that must not stage until it ends) can wait for it.
    private(set) var sweepTask: Task<Void, Never>?

    private func sweepOrphanedFolders(in incoming: URL) async {
        let listed = (try? await Gate1AppModel.offMain {
            ((try? FileManager.default.contentsOfDirectory(atPath: incoming.path)) ?? []).filter { UUID(uuidString: $0) != nil }
        }) ?? []
        // Nothing staged before: leave the Library closed, as it is on most launches.
        guard !listed.isEmpty else { didSweepOrphanedFolders = true; return }
        // Opening the store first would skip the root view's bootstrap, as in `stage`.
        environment.bootstrapLibrary()
        guard let store = try? environment.requireStore() else { return }
        didSweepOrphanedFolders = true
        let keeping = foldersInUse
        let candidates = Set(listed)
        let outcome = try? await Gate1AppModel.offMain {
            IncomingPackageSweep.sweep(directory: incoming, keeping: keeping, only: candidates, store: store)
        }
        if let outcome, !outcome.removed.isEmpty {
            environment.recordDiagnostic("lastIncomingPackageSweep", "removed:\(outcome.removed.count):kept:\(outcome.kept.count)")
        }
    }

    /// Once an import has finished, removes its working folder if no imported layer or Margin names it (#3409): a
    /// resend or repair with nothing new saves nothing that points at the fresh copy it extracted. The review has left
    /// the queue by now, so `foldersInUse` no longer holds it, and the check reads the Library after the import's rows
    /// are saved, so a folder any row names stays. The read and the removal run off the main actor. A failure keeps the
    /// folder; the next launch's sweep tries again.
    private func removeFolderIfNothingNamesIt(_ folder: URL) async {
        // No Library, no way to check: keep the folder. The next launch's sweep tries again.
        guard let store = try? environment.requireStore() else { return }
        let name = folder.lastPathComponent
        // The caller is the folder's owner and is done with it, so its own registration must not keep it.
        let keeping = foldersInUse.subtracting([name])
        let incoming = folder.deletingLastPathComponent()
        _ = try? await Gate1AppModel.offMain {
            FriendPacketFolders.removeIfUnused(folder: name, directory: incoming, keeping: keeping, store: store)
        }
    }

    // MARK: Cancel and re-match

    /// Closes the review at once and releases its source file; the folder goes after, off the main actor, and only
    /// if no imported Margin names it (a failed confirm can leave rows that do). The returned task ends when the
    /// folder check is done; callers may ignore it.
    @discardableResult
    func cancel() -> Task<Void, Never>? {
        guard !isImporting, let review else { return nil }
        queue.finish(review.id)
        importError = nil
        review.releaseSource?()
        let folder = review.extractionDirectory
        return Task { [weak self] in await self?.removeFolderIfNothingNamesIt(folder) }
    }

    /// Reconciles a pending recipient-supplied package after Add Source returns. The search runs off the main
    /// actor; if the review was cancelled, replaced or started importing meanwhile, the answer is dropped.
    func refreshAfterAddingSource() async {
        guard let review,
              review.requiresRecipientItem,
              !isImporting else { return }
        do {
            let store = try environment.requireStore()
            let refreshed = try await makeReview(
                packageURL: review.packageURL, extractionDirectory: review.extractionDirectory,
                contents: review.contents, store: store, releaseSource: review.releaseSource,
                shareLinkId: review.shareLinkId
            )
            guard queue.isShowing(review.id), !isImporting else { return }
            queue.replaceShowing(with: refreshed)
            if refreshed.matchingItemId == nil {
                importError = refreshed.isListeningMap
                    ? "That source does not match what this map was made for yet. Add the same one or cancel."
                    : "That source does not match what this package describes yet. Add the same one or cancel the import."
            } else {
                importError = nil
                environment.reportConfirmation(refreshed.isListeningMap
                    ? "Source matched. Review the shared map before adding it."
                    : "Source matched. Review the shared Margins before importing.")
            }
        } catch {
            guard queue.isShowing(review.id) else { return }
            importError = SharedMarginsImportMessage.userFacing(error)
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "source_reconciliation_failed:\(SafeErrorText.describe(error))")
        }
    }

    // MARK: Confirm

    /// The synchronous half of confirming, run before the model launches its task. Returns the review the task
    /// must import, or nil when there is nothing to do.
    func beginConfirmation() -> SpokenMarginsPackageImportReview? {
        guard let review, !isImporting else { return nil }
        guard !review.requiresRecipientItem else {
            importError = "This package does not include the source. Add the matching source, then return to this pending import."
            return nil
        }
        isImporting = true
        importError = nil
        return review
    }

    /// The model's confirm task body. `review` is the one `beginConfirmation()` returned. Success ends that review
    /// and brings up the next waiting one; failure annotates it only while it is still the one showing (#2122).
    func confirm(_ review: SpokenMarginsPackageImportReview) async {
        do {
            let store = try environment.requireStore()
            if ListeningMapPacket.isMapPacket(review.contents.manifest) {
                try await confirmListeningMap(review, store: store)
                return
            }
            let itemId: String?
            switch PackageImportPolicy.itemSource(
                matchingItemId: review.matchingItemId,
                transportKind: review.contents.manifest.itemTransport.kind,
                itemType: review.contents.manifest.item.itemType
            ) {
            case .existing(let matchingId):
                itemId = matchingId
            case .embeddedText:
                itemId = try await installEmbeddedItem(from: review.contents, store: store)
            case .acquirePodcast:
                itemId = try await environment.acquirePodcast(review.contents.manifest.item)
            case .acquireArticle:
                itemId = try await environment.acquireArticle(review.contents.manifest.item)
            }
            // `isImporting` already keeps a second confirm, a cancel and a re-match out until this ends (#2509).
            let committed = try await commit(review.contents, itemId: itemId, shareLinkId: review.shareLinkId, store: store)
            let item = committed.item, localAudioAdmission = committed.localAudioAdmission
            var openingWaits = false
            if let itemId {
                openingWaits = try await presentImportedItem(itemId, store: store)
                if let item,
                   item.media?.sourceType == .remoteStream,
                   let rawURL = item.media?.url,
                   let remoteURL = URL(string: rawURL) {
                    environment.registerRemoteDownload(itemId, remoteURL)
                }
                if let item, let localAudioAdmission {
                    try await placeOnOwnedAudio(item, contents: review.contents, admission: localAudioAdmission)
                } else if let localURL = environment.validatedLocalURL(itemId) {
                    environment.resolvePodcastCommentary(itemId, localURL)
                }
            }
            queue.finish(review.id)
            isImporting = false
            review.releaseSource?()
            if let line = SharedPacketArrival.confirmation(
                ownCopiesCount: committed.ownCopiesCount, openingWaits: openingWaits, opensDirectly: review.opensDirectly,
                newMarginCount: committed.newMarginCount, itemHadFriendMargins: committed.itemHadFriendMargins,
                senderName: review.contents.manifest.senderDisplayLabel
            ) {
                environment.reportConfirmation(line)
            }
            await removeFolderIfNothingNamesIt(review.extractionDirectory)
        } catch {
            isImporting = false
            if queue.isShowing(review.id) { importError = SharedMarginsImportMessage.userFacing(error) }
            // Opening it directly failed: the sheet comes up with the error, for a retry or Cancel. The packet is kept.
            if review.opensDirectly, queue.isShowing(review.id) {
                var shown = review
                shown.opensDirectly = false
                queue.replaceShowing(with: shown) // the same review, so this publishes nothing by itself
                environment.publishReview(shown)
            }
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "failed:\(SafeErrorText.describe(error))")
            environment.reportFailure(error, "Shared Margins import failed")
        }
    }

    // MARK: Commit

    /// What a commit wrote, for the caller's announcement and placement.
    private struct CommittedImport {
        let item: Item?
        let localAudioAdmission: LocalAudioPacketAdmission?
        /// Whether a friend's Margins were already on the item, for "2 new Margins from Cole" (#3291).
        let itemHadFriendMargins: Bool
        let newMarginCount: Int
        /// How many Margins the import added when every one is a copy of the listener's own, else nil (#4910).
        let ownCopiesCount: Int?
        /// The layer the packet is now, new or the one an earlier import of it made.
        let layerId: String
    }

    /// The item, the duplicate check and the import commit, on a background thread (#2509). The caller keeps every other
    /// write out until this ends (`isImporting` for a review; the pickup runs one answer at a time), and the writes keep
    /// their order inside one step. `confirm` and the reply box's quiet import (#4675) both come through here.
    private func commit(
        _ contents: VerifiedSpokenMarginsPackage, itemId: String?, shareLinkId: String?, store: SQLiteSessionStore,
        mergeScope: ImportedMarginResends.MergeScope? = nil
    ) async throws -> CommittedImport {
        let reader = StoreReader(store)
        // A file, a link or a reply never folds into a book club's layers, and a club post only into its own (#1799).
        let scope: ImportedMarginResends.MergeScope
        if let mergeScope {
            scope = mergeScope
        } else {
            scope = try await reader.read { ClubImportPlacement.directScope(clubs: try $0.loadClubs()) }
        }
        let item: Item? = if let itemId { try await reader.read { try $0.loadItem(id: itemId) } } else { nil }
        let ownedAudiobookDigest = item.flatMap { environment.localAudiobookDigest($0) }
        var localAudioAdmission: LocalAudioPacketAdmission?
        if let item, item.mediaType == "audiobook" {
            localAudioAdmission = try await verifyLocalAudioForImport(item, contents: contents)
        }
        let itemText = item?.text
        // The listener's own Margins on the item, so their own copies coming back in a packet count neither as a friend's
        // Margins already there nor as new ones (#4910). A failed read counts as before and never stops the import.
        let before = try await reader.read { store -> (ownMargins: [Interjection], hadFriendMargins: Bool) in
            guard let itemId else { return ([], false) }
            if let read = try? PacketArrivalReading.beforeImport(itemId: itemId, store: store) { return read }
            return ([], try store.loadImportedCommentaryLayers(itemId: itemId).contains { $0.deletedAt == nil })
        }
        let itemHadFriendMargins = before.hadFriendMargins, ownMargins = before.ownMargins
        let (disposition, repairedLayerId) = try await reader.read { store -> (ImportedCommentaryImportDisposition, String?) in
            let localItem = item.map {
                SharedPacketItemMatcher.localIdentity(for: $0, ownedAudiobookDigest: ownedAudiobookDigest)
            }
            if let digest = contents.manifest.contentDigest,
               let existing = try store.loadImportedCommentaryLayer(packageDigest: digest) {
                try SpokenMarginsPackageImporter.repairAssociation(
                    existing: existing,
                    contents: contents,
                    itemId: itemId,
                    localItem: localItem,
                    itemText: itemText,
                    repository: store
                )
                // After the repair, which saves its own copy of the layer (#2846).
                try ImportedMarginResends.rememberShareLink(shareLinkId, onLayerWithDigest: digest, repository: store)
                return (.duplicate(existingLayerId: existing.id), existing.id)
            }
            return (try SpokenMarginsPackageImporter.importPackage(
                contents,
                itemId: itemId,
                localItem: localItem,
                itemText: itemText,
                shareLinkId: shareLinkId,
                repository: store,
                mergeScope: scope
            ), nil)
        }
        if let repairedLayerId, let itemId {
            environment.recordDiagnostic("lastSpokenMarginsPackageRepair", "reassociated:\(repairedLayerId):\(itemId)")
        }
        var newMarginCount = 0
        var ownCopiesCount: Int?
        let layerId: String
        switch disposition {
        case .duplicate(let existingLayerId):
            layerId = existingLayerId
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "duplicate_layer:\(existingLayerId)")
        case .imported(let importedLayerId, let interjectionIds):
            layerId = importedLayerId
            // What the offer can play, so the arrival says what the item's screen says (#3402). Nothing redraws the arrival,
            // so it waits for the voices if this count is what first asks. A failed read is no reason to fail a finished import.
            (newMarginCount, ownCopiesCount) = await WrittenMarginVoiceCoverage.shared.onceVoicesAreKnown {
                (try? await reader.read { store -> (Int, Int?)? in
                    guard let layer = try store.loadImportedCommentaryLayer(id: importedLayerId) else { return nil }
                    let saved = try store.loadImportedCommentaryInterjections(layerId: importedLayerId)
                    return (
                        SharedPacketArrival.newMarginCount(
                            importedIds: interjectionIds, saved: saved, layer: layer, ownMargins: ownMargins),
                        SharedPacketArrival.ownCopiesCount(
                            importedIds: interjectionIds, saved: saved, layer: layer, ownMargins: ownMargins))
                }) ?? (interjectionIds.count, nil)
            }
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "imported:\(importedLayerId):\(interjectionIds.count)")
            environment.recordPacketImport(itemId, contents.manifest.packageId, interjectionIds.count)
        }
        return CommittedImport(
            item: item, localAudioAdmission: localAudioAdmission, itemHadFriendMargins: itemHadFriendMargins,
            newMarginCount: newMarginCount, ownCopiesCount: ownCopiesCount, layerId: layerId
        )
    }

    // MARK: Opening the imported item

    /// The item an import finished while a Margin was being recorded or written. It opens once that Margin is saved or
    /// cancelled (`openDeferredItemIfReady`).
    private(set) var deferredItemId: String?
    /// The Library refresh that ran while the Margin held the opening failed, so the item may not be in the rows yet.
    /// The opening loads them first (#2256).
    private var deferredRowsFailedToLoad = false

    /// The one place an import turns into navigation (the audits on PR #3298). A Margin being recorded or written holds
    /// the listener's position, and an import can finish at any moment, after a fetch that took seconds, so no import
    /// moves the active item, the item detail or the screen while the lock is on. The item is still in the Library,
    /// and it opens when the lock lifts. Returns whether the opening waits.
    @discardableResult
    private func presentImportedItem(_ itemId: String, store: SQLiteSessionStore) async throws -> Bool {
        // The rows first, off the main thread, so the opening below is one item's read. The lock can be taken while
        // they load, so it is checked after, where the opening happens.
        var refreshFailure: Error?
        do { try await environment.refreshImportedLibrary(store) } catch { refreshFailure = error }
        guard environment.navigationIsLocked() else {
            deferredItemId = nil
            if let refreshFailure { throw refreshFailure }
            try environment.showImportedItem(itemId, store)
            return false
        }
        // The import is saved; a Library refresh that fails must not bring an error sheet up over the Margin.
        // The item opens when the lock lifts, with the rows this refresh loaded, or loads them then if it failed.
        deferredRowsFailedToLoad = refreshFailure != nil
        deferredItemId = itemId
        environment.recordDiagnostic("lastSpokenMarginsPackageOpen", "waiting_for_margin:\(itemId)")
        return true
    }

    /// Banner C's **Open** for one friend on one item (#4675): the item screen, as a finished import opens it, starting
    /// nothing. Under a Margin being recorded or written it waits like any import's opening.
    func openAnsweredItem(_ itemId: String) async {
        do {
            let store = try environment.requireStore()
            try await presentImportedItem(itemId, store: store)
        } catch {
            environment.reportFailure(error, "Opening the answer failed")
        }
    }

    /// Opens the item an import finished under a Margin, once nothing is being recorded or written. The root view asks
    /// whenever the lock changes.
    func openDeferredItemIfReady() {
        guard let itemId = deferredItemId, !environment.navigationIsLocked() else { return }
        if deferredRowsFailedToLoad {
            // The rows didn't load while the Margin was open: load them off the main thread, then ask again.
            deferredRowsFailedToLoad = false
            Task { @MainActor [weak self] in
                guard let self, let store = try? self.environment.requireStore() else { return }
                try? await self.environment.refreshImportedLibrary(store)
                self.openDeferredItemIfReady()
            }
            return
        }
        deferredItemId = nil
        do {
            let store = try environment.requireStore()
            try environment.showImportedItem(itemId, store)
            environment.recordDiagnostic("lastSpokenMarginsPackageOpen", "opened_after_margin:\(itemId)")
        } catch {
            environment.reportFailure(error, "Opening it after the Margin was saved failed")
        }
    }

    // MARK: Local audio

    private func verifyLocalAudioForImport(_ item: Item, contents: VerifiedSpokenMarginsPackage) async throws -> LocalAudioPacketAdmission {
        guard let url = environment.ownedAudiobookURL(item) else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("Local source audio is unavailable")
        }
        let actualDigest = try await Task.detached(priority: .utility) {
            try PodcastAnchorEvidenceGenerator.exactEditionSHA256(of: url)
        }.value
        return try LocalAudioPacketAdmission.admitted(
            contents,
            recipient: SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: environment.localAudiobookDigest(item)),
            itemId: item.id,
            actualDigest: actualDigest
        )
    }

    /// Exact maps project at the sender's times; a podcast packet on the listener's copy is placed like a download.
    private func placeOnOwnedAudio(_ item: Item, contents: VerifiedSpokenMarginsPackage, admission: LocalAudioPacketAdmission) async throws {
        if admission == .exactEdition { return try await activateImportedLocalAudioMaps(item: item, contents: contents) }
        if let url = environment.ownedAudiobookURL(item) { environment.resolvePodcastCommentary(item.id, url) }
    }

    private func activateImportedLocalAudioMaps(item: Item, contents: VerifiedSpokenMarginsPackage) async throws {
        let store = try environment.requireStore()
        let recipient = SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: environment.localAudiobookDigest(item))
        for proposal in contents.listeningMapProposals {
            let projection = try ExactLocalAudioImport.projection(
                proposal: proposal, source: contents.manifest.item, recipient: recipient, itemId: item.id
            )
            for scene in proposal.scenes where scene.summaryAssetId != nil {
                try await adoptSuppliedSummary(scene: scene, proposalId: proposal.id, itemId: item.id, contents: contents, store: store)
            }
            // Both rows go in one background step, in this order (#2509).
            try await StoreReader(store).read {
                try $0.savePortableListeningMapProposal(proposal, itemId: item.id)
                try $0.saveResolvedListeningMapProjection(projection)
            }
        }
        if environment.selectedItemID() == item.id { environment.refreshSelectedItem() }
        environment.prepareLocalAudioBridges(item.id)
    }

    private func adoptSuppliedSummary(
        scene: PortableListeningMapScene, proposalId: String, itemId: String,
        contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore
    ) async throws {
        guard let suppliedID = scene.summaryAssetId,
              let descriptor = contents.manifest.assets.first(where: { $0.id == suppliedID && $0.role == SpokenMarginsAssetRole.summaryVoice }),
              let sourceURL = contents.extractedAssetURLs[suppliedID],
              let checksum = descriptor.sha256, let byteCount = descriptor.byteCount else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("Supplied summary audio is unavailable")
        }
        let assetID = environment.summaryBridgeAssetID(itemId, proposalId, scene.id, suppliedID)
        let relativePath = "SpokenMargins/EpisodeMaps/\(PodcastAnchorEvidencePaths.safeComponent(itemId))/SummaryBridges/\(assetID).m4a"
        let support = try environment.applicationSupportDirectory()
        let destination = support.appending(path: relativePath)
        let ledger = environment.offlineLedger(store, support)
        let reservation = try await ledger.reserve(ownerId: assetID, byteCount: Int64(byteCount))
        do {
            try await Task.detached(priority: .utility) {
                guard try PodcastAnchorEvidenceGenerator.exactEditionSHA256(of: sourceURL) == checksum else {
                    throw SpokenMarginsPackageArchiveError.invalidAsset(suppliedID)
                }
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(contentsOf: sourceURL).write(to: destination, options: .atomic)
            }.value
            try await ledger.commit(reservationId: reservation.id, asset: OwnedOfflineAsset(
                id: assetID, itemId: itemId, category: .summaryBridge, relativePath: relativePath,
                byteCount: Int64(byteCount), checksumSHA256: checksum, isReproducible: false
            ))
        } catch {
            try? await ledger.release(reservationId: reservation.id)
            throw error
        }
    }

    // MARK: Items

    private func installEmbeddedItem(
        from contents: VerifiedSpokenMarginsPackage,
        store: SQLiteSessionStore
    ) async throws -> String {
        guard contents.manifest.itemTransport.kind == .embeddedText,
              let artifactID = contents.manifest.itemTransport.embeddedArtifactId,
              let embedded = contents.embeddedTextItems.first(where: { $0.id == artifactID }),
              let digest = contents.manifest.contentDigest else {
            throw SessionKitError.persistenceFailed("shared_embedded_item_is_unavailable")
        }
        let itemID = "item-shared-\(digest.prefix(20))"
        let item = Item(
            id: itemID,
            title: contents.manifest.item.title,
            mediaType: "text",
            text: embedded.text,
            externalReference: "shared-package:\(contents.manifest.packageId)",
            status: "ready",
            externalReferenceType: "spoken_margins_package"
        )
        try await StoreReader(store).read { try $0.seed(item: item) } // off the main actor (#2509)
        return itemID
    }

    private func makeReview(
        packageURL: URL, extractionDirectory: URL, contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore,
        releaseSource: (@MainActor () -> Void)?, shareLinkId: String? = nil
    ) async throws -> SpokenMarginsPackageImportReview {
        let found = try await lookUpSourceMatch(for: contents, store: store)
        var review = SpokenMarginsPackageImportReview(
            packageURL: packageURL, extractionDirectory: extractionDirectory,
            contents: contents, matchingItemId: found.itemId
        )
        review.releaseSource = releaseSource
        review.shareLinkId = shareLinkId
        review.replacesExistingMap = found.replacesExistingMap
        return review
    }

    /// Whether an earlier import of this packet still stands, read off the main actor with the item it stands on.
    private func lookUpDuplicate(digest: String, store: SQLiteSessionStore) async throws -> PackageDuplicateLookup {
        try await StoreReader(store).read { store in
            let existing = try store.loadImportedCommentaryLayer(packageDigest: digest)
            let check = PackageImportPolicy.duplicateCheck(
                existing: existing,
                loadItem: { try? store.loadItem(id: $0) },
                hasValidItemAssociation: { layer, item in
                    SharedPacketItemMatcher.layerHasValidItemAssociation(layer, item: item,
                        ownedAudiobookDigest: Self.ownedAudiobookDigest(for: item, store: store))
                })
            guard case .alreadyImported(let itemId) = check else { return PackageDuplicateLookup(check: check, item: nil) }
            return PackageDuplicateLookup(check: check, item: try? store.loadItem(id: itemId))
        }
    }

    /// The Library item a packet is about, and whether a map packet would replace the map that item has. Matching
    /// runs off the main actor (#2507), and reads each item without its text: the digests of the text the packet is
    /// compared by are kept beside the item, and hashed once for an item that has none yet (#2506). Only a PDF or EPUB
    /// map packet that no item's identity names reads the documents whole, to place its chapters on their text.
    private func lookUpSourceMatch(
        for contents: VerifiedSpokenMarginsPackage,
        store: SQLiteSessionStore
    ) async throws -> PackageSourceMatch {
        if environment.consumeForcedSourceMiss() {
            environment.recordDiagnostic("uiTestSharedSourceMiss", "forced_once")
            return PackageSourceMatch()
        }
        let found = try await StoreReader(store).read { store -> PackageSourceMatch in
            let rows = try store.listItemsForMatching(
                format: PortableArticleAnchorResolver.itemTextDigestFormat,
                needsDigests: SharedItemIdentityBuilder.isMatchedByItsText,
                digests: PortableArticleAnchorResolver.itemTextDigests)
            let items = rows.map(\.item)
            let digestsById = Dictionary(rows.compactMap { row in row.textDigests.map { (row.item.id, $0) } },
                                         uniquingKeysWith: { first, _ in first })
            guard let proposal = ListeningMapPacket.proposal(in: contents) else {
                // Replies go to the row holding the Margins they answer, whatever edition the friend heard (#5286).
                let parents = ReplyParentItemMatch.parents(in: contents.conversations)
                if !parents.isEmpty, let replied = ReplyParentItemMatch.itemId(
                    for: contents.manifest.item,
                    holdingParents: try store.itemIdsHoldingOwnMargins(sharedAs: parents),
                    among: items,
                    ownedAudiobookDigest: { Self.ownedAudiobookDigest(for: $0, store: store) },
                    textDigests: { digestsById[$0.id] }) {
                    return PackageSourceMatch(itemId: replied)
                }
                return PackageSourceMatch(itemId: SharedPacketItemMatcher.matchingItemId(
                    for: contents.manifest.item, among: items,
                    ownedAudiobookDigest: { Self.ownedAudiobookDigest(for: $0, store: store) },
                    textDigests: { digestsById[$0.id] }))
            }
            let packetItem = contents.manifest.item
            let match: ListeningMapPacketItemMatcher.Match
            if let id = ListeningMapPacketItemMatcher.identityMatch(
                packetItem: packetItem, among: items, textDigests: { digestsById[$0.id] }) {
                match = .item(id)
            } else if packetItem.itemType == .pdf || packetItem.itemType == .epub {
                match = ListeningMapPacketItemMatcher.match(packetItem: packetItem, proposal: proposal, among: try store.listItems())
            } else {
                match = .none
            }
            switch match {
            case .item(let id):
                let replaces = try SharedTextListeningMapImporter.existing(
                    for: proposal, itemId: id, repository: store
                ) == .differentMap
                return PackageSourceMatch(itemId: id, replacesExistingMap: replaces)
            case .ambiguous:
                return PackageSourceMatch(mapSourceAmbiguous: true)
            case .none:
                return PackageSourceMatch()
            }
        }
        if found.mapSourceAmbiguous {
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "map_source_ambiguous")
        }
        return found
    }

    /// The same answer as `Gate1AppModel.localAudiobookDigest(for:)`, for code that already runs off the main actor.
    private nonisolated static func ownedAudiobookDigest(for item: Item, store: SQLiteSessionStore) -> String? {
        item.mediaType == "audiobook"
            ? SharedPacketItemMatcher.ownedAudiobookDigest(for: item, assets: (try? store.loadOwnedOfflineAssets(itemId: item.id)) ?? [])
            : nil
    }

    // MARK: Listening Map

    /// A shared Listening Map (#1471): finds or fetches the item, places the chapters on its text and saves them.
    /// No Margins are made and playback does not start.
    private func confirmListeningMap(_ review: SpokenMarginsPackageImportReview, store: SQLiteSessionStore) async throws {
        let manifest = review.contents.manifest
        let itemId: String
        if let matching = review.matchingItemId {
            itemId = matching
        } else {
            do {
                itemId = try await environment.acquireArticle(manifest.item)
            } catch let error as SessionKitError {
                if case .persistenceFailed("shared_article_unreadable") = error {
                    throw SessionKitError.persistenceFailed("shared_map_article_unreadable")
                }
                throw error
            }
        }
        let item = try await StoreReader(store).read { try $0.loadItem(id: itemId) }
        let contents = review.contents
        // Searching a long text for every chapter is slow, so it runs off the main actor; saving does not.
        let plan = try await Task.detached(priority: .userInitiated) {
            try SharedTextListeningMapImporter.plan(contents, for: item, repository: store)
        }.value
        // The map goes to a running session on the main actor, which may refuse it (a map can't change under
        // playback) before anything is saved. The proposal rows are written on a background thread (#2509); with no
        // session to tell, the map and the proposal go in one background step, in the order `commit` writes them.
        let senderLabel = manifest.senderDisplayLabel
        let outcome: SharedTextListeningMapImporter.Outcome
        if let map = SharedTextListeningMapImporter.mapToAttach(plan, to: item, senderLabel: senderLabel) {
            if let hook = environment.attachListeningMap {
                try await hook(map)
                outcome = try await StoreReader(store).read { try SharedTextListeningMapImporter.saveProposal(plan, to: item, repository: $0) }
            } else {
                outcome = try await StoreReader(store).read {
                    try $0.saveListeningMap(map)
                    return try SharedTextListeningMapImporter.saveProposal(plan, to: item, repository: $0)
                }
            }
        } else {
            outcome = SharedTextListeningMapImporter.outcome(of: plan) // already added: nothing to write
        }
        switch outcome {
        case .alreadyAdded(let count):
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "duplicate_map:\(itemId):\(count)")
        case .added(let placed, let total, let replaced):
            environment.recordDiagnostic("lastSpokenMarginsPackageImport", "map_added:\(itemId):\(placed)/\(total):replaced=\(replaced)")
        }
        // The map is saved: from here the import has succeeded, whatever happens to the screen. A map packet
        // carries no assets, so its working copy can go now.
        queue.finish(review.id)
        isImporting = false
        review.releaseSource?()
        await removeFolderIfNothingNamesIt(review.extractionDirectory)
        environment.reportConfirmation(outcome.message)
        do {
            try await presentImportedItem(itemId, store: store)
        } catch {
            environment.reportFailure(error, "Opening it after adding a Listening Map failed")
        }
    }
}

private struct PackageDuplicateLookup: Sendable {
    let check: PackageImportPolicy.DuplicateCheck
    /// The item an `alreadyImported` check stands on; nil otherwise or when it no longer loads.
    let item: Item?
}

private struct PackageSourceMatch: Sendable {
    var itemId: String?
    /// A map packet that two files hold equally well: the listener is asked, so no item is chosen.
    var mapSourceAmbiguous = false
    var replacesExistingMap = false
}
