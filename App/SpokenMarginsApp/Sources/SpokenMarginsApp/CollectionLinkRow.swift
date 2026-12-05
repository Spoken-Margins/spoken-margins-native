import SessionKit
import SwiftUI

/// The line that joins a collection's two tabs (#4343): "In your Library · 12 saved" under a Following chip and on a
/// collection's Following screen, and "In Following · 3 shows" on its Library screen. One button, at least 44 points
/// tall, that wraps; tapping it opens the other tab on that collection's screen.
///
/// It is its own view and observes the two parts itself, so the `Equatable` Following screen needs no new inputs and
/// does not redraw for it. It shows only once the other tab's part has been read, so it can appear a moment late but
/// never appears and then vanishes.
struct CollectionLinkRow: View {
    enum Side {
        /// Drawn on Following, for this Following part: links to its Library part.
        case following(listID: String)
        /// Drawn in the Library, for this Library part: links to its Following part.
        case library(collectionID: String)
    }

    let model: Gate1AppModel
    let side: Side
    /// The followed shows, for the Following part's count; only the Library side needs them.
    var subscriptions: [FeedSubscription] = []

    @ObservedObject private var listsState = FollowListsState.shared
    @ObservedObject private var libraryCollections: LibraryCollectionModel

    init(model: Gate1AppModel, side: Side, subscriptions: [FeedSubscription] = []) {
        self.model = model
        self.side = side
        self.subscriptions = subscriptions
        _libraryCollections = ObservedObject(wrappedValue: model.libraryCollections)
    }

    var body: some View {
        if let link {
            Button {
                CollectionLinkRouter.shared.open(link.target, model: model)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: link.symbol)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityHidden(true)
                    Text(link.text)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.recordingNavigationIsLocked)
            .accessibilityLabel(link.accessibilityLabel)
            .accessibilityIdentifier(link.identifier)
        }
    }

    private struct Link {
        var target: CollectionLinkRouter.Target
        var symbol: String
        var text: String
        var accessibilityLabel: String
        var identifier: String
    }

    private var link: Link? {
        let collections = libraryCollections.collections
        let lists = listsState.lists
        switch side {
        case .following(let listID):
            guard libraryCollections.hasRead, let list = lists.first(where: { $0.id == listID }) else { return nil }
            // A Following-only collection is in the Library once it holds a saved episode (#5583); its Library id is
            // built from the list's.
            let libraryID = CollectionNames.collection(pairedWith: listID, collections: collections, lists: lists)?.id
                ?? LibraryCollectionKind.followingID(listID: listID)
            // Recently Deleted is not counted: the row's progress counts only items still in the Library. The saved
            // episodes of its shows count (#5583).
            guard let row = model.libraryCollectionRows.first(where: { $0.collectionID == libraryID }) else { return nil }
            let saved = row.progress.itemCount
            return Link(
                target: .library(libraryID), symbol: AppRoot.library.systemImage,
                text: CollectionNamesWords.inLibrary(savedCount: saved),
                accessibilityLabel: CollectionNamesWords.libraryLinkAccessibilityLabel(name: list.name, savedCount: saved),
                identifier: "collection.link.library")
        case .library(let collectionID):
            guard listsState.hasRead,
                  let collection = model.shownCollection(id: collectionID),
                  let list = LibraryCollectionKind(collectionID: collectionID).followingListID
                    .flatMap({ listID in lists.first { $0.id == listID } })
                    ?? CollectionNames.list(pairedWith: collectionID, collections: collections, lists: lists)
            else { return nil }
            // Only shows still followed count.
            let shows = FollowListScreens.shows(in: list, subscriptions: subscriptions).count
            return Link(
                target: .following(list.id), symbol: AppRoot.sources.systemImage,
                text: CollectionNamesWords.inFollowing(showCount: shows),
                accessibilityLabel: CollectionNamesWords.followingLinkAccessibilityLabel(name: collection.name, showCount: shows),
                identifier: "collection.link.following")
        }
    }
}
