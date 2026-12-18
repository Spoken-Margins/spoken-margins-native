import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

/// Onboarding progress, the onboarding card and the guided tour's steps (#1020).
extension Gate1AppModel {
    var guidedOnboardingStage: GuidedOnboardingStage { onboardingProgress.stage }

    var isOnboardingCardDismissed: Bool { onboardingProgress.isCardDismissed }

    var onboardingCoreCompletedCount: Int { onboardingProgress.coreCompletedCount }

    var hasCompletedCoreOnboarding: Bool { onboardingProgress.hasCompletedCore }

    var shouldShowOnboardingCard: Bool {
        onboardingProgress.shouldShowCard(
            suppressed: Self.isRunningUnitTests || UITestingHooks.suppressesFirstRun
        )
    }

    /// The coach waits for the prompt even while a friend listen hides it (#3790): hiding the prompt there must not
    /// bring the coach up under the friend's Margin. Since #5602 the prompt comes later than audio's start, so the coach
    /// waits while the prompt is unseen at all, not only while it is due.
    var shouldShowGuidedOnboardingCoach: Bool {
        !isFirstMarginPromptUnseen
            && onboardingProgress.shouldShowCoach(guidedItemIsSelected: selectedItem.id == Self.guidedOnboardingItemId)
    }

    /// The prompt is still to come for this listener: no Margin yet and the prompt never tapped or dismissed.
    private var isFirstMarginPromptUnseen: Bool {
        onboardingProgress.shouldShowFirstMarginPrompt(hasActiveSession: hasActiveSession, suppressed: isFirstRunSuppressed)
    }

    /// One thing asks for attention at a time (#2852): the prompt and the coach share the Now Playing screen, so the
    /// coach waits for the prompt. The Library strip is on another screen and is never up with the prompt. A friend
    /// listen on this item gives the screen to the friend's Margin, so the prompt is not drawn then (#3790).
    var isFirstMarginPromptShowing: Bool {
        isFirstMarginPromptDue && !friendListenState.isInProgress
    }

    /// The prompt's own rule, before a friend listen is taken into account. Since #5602 it waits for the first natural
    /// pause in what is playing (`FirstMarginPromptClock`), read only once the rest of the rule says it is due.
    private var isFirstMarginPromptDue: Bool {
        onboardingProgress.shouldShowFirstMarginPrompt(
            hasActiveSession: hasActiveSession, suppressed: isFirstRunSuppressed
        ) && FirstMarginPromptClock.reached(self)
    }

    private var isFirstRunSuppressed: Bool { Self.isRunningUnitTests || UITestingHooks.suppressesFirstRun }

    /// Whether a friend's Margins are playing, or about to, on the item the Now screen shows, read from what the model
    /// already holds (the open item's layers, the pinned card): no store read. The words and rule are `FriendListenState`.
    var friendListenState: FriendListenState {
        // A friend's Margins come from the item's layers and play on the item that is playing, so any other case is no
        // friend listen. This runs on every playback tick, so the cheap answers come before the card is built.
        let layers = selectedItem.importedCommentaryLayers
        guard !layers.isEmpty, selectedItem.id == snapshot.itemId else { return .none }
        // Only the Margins placed on the playing clock (#5409): an article playing its recording can't compare a Margin
        // placed by characters with its playhead (audit on #5422).
        let entries = SharedMarginReview.placeable(SharedMarginReview.entriesInMemory(
            layers: layers, records: selectedItem.importedCommentaryInterjections, durationMs: selectedItem.mediaDurationMs),
            on: reviewSourceClock)
        let entryCount = FriendListenState.aheadCount(
            entries, mediaTimeMs: isMediaPlaybackSnapshot ? (snapshot.currentMediaTimeMs ?? 0) : nil,
            textStart: snapshot.currentTextStart,
            isAtEnd: snapshot.currentPlaybackProgressPercent >= ItemFinishedRule.atEndPercent)
        return FriendListenState(
            selectedItemId: selectedItem.id, playingItemId: snapshot.itemId,
            entryCount: entryCount, pinnedCard: pinnedMarginCard)
    }

    /// The end card asks for a Margin of the listener's own, so it counts as the first-Margin prompt: once it shows, the
    /// prompt does not come back (#3790). The Now screen calls this when the friend-listen state changes.
    func noteFriendListen() {
        guard !isFirstRunSuppressed else { return }
        let state = friendListenState
        changeOnboardingProgress { $0.noteFriendListen(state) }
    }

    /// Either way the prompt has been seen: it does not come back.
    func dismissFirstMarginPrompt() {
        changeOnboardingProgress { $0.firstMarginPromptSeen() }
    }

    /// The prompt's tap: the same Add a Margin as the button below; the microphone line and the written fallback
    /// are that flow's.
    func addFirstMargin() {
        beginInterjection()
        // A tap Add a Margin refused (a save under way, a skim) leaves the prompt for the next try.
        if isRequestingRecordingPermission || snapshot.isRecording { dismissFirstMarginPrompt() }
    }

    func isOnboardingStepComplete(_ step: OnboardingStep) -> Bool {
        onboardingProgress.isComplete(step)
    }

    func markOnboardingSteps(_ steps: Set<OnboardingStep>) {
        changeOnboardingProgress { $0.mark(steps) }
    }

    func setGuidedOnboardingStage(_ stage: GuidedOnboardingStage) {
        changeOnboardingProgress { $0.setStage(stage) }
    }

    /// Applies one transition to a copy, then stores it and writes only the UserDefaults keys it names.
    /// A transition that changes nothing leaves the published value alone, so views are not redrawn for it.
    func changeOnboardingProgress(_ transition: (inout OnboardingProgress) -> OnboardingProgress.Change) {
        var updated = onboardingProgress
        let change = transition(&updated)
        guard !change.isEmpty else { return }
        onboardingProgress = updated
        if change.contains(.steps) {
            UserDefaults.standard.set(updated.storedSteps, forKey: Self.onboardingStepsKey)
        }
        if change.contains(.stage) {
            UserDefaults.standard.set(updated.storedStage, forKey: Self.guidedOnboardingStageKey)
        }
        if change.contains(.card) {
            UserDefaults.standard.set(updated.isCardDismissed, forKey: Self.onboardingCardDismissedKey)
        }
    }

    /// `items` are the Library's live items, taken from the read the caller already made (#2507). Returns whether the
    /// Library holds a Margin, from the one read this already makes (the Watch card's "a Margin at launch", #4563).
    @discardableResult
    func reconcileOnboardingEvidence(items: [LibraryItemSummary], store: SQLiteSessionStore) throws -> Bool {
        var evidence = OnboardingEvidenceClassifier.sourceSteps(items: items)
        // Only marks onboarding and the Watch card: a read that keeps failing reads as "no Margin", as it did before
        // #6386, and never fails the Library's launch.
        let hasMargin = try StoreReadRetry.retrying(orIfStillFailing: false) { try store.hasActiveInterjection() }
        if hasMargin {
            evidence.insert(.firstInterjection)
        }
        markOnboardingSteps(evidence)
        return hasMargin
    }

    func dismissOnboardingCard() {
        changeOnboardingProgress { $0.dismissCard() }
    }

    func restoreOnboardingCard() {
        changeOnboardingProgress { $0.restoreCard() }
    }

    func pauseGuidedOnboarding() {
        setGuidedOnboardingStage(.inactive)
    }

    func finishGuidedOnboarding() {
        setGuidedOnboardingStage(.inactive)
    }

    func recordTimelineInterjectionViewed(interjectionId: String) {
        guard selectedItem.interjections.contains(where: { $0.id == interjectionId }) else { return }
        recordTimelineReviewCompleted()
    }

    func recordTimelineReviewCompleted() {
        changeOnboardingProgress { $0.timelineReviewed() }
    }

    func recordSessionExported() {
        guard exportSessionId != nil else { return }
        changeOnboardingProgress { $0.sessionExported() }
    }

    func resetOnboardingProgressForTesting() {
        guard Self.isRunningUnitTests else { return }
        onboardingProgress = OnboardingProgress(storedSteps: nil, storedStage: nil, isCardDismissed: false)
        UserDefaults.standard.removeObject(forKey: Self.onboardingStepsKey)
        UserDefaults.standard.removeObject(forKey: Self.guidedOnboardingStageKey)
        UserDefaults.standard.removeObject(forKey: Self.onboardingCardDismissedKey)
    }
}
