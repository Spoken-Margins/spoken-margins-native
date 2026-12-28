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

    /// An own spoken Margin played back to its end while an ending is owed.
    func noteFirstRunPathHeard(marginId: String) {
        let store = firstRunPathStore
        guard let path = store.owedPath else { return }
        if let margin = marginRows.first(where: { $0.interjection.id == marginId })?.interjection,
           !path.fits(firstRunPathFacts(margin)) { return }
        settleFirstRunPathHeard(path, token: marginId)
    }

    /// An own written Margin was saved and its card showed. Its row may not be read yet, so it is named by item.
    func noteFirstRunPathWritten(itemId: String) {
        guard let path = firstRunPathStore.owedPath else { return }
        settleFirstRunPathHeard(path, token: Self.firstRunPathItemToken + itemId)
    }

    private static let firstRunPathItemToken = "item:"

    private func settleFirstRunPathHeard(_ path: FirstRunPath, token: String) {
        let store = firstRunPathStore
        store.heardMarginId = token
        // Give feedback's ending is "Send the paper back" on pause (#5603), which needs no sheet: it has shown.
        if path.ending == .sendPaperBack, firstRunPathHeardMargin(for: path) != nil {
            store.markShown(path)
            store.clearHeardMargin()
            MarginDestinationQuestion().answeredByPath(path)
        }
        objectWillChange.send() // the destination presenter reads UserDefaults, which publishes nothing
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
            found = marginRows.first { $0.interjection.id == token }?.interjection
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
