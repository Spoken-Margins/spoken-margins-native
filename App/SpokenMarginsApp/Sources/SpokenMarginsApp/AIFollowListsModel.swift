import Foundation
import SessionKit

/// The named collections the listener's own AI made, waiting on Following for the listener to choose which shows to
/// follow (#5474). The store is `AIFollowLists` in SessionKit; this keeps what it holds in a published array so Following
/// can draw a row per collection, and carries the collection Paste & go's sheet should open once it has closed.
@MainActor
final class AIFollowListsModel: ObservableObject {
    let store: AIFollowLists
    @Published private(set) var lists: [AIFollowLists.WaitingList]
    /// A collection pasted through + › Paste & go, opened by the Add sheet's dismiss (Design 2d).
    @Published var pendingAIListReview: String?
    /// The catalog drawer, which shows a collection's preview when a banner's Review is tapped. Set where the drawer is made.
    weak var drawer: CatalogDrawerModel?

    init(store: AIFollowLists = AIFollowLists()) {
        self.store = store
        lists = store.all()
    }

    func merge(_ list: AIFollowLists.WaitingList) {
        store.merge(list)
        reload()
    }

    func list(key: String) -> AIFollowLists.WaitingList? {
        lists.first { $0.key == key } ?? store.list(key: key)
    }

    @discardableResult
    func remove(key: String) -> AIFollowLists.WaitingList? {
        let removed = store.remove(key: key)
        reload()
        return removed
    }

    func restore(_ list: AIFollowLists.WaitingList) {
        store.restore(list)
        reload()
    }

    /// After a preview of `key` finished following (Design 2e).
    func settle(key: String, followedAny: Bool, savedList: Bool) {
        store.settle(key: key, followedAny: followedAny, savedList: savedList)
        reload()
    }

    func reload() {
        let stored = store.all()
        if stored != lists { lists = stored }
    }
}
