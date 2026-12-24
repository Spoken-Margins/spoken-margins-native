import Foundation
import SessionKit
import SessionKitPersistence

/// The Terms sheet before the first playback read by James or Lily (#781).
extension Gate1AppModel {
    /// What a listener asked for before the Terms sheet came up, so it is done once they answer. It lives here, not in
    /// `Gate1AppModel.swift`, to keep that file under its ceiling (scripts/hot_file_ratchet.py).
    enum PendingPlaybackAfterTerms {
        /// Start on an item, carrying the item it was for: something else can change `activeItemId` while the sheet is
        /// up (Done's first listen on a first run), and the answer must start the item the listener chose (#5547).
        case startItem(String)
        case resumeSession(String)
        case jumpToChapter(String, fromTimeline: Bool)
        case playSourceFromBeginning(fromTimeline: Bool)
        /// A Timeline row for a footnote (#3777, Design PR 7).
        case playFootnote(label: String, fromTimeline: Bool)
    }

    func requireTermsDecisionBeforePlayback(_ action: PendingPlaybackAfterTerms) -> Bool {
        // Almost every Play lands here with the Terms answered, so the item is read only when they could matter.
        let bundledVoicePending = pendingTermsVoiceSelection?.isOnDeviceVoice == true
        guard PlaybackTermsGate.mayRequireTerms(
            termsAccepted: hasAcceptedCurrentTerms, bundledVoicePending: bundledVoicePending
        ) else {
            return false
        }
        // The item the action plays: chapter jumps, footnote rows and play-from-start go through ensureSessionForSelectedItem,
        // which plays activeItemId; start() names its item.
        let itemId: String? = switch action {
        case .startItem(let itemId): itemId
        case .jumpToChapter, .playSourceFromBeginning, .playFootnote: activeItemId
        case .resumeSession(let sessionId): (try? store?.loadSession(id: sessionId))?.itemId
        }
        // The summary carries the source type the gate looks at, without the item's text.
        let item = itemId.flatMap { id in try? store?.loadItemSummary(id: id) }
        // Only text read by James or Lily needs the Terms; a podcast never does (#781).
        guard PlaybackTermsGate.requiresTerms(
            for: item, termsAccepted: hasAcceptedCurrentTerms, bundledVoicePending: bundledVoicePending
        ) else {
            return false
        }
        pendingPlaybackAfterTerms = action
        termsHeldStart = TermsHeldStart(itemId: itemId) // after the line above, whose didSet clears it
        isTermsOfUsePresented = true
        diagnostics["termsGate"] = "presented_for_first_playback"
        statusMessage = "Choose whether to enable the improved on-device voice before playback begins."
        return true
    }

    /// The Terms sheet's waiting start, and what a tap asked to do once its item has started (#6762).
    struct TermsHeldStart {
        /// The item the held start plays: the one a tap's place must be in.
        let itemId: String?
        /// The rest of the tap, kept by `startItemOrHoldForTerms`. It runs once, after the answer, only when that item is
        /// the open session; a start that still doesn't happen (offline, a recording) drops it.
        var thenAtPlace: (@MainActor (Gate1AppModel) -> Void)?
    }

    /// The one way a tap that goes to a place in an item (a friend's Margin, a review, a reply, a stop, a draft's changes)
    /// starts that item (#6762). The start may bring up the Terms sheet before the first James or Lily listen; then nothing
    /// has started yet, and a tap that went on to check `snapshot.itemId` would lose its place, so the item opened at 0%.
    /// Here the rest of the tap, `thenAtPlace`, is kept with the sheet's waiting start and runs once the listener answers
    /// it either way and the item has started, given the start `startItem` chose. When `heldForTerms` comes back true the
    /// caller stops and does nothing more. `thenAtPlace` is usually the same tap again, which finds the item open and
    /// goes straight to its place.
    /// `scripts/tests/test_terms_held_start.py` fails when a caller checks `snapshot.itemId` after a bare `startItem(id:)`.
    @discardableResult
    func startItemOrHoldForTerms(
        id itemId: String, catchUp: Bool = false,
        thenAtPlace: @escaping @MainActor (Gate1AppModel, PlayRule.StartAction?) -> Void
    ) -> TermsHeldTapStart {
        let alreadyWaiting = pendingPlaybackAfterTerms != nil
        let action = startItem(id: itemId, catchUp: catchUp)
        // Only a sheet this start brought up holds the tap, and only for this item's start.
        guard !alreadyWaiting, pendingPlaybackAfterTerms != nil, isTermsOfUsePresented,
              termsHeldStart?.itemId == itemId else { return TermsHeldTapStart(action: action, heldForTerms: false) }
        termsHeldStart?.thenAtPlace = { model in thenAtPlace(model, action) }
        diagnostics["termsGate.heldTap"] = "held"
        return TermsHeldTapStart(action: action, heldForTerms: true)
    }

    /// What `startItemOrHoldForTerms` did: `startItem`'s own answer, and whether the Terms sheet holds the tap.
    struct TermsHeldTapStart {
        let action: PlayRule.StartAction?
        let heldForTerms: Bool
    }

    /// The Terms sheet's waiting start and held tap, taken once by its answer.
    func takePendingPlaybackAfterTerms() -> (action: PendingPlaybackAfterTerms, held: TermsHeldStart?)? {
        let held = termsHeldStart
        defer { pendingPlaybackAfterTerms = nil } // its didSet drops the held tap
        return pendingPlaybackAfterTerms.map { ($0, held) }
    }

    /// Runs what the listener asked for before the Terms sheet came up, then the rest of a held tap (#6762).
    func continuePlaybackAfterTerms(_ pending: (action: PendingPlaybackAfterTerms, held: TermsHeldStart?)?) {
        guard let pending else { return }
        let (action, held) = pending
        switch action {
        case .startItem(let itemId): if activeItemId == itemId { start() } else { startNewSession(id: itemId) } // #5547
        case .resumeSession(let sessionId):
            guard let session = try? store?.loadSession(id: sessionId) else {
                reportFailure("The listening session could not be restored after choosing a voice.")
                return
            }
            resumeSession(session)
        case .jumpToChapter(let chapterId, let fromTimeline):
            if let chapter = selectedItem.chapters.first(where: { $0.id == chapterId }) {
                jumpToChapter(chapter, fromTimeline: fromTimeline)
            } else if let chapter = selectedItem.mediaChapters.first(where: { $0.id == chapterId }) {
                jumpToMediaChapter(chapter, fromTimeline: fromTimeline)
            } else {
                reportFailure("The selected chapter could not be restored after choosing a voice.")
            }
        case .playSourceFromBeginning(let fromTimeline):
            playSourceFromBeginning(fromTimeline: fromTimeline)
        case .playFootnote(let label, let fromTimeline): playFootnote(label: label, fromTimeline: fromTimeline)
        }
        // The held tap goes on only into the item it was for, once that item really started: a start refused after the
        // answer (offline, a recording) said why, and its place is dropped, never kept for a later start.
        guard let held, let thenAtPlace = held.thenAtPlace else { return }
        guard let itemId = held.itemId, snapshot.itemId == itemId, hasActiveSession, !isTermsOfUsePresented else {
            diagnostics["termsGate.heldTap"] = "dropped"
            return
        }
        diagnostics["termsGate.heldTap"] = "continued"
        thenAtPlace(self)
    }
}
