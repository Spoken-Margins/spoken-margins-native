import SessionKit
import SessionKitPersistence
import SwiftUI

/// The follow lists as views watch them (#4046 PR 2), so Following's chips, the Show screen's Lists row and the picker
/// sheet follow every change without a flag on `Gate1AppModel`. Before the first read finishes `lists` is empty, so
/// Following shows **All** with no chips, never a half-filtered list. The store is read and written only through
/// `FollowListsStore`, an actor, so no list work runs on the main thread.
@MainActor
final class FollowListsState: ObservableObject {
    static let shared = FollowListsState()
    @Published private(set) var lists: [FollowList] = []
    /// Set after the first successful read (#4343); a failed read leaves it as it was. The Library offers a
    /// Following-only collection only once this is set, so an offer never appears and then vanishes.
    @Published private(set) var hasRead = false
    private var service: FollowListsStore?
    private var serviceStore: SQLiteSessionStore?

    /// One service per store, so two quick taps queue behind each other instead of racing.
    func service(for store: SQLiteSessionStore) -> FollowListsStore {
        if let service, serviceStore === store { return service }
        let made = FollowListsStore(store: store)
        service = made
        serviceStore = store
        return made
    }

    func publish(_ stored: [FollowList]) {
        if stored != lists { lists = stored }
        if !hasRead { hasRead = true }
    }

    /// The lists a show is in, in chip order.
    func lists(containing subscription: FeedSubscription) -> [FollowList] {
        FollowListFilter.lists(containing: subscription, in: lists)
    }
}

/// Thin wiring from the screens to `FollowListsStore`. The rules are in SessionKit (`FollowListEditing`,
/// `FollowListName`, `FollowingByList`).
extension Gate1AppModel {
    /// Reads the lists. A failed read keeps what is shown, so a blip doesn't empty the chips.
    func reloadFollowLists() async {
        guard let store else { return }
        let state = FollowListsState.shared
        guard let stored = try? await state.service(for: store).lists() else { return }
        state.publish(stored)
    }

    /// Makes a list, ticked for `subscription` when the listener made it from that show's sheet. A name the Library
    /// already uses is refused too (#4343): ticking that collection is how a show joins it.
    /// - Returns: why the name was refused, or nil when the list was made.
    func createFollowList(named name: String, adding subscription: FeedSubscription?) async -> FollowListName.Problem? {
        guard let service = followListsService() else { return nil }
        do {
            let change = try await service.create(
                name: name, adding: subscription.map { FollowListEditing.member(for: $0) },
                otherNames: libraryCollections.collections.map(\.name))
            FollowListsState.shared.publish(change.lists)
            return change.problem
        } catch {
            reportFailure(error, context: "Creating a collection failed")
            return nil
        }
    }

    /// Makes an empty list from the Lists screen, which opens "Add shows to <list>" for it next.
    /// - Returns: why the name was refused, or the new list's id.
    func createFollowListForEditing(named name: String) async -> (problem: FollowListName.Problem?, listID: String?) {
        guard let service = followListsService() else { return (nil, nil) }
        do {
            let change = try await service.create(name: name, otherNames: libraryCollections.collections.map(\.name))
            FollowListsState.shared.publish(change.lists)
            return (change.problem, change.changedListID)
        } catch {
            reportFailure(error, context: "Creating a collection failed")
            return (nil, nil)
        }
    }

    /// - Returns: why the name was refused, or nil when the list was renamed.
    func renameFollowList(id: String, to name: String) async -> FollowListName.Problem? {
        guard let service = followListsService() else { return nil }
        do {
            let otherNames = CollectionNames.libraryNames(
                exceptPairOf: id, collections: libraryCollections.collections, lists: FollowListsState.shared.lists)
            let change = try await service.rename(id: id, to: name, otherNames: otherNames)
            FollowListsState.shared.publish(change.lists)
            return change.problem
        } catch {
            reportFailure(error, context: "Renaming a collection failed")
            return nil
        }
    }

    /// Deleting a list never unfollows a show.
    func deleteFollowList(id: String) async {
        guard let service = followListsService() else { return }
        do {
            FollowListsState.shared.publish(try await service.delete(id: id))
        } catch {
            reportFailure(error, context: "Deleting a collection failed")
        }
    }

    /// Ticks or unticks `subscription` in one list. Each tick is saved as it is made.
    func setFollowListMembership(of subscription: FeedSubscription, inList listID: String, isMember: Bool) async {
        guard let service = followListsService() else { return }
        let member = FollowListEditing.member(for: subscription)
        do {
            let lists = try await service.setMembership(of: member, inList: listID, isMember: isMember)
            FollowListsState.shared.publish(lists)
            // Taken out by hand: a list's address never offers it back (#4046 PR 7a).
            if !isMember { await rejectFromListLinks(member, listID: listID) }
        } catch {
            reportFailure(error, context: "Changing a collection failed")
        }
    }

    /// Unfollow: the show leaves every list (Default 19 of #4046). Runs after the unfollow itself.
    func removeFromFollowLists(_ member: ListMember) async {
        guard let store else { return }
        let state = FollowListsState.shared
        guard let removed = try? await state.service(for: store).removeFromAllLists(feedKey: member.feedKey, podcastGUID: member.podcastGUID) else { return }
        state.publish(removed.lists)
        let turnedDown = await rejectFromListLinks(member, listID: nil)
        ListLinksState.shared.turnedDownByUnfollow[member.feedKey] = turnedDown.isEmpty ? nil : turnedDown
    }

    /// Undo after an unfollow: the show goes back into the lists it left.
    func restoreFollowListMembership(_ member: ListMember, toLists listIDs: [String]) async {
        guard let store, !listIDs.isEmpty else { return }
        let state = FollowListsState.shared
        guard let lists = try? await state.service(for: store).restore(member: member, toLists: listIDs) else { return }
        state.publish(lists)
        // The addresses take it again, so its "via" line comes back and a later drop is offered (#4046 audit of f7eae8d).
        if let linkIDs = ListLinksState.shared.turnedDownByUnfollow.removeValue(forKey: member.feedKey) {
            await restoreListLinks(member, linkIDs: linkIDs, listIDs: listIDs)
        }
    }

    // MARK: Throwing variants (#4343)
    //
    // The rename and delete of a collection's two parts must tell "refused", "failed" and "done" apart, which the calls
    // above don't: they return nil both on success and on a thrown error. These throw `CollectionPairRefusal` for a
    // refused name and the store's error for a failed save. Existing callers keep the calls above.

    /// Makes a Following part named `name`, holding `subscription` when given. `otherNames` are the Library names it may
    /// not take. Returns the new list.
    @discardableResult
    func createFollowListThrowing(named name: String, adding subscription: FeedSubscription?, otherNames: [String]) async throws -> FollowList {
        guard let store else { throw CollectionPairRefusal("The Library isn't ready yet.") }
        let change = try await FollowListsState.shared.service(for: store).create(
            name: name, adding: subscription.map { FollowListEditing.member(for: $0) }, otherNames: otherNames)
        FollowListsState.shared.publish(change.lists)
        if let problem = change.problem { throw CollectionPairRefusal(problem.message) }
        guard let id = change.changedListID, let list = change.lists.first(where: { $0.id == id }) else {
            throw CollectionPairRefusal(ItemCollectionEditing.Wording.saveFailed)
        }
        return list
    }

    func renameFollowListThrowing(id: String, to name: String, otherNames: [String]) async throws {
        guard let store else { throw CollectionPairRefusal("The Library isn't ready yet.") }
        let change = try await FollowListsState.shared.service(for: store).rename(id: id, to: name, otherNames: otherNames)
        FollowListsState.shared.publish(change.lists)
        if let problem = change.problem { throw CollectionPairRefusal(problem.message) }
        // Deleted on another path meanwhile: nothing was renamed, so this is not a success.
        if change.changedListID == nil { throw CollectionPairRefusal(ItemCollectionEditing.Wording.saveFailed) }
    }

    func deleteFollowListThrowing(id: String) async throws {
        guard let store else { throw CollectionPairRefusal("The Library isn't ready yet.") }
        FollowListsState.shared.publish(try await FollowListsState.shared.service(for: store).delete(id: id))
    }

    private func followListsService() -> FollowListsStore? {
        guard let store else {
            reportFailure("The Library isn't ready yet.")
            return nil
        }
        return FollowListsState.shared.service(for: store)
    }
}
