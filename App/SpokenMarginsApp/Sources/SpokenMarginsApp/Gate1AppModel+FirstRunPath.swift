import Foundation
import SessionKit

/// #6008: what a picked path reads from the app. The rules are `FirstRunPath` in SessionKit; nothing is stored on the model.
extension Gate1AppModel {
    private var firstRunPathStore: FirstRunPathStore { FirstRunPathStore() }

    func firstRunPathFacts(_ margin: Interjection) -> FirstRunPath.MarginFacts {
        let store = firstRunPathStore
        // Give feedback needs no sheet: it is settled as its Margin is heard, on the item that is open.
        let theirPaper = selectedItem.id == margin.itemId && selectedItem.feedbackPaper
        return .init(
            onEssayItem: store.essayItemIds.contains(margin.itemId),
            onTheirPaper: theirPaper,
            canBeShared: MarginPlacePresentation.offersShare(margin) && margin.itemId != Self.welcomeSampleItemId
        )
    }

    /// An ending is owed and this new Margin fits it, so it plays back too (`HearItLand.plan`).
    func firstRunPathOwes(_ margin: Interjection) -> Bool {
        guard let path = firstRunPathStore.owedPath else { return false }
        return path.fits(firstRunPathFacts(margin))
    }

    /// The same question for a written Margin, whose row may not be read yet: asked by its item.
    func firstRunPathOwesWritten(itemId: String) -> Bool {
        let store = firstRunPathStore
        guard let path = store.owedPath else { return false }
        return path.fits(.init(
            onEssayItem: store.essayItemIds.contains(itemId),
            onTheirPaper: selectedItem.id == itemId && selectedItem.feedbackPaper,
            canBeShared: itemId != Self.welcomeSampleItemId
        ))
    }

    /// An own spoken Margin played back to its end while an ending is owed. `marginIdentity` is the moment's, which
    /// names the session too (`Interjection.sessionScopedId`): a bare id repeats in every listening pass.
    func noteFirstRunPathHeard(marginIdentity: String, itemId: String) {
        guard let path = firstRunPathStore.owedPath else { return }
        if path == .feedback { return settleFirstRunPaper(itemId: itemId) }
        if let margin = marginRows.first(where: { $0.interjection.sessionScopedId == marginIdentity })?.interjection,
           !path.fits(firstRunPathFacts(margin)) { return }
        settleFirstRunPathHeard(token: marginIdentity)
    }

    /// An own written Margin was saved and its card showed. Its row may not be read yet, so it is named by item.
    func noteFirstRunPathWritten(itemId: String) {
        // One that doesn't fit leaves the Margin the ending is about in place.
        guard let path = firstRunPathStore.owedPath, firstRunPathOwesWritten(itemId: itemId) else { return }
        if path == .feedback { return settleFirstRunPaper(itemId: itemId) }
        settleFirstRunPathHeard(token: Self.firstRunPathItemToken + itemId)
    }

    private static let firstRunPathItemToken = "item:"

    private func settleFirstRunPathHeard(token: String) {
        firstRunPathStore.heardMarginId = token
        objectWillChange.send() // the destination presenter reads UserDefaults, which publishes nothing
    }

    /// Give feedback's ending is "Send the paper back" on pause (#5603), which needs no sheet: a Margin on their paper
    /// is all it takes, read from the open item so an unread Margin row can't delay it.
    private func settleFirstRunPaper(itemId: String) {
        guard selectedItem.id == itemId, selectedItem.feedbackPaper else { return }
        firstRunPathStore.markShown(.feedback)
        MarginDestinationQuestion().answeredByPath(.feedback)
    }

    /// The Margin the owed ending is about: the heard one, never just the newest. Nil until its row is read, or when it
    /// doesn't fit (a written Margin outside the path).
    func firstRunPathHeardMargin(for path: FirstRunPath) -> Interjection? {
        guard let token = firstRunPathStore.heardMarginId else { return nil }
        let found: Interjection?
        if token.hasPrefix(Self.firstRunPathItemToken) {
            let itemId = String(token.dropFirst(Self.firstRunPathItemToken.count))
            found = marginRows.map(\.interjection).filter { $0.itemId == itemId }.max { $0.createdAt < $1.createdAt }
        } else {
            found = marginRows.first { $0.interjection.sessionScopedId == token }?.interjection
        }
        return found.flatMap { path.fits(firstRunPathFacts($0)) ? $0 : nil }
    }

    /// The friend's item and how many of its Margins that can play are still unheard, while the four wait for it (#6008).
    func firstRunFriendWaiting() -> (itemId: String, unheard: Int)? {
        let paths = firstRunPathStore
        guard paths.picturesOwed, let itemId = paths.friendItemId else { return nil }
        let unheard = newSharedMargins(itemId: itemId).count
        if unheard > 0 { paths.friendHadPlayable = true }
        return (itemId, unheard)
    }

    /// Whether the friend who arrived has finished what they were sent, so the four can show (#6008).
    func firstRunFriendPicturesDue(itemId: String, unheard: Int, somethingElseDue: Bool) async -> Bool {
        let paths = firstRunPathStore
        guard let store else { return false }
        let finished = (try? await Self.offMain {
            let item = try store.loadItem(id: itemId)
            return ItemFinishedRule.isFinished(item, sessions: (try? store.loadSessions(itemId: itemId)) ?? [])
        }) ?? false
        return FirstRunFriendPictures.isDue(
            playableFriendMargins: paths.friendHadPlayable ? 1 : 0,
            unheardPlayableMargins: unheard,
            itemFinished: finished,
            somethingPlaying: snapshot.status.isPlaybackActive,
            arrivedOnLibrary: true,
            somethingElseDue: somethingElseDue)
    }
}
