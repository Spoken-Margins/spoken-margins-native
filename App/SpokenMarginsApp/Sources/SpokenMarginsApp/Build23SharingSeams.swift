import Combine
import CryptoKit
import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitSharing

/// The canonical sender progression for Build 23. Presentation code may move
/// backward, but it may not skip review or share bytes that have not produced a
/// successful recipient preview.
enum Build23SharingStage: String, CaseIterable, Equatable, Sendable {
    case select
    case review
    case recipientPreview = "recipient_preview"
    case share
}

enum Build23SharingPreviewState: Equatable, Sendable {
    case notBuilt
    case building
    case ready
    case stale
    case failed(String)
}

enum Build23RecipientTransport: String, Equatable, Sendable {
    case reference
    case embeddedText = "embedded_text"
    case recipientSupplied = "recipient_supplied"
}

enum Build23SharingReviewTokenKind: String, Equatable {
    case word
    case pause
}

struct Build23SharingReviewTokenSnapshot: Identifiable, Equatable {
    let id: String
    let kind: Build23SharingReviewTokenKind
    let text: String
    let isRemoved: Bool
    let decisionID: String?
    let segmentID: String?
}

struct Build23SharingMarginSnapshot: Identifiable, Equatable {
    let id: String
    let reviewedText: String
    let representation: ShareMarginRepresentationChoice
    let reviewTokens: [Build23SharingReviewTokenSnapshot]
    let isIncluded: Bool
    let isStarred: Bool
    let privateNote: String?
    let warning: String?
    let preparationMessage: String?
    let anchorBefore: String
    let anchorAfter: String
    let canUndo: Bool
    let canRedo: Bool
    let canPrepareCleanup: Bool
    let automaticCleanupEnabled: Bool
    let isPreparing: Bool
    let hasOriginalVoice: Bool
    let hasCleanedVoice: Bool
    let originalVoiceURL: URL?
    let cleanedVoiceURL: URL?
    /// The stand-in words a word-less voice Margin starts with (#3027); `nil` when it had words of its own.
    var placeholderText: String? = nil
    /// The words that will be sent are still the placeholder.
    var isShowingPlaceholder = false
    /// Whether the friend's phone is asked to read this Margin aloud when it goes as text (#3427).
    var readAloud = true
    /// What this Margin is still waiting on, read live from the stored Margin (#3839). Empty when nothing is pending.
    var steps: [ShareReviewSteps.Step] = []
    /// "Waiting for words" while the Margin's transcript is still being made (#3839); nil otherwise.
    var waitingBadge: String? = nil
    /// The quiet note under the card about where the Margin will land. Nil for an article, a PDF or a placed Margin.
    var placementNote: String? = nil
    /// False for a moved Margin with no place on its item (#4233): a packet can't carry it, so its switch stays off.
    var hasPlace = true
    /// Its voice without ums is queued or being made (#4647).
    var voiceInProgress = false
    /// A share must wait for its voice (`ShareVoiceWait.Margin.waits`).
    var waits = false
    /// The version its header and menu show: Without ums while that voice is coming for edited words.
    var displayedVersion: ShareMarginRepresentationChoice = .original
    /// The versions its menu offers, in order.
    var menuOptions: [ShareMarginRepresentationChoice] = [.textOnly]
    /// Its place among the cards shown (from 1), and how many are shown, for VoiceOver's "Margin 2 of 5".
    var position = 1
    var shownCount = 1
    /// It has word timing, so the word editor can open on it.
    var hasWordTiming = false
    /// Any cleanup or hand edit is accepted: "Your words, with changes".
    var hasChanges = false
    var wordsRemoved = 0
    /// The pauses its card may say were shortened (`ShareCardCleanupSummary`): every struck pause when it goes Without
    /// ums, none otherwise.
    var pausesShortened = 0
    /// "Before your Margin" (#4171): nil for anything but a placed Margin on an episode or audio file.
    var leadIn: Build23LeadInSnapshot? = nil
}

/// The sender's "Before your Margin" row on one Margin's card (#4171, PR 4b). The rules are `SenderLeadInPreview`'s.
struct Build23LeadInSnapshot: Equatable {
    /// The length the packet would carry, in ms.
    let ms: Int
    /// What the menu lists, in ms.
    let choicesMs: [Int]
    /// False while the Margin's moment is still being found: the preview would pause that sample.
    let previewIsAvailable: Bool
    let isPlaying: Bool
    let previewFailed: Bool
    /// What follows the chime when the Margin goes as words; nil for a voice.
    let afterRunUpCaption: String?
}

extension Build23SharingMarginSnapshot {
    /// Included, but with no reviewed words, so the packet can't carry it (#1185).
    var isLeftOutForMissingText: Bool {
        isIncluded && !SharedMarginTextRequirement.hasReviewedText(reviewedText)
    }

    /// The words VoiceOver reads for the Margin, saying when they are only the placeholder (#3027).
    var spokenWordsDescription: String {
        isShowingPlaceholder ? "placeholder words: \(reviewedText)" : reviewedText
    }

    /// What VoiceOver says about the Margin's place in the packet; matches the visible status.
    var shareStatusDescription: String {
        guard hasPlace else { return "not included, \(ShareableMargins.noPlaceLine.lowercased())" }
        return isLeftOutForMissingText ? "left out, no transcript yet" : (isIncluded ? "included" : "not included")
    }
}

struct Build23RecipientPreviewMargin: Identifiable, Equatable, Sendable {
    let id: String
    let reviewedText: String
    /// The packet's version of the Margin. Shown only through `SharePreviewWords.version` (#5336).
    let representation: SharedInterjectionRepresentationKind?
    let positionDescription: String
    let includesVoice: Bool
}

/// A projection made only from a successfully round-tripped archive. It is not
/// a projection of draft UI state.
struct Build23VerifiedRecipientPreview: Equatable, Sendable {
    let packageID: String
    let contentDigest: String
    let fileURL: URL
    let fileByteCount: Int
    let itemTitle: String
    let senderLabel: String
    let transport: Build23RecipientTransport
    let margins: [Build23RecipientPreviewMargin]
    let voiceAssetCount: Int
    let acousticEvidenceCount: Int
    let listeningMapProposalCount: Int
    let disclosures: [String]
}

struct Build23SharingSnapshot: Equatable {
    let stage: Build23SharingStage
    let itemTitle: String
    let senderDisplayLabel: String
    let includesAcousticEvidence: Bool
    let confirmsPrivateSharingRights: Bool
    let transport: Build23RecipientTransport
    let selectedMarginID: String?
    let filter: ShareMarginDraftFilter
    let margins: [Build23SharingMarginSnapshot]
    let isPreparingSelection: Bool
    let isPreparingAll: Bool
    let preparationCompleted: Int
    let preparationTotal: Int
    let preparationFailures: Int
    let autoCleanSelectedEnabled: Bool
    let needsAutoCleanDecision: Bool
    /// The sheet was opened as "Share replies with <friend>" (#3792, #3906): its review is a receipt, not an editor.
    let isReplyBack: Bool
    /// The sheet opened with only the starred Margins selected (#4173 PR 4). It holds for the whole sheet, even after the
    /// listener changes the selection or goes back to Choose; a reply sheet or a one-Margin share never sets it.
    let startedFromStars: Bool
    let previewState: Build23SharingPreviewState
    let verifiedPreview: Build23VerifiedRecipientPreview?
    let errorMessage: String?
    let canAdvance: Bool
    let canShareVerifiedFile: Bool
    /// The one step above "Share link" while an included Margin's moment is still being found (#3839). Nil otherwise.
    var pinnedStep: ShareReviewSteps.Step? = nil
    /// Whether Share can go now, or must wait for voices (#4647).
    var readiness: ShareSendReadiness = .nothingToSend
    /// How many voices a tapped share still waits for; nil when no share waits. While set, the list is inert.
    var sendWaitCount: Int? = nil
    /// How many waited voices didn't come; set once every wait has ended, and it raises the alert.
    var sendWaitFailedCount: Int? = nil
    /// Listening Map scenes whose model-written title and summary stay on this phone (#3449, #4635). Review and the
    /// recipient preview say so when it is above zero.
    var withheldMapSceneCount: Int = 0
}

extension Build23SharingSnapshot {
    static let starredReviewCaption = "Starting with the Margins you starred."

    /// The line under the Review heading (#4173 PR 4), so a listener who sees "Margin 1 of 2" knows why. Nil unless the
    /// sheet started from stars.
    var reviewCaption: String? {
        startedFromStars ? Self.starredReviewCaption : nil
    }

    /// Whether the first-run cleanup question shows when the sheet opens (#3792): only when it can be true.
    var asksAutoCleanQuestion: Bool {
        ShareAutoCleanQuestion.asks(
            hasRecordedDecision: !needsAutoCleanDecision,
            isReplyBack: isReplyBack,
            anyIncludedCanBeCleaned: margins.contains(where: \.canPrepareCleanup)
        )
    }

    /// What the packet will hold. The Review and Share buttons count this, not the include flags.
    var selectionSummary: SharedMarginSelectionSummary {
        SharedMarginSelectionSummary(margins, isIncluded: { $0.isIncluded }, text: { $0.reviewedText })
    }

    /// A sheet that isn't a reply shows one list instead of Choose and Review (#4647).
    var showsList: Bool { !isReplyBack }

    /// A tapped share waits for voices: every control on the list is inert until it ends.
    var isSendWaiting: Bool { sendWaitCount != nil }

    /// "3 of 5 selected": the Margins switched in, of those that can be chosen (a Margin with no place can't, #4233).
    var includedCount: Int { margins.filter(\.isIncluded).count }
    var selectableCount: Int { margins.filter(\.hasPlace).count }
}

struct Build23RecipientImportSnapshot: Equatable {
    let itemTitle: String
    let senderLabel: String
    let marginCount: Int
    let transport: Build23RecipientTransport
    let includesEmbeddedItem: Bool
    let requiresRecipientSource: Bool
    let isImporting: Bool
    let errorMessage: String?
    let canImport: Bool
    /// A podcast packet whose source was private: the sender's links were dropped (#168), so the
    /// recipient can recover the episode from their own feed (#454).
    var isPrivatePodcastSource = false
    /// Set for a file that carries a Listening Map and no Margins (#1471): how many chapters it holds.
    var mapChapterCount: Int? = nil
    /// The item already has a different shared map; adding this one replaces it.
    var replacesExistingMap = false

    var isListeningMap: Bool { mapChapterCount != nil }
}

struct Build23RecipientSourceRequest: Identifiable, Equatable {
    let id: String
    let packageURL: URL
    let itemTitle: String
    let itemType: SharedItemType
    let acceptedSourceKinds: [String]
}

struct Build23ImportedMarginSnapshot: Identifiable, Equatable {
    let id: String
    let reviewedText: String
    let resolution: AnchorResolutionEvidenceClass
    let positionDescription: String
    let isPlayable: Bool
    let canListen: Bool
    /// Shown instead of the resolution while the Margin is being placed (#872).
    var placementLabel: String? = nil
    /// The place is a guess (`ImportedAnchorResolution.isApproximatePlacement`, #6398).
    var isApproximatePlacement = false
}

struct Build23ImportedLayerSnapshot: Identifiable, Equatable {
    let id: String
    let senderLabel: String
    let itemTitle: String
    let integrity: ImportedCommentaryIntegrityStatus
    let sourceResolution: ImportedSourceResolutionStatus
    let isEnabled: Bool
    let isMuted: Bool
    let revealMode: ImportedCommentaryRevealMode
    let listeningMapProposalCount: Int
    let margins: [Build23ImportedMarginSnapshot]
    /// The share page of the link these Margins came from, where its "Report this link" form is (#2846).
    /// Nil for Margins from a file, which have no page.
    var reportURL: URL? = nil
    /// The random id the sender's packet carried, which "Hide this sender" hides by (#2846). Nil for an older packet.
    var senderId: String? = nil
    /// "Tell Sam you got it" on this card, when this packet answers one of the listener's own Margins (#3902). Nil for a
    /// first share.
    var receipt: ReplyReceipt.Offer? = nil
    /// "✦ 5 stops from Claude" for a stop set (#5475), whose card is that one line and opens Manage. Nil for a friend's layer.
    var stopSetTitle: String? = nil
    /// "1 answered · 1 open" under a stop set's title when it asks (#6345). Nil with nothing to count.
    var stopSetCountsLine: String? = nil
    /// An AI's points on this set still to check (#6854).
    var pointsToCheck = 0
    /// A person's stops, not an AI's: the card's symbol.
    var stopsByPerson = false
}

/// Canonical sender actions. Ultra UI work should call these actions rather
/// than mutating Gate1AppModel or InterjectionSharingState directly.
enum Build23SenderAction: Equatable {
    case begin
    case setFilter(ShareMarginDraftFilter)
    case setSenderDisplayLabel(String)
    case setIncludesAcousticEvidence(Bool)
    case setPrivateSharingRightsConfirmed(Bool)
    case setIncluded(id: String, included: Bool)
    case setVisibleIncluded(ids: [String], included: Bool)
    case setAutoCleanSelectedEnabled(Bool)
    case selectMargin(String?)
    case setRepresentation(id: String, choice: ShareMarginRepresentationChoice)
    /// Asks the friend's phone to read a text Margin aloud, or not to (#3427).
    case setReadAloud(id: String, readAloud: Bool)
    /// How much of the episode the friend hears before this Margin (#4171).
    case setLeadIn(id: String, ms: Int)
    /// "Hear it as your friend will": starts this Margin's preview, or stops it when it is playing (#4171).
    case toggleLeadInPreview(id: String)
    /// Stops this Margin's preview if it is the one playing; its card went away.
    case stopLeadInPreview(id: String)
    case setAnchorBefore(id: String, text: String)
    case setAnchorAfter(id: String, text: String)
    case setReviewedWords(id: String, text: String)
    case prepareCleanup(id: String)
    case setCleanupDecision(draftID: String, decisionID: String, accepted: Bool)
    case toggleTranscriptWord(draftID: String, segmentID: String)
    case undo(id: String)
    case redo(id: String)
    case restoreOriginal(id: String)
    case prepareAllIncluded
    case cancelPreparation
    /// A share tapped while voices are being made (#4647): wait for them, then go on the way it was asked.
    case beginSendWait(Build23PendingShare)
    /// "Stop sharing": the wait ends and nothing is sent. The cleanup keeps running.
    case stopSendWait
    /// The failure alert's "Share anyway": the share goes on with the fallbacks.
    case sendWaitShareAnyway
    /// The failure alert's "Not now": back on the list, nothing sent.
    case sendWaitNotNow
    case returnToSelect
    case advanceToReview
    case buildRecipientPreview
    /// The shared item changed under a packet already made (#6109, "Check the feed again" took a feed block off): the
    /// next share makes the packet again, so it carries the episode's audio.
    case sharedItemChanged
    /// A share tapped after `sharedItemChanged`: the old packet goes and a new one is made and sent the way asked.
    case rebuildAndShare(Build23PendingShare)
    case presentSystemShare
    case returnFromSystemShare
    case cancel
}

/// What one pass over the stored Margins changed in the drafts (#3839, #4647).
struct Build23DraftRefresh {
    var changed = false
    /// Drafts that adopted words which arrived while the sheet was open.
    var wordsArrived: [String] = []
}

enum Build23RecipientAction: Equatable {
    case requestMissingSource
    case dismissSourceRequest
    case resumeAfterAddingSource
    case confirmImport
    case cancelImport
    case setLayerEnabled(id: String, enabled: Bool)
    case setLayerMuted(id: String, muted: Bool)
    case setLayerRevealMode(id: String, mode: ImportedCommentaryRevealMode)
    case listenToMargin(layerID: String, marginID: String)
    /// Hides every Margin from the sender of this layer, on this phone only (#2846).
    case hideSender(layerID: String)
    /// Hides this one Margin, on this phone only (#2846).
    case hideMargin(layerID: String, marginID: String)
    /// A stop set's card (#5475): Find the good parts opens on Manage for that set.
    case manageStops(layerID: String)
    /// "Check N points" on a set whose stops ask Agree, Disagree or Question (#6854).
    case checkPoints(layerID: String)
}

@MainActor
protocol Build23SharingCoordinating: AnyObject {
    var snapshot: Build23SharingSnapshot { get }
    var recipientSnapshot: Build23RecipientImportSnapshot? { get }
    var pendingRecipientSourceRequest: Build23RecipientSourceRequest? { get }
    var verifiedShareFileURL: URL? { get }
    var importedLayers: [Build23ImportedLayerSnapshot] { get }

    func send(_ action: Build23SenderAction)
    func send(_ action: Build23RecipientAction)
}

/// Steward-owned adapter between the existing implementation and the Build 23
/// experience. Sender and recipient views can be built independently against
/// this type while shared model/root files stay frozen.
@MainActor
final class Build23SharingCoordinator: ObservableObject, Build23SharingCoordinating {
    @Published private(set) var stage: Build23SharingStage = .select
    @Published private(set) var selectedMarginID: String?
    @Published private(set) var previewState: Build23SharingPreviewState = .notBuilt
    @Published private(set) var verifiedPreview: Build23VerifiedRecipientPreview?
    @Published private(set) var pendingRecipientSourceRequest: Build23RecipientSourceRequest?
    /// What the sender asked for while the packet was still being made, or while voices were (#3750, #4647); delivered
    /// once the packet is ready. The view delivers it; the coordinator holds it so the wait can start the build.
    @Published var pendingShare: Build23PendingShare?
    /// The packet on hand was made before the shared item changed (#6109): the next share makes a new one.
    private(set) var packetOutdated = false
    /// Counts discarded packets (any change to the selection, or going back to it). A send held for "Check the feed
    /// again" compares it, so an edit made while it waited drops it even when no state the screen watches changed
    /// (#6109, review of the #6681 audit fix).
    private(set) var packetDiscards = 0
    /// A share tapped while voices were being made (#4647): which Margins it waits on. Nil when no share waits.
    @Published private(set) var sendWait: ShareSendWait?
    /// Set once every wait ended with voices that didn't come; it raises the failure alert.
    @Published private(set) var sendWaitFailedCount: Int?

    private let model: Gate1AppModel
    var markCenter: MarkCenter { model.markCenter }
    /// Plays "Hear it as your friend will" (#4171). One for the sheet, so only one Margin's preview plays.
    private let leadInPreview = LeadInPreviewPlayer()
    /// Whether the main player was playing when the preview started, so its resuming (AirPods, the Lock Screen) is seen.
    private var mainPlaybackActiveAtPreview = false
    /// The item read before a preview starts; a Stop or another start cancels it.
    private var leadInPreviewStart: Task<Void, Never>?
    private var leadInPreviewStartID: String?
    /// The sheet's heading: "Share replies with Ana" (or "Share your Margins with Ana" when none is a reply) when it was opened to share replies back (#3221, #3906).
    var senderHeading: String { model.sharingState.replyBackTitle ?? "Share Margins" }
    /// The line under the heading when the sheet shares replies (#4785): the friend can hear just these.
    var senderCaption: String? { model.sharingState.replyBackCaption }
    /// Recovers a private-feed packet's episode from the recipient's own feed (#454).
    let episodeRecovery: SharedEpisodeRecovery
    private var previewFingerprint: String?
    private var previewGeneration = 0
    private var previewTask: Task<Void, Never>?
    /// The withheld-map note's count for the sheet the listener opened (#4635). Readable so tests can await it.
    private(set) var withheldNoteTask: Task<Void, Never>?
    private var modelChangeCancellables: Set<AnyCancellable> = []
    private var modelChangePending = false
    /// Whether the sheet's episode was playing at the last check, so a position tick redraws nothing (#3839).
    private var playsThisItem = false
    /// What the coalesced change below was asked for: a sharing input changed, or playback may have flipped.
    private var inputChangePending = false
    private var playbackCheckPending = false
    @Published private(set) var importedLayers: [Build23ImportedLayerSnapshot] = []
    /// The item intro's "Tell Sam you got it": the newest friend's packet on the item that answers one of the listener's
    /// own Margins, by import time (`ReplyReceipt.newestOffer`). Nil when none does (#3902).
    @Published private(set) var introReceipt: ReplyReceiptButton.Content? = nil
    /// The links the item's friend Margins came from, for "Report" in the item's ⋯ menu (#2239). Empty for Margins
    /// from a file.
    @Published private(set) var reportEntries: [ShareLinkReport.Entry] = []
    /// The answers through this phone's reply boxes, for "Report this answer" and "Stop answers through this link" in
    /// the item's ⋯ menu (#5818): a card goes with its last visible Margin, so the controls don't depend on it.
    @Published private(set) var replyAnswerEntries: [ReplyAnswerMenu.Entry] = []
    /// The reply boxes behind card D on a friend's card (#4675).
    var replyBoxes: ReplyBoxCoordinator { model.replyBoxes }
    /// The item the verified packet was built from, named in a reply box's record (#4675). Taken when the build started
    /// (the export reads the open item then), never at link time: the open item can change while the sheet is up. Nil
    /// with no verified packet, and then a link carries no box.
    var sharedItemID: String? { verifiedPreview == nil ? nil : verifiedPreviewItemID }
    /// The open item when the build behind `verifiedPreview` started; set and cleared with it.
    private var verifiedPreviewItemID: String?

    init(model: Gate1AppModel) {
        self.model = model
        #if SM_SHARE_LINK_CREATION
        ShareLinkPlayChecker.shared.connect(to: model)
        #endif
        episodeRecovery = SharedEpisodeRecovery(services: SharedEpisodeRecovery.services(model: model))
        playsThisItem = Self.isPlaying(itemID: model.selectedItem.id, in: model.snapshot)
        // The receipts leave out answers that came through a reply box, so the box records are read now, not when card
        // D's About first shows (#5416).
        let boxes = model.replyBoxes
        boxes.loadRecordsIfNeeded()
        let initial = makeImportedLayers(from: model.selectedItem, replyBoxRecords: boxes.records)
        importedLayers = initial.0
        introReceipt = initial.1
        reportEntries = ShareLinkReport.entries(for: model.selectedItem.importedCommentaryLayers)
        replyAnswerEntries = ReplyAnswerMenu.entries(for: model.selectedItem.importedCommentaryLayers, replyBoxes: boxes.records)
        // The records land after the item (a relaunch restores the item, then reads them off the main thread), so either
        // change redoes the cards. A published value reaches the sink before its property holds it: read what is delivered.
        model.$selectedItem.combineLatest(boxes.$records).dropFirst().sink { [weak self] item, records in
            guard let self else { return }
            boxes.loadRecordsIfNeeded() // the Library may have opened since init; a no-op once read
            let (layers, receipt) = self.makeImportedLayers(from: item, replyBoxRecords: records)
            if self.importedLayers != layers { self.importedLayers = layers }
            if self.introReceipt != receipt { self.introReceipt = receipt }
            let entries = ShareLinkReport.entries(for: item.importedCommentaryLayers)
            if self.reportEntries != entries { self.reportEntries = entries }
            let answers = ReplyAnswerMenu.entries(for: item.importedCommentaryLayers, replyBoxes: records)
            if self.replyAnswerEntries != answers { self.replyAnswerEntries = answers }
        }.store(in: &modelChangeCancellables)
        // A different package (or none) starts the episode recovery over.
        model.$spokenMarginsPackageImportReview
            .map { $0?.contents.manifest.packageId }
            .removeDuplicates()
            .sink { [weak self] _ in self?.episodeRecovery.reset() }
            .store(in: &modelChangeCancellables)
        // Playback position and diagnostics are not sharing inputs. Observe the
        // relevant publishers and coalesce their willSet notifications.
        model.$sharingState.map { _ in () }
            .merge(with: model.$selectedItem.map { _ in () },
                   model.$spokenMarginsPackageImportReview.map { _ in () },
                   model.$isImportingSpokenMarginsPackage.map { _ in () },
                   model.$spokenMarginsPackageImportError.map { _ in () },
                   model.$sharedSpokenMarginsPackageURL.map { _ in () },
                   // The header's Export reads it; the sheet no longer watches the whole model (#5600).
                   model.$exportSessionId.map { _ in () })
            .sink { [weak self] in self?.scheduleModelChange() }
            .store(in: &modelChangeCancellables)
        // Which words the moment step says depends on whether this item is playing. The model does not publish for a
        // position-only change, and an unchanged answer redraws nothing.
        model.objectWillChange
            .sink { [weak self] in self?.scheduleModelChange(inputChanged: false, checksPlayback: true) }
            .store(in: &modelChangeCancellables)
        // The preview's Play and Stop are on the card.
        leadInPreview.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &modelChangeCancellables)
    }

    static func isPlaying(itemID: String, in snapshot: SessionSnapshot) -> Bool {
        snapshot.itemId == itemID && snapshot.status.isPlaybackActive
    }

    /// One coalesced pass for every kind of change. A sharing input redraws the sheet; a playback check redraws it only
    /// when whether this item is playing actually flipped, so a model publish that moves neither redraws nothing.
    private func scheduleModelChange(inputChanged: Bool = true, checksPlayback: Bool = false) {
        inputChangePending = inputChangePending || inputChanged
        playbackCheckPending = playbackCheckPending || checksPlayback
        guard !modelChangePending else { return }
        modelChangePending = true
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.modelChangePending = false
            var changed = self.inputChangePending
            self.inputChangePending = false
            if self.playbackCheckPending {
                self.playbackCheckPending = false
                self.stopLeadInPreviewIfMainPlaybackResumed()
                let playing = Self.isPlaying(itemID: self.model.selectedItem.id, in: self.model.snapshot)
                if playing != self.playsThisItem {
                    self.playsThisItem = playing
                    changed = true
                }
            }
            if changed { self.modelDidChange() }
        }
    }

    var snapshot: Build23SharingSnapshot {
        let state = model.sharingState
        // The steps read the stored Margin each time, not the copy the draft took when the sheet opened, so a step clears
        // by itself when the sample lands (#3839).
        let stored = Dictionary(model.selectedItem.interjections.map { ($0.sessionScopedId, $0) }, uniquingKeysWith: { first, _ in first })
        let isNativeAudio = model.selectedItem.isNativeAudio
        let playing = Self.isPlaying(itemID: model.selectedItem.id, in: model.snapshot)
        var waiting: [ShareReviewSteps.Margin] = []
        var voiceMargins: [String: ShareVoiceWait.Margin] = [:]
        // "Margin 2 of 5" counts the cards the chips show (#4647).
        let shownIDs = state.drafts
            .filter { state.draftFilter == .all || $0.interjection.isStarredForSharing == true }
            .map(\.id)
        let shownPositions = Dictionary(shownIDs.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        let margins = state.drafts.map { draft in
            let originalVoiceURL = model.originalAudioURL(forShareDraft: draft.id)
            let reviewMargin = ShareReviewSteps.Margin(
                stored[draft.id] ?? draft.interjection, isNativeAudio: isNativeAudio, playingThisItem: playing,
                hasVoice: originalVoiceURL != nil)
            if draft.isIncluded { waiting.append(reviewMargin) }
            let voice = voiceMargin(for: draft, hasRecording: originalVoiceURL != nil)
            voiceMargins[draft.id] = voice
            let tokens = reviewTokens(for: draft)
            let wordsRemoved = tokens.filter { $0.kind == .word && $0.isRemoved }.count
            let pausesMarked = tokens.filter { $0.kind == .pause && $0.isRemoved }.count
            let pausesShortened = ShareCardCleanupSummary.pausesShortened(
                marked: pausesMarked, displayedVersion: voice.displayedVersion)
            let marginPositionMs = (stored[draft.id] ?? draft.interjection).anchor.mediaTimeMs
            let leadIn = SenderLeadInPreview.showsRow(
                isNativeAudio: isNativeAudio, hasPlace: draft.interjection.hasPlace, marginPositionMs: marginPositionMs)
                ? Build23LeadInSnapshot(
                    ms: SenderLeadIn.clamped(draft.leadInMs),
                    choicesMs: SenderLeadInPreview.choicesMs(current: draft.leadInMs),
                    previewIsAvailable: SenderLeadInPreview.previewIsAvailable(reviewMargin),
                    isPlaying: leadInPreview.playingMarginID == draft.id,
                    previewFailed: leadInPreview.failedMarginID == draft.id,
                    afterRunUpCaption: SenderLeadInPreview.afterRunUpCaption(
                        goesAsWords: draft.representationChoice == .textOnly, readAloud: draft.readAloud))
                : nil
            return Build23SharingMarginSnapshot(
                id: draft.id,
                reviewedText: draft.approvedTranscript,
                representation: draft.representationChoice,
                reviewTokens: tokens,
                isIncluded: draft.isIncluded,
                isStarred: draft.interjection.isStarredForSharing == true,
                privateNote: draft.interjection.privateSharingNote?.nilIfEmpty,
                warning: draft.warning,
                preparationMessage: draft.preparationMessage,
                anchorBefore: draft.anchorBefore,
                anchorAfter: draft.anchorAfter,
                canUndo: draft.canUndoEdit,
                canRedo: draft.canRedoEdit,
                canPrepareCleanup: draft.isIncluded
                    && draft.interjection.alignedTranscript != nil
                    && !draft.currentEditState.automaticCleanupEnabled,
                automaticCleanupEnabled: draft.currentEditState.automaticCleanupEnabled,
                isPreparing: draft.isAnalyzingPauses || draft.isPreparingCleanup,
                hasOriginalVoice: originalVoiceURL != nil,
                hasCleanedVoice: draft.cleanedAudioURL != nil,
                originalVoiceURL: originalVoiceURL,
                cleanedVoiceURL: draft.cleanedAudioURL,
                placeholderText: draft.placeholderText,
                isShowingPlaceholder: draft.isShowingPlaceholder,
                readAloud: draft.readAloud,
                steps: ShareReviewSteps.cardSteps(reviewMargin),
                waitingBadge: ShareReviewSteps.waitingBadge(reviewMargin),
                placementNote: ShareReviewSteps.cardNote(reviewMargin),
                hasPlace: draft.interjection.hasPlace,
                voiceInProgress: voice.voiceInProgress,
                waits: voice.waits,
                displayedVersion: voice.displayedVersion,
                menuOptions: voice.menuOptions,
                position: shownPositions[draft.id] ?? 1,
                shownCount: max(shownIDs.count, 1),
                hasWordTiming: draft.interjection.alignedTranscript != nil,
                hasChanges: wordsRemoved > 0 || pausesMarked > 0,
                wordsRemoved: wordsRemoved,
                pausesShortened: pausesShortened,
                leadIn: leadIn
            )
        }
        let readiness = ShareSendReadiness(state.drafts.compactMap { voiceMargins[$0.id] })
        let hasReviewedSelection = margins.contains {
            $0.isIncluded && !$0.reviewedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let previewIsCurrent = verifiedPreview != nil
            && previewFingerprint == currentDraftFingerprint()
            && verifiedPreview.map { FileManager.default.fileExists(atPath: $0.fileURL.path) } == true
        // Nothing a sender chooses waits on cleanup (#4647): Review needs an included Margin with words, and Share needs
        // that and no packet being written. A share tapped while voices are made waits for them instead.
        let canAdvance: Bool
        switch stage {
        case .select:
            // Only the reply sheet still has a Choose stage, and it keeps its rule (#4647).
            canAdvance = margins.contains(where: \.isIncluded)
        case .review:
            canAdvance = readiness != .nothingToSend && !state.isExporting
        case .recipientPreview, .share:
            canAdvance = previewIsCurrent
        }
        return Build23SharingSnapshot(
            stage: stage,
            itemTitle: model.selectedItem.title,
            senderDisplayLabel: state.senderDisplayLabel,
            includesAcousticEvidence: state.includesAcousticEvidence,
            confirmsPrivateSharingRights: state.confirmsPrivateSharingRights,
            transport: currentTransport,
            selectedMarginID: selectedMarginID,
            filter: state.draftFilter,
            margins: margins,
            isPreparingSelection: state.isPreparing,
            isPreparingAll: state.isBulkPreparing,
            preparationCompleted: state.bulkPreparationCompleted,
            preparationTotal: state.bulkPreparationTotal,
            preparationFailures: state.bulkPreparationFailureCount,
            autoCleanSelectedEnabled: state.autoCleanSelectedEnabled,
            needsAutoCleanDecision: state.needsAutoCleanDecision,
            isReplyBack: state.replyBackTitle != nil,
            startedFromStars: state.openedFrom == .starred,
            previewState: previewState,
            verifiedPreview: verifiedPreview,
            errorMessage: state.errorMessage,
            canAdvance: canAdvance,
            canShareVerifiedFile: previewIsCurrent,
            pinnedStep: stage == .review ? ShareReviewSteps.pinnedStep(waiting) : nil,
            readiness: readiness,
            sendWaitCount: sendWait.map { wait in
                // At least 1 while the wait is set: the pass that ends it runs on the next change.
                max(wait.waitingIDs.filter { voiceMargins[$0]?.waits == true }.count, 1)
            },
            sendWaitFailedCount: sendWaitFailedCount,
            withheldMapSceneCount: state.withheldMapSceneCount
        )
    }

    var recipientSnapshot: Build23RecipientImportSnapshot? {
        guard let review = model.spokenMarginsPackageImportReview else { return nil }
        return Build23RecipientImportSnapshot(
            itemTitle: review.contents.manifest.item.title,
            senderLabel: review.senderLabel,
            marginCount: review.marginCount,
            transport: Self.transport(review.contents.manifest.itemTransport.kind),
            includesEmbeddedItem: review.includesEmbeddedItem,
            requiresRecipientSource: review.requiresRecipientItem,
            isImporting: model.isImportingSpokenMarginsPackage,
            errorMessage: model.spokenMarginsPackageImportError,
            canImport: !review.requiresRecipientItem && !model.isImportingSpokenMarginsPackage,
            isPrivatePodcastSource: SharedEpisodeFeedMatcher.isPrivatePodcastSource(review.contents.manifest),
            mapChapterCount: review.isListeningMap ? review.mapChapterCount : nil,
            replacesExistingMap: review.replacesExistingMap
        )
    }

    /// Reads the feed the recipient pasted and adds the episode this package's Margins belong to.
    func recoverSharedEpisode(feedLink: String) {
        guard let item = model.spokenMarginsPackageImportReview?.contents.manifest.item else { return }
        Task { await episodeRecovery.recover(item, feedLink: feedLink) }
    }

    func chooseRecoveredEpisode(_ candidateID: String) {
        Task { await episodeRecovery.choose(candidateID) }
    }

    var verifiedShareFileURL: URL? {
        snapshot.canShareVerifiedFile ? verifiedPreview?.fileURL : nil
    }

    /// Whether the shared item is a Spoken Note: the packet says only `text`, and the sentence beside a share link
    /// names a Spoken Note as "something I wrote" (#5264). Read from the item this sheet shares, never the playing one.
    var sharedItemIsSpokenNote: Bool { model.selectedItem.isSpokenNote }

    /// "Hear the difference first" (#7152): the picked Margins a share could take pauses out of, and an answer that goes
    /// through this sheet's own command, so the open share changes with it.
    var pauseComparisonMargins: [PauseComparisonMargin] {
        model.sharingState.drafts.filter(\.isIncluded).compactMap { PauseComparisonMargin($0.interjection) }
    }

    var pauseComparisonServices: PauseComparisonServices {
        var services = model.pauseComparisonServices
        services.record = { [weak self] in self?.send(.setAutoCleanSelectedEnabled($0)) }
        return services
    }

    /// The session the header's Export opens (#5306), or nil when there is none. The sheet reads the model only through
    /// the coordinator (#5600): a view that watched the whole model ran its body on every playback publish.
    var exportSessionForShareSwitch: String? { model.exportSessionForShareSwitch() }

    /// The header's Export (#5306): close this sheet the way Cancel does, then open the Export screen on the same item.
    /// The session is read first, while the sheet still names the one it was sharing from. Nothing closes when Export
    /// could not open: no session to export, or a Margin being recorded.
    func switchToExport() {
        guard let sessionId = model.exportSessionForShareSwitch(), !model.recordingNavigationIsLocked else { return }
        send(Build23SenderAction.cancel)
        model.openExportFromShareSheet(sessionId: sessionId)
    }

    /// The Debug-only recipient test tool under the send bar.
    func createRecipientTestSessionFromLastSharedPackage() {
        model.createRecipientTestSessionFromLastSharedPackage()
    }

    /// One friend's Margin as the item screen shows it. Whether it can be listened to is `SharedMarginAudio`'s answer (a
    /// recording, or a note the phone's voice reads), never the recording's path alone (#3412).
    static func importedMarginSnapshot(
        _ margin: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer,
        placementPass: SharedMarginPlacementPasses.Pass?, paragraphs: MarginPlaceIndex?, durationMs: Int? = nil
    ) -> Build23ImportedMarginSnapshot {
        let placement = SharedMarginPlacementStatus(resolution: margin.resolution, marginId: margin.id,
            layerStatus: layer.sourceResolutionStatus, pass: placementPass,
            hasPositionEvidence: margin.carriesPositionEvidence(in: layer),
            awaitingPlacementPass: layer.awaitsPlacementPass)
        // A podcast Margin shows the time it plays at, then one of three plain phrases for where that came from; one
        // with no usable time shows only the phrase (#3789). Other items keep the older wording.
        var position = placement.positionDescription ?? positionDescription(for: margin.resolution, paragraphs: paragraphs)
        var label = placement.label
        if let words = SharedMarginPlacementWording.line(for: margin, in: layer, durationMs: durationMs) {
            let plan = SharedMarginPrompts.plan(margin, in: layer, durationMs: durationMs)
            if let clock = SharedMarginPlacementWording.clock(for: plan) {
                position = clock
                label = words
            } else {
                position = words
                label = nil
            }
        }
        return Build23ImportedMarginSnapshot(
            id: margin.id,
            reviewedText: margin.approvedTranscript,
            resolution: margin.resolution.evidenceClass,
            positionDescription: position,
            isPlayable: Gate1AppModel.isPlayableImportedCommentaryResolution(margin.resolution),
            canListen: SharedMarginAudio.canOffer(margin),
            placementLabel: label,
            isApproximatePlacement: margin.resolution.isApproximatePlacement
        )
    }

    /// The friends' cards for the item, and the intro's "Tell Sam you got it" (#3902), worked out together so the reply
    /// graph is built once.
    private func makeImportedLayers(
        from item: ItemDetailState, replyBoxRecords: [ReplyBoxRecord]
    ) -> ([Build23ImportedLayerSnapshot], ReplyReceiptButton.Content?) {
        // An answer that came through a reply box (#4675) offers no "Tell <friend> you got it": the browser friend's page
        // already said it was sent, and that friend has no packet thread to answer in.
        let receipts = ReplyReceipt.offers(on: item).excluding { ReplyBoxActions.answer(carrying: $0, in: replyBoxRecords) != nil }
        let layers = makeLayerSnapshots(from: item, receipts: receipts)
        let intro = receipts.newest.flatMap { offer in
            layers.first { $0.id == offer.layerId }.map { ReplyReceiptButton.Content(offer: offer, itemTitle: $0.itemTitle) }
        }
        return (layers, intro)
    }

    private func makeLayerSnapshots(from item: ItemDetailState, receipts: ReplyReceipt.ItemOffers) -> [Build23ImportedLayerSnapshot] {
        // Paragraph numbers for text positions (#1974); the text is only read as far as the furthest offset.
        let furthestOffset = item.importedCommentaryInterjections.values.joined().compactMap(\.resolution.localStartChar).max()
        let paragraphs = furthestOffset.map { MarginPlaceIndex(chapters: [], text: item.text, readingUpTo: $0) }
        // A layer whose every Margin was hidden or reported has no card (#5818), a reply box's answer too: the ⋯ menu's
        // `reportEntries` and `replyAnswerEntries` read the full list, so its report and stop controls stay reachable.
        return FriendLayerCards.shown(item.importedCommentaryLayers, records: item.importedCommentaryInterjections)
            .map { layer in
                let margins = item.importedCommentaryInterjections[layer.id, default: []]
                    .map { Self.importedMarginSnapshot($0, in: layer, placementPass: item.sharedMarginPlacement, paragraphs: paragraphs, durationMs: item.mediaDurationMs) }
                return Build23ImportedLayerSnapshot(
                    id: layer.id,
                    senderLabel: SharedPacketArrival.snapshotSenderLabel(layer.displayLabel),
                    itemTitle: layer.itemIdentity.title,
                    integrity: layer.integrityStatus,
                    sourceResolution: layer.sourceResolutionStatus,
                    isEnabled: layer.isEnabled,
                    isMuted: layer.isMuted,
                    revealMode: layer.revealMode ?? .guided,
                    listeningMapProposalCount: layer.listeningMapProposals?.count ?? 0,
                    margins: margins,
                    reportURL: layer.shareLinkId.flatMap(ShareLinkReport.pageURL(forLinkId:)),
                    senderId: SenderID.valid(layer.senderId),
                    receipt: receipts.byLayer[layer.id],
                    stopSetTitle: layer.isStopLayer ? StopLayerPlan.setTitle(
                        layer: layer, records: item.importedCommentaryInterjections[layer.id, default: []]) : nil,
                    stopSetCountsLine: DecisionAnswers.countsLine(
                        layer: layer, layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
                        margins: item.interjections + item.itemOwnMargins),
                    pointsToCheck: DecisionAnswers.pointsToCheck(
                        layer: layer, layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
                        margins: item.interjections + item.itemOwnMargins).count,
                    stopsByPerson: layer.stopMaker == .person
                )
            }
    }

    func send(_ action: Build23SenderAction) {
        switch action {
        case .begin:
            discardPreview(resetTo: .select)
            if model.sharingState.draftsPreparedForExport && model.isSharingInterjectionsPresented {
                model.sharingState.draftsPreparedForExport = false
            } else {
                model.prepareShareInterjections()
            }
            // The reply sheet's review is a receipt: no editor is open until the listener taps a row (#3792). On the list
            // (#4647) no editor is open until the sender taps a card's editor button.
            selectedMarginID = nil
            sendWait = nil
            sendWaitFailedCount = nil
            pendingShare = nil
            model.prepareAutomaticallyCleanedShareDraftsIfEnabled()
            let entry = model.sharingState.entry
            model.sharingState.entry = .chooseMargins
            if model.sharingState.replyBackTitle == nil {
                // Every entry that isn't a reply opens the one list, even with nothing included (#4647).
                stage = .review
            } else if entry.startsOnReview(includedCount: model.sharingState.drafts.filter(\.isIncluded).count) {
                // The playback screen's Share opens on the review, where Share is pinned (#1507).
                send(.advanceToReview)
            }
            startWithheldMapNote()
        case .setFilter(let filter):
            model.sharingState.draftFilter = filter
        case .setSenderDisplayLabel(let label):
            mutatePackage { model.sharingState.senderDisplayLabel = label }
        case .setIncludesAcousticEvidence(let includes):
            mutatePackage { model.sharingState.includesAcousticEvidence = includes }
        case .setPrivateSharingRightsConfirmed(let confirmed):
            mutatePackage { model.sharingState.confirmsPrivateSharingRights = confirmed }
        case .setIncluded(let id, let included):
            // With the switch on, only this Margin is cleaned and joins the run; the model does it (#4647).
            guard sendWait == nil else { break }
            mutatePackage { model.setShareDraftIncluded(id, included: included) }
        case .setVisibleIncluded(let ids, let included):
            guard sendWait == nil else { break }
            mutatePackage { model.setShareDraftsIncluded(ids, included: included) }
        case .setAutoCleanSelectedEnabled(let enabled):
            mutatePackage { model.setShareAutoCleanSelectedEnabled(enabled) }
        case .selectMargin(let id):
            selectedMarginID = id
        case .setRepresentation(let id, let choice):
            // The preview was playing the version just replaced.
            if leadInPreview.playingMarginID == id { leadInPreview.stop() }
            leadInPreview.clearFailure(marginID: id)
            mutatePackage { model.setShareDraftRepresentation(id, choice: choice) }
        case .setReadAloud(let id, let readAloud):
            mutatePackage { model.setShareDraftReadAloud(id, readAloud: readAloud) }
        case .setLeadIn(let id, let ms):
            // The preview was playing the length just replaced.
            if leadInPreview.playingMarginID == id { leadInPreview.stop() }
            leadInPreview.clearFailure(marginID: id)
            mutatePackage { model.setShareDraftLeadIn(id, ms: ms) }
        case .toggleLeadInPreview(let id):
            if leadInPreview.playingMarginID == id {
                leadInPreviewStart?.cancel()
                leadInPreview.stop()
            } else {
                startLeadInPreview(id)
            }
        case .stopLeadInPreview(let id):
            if leadInPreviewStartID == id { leadInPreviewStart?.cancel() }
            if leadInPreview.playingMarginID == id { leadInPreview.stop() }
        case .setAnchorBefore(let id, let text):
            mutatePackage { model.setShareDraftAnchorBefore(id, value: text) }
        case .setAnchorAfter(let id, let text):
            mutatePackage { model.setShareDraftAnchorAfter(id, value: text) }
        case .setReviewedWords(let id, let text):
            // Replaces a word-less voice Margin's placeholder words (#3027); the draft keeps the rule.
            mutatePackage {
                guard let index = model.sharingState.drafts.firstIndex(where: { $0.id == id }) else { return }
                model.sharingState.drafts[index].setReviewedWords(text)
            }
        case .prepareCleanup(let id):
            mutatePackage { model.prepareCleanup(forShareDraft: id) }
        case .setCleanupDecision(let draftID, let decisionID, let accepted):
            mutatePackage {
                model.setCleanupDecision(draftID: draftID, decisionID: decisionID, accepted: accepted)
            }
        case .toggleTranscriptWord(let draftID, let segmentID):
            mutatePackage { model.toggleShareDraftWord(draftID: draftID, segmentID: segmentID) }
        case .undo(let id):
            mutatePackage { model.undoShareDraftEdit(id) }
        case .redo(let id):
            mutatePackage { model.redoShareDraftEdit(id) }
        case .restoreOriginal(let id):
            mutatePackage { model.restoreOriginalShareDraft(id) }
        case .prepareAllIncluded:
            mutatePackage { model.prepareAllIncludedShareDrafts() }
        case .cancelPreparation:
            guard sendWait == nil else { break }
            mutatePackage { model.cancelBulkSharePreparation() }
        case .beginSendWait(let kind):
            beginSendWait(kind)
        case .stopSendWait:
            // The wait ends and nothing is sent; the cleanup keeps running.
            sendWait = nil
            pendingShare = nil
        case .sendWaitShareAnyway:
            sendWaitFailedCount = nil
            continueWaitedShare()
        case .sendWaitNotNow:
            sendWaitFailedCount = nil
            pendingShare = nil
        case .returnToSelect:
            // A sheet that isn't a reply has no Choose stage: its preview's back returns to the list (#4647).
            stage = model.sharingState.replyBackTitle == nil ? .review : .select
        case .advanceToReview:
            guard snapshot.isReplyBack == false || snapshot.margins.contains(where: \.isIncluded) else { return }
            stage = .review
        case .buildRecipientPreview:
            buildRecipientPreview()
        case .sharedItemChanged:
            packetOutdated = true
        case .rebuildAndShare(let kind):
            discardPreview(resetTo: .review)
            pendingShare = kind
            buildRecipientPreview()
            if previewState != .building { pendingShare = nil }
        case .presentSystemShare:
            guard verifiedShareFileURL != nil else { return }
            stage = .share
        case .returnFromSystemShare:
            stage = .review
        case .cancel:
            sendWait = nil
            sendWaitFailedCount = nil
            pendingShare = nil
            withheldNoteTask?.cancel()
            leadInPreviewStart?.cancel()
            leadInPreview.stop()
            model.cancelBulkSharePreparation()
            model.isSharingInterjectionsPresented = false
            discardPreview(resetTo: .select)
        }
        objectWillChange.send()
    }

    func send(_ action: Build23RecipientAction) {
        switch action {
        case .manageStops(let layerID):
            model.openFindGoodParts(layerId: layerID)
        case .checkPoints(let layerID):
            model.openPointCheck(layerId: layerID)
        case .requestMissingSource:
            guard let review = model.spokenMarginsPackageImportReview,
                  review.requiresRecipientItem else { return }
            pendingRecipientSourceRequest = Build23RecipientSourceRequest(
                id: review.contents.manifest.packageId,
                packageURL: review.packageURL,
                itemTitle: review.contents.manifest.item.title,
                itemType: review.contents.manifest.item.itemType,
                acceptedSourceKinds: Self.acceptedSourceKinds(for: review.contents.manifest.item.itemType)
            )
        case .dismissSourceRequest:
            pendingRecipientSourceRequest = nil
        case .resumeAfterAddingSource:
            model.refreshSpokenMarginsPackageImportAfterAddingSource()
            if model.spokenMarginsPackageImportReview?.requiresRecipientItem == false {
                pendingRecipientSourceRequest = nil
            }
        case .confirmImport:
            guard recipientSnapshot?.canImport == true else { return }
            model.confirmSpokenMarginsPackageImport()
        case .cancelImport:
            pendingRecipientSourceRequest = nil
            model.cancelSpokenMarginsPackageImport()
        case .setLayerEnabled(let id, let enabled):
            model.setImportedCommentaryLayerEnabled(id, enabled: enabled)
        case .setLayerMuted(let id, let muted):
            model.setImportedCommentaryLayerMuted(id, muted: muted)
        case .setLayerRevealMode(let id, let mode):
            model.setImportedCommentaryRevealMode(id, mode: mode)
        case .listenToMargin(let layerID, let marginID):
            model.listenToImportedCommentary(layerID: layerID, interjectionID: marginID)
        case .hideSender(let layerID):
            guard let layer = model.selectedItem.importedCommentaryLayers.first(where: { $0.id == layerID }) else { return }
            model.hideSender(layer.senderId, label: layer.displayLabel)
        case .hideMargin(let layerID, let marginID):
            guard let layer = model.selectedItem.importedCommentaryLayers.first(where: { $0.id == layerID }),
                  let margin = model.selectedItem.importedCommentaryInterjections[layerID]?.first(where: { $0.id == marginID })
            else { return }
            model.hideMargin(layer: layer, margin: margin)
        }
        objectWillChange.send()
    }

    private var currentTransport: Build23RecipientTransport {
        let state = model.sharingState
        if state.itemReferenceURL != nil { return .reference }
        if state.canEmbedLinklessItem,
           state.isAppAuthoredItem || state.confirmsPrivateSharingRights {
            return .embeddedText
        }
        return .recipientSupplied
    }

    /// One draft as the wait rules read it (#4647), with what only the app knows: its recording and the run's queue.
    private func voiceMargin(for draft: ShareInterjectionDraft, hasRecording: Bool) -> ShareVoiceWait.Margin {
        ShareVoiceWait.Margin(draft, hasRecording: hasRecording, isQueued: model.sharingState.queuedVoiceIDs.contains(draft.id))
    }

    private func currentVoiceMargins() -> [String: ShareVoiceWait.Margin] {
        var margins: [String: ShareVoiceWait.Margin] = [:]
        for draft in model.sharingState.drafts {
            margins[draft.id] = voiceMargin(for: draft, hasRecording: model.originalAudioURL(forShareDraft: draft.id) != nil)
        }
        return margins
    }

    /// A share tapped while voices are made starts here (#4647): any packet already built is dropped, so a stale one is
    /// never delivered, and nothing is built until the voices it waits on are done. A second tap while it waits does
    /// nothing, so a double tap gives one wait and one export.
    private func beginSendWait(_ kind: Build23PendingShare) {
        guard sendWait == nil else { return }
        let margins = currentVoiceMargins()
        let ids = Set(margins.filter { $0.value.waits }.map(\.key))
        guard !ids.isEmpty else {
            pendingShare = kind
            buildRecipientPreview()
            if previewState != .building { pendingShare = nil }
            return
        }
        if verifiedPreview != nil || previewState != .notBuilt { discardPreview(resetTo: .review) }
        pendingShare = kind
        sendWaitFailedCount = nil
        sendWait = ShareSendWait(waitingIDs: ids)
    }

    /// Each change reads the wait (#4647). When every waited voice is done it ends: the share goes on by itself, or, when
    /// some didn't come, the alert asks once.
    private func checkSendWait() {
        guard let wait = sendWait else { return }
        // A sheet swiped away ends its wait: nothing is built for a share nobody can see (#4647 review).
        guard model.isSharingInterjectionsPresented else {
            sendWait = nil
            pendingShare = nil
            return
        }
        switch wait.verdict(currentVoiceMargins()) {
        case .waiting:
            return
        case .ready:
            sendWait = nil
            continueWaitedShare()
        case .failed(let count):
            sendWait = nil
            sendWaitFailedCount = count
        }
    }

    /// Builds and delivers the share the wait held. A build that is refused leaves no share waiting to fire on a later
    /// Preview.
    private func continueWaitedShare() {
        guard pendingShare != nil, model.isSharingInterjectionsPresented else {
            pendingShare = nil
            return
        }
        buildRecipientPreview()
        if previewState != .building { pendingShare = nil }
    }

    private func mutatePackage(_ mutation: () -> Void) {
        discardPreview(resetTo: stage == .select ? .select : .review)
        mutation()
    }

    private func discardPreview(resetTo newStage: Build23SharingStage) {
        packetOutdated = false // the next packet is made from the item as it is now (#6109)
        packetDiscards += 1
        previewGeneration += 1
        previewTask?.cancel()
        previewTask = nil
        previewFingerprint = nil
        verifiedPreview = nil
        verifiedPreviewItemID = nil
        previewState = .notBuilt
        stage = newStage
    }

    /// "Check the feed again" on the share link's line (#6109): reads the shared item and its feed; a block taken off
    /// makes the next share build a new packet.
    #if SM_SHARE_LINK_CREATION
    func shareLinkRepairLookup() -> ShareLinkRepairLookup {
        ShareLinkFeedRecheck.lookup(model: model) { [weak self] in self?.send(.sharedItemChanged) }
    }
    #endif

    /// A send tap: one `share.selection` Diagnostics line (#4173).
    func recordShareSelection() {
        model.recordShareSelection()
    }

    /// The system share sheet now shows the packet or the link: the star counts start again (#4173).
    func recordSystemShareShown() {
        model.shareSheetPresented()
    }

    /// The share sheet sent the verified packet (logged as an I4 `share` for its item, #483).
    func recordSystemShareCompleted(packetURL: URL) {
        model.listeningSignals.share(packetURL: packetURL)
    }

    /// Starts the share review's withheld-map note when the listener opens the sheet (#4635). The count comes from the
    /// store; the public-source check runs only when it is above zero (`Gate1AppModel.refreshWithheldMapNote`). Never
    /// blocks the sheet, and a reopen on another item cancels the earlier count.
    private func startWithheldMapNote() {
        withheldNoteTask?.cancel()
        guard let store = try? model.requireStore() else { return }
        withheldNoteTask = Task { [model] in await model.refreshWithheldMapNote(store: store) }
    }

    private func buildRecipientPreview() {
        guard stage == .review,
              snapshot.canAdvance else { return }
        // The packet carries the evidence that exists when Share is tapped; the fingerprint is taken after it.
        refreshDraftsFromStoredMargins()
        previewGeneration += 1
        let generation = previewGeneration
        let fingerprint = currentDraftFingerprint()
        // The packet build is one at a time. An earlier build still writing its file must finish first.
        guard !model.sharingState.isExporting else {
            previewState = .failed("The last packet is still being prepared. Try again in a moment.")
            return
        }
        previewTask?.cancel()
        verifiedPreview = nil
        verifiedPreviewItemID = nil
        previewFingerprint = nil
        previewState = .building
        stage = .recipientPreview
        let store = try? model.requireStore()
        previewTask = Task { [weak self] in
            // The archive is written off the main thread (#2510), so the build is awaited here, not in the tap.
            guard let model = self?.model else { return }
            // The export builds the packet from the item open as it starts (it reads it before its first suspension, and
            // gives up if the open item changes while it builds), so this is the item the packet is for (#4675).
            let builtItemID = model.selectedItem.id
            // The file this build wrote, never the model's last one: a build that stopped early wrote none.
            let builtURL = await model.exportSharedInterjections(presentsReadySheet: false)
            guard let self,
                  !Task.isCancelled,
                  self.previewGeneration == generation else { return }
            guard let fileURL = builtURL,
                  self.model.sharingState.errorMessage == nil else {
                self.previewState = .failed(self.model.sharingState.errorMessage ?? "Go back and try again.")
                self.stage = .review
                return
            }
            // The packet ran its own public-source check; Review and the preview now say what it actually left out.
            if let store { await self.model.recountWithheldMapNote(store: store, itemId: self.model.selectedItem.id) }
            do {
                let preview = try await Task.detached(priority: .userInitiated) {
                    try Self.roundTrippedPreview(fileURL: fileURL)
                }.value
                guard !Task.isCancelled,
                      self.previewGeneration == generation else { return }
                guard self.currentDraftFingerprint() == fingerprint else {
                    self.previewState = .stale
                    self.stage = .review
                    return
                }
                self.previewFingerprint = fingerprint
                self.verifiedPreviewItemID = builtItemID
                self.verifiedPreview = preview
                self.previewState = .ready
                self.model.isSharedSpokenMarginsPackagePresented = false
            } catch {
                guard self.previewGeneration == generation else { return }
                self.previewState = .failed(ListenerErrorText.message(for: error))
                self.stage = .review
            }
        }
    }

    /// What the stored Margin gained since the sheet opened goes into the draft, so the packet carries what the card says
    /// is ready (#3839): its anchor evidence, and, when its words have arrived and the sender has changed nothing, the
    /// words themselves (the draft is rebuilt from the stored Margin; see `ShareInterjectionDraft.adoptArrivedWords`).
    /// A sender's edits are never taken away. Nothing here starts a cleanup: it returns which drafts adopted words, and
    /// `modelDidChange` cleans only those, with the switch on, one Margin at a time (#4647), never the bulk pass that once
    /// overrode Words-only and already-undone drafts. A change reaches `sharingState` once and the next pass sees none.
    ///
    /// None of this is something the sender chose, so it never reports as a change of the selection (twice the audit
    /// found a path where it did): while a packet is being built or the system share sheet is open the draft is frozen,
    /// and where the packet is kept (back on review or selection) a packet built without the new content is dropped
    /// quietly, with no "Your selection changed" and no change of stage, so the next Share builds one that carries it.
    /// Returns what changed: whether any draft did, and which drafts adopted words that arrived, so the caller can clean
    /// those with the switch on (#4647).
    @discardableResult
    private func refreshDraftsFromStoredMargins() -> Build23DraftRefresh {
        guard stage == .select || stage == .review else { return Build23DraftRefresh() }
        let stored = Dictionary(model.selectedItem.interjections.map { ($0.sessionScopedId, $0) }, uniquingKeysWith: { first, _ in first })
        var drafts = model.sharingState.drafts
        var refresh = Build23DraftRefresh()
        for index in drafts.indices {
            guard let margin = stored[drafts[index].id] else { continue }
            if drafts[index].refreshAnchorEvidence(from: margin) { refresh.changed = true }
            if margin.transcriptionStatus != "pending", drafts[index].interjection.transcriptionStatus != margin.transcriptionStatus,
               drafts[index].adoptArrivedWords(
                from: margin, hasVoice: model.originalAudioURL(forShareDraft: drafts[index].id) != nil,
                itemTitle: model.selectedItem.title) {
                refresh.changed = true
                refresh.wordsArrived.append(drafts[index].id)
            }
        }
        if refresh.changed { model.sharingState.drafts = drafts }
        return refresh
    }

    private func modelDidChange() {
        // Words that land while a share waits or builds are adopted as they are, neither cleaned nor queued (#4647).
        let mayClean = sendWait == nil && sendWaitFailedCount == nil && (stage == .select || stage == .review)
        let arrived = refreshDraftsFromStoredMargins()
        if arrived.changed, verifiedPreview != nil {
            discardPreview(resetTo: stage)
        }
        if mayClean {
            for id in arrived.wordsArrived where model.sharingState.drafts.first(where: { $0.id == id })?.isIncluded == true {
                model.prepareIncludedShareDraftIfEnabled(id)
            }
        }
        checkSendWait()
        if verifiedPreview != nil,
           previewFingerprint != currentDraftFingerprint() {
            discardPreview(resetTo: .review)
            previewState = .stale
        }
        objectWillChange.send()
    }

    /// "Hear it as your friend will" (#4171): the episode from where the friend's review would start, the chime, then the
    /// version chosen under "Your friend gets". It pauses the main player if it's playing, and leaves it paused.
    private func startLeadInPreview(_ id: String) {
        guard let draft = model.sharingState.drafts.first(where: { $0.id == id }),
              let marginPositionMs = draft.interjection.anchor.mediaTimeMs,
              snapshot.margins.first(where: { $0.id == id })?.leadIn?.previewIsAvailable == true else { return }
        let plan = SenderLeadInPreview.Plan(marginPositionMs: marginPositionMs, leadInMs: draft.leadInMs)
        let voiceURL: URL? = switch draft.representationChoice {
        case .original: model.originalAudioURL(forShareDraft: draft.id)
        case .cleaned: draft.cleanedAudioURL
        case .textOnly: nil
        }
        let itemID = model.selectedItem.id
        leadInPreviewStart?.cancel()
        leadInPreviewStartID = id
        leadInPreviewStart = Task { @MainActor [weak self] in
            guard let self else { return }
            let episodeURL = await self.model.senderPreviewEpisodeURL(itemId: itemID)
            // The sheet moved on while the item was read: a Stop, another Margin's preview, another item, or closing.
            guard !Task.isCancelled, self.model.selectedItem.id == itemID else { return }
            self.model.hangTelemetry.labels.scoped("leadInPreviewStart") {
                if episodeURL != nil { self.model.pauseForSenderPreview() }
                self.mainPlaybackActiveAtPreview = self.model.snapshot.status.isPlaybackActive
                self.leadInPreview.start(marginID: id, episodeURL: episodeURL, plan: plan, voiceURL: voiceURL)
            }
        }
    }

    /// The main player keeps its remote commands while the preview plays, so AirPods or the Lock Screen can start it
    /// again. The two never play over each other: the main player starting stops the preview (audit on #5108).
    private func stopLeadInPreviewIfMainPlaybackResumed() {
        let active = model.snapshot.status.isPlaybackActive
        defer { mainPlaybackActiveAtPreview = active }
        guard active, !mainPlaybackActiveAtPreview, leadInPreview.playingMarginID != nil else { return }
        leadInPreviewStart?.cancel()
        leadInPreview.stop()
    }

    private func currentDraftFingerprint() -> String {
        let state = model.sharingState
        var fields = [
            state.senderDisplayLabel,
            String(state.includesAcousticEvidence),
            state.itemReferenceURL ?? "",
            String(state.isAppAuthoredItem),
            String(state.confirmsPrivateSharingRights)
        ]
        // Only what the packet carries (#4647): a voice landing on a left-out or As recorded Margin leaves it current.
        fields.append(contentsOf: ShareDraftFingerprint.fields(for: state.drafts))
        let digest = SHA256.hash(data: Data(fields.joined(separator: "\u{1F}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func reviewTokens(for draft: ShareInterjectionDraft) -> [Build23SharingReviewTokenSnapshot] {
        let words = (draft.interjection.alignedTranscript?.segments ?? []).map { segment in
            Build23SharingReviewTokenSnapshot(
                id: "word:\(segment.id)",
                kind: .word,
                text: segment.text,
                isRemoved: model.isShareDraftWordDeleted(draftID: draft.id, segmentID: segment.id),
                decisionID: nil,
                segmentID: segment.id
            )
        }
        let pauses = (draft.cleanup?.decisions ?? [])
            .filter { $0.kind == .longPause }
            .map { decision in
                let duration = Double(max(0, decision.endMs - decision.startMs)) / 1_000
                return Build23SharingReviewTokenSnapshot(
                    id: "pause:\(decision.id)",
                    kind: .pause,
                    text: String(format: "[%.1fs pause]", duration),
                    isRemoved: decision.accepted,
                    decisionID: decision.id,
                    segmentID: nil
                )
            }
        let starts = Dictionary(uniqueKeysWithValues: (draft.interjection.alignedTranscript?.segments ?? []).map {
            ("word:\($0.id)", $0.startMs)
        } + (draft.cleanup?.decisions ?? []).map {
            ("pause:\($0.id)", $0.startMs)
        })
        return (words + pauses).sorted {
            let lhsStart = starts[$0.id] ?? 0
            let rhsStart = starts[$1.id] ?? 0
            return lhsStart == rhsStart ? $0.id < $1.id : lhsStart < rhsStart
        }
    }

    nonisolated private static func roundTrippedPreview(fileURL: URL) throws -> Build23VerifiedRecipientPreview {
        let extractionDirectory = FileManager.default.temporaryDirectory
            .appending(path: "build-23-recipient-preview-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: extractionDirectory) }
        let verified = try SpokenMarginsPackageArchive.read(
            from: fileURL,
            extractingAssetsTo: extractionDirectory
        )
        guard let contentDigest = verified.manifest.contentDigest else {
            throw SpokenMarginsPackageArchiveError.invalidDigest
        }
        let margins = verified.commentaryLayers.flatMap(\.interjections).map { record in
            let representation = record.defaultRepresentation
            return Build23RecipientPreviewMargin(
                id: record.packageScopedId,
                reviewedText: representation?.approvedTranscript ?? "",
                representation: representation?.kind,
                positionDescription: positionDescription(for: record.anchor),
                includesVoice: representation?.assetId != nil
            )
        }
        let fileByteCount = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return Build23VerifiedRecipientPreview(
            packageID: verified.manifest.packageId,
            contentDigest: contentDigest,
            fileURL: fileURL,
            fileByteCount: fileByteCount,
            itemTitle: verified.manifest.item.title,
            senderLabel: SharedPacketArrival.snapshotSenderLabel(verified.manifest.senderDisplayLabel),
            transport: transport(verified.manifest.itemTransport.kind),
            margins: margins,
            voiceAssetCount: verified.manifest.assets.filter {
                [SpokenMarginsAssetRole.originalVoice, SpokenMarginsAssetRole.cleanedVoice, SpokenMarginsAssetRole.summaryVoice, SpokenMarginsAssetRole.ttsVoice].contains($0.role)
            }.count,
            acousticEvidenceCount: verified.manifest.assets.filter {
                $0.role == SpokenMarginsAssetRole.acousticSignature
            }.count,
            listeningMapProposalCount: verified.listeningMapProposals.count,
            disclosures: SharingRightsPresentation.disclosures(for: verified)
        )
    }

    nonisolated private static func positionDescription(for anchor: PortableAnchorEvidence) -> String {
        if let mediaTimeMs = anchor.mediaTimeMs {
            let totalSeconds = max(0, mediaTimeMs / 1_000)
            return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
        }
        if let exactText = anchor.exactText?.nilIfEmpty {
            return "Near “\(String(exactText.prefix(80)))”"
        }
        if let roughPercent = anchor.roughPercent {
            return "About \(roughPercent)% through"
        }
        return "Position will be resolved after import"
    }

    nonisolated private static func positionDescription(for resolution: ImportedAnchorResolution, paragraphs: MarginPlaceIndex? = nil) -> String {
        let paragraph = resolution.localStartChar.flatMap { paragraphs?.paragraph(atChar: $0) }
        return SharedMarginPlacementWording.importSheetLine(for: resolution, paragraph: paragraph)
    }

    nonisolated private static func transport(_ kind: SharedItemTransportKind) -> Build23RecipientTransport {
        switch kind {
        case .reference: return .reference
        case .embeddedText: return .embeddedText
        case .recipientSupplied: return .recipientSupplied
        }
    }

    private static func acceptedSourceKinds(for itemType: SharedItemType) -> [String] {
        switch itemType {
        case .pdf: return ["PDF"]
        case .epub: return ["EPUB"]
        case .podcast: return ["Podcast link", "Audio file"]
        case .text: return ["Pasted text", "Web article", "Text file", "PDF", "EPUB"]
        case .other: return ["Text", "Document", "Audio"]
        }
    }
}
