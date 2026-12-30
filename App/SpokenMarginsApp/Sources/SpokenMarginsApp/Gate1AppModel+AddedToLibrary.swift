import Foundation
import SessionKit

/// #784, #5876: "Added <title> to Library." gets one next step: Play now when nothing is in Now Playing, Play next when
/// something is, or Follow for a show's link the listener doesn't follow yet. Nothing plays or follows by itself: only
/// the tap does, and Play now only if Now Playing is still empty then.
extension Gate1AppModel {
    var nowPlayingIsEmpty: Bool {
        AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: snapshot.sessionId, phase: snapshot.phase)
    }

    /// - Parameters:
    ///   - show: the show a copied show's link added the newest episode of (`ShowLinkRule`); nil for anything else.
    ///   - alreadyHere: the import found the same text already in the Library (an article added again).
    func reportAddedToLibrary(title: String, itemId: String, show: ShowOffer? = nil, alreadyHere: Bool = false) {
        if let capture = libraryCollections.importCapture { // a collection import says it once, at the end (#3769)
            capture.recordAdded(itemId)
            startPublicSourceCheck(itemId: itemId)
            return
        }
        // Says, in Diagnostics, whether the Library lists what this confirmation says was added, and if not, why (#4178):
        // in the Collections view an item inside a collection is listed in its collection's row (#3769).
        diagnostics["addedToLibraryVisibility"] = LibraryCollectionListEngine.addedItemVisibility(
            itemId: itemId, rows: libraryItems, collections: libraryCollectionsShown.collections, query: libraryQuery,
            mode: libraryCollections.viewMode)
        if !alreadyHere {
            startPublicSourceCheck(itemId: itemId) // the listener added this item: the one moment to look at its public copy (#3449)
        }
        if reportFreeOpening(title: title, itemId: itemId, alreadyHere: alreadyHere) { return } // #7148
        let confirmation = AddedToLibraryConfirmation(
            title: title, nowPlayingIsEmpty: nowPlayingIsEmpty, show: show, showIsFollowed: show.map(isFollowing) ?? false)
        let message = alreadyHere
            ? AddedToLibraryConfirmation.message(for: .alreadyHere, title: title) ?? confirmation.message
            : confirmation.message
        reportConfirmation(message, action: nextStepAction(confirmation.nextStep, title: title, itemId: itemId),
                           naming: show?.title ?? title, wholeSentence: alreadyHere ? AddedToLibraryConfirmation.bannerMessage(for: .alreadyHere, title: title) : nil)
    }

    /// The banner for a cut article, or for the whole one arriving beside its opening (#7148). False when neither.
    @discardableResult
    func reportFreeOpening(title: String, itemId: String, alreadyHere: Bool = false) -> Bool {
        guard let row = libraryItems.first(where: { $0.id == itemId }) else { return false }
        let opening: AddedToLibraryConfirmation.Opening
        if row.openingOnly {
            opening = alreadyHere ? .stillCut : .added
        } else if !alreadyHere, row.openingMark == false,
                  FreeOpening.opening(completedBy: .init(row), in: libraryItems.map(FreeOpening.Copy.init)) != nil {
            opening = .wholeArrived
        } else {
            return false
        }
        let confirmation = AddedToLibraryConfirmation(title: title, nowPlayingIsEmpty: nowPlayingIsEmpty, opening: opening)
        reportConfirmation(confirmation.message, action: nextStepAction(confirmation.nextStep, title: title, itemId: itemId),
                           naming: title,
                           wholeSentence: opening == .added ? FreeOpening.addedSpokenMessage(title: title) : nil)
        return true
    }

    /// Whether the banner's next step is done: the listener opened or started the item, something else started (Play now),
    /// or the show is followed. The banner then leaves (#6208).
    private func nextStepIsDone(_ step: AddedToLibraryConfirmation.NextStep, itemId: String) -> Bool {
        let followed: Bool
        if case .follow(let show) = step { followed = isFollowing(show) } else { followed = false }
        return FeedbackBannerSurroundings.isDone(step, itemId: itemId, showIsFollowed: followed, context: feedbackSurroundings)
    }

    /// The banner's one action for the next step (#5876).
    private func nextStepAction(_ step: AddedToLibraryConfirmation.NextStep, title: String, itemId: String) -> UserFeedbackEvent.Action {
        switch step {
        case .playNow:
            UserFeedbackEvent.Action(
                title: "Play now",
                accessibilityLabel: AddedToLibraryConfirmation.playNowAccessibilityLabel(title: title),
                identifier: "app.feedback.playNow",
                perform: { [weak self] in self?.playNowAfterAdding(itemId: itemId) },
                isDone: { [weak self] in self?.nextStepIsDone(step, itemId: itemId) ?? true })
        case .playNext:
            // Its own "<title> plays next." replaces this banner.
            UserFeedbackEvent.Action(
                title: "Play next",
                accessibilityLabel: AddedToLibraryConfirmation.playNextAccessibilityLabel(title: title),
                identifier: "app.feedback.playNext",
                perform: { [weak self] in self?.queuePlayNext(itemId: itemId, onBanner: true) },
                isDone: { [weak self] in self?.nextStepIsDone(step, itemId: itemId) ?? true })
        case .getTheRest:
            UserFeedbackEvent.Action(
                title: FreeOpening.getTheRest,
                accessibilityLabel: FreeOpening.getTheRestAccessibilityLabel(title: title),
                identifier: "app.feedback.getTheRest",
                perform: { GetTheRestWatch.shared.ask(about: itemId) },
                isDone: { [weak self] in self?.nextStepIsDone(step, itemId: itemId) ?? true })
        case .follow(let show):
            // The Follow sheet's follow-by-link path, with its "Following <Show>." line and Undo.
            UserFeedbackEvent.Action(
                title: "Follow",
                accessibilityLabel: AddedToLibraryConfirmation.followAccessibilityLabel(show: show.title),
                identifier: "app.feedback.follow",
                perform: { [weak self] in
                    Task { @MainActor [weak self] in _ = await self?.followLinkWithUndo(show.feedURL.absoluteString) }
                },
                isDone: { [weak self] in self?.nextStepIsDone(step, itemId: itemId) ?? true })
        }
    }

    /// Whether the listener already follows the offered feed, compared as the follow path names a subscription: by the
    /// feed's address, lowercased (`FollowedSourceCoordinator.follow(candidate:)`).
    func isFollowing(_ show: ShowOffer) -> Bool {
        let address = show.feedURL.absoluteString.lowercased()
        return feedSubscriptions.contains { $0.source.canonicalURL.lowercased() == address }
    }

    /// #828: Safari shares imported at launch or foreground. One item gets the usual confirmation with Play now;
    /// several share one message with no button. Nothing plays by itself.
    /// `outcomes` names the shared files that were a new draft, the same text again or asked about (#5523): one of those
    /// on its own gets its own banner; in a batch it counts as added, and the same text again is counted apart.
    func reportPendingHandoffsAdded(itemIds: [String], outcomes: [String: ImportOutcome] = [:]) {
        // The same page shared twice before foreground saves one item twice.
        var seen = Set<String>()
        let itemIds = itemIds.filter { seen.insert($0).inserted }
        guard !itemIds.isEmpty else { return }
        settleSafariOfferAfterShare(addedItemCount: itemIds.count) // the share back from Safari closes the stale offer (#5892)
        // A share that drains while a folder or link list arrives keeps its own item and its own banner: left to the
        // import's capture, it would be counted as one of the list's links and its banner held (#4683).
        reportPastImportCapture {
            switch AddedToLibraryConfirmation.batchBanner(outcomes: itemIds.map { outcomes[$0] ?? .added }) {
            case .single(let index, let outcome):
                let itemId = itemIds[index]
                let title = libraryItems.first { $0.id == itemId }?.title ?? "Shared source"
                reportImportOutcome(outcome, title: title, itemId: itemId)
            case .counted(let added, let alreadyHere):
                reportConfirmation(AddedToLibraryConfirmation.message(
                    addedCount: added, alreadyHere: alreadyHere, nowPlayingIsEmpty: nowPlayingIsEmpty))
            }
        }
    }

    /// Starts the added item through the normal start path, which opens the playback screen. If
    /// something started in the meantime, the tap does nothing: imports never replace what's playing.
    func playNowAfterAdding(itemId: String) {
        guard nowPlayingIsEmpty else { return }
        startItem(id: itemId)
    }
}
