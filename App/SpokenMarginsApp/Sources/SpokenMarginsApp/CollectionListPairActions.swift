import Foundation
import SessionKit
import SessionKitPersistence

/// One collection on both tabs (#4343): the joins and the edits that touch a collection's Library part (`ItemCollection`)
/// and its Following part (`FollowList`) together. The rules (which parts pair, which names are taken, the order of
/// saves) are SessionKit's `CollectionNames` and `CollectionPairSteps`; these only run them against the two stores.
extension Gate1AppModel {
    /// Every collection, Library and Following parts joined by name.
    var collectionPairs: [CollectionNames.Pair] {
        CollectionNames.pairs(collections: libraryCollections.collections, lists: FollowListsState.shared.lists)
    }

    /// The Following part paired with a Library collection.
    func followingPart(ofCollection collectionID: String) -> FollowList? {
        CollectionNames.list(pairedWith: collectionID, collections: libraryCollections.collections, lists: FollowListsState.shared.lists)
    }

    /// The Library part paired with a Following part.
    func libraryPart(ofList listID: String) -> ItemCollection? {
        CollectionNames.collection(pairedWith: listID, collections: libraryCollections.collections, lists: FollowListsState.shared.lists)
    }

    /// "Collections for <show>": a tap on a Library-only collection makes its Following part, with this exact name and
    /// this show in it. Returns the line to show when it was refused or failed, or nil once the show is in it.
    func addShow(_ subscription: FeedSubscription, toLibraryOnly collection: ItemCollection) async -> String? {
        let others = libraryCollections.collections.filter { $0.id != collection.id }.map(\.name)
        do {
            try await createFollowListThrowing(named: collection.name, adding: subscription, otherNames: others)
            return nil
        } catch let refusal as CollectionPairRefusal {
            return refusal.message
        } catch {
            reportFailure(error, context: "Changing a collection failed")
            return ItemCollectionEditing.Wording.saveFailed
        }
    }

    /// An Add to Collection sheet: a tap on a Following-only collection makes its Library part, with this exact name,
    /// holding `itemIDs` in order. Returns the line to show when it was refused or failed, or nil once it is made.
    /// `banner` puts up Select's "Added … to <name>" confirmation.
    func makeLibraryPart(of list: FollowList, holding itemIDs: [String], banner: Bool) async -> String? {
        guard let store else { reportFailure("The Library isn't ready yet."); return nil }
        let others = FollowListsState.shared.lists.filter { $0.id != list.id }.map(\.name)
        switch await libraryCollections.create(name: list.name, itemIDs: itemIDs, otherNames: others, store: store) {
        case .saved:
            collectionsChanged()
            if banner {
                reportConfirmation(LibraryBulkAction.collectionBanner(
                    added: Set(itemIDs).count, selected: Set(itemIDs).count, name: list.name, isNew: true), naming: list.name)
            }
            return nil
        case .needsName: return ItemCollectionEditing.Wording.nameRequired
        case .nameTaken: return ItemCollectionEditing.Wording.nameTaken
        case .failed(let error):
            reportFailure(error, context: "Collection change failed")
            return ItemCollectionEditing.Wording.saveFailed
        }
    }

    /// The names a new Library collection may not take: every Following part's (#4343, taken means taken in either tab).
    /// Following is read from the store first, so a sheet that never read it (a friend's collection offer, a folder
    /// import on a cold launch) still sees its names.
    func followingCollectionNames() async -> [String] {
        await reloadFollowLists()
        return FollowListsState.shared.lists.map(\.name)
    }

    /// Every New collection in the Library goes through here, so none can join a Following collection by its name.
    func createLibraryCollection(
        named name: String, itemIDs: [String], store: SQLiteSessionStore
    ) async -> (outcome: LibraryCollectionModel.Outcome, collection: ItemCollection?) {
        let otherNames = await followingCollectionNames()
        return await libraryCollections.createCollection(name: name, itemIDs: itemIDs, otherNames: otherNames, store: store)
    }

    /// Renames a collection from either tab: both parts when it has both, the Following part first. Returns the line to
    /// show where the listener tried it, or nil once renamed.
    func renameCollectionPair(collectionID: String?, listID: String?, to raw: String) async -> String? {
        guard let store else { return "The Library isn't ready yet." }
        // From the Library on a cold launch, Following may never have been read: read it, so the pair and the two-tab
        // name check see its parts.
        if !FollowListsState.shared.hasRead { await reloadFollowLists() }
        let collections = libraryCollections.collections
        let lists = FollowListsState.shared.lists
        let collection = collectionID.flatMap { id in collections.first { $0.id == id } }
        let list = listID.flatMap { id in lists.first { $0.id == id } }
        guard collection != nil || list != nil else { return nil }
        let name: String
        switch CollectionNames.renamePlan(raw, collection: collection, list: list, collections: collections, lists: lists) {
        case .refused(let line): return line
        case .rename(let planned): name = planned
        }
        // Each part's name check leaves out the other part by id: after the first save their names no longer match.
        let libraryOthers = collections.filter { $0.id != collection?.id }.map(\.name)
        let followingOthers = lists.filter { $0.id != list?.id }.map(\.name)
        typealias Step = @Sendable () async throws -> Void
        var following: (rename: Step, restore: Step)?
        if let list {
            let rename: Step = { [self] in try await self.renameFollowListThrowing(id: list.id, to: name, otherNames: libraryOthers) }
            let restore: Step = { [self] in try await self.renameFollowListThrowing(id: list.id, to: list.name, otherNames: libraryOthers) }
            following = (rename: rename, restore: restore)
        }
        var library: Step?
        if let collection {
            library = { [self] in try await self.renameLibraryPartThrowing(collection, to: name, otherNames: followingOthers, store: store) }
        }
        switch await CollectionPairSteps.rename(following: following, library: library) {
        case .done:
            if collection != nil { collectionsChanged() }
            return nil
        case .failed(let line):
            if collection != nil { collectionsChanged() }
            return line
        }
    }

    /// Deletes a collection from either tab: both parts when it has both, the Following part first. Items stay in the
    /// Library, shows stay followed, and Margins stay. Returns the line to show, or nil once deleted.
    func deleteCollectionPair(collectionID: String?, listID: String?, quiet: Bool = false) async -> String? {
        guard let store else { return "The Library isn't ready yet." }
        let collection = collectionID.flatMap { id in libraryCollections.collections.first { $0.id == id } }
        let list = listID.flatMap { id in FollowListsState.shared.lists.first { $0.id == id } }
        typealias Step = @Sendable () async throws -> Void
        var following: Step?
        if let list {
            following = { [self] in try await self.deleteFollowListThrowing(id: list.id) }
        }
        var library: Step?
        if let collection {
            library = { [self] in try await self.deleteLibraryPartThrowing(collection, store: store) }
        }
        let outcome = await CollectionPairSteps.delete(following: following, library: library)
        if let collection, outcome == .done {
            collectionsChanged()
            if !quiet { reportConfirmation("Deleted “\(collection.name)”. Everything in it is still in your Library.", naming: collection.name) }
        }
        if case .failed(let line) = outcome { return line }
        return nil
    }

    /// Rename from Following (the collection's Following screen): both parts when it has a Library part too.
    func renameFollowingCollection(listID: String, to name: String) async -> String? {
        await renameCollectionPair(collectionID: libraryPart(ofList: listID)?.id, listID: listID, to: name)
    }

    /// Delete from Following: both parts when it has a Library part too. Shows stay followed and items stay saved.
    func deleteFollowingCollection(listID: String) async {
        guard let collection = libraryPart(ofList: listID) else {
            await deleteFollowList(id: listID)
            return
        }
        if let line = await deleteCollectionPair(collectionID: collection.id, listID: listID) { reportFailure(line) }
    }

    private func renameLibraryPartThrowing(
        _ collection: ItemCollection, to name: String, otherNames: [String], store: SQLiteSessionStore
    ) async throws {
        switch await libraryCollections.rename(collection, to: name, otherNames: otherNames, store: store) {
        case .saved: return
        case .needsName: throw CollectionPairRefusal(ItemCollectionEditing.Wording.nameRequired)
        case .nameTaken: throw CollectionPairRefusal(ItemCollectionEditing.Wording.nameTaken)
        case .failed(let error):
            // The caller shows the failure line; diagnostics get a fixed word, never the error text (DiagnosticsErrorTextGuardTests).
            diagnostics["recentFailure"] = "Collection change failed"
            throw error
        }
    }

    private func deleteLibraryPartThrowing(_ collection: ItemCollection, store: SQLiteSessionStore) async throws {
        switch await libraryCollections.delete(collection, store: store) {
        case .saved, .needsName, .nameTaken: return
        case .failed(let error):
            diagnostics["recentFailure"] = "Collection change failed"
            throw error
        }
    }
}
