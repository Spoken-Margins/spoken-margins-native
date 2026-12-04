import Foundation
import SessionKit
import SessionKitFeeds

// A named collection from the listener's own AI (#5474): opening its follow preview, settling it afterwards, Following's
// row for it (Dismiss with Undo), and taking the listener to the collection once it is made. Kept out of
// Gate1AppModel.swift.
extension Gate1AppModel {
    /// A follow preview wired to the app's follow path, the AI's suggestions and the listener's collections. The catalog
    /// drawer and Your AI's New shows sheet both make theirs here, so an import behaves the same wherever it opens.
    func makeOPMLImport() -> OPMLImportModel {
        let importer = OPMLImportModel(
            subscriptions: { [weak self] in self?.feedSubscriptions ?? [] },
            follow: { [weak self] feedURL in
                guard let self else { throw CancellationError() }
                _ = try await self.followCatalogFeed(feedURL, refreshAfter: false)
            },
            didFollow: { [weak self] in self?.refreshFollowedSources(force: false, trigger: .afterFollow) }
        )
        // A show followed from any list leaves the AI's suggestions (#4683).
        importer.onFollowed = { [weak self] in self?.aiFollowSuggestionsModel.remove(urls: $0) }
        // A file's lists, includes and rules (#4046 PR 5, 8, 13).
        importer.existingLists = { FollowListsState.shared.lists }
        importer.saveExtras = { [weak self] extras in await self?.saveOPMLImportExtras(extras) }
        // A collection from the listener's AI leaves Following once a show was followed or it was saved (#5474, 2e).
        importer.onCollectionSettled = { [weak self] key, followedAny, savedList in
            self?.aiFollowListsModel.settle(key: key, followedAny: followedAny, savedList: savedList)
        }
        return importer
    }

    /// Ids of the listener's collections that came from a web address. A collection from the AI never merges into one.
    var collectionIDsWithOwnLink: Set<String> {
        let links = ListLinksState.shared.links
        return Set(FollowListsState.shared.lists.map(\.id).filter { ListLinkScreens.ownLink(ofList: $0, in: links) != nil })
    }

    /// A preview of the waiting collection `key`, or nil when it no longer waits.
    func makeAIFollowListImport(key: String) -> OPMLImportModel? {
        guard let list = aiFollowListsModel.list(key: key) else { return nil }
        let importer = makeOPMLImport()
        importer.load(aiList: list, linkedListIDs: collectionIDsWithOwnLink)
        return importer
    }

    /// Opens the waiting collection's preview in the catalog drawer: Following's row, the Library card, Your AI's Paste
    /// row, Paste & go and the banner's Review. While another preview is still following, the collection keeps waiting
    /// and the listener is told so.
    func openAIFollowList(_ key: String, in drawer: CatalogDrawerModel) {
        if drawer.shortcutImport?.isFollowing == true {
            reportWarning(AIFollowSuggestionsRow.stillFollowingMessage)
            return
        }
        guard let importer = makeAIFollowListImport(key: key) else { return }
        importer.onShowCollection = { [weak self, weak drawer] listID in
            drawer?.finishAfterShortcutImport()
            self?.showFollowingCollection(listID)
        }
        drawer.openImport(importer)
    }

    /// The banner's Review (the Quick Folder, Shortcuts or the handoff folder brought the collection in).
    func reviewAIFollowList(_ key: String) {
        guard let drawer = aiFollowListsModel.drawer else { return }
        openAIFollowList(key, in: drawer)
    }

    /// Dismiss on a waiting collection's row: it goes, with the existing dismiss banner and its Undo.
    func dismissAIFollowListWithUndo(_ key: String) {
        let lists = aiFollowListsModel
        guard let removed = lists.remove(key: key) else { return }
        presentDismissUndo(title: removed.name) { lists.restore(removed) }
    }

    /// The result's collection row: the collection on Following, through the same route as the Library's "In Following"
    /// line (#4343).
    func showFollowingCollection(_ listID: String) {
        CollectionLinkRouter.shared.open(.following(listID), model: self)
    }
}
