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
            guard libraryCollections.hasRead,
                  let list = lists.first(where: { $0.id == listID }),
                  let collection = CollectionNames.collection(pairedWith: listID, collections: collections, lists: lists)
            else { return nil }
            // Recently Deleted is not counted: the row's progress counts only items still in the Library.
            let saved = model.libraryCollectionRows.first { $0.collectionID == collection.id }?.progress.itemCount ?? 0
            return Link(
                target: .library(collection.id), symbol: AppRoot.library.systemImage,
                text: CollectionNamesWords.inLibrary(savedCount: saved),
                accessibilityLabel: CollectionNamesWords.libraryLinkAccessibilityLabel(name: list.name, savedCount: saved),
                identifier: "collection.link.library")
        case .library(let collectionID):
            guard listsState.hasRead,
                  let collection = collections.first(where: { $0.id == collectionID }),
                  let list = CollectionNames.list(pairedWith: collectionID, collections: collections, lists: lists)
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
